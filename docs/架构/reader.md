# 阅读器 · 拖条定位与原尺寸 provider 安装

> 核实日期：2026-11-11（06 实施期）。**只覆盖本轮已读代码核实的两个入口**：底部拖条的直接定位路径，以及原尺寸页的 provider 安装路径。阅读器的翻页/章节/预载/缓存其余部分不在本页范围。
> **本页不声明任何测试已通过、也不声明性能收益**：对应文件仅经 `dart analyze` 定向静态检查（reader 侧 0 error），真实 `flutter test` 与设备 profile **均未执行**。
> 2026-11-29 补记：本页原有「拖条定位」「原尺寸 provider 安装」两个入口，另含 2026-11-29 补的「屏幕方向」小节（§十，只记录方向请求与 settings[76] 的当前事实，边界与来源见 [34 号诊断](../计划/round-01/34-诊断-屏幕方向与系统方向锁定.md)）。

## 何时读我

要改底部拖条 `onChanged` 的定位行为、改 `ComicReadingPageLogic.scrubToPage`、或改 `ReaderOriginalPageImage` 的 provider 安装/首帧路径时读本页。改普通翻页、章节跳转、原图解码与来源权威链时**不要**把本页当作依据——那些契约未在本轮核实。

## 一、拖条是专路，不是通用跳页

| 项 | 事实 | 锚点 |
|---|---|---|
| 入口 | 底部 `CustomSlider.onChanged` 每个 move 都调专用入口 | `pages/reader/tool_bar.dart:294-300` |
| 专路 | `scrubToPage(int page)`，与 `jumpToPage` 并列，**不互相调用** | `pages/reader/reading_logic.dart:667` |
| 通用跳页 | `PageControllerExtension.jumpByDeviceType`：`mouseScroll` 用 `jumpToPage` 同步跳，否则 `animatedJumpToPage`；后者在间隔 > 1 时**先同步预跳一页**、再 `animateToPage` 300ms | `reading_logic.dart:4-19`、`:709-726` |
| 章节入口的微任务 | `ComicReadingPageLogic.jumpByDeviceType`（与扩展同名但是不同方法）经 `Future.microtask` 延后到下一微任务再走上面的扩展 | `reading_logic.dart:728-736` |

**铁律**：拖条专用入口不改动通用 `jumpToPage` / `jumpByDeviceType` 的语义；初始定位、普通翻页、章节跳转的预跳/动画/微任务时序保持原样（`scrubToPage` 文档注释亦如此声明，`reading_logic.dart:661-666`）。

## 二、页码映射与连续模式

- 页码是 **1-based**，对外 `clamp(1, length)`；`length <= 0` 直接返回（`reading_logic.dart:668`、`:672`）。
- `PageView` 槽位由 `_pageViewSlot` 统一映射（`reading_logic.dart:630-633`）：`!readingMethod.isTwoPage` 时 `slot = page`；双页时 `singlePageForFirstScreen ? page ~/ 2 + 1 : (page + 1) ~/ 2`。**反向（`isReversed`）不参与该映射**，它只作用于滑条的视觉方向（`tool_bar.dart:291`）。continuous 是**另一条分支**，不走 `_pageViewSlot`，直接 `index = page - 1`。
- 连续模式改用 `itemScrollController.jumpTo(index: page - 1)`（`reading_logic.dart:690-694`），与 `PageView` 分支互斥。

## 三、去重条件是"身份一致且实际到位"

`scrubToPage` 只有在**四个身份项一致**（`reading_logic.dart:676-679`）且**当前确实到位**（`:680-683`）时才跳过移动：

1. `_scrubSlot == slot`（同一**精确**槽位）；
2. `_scrubOrder == order`（章节/数据顺序未变）；
3. `identical(_scrubController, controller)`（控制器未被替换）；
4. `identical(_scrubData, data)`（阅读数据对象未替换）；
5. **且**当前确实"已在位"：`_pageViewIsAtScrubSlot` 要求 `hasClients`、`hasPixels`、`hasContentDimensions`、**未在滚动**、且 `page` 与槽位差值 ≤ 1e-6（`reading_logic.dart:635-644`）；连续模式用 `_continuousIsAtScrubPage` 要求 `itemScrollController.isAttached`、`scrollController.hasClients`、**未在滚动**、目标条目 `itemLeadingEdge` 的绝对值 ≤ 1e-6，**且该条目与视口相交**（`itemTrailingEdge > 0`，`reading_logic.dart:646-659`）。

