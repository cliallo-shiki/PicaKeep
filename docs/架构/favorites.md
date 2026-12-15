# 收藏与分组（数据层）

> 核实日期：2026-11-12。范围：本地收藏库、组库（`LocalFavoriteGroupService`）、根/句柄生命周期、durable 导入交接与 settings 真源归属。
> 只写已核真实实现；**复制跨根排序、U 组件、F3/F4、worker next4 仍在写入/待审，未核不写**。证据窗口见文末。

## 1. 唯一写者与两库

`LocalFavoriteGroupService` 是收藏分组的**唯一写者**：组库、legacy 收藏库、待恢复索引与根/句柄生命周期都在这里汇合。结构操作要同时改两个物理库（legacy 的夹表 + 组库 bindings），因此**不能**用单库事务表达。

- 组库：`local_favorite_groups.db`，位于 `getCurrentManagedDataRoot()` 解析出的当前受管根（含 service override，解析点 `local_favorite_group_service.dart:697`）；**不使用 `roots.first`**，不写入原应用根。
- legacy 收藏库：`local_favorite.db`，主库路径见 `local_favorites.dart:837`（`managedDataFilePath(roots.first, 'local_favorite.db')`）、次库 `:845`；`LocalFavoritesManager` 为属主。**不要引用 `:560`**（该行现在是 `storageRootKey`/`isPrimary` 字段，不是路径）。
- 身份：legacy 夹**没有稳定 ID**，binding 以「**规范化物理根 + 夹名**」为身份（`local_favorite_group_service.dart:20` 附近的注释即此约定）；`storage_root_key` 用规范化物理受管根，同根在不同模式下保持同一身份。

## 2. 组标识与默认组

- `groupId` 是**唯一标识**；默认组固定为 `localFavoriteDefaultGroupId`（`LocalFavoriteGroupView.defaultGroupId`，`local_favorite_group_service.dart:114`）。
- 默认组**稳定不可删**；删非空组时必须先把夹迁回默认组并保留内容。
- 夹→组的反查 `groupIdOfFolder` 在找不到时**回落 `defaultGroupId`**（`:105-109`），即"未知夹一律视为默认组"，不允许出现无组归属的夹。

## 3. folder：逻辑 vs 物理

- `LocalFavoriteFolderView` 是**逻辑夹**视图；`foldersOf(groupId)` 按 `groupId` 过滤后按索引序返回（`:90-100`）。
- 同名夹在主库/次库各有一份**物理 binding**：显示归属优先主库，仅当次库存在才用次库 binding。
- 对逻辑夹移动时**同步当前可见同名物理 binding**，模式往返不得随机换组；移动**不改变物理写入位置**。

## 4. canonical 与主库优先合并

- `_canonicalFavoriteTypeIdentity`（`local_favorites.dart:94`）是收藏类型的规范化去重键；`FavoriteEntryView` 的 `identity` 复用它（`:580-581`）。
- 合并口径：**canonical 去重 + 主库 primary 优先**（`isPrimary: index == 0`，`:687`）；当前可见同名夹沿既有主库优先合并。

## 5. 阶段机与恢复顺序

durable journal 先把"要做什么"落盘，再逐库提交（`local_favorite_group_service.dart:5-20` 的注释即契约）。**持久阶段枚举是 `LocalFavoriteGroupJournalPhase`（`local_favorite_group_models.dart:330`）**，值为：

```
prepared → legacyApplied → metadataCommitted → committed
```

- **prepare 前零 legacy 修改**；prepare 后**不再接受取消**，只做「完成」或「恢复」。
- 取消令牌**只在 durable prepare 之前**有效（`local_favorite_group_service.dart:183`）。
- 组库在**一个事务**里写 bindings/映射，并在**同一 tx 内**把阶段推进到 `committed`（`:1175-1178`）；每个物理库各用**一个事务**提交，**全部**成功后才推进到 `legacyApplied`。
- ⚠️ **`LocalFavoriteCommitWindow`（`:174-181`：`preparePersisted/physicalCommitted/legacyApplied/metadataCommitted/ownerSynced/terminalCleaned`）只是观测 hook 的枚举，由 `_hitCommitWindow` 打点，不是持久 phase**，不得与 `LocalFavoriteGroupJournalPhase` 混为一谈；`metadataCommitted` 与 `committed` 同 tx 的窗口里，导入的 committed 不得被当成 hook 枚举成员解释。

