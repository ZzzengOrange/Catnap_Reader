import 'package:flutter/material.dart';

import '../../application/progress_log.dart';

/// 纯展示的进度对话框。
class ProgressDialog extends StatelessWidget {
  final String title;

  /// 0.0–1.0。
  final double? progress;

  final bool isCompleted;

  /// 已经发生的日志（按时间正序；
  final List<ProgressLog> logs;

  final VoidCallback? onClose;

  const ProgressDialog({
    super.key,
    required this.title,
    required this.progress,
    required this.isCompleted,
    required this.logs,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LinearProgressIndicator(
              value: isCompleted ? 1.0 : progress,
              minHeight: 4,
            ),
            const SizedBox(height: 12),
            if (logs.isEmpty)
              Text(
                '准备中…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ListView.separated(
                  shrinkWrap: true,
                  // reverse + 倒序取：最新一条在底部，新消息自然出现在视野里
                  reverse: true,
                  itemCount: logs.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final item = logs[logs.length - 1 - index];
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _iconFor(item.type, theme),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.message,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: _colorFor(item.type, theme),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (isCompleted)
          TextButton(
            onPressed: onClose ?? () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
      ],
    );
  }

  static Icon _iconFor(ProgressLogType type, ThemeData theme) {
    final color = _colorFor(type, theme);
    return switch (type) {
      ProgressLogType.info => Icon(Icons.info_outline, size: 16, color: color),
      ProgressLogType.success => Icon(
        Icons.check_circle_outline,
        size: 16,
        color: color,
      ),
      ProgressLogType.warning => Icon(
        Icons.warning_amber_outlined,
        size: 16,
        color: color,
      ),
      ProgressLogType.error => Icon(
        Icons.error_outline,
        size: 16,
        color: color,
      ),
    };
  }

  static Color _colorFor(ProgressLogType type, ThemeData theme) {
    return switch (type) {
      ProgressLogType.info => theme.colorScheme.onSurfaceVariant,
      ProgressLogType.success => theme.colorScheme.primary,
      ProgressLogType.warning => theme.colorScheme.tertiary,
      ProgressLogType.error => theme.colorScheme.error,
    };
  }
}
