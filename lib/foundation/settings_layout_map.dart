/// 设置槽位布局的**唯一真相**：槽数 / 版本槽 / 旧→新真映射 / 反向表 /
/// 14 段区划 / 43 个预留槽登记（18 计划：旧布局 185 → 新布局 227）。
///
/// ## 阶段归属（18 计划阶段二收尾，重要）
///
/// 本文件是**阶段二的最终落码结果**：
/// * [kOldToNewSettingsSlot] 是设计稿 §3 的 90 条**真映射**（不再是阶段一的
///   占位表）；[kNewToOldSettingsSlot]、[kSettingsLayoutSegments]、
///   [kSettingsLayoutReservedRanges] 同批落码；
/// * `lib/base.dart` 的默认数组已按同一张表搬值（新索引 0..226 的完整新布局，
///   值随语义移动、预留位与版本槽为 `''`）；
/// * [kCurrentSettingsLayoutVersion] 已切到**最终章 `'1'`**
///   （[kSettingsLayoutVersionV1]）：本版本产出的盘 = 227 项 + 已重排值 + `'1'`。
///   阶段一过渡章 `'a1'`（[kSettingsLayoutVersionIdentity]）只作为**历史章保留**，
///   供迁移模块识别阶段一产物并执行「真映射重排 + 盖 `'1'`」的唯一升级路径
///   （计划 §6.2 补充规则 ④）。
///
/// ## 来源（改表前必须对照）
///
/// `.tmp-research/slots-03-分区方案.md`：
/// * §3「完整映射表」→ [kOldToNewSettingsSlot]（旧索引升序，90 行）；
/// * §3.1「反向对照」→ [kNewToOldSettingsSlot]；
/// * §2「新区划总表」→ [kSettingsLayoutSegments]；
/// * §5「预留槽登记表」→ [kSettingsLayoutReservedRanges]。
/// 默认值（各槽具体取值）的唯一权威是 `lib/base.dart`，本文件不重复登记默认值。
///
/// ## 维护规则（057 R12，必须遵守）
///
/// * 重排区 95..225 内，新功能**只能**占用本模块段尾的预留槽（模块内从低索引向
///   高索引依次占用，保持尾部连续空位）；**不得跨模块插队**、**不得**追加到
///   版本槽 226 之后（057 R6/R7/R8 的单模块取号规则受 R12 布局变更流程约束）；
/// * 预留耗尽 → 按 057 R12 重新走一次布局变更（整段扩容、版本章递增
///   `'2'`/`'3'`…），或优先把多项合并进一个版本化 JSON 槽，不得私开新槽；
/// * 占用预留前，先在 057 登记表登记「索引 / 键名 / 默认值 / 类型 / 归属计划 /
///   状态」（R7/R1/R9），再改代码；未登记的占用视为违规；
/// * 任何槽位增删都必须同步本文件的四张表、`lib/base.dart` 默认数组与
///   `test/settings_layout_map_test.dart`（正反表互逆 + 段表算术会拦下漏改）；
/// * 前缀 0..94 是冻结区：索引、语义、默认值一律不动，也不经过映射表；
/// * 「某个旧布局/迁移动视图的包是否包含某新槽」**只能**用
///   [settingsPackageCoversNewSlot]（原始长度 + 索引查表），反向查旧索引只能走
///   [oldIndexOfNewSettingSlot]；不得在导入/journal/迁移里另写长度比较或第二份
///   反向逻辑（审查 M3）。
library;

/// 设置槽位总数（18 计划：185 → 227）。
///
/// 布局 = 前缀 0..94（冻结，95 项）+ 重排区 95..225（131 项）+ 版本槽 226。
/// 226 之后不允许再追加；预留耗尽须按 057 R12 重新走一次布局变更。
const int kSettingsSlotCount = 227;

/// layoutVersion 槽位索引（永远是数组最后一位）。
///
/// **只有布局迁移模块可以写这个槽**：`readSettings` / `updateSettings` /
/// `readDataFromJson` / 导入导出 / 任何归一化与补齐一律不得写它（计划 §6.1 步骤
/// 1.3 与 §6.2 补充规则 ⑦）。默认值 `''` 表示「未盖章」，不是任何合法版本。
const int kSettingsLayoutVersionSlot = 226;