## 6. pending：先 settle，再拿根租约

- `settleQueue()`（`local_favorites.dart:749`）在根切换入口前把所有在飞/排队操作排空；队列是否有在飞操作决定「先 settle 还是直接拒绝」（`:643`）。
- 顺序固定：**冻结 → settleQueue → 拿根租约**；settle 到一半换句柄会让恢复现场与 prepare 时不一致（`:780` 注释明确禁止）。
- 切根失败时：`_finishRootSwitch`（`local_favorite_group_service.dart:1969-1986`）**回滚运行时指针并重开 manager**，必要时置 `restricted`；**已 durable 落盘的 `persistConfiguration` settings 不会自动回滚**——应用级跨库操作**不是**事务，不得表述为「失败整体回滚且不写」。
- 启动期：**先读旧根索引（index）再落到 ambient 根**；索引缺失只降级，不删证据。

## 7. unknown / conflict → restricted，不删证据

- 组库不可读/版本未知/索引冲突时，视图降级为 `restricted: true`（`:62`、`:76`、`:119`），并给出 `restrictionReason`。
- 受限状态下**保留索引条目与证据**，不做补表、不默认化、不删旧根；`canRepairLegacySchema=false` 时不得尝试修复。
- **未知 pending 不能当作空表**，也不能用空结果覆盖已有内容。

## 8. durable 导入交接（T → F2）

`user_data_transfer.dart:167-178` 定义导入侧的 durable import op 与 `onDurableOwnership` 回调：

- 该回调**仅在输入副本、索引与 journal 均已持久化后**触发；**通知前失败由 T 清理**，**通知后归 F2 属主**。
- 顺序（`local_favorite_group_service.dart:2474`、`:3144-3167`）：**`inputStore.prepare` 输入副本落盘 → `_recordPendingIndex` 索引 → `prepareJournal` → `onDurableOwnership`** → 各库 commit。
- **journal 必在输入副本之后**：durable input 尚未落盘时不得先写 journal，否则恢复会指向不存在的输入；**不得表述为「prepare 已先于 input」**。
- durable 导入输入仓库是**被动**的（只存取、不判断阶段、不做恢复，`local_favorite_groups_transfer.dart:937`）。
- post-commit 的 cleanup 失败只记为 warning，不得回滚已提交结果。
- receipt 语义：F2 收到通知即承担后续恢复责任，T 不得在通知后再清理输入。

## 9. 根身份与 caller override

- 三种模式：`currentOnly='0'`、`currentAndOriginal='1'`、`originalOnly='2'`，模式键为 `settings[75]`（`local_data_source.dart:5-8`）。
- `_managedDataRootOverride` 只由 resolver 路径写；空解析**不得**清 GUI 侧 override（M1 已修，见 `docs/计划/round-01/06-计划-统一缓存体验优化与收藏分组.md`）。
- **旧 caller 保持 override 语义**：读根时 override 优先于模式推导；根切换走租约，失败只回滚**运行时指针与 manager**（见 §6），已落盘的 settings 不回滚。

## 10. 结构写 await durable，不得早 200

**针对结构写（create / add / remove 等改动组库与 legacy 夹的操作）**：入口必须**等 durable 持久化完成**再返回成功；**不得在持久化前回 200**（否则客户端以为已落库，实际只在内存）。

⚠️ 这里的对象是**结构写**，不是「AI/REST 去做 package import」——AI 会话与 REST 走的是同一套结构写入口，因此同样受该 await 约束。C 专项已用 `+9/0` 验证一次（见 §证据窗口）。

## 11. reset 并发窗口与 slots 门禁

- reset 与根切换共享同一租约：**reset 在并发窗口内不得与在飞操作交错**，先 settle 再执行。
- `unknown` prompt slots 属门禁：未决时不得静默放行，也不得当作已确认。

## 12. 复制跨根排序（长期契约；**实现当前待 next4 独审与动态**）

- **必须**保持 `getAllComics` 的 `display_order → timeString` 逻辑顺序，而非仅物理顺序。
- `display_order` 必须**连续**（中间不空号），跨根合并后重排不得产生空洞。
- 复制在**后台**执行且有界，**单个物理事务**写入。
- ⚠️ 该实现正由 worker 作者写入、**未经 next4 独立审与动态验证**：本文只记长期契约，**不写已实现、不写已绿**。

## 13. U 组件（stable groupId / pager 保存 / 文件位置，门槛 44 / 2x）

