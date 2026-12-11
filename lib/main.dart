import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/app.dart';
import 'src/core/services/device_capability_service.dart';
import 'src/core/database/book_database.dart';
import 'src/core/providers/shared_preferences_provider.dart';
import 'src/core/storage/app_storage.dart';
import 'src/rust/frb_generated.dart';

Future<void> main() async {
  // ① 必须第一行：任何要碰原生能力的代码之前，先初始化 Flutter 的绑定。
  WidgetsFlutterBinding.ensureInitialized();
  // 低端机判定要在首帧前拿到：它决定默认是否启用三帧轮播。
  await DeviceCapabilityService.load();

  // 初始化 Rust 运行时：加载 libcatnap_rust.so，并校验 codegen 版本
  // （须与 Cargo.toml、pubspec.yaml 同为 2.11.1）。
  // 必须早于任何 EPUB 的 FFI 调用，否则 RustLib.instance.api 会抛
  // StateError('flutter_rust_bridge has not been initialized')，
  // 在阅读页表现为「打开失败 / 应用状态异常，请重试」。
  await RustLib.init();

  // ② 初始化路径（异步，必须 await）
  await AppStorage.init();

  await BookDatabase.open();

  // 确保 books/ 与 covers/ 目录存在。
  await AppStorage.ensureDirs();

  // 在 runApp 前读出设置，阅读器首帧即可同步使用。
  final prefs = await SharedPreferences.getInstance();

  // debug 构建打开 WebView DevTools 协议（CDP 采集用，release 恒不启用）。
  if (kDebugMode) {
    await InAppWebViewController.setWebContentsDebuggingEnabled(true);
  }

  // ⑤ 自己建 container，先塞入 override。
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );

  // ⑥ 交给 Widget 树
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const EpubReaderApp(),
    ),
  );

  // ⑦ 竖屏锁定放在 runApp 之后：它不影响首帧，本身也是异步调用。
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
}
