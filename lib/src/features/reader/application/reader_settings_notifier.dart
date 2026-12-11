import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/providers/shared_preferences_provider.dart';
import '../domain/reader_settings.dart';

/// 阅读器设置的读写中心（prefs 的唯一入口）。
class ReaderSettingsNotifier extends Notifier<ReaderSettings> {
  // prefs 的键。集中在这里，避免字符串散落各处的拼写错误
  static const _kZoom = 'reader_zoom';
  static const _kMarginTop = 'reader_margin_top';
  static const _kMarginBottom = 'reader_margin_bottom';
  static const _kMarginLeft = 'reader_margin_left';
  static const _kMarginRight = 'reader_margin_right';
  static const _kThemeIndex = 'reader_theme_index';

  /// 外链策略 / 是否处理书内链接。
  static const _kLinkHandling = 'reader_link_handling';
  static const _kHandleIntraLink = 'reader_handle_intra_link';

  /// 翻页动画 / 音量键翻页。
  static const _kPageAnimation = 'reader_page_animation';
  static const _kVolumeKeyTurnsPage = 'reader_volume_key_turns_page';

  static const _kLineHeight = 'reader_line_height';
  static const _kParagraphSpacing = 'reader_para_spacing';
  static const _kTextIndent = 'reader_text_indent';
  static const _kTextAlign = 'reader_text_align';
  static const _kFontFamily = 'reader_font_family';

  /// 落盘的最小间隔。
  static const _minWriteInterval = Duration(milliseconds: 100);

  DateTime? _lastWriteAt;
  Timer? _trailing;

  /// 待落盘的键值（同一帧内多次改同一个键，只保留最后一次）。
  final Map<String, Object> _dirty = {};

  @override
  ReaderSettings build() {
    // 这里必须同步读。
    final prefs = ref.watch(sharedPreferencesProvider);

    // prefs 里没有这个键时返回 null，所以每个字段都要给默认值兜底。
    return ReaderSettings(
      zoom: _sanitizeDouble(
        prefs.getDouble(_kZoom),
        fallback: 1.0,
        min: ReaderSettings.minZoom,
        max: ReaderSettings.maxZoom,
      ),
      marginTop: _sanitizeDouble(prefs.getDouble(_kMarginTop), fallback: 24.0),
      marginBottom: _sanitizeDouble(
        prefs.getDouble(_kMarginBottom),
        fallback: 40.0,
      ),
      marginLeft: _sanitizeDouble(
        prefs.getDouble(_kMarginLeft),
        fallback: 20.0,
      ),
      marginRight: _sanitizeDouble(
        prefs.getDouble(_kMarginRight),
        fallback: 20.0,
      ),
      // 用 fromIndex 而不是 values[index]：prefs 里可能是旧版本的脏数据。
      themeIndex: ReaderThemePreset.fromIndex(prefs.getInt(_kThemeIndex)).index,

      // 同样是「下标 + 兜底」：prefs 里可能是被删掉的枚举值。
      linkHandling: ReaderLinkHandling.fromIndex(prefs.getInt(_kLinkHandling)),
      // getBool 返回 null 时给 true（默认处理书内跳转）
      handleIntraLink: prefs.getBool(_kHandleIntraLink) ?? true,

      // 翻页动画默认滑动；
      pageAnimation: ReaderPageAnimation.fromIndex(
        prefs.getInt(_kPageAnimation),
      ),
      volumeKeyTurnsPage: prefs.getBool(_kVolumeKeyTurnsPage) ?? false,

      // 排版细节。
      lineHeight: _sanitizeDouble(
        prefs.getDouble(_kLineHeight),
        fallback: 1.8,
        min: ReaderSettings.minLineHeight,
        max: ReaderSettings.maxLineHeight,
      ),
      paragraphSpacing: _sanitizeDouble(
        prefs.getDouble(_kParagraphSpacing),
        fallback: 0.9,
        min: ReaderSettings.minParagraphSpacing,
        max: ReaderSettings.maxParagraphSpacing,
      ),
      textIndent: _sanitizeDouble(
        prefs.getDouble(_kTextIndent),
        fallback: 2.0,
        min: ReaderSettings.minTextIndent,
        max: ReaderSettings.maxTextIndent,
      ),
      textAlign: ReaderTextAlign.fromIndex(prefs.getInt(_kTextAlign)),
      fontFamily: ReaderFontFamily.fromIndex(prefs.getInt(_kFontFamily)),
    );
  }

  /// 同步拿 prefs。
  SharedPreferences get _prefs => ref.read(sharedPreferencesProvider);

  // 写入方法。统一模式：先改 state（UI 实时），再排队落盘

  Future<void> setZoom(double value) async {
    final next = value.clamp(ReaderSettings.minZoom, ReaderSettings.maxZoom);
    if (next == state.zoom) return;

    state = state.copyWith(zoom: next);
    _queueWrite(_kZoom, next);
  }

  Future<void> setMargins({
    double? top,
    double? bottom,
    double? left,
    double? right,
  }) async {
    final next = state.copyWith(
      marginTop: _clampMargin(top),
      marginBottom: _clampMargin(bottom),
      marginLeft: _clampMargin(left),
      marginRight: _clampMargin(right),
    );
    if (next == state) return;

    state = next;

    // 一次拖动只改一个方向，但接口允许批量 —— 同一帧内的多个键 会在 [_dirty] 里合并，最终一次写盘。
    if (top != null) _queueWrite(_kMarginTop, next.marginTop);
    if (bottom != null) _queueWrite(_kMarginBottom, next.marginBottom);
    if (left != null) _queueWrite(_kMarginLeft, next.marginLeft);
    if (right != null) _queueWrite(_kMarginRight, next.marginRight);
  }