- 组件层以 **stable `groupId`** 为键，不依赖列表下标；pager 保存的是 groupId 而非 index。
- 文件位置沿用上文的组库/legacy 库路径，不另建第三份真源。
- 验收门槛为既有 **44 / 2x** 口径。

**2026-11-14 落地后补充（收藏页结构契约）**：

- **整页一条滚动流，不分区**。收藏页（本地视图）把四段接在**同一个 `CustomScrollView`** 里，从上到下：网络源区 → 5 个操作按钮 → 分组 chip 行 → 当前组的夹网格。整页一个滚动条，**没有"再点一下才展开"的第二态**（`collapseDrawer` 对本地是 no-op）。
- **本地视图恒展开**由 `_drawerVisible` 判定（`_currentFolder == null && _selectedNetworkSource == null`）；进夹、选中网络源时收起，因为那两态的内容区是另一片独立内容，不透明的抽屉会把它整块盖住。
- **夹网格不再自己滚**：`shrinkWrap: true` + `NeverScrollableScrollPhysics`。因此**换组不再按组记忆滚动偏移**（`PageStorageKey` 已删）；"回到组顶部"是新组内容变短的几何结果，不是记忆。
  ⚠️ 注意 `NeverScrollableScrollPhysics` **只禁手势**，`maxScrollExtent` 仍按内容算（可为非 0）——**不要**拿它断言 `== 0`；契约断言用 `shrinkWrap` + `physics` 类型 + `allowUserScrolling == false`。
- **pager 在 sliver 里需要显式高度**（原内容区靠 `Expanded` 撑满）。高度 = `tabStrip(42) + 多选栏(0 或实测) + 网格(8 + rows×tileHeight + (rows-1)×8 + 16)`；列数 `(maxWidth/340).ceil().clamp(1,4)` 必须与 pager 内部同一算式。
- **多选栏与空态高度按当帧实测**，不写死：2 倍字号下两者都会换行变高，写死会让网格被裁且（因不可滚）救不回来。
- **失败态面板要能滚**：`_buildBody()` 的 loadIssue 分支在矮槽（实测 88 dp）里放不下 ≈140 dp 内容，已包 `SingleChildScrollView` 兜底（与空态同一处理），**不裁切、不缩字号**。
- **测试隔离**：`_FavoritesPageSession`（`currentFolder` / `currentGroupId` / `foldersExpanded`）是**跨页面实例**的静态状态（生产中用于"切 tab 回来仍在原夹"），测试必须每例调 `MainFavoritesPage.debugResetSession()` 重置，否则用例顺序会变成隐性依赖。

**夹卡片与菜单入口（2026-11-14 第二批）**：

- **卡片回落历史样式**（`git show 1362e97` 的 `_FolderTile`）：行高基准 **48**（`minHeight`）、圆角 10、内边距 `horizontal: 12`、图标 `Icons.folder` 24 `secondary` 且**不随选中变化**、夹名 15px 单行省略、数量胶囊 `primaryContainer`/`onPrimaryContainer`/`minWidth: 28`/padding 8·3/12px、底色**恒透明**。
- **`heightFor` 不硬编码 48**：按 `文字高 + padding*2 + 2.4` 算并对齐到 4 的倍数，2 倍字号自然抬到 64。**`_verticalBorder = 2.4` 是给 `ComicSelectionFrame` 的 1.2/边描边预留**（该组件是 `Padding → Tween → DecoratedBox`，`DecoratedBox` 不参与布局，所以描边实际不吃高度；这个预留是双保险）。
- **⋮ 按钮已删除，长按是菜单入口**（⋮ 的 44dp 会把行高顶到 64，删掉才回得到 48）。菜单**首项为「多选」**，点它该夹直接进多选并已选中。
- **长按语义分两态**：普通态 → 弹菜单；**多选态 → 切换选中，不弹菜单**（多选态 `onMenu` 传 null ⇒ tile 不挂 `onLongPressStart`/`onSecondaryTapDown`，改挂 `InkWell.onLongPress`，两个 `LongPressGestureRecognizer` 任一时刻只存在一个，不竞争）。
- **数据流单向**：菜单只返回 `FolderMenuAction`，`FavoriteGroupPager` `await` 后自己决定（`multiSelect` → 自己 `_enterSelection`），页面侧 `multiSelect` 分支显式 `return`。**不要**用 `GlobalKey` 反向控制 pager 内部状态。
- **`busy` 时双失效**：`onLongPressStart` / `onSecondaryTapDown` / `onTap` 全部为 null ⇒ 既不弹菜单也不切选中，"后台 copy 未完成不能重复发起同夹操作"这条防护不依赖 ⋮ 存在。
- **`Semantics.hint` 必须按状态给，不能无条件挂**：`busy → null`（`enabled: false` 已表意）、`selecting → '点击切换选中'`（是单击不是双击）、无菜单宿主 → `null`（没入口可提示）、普通态有菜单 → `'长按管理此收藏夹'`。**这条 hint 是去掉 ⋮ 后唯一的可发现性通道，说反话比没有更糟。**

