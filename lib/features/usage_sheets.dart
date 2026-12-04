library;

/// Usage sheets (SSOT): the cycle picker and the all-time breakdown.
///
/// The picker is a month grid, not a list of ranges — the ledger is
/// monthly, so choosing a cycle should feel like choosing a month in a
/// calendar. The all-time sheet leads with the number people came for
/// (total), then the download/upload split, then the monthly ledger.
import 'package:flutter/material.dart';

import '../core/data_plan.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';
import '../core/usage_history.dart';
import '../core/zte_utils.dart' as zu;

// ── Cycle picker ─────────────────────────────────────────────────────

/// Show the calendar-style cycle picker. Returns the selected index
/// (0 = live cycle, 1..n = past[n-1]) or null when dismissed.
Future<int?> showCyclePicker(
  BuildContext context, {
  required CycleUsage? live,
  required List<CycleUsage> past,
  required int selected,
}) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (_) => _CyclePickerSheet(
      live: live,
      past: past,
      selected: selected,
    ),
  );
}

/// 'Oct 1 to 20' within one month, 'Sep 28 to Oct 27' across months.
/// A single observed day collapses to one date ('Nov 3').
String _rangeLabel(DateTime a, DateTime b) {
  if (a.year == b.year && a.month == b.month && a.day == b.day) {
    return shortDate(a);
  }
  if (a.year == b.year && a.month == b.month) {
    return '${monthAbbr(a)} ${a.day} to ${b.day}';
  }
  return '${shortDate(a)} to ${shortDate(b)}';
}

class _CyclePickerSheet extends StatelessWidget {
  final CycleUsage? live;
  final List<CycleUsage> past;
  final int selected;

