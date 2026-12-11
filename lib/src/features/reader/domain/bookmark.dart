import 'package:isar/isar.dart';

part 'bookmark.g.dart';

/// 一条书签。
///
/// 独立表；`spineIndex` 是 full spine 下标，与 `Book.currentChapterIndex` 同语义。
@collection
class Bookmark {
  /// Isar 自增主键（不导出：换设备没有意义）
  Id id = Isar.autoIncrement;

  /// 书的身份：EPUB 文件内容的 SHA-256（与 [Book.fileHash] 同值）
  @Index()
  late String fileHash;

  /// full spine 下标（0 基，见类注释）
  late int spineIndex;

  /// 章内锚点 id（来自 TOC 的 `href.anchor`），可能为 null。
  String? anchorId;

  /// 章内进度（0.0–1.0）。
  late double scrollRatio;

  /// 用户标记时的摘录文本（显示在书签列表里）
  String? excerpt;

  /// 章节标题（冗余存储，避免每次查 TOC）
  String? chapterTitle;

  /// 创建时间（毫秒时间戳）
  @Index()
  late int createdAt;

  Bookmark();

  /// 便于构造的命名构造。
  Bookmark.create({
    required this.fileHash,
    required this.spineIndex,
    required this.scrollRatio,
    required this.createdAt,
    this.anchorId,
    this.excerpt,
    this.chapterTitle,
  });

  @override
  String toString() =>
      'Bookmark($fileHash #$spineIndex anchor=$anchorId ratio=$scrollRatio)';
}
