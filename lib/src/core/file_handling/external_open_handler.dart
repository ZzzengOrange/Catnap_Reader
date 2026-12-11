import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/library/application/import_notifier.dart';
import '../router/app_router.dart';
import 'external_open_service.dart';

class ExternalOpenHandler extends ConsumerStatefulWidget {
  final Widget child;

  const ExternalOpenHandler({super.key, required this.child});

  @override
  ConsumerState<ExternalOpenHandler> createState() => _ExternalOpenHandlerState();
}

class _ExternalOpenHandlerState extends ConsumerState<ExternalOpenHandler> {
  @override
  void initState() {
    super.initState();

    // 热启动：App 在跑的时候点文件
    ExternalOpenService.listen(
      onFile: _handleIncoming,
      onError: (message) => _showSnack('打开文件失败：$message'),
    );

    // 冷启动：这一次启动可能就是被"打开方式"拉起来的。
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeInitialFile());
  }

  @override
  void dispose() {
    ExternalOpenService.stopListening();
    super.dispose();
  }

  Future<void> _takeInitialFile() async {
    final file = await ExternalOpenService.takeInitialFile();
    if (file != null) await _handleIncoming(file);
  }

  Future<void> _handleIncoming(IncomingFile file) async {
    if (!mounted) return;

    // 外部打开时，用户可能正停在阅读页 —— 先回到书架，否则导入完成后界面毫无变化，看起来像"点了没反应"。
    ref.read(appRouterProvider).go('/');

    _showSnack('正在导入 ${file.name} …');

    await ref
        .read(importNotifierProvider.notifier)
        .importFile(File(file.path), displayName: file.name);
  }

  void _showSnack(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    // watch 而不是 read：ImportNotifier 是 autoDispose 的，导入是长异步任务，没有监听者会被提前销毁，之后每次 `state = ...` 都会抛 "Cannot use ref after dispose"。
    ref.watch(importNotifierProvider);

    // 统一的导入结果提示（书架导入 / 外部打开导入共用）
    ref.listen<ImportProgress?>(importNotifierProvider, (previous, next) {
      if (next == null) return;
      if (next.stage == ImportStage.success || next.stage == ImportStage.failed) {
        _showSnack(next.label);
      }
    });

    return widget.child;
  }
}