## 14. settings 真源（2026-11-12 更正）

**旧描述「settings 真源是 prefs」已过时。** 实际为：

`<App.dataPath>/settings` disk authority → prefs mirror → live publish；按**规范化 settings 路径**串行提交（`SettingsCommitCoordinator`），`132/137/180` 等项受标签协议保护。未知 pending 不得当空表、也不得随便覆盖。

---

## 15. 收藏操作界面（面板 / 对话框）与分组的关系

**当前仍是扁平、不感知分组**，属**已知缺口**，不是既有设计：

- `platform_favorite_panel.dart` 的本地页用 `folderNames` 平铺（约 L692）；建夹在 L457 且**不带 groupId**（L456 注释：「新建夹不带 groupId：进默认组（面板不是分组移动/复制入口）」）。`local_favorite_actions.dart` 同构。
- 数据层**其实支持**：`createFolder` 有可选 `groupId`；`moveFolders` / `copyFolder` **只存在于服务与 bridge 层，manager 没有**。
- 设计稿与 Dart 预览已就绪（`design/favorite-ops-light/` 13 屏、`build/favorite-ops-dart-preview/`），**尚未实施**；详见 `docs/调研/04-调研-收藏操作界面现状.md` 与 `交接待办.md` 第 68 项。


**网络收藏入口与多选下载（2026-11-27）**：`MainFavoritesPage` 的网络来源整行选择及 `_drawerVisible`/`PopScope` 返回折叠位于 `pages/favorites/main_favorites_page.dart`。进入来源后，`NetworkFavoritesPage` 让普通列表与 Pixiv 瀑布流共用页面级 `BatchDownloadSession`：长按/右键菜单选择或选中态点击立即登记，作品详情由 session 限并发后台准备；多章节作品只在用户点下载后按选择顺序复用 deferred 章节选择器，确认后调用原下载服务。准备失败项可留选重试，离页、切源、文件夹或账号变化会拒绝迟到结果。两类卡片均不覆盖圆形“···”，普通列表和 Pixiv 瀑布流保留桌面右键菜单；来源标题继续通过顶栏点击折回来源列表。网络收藏下拉刷新成功会推进封面 ready 展示周期，但不重播旧卡入场；分页、失败/错误重试、收藏/下载通知与滚回不推进。共享层契约及本轮待验证项见 `../计划/round-01/17-计划-多选下载.md` §14 与 `交接待办.md` 第 82 项，刷新周期见 16 号计划 §26。

此前桌面代理回归记录：网络收藏多选、来源标题、Pixiv 瀑布流合跑 **21 项通过**；本地选框/滚动保持/Pixiv 反馈合跑 **21 项通过、2 项跳过、0 项失败**，本地即时选章 **1 项通过**；探索主页/结果页合跑 **57 项通过、1 项跳过、0 项失败，exit 0**。这些是此前阶段结果，不代表本次 `select()`、菜单及刷新周期改动已复验。本轮页面测试等待共享文件编译修复后重跑。本地收藏多选下载与“整理收藏”仍是独立模式；网络收藏来源标题仍可由鼠标或触屏点击收起。真机、真实来源及实际下载表现未验，见 17 号计划 §11/§14 与 `交接待办.md` 第 82 项。

