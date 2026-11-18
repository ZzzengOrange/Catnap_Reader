import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../services/toast_service.dart';
import '../../features/detail/presentation/book_detail_screen.dart';
import '../../features/library/domain/book.dart';
import '../../features/library/presentation/library_screen.dart';
import '../../features/reader/presentation/reader_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';

part 'app_router.g.dart';

/// 全 App 唯一的 GoRouter 实例。
///
/// ★ 从顶层 `final` 升级成 Provider 的三个理由：
///   ① redirect 里需要 `ref`（第 5 章要把待处理的文件路径写进 provider）
///   ② 热重载时 provider 会重建，而顶层 final 不会
///   ③ 测试时可以 `overrideWith` 换一个 mock router
///
/// `keepAlive: true` 是**必须**的：router 持有导航状态（页面栈），
/// 一旦因为「暂时没人监听」被 autoDispose 销毁，页面栈就丢了。
@Riverpod(keepAlive: true)
GoRouter appRouter(AppRouterRef ref) {
  return GoRouter(
    // ★ 关键：把 ToastService 的 navigatorKey 交给 GoRouter。
    // 这样 GoRouter 创建的 Navigator 就是 ToastService 认识的那一个。
    navigatorKey: ToastService.navigatorKey,

    // 冷启动时的落地页
    initialLocation: '/',

    // 打开它，控制台会打印每一次路由匹配过程。调试路由必开，上线可关。
    debugLogDiagnostics: true,

    // 全局重定向：进入每条路由前都会跑一次。
    // 返回 null = 不改变目标；返回路径 = 改去那里。
    redirect: (context, state) {
      final location = state.uri.toString();

      // 用途一：把「外部打开的文件路径」归一化到首页。
      // Android 的 "打开方式" 会传 content://...，iOS 分享会传 file://...
      // 这些不是合法路由，不处理就会掉进 404 兜底页。
      // 第 5 章这里会改成：把路径写进一个 Provider，等回到首页再处理导入。
      if (location.startsWith('content://') || location.startsWith('file://')) {
        return '/';
      }

      // 用途二：拦截非法前缀。
      // 某些平台/插件会拼出 '/-xxx' 这种地址，直接送回首页。
      if (location.startsWith('/-')) {
        return '/';
      }

      return null;
    },

    routes: [
      // ── 书架页（首页）──────────────────────────────────────────
      GoRoute(
        path: '/',
        name: 'library',
        // 首页用 NoTransitionPage：冷启动不该有「推入动画」
        pageBuilder: (context, state) =>
            NoTransitionPage(key: state.pageKey, child: const LibraryScreen()),
      ),

      // ── 书籍详情页 ─────────────────────────────────────────────
      GoRoute(
        path: '/book/:id',
        name: 'book-detail',
        pageBuilder: (context, state) {
          // pathParameters 是 Map<String, String>，取出来是 String。
          // '!' 是告诉编译器「路由匹配成功就一定有这个 key」——
          // 因为路径里写了 :id，没带 id 的地址根本匹配不到这条 GoRoute。
          final fileHash = state.pathParameters['id']!;

          // ★ 有了 Book 类型，extra 现在能安全地转成 Book 了。
          //   用 `is` 判断而不是直接 `as`：别的入口可能传别的类型，
          //   直接 `as` 会抛 TypeError，`is` 判断只会退化成 null。
          final book = state.extra is Book ? state.extra as Book : null;

          return MaterialPage(
            key: state.pageKey,
            child: BookDetailScreen(bookId: fileHash, initialBook: book),
          );
        },
      ),

      // ── 阅读器页 ───────────────────────────────────────────────
      GoRoute(
        path: '/read/:id',
        name: 'reader',
        pageBuilder: (context, state) {
          final fileHash = state.pathParameters['id']!;
          return MaterialPage(
            key: state.pageKey,
            child: ReaderScreen(fileHash: fileHash),
          );
        },
      ),

      // ── 设置页 ─────────────────────────────────────────────────
      GoRoute(
        path: '/settings',
        name: 'settings',
        pageBuilder: (context, state) {
          return MaterialPage(
            key: state.pageKey,
            child: const SettingsScreen(),
          );
        },
      ),
    ],

    // 兜底页：所有没匹配上任何 GoRoute 的地址都到这里。
    // 没有它，线上用户只会看到一片红屏错误。
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Text('找不到这个页面：${state.uri}'),
      ),
    ),
  );
}
