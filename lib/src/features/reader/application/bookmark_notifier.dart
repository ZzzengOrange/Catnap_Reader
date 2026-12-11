import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/database/providers.dart';
import '../domain/bookmark.dart';

part 'bookmark_notifier.g.dart';

/// 某一本书的书签列表状态。
@riverpod
class BookmarkList extends _$BookmarkList {
  @override
  Future<List<Bookmark>> build(String fileHash) async {
    final repo = ref.watch(bookmarkRepositoryProvider);
    return repo.getBookmarks(fileHash);
  }

  /// 加一个书签。
  Future<bool> addBookmark({
    required int spineIndex,
    String? anchorId,
    required double scrollRatio,
    int? totalPages,
    String? excerpt,
    String? chapterTitle,
  }) async {
    final repo = ref.read(bookmarkRepositoryProvider);

    final existing = await repo.findExisting(
      fileHash: fileHash,
      spineIndex: spineIndex,
      scrollRatio: scrollRatio,
      totalPages: totalPages,
    );
    if (existing != null) return false;

    // 比例先夹到合法区间：JS 上报的页码偶发会比总页数大 1（最后一页不足一屏）
    final bookmark = Bookmark.create(
      fileHash: fileHash,
      spineIndex: spineIndex,
      anchorId: anchorId,
      scrollRatio: scrollRatio.clamp(0.0, 1.0),
      excerpt: excerpt,
      chapterTitle: chapterTitle,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );

    await repo.add(bookmark);

    final current = state.valueOrNull ?? const <Bookmark>[];
    state = AsyncValue.data(<Bookmark>[bookmark, ...current]);
    return true;
  }

  /// 删一个书签
  Future<void> removeBookmark(int id) async {
    final repo = ref.read(bookmarkRepositoryProvider);
    await repo.delete(id);

    final current = state.valueOrNull ?? const <Bookmark>[];
    state = AsyncValue.data(
      current.where((b) => b.id != id).toList(growable: false),
    );
  }
}
