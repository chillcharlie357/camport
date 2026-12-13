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
            onPressed: controller.loadError != null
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
                    builder: (_) => ListenableBuilder(
                      listenable: controller,
                      builder: (context, _) => _DateSheet(
                        controller: controller,
                        counts: {
                          for (final filter in controller.dateFilters)
                            filter.key: filter.count,
                        },
                      ),
                    ),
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
  const _DateSheet({required this.controller, required this.counts});
  final GalleryController controller;
  final Map<String?, int> counts;

  @override
  State<_DateSheet> createState() => _DateSheetState();
}

class _DateSheetState extends State<_DateSheet> {
  static const _monthCount = 10000 * 12;
  static const _dayHeight = 48.0;

  late String? _selected = widget.controller.selectedDate;
  late DateTime _month = _initialMonth();
  late final PageController _pager = PageController(initialPage: _page);

  int get _page => _month.year * 12 + _month.month - 1;

  DateTime _initialMonth() {
    final selected = _selected;
    final key = selected == null || selected == 'unknown'
        ? widget.counts.keys.whereType<String>().firstOrNull
        : selected;
    if (key != null && key != 'unknown') {
      return DateTime.parse('${key.substring(0, 7)}-01T00:00:00Z');
    }
    final now = DateTime.now();
    return DateTime.utc(now.year, now.month);
  }

  DateTime _monthAt(int page) => DateTime.utc(page ~/ 12, page % 12 + 1);

  void _turnPage(int delta) {
    _pager.animateToPage(
      _page + delta,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  Future<void> _chooseYear() async {
    final year = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择年份'),
        content: SizedBox(
          width: 320,
          height: 280,
          child: YearPicker(
            firstDate: _monthAt(0),
            lastDate: _monthAt(_monthCount - 1),
            selectedDate: _month,
            onChanged: (date) => Navigator.pop(context, date.year),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && year != null) {
      _pager.jumpToPage(year * 12 + _month.month - 1);
    }
  }

  void _apply() {
    widget.controller.selectDate(_selected);
    Navigator.pop(context);
  }

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final counts = widget.counts;
    final count = counts[_selected] ?? 0;
    final label = switch (_selected) {
      null => '全部日期',
      'unknown' => '未知日期',
      final key => _dateLabel(key),
    };
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                Expanded(
                  child: Text(
                    '选择拍摄日期',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _selected = null),
                  child: const Text('清除'),
                ),
              ],
            ),
            Text(
              controller.scanStatus,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  tooltip: '上个月',
                  onPressed: _page == 0 ? null : () => _turnPage(-1),
                  icon: const Icon(Icons.chevron_left),
                ),
                Flexible(
                  child: Tooltip(
                    message: '选择年份',
                    child: TextButton.icon(
                      onPressed: _chooseYear,
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.arrow_drop_down),
                      label: Text('${_month.year}年${_month.month}月'),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '下个月',
                  onPressed: _page == _monthCount - 1
                      ? null
                      : () => _turnPage(1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  for (final day in '一二三四五六日'.split(''))
                    Expanded(child: Center(child: Text(day))),
                ],
              ),
            ),
            SizedBox(
              height: 6 * _dayHeight,
              child: PageView.builder(
                controller: _pager,
                itemCount: _monthCount,
                onPageChanged: (page) =>
                    setState(() => _month = _monthAt(page)),
                itemBuilder: (context, page) => _calendar(_monthAt(page)),
              ),
            ),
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
              onPressed: _selected != null && count == 0 ? null : _apply,
              child: Text(
                '查看 $label · ${controller.hasMore || controller.isLoading ? '已扫描' : '共'} $count 个文件',
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _dateLabel(String key) {
    final date = DateTime.parse('${key}T00:00:00Z');
    final year = date.year == _month.year ? '' : '${date.year} 年 ';
    return '$year${date.month} 月 ${date.day} 日';
  }

  Widget _calendar(DateTime month) {
    final offset = month.weekday - DateTime.monday;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final prefix = month.toIso8601String().substring(0, 7);
    return Table(
      children: [
        for (var firstDay = 1 - offset; firstDay <= days; firstDay += 7)
          TableRow(
            children: [
              for (var day = firstDay; day < firstDay + 7; day++)
                if (day < 1 || day > days)
                  const SizedBox.shrink()
                else
                  _day(prefix, day),
            ],
          ),
      ],
    );
  }

  Widget _day(String month, int day) {
    final key = '$month-${day.toString().padLeft(2, '0')}';
    final count = widget.counts[key];
    return Semantics(
      selected: key == _selected,
      label: count == null ? null : '$key · $count 个文件',
      child: SizedBox(
        height: _dayHeight,
        child: TextButton(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(5),
            ),
            backgroundColor: key == _selected
                ? Theme.of(context).colorScheme.primaryContainer
                : null,
          ),
          onPressed: count == null
              ? null
              : () => setState(() => _selected = key),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: FittedBox(fit: BoxFit.scaleDown, child: Text('$day')),
              ),
              if (count != null) const Icon(Icons.circle, size: 5),
            ],
          ),
        ),
      ),
    );
  }
}