/// 最终新布局版本章（阶段二起 = [kCurrentSettingsLayoutVersion]）。
///
/// 磁盘数组为 227 项且版本槽 == `'1'` 时，表示已按 90 条真映射完成重排。
/// 阶段二起本文件不再声明「未来章」：任何既非 `''`、也非 `'a1'`/`'1'` 的版本
/// 值都按未知版本阻断留证（计划 §6.2 表第 8 行）。
const String kSettingsLayoutVersionV1 = '1';

/// 阶段一过渡章（**历史章，本版本不再产出**）：磁盘 227 项、但值仍在旧索引位置。
///
/// 保留它只为让迁移模块**识别阶段一产物**并升级：阶段二首次启动读到
/// `227 + 'a1'` 时必须按 [kOldToNewSettingsSlot] 真映射重排、盖
/// [kSettingsLayoutVersionV1] 并写备份（计划 §6.2 表 `'a1'` 行 / 补充规则 ④）。
/// 若把 `'a1'` 当成「已是当前布局」跳过，90 个旧值就会留在旧索引被新常量静默
/// 错读——这正是阶段一必须用过渡章而不是直接盖 `'1'` 的原因（审查 M1）。
/// **最终盘不得停留在该章**。
const String kSettingsLayoutVersionIdentity = 'a1';

/// 冻结前缀长度（0..94 共 95 项）。
///
/// 前缀的索引、语义、默认值一律不动，也不经过映射表；旧备份导入只覆盖这一段
/// （外加显式白名单高号槽）。迁移、导入、journal 都必须引用本常量，禁止再写
/// 第二份字面量 `95`（计划 §6.3 步骤 2.4 的常量统一）。
const int kSettingsLayoutPrefixLength = 95;

/// 旧布局原始长度上限（旧索引 0..184 共 185 项；`rawLen ≤ 185` 都是历史旧盘）。
const int kSettingsLegacyLayoutLength = 185;

/// 旧布局 + 引导完成标记的原始长度（186 盘 = 185 项旧布局 + 旧索引 185 的标记）。
const int kSettingsLegacyWithGuideMarkerLength = 186;

/// 186 盘引导完成标记的**新布局**落点（其他/系统段预留位 223）。
///
/// 新布局 185 是 AI 槽（旧 141 `aiIndexUserOnly` 经真映射搬入），引导完成标记
/// 不得占 185；计划 §6.5 的硬决定是落到 223。迁移模块把 186 盘的 `raw[185]`
/// （任意值，含 `''`）搬到这里；导入侧不读也不写它（白名单只有 3 个高号槽）。
const int kSettingsGuideCompletionSlot = 223;

/// 当前构建使用的布局版本章（阶段切换的唯一开关，迁移模块的盖章与判读只认它）。
///
/// **阶段二起 = [kSettingsLayoutVersionV1]（`'1'`）**：90 条真映射已在
/// `lib/base.dart` 默认数组与各 `*SettingIndex` 常量中落定，本版本产出的盘就是
/// 「227 项 + 已重排值 + `'1'`」的最终布局。
///
/// 为什么阶段一曾用 [kSettingsLayoutVersionIdentity]（`'a1'`）：阶段一的默认
/// 数组还是「旧值原位」的恒等布局，若当时直接盖 `'1'`，阶段二的判读会把
/// 「227 + `'1'`」当成最终布局跳过重排 → 90 个旧值留在旧索引被新常量静默错读
/// （审查 M1）。过渡章让「恒等布局」与「最终布局」在盘上可区分。
///
/// 现在切换为 `'1'` 之后：`'a1'` 只作为**历史过渡章**留在
/// [kSettingsLayoutVersionIdentity]，由迁移模块识别阶段一产物并执行「真映射
/// 重排 + 盖 `'1'`」的唯一升级路径（计划 §6.2 表 `'a1'` 行 / 补充规则 ④）。
const String kCurrentSettingsLayoutVersion = kSettingsLayoutVersionV1;

