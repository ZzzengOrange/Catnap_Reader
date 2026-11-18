
---

# 附录

> 本附录是查阅用的工具页，不必顺序阅读。第 1–15 章都已完成，这里汇总术语、命令、文件地图、常见问题与面试题。

## A. 术语表

| 术语 | 含义 | 出现在 |
|---|---|---|
| **EPUB** | 电子书格式，本质是 **ZIP 压缩包**，内含 XML 清单 + XHTML 内容 + 图片字体 | 第 5、6 章 |
| **OPF** | `content.opf`，EPUB 的"总目录"：声明 metadata / manifest / spine | 第 6 章 |
| **spine** | 阅读顺序（线性章节序列），决定"上一章/下一章" | 第 6、9 章 |
| **manifest** | 资源清单：id → 文件路径 → MIME 类型 | 第 6 章 |
| **TOC** | 目录。EPUB 2 用 `toc.ncx`（NCX），EPUB 3 用 `nav.xhtml`（NAV） | 第 10 章 |
| **anchor** | 章内锚点（`chapter2.xhtml#sec3` 里的 `sec3`），用于跳到章内具体位置 | 第 10 章 |
| **SAF** | Android Storage Access Framework，现代文件访问方式，无需存储权限 | 第 5 章 |
| **Isolate** | Dart 的独立执行单元，用于把耗时计算挪出主线程 | 第 5 章 |
| **防抖 Debounce** | 短时间内多次触发只执行最后一次，用于降低写库频率 | 第 11 章 |
| **Provider** | Riverpod 的状态单元，可被 `watch`/`read`/`listen` | 第 4 章 |
| **Notifier** | Riverpod 中持有并修改状态的类，`build()` 返回初始状态 | 第 4 章 |
| **代码生成** | `build_runner` 等工具自动生成 `*.g.dart`，减少样板代码 | 第 3、4 章 |
| **FFI** | Foreign Function Interface，Dart 直接调用 Rust 编译出的动态库 | 第 7 章 |
| **cargokit** | 把 Rust crate 编译进 Flutter App 的构建胶水层 | 第 7 章 |
| **虚拟协议** | 自定义 URL scheme（如 `epub://localhost/...`），由 Dart 拦截并返回内容 | 第 7 章 |
| **JS Bridge** | Dart 与 WebView 内 JS 的双向通信机制 | 第 8 章 |
| **token** | 一次跨语言调用的唯一编号，用于把"异步回包"配对回发起方 | 第 8 章 |
| **CSS 多列分页** | 用 `column-width` + `column-gap` 把长文横向切成"页" | 第 9 章 |
| **OverlayEntry** | Flutter 浮层，用于脚注弹窗等"浮在内容之上"的 UI | 第 12 章 |
| **keystore** | Android 签名密钥库，发布 APK 必须，**绝不能提交到仓库** | 第 14 章 |
| **ProGuard / R8** | Android 代码压缩与混淆工具，误删反射调用的类会导致崩溃 | 第 14 章 |
| **intent-filter** | Android 声明"本 App 能打开什么"，决定能否出现在"用其他应用打开"列表 | 第 14 章 |

## B. 命令速查

### 日常开发
```bash
flutter pub get                                  # 装依赖
flutter run                                      # 跑起来（保持运行，按 r 热重载 / R 热重启）
flutter analyze                                  # 静态检查（每完成一小步就跑一次）
flutter test                                     # 跑测试
flutter devices                                  # 看有哪些设备
flutter emulators --launch <id>                  # 启动模拟器
```

### 代码生成（改了什么就必须重跑对应的）
```bash
# 改了数据模型（Isar @collection）或 Riverpod @riverpod 注解
dart run build_runner build --delete-conflicting-outputs

# 开发时自动重建
dart run build_runner watch --delete-conflicting-outputs

# 改了 Rust 函数签名/类型（第 7 章）
flutter_rust_bridge_codegen generate

# 改了国际化 .arb 文件
flutter gen-l10n
```

### 构建与发布（第 14 章）
```bash
flutter build apk --release                      # 通用 APK
flutter build apk --release --split-per-abi      # 分 ABI，体积更小
flutter build appbundle --release                # AAB（上架 Google Play 用）
flutter build ios --release --no-codesign        # iOS（未签名）
```

### 排查用
```bash
flutter clean && flutter pub get                 # 玄学问题先来一遍
flutter doctor -v                                # 环境详细诊断
flutter run --verbose                            # 看详细日志
```

## C. 文件地图（你最终会建出的项目）

