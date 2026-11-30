# 探索页与来源分页器

> 核实日期：2026-11-12。范围：`ExplorePage`、`ExploreSourcePager` 的会话选择、预览与落定、保活与手势边界。
> 只写已核真实实现与已通过的门槛；**截图 QA、真实源、设备与 profile 均未验**。

## 1. 组成与当前冻结件

| 文件 | 职责 | 当前 hash（前 8 位） |
|---|---|---|
| `lib/pages/explore/explore_page.dart` | 页面：源/内部页签选择、会话状态、`_markVisited`、`_paneFor` | `37BDB5F9`（1990 行） |
| `lib/pages/explore/explore_source_pager.dart` | 横向来源分页器：slot、保活、邻页可见上报、手势 | `C5963486`（692 行） |
| `test/explore/explore_page_test.dart` | 正式页面测试 | `EB2D2F57`（2274 行） |
| `test/explore/explore_source_pager_test.dart` | 正式分页器测试 | `384D57E0`（599 行） |

四个文件共同构成 E 的冻结 gate；未列入的文件不属于该 gate。

## 2. 会话状态：`sessionSourceKey` / `sessionKind`

- 会话选择由**库级顶层字段** `_sessionSourceKey`（`String?`）/ `_sessionKind`（`ExploreTabKind`，默认 `recommend`）承载（`explore_page.dart:57-58`）。
- ⚠️ 这两个字段是**库级顶层的非 `State` 字段**（声明位置在 `class ExplorePage` 之前，`:57-58` vs `:60`），**不是 `_ExplorePageState` 的成员**——正因如此，页面 State 重建后仍保留"上次选中的源/内部页签"，而不是回到默认。**不要写成「页面持有」**。
- `_sourceKinds`（`Map<String, ExploreTabKind>`，`:69`）是**每源已落定的页签**；`_kind`（`:75`）是当前 pane 的实时值。

## 3. 邻页预览不向 `_sourceKinds` 承诺

- `_markVisited(sourceKey)`（`:237`）只做"实体化/邻页预取"的记账，**不写 `_sourceKinds`**。
- 语义边界：**实体化 / 邻页预取 ≠ 选择**。用户只是滑到邻页预览时，不得把"当前源的页签"冒充成"该源记住的页签"。
- 真实选择（点源页签 / 切内部页签）才 `commit`：`_selectSource` 用 `putIfAbsent` 落定（`:214-216`），`_selectKind` 写当前源（`:194-195`）。

## 4. cached preview pane 可复用 kind

- `_paneFor` 在预览期**可复用已建 pane 的 `cached.kind`**，避免"隔壁切到分类"时把未被选中的预览 pane 重建成分类、白拉一次目录。
- 首次物化才用 `_storedKind(descriptor)` 推导。
- **不修改** `_selectSource` 的 `putIfAbsent` 语义：已明确选择过的页签不被覆盖。

## 5. 分页器：稳定 slot key / 保活 / 邻页可见 / 手势

- **稳定 slot key**：每个来源页以 `ValueKey<String>(source.sourceKey)` 标识（`explore_source_pager.dart:308`），滑动换序不换 key，避免 State 误复用。**该 key 是 sourceKey，不是物理 index**，不要改成下标。
- **保活**：非相邻来源页由保活槽保留其 `Element`（**不 destroy**），因此状态与滚动位置得以延续；但**隐藏页不再驱动动画帧**——帧由 tick 闸控制。
- **闸门职责分离**（`_SourcePageSlotState.build`，`explore_source_pager.dart:677-689`）：`TickerMode.enabled = active || onstage`（**physical onstage** 与 **selected active** 是两个不同条件：过渡期邻页 onstage 但未 active，故 tick 开、交互关）；`ExcludeFocus` / `ExcludeSemantics` / `IgnorePointer` 三者取 `!active`（未选中即不响应点击、不抢焦点、不进读屏顺序）。**选择相关只由这 3 个闸表达，tick 只管帧。**
- **邻页可见上报**：`_handlePositionTick`（`:231`）在帧末判定邻页可见，回调 `onNeighborVisible(sourceKey)`（`:252`），由页面侧 `_markVisited` 接住。
- **手势（验收现象，勿称「four gate」）**：正式 `page_test` 里表现为四条硬断言——跟手不改写选择、过半松手只落一页且不重复请求、斜向拖动只滚列表 / 页签条只滚页签、横滑期间内容页不重复构建卡片。它们是**测试验收口径**，不是四个独立的实现闸门（实现闸门见上一条：tick 1 个 + 选择 3 个）。

## 6. 切工具栏不用 `scrollAll` 式 `ensureVisible`

- 工具栏在 `Stack` 的 `Positioned(top:0)` 浮层里，其祖先链上第一个 `Scrollable` 就是来源分页器的横向 `PageView`。
- 对工具栏控件调用 `tester.ensureVisible` 会沿祖先链把**外层横向 PageView 也滚一遍**（`Scrollable.ensureVisible` 的既定行为），`alignment: 0` 使右对齐胶囊产生约 0.7–0.87 页偏移，`PageScrollPhysics` 归位后触发 `ScrollEnd`，**真的换掉选中源**。
- 因此测试侧改为**可见性守卫**（`requireVisible`：命中恰好 1 且中心在窗口内，否则 `fail()`），**不再用 `ensureVisible` 扰 `PageView`**；`tapSourceTab` 的 `ensureVisible` 保留（它滚的是 `TabBar` 自身，不在 `PageView` 后代中）。
- **整文件上下文是门槛**：单 case 绿不算，必须正式两文件同命令、最好连续两轮。

## 7. 验收边界（2026-11-12）

- **已通过**：`B89` 正式两 suite **两轮各 `+59 ~1`、0 fail**（19.7 s / 19.9 s），`dart analyze` No issues；closure 7 文件 drift 0、无进程无 zz；**884 已读原始证据并只读收口 ⇒ E 自动化子集验收通过**。
- **未验**：`~1` 的 skip 是截图用例、`EXPLORE_QA_DIR` 为空 ⇒ **截图 QA 未验**；**provider 为 fake、真实源未验**；**设备与 profile 未验**。
- 结论：**不得写成视觉/性能验收通过**，也不得把 E 子集通过外推到整计划/G4/device/perf。

## 8. 相关文档

- 收藏与分组的数据层契约见 [favorites.md](favorites.md)。
- 封面与探索归属的耦合边界见 [covers.md](covers.md)。
- 本轮计划与验证窗口见 [06-计划-统一缓存体验优化与收藏分组.md](../计划/round-01/06-计划-统一缓存体验优化与收藏分组.md)。

## 9. 手动刷新与封面展示周期（2026-11-27）

Explore Overview 与列表下拉刷新、支持“从头刷新”的瀑布流入口均复用 `_load(manualRefresh: true)`；仅请求成功后推进 `presentationScopeKey`。这只让已显示封面的 ready overlay 重播 R1，host 的 `playedIds` 和数据集 `itemScopeKey` 保持不变，因此旧卡不重播整卡入场；新 ID 首次进入视口仍走正常入场。失败、错误重试、分页、收藏/下载通知与滚回不推进展示周期。当前仅有静态代码及测试断言核对，本轮页面回归等待共享文件编译修复，设备/profile 未验。详见 [16 号计划 §26](../计划/round-01/16-计划-封面显示动效落地.md)。
