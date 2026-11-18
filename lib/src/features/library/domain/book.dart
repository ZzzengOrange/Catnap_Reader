import 'package:isar/isar.dart';

// ★ 关键：Must。Isar 的生成器会把 schema 写进同名的 .g.dart 文件。
// 少了这一行，BookSchema / book.g.dart 都不会存在。
part 'book.g.dart';

/// 书架里的一本书（**轻表**）。
///
/// 设计原则：**只放「书架列表要显示的东西」和「恢复阅读位置需要的最小信息」。**
/// EPUB 的完整结构（spine / 目录树 / manifest）不放这里。
@collection
class Book {
  /// 主键。Isar 自增，**不是业务 id**。
  /// 业务身份是下面的 fileHash。
  Id id = Isar.autoIncrement;

  /// 书的身份：EPUB 文件内容的 SHA-256（Base62 编码后的字符串）。
  ///
  /// ⚠️ 不是文件路径。路径会变（换手机、挪目录、iCloud 同步），
  /// 而「同样的字节 → 同样的哈希」是永恒的。
  @Index(unique: true)
  late String fileHash;

  // ==================== 元数据（书架要显示）====================

  /// 书名。加索引：① 支持按书名字典序排序 ② 将来做搜索
  @Index()
  late String title;

  /// 主要作者（多作者时取第一个）
  @Index()
  late String author;

  /// 全部作者
  late List<String> authors;

  /// 简介，可能没有
  String? description;

  /// EPUB 版本，如 '2.0' / '3.0'
  late String epubVersion;

  /// 总章数（第 6 章解析出来后回填）
  late int totalChapters;

  // ==================== 文件路径（**相对路径**）====================

  /// 封面图路径，如 'covers/abc123.jpg'
  /// 相对于 AppStorage.documentsPath。可为 null（还没生成封面）。
  String? coverPath;

  /// EPUB 文件路径，如 'books/abc123.epub'
  /// 同样相对 documentsPath。可为 null（还没下载/迁移中）。
  String? filePath;

  // ==================== 阅读进度 ====================

  /// 当前章节下标（0 开始，按 spine 顺序）
  @Index()
  int currentChapterIndex = 0;

  /// 整本书的阅读进度 0.0 ~ 1.0
  @Index()
  double readingProgress = 0.0;

  /// 当前章节内的滚动位置 0.0 ~ 1.0
  double? chapterScrollPosition;

  /// 最后一次打开的时间（毫秒时间戳）。null = 从没打开过。
  @Index()
  int? lastOpenedDate;

  /// 是否已读完
  bool isFinished = false;

  // ==================== 时间戳 ====================

  /// 导入时间（毫秒时间戳）
  @Index()
  late int createdAt;

  /// 最后修改时间（毫秒时间戳）。做同步/冲突解决时用它。
  @Index()
  late int updatedAt;

  // ==================== 软删除 ====================

  /// 软删除标记。删书时先置 true，确认文件也删干净了再物理删除。
  @Index()
  bool isDeleted = false;

  // ==================== 瞬态字段（不写数据库）====================

  /// 是否正在导入。**只存在于内存**，App 重启就没了 —— 这正是我们想要的。
  @ignore
  bool isImporting = false;
}
