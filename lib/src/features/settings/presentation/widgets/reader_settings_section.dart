import 'package:flutter/material.dart';

import '../../../reader/domain/reader_settings.dart';

/// 阅读设置区：字号 + 四个页边距 + 主题色。
class ReaderSettingsSection extends StatelessWidget {
  final ReaderSettings settings;

  /// 字号变化（拖动过程中会高频触发）。
  final ValueChanged<double> onZoomChanged;

  /// 页边距变化。
  final void Function({
    double? top,
    double? bottom,
    double? left,
    double? right,
  })
  onMarginsChanged;

  /// 主题选择（一次性动作，不是连续拖动）。
  final ValueChanged<int> onThemeChanged;

  /// 排版细节。
  final ValueChanged<double> onLineHeightChanged;
  final ValueChanged<double> onParagraphSpacingChanged;
  final ValueChanged<double> onTextIndentChanged;
  final ValueChanged<ReaderTextAlign> onTextAlignChanged;
  final ValueChanged<ReaderFontFamily> onFontFamilyChanged;

  /// 松手 / 点选等「这一次交互结束」的信号。
  final VoidCallback onInteractionEnd;

  const ReaderSettingsSection({
    super.key,
    required this.settings,
    required this.onZoomChanged,
    required this.onMarginsChanged,
    required this.onThemeChanged,
    required this.onLineHeightChanged,
    required this.onParagraphSpacingChanged,
    required this.onTextIndentChanged,
    required this.onTextAlignChanged,
    required this.onFontFamilyChanged,
    required this.onInteractionEnd,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // 字号
        _SliderTile(
          icon: Icons.format_size,
          label: '字号',
          // 存的是倍数，显示成百分数对用户更直观
          valueLabel: '${(settings.zoom * 100).round()}%',
          value: settings.zoom,
          min: ReaderSettings.minZoom,
          max: ReaderSettings.maxZoom,
          onChanged: onZoomChanged,
          onChangeEnd: (_) => onInteractionEnd(),
        ),

        // 排版细节
        _SliderTile(
          icon: Icons.format_line_spacing,
          label: '行距',
          valueLabel: '${settings.lineHeight.toStringAsFixed(1)}×',
          value: settings.lineHeight,
          min: ReaderSettings.minLineHeight,
          max: ReaderSettings.maxLineHeight,
          onChanged: onLineHeightChanged,
          onChangeEnd: (_) => onInteractionEnd(),
        ),
        _SliderTile(
          icon: Icons.vertical_distribute,
          label: '段间距',
          valueLabel: '${settings.paragraphSpacing.toStringAsFixed(1)} em',
          value: settings.paragraphSpacing,
          min: ReaderSettings.minParagraphSpacing,
          max: ReaderSettings.maxParagraphSpacing,
          onChanged: onParagraphSpacingChanged,
          onChangeEnd: (_) => onInteractionEnd(),
        ),
        _SliderTile(
          icon: Icons.short_text,
          label: '首行缩进',
          valueLabel: '${settings.textIndent.toStringAsFixed(1)} 字',
          value: settings.textIndent,
          min: ReaderSettings.minTextIndent,
          max: ReaderSettings.maxTextIndent,
          onChanged: onTextIndentChanged,
          onChangeEnd: (_) => onInteractionEnd(),
        ),

        // 页边距
        _SliderTile(
          icon: Icons.vertical_align_top,
          label: '上边距',
          valueLabel: settings.marginTop.round().toString(),
          value: settings.marginTop,
          min: ReaderSettings.minMargin,
          max: ReaderSettings.maxMargin,
          onChanged: (v) => onMarginsChanged(top: v),
          onChangeEnd: (_) => onInteractionEnd(),
        ),
        _SliderTile(
          icon: Icons.vertical_align_bottom,
          label: '下边距',
          valueLabel: settings.marginBottom.round().toString(),
          value: settings.marginBottom,
          min: ReaderSettings.minMargin,
          max: ReaderSettings.maxMargin,
          onChanged: (v) => onMarginsChanged(bottom: v),
          onChangeEnd: (_) => onInteractionEnd(),
        ),
        _SliderTile(
          icon: Icons.format_indent_increase,
          label: '左边距',
          valueLabel: settings.marginLeft.round().toString(),
          value: settings.marginLeft,
          min: ReaderSettings.minMargin,
          max: ReaderSettings.maxMargin,
          onChanged: (v) => onMarginsChanged(left: v),
          onChangeEnd: (_) => onInteractionEnd(),
        ),
        _SliderTile(
          icon: Icons.format_indent_decrease,
          label: '右边距',
          valueLabel: settings.marginRight.round().toString(),
          value: settings.marginRight,
          min: ReaderSettings.minMargin,
          max: ReaderSettings.maxMargin,
          onChanged: (v) => onMarginsChanged(right: v),
          onChangeEnd: (_) => onInteractionEnd(),
        ),

        // 字体 / 对齐
        _ChoiceRow<ReaderFontFamily>(
          icon: Icons.font_download_outlined,
          label: '字体',
          values: ReaderFontFamily.values,
          selected: settings.fontFamily,
          labelOf: (value) => value.label,
          onChanged: onFontFamilyChanged,
        ),
        _ChoiceRow<ReaderTextAlign>(
          icon: Icons.format_align_justify,
          label: '对齐',
          values: ReaderTextAlign.values,
          selected: settings.textAlign,
          labelOf: (value) => value.label,
          onChanged: onTextAlignChanged,
        ),

        // 主题色
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Row(
            children: [
              const Icon(Icons.palette_outlined, size: 20),
              const SizedBox(width: 16),
              Text('阅读主题', style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final preset in ReaderThemePreset.all)
                _ThemeChip(
                  preset: preset,
                  selected: settings.preset == preset,
                  onTap: () => onThemeChanged(preset.index),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一行「图标 + 标题 + 当前值 + 滑杆」。
class _SliderTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  const _SliderTile({
    required this.icon,
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 16),
              Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
              Text(
                valueLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  // 数字用等宽字形：拖动时数字宽度不变，不会左右抖
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          Slider(
            // clamp 一次：设置里存的值理论上合法，但越界值不该让 Slider 断言失败（prefs 是外部输入，永远要防一手）
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ],
      ),
    );
  }
}

/// 一行「图标 + 标题 + 一组 ChoiceChip」。
class _ChoiceRow<T> extends StatelessWidget {
  final IconData icon;
  final String label;
  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onChanged;

  const _ChoiceRow({
    required this.icon,
    required this.label,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 16),
              Text(label, style: theme.textTheme.bodyMedium),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final value in values)
                ChoiceChip(
                  label: Text(labelOf(value)),
                  selected: value == selected,
                  onSelected: (_) => onChanged(value),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 一个主题色的小方块：上半部分用该主题的纸色/墨色画「文」字，让用户在点下去之前就能看出对比度。
class _ThemeChip extends StatelessWidget {
  final ReaderThemePreset preset;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeChip({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  /// `#RRGGBB` → [Color]。
  Color _hex(String hex) {
    final value = hex.startsWith('#') ? hex.substring(1) : hex;
    final parsed = int.tryParse('FF$value', radix: 16);
    return parsed == null ? Colors.white : Color(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final bg = _hex(preset.surfaceHex);
    final fg = _hex(preset.onSurfaceHex);
    final ratio = preset.contrastRatio;
    final ratioText = '${ratio.toStringAsFixed(1)}:1';

    return Tooltip(
      message: preset.passesAa
          ? '对比度 $ratioText（达到 WCAG AA 正文标准）'
          : '对比度 $ratioText（低于 4.5:1，久读可能吃力）',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 76,
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            children: [
              Text('文', style: TextStyle(color: fg, fontSize: 20)),
              const SizedBox(height: 4),
              Text(preset.label, style: TextStyle(color: fg, fontSize: 11)),
              const SizedBox(height: 2),
              // 把"对比度"这个工程指标直接摆给用户看，而不是只靠肉眼看
              Text(
                ratioText,
                style: TextStyle(
                  color: fg.withValues(alpha: 0.65),
                  fontSize: 9,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