  Future<void> setThemeIndex(int index) async {
    final safe = ReaderThemePreset.fromIndex(index).index;
    if (safe == state.themeIndex) {
      // 越界输入被夹回当前值时 state 没变，但 prefs 里可能还是那个脏值：
      // 仍然落盘一次，保证下次冷启动读到的与内存一致。
      if (safe != index) _queueWrite(_kThemeIndex, safe);
      return;
    }

    state = state.copyWith(themeIndex: safe);
    _queueWrite(_kThemeIndex, safe);
  }

  /// 外链策略。
  Future<void> setLinkHandling(ReaderLinkHandling value) async {
    if (value == state.linkHandling) return;

    state = state.copyWith(linkHandling: value);
    _queueWrite(_kLinkHandling, value.index);
  }

  /// 关掉后，点书内链接会退化成普通点击（翻页）。
  Future<void> setHandleIntraLink(bool value) async {
    if (value == state.handleIntraLink) return;

    state = state.copyWith(handleIntraLink: value);
    _queueWrite(_kHandleIntraLink, value);
  }

  /// 翻页动画：无 / 滑动。
  Future<void> setPageAnimation(ReaderPageAnimation value) async {
    if (value == state.pageAnimation) return;

    state = state.copyWith(pageAnimation: value);
    _queueWrite(_kPageAnimation, value.index);
  }

  /// 音量键翻页（仅 Android）。
  Future<void> setVolumeKeyTurnsPage(bool value) async {
    if (value == state.volumeKeyTurnsPage) return;

    state = state.copyWith(volumeKeyTurnsPage: value);
    _queueWrite(_kVolumeKeyTurnsPage, value);
  }

  // 排版细节

  Future<void> setLineHeight(double value) async {
    final next = value.clamp(
      ReaderSettings.minLineHeight,
      ReaderSettings.maxLineHeight,
    );
    if (next == state.lineHeight) return;

    state = state.copyWith(lineHeight: next);
    _queueWrite(_kLineHeight, next);
  }

  Future<void> setParagraphSpacing(double value) async {
    final next = value.clamp(
      ReaderSettings.minParagraphSpacing,
      ReaderSettings.maxParagraphSpacing,
    );
    if (next == state.paragraphSpacing) return;

    state = state.copyWith(paragraphSpacing: next);
    _queueWrite(_kParagraphSpacing, next);
  }

  Future<void> setTextIndent(double value) async {
    final next = value.clamp(
      ReaderSettings.minTextIndent,
      ReaderSettings.maxTextIndent,
    );
    if (next == state.textIndent) return;

    state = state.copyWith(textIndent: next);
    _queueWrite(_kTextIndent, next);
  }

  Future<void> setTextAlign(ReaderTextAlign value) async {
    if (value == state.textAlign) return;

    state = state.copyWith(textAlign: value);
    _queueWrite(_kTextAlign, value.index);
  }

  Future<void> setFontFamily(ReaderFontFamily value) async {
    if (value == state.fontFamily) return;

    state = state.copyWith(fontFamily: value);
    _queueWrite(_kFontFamily, value.index);
  }

  /// 立刻把还在队列里的设置写盘（页面退出 / 滑杆松手时调）。
  Future<void> flush() async {
    _trailing?.cancel();
    _trailing = null;
    await _writeDirty();
  }

  // 内部

  /// 把一次改动排进队列。
  void _queueWrite(String key, Object value) {
    _dirty[key] = value;

    final now = DateTime.now();
    final since = _lastWriteAt == null ? null : now.difference(_lastWriteAt!);

    if (since == null || since >= _minWriteInterval) {
      _lastWriteAt = now;
      unawaited(_writeDirty());
      return;
    }

    // 窗口内：等窗口结束再写一次「最新值」。
    _trailing?.cancel();
    _trailing = Timer(_minWriteInterval - since, () {
      _lastWriteAt = DateTime.now();
      unawaited(_writeDirty());
    });
  }

  Future<void> _writeDirty() async {
    if (_dirty.isEmpty) return;

    // 先取快照再清空：写入期间新的改动会重新进队列，不会被这次写覆盖掉。
    final batch = Map<String, Object>.of(_dirty);
    _dirty.clear();

    try {
      for (final entry in batch.entries) {
        final value = entry.value;
        if (value is double) {
          await _prefs.setDouble(entry.key, value);
        } else if (value is int) {
          await _prefs.setInt(entry.key, value);
        } else if (value is bool) {
          // 链接开关是布尔值。
          await _prefs.setBool(entry.key, value);
        }
      }
    } catch (e) {
      // 设置写盘失败不该影响阅读，记一条日志即可。
      debugPrint('保存阅读设置失败（内存里已生效）：$e');
    }
  }

  /// 读 prefs 时的兜底：null / NaN / 越界一律回落到默认值。
  static double _sanitizeDouble(
    double? raw, {
    required double fallback,
    double min = ReaderSettings.minMargin,
    double max = ReaderSettings.maxMargin,
  }) {
    if (raw == null || raw.isNaN || raw.isInfinite) return fallback;
    return raw.clamp(min, max);
  }

  static double? _clampMargin(double? value) {
    if (value == null) return null;
    return value.clamp(ReaderSettings.minMargin, ReaderSettings.maxMargin);
  }
}

/// 全局单例。
final readerSettingsProvider =
    NotifierProvider<ReaderSettingsNotifier, ReaderSettings>(
      ReaderSettingsNotifier.new,
    );
