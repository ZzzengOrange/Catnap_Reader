# Catnap 迁移总手册（进度 · Stage 4/5 · RTL）

> 本文件由以下两份合并而成，合并后原文件已移除：
> - `2026-12-06-进度与Stage4-5拆分手册.md`（进度、Stage 4/5 拆分与执行、工程坑）
> - `2026-12-07-RTL合成迁移与验收.md`（合成 RTL 书、方案 B、验收、删旧层计划）
>
> 合并规则：同一事实只保留一处；「延后项」两份各有一份，合并为第 5 节；
> 「旧层为何保留」在 5B 与删除计划中各出现一次，保留在 5B，删除计划改为引用。
> 术语统一：新链路 = iframe 三帧渲染层；旧层 = 单文档渲染层（`SingleDocumentRenderer`）。

---

## 〇、迁移完成度结论（2026-12-07 复核）

**判断：3iframe 架构已完成并默认启用；迁移收口为「部分完成」，完成度约 85%。**
两个层面必须分开看，否则会得出相反结论。

| 层面 | 结论 | 依据 |
|---|---|---|
| 架构 | ✅ 完成 | 骨架页 4 个 iframe：`prev/curr/next` 三个可见槽 + `temp` 轮转缓冲（`reader_skeleton.dart`） |
| 默认路径 | ✅ 完成 | `framedByDefault=true`、`_kCarousel=true`；`reader_screen._createRenderer` 默认返回 `FrameRenderer`；真机 `mode framed=true` |
| 核心能力 | ✅ 完成 | 首屏 401–430ms、章切换 82–115ms、资源门、有界重排、降级滚动、外链阻断均已验收 |
| RTL | ⛔ 未迁移 | 方案 A：`forceLegacyFor(isRtl:true)` 恒走旧层，RTL 用户没有三帧/资源门/重排/降级 |
| 竖排 | ⛔ 未支持 | `writing-mode: vertical-rl` 无设计、无样书 |
| 脚注 / 外链 | 🟡 实现未验收 | 新层代码路径存在，缺含这两类元素的样书 |
| 旧层 | 🟡 保留 | `reader_script` / `reader_api` / `SingleDocumentRenderer` / `injectReaderStyle` 均保留，删除被 RTL 阻塞 |
| 灰度 | ⛔ 未开始 | 仅单机单书数据 |

**回退手段（两条都可用）**：设置页「使用新版渲染引擎」关闭（运行期，需重进书生效）；
`--dart-define=CATNAP_FRAME_RENDERER=false`（构建期整体回退）。

> 本次复核顺带修正两处与事实冲突的注释：`frame_renderer.dart` 头部（原写「单帧 / Stage 2 未跑通 / 默认 false」）
> 与 `iframe_probe_screen.dart`（原写「运行时仍走旧层」）。`analyze` 0。

### 关键验证清单（按风险排序）

| # | 项 | 为什么关键 | 验证方式 | 通过判据 |
|---|---|---|---|---|
| 1 | RTL × 三帧组合 | 两个已完成特性同开可能互相破坏，从未测过 | `CATNAP_RTL_NEW=true` + `CAROUSEL=true` 打开合成书，做章切换 | 方向正确、轮播不跳错槽、`timeout=0` |
| 2 | 脚注 / 外链 | 最可能「看起来完成、实际不可用」 | 含 `noteref`/外链的样书真机点击 | 脚注弹窗可开可关；外链交给系统浏览器 |
| 3 | 低端机资源门 | 1200ms 封顶只在单机型验证 | 低端机打开含大图章 | 页数不偏小、gate 不频繁 timeout |
| 4 | 降级态与 RTL 的进度/书签 | 页码口径会变（分栏页 → 屏数） | 降级后加书签、杀进程重开、另一台设备恢复 | 落点误差 ≤1 页 |
| 5 | 60 章以上 PSS | 只测到 30 章，长读是否线性增长未知 | `python tool/soak_pss.py 60` | 增量 <80MB 且趋平 |
| 6 | 开关往返 | 三帧默认翻 true 后未重跑 | 关开关 → 旧层 → 再开 → 新层 | 两次都正常出页数 |
| 7 | 冷装首启 | 曾观测 565ms 离群值（稳定态 401–430ms） | 卸载重装后首次开书 5 次 | 对外口径按稳定态，记录首启值 |

