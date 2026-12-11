import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/database/providers.dart';
import '../../../../core/storage/app_storage.dart';
import '../../../library/data/epub_parser.dart';
import '../../data/epub_url.dart';
import '../../data/epub_webview_handler.dart';
import '../../data/services/epub_stream_service.dart';
import '../reader_style.dart';
import 'probe_result.dart';
import 'probe_script.dart';

/// Stage 2.0 微探针。
///
/// 回答一个问题：在 `sandbox="allow-same-origin"`（**无** allow-scripts）下，
/// 「父页唯一执行 JS、iframe 只是纯文档」这套架构是否成立、边界条件是什么。
///
/// 与 Stage 0 探针的区别（Stage 0 的结论不能作为依据）：
/// 1. sandbox 改成目标值，不再带 `allow-scripts`；
/// 2. 注入**生产同款 CSS**（`kReaderAllCss`）并真正测分栏几何，而不是量原始章节宽度；
/// 3. 6 项判据 + 结构化 PASS/FAIL，不再是"只打印、ok 写死 true"；
/// 4. `.xhtml`（XML 文档）与 `.html` 各跑一遍，各自出结论。
///
/// 仅在 kDebugMode 注册路由；默认渲染层已切到 iframe 三帧（`framedByDefault=true`），
/// 所以本页对生产路径零影响。
class IframeProbeScreen extends ConsumerStatefulWidget {
  const IframeProbeScreen({
    super.key,
    this.hashOverride,
    this.forceHtmlMime = false,
  });

  /// `/debug/iframe?hash=xxx` 指定样书；为空时取最近导入的一本。
  final String? hashOverride;

  /// `?mime=html`：把 `.xhtml` 强制按 `text/html` 下发，用于归因
  /// 「XML 文档不吃注入的 style」还是别的原因。
  final bool forceHtmlMime;

  @override
  ConsumerState<IframeProbeScreen> createState() => _IframeProbeScreenState();
}

/// 一个待测样章。
class _ChapterCase {
  const _ChapterCase({
    required this.seq,
    required this.href,
    required this.ext,
    required this.mime,
    required this.note,
  });

  final int seq;
  final String href;
  final String ext;
  final String mime;
  final String note;
}

class _IframeProbeScreenState extends ConsumerState<IframeProbeScreen> {
  final EpubStreamService _streamService = EpubStreamService();
  final EpubParser _parser = EpubParser();
  late final EpubWebViewHandler _handler = EpubWebViewHandler(
    streamService: _streamService,
  );

  final List<String> _lines = [];
  final List<ProbeResult> _results = [];

  /// 每跑拦截命中次数：`{seq: count}`
  final Map<int, int> _hitsNormal = {};
  final Map<int, int> _hitsCustom = {};

  final List<_ChapterCase> _cases = [];
  ProbeGate? _gate;

  String? _epubPath;
  String? _fileHash;
  bool _prepared = false;
  bool _running = false;
  String? _prepareError;

  void _log(String s) {
    debugPrint('[probe] $s');
    if (!mounted) return;
    setState(() => _lines.add(s));
  }

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _parser.close();
    _streamService.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final repo = ref.read(bookRepositoryProvider);

      // 指定样书优先；否则沿用原行为（最近导入的一本未删除书）。
      final override = widget.hashOverride;
      var found = override == null ? null : await repo.getBookByHash(override);
      if (found == null && override == null) {
        final books = await repo.getAllBooks();
        if (books.isNotEmpty) found = books.first;
      }
      if (found == null) {
        throw StateError(
          override == null ? '书库为空，请先导入一本 EPUB' : '找不到 fileHash=$override 的书',
        );
      }
      // 提到闭包外读取：setState 里再访问 found 会打断空值提升
      final fileHash = found.fileHash;

