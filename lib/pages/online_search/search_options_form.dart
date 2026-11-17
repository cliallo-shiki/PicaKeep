import 'package:flutter/material.dart';
import 'package:picakeep/comic_source/comic_source.dart';
import 'package:picakeep/foundation/eh_site_filter_preference.dart';
import 'package:picakeep/network/eh_network/eh_brief_models.dart';

/// Shared by preparation and committed-result dialogs. All edits produce a
/// new draft, and nothing writes the global defaults.
class SearchOptionsForm extends StatelessWidget {
  const SearchOptionsForm(
      {super.key,
      required this.data,
      required this.query,
      required this.onChanged});
  final SearchPageData data;
  final SearchQuery query;
  final ValueChanged<SearchQuery> onChanged;
  @override
  Widget build(BuildContext context) {
    final eh = query.ehFilters;
    void editEh(
            {int? mask,
            int? from,
            int? to,
            int? stars,
            bool? deleted,
            bool clearFrom = false,
            bool clearTo = false,
            bool clearStars = false}) =>
        onChanged(query.copyWith(
            ehFilters: EhSearchFilters(
                categoryMask: mask ?? eh.categoryMask,
                startPages: clearFrom ? null : from ?? eh.startPages,
                endPages: clearTo ? null : to ?? eh.endPages,
                minStars: clearStars ? null : stars ?? eh.minStars,
                expunged: deleted ?? eh.expunged)));
    Widget number(String label, int? value, void Function(String) changed) =>
        SizedBox(
            width: 156,
            child: TextFormField(
                key: ValueKey('${query.sourceKey}-$label'),
                initialValue: value?.toString() ?? '',
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: label),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                validator: (v) => v == null ||
                        v.isEmpty ||
                        (int.tryParse(v) != null && int.parse(v) >= 0)
                    ? null
                    : '请输入非负整数',
                onChanged: changed));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (data.searchOptions.isNotEmpty && !data.supportsEhFilters) ...[
        const Text('排序'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final o in data.searchOptions)
            ChoiceChip(
                label: Text(o.label),
                selected: query.option == o.value,
                onSelected: (_) => onChanged(query.copyWith(option: o.value)))
        ])
      ],
      if (data.supportsLanguage) ...[
        const SizedBox(height: 12),
        const Text('语言'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final l in SearchLanguage.values)
            ChoiceChip(
                label: Text(l.label),
                selected: query.language == l,
                onSelected: (_) => onChanged(query.copyWith(language: l)))
        ])
      ],
      if (data.supportsEhFilters) ...[
        const SizedBox(height: 12),
        const Text('分类（选中包含）'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in EhGalleryCategory.values)
            FilterChip(
                label: Text(c.label),
                selected: eh.categoryMask & (1 << c.bit) != 0,
                onSelected: (selected) => editEh(
                    mask: selected
                        ? eh.categoryMask | (1 << c.bit)
                        : eh.categoryMask & ~(1 << c.bit)))
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 16, runSpacing: 8, children: [
          number('最少页数', eh.startPages,
              (v) => editEh(from: int.tryParse(v) ?? -1, clearFrom: v.isEmpty)),
          number('最多页数', eh.endPages,
              (v) => editEh(to: int.tryParse(v) ?? -1, clearTo: v.isEmpty))
        ]),
        const SizedBox(height: 8),
        const Text('最低评分'),
        Wrap(spacing: 8, children: [
          ChoiceChip(
              label: const Text('不限'),
              selected: eh.minStars == null,
              onSelected: (_) => editEh(clearStars: true)),
          for (var i = 0; i <= 5; i++)
            ChoiceChip(
                label: Text('$i'),
                selected: eh.minStars == i,
                onSelected: (_) => editEh(stars: i))
        ]),
        CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('包含已删除画廊'),
            value: eh.expunged,
            onChanged: (v) => editEh(deleted: v)),
        // 只改草稿；持久化在提交点（结果页确认 / 首页发起搜索）统一写入，
        // 因此这里取消对话框天然回滚，不写任何全局状态。
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('忽略站点过滤器'),
            subtitle: const Text(ehSiteFilterBypassDescription),
            value: query.bypassSiteFilters,
            onChanged: (v) =>
                onChanged(query.copyWith(bypassSiteFilters: v))),
        if (eh.validationError != null)
          Text(eh.validationError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error))
      ],
    ]);
  }
}
