import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';

import '../../../reader/domain/reader_settings.dart';

/// 翻页相关的设置：动画风格 + 音量键。
class ReaderPageTurnSelector extends StatelessWidget {
  final ReaderSettings settings;
  final ValueChanged<ReaderPageAnimation> onAnimationChanged;
  final ValueChanged<bool> onVolumeKeyChanged;

  const ReaderPageTurnSelector({
    super.key,
    required this.settings,
    required this.onAnimationChanged,
    required this.onVolumeKeyChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final supportsVolumeKey =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Row(
            children: [
              Icon(Icons.auto_awesome_motion, size: 20, color: muted),
              const SizedBox(width: 16),
              Expanded(child: Text('翻页动画', style: theme.textTheme.bodyMedium)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 0, 20, 8),
          child: Text(
            '低端机上如果掉帧，可以关掉动画',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SegmentedButton<ReaderPageAnimation>(
            segments: const [
              ButtonSegment(
                value: ReaderPageAnimation.none,
                label: Text('无'),
                icon: Icon(Icons.not_interested_outlined, size: 16),
              ),
              ButtonSegment(
                value: ReaderPageAnimation.slide,
                label: Text('滑动'),
                icon: Icon(Icons.swipe_left_alt, size: 16),
              ),
            ],
            selected: {settings.pageAnimation},
            showSelectedIcon: false,
            onSelectionChanged: (selection) {
              if (selection.isEmpty) return;
              onAnimationChanged(selection.first);
            },
          ),
        ),

        // 音量键：只有 Android 有这个能力
        SwitchListTile(
          value: supportsVolumeKey && settings.volumeKeyTurnsPage,
          // 非 Android 直接禁用，避免用户开了却毫无效果
          onChanged: supportsVolumeKey ? onVolumeKeyChanged : null,
          secondary: Icon(Icons.volume_down_outlined, size: 20, color: muted),
          title: const Text('音量键翻页'),
          subtitle: Text(supportsVolumeKey ? '上键上一页、下键下一页' : '仅 Android 支持'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        ),
      ],
    );
  }
}
