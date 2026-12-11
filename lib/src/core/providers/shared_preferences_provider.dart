import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 同步可用的 [SharedPreferences] 实例。
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError(
    'sharedPreferencesProvider 还没有被初始化！\n'
    '请在 main.dart 里 await SharedPreferences.getInstance()，'
    '然后用 sharedPreferencesProvider.overrideWithValue(prefs) 注入。',
  );
});
