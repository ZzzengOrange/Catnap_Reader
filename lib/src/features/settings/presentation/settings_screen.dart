import 'package:flutter/material.dart';

/// 设置页。第 10 章会在这里放字号、主题、行距等阅读设置。
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: const [
          ListTile(
            leading: Icon(Icons.text_fields_outlined),
            title: Text('字号与行距'),
            subtitle: Text('第 10 章'),
          ),
          ListTile(
            leading: Icon(Icons.palette_outlined),
            title: Text('主题'),
            subtitle: Text('第 10 章'),
          ),
          ListTile(
            leading: Icon(Icons.storage_outlined),
            title: Text('存储管理'),
            subtitle: Text('第 12 章'),
          ),
        ],
      ),
    );
  }
}