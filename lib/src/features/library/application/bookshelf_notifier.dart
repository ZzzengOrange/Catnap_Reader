import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/database/providers.dart';
import '../data/book_repository.dart';
import '../domain/book.dart';

part 'bookshelf_notifier.g.dart';

/// 书架的显示密度。
enum ViewMode {
  /// 宽松：大封面 + 书名 + 作者 + 进度条
  relaxed,

  /// 紧凑：只有封面，书名叠在图上
  compact,
}

/// 书架页的全部状态。
///
/// ★ 关键设计：这是一个**不可变（immutable）**的数据类。
/// 每次状态变化都造一个新对象 —— 不是原地改字段。
/// 这样「状态变化」这件事变得可预测：谁拿到了哪个 BookshelfState，
/// 那一刻它就是那个样子，不会有「我以为读到的是新值、其实是旧值」的问题。
class BookshelfState {
  final List<Book> books;
  final BookSortBy sortBy;
  final ViewMode viewMode;
  final Set<int> selectedBookIds;
  final bool isSelectionMode;

  const BookshelfState({
    required this.books,
    this.sortBy = BookSortBy.recentlyAdded,
    this.viewMode = ViewMode.relaxed,
    this.selectedBookIds = const {},
    this.isSelectionMode = false,
  });

  /// 手写的 copyWith。
  ///
  /// ⚠️ 注意 `selectedBookIds ?? this.selectedBookIds` 这种写法的经典坑：
  /// 你没办法用 copyWith 把 selectedBookIds 设成 null —— null 会被当成「不改」。
  /// 所以要「清空选择」必须显式传 `const {}`。
  BookshelfState copyWith({
    List<Book>? books,
    BookSortBy? sortBy,
    ViewMode? viewMode,
    Set<int>? selectedBookIds,
    bool? isSelectionMode,
  }) {
    return BookshelfState(
      books: books ?? this.books,
      sortBy: sortBy ?? this.sortBy,
      viewMode: viewMode ?? this.viewMode,
      selectedBookIds: selectedBookIds ?? this.selectedBookIds,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
    );
  }

  bool get hasSelection => selectedBookIds.isNotEmpty;
}

/// 书架的状态管理器。
///
/// 命名规则（★ 必须记住）：
/// - 类名 `BookshelfNotifier`
/// - 必须 extends `_$BookshelfNotifier`（下划线 + 美元符号 + 类名）
/// - 必须实现 `build()`
/// - `build()` 的返回类型决定了 provider 的类型（这里是 `Future<BookshelfState>`
///   → 生成 `AutoDisposeAsyncNotifierProvider`）
@riverpod
class BookshelfNotifier extends _$BookshelfNotifier {
  /// 用 ref.read 而不是 ref.watch —— 因为 repository 在这里是个「工具」，
  /// 不是「状态」。它不是 UI 要显示的东西，不需要触发重建。
  BookRepository get _repository => ref.read(bookRepositoryProvider);

  /// ★ build() 是 Notifier 的入口。
  ///
  /// 什么时候会执行？
  /// ① 第一次有人 ref.watch(bookshelfNotifierProvider)
  /// ② 它依赖的 provider 变化时（这里没有 watch 别的 provider，所以只有 ①）
  /// ③ 手动 ref.invalidate(bookshelfNotifierProvider) 之后
  @override
  Future<BookshelfState> build() async {
    return await _loadBooks();
  }

  // ==================== 内部：加载 ====================

  Future<BookshelfState> _loadBooks({BookSortBy? sortBy}) async {
    // state 在 build() 期间访问会抛异常，所以用 valueOrNull 兜底。
    // 第一次执行 build() 时它是 null，用默认值。
    final current = state.valueOrNull ?? const BookshelfState(books: []);

    final actualSortBy = sortBy ?? current.sortBy;
    final books = await _repository.getBooksSorted(sortBy: actualSortBy);

    return current.copyWith(books: books, sortBy: actualSortBy);
  }

  // ==================== 对外：排序 / 密度 ====================

