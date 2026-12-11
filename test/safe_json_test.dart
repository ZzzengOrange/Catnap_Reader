import 'package:catnap/src/features/library/data/services/safe_json.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SafeJson', () {
    test('requireString 缺失时抛 BackupFormatException（而不是 TypeError）', () {
      final m = <String, dynamic>{'title': '只有标题'};

      expect(
        () => SafeJson.requireString(m, 'fileHash'),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('requireInt 能接受 JSON 里的 double（3.0 → 3）', () {
      final m = <String, dynamic>{'totalChapters': 3.0};
      expect(SafeJson.requireInt(m, 'totalChapters'), 3);
    });

    test('requireInt 遇到字符串会抛 BackupFormatException', () {
      final m = <String, dynamic>{'totalChapters': '三章'};
      expect(
        () => SafeJson.requireInt(m, 'totalChapters'),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('stringList 容忍 null / 混入非字符串元素', () {
      final m = <String, dynamic>{
        'a': null,
        'b': ['x', 1, 'y', true],
      };
      expect(SafeJson.stringList(m, 'a'), isEmpty);
      expect(SafeJson.stringList(m, 'b'), ['x', 'y']);
    });

    test('mapList 跳过非 map 元素', () {
      final m = <String, dynamic>{
        'books': [
          {'fileHash': 'a'},
          'garbage',
          42,
          {'fileHash': 'b'},
        ],
      };
      final list = SafeJson.mapList(m, 'books');
      expect(list.length, 2);
      expect(list[0]['fileHash'], 'a');
      expect(list[1]['fileHash'], 'b');
    });
  });
}
