import 'package:flutter/material.dart';

/// 全局轻提示服务。
///
/// 它最大的特点是：**不依赖 BuildContext**。
/// 所以你能在 router 的 redirect、异步回调、Future 的 then 里直接调用它。
///
/// 代价是它需要一个「全局 Navigator 钥匙」——见下面的 navigatorKey。
class ToastService {
  ToastService._();

  /// 全局 Navigator key。
  ///
  /// ★ 这个 key **必须**和 GoRouter 用的是同一个（本章步骤 8 会接上）。
  /// 否则 `currentState` 为 null，Toast 全部静默失效——不报错，只是不显示。
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  static OverlayEntry? _currentEntry;

  static void showSuccess(String message) => _show(message, Colors.green);

  static void showError(String message) => _show(message, Colors.red);

  static void showInfo(String message) => _show(message, Colors.blueGrey);

  static void _show(String message, Color accent) {
    // 通过 navigatorKey 拿到 Navigator，再拿它的 Overlay。
    // Overlay 是「最上层画布」，UI 树上任何位置的 Widget 都盖不住它。
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null) {
      // 第一帧之前调用会走到这里：此时 Navigator 还没建好。
      // 真实项目里要处理这种情况，本章先打印出来提醒自己。
      debugPrint('Toast（还没有 Overlay，被丢弃）: $message');
      return;
    }

    _removeCurrent();

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 24,
        right: 24,
        bottom: 48,
        child: Material(
          color: Colors.transparent,
          child: GestureDetector(
            onTap: () {
              if (_currentEntry == entry) _removeCurrent();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                message,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
        ),
      ),
    );

    _currentEntry = entry;
    overlay.insert(entry);

    Future.delayed(const Duration(milliseconds: 2200), () {
      if (_currentEntry == entry) _removeCurrent();
    });
  }

  static void _removeCurrent() {
    _currentEntry?.remove();
    _currentEntry = null;
  }
}