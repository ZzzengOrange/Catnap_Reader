import '../../domain/book.dart';

/// 备份书单与本地书单的合并规则。
bool mergeBackupBook(Book existing, Book backup) {
  var changed = false;

  final localOpened = existing.lastOpenedDate ?? 0;
  final backupOpened = backup.lastOpenedDate ?? 0;

  if (backupOpened > localOpened) {
    existing.currentChapterIndex = backup.currentChapterIndex;
    existing.readingProgress = backup.readingProgress;
    existing.chapterScrollPosition = backup.chapterScrollPosition;
    existing.isFinished = backup.isFinished;
    existing.lastOpenedDate = backup.lastOpenedDate;
    changed = true;
  }

  // 规则 2：元数据按 updatedAt
  if (backup.updatedAt > existing.updatedAt) {
    existing.title = backup.title;
    existing.author = backup.author;
    existing.authors = backup.authors;
    existing.description = backup.description;
    existing.epubVersion = backup.epubVersion;
    existing.totalChapters = backup.totalChapters;
    existing.isDeleted = backup.isDeleted;
    existing.updatedAt = backup.updatedAt;

    // 备份里有封面才覆盖：备份里的 coverPath 是"导入时重建的"，没有成功复制封面时是 null —— 不能拿 null 抹掉本地好封面。
    if (backup.coverPath != null) {
      existing.coverPath = backup.coverPath;
    }
    // createdAt 保留本地：它是"这本书第一次进这台设备"的时间，换机后也没必要改写成旧设备的导入时间。
    changed = true;
  } else if (!backup.isDeleted && existing.isDeleted) {
    // 规则 3：复活被软删的书
    existing.isDeleted = false;
    changed = true;
  } else if (backup.coverPath != null && existing.coverPath == null) {
    // 元数据没有更新，但本地缺封面、备份有 → 补上（纯增益，不动其它字段）
    existing.coverPath = backup.coverPath;
    changed = true;
  }

  return changed;
}