/// 旧索引 → 新索引（设计稿 §3 的 90 条**真映射**，旧索引升序排列）。
///
/// * 下标 = 旧索引 - 95；表长必须正好 90（覆盖旧重排区 95..184 且无缺号）；
/// * 值 = 新索引，全部落在 95..222；90 个值互不重复，且不占用版本槽 226；
/// * 前缀 0..94 **冻结**，不经过本表（表内不得出现 <95 的值）；新增预留区
///   同样不经过本表（它们没有旧索引，值恒为 `''`）；
/// * 旧 167 / 177 两个空占位也在这 90 行里：分别映射到新 222 / 109（空占位转
///   模块预留），值仍是 `''`——因此「90 行覆盖」与「88 个在用槽」并不矛盾：
///   90 = 88 在用 + 2 空占位；
/// * 维护规则见文件头；改动必须与 [kNewToOldSettingsSlot] 严格互逆，否则
///   `test/settings_layout_map_test.dart` 会失败。
///
/// 逐行来源：设计稿 §3（旧索引升序 → 新索引）。**禁止凭记忆手推**；每行 10 项
/// 按旧索引升序排列，行末注释标出该行对应的旧索引范围。
const List<int> kOldToNewSettingsSlot = <int>[
  95, 96, 210, 211, 212, 213, 97, 98, 99, 100, // 旧 95..104
  101, 219, 220, 112, 113, 114, 115, 135, 136, 125, // 旧 105..114
  126, 127, 214, 102, 207, 160, 161, 162, 163, 164, // 旧 115..124
  165, 166, 173, 174, 175, 176, 177, 180, 167, 168, // 旧 125..134
  169, 181, 182, 184, 170, 215, 185, 186, 178, 179, // 旧 135..144
  171, 187, 188, 189, 190, 208, 103, 146, 147, 148, // 旧 145..154
  118, 119, 120, 121, 128, 129, 149, 150, 122, 151, // 旧 155..164
  130, 152, 222, 153, 154, 155, 221, 108, 137, 191, // 旧 165..174
  143, 172, 109, 140, 131, 183, 200, 201, 202, 203, // 旧 175..184
];

/// 新索引 → 旧索引（设计稿 §3.1 的反向对照，按新索引组织）。
///
/// 用途：由新槽反查「它承载的旧值来自哪里」，供后续迁移 / 导入覆盖判据使用
/// （计划 §6.3 步骤 2.1 的 `oldIndexOfNewSettingSlot` 只允许以本表为唯一来源，
/// 不得在别处写第二份反向逻辑）。
///
/// 键 = 新索引，值 = 旧索引；**键不存在**表示该新槽没有旧值来源：
/// * 前缀 0..94（冻结区，不经过映射表）；
/// * 41 个全新预留槽（如 104..107、192..199、223..225…）；
/// * 版本槽 226。
///
/// 特例：新 109 / 222 是旧 177 / 167 两个**空占位**的落点（占位转模块预留）。
/// 为了与 [kOldToNewSettingsSlot] 严格互逆（测试逐项校验），本表保留
/// `109: 177`、`222: 167`；但这两个新槽业务上属于预留区，**不得**按旧槽读取，
/// 未来「包内是否覆盖该新槽」的判据必须按预留登记判定，不能只看本表结果。
///
/// 维护规则见文件头；本表必须与正向表一一对应，修改任一张都要同步另一张。
const Map<int, int> kNewToOldSettingsSlot = <int, int>{
  // 本地库与浏览（新 95..107，映射落点 9 个）
  95: 95, 96: 96, 97: 101, 98: 102, 99: 103,
  100: 104, 101: 105, 102: 118, 103: 151,
  // 下载与迁移（新 108..111，映射落点 2 个；109 = 旧 177 空占位转预留）
  108: 172, 109: 177,
  // 压缩包（新 112..117）
  112: 108, 113: 109, 114: 110, 115: 111,
  // 图集与插画（新 118..124）
  118: 155, 119: 156, 120: 157, 121: 158, 122: 163,
  // 阅读器与图像（新 125..134；128/129/130 是阅读器图像派生组，连续）
  125: 114, 126: 115, 127: 116, 128: 159, 129: 160, 130: 165, 131: 179,
  // 收藏与查询（新 135..139）
  135: 112, 136: 113, 137: 173,
  // 历史与记录（新 140..142）
  140: 178,
  // 探索与搜索（新 143..145）
  143: 175,
  // Pixiv（新 146..159）
  146: 152, 147: 153, 148: 154, 149: 161, 150: 162,
  151: 164, 152: 166, 153: 168, 154: 169, 155: 170,
  // AI（新 160..199；180..183 是标签族，受保护三槽 = 180/182/183）
  160: 120, 161: 121, 162: 122, 163: 123, 164: 124,
  165: 125, 166: 126, 167: 133, 168: 134, 169: 135,
  170: 139, 171: 145, 172: 176, 173: 127, 174: 128,
  175: 129, 176: 130, 177: 131, 178: 143, 179: 144,
  180: 132, 181: 136, 182: 137, 183: 180, 184: 138,
  185: 141, 186: 142, 187: 146, 188: 147, 189: 148,
  190: 149, 191: 174,
  // 封面动效（新 200..206）
  200: 181, 201: 182, 202: 183, 203: 184,
  // 外观与卡片（新 207..209）
  207: 119, 208: 150,
  // 服务端与运行模式（新 210..218）
  210: 97, 211: 98, 212: 99, 213: 100, 214: 117, 215: 140,
  // 其他/系统（新 219..225；222 = 旧 167 空占位转预留）
  219: 106, 220: 107, 221: 171, 222: 167,
};

