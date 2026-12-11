import 'package:flutter/material.dart';

/// 全局轻提示服务。
class ToastService {
  ToastService._();

  /// 全局 Navigator key。
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  static OverlayEntry? _currentEntry;

  static void showSuccess(String message) => _show(message, Colors.green);

  static void showError(String message) => _show(message, Colors.red);

  static void showInfo(String message) => _show(message, Colors.blueGrey);

  static void _show(String message, Color accent) {
    // 通过 navigatorKey 拿到 Navigator，再拿它的 Overlay。
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null) {
      // 第一帧之前调用会走到这里：此时 Navigator 还没建好。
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