---

## 一、当前进度

| 阶段 | 状态 | 关键读数 |
|---|---|---|
| Stage 2A 几何/传输 | ✅ 绿 | 320/360/412dp 三档 `bodyW==clientW==colWidth==safeWidth` |
| Stage 2B 交互 | 🟡 4/5 | 目录、书签、长图、内链真机通过；脚注/外链缺样书 |
| Stage 3 三帧 | ✅ 收尾 | 首屏 416ms、章切换 82–115ms、10 章无白闪、PSS 稳态 +8MB、timeout=0 |
| Stage 4A 资源就绪 | ✅ 通过 | 门 19–48ms（1200ms 封顶）、外链阻断、三帧页数一致 |
| Stage 4B 有界重排/降级 | ✅ 通过 | 单章最多重排 2 次；降级可滚动、布局恢复可退回分页 |
| Stage 5A 默认切换 | ✅ 完成 | `framedByDefault=true`；设置页开关；RTL 走旧层 |
| Stage 5B 清理 | ✅ 完成（旧层保留） | 移除临时 `mavenLocal()`、死代码、调试日志；回归 9/9 |
| RTL 方案 B | 🟡 代码就绪、默认关 | 合成书 8 项验收通过；等真实 RTL 书 |
| 灰度观察 | 🟡 进行中 | 需 2 周或 N 本真实书 |

---

## 二、Stage 4：资源就绪与有界重排

| 组 | 内容 | 结果 |
|---|---|---|
| 4A | 资源门（字体+全部图片，1200ms 封顶）、样式自愈、三帧页数一致、非本书 http(s) 阻断 | 全部 PASS |
| 4B | 300ms 去抖、单章最多 2 次重排、几何自检、重排保位、降级单列滚动 | 全部 PASS |

4B 的四个坑（都踩过并修掉，完整清单见第 6 节）：

1. 滚动容器是 `document.scrollingElement`（html），`body.scrollTop` 恒 0；
2. `GestureDetector.onVerticalDragUpdate` 被手势竞技场吞掉，改 `Listener.onPointerMove`；
3. 手指上滑 `delta.dy < 0`，直接加会钳在 0，需取反；
4. 降级态未撤行内样式就重排，几何自检永远失败——必须先 `setDegraded(false)`。

---

## 三、Stage 5：默认切换与清理

### 3.1 5A 默认切换

- `framedByDefault` 默认 **true**，保留 `CATNAP_FRAME_RENDERER=false` 构建期回退；
- 设置页新增「渲染 / 使用新版渲染引擎」开关（`ReaderRendererMode.useFramed`），关掉后重进书生效；
- RTL 决策：**方案 A**，`forceLegacyFor(isRtl:true)` 保留，旧层不删；
- 验证：默认构建 `framed=true`；关开关 → `framed=false` 旧层可用；再开 → `framed=true`。

### 3.2 5B 清理

| 对象 | 处理 | 原因 |
|---|---|---|
| `android/build.gradle.kts` 的 `mavenLocal()` | ✅ 已删 | 临时通道；`--offline` 构建仍通过 |
| `ReaderFrameOrchestrator.resetTo` / `loadCarousel` | ✅ 已删 | 首屏改 `loadFirst + preloadAdjacent` 后无调用方 |
| `[frame] vscroll flush` 日志 | ✅ 已删 | 调试残留 |
| `CATNAP_CAROUSEL` 默认值 | ✅ 翻 true | 回归已在开启态 9/9 |
| `reader_script.dart` / `reader_api.dart` | ⛔ 保留 | 旧层仍 import；`reader_api` 承载 `ReaderThemePayload` |
| `SingleDocumentRenderer` / `injectReaderStyle` | ⛔ 保留 | RTL 方案 A 需要 |
| `/debug/iframe` 探针 | 🟡 保留 | `kDebugMode` 隔离，唯一六判据真机入口 |

验证：`analyze` 0；`verify_frame_js` 70；`verify_reader_js` 通过；`verify_epub_url` 27；回归 9/9。

