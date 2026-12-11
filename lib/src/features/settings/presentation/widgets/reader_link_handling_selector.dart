import 'package:flutter/material.dart';

import '../../../reader/domain/reader_settings.dart';

/// 链接处理设置：外链三态 + 书内跳转开关。
class ReaderLinkHandlingSelector extends StatelessWidget {
  final ReaderSettings settings;

  /// 外链策略变化。
  final ValueChanged<ReaderLinkHandling> onHandlingChanged;

  /// 书内跳转开关。
  final ValueChanged<bool> onIntraLinkChanged;

  const ReaderLinkHandlingSelector({
    super.key,
    required this.settings,
    required this.onHandlingChanged,
    required this.onIntraLinkChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Row(
            children: [
              Icon(Icons.open_in_new, size: 20, color: muted),
              const SizedBox(width: 16),
              Expanded(
                child: Text('打开外部链接', style: theme.textTheme.bodyMedium),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 0, 20, 8),
          child: Text(
            '「从不打开」时，点外链会当作普通点击翻页',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SegmentedButton<ReaderLinkHandling>(
            // 三个中文短标签在窄屏上也放得下
            segments: const [
              ButtonSegment(
                value: ReaderLinkHandling.ask,
                label: Text('询问'),
                icon: Icon(Icons.help_outline, size: 16),
              ),
              ButtonSegment(
                value: ReaderLinkHandling.always,
                label: Text('总是'),
                icon: Icon(Icons.launch, size: 16),
              ),
              ButtonSegment(
                value: ReaderLinkHandling.never,
                label: Text('从不'),
                icon: Icon(Icons.block, size: 16),
              ),
            ],
            selected: {settings.linkHandling},
            showSelectedIcon: false,
            onSelectionChanged: (selection) {
              if (selection.isEmpty) return;
              onHandlingChanged(selection.first);
            },
          ),
        ),
        SwitchListTile(
          value: settings.handleIntraLink,
          onChanged: onIntraLinkChanged,
          secondary: Icon(Icons.link, size: 20, color: muted),
          title: const Text('处理书内跳转'),
          subtitle: const Text('脚注、目录式内链直接跳到对应位置'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        ),
      ],
    );
  }
}