**注意**：判断"在位"用**精确比较**而非 `round()`，因为 `round()` 会把半页拖动误判为到位，并让旧的 drag/ballistic 继续滚走（源码注释 `reading_logic.dart:642`）。同槽位的**另一页码**仍必须更新 `index`，去重不能连 `index` 一起省（`reading_logic.dart:706`）。

## 四、每个合法事件先失效章节手势

`scrubToPage` 一进入就调用 `invalidateContinuousChapterGesture()`（`reading_logic.dart:671`），**在去重判断之前**。原因：父 `Listener` 会先为 footer 的 down 建立章节手势；即使是同目标 move，也必须先取消，否则章尾上拖会积累 release 进度并误进下一章。

**不要**把这次失效挪到去重之后，也不要因为"目标没变"就跳过它。

## 五、失败与未挂载可重试

移动前先把 `_scrubSlot/_scrubOrder/_scrubController/_scrubData` 置空，只有真正执行了 jump（`moved == true`）才写回（`reading_logic.dart:684-704`）。因此：

- 未 attach（`itemScrollController.isAttached == false`）或 `pageController.hasClients == false` 时不记成功；
- `jumpToPage` 抛错时不记成功；
- 下一次相同目标仍会重新尝试，不会被去重逻辑永久挡住。

## 六、原尺寸 provider 安装

| 项 | 事实 | 锚点 |
|---|---|---|
| 工厂类型 | `FutureOr<ImageProvider> Function(StreamImageAbortSignal)`，**保留 FutureOr** | `pages/reader/reader_original_page_image.dart:10`、`:25` |
| 唯一调用 | 在 `ReaderImageObservation.run` 的 observation zone 内**只调用一次** `loadProvider` | `reader_original_page_image.dart:196-198` |
| 同步对象 | `loaded is ImageProvider` 时**同一 turn 直接安装**并开始监听，不额外 await 一个 microtask | `reader_original_page_image.dart:199-200` |
| 真 Future | 否则 `await loaded` 后再安装 | `reader_original_page_image.dart:202` |
| 安装守卫 | `_installProvider` 先判 `_current(generation)`，迟到结果不写控件树 | `reader_original_page_image.dart:128-129` |

**为什么同步分支重要**：工厂只构造 provider 对象时，真正的 IO 发生在之后的 resolve。若对这样的对象仍 `await`，安装会被推迟一个 microtask，暖的 SDK 条目就无法在挂载后的首帧上屏，页面会多闪一帧占位（源码注释 `reader_original_page_image.dart:191-195`）。**这是"不额外多等一个对象 turn"，不是"消除 IO 或解码"**——真实 IO/解码仍异步，本页不声明任何毫秒级收益。

**守卫仍然齐全**：`generation`（`_current`）、`mounted`、abort（`StreamImageAbortSignal`）、以及后续 `_watch` 阶段的 `decode` 阶段标记都保留（`reader_original_page_image.dart:121`、`:167`、`:225-229`）。原尺寸 provider 的 lease/verify/abort/codec drain 未在本轮改动范围内。

## 七、configuration 为 null 时不在 initState 里 setState

`_installProvider` 若发现 `_configuration == null`（仍在 `initState`，首帧未构建），**只赋值字段并直接返回**，不调用 `setState`；由 `didChangeDependencies` 在配好 `ImageConfiguration` 后启动图像流（`reader_original_page_image.dart:130-137`、`:209-215`）。

**不要**改成在 `initState` 里 `setState`，也不要为"更快"提前 `resolve`——此时还没有可用的 configuration。

## 八、本轮刻意不做

- **不新增预热窗口、不扩大图片缓存预算**，不把自动重试改成周期轮询。
- **不改**原图底层、多帧处理、来源权威与各适配器既有的 `resolvePageSource` / 下载直读分支。
- **不改**通用 `jumpToPage` / `jumpByDeviceType` / 章节入口。

