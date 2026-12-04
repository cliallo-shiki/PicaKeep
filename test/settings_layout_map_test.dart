/// 18 计划**阶段二（收尾）**：设置槽位新布局**真映射**的静态校验。
///
/// ## 本文件校验什么（对应计划 §6.3 步骤 2.1 / 验收 A1）
///
/// 1. 正向表 [kOldToNewSettingsSlot]：90 项、旧索引 95..184 逐项覆盖、值落在
///    95..222 且互不重复、不占用版本槽 226；
/// 2. 反向表 [kNewToOldSettingsSlot]：与正向表**严格互逆**（每个正向 pair
///    在反向表可逆，键集 = 值集），前缀 / 预留 / 226 不出现；
/// 3. 前缀 0..94 冻结：映射表不含 <95 的值，前缀不经过映射表（不参与重排）；
/// 4. 14 段区划表：首尾相接覆盖 95..225；活槽合计 88、预留合计 43、
///    88 + 43 = 131；每段活槽区收到的映射落点数 = 活槽数；
/// 5. 43 个预留槽登记：14 段各一段连续预留区、无重叠、贴段尾、与段表算术一致，
///    且只有原 167/177 空占位的落点（新 222/109）落在预留区；
/// 6. 语义抽查（不靠数字直觉）：标签族 / 漫画源派生槽 / 阅读器图像组 / 封面
///    动效组 / 95、96 原位 / 167、177 转预留，逐项按语义名断言；
/// 7. `base.dart` 默认数组：231 项、226 为 `''`、43 个预留位为 `''`、
///    扩展槽 227..230 取默认值，并按映射
///    抽样验证「值随语义搬到新位置、旧位置不再保留旧值」；57 计划把布局从 227
///    扩到 231（版本章 `'2'`，扩展段 227..230）：14 段与 90 条映射不变，
///    只追加扩展段与升章；`'a1'`/`'1'` 仅作为历史章保留（供迁移模块识别升级）。
///
/// ## 来源与维护
///
/// 期望值来源：`.tmp-research/slots-03-分区方案.md` §2（区划）、§3（正向映射）、
/// §3.1（反向对照）、§5（预留登记）。改动映射 / 段表 / 预留 / 默认数组后必须
/// 同批更新本文件；正反表互逆与段算术会拦下漏改。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:picakeep/base.dart';
import 'package:picakeep/foundation/settings_layout_map.dart';

/// 旧索引升序记录每项「旧索引 → 新索引」的期望值（仅用于可读性断言）。
///
/// 注意：这里从 [kOldToNewSettingsSlot] 取下标语义（下标 = 旧索引 - 95），
/// 本函数本身不复制映射真相。
int _newSlotOf(int oldIndex) => kOldToNewSettingsSlot[oldIndex - 95];

/// 14 段各自预留区展开后的全部槽位集合（测试内派生，不做第二份真相）。
Set<int> _allReservedSlots() {
  final slots = <int>{};
  for (final range in kSettingsLayoutReservedRanges) {
    for (var slot = range.startSlot; slot <= range.endSlot; slot++) {
      slots.add(slot);
    }
  }
  return slots;
}