/// 新布局的一个模块段（设计稿 §2 区划总表）。
///
/// 段内「在用槽」连续排在段首、「预留槽」连续排在段尾；同一模块的现有槽全部
/// 落在同一段内。段表只描述**新布局**区划，不参与索引映射，用途是：
/// * 作为「新功能只能占本模块预留、不得插队」的维护依据；
/// * 作为 `test/settings_layout_map_test.dart` 的段算术校验输入。
class SettingsLayoutSegment {
  const SettingsLayoutSegment({
    required this.name,
    required this.startSlot,
    required this.endSlot,
    required this.activeSlots,
    required this.reservedSlots,
  });

  /// 模块名（与设计稿 §2 的模块列、057 登记表的分组一致）。
  final String name;

  /// 段起始新索引（含）。
  final int startSlot;

  /// 段结束新索引（含）。
  final int endSlot;

  /// 本段在用槽数（已落语义的槽；14 段合计必须为 88）。
  final int activeSlots;

  /// 本段可占用预留槽数（含原空占位转正；14 段合计必须为 43）。
  final int reservedSlots;

  /// 段长（= 结束 - 起始 + 1，必须等于 [activeSlots] + [reservedSlots]）。
  int get length => endSlot - startSlot + 1;

  /// 本段预留区起始索引（预留区连续排在段尾）。
  int get reservedStartSlot => endSlot - reservedSlots + 1;

  /// 本段在用槽区结束索引（含）。预留区从它的下一位开始。
  int get activeEndSlot => reservedStartSlot - 1;
}

