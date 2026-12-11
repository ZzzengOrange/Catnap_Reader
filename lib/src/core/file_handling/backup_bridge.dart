import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 导出成功后的"公共位置"信息。
class BackupPublishResult {
  /// 用户在文件管理器里看到的相对位置，例如 `Download/catnap/catnap-backup-...`
  final String path;

  /// 实际写出去的文件数（书 + 封面 + shelf.json）
  final int files;

  const BackupPublishResult({required this.path, required this.files});
}

/// 一次"选择备份文件夹"的结果。
class BackupFolder {
  final String localPath;
  final String displayName;

  const BackupFolder({required this.localPath, required this.displayName});
}

class BackupBridgeException implements Exception {
  final String message;
  const BackupBridgeException(this.message);

  @override
  String toString() => message;
}

/// 备份功能的 Android 原生通道。
class BackupBridge {
  BackupBridge._();

  static const String channelName = 'catnap/backup';

  static const MethodChannel _channel = MethodChannel(channelName);

  /// 把 [sourceDir] 整个目录发布到公共 Downloads 下的 [relativePath]。
  static Future<BackupPublishResult> publishToDownloads({
    required String sourceDir,
    required String relativePath,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'publishToDownloads',
        {'sourceDir': sourceDir, 'relativePath': relativePath},
      );
      if (raw == null) {
        throw const BackupBridgeException('系统没有返回导出结果');
      }
      return BackupPublishResult(
        path: raw['path'] as String? ?? relativePath,
        files: (raw['files'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException {
      throw const BackupBridgeException('当前平台不支持导出到系统下载目录');
    } on PlatformException catch (e) {
      throw BackupBridgeException(e.message ?? '导出失败（${e.code}）');
    }
  }

  /// 弹出 SAF 目录选择器，并把选中的目录递归复制到缓存。
  static Future<BackupFolder?> pickBackupFolder() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'pickBackupFolder',
      );
      if (raw == null) return null;

      final path = raw['localPath'] as String?;
      if (path == null || path.isEmpty) {
        throw const BackupBridgeException('没有拿到备份目录');
      }
      return BackupFolder(
        localPath: path,
        displayName: raw['displayName'] as String? ?? '备份',
      );
    } on MissingPluginException {
      throw const BackupBridgeException('当前平台不支持选择备份文件夹');
    } on PlatformException catch (e) {
      throw BackupBridgeException(e.message ?? '打开备份文件夹失败（${e.code}）');
    }
  }

  /// 清掉上一次导入复制出来的缓存目录（在导入结束后调用）。
  static Future<void> clearImportCache() async {
    try {
      await _channel.invokeMethod<void>('clearImportCache');
    } on MissingPluginException {
      // 非 Android：没有缓存可清
    } on PlatformException catch (e) {
      debugPrint('清理备份缓存失败（忽略）：$e');
    }
  }
}