**JS 自定义源（2026-12-11 接入，2026-12-11 同日复核修订，107 号计划）**：网络收藏页的源集合是 `ComicSource.sources.where((s) => s.favoriteData != null && s.isListed)`，只认 `FavoriteData` 契约、不判断来源类型。JS 源自此在生产端补齐该契约：`ComicSource.refreshJsSourceRegistrations()` 构造 `ComicSource.named` 时挂 `favoriteData: jsFavoriteDataFor(jsKey, displayName)`，页面本身**一行未改**。适配层在 `comic_source/js_source/favorite_data.dart`；源能力结构持久化在 `JsSourceRecord.favorites`（三态：null 老索引未知 / `canList == false` 明确没有 / 真实结构），安装期探针只读 `typeof`（函数本体进索引会让 `saveJson` 抛错、整个源装不上），老索引用 `parseFavoritesDeclarationFromSource` 从 `.js` 文本静态补。`loadNext` 的续页游标是源的不透明值，以 Dart 值按 folder 存在 `JsFavoriteCursorQueue`（文件级、按 jsKey 常驻），第 N 页取第 N-1 页返回的 next；JS 值**不能**跨 eval 原样回传（`_jsToDart` 按值转 Map），所以不走句柄路线。多夹源的「全部」folder id：ehentai `-1` / jm `0` 写死在源文本里，收录在静态表 `jsKnownAllFavoritesFolderIds`（首屏初值，`loadFolders()` 读到的真实值优先）；komiic / wnacg 没有静态常量，`allFavoritesId` 为 **null**（venera 语义 = 该源没有「全部」这一档），网络收藏页因此不插假「全部」、首屏停在收藏夹列表，`loadComic` 在「全部」这一级也不再拿空串请求（2026-12-12 修复；此前空串兜底会让页面插一条点开必然 404 的假「全部」，见 107 号计划 §10）。多夹源的 `addOrDelFavorite` 不猜夹、不调 JS，直接返回与内置 komiic 一字不差的「请在详情页选择收藏夹」提示（`NetworkFavoriteAction` 本就没有 folder 位，属既有设计而非退化）。`loadNext` 已知到底（上一页 `next: null`）后不再发请求——ehentai 的 `next ?? url` 会回落到第 1 页，不拦会反复重拉。边界与依据见 `../计划/round-01/107-计划-JS源网络收藏接入.md` §7。**wnacg 收藏夹「暂无收藏夹」（2026-12-15，107 §11）**：根因不是收藏适配，而是登录在 `www.wnacg.com`、源 `baseUrl` 默认请求裸域 `wnacg.com`，host-only Cookie 在裸域请求上丢失；修复在 Cookie 落盘层（wnacg 官方域写父域 `.wnacg.com` 并清旧 host-only 副本，见 `../架构/settings.md` 兜底网页登录与粘贴行），收藏页零改动。点进具体收藏夹仍可能受源 1.0.6 `loadComics` URL 模板过时（`-page-{page}-` 与双 `.html.html`）影响；宿主不做 URL 兼容，等源作者更新。

**JS 源网络层逐跳重定向与收藏夹诊断（2026-12-15，107 §12）**：`comic_source/js_source/host/host_network.dart` 是全部 JS 源 HTTP 请求的唯一出口（`fetch` / `get` / `post` / `put` / `delete` / `patch` / `sendRequest` / `fetchBytes`）。`_clientFor` 必须保持 `followRedirects: false`，由 `_send` 逐跳重新 `client.request` 跟随 301/302/303/307/308：每跳重走 Dio 拦截器链，`CookieManager.onRequest` 按新 URI 重读 jar、`onResponse` 保存该跳 `Set-Cookie`；跨域去掉源里手写的 `cookie` / `cookie2` / `authorization` / `www-authenticate` / `host`；303 非 GET/HEAD 转 GET、301/302 仅 POST 转 GET、307/308 保留方法与体（RFC 7231 / 浏览器语义；与 Dart `isRedirect` 的差异见 107 §12.4）；5 跳上限、循环检测与相对 `Location` 解析对齐 Dart 默认；缺 / 非法 `Location` 不猜目标、3xx 原样交源。**为什么不能交回 Dart 自动跟随**：wnacg 登录在 `www.wnacg.com`、源默认请求裸域 `https://wnacg.com`，站点 302 到 `www`；Dio 拦截器不对重定向后的请求重跑，Dart `shouldCopyHeaderOnRedirect`（`http_impl.dart:3070-3086`；调用点 L3107 实参顺序与形参名相反）在「裸域 → www」方向不复制 `cookie` → 父域 Cookie 在 www 跳丢失 → 返回登录页 / 无 `<option>` → `loadFolders` 空表 →「暂无收藏夹」（§11 的父域 Cookie 仍是第一跳前提，两轮配合才完整）。诊断：`JS网络` 记每请求 `cookie=<条数>`、重定向跳 `302 <from> -> <to>`、最终 `status/bytes/redirects/options`；`favorite_data.dart` 的 `loadFolders` 返回 0 个夹 → `JS源` WARNING、非 0 → INFO（`favorites.loadFolders 返回 N 个收藏夹`）；日志只打条数 / 域名 / 类别，不打 Cookie 值与响应正文。2026-12-15 wnacg 真机验证通过：收藏夹列表可列出、可进入「萝莉」夹看到条目与封面（107 §12.6；父域 Cookie 见 §11.5）；重启后、退出登录后、其它收藏夹与翻页、其它 JS 源未逐项验证，详见 `../计划/round-01/107-计划-JS源网络收藏接入.md` §11.5/§12.6。

