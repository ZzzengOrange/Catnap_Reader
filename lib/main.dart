import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'src/app.dart';
import 'src/core/database/book_database.dart';
import 'src/core/storage/app_storage.dart';

void main() async {
  // ① 必须第一行：任何要碰原生能力的代码之前，先初始化 Flutter 的绑定。
  //    没有它，path_provider / isar 的 MethodChannel 调用会抛异常。
  WidgetsFlutterBinding.ensureInitialized();

  // ② 初始化路径（异步，必须 await）
  await AppStorage.init();

  // ③ 打开数据库（异步，必须 await）
  await BookDatabase.open();

  runApp(
    const ProviderScope(
      child: EpubReaderApp(),
    ),
  );
}
