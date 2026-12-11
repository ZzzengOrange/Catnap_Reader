import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../../web/reader_api.dart';
import '../../../../web/reader_script.dart';
import '../../../../web/webview_bridge.dart';
import '../../data/book_session.dart';
import '../../data/epub_url.dart';
import '../../data/epub_webview_handler.dart';
import '../../data/services/epub_stream_service.dart';
import '../reader_style.dart';
import 'reader_renderer.dart';
import 'renderer_math.dart';

/// 单文档渲染层：**一个** WebView，每章 `loadData` 整章重载。
///
/// 这是改造前的行为，也是 Stage 2 的 `FrameRenderer` 出问题时的回退路径。
/// 它把原本散落在 `_ReaderScreenState` 里的这些职责收进一个类：
///
/// - WebView 控制器与 JS 桥的生命周期
/// - 章节 HTML 的解析 / 缓存 / 加载
/// - 分页几何的下发与页数回流
/// - 9 个上行事件 → [ReaderRendererCallbacks]
///
/// 边界（**不要**在这里做的事）：
/// - 不碰 `Book` / 进度写库 / 书签 —— 那是 `BookSession` 与 UI 层的事
/// - 不管 UI 壳（Scaffold / 抽屉 / 工具栏）
/// - 不做翻页动画（截图 + 位图合成由 UI 层的 `PageTurnSession` 负责）
///
/// 状态回流的唯一出口是 [state]。UI 里如果有依赖页码的 mixin，
/// 让它监听 [state] 做单向同步，而不是回来读这里的私有字段。
class SingleDocumentRenderer implements ReaderRenderer {
  SingleDocumentRenderer({
    required this.epubPath,
    required this.fileHash,
    required this.session,
    required this.streamService,
    required this.callbacks,
    required ReaderThemePayload initialTheme,
    int initialChapterIndex = 0,
    double? initialRestoreRatio,
    // 允许外部注入桥（测试或与 UI 共用一条）；默认自建。接线完成后 UI 不再持桥。
    WebViewBridge? bridge,
  }) : _theme = initialTheme,
       _chapterIndex = initialChapterIndex,
       _pendingRestoreRatio = initialRestoreRatio,
       _injectedBridge = bridge,
       _handler = EpubWebViewHandler(streamService: streamService) {
    _state = ValueNotifier<ReaderRenderState>(
      ReaderRenderState(chapterIndex: initialChapterIndex),
    );
  }

  /// 这本书的绝对路径（Rust 侧按它读文件）。
  final String epubPath;

  /// 书本 hash：决定虚拟 URL 前缀 `/book/<hash>/…`。
  final String fileHash;

  /// spine / 目录 / 锚点索引。渲染层只读它，不写入。
  final BookSession session;

  /// Rust 侧的解压服务。由 UI 层打开这本书后传进来。
  final EpubStreamService streamService;

  /// 上行事件出口。
  final ReaderRendererCallbacks callbacks;

  /// epub:// 请求拦截器：把压缩包里的字节流给 WebView。
  final EpubWebViewHandler _handler;

  /// 外部注入的桥；为空时自建。接线过渡期 UI 会传自己的那条。
  final WebViewBridge? _injectedBridge;

  /// token + Completer 的通信核心。
  late final WebViewBridge _bridge = _injectedBridge ?? WebViewBridge();

  /// Dart → JS 的强类型入口。
  late final ReaderApi _api = ReaderApi(_bridge);

  late final ValueNotifier<ReaderRenderState> _state;

  InAppWebViewController? _controller;

  /// 等 `onWebViewCreated` 的闸门：`openChapter` 可能在视图创建之前就被调用。
  Completer<InAppWebViewController>? _controllerCompleter;

  ReaderThemePayload _theme;

  /// 最近一次由 UI 下发的视口尺寸。
  ReaderLayout? _layout;

  int _chapterIndex;