      final relative = found.filePath;
      if (relative == null || relative.isEmpty) {
        throw StateError('这本书没有 filePath');
      }
      final epubPath = '${AppStorage.documentsPath}$relative';
      _log('book: ${found.title}');
      _log('epub: $epubPath');
      if (widget.forceHtmlMime) {
        _log('归因模式：.xhtml 将强制按 text/html 下发');
      }

      await _streamService.openBook(epubPath);
      final meta = await _parser.open(epubPath);
      final linear = meta.spine.where((s) => s.linear).toList();
      if (linear.isEmpty) {
        throw StateError('没有可读章节');
      }

      // 双样章：.xhtml（XML 文档）与 .html（HTML 文档）各一个 ——
      // 两者在注入/测量路径上并不等价，只测一种会漏。
      //
      // 取「该类型的中段」而不是第一个：实测这本书的前几章是封面/标题页，
      // 单页无正文会让 ④（scrollLeft 可写）与 ⑤（页数公式）变成空测。
      final xhtmlHrefs = <String>[];
      final htmlHrefs = <String>[];
      for (final s in linear) {
        final h = s.href.toLowerCase();
        if (h.endsWith('.xhtml')) {
          xhtmlHrefs.add(s.href);
        } else if (h.endsWith('.html')) {
          htmlHrefs.add(s.href);
        }
      }
      String? middleOf(List<String> xs) =>
          xs.isEmpty ? null : xs[xs.length ~/ 2];
      final xhtmlHref = middleOf(xhtmlHrefs);
      final htmlHref = middleOf(htmlHrefs);

      // 注意：这里不能用 Dart 3.8 的 null-aware element（<String>[?a, ?b]）。
      // isar_generator 把 analyzer 锁在 5.13.0，build_runner 无法解析该语法，
      // 因此就地抑制 linter 的改写建议。
      // ignore: use_null_aware_elements
      final picks = <String>[
        // ignore: use_null_aware_elements
        if (xhtmlHref != null) xhtmlHref,
        // ignore: use_null_aware_elements
        if (htmlHref != null) htmlHref,
      ];
      if (picks.isEmpty) picks.add(linear.first.href);
      if (picks.length < 2) {
        // 补第二跑时取后段章节（约 3/4 处）：linear.first 往往是封面页，
        // 单页图版会让 ④/⑤ 变成空测。
        var alt = linear[(linear.length * 3) ~/ 4].href;
        if (alt == picks.first) {
          for (final s in linear) {
            if (s.href != picks.first) {
              alt = s.href;
              break;
            }
          }
        }
        picks.add(alt);
      }

      _cases
        ..clear()
        ..addAll([
          for (var i = 0; i < picks.length; i++)
            _ChapterCase(
              seq: i + 1,
              href: picks[i],
              ext: picks[i].toLowerCase().endsWith('.xhtml') ? 'xhtml' : 'html',
              mime: _streamService.getMimeType(picks[i]),
              note: (i == 1 && picks[1] == picks[0])
                  ? '单章样书：⑥ 用同章重载'
                  : '',
            ),
        ]);

      for (final c in _cases) {
        _log('case ${c.seq}: ${c.ext} · ${c.href} · ${c.mime} ${c.note}');
      }

      if (!mounted) return;
      setState(() {
        _epubPath = epubPath;
        _fileHash = fileHash;
        _prepared = true;
      });
    } catch (e) {
      _log('准备失败：$e');
      if (mounted) setState(() => _prepareError = '$e');
    }
  }

  /// 骨架页：一个 iframe，baseUrl 由 initialData 指定为 epub://localhost/book/index.html。
  ///
  /// - sandbox **精确**为 `allow-same-origin`（不带 allow-scripts）——章节脚本不执行；
  /// - iframe 与 body 都显式写纸色：`transparentBackground: true` 时不写就露黑；
  /// - 父页脚本内联，与 Stage 2 的 `reader_skeleton.dart` 同形态。
  String get _skeleton => '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<style>
