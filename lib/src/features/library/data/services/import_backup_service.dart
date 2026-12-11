import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../../core/errors/user_facing_error.dart';
import '../../../../core/storage/app_storage.dart';
import '../../../../core/storage/app_storage_constants.dart';
import '../../../reader/data/bookmark_repository.dart';
import '../../../reader/domain/bookmark.dart';
import '../../application/progress_log.dart';
import '../../domain/book.dart';
import '../book_repository.dart';
import 'book_merge_policy.dart';
import 'safe_json.dart';

// 结果类型

sealed class ImportResult {
  const ImportResult();
}

final class ImportSuccess extends ImportResult {
  final int importedBooks;

  /// 备份里缺文件 / 没有对应记录而跳过的本数
  final int skippedBooks;

  /// 单本解析失败的数量（不影响其它本）
  final int failedBooks;

  final int importedBookmarks;

  const ImportSuccess({
    required this.importedBooks,
    this.skippedBooks = 0,
    this.failedBooks = 0,
    this.importedBookmarks = 0,
  });
}

final class ImportFailure extends ImportResult {
  final String message;
  const ImportFailure(this.message);
}

// 进度事件

/// 备份恢复进度（继承 [ProgressLog]，可以直接喂给进度弹窗）。
class BackupImportProgress extends ProgressLog {
  /// 已经处理完的书籍数
  final int current;

  /// 总书籍数
  final int total;

  /// 当前正在处理的书（标题或 hash）
  final String currentFileName;

  /// 只在"最后一条"上有值：整次导入的成功/失败
  final ImportResult? result;

  BackupImportProgress({
    required this.current,
    required this.total,
    required this.currentFileName,
    this.result,
    String? message,
  }) : super(
         message ?? _resultToMessage(result, currentFileName, current, total),
         _resultToLogType(result),
       );

  /// 是否已经处理完（UI 可以用来关掉进度条）
  bool get isCompleted => result != null && (total == 0 || current >= total);
}

String _resultToMessage(
  ImportResult? result,
  String currentFileName,
  int current,
  int total,
) {
  if (result == null) {
    return '正在导入「$currentFileName」（$current/$total）…';
  }
  if (result is ImportSuccess) {
    return '「$currentFileName」导入完成。';
  }
  if (result is ImportFailure) {
    return '导入失败：${result.message}';
  }
  return '未知的导入结果。';
}

ProgressLogType _resultToLogType(ImportResult? result) {
  if (result == null) return ProgressLogType.info;
  if (result is ImportSuccess) return ProgressLogType.success;
  if (result is ImportFailure) return ProgressLogType.error;
  return ProgressLogType.info;
}

// 服务

/// 从备份目录恢复书库：先校验 shelf.json，再逐本合并。
class ImportBackupService {
  final BookRepository _bookRepository;
  final BookmarkRepository _bookmarkRepository;

  ImportBackupService({
    required this._bookRepository,
    required this._bookmarkRepository,
  });