  /// 当前章已注入样式的 HTML（只缓存一章）。
  String? _chapterHtml;
  int? _chapterHtmlIndex;

  bool _pageLoaded = false;
  bool _pageCountKnown = false;
  bool _disposed = false;

  /// 本次进章还要去指定页/锚点/比例：为真时 `isReady` 推迟到落位之后再放行。
  bool _targetPending = false;

  /// 页数上报兜底：JS 没回话时退化为单页模式，保证翻章仍然可用。
  Timer? _paginationFallback;

  int _chapterLoadGeneration = 0;
  Completer<void>? _pageReadyCompleter;

  /// 进章时要恢复的章内比例（0..1）。
  double? _pendingRestoreRatio;

  double _lastLayoutWidth = 0;
  double _lastLayoutHeight = 0;
  int _layoutGeneration = 0;

  int _currentPage = 0;
  int _totalPages = 1;

  // ReaderRenderer

  @override
  ValueListenable<ReaderRenderState> get state => _state;

  @override
  Widget buildView() {
    return InAppWebView(
      // initialData 只在创建时生效；后续切章一律走 loadData。
      // 这里带上已缓存的 HTML 是为了首帧不闪白 —— UI 可以先 prepareChapter 再建视图。
      initialData: _initialData(),
      initialSettings: kReaderWebViewSettings,
      onWebViewCreated: _onWebViewCreated,
      onConsoleMessage: (controller, message) {
        debugPrint('[JS/${message.messageLevel}] ${message.message}');
      },
      onLoadStop: _onLoadStop,
      // 路径 A：常规 scheme 的请求。
      shouldInterceptRequest: (controller, request) async {
        final url = request.url;
        if (url.scheme != EpubWebViewHandler.virtualScheme) return null;
        if (!_belongsToThisBook(url)) return null;
        return _handler.handleRequest(
          epubPath: epubPath,
          fileHash: fileHash,
          requestUrl: url,
        );
      },
      // 路径 B：自定义 scheme 的子资源 —— 图片 / 字体 / CSS 走这里。
      onLoadResourceWithCustomScheme: (controller, request) async {
        if (!_belongsToThisBook(request.url)) return null;
        return _handler.handleRequestWithCustomScheme(
          epubPath: epubPath,
          fileHash: fileHash,
          requestUrl: request.url,
        );
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final uri = action.request.url;
        if (uri == null) return NavigationActionPolicy.CANCEL;
        // 主框架自己是 data:/about: 起步的，必须放行，否则白屏
        if (uri.scheme == 'data' || uri.scheme == 'about') {
          return NavigationActionPolicy.ALLOW;
        }
        if (EpubWebViewHandler.isEpubRequest(uri)) {
          return NavigationActionPolicy.ALLOW;
        }
        debugPrint('[renderer] 拦下一个导航请求：$uri');
        return NavigationActionPolicy.CANCEL;
      },
    );
  }

  @override
  Future<void> openChapter(ChapterTarget target) async {
    if (_disposed) return;
    if (target.chapterIndex < 0 || target.chapterIndex >= session.spine.length) {
      return;
    }

    final generation = ++_chapterLoadGeneration;

    // 上一次加载若还在等 onLoadStop，先放它走，避免旧 Completer 永远挂着。
    _completePageReady();
    _pageReadyCompleter = null;
    _pendingRestoreRatio = target.restoreRatio;

    _chapterIndex = target.chapterIndex;
    _currentPage = 0;
    _totalPages = 1;
    _pageLoaded = false;
    _pageCountKnown = false;
    _targetPending = _needsPositioning(target);
    // 新章开始：清掉上一章可能残留的降级标记
    _emit(
      isSwitching: true,
      isReady: false,
      resetPagination: true,
      clearDegraded: true,
    );

    final ready = Completer<void>();
    _pageReadyCompleter = ready;

    try {
      final html = await _htmlFor(target.chapterIndex);
      if (_disposed || generation != _chapterLoadGeneration) return;

      final controller = await _ensureController();
      if (_disposed || generation != _chapterLoadGeneration) return;

      await controller.loadData(
        data: html,
        baseUrl: _baseUrlFor(target.chapterIndex),
        mimeType: 'text/html',
        encoding: 'utf-8',
      );

      // onLoadStop 里会下发排版配置并报出新章页数。
      await ready.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          debugPrint('[renderer] 等新章就绪超时（target=${target.targetPage}）');
        },
      );
      if (_disposed || generation != _chapterLoadGeneration) return;

