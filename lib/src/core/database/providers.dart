import 'package:isar/isar.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../features/library/data/book_repository.dart';
import 'book_database.dart';

part 'providers.g.dart';

/// 暴露 Isar 实例。
///
/// ★ `keepAlive: true` 是必须的。
/// 默认情况下（不带参数）provider 是 autoDispose 的：
/// 没有人监听时它会被销毁 —— 对我们的数据库来说这是灾难（连接会断）。
/// 只要还有一处 `ref.watch(isarProvider)`，它就一直活着；
/// 全部解除监听后，autoDispose 版本会执行 dispose 逻辑。
@Riverpod(keepAlive: true)
Isar isar(IsarRef ref) {
  final instance = BookDatabase.instanceOrNull;
  if (instance == null) {
    // 这是「程序员错误」：说明 main() 里忘了 await BookDatabase.open()。
    // 早抛早发现 —— 静默兜底会让 App 跑起来但数据全丢。
    throw StateError(
      'Isar 还没有打开。检查 main.dart 里是否 await BookDatabase.open()。',
    );
  }
  return instance;
}

/// 暴露 BookRepository。
///
/// 注意这里用的是 **ref.watch(isarProvider)**，不是 ref.read。
/// 因为「repository 依赖 isar」是一条真实的依赖关系：
/// isar 变了（比如切换数据库、测试时 override），repository 必须重建。
@Riverpod(keepAlive: true)
BookRepository bookRepository(BookRepositoryRef ref) {
  final isar = ref.watch(isarProvider);
  return BookRepository(isar: isar);
}