> 旧层删除的前置与顺序见第 4 节；在 RTL 决策改变前不执行。

---

## 四、RTL：合成迁移与验收

### 4.1 合成 RTL 书

> 生成器 `tool/make_sample_epub.py`；产物 `.backup/testdata/rtl-synthetic.epub`（764KB）。
> 实验开关 `--dart-define=CATNAP_RTL_NEW=true`（默认关，RTL 仍走旧层）。

| 模块 | 文件 | 作用 |
|---|---|---|
| 封面 | `Text/CoverPage.xhtml` | 章级 RTL 基线 |
| 目录 | `Text/nav.xhtml` | `epub:type="toc"`，三条目录项 |
| 文本章 | `Text/ch1-text.xhtml` | 阿拉伯语 + 希伯来语 + `#anchor-mid` |
| 图片章 | `Text/ch2-images.xhtml` | 两张 MB 级 JPEG + 远程像素 |
| 注脚章 | `Text/ch3-note.xhtml` | `noteref→#fn1`、章末 `aside`、内链、外链 |

接口：`spine page-progression-direction="rtl"`、`<html dir="rtl" lang="ar">`、`nav` + fragment、
`epub:type="noteref"`、`https` 图片与远程字体（用于 4A 阻断）。

时序约束：大图延迟到达（资源门 1200ms 封顶）、远程字体被阻断后回退、`aside` 在视口外仍可命中。

验证：导入后 `[renderer] mode framed=false isRtl=true` —— 方向识别正确（方案 A 走旧层）。
旧层实测 `direction=rtl` 且 `scrollWidth==clientWidth`（RTL 下不分栏），因此方案 B 的坐标以 Chrome 规范为准。

### 4.2 方案 B 设计

目标：RTL 书走新链路，**逻辑页 0 = 章首 = 最右端**；上层不需要改语义。

| 层 | 旧层 | 方案 B |
|---|---|---|
| 分页 | 单列纵向 | 横向多列 + 符号换算 |
| 页码 | 无 | `pageIndex = round(-scrollLeft / step)` |
| 跳页 | `scrollIntoView` | `scrollLeft = -page * step` |
| 手势 | 无分区 | 分区镜像已有（`leftMeansNext`） |
| 进度/书签 | 比例 | 仍存逻辑页，读写经 `goToPage` |

关键实现：JS 单一符号源 `dirSign(doc)`（读 `getComputedStyle(body).direction`），只用于
`pageIndex` / `goToPage` / `setScroll`；降级态走 `scrollTop` 不乘符号；`prev/next` 是语义命名，轮转逻辑不变。

### 4.3 验收结果

| 类别 | 标准 | 实测 |
|---|---|---|
| 方向 | 页 0 在最右，向左翻 | `scrollLeft 0 → -320 → -640` |
| 翻页 | 左区为 RTL 下一页 | 点左区 `-640 → -960` |
| 章节 | 章末左区进下一章 | ch1 → `ch2-images.xhtml` |
| 页码 | 页脚为逻辑页号 | 第 1/2 页、全书 3/4 |
| 首屏 | ≤500ms | **401ms** |
| 资源门 | 图片章 ≤1200ms | `[gate] curr ready 19ms` |
| 外链 | https 被阻断 | 2 条「已阻断外部子资源」 |
| 稳定性 | `timeoutCount == 0` | 0 |

未覆盖：脚注点击、书签落点精度、三帧 + RTL 组合、竖排。
另：合成书把中文说明混进 RTL 段落，出现「分页 。必须」这类 bidi 伪影，属样本问题。

### 4.4 删除旧层计划（未执行）

前置：方案 B 在真实 RTL 书验收通过 + `CATNAP_RTL_NEW` 翻默认真灰度 ≥2 周。

依赖检查：

```bash
grep -rn "reader_script\|reader_api\|SingleDocumentRenderer\|injectReaderStyle" lib/ tool/
grep -rn "forceLegacyFor" lib/
flutter analyze
node tool/verify_reader_js.mjs
```

顺序（每步独立 commit 可回退）：翻默认 → 迁 `ReaderThemePayload` 到 `frame_api.dart` →
删 `SingleDocumentRenderer` / `reader_script` / `reader_api` / `injectReaderStyle` → 删旧契约测试 → 清理依赖。

