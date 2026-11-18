import 'package:flutter/foundation.dart';
import 'package:isar/isar.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/library/domain/book.dart';

/// Isar 数据库的生命周期管理。
///
/// 职责只有两件事：打开、关闭。查询逻辑全在 Repository 里。
class BookDatabase {
  BookDatabase._();

  static Isar? _instance;

  /// 打开数据库（幂等：重复调用返回同一个实例）。
  ///
  /// ★ `schemas` 数组里**必须列出所有表**。漏一张，
  ///   操作那张表时就会抛 `IsarError: Schema not found`。
  static Future<Isar> open() async {
    if (_instance != null) {
      return _instance!;
    }

    // 数据库文件放「支持目录」，不放「文档目录」：
    // 文档目录会被 iCloud 备份，数据库文件不适合被外部同步。
    final dir = await getApplicationSupportDirectory();

    _instance = await Isar.open(
      [
        BookSchema, // ← 本章唯一的表
      ],
      directory: dir.path,
      // Isar Inspector：调试工具，能在浏览器里看数据库内容。
      // 只在 debug build 打开，release 里如果为 true 会有额外开销。
      inspector: kDebugMode,
    );

    return _instance!;
  }

  /// 当前实例。还没 open 时返回 null —— 调用方负责判断。
  static Isar? get instanceOrNull => _instance;

  /// 关闭数据库。App 退出、测试 tearDown 时用。
  static Future<void> close() async {
    await _instance?.close();
    _instance = null;
  }
}