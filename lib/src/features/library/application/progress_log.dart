/// 进度/日志事件模型。
enum ProgressLogType { info, warning, error, success }

class ProgressLog {
  final String message;
  final ProgressLogType type;

  const ProgressLog(this.message, this.type);

  @override
  String toString() => '[$type] $message';
}
