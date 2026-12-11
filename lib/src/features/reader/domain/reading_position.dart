/// 快照：用户此刻在书里的哪一行。
class ReadingPosition {
  /// full spine 下标（0 基）
  final int spineIndex;

  /// 章内锚点 id（可能为 null）
  final String? anchorId;

  /// 章内进度（0.0–1.0）
  final double scrollRatio;

  /// 章节标题（显示用）
  final String? chapterTitle;

  const ReadingPosition({
    required this.spineIndex,
    required this.scrollRatio,
    this.anchorId,
    this.chapterTitle,
  });

  @override
  String toString() =>
      'ReadingPosition(#$spineIndex, anchor=$anchorId, '
      'ratio=${scrollRatio.toStringAsFixed(3)})';
}
