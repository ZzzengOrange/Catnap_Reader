import 'package:isar/isar.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../features/library/data/book_repository.dart';
import '../../features/reader/data/bookmark_repository.dart';
import 'book_database.dart';

part 'providers.g.dart';

/// 暴露 Isar 实例。
@Riverpod(keepAlive: true)
Isar isar(IsarRef ref) {
  final instance = BookDatabase.instanceOrNull;
  if (instance == null) {
    // 这是「程序员错误」：说明 main() 里忘了 await BookDatabase.open()。
    throw StateError(
      'Isar 还没有打开。检查 main.dart 里是否 await 了 BookDatabase.open()。',
    );
  }
  return instance;
}

/// 暴露 BookRepository。
@Riverpod(keepAlive: true)
BookRepository bookRepository(BookRepositoryRef ref) {
  final isar = ref.watch(isarProvider);
  return BookRepository(isar: isar);
}

/// 暴露 BookmarkRepository。
@Riverpod(keepAlive: true)
BookmarkRepository bookmarkRepository(BookmarkRepositoryRef ref) {
  final isar = ref.watch(isarProvider);
  return BookmarkRepository(isar: isar);
}
