import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/reader_renderer_mode.dart';
import '../../../core/database/providers.dart';
import '../../../core/errors/user_facing_error.dart';
import '../../../core/services/device_capability_service.dart';
import '../../../core/services/screen_awake_service.dart';
import '../../../core/services/memory_pressure_service.dart';
import '../../../core/services/toast_service.dart';
import '../../../core/storage/app_storage.dart';
import '../../../core/url_launcher/url_launcher.dart';
import '../../../web/html_text.dart';
import '../../../web/reader_api.dart';
import '../../library/data/epub_parser.dart';
import '../../library/domain/book.dart';
import '../../library/domain/epub_toc.dart';
import '../../settings/presentation/widgets/reader_settings_section.dart';
import '../application/bookmark_notifier.dart';
import '../application/reader_settings_notifier.dart';
import '../data/book_session.dart';
import '../data/epub_webview_handler.dart';
import '../data/services/epub_stream_service.dart';
import '../data/services/volume_control_service.dart';
import '../domain/bookmark.dart';
import '../domain/bookmark_matching.dart';
import '../domain/reading_position.dart';
import '../domain/reader_settings.dart';
import 'page_turn/page_turn.dart';
import 'reader_style.dart';
import 'renderer/frame_renderer.dart';
import 'renderer/reader_renderer.dart';
import 'renderer/single_document_renderer.dart';
import 'toc_drawer.dart';
import 'widgets/bookmark_button.dart';
import 'widgets/bookmarks_drawer.dart';
import 'widgets/footnote_popup_overlay.dart';

part 'mixins/bookmark_mixin.dart';
part 'mixins/footnote_mixin.dart';
part 'mixins/link_handling_mixin.dart';
part 'mixins/page_navigation_mixin.dart';

/// 阅读器页。
class ReaderScreen extends ConsumerStatefulWidget {
  /// 从路由 `/read/:id` 传进来的 fileHash
  final String fileHash;

  const ReaderScreen({super.key, required this.fileHash});

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

/// 阅读器的编排层（UI 壳）。
///
/// 职责边界：
/// - 打开书、建 [BookSession]、选渲染层、把 `renderer.buildView()` 放进页面；
/// - 把渲染层上行事件翻译成界面行为（翻页/进度/抽屉/脚注/外链）；
/// - 管理阅读设置、音量键、生命周期和竖屏锁定。
///
/// **不做的事**：不直接执行 JS、不解析 XHTML、不计算分页几何 —— 这些都在
/// [ReaderRenderer] 的实现里。这样 Stage 2 换 iframe 渲染时本文件几乎不用改。
///
/// 数据流：
/// ```
/// /read/:id → _bootstrap → EpubParser + BookSession
///           → _createRenderer（全仓唯一读 ReaderRendererMode 的地方）
///           → renderer.buildView() → Stack
///           → renderer.state → 页码/进度/按钮可用性
/// 手势/音量键 → 4 个 mixin → renderer.goToPage / openChapter
/// JS 上行    → _rendererCallbacks → _handleTapZone / _goToChapter / ...
/// ```
///
/// 关键不变量：
/// - [isPaginationReady] 只读 `renderer.state`，不允许再造第二个闸门；
/// - 页码的唯一写者是 renderer 的 `onPageChanged`；
/// - 切章只走 `renderer.openChapter`，`initialData` 只在创建时生效一次；
/// - 旧渲染层在 `_retry` / `dispose` 必须显式释放，否则两个 WebView 会同时活着。
class _ReaderScreenState extends ConsumerState<ReaderScreen>
    with
        _PageNavigationMixin,
        _BookmarkMixin,
        _FootnoteMixin,
        _LinkHandlingMixin,
        WidgetsBindingObserver,
        // 翻页动画需要 Ticker。
        TickerProviderStateMixin {
  /// 一本书对应一个解析器实例。
  final EpubParser _parser = EpubParser();

  /// Rust 侧服务（开书 / 读文件 / 关书）
  final EpubStreamService _streamService = EpubStreamService();

  /// epub:// 请求的拦截器（把压缩包里的字节"流"给 WebView）
  late final EpubWebViewHandler _handler = EpubWebViewHandler(
    streamService: _streamService,
  );

  /// 渲染层实例。类型上提为契约接口：底层是单文档还是 iframe 对 UI 透明。
  ///
  /// 切章必须走 renderer.openChapter；initialData 只在创建时生效。
  ReaderRenderer? _renderer;

  EpubMeta? _meta;
  Book? _book;

  /// spine + 目录 + 锚点索引的会话对象。
  BookSession? _session;

  /// 这本书的绝对路径。
  String? _epubPath;

  String? _error;
  bool _loading = true;

  /// 是否正在切章（用于 AppBar 上的细进度条）
  bool _switching = false;

  // 页码状态（由 _PageNavigationMixin 借用）

  /// 当前章内的页（0-based）
  @override
  int currentPageInChapter = 0;

  /// 当前章一共多少页（由渲染层回报）
  @override
  int totalPagesInChapter = 1;

  /// 当前是 spine 里的第几章
  @override
  int currentSpineItemIndex = 0;

  /// 分页就绪：渲染层的权威状态。
  ///
  /// 这里不再维护一份 `_pageLoaded && _pageCountKnown`：两套闸门曾经在
  /// 「重排中 / 进章中」给出不同答案，导致翻页入口和进度写库各自判断。
  @override
  bool get isPaginationReady => _renderer?.state.value.isReady ?? false;

  /// 可读章节列表（跳过 linear == false 的脚注页由 _adjacentIndex 负责）
  @override
  List<SpineItem> get spineItems => _meta?.spine ?? const [];

  /// 后面还有可读章节吗
  @override
  bool get canGoNextChapter => _adjacentIndex(1) != null;

  /// 前面还有可读章节吗
  @override
  bool get canGoPreviousChapter => _adjacentIndex(-1) != null;

  /// 渲染层（mixin 通过它下发翻页/摘录/恢复；加载中或出错时为空）。
  @override
  ReaderRenderer? get renderer => _renderer;

  /// 当前视口命中的锚点 id → 目录高亮由 BookSession 解析。
  Set<TocItem> _activeTocItems = <TocItem>{};

  /// 目录抽屉的 Scaffold key（用来从代码里 openDrawer）。
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 目录抽屉的 State key：每次抽屉打开时滚到当前高亮项。
  final GlobalKey<TocDrawerState> _tocDrawerKey = GlobalKey<TocDrawerState>();

  /// WebView 内容区的 key。
  final GlobalKey _webViewKey = GlobalKey();

  /// 截图用的 RepaintBoundary key。
  final GlobalKey _repaintKey = GlobalKey();

  // 翻页动画 + 音量键

  /// 翻页动画策略。
  late PageTurnSession _pageTurnSession;

  /// 当前设置下要不要动画。
  bool _needPageTurnAnimation = true;

  /// 音量键事件订阅（只订阅一次）。
  StreamSubscription<String>? _volumeSubscription;

  /// 系统内存压力订阅（原生 onTrimMemory → 渲染层释放）。
  StreamSubscription<String>? _memorySub;

  /// 上一次的生命周期状态。
  AppLifecycleState _lastLifecycleState = AppLifecycleState.resumed;

  // FootnoteMixin / _LinkHandlingMixin 需要的依赖

  @override
  EpubWebViewHandler get footnoteHandler => _handler;

  @override
  ReaderThemePayload get footnoteTheme => _theme;

  @override
  String get footnoteEpubPath => _epubPath ?? '';

  @override
  String get footnoteFileHash => widget.fileHash;

  @override
  Rect toOverlayRect(Rect viewportRect) {
    final renderObject = _webViewKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      // WebView 视口左上角在屏幕上的位置（通常等于 AppBar 底边）
      return viewportRect.shift(renderObject.localToGlobal(Offset.zero));
    }
    return viewportRect;
  }

