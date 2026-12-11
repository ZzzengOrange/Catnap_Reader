import 'dart:io';

import 'package:catnap/src/core/errors/user_facing_error.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('describeError', () {
    test('ENOSPC → 提示存储空间，而不是暴露 errno', () {
      final error = const FileSystemException(
        'write failed',
        '/tmp/a',
        OSError('', 28),
      );
      final result = describeError(error);
      expect(result.message, contains('空间'));
      expect(result.message, isNot(contains('errno')));
      expect(result.detail, contains('write failed'));
    });

    test('EACCES → 提示权限', () {
      final error = const FileSystemException(
        'open failed',
        '/tmp/a',
        OSError('', 13),
      );
      expect(describeError(error).message, contains('权限'));
    });

    test('ENOENT → 提示文件不见了', () {
      final error = const FileSystemException(
        'open failed',
        '/tmp/a',
        OSError('', 2),
      );
      expect(describeError(error).message, contains('文件不见了'));
    });

    test('FormatException → 提示格式不对', () {
      expect(
        describeError(const FormatException('unexpected end')).message,
        contains('格式'),
      );
    });

    test('中文 StateError 去掉 Bad state 前缀', () {
      final message = describeError(StateError('这本书没有本地文件路径')).message;
      expect(message, '这本书没有本地文件路径');
      expect(message, isNot(contains('Bad state')));
    });

    test('未知异常 → 通用但仍可行动', () {
      expect(describeError(Exception('boom')).message, contains('重试'));
    });
  });
}
