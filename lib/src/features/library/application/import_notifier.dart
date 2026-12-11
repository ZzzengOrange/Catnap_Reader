import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/database/providers.dart';
import '../../../core/errors/user_facing_error.dart';
import '../data/epub_importer.dart';
import '../data/folder_import_service.dart';
import '../domain/book.dart';
import 'bookshelf_notifier.dart';

part 'import_notifier.g.dart';

/// 导入流程的当前阶段。
enum ImportStage {
  /// 等待用户在系统选择器里选文件
  picking,

  /// 正在算哈希（后台 isolate）
  hashing,

  /// 正在解析 EPUB（后台 isolate）
  parsing,

  /// 正在写入数据库
  saving,

  success,

  failed,
}

/// 一次导入的进度快照。
class ImportProgress {
  final ImportStage stage;
  final String fileName;
  final String? errorMessage;
  final Book? book;

  const ImportProgress({
    required this.stage,
    required this.fileName,
    this.errorMessage,
    this.book,
  });

  /// 给用户看的一句话
  String get label => switch (stage) {
    ImportStage.picking => '等待选择文件…',
    ImportStage.hashing => '正在计算文件指纹…',
    ImportStage.parsing => '正在读取书籍信息…',
    ImportStage.saving => '正在保存…',
    ImportStage.success => '导入成功：${book?.title ?? fileName}',
    ImportStage.failed => errorMessage ?? '导入失败',
  };

  /// 是否还在进行中（用来决定要不要显示进度浮层）
  bool get isBusy =>
      stage != ImportStage.success && stage != ImportStage.failed;
}

/// 导入状态管理。
@riverpod
class ImportNotifier extends _$ImportNotifier {
  @override
  ImportProgress? build() => null;

  /// 完整流程：选文件 → 导入 → 刷新书架。
  Future<void> pickAndImport() async {
    // ── 选文件 ──
    state = const ImportProgress(stage: ImportStage.picking, fileName: '');

    final PlatformFile? picked;
    try {
      // file_picker 13.x 是静态 API：直接返回单个文件，不再有 FilePicker.platform / FilePickerResult 这层包装。
      picked = await FilePicker.pickFile(
        // custom + allowedExtensions 才会过滤出 .epub。
        type: FileType.custom,
        allowedExtensions: ['epub'],
      );
    } catch (e) {
      debugPrint('打不开文件选择器：$e');
      state = ImportProgress(
        stage: ImportStage.failed,
        fileName: '',
        errorMessage: '打不开文件选择器：${userMessageFor(e)}',
      );
      return;
    }

    // 用户取消了 —— 安静地回到初始状态，不弹任何提示
    if (picked == null) {
      state = null;
      return;
    }

    final fileName = picked.name;

    // ── 取本地路径 ──
    final path = picked.path;
    if (path == null) {
      // 理论上 file_picker 在 Android/iOS 上都会给出缓存文件路径。
      state = ImportProgress(
        stage: ImportStage.failed,
        fileName: fileName,
        errorMessage: '拿不到文件路径，请换一个文件再试',
      );
      return;
    }

    await importFile(File(path), displayName: fileName);
  }

  /// 批量导入文件夹：逐个导入，最后只刷新一次书架。
  ///
  /// 去重依赖 [EpubImporter] 的哈希查重；「已在书架」记为重复，其余异常记为失败。
  Future<FolderImportSummary> importFiles(
    List<FolderEpubFile> files, {
    void Function(int done, int total, String name)? onProgress,
  }) async {
    var imported = 0;
    var duplicates = 0;
    var failed = 0;

    for (var i = 0; i < files.length; i++) {
      final item = files[i];
      onProgress?.call(i, files.length, item.name);

      final file = File(item.path);
      state = ImportProgress(stage: ImportStage.parsing, fileName: item.name);
      try {
        final book = await EpubImporter(
          repository: ref.read(bookRepositoryProvider),
        ).import(file, originalFileName: item.name);
        imported++;
        state = ImportProgress(
          stage: ImportStage.success,
          fileName: item.name,
          book: book,
        );
      } on ImportException catch (e) {
        if (e.message.contains('已经在书架')) {
          duplicates++;
        } else {
          failed++;
        }
        state = ImportProgress(
          stage: ImportStage.failed,
          fileName: item.name,
          errorMessage: e.message,
        );
      } catch (e) {
        failed++;
        debugPrint('批量导入失败（${item.name}）：$e');
        state = ImportProgress(
          stage: ImportStage.failed,
          fileName: item.name,
          errorMessage: userMessageFor(e),
        );
      }
    }

    await ref.read(bookshelfNotifierProvider.notifier).reloadQuietly();
    return FolderImportSummary(
      imported: imported,
      duplicates: duplicates,
      failed: failed,
    );
  }

  /// 导入一个已知路径的文件。
  Future<void> importFile(File file, {String? displayName}) async {
    final fileName = displayName ?? file.uri.pathSegments.last;

    // ── 算哈希 ──
    state = ImportProgress(stage: ImportStage.hashing, fileName: fileName);
    // 注意：EpubImporter.import() 内部是一个整体流程，它不会再回传中间阶段。
    state = ImportProgress(stage: ImportStage.parsing, fileName: fileName);

    try {
      final repository = ref.read(bookRepositoryProvider);
      final importer = EpubImporter(repository: repository);

      state = ImportProgress(stage: ImportStage.saving, fileName: fileName);

      final book = await importer.import(file);

      state = ImportProgress(
        stage: ImportStage.success,
        fileName: fileName,
        book: book,
      );

      // 关键：让书架立刻显示新书
      await ref.read(bookshelfNotifierProvider.notifier).reloadQuietly();
    } on ImportException catch (e) {
      // 业务失败：直接显示 message（比如「这本书已经在书架里了」）
      state = ImportProgress(
        stage: ImportStage.failed,
        fileName: fileName,
        errorMessage: e.message,
      );
    } catch (e) {
      // 系统失败：给用户一句能行动的话，技术细节只进日志
      debugPrint('导入失败（$fileName）：$e');
      state = ImportProgress(
        stage: ImportStage.failed,
        fileName: fileName,
        errorMessage: userMessageFor(e),
      );
    }
  }

  /// 关掉进度浮层（用户看完结果后）
  void clear() => state = null;
}
