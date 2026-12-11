import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/reader_renderer_mode.dart';
import '../../../core/database/providers.dart';
import '../../../core/file_handling/backup_bridge.dart';
import '../../../rust/api/simple.dart' as rust_simple;
import '../../library/application/bookshelf_notifier.dart';
import '../../library/data/services/export_backup_service.dart';
import '../../library/data/services/import_backup_service.dart';
import '../../library/data/services/storage_cleanup_service.dart';
import '../../library/presentation/widgets/import_progress_dialog.dart';
import '../../reader/application/reader_settings_notifier.dart';
import 'widgets/reader_link_handling_selector.dart';
import 'widgets/reader_page_turn_selector.dart';
import 'widgets/reader_settings_section.dart';

/// 设置页。
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  @override
  void dispose() {
    // 立刻把队列里剩下的设置写盘。
    ref.read(readerSettingsProvider.notifier).flush();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(readerSettingsProvider);
    final notifier = ref.read(readerSettingsProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 48),
        children: [
          // 阅读设置区
          const _SectionTitle('阅读'),
          ReaderSettingsSection(
            settings: settings,
            onZoomChanged: notifier.setZoom,
            onMarginsChanged: notifier.setMargins,
            onThemeChanged: notifier.setThemeIndex,
            onLineHeightChanged: notifier.setLineHeight,
            onParagraphSpacingChanged: notifier.setParagraphSpacing,
            onTextIndentChanged: notifier.setTextIndent,
            onTextAlignChanged: (value) {
              notifier.setTextAlign(value);
              notifier.flush();
            },
            onFontFamilyChanged: (value) {
              notifier.setFontFamily(value);
              notifier.flush();
            },
            // 松手才落盘：拖动过程只改内存里的 state（正文实时跟着变）
            onInteractionEnd: notifier.flush,
          ),

          const Divider(height: 32),

          // 渲染层开关（Stage 5A）：默认新版，出问题可一键回旧层。
          const _SectionTitle('渲染'),
          ValueListenableBuilder<bool>(
            valueListenable: ReaderRendererMode.useFramed,
            builder: (context, useFramed, _) => SwitchListTile(
              value: useFramed,
              onChanged: (value) => ReaderRendererMode.useFramed.value = value,
              secondary: const Icon(Icons.web_outlined),
              title: const Text('使用新版渲染引擎'),
              subtitle: const Text('关闭后回到旧渲染层（仅排查问题时用；RTL 书始终走旧层）'),
            ),
          ),

          // 翻页区
          const _SectionTitle('翻页'),
          ReaderPageTurnSelector(
            settings: settings,
            onAnimationChanged: (value) {
              notifier.setPageAnimation(value);
              notifier.flush();
            },
            onVolumeKeyChanged: (value) {
              notifier.setVolumeKeyTurnsPage(value);
              notifier.flush();
            },
          ),

          const Divider(height: 32),

          // 链接区
          const _SectionTitle('链接'),
          ReaderLinkHandlingSelector(
            settings: settings,
            onHandlingChanged: (value) {
              notifier.setLinkHandling(value);
              // 点选是一次性动作，没有「松手」可等，直接落盘
              notifier.flush();
            },
            onIntraLinkChanged: (value) {
              notifier.setHandleIntraLink(value);
              notifier.flush();
            },
          ),

          const Divider(height: 32),

          // 备份区
          const _SectionTitle('备份'),
          ListTile(
            leading: const Icon(Icons.upload_file_outlined),
            title: const Text('导出书库'),
            subtitle: const Text('书籍、封面、进度和书签打包到系统下载目录'),
            onTap: _exportLibrary,
          ),
          ListTile(
            leading: const Icon(Icons.download_outlined),
            title: const Text('从备份恢复'),
            subtitle: const Text('选择备份文件夹；只合并不覆盖，坏一本跳过一本'),
            onTap: _importLibrary,
          ),

          const Divider(height: 32),

          // 关于区
          const _SectionTitle('关于'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('版本'),
            subtitle: Text('1.0.0'),
          ),
          ListTile(
            leading: const Icon(Icons.code),
            title: const Text('开源许可'),
            onTap: () => showLicensePage(context: context),
          ),

          const Divider(height: 32),

          // 诊断区：保留的 Rust 通道探针
          const _SectionTitle('诊断'),
          ListTile(
            leading: const Icon(Icons.cable_outlined),
            title: const Text('测试 Rust 通道'),
            subtitle: const Text('调 Rust 的 greet()，确认 FFI 没断'),
            trailing: FilledButton(
              onPressed: () {
                // greet 标了 #[frb(sync)]，所以是同步返回 String，不是 Future —— 不需要 await。
                final msg = rust_simple.greet(name: 'Rust');
                debugPrint('来自 Rust 的问候：$msg');
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(msg)));
              },
              child: const Text('测试'),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('清理未使用的文件'),
            subtitle: const Text('只删数据库里没有记录的文件；软删除的书受保护'),
            onTap: _cleanOrphanFiles,
          ),
          if (kDebugMode)
            ListTile(
              leading: const Icon(Icons.science_outlined),
              title: const Text('渲染层探针 · Stage 2.0'),
              subtitle: const Text('6 项判据（同源/样式/事件/滚动/几何/重载）'),
              onTap: () => context.push('/debug/iframe'),
            ),
        ],
      ),
    );
  }

  // 备份

  /// 导出书库：长任务，用一个不可取消的"忙碌"对话框挡住重复点击。
  Future<void> _exportLibrary() async {
    final messenger = ScaffoldMessenger.of(context);
    final service = ExportBackupService(
      bookRepository: ref.read(bookRepositoryProvider),
      bookmarkRepository: ref.read(bookmarkRepositoryProvider),
    );

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _BusyDialog(message: '正在打包书库…'),
    );

    final result = await service.exportLibraryAsFolder();

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(); // 关掉忙碌框

    switch (result) {
      case ExportSuccess(:final path, :final books, :final bookmarks):
        messenger.showSnackBar(
          SnackBar(
            content: Text('已导出 $books 本书、$bookmarks 条书签\n$path'),
            duration: const Duration(seconds: 4),
          ),
        );
      case ExportFailure(:final message):
        messenger.showSnackBar(SnackBar(content: Text('导出失败：$message')));
    }
  }

  /// 从备份恢复：选目录 → 原生复制到缓存 → `Stream<ProgressLog>` 驱动弹窗。
  Future<void> _importLibrary() async {
    final messenger = ScaffoldMessenger.of(context);

    // 1. 选目录（SAF）。用户取消就安静返回
    final BackupFolder? folder;
    try {
      folder = await BackupBridge.pickBackupFolder();
    } on BackupBridgeException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('打开备份文件夹失败：${e.message}')));
      return;
    }

    if (!mounted || folder == null) return;

    // 2. 订阅服务层进度流
    final service = ImportBackupService(
      bookRepository: ref.read(bookRepositoryProvider),
      bookmarkRepository: ref.read(bookmarkRepositoryProvider),
    );
    final stream = service.importLibraryFromFolder(folder.localPath);

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ImportProgressDialog(
        stream: stream,
        title: '从「${folder!.displayName}」恢复',
      ),
    );

    // 3. 收尾：清缓存 + 刷新书架
    await BackupBridge.clearImportCache();
    if (!mounted) return;
    await ref.read(bookshelfNotifierProvider.notifier).reloadQuietly();
  }

  Future<void> _cleanOrphanFiles() async {
    final messenger = ScaffoldMessenger.of(context);
    final service = StorageCleanupService(
      bookRepository: ref.read(bookRepositoryProvider),
    );
    final count = await service.cleanOrphanFiles();
    if (!mounted) return;

    messenger.showSnackBar(
      SnackBar(content: Text(count == 0 ? '没有需要清理的文件' : '已清理 $count 个未使用的文件')),
    );
  }
}

/// 导出期间的忙碌框：一个转圈 + 一句话，没有按钮。
class _BusyDialog extends StatelessWidget {
  final String message;

  const _BusyDialog({required this.message});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Row(
        children: [
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 16),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

/// 小节标题。
class _SectionTitle extends StatelessWidget {
  final String text;

  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
