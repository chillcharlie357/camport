import 'package:flutter/material.dart';

import '../../data/local/gallery_preferences.dart';
import 'gallery_controller.dart';

extension on GalleryTimeOrder {
  String get label => this == GalleryTimeOrder.newestFirst ? '最新优先' : '最早优先';
}

class GalleryDateControls extends StatelessWidget {
  const GalleryDateControls({required this.controller, super.key});
  final GalleryController controller;

  @override
  Widget build(BuildContext context) {
    final date = GalleryDateFilter(key: controller.selectedDate, count: 0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.calendar_today_outlined, size: 17),
            label: Text(date.label),
            onPressed: controller.loadError != null || controller.isLoading
                ? null
                : () => showModalBottomSheet<void>(
                    context: context,
                    showDragHandle: true,
                    isScrollControlled: true,
                    useSafeArea: true,
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .9,
                      maxWidth: 520,
                    ),
                    builder: (_) => _DateSheet(controller: controller),
                  ),
          ),
          PopupMenuButton<GalleryTimeOrder>(
            tooltip: '拍摄时间',
            onSelected: controller.setTimeOrder,
            itemBuilder: (_) => [
              for (final order in GalleryTimeOrder.values)
                CheckedPopupMenuItem(
                  value: order,
                  checked: order == controller.timeOrder,
                  child: Text('拍摄时间 · ${order.label}'),
                ),
            ],
            child: SizedBox(
              height: 48,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.sort, size: 20),
                  const SizedBox(width: 6),
                  Text(controller.timeOrder.label),
                  const Icon(Icons.arrow_drop_down),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DateSheet extends StatefulWidget {
  const _DateSheet({required this.controller});
  final GalleryController controller;

  @override
  State<_DateSheet> createState() => _DateSheetState();
}

class _DateSheetState extends State<_DateSheet> {
  late String? _selected = widget.controller.selectedDate;
  late String? _month = _selected == null || _selected == 'unknown'
      ? null
      : _selected!.substring(0, 7);

  void _apply(String? key) {
    widget.controller.selectDate(key);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final counts = {for (final f in controller.dateFilters) f.key: f.count};
      // Skip empty months, including gaps between misconfigured camera years.
      final months = {
        for (final date in counts.keys)
          if (date != null && date != 'unknown') date.substring(0, 7),
      }.toList();
      final index = months.indexOf(_month ?? '');
      final current = index < 0 ? 0 : index;
      final selected = DateTime.tryParse(_selected ?? '');
      final label = selected == null
          ? (_selected == null ? '全部日期' : '未知日期')
          : '${selected.month} 月 ${selected.day} 日';
      final count = counts[_selected] ?? 0;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择拍摄日期',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  TextButton(
                    onPressed: () => _apply(null),
                    child: const Text('清除'),
                  ),
                ],
              ),
              Text(
                controller.scanStatus,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (months.isNotEmpty) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      tooltip: '上个月',
                      onPressed: current + 1 < months.length
                          ? () => setState(() => _month = months[current + 1])
                          : null,
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(
                      '${months[current].substring(0, 4)}年${int.parse(months[current].substring(5))}月',
                    ),
                    IconButton(
                      tooltip: '下个月',
                      onPressed: current > 0
                          ? () => setState(() => _month = months[current - 1])
                          : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
                _calendar(months[current], counts),
              ],
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                children: [
                  ChoiceChip(
                    label: const Text('全部日期'),
                    selected: _selected == null,
                    onSelected: (_) => setState(() => _selected = null),
                  ),
                  if (counts.containsKey('unknown'))
                    ChoiceChip(
                      label: const Text('未知日期'),
                      selected: _selected == 'unknown',
                      onSelected: (_) => setState(() => _selected = 'unknown'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: count == 0 && _selected != null
                    ? null
                    : () => _apply(_selected),
                child: Text(
                  '查看 $label · ${controller.hasMore || controller.isLoading ? '已扫描' : '共'} $count 个文件',
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _calendar(String month, Map<String?, int> counts) {
    final start = DateTime.parse('$month-01T00:00:00Z');
    final offset = start.weekday - DateTime.monday;
    final days = DateUtils.getDaysInMonth(start.year, start.month);
    return Table(
      children: [
        TableRow(
          children: [
            for (final day in '一二三四五六日'.split('')) Center(child: Text(day)),
          ],
        ),
        for (var i = 1 - offset; i <= days; i += 7)
          TableRow(
            children: [
              for (var day = i; day < i + 7; day++)
                if (day < 1 || day > days)
                  const SizedBox.shrink()
                else
                  _day(month, day, counts),
            ],
          ),
      ],
    );
  }

  Widget _day(String month, int day, Map<String?, int> counts) {
    final key = '$month-${day.toString().padLeft(2, '0')}';
    final count = counts[key];
    return Semantics(
      selected: key == _selected,
      label: count == null ? null : '$key · $count 个文件',
      child: TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          backgroundColor: key == _selected
              ? Theme.of(context).colorScheme.primaryContainer
              : null,
        ),
        onPressed: count == null ? null : () => setState(() => _selected = key),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$day'),
            if (count != null) const Icon(Icons.circle, size: 5),
          ],
        ),
      ),
    );
  }
}