```
<你的项目名>/
├── pubspec.yaml                    ← 依赖清单，每加一个包就改这里
├── analysis_options.yaml           ← lint 规则
├── android/                        ← 第 14 章才动（签名、文件关联、音量键）
├── ios/                            ← 第 13 章（翻页动画插件）
└── lib/
    ├── main.dart                   ← 启动：初始化 → runApp（第 1、2 章）
    └── src/
        ├── app.dart                ← 根 Widget：主题 + 路由（第 1、2 章）
        ├── core/                   ← 与业务无关的基础设施
        │   ├── database/           ← Isar 打开与 Schema 注册（第 3 章）
        │   ├── providers/          ← 共享 Provider（第 3、11 章）
        │   ├── router/             ← GoRouter 路由表（第 2 章）
        │   ├── storage/            ← AppStorage 路径常量（第 4、5 章）
        │   ├── theme/              ← 主题与预设（第 1、11 章）
        │   └── widgets/            ← 通用组件（封面、开关等）
        ├── features/
        │   ├── library/            ← 书架 feature
        │   │   ├── domain/         ← Book 数据模型（第 3 章）
        │   │   ├── data/           ← 导入、解析、仓储（第 5、6 章）
        │   │   ├── application/    ← Riverpod Notifier（第 4、5 章）
        │   │   └── presentation/   ← 书架页、书籍卡片（第 4、5 章）
        │   └── reader/             ← 阅读器 feature
        │       ├── domain/         ← 阅读设置模型（第 11 章）
        │       ├── data/           ← EPUB 流式读取、虚拟协议（第 6、7 章）
        │       ├── application/    ← 设置持久化（第 11 章）
        │       └── presentation/   ← 阅读器页、翻页、目录抽屉（第 6–13 章）
        └── web/                    ← Dart ↔ JS 桥接封装（第 8 章）
```

## D. 常见问题（FAQ）

**Q：`flutter analyze` 报一堆 warning，可以先不管吗？**
不要。第 1 章就强调过：文件少时每个警告都好定位；等有 50 个文件时你会彻底不看它，真正的问题就被埋进去了。**每完成一小步就跑一次。**

**Q：改了代码按 `r` 没反应？**
你改的是"只在初始化时执行一次"的代码（如 `initState`）→ 按 `R` 热重启。改了 `pubspec.yaml` 或原生代码 → 必须完全停止再 `flutter run`。

**Q：改了 `.ts` / CSS 但界面没变？**
第 7 章的渲染代码需要**重新编译注入**。参考项目用 `dart run tool/build_web_assets.dart`（esbuild）把 TypeScript/CSS 打包成 Dart 常量。忘了这一步，App 跑的还是旧代码，而且**不报错**。

**Q：改了 Rust 但 App 启动即崩？**
忘了重跑 `flutter_rust_bridge_codegen generate`。Dart 侧与 Rust 侧有一对**内容哈希**必须一致，不一致时 `RustLib.init()` 直接抛异常。这个错误 `flutter test` 和 CI 都发现不了（第 7 章详讲）。

**Q：导入 epub 后书架不刷新？**
检查你是否在导入完成后调用了 Notifier 的刷新方法。第 4、5 章会看到 Riverpod 的状态更新需要显式触发（`ref.invalidate` 或修改 state）。

**Q：正文显示成一堆乱码？**
编码问题。EPUB 里的 XHTML 可能是 GBK 或没有声明编码，需要用 UTF-8 解码（第 6 章 E4 有排查方法）。

**Q：翻页时页数永远显示 1？**
分页依赖 CSS 多列布局生效，以及容器有明确宽高。检查 `column-width` / `column-gap` / `column-fill` 是否注入成功、`.css` 里容器的 `height` 是否被正确设置（第 9 章）。

**Q：`FS_STALE_VERSION` 这类"文件已变更"错误？**
本课程写作过程中，多个 agent 并发编辑同一文件时反复遇到。如果你用 git 或多工具同时改一个文件，读到的是旧版本 → 重新读一次再改即可。

**Q：Release APK 装上就崩，debug 正常？**
八成是 ProGuard/R8 把反射调用的类删了。检查 `proguard-rules.pro` 是否保留了你新增的原生类（第 14 章）。

**Q：keystore 不小心提交了怎么办？**
**立刻作废并重新生成**——泄露的签名密钥等于别人能以你的身份发布 App。`android/.gitignore` 必须忽略 `key.properties` 与 `*.keystore`。

## E. 面试题（按课程章节组织）

### 第 2–4 章：架构与状态
1. 为什么要手工创建 `ProviderContainer` 而不是直接用 `ProviderScope`？多拿到了什么能力？
2. `ref.watch` / `ref.read` / `ref.listen` 的判断标准是什么？各举一个本项目的真实用例。
3. 一个 Provider 故意在 `build()` 里抛 `UnimplementedError`，这样做的好处是什么？
4. 为什么把数据模型拆成「轻表 + 重表」？不拆会有什么性能问题？
5. `@Index(unique: true)` 和 `@Index()` 的代价差异是什么？索引加多了会怎样？

