import 'package:isar/isar.dart';

import '../domain/book.dart';

/// 书架的排序方式。
///
/// 每一个值背后都对应一个**真实的查询策略**，不是随便列出来的：
/// - [recentlyAdded] / [recentlyRead] / [progress] 走数据库索引排序
/// - [titleAsc] 等走内存排序（因为 String 索引是 hash 类型，排不了）
enum BookSortBy {
  titleAsc,
  titleDesc,
  authorAsc,
  authorDesc,
  recentlyRead,
  recentlyAdded,
  progress,
}

/// `Book` 表的读写入口。
///
/// 设计约定：
/// - **所有查询都在这里**，页面不许直接碰 `Isar`。
///   这样将来换 ORM / 加缓存 / 加日志，只改这一个文件。
/// - 对外只暴露领域对象（`Book`），不暴露 Isar 的 `QueryBuilder`。
class BookRepository {
  final Isar _isar;

  // Dart 3.12 支持「私有命名初始化形参」：字段名 `_isar`，对外仍写作 `isar:`。
  // 这样既保住封装（外部拿不到 Isar），又不用写 `: _isar = isar` 那句样板，
  // 顺带消掉 prefer_initializing_formals 告警。
  BookRepository({required this._isar});

  // ==================== 查询 ====================

  /// 所有未删除的书，按导入时间倒序（最新在前）。
  Future<List<Book>> getAllBooks() async {
    return await _isar.books
        .filter() // ← 用 filter 而不是 where，理由见 §4.5
        .isDeletedEqualTo(false)
        .sortByCreatedAtDesc()
        .findAll();
  }

  /// 按条件排序 + 可选分类过滤。
  ///
  /// [sortBy] 排序方式；[includeDeleted] 是否包含软删除的书。
  Future<List<Book>> getBooksSorted({
    BookSortBy sortBy = BookSortBy.recentlyAdded,
    bool includeDeleted = false,
  }) async {
    // ★ 为什么每个分支都从 `_isar.books.filter()` / `.where()` 重新起链，
    //   而不是先把 builder 存进一个变量再分支赋值？
    //
    //   因为 Isar 的 QueryBuilder 是「类型状态机」：
    //   `sortByXxx()` 只声明在 `QueryBuilder<Book, Book, QSortBy>` 上，
    //   而 `.filter()` 返回的第三类型参数是 `QFilterCondition` —— 它
    //   **不**实现 `QSortBy`；只有 `.isDeletedEqualTo()` 这类条件方法返回的
    //   `QAfterFilterCondition` 才实现（见 isar 的 query_builder.dart）。
    //   一旦写成 `var query = ...filter()`，静态类型就钉死在 QFilterCondition，
    //   即使分支里赋回了更具体的类型，类型收窄也丢失了 → 编译报
    //   「The method 'sortByCreatedAtDesc' isn't defined for the type 'QueryBuilder'」。
    switch (sortBy) {
      // ── 走索引排序的三条：直接交给数据库 ──
      case BookSortBy.recentlyAdded:
        return includeDeleted
            // includeDeleted 时没有过滤条件，用 `.where().anyCreatedAt()`
            // 打开「可排序」状态（createdAt 有索引，成本很低）。
            ? await _isar.books
                .where()
                .anyCreatedAt()
                .sortByCreatedAtDesc()
                .findAll()
            : await _isar.books
                .filter()
                .isDeletedEqualTo(false)
                .sortByCreatedAtDesc()
                .findAll();

      case BookSortBy.recentlyRead:
        // lastOpenedDate 可能为 null（从没打开过）。
        // 走索引时按 lastOpenedDate 扫，天然只命中非 null 的记录；
        // 有 isDeleted 过滤时再显式排除 null。
        return includeDeleted
            ? await _isar.books
                .where()
                .anyLastOpenedDate()
                .sortByLastOpenedDateDesc()
                .findAll()
            : await _isar.books
                .filter()
                .isDeletedEqualTo(false)
                .and()
                .lastOpenedDateIsNotNull()
                .sortByLastOpenedDateDesc()
                .findAll();

      case BookSortBy.progress:
        return includeDeleted
            ? await _isar.books
                .where()
                .anyReadingProgress()
                .sortByReadingProgressDesc()
                .findAll()
            : await _isar.books
                .filter()
                .isDeletedEqualTo(false)
                .sortByReadingProgressDesc()
                .findAll();

      // ── 走内存排序的四条：先全取出来，再在 Dart 里排 ──
      case BookSortBy.titleAsc:
      case BookSortBy.titleDesc:
      case BookSortBy.authorAsc:
      case BookSortBy.authorDesc:
        final books = includeDeleted
            ? await _isar.books.where().anyCreatedAt().findAll()
            : await _isar.books.filter().isDeletedEqualTo(false).findAll();

        final comparator = switch (sortBy) {
          BookSortBy.titleAsc => (Book a, Book b) => a.title.compareTo(b.title),
          BookSortBy.titleDesc => (Book a, Book b) =>
              b.title.compareTo(a.title),
          BookSortBy.authorAsc => (Book a, Book b) =>
              a.author.compareTo(b.author),
          BookSortBy.authorDesc => (Book a, Book b) =>
              b.author.compareTo(a.author),
          _ => (Book a, Book b) => 0,
        };
        books.sort(comparator);
        return books;
    }
  }

  /// 按主键查
  Future<Book?> getBookById(Id id) async {
    return await _isar.books.get(id);
  }

