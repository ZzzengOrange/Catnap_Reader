import 'dart:io';

import 'package:catnap/src/core/errors/user_facing_error.dart';
import 'package:catnap/src/core/theme/contrast.dart';
import 'package:catnap/src/features/library/data/services/book_merge_policy.dart';
import 'package:catnap/src/features/library/data/services/safe_json.dart';
import 'package:catnap/src/features/library/domain/book.dart';
import 'package:catnap/src/features/reader/domain/bookmark.dart';
import 'package:catnap/src/features/reader/domain/bookmark_matching.dart';
import 'package:catnap/src/features/reader/domain/reader_settings.dart';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAIL: $name');
  }
  _passed++;
}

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

Bookmark makeBookmark({
  int spineIndex = 3,
  String? anchorId,
  double ratio = 0.5,
}) {
  return Bookmark.create(
    fileHash: 'hash_x',
    spineIndex: spineIndex,
    anchorId: anchorId,
    scrollRatio: ratio,
    createdAt: 1,
  );
}

void main() {
  // SafeJson：缺失/类型错不抛 TypeError
  try {
    SafeJson.requireString(<String, dynamic>{}, 'fileHash');
    throw StateError('FAIL: 缺失字段应该抛异常');
  } on BackupFormatException {
    _passed++;
  }

  check(SafeJson.requireInt({'n': 3.0}, 'n') == 3, 'requireInt 兼容 double');
  check(
    SafeJson.stringList({
          'b': ['x', 1, 'y', true],
        }, 'b').join(',') ==
        'x,y',
    'stringList 跳过非字符串',
  );
  check(
    SafeJson.mapList({
          'books': [
            {'a': 1},
            'x',
            2,
          ],
        }, 'books').length ==
        1,
    'mapList 跳过非 map',
  );

  // 颜色对比度（P0-4）
  final bw = contrastRatioForArgb(0xFF000000, 0xFFFFFFFF);
  check((bw - 21.0).abs() < 0.01, '黑白对比度 = 21:1');
  check(
    (contrastRatioForArgb(0xFF123456, 0xFF123456) - 1.0).abs() < 0.0001,
    '同色对比度 = 1:1',
  );

  for (final preset in ReaderThemePreset.values) {
    check(
      preset.contrastRatio >= kWcagAa,
      '主题「${preset.label}」对比度 ${preset.contrastRatio.toStringAsFixed(1)}:1 '
      '达到 WCAG AA',
    );
  }

  try {
    parseArgbHex('#fff');
    throw StateError('FAIL: 三位十六进制应该抛异常');
  } on FormatException {
    _passed++;
  }

  // 书签判重：进度优先，锚点不参与
  check(
    findBookmarkNear(
          [makeBookmark(anchorId: 'c3', ratio: 0.10)],
          spineIndex: 3,
          scrollRatio: 0.80,
          totalPages: 100,
        ) ==
        null,
    '同锚点但相隔 20 页 → 不是同一条（旧规则误删的回归）',
  );
  check(
    findBookmarkNear(
          [makeBookmark(anchorId: 'c3', ratio: 0.50)],
          spineIndex: 3,
          scrollRatio: 0.505,
          totalPages: 100,
        ) !=
        null,
    '同章 + 半页内 → 命中',
  );
  check(
    findBookmarkNear(
          [makeBookmark(ratio: 0.50)],
          spineIndex: 3,
          scrollRatio: 0.505,
          totalPages: 200,
        ) ==
        null,
    '200 页章节的相邻页 → 不同位置',
  );
  check(
    findBookmarkNear(
          [makeBookmark(ratio: 0.50)],
          spineIndex: 3,
          scrollRatio: 0.501,
          totalPages: 200,
        ) !=
        null,
    '同一页内的抖动 → 同一条',
  );
  check(
    findBookmarkNear(
          [makeBookmark(ratio: 0.0)],
          spineIndex: 3,
          scrollRatio: 0.0,
          totalPages: 1,
        ) !=
        null,
    '真实单页章节 → 整章算同一处',
  );
  check(
    findBookmarkNear(
          [makeBookmark(ratio: 0.50)],
          spineIndex: 3,
          scrollRatio: 0.515,
        ) !=
        null,
    '导入模式固定 2% 命中',
  );

  // 异常消息中文化（P0-1）
  check(
    userMessageFor(
      const FileSystemException('write failed', '/tmp/a', OSError('', 28)),
    ).contains('空间'),
    'ENOSPC → 提示存储空间不足',
  );
  check(
    userMessageFor(
      const FileSystemException('open failed', '/tmp/a', OSError('', 13)),
    ).contains('权限'),
    'EACCES → 提示没有权限',
  );
  check(
    userMessageFor(
      const FileSystemException('open failed', '/tmp/a', OSError('', 2)),
    ).contains('文件不见了'),
    'ENOENT → 提示文件不见了',
  );
  check(
    userMessageFor(
      const FormatException('unexpected end of input'),
    ).contains('格式'),
    'FormatException → 提示文件格式不对',
  );
  check(
    !userMessageFor(StateError('这本书没有本地文件路径')).contains('Bad state'),
    '中文 StateError 去掉 Bad state 前缀',
  );
  check(userMessageFor(Exception('boom')).contains('重试'), '未知异常 → 通用可行动提示');
  final local = makeBook(
    'h',
    updatedAt: 999,
    lastOpenedDate: 100,
    chapter: 1,
    progress: 0.1,
  );
  final backup = makeBook(
    'h',
    updatedAt: 100,
    lastOpenedDate: 500,
    chapter: 7,
    progress: 0.77,
  );
  check(mergeBackupBook(local, backup), '合并报告有变化');
  check(local.currentChapterIndex == 7, '备份进度被恢复（缺陷③回归）');
  check(local.updatedAt == 999, '元数据保持本地更新的那份');

  final neverOpened = makeBook('h2', updatedAt: 999, lastOpenedDate: null);
  final withProgress = makeBook(
    'h2',
    updatedAt: 100,
    lastOpenedDate: 500,
    chapter: 4,
  );
  check(mergeBackupBook(neverOpened, withProgress), 'null 视为很久以前');
  check(neverOpened.currentChapterIndex == 4, '从未打开过也能恢复进度');

  final deleted = makeBook('h3', updatedAt: 999, deleted: true);
  final alive = makeBook('h3', updatedAt: 100, deleted: false);
  check(mergeBackupBook(deleted, alive), '软删复活报告变化');
  check(!deleted.isDeleted, '软删被复活');

  final withCover = makeBook('h4', updatedAt: 1, coverPath: 'covers/a.jpg');
  final noCover = makeBook('h4', updatedAt: 200, coverPath: null);
  mergeBackupBook(withCover, noCover);
  check(withCover.coverPath == 'covers/a.jpg', '备份没封面时保留本地封面');

  final sameA = makeBook('h5', updatedAt: 100, lastOpenedDate: 100);
  final sameB = makeBook('h5', updatedAt: 100, lastOpenedDate: 100);
  check(!mergeBackupBook(sameA, sameB), '没有变化时不要求保存');

  // ignore: avoid_print
  print('verify_ch15_logic: $_passed 项通过');
}