  @override
  BookSession? get linkSession => _session;

  /// 书签 mixin 需要的位置/章节数据源。
  @override
  BookSession? get bookmarkSession => _session;

  @override
  Set<TocItem> get bookmarkActiveTocItems => _activeTocItems;

  /// 跨章跳书签走这里。
  @override
  Future<void> openChapterAt(
    int index, {
    String anchor = 'top',
    double? restoreRatio,
  }) => _goToChapter(index, anchor: anchor, restoreRatio: restoreRatio);

  @override
  ReaderThemePayload get linkTheme => _theme;

  @override
  Future<void> openInternalLink(String url) => _handleInternalLink(url);

  @override
  void handleTapZone(double x, double y) =>
      _handleTapZone(x, y, MediaQuery.sizeOf(context).width);

  @override
  void showLinkToast(String message) => ToastService.showInfo(message);

  /// 状态栏是否「显眼」。
  bool _showControls = false;

  /// 当前下发给 WebView 的主题 + 排版配置。
  ReaderThemePayload _theme = kReaderLightTheme;

  /// 设置变化下发到 WebView 的防抖计时器（50ms）。
  Timer? _settingsDebounce;

  /// 状态栏文案的去抖计时器（和写库分开：UI 150ms，写库 300ms）。
  Timer? _progressTextTimer;

  /// 状态栏当前显示的文字。
  String _displayProgress = '';

  // 布局 / 分页 / 恢复位置

  /// 当前 WebView 可视区的「内容尺寸」（已经扣掉页边距）。
  double _safeWidth = 0;
  double _safeHeight = 0;

  /// 上一次参与布局的尺寸，用来判断是否需要重新下发配置。
  double _lastLayoutWidth = 0;
  double _lastLayoutHeight = 0;

  /// 阅读区页边距（用户留白 + 系统安全区）。
  double _padTop = 24;
  double _padLeft = 20;
  double _padRight = 20;
  double _padBottom = 40;

  /// 重排期间暂停「进度写库」。
  bool _suppressProgressSave = false;

  @override
  void initState() {
    // 阅读页常亮：进入即申请，退出/切后台归还，避免全局常亮。
    unawaited(ScreenAwakeService.setKeepScreenOn(true));
    MemoryPressureService.ensureInitialized();
    _memorySub = MemoryPressureService.stream.listen((level) {
      _renderer?.releaseMemory(level);
    });
    super.initState();
    // 注册生命周期回调。
    WidgetsBinding.instance.addObserver(this);

    // 首帧就用用户上次的设置 —— 设置是同步可读的（main() 已注入 prefs），所以不会出现「先白底黑字，再闪成米黄」。
    _theme = _themeFromSettings(ref.read(readerSettingsProvider));

    // 动画策略 + 音量键
    _pageTurnSession = (!kIsWeb && Platform.isAndroid)
        ? AndroidPageTurnSession(
            vsync: this,
            duration: const Duration(milliseconds: 260),
          )
        : NoopPageTurnSession();
    _needPageTurnAnimation = ref
        .read(readerSettingsProvider)
        .pageAnimation
        .enabled;
    // 此时 Scaffold 还没建好，setupVolumeControl 内部会把「抽屉未开」当默认值
    setupVolumeControl();

    _bootstrap();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 左右刘海不要压住正文；
    final settings = ref.read(readerSettingsProvider);
    _theme = _themeFromSettings(settings);
    _applyMarginsToLocalState(settings, MediaQuery.paddingOf(context));
  }

  @override
  void dispose() {
    unawaited(ScreenAwakeService.setKeepScreenOn(false));
    _memorySub?.cancel();
    WidgetsBinding.instance.removeObserver(this);

    // 音量键必须「还回去」。
    unawaited(_volumeSubscription?.cancel() ?? Future<void>.value());
    _volumeSubscription = null;
    unawaited(VolumeControlService.disableInterception());
    _pageTurnSession.dispose();

    // 弹窗还开着就退出阅读页时，必须同步移除 OverlayEntry。
    disposeFootnoteOverlay();

    // 顺序很重要 —— 先保存，再释放。
    final session = _session;
    if (session != null) {
      unawaited(session.flushProgress());
      session.dispose();
    }

    _settingsDebounce?.cancel();
    _progressTextTimer?.cancel();

    // 渲染层必须早于 _streamService 释放：它可能正挂在 readFileFromEpub 上。
    // 它内部会 detach 桥（把等待中的 token 以错误结束），所以这里不再重复 detach。
    final renderer = _renderer;
    _renderer = null;
    if (renderer != null) unawaited(renderer.dispose());

    // 必须关：解析器握着 zip 的文件句柄和整本书的索引。
    _parser.close();
    // 一定要调，否则 Rust 里的中央目录缓存永远不释放。
    _streamService.dispose();
    super.dispose();
  }

