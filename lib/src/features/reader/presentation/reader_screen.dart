import 'package:flutter/material.dart';

/// 阅读器页。
///
/// 第 2 章只有骨架。第 6 章开始它才会真的把 EPUB 正文渲染出来。
///
/// 注意它只接一个 [fileHash]——不是整个书籍对象。
/// 阅读器需要的一切（spine、目录、进度）都靠这个 hash 去数据库/文件系统里取，
/// 这样「分享打开」「从通知栏进入」等入口都能复用同一个页面。
class ReaderScreen extends StatelessWidget {
  final String fileHash;

  const ReaderScreen({super.key, required this.fileHash});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('阅读器'),
        // 阅读页通常不要返回箭头遮盖正文，第 6 章会换成手势/菜单
        automaticallyImplyLeading: true,
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('阅读器页 /read/:id',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            Text('fileHash = $fileHash'),
            const SizedBox(height: 24),
            const Text('（第 6 章这里会出现正文）',
                style: TextStyle(color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}