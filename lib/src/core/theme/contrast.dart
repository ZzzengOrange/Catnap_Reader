/// WCAG 对比度计算。
library;

import 'dart:math' as math;

/// AA 级正文最低对比度
const double kWcagAa = 4.5;

/// AAA 级正文最低对比度
const double kWcagAaa = 7.0;

/// 两个 ARGB 颜色的对比度。
double contrastRatioForArgb(int argb1, int argb2) {
  final l1 = _luminance(argb1);
  final l2 = _luminance(argb2);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

/// 两个 `#RRGGBB` / `#AARRGGBB` 颜色的对比度。
double contrastRatioForHex(String hex1, String hex2) =>
    contrastRatioForArgb(parseArgbHex(hex1), parseArgbHex(hex2));

/// `#RRGGBB` → 不透明 ARGB int。
int parseArgbHex(String hex) {
  var value = hex.trim();
  if (value.startsWith('#')) value = value.substring(1);
  if (value.length == 6) value = 'FF$value';
  if (value.length != 8) {
    throw FormatException('非法颜色（需要 #RRGGBB）：$hex');
  }
  final parsed = int.tryParse(value, radix: 16);
  if (parsed == null) throw FormatException('非法颜色：$hex');
  return parsed;
}

/// 相对亮度（0.0–1.0）
double _luminance(int argb) {
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  return 0.2126 * _linearize(r) +
      0.7152 * _linearize(g) +
      0.0722 * _linearize(b);
}

/// sRGB 通道线性化（输入 0–255）
double _linearize(int channel) {
  final v = channel / 255.0;
  return v <= 0.03928
      ? v / 12.92
      : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
}
