import 'package:flutter/foundation.dart';
import 'package:isar/isar.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/library/domain/book.dart';
import '../../features/reader/domain/bookmark.dart';

/// Isar 数据库的生命周期管理。
class BookDatabase {
  BookDatabase._();

  static Isar? _instance;

  /// 打开数据库（幂等：重复调用返回同一个实例）。
  ///
  /// `schemas` 必须列出所有表，漏一张会在访问时抛 `Schema not found`。
  static Future<Isar> open() async {
    if (_instance != null) {
      return _instance!;
    }

    // 数据库文件放「支持目录」，不放「文档目录」：文档目录会被 iCloud 备份，数据库文件不适合被外部同步。
    final dir = await getApplicationSupportDirectory();

    _instance = await Isar.open(
      [
        BookSchema, // 书架（轻表）
        BookmarkSchema, // 书签（独立表）
      ],
      directory: dir.path,
      // Isar Inspector：调试工具，能在浏览器里看数据库内容。
      inspector: kDebugMode,
    );

    return _instance!;
  }

  /// 当前实例。还没打开时为 null。
  static Isar? get instanceOrNull => _instance;

  /// 关闭数据库。
  static Future<void> close() async {
    await _instance?.close();
    _instance = null;
  }
}
