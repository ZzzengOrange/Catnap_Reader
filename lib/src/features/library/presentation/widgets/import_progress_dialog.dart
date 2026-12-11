import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/errors/user_facing_error.dart';
import '../../application/progress_log.dart';
import '../../data/services/import_backup_service.dart';
import 'progress_dialog.dart';

/// 订阅备份导入流、累积状态、处理完成/错误的对话框。
class ImportProgressDialog extends StatefulWidget {
  /// 服务层 `async*` 产出的进度流（单订阅）
  final Stream<ProgressLog> stream;

  final String title;

  const ImportProgressDialog({
    super.key,
    required this.stream,
    required this.title,
  });

  @override
  State<ImportProgressDialog> createState() => _ImportProgressDialogState();
}

class _ImportProgressDialogState extends State<ImportProgressDialog> {
  StreamSubscription<ProgressLog>? _sub;

  final List<ProgressLog> _logs = [];

  int _current = 0;
  int _total = 0;
  int _success = 0;
  int _skipped = 0;
  int _failed = 0;
  bool _completed = false;

  /// 日志上限：导入 1000 本时会积累上千条，每次 setState 都重建列表。
  static const int _maxLogs = 200;

  @override
  void initState() {
    super.initState();
    _sub = widget.stream.listen(
      _onData,
      onError: _onError,
      onDone: _onDone,
      // 出错不取消：第 3 本失败，第 4–10 本还要继续恢复
      cancelOnError: false,
    );
  }

  void _onData(ProgressLog log) {
    if (!mounted) return;
    setState(() {
      _logs.add(log);
      if (_logs.length > _maxLogs) {
        _logs.removeRange(0, _logs.length - _maxLogs);
      }

      if (log is BackupImportProgress) {
        _current = log.current;
        _total = log.total;
        final result = log.result;
        if (result is ImportSuccess) {
          // 逐本事件带的是累计值，直接覆盖而不是自增 —— 不会重复计数
          _success = result.importedBooks;
          _skipped = result.skippedBooks;
          _failed = result.failedBooks;
        }
      }
    });
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (!mounted) return;
    setState(() {
      _completed = true;
      _logs.add(
        ProgressLog('导入中断：${userMessageFor(error)}', ProgressLogType.error),
      );
    });
  }

  void _onDone() {
    if (!mounted) return;
    setState(() => _completed = true);
  }

  @override
  void dispose() {
    // 必须取消：否则对话框关闭后事件还在往一个已销毁的 State 里送
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = _total > 0 ? (_current / _total).clamp(0.0, 1.0) : null;

    final logs = List<ProgressLog>.of(_logs);
    if (_completed && _total > 0) {
      logs.add(
        ProgressLog(
          '成功 $_success 本'
          '${_skipped > 0 ? ' · 跳过 $_skipped 本' : ''}'
          '${_failed > 0 ? ' · 失败 $_failed 本' : ''}',
          _failed > 0 ? ProgressLogType.warning : ProgressLogType.success,
        ),
      );
    }

    return PopScope(
      // 进行中不允许返回键关掉（避免用户以为取消了、其实后台还在写）
      canPop: _completed,
      child: ProgressDialog(
        title: widget.title,
        progress: progress,
        isCompleted: _completed,
        logs: logs,
        onClose: () => Navigator.of(context).pop(),
      ),
    );
  }
}