void main() {
  group('正向映射表 kOldToNewSettingsSlot（设计稿 §3）', () {
    test('① 90 项，旧 95..184 逐项覆盖，值全部落在 95..222 且无重复', () {
      expect(kOldToNewSettingsSlot, hasLength(90));

      // 下标 = 旧索引 - 95；90 项即旧 95..184 每项恰好一次（无缺号由长度保证，
      // 具体落点由下面的值域 / 唯一性 / 语义抽查共同校验）。
      final values = kOldToNewSettingsSlot.toSet();
      expect(values, hasLength(90), reason: '90 个新索引必须互不重复');

      for (var i = 0; i < kOldToNewSettingsSlot.length; i++) {
        final newIndex = kOldToNewSettingsSlot[i];
        expect(newIndex, greaterThanOrEqualTo(95),
            reason: '旧 ${95 + i} 的落点不得进入前缀 0..94');
        expect(newIndex, lessThanOrEqualTo(222),
            reason: '现有槽只落在 95..222；223..225 是预留、226 是版本槽');
        expect(newIndex, lessThan(kSettingsSlotCount), reason: '旧 ${95 + i} 越界');
        expect(newIndex, isNot(kSettingsLayoutVersionSlot),
            reason: '版本槽 226 不得被任何旧槽占用');
      }
    });
  });

  group('反向表 kNewToOldSettingsSlot（设计稿 §3.1）', () {
    test('② 与正向表严格互逆：键集 = 正向值集，值集 = 旧 95..184', () {
      expect(kNewToOldSettingsSlot, hasLength(90));

      for (var i = 0; i < kOldToNewSettingsSlot.length; i++) {
        final oldIndex = 95 + i;
        final newIndex = kOldToNewSettingsSlot[i];
        expect(kNewToOldSettingsSlot[newIndex], oldIndex,
            reason: '正向 $oldIndex→$newIndex 必须可在反向表逆回');
      }

      expect(kNewToOldSettingsSlot.keys.toSet(),
          kOldToNewSettingsSlot.toSet(),
          reason: '反向表的键集必须正好等于正向表的落点集合');
      expect(
        kNewToOldSettingsSlot.values.toSet(),
        {for (var oldIndex = 95; oldIndex < 185; oldIndex++) oldIndex},
        reason: '反向表的值集必须正好覆盖旧重排区 95..184',
      );
    });

    test('③ 前缀 0..94 / 非落点预留槽 / 版本槽 226 不在反向表中', () {
      for (var prefixSlot = 0; prefixSlot < 95; prefixSlot++) {
        expect(kNewToOldSettingsSlot.containsKey(prefixSlot), isFalse,
            reason: '前缀 $prefixSlot 冻结、不经过映射表');
      }
      expect(kNewToOldSettingsSlot.containsKey(kSettingsLayoutVersionSlot),
          isFalse,
          reason: '版本槽 226 没有旧值来源');
      expect(kNewToOldSettingsSlot.keys.every((slot) => slot >= 95), isTrue,
          reason: '反向表不得出现 <95 的新索引');

      // 43 个预留槽里，只有原 167/177 两个空占位的落点（109/222）为了与正向表
      // 严格互逆而保留；其余预留槽不可能是任何旧槽的落点。
      final reserved = _allReservedSlots();
      final reservedKeys =
          kNewToOldSettingsSlot.keys.where(reserved.contains).toSet();
      expect(reservedKeys, {109, 222},
          reason: '预留区只有 167/177 空占位落点可反查（互逆需要）');
    });
  });

  group('14 段区划表（设计稿 §2）', () {
    test('④ 首尾相接覆盖 95..225；活 88 + 预留 43 = 131', () {
      expect(kSettingsLayoutSegments, hasLength(14));

      var activeTotal = 0;
      var reservedTotal = 0;
      var nextStart = 95;
      var placeholderLanded = 0;

      for (final segment in kSettingsLayoutSegments) {
        expect(segment.startSlot, nextStart,
            reason: '14 段必须按新索引升序首尾相接');
        expect(segment.endSlot, greaterThanOrEqualTo(segment.startSlot));
        expect(segment.length, segment.activeSlots + segment.reservedSlots,
            reason: '${segment.name}：段长必须 = 活槽 + 预留');
        expect(segment.activeEndSlot, segment.startSlot + segment.activeSlots - 1,
            reason: '${segment.name}：在用槽区必须从段首连续排满');
        expect(segment.reservedStartSlot, segment.activeEndSlot + 1,
            reason: '${segment.name}：预留区必须紧跟在用槽区');
        expect(segment.reservedStartSlot,
            segment.endSlot - segment.reservedSlots + 1,
            reason: '${segment.name}：预留区必须贴段尾');

        final landed = kOldToNewSettingsSlot
            .where((newIndex) =>
                newIndex >= segment.startSlot && newIndex <= segment.endSlot)
            .toList();
        final landedInActive = landed
            .where((newIndex) => newIndex <= segment.activeEndSlot)
            .toList();
        expect(landedInActive, hasLength(segment.activeSlots),
            reason: '${segment.name} 在用槽区应正好收到 ${segment.activeSlots} 个旧槽');

        final landedInReserved = landed
            .where((newIndex) => newIndex >= segment.reservedStartSlot)
            .toList();
        for (final newIndex in landedInReserved) {
          expect(const {109, 222}, contains(newIndex),
              reason: '预留区不得承载在用旧槽（仅 167/177 空占位落点例外）');
        }
        placeholderLanded += landedInReserved.length;

        activeTotal += segment.activeSlots;
        reservedTotal += segment.reservedSlots;
        nextStart = segment.endSlot + 1;
      }

      expect(nextStart, kSettingsLayoutVersionSlot,
          reason: '14 段必须正好覆盖 95..225，版本槽 226 不属于任何段');
      expect(activeTotal, 88,
          reason: '活槽合计 88 = 90 旧槽 - 167/177 两个空占位'
              '（95/96 索引未变，仍计入第 1 段在用槽）');
      expect(reservedTotal, 43, reason: '预留合计 43 = 新增 41 + 原占位转正 2');
      expect(activeTotal + reservedTotal, 131,
          reason: '131 = 95..225 的槽数（226 - 95）');
      expect(placeholderLanded, 2,
          reason: '167/177 两个空占位分别落在 222/109 的预留区');

      // 每段覆盖的映射落点合集必须正好是全部 90 个落点（没有落点在段外）。
      final allLanded = <int>{};
      for (final segment in kSettingsLayoutSegments) {
        allLanded.addAll(kOldToNewSettingsSlot.where((newIndex) =>
            newIndex >= segment.startSlot && newIndex <= segment.endSlot));
      }
      expect(allLanded, kOldToNewSettingsSlot.toSet(),
          reason: '90 个落点必须全部落在 14 段范围内');
    });
  });

  group('43 个预留槽登记（设计稿 §5）', () {
    test('⑤ 14 段各一段连续预留区：贴段尾、无重叠、合计 43、默认全空', () {
      expect(kSettingsLayoutReservedRanges, hasLength(14));
      expect(
        kSettingsLayoutReservedRanges.map((range) => range.segmentName).toSet(),
        kSettingsLayoutSegments.map((segment) => segment.name).toSet(),
        reason: '每段必须恰有一条预留登记，模块名与段表一致',
      );

      final slots = _allReservedSlots();
      expect(slots, hasLength(43), reason: '预留区不得重叠，合计必须 43 槽');
      expect(slots.contains(kSettingsLayoutVersionSlot), isFalse,
          reason: '版本槽 226 不属于任何模块预留');

      var slotCount = 0;
      for (final range in kSettingsLayoutReservedRanges) {
        expect(range.startSlot, greaterThanOrEqualTo(95));
        expect(range.endSlot, lessThanOrEqualTo(225));
        expect(range.startSlot, lessThanOrEqualTo(range.endSlot));
        expect(range.ownerNote, contains('057 登记表'),
            reason: '${range.segmentName} 预留必须注明 owner 见 057 登记表');

        final segment = kSettingsLayoutSegments
            .firstWhere((segment) => segment.name == range.segmentName);
        expect(range.startSlot, segment.reservedStartSlot,
            reason: '${range.segmentName} 预留区必须紧跟该段在用槽区');
        expect(range.endSlot, segment.endSlot,
            reason: '${range.segmentName} 预留区必须贴段尾');
        expect(range.slotCount, segment.reservedSlots,
            reason: '${range.segmentName} 预留槽数必须与段表一致');
        slotCount += range.slotCount;
      }
      expect(slotCount, 43);

      // 预留槽 = （95..225）∩ 映射落点之外的槽 ∪ {109, 222}（原 167/177 空占位）。
      final allMappingSlots = kOldToNewSettingsSlot.toSet();
      final expectedPureNewReserved = {
        for (var slot = 95; slot <= 225; slot++)
          if (!allMappingSlots.contains(slot)) slot,
      };
      expect(expectedPureNewReserved, hasLength(41));
      expect(slots, expectedPureNewReserved.union({109, 222}));
      expect(allMappingSlots.intersection(slots), {109, 222},
          reason: '映射落点与预留区只允许在原 167/177 两个空占位上相交');

      final defaults = Appdata.defaultSettingsValues;
      for (final slot in slots) {
        expect(defaults[slot], '',
            reason: '预留槽 $slot 默认值必须为空哨兵（'' 表示已登记、允许占用）');
      }
    });
  });

  group('语义抽查（不按数字直觉）', () {
    test('⑥ 标签族 / 派生组 / 原位槽 / 空占位转预留逐项断言', () {
      // 标签族（旧 132/136/137/180 → 新 180..183；受保护三槽 = 180/182/183）。
      expect(_newSlotOf(132), 180, reason: '旧 132 AI 提示词模板（受保护）→ 新 180');
      expect(_newSlotOf(136), 181, reason: '旧 136 长期标签开关 → 新 181');
      expect(_newSlotOf(137), 182, reason: '旧 137 初始化标记（受保护）→ 新 182');
      expect(_newSlotOf(180), 183, reason: '旧 180 迁移版本（受保护）→ 新 183');
      expect(
        [for (final oldIndex in [132, 136, 137, 180]) _newSlotOf(oldIndex)],
        [180, 181, 182, 183],
        reason: '标签族四槽必须连续且保持族内相对顺序',
      );

      // 漫画源派生槽单迁（legacy 63/67/68/77/82 在前缀原地不动）。
      expect(_newSlotOf(171), 221, reason: '旧 171 漫画源管理派生槽 → 新 221');
      expect(kNewToOldSettingsSlot[221], 171);

      // 阅读器图像组（旧 159/160/165 → 新 128/129/130，连续且相对顺序不变）。
      expect([for (final oldIndex in [159, 160, 165]) _newSlotOf(oldIndex)],
          [128, 129, 130],
          reason: '阅读器图像组必须连续（128/129 为 legacy 输入、130 为派生槽）');
      expect(
        [for (final oldIndex in [159, 160, 165]) kNewToOldSettingsSlot[_newSlotOf(oldIndex)]!],
        [159, 160, 165],
      );

      // 封面动效组（旧 181..184 → 新 200..203，连续升序）。
      expect([for (final oldIndex in [181, 182, 183, 184]) _newSlotOf(oldIndex)],
          [200, 201, 202, 203],
          reason: '封面动效四槽必须连续');

      // 95/96 原位：索引不变（仍属第 1 段在用槽）。
      expect(_newSlotOf(95), 95, reason: '旧 95 本地详情推荐模式保持新 95');
      expect(_newSlotOf(96), 96, reason: '旧 96 无文件也按下载数据库显示保持新 96');

      // 167/177 两个空占位转模块预留（值仍是空串）。
      expect(_newSlotOf(167), 222, reason: '旧 167 空占位转其他/系统段预留 222');
      expect(_newSlotOf(177), 109, reason: '旧 177 空占位转下载与迁移段预留 109');
    });
  });

  group('默认数组按映射搬值（base.dart）', () {
    test('⑦ 231 项、版本槽为空、预留位为空、扩展槽取默认值、值随语义搬到新索引', () {
      final defaults = Appdata.defaultSettingsValues;
      expect(defaults, hasLength(kSettingsSlotCount));
      expect(defaults[kSettingsLayoutVersionSlot], '',
          reason: '默认数组 226 必须是空哨兵；写成当前章会让旧盘在补齐时被静默盖章');
      expect(defaults[95], '0', reason: '旧 95 保持新 95');
      expect(defaults[96], '0', reason: '旧 96 保持新 96');
      // 57 计划扩展槽 227..230：默认值就是拍板值，且 209 预留仍为空。
      expect(defaults[227], '0', reason: '227 计数行显示默认关');
      expect(defaults[228], '0', reason: '228 单条文案显示默认关');
      expect(defaults[229], '2000', reason: '229 完成停留默认 2000ms');
      expect(defaults[230], '0', reason: '230 位置偏移默认 0dp');
      expect(defaults[209], '', reason: '209 仍是外观与卡片段预留，不得被占用');

      // 抽样 14 项：新索引的默认值必须等于旧布局下对应旧索引的默认值。
      // 记录形式 (旧索引, 新索引, 期望默认值)，同时验证映射落点与搬值结果。
      const samples = <({int oldIndex, int newIndex, String expected})>[
        (oldIndex: 101, newIndex: 97, expected: '0'), // 安卓 Root 浏览模式
        (oldIndex: 108, newIndex: 112, expected: '[]'), // 压缩包默认密码列表
        (oldIndex: 100, newIndex: 213, expected: '9527'), // 服务端后台端口
        (oldIndex: 159, newIndex: 128, expected: '0'), // 漫画阅读高清模式（legacy）
        (oldIndex: 160, newIndex: 129, expected: '1'), // 插画/图集高清模式（legacy）
        (oldIndex: 165, newIndex: 130, expected: ''), // 阅读器图像管线（派生槽）
        (oldIndex: 132, newIndex: 180, expected: '[]'), // AI 提示词模板（受保护）
        (oldIndex: 137, newIndex: 182, expected: '0'), // 初始化标记（受保护）
        (oldIndex: 180, newIndex: 183, expected: '0'), // 标签迁移版本（受保护）
        (oldIndex: 171, newIndex: 221, expected: ''), // 漫画源管理派生槽
        (oldIndex: 167, newIndex: 222, expected: ''), // 空占位转预留
        (oldIndex: 177, newIndex: 109, expected: ''), // 空占位转预留
        (oldIndex: 181, newIndex: 200, expected: '1'), // 封面动效总开关
        (oldIndex: 184, newIndex: 203, expected: '25'), // 分段弹簧手感
        (oldIndex: 106, newIndex: 219,
            expected: '["service_info","local_files","app_capabilities","trash"]'),
      ];
      for (final sample in samples) {
        expect(_newSlotOf(sample.oldIndex), sample.newIndex,
            reason: '旧 ${sample.oldIndex} 应映射到新 ${sample.newIndex}');
        expect(defaults[sample.newIndex], sample.expected,
            reason: '新 ${sample.newIndex} 的默认值应来自旧 ${sample.oldIndex}');
      }

      // 旧位置不再保留旧值（证明是「搬值」而不是阶段一的原位布局）：
      // * 132：旧模板 '[]' 已搬到 180，132 现在是阅读器预留 '';
      // * 159：旧漫画高清 '0' 已搬到 128，159 现在是 Pixiv 预留 '';
      // * 116：旧阅读宽度 '980' 已搬到 127，116 现在是压缩包预留 '';
      // * 100：旧端口 '9527' 已搬到 213，100 现在是「资源库页来源视图」'local'；
      // * 101：旧 Root 开关 '0' 已搬到 97，101 现在是「删除行为」'trash'；
      // * 181：旧封面开关 '1' 已搬到 200，181 现在是「长期标签开关」'0'。
      expect(defaults[132], '');
      expect(defaults[159], '');
      expect(defaults[116], '');
      expect(defaults[100], 'local');
      expect(defaults[101], 'trash');
      expect(defaults[181], '0');
    });
  });

  group('扩展段（57 计划：226 版本槽之后的 227..230）', () {
    test('⑨ 恰好 1 段：操作队列通知 227..230，4 活 + 0 预留', () {
      expect(kSettingsLayoutExtensionSegments, hasLength(1));
      final segment = kSettingsLayoutExtensionSegments.single;
      expect(segment.name, '操作队列通知');
      expect(segment.startSlot, 227);
      expect(segment.endSlot, 230);
      expect(segment.activeSlots, 4);
      expect(segment.reservedSlots, 0);
      expect(segment.length, 4);
      expect(segment.activeEndSlot, 230,
          reason: '4 个扩展槽全部在用，活槽区结束于 230');
      expect(segment.reservedStartSlot, 231,
          reason: '无预留段：reservedStartSlot = endSlot + 1，仅用于算术');
      // 扩展段必须紧随版本槽、且不得与 14 段重叠。
      expect(segment.startSlot, kSettingsLayoutVersionSlot + 1,
          reason: '扩展段从版本槽 226 的下一位 227 开始');
      expect(segment.endSlot, kSettingsSlotCount - 1,
          reason: '扩展段结尾 = 总长 231 - 1');
      for (final core in kSettingsLayoutSegments) {
        expect(segment.startSlot > core.endSlot, isTrue,
            reason: '扩展段不得与 14 段 ${core.name} 重叠');
      }
      // 扩展槽没有旧值来源，也不能被当成预留区。
      for (var slot = 227; slot <= 230; slot++) {
        expect(oldIndexOfNewSettingSlot(slot), isNull,
            reason: '扩展槽 $slot 是 57 计划新增，没有旧索引来源');
        expect(isSettingsLayoutReservedSlot(slot), isFalse,
            reason: '扩展槽 $slot 是正式在用槽，不属于任何预留区');
      }
    });
  });

  group('覆盖判据（旧 227 包 vs 新 231 包）', () {
    test('⑩ 旧 227 包对扩展槽 false；231 新包对扩展槽 true；226/209 恒 false',
        () {
      // 旧最终包（227+'1'）：covers 只认 ≤186 与 227 两个旧长度；扩展槽没有旧
      // 索引来源 → false（导入时保本机）。
      for (var slot = 227; slot <= 230; slot++) {
        expect(
          settingsPackageCoversNewSlot(slot, 227, isFinalNewLayout: false),
          isFalse,
          reason: '旧 227 最终包不得覆盖扩展槽 $slot',
        );
      }
      // 当前新包（231+'2'）：rawLen 231 > 槽索引 → true。
      for (var slot = 227; slot <= 230; slot++) {
        expect(
          settingsPackageCoversNewSlot(slot, kSettingsSlotCount,
              isFinalNewLayout: true),
          isTrue,
          reason: '231 新包可以覆盖扩展槽 $slot',
        );
      }
      // 版本槽 226 与 209 预留恒 false（任何包都不覆盖）。
      expect(
          settingsPackageCoversNewSlot(
              kSettingsLayoutVersionSlot, kSettingsSlotCount),
          isFalse);
      expect(settingsPackageCoversNewSlot(209, 231), isFalse);
      expect(settingsPackageCoversNewSlot(227, 186, isFinalNewLayout: false),
          isFalse,
          reason: '旧布局包（≤186）不得覆盖扩展槽');
      // 旧 227 包对「有旧索引来源」的活槽仍按旧语义覆盖（不得整包跳过）。
      expect(
          settingsPackageCoversNewSlot(108, 227, isFinalNewLayout: false),
          isTrue,
          reason: '新 108 来自旧 172，227 项旧包仍有该旧槽');
      expect(
          settingsPackageCoversNewSlot(95, 227, isFinalNewLayout: false), isTrue,
          reason: '前缀 0..94 任何旧包都恒等覆盖');
      // 228..230 不是已知布局长度，防御性 false。
      for (final badLen in <int>[187, 226, 228, 229, 230]) {
        expect(settingsPackageCoversNewSlot(108, badLen), isFalse,
            reason: '未知长度 $badLen 不得判为覆盖');
      }
    });
  });

  group('布局常量（57 计划：231 / 226 / "2"）', () {
    test('⑧ 231 槽 / 版本槽固定 226 / 当前章 "2" / 历史章 "1" 与 "a1"', () {
      expect(kSettingsSlotCount, 231);
      expect(kSettingsLayoutVersionSlot, 226);
      // 57 计划：当前章 = '2'；'1' 是 18 计划旧最终章（必须升级）；'a1' 是
      // 阶段一历史过渡章。
      expect(kCurrentSettingsLayoutVersion, kSettingsLayoutVersionV2);
      expect(kCurrentSettingsLayoutVersion, '2');
      expect(kSettingsLayoutVersionV1, '1');
      expect(kSettingsLayoutVersionV2, '2');
      expect(kSettingsLayoutPreviousSlotCount, 227);
      expect(kSettingsLayoutVersionIdentity, 'a1');
      expect(kCurrentSettingsLayoutVersion,
          isNot(kSettingsLayoutVersionIdentity),
          reason: '当前章与过渡章必须可区分：同值会让阶段二误把 a1 盘当最终布局跳过');
      expect(kCurrentSettingsLayoutVersion, isNot(kSettingsLayoutVersionV1),
          reason: '当前章必须与旧最终章可区分，否则 227 旧盘会被当当前布局跳过');
      // 槽位结构：前缀 95 + 重排区 131 + 版本槽 1 + 扩展段 4 = 231。
      expect(kSettingsLayoutPrefixLength, 95);
      expect(kSettingsLayoutVersionSlot - kSettingsLayoutPrefixLength, 131);
      expect(kSettingsSlotCount - kSettingsLayoutVersionSlot - 1, 4);
    });
  });
}