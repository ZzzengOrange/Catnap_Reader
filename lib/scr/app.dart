import 'package:flutter/material.dart';

/// 应用的根 Widget：负责主题、国际化、路由。
/// main.dart 只负责"启动"，不负责"长什么样"。
class EpubReaderApp extends StatelessWidget {
  const EpubReaderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EPUB Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF7B9CAE)),
        scaffoldBackgroundColor: const Color(0xFFFCFCFA),
      ),
      home: const Scaffold(
        body: Center(child: Text('EPUB Reader')),
      ),
    );
  }
}