### 第 5–7 章：数据与性能
6. 为什么用 **SHA-256 哈希**而不是文件路径作为书本身份？换手机后为什么还能识别同一本书？
7. `compute()` 跨 isolate 只能传什么类型？为什么 `File`、`Isar` 对象不能传？
8. 为什么要把 ZIP 的**中央目录**缓存起来，而不是每次读文件都重新扫描？
9. 「读锁只持有 < 1µs，I/O 全在锁外执行」解决了什么问题？为什么不能用普通 Mutex？
10. 引用计数（`Arc`）和读写锁（`RwLock`）在这个场景里各自负责什么？
11. 改 Rust 代码后漏跑 FFI 生成器，为什么 CI 全绿但 App 启动崩溃？如何防御？

### 第 8–11 章：渲染与阅读体验
12. 为什么用 WebView 渲染 EPUB，而不是 Flutter 原生文本控件？代价是什么？
13. Dart → JS 的调用是"发出去不管"的，怎么知道对方执行完了？token 机制如何解决竞态？
14. 「分页」到底是怎么实现的？为什么 `+128` 这个常量出现在所有页码公式里？（提示：从列数与列间距推导）
15. 为什么 JS 侧**不保存**"当前第几页"，而用 `scrollLeft` 反算？这样做的收益是什么？
16. 章节切换为什么不用重新加载页面？三 iframe 轮播的代价是什么？
17. 阅读进度为什么不能只存"第几章"？章内位置如何表示？
18. 保存进度为什么需要**防抖**？如果 `dispose()` 时只 `cancel()` 定时器而不 flush，会丢什么？
19. 设置改字号后，为什么不需要重新加载整个页面就能生效？重新分页时如何回到原来位置？

### 第 12–15 章：工程化
20. 脚注弹窗为什么用 `OverlayEntry` 而不是 `showDialog`？
21. Android 翻页动画为什么要"先截图再翻页"？为什么这个方案在 iOS 上不适用？
22. 音量键翻页为什么必须在 Activity 的 `onKeyDown` 里拦截，而不能放在 plugin 里？
23. `FlutterFragmentActivity` 与 `FlutterActivity` 有什么实际差别？换错会导致什么现象？
24. 从 git tag 推导 `versionCode` 时，为什么要给预发布版本留一个数字段（如 `PRE_NUM=999`）？
25. 导出备份时为什么**故意不导出**文件路径字段？
26. 「标注/划线」比「书签」难在哪里？（提示：选区被禁用、需要 Range → anchor 序列化）

## F. 学习计划

### 15 天计划（每天 2 小时）

| 天 | 章节 | 当天做完你手里有什么 |
|---|---|---|
| 1 | 第 1 章 | 空 App 跑在手机上 + 目录骨架 |
| 2 | 第 2 章 | 4 个页面能互相跳转 |
| 3–4 | 第 3 章 | 数据能存住，重开 App 还在 |
| 5–6 | 第 4 章 | 书架页能增删书籍、实时刷新 |
| 7 | 第 5 章 | 能选 epub、算哈希、去重、存盘 |
| 8–9 | 第 6 章 ⭐ | **书本正文显示在屏幕上** |
| 10–11 | 第 7 章 ⭐ | 用 Rust 按需解压，资源走虚拟协议 |
| 12 | 第 8 章 | Dart 与网页双向对话打通 |
| 13–14 | 第 9 章 ⭐ | **能翻页，能看到"第 3/12 页"** |
| 15 | 第 10 章 | 目录能跳转、当前章高亮 |

> 15 天只覆盖到第 10 章。第 11–15 章建议再留 6–7 天：
> 第 11 章（进度+设置）2 天、第 12 章（脚注）1.5 天、第 13 章（动画）2 天、第 14 章（打包）1 天、第 15 章（书签+备份）1.5 天。

### 如果时间紧张（最小可行路径）
按 **1 → 3 → 4 → 5 → 6 → 9** 走，就能得到一个"能导入、能看书、能翻页"的最小可用阅读器（约 12 小时）。第 7 章（Rust）可以暂时跳过——第 6 章你已经能显示正文，只是性能与内存占用差一些。

### 学完之后建议做的三件事
1. **加书签**（第 15 章已给完整设计）——这是最划算的第一个自研功能。
2. **加搜索**——遍历 spine 的 XHTML 文本建索引，难度中等。
3. **加云同步（WebDAV）**——最难，涉及账号、冲突合并、增量同步；参考项目的数据模型已为它预留了 `updatedAt` / `isDeleted` 等字段。

## G. 关于本课程的两点说明

**1. 代码未经实机编译验证。** 本课程的示例代码基于参考项目 `lumina-main/` 的真实实现编写，文件路径与行号均逐条核对过，但**没有在真机上逐章编译运行**。请以你自己每一步的 `✅ 检查点` 为准；如遇与课程描述不符，以编译器和运行结果为准。

**2. 参考项目本身的缺陷已作为教学案例。** 课程中多处指出参考项目的真实问题（例如 `_deleteFile` 的路径契约不一致、`EpubTheme.toThemeMap` 的双构造点、`getAllNotDeletedFileHashes` 注释与实现不符、CI 不校验三条代码生成链）。这些**不是让你照抄**，而是让你在自己的实现里避开。

---

*课程完。祝你把阅读器做成自己想要的样子。*
