import 'package:catnap/src/features/library/data/services/book_merge_policy.dart';
import 'package:catnap/src/features/library/domain/book.dart';
import 'package:flutter_test/flutter_test.dart';

/// 造一本"最小可构造"的书。
Book makeBook(
  String hash, {
  int updatedAt = 100,
  int? lastOpenedDate,
  int chapter = 0,
  double progress = 0.0,
  bool deleted = false,
  String? coverPath,
}) {
  return Book()
    ..fileHash = hash
    ..title = '书 $hash'
    ..author = '作者'
    ..authors = const ['作者']
    ..epubVersion = '3.0'
    ..totalChapters = 10
    ..currentChapterIndex = chapter
    ..readingProgress = progress
    ..lastOpenedDate = lastOpenedDate
    ..isDeleted = deleted
    ..coverPath = coverPath
    ..createdAt = 1
    ..updatedAt = updatedAt;
}

void main() {
  group('mergeBackupBook', () {
    test('备份进度更新、但本地元数据更新时，进度仍然被恢复（缺陷 ③ 回归）', () {
      // 本地：进度旧（lastOpenedDate = 100），元数据新（updatedAt = 999）
      final local = makeBook(
        'hash_x',
        updatedAt: 999,
        lastOpenedDate: 100,
        chapter: 1,
        progress: 0.1,
      );

      // 备份：进度新（500），元数据旧（100）
      final backup = makeBook(
        'hash_x',
        updatedAt: 100,
        lastOpenedDate: 500,
        chapter: 7,
        progress: 0.77,
      );

      final changed = mergeBackupBook(local, backup);

      expect(changed, isTrue, reason: '有变化就必须让调用方保存');
      expect(local.currentChapterIndex, 7, reason: '备份里的进度更新，必须被持久化');
      expect(local.readingProgress, closeTo(0.77, 1e-9));
      expect(local.updatedAt, 999, reason: '元数据保持本地（备份更旧）');
    });

    test('本地从没打开过（null）时，备份的进度应该恢复进来', () {
      final local = makeBook('hash_x', updatedAt: 999, lastOpenedDate: null);
      final backup = makeBook(
        'hash_x',
        updatedAt: 100,
        lastOpenedDate: 500,
        chapter: 3,
        progress: 0.4,
      );

      expect(mergeBackupBook(local, backup), isTrue);
      expect(local.currentChapterIndex, 3);
      expect(local.lastOpenedDate, 500);
    });

    test('备份元数据更新时整体覆盖，但备份没封面要保留本地封面', () {
      final local = makeBook('hash_x', updatedAt: 1, coverPath: 'covers/a.jpg');
      final backup = makeBook('hash_x', updatedAt: 200, coverPath: null);

      expect(mergeBackupBook(local, backup), isTrue);
      expect(local.updatedAt, 200);
      expect(local.coverPath, 'covers/a.jpg');
    });

    test('本地被软删、备份里活着 → 复活', () {
      final local = makeBook('hash_x', updatedAt: 999, deleted: true);
      final backup = makeBook('hash_x', updatedAt: 100, deleted: false);

      expect(mergeBackupBook(local, backup), isTrue);
      expect(local.isDeleted, isFalse);
    });

    test('完全相同的两份 → 不需要保存', () {
      final local = makeBook('hash_x', updatedAt: 100, lastOpenedDate: 100);
      final backup = makeBook('hash_x', updatedAt: 100, lastOpenedDate: 100);

      expect(mergeBackupBook(local, backup), isFalse);
    });

    test('只有封面缺失时也会报告变化（纯增益）', () {
      final local = makeBook('hash_x', updatedAt: 999, coverPath: null);
      final backup = makeBook(
        'hash_x',
        updatedAt: 100,
        coverPath: 'covers/a.jpg',
      );

      expect(mergeBackupBook(local, backup), isTrue);
      expect(local.coverPath, 'covers/a.jpg');
    });
  });
}