## 九、验证状态（务必按此引用）

- 静态：`dart analyze` 四个冻结文件（`reading_logic.dart`、`tool_bar.dart`、`reader_scrub_workflow_06_test.dart`、`reader_continuous_boundary_test.dart`）在 round2 为 **0 error / 0 warning / 3 info，exit 0**；最终 2 文件为 **0 issue，exit 0**。R/R2 各自获得 **Sol + DS 两路独立静态接受**。
- **未执行**：真实 `flutter test`（本轮 Flutter 动态整体未跑）、设备验证、3×30s profile 与 10 轮资源收敛。
- 因此本页**只是已核契约的记录**，不代表拖条手感或首帧表现已达标；用户可见效果仍需真机验收。

## 十、屏幕方向（2026-11-29 补）

| 项 | 事实 | 锚点 |
|---|---|---|
| 设置槽 | `settings[76]`：`"0"` 禁用（默认，由工具栏按钮控制）、`"1"` 横屏、`"2"` 竖屏 | `base.dart:137`、`reading_settings.dart:249-271` |
| 进入阅读器 | 76=1 → 横屏、76=2 → 竖屏；**76=0 不发方向请求**（继承上一次 Activity 请求） | `comic_reading_page.dart:360-368` |
| 退出阅读器 | 无条件 `DeviceOrientation.values`（FULL_USER）；76≠0 时再设一次（重复） | `:392`、`:417-419` |
| 工具栏三态 | 仅 `App.isAndroid && settings[76]=="0"` 显示；竖屏→横屏→FULL_USER；状态只在 `logic.rotation`，不入 settings | `tool_bar.dart:129-165`、`reading_logic.dart:524` |
| 平台语义 | 只走 `Activity.setRequestedOrientation`：Activity 级、不持久、不写系统设置；Manifest 与安装包无 `WRITE_SETTINGS`/`WRITE_SECURE_SETTINGS`/`CHANGE_CONFIGURATION`，全仓无 `Settings.System` 写入 | [34 号诊断](../计划/round-01/34-诊断-屏幕方向与系统方向锁定.md) §2–§3 |
| Android 16 | targetSdk 36 且大屏（官方口径 smallest width ≥600dp）时平台忽略方向请求；dev1（sw411dp）不受影响 | 34 号 §3.1 |

> 2026-11-30 补充：系统侧 `adb shell monkey` 启动应用会触发写 `accelerometer_rotation=1`（方向锁定关闭）；普通 `am start`/亮屏/解锁不触发；与本页方向请求无关，证据见 [34 号诊断](../计划/round-01/34-诊断-屏幕方向与系统方向锁定.md) §8。

## 十一、相关

- 计划与证据：[06 计划](../计划/round-01/06-计划-统一缓存体验优化与收藏分组.md)（S6、§6 验收与 §6.1 性能门槛）。
- 封面侧观察边界见 [covers.md](covers.md) 的「06 诊断观察」；模块总入口见 [00-总览.md](00-总览.md)。

## 十二、阅读模式与按来源单页默认（2026-12-02 补）

> 依据 [41 号计划](../计划/round-01/41-计划-阅读器设置持久化修复.md)。此前"按来源临时改 `settings[9]` 后退出还原"的实现已移除，以下是修复后的现状。