  /// App 生命周期变化。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        final session = _session;
        if (session != null) {
          // 这里能 await（不是 dispose），是三层保护里最可靠的一层。
          unawaited(session.flushProgress());
        }
        // 插件没有暴露 setRendererPriorityPolicy，退而求其次：
        // 低端机切后台即释放空闲帧，减少后台渲染进程的存活压力。
        if (DeviceCapabilityService.isLowRam) {
          _renderer?.releaseMemory('app_paused');
        }
        unawaited(ScreenAwakeService.setKeepScreenOn(false));
      case AppLifecycleState.resumed:
        unawaited(ScreenAwakeService.setKeepScreenOn(true));
      case AppLifecycleState.hidden:
        break;
    }

    _lastLifecycleState = state;
    // 切前后台都要重算一次「该不该拦音量键」：切到后台必须立刻归还，否则其它 App 的音量键会被我们吃掉。
    setupVolumeControl();
  }

  // 启动链路：hash → Book → 绝对路径 → Rust 建索引 → 解析骨架 → 首章

  Future<void> _bootstrap() async {
    // 注意：这里不先 setState。
    try {
      // ① 从数据库按 fileHash 取书
      final book = await ref
          .read(bookRepositoryProvider)
          .getBookByHash(widget.fileHash);

      if (book == null) {
        throw StateError('数据库里找不到这本书：${widget.fileHash}');
      }

      // ② filePath 存的是相对 documentsPath 的路径，做文件 I/O 时必须在这里拼一次前缀 —— 且只在这里拼一次。
      final relative = book.filePath;
      if (relative == null || relative.isEmpty) {
        throw StateError('这本书没有本地文件路径');
      }
      final epubPath = '${AppStorage.documentsPath}$relative';

      if (!File(epubPath).existsSync()) {
        throw StateError('文件不见了：$epubPath');
      }

      await _streamService.openBook(epubPath);
      _epubPath = epubPath;

      // ④ 解析 epub 骨架（Dart + archive：拿 spine / 元信息）。
      final meta = await _parser.open(epubPath);

      // 必须先把 meta 存进字段，再去读首章：_readChapterViaRust 要用 meta.spine[i].href 定位条目，_buildChapterHtml 要用 meta.direction 决定 RTL。
      _meta = meta;

      if (meta.spine.isEmpty) {
        throw StateError('这本书里没有可读的章节');
      }

      // 把 spine + 目录 + 锚点索引装进会话对象。
      final repository = ref.read(bookRepositoryProvider);
      _session = BookSession(
        book: book,
        meta: meta,
        persistProgress:
            ({
              required int bookId,
              required int currentChapterIndex,
              required double progress,
              required double? scrollPosition,
            }) => repository.updateProgress(
              bookId: bookId,
              currentChapterIndex: currentChapterIndex,
              progress: progress,
              scrollPosition: scrollPosition,
            ),
      );

      final startIndex = _session!.initialChapterIndex;

      // 渲染层接管：解压正文 / 注入样式 / 建视图 / 注册事件都在它内部。
      final renderer = _createRenderer(meta: meta, startIndex: startIndex);

      // 单文档实现要预解压首章，让 buildView 的 initialData 有内容不闪白；
      // FrameRenderer 用 iframe src 按需加载，没有这个附加能力（不在契约里）。
      if (renderer is SingleDocumentRenderer) {
        await renderer.prepareChapter(startIndex);
      }

      if (!mounted) {
        unawaited(renderer.dispose());
        return;
      }

      setState(() {
        _book = book;
        _meta = meta;
        _renderer = renderer;
        currentSpineItemIndex = startIndex;
        currentPageInChapter = 0;
        totalPagesInChapter = 1;
        _loading = false;
      });

      // 加载完成后才允许拦截音量键（_bootstrap 期间 _loading == true）
      setupVolumeControl();

      // ⑥ 顺手把总章数回填到数据库。
      await _backfillTotalChapters(book, meta.spine.length);
    } catch (e) {
      if (!mounted) return;
      // 技术细节进日志，界面只显示"用户能做什么"
      debugPrint('[reader] 打开失败：$e');
      setState(() {
        _error = describeError(e).message;
        _loading = false;
      });
      // 出错时绝不能还占着音量键
      setupVolumeControl();
    }
  }

  /// 选择渲染层实现 —— 全仓**唯一**读取 [ReaderRendererMode] 的地方。
  ///
  /// Stage 0 只把决策点接进启动路径（此前该类全仓 0 import，`resolveFor` 从不执行）。
  /// Stage 2 起在此返回 `FrameRenderer`（由 `--dart-define=CATNAP_FRAME_RENDERER=true` 开启）。
  /// RTL 书恒走旧层（`forceLegacyFor`）。
  ReaderRenderer _createRenderer({
    required EpubMeta meta,
    required int startIndex,
  }) {
    final isRtl = meta.direction == 1;
    final framed = ReaderRendererMode.resolveFor(isRtl: isRtl);
    debugPrint(
      '[renderer] mode framed=$framed isRtl=$isRtl '
      'lowRam=${DeviceCapabilityService.isLowRam} '
      'carousel=${!DeviceCapabilityService.isLowRam}',
    );

    if (framed) {
      return FrameRenderer(
        epubPath: _epubPath!,
        fileHash: widget.fileHash,
        session: _session!,
        streamService: _streamService,
        callbacks: _rendererCallbacks(),
        initialTheme: _theme,
        initialChapterIndex: startIndex,
        initialRestoreRatio: _session!.initialScrollRatio,
        // 低端机少装帧：单帧比"装三帧再释放"更能压住 EGL/native 峰值。
        carousel: !DeviceCapabilityService.isLowRam,
      );
    }

    return SingleDocumentRenderer(
      epubPath: _epubPath!,
      fileHash: widget.fileHash,
      session: _session!,
      streamService: _streamService,
      callbacks: _rendererCallbacks(),
      initialTheme: _theme,
      initialChapterIndex: startIndex,
      initialRestoreRatio: _session!.initialScrollRatio,
    );
  }

  /// 重试：从错误态回到加载态，再重新跑一遍启动链路。
  void _retry() {
    // 旧渲染层必须先释放，否则 _bootstrap 会再建一个 WebView，两个同时活着。
    final previous = _renderer;
    _renderer = null;
    if (previous != null) unawaited(previous.dispose());

    setState(() {
      _loading = true;
      _error = null;
      // 重置布局记忆：尺寸没变的话 LayoutBuilder 不会重新触发下发，
      // 新渲染层就会一直拿不到视口 → 分页永远走兜底单页。
      _lastLayoutWidth = 0;
      _lastLayoutHeight = 0;
    });
    _bootstrap();
  }

  /// 回填总章数。
  Future<void> _backfillTotalChapters(Book book, int totalChapters) async {
    if (book.totalChapters == totalChapters) return;
    try {
      await ref
          .read(bookRepositoryProvider)
          .updateMetadata(
            bookId: book.id,
            totalChapters: totalChapters,
            epubVersion: _meta?.epubVersion,
          );
    } catch (e) {
      debugPrint('回填总章数失败（不影响阅读）：$e');
    }
  }

  // 翻章

  /// 找相邻的可读章节。
  int? _adjacentIndex(int step) {
    final meta = _meta;
    if (meta == null) return null;

    var i = currentSpineItemIndex + step;
    while (i >= 0 && i < meta.spine.length) {
      if (meta.spine[i].linear) return i;
      i += step;
    }
    return null;
  }

  Future<void> _goPrevious() async {
    final target = _adjacentIndex(-1);
    if (target == null) {
      ToastService.showInfo('已经是第一章了');
      return;
    }
    await _goToChapter(target);
  }

  Future<void> _goNext() async {
    final target = _adjacentIndex(1);
    if (target == null) {
      ToastService.showInfo('已经是最后一章了');
      return;
    }
    await _goToChapter(target);
  }

  /// 切到指定章节。
  Future<void> _goToChapter(
    int index, {
    int targetPage = 0,
    String anchor = 'top',
    double? restoreRatio,
  }) async {
    final meta = _meta;
    if (meta == null) return;
    if (index < 0 || index >= meta.spine.length) return;

    _progressTextTimer?.cancel();
    _session?.updateActiveAnchors(const []);

    setState(() {
      currentSpineItemIndex = index;
      // 新章节从第 1 页开始；
      currentPageInChapter = 0;
      totalPagesInChapter = 1;
      _activeTocItems = <TocItem>{};
      _displayProgress = '';
      _switching = true;
    });

    final renderer = _renderer;
    if (renderer == null) {
      setState(() => _switching = false);
      return;
    }

    try {
      // 解压 / 注入样式 / loadData / 等就绪 / 定位，全部在渲染层内部完成。
      // targetPage == -1 表示「上一章最后一页」，由渲染层在拿到页数后换算。
      await renderer.openChapter(
        ChapterTarget(
          chapterIndex: index,
          anchor: anchor,
          targetPage: targetPage,
          restoreRatio: restoreRatio,
        ),
      );
      if (!mounted) return;

      _refreshActiveTocItems();
      // 进度必须在 openChapter 之后存：渲染层的同步前置段已把章节号切成新章，
      // 现在读到的镜像才是「新章第 0 页」，早存会写回上一章的页码。
      saveProgressDebounced();
    } catch (e) {
      debugPrint('[reader] 切章失败（#$index）：$e');
      if (mounted) {
        ToastService.showError('这一章打不开：${userMessageFor(e)}');
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  // 跨章节翻页（由 _PageNavigationMixin 调用）

  /// 跳到下一章的第 0 页
  @override
  Future<void> nextSpineItem() async {
    final target = _adjacentIndex(1);
    if (target == null) {
      showToast('已经是最后一章了');
      return;
    }
    await _goToChapter(target, targetPage: 0);
  }

  /// 跳到上一章的最后一页（不是第一页！
  @override
  Future<void> previousSpineItem() async {
    final target = _adjacentIndex(-1);
    if (target == null) {
      showToast('已经是第一章了');
      return;
    }
    await _goToChapter(target, targetPage: -1);
  }

  @override
  void showToast(String message) => ToastService.showInfo(message);

  // 目录跳转与高亮

  /// 跳到第 [index] 章，[anchor] 是章内锚点（默认章首）。
  Future<void> _navigateToSpineItem(int index, [String anchor = 'top']) async {
    if (!mounted) return;
    await _goToChapter(index, anchor: anchor);
  }

  /// 用户点了目录项的入口：先判空、再映射、最后才导航。
  Future<void> _navigateToTocItem(TocItem item) async {
    final session = _session;
    if (session == null) return;

    final index = session.findSpineIndexForTocItem(item);
    if (index == null) {
      // 明确告诉用户「这条点不动」，别静默失败
      ToastService.showInfo('这一章不在正文里');
      debugPrint('[toc] "${item.label}" href=${item.href} 在 spine 里找不到');
      return;
    }

    // anchor 取「下钻后第一个有效节点」的锚点，而不是 item.href.anchor —— 因为 item 自己可能没有 href（纯分组节点）。
    final target = item.firstNavigable();
    if (target == null) return;
    await _navigateToSpineItem(index, target.href.anchor);
  }

  /// 点抽屉顶部的书籍信息区 → 回全书第一页
  Future<void> _navigateToFirstPage() => _navigateToSpineItem(0, 'top');

  /// 渲染层上报「当前可见锚点」→ 更新 BookSession → 重算高亮。
  ///
  /// 切章期旧文档的迟到事件已由渲染层挡掉（页数未上报前不转发），这里不再重复判断。
  void _handleScrollAnchors(List<String> anchorIds) {
    if (!mounted) return;

    final session = _session;
    if (session == null) return;

    session.updateActiveAnchors(anchorIds);
    _refreshActiveTocItems();
  }

  /// 用 BookSession 的索引重算当前高亮（含兜底项）。
  void _refreshActiveTocItems() {
    if (!mounted) return;
    final session = _session;
    if (session == null) return;

    final next = session.resolveActiveItems(currentSpineItemIndex);
    if (_setEquals(next, _activeTocItems)) return;
    setState(() => _activeTocItems = next);
  }

  static bool _setEquals(Set<TocItem> a, Set<TocItem> b) {
    if (a.length != b.length) return false;
    for (final item in a) {
      if (!b.contains(item)) return false;
    }
    return true;
  }

  // 渲染层回调
  //
  // 渲染层只把 JS 事件**原样**转发上来；动画期丢弃、空脚注不弹、链接降级、
  // 滑动阈值、左右分区这些**业务判定全部留在这里** —— 它们依赖 UI 状态
  // （_pageTurnSession / _showControls / 链接策略），塞进渲染层就等于把 UI 逻辑漏下去。

  ReaderRendererCallbacks _rendererCallbacks() {
    return ReaderRendererCallbacks(
      // ① 页数 / 当前页变化（jumpToPage、用户滑动、滚动监听都会走这里）
      //    沿用旧实现：不在这里 setState，交给 150ms 去抖的进度文案刷新，
      //    否则快速翻页时每一页都会触发整树重建。
      onPaginationChanged: (page, total) {
        if (!mounted) return;
        totalPagesInChapter = total;
        currentPageInChapter = page;
        updateProgressDebounced();
        saveProgressDebounced();
      },

      // ② 视口命中的目录锚点 → 交给 BookSession 映射高亮
      onScrollAnchors: _handleScrollAnchors,

      // ③ 点空白处：左 30% 上一页 / 右 30% 下一页 / 中间呼出工具栏
      onTap: (x, y) {
        if (!mounted) return;
        _handleTapZone(x, y, MediaQuery.sizeOf(context).width);
      },

      // ④ 点到了链接
      onLinkTap: (url, x, y) {
        if (!mounted) return;
        // 动画期间的链接点击直接忽略：那时页面正在滑，点到的可能是过渡内容
        if (_pageTurnSession.isAnimating) return;
        // 策略说「不处理」→ 退化成普通点击（按左右分区翻页）
        if (!shouldHandleLinkTap(url)) {
          debugPrint('[bridge] 链接按策略降级为普通点击：$url');
          _handleTapZone(x, y, MediaQuery.sizeOf(context).width);
          return;
        }
        _fireAndForget(handleLinkTap(url, x, y), '处理链接');
      },

      // ⑤ 点到了脚注
      onFootnoteTap: (html, left, top, width, height, baseUrl) {
        if (!mounted) return;
        // 翻页动画期间 DOM 处于过渡态，此时弹出的脚注位置会漂
        if (_pageTurnSession.isAnimating) return;
        // 空内容（比如只提取到一个 ↩ 回跳箭头）不值得弹一个空卡片
        if (htmlToPlainText(html).trim().isEmpty) {
          ToastService.showInfo('这条脚注没有内容');
          return;
        }
        final rect = Rect.fromLTWH(left, top, width, height);
        debugPrint('[bridge] 脚注：${html.length} 字符，rect=$rect，base=$baseUrl');
        handleFootnoteTap(html, rect, baseUrl);
      },

      // ⑥ 长按图片（当前只记日志，后续可接「查看原图」）
      onImageLongPress: (src, x, y, width, height) {
        debugPrint('[bridge] 长按图片：$src，rect=${Rect.fromLTWH(x, y, width, height)}');
      },

      // ⑦ 横滑：负速度 = 向左甩 = 下一页
      onSwipe: (velocity) {
        if (!mounted) return;
        if (_showControls) return;
        // RTL 时「左滑」是回上一页
        final isRtl = _meta?.direction == 1;
        if (velocity < -200) {
          _fireAndForget(_performPageTurn(!isRtl), '滑动翻页');
        } else if (velocity > 200) {
          _fireAndForget(_performPageTurn(isRtl), '滑动翻页');
        }
      },

      // ⑧ 视口变化（转屏 / 分屏 / 折叠屏）→ 按当前尺寸重排
      onViewportResize: () {
        if (_safeWidth > 0 && _safeHeight > 0) {
          _fireAndForget(_onViewportChanged(_safeWidth, _safeHeight), '视口变化重排');
        }
      },
    );
  }
  /// 角落点击：左 30% 上一页 / 右 30% 下一页 / 中间呼出工具栏。
  void _handleTapZone(double x, double y, double screenWidth) {
    if (screenWidth <= 0 || !mounted) return;
    final ratio = x / screenWidth;

    if (_showControls) {
      setState(() => _showControls = false);
      return;
    }

    // RTL（从右往左阅读）时左右语义互换：左边是「下一页」
    final isRtl = _meta?.direction == 1;
    final leftMeansNext = isRtl;

    if (ratio < 0.3) {
      _fireAndForget(_performPageTurn(leftMeansNext), '左侧翻页');
    } else if (ratio > 0.7) {
      _fireAndForget(_performPageTurn(!leftMeansNext), '右侧翻页');
    } else {
      setState(() => _showControls = true);
    }
  }

  // 翻页动画

  /// 所有翻页的唯一入口（点击 / 滑动 / 音量键都走这里）。
  Future<void> _performPageTurn(bool isNext) async {
    if (!mounted) return;
    if (!canPerformPageTurn(isNext)) return;

    await _pageTurnSession.perform(
      needAnimation: _needPageTurnAnimation,
      isNext: isNext,
      // 本项目的分页永远是横向多列；
      isVertical: false,
      isRtl: _meta?.direction == 1,
      takeScreenshot: _takeScreenshot,
      onPerformPageTurn: (next) => handlePageTurn(next),
      setState: (fn) {
        if (mounted) setState(fn);
      },
      isMounted: () => mounted,
    );
  }

  /// 给当前页拍一张位图。
  Future<ui.Image?> _takeScreenshot() async {
    final renderObject = _repaintKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return null;

    // 按设备像素比自适应，但封顶 3.0：1080×2400 屏上 3x 位图约 93MB，再高只会更危险。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final ratio = dpr.clamp(1.5, 3.0).toDouble();

    try {
      return await renderObject.toImage(pixelRatio: ratio);
    } catch (e) {
      debugPrint('[PageTurn] toImage 失败：$e');
      return null;
    }
  }

  /// 把位图画成 widget（截图层的背景 + 阴影）。
  Widget _buildScreenshotContainer(ui.Image? screenshot) {
    final surface = readerColorFromHex(_theme.surfaceColor);
    return Container(
      color: surface,
      alignment: Alignment.center,
      child: DecoratedBox(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              // 两层纸之间的阴影，让「翻过去」有层次感
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 22,
            ),
          ],
        ),
        child: screenshot == null
            // 截图还没就位：用纸色兜底，绝不露白
            ? ColoredBox(color: surface)
            : RawImage(image: screenshot, fit: BoxFit.cover),
      ),
    );
  }

  // 音量键翻页

  /// 根据「设置 + 抽屉 + 弹窗 + 前后台」决定要不要拦截音量键。
  void setupVolumeControl() {
    if (!mounted) return;

    final settings = ref.read(readerSettingsProvider);
    final drawerOpen = _scaffoldKey.currentState?.isDrawerOpen ?? false;
    final endDrawerOpen = _scaffoldKey.currentState?.isEndDrawerOpen ?? false;
    final foreground = _lastLifecycleState == AppLifecycleState.resumed;

    // 注意：脚注弹窗打开时仍然拦截 —— 那时音量键的语义变成 「先关弹窗」（见 _onVolumeKey）。
    final shouldIntercept =
        settings.volumeKeyTurnsPage &&
        !drawerOpen &&
        !endDrawerOpen &&
        foreground &&
        !_loading &&
        _error == null;

    if (shouldIntercept) {
      // 先 listen 再 enable：反过来会有一个「事件已经能发、但没人收」的窗口
      _volumeSubscription ??= VolumeControlService.volumeKeyEvents.listen(
        _onVolumeKey,
        onError: (Object error) {
          debugPrint('[volume] 事件流错误：$error');
        },
      );
      unawaited(VolumeControlService.enableInterception());
    } else {
      unawaited(VolumeControlService.disableInterception());
    }
  }

  void _onVolumeKey(String event) {
    if (!mounted) return;

    // 弹窗开着时，音量键先用来关弹窗（否则弹窗会飘在错误的位置）
    if (footnoteOverlayOpen) {
      unawaited(removeFootnoteOverlay());
      return;
    }

    // 订阅回调里再查一次设置：用户可能在订阅期间把开关关了
    if (!ref.read(readerSettingsProvider).volumeKeyTurnsPage) return;

    // 翻页动画正在进行时忽略，避免连按把状态打乱
    if (_pageTurnSession.isAnimating) return;

    if (event == 'up') {
      _fireAndForget(_performPageTurn(false), '音量键上一页');
    } else if (event == 'down') {
      _fireAndForget(_performPageTurn(true), '音量键下一页');
    }
  }

  /// 书内链接：从 `epub://.../book/<hash>/<path>#<anchor>` 解析出目标章节。
  Future<void> _handleInternalLink(String url) async {
    final session = _session;
    if (session == null) return;

    // 统一交给 BookSession：完整虚拟 URL / 相对路径都能映射到 spine。
    final index = session.findSpineIndexByUrl(url);
    if (index == null) {
      debugPrint('[bridge] 链接指向的内容不在 spine 里：$url');
      ToastService.showInfo('链接指向的内容不在正文里');
      return;
    }

    var anchor = Uri.tryParse(url)?.fragment ?? '';
    if (anchor.isEmpty) anchor = 'top';
    try {
      anchor = Uri.decodeComponent(anchor);
    } on ArgumentError {
      // 已经解码过 / 非法转义：保持原样
    }

    debugPrint('[bridge] 书内链接 → 第 ${index + 1} 章#$anchor');
    await _navigateToSpineItem(index, anchor);
  }

  // 主题 + 分页配置

  /// 下发主题/排版配置，并让 Flutter 容器跟着变。
  ///
  /// 几何尺寸由渲染层在 updateLayout 里拿，不再由 UI 合并进载荷 ——
  /// 两处都写 safeWidth 时，谁后到谁生效，重排就会抖。
  Future<void> _pushTheme(ReaderThemePayload theme) async {
    final renderer = _renderer;
    if (renderer != null) {
      try {
        await renderer.updateTheme(theme);
      } catch (e) {
        // 桥在动作中途 detach（退出阅读器）会走到这里。
        debugPrint("[renderer] 下发主题失败（保留旧主题）：$e");
      }
    }
    if (!mounted) return;
    setState(() => _theme = theme);
  }

  /// 尺寸变化（转屏 / 分屏 / 折叠屏 / 首次布局）→ 交给渲染层重排。
  ///
  /// 比例恢复、页码闸门、进度暂停全部在渲染层内部完成（它在恢复完成后才发 isReady）。
  /// UI 这边再算一次就会与它落在相邻页，表现为「转屏后跳了一页」。
  Future<void> _onViewportChanged(double safeWidth, double safeHeight) async {
    if (safeWidth <= 0 || safeHeight <= 0) return;
    await _renderer?.updateLayout(
      ReaderLayout(
        safeWidth: safeWidth,
        safeHeight: safeHeight,
        padTop: _padTop,
        padLeft: _padLeft,
      ),
    );
  }

  /// 日间 ↔ 夜间。
  void _toggleTheme() {
    final settings = ref.read(readerSettingsProvider);
    final next = settings.preset == ReaderThemePreset.night
        ? ReaderThemePreset.standard
        : ReaderThemePreset.night;
    _fireAndForget(
      ref.read(readerSettingsProvider.notifier).setThemeIndex(next.index),
      '切换主题',
    );
  }

  /// 发起一个「调用方不等」的异步动作，但把异常收进日志。
  void _fireAndForget(Future<void> future, String label) {
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        debugPrint('[bridge] $label 失败（已忽略）：$error');
      },
    );
  }

  /// 状态栏文字刷新（150ms 去抖）。
  void updateProgressDebounced() {
    _progressTextTimer?.cancel();
    _progressTextTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      final text = '第 ${currentPageInChapter + 1}/$totalPagesInChapter 页';
      if (text != _displayProgress) {
        setState(() => _displayProgress = text);
      }
    });
  }

  /// 请求保存进度（防抖交给 [BookSession]）。
  @override
  void saveProgressDebounced() {
    // 重排的中间页码不算数，等 _applySettings 收尾再存。
    if (_suppressProgressSave) return;
    // 分页未就绪时页数是占位的 1：写进去会把「上一次的真实位置」覆盖成章首。
    if (!isPaginationReady) return;

    _session?.saveProgress(
      currentChapterIndex: currentSpineItemIndex,
      currentPageInChapter: currentPageInChapter,
      totalPagesInChapter: totalPagesInChapter,
    );
  }

  // 设置 → 样式（着色 / 字号 / 边距）

  /// 把设置翻译成下发给 JS 的排版载荷。
  ReaderThemePayload _themeFromSettings(ReaderSettings settings) {
    final preset = settings.preset;
    return ReaderThemePayload(
      surfaceColor: preset.surfaceHex,
      textColor: preset.onSurfaceHex,
      fontSize: kReaderBaseFontSize,
      zoom: settings.zoom,
      // 排版细节直接并进同一次下发 —— 颜色/字号/行距一起改时，浏览器只重排一次（拆成两次会闪）。
      lineHeight: settings.lineHeight,
      paragraphSpacing: settings.paragraphSpacing,
      textIndent: settings.textIndent,
      textAlign: settings.textAlign.cssValue,
      fontFamily: settings.fontFamily.cssStack,
      // 尺寸在真正下发时才合并（见 _pushTheme）：这里给 0 会被 copyWith 覆盖，避免把布局真相复制两份。
    );
  }

  /// 把设置里的边距同步到本地字段（LayoutBuilder 用它算 safe 尺寸）。
  void _applyMarginsToLocalState(ReaderSettings settings, EdgeInsets safe) {
    _padTop = settings.marginTop;
    _padBottom = math.max(settings.marginBottom, safe.bottom);
    _padLeft = math.max(settings.marginLeft, safe.left);
    _padRight = math.max(settings.marginRight, safe.right);
  }

  /// 设置变了：防抖 50ms 后下发。
  void _onSettingsChanged(ReaderSettings settings) {
    _settingsDebounce?.cancel();
    _settingsDebounce = Timer(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      _fireAndForget(_applySettings(settings), '应用阅读设置');
    });
  }

  /// 真正把设置作用到 WebView。
  Future<void> _applySettings(ReaderSettings settings) async {
    final safe = MediaQuery.paddingOf(context);

    final nextPadTop = settings.marginTop;
    final nextPadBottom = math.max(settings.marginBottom, safe.bottom);
    final nextPadLeft = math.max(settings.marginLeft, safe.left);
    final nextPadRight = math.max(settings.marginRight, safe.right);

    final layoutChanged =
        nextPadTop != _padTop ||
        nextPadBottom != _padBottom ||
        nextPadLeft != _padLeft ||
        nextPadRight != _padRight;

    // ① 先记下「旧布局下读到整章的百分之几」。
    final oldRatio = totalPagesInChapter > 1
        ? currentPageInChapter / totalPagesInChapter
        : 0.0;

    final nextTheme = _themeFromSettings(settings);
    final zoomChanged = settings.zoom != _theme.zoom;
    // 行距/段距/缩进/对齐/字体都会改变「一页装多少字」，只换主题色不会 —— 这里分开判断，避免换色时多跳一次位置。
    final typographyChanged =
        nextTheme.lineHeight != _theme.lineHeight ||
        nextTheme.paragraphSpacing != _theme.paragraphSpacing ||
        nextTheme.textIndent != _theme.textIndent ||
        nextTheme.textAlign != _theme.textAlign ||
        nextTheme.fontFamily != _theme.fontFamily;
    setState(() {
      _applyMarginsToLocalState(settings, safe);
      _theme = nextTheme;
    });

    // ② 边距变了 → LayoutBuilder 会算出新的 safe 尺寸，下一帧的 _onViewportChanged 负责「下发 + 按比例恢复」。
    if (layoutChanged) return;

    // ③ 只有颜色 / 字号变了：布局尺寸没变，但字号会改变页数。
    _suppressProgressSave = true;
    try {
      await _pushTheme(nextTheme);

      if (!mounted) return;
      // 字号/行距/字体改变的是「一页装多少字」，页面已经按新排版重排过，
      // 所以必须由 UI 显式按键前比例回位 —— 渲染层的 updateTheme 只发不恢复。
      if (oldRatio > 0 && (zoomChanged || typographyChanged)) {
        await _renderer?.restoreScrollRatio(oldRatio);
      }
    } finally {
      _suppressProgressSave = false;
      if (mounted) saveProgressDebounced();
    }
  }

  /// 阅读器内的「样式面板」。
  Future<void> _showReaderStyleSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final settings = ref.watch(readerSettingsProvider);
          final notifier = ref.read(readerSettingsProvider.notifier);
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 24),
              child: ReaderSettingsSection(
                settings: settings,
                onZoomChanged: notifier.setZoom,
                onMarginsChanged: notifier.setMargins,
                onThemeChanged: notifier.setThemeIndex,
                onLineHeightChanged: notifier.setLineHeight,
                onParagraphSpacingChanged: notifier.setParagraphSpacing,
                onTextIndentChanged: notifier.setTextIndent,
                onTextAlignChanged: (value) {
                  notifier.setTextAlign(value);
                  notifier.flush();
                },
                onFontFamilyChanged: (value) {
                  notifier.setFontFamily(value);
                  notifier.flush();
                },
                onInteractionEnd: notifier.flush,
              ),
            ),
          );
        },
      ),
    );

    // 面板关掉时再补一次：万一最后一次写入还排在节流计时器里。
    if (!mounted) return;
    await ref.read(readerSettingsProvider.notifier).flush();
  }

  // UI

  @override
  Widget build(BuildContext context) {
    // `ref.listen` 必须写在 build 里（Riverpod 规定），不能写进 initState。
    ref.listen<ReaderSettings>(readerSettingsProvider, (previous, next) {
      if (previous == next) return;
      // 链接策略只在「点击那一刻」被读取，改它不需要重排 WebView。
      if (previous != null &&
          previous.copyWith(
                linkHandling: next.linkHandling,
                handleIntraLink: next.handleIntraLink,
                pageAnimation: next.pageAnimation,
                volumeKeyTurnsPage: next.volumeKeyTurnsPage,
              ) ==
              next) {
        return;
      }
      _onSettingsChanged(next);
    });

    // 动画开关要「立刻生效」，且只在这一个字段变化时重建。
    ref.listen<ReaderPageAnimation>(
      readerSettingsProvider.select((s) => s.pageAnimation),
      (previous, next) {
        if (previous == next) return;
        if (!mounted) return;
        setState(() => _needPageTurnAnimation = next.enabled);
      },
    );

    // 音量键开关同理：改了立刻重新计算「该不该拦截」
    ref.listen<bool>(
      readerSettingsProvider.select((s) => s.volumeKeyTurnsPage),
      (previous, next) {
        if (previous == next) return;
        setupVolumeControl();
      },
    );

    if (_loading) {
      return Scaffold(
        backgroundColor: kReaderPaperColor,
        appBar: AppBar(
          backgroundColor: kReaderPaperColor,
          surfaceTintColor: Colors.transparent,
          title: const Text('正在打开…'),
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_error != null) {
      return _buildError();
    }

    final meta = _meta!;
    final book = _book!;
    final session = _session;

    // 书签列表。
    final bookmarks =
        ref.watch(bookmarkListProvider(widget.fileHash)).valueOrNull ??
        const <Bookmark>[];
    final currentBookmark = bookmarkNearCurrentPosition(bookmarks);

    // 主题颜色：Flutter 容器和网页用同一份 hex，切换时不会闪边
    final surface = readerColorFromHex(_theme.surfaceColor);
    final ink = readerColorFromHex(_theme.textColor, fallback: kReaderInkColor);
    final isNight =
        _theme.surfaceColor.toLowerCase() ==
        kReaderNightSurfaceHex.toLowerCase();

    // 控制栏 / 状态栏标题：优先跟随目录里的当前条目，没有高亮时退回「书名 · 第 N 章」。
    final activeLabel = _activeTocItems.isEmpty
        ? null
        : _activeTocItems.first.label;
    final title = (activeLabel != null && activeLabel.trim().isNotEmpty)
        ? activeLabel
        : '${book.title} · 第 ${currentSpineItemIndex + 1} 章';

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: surface,
      onDrawerChanged: (isOpened) {
        if (isOpened) {
          // 每次打开都滚到当前高亮项（State 不销毁，不能只靠 initState）
          _tocDrawerKey.currentState?.scrollToActive();
        }
        // 抽屉打开时不该拦截音量键（用户可能想调音量/翻目录）
        setupVolumeControl();
      },
      // 书签抽屉从右侧出，和目录互不打扰。
      onEndDrawerChanged: (isOpened) => setupVolumeControl(),
      drawer: session == null
          ? null
          : TocDrawer(
              key: _tocDrawerKey,
              book: session.book,
              toc: session.toc,
              activeItems: _activeTocItems,
              bookmarkCount: bookmarks.length,
              onOpenBookmarks: () {
                // 目录抽屉要先把关闭动画走完，Scaffold 才允许开另一侧抽屉
                Future<void>.delayed(const Duration(milliseconds: 320), () {
                  if (mounted) _scaffoldKey.currentState?.openEndDrawer();
                });
              },
              onItemSelected: (item) {
                _fireAndForget(_navigateToTocItem(item), '目录跳转');
              },
              onCoverTap: () {
                _fireAndForget(_navigateToFirstPage(), '回到第一页');
              },
            ),
      endDrawer: session == null
          ? null
          : BookmarksDrawer(
              fileHash: widget.fileHash,
              onJumpTo: (bookmark) {
                _fireAndForget(jumpToBookmark(bookmark), '书签跳转');
              },
            ),
      appBar: AppBar(
        // 阅读页的 AppBar 与纸张同色，避免「白条 + 米色正文」的割裂感
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ink,
        elevation: 0,
        titleSpacing: 0,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
        ),
        actions: [
          if (_switching)
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          // 加/取消书签（实心 = 当前位置已有书签）。
          BookmarkButton(
            isBookmarked: currentBookmark != null,
            color: ink,
            onPressed: !isPaginationReady
                ? null
                : () => _fireAndForget(
                    toggleBookmarkAtCurrentPosition(currentBookmark),
                    '切换书签',
                  ),
          ),
          // 目录入口（也可以从屏幕左边缘滑出）
          IconButton(
            tooltip: '目录',
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
            icon: const Icon(Icons.list_alt_outlined),
            color: ink,
          ),
          // 阅读样式面板（字号 / 边距 / 主题）。
          IconButton(
            tooltip: '阅读样式',
            onPressed: _showReaderStyleSheet,
            icon: const Icon(Icons.text_fields),
            color: ink,
          ),
          // 日间 ↔ 夜间快捷开关（完整选项在样式面板/设置页）
          IconButton(
            tooltip: isNight ? '切换到日间' : '切换到夜间',
            onPressed: _toggleTheme,
            icon: Icon(
              isNight ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
            color: ink,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 内容区尺寸 = 可视区 - 页边距。
                final safeWidth = math
                    .max(0.0, constraints.maxWidth - _padLeft - _padRight)
                    .floorToDouble();
                final safeHeight = math
                    .max(0.0, constraints.maxHeight - _padTop - _padBottom)
                    .floorToDouble();

                _safeWidth = safeWidth;
                _safeHeight = safeHeight;

                // 尺寸变了 → 下一帧再下发配置。
                if (safeWidth != _lastLayoutWidth ||
                    safeHeight != _lastLayoutHeight) {
                  _lastLayoutWidth = safeWidth;
                  _lastLayoutHeight = safeHeight;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    // 新尺寸 → 渲染层重排（内部按尺寸去重，重复调用很便宜）。
                    _fireAndForget(
                      _onViewportChanged(safeWidth, safeHeight),
                      '首次布局/尺寸变化',
                    );
                  });
                }

                return Stack(
                  key: _webViewKey,
                  children: [
                    // 截图滑页。
                    Positioned.fill(
                      child: _pageTurnSession.buildAnimatedContainer(
                        context,
                        RepaintBoundary(
                          key: _repaintKey,
                          child: Stack(
                            children: [
                              // 纸色底色：和 CSS 的 body background 同色，不一致的话内容加载完会闪一下。
                              Positioned.fill(
                                child: ColoredBox(color: surface),
                              ),
                              // 渲染层自有的视图：仍包在 RepaintBoundary 里，翻页截图的取图路径不变。
                              Positioned.fill(
                                child: _renderer == null
                                    ? ColoredBox(color: surface)
                                    : _renderer!.buildView(),
                              ),
                            ],
                          ),
                        ),
                        _buildScreenshotContainer,
                      ),
                    ),
                    _buildStatusBar(surface, ink),
                  ],
                );
              },
            ),
          ),
          _buildChapterBar(meta, surface, ink),
        ],
      ),
    );
  }

  /// 叠在 WebView 底部的状态栏：左边章节，右边「第 N/M 页」。
  Widget _buildStatusBar(Color surface, Color ink) {
    final book = _book;
    final activeLabel = _activeTocItems.isEmpty
        ? null
        : _activeTocItems.first.label;
    final title = (activeLabel != null && activeLabel.trim().isNotEmpty)
        ? activeLabel
        : (book == null
              ? ''
              : '${book.title} · 第 ${currentSpineItemIndex + 1} 章');
    final progress = _displayProgress.isEmpty
        ? '第 ${currentPageInChapter + 1}/$totalPagesInChapter 页'
        : _displayProgress;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        child: Container(
          height: 32,
          padding: const EdgeInsets.only(left: 28, right: 28, bottom: 8),
          decoration: BoxDecoration(
            // 从透明过渡到纸色：正文滚到最底部时不至于和页码打架
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                surface.withValues(alpha: 0.0),
                surface.withValues(alpha: 0.85),
              ],
            ),
          ),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 200),
            opacity: _showControls ? 1.0 : 0.35,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: ink.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // 页码数据来自 onPageChanged；
                Text(
                  progress,
                  style: TextStyle(
                    fontSize: 10,
                    color: ink.withValues(alpha: 0.55),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 底部章节栏：上一章 / `3 / 37` / 下一章。
  Widget _buildChapterBar(EpubMeta meta, Color surface, Color ink) {
    final canPrev = _adjacentIndex(-1) != null;
    final canNext = _adjacentIndex(1) != null;
    final divider = ink.withValues(alpha: 0.08);

    return Material(
      color: surface,
      child: SafeArea(
        top: false,
        child: Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: divider)),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: '上一章',
                onPressed: canPrev ? _goPrevious : null,
                icon: const Icon(Icons.chevron_left),
                color: ink,
              ),
              Expanded(
                child: Center(
                  child: Text(
                    '${currentSpineItemIndex + 1} / ${meta.spine.length}',
                    style: TextStyle(
                      fontSize: 13,
                      color: ink.withValues(alpha: 0.65),
                      // 等宽数字：翻页时数字不会左右抖
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '下一章',
                onPressed: canNext ? _goNext : null,
                icon: const Icon(Icons.chevron_right),
                color: ink,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 打开失败：给出可读的原因 + 重试入口。
  Widget _buildError() {
    return Scaffold(
      backgroundColor: kReaderPaperColor,
      appBar: AppBar(
        backgroundColor: kReaderPaperColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text('打开失败'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.menu_book_outlined,
                  size: 40,
                  color: Colors.black38,
                ),
                const SizedBox(height: 16),
                const Text(
                  '这本书暂时打不开',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: kReaderInkColor,
                  ),
                ),
                const SizedBox(height: 12),
                SelectableText(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: kReaderInkColor.withValues(alpha: 0.6),
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton.tonal(onPressed: _retry, child: const Text('重试')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
