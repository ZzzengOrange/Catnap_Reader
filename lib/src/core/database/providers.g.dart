// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$isarHash() => r'3f75a9c009d8a8584a6dce70570e36ae8d6985ef';

/// 暴露 Isar 实例。
///
/// ★ `keepAlive: true` 是必须的。
/// 默认情况下（不带参数）provider 是 autoDispose 的：
/// 没有人监听时它会被销毁 —— 对我们的数据库来说这是灾难（连接会断）。
/// 只要还有一处 `ref.watch(isarProvider)`，它就一直活着；
/// 全部解除监听后，autoDispose 版本会执行 dispose 逻辑。
///
/// Copied from [isar].
@ProviderFor(isar)
final isarProvider = Provider<Isar>.internal(
  isar,
  name: r'isarProvider',
  debugGetCreateSourceHash:
      const bool.fromEnvironment('dart.vm.product') ? null : _$isarHash,
  dependencies: null,
  allTransitiveDependencies: null,
);

typedef IsarRef = ProviderRef<Isar>;
String _$bookRepositoryHash() => r'1a5d7ff913466105dc1ca37487f95b738e9a6eca';

/// 暴露 BookRepository。
///
/// 注意这里用的是 **ref.watch(isarProvider)**，不是 ref.read。
/// 因为「repository 依赖 isar」是一条真实的依赖关系：
/// isar 变了（比如切换数据库、测试时 override），repository 必须重建。
///
/// Copied from [bookRepository].
@ProviderFor(bookRepository)
final bookRepositoryProvider = Provider<BookRepository>.internal(
  bookRepository,
  name: r'bookRepositoryProvider',
  debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
      ? null
      : _$bookRepositoryHash,
  dependencies: null,
  allTransitiveDependencies: null,
);

typedef BookRepositoryRef = ProviderRef<BookRepository>;
// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member
