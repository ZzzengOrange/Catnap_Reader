import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../../web/frame_api.dart';
import '../../../../core/observability/reader_metrics.dart';
import '../../../../web/reader_api.dart' show ReaderThemePayload;
import '../../../../web/reader_skeleton.dart';
import '../../../../web/webview_bridge.dart';
import '../../data/book_session.dart';
import '../../data/epub_url.dart';
import '../../data/epub_webview_handler.dart';
import '../../data/services/epub_stream_service.dart';
import '../reader_style.dart';
import '../webview/reader_frame_orchestrator.dart';
import 'reader_renderer.dart';
import 'renderer_math.dart';

/// iframe 三帧渲染层：固定骨架页 + 四个 `<iframe>`（`prev/curr/next` 三个可见槽 +
/// 一个 `temp` 轮转缓冲），`curr` 始终是当前章。
///
/// 【当前状态】Stage 2–5 已完成，**默认启用**（`framedByDefault=true`）：
/// - 首屏只装当前章（`loadFirst`），前后章在首屏后异步预热（`preloadAdjacent`）；
/// - 章切换走"先定位目标帧、再 `cycleFrames`"，实测 82–115ms，无整章重载；
/// - 资源门（字体 + 全部图片，1200ms 封顶）、有界重排（单章最多 2 次）、
///   降级单列滚动、非本书 http(s) 阻断均已验收。
///
/// 回退路径：RTL 书恒走 [SingleDocumentRenderer]（`forceLegacyFor`），
/// 设置页「使用新版渲染引擎」关闭后同样回退；构建期可用
/// `--dart-define=CATNAP_FRAME_RENDERER=false` 整体退回旧层。
///
/// 与 [SingleDocumentRenderer]（回退基线）的关键差别：
/// - 章节不再由 Dart 读字节 + `injectReaderStyle` + `loadData`，
///   改由 iframe `src` 走 `shouldInterceptRequest`，CSS 由父页 JS 注入；
/// - 手势不再走 JS 桥，改由 Flutter `GestureDetector` 层（Stage 2 只接左右分区 + 横滑）。
///
/// 分页就绪链：`loadFrame` 内 `onPageCountReady(count)` → 更新状态 →
/// 再 `onEventFinished(token)` → 返回。兜底条件 = `_pageCountKnown == false`
/// （即 2s 内 token 未回或 JS 未报页数）→ 退化为单页，保证翻章闸门不被卡死。
class FrameRenderer implements ReaderRenderer {
  FrameRenderer({
    required this.epubPath,
    required this.fileHash,
    required this.session,
    required this.streamService,
    required this.callbacks,
    bool? carousel,
    required ReaderThemePayload initialTheme,
    int initialChapterIndex = 0,
    double? initialRestoreRatio,
  })  : _theme = initialTheme,
        _carousel = carousel ?? _carouselDefault,
        _chapterIndex = initialChapterIndex,
        _pendingRestoreRatio = initialRestoreRatio {
    // 实例计数：排查 headless 交接后 devtools 出现多个 target 时，先看这里是不是
    // 建了两个渲染层（旧的没释放 → 旧 headless 还活着）。
    debugPrint('[frame] 渲染层实例 #$hashCode 创建');
  }

  final String epubPath;
  final String fileHash;
  final BookSession session;
  final EpubStreamService streamService;
  final ReaderRendererCallbacks callbacks;

  ReaderThemePayload _theme;

  // 必须复用注入的 streamService：Rust 侧按 book 句柄共享，另建一个实例
  // 虽然当前无状态、行为相同，但会让“谁持有着书”变得含糊。
  late final EpubWebViewHandler _handler = EpubWebViewHandler(
    streamService: streamService,
  );

  final WebViewBridge _bridge = WebViewBridge();
  late final FrameApi _api = FrameApi(_bridge);

  final ValueNotifier<ReaderRenderState> _state = ValueNotifier(
    ReaderRenderState.initial,
  );

  InAppWebViewController? _controller;
  Completer<InAppWebViewController>? _controllerCompleter;

  ReaderLayout? _layout;
  bool _pageLoaded = false;
  bool _pageCountKnown = false;

  /// 命中判定进行中（合并连点，避免同一手势触发两套动作）。
  bool _hitBusy = false;

  /// 取 WebView 在屏幕上的原点，用于把手势坐标换算到页面视口坐标。
  /// 渲染进程被杀后要换 key 强制重建，故不能是 final。
  GlobalKey _webViewKey = GlobalKey();

  /// 重建计数：值变化触发 buildView 重新挂载 InAppWebView。
  final ValueNotifier<int> _webViewEpoch = ValueNotifier<int>(0);

