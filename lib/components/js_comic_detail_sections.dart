import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// JS 源详情页的可复用区块（纯展示，不认识 `JsComicDetail`）。
///
/// 为什么单独成文件而不是塞进 `pages/online_comic/js_comic_page.dart`：
///
/// 1. 页面文件还要承载适配器（`BaseOnlineComicPage` 的若干钩子实现）与阅读数据
///    （`JsReadingData`），再塞进七八个区块会重新长成一个 900 行的 `build()`；
/// 2. 这些区块的输入全是**普通值**（`List<String>` / `int?` / 回调），没有一处
///    引用 JS 源的模型，将来内置源切到通用页时可以直接复用——
///    「通用优先」不是靠目录位置保证的，是靠「不 import 具体模型」保证的；
/// 3. 纯展示组件可以被 widget 测试直接实例化，不必起一个 JS 引擎。
///
/// 这里所有组件都遵守同一条降级约定：**输入为空就整块返回 `SizedBox.shrink()`**，
/// 不渲染空容器、不显示「未知」「暂无」。调用方因此可以无条件把它们放进树里，
/// 只在真的「什么都不显示」时才需要判断——避免「字段为 null 时留一个空行」这类
/// 常见缺陷。

// ============================================================
// 数字格式化
// ============================================================

/// 把统计数字缩写成「万」制显示（12345 → 1.2万），一万以下原样输出。
///
/// 与 `BaseOnlineComicPage._formatNumber` 保持同一口径：两处如果不一致，
/// 同一个点赞数在信息行和操作栏会显示成两个样子。
///
/// 注意这里**不做**四舍五入到整数：1.2万 比 12345 更易读，但用户要看精确值。
/// 调用方应把精确值放进 [JsInfoStat.tooltip]，长按/悬停可查。
String formatJsCount(int value) {
  if (value < 0) return '0';
  if (value < 10000) return '$value';
  final wan = value / 10000;
  // 100万以上只保留整数位（123.4万 太长，且这个量级精确到 0.1 万也无意义）。
  if (wan >= 100) return '${wan.round()}万';
  return '${wan.toStringAsFixed(1)}万';
}

// ============================================================
// 信息统计行
// ============================================================

/// 信息区里的一项统计（图标 + 显示文字 + 精确值）。
///
/// 名字带 `Js` 前缀是因为它是 JS 源页面这一层的数据载体；字段本身与源无关，
/// 真正通用的排版由 `OnlineComicStat`（在 `online_comic_page_components.dart`）
/// 承担。这里保留一层是因为页面需要 `hasTooltip`（显示值被缩写时才有精确值），
/// 而那个判断放在页面里会散落。
class JsInfoStat {
  const JsInfoStat({
    required this.icon,
    required this.value,
    this.displayText,
    this.unit,
  });

  final IconData icon;

  /// 精确数值；< 0 或调用方判断为「没有」时不应构造本对象。
  final int value;

  /// 覆盖默认的 `formatJsCount(value)` 显示（如页数显示成「12 页」）。
  final String? displayText;

  /// 单位后缀（如「页」）：拼在缩写数字之后。
  final String? unit;

  String get text {
    final base = displayText ?? formatJsCount(value);
    final suffix = unit;
    return suffix == null || suffix.isEmpty ? base : '$base $suffix';
  }

  /// 显示值是否被缩写过——只有被缩写时才值得展示精确值。
  bool get abbreviated => displayText == null && value >= 10000;

  /// 精确值字符串（供 Tooltip）；没有被缩写时返回 null。
  String? get exactText => abbreviated ? '$value' : null;
}

// ============================================================
// 作者 / 更新时间行
// ============================================================

/// 「作者」「更新于」这行元信息。
///
/// 布局决策（为什么这样排）：
/// - **一行两个 `Flexible`**，而不是 `Row` 里塞定宽：作者名可能很长（日文原名 +
///   罗马音），更新时间短。用 `flex` 比例 3:2 让作者占更多宽度，超长时省略号；
/// - **图标 14dp + `bodySmall`**：这是「次要识别信息」，比标题弱、比统计行强，
///   字号跟统计行走同一档，避免页面上出现四五种字号；
/// - 两项都为 null 时整块不渲染（返回 `SizedBox.shrink()`），调用方不必判断。
class JsUploaderRow extends StatelessWidget {
  const JsUploaderRow({super.key, this.uploader, this.updateTime});

  /// 作者 / 上传者。空串与 null 都视为「没有」。
  final String? uploader;