| 项 | 现状 | 锚点 |
|---|---|---|
| 存储位置 | **非 Pixiv 来源**存全局 `appdata.settings[9]`，取值 `'1'..'6'`，默认 `'1'`（从左至右），只由设置面板写入；**Pixiv 来源**存独立 prefs 键 `pixiv_reader_page_mode`（内存镜像 `appdata.pixivReaderPageMode`，默认 `'1'`），不占 settings 槽、不参与布局迁移、不随 `.picadata` 导出 | `base.dart` `pixivReaderPageMode`/`setPixivReaderPageMode`、`reading_settings.dart` `setValue` |
| 六档 | `ReadingMethod { leftToRight, rightToLeft, topToBottom, topToBottomContinuously, twoPage, twoPageReversed }`；方向编码在模式值内（`'2'`/`'6'` 反向） | `reading_type.dart` |
| 读取入口 | 统一走 `ComicReadingPageLogic.readingMethod` → `_effectivePageMode`：Pixiv 取 `appdata.pixivReaderPageMode`（**忽略 `sessionPageMode`**），其余取 `sessionPageMode ?? appdata.settings[9]`；构造初始页与 `readingMethod` 共用同一取值 | `reading_logic.dart` |
| 会话派生 | 仅非 Pixiv 仍用 `readerSessionPageModeFor(...)` 派生（返回 `null`＝沿用全局）；**Pixiv 的派生值不参与取值**，改由独立 prefs 驱动。**只派生、不写 `appdata.settings`** | `reading_type.dart`、`comic_reading_page.dart` |
| 判别口径 | `readerSourcePrefersSinglePage` **仅 `ComicType.pixiv` 返回 `true`，其余一律 `false`**（2026-12-06，41 §11）。other 桶的 `readerReadingIsComic`/`custom_`/`local_album` 早退与 `return !(hasEp && eps.length>1)`「最后兜底单页」已删除；`readerReadingIsComic` 本身保留（画质开关用）。 | `reading_type.dart` |
| 保留单页默认的来源 | **仅 Pixiv 在判据侧保留 `true`**（但其阅读器已改读独立 prefs）；**所有非 Pixiv 来源**（远程库单话/图集、图片收藏、venera 导入 `sourceKey='other'` 条目、`ComicType.other` 兜底桶、本地图集/本地压缩包、Komiic/copy_manga/`custom_*`/具名源等）一律共用公共 `settings[9]`，不再有任何「按来源默认单页」的兜底 | 41 §11、72 号计划 |
| 铁律 | 页面层**禁止**直接改写全局 `settings[9]`：非 Pixiv 显式选择先写 `settings[9]` 并 `writeData()` 再 `clearSessionPageMode()`；**Pixiv 显式选择只调用 `appdata.setPixivReaderPageMode(...)`，绝不写 `settings[9]`**，并执行与旧控制器重置序列等价的逻辑重置使新值立即生效 | `reading_logic.dart`、`reading_settings.dart` |
| P2 落盘 | 「首页显示单张图片」写 `implicitData[1]` 后必须调 `writeImplicitData()`（`writeData()` 不写 implicitData） | `reading_settings.dart`、`base.dart:354-357` |

### Pixiv 独立阅读模式（2026-12-06 按 72 号计划落地）

- **契约**：Pixiv 使用独立阅读模式 `pixivReaderPageMode`（默认 `'1'`），与公共 `settings[9]` **完全隔离**——改 Pixiv 不写公共、改公共不影响 Pixiv；除 Pixiv 外所有来源共用公共值。
- **存储与失败处理**：独立 prefs 键 `pixiv_reader_page_mode`；`setPixivReaderPageMode` 先改内存让本会话立即生效，写盘失败回滚内存并记 `LogManager` error。冷启动由 `readDeferredData()` 预加载，无键回落 `'1'`（存量用户无需迁移）。
- **生效路径**：`ComicReadingPageLogic._effectivePageMode` 对 Pixiv 直接取 `appdata.pixivReaderPageMode`（忽略 `sessionPageMode`），构造初始页与 `readingMethod` 同源，保证「面板切换即生效、页码按新模式重算」。
- **面板写入**：`ReadingSettings.setValue` 按 `comicType == ComicType.pixiv` 分流——Pixiv 调 `setPixivReaderPageMode`，其余写 `settings[9]`；两条路径都执行同一套控制器重置（`clearSessionPageMode`/关面板/`index=1`/`PageController(initialPage:1)`/清 PhotoView 控制器/`update`）。
- **面板显示**：有 `ComicReadingPageLogic` 时副标题与选中项由 `logic.readingMethod` 派生，Pixiv 自动显示独立值；无 logic 的独立 pump 无法感知 prefs，回退 `settings[9]` 属可接受降级。
- **不随导出**：`pixiv_reader_page_mode` 不进入 `.picadata`（与 `implicitData`/`localTagClickMode` 同类设备级偏好），换机/恢复备份后回落 `'1'` 为既定取舍。
