import 'package:catnap/src/core/providers/shared_preferences_provider.dart';
import 'package:catnap/src/features/reader/application/reader_settings_notifier.dart';
import 'package:catnap/src/features/reader/domain/reader_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 设置 Notifier 的读写测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 建一个「带 mock prefs 的 container」，并返回 prefs 方便直接断言。
  Future<({ProviderContainer container, SharedPreferences prefs})> setup(
    Map<String, Object> initial,
  ) async {
    SharedPreferences.setMockInitialValues(initial);
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    return (container: container, prefs: prefs);
  }

  test('没有存过设置时使用默认值', () async {
    final env = await setup({});
    final settings = env.container.read(readerSettingsProvider);

    expect(settings.zoom, 1.0);
    expect(settings.marginTop, 24.0);
    expect(settings.preset, ReaderThemePreset.standard);
  });

  test('build 时同步读回 prefs 里的值', () async {
    final env = await setup({
      'reader_zoom': 1.4,
      'reader_margin_top': 32.0,
      'reader_margin_left': 48.0,
      'reader_theme_index': 3,
    });
    final settings = env.container.read(readerSettingsProvider);

    expect(settings.zoom, 1.4);
    expect(settings.marginTop, 32.0);
    expect(settings.marginLeft, 48.0);
    expect(settings.preset, ReaderThemePreset.night);
  });

  test('prefs 里的脏数据被消毒（字号超界、主题下标越界）', () async {
    final env = await setup({
      'reader_zoom': 9.0,
      'reader_theme_index': 99,
      'reader_margin_top': -10.0,
    });
    final settings = env.container.read(readerSettingsProvider);

    expect(settings.zoom, ReaderSettings.maxZoom);
    expect(settings.marginTop, 0.0);
    expect(settings.preset, ReaderThemePreset.standard);
  });

  test('setZoom 立刻改 state，flush 后落盘', () async {
    final env = await setup({});
    final notifier = env.container.read(readerSettingsProvider.notifier);

    await notifier.setZoom(1.5);
    // state 是同步更新的 —— 阅读器/设置页 UI 才能实时跟随
    expect(env.container.read(readerSettingsProvider).zoom, 1.5);

    await notifier.flush();
    expect(env.prefs.getDouble('reader_zoom'), 1.5);
  });

  test('setZoom 夹到 0.6 ~ 2.0', () async {
    final env = await setup({});
    final notifier = env.container.read(readerSettingsProvider.notifier);

    await notifier.setZoom(5.0);
    expect(env.container.read(readerSettingsProvider).zoom, 2.0);

    await notifier.setZoom(0.1);
    expect(env.container.read(readerSettingsProvider).zoom, 0.6);
  });

  test('setMargins 只改传入的方向', () async {
    final env = await setup({});
    final notifier = env.container.read(readerSettingsProvider.notifier);

    await notifier.setMargins(left: 40, bottom: 60);
    final settings = env.container.read(readerSettingsProvider);

    expect(settings.marginLeft, 40);
    expect(settings.marginBottom, 60);
    expect(settings.marginTop, 24.0, reason: '没传的方向保持原值');
    expect(settings.marginRight, 20.0);

    await notifier.flush();
    expect(env.prefs.getDouble('reader_margin_left'), 40);
    expect(env.prefs.getDouble('reader_margin_bottom'), 60);
  });

  test('setThemeIndex 越界时回落到 standard 并落盘', () async {
    final env = await setup({});
    final notifier = env.container.read(readerSettingsProvider.notifier);

    await notifier.setThemeIndex(99);
    expect(
      env.container.read(readerSettingsProvider).themeIndex,
      ReaderThemePreset.standard.index,
    );

    await notifier.flush();
    expect(env.prefs.getInt('reader_theme_index'), 0);
  });

  test('连续改动只写一次盘（节流），flush 补上最后一次', () async {
    final env = await setup({});
    final notifier = env.container.read(readerSettingsProvider.notifier);

    await notifier.setZoom(1.1);
    await notifier.setZoom(1.2);
    await notifier.setZoom(1.3);

    // 第一下是领先边沿（立刻写），后两下被节流合并
    expect(env.container.read(readerSettingsProvider).zoom, 1.3);

    await notifier.flush();
    expect(
      env.prefs.getDouble('reader_zoom'),
      1.3,
      reason: 'flush 必须补上最后一次，否则「拖完就退出」会丢设置',
    );
  });

  test('同一个值重复设置不会产生新的 state', () async {
    final env = await setup({'reader_zoom': 1.25});
    final before = env.container.read(readerSettingsProvider);

    await env.container.read(readerSettingsProvider.notifier).setZoom(1.25);
    final after = env.container.read(readerSettingsProvider);

    // 同一个对象（Riverpod 靠这个判断「没变」→ 不重建 UI）
    expect(identical(before, after), isTrue);
  });

  group('链接策略（第 12 章）', () {
    test('默认是 ask + 处理书内跳转', () async {
      final env = await setup({});
      final settings = env.container.read(readerSettingsProvider);

      expect(settings.linkHandling, ReaderLinkHandling.ask);
      expect(settings.handleIntraLink, isTrue);
    });

    test('从 prefs 读回链接策略', () async {
      final env = await setup({
        'reader_link_handling': 2,
        'reader_handle_intra_link': false,
      });
      final settings = env.container.read(readerSettingsProvider);

      expect(settings.linkHandling, ReaderLinkHandling.never);
      expect(settings.handleIntraLink, isFalse);
    });

    test('prefs 里的越界下标回落 ask（不能让 build 抛 RangeError）', () async {
      final env = await setup({'reader_link_handling': 99});
      expect(
        env.container.read(readerSettingsProvider).linkHandling,
        ReaderLinkHandling.ask,
      );
    });

    test('setLinkHandling / setHandleIntraLink 会落盘', () async {
      final env = await setup({});
      final notifier = env.container.read(readerSettingsProvider.notifier);

      await notifier.setLinkHandling(ReaderLinkHandling.always);
      await notifier.setHandleIntraLink(false);
      await notifier.flush();

      expect(env.prefs.getInt('reader_link_handling'), 1);
      // bool 写入：_writeDirty 之前只认 double/int，漏了 bool 会「重启变回去」
      expect(env.prefs.getBool('reader_handle_intra_link'), isFalse);
    });
  });

  group('翻页设置（第 13 章）', () {
    test('默认滑动 + 音量键关闭', () async {
      final env = await setup({});
      final settings = env.container.read(readerSettingsProvider);

      expect(settings.pageAnimation, ReaderPageAnimation.slide);
      expect(settings.volumeKeyTurnsPage, isFalse);
    });

    test('从 prefs 读回动画与音量键', () async {
      final env = await setup({
        'reader_page_animation': 0,
        'reader_volume_key_turns_page': true,
      });
      final settings = env.container.read(readerSettingsProvider);

      expect(settings.pageAnimation, ReaderPageAnimation.none);
      expect(settings.volumeKeyTurnsPage, isTrue);
    });

    test('越界动画下标回落 slide（不能让 build 抛 RangeError）', () async {
      final env = await setup({'reader_page_animation': 42});
      expect(
        env.container.read(readerSettingsProvider).pageAnimation,
        ReaderPageAnimation.slide,
      );
    });

    test('setPageAnimation / setVolumeKeyTurnsPage 会落盘并立刻改 state', () async {
      final env = await setup({});
      final notifier = env.container.read(readerSettingsProvider.notifier);

      await notifier.setPageAnimation(ReaderPageAnimation.none);
      // state 立刻变（阅读器靠 ref.listen 实时切换）
      expect(
        env.container.read(readerSettingsProvider).pageAnimation,
        ReaderPageAnimation.none,
      );

      await notifier.setVolumeKeyTurnsPage(true);
      await notifier.flush();

      expect(env.prefs.getInt('reader_page_animation'), 0);
      expect(env.prefs.getBool('reader_volume_key_turns_page'), isTrue);
    });
  });
}