  /// 更新时间。源里的原文（可能是 `2024-01-02` 也可能是 `3 天前`），
  /// 这里不做解析——解析错的日期比不解析更糟。
  final String? updateTime;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final author = uploader?.trim() ?? '';
    final time = updateTime?.trim() ?? '';
    if (author.isEmpty && time.isEmpty) return const SizedBox.shrink();
    final style =
        textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant);
    return Row(
      children: [
        if (author.isNotEmpty)
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Icon(Icons.person_outline,
                    size: 14, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    author,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        if (author.isNotEmpty && time.isNotEmpty) const SizedBox(width: 12),
        if (time.isNotEmpty)
          Flexible(
            flex: 2,
            child: Row(
              children: [
                Icon(Icons.update,
                    size: 14, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    time,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// ============================================================
// 标签分组区（分组标签 + 平铺标签兜底）
// ============================================================

/// 分组标签区：每个分类一行（分类名 chip + 该类的标签 chip）。
///
/// 与 `OnlineComicTagsSection` 的区别只有两处，都是 JS 源的真实需要：
///
/// 1. **分类名为空时不渲染分类 chip**。venera 的平铺形态
///    （`tags: ['a','b']`）被 `jsDetailFromMap` 归一到「分组名为空串」的一条，
///    照抄通用组件会在标签前面出现一个空白 chip；
/// 2. **分类 chip 可以自己也是可点的**（`categoryIsTag`）——部分源把 categories
///    塞进 tags 的第一个分组，此时那串「分类名」其实就是标签值。
///
/// 除此之外视觉规格与通用组件一致（同一套调色板轮换、同一套 chip 尺寸）。
///
/// 点击标签 → [onTagTap]（页面决定是否跳搜索）；长按 → 复制显示值。
/// 「搜索不可用」由页面回调决定（JS 源可能没实现 `search.load`），
/// 本组件不判断能力，只看回调是否为空。
class JsTagsSection extends StatelessWidget {
  const JsTagsSection({
    super.key,
    required this.tags,
    required this.onTagTap,
    this.categoryIsTag = false,
  });

  /// 分类名 → 标签列表。空 Map / 组全空 → 整块不渲染。
  final Map<String, List<String>> tags;

  /// 标签点击回调；null 表示该源没有搜索能力（此时标签只可长按复制）。
  final void Function(String tag, String category)? onTagTap;

  /// 分类名本身是否是一个可搜的标签值（见类注释第 2 条）。
  final bool categoryIsTag;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final entries = <MapEntry<String, List<String>>>[
      for (final entry in tags.entries)
        if (entry.value.isNotEmpty) entry,
    ];
    if (entries.isEmpty) return const SizedBox.shrink();

    // 分类标题的轮换配色：与通用标签区同一套色板，颜色只用来「区分分组」，
    // 不承载语义（所以不按内容挑色，避免用户误以为颜色有含义）。
    final palette = <Color>[
      colorScheme.primaryContainer,
      colorScheme.tertiaryContainer,
      colorScheme.secondaryContainer,
      colorScheme.errorContainer,
      colorScheme.surfaceContainerHighest,
    ];
    final onPalette = <Color>[
      colorScheme.onPrimaryContainer,
      colorScheme.onTertiaryContainer,
      colorScheme.onSecondaryContainer,
      colorScheme.onErrorContainer,
      colorScheme.onSurfaceVariant,
    ];

    Widget chip(String label, {required bool isCategory, required int index}) =>
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: isCategory
                ? palette[index % palette.length]
                : colorScheme.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            style: textTheme.labelSmall?.copyWith(
              color: isCategory
                  ? onPalette[index % onPalette.length]
                  : colorScheme.primary,
            ),
          ),
        );

    Future<void> copy(BuildContext context, String text) async {
      await Clipboard.setData(ClipboardData(text: text));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, entry) in entries.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                // 分类名：只有非空才画。空分类名是「平铺标签」的容器，
                // 画出来就是一个没有任何信息的空色块。
                if (entry.key.trim().isNotEmpty)
                  categoryIsTag
                      ? InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: onTagTap == null
                              ? null
                              : () => onTagTap!(entry.key, entry.key),
                          child: chip(entry.key,
                              isCategory: true, index: index),
                        )
                      : chip(entry.key, isCategory: true, index: index),
                for (final tag in entry.value)
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: onTagTap == null
                        ? null
                        : () => onTagTap!(tag, entry.key),
                    onLongPress: () => copy(context, tag),
                    child: chip(tag, isCategory: false, index: index),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

// ============================================================
// 继续阅读
// ============================================================

/// 「继续阅读第 N 话」快捷条。
///
/// 为什么单独做一条横幅而不是把「阅读」按钮改成「继续阅读」：底部主按钮的语义
/// 必须是稳定的（用户肌肉记忆点它 = 从头开始），而「上次读到哪」是**附加信息**。
/// 把它做成标题行下方的一条窄横幅，既能少点一次进入阅读器，又不会让主按钮
/// 的含义随进度漂移。
class JsContinueReadingBar extends StatelessWidget {
  const JsContinueReadingBar({
    super.key,
    required this.episodeNumber,
    required this.episodeName,
    required this.onTap,
  });

  /// 1-based 章节序号（与阅读器一致）。
  final int episodeNumber;

  /// 该章节的显示名；空 → 只显示「第 N 话」。
  final String episodeName;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final name = episodeName.trim();
    final label = name.isEmpty ? '第 $episodeNumber 话' : name;
    return Material(
      color: colorScheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.play_arrow_rounded,
                  size: 20, color: colorScheme.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '继续阅读：$label',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge
                      ?.copyWith(color: colorScheme.onSecondaryContainer),
                ),
              ),
              Icon(Icons.chevron_right,
                  size: 20, color: colorScheme.onSecondaryContainer),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// 空区块占位（调试安全网）
// ============================================================

/// 区块分隔线 + 标题的组合，供页面拼装时复用（视觉顺序：空行 → 线 → 标题）。
///
/// 抽出来是为了「各个区块之间的留白与分隔线完全一致」——这是详情页观感统一
/// 的主要来源，各区块自己加 `SizedBox(height: 16)` 迟早会参差。
class JsSectionHeader extends StatelessWidget {
  const JsSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(child: Text(title, style: textTheme.titleSmall)),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}