回退：保留 tag；第 2–3 步单独 revert；回退后验证 RTL 可读、LTR 走新层、`analyze` 0。

---

## 五、明确延后（合并自两份文档，不阻塞当前阶段）

| 延后项 | 触发条件 | 现状 |
|---|---|---|
| RTL 走新链路（方案 B 默认开） | 拿到真实 RTL 书 | 代码就绪，`CATNAP_RTL_NEW` 默认关；合成书 8 项通过 |
| 真实 RTL 书的脚注/书签/三帧组合 | 有真书后 | 合成书仅覆盖方向、翻页、章节、资源门、外链 |
| 竖排 `writing-mode: vertical-rl` | 拿到真实竖排书 | 未设计，属另一条能力线 |
| 旧层删除 | 上两项 + 灰度 | 依赖未满足；顺序见 4.4 |
| 灰度观察 | 2 周或 N 本真实书 | 当前单机单书 |

---

## 六、工程坑补遗

1. **JS 嵌 JSON 变 `[object Object]`**：`jsonEncode` 后当对象字面量拼接；判据 `init` 返回 `cssLen=0`。
2. **`<template>.textContent` 恒空**：要读 `content.textContent`。
3. **点击落点偏 96dp**：Flutter 屏幕坐标与页面视口差一个系统栏；用 WebView `RenderBox` 原点换算。
4. **三帧 promise 永不 resolve**：三槽共用一个 `gen`；改为按槽独立计数。
5. **单帧超时拖垮整组**：`Promise.all` 中任一超时全失败；改逐帧预热。
6. **`headlessWebView` 不共享**：6.1.5 + Android 17 仍是两个 WebView（devtools 两个 target）；判据 `tool/cdp_targets.mjs`。
7. **降级滚不动**：滚动容器是 `scrollingElement`，不是 `body`。
8. **纵向手势收不到**：`GestureDetector` 竞技场；改 `Listener`。
9. **上滑回顶**：`delta.dy` 为负需取反。
10. **降级后无法恢复**：先撤降级样式再重排。
11. **回归假失败**：几何恒等式不含 `innerW`（差一个页边距）；连续改尺寸会耗尽 4B 重排预算，每档需重启。
12. **Git Bash 改写路径**：`adb push /sdcard/...` 会被转成本地路径，必须 `MSYS_NO_PATHCONV=1`。
13. **`file://` 打不开书**：scoped storage 拒绝；用 Downloads Provider 的 `content://` + `FLAG_GRANT_READ`。

---

## 七、隐患说明

> 功能层面的未实现项（RTL、竖排、脚注/外链、旧层、灰度）已在第〇节列出，这里只写技术与文档隐患。

### 7.1 兼容性与运行风险

1. **RTL + 三帧组合未测**：`CATNAP_RTL_NEW=true` 与 `CATNAP_CAROUSEL=true` 同时开启时，轮播槽位的视觉方向尚未验证。
2. **降级态页码口径变化**：页数从分栏页数变为屏数，进度比例会跳变；跨设备进度可能偏差。
3. **资源门 1200ms 在低端机可能频繁 timeout**：当前仅在单一机型（Android 17）验证，低端机未测。
4. **`ReaderThemePayload` 迁移风险**：删除旧层时若漏迁，编译期能发现，但运行时主题字段可能缺失（需补 UI 回归）。
5. **合成书的 bidi 伪影**：中文混入 RTL 段落会掩盖真实排版问题，真书到手前不能据此判定排版正确。
6. **设置开关不即时生效**：切换渲染层需重进书，用户可能误判"没生效"。

### 7.2 需要后续关注

1. **文档唯一性**：本文件为合并后唯一活文档；若原两份被外部恢复，会出现双份，需以本文件为准。
2. **README 链接**：已指向本文件，新增文档时同步更新，避免再次出现失效链接。
3. **验收数据时效**：首屏/PSS 为单机单书读数，换机型或书源后需重跑 `tool/regress_234.py` 与 `tool/soak_pss.py`。
4. **开关矩阵**：4 个 define 的组合（尤其 `RTL_NEW × CAROUSEL`）建议补一组矩阵测试。
