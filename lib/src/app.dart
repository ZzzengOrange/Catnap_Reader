import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/file_handling/external_open_handler.dart';
import 'core/router/app_router.dart';

/// 应用的根 Widget：负责主题和路由。
class EpubReaderApp extends ConsumerWidget {
  const EpubReaderApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 从 provider 拿 router（原来是直接引用顶层变量 appRouter）
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: 'EPUB Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF7B9CAE)),
        scaffoldBackgroundColor: const Color(0xFFFCFCFA),
      ),
      // 放在 builder 里：位于 Navigator 之上，所有页面都能收到外部打开事件。
      routerConfig: router,
      builder: (context, child) =>
          ExternalOpenHandler(child: child ?? const SizedBox.shrink()),
    );
  }
}