  /// 按身份（哈希）查 —— **最常用的一个方法**
  Future<Book?> getBookByHash(String fileHash) async {
    return await _isar.books.where().fileHashEqualTo(fileHash).findFirst();
  }

  /// 是否存在（含已删除）
  Future<bool> bookExists(String fileHash) async {
    return await getBookByHash(fileHash) != null;
  }

  /// 是否存在且未被删除 —— 导入时的查重判断就用它
  Future<bool> bookExistsAndNotDeleted(String fileHash) async {
    final book = await getBookByHash(fileHash);
    return book != null && !book.isDeleted;
  }

  /// 最近读过的书（用于首页「继续阅读」）
  Future<List<Book>> getRecentBooks({int limit = 10}) async {
    return await _isar.books
        .filter()
        .isDeletedEqualTo(false)
        .and()
        .lastOpenedDateIsNotNull()
        .sortByLastOpenedDateDesc()
        .limit(limit)
        .findAll();
  }

  /// 按书名/作者模糊搜索（不区分大小写）
  Future<List<Book>> searchBooks(String query) async {
    return await _isar.books
        .filter()
        .isDeletedEqualTo(false)
        .and()
        .group(
          (q) => q
              .titleContains(query, caseSensitive: false)
              .or()
              .authorContains(query, caseSensitive: false),
        )
        .findAll();
  }

  /// 未删除书籍的全部哈希（第 12 章清理孤儿文件用）
  Future<Set<String>> getAllNotDeletedFileHashes() async {
    final books = await _isar.books
        .where()
        .isDeletedEqualTo(false)
        .findAll();
    return books.map((b) => b.fileHash).toSet();
  }

  // ==================== 写入 ====================

  /// 新增或更新一本书，返回主键。
  ///
  /// 同一个 `fileHash` 只会有一条记录 —— 因为 `@Index(unique: true)`。
  /// 但注意：**唯一索引不会自动去重**，它只会「拒绝重复」。
  Future<Id> saveBook(Book book) async {
    return await _isar.writeTxn(() async {
      return await _isar.books.put(book);
    });
  }

  /// 批量写入（导入多本书时用）
  Future<List<Id>> saveBooks(List<Book> books) async {
    return await _isar.writeTxn(() async {
      return await _isar.books.putAll(books);
    });
  }

  /// 物理删除
  Future<bool> deleteBook(Id id) async {
    return await _isar.writeTxn(() async {
      return await _isar.books.delete(id);
    });
  }

  /// 软删除：只打标记，保留记录和文件。
  /// 用途：① 用户可以「撤销删除」 ② 删除文件失败时不至于丢数据
  Future<void> softDeleteBook(Id id) async {
    await _isar.writeTxn(() async {
      final book = await _isar.books.get(id);
      if (book != null) {
        book.isDeleted = true;
        book.updatedAt = DateTime.now().millisecondsSinceEpoch;
        await _isar.books.put(book);
      }
    });
  }

  /// 恢复软删除
  Future<void> restoreBook(Id id) async {
    await _isar.writeTxn(() async {
      final book = await _isar.books.get(id);
      if (book != null) {
        book.isDeleted = false;
        book.updatedAt = DateTime.now().millisecondsSinceEpoch;
        await _isar.books.put(book);
      }
    });
  }

  /// 保存阅读进度（第 9 章会频繁调用）
  Future<void> updateProgress({
    required Id bookId,
    required int currentChapterIndex,
    required double progress,
    double? scrollPosition,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _isar.writeTxn(() async {
      final book = await _isar.books.get(bookId);
      if (book == null) return;

      book.currentChapterIndex = currentChapterIndex;
      book.readingProgress = progress;
      book.chapterScrollPosition = scrollPosition;
      book.lastOpenedDate = now;
      book.updatedAt = now;

      if (progress >= 1.0) {
        book.isFinished = true;
      }

      await _isar.books.put(book);
    });
  }

  /// 按哈希更新阅读进度（深链/分享入口只有 hash，没有 id）
  Future<void> updateProgressByHash({
    required String fileHash,
    required int currentChapterIndex,
    required double progress,
  }) async {
    final book = await getBookByHash(fileHash);
    if (book == null) return;
    await updateProgress(
      bookId: book.id,
      currentChapterIndex: currentChapterIndex,
      progress: progress,
    );
  }

  /// 更新元数据（第 5 章导入完成后回填封面路径等）
  Future<void> updateMetadata({
    required Id bookId,
    String? title,
    String? author,
    String? coverPath,
    String? filePath,
    int? totalChapters,
    String? epubVersion,
  }) async {
    await _isar.writeTxn(() async {
      final book = await _isar.books.get(bookId);
      if (book == null) return;

      if (title != null) book.title = title;
      if (author != null) book.author = author;
      if (coverPath != null) book.coverPath = coverPath;
      if (filePath != null) book.filePath = filePath;
      if (totalChapters != null) book.totalChapters = totalChapters;
      if (epubVersion != null) book.epubVersion = epubVersion;
      book.updatedAt = DateTime.now().millisecondsSinceEpoch;

      await _isar.books.put(book);
    });
  }

  /// 清空整张表（开发调试用；上线前删掉这个方法或加 kDebugMode 判断）
  Future<void> clearAll() async {
    await _isar.writeTxn(() async {
      await _isar.books.clear();
    });
  }
}