  const _CyclePickerSheet({
    required this.live,
    required this.past,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        decoration: BoxDecoration(
          color: c.surfaceLifted,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          border: Border.all(color: c.borderSubtle),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: c.textMuted.withAlpha(70),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: c.accent.withAlpha(24),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: c.accent.withAlpha(70)),
                    ),
                    child: Icon(
                      Icons.calendar_month_outlined,
                      size: 19,
                      color: c.accentText,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Usage history',
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Pick a cycle to inspect',
                          style: TextStyle(
                            color: c.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close, size: 20, color: c.textMuted),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (live != null) ...[
                      _eyebrow(c, 'CURRENT CYCLE'),
                      const SizedBox(height: 8),
                      _LiveCycleTile(
                        cycle: live!,
                        selected: selected == 0,
                        onTap: () => Navigator.of(context).pop(0),
                      ),
                      const SizedBox(height: 20),
                    ],
                    if (past.isNotEmpty) ...[
                      _eyebrow(
                        c,
                        'ARCHIVED · ${past.length} '
                        'MONTH${past.length == 1 ? '' : 'S'}',
                      ),
                      const SizedBox(height: 8),
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: EdgeInsets.zero,
                        itemCount: past.length,
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisExtent: 104,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                        ),
                        itemBuilder: (context, i) {
                          final cycle = past[i];
                          return _MonthTile(
                            cycle: cycle,
                            selected: selected == i + 1,
                            onTap: () => Navigator.of(context).pop(i + 1),
                          );
                        },
                      ),
                    ],
                    if (live == null && past.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'No cycles recorded yet — the ledger fills as the '
                          'poller samples the modem.',
                          style: TextStyle(
                            color: c.textMuted,
                            fontSize: 12.5,
                            height: 1.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _eyebrow(ZteColors c, String text) => Text(
        text,
        style: TextStyle(
          color: c.textMuted,
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.4,
        ),
      );
}

class _LiveCycleTile extends StatelessWidget {
  final CycleUsage cycle;
  final bool selected;
  final VoidCallback onTap;

  const _LiveCycleTile({
    required this.cycle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              c.accent.withAlpha(selected ? 40 : 22),
              c.accent.withAlpha(6),
            ],
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? c.accent.withAlpha(140) : c.borderSubtle,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        _rangeLabel(cycle.startedAt, cycle.lastAt),
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _LivePill(color: c.live),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${zu.formatDataVolume(cycle.usedMb)} used · '
                    '${cycle.daysObserved} day'
                    '${cycle.daysObserved == 1 ? '' : 's'} observed',
                    style: TextStyle(color: c.textMuted, fontSize: 11.5),
                  ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle, size: 20, color: c.accentText)
            else
              Icon(Icons.chevron_right, size: 20, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _LivePill extends StatelessWidget {
  final Color color;
  const _LivePill({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(28),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            'LIVE',
            style: TextStyle(
              color: color,
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

class _MonthTile extends StatelessWidget {
  final CycleUsage cycle;
  final bool selected;
  final VoidCallback onTap;

  const _MonthTile({
    required this.cycle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final parts = cycle.label.split(' ');
    final month = parts.isNotEmpty ? parts.first : cycle.label;
    final year = parts.length > 1 ? parts.last : '';
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.fromLTRB(13, 12, 13, 10),
        decoration: BoxDecoration(
          color: selected ? c.accent.withAlpha(30) : c.chip,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? c.accent.withAlpha(130) : c.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    month.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? c.accentText : c.textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle, size: 16, color: c.accentText)
                else
                  Text(
                    year,
                    style: TextStyle(color: c.textMuted, fontSize: 10),
                  ),
              ],
            ),
            const Spacer(),
            Text(
              zu.formatDataVolume(cycle.usedMb),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _rangeLabel(cycle.startedAt, cycle.lastAt),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.textMuted, fontSize: 10.5),
            ),
          ],
        ),
      ),
    );
  }
}

// ── All-time breakdown ───────────────────────────────────────────────

/// Show the all-time breakdown sheet.
Future<void> showAllTimeSheet(
  BuildContext context, {
  required UsageHistory usage,
  required DataPlanState? plan,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (_) => _AllTimeSheet(usage: usage, plan: plan),
  );
}

class _AllTimeSheet extends StatelessWidget {
  final UsageHistory usage;
  final DataPlanState? plan;

  const _AllTimeSheet({required this.usage, required this.plan});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final past = usage.past;
    final live = usage.current;
    final months = UsageHistory.byMonth(past);

    // One row per calendar month; the live cycle joins its own month.
    final byMonth = <String, ({String label, String sub, double mb, bool live})>{
      for (final m in months)
        m.id: (label: m.label, sub: 'archived', mb: m.usedMb, live: false),
    };
    if (live != null) {
      final key = UsageHistory.monthKey(live.startedAt);
      final existing = byMonth[key];
      byMonth[key] = (
        label: live.label,
        sub: existing == null ? 'this cycle · to date' : 'to date',
        mb: (existing?.mb ?? 0) + live.usedMb,
        live: true,
      );
    }
    final rows = byMonth.values.toList()
      ..sort((a, b) => b.label.compareTo(a.label));
    final maxMb = rows.fold<double>(1.0, (m, r) => r.mb > m ? r.mb : m);

    final archivedMb = past.fold<double>(0, (a, cy) => a + cy.usedMb);
    final allTime = archivedMb + (live?.usedMb ?? 0);
    final downMb = past.fold<double>(0, (a, cy) => a + cy.rxMb) +
        (live?.rxMb ?? 0);
    final upMb = past.fold<double>(0, (a, cy) => a + cy.txMb) +
        (live?.txMb ?? 0);
    final sideMb = downMb + upMb;

    ({String label, double mb})? biggest;
    if (rows.isNotEmpty) {
      final b = rows.reduce((a, b) => a.mb >= b.mb ? a : b);
      biggest = (label: b.label, mb: b.mb);
    }
    final spent = plan?.totalSpent ?? 0;
    final double? unitRate = plan != null &&
            plan!.priceNaira != null &&
            plan!.quotaMb > 0
        ? plan!.priceNaira! / plan!.quotaMb
        : null;
    final avgMb = months.isEmpty ? allTime : archivedMb / months.length;

    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        decoration: BoxDecoration(
          color: c.surfaceLifted,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          border: Border.all(color: c.borderSubtle),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: c.textMuted.withAlpha(70),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 2),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: c.accent.withAlpha(24),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: c.accent.withAlpha(70)),
                    ),
                    child: Icon(
                      Icons.all_inclusive,
                      size: 19,
                      color: c.accentText,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'All time',
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Every megabyte this app has seen',
                          style: TextStyle(
                            color: c.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close, size: 20, color: c.textMuted),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // The number people came for.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        zu.formatDataVolume(allTime),
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 46,
                          height: 1.0,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${rows.length} month${rows.length == 1 ? '' : 's'} '
                      'on record',
                      style: TextStyle(color: c.textMuted, fontSize: 11.5),
                    ),
                    const SizedBox(height: 18),