html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:$kReaderPaperHex}
#f{position:absolute;inset:0;width:100%;height:100%;border:0;display:block;background:$kReaderPaperHex}
</style>
</head>
<body>
<iframe id="f" sandbox="allow-same-origin" scrolling="no" title="chapter"></iframe>
<script>$kProbeJs</script>
</body>
</html>
''';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('渲染层探针 · Stage 2.0'),
        actions: [
          IconButton(
            tooltip: '重新跑一遍',
            icon: const Icon(Icons.refresh),
            onPressed: _prepared && !_running ? _resetAndRun : null,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(flex: 3, child: _buildViewport()),
          const Divider(height: 1),
          _buildSummary(),
          Expanded(flex: 2, child: _buildResults()),
        ],
      ),
    );
  }

  Widget _buildViewport() {
    if (!_prepared) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_prepareError ?? '准备中…', textAlign: TextAlign.center),
        ),
      );
    }
    return InAppWebView(
      initialData: InAppWebViewInitialData(
        data: _skeleton,
        baseUrl: WebUri(EpubUrl.baseUrl()),
        mimeType: 'text/html',
        encoding: 'utf-8',
      ),
      initialSettings: kReaderWebViewSettings,
      onWebViewCreated: (controller) async {
        // CDP 采集的前提：Android 端必须显式打开 WebView 调试（该 API 是静态方法）。
        try {
          await InAppWebViewController.setWebContentsDebuggingEnabled(true);
        } catch (e) {
          _log('打开 WebView 调试失败：$e');
        }
      },
      onConsoleMessage: (controller, message) {
        _log('[JS/${message.messageLevel}] ${message.message}');
      },
      onLoadStop: (controller, url) async {
        _log('骨架 onLoadStop：$url');
        await _runAll(controller);
      },
      shouldInterceptRequest: _interceptRequest,
      onLoadResourceWithCustomScheme: _interceptCustomScheme,
    );
  }

  Widget _buildSummary() {
    final gate = _gate;
    final ok = gate?.ok ?? false;
    final color = gate == null
        ? Colors.orange
        : (ok ? const Color(0xFF2E7D32) : const Color(0xFFC62828));
    final text = gate == null
        ? (_running ? '运行中…' : '尚未运行')
        : '${gate.ok ? 'GATE PASS' : 'GATE FAIL'} · pass=${gate.pass} '
              'fail=${gate.fail} skip=${gate.skip}';
    return Container(
      width: double.infinity,
      color: color.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(
            gate == null
                ? Icons.hourglass_empty
                : (ok ? Icons.check_circle : Icons.error),
            size: 18,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResults() {
    return Container(
      color: const Color(0xFF111111),
      child: ListView(
        padding: const EdgeInsets.all(8),
        children: [
          for (final r in _results) _resultTile(r),
          if (_results.isNotEmpty) const Divider(color: Colors.white24),
          for (final line in _lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                line,
                style: const TextStyle(
                  color: Color(0xFF69F0AE),
                  fontSize: 11,
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _resultTile(ProbeResult r) {
    final color = switch (r.verdict) {
      ProbeVerdict.pass => const Color(0xFF69F0AE),
      ProbeVerdict.fail => const Color(0xFFFF5252),
      ProbeVerdict.skip => const Color(0xFFFFD740),
    };
    final tag = switch (r.verdict) {
      ProbeVerdict.pass => 'PASS',
      ProbeVerdict.fail => 'FAIL',
      ProbeVerdict.skip => 'SKIP',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '[$tag] ${r.id} ${r.name}',
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            r.detail,
            style: const TextStyle(
              color: Color(0xFFB0BEC5),
              fontSize: 11,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }

  // ── 拦截器：按 ?probe=<seq> 分桶计数 ──────────────────────────────

  int _seqOf(WebUri url) {
    final q = url.query;
    if (q.isEmpty) return 0;
    // URL 里是 ?probe=1，不是裸数字；直接 int.tryParse('probe=1') 会永远返回 null
    final raw = Uri.splitQueryString(q)['probe'];
    return raw == null ? 0 : (int.tryParse(raw) ?? 0);
  }

  void _bump(int seq, {required bool custom}) {
    final map = custom ? _hitsCustom : _hitsNormal;
    map[seq] = (map[seq] ?? 0) + 1;
  }

  Future<WebResourceResponse?> _interceptRequest(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) async {
    final epubPath = _epubPath;
    final hash = _fileHash;
    if (epubPath == null || hash == null) return null;
    final url = request.url;
    if (!EpubUrl.isBookRequest(url)) return null;
    if (!EpubUrl.belongsTo(url, hash)) return null;

    final seq = _seqOf(url);
    _bump(seq, custom: false);
    _log('拦截(常规)：${url.path} #probe=$seq');

    if (widget.forceHtmlMime &&
        url.path.toLowerCase().endsWith('.xhtml')) {
      return _asHtml(hash, url);
    }
    return _handler.handleRequest(
      epubPath: epubPath,
      fileHash: hash,
      requestUrl: url,
    );
  }

  Future<CustomSchemeResponse?> _interceptCustomScheme(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) async {
    final epubPath = _epubPath;
    final hash = _fileHash;
    if (epubPath == null || hash == null) return null;
    final url = request.url;
    if (!EpubUrl.isBookRequest(url)) return null;
    if (!EpubUrl.belongsTo(url, hash)) return null;

    final seq = _seqOf(url);
    _bump(seq, custom: true);
    _log('拦截(自定义)：${url.path} #probe=$seq');

    if (widget.forceHtmlMime &&
        url.path.toLowerCase().endsWith('.xhtml')) {
      final html = await _asHtml(hash, url);
      if (html != null) {
        return CustomSchemeResponse(
          contentType: 'text/html',
          data: html.data ?? Uint8List(0),
        );
      }
    }
    return _handler.handleRequestWithCustomScheme(
      epubPath: epubPath,
      fileHash: hash,
      requestUrl: url,
    );
  }

  /// 归因用：把 `.xhtml` 强制按 `text/html` 下发（只在本探针内，不改生产 MIME 表）。
  Future<WebResourceResponse?> _asHtml(String hash, WebUri url) async {
    final rel = EpubUrl.relativePathOf(url, hash);
    if (rel == null) return null;
    final result = await _streamService.readFileFromEpub(
      targetFilePath: rel,
    );
    return result.fold(
      (err) => WebResourceResponse(
        statusCode: 404,
        reasonPhrase: 'Not Found',
        data: Uint8List.fromList(err.codeUnits),
      ),
      (bytes) => WebResourceResponse(
        contentType: 'text/html',
        statusCode: 200,
        reasonPhrase: 'OK',
        data: bytes,
      ),
    );
  }

  // ── 运行编排 ────────────────────────────────────────────────────

  void _resetAndRun() {
    setState(() {
      _lines.clear();
      _results.clear();
      _hitsNormal.clear();
      _hitsCustom.clear();
      _gate = null;
    });
    final webView = _controllerRef;
    if (webView != null) unawaited(_runAll(webView));
  }

  InAppWebViewController? _controllerRef;

  Future<void> _runAll(InAppWebViewController controller) async {
    if (_running || !_prepared) return;
    _running = true;
    _controllerRef = controller;

    final hash = _fileHash!;
    for (final c in _cases) {
      // safeWidth/safeHeight 传 0：让 JS 实测 iframe 盒宽高。
      // 外部推算会有几 px 偏差（Stage 0 实测 353 vs 推算 360）。
      final cfg = {
        'safeWidth': 0,
        'safeHeight': 0,
        'columnGap': 0,
        'zoom': 1.0,
        'fontSize': 18.0,
        'surfaceColor': kReaderPaperHex,
        'textColor': kReaderInkHex,
        'probeOutline': '3px',
      };
      final url = '${EpubUrl.fileUrl(hash, c.href)}?probe=${c.seq}';
      final sw = Stopwatch()..start();

      Map<String, dynamic>? payload;
      try {
        final res = await controller
            .callAsyncJavaScript(
              functionBody:
                  'return await window.__probe.run(frameUrl, cfgJson, cssText, seq, mimeHint);',
              arguments: {
                'frameUrl': url,
                'cfgJson': jsonEncode(cfg),
                'cssText': kReaderAllCss,
                'seq': c.seq,
                'mimeHint': c.mime,
              },
            )
            .timeout(const Duration(seconds: 9));
        if (res?.error != null) _log('JS 错误：${res!.error}');
        final decoded = decodeJsPayload(res?.value);
        if (decoded is Map) {
          payload = decoded.map((k, v) => MapEntry('$k', v));
        }
      } on TimeoutException {
        _log('case ${c.seq}: callAsyncJavaScript 9s 超时，转轮询');
      } catch (e) {
        _log('case ${c.seq}: callAsyncJavaScript 不可用（$e），转轮询');
      }

      payload ??= await _pollFallback(controller, c.seq);
      payload?['hits'] = {
        'normal': _hitsNormal[c.seq] ?? 0,
        'custom': _hitsCustom[c.seq] ?? 0,
      };

      if (payload == null) {
        _log('case ${c.seq}: 取不到测量结果（onload 超时或脚本异常）');
        if (!mounted) return;
        setState(() {
          _results.addAll([
            ProbeResult(
              seq: c.seq,
              id: '${c.seq <= 1 ? 'a' : 'b'}1',
              name: '① 章节文档可读 / 正文非空',
              verdict: ProbeVerdict.fail,
              detail:
                  '无结果 · ${c.ext} · ${c.href} · '
                  '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s',
            ),
          ]);
        });
        continue;
      }

      final runResults = evaluateRun(
        payload,
        seq: c.seq,
        hasPrevRun: c.seq > 1,
      );
      if (!mounted) return;
      setState(() => _results.addAll(runResults));
      _log('case ${c.seq} 完成：${runResults.where((r) => r.isFail).length} 项 FAIL');
    }

    await _writeGate(controller);
    _running = false;
  }

  /// `callAsyncJavaScript` 不可用时的回退：读 `window.__probe.snapshot()`。
  Future<Map<String, dynamic>?> _pollFallback(
    InAppWebViewController controller,
    int seq,
  ) async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted) return null;
      try {
        final raw = await controller.evaluateJavascript(
          source: 'JSON.stringify(window.__probe.snapshot())',
        );
        final decoded = decodeJsPayload(raw);
        if (decoded is Map) {
          final runs = decoded['runs'];
          if (runs is List) {
            for (final r in runs) {
              if (r is Map && r['seq'] == seq) {
                return r.map((k, v) => MapEntry('$k', v));
              }
            }
          }
        }
      } catch (_) {
        // 页面还在导航时 evaluate 可能失败，继续轮询
      }
    }
    return null;
  }

  /// 把汇总写给 CDP，供 `Runtime.evaluate` 一次抄全量。
  Future<void> _writeGate(InAppWebViewController controller) async {
    final gate = ProbeGate.compute(_results);
    if (mounted) setState(() => _gate = gate);

    final payload = jsonEncode({
      'ok': gate.ok,
      'pass': gate.pass,
      'fail': gate.fail,
      'skip': gate.skip,
      'notCovered': gate.notCovered,
      'results': [
        for (final r in _results)
          {
            'seq': r.seq,
            'id': r.id,
            'name': r.name,
            'verdict': r.verdict.name,
            'detail': r.detail,
          },
      ],
    });
    try {
      await controller.evaluateJavascript(
        source: 'window.__probe.gate = $payload; window.__probe.done = true;',
      );
    } catch (e) {
      _log('写 gate 失败：$e');
    }
    _log('汇总：$gate');
  }
}