  /// 从 [backupDirPath] 恢复书库，实时发出 [BackupImportProgress] 事件。
  Stream<ProgressLog> importLibraryFromFolder(String backupDirPath) async* {
    BackupImportProgress failure(String message) => BackupImportProgress(
      current: 0,
      total: 0,
      currentFileName: '',
      result: ImportFailure(message),
      message: '导入失败：$message',
    );

    try {
      // 1. 找并读取 shelf.json
      final shelfFile = File(
        p.join(backupDirPath, AppStorageConstants.shelfFile),
      );
      if (!await shelfFile.exists()) {
        yield failure(
          '这个文件夹里没有 ${AppStorageConstants.shelfFile}。\n'
          '请选择备份文件夹本身（里面有 books/、covers/、shelf.json）。',
        );
        return;
      }

      yield const ProgressLog('正在读取备份元数据…', ProgressLogType.info);
      final text = await shelfFile.readAsString();
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        yield failure('备份元数据格式错误：顶层不是 JSON 对象。');
        return;
      }

      // 2. 版本与必填字段预检（在解析任何一本书之前）
      final version = SafeJson.optionalInt(decoded, 'version') ?? 1;
      if (version > 1) {
        yield failure('这个备份来自更新的版本（version=$version），请升级 App 后再导入。');
        return;
      }

      if (decoded['books'] is! List) {
        yield failure('备份元数据损坏：缺少 books 列表。');
        return;
      }

      final booksJson = SafeJson.mapList(decoded, 'books');
      final bookmarksJson = SafeJson.mapList(decoded, 'bookmarks');

      if (booksJson.isEmpty) {
        yield const ProgressLog('备份里没有书，无事可做。', ProgressLogType.warning);
      } else {
        yield ProgressLog('准备恢复 ${booksJson.length} 本书…', ProgressLogType.info);
      }

      // 3. 确保内部目录存在
      await Directory(AppStorage.booksPath).create(recursive: true);
      await Directory(AppStorage.coversPath).create(recursive: true);

      // 4. 逐本恢复：边做边 yield，每本立刻 upsert
      var imported = 0;
      var skipped = 0;
      var failed = 0;

      for (final bookMap in booksJson) {
        // 单本书的字段校验：坏一本不该拖垮整个恢复
        String hash;
        String displayName;
        try {
          hash = SafeJson.requireString(
            bookMap,
            'fileHash',
            context: 'books[]',
          );
          final title = SafeJson.optionalString(bookMap, 'title')?.trim();
          displayName = (title != null && title.isNotEmpty) ? title : hash;
        } on BackupFormatException catch (e) {
          failed++;
          yield ProgressLog('跳过一本损坏的记录：${e.message}', ProgressLogType.warning);
          continue;
        }

        yield BackupImportProgress(
          current: imported,
          total: booksJson.length,
          currentFileName: displayName,
        );

        // 备份里没有这本书的 EPUB → 跳过（元数据留着也没用）
        final srcEpub = File(
          p.join(backupDirPath, AppStorageConstants.booksDir, '$hash.epub'),
        );
        if (!await srcEpub.exists()) {
          skipped++;
          yield ProgressLog(
            '警告：「$displayName」的文件在备份里缺失，跳过。',
            ProgressLogType.warning,
          );
          continue;
        }

        try {
          // A. 复制 EPUB（目标已存在则不重复拷）
          final destEpub = File('${AppStorage.booksPath}$hash.epub');
          if (!await destEpub.exists()) {
            await srcEpub.copy(destEpub.path);
          }

          // B. 复制封面（失败不影响书本身）
          String? restoredCoverPath;
          final coverSrc = await _findBackupCover(backupDirPath, hash);
          if (coverSrc != null) {
            final coverName = p.basename(coverSrc.path);
            final destCover = File('${AppStorage.coversPath}$coverName');
            await coverSrc.copy(destCover.path);
            restoredCoverPath = '${AppStorageConstants.coversDir}/$coverName';
          }

          // C. 构造 Book（路径由这里重建，不从备份读）
          final backupBook = _bookFromMap(
            bookMap,
            fileHash: hash,
            coverPath: restoredCoverPath,
          );

          // -- D. 合并（新书直接存；
          final existing = await _bookRepository.getBookByHash(hash);
          if (existing == null) {
            await _bookRepository.saveBook(backupBook);
          } else {
            // 备份有封面、本地没有 → 先补上；
            if (restoredCoverPath != null && existing.coverPath == null) {
              existing.coverPath = restoredCoverPath;
            }
            // 缺陷 ③ 的修法：由 mergeBackupBook 明确报告"有没有变"，有变化就保存 —— 不再依赖"碰巧进了某个分支才落盘"。
            final changed = mergeBackupBook(existing, backupBook);
            if (changed || restoredCoverPath != null) {
              await _bookRepository.saveBook(existing);
            }
          }

          imported++;
          debugPrint(
            '[ImportBackup] 已恢复「$displayName」（$imported/${booksJson.length}）。',
          );

          yield BackupImportProgress(
            current: imported,
            total: booksJson.length,
            currentFileName: displayName,
            result: ImportSuccess(importedBooks: imported),
            message: '「$displayName」导入完成。',
          );
        } on BackupFormatException catch (e) {
          failed++;
          yield ProgressLog(
            '「$displayName」的记录不完整，跳过：${e.message}',
            ProgressLogType.warning,
          );
        } catch (e, st) {
          failed++;
          debugPrint('[ImportBackup] $hash 恢复失败：$e\n$st');
          yield ProgressLog(
            '「$displayName」恢复失败，跳过：${userMessageFor(e)}',
            ProgressLogType.error,
          );
        }
      }

      // 5. 恢复书签（可选段；整段失败也不影响书）
      var importedBookmarks = 0;
      if (bookmarksJson.isNotEmpty) {
        yield const ProgressLog('正在恢复书签…', ProgressLogType.info);
        try {
          final existingHashes = <String>{};
          for (final b in booksJson) {
            final hash = SafeJson.optionalString(b, 'fileHash');
            if (hash != null) existingHashes.add(hash);
          }

          final incoming = <Bookmark>[];
          for (final m in bookmarksJson) {
            try {
              final hash = SafeJson.requireString(
                m,
                'fileHash',
                context: 'bookmarks[]',
              );
              if (!existingHashes.contains(hash)) continue;
              incoming.add(_bookmarkFromMap(m, fileHash: hash));
            } on BackupFormatException catch (e) {
              yield ProgressLog(
                '跳过一条损坏的书签：${e.message}',
                ProgressLogType.warning,
              );
            }
          }

          await _bookmarkRepository.mergeAll(incoming);
          importedBookmarks = incoming.length;
          yield ProgressLog(
            '书签恢复完成（$importedBookmarks 条）。',
            ProgressLogType.info,
          );
        } catch (e) {
          debugPrint('[ImportBackup] 书签恢复失败：$e');
          yield ProgressLog(
            '书签恢复失败（书本身已恢复）：${userMessageFor(e)}',
            ProgressLogType.warning,
          );
        }
      }

      // 6. 收尾统计
      final summary = ImportSuccess(
        importedBooks: imported,
        skippedBooks: skipped,
        failedBooks: failed,
        importedBookmarks: importedBookmarks,
      );
      final summaryText =
          '导入完成：成功 $imported 本'
          '${skipped > 0 ? '，跳过 $skipped 本' : ''}'
          '${failed > 0 ? '，失败 $failed 本' : ''}'
          '${importedBookmarks > 0 ? '，书签 $importedBookmarks 条' : ''}。';

      yield BackupImportProgress(
        current: booksJson.length,
        total: booksJson.length,
        currentFileName: '',
        result: summary,
        message: summaryText,
      );
    } on FormatException catch (e) {
      debugPrint('[ImportBackup] JSON 解析失败：$e');
      yield failure('备份数据解析失败，文件可能已损坏');
    } on BackupFormatException catch (e) {
      debugPrint('[ImportBackup] 备份格式错误：$e');
      yield failure(e.message);
    } on FileSystemException catch (e) {
      debugPrint('[ImportBackup] 文件系统错误：$e');
      yield failure(userMessageFor(e));
    } catch (e, st) {
      debugPrint('[ImportBackup] 未预期的错误：$e\n$st');
      yield failure(userMessageFor(e));
    }
  }

  /// 在备份的 covers/ 里找这本书的封面（数据库不导出 coverPath，所以只能按 hash + 后缀找）。
  Future<File?> _findBackupCover(String backupDirPath, String hash) async {
    for (final ext in const ['jpg', 'png', 'jpeg', 'webp', 'gif', 'bmp']) {
      final file = File(
        p.join(backupDirPath, AppStorageConstants.coversDir, '$hash.$ext'),
      );
      if (await file.exists()) return file;
    }
    return null;
  }

  // JSON → 领域对象（全部走 SafeJson）

  /// 反序列化 [Book]。
  Book _bookFromMap(
    Map<String, dynamic> m, {
    required String fileHash,
    required String? coverPath,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final author = SafeJson.optionalString(m, 'author') ?? '(未知作者)';
    final authors = SafeJson.stringList(m, 'authors');

    return Book()
      // 必填字段：缺失就抛 BackupFormatException（上层会跳过这本）
      ..fileHash = SafeJson.requireString(m, 'fileHash', context: 'books[]')
      ..title = SafeJson.optionalString(m, 'title') ?? '(无标题)'
      ..author = author
      ..authors = authors.isEmpty ? [author] : authors
      ..description = SafeJson.optionalString(m, 'description')
      ..epubVersion = SafeJson.optionalString(m, 'epubVersion') ?? '2.0'
      ..totalChapters = SafeJson.optionalInt(m, 'totalChapters') ?? 0
      ..currentChapterIndex =
          SafeJson.optionalInt(m, 'currentChapterIndex') ?? 0
      ..readingProgress = SafeJson.optionalDouble(m, 'readingProgress') ?? 0.0
      ..chapterScrollPosition = SafeJson.optionalDouble(
        m,
        'chapterScrollPosition',
      )
      ..lastOpenedDate = SafeJson.optionalInt(m, 'lastOpenedDate')
      ..isFinished = SafeJson.optionalBool(m, 'isFinished') ?? false
      ..createdAt = SafeJson.optionalInt(m, 'createdAt') ?? now
      ..updatedAt = SafeJson.optionalInt(m, 'updatedAt') ?? now
      ..isDeleted = SafeJson.optionalBool(m, 'isDeleted') ?? false
      // 路径重建：文件名就是 hash，位置就是约定的 books/
      ..filePath = '${AppStorageConstants.booksDir}/$fileHash.epub'
      ..coverPath = coverPath;
  }

  Bookmark _bookmarkFromMap(
    Map<String, dynamic> m, {
    required String fileHash,
  }) {
    final ratio = SafeJson.optionalDouble(m, 'scrollRatio') ?? 0.0;

    return Bookmark.create(
      fileHash: fileHash,
      // 本项目 spineIndex 是 full spine 下标，备份里存的也是同一种语义
      spineIndex: SafeJson.optionalInt(m, 'spineIndex') ?? 0,
      anchorId: SafeJson.optionalString(m, 'anchorId'),
      scrollRatio: ratio.clamp(0.0, 1.0),
      excerpt: SafeJson.optionalString(m, 'excerpt'),
      chapterTitle: SafeJson.optionalString(m, 'chapterTitle'),
      createdAt:
          SafeJson.optionalInt(m, 'createdAt') ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}
