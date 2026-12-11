import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一个从「外部」进来的文件（文件管理器里点开、或别的 App 分享过来）。
class IncomingFile {
  final String path;
  final String name;

  const IncomingFile({required this.path, required this.name});

  factory IncomingFile.fromMap(Map<Object?, Object?> map) {
    return IncomingFile(
      path: (map['path'] as String?) ?? '',
      name: (map['name'] as String?) ?? '未命名.epub',
    );
  }

  @override
  String toString() => 'IncomingFile(path: $path, name: $name)';
}

class ExternalOpenService {
  ExternalOpenService._();

  /// 必须和 `MainActivity.CHANNEL` 完全一致
  static const String channelName = 'catnap/external_open';

  static const MethodChannel _channel = MethodChannel(channelName);

  /// 领取「冷启动」时原生暂存的文件。
  static Future<IncomingFile?> takeInitialFile() async {
    try {
      final raw = await _channel.invokeMapMethod<String, String>('getInitialFile');
      if (raw == null) return null;
      final file = IncomingFile.fromMap(raw);
      return file.path.isEmpty ? null : file;
    } on MissingPluginException {
      // 非 Android 平台（或没接原生实现）——安静地当作"没有文件"
      return null;
    } on PlatformException catch (e) {
      debugPrint('takeInitialFile 失败: ${e.message}');
      return null;
    }
  }

  /// 监听「热启动」推过来的文件。
  static void listen({
    required void Function(IncomingFile file) onFile,
    void Function(String message)? onError,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onExternalFile':
          final args = call.arguments;
          if (args is Map) {
            final file = IncomingFile.fromMap(args);
            if (file.path.isNotEmpty) onFile(file);
          }
        case 'onExternalOpenError':
          onError?.call('${call.arguments}');
      }
    });
  }

  /// 取消监听（Widget dispose 时调，避免 handler 挂在已销毁的 State 上）
  static void stopListening() {
    _channel.setMethodCallHandler(null);
  }
}
