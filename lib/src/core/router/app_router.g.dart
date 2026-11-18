// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_router.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$appRouterHash() => r'081315c1b907295276d988dbdfb15bd99cbf15c3';

/// 全 App 唯一的 GoRouter 实例。
///
/// ★ 从顶层 `final` 升级成 Provider 的三个理由：
///   ① redirect 里需要 `ref`（第 5 章要把待处理的文件路径写进 provider）
///   ② 热重载时 provider 会重建，而顶层 final 不会
///   ③ 测试时可以 `overrideWith` 换一个 mock router
///
/// `keepAlive: true` 是**必须**的：router 持有导航状态（页面栈），
/// 一旦因为「暂时没人监听」被 autoDispose 销毁，页面栈就丢了。
///
/// Copied from [appRouter].
@ProviderFor(appRouter)
final appRouterProvider = Provider<GoRouter>.internal(
  appRouter,
  name: r'appRouterProvider',
  debugGetCreateSourceHash:
      const bool.fromEnvironment('dart.vm.product') ? null : _$appRouterHash,
  dependencies: null,
  allTransitiveDependencies: null,
);

typedef AppRouterRef = ProviderRef<GoRouter>;
// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member
