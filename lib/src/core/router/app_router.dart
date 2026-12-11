// lib/src/core/router/app_router.dart
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../services/toast_service.dart';
import '../../features/library/domain/book.dart';
import '../../features/library/presentation/library_screen.dart';
import '../../features/detail/presentation/book_detail_screen.dart';
import '../../features/reader/presentation/debug/iframe_probe_screen.dart';
import '../../features/reader/presentation/reader_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';

part 'app_router.g.dart';

/// 全 App 唯一的 GoRouter 实例。
@Riverpod(keepAlive: true)
GoRouter appRouter(AppRouterRef ref) {
  return GoRouter(
    navigatorKey: ToastService.navigatorKey,
    initialLocation: '/',
    debugLogDiagnostics: true,
    redirect: (context, state) {
      final location = state.uri.toString();

      if (location.startsWith('content://') || location.startsWith('file://')) {
        return '/';
      }
      if (location.startsWith('/-')) {
        return '/';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/',
        name: 'library',
        pageBuilder: (context, state) =>
            NoTransitionPage(key: state.pageKey, child: const LibraryScreen()),
      ),
      GoRoute(
        path: '/book/:id',
        name: 'book-detail',
        pageBuilder: (context, state) {
          final fileHash = state.pathParameters['id']!;
          final book = state.extra is Book ? state.extra as Book : null;
          return MaterialPage(
            key: state.pageKey,
            child: BookDetailScreen(bookId: fileHash, initialBook: book),
          );
        },
      ),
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
      // Stage 2.0 渲染层探针：只在 debug 构建存在。
      // 支持 ?hash=<fileHash> 指定样书、?mime=html 强制 .xhtml 按 text/html 下发（归因用）。
      if (kDebugMode)
        GoRoute(
          path: '/debug/iframe',
          name: 'debug-iframe',
          pageBuilder: (context, state) {
            final query = state.uri.queryParameters;
            return MaterialPage(
              key: state.pageKey,
              child: IframeProbeScreen(
                hashOverride: query['hash'],
                forceHtmlMime: query['mime'] == 'html',
              ),
            );
          },
        ),
    ],
    errorBuilder: (context, state) =>
        Scaffold(body: Center(child: Text('找不到这个页面：${state.uri}'))),
  );
}