      await _applyTarget(target);
    } catch (e) {
      debugPrint('[renderer] 切章失败（#${target.chapterIndex}）：$e');
      rethrow;
    } finally {
      if (identical(_pageReadyCompleter, ready)) _pageReadyCompleter = null;
      if (!_disposed && generation == _chapterLoadGeneration) {
        // 定位（或定位失败）已结束，可以放行翻页闸门了
        _targetPending = false;
        _emit(isReady: true, isSwitching: false);
      }
    }
  }

  /// 本次进章是否需要「落位」（指定页 / 锚点 / 比例）—— 决定 `isReady` 何时放行。
  /// 公式与 Stage 2 的 `FrameRenderer` 共用 [needsPositioning]，不要在这里另写一份。
  static bool _needsPositioning(ChapterTarget target) => needsPositioning(
    targetPage: target.targetPage,
    anchor: target.anchor,
    restoreRatio: target.restoreRatio,
  );

  @override
  Future<void> goToPage(int page) async {
    if (_disposed || !_bridge.isAttached) return;
    final target = clampPage(page, _totalPages);
    await _api.jumpToPage(target);
  }

  @override
  Future<void> updateLayout(ReaderLayout layout) async {
    if (_disposed || !layout.isValid) return;
    if (layout.safeWidth == _lastLayoutWidth &&
        layout.safeHeight == _lastLayoutHeight) {
      return;
    }
    _lastLayoutWidth = layout.safeWidth;
    _lastLayoutHeight = layout.safeHeight;
    _layout = layout;

    // 页面还没 loadStop：等 onLoadStop 统一下发，这里不能抢先。
    if (!_pageLoaded || !_bridge.isAttached) return;

    final generation = ++_layoutGeneration;

    // 重排期间页数会变：先关掉翻页闸门，等 JS 报出新页数再放行。
    _pageCountKnown = false;
    _emit(isReady: false);

    // 比例必须在「旧页数」下算：首次进入用外部给的比例，之后用当前页 / 旧总页数。
    final ratio =
        _pendingRestoreRatio ??
        (_totalPages > 1 ? _currentPage / _totalPages : 0.0);
    _pendingRestoreRatio = null;

    try {
      await _api.updateTheme(_mergedTheme(layout));
      if (_disposed || generation != _layoutGeneration) return;
      if (ratio > 0) {
        await _api.restoreScrollPosition(ratio);
      }
    } catch (e) {
      debugPrint('[renderer] 重新分页失败（保留当前位置）：$e');
    } finally {
      // 重排 + 恢复都结束了才放行闸门：否则 UI 会拿「还没恢复的页」去写进度。
      if (!_disposed && generation == _layoutGeneration) {
        _emit(isReady: true);
      }
    }
  }

  @override
  Future<void> updateTheme(ReaderThemePayload theme) async {
    _theme = theme;
    if (_disposed || !_pageLoaded || !_bridge.isAttached) return;

    final layout = _layout;
    if (layout == null || !layout.isValid) return;

    try {
      await _api.updateTheme(_mergedTheme(layout));
    } catch (e) {
      // 桥在动作中途 detach（退出阅读器）会走到这里，不是错误。
      debugPrint('[renderer] 下发主题失败（保留旧主题）：$e');
    }
  }

  @override
  Future<void> setAnchors(List<String> anchors) async {
    if (_disposed || !_bridge.isAttached) return;
    await _api.setAnchors(anchors);
  }

  @override
  Future<void> restoreScrollRatio(double ratio) async {
    if (_disposed || !_bridge.isAttached) return;
    await _api.restoreScrollPosition(ratio.clamp(0.0, 1.0));
  }

  @override
  Future<String?> extractExcerptAtAnchor(String anchor) async {
    if (_disposed || !_bridge.isAttached) return null;
    return _api.extractExcerptAtAnchor(anchor);
  }

  @override
  Future<bool> hitTestNonText(double x, double y) async {
    if (_disposed || !_bridge.isAttached) return false;
    return _api.checkTapElementAtResult(x, y);
  }

  @override
  void releaseMemory(String reason) {
    if (_disposed) return;
    debugPrint('[legacy] 内存压力（$reason）：清图片缓存');
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    _paginationFallback?.cancel();
    _paginationFallback = null;
    _completePageReady();
    _pageReadyCompleter = null;

    // 先解绑再销毁自己的状态：桥解绑会把挂起的 token 以错误结束，避免 UI 层 await 到永远。
    _bridge.detach();
    _state.dispose();

    // 注意：**不销毁 controller**。InAppWebView 由 [buildView] 创建，它的 State 在卸载时
    // 自己会 dispose controller（flutter_inappwebview 的 in_app_webview.dart）。
    // 这里再 dispose 一次就成了双 owner：视图还挂着时（_retry / 热重载）会把活着的
    // WebView channel 干掉，之后所有 evaluate 全失败、白屏。
    _controller = null;
    _controllerCompleter = null;
  }

  // 供 UI 层使用的附加能力（不属于 ReaderRenderer 契约）

  /// 当前章节下标（UI 想在首帧前判断可直接读）。
  int get chapterIndex => _chapterIndex;

  /// 预解压某一章的 HTML，让 [buildView] 的 initialData 有内容，避免首帧闪白。
  Future<void> prepareChapter(int index) => _htmlFor(index);

  // WebView 生命周期

  void _onWebViewCreated(InAppWebViewController controller) {
    _controller = controller;
    _bridge.attach(controller);
    _registerHandlers(controller);

    final gate = _controllerCompleter;
    if (gate != null && !gate.isCompleted) gate.complete(controller);
  }

  Future<InAppWebViewController> _ensureController() async {
    final existing = _controller;
    if (existing != null) return existing;

    final gate = _controllerCompleter ??= Completer<InAppWebViewController>();
    return gate.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw StateError('渲染视图还没创建（buildView 未被挂载）'),
    );
  }

  /// 页面加载完成：**先**下发排版变量并让 JS 报页数，再处理附加路径。
  ///
  /// 两段必须分开 try：附加路径（锚点/调试）失败时，绝不能把分页一起跳过，
  /// 否则 `_pageCountKnown` 会永远停在 false，翻页入口全部静默失效。
  Future<void> _onLoadStop(InAppWebViewController controller, WebUri? url) async {
    debugPrint('[renderer] 页面加载完成：$url');
    _pageLoaded = true;
    _pageCountKnown = false;
    _armPaginationFallback();

    final layout = _layout;

    // ① 分页关键路径
    try {
      if (layout != null && layout.isValid && _bridge.isAttached) {
        await _api.updateTheme(_mergedTheme(layout));
        await _api.reportState();
        if (kDebugMode) await _api.debugPagination();
      } else {
        debugPrint('[renderer] 视口未就绪，跳过首次分页：layout=$layout');
      }
    } catch (e) {
      debugPrint('[renderer] 分页初始化失败：$e');
    }

    // ② 附加路径：本章目录锚点
    try {
      final index = _chapterIndex;
      if (index >= 0 && index < session.spine.length && _bridge.isAttached) {
        await _api.setAnchors(session.getAnchorsForSpine(session.spine[index].href));
      }
      if (kDebugMode && _bridge.isAttached) {
        await _api.debugInteraction();
      }
    } catch (e) {
      debugPrint('[renderer] 页面附加初始化失败：$e');
    }

    // ③ 首章收口：首章走 initialData，不经过 openChapter，比例恢复必须在这里做，
    //    否则「退出重进」永远回到章首。定位型 openChapter 会自己恢复，这里不重复。
    try {
      final ratio = _pendingRestoreRatio;
      if (ratio != null && _bridge.isAttached) {
        _pendingRestoreRatio = null;
        if (ratio > 0) await _api.restoreScrollPosition(ratio);
      }
    } catch (e) {
      debugPrint('[renderer] 首章位置恢复失败（保留章首）：$e');
    }

    // ④ 放行翻页闸门。有定位目标时留给 openChapter 在目标页落位之后再放行，
    //    避免 UI 在「第 0 页」的中间态把进度写库。
    if (!_targetPending) _emit(isReady: true);

    // 新章加载完成：放行 openChapter 里的目标页定位
    _completePageReady();
  }

  // 分页 / 状态

  void _armPaginationFallback() {
    _paginationFallback?.cancel();
    _paginationFallback = Timer(const Duration(milliseconds: 1500), () {
      if (_disposed || _pageCountKnown) return;
      debugPrint('[renderer] 页数上报超时，退化为单页模式（翻章仍可用）');
      _totalPages = 1;
      _currentPage = 0;
      _pageCountKnown = true;
      _emit(
        isReady: true,
        resetPagination: true,
        degradedReason: '分页超时，已退化为单页（翻章仍可用）',
      );
    });
  }

  Future<void> _applyTarget(ChapterTarget target) async {
    final targetPage = target.targetPage;

    if (targetPage == -1) {
      // 「上一章最后一页」：现在才知道这一章有几页
      if (_totalPages > 1) await _api.jumpToPage(_totalPages - 1);
      return;
    }
    if (targetPage != null && targetPage > 0) {
      await _api.jumpToPage(targetPage);
      return;
    }
    if (target.anchor.isNotEmpty && target.anchor != 'top') {
      await _api.scrollToAnchor(target.anchor);
      return;
    }
    if (target.restoreRatio != null) {
      await _api.restoreScrollPosition(target.restoreRatio!.clamp(0.0, 1.0));
    }
  }

  /// 把 UI 下发的视口尺寸并进主题载荷：颜色/字号和几何必须**一次**发下去，
  /// 分两次会让浏览器重排两次（肉眼可见的闪）。
  ReaderThemePayload _mergedTheme(ReaderLayout layout) => _theme.copyWith(
    safeWidth: layout.safeWidth,
    safeHeight: layout.safeHeight,
    padTop: layout.padTop,
    padLeft: layout.padLeft,
  );

  /// 唯一的状态出口。页码/页数变了才动 [ValueNotifier]，避免无谓重建。
  ///
  /// 注意 [degradedReason] 需要能**清除**：`copyWith` 的 `?? this.xxx` 语义让 null 变成
  /// 「保持原值」，降级标记一旦写上就永远擦不掉。所以这里显式构造状态对象。
  void _emit({
    bool? isReady,
    bool? isSwitching,
    bool resetPagination = false,
    bool clearDegraded = false,
    String? degradedReason,
    int? currentPage,
    int? totalPages,
  }) {
    if (_disposed) return;

    final previous = _state.value;
    final next = ReaderRenderState(
      chapterIndex: _chapterIndex,
      currentPage: currentPage ?? (resetPagination ? 0 : _currentPage),
      totalPages: totalPages ?? (resetPagination ? 1 : _totalPages),
      isReady: isReady ?? previous.isReady,
      isSwitching: isSwitching ?? previous.isSwitching,
      degradedReason: clearDegraded
          ? null
          : (degradedReason ?? previous.degradedReason),
    );
    if (next == previous) return;
    _state.value = next;
  }

  /// 让还在等 onLoadStop 的 `openChapter` 立刻放行（切章中断 / 释放时调用）。
  void _completePageReady() {
    final ready = _pageReadyCompleter;
    if (ready != null && !ready.isCompleted) ready.complete();
  }

  // 章节内容

  bool _belongsToThisBook(WebUri url) => EpubUrl.belongsTo(url, fileHash);

  /// 某一章的基准 URL —— 必须是「这一章自己的完整路径」。
  ///
  /// 不能用 `getBaseUrl()`（骨架页 `/book/index.html`）：那样目录是 `/book/`，
  /// 章节里的相对路径 `../Images/1.jpg` 会被解析到虚拟根，fileHash 与 OEBPS 全丢。
  WebUri _baseUrlFor(int index) {
    final spine = session.spine;
    if (index < 0 || index >= spine.length) {
      return WebUri(EpubUrl.baseUrl());
    }
    return WebUri(EpubUrl.fileUrl(fileHash, spine[index].href));
  }

  /// 正文走 Rust 按需解压（不用 Dart 的 archive 整本读）。
  Future<String> _readChapterViaRust(int index) async {
    final spine = session.spine;
    if (index < 0 || index >= spine.length) {
      throw StateError('章节下标越界：$index');
    }
    // spine 里的 href 已经是「zip 内全路径」，正好是 Rust 的索引键。
    final result = await streamService.readFileFromEpub(
      targetFilePath: spine[index].href,
    );
    return result.fold(
      (err) => throw StateError('读取章节失败：$err'),
      // allowMalformed：老书里有 GBK 混 UTF-8 的脏字节，别为它整章打不开
      (bytes) => utf8.decode(bytes, allowMalformed: true),
    );
  }

  Future<String> _buildChapterHtml(int index) async {
    final xhtml = await _readChapterViaRust(index);
    return injectReaderStyle(
      xhtml,
      css: kReaderAllCss,
      rightToLeft: session.meta.direction == 1,
      extraHead: '<script>$kReaderControllerJs</script>',
    );
  }

  /// 带单章缓存的 [_buildChapterHtml]。
  Future<String> _htmlFor(int index) async {
    if (_chapterHtmlIndex == index && _chapterHtml != null) {
      return _chapterHtml!;
    }
    final html = await _buildChapterHtml(index);
    _chapterHtml = html;
    _chapterHtmlIndex = index;
    return html;
  }

  InAppWebViewInitialData? _initialData() {
    final html = _chapterHtml;
    if (html == null) return null;
    return InAppWebViewInitialData(
      data: html,
      baseUrl: _baseUrlFor(_chapterIndex),
      mimeType: 'text/html',
      encoding: 'utf-8',
    );
  }

  // JS Bridge

  void _registerHandlers(InAppWebViewController controller) {
    // ① 这一章一共多少页
    controller.addJavaScriptHandler(
      handlerName: 'onPageCountReady',
      callback: (args) {
        if (_disposed || args.isEmpty || args[0] is! num) return;
        final total = (args[0] as num).toInt();
        if (total < 1) return;

        _totalPages = total;
        _pageCountKnown = true;
        _paginationFallback?.cancel();
        if (_currentPage >= total) _currentPage = total - 1;
        callbacks.onPaginationChanged(_currentPage, _totalPages);
        // **不在这里放行 isReady**：此刻可能还没做目标页/比例定位，UI 会把中间页当进度写库。
        // 放行由 _onLoadStop（无定位目标时）或 openChapter / updateLayout 在落位后完成。
        _emit(currentPage: _currentPage, totalPages: _totalPages);
      },
    );

    // ② 当前页变了（jumpToPage / 用户滑动 / 滚动监听都会走这里）
    controller.addJavaScriptHandler(
      handlerName: 'onPageChanged',
      callback: (args) {
        if (_disposed || args.isEmpty || args[0] is! num) return;
        final page = (args[0] as num).toInt();
        if (page < 0) return;

        final maxPage = _totalPages > 0 ? _totalPages - 1 : 0;
        _currentPage = page.clamp(0, maxPage).toInt();
        callbacks.onPaginationChanged(_currentPage, _totalPages);
        _emit(currentPage: _currentPage, totalPages: _totalPages);
      },
    );

    // ③ 当前视口命中的目录锚点
    controller.addJavaScriptHandler(
      handlerName: 'onScrollAnchors',
      callback: (args) {
        if (_disposed || args.isEmpty || args[0] is! List) return;
        // 页数还没上报 = 本章排版还没定，此时到达的锚点是上一章文档的迟到事件，
        // 转发出去会把目录高亮打到别的章节上。
        if (!_pageCountKnown) return;
        // 跨通道拿到的是 List<dynamic>，直接当 List<String> 用会运行时炸
        callbacks.onScrollAnchors(List<String>.from(args[0] as List));
      },
    );

    // ④ 点了空白处
    controller.addJavaScriptHandler(
      handlerName: 'onTap',
      callback: (args) {
        if (_disposed || args.length < 2 || args[0] is! num || args[1] is! num) {
          return;
        }
        callbacks.onTap(
          (args[0] as num).toDouble(),
          (args[1] as num).toDouble(),
        );
      },
    );

    // ⑤ 点到了链接
    controller.addJavaScriptHandler(
      handlerName: 'onLinkTap',
      callback: (args) {
        if (_disposed || args.isEmpty || args[0] is! String) return;
        final url = args[0] as String;
        final x = args.length > 1 && args[1] is num
            ? (args[1] as num).toDouble()
            : 0.0;
        final y = args.length > 2 && args[2] is num
            ? (args[2] as num).toDouble()
            : 0.0;
        callbacks.onLinkTap(url, x, y);
      },
    );

    // ⑥ 点到了脚注
    controller.addJavaScriptHandler(
      handlerName: 'onFootnoteTap',
      callback: (args) {
        if (_disposed || args.length < 5 || args[0] is! String) return;
        for (var i = 1; i <= 4; i++) {
          if (args[i] is! num) return;
        }
        final baseUrl = args.length > 5 && args[5] is String
            ? args[5] as String
            : '';
        callbacks.onFootnoteTap(
          args[0] as String,
          (args[1] as num).toDouble(),
          (args[2] as num).toDouble(),
          (args[3] as num).toDouble(),
          (args[4] as num).toDouble(),
          baseUrl,
        );
      },
    );

    // ⑦ 长按图片
    controller.addJavaScriptHandler(
      handlerName: 'onImageLongPress',
      callback: (args) {
        if (_disposed || args.length < 5 || args[0] is! String) return;
        for (var i = 1; i <= 4; i++) {
          if (args[i] is! num) return;
        }
        callbacks.onImageLongPress(
          args[0] as String,
          (args[1] as num).toDouble(),
          (args[2] as num).toDouble(),
          (args[3] as num).toDouble(),
          (args[4] as num).toDouble(),
        );
      },
    );

    // ⑧ 视口变了（转屏 / 分屏 / 折叠屏）
    controller.addJavaScriptHandler(
      handlerName: 'onViewportResize',
      callback: (args) {
        if (_disposed) return;
        callbacks.onViewportResize();
      },
    );

    // ⑨ 横向滑动（负速度 = 向左甩）
    controller.addJavaScriptHandler(
      handlerName: 'onSwipe',
      callback: (args) {
        if (_disposed || args.isEmpty || args[0] is! num) return;
        callbacks.onSwipe((args[0] as num).toDouble());
      },
    );

    // ⑩ 下行调用的 token 回执：**必须**注册，否则每个 await 都会等到超时
    controller.addJavaScriptHandler(
      handlerName: 'onEventFinished',
      callback: (args) {
        if (args.isEmpty || args[0] is! num) return;
        _bridge.resolveToken((args[0] as num).toInt());
      },
    );
  }
}