  /// 崩溃前的位置，重建后按它续读。
  ({int chapter, int page})? _resumeAfterCrash;
  bool _recovering = false;
  Timer? _recoverGuard;

  /// 内存压力下暂停预热（60s 后自动恢复），避免刚释放又立刻装回来。
  bool _lowMemory = false;
  Timer? _lowMemoryTimer;

  /// 首屏计时（A 项验收用）：从渲染层创建到首屏就绪.
  final Stopwatch _bootWatch = Stopwatch()..start();
  bool _firstReadyLogged = false;

  /// 首屏遮罩（D 项）：就绪前用纸色盖住，就绪后 200ms 淡出.
  final ValueNotifier<bool> _mask = ValueNotifier<bool>(true);

  /// 三帧轮播开关。Stage 5B 起**默认启用**（回归已在开启态跑过 9/9）。
  /// `--dart-define=CATNAP_CAROUSEL=false` 可退回单帧装载。
  static const bool _carouselDefault = bool.fromEnvironment(
    'CATNAP_CAROUSEL',
    defaultValue: true,
  );

  ReaderFrameOrchestrator? _orchestrator;

  // ── Stage 4B：有界重排 + 降级 ──────────────────────────────────
  /// 单章最多重排次数。超过就接受当前几何并降级，绝不允许"重排风暴"。
  static const int _kMaxReflow = 2;
  int _reflowCount = 0;
  Timer? _reflowTimer;
  bool _degraded = false;
  double _pendingScroll = 0;
  Timer? _scrollFlush;

  /// 会话指标唯一出口（P0-3）：首屏、章切换 P50、gate 超时、降级、桥超时。
  final ReaderMetrics _metrics = ReaderMetrics();

  /// 是否启用三帧轮播：低端机默认关闭（少装帧比"装了再释放"更有效）。
  final bool _carousel;
  static final RegExp _kGateLog = RegExp(r'\[gate\]\s+(\w+)\s+(\w+)\s+(\d+)ms');
  bool _disposed = false;
  bool _skeletonLoaded = false;
  bool _chapterOpened = false;

  int _chapterIndex;
  int _currentPage = 0;
  int _totalPages = 1;
  double? _pendingRestoreRatio;
  int _chapterLoadGeneration = 0;
  int _layoutGeneration = 0;
  double _lastLayoutWidth = 0;
  double _lastLayoutHeight = 0;

  @override
  ValueListenable<ReaderRenderState> get state => _state;

