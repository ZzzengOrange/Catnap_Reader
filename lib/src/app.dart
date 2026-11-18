import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/router/app_router.dart';

/// 应用的根 Widget：负责主题和路由。
///
/// 它从 `StatelessWidget` 变成 `ConsumerWidget` —— 因为它要 watch 路由 provider。
/// `main.dart` 只负责"启动"，不负责"长什么样"。
class EpubReaderApp extends ConsumerWidget {
  const EpubReaderApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // ★ 从 provider 拿 router（原来是直接引用顶层变量 appRouter）
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: 'EPUB Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF7B9CAE)),
        scaffoldBackgroundColor: const Color(0xFFFCFCFA),
      ),
      // ★ 唯一的改动：routerConfig: 从顶层变量换成 provider 里取
      routerConfig: router,
    );
  }
}
