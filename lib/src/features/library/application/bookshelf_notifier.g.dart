// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'bookshelf_notifier.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

String _$bookshelfNotifierHash() => r'605eb83e2d2ea0af12c57840ae9b1bf697460b31';

/// 书架的状态管理器。
///
/// 命名规则（★ 必须记住）：
/// - 类名 `BookshelfNotifier`
/// - 必须 extends `_$BookshelfNotifier`（下划线 + 美元符号 + 类名）
/// - 必须实现 `build()`
/// - `build()` 的返回类型决定了 provider 的类型（这里是 `Future<BookshelfState>`
///   → 生成 `AutoDisposeAsyncNotifierProvider`）
///
/// Copied from [BookshelfNotifier].
@ProviderFor(BookshelfNotifier)
final bookshelfNotifierProvider = AutoDisposeAsyncNotifierProvider<
    BookshelfNotifier, BookshelfState>.internal(
  BookshelfNotifier.new,
  name: r'bookshelfNotifierProvider',
  debugGetCreateSourceHash: const bool.fromEnvironment('dart.vm.product')
      ? null
      : _$bookshelfNotifierHash,
  dependencies: null,
  allTransitiveDependencies: null,
);

typedef _$BookshelfNotifier = AutoDisposeAsyncNotifier<BookshelfState>;
// ignore_for_file: type=lint
// ignore_for_file: subtype_of_sealed_class, invalid_use_of_internal_member, invalid_use_of_visible_for_testing_member
