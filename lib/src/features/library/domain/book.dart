import 'package:isar/isar.dart';

// 关键：Must。
part 'book.g.dart';

/// 书架里的一本书（轻表）。
@collection
class Book {
  Id id = Isar.autoIncrement;

  /// 书的身份：EPUB 文件内容的 SHA-256（Base62 编码后的字符串）。
  @Index(unique: true)
  late String fileHash;

  // 元数据（书架要显示）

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

  late int totalChapters;

  // 文件路径（相对路径）

  /// 封面图路径，如 'covers/abc123.jpg' 相对于 AppStorage.documentsPath。
  String? coverPath;

  /// EPUB 文件路径，如 'books/abc123.epub' 同样相对 documentsPath。
  String? filePath;

  // 阅读进度

  /// 当前章节下标（0 开始，按 spine 顺序）
  @Index()
  int currentChapterIndex = 0;

  /// 整本书的阅读进度 0.0 ~ 1.0
  @Index()
  double readingProgress = 0.0;

  /// 当前章节内的滚动位置 0.0 ~ 1.0
  double? chapterScrollPosition;

  /// 最后一次打开的时间（毫秒时间戳）。
  @Index()
  int? lastOpenedDate;

  /// 是否已读完
  bool isFinished = false;

  // 时间戳

  /// 导入时间（毫秒时间戳）
  @Index()
  late int createdAt;

  /// 最后修改时间（毫秒时间戳）。
  @Index()
  late int updatedAt;

  // 软删除

  /// 软删除标记。
  @Index()
  bool isDeleted = false;

  // 瞬态字段（不写数据库）

  /// 是否正在导入。
  @ignore
  bool isImporting = false;
}
