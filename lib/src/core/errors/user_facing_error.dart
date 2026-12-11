import 'dart:async';
import 'dart:io';

/// 把"技术异常"翻译成"用户能行动的一句话"。
class UserFacingError {
  /// 给用户看的一句话
  final String message;

  /// 给日志看的技术细节（不要直接显示）
  final String detail;

  const UserFacingError(this.message, this.detail);

  @override
  String toString() => message;
}

/// 便捷入口：只要那句人话。
String userMessageFor(Object error) => describeError(error).message;

/// 按异常类型 + errno 给出可行动的中文提示。
UserFacingError describeError(Object error) {
  final detail = error.toString();

  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    final message = switch (code) {
      // 常见 errno（Linux/Android 与 iOS 基本一致）
      28 => '设备存储空间不足，清理一些文件后再试',
      13 || 1 => '没有权限读写这个文件，换一个位置再试',
      2 => '文件不见了，可能被移动或删除了',
      5 => '读写文件出错，请重试',
      _ => '文件读写失败，请重试',
    };
    return UserFacingError(message, detail);
  }

  if (error is FormatException) {
    return UserFacingError('文件格式不对，可能已经损坏', detail);
  }

  if (error is TimeoutException) {
    return UserFacingError('操作超时，请重试', detail);
  }

  if (error is SocketException || error is HttpException) {
    return UserFacingError('网络连接不可用，请检查网络', detail);
  }

  if (error is OutOfMemoryError) {
    return UserFacingError('内存不足，请关掉其它 App 再试', detail);
  }

  if (error is StateError) {
    // 我们自己抛的 StateError 往往已经是中文可读消息（比如"这本书没有本地文件路径"）。
    final raw = error.message;
    if (_hasChinese(raw)) return UserFacingError(raw, detail);
    return UserFacingError('应用状态异常，请重试', detail);
  }

  if (error is ArgumentError || error is RangeError) {
    return UserFacingError('数据不完整或已损坏，换一本书试试', detail);
  }

  return UserFacingError('出了点问题，请重试', detail);
}

final RegExp _chinese = RegExp(r'[\u4e00-\u9fa5]');

bool _hasChinese(String text) => _chinese.hasMatch(text);
