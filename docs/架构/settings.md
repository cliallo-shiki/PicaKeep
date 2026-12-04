# 设置布局与导入导出（settings）

> 已核实范围：`lib/foundation/settings_layout_map.dart`、`lib/foundation/settings_layout_migration.dart`、`lib/foundation/user_data_transfer.dart`、`lib/base.dart` 的默认数组与三处归一化、`docs/计划/round-01/18-计划-设置槽位重排与兼容迁移.md`、`57-计划-操作队列通知设置项.md`、`59-审查-执行审查-操作队列通知设置项.md`、`Z-plan/新需求-主线-第二十轮/057-计划-设置索引登记与取号治理.md` §5。**真机/构建验证未做**（见 `交接待办.md`）。

`settings` 是 `List<String>` 的**位置寻址**数组：索引即槽位，语义由布局表唯一决定。改槽位/加设置前先读本文与 057 登记表。

## 当前布局（2026-12-04 起：231 槽）

| 事实 | 值 | 证据 |
|---|---|---|
| 槽数 | `kSettingsSlotCount = 231`（0..230） | `settings_layout_map.dart` |
| 版本槽 | 226 `kSettingsLayoutVersionSlot`，**固定不移动**（58 号审查前的旧规则「版本槽永远是最后一位」已作废） | 同上 |
| 当前版本章 | `kCurrentSettingsLayoutVersion = '2'`；`'1'` = 18 计划旧最终布局（必须升级）；`'a1'` = 阶段一过渡 | 同上 |
| 前缀 | 0..94 冻结（95 项，不参与重排） | 同上 |
| 14 段重排区 | 95..225：88 活 + 43 预留（`kSettingsLayoutSegments` / `kSettingsLayoutReservedRanges`） | 同上 |
| 扩展段 | 227..230：操作队列通知四槽（`kSettingsLayoutExtensionSegments`），不属于 14 段 | 同上 |
| 默认数组 | `base.dart` 231 项；末尾 4 项 `'0'/'0'/'2000'/'0'` | `base.dart` |

## 迁移（`settings_layout_migration.dart`）

- 包布局判读：legacy（≤185）、legacyWithGuideMarker（186）、transitionIdentity（227 + `'a1'`）、**previousFinalLayout（227 + `'1'`）**、finalNewLayout（231 + `'2'`）；其余长度/章组合一律阻断。
- 旧盘/镜像冷读：`prepareSettingsLayout` → 备份（`settings.pre-layout-v2.bak`、`settings.pre-layout-v2.from-a1.bak`、`settings.pre-layout-v2.from-227.bak`）→ 原子单次写 → 重写 prefs 镜像。
- **226 只有迁移模块能写**：`readSettings` / `updateSettings` / `readDataFromJson` / `UserDataTransfer` / 任何 `normalize*` 一律不得写它。
- 231 新盘被旧二进制读到会按「不支持长度」阻断（不是兼容降级）；回滚 = 用备份恢复旧数组。

## 导入导出（`user_data_transfer.dart`）

- 导出：`.picadata` 内 `appdata` 打包**完整 231 项**（含版本章 `'2'`）。
- 导入覆盖域：前缀 0..94（跳过保护表）+ 高号白名单 `{108, 137, 191, 227, 228, 229, 230}`；受保护表 `{180, 182, 183, 22, 13, 90, 91}` 永不导入。
- 包布局决定覆盖：231 + `'2'` 新包可覆盖白名单高槽（含操作队列通知四槽）；227 + `'1'` 旧包按 previousFinal 映射只覆盖 0..225，四槽 `covers=false`（**保本机**），避免旧备份把新设置冲成默认。
- 关键判据只用「原始包长度 + 索引查表」，**绝不用 mapped.length**（mapped 恒为 231，会假阳）。

## 取号规则（057 登记表）

- 新设置优先占本模块段尾预留（`kSettingsLayoutReservedRanges`）；
- **扩展区 227..230 已由 57 计划占用**；230 之后追加需 R12 重排/新版本章，或把同功能的新项并进既有 JSON 槽；
- 登记表与统计见 `Z-plan/新需求-主线-第二十轮/057-计划-设置索引登记与取号治理.md` §5。

## 测试

| 范围 | 文件 |
|---|---|
| 布局/常量/白名单 | `test/settings_layout_map_test.dart`、`settings_layout_constants_test.dart` |
| 迁移 | `test/settings_layout_migration_test.dart`、`wiring_test.dart`、`journal_test.dart`、`blocked_gate_test.dart` |
| 导入导出 | `test/settings_layout_import_test.dart`、`test/user_data_transfer_test.dart` |
| 写盘+重启冒烟 | `test/settings_layout_smoke_test.dart`（含 57 计划 F6 四槽用例） |
| 操作队列通知四槽 | `test/operation_queue_notification_settings_test.dart`、`test/settings_operation_queue_notification_page_test.dart` |

## 已知边界

- 操作队列通知四槽的**下拉 UI 交互**（完成停留时长/位置偏移）只有控件存在断言，值写入由组件/常量测试覆盖；
- 旧 227 盘真机冷启动升级、设置页改值后真机即时生效、debug/profile 构建冒烟、深色/320dp/2× 字号表现均未验（记在 `交接待办.md`）。