  @override
  Widget buildView() => ValueListenableBuilder<bool>(
    valueListenable: _mask,
    builder: (context, showMask, child) => Stack(
      children: [
        child!,
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !showMask,
            child: AnimatedOpacity(
              opacity: showMask ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              child: ColoredBox(color: readerColorFromHex(_theme.surfaceColor)),
            ),
          ),
        ),
      ],
    ),
    child: ValueListenableBuilder<int>(
      valueListenable: _webViewEpoch,
      builder: (context, _, _) => _buildBody(false),
    ),
  );

  Widget _buildBody(bool attachHeadless) {
    return Stack(
      children: [
        // WebView 永不接触摸：真手指/合成触摸都交给上层的 GestureDetector。
        // 这是「手势交 Flutter」的落地（Stage 2.0 已证明手指不进 iframe）。
        Positioned.fill(
          child: AbsorbPointer(
            child: InAppWebView(
              key: _webViewKey,
              // 参考 lumina：可见视图也传同一份 initialData。传 null 时插件
              // 在部分版本会各建一个实例（实测 devtools 两个 target）。
              initialData: InAppWebViewInitialData(
                      data: buildReaderSkeletonHtml(
                        paperHex: _theme.surfaceColor,
                        baseCss: kReaderAllCss,
                      ),
                      baseUrl: WebUri(EpubUrl.baseUrl()),
                      mimeType: 'text/html',
                      encoding: 'utf-8',
                    ),
              initialSettings: kReaderWebViewSettings,
              onWebViewCreated: _onWebViewCreated,
              onConsoleMessage: (controller, message) {
                debugPrint('[JS/${message.messageLevel}] ${message.message}');
                _recordGateLog(message.message);
              },
              onLoadStop: _onSkeletonLoadStop,
              onRenderProcessGone: (controller, detail) {
                _handleRendererGone(detail.didCrash);
              },
              shouldInterceptRequest: (controller, request) async {
                final url = request.url;
                // Stage 4A-⑦：非本书的 http(s) 子资源一律空响应。
                // 书内脚本已被 sandbox 挡住，但 <img src="http…"> 这类仍会联网。
                if (EpubUrl.isExternalHttp(url)) {
                  debugPrint('[frame] 已阻断外部子资源：$url');
                  return WebResourceResponse(
                    contentType: 'text/plain',
                    contentEncoding: 'utf-8',
                    statusCode: 403,
                    reasonPhrase: 'blocked by catnap',
                    data: Uint8List(0),
                  );
                }
                if (!EpubUrl.isBookRequest(url)) return null;
                if (!EpubUrl.belongsTo(url, fileHash)) return null;
                return _handler.handleRequest(
                  epubPath: epubPath,
                  fileHash: fileHash,
                  requestUrl: url,
                );
              },
              onLoadResourceWithCustomScheme: (controller, request) async {
                if (!EpubUrl.belongsTo(request.url, fileHash)) return null;
                return _handler.handleRequestWithCustomScheme(
                  epubPath: epubPath,
                  fileHash: fileHash,
                  requestUrl: request.url,
                );
              },
            ),
          ),
        ),
        // 手势层：点击先做命中判定（链接/脚注/图片），未命中才分区翻页。
        Positioned.fill(
          // 降级态的纵向滚动走 Listener：它不参与手势竞技场，不会被
          // 水平拖拽/点击识别器抢走（实测装在 GestureDetector 上的
          // onVerticalDragUpdate 收不到事件）。
          child: Listener(
            onPointerMove: (event) {
              if (!_degraded) return;
              // 手指上滑 delta.dy < 0，而 scrollTop 需要增大 → 取反。
              _onVerticalDrag(-event.delta.dy);
            },
            child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final p = d.globalPosition;
              unawaited(_dispatchTap(p.dx, p.dy));
            },
            onVerticalDragUpdate: (d) => _onVerticalDrag(d.delta.dy),
            onLongPressStart: (d) {
              final p = d.globalPosition;
              unawaited(_dispatchLongPress(p.dx, p.dy));
            },
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (v.abs() >= 200) callbacks.onSwipe(v);
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 就绪前的收尾（E + F）：等字体/图片可渲染，再让出一帧 30ms，
  /// 避免用户看到"字还没排好"的那一帧（参考 lumina 的 30ms 收尾）。
  Future<void> _settleBeforeReady() async {
    final t0 = DateTime.now();
    try {
      await _api.waitForRender();
    } catch (e) {
      debugPrint('[frame] waitForRender 失败（忽略）：$e');
    }
    final cost = DateTime.now().difference(t0).inMilliseconds;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    debugPrint('[frame] 收尾 waitForRender=${cost}ms + 30ms');
  }

  /// 点击分发（S2-07）。命中顺序：链接 → 同章锚点 → 脚注 → 普通分区点击。
  ///
  /// 坐标换算：Flutter 给的是**屏幕全局坐标（dp）**，而命中判定要的是**页面视口
  /// 坐标**。WebView 在屏幕里通常被系统栏/安全区内缩（实测 96dp），两者不相等；
  /// 这里用 WebView 自己的 RenderBox 原点换算，避免写死任何内缩值。
  ///
  /// 命中判定是异步的（要问父页 JS），期间用 [_hitBusy] 合并连点，
  /// 避免一次双击产生「翻页 + 弹脚注」两个动作。
  Future<void> _dispatchTap(double globalX, double globalY) async {
    if (_disposed || _hitBusy) return;
    _hitBusy = true;
    try {
      final p = _toPagePoint(globalX, globalY);
      final hit = await _api.checkTapElementAt(p.$1, p.$2);
      if (_disposed) return;
      debugPrint('[frame] tap page=(${p.$1},${p.$2}) → ${hit.kind} ${hit.href}');
      if (hit.isLink) {
        callbacks.onLinkTap(hit.href, p.$1, p.$2);
        return;
      }
      if (hit.isAnchor) {
        final id = hit.anchorId;
        if (id.isNotEmpty) await _api.scrollToAnchor(id);
        return;
      }
      if (hit.isFootnote) {
        callbacks.onFootnoteTap(
          hit.html,
          hit.left,
          hit.top,
          hit.width,
          hit.height,
          EpubUrl.baseUrl(),
        );
        return;
      }
      // 图片单击不拦截，按普通点击处理（右侧翻页 / 中间呼工具栏）。
      callbacks.onTap(p.$1, p.$2);
    } catch (e) {
      debugPrint('[frame] 命中判定失败，按普通点击处理：$e');
      callbacks.onTap(globalX, globalY);
    } finally {
      _hitBusy = false;
    }
  }

  /// 长按（S2-08）：只有命中图片才上报，正文长按不触发。
  Future<void> _dispatchLongPress(double globalX, double globalY) async {
    if (_disposed) return;
    try {
      final p = _toPagePoint(globalX, globalY);
      final hit = await _api.checkTapElementAt(p.$1, p.$2);
      if (!hit.isImage) return;
      debugPrint('[frame] 长按图片：${hit.src}');
      callbacks.onImageLongPress(
        hit.src,
        hit.left,
        hit.top,
        hit.width,
        hit.height,
      );
    } catch (e) {
      debugPrint('[frame] 长按命中判定失败：$e');
    }
  }

  /// 屏幕 dp 坐标 → 页面视口坐标。
  ///
  /// WebView 没挂上时退回原值（此时命中判定本来也会返回 none）。
  (double, double) _toPagePoint(double globalX, double globalY) {
    final box = _webViewKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final origin = box.localToGlobal(Offset.zero);
      return (globalX - origin.dx, globalY - origin.dy);
    }
    return (globalX, globalY);
  }

  @override
  Future<void> openChapter(ChapterTarget target) async {
    if (_disposed) return;
    if (target.chapterIndex < 0 ||
        target.chapterIndex >= session.spine.length) {
      return;
    }

    final switchWatch = Stopwatch()..start();
    final generation = ++_chapterLoadGeneration;
    _pendingRestoreRatio = target.restoreRatio;
    _chapterIndex = target.chapterIndex;
    // 新章重置重排预算，并退出上一章可能留下的降级态（纵向滚动 → 分页）。
    _reflowTimer?.cancel();
    _reflowCount = 0;
    if (_degraded) {
      _degraded = false;
      unawaited(_api.setDegraded(false));
    }
    _currentPage = 0;
    _totalPages = 1;
    _pageCountKnown = false;
    _emit(
      isSwitching: true,
      isReady: false,
      resetPagination: true,
      clearDegraded: true,
    );

    try {
      await _ensureController();
      if (_disposed || generation != _chapterLoadGeneration) return;

      final url = session.getSpineItemUrl(target.chapterIndex);

      if (_carousel) {
        _orchestrator ??= ReaderFrameOrchestrator(
          session: session,
          api: _api,
          startIndex: target.chapterIndex,
        );
        final orch = _orchestrator!;
        final dir = orch.stepDirectionFor(target.chapterIndex);
        // targetPage 允许 0（UI 翻章时会显式传 0 表示首页），-1 是上一章末页。
        final simpleTarget =
            (target.anchor.isEmpty || target.anchor == 'top') &&
            (target.targetPage == null || target.targetPage == 0) &&
            target.restoreRatio == null;
        // 相邻章 + 无锚点/指定页 → 轮播（不重载，无白闪）。
        debugPrint('[frame] 轮播判定 dir=$dir simple=$simpleTarget target=#${target.chapterIndex}');
        if (dir != null && simpleTarget) {
          final stepped = await orch.step(dir);
          if (_disposed || generation != _chapterLoadGeneration) return;
          if (stepped != null) {
            await _settleBeforeReady();
            if (_disposed || generation != _chapterLoadGeneration) return;
            _chapterIndex = stepped;
            _pageCountKnown = true; // cycleFrames 的 token 回执在页数上报之后
            _emit(isReady: true, isSwitching: false, clearDegraded: true);
            return;
          }
          debugPrint('[frame] 轮播失败，退回整章重载（#${target.chapterIndex}）');
        }
        // 首屏优先：只装当前章，前后章在首屏之后异步预热（A 项 ≤500ms 的关键）。
        await orch.loadFirst(target.chapterIndex);
      } else {
        // 2s token 超时；超时不抛，靠下面 _pageCountKnown 判降级。
        await _api.loadFrame(url);
      }
      if (_disposed || generation != _chapterLoadGeneration) return;

      // 锚点必须在 loadFrame 之后下发：JS 靠这份列表判定「当前视口命中哪个 id」，
      // 目录高亮与书签摘要都读它（旧层在单文档里做，新层漏了会静默无高亮）。
      await _api.setAnchors(
        session.getAnchorsForSpine(session.spine[target.chapterIndex].href),
      );

      // 读回几何做兜底回填：JS 若没报页数，这里再给一次机会。
      if (!_pageCountKnown) {
        final pc = _parsePageCount(await _api.debugGeometry());
        if (pc != null && pc >= 1) {
          _totalPages = pc;
          _pageCountKnown = true;
          callbacks.onPaginationChanged(_currentPage, _totalPages);
          _emit(totalPages: _totalPages);
        }
      }

      if (_pageCountKnown) await _applyTarget(target);
      if (_pageCountKnown) await _settleBeforeReady();
      if (_carousel && _pageCountKnown && !_lowMemory) {
        unawaited(_orchestrator?.preloadAdjacent() ?? Future<void>.value());
      }
    } catch (e) {
      debugPrint('[frame] 切章失败（#${target.chapterIndex}）：$e');
    } finally {
      // 只有仍属于本次加载、且未被释放时，才收尾放行闸门。
      final isFirstOpen = _metrics.firstScreenMs == 0;
      if (!_disposed && generation == _chapterLoadGeneration) {
        if (_pageCountKnown) {
          _emit(isReady: true, isSwitching: false, clearDegraded: true);
        } else {
          _totalPages = 1;
          _currentPage = 0;
          _emit(
            isReady: true,
            isSwitching: false,
            resetPagination: true,
            degradedReason: '分页超时，已退化为单页（翻章仍可用）',
          );
        }
        if (_pageCountKnown && !isFirstOpen) {
          _metrics.recordSwitch(switchWatch.elapsedMilliseconds);
        }
      }
    }
  }

  @override
  Future<void> goToPage(int page) async {
    if (_disposed || !_bridge.isAttached) return;
    final target = clampPage(page, _totalPages);
    await _api.goToPage(target);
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

    // 骨架还没加载（顺序 B：layout 先于骨架 onLoadStop）：只存尺寸，等骨架。
    if (!_pageLoaded || !_bridge.isAttached) return;

    // 骨架已就绪但首章还没开：先把正确尺寸 init 进去，再开首章。
    if (!_chapterOpened) {
      await _pushInit(layout);
      if (_disposed) return;
      await _openFirstChapter();
      return;
    }

    // Stage 4B-②：尺寸变化不再立刻重排，去抖 300ms 后再动手。
    // 折叠屏展开/旋转会连发多次 layout，不去抖会连续触发重排。
    _reflowTimer?.cancel();
    _reflowTimer = Timer(const Duration(milliseconds: 300), () {
      unawaited(_applyRelayout(layout));
    });
  }

  /// 有界重排（Stage 4B-②③）：最多 [_kMaxReflow] 次，重排后做几何自检，
  /// 失败或超限就进降级（单列纵向滚动），不再循环。
  Future<void> _applyRelayout(ReaderLayout layout) async {
    if (_disposed) return;
    if (!_pageLoaded || !_bridge.isAttached) return;

    // 已经降级时，布局再变（转回竖屏/恢复原尺寸）要给它一次"恢复分页"的机会：
    // 重置预算后重试，成功就退出降级；失败会再次进降级，不会无限循环。
    final wasDegraded = _degraded;
    if (wasDegraded) {
      _reflowCount = 0;
      // 必须先撤掉降级行内样式，否则单列布局下几何自检永远不过（死锁）。
      _degraded = false;
      try {
        await _api.setDegraded(false);
      } catch (e) {
        debugPrint('[frame] 退出降级失败（继续尝试重排）：$e');
      }
      if (_disposed) return;
    }

    if (_reflowCount >= _kMaxReflow) {
      await _enterDegraded('重排已达上限（$_kMaxReflow 次），接受当前几何');
      return;
    }
    _reflowCount++;

    final generation = ++_layoutGeneration;
    final ratio = _totalPages > 1 ? _currentPage / _totalPages : 0.0;
    _emit(isReady: false);

    try {
      await _api.updateTheme(_mergedTheme(layout));
      if (_disposed || generation != _layoutGeneration) return;
      if (ratio > 0) await _api.restoreScrollRatio(ratio);

      final geo = _decodeGeometry(await _api.debugGeometry());
      if (geo == null || !_geometryOk(geo)) {
        await _enterDegraded('几何自检失败：${geo ?? '取不到几何'}');
        return;
      }

      if (_degraded) {
        _degraded = false;
        try {
          await _api.setDegraded(false);
        } catch (e) {
          debugPrint('[frame] 退出降级失败（保持纵向滚动）：$e');
        }
      }

      final pages = (geo['pageCount'] as num?)?.toInt() ?? _totalPages;
      _totalPages = pages < 1 ? 1 : pages;
      _currentPage = _currentPage.clamp(0, _totalPages - 1);
      callbacks.onPaginationChanged(_currentPage, _totalPages);

      // 重排保位：curr 已按比例恢复；prev 回末页、next 回首页。
      if (_carousel) {
        try {
          await _api.goSlotToPage('prev', -1);
        } catch (_) {}
        try {
          await _api.goSlotToPage('next', 0);
        } catch (_) {}
      }
      _emit(
        isReady: true,
        totalPages: _totalPages,
        currentPage: _currentPage,
        clearDegraded: true,
      );
      debugPrint('[frame] 重排 #$_reflowCount 完成 pages=$_totalPages');
    } catch (e) {
      debugPrint('[frame] 重排失败（第 $_reflowCount 次）：$e');
      _emit(isReady: true);
    }
  }

  /// 解析 JS 的资源门回执：`[gate] <slot> <reason> <ms>ms`。
  void _recordGateLog(String text) {
    final match = _kGateLog.firstMatch(text);
    if (match == null) return;
    _metrics.recordGate(match.group(2) ?? '', int.tryParse(match.group(3) ?? '') ?? 0);
  }

  /// 几何自检（Stage 4B-③）：四个宽度必须相等，否则说明分栏没生效。
  bool _geometryOk(Map<String, Object?> geo) {
    double n(String key) => (geo[key] as num?)?.toDouble() ?? -1;
    bool near(double a, double b) => (a - b).abs() <= 0.5;
    final bodyW = n('bodyW');
    final clientW = n('clientW');
    final colW = n('colWidth');
    final safeW = n('safeWidth');
    return safeW > 0 && near(bodyW, clientW) && near(clientW, colW) && near(colW, safeW);
  }

  /// 进入降级（Stage 4B-④）：交还纵向滚动，翻页入口仍可用（goToPage 走 scrollTop）。
  Future<void> _enterDegraded(String reason) async {
    if (_degraded) return;
    _degraded = true;
    _metrics.recordDegraded(reason);
    debugPrint('[frame] 进入降级：$reason');
    _emit(degradedReason: reason, isReady: true);
    try {
      await _api.setDegraded(true);
    } catch (e) {
      debugPrint('[frame] 切换降级态失败（仍保留纵向手势）：$e');
    }
  }

  /// 纵向滚动手势（只在降级态生效），60ms 合并一次跨进程调用。
  void _onVerticalDrag(double dy) {
    if (!_degraded) return;
    _pendingScroll += dy;
    _scrollFlush ??= Timer(const Duration(milliseconds: 60), () {
      _scrollFlush = null;
      final delta = _pendingScroll;
      _pendingScroll = 0;
      if (delta.abs() < 0.5) return;
      unawaited(_api.scrollBy(delta));
    });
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
      debugPrint('[frame] 下发主题失败（保留旧主题）：$e');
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
    await _api.restoreScrollRatio(ratio.clamp(0.0, 1.0));
  }

  @override
  Future<String?> extractExcerptAtAnchor(String anchor) async {
    if (_disposed || anchor.isEmpty) return null;
    try {
      final text = await _api.excerptAtAnchor(anchor);
      return text.isEmpty ? null : text;
    } catch (e) {
      debugPrint('[frame] 摘要提取失败（$anchor）：$e');
      return null;
    }
  }

  @override
  Future<bool> hitTestNonText(double x, double y) async {
    try {
      final hit = await _api.checkTapElementAt(x, y);
      // 链接/脚注/图片都算非文本命中：长按不应进入文本选择语义。
      return hit.isLink || hit.isFootnote || hit.isImage || hit.isAnchor;
    } catch (_) {
      return false;
    }
  }

  @override
  void releaseMemory(String reason) {
    if (_disposed) return;
    _lowMemory = true;
    _lowMemoryTimer?.cancel();
    _lowMemoryTimer = Timer(const Duration(seconds: 60), () {
      _lowMemory = false;
    });
    debugPrint('[frame] 内存压力（$reason）：释放 prev/next/temp + 图片缓存，暂停预热 60s');
    unawaited(_api.releaseIdle().catchError((Object e) {
      debugPrint('[frame] 释放帧失败：$e');
    }));
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _reflowTimer?.cancel();
    _scrollFlush?.cancel();
    _recoverGuard?.cancel();
    _lowMemoryTimer?.cancel();
    // 会话收尾：指标只在这里落一次，避免中途多次输出干扰排查。
    _metrics.recordBridge(
      issued: _bridge.issuedCount,
      timeouts: _bridge.timeoutCount,
    );
    debugPrint(_metrics.summary());
    final degradedLine = _metrics.degradedLine();
    if (degradedLine.isNotEmpty) debugPrint(degradedLine);

    // 先解绑再销毁状态：桥解绑会把挂起 token 以错误结束，避免 UI 层 await 到永远。
    _bridge.detach();
    _state.dispose();

    // 不销毁 controller：InAppWebView 的 State 在卸载时自己会 dispose。
    // 这里再 dispose 一次就是双 owner，视图还挂着时（_retry/热重载）会白屏。
    _controller = null;
    _controllerCompleter = null;
    debugPrint('[frame] 渲染层实例 #$hashCode 已释放');
  }

  // ── WebView 生命周期 ────────────────────────────────────────────

  /// 渲染进程被系统回收/崩溃：低 RAM 设备上这是常态，不处理就是永久黑屏。
  ///
  /// 恢复策略：记下当前章与页 → 解绑旧桥 → 换 GlobalKey 触发重建 →
  /// 骨架就绪后按原位置 openChapter（不回到章首，不丢进度）。
  void _handleRendererGone(bool didCrash) {
    if (_disposed || _recovering) return;
    _recovering = true;
    final chapter = _chapterIndex;
    final page = _currentPage;
    debugPrint(
      '[frame] 渲染进程终止（didCrash=$didCrash），准备重建：'
      '章=$chapter 页=$page',
    );

    _resumeAfterCrash = (chapter: chapter, page: page);
    _bridge.detach();
    _controller = null;
    _controllerCompleter = null;
    _skeletonLoaded = false;
    _pageLoaded = false;
    _chapterOpened = true; // 防止 updateLayout 抢先开首章
    _pageCountKnown = false;
    _totalPages = 1;
    _currentPage = 0;

    // 重建期间若再次崩溃，_recovering 会卡住恢复；8s 后允许重试。
    _recoverGuard?.cancel();
    _recoverGuard = Timer(const Duration(seconds: 8), () {
      if (!_disposed && _recovering) {
        debugPrint('[frame] 重建超时，允许再次尝试');
        _recovering = false;
      }
    });

    _webViewKey = GlobalKey();
    _webViewEpoch.value++;
    _emit(isSwitching: true, isReady: false, resetPagination: true);
  }

  void _onWebViewCreated(InAppWebViewController controller) {
    _controller = controller;
    _bridge.attach(controller);
    _registerHandlers(controller);

    final gate = _controllerCompleter;
    if (gate != null && !gate.isCompleted) gate.complete(controller);

    // 交接核实（结论已记录，勿再按 identity 判断）：InAppWebView 6.1.5 里
    // headless 自己的 onWebViewCreated 会先于 run() 完成触发，且拿到的 controller
    // 与 headless.webViewController 不是同一个 Dart 包装对象，用 identical 判断
    // 会把"共享成功"误判为"未共享"并把 headless 释放掉（实测导致 init 失败）。
    // 现状：交接未共享出同一实例（devtools 有 2 个活 target），headless 仅作实验开关。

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

  /// 骨架页加载完成：只下发配置并标记骨架就绪，**不**在这里开首章。
  ///
  /// 为什么不在 `onLoadStop` 直接开章：它可能早于 LayoutBuilder 的首次
  /// `updateLayout`（骨架页很快、Flutter 首帧布局是异步 postFrame），此时
  /// `_layout` 还是 null，`init` 会下发 `safeWidth=0`，首章用 0 宽度分页。
  /// 真正的开章由「layout 就绪 + 骨架就绪」两者都满足时触发（见 updateLayout）。
  ///
  /// 注意 `onLoadStop` 对 iframe 子文档也会触发，`_skeletonLoaded` 防重入。
  Future<void> _onSkeletonLoadStop(
    InAppWebViewController controller,
    WebUri? url,
  ) async {
    if (_skeletonLoaded) return;
    _skeletonLoaded = true;
    _pageLoaded = true;

    final layout = _layout;
    final cfg = layout != null && layout.isValid
        ? _mergedTheme(layout)
        : _theme;
    debugPrint(
      '[frame] 骨架就绪：layout=${layout?.safeWidth}x${layout?.safeHeight} '
      'cfg.safeWidth=${cfg.safeWidth} cssLen=${kReaderAllCss.length}',
    );
    final probe = await _pushInit(layout);
    if (!probe.isHealthy && !_disposed) {
      // 不阻断阅读，但必须让 UI 与日志都能看到「为什么几何不正」。
      _emit(degradedReason: '初始化未拿到 CSS（${probe.err.isEmpty ? 'cssLen=0' : probe.err}）');
    }

    // 渲染进程重建后：优先回到崩溃前的位置，而不是回章首。
    final resume = _resumeAfterCrash;
    if (resume != null) {
      _resumeAfterCrash = null;
      _recovering = false;
      _recoverGuard?.cancel();
      _chapterOpened = true;
      debugPrint('[frame] 渲染层重建完成，续读 #${resume.chapter} 第 ${resume.page} 页');
      await openChapter(
        ChapterTarget(
          chapterIndex: resume.chapter,
          anchor: 'top',
          targetPage: resume.page,
        ),
      );
      return;
    }

    // 骨架就绪时若 layout 已经在了（顺序 A），立刻开首章。
    if (!_disposed && layout != null && layout.isValid) {
      await _openFirstChapter();
    }
  }

  /// 下发 init 并读取探针；不健康时只标记降级，不阻断阅读（铁律 10）。
  ///
  /// CSS 走骨架内联副本（方案 A），第二个参数传空串：JS 会回退读父页
  /// `#reader-frame-base`，彻底绕开 6KB 字符串经 `evaluateJavascript` 传输。
  Future<FrameInitProbe> _pushInit(ReaderLayout? layout) async {
    final cfg = layout != null && layout.isValid
        ? _mergedTheme(layout)
        : _theme;
    final probe = await _api.init(_cfgMap(cfg), '');
    debugPrint(
      '[frame] init 探针：$probe（期望 cssLen=${kReaderAllCss.length}）',
    );
    if (!probe.isHealthy) {
      debugPrint('[frame] 初始化不健康：raw=${probe.raw}');
    }
    return probe;
  }

  Future<void> _openFirstChapter() async {
    if (_chapterOpened) return;
    _chapterOpened = true;
    await openChapter(
      ChapterTarget(
        chapterIndex: _chapterIndex,
        anchor: 'top',
        restoreRatio: _pendingRestoreRatio,
      ),
    );
  }

  void _registerHandlers(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'onEventFinished',
      callback: (args) {
        if (args.isEmpty || args[0] is! num) return;
        _bridge.resolveToken((args[0] as num).toInt());
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onPageCountReady',
      callback: (args) {
        if (args.isEmpty || args[0] is! num) return;
        _onPageCountReady((args[0] as num).toInt());
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onPageChanged',
      callback: (args) {
        if (args.isEmpty || args[0] is! num) return;
        _onPageChanged((args[0] as num).toInt());
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onScrollAnchors',
      callback: (args) {
        final ids = args.isEmpty ? const <String>[] : args.first;
        if (ids is! List) return;
        callbacks.onScrollAnchors(ids.map((e) => '$e').toList());
      },
    );
  }

  void _onPageCountReady(int total) {
    // 每章一次桥统计：timeoutCount 长期为 0 才说明 token 链路健康。
    debugPrint('[frame] bridge ${_bridge.stats} chapter=#$_chapterIndex total=$total');
    if (_disposed || total < 1) return;
    _totalPages = total;
    _pageCountKnown = true;
    callbacks.onPaginationChanged(_currentPage, _totalPages);
    _emit(totalPages: _totalPages);
  }

  void _onPageChanged(int page) {
    if (_disposed || page < 0) return;
    _currentPage = page;
    callbacks.onPaginationChanged(_currentPage, _totalPages);
    _emit(currentPage: _currentPage);
  }

  // ── 状态 ────────────────────────────────────────────────────────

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
    if ((isReady ?? false) && !_firstReadyLogged) {
      _firstReadyLogged = true;
      debugPrint('[frame] 首屏就绪 用时=${_bootWatch.elapsedMilliseconds}ms');
      _metrics.markFirstScreen(_bootWatch.elapsedMilliseconds);
      _mask.value = false;
    }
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

  Future<void> _applyTarget(ChapterTarget target) async {
    final targetPage = target.targetPage;
    if (targetPage == -1) {
      if (_totalPages > 1) await _api.goToPage(_totalPages - 1);
      return;
    }
    if (targetPage != null && targetPage > 0) {
      await _api.goToPage(targetPage);
      return;
    }
    if (target.anchor.isNotEmpty && target.anchor != 'top') {
      await _api.scrollToAnchor(target.anchor);
      return;
    }
    if (target.restoreRatio != null) {
      await _api.restoreScrollRatio(target.restoreRatio!.clamp(0.0, 1.0));
    }
  }

  ReaderThemePayload _mergedTheme(ReaderLayout layout) => _theme.copyWith(
    safeWidth: layout.safeWidth,
    safeHeight: layout.safeHeight,
    padTop: layout.padTop,
    padLeft: layout.padLeft,
  );

  /// `ReaderThemePayload.toJson()` 是 `Map<String, dynamic>`，直接透传。
  Map<String, Object?> _cfgMap(ReaderThemePayload t) => t.toJson();

  /// 把 `debugGeometry()` 的返回值统一解成 Map。
  ///
  /// 实测它可能是 Map、JSON 字符串、甚至「JSON 字符串又被 JSON 编码一层」的带引号
  /// 字符串（evaluateJavascript 在某些内核上会二次编码），三态都要能解。
  Map<String, Object?>? _decodeGeometry(Object? raw) {
    dynamic decoded;
    if (raw is Map) {
      decoded = raw;
    } else {
      var text = '$raw';
      if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
        try {
          final once = jsonDecode(text);
          if (once is String) text = once;
        } catch (_) {}
      }
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        return null;
      }
    }
    if (decoded is! Map) return null;
    return decoded.map((key, value) => MapEntry('$key', value));
  }

  /// 解析 `debugGeometry()` 的 `pageCount`。
  int? _parsePageCount(Object? raw) {
    final decoded = _decodeGeometry(raw);
    if (decoded == null) return null;
    final pc = decoded['pageCount'];
    if (pc is int) return pc;
    if (pc is num) return pc.round();
    if (pc is String) return int.tryParse(pc);
    return null;
  }

}