/// 14 个模块段（设计稿 §2，按新索引升序、首尾相接覆盖 95..225）。
///
/// 段表算术（测试逐项校验）：
/// * 活槽合计 88 = 90 旧槽 - 旧 167/177 两个空占位；旧 95/96 虽索引不变，仍
///   属于本表第 1 段（95..107）的在用槽；
/// * 预留合计 43 = 新增 41 + 原空占位转正 2（177→109、167→222）；
/// * 88 + 43 = 131 = 95..225 的槽数；版本槽 226 不属于任何段。
///
/// 第 1 段名称带括号说明（含权限/目录用法），是为了与设计稿 §2 / §5 的口径一致：
/// 旧 101/102/151 并入本地库模块，不单独成段。
const List<SettingsLayoutSegment> kSettingsLayoutSegments =
    <SettingsLayoutSegment>[
  SettingsLayoutSegment(
    name: '本地库与浏览（含权限/目录用法）',
    startSlot: 95,
    endSlot: 107,
    activeSlots: 9,
    reservedSlots: 4,
  ),
  SettingsLayoutSegment(
    name: '下载与迁移',
    startSlot: 108,
    endSlot: 111,
    activeSlots: 1,
    reservedSlots: 3,
  ),
  SettingsLayoutSegment(
    name: '压缩包',
    startSlot: 112,
    endSlot: 117,
    activeSlots: 4,
    reservedSlots: 2,
  ),
  SettingsLayoutSegment(
    name: '图集与插画',
    startSlot: 118,
    endSlot: 124,
    activeSlots: 5,
    reservedSlots: 2,
  ),
  SettingsLayoutSegment(
    name: '阅读器与图像',
    startSlot: 125,
    endSlot: 134,
    activeSlots: 7,
    reservedSlots: 3,
  ),
  SettingsLayoutSegment(
    name: '收藏与查询',
    startSlot: 135,
    endSlot: 139,
    activeSlots: 3,
    reservedSlots: 2,
  ),
  SettingsLayoutSegment(
    name: '历史与记录',
    startSlot: 140,
    endSlot: 142,
    activeSlots: 1,
    reservedSlots: 2,
  ),
  SettingsLayoutSegment(
    name: '探索与搜索',
    startSlot: 143,
    endSlot: 145,
    activeSlots: 1,
    reservedSlots: 2,
  ),
  SettingsLayoutSegment(
    name: 'Pixiv',
    startSlot: 146,
    endSlot: 159,
    activeSlots: 10,
    reservedSlots: 4,
  ),
  SettingsLayoutSegment(
    name: 'AI',
    startSlot: 160,
    endSlot: 199,
    activeSlots: 32,
    reservedSlots: 8,
  ),
  SettingsLayoutSegment(
    name: '封面动效',
    startSlot: 200,
    endSlot: 206,
    activeSlots: 4,
    reservedSlots: 3,
  ),
  SettingsLayoutSegment(
    name: '外观与卡片',
    startSlot: 207,
    endSlot: 209,
    activeSlots: 2,
    reservedSlots: 1,
  ),
  SettingsLayoutSegment(
    name: '服务端与运行模式',
    startSlot: 210,
    endSlot: 218,
    activeSlots: 6,
    reservedSlots: 3,
  ),
  SettingsLayoutSegment(
    name: '其他/系统',
    startSlot: 219,
    endSlot: 225,
    activeSlots: 3,
    reservedSlots: 4,
  ),
];

/// 一个新布局模块段内的连续预留区（设计稿 §5 预留槽登记表）。
///
/// 共 43 槽 = 新增 41 + 原空占位转正 2（177→109、167→222）；默认值一律 `''`。
/// 这些槽是「已登记、允许占用」的空位，**不是**未登记的匿名空位（057 R7）。
/// 占用前必须先按 057 登记表登记，再改代码；未登记的占用视为违规。
class SettingsLayoutReservedRange {
  const SettingsLayoutReservedRange({
    required this.segmentName,
    required this.startSlot,
    required this.endSlot,
    required this.ownerNote,
  });

  /// 所属模块名（必须与 [kSettingsLayoutSegments] 中某个段的 [SettingsLayoutSegment.name] 一致）。
  final String segmentName;

  /// 预留区起始新索引（含）。
  final int startSlot;

  /// 预留区结束新索引（含）。
  final int endSlot;

  /// 可占用方 / 预留理由（阶段二预留，owner 见 057 登记表）。
  final String ownerNote;

  /// 本预留区槽数。
  int get slotCount => endSlot - startSlot + 1;
}

