import 'package:catnap/src/core/theme/contrast.dart';
import 'package:catnap/src/features/reader/domain/reader_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// 颜色对比度的回归测试。
void main() {
  group('contrastRatio', () {
    test('黑白 = 21:1，同色 = 1:1', () {
      expect(contrastRatioForArgb(0xFF000000, 0xFFFFFFFF), closeTo(21.0, 0.01));
      expect(
        contrastRatioForArgb(0xFF123456, 0xFF123456),
        closeTo(1.0, 0.0001),
      );
    });

    test('顺序无关：A vs B 和 B vs A 结果相同', () {
      const a = 0xFFFBF8F3;
      const b = 0xFF2B2B2B;
      expect(
        contrastRatioForArgb(a, b),
        closeTo(contrastRatioForArgb(b, a), 1e-9),
      );
    });

    test('非法颜色抛 FormatException，而不是悄悄返回 0', () {
      expect(() => parseArgbHex('#fff'), throwsFormatException);
      expect(() => parseArgbHex('nope'), throwsFormatException);
    });
  });

  group('ReaderThemePreset', () {
    test('所有主题的正文对比度都达到 WCAG AA（4.5:1）', () {
      for (final preset in ReaderThemePreset.values) {
        expect(
          preset.contrastRatio,
          greaterThanOrEqualTo(kWcagAa),
          reason: '主题「${preset.label}」对比度不足，久读会吃力',
        );
        expect(preset.passesAa, isTrue);
      }
    });
  });
}
