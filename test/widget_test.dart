import 'package:catnap/src/features/library/domain/book.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';

void main() {
  test('Book 的默认值符合设计约定', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final book = Book()
      ..fileHash = 'hash'
      ..title = '书名'
      ..author = '作者'
      ..authors = ['作者']
      ..epubVersion = '3.0'
      ..totalChapters = 12
      ..createdAt = now
      ..updatedAt = now;

    // 主键交给 Isar 自增
    expect(book.id, Isar.autoIncrement);
    // 新书默认未删除、未读完、进度为 0、从第 0 章开始
    expect(book.isDeleted, isFalse);
    expect(book.isFinished, isFalse);
    expect(book.readingProgress, 0.0);
    expect(book.currentChapterIndex, 0);
    // 瞬态字段默认 false
    expect(book.isImporting, isFalse);
    // 可为空的字段默认 null
    expect(book.description, isNull);
    expect(book.coverPath, isNull);
    expect(book.filePath, isNull);
    expect(book.lastOpenedDate, isNull);
  });
}
