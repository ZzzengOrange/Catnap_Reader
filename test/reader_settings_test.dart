import 'package:catnap/src/features/reader/domain/reader_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// 设置模型 + 主题预设的回归测试。
void main() {
  group('ReaderSettings', () {
    test('默认值就是第 6 章以来的观感（标准纸色 + 100% 字号）', () {
      const settings = ReaderSettings();
      expect(settings.zoom, 1.0);
      expect(settings.preset, ReaderThemePreset.standard);
      expect(settings.marginTop, 24.0);
      expect(settings.marginLeft, 20.0);
      expect(settings.lineHeight, 1.8);
      expect(settings.paragraphSpacing, 0.9);
      expect(settings.textIndent, 2.0);
      expect(settings.textAlign, ReaderTextAlign.justify);
      expect(settings.fontFamily, ReaderFontFamily.system);
    });

    test('copyWith 只改指定字段', () {
      const settings = ReaderSettings();
      final bigger = settings.copyWith(zoom: 1.5);

      expect(bigger.zoom, 1.5);
      expect(bigger.marginTop, settings.marginTop);
      expect(bigger.themeIndex, settings.themeIndex);
      // 原对象没被改（不可变）
      expect(settings.zoom, 1.0);
    });

    test('值相等：同内容相等，改一个字段就不等', () {
      const a = ReaderSettings(zoom: 1.2, marginTop: 30);
      const b = ReaderSettings(zoom: 1.2, marginTop: 30);
      const c = ReaderSettings(zoom: 1.3, marginTop: 30);

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == c, isFalse);
    });

    test('sameLayoutAs 只看布局维度，不看颜色', () {
      const a = ReaderSettings(themeIndex: 0);
      const b = ReaderSettings(themeIndex: 3);

      expect(a.sameLayoutAs(b), isTrue, reason: '只换主题不影响分页');
      expect(a.sameLayoutAs(b.copyWith(zoom: 1.4)), isFalse);
      expect(a.sameLayoutAs(b.copyWith(marginLeft: 40)), isFalse);
      // 排版细节同样会改变每页字数，必须算布局维度
      expect(a.sameLayoutAs(b.copyWith(lineHeight: 2.2)), isFalse);
      expect(a.sameLayoutAs(b.copyWith(textIndent: 0)), isFalse);
    });

    test('preset 对越界下标做兜底', () {
      expect(
        const ReaderSettings(themeIndex: 99).preset,
        ReaderThemePreset.standard,
      );
      expect(
        const ReaderSettings(themeIndex: -1).preset,
        ReaderThemePreset.standard,
      );
      expect(
        const ReaderSettings(themeIndex: 3).preset,
        ReaderThemePreset.night,
      );
    });

    test('链接默认值：外链要问、书内跳转要处理', () {
      const settings = ReaderSettings();
      expect(settings.linkHandling, ReaderLinkHandling.ask);
      expect(settings.handleIntraLink, isTrue);
    });

    test('copyWith 能单独改链接策略，不动排版', () {
      const settings = ReaderSettings(zoom: 1.2, themeIndex: 2);
      final next = settings.copyWith(
        linkHandling: ReaderLinkHandling.never,
        handleIntraLink: false,
      );

      expect(next.linkHandling, ReaderLinkHandling.never);
      expect(next.handleIntraLink, isFalse);
      expect(next.zoom, 1.2);
      expect(next.themeIndex, 2);
      // 链接策略不属于「布局维度」
      expect(next.sameLayoutAs(settings), isTrue);
    });

    test('相等性把链接字段算进去', () {
      const a = ReaderSettings();
      const b = ReaderSettings(linkHandling: ReaderLinkHandling.always);
      expect(a == b, isFalse);
      expect(a.hashCode == b.hashCode, isFalse);
    });
  });

  group('ReaderLinkHandling', () {
    test('声明顺序就是持久化的 int（只能追加）', () {
      expect(ReaderLinkHandling.values, [
        ReaderLinkHandling.ask,
        ReaderLinkHandling.always,
        ReaderLinkHandling.never,
      ]);
      expect(ReaderLinkHandling.never.index, 2);
    });

    test('fromIndex 对 null / 越界一律回落到 ask', () {
      expect(ReaderLinkHandling.fromIndex(null), ReaderLinkHandling.ask);
      expect(ReaderLinkHandling.fromIndex(99), ReaderLinkHandling.ask);
      expect(ReaderLinkHandling.fromIndex(-1), ReaderLinkHandling.ask);
      expect(ReaderLinkHandling.fromIndex(2), ReaderLinkHandling.never);
    });

    test('每个策略都有中文标签', () {
      for (final value in ReaderLinkHandling.values) {
        expect(value.label, isNotEmpty);
      }
    });
  });

  group('ReaderPageAnimation（第 13 章）', () {
    test('默认是滑动；音量键翻页默认关闭', () {
      const settings = ReaderSettings();
      expect(settings.pageAnimation, ReaderPageAnimation.slide);
      expect(settings.pageAnimation.enabled, isTrue);
      expect(settings.volumeKeyTurnsPage, isFalse);
    });

    test('fromIndex 对 null / 越界回落到 slide', () {
      expect(ReaderPageAnimation.fromIndex(null), ReaderPageAnimation.slide);
      expect(ReaderPageAnimation.fromIndex(99), ReaderPageAnimation.slide);
      expect(ReaderPageAnimation.fromIndex(-1), ReaderPageAnimation.slide);
      expect(ReaderPageAnimation.fromIndex(0), ReaderPageAnimation.none);
      expect(ReaderPageAnimation.none.enabled, isFalse);
    });

    test('copyWith 能单独改动画与音量键，不动排版', () {
      const settings = ReaderSettings(zoom: 1.3);
      final next = settings.copyWith(
        pageAnimation: ReaderPageAnimation.none,
        volumeKeyTurnsPage: true,
      );

      expect(next.pageAnimation, ReaderPageAnimation.none);
      expect(next.volumeKeyTurnsPage, isTrue);
      expect(next.zoom, 1.3);
      // 动画开关不影响分页
      expect(next.sameLayoutAs(settings), isTrue);
      expect(next == settings, isFalse);
    });
  });

  group('ReaderThemePreset', () {
    test('声明顺序就是持久化的 int（改动会导致老用户设置错位）', () {
      expect(ReaderThemePreset.values, [
        ReaderThemePreset.standard,
        ReaderThemePreset.sepia,
        ReaderThemePreset.matcha,
        ReaderThemePreset.night,
      ]);
      expect(ReaderThemePreset.night.index, 3);
    });

    test('fromIndex 处理 null / 越界 / 负数', () {
      expect(ReaderThemePreset.fromIndex(null), ReaderThemePreset.standard);
      expect(ReaderThemePreset.fromIndex(99), ReaderThemePreset.standard);
      expect(ReaderThemePreset.fromIndex(-3), ReaderThemePreset.standard);
      expect(ReaderThemePreset.fromIndex(1), ReaderThemePreset.sepia);
    });

    test('每个预设都有合法的 #RRGGBB 颜色和中文标签', () {
      for (final preset in ReaderThemePreset.all) {
        expect(
          RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(preset.surfaceHex),
          isTrue,
          reason: '${preset.name} 的纸色格式不对',
        );
        expect(
          RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(preset.onSurfaceHex),
          isTrue,
          reason: '${preset.name} 的墨色格式不对',
        );
        expect(preset.label, isNotEmpty);
      }
    });

    test('夜间不是纯黑配纯白（对比度过高会看累）', () {
      expect(ReaderThemePreset.night.surfaceHex, '#1A1A1A');
      expect(ReaderThemePreset.night.onSurfaceHex, '#C9C9C9');
    });
  });
}