                    // Download vs upload — the split that matters for
                    // "where did my data go", not cycle vs archive.
                    Row(
                      children: [
                        Expanded(
                          child: _SideStat(
                            icon: Icons.south,
                            label: 'Downloaded',
                            value: zu.formatDataVolume(downMb),
                            color: c.live,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _SideStat(
                            icon: Icons.north,
                            label: 'Uploaded',
                            value: zu.formatDataVolume(upMb),
                            color: c.accent,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: SizedBox(
                        height: 8,
                        child: Row(
                          children: [
                            if (downMb > 0)
                              Flexible(
                                flex: (downMb * 1000).round().clamp(1, 1000000),
                                child: Container(color: c.live),
                              ),
                            if (upMb > 0)
                              Flexible(
                                flex: (upMb * 1000).round().clamp(1, 1000000),
                                child: Container(color: c.accent),
                              ),
                            if (sideMb <= 0)
                              const Flexible(
                                child: ColoredBox(color: Colors.transparent),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          sideMb > 0
                              ? '${(downMb / sideMb * 100).round()}% down · '
                                  '${(upMb / sideMb * 100).round()}% up'
                              : 'No traffic recorded yet',
                          style: TextStyle(color: c.textMuted, fontSize: 10.5),
                        ),
                        Text(
                          'down + up',
                          style: TextStyle(
                            color: c.textMuted.withAlpha(150),
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // Three quiet facts, no icon-in-a-box.
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: c.borderSubtle),
                          bottom: BorderSide(color: c.borderSubtle),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _Fact(
                              value: '${rows.length}',
                              label: 'months',
                            ),
                          ),
                          _vline(c),
                          Expanded(
                            child: _Fact(
                              value: zu.formatDataVolume(avgMb),
                              label: 'Monthly average',
                            ),
                          ),
                          _vline(c),
                          Expanded(
                            child: _Fact(
                              value: biggest == null
                                  ? '—'
                                  : zu.formatDataVolume(biggest.mb),
                              label: biggest == null
                                  ? 'Biggest'
                                  : 'Biggest · ${biggest.label}',
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (spent > 0 || unitRate != null) ...[
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          if (spent > 0)
                            Expanded(
                              child: _Fact(
                                value: formatNaira(spent),
                                label: 'Spent on bundles',
                              ),
                            ),
                          if (spent > 0 && unitRate != null) _vline(c),
                          if (unitRate != null)
                            Expanded(
                              child: _Fact(
                                value: '≈${formatNaira(allTime * unitRate)}',
                                label: 'Est. lifetime cost',
                                right: true,
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (rows.isNotEmpty) ...[
                      const SizedBox(height: 22),
                      Text(
                        'BY MONTH',
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2,
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final r in rows)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: _MonthBar(
                            row: r,
                            maxMb: maxMb,
                            unitRate: unitRate,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _vline(ZteColors c) => Container(
        width: 1,
        height: 30,
        color: c.borderSubtle,
      );
}

class _SideStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _SideStat({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
            Text(
              value,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(color: c.textMuted, fontSize: 10.5)),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  final String value;
  final String label;
  final bool right;

  const _Fact({
    required this.value,
    required this.label,
    this.right = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Column(
      crossAxisAlignment:
          right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment:
              right ? Alignment.centerRight : Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            textAlign: right ? TextAlign.right : TextAlign.left,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: right ? TextAlign.right : TextAlign.left,
          style: TextStyle(color: c.textMuted, fontSize: 10.5),
        ),
      ],
    );
  }
}

class _MonthBar extends StatelessWidget {
  final ({String label, String sub, double mb, bool live}) row;
  final double maxMb;
  final double? unitRate;

  const _MonthBar({
    required this.row,
    required this.maxMb,
    required this.unitRate,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final color = row.live ? c.live : c.accent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    row.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    row.sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.textMuted, fontSize: 10.5),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  zu.formatDataVolume(row.mb),
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (unitRate != null)
                  Text(
                    '≈${formatNaira(row.mb * unitRate!)}',
                    style: TextStyle(
                      color: c.textMuted,
                      fontSize: 10,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        ShareBar(
          fraction: row.mb / maxMb,
          color: color.withAlpha(170),
          height: 5,
        ),
      ],
    );
  }
}
