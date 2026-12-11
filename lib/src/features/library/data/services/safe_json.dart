/// 解析外部 JSON 的"安全读取"工具。
library;

/// 备份格式错误。
class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);

  @override
  String toString() => message;
}

class SafeJson {
  SafeJson._();

  /// 必填字符串。
  static String requireString(
    Map<String, dynamic> m,
    String key, {
    String? context,
  }) {
    final v = m[key];
    if (v is String) return v;
    throw BackupFormatException(
      '字段 "$key" 缺失或类型不是字符串'
      '${context == null ? '' : '（$context）'}',
    );
  }

  /// 可选字符串。
  static String? optionalString(Map<String, dynamic> m, String key) {
    final v = m[key];
    return v is String ? v : null;
  }

  /// 必填 int。
  static int requireInt(Map<String, dynamic> m, String key, {String? context}) {
    final v = m[key];
    if (v is int) return v;
    if (v is double) return v.toInt();
    throw BackupFormatException(
      '字段 "$key" 缺失或类型不是整数'
      '${context == null ? '' : '（$context）'}',
    );
  }

  /// 可选 int
  static int? optionalInt(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v is int) return v;
    if (v is double) return v.toInt();
    return null;
  }

  /// 可选 double
  static double? optionalDouble(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v is num) return v.toDouble();
    return null;
  }

  /// 可选 bool
  static bool? optionalBool(Map<String, dynamic> m, String key) {
    final v = m[key];
    return v is bool ? v : null;
  }

  /// 字符串列表。
  static List<String> stringList(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v is! List) return const [];
    return v.whereType<String>().toList();
  }

  /// Map 列表。
  static List<Map<String, dynamic>> mapList(
    Map<String, dynamic> m,
    String key,
  ) {
    final v = m[key];
    if (v is! List) return const [];
    return v.whereType<Map<String, dynamic>>().toList();
  }
}