**入口可见性的登录前提（2026-12-12）**：`favoriteData != null` 之前还有一道 `ComicSource.jsSourceCanLogin` 判定——`jsFavoriteDataFor` 首行即 `if (!jsSourceCanLogin(jsKey)) return null;`，没有登录能力的 JS 源不会挂 `FavoriteData`，网络收藏入口随之消失（页面筛选一行未改，全仓 4 处 `favoriteData != null` 判断自动生效）。判据不能用 `JsAccountCapability.supportsLogin`：它只算账密 + 网页，**漏了 Cookie 登录**，只声明 `loginWithCookies` 的源（venera 源 API 允许这种形态）会被误判成「不能登录」；正确判据是 `canLoginAnything`（账密 / 网页 / Cookie 三要素并集，`webviewUrl` 需挡空串——只判 null 会把「声明了网页登录但没写 url」当成可用）。索引里没有账号元信息（老索引）或 `observed == false`（`unknown()` / `maybe()`）时退回安装期 `account` 能力位**乐观**判（误杀真能登录的老源比多显示一个入口更糟；`account` 能力位与账号元信息是同一次探测写下的）。判据与登录入口判据（`sourceHasLoginEntry`）同源，唯一分歧在「未知」的默认值：那边一律给入口，这边按能力位判，不要各写第三套判据。限制与依据：详情页收藏面板的「平台」页签仍只看 `hasAddOrDelFavorite`（收藏动作而非入口，未收口）；探针集 37 个完整源里活跃声明 `favorites` 的 17 个全部另有 `account` 与账密/网页登录声明，故本判定对已装源零行为变化（详见 `../计划/round-01/107-计划-JS源网络收藏接入.md` §9）。

## 证据窗口

- **U 落回（2026-11-14）**：`local_favorites_scroll_retention_test` **`+10 ~2 -0` 全绿**、`local_favorite_groups_ui_test` **`+19 -4`**（红名与 119 基线零差异）、`favorites_action_row_layout_test` + `network_favorites_back_collapse_test` **`+13` 全绿**、old8 **`+41 -1`**、52px `RenderFlex` 溢出 **0 次**、`analyze` 四文件各 0 issue；`flutter build apk --debug` / `--profile` 均成功。日志 `build/06-validation/168*`、`171*`、`172*`。
- Core `B84`：round-next3 两 suite **45 pass / 0 fail**、analyze 0 error、closure 12 文件 drift 0（对应 service `11BD0DB0…`、favorites `9E0820BF…`）。
- T `B91`：新 fixture 两 suite **113 pass / 0 fail**（udt 72 + groups 41）、closure 15 文件 drift 0（UDT `260C249A…`）。
- C `B93`：AI/REST test **9 pass / 0 fail**、analyze 0 error、closure 14 文件 drift 0。
- ⚠️ 上述 B84/B91/B93 三组仅覆盖**旧 worker `D9D7` 版**窗口；**不能据此说 next4 已验**。

## 未核 / 不在本文范围

- 复制跨根 order/time 排序的**当前实现**（worker 写入中，待 next4 独审 + 动态）。
- **收藏操作界面**（面板 / 对话框）的分组化改造未实施，见第 15 节。
- 收藏页**样式统一与组件抽取**未做：探索页的来源 `TabBar` 与收藏页 chip 条目前仍是两套实现（探索页用 `TabController.index`、收藏页用稳定 `groupId`），下一轮才会抽受控 `SourceTabBar`。
- 真机端到端三处未验（下载后点条目是否转本地详情、长按菜单「阅读」「查看详情」是否与点击一致、无法打开条目能否看到提示）。
- F3/F4 未跑；真实源、设备、profile 均未验。
