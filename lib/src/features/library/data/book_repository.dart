import 'package:isar/isar.dart';

import '../domain/book.dart';

/// 书架的排序方式。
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
class BookRepository {
  final Isar _isar;

  // Dart 3.12 支持「私有命名初始化形参」：字段名 `_isar`，对外仍写作 `isar:`。
  BookRepository({required this._isar});

  // 查询

  /// 所有未删除的书，按导入时间倒序（最新在前）。
  Future<List<Book>> getAllBooks() async {
    return await _isar.books
        .filter() // 用 filter 而不是 where
        .isDeletedEqualTo(false)
        .sortByCreatedAtDesc()
        .findAll();
  }

  /// 按条件排序 + 可选分类过滤。
  Future<List<Book>> getBooksSorted({
    BookSortBy sortBy = BookSortBy.recentlyAdded,
    bool includeDeleted = false,
  }) async {
    switch (sortBy) {
      // ── 走索引排序的三条：直接交给数据库 ──
      case BookSortBy.recentlyAdded:
        return includeDeleted
            // includeDeleted 时没有过滤条件，用 `.where().anyCreatedAt()` 打开「可排序」状态（createdAt 有索引，成本很低）。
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

  /// 按身份（哈希）查 —— 最常用的一个方法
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

  /// 获取数据库中所有记录的 fileHash（包含软删除）。
  Future<Set<String>> getAllFileHashesIncludingSoftDeleted() async {
    // 这里刻意不加 isDeletedEqualTo 过滤。
    final books = await _isar.books.where().findAll();
    return books.map((b) => b.fileHash).toSet();
  }

  // 写入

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

  /// 保存阅读进度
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

  /// 更新元数据
  Future<void> updateMetadata({
    required Id bookId,
    String? title,
    String? author,
    String? description,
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
      if (description != null) book.description = description;
      if (coverPath != null) book.coverPath = coverPath;
      if (filePath != null) book.filePath = filePath;
      if (totalChapters != null) book.totalChapters = totalChapters;
      if (epubVersion != null) book.epubVersion = epubVersion;
      book.updatedAt = DateTime.now().millisecondsSinceEpoch;

      await _isar.books.put(book);
    });
  }

  /// 清空整张表（开发调试用；
  Future<void> clearAll() async {
    await _isar.writeTxn(() async {
      await _isar.books.clear();
    });
  }
}