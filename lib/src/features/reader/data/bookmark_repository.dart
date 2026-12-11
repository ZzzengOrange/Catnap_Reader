import 'package:isar/isar.dart';

import '../domain/bookmark.dart';
import '../domain/bookmark_matching.dart';

/// 书签的数据访问层。
class BookmarkRepository {
  final Isar _isar;

  BookmarkRepository({required this._isar});

  /// 某本书的全部书签，按创建时间倒序（最新的在最前）
  Future<List<Bookmark>> getBookmarks(String fileHash) {
    return _isar.bookmarks
        .filter()
        .fileHashEqualTo(fileHash)
        .sortByCreatedAtDesc()
        .findAll();
  }

  /// 某本书的某个章节的书签
  Future<List<Bookmark>> getBookmarksForChapter(
    String fileHash,
    int spineIndex,
  ) {
    return _isar.bookmarks
        .filter()
        .fileHashEqualTo(fileHash)
        .and()
        .spineIndexEqualTo(spineIndex)
        .sortByCreatedAtDesc()
        .findAll();
  }

  /// 全部书签（跨书，最近的在前）。
  Future<List<Bookmark>> getRecentBookmarks({int limit = 50}) {
    return _isar.bookmarks.where().sortByCreatedAtDesc().limit(limit).findAll();
  }

  /// 全部书签（不限条数）。
  Future<List<Bookmark>> getAllBookmarks() {
    return _isar.bookmarks.where().findAll();
  }

  /// 这本书一共有几个书签（用于抽屉标题）
  Future<int> countBookmarks(String fileHash) {
    return _isar.bookmarks.filter().fileHashEqualTo(fileHash).count();
  }

  /// 是否已经在这个位置有书签了（用于按钮的"已加/未加"状态）。
  Future<Bookmark?> findExisting({
    required String fileHash,
    required int spineIndex,
    required double scrollRatio,
    // 阅读页传入真实页数（半页容差）；
    int? totalPages,
  }) async {
    final candidates = await getBookmarksForChapter(fileHash, spineIndex);
    return findBookmarkNear(
      candidates,
      spineIndex: spineIndex,
      scrollRatio: scrollRatio,
      totalPages: totalPages,
    );
  }

  Future<void> add(Bookmark bookmark) async {
    await _isar.writeTxn(() async {
      await _isar.bookmarks.put(bookmark);
    });
  }

  Future<void> delete(int id) async {
    await _isar.writeTxn(() async {
      await _isar.bookmarks.delete(id);
    });
  }

  /// 删掉某本书的全部书签（书被物理删除时调用）
  Future<int> deleteForBook(String fileHash) async {
    return _isar.writeTxn(() async {
      return _isar.bookmarks.filter().fileHashEqualTo(fileHash).deleteAll();
    });
  }

  /// 导入备份时用：按"同章 + 章内进度"合并去重（没有分页信息，固定 2%）。
  Future<void> mergeAll(List<Bookmark> incoming) async {
    if (incoming.isEmpty) return;

    // ① 事务外：按章节把已有书签读出来
    final existingByChapter = <String, List<Bookmark>>{};
    for (final b in incoming) {
      final key = '${b.fileHash}|${b.spineIndex}';
      if (existingByChapter.containsKey(key)) continue;
      existingByChapter[key] = await getBookmarksForChapter(
        b.fileHash,
        b.spineIndex,
      );
    }

    // ② 事务内：只写
    await _isar.writeTxn(() async {
      for (final b in incoming) {
        final candidates =
            existingByChapter['${b.fileHash}|${b.spineIndex}'] ?? const [];

        final existing = findBookmarkNear(
          candidates,
          spineIndex: b.spineIndex,
          scrollRatio: b.scrollRatio,
        );

        if (existing == null) {
          await _isar.bookmarks.put(b);
        } else if (b.createdAt < existing.createdAt) {
          // 同一个位置只保留更早的那条 —— 书签的"创建时间"是它唯一的时间语义
          existing.createdAt = b.createdAt;
          existing.excerpt ??= b.excerpt;
          existing.chapterTitle ??= b.chapterTitle;
          await _isar.bookmarks.put(existing);
        }
      }
    });
  }
}