  /// 切换排序。
  ///
  /// ★ 注意这里的两行：
  ///   state = const AsyncValue.loading();      ← 先告诉 UI「我在加载」
  ///   state = await AsyncValue.guard(...);     ← 再执行并自动处理成功/异常
  Future<void> changeSortOrder(BookSortBy sortBy) async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => _loadBooks(sortBy: sortBy));
  }

  /// 切换显示密度。**同步操作，不需要 loading 态** —— 因为不碰数据库。
  void changeViewMode(ViewMode mode) {
    final current = state.valueOrNull;
    if (current == null) return;
    state = AsyncValue.data(current.copyWith(viewMode: mode));
  }

  // ==================== 对外：刷新 ====================

  /// 刷新：会先进入 loading 态（界面上会闪一下转圈）。
  /// 适合「用户明确点了刷新」的场景。
  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => _loadBooks());
  }

  /// 静默刷新：**不进入 loading 态**，界面继续显示旧数据，后台换成新的。
  ///
  /// 适合「从详情页返回」「导入完成后」这类场景：
  /// 用户不该看到书架闪一下转圈。
  Future<void> reloadQuietly() async {
    if (state.valueOrNull == null) return;
    try {
      final newState = await _loadBooks();
      state = AsyncValue.data(newState);
    } catch (_) {
      // 静默刷新失败时不改变现状（保留旧数据比显示错误更好）
    }
  }

  // ==================== 对外：增 / 删 ====================

  /// 插入一本书（第 4 章先用手工数据；第 5 章会换成真正的 EPUB 导入）。
  Future<void> addBook({
    required String title,
    required String author,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // 用时间戳保证 fileHash 唯一，避免撞上 fileHash 的唯一索引
    final hash = 'manual-$now';

    final book = Book()
      ..fileHash = hash
      ..title = title
      ..author = author
      ..authors = [author]
      ..description = null
      ..epubVersion = '3.0'
      ..totalChapters = 0
      ..coverPath = null
      ..filePath = null
      ..createdAt = now
      ..updatedAt = now;

    await _repository.saveBook(book);
    await reloadQuietly();
  }

  /// 删除一本书（软删除）。
  Future<void> deleteBook(Book book) async {
    await _repository.softDeleteBook(book.id);
    // 从选择集合里移除，避免「删了但还在选中态」
    final current = state.valueOrNull;
    if (current != null) {
      final next = Set<int>.from(current.selectedBookIds)..remove(book.id);
      state = AsyncValue.data(current.copyWith(selectedBookIds: next));
    }
    await reloadQuietly();
  }

  // ==================== 对外：多选 ====================

  /// 进入/退出多选模式
  void toggleSelectionMode() {
    final current = state.valueOrNull;
    if (current == null) return;

    if (current.isSelectionMode) {
      // 退出时一并清空选择 —— 否则下次进入会「意外地还选着上次的书」
      state = AsyncValue.data(current.copyWith(
        isSelectionMode: false,
        selectedBookIds: const {},
      ));
    } else {
      state = AsyncValue.data(current.copyWith(isSelectionMode: true));
    }
  }

  /// 选中/取消选中一本书
  void toggleItemSelection(Book book) {
    final current = state.valueOrNull;
    if (current == null || !current.isSelectionMode) return;

    final next = Set<int>.from(current.selectedBookIds);
    if (next.contains(book.id)) {
      next.remove(book.id);
    } else {
      next.add(book.id);
    }
    state = AsyncValue.data(current.copyWith(selectedBookIds: next));
  }

  void clearSelection() {
    final current = state.valueOrNull;
    if (current == null) return;
    state = AsyncValue.data(current.copyWith(selectedBookIds: const {}));
  }

  void selectAll() {
    final current = state.valueOrNull;
    if (current == null) return;
    state = AsyncValue.data(current.copyWith(
      selectedBookIds: current.books.map((b) => b.id).toSet(),
      isSelectionMode: true,
    ));
  }

  /// 删除所有选中的书
  Future<void> deleteSelected() async {
    final current = state.valueOrNull;
    if (current == null || !current.hasSelection) return;

    for (final id in current.selectedBookIds.toList()) {
      await _repository.softDeleteBook(id);
    }

    state = AsyncValue.data(current.copyWith(
      selectedBookIds: const {},
      isSelectionMode: false,
    ));
    await reloadQuietly();
  }
}
