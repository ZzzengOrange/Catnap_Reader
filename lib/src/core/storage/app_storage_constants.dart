/// 磁盘存储布局的共享常量。
///
/// 所有读写书库存储结构的服务（导入、导出、备份、清理）都引用这里，
/// 这样改一个名字，所有地方自动跟上。
class AppStorageConstants {
  AppStorageConstants._();

  /// 存放压缩 `.epub` 文件的子目录。
  static const String booksDir = 'books';

  /// 存放解压出的封面图的子目录。
  static const String coversDir = 'covers';

  /// 存放序列化的 BookManifest JSON 的子目录（第 6 章用）。
  static const String manifestsDir = 'manifests';

  /// 备份归档里的书架元数据文件名（第 12 章用）。
  static const String shelfFile = 'shelf.json';
}