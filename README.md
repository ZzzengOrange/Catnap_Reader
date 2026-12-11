# Catnap

本地优先的 EPUB 阅读器，Android 优先。Flutter 负责 UI 与手势，Rust 负责 EPUB 解析与按需解压，
正文排版交给系统 WebView（CSS 多列分页）。

阅读器渲染层已从「单文档整章加载」迁移到「父页骨架 + iframe 三帧轮播」：
**默认走新链路**（`framedByDefault = true`），旧链路仅保留给 RTL 书与设置页回退开关。
迁移状态、验收数据与延后项见 [`catnap-总手册.md`](catnap-总手册.md)。

## 功能

- **书库**：导入 EPUB（系统 SAF 选择器，无需存储权限）、封面、进度、删除与恢复。
- **阅读**：CSS 多列横向分页、翻页动画、点击/滑动/音量键翻页、目录跳转、书签、脚注弹窗、内链/外链。
- **排版**：字号、边距、行高、段距、首行缩进、对齐、字体、主题（含夜间）。
- **渲染层**：三帧轮播（前后章预热）、资源就绪门（字体+图片，1200ms 封顶）、有界重排（单章最多 2 次）、
  降级单列滚动、外部 http(s) 子资源阻断。
- **备份**：整库导出/导入（含数据库与书籍文件）。
- **诊断**：`kDebugMode` 下的渲染层探针 `/debug/iframe`（六判据）。

## 快速开始

### 环境要求

| 项 | 版本 |
|---|---|
| Flutter / Dart | 3.44.2 / 3.12.2 |
| Java | 17 |
| Android SDK / NDK | 36 / 28.2.13676358 |
| Rust | edition 2024 |
| flutter_rust_bridge | **2.11.1**（`pubspec.yaml`、`rust/Cargo.toml`、codegen 三方必须一致） |

### 构建与运行

```powershell
flutter pub get
flutter analyze
flutter test

# 真机/模拟器运行（默认即新渲染链路）
flutter run -d <device-id>

# 只编 arm64 debug APK
flutter build apk --debug --target-platform android-arm64
```

Rust 侧由 `rust_builder`（cargokit）在 Gradle 构建时自动 `cargo build`，
不需要手写交叉编译命令；NDK 版本不符会在配置阶段直接报错。

### 编译开关

| 开关 | 默认 | 作用 |
|---|---|---|
| `CATNAP_FRAME_RENDERER` | `true` | 是否默认使用 iframe 渲染层；`false` 回退单文档链路 |
| `CATNAP_CAROUSEL` | `true` | 三帧轮播；`false` 退回单帧装载（首屏只装当前章） |
| `CATNAP_WARMUP` | `false` | 书架首帧后预热 WebView 引擎（冷启动约省 50ms，代价是常驻一个空 WebView） |
| `CATNAP_RTL_NEW` | `false` | RTL 书走新链路（实验，方案 B）；默认关闭，RTL 走旧层 |

> 设置页「渲染 / 使用新版渲染引擎」是运行期回退开关，关掉后重进书即走旧链路。

## 验收基线（真机实测）

| 指标 | 读数 |
|---|---|
| 首屏（渲染层创建 → 首屏就绪） | 416–430ms（5 次中位） |
| 章节切换（三帧轮播） | 82–115ms，无整章重载 |
| 分页几何 | 320/360/412dp 三档 `bodyW==clientW==colWidth==safeWidth` |
| 资源门 | 含图章 19–48ms 就绪；1200ms 封顶兜底 |
| 30 章 PSS | 稳态 +8MB（首轮含缓存 +63MB） |
| 桥超时 | `timeoutCount = 0` |
| 单元/Widget 测试 | 183 个 |

## 目录结构

```
lib/
  main.dart                 启动：Rust 初始化、Isar、路由
  src/
    app.dart
    core/                   配置（渲染层开关）、数据库、路由、存储、主题、错误
      webview/              WebView 引擎预热（可开关）
    features/
      library/              书架、导入、备份导出/导入
      detail/               书籍详情
      reader/
        data/               BookSession、EpubStreamService、虚拟 URL codec
        presentation/
          reader_screen.dart        阅读页与手势编排
          renderer/                 frame_renderer（新）/ single_document_renderer（旧，RTL 回退）
          webview/                  reader_frame_orchestrator（三帧编排）
          page_turn/                翻页动画会话
          mixins/                   翻页、书签、脚注、链接、进度
          debug/                    iframe 探针（kDebugMode）
      settings/             阅读设置与渲染开关
    web/                    frame_api / frame_script（父页 JS 控制器）、reader_api / reader_script（旧桥）
rust/src/api/epub.rs       EPUB 中央目录解析 + 按需解压
rust_builder/              cargokit 胶水（Gradle 期间触发 cargo build）
tool/                      纯 Dart / Node / Python 验证与真机脚本
test/                      183 个测试
```

## 依赖

### Flutter 主要依赖

| 包 | 用途 |
|---|---|
| `flutter_riverpod` / `riverpod_annotation` | 状态管理与依赖注入 |
| `go_router` | 路由 |
| `isar` / `isar_flutter_libs` | 书架、进度、书签的本地数据库 |
| `shared_preferences` | 阅读设置持久化 |
| `file_picker` | EPUB 导入（SAF） |
| `archive` / `xml` | EPUB（ZIP + XML）解析 |
| `crypto` / `path` | SHA-256 书哈希、路径拼接 |
| `fpdart` | `Either` 表达「失败或数据」，避免静默忽略错误 |
| `flutter_inappwebview` 6.1.5 | 正文渲染与分页（`shouldInterceptRequest` 提供 `epub://` 虚拟资源） |
| `flutter_widget_from_html_core` | 脚注 HTML → Flutter widget（不额外开 WebView） |
| `url_launcher` | 外链交给系统浏览器 |
| `flutter_rust_bridge` 2.11.1 + `catnap_rust`（本地路径） | Rust FFI |

### Rust

- crate：`catnap_rust` 0.1.0，edition 2024
- 关键模块：`src/api/epub.rs`（目录解析、按需解压）
- 版本约束：`flutter_rust_bridge = "=2.11.1"`，与 Dart 侧严格一致，否则 `RustLib.init()` 启动即失败

## 验证与调试

```bash
# 纯 Dart / Node 校验（不需要设备）
dart run tool/verify_epub_url.dart        # 虚拟 URL 契约
dart run tool/verify_renderer_logic.dart  # 分页几何
dart run tool/verify_reader_style.dart    # CSS 常量
node tool/verify_frame_js.mjs             # 新渲染层 JS 契约（68 项）
node tool/verify_reader_js.mjs            # 旧链路 JS 契约
node tool/verify_probe_js.mjs             # 探针脚本

# 真机
node tool/cdp_targets.mjs                 # 数 WebView 实例 / 看 target
node tool/cdp_eval.mjs "window.frameApi.debugGeometry()"
python tool/regress_234.py                # Stage 2/3/4 全量回归（9 项）
python tool/soak_pss.py 30                # 30 章 PSS 长跑
python tool/make_sample_epub.py --mode rtl              # 生成合成 RTL 样书
python tool/make_sample_epub.py --mode ltr              # 生成 LTR 脚注/外链样书
node tool/cdp_throttle.mjs --rate 20 --probe            # WebView 渲染进程降速（--hold 常驻）
python tool/lowend_matrix.py --tiers A,B,C              # 单设备三档矩阵（A/B/C）
node tool/cdp_crash.mjs                                 # 触发渲染进程崩溃（验证恢复）
python tool/p2_image_peak.py                            # 图片章 PSS 峰值采样
python tool/p2_recovery.py                              # 崩溃恢复耗时与位置判定
python tool/p2_acceptance.py                            # P2 总验收（任一 FAIL → exit 1）
```

CI：`.github/workflows/ci.yml` 在 PR/主干跑 analyze + 6 个 Dart 契约 + 3 个 JS 契约 + 183 个测试；
真机回归走 `device-regress.yml`（自托管 runner，手动触发）。

设备侧需要先转发 DevTools：`adb forward tcp:9223 localabstract:webview_devtools_remote_<pid>`。
`adb` 的绝对设备路径在 Git Bash 下要加 `MSYS_NO_PATHCONV=1`，否则 `/sdcard/...` 会被当成本地路径改写。

## 已知限制与延后项

- **RTL 书走旧链路**（方案 A）。方案 B 代码已就绪并用 `CATNAP_RTL_NEW` 隔离，合成样书 8 项验收通过；
  等真实 RTL 书再翻默认。
- **竖排（`writing-mode: vertical-rl`）未支持**，属另一条能力线。
- 脚注、外链缺样书，尚未真机验收；其余交互（目录、书签、长图、内链）已通过。
- 旧链路代码保留（`reader_script` / `reader_api` / `SingleDocumentRenderer`），删除依赖 RTL 决策与灰度结果。
- 灰度观察未完成（需 2 周或 N 本真实书）。

## 文档

- [`catnap-总手册.md`](catnap-总手册.md)：进度、Stage 4/5、RTL 合成迁移与方案 B、删旧层计划、工程坑与隐患
- [`2026-12-07-catnap-改进计划.md`](2026-12-07-catnap-改进计划.md)：对照 lumina 的分阶段改进计划（P0–P5，含真机验收标准）

---

## 本次更新摘要（2026-12-07）

- 修正状态描述：不再写「默认走旧链路 / Stage 2 未通过」，改为「默认新链路 + 三帧默认开 + 旧层仅 RTL 与回退」。
- 修正文档链接：移除已不在仓库的 `项目交接文档.md` 与旧迁移手册，替换为现行手册与 RTL 文档。
- 新增编译开关表（4 个 define 的真实默认值）与设置页回退说明。
- 新增验收基线表（首屏 416–430ms、章切换 82–115ms、PSS 稳态 +8MB、183 测试）。
- 目录结构补齐新文件：`renderer/frame_renderer`、`webview/reader_frame_orchestrator`、`core/webview` 预热、`page_turn`、`mixins`、`debug`。
- 依赖表按实际 `pubspec.yaml` / `Cargo.toml` 重写，标出 FRB 三方版本约束。
- 新增「验证与调试」小节（6 个校验脚本 + 4 个真机脚本）与 Git Bash 路径注意事项。
- 新增「已知限制与延后项」，明确 RTL、竖排、脚注/外链、旧层删除的当前状态。