/// 14 段各自的连续预留区（设计稿 §5，合计 43 槽）。
///
/// 每段预留区都紧贴段尾、与段表 [SettingsLayoutSegment.reservedSlots] 对齐；
/// `test/settings_layout_map_test.dart` 会逐段校验「预留区范围 / 槽数 / 模块名」
/// 三者一致。特殊 owner：
/// * 109 = 原 177：**仅限** 048「下载后自动刷新」计划，取消前不得被其他功能占用；
/// * 222 = 原 167：通用预留（系统级设置，必须先在 057 登记）。
const List<SettingsLayoutReservedRange> kSettingsLayoutReservedRanges =
    <SettingsLayoutReservedRange>[
  SettingsLayoutReservedRange(
    segmentName: '本地库与浏览（含权限/目录用法）',
    startSlot: 104,
    endSlot: 107,
    ownerNote: '本地库模块：来源视图新档位、浏览/权限模式、目录用法、合集识别策略；'
        '禁止 AI/Pixiv/下载等跨模块占用。阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '下载与迁移',
    startSlot: 109,
    endSlot: 111,
    ownerNote: '109 = 原 177 空占位转正：仅限 048 衍生「下载后自动刷新」计划，取消前'
        '不得被其他功能占用；110–111 = 下载引擎/目录迁移新功能（编码、重试、并发、'
        '迁移开关）。阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '压缩包',
    startSlot: 116,
    endSlot: 117,
    ownerNote: '压缩包模块：解压策略、阅读缓存、密码策略、新压缩格式支持。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '图集与插画',
    startSlot: 123,
    endSlot: 124,
    ownerNote: '图集模块：新视图模式、瀑布流布局参数、卡片模板新字段。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '阅读器与图像',
    startSlot: 132,
    endSlot: 134,
    ownerNote: '阅读器模块：图像管线策略新档、解码内存策略、并发/宽度类参数；'
        '禁止占用 128–130（159/160/165 派生组）与 131（179）。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '收藏与查询',
    startSlot: 138,
    endSlot: 139,
    ownerNote: '收藏模块：来源视图新档位、查询字段顺序与过滤策略。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '历史与记录',
    startSlot: 141,
    endSlot: 142,
    ownerNote: '历史模块：打开方式新档位、记录保留/清理策略。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '探索与搜索',
    startSlot: 144,
    endSlot: 145,
    ownerNote: '探索模块：缓存策略扩展、搜索默认项/排序记忆。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: 'Pixiv',
    startSlot: 156,
    endSlot: 159,
    ownerNote: 'Pixiv 模块：下载命名、收藏策略、详情流、探索选择任一方向的扩展。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: 'AI',
    startSlot: 192,
    endSlot: 199,
    ownerNote: 'AI 模块：新能力开关、服务商/模型参数、提示词族扩展、行为/显示项；'
        '禁止插入 180–183 标签族内部，新增受保护槽仍须两阶段协议并同步协调器常量。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '封面动效',
    startSlot: 204,
    endSlot: 206,
    ownerNote: '封面动效模块：列表/瀑布流动效新参数、新动效类型、弹簧手感档位。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '外观与卡片',
    startSlot: 209,
    endSlot: 209,
    ownerNote: '外观模块：字号档位、卡片信息新字段。阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '服务端与运行模式',
    startSlot: 216,
    endSlot: 218,
    ownerNote: '服务端模块：运行模式档、发现方式、端口/地址类、服务端后台新开关。'
        '阶段二预留，owner 见 057 登记表',
  ),
  SettingsLayoutReservedRange(
    segmentName: '其他/系统',
    startSlot: 222,
    endSlot: 225,
    ownerNote: '222 = 原 167 空占位转正：通用预留，可用于不属于任何其他模块的系统级'
        '设置，但必须先在 057 登记；223 = 18 计划 §6.5 约定的引导完成标记落点'
        '（owner = 引导实现计划，不得被其他功能占用）；224–225 = 系统兜底'
        '（外显工具、漫画源管理、通用机制开关）。阶段二预留，owner 见 057 登记表',
  ),
];

// ── 覆盖判据 / 反向查询（迁移与备份导入共用的唯一真相） ─────────────────────
//
// 18 计划 §6.3 步骤 2.1/2.4：反向查旧索引、以及「包内到底有没有这一项」的判据
// 都必须以本文件的四张表为唯一来源。导入、journal 与后续任何兼容路径只允许
// 调用下面的函数，不得在别处写第二份反向逻辑或长度比较。

/// 新布局索引 [newIndex] 承载的**旧布局索引**；没有旧值来源返回 `null`。
///
/// * 前缀 0..94：恒等返回自身（冻结区不经过映射表）；
/// * 重排区：查 [kNewToOldSettingsSlot]；
/// * 预留槽（含 109 / 222 两个「空占位转正」）：`null` —— 它们业务上是预留位，
///   反查表里的 109→177 / 222→167 只为与正向表严格互逆，**不得**当成旧值来源；
/// * 版本槽 226 与越界索引：`null`（版本章不是设置值，也没有旧来源）。
///
/// 计划 §6.3 步骤 2.1 要求本函数只允许以本表为唯一来源：导入覆盖判据
/// （[settingsPackageCoversNewSlot]）与后续 journal 旧家族映射都复用它。
int? oldIndexOfNewSettingSlot(int newIndex) {
  if (newIndex < 0 || newIndex >= kSettingsLayoutVersionSlot) return null;
  if (newIndex < kSettingsLayoutPrefixLength) return newIndex;
  if (isSettingsLayoutReservedSlot(newIndex)) return null;
  return kNewToOldSettingsSlot[newIndex];
}

