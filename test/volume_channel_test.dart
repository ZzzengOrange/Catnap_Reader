import 'dart:io';

import 'package:catnap/src/features/reader/data/services/volume_control_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 按文件名在 `android/app/src/main/kotlin` 下定位唯一源文件。
///
/// 不写死 `com/example/catnap` 之类路径：包名变更（本项目已改为
/// `com/zeng0range/catnap`）会让硬编码路径直接抛 FileSystemException。
String findKotlinSource(String fileName) {
  final dir = Directory('android/app/src/main/kotlin');
  if (!dir.existsSync()) {
    throw StateError('找不到 Android 源码目录：${dir.path}');
  }
  final hits = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.uri.pathSegments.last == fileName)
      .toList();
  if (hits.length != 1) {
    throw StateError('$fileName 命中 ${hits.length} 个文件，期望恰好 1 个');
  }
  return hits.single.path;
}

/// 原生 ↔ Dart 的「契约测试」。
void main() {
  final pluginPath = findKotlinSource('VolumeControlPlugin.kt');
  final activityPath = findKotlinSource('MainActivity.kt');

  test('Dart 与 Kotlin 的频道名完全一致', () {
    final plugin = File(pluginPath).readAsStringSync();

    expect(
      plugin,
      contains('"${VolumeControlService.methodChannelName}"'),
      reason: 'MethodChannel 名字不一致 → invokeMethod 会抛 MissingPluginException',
    );
    expect(
      plugin,
      contains('"${VolumeControlService.eventChannelName}"'),
      reason: 'EventChannel 名字不一致 → 收不到音量键事件',
    );
  });

  test('MainActivity 把 onKeyDown 转交给插件', () {
    final activity = File(activityPath).readAsStringSync();

    expect(
      activity,
      contains('override fun onKeyDown'),
      reason: '只有 Activity.onKeyDown 能拦到音量键',
    );
    expect(activity, contains('volumeControlPlugin.processKeyDown'));
    expect(
      activity,
      contains('flutterEngine.plugins.add(volumeControlPlugin)'),
      reason: '不注册插件，两个 channel 都不通',
    );
  });

  test('插件用 repeatCount 去掉「按住不放」的重复事件', () {
    final plugin = File(pluginPath).readAsStringSync();

    expect(
      plugin,
      contains('repeatCount'),
      reason: '不判 repeatCount，按住音量键会连续翻页（课程 E8）',
    );
    // 必须在两个音量键分支之前就返回 true（吞掉但不发事件）
    final repeatIndex = plugin.indexOf('repeatCount');
    final keyIndex = plugin.indexOf('KEYCODE_VOLUME_DOWN');
    expect(repeatIndex, greaterThan(-1));
    expect(keyIndex, greaterThan(repeatIndex));
  });

  test('插件在 detach 时清空 handler（防泄漏）', () {
    final plugin = File(pluginPath).readAsStringSync();
    expect(plugin, contains('setMethodCallHandler(null)'));
    expect(plugin, contains('setStreamHandler(null)'));
  });
}