/// [newIndex] 是否落在 14 段的**预留区**（[kSettingsLayoutReservedRanges]）。
///
/// 预留槽默认值恒为 `''`、尚未绑定语义：任何「包内是否真有该项」的判据都必须
/// 返回 false，否则会把预留位当成可导入设置，也会让包的默认空串覆盖将来占用值。
/// 109 / 222 虽然出现在 [kNewToOldSettingsSlot]（与正向表互逆），但业务上属于
/// 预留区，这里同样返回 `true`。
bool isSettingsLayoutReservedSlot(int newIndex) {
  for (final range in kSettingsLayoutReservedRanges) {
    if (newIndex >= range.startSlot && newIndex <= range.endSlot) return true;
  }
  return false;
}

/// 导入包是否「真的包含」新布局索引 [newIndex] 这一项。
///
/// ## 判据只用「原始包长度 + 索引查表」
///
/// **为什么不能用 `mapped.length`**：旧包（95 / 177 / 179 / 181 / 185 等历史长度）
/// 生成新布局取值视图后一律被补成 227 项，`mapped.length > newIndex` 会恒真——
/// 白名单高号槽会被默认值覆盖本机、短包保护也会全部失效（审查 M3）。原始长度
/// 才保留「包里到底有没有这一项」的语义；取值走新布局视图 `mapped[newIndex]`。
/// **两者严格分开，任何「包内是否包含」的判断都不得看视图长度。**
///
/// ## 规则
/// * 前缀 0..94（冻结区）：任何布局都索引恒等 → `importedRawLen > newIndex`；
/// * 预留槽（[isSettingsLayoutReservedSlot]）与版本槽 226：`false`（没有可导入
///   语义，默认值恒为 `''`）；
/// * 旧布局（≤185 / 186 引导标记盘 / `isFinalNewLayout: false` 的 `'a1'` 过渡包）：
///   [newIndex] 经反向表找旧索引；没有旧来源（新布局新增槽）→ `false`；否则
///   `importedRawLen > 旧索引`（例如新 108 对应旧 172，181 项包 → `181 > 172`）；
/// * 最终新布局包（227 + `'1'`）：`importedRawLen > newIndex`。注意是 `>` 不是
///   `>=`：227 项包里 226 是版本槽，最后一个设置槽是 225。
///
/// [isFinalNewLayout] 省略时按长度推断（`importedRawLen >= 227` 视为最终新布局）。
/// **`'a1'` 过渡包长度同样是 227、但值仍在旧索引位置，调用方必须显式传 `false`**，
/// 否则新布局新增的预留槽会被误判成「包内已有」。
///
/// 187..226 不是任何已知历史布局能产生的长度（调用方应先拒绝该包）；这里与
/// 其它无法证明的输入一样防御性返回 `false`，绝不猜覆盖关系。
bool settingsPackageCoversNewSlot(
  int newIndex,
  int importedRawLen, {
  bool? isFinalNewLayout,
}) {
  if (newIndex < 0 || newIndex >= kSettingsLayoutVersionSlot) return false;
  if (newIndex < kSettingsLayoutPrefixLength) return importedRawLen > newIndex;
  if (isSettingsLayoutReservedSlot(newIndex)) return false;

  final finalNew = isFinalNewLayout ?? importedRawLen >= kSettingsSlotCount;
  if (finalNew) {
    return importedRawLen >= kSettingsSlotCount && importedRawLen > newIndex;
  }
  // 旧布局 / 186 / 'a1'：只认识 ≤186 与 227 两个长度；187..226 防御性拒绝。
  if (importedRawLen > kSettingsLegacyWithGuideMarkerLength &&
      importedRawLen != kSettingsSlotCount) {
    return false;
  }
  final oldIndex = oldIndexOfNewSettingSlot(newIndex);
  return oldIndex != null && importedRawLen > oldIndex;
}