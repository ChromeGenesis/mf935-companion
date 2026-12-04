library;

/// Monthly data-usage ledger (SSOT): turns the firmware's cumulative
/// monthly counters (`monthly_rx_bytes` + `monthly_tx_bytes`) into a
/// history that survives billing-month rollovers and app restarts.
///
/// The modem resets its counter to zero when the carrier's month rolls
/// over (or the counter is reset manually); before this ledger existed,
/// that reset erased the only copy of the month's usage. Here every
/// poll samples the counter, a counter DROP beyond a small tolerance is
/// read as "the cycle closed", and the closed cycle is archived with
/// its peak — the best estimate of what the month really used, even if
/// the app never saw the exact final second. Pure records + a thin
/// SharedPreferences store, same shape as `speed_history.dart`.
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import 'zte_utils.dart' as zu;

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// 'Sep 28' — short locale-independent date for captions.
String shortDate(DateTime d) => '${_months[d.month - 1]} ${d.day}';

/// 'Oct' — three-letter month for range labels.
String monthAbbr(DateTime d) => _months[d.month - 1];

/// First day of [d]'s calendar month — the billing-window anchor. The
/// carrier counter is monthly, so the live cycle spans its calendar
/// month even before any sample exists.
DateTime monthStart(DateTime d) => DateTime(d.year, d.month);

DateTime monthEnd(DateTime d) =>
    DateTime(d.year, d.month, UsageHistory.daysInMonth(d));

/// One observed billing cycle. [usedMb] is the peak cumulative total
/// seen (counters only grow within a cycle, so the peak is the month's
/// usage); [daily] maps `yyyy-MM-dd` to the last cumulative value seen
/// on that day, from which per-day deltas are derived.
class CycleUsage {
  final String id;

  /// First sample of this cycle. Only the real cycle start when
  /// [startKnown] — otherwise the app joined mid-cycle and [startedAt]
  /// is merely when tracking began.
  final DateTime startedAt;
  final DateTime lastAt;
  final double usedMb;
  final double rxMb;
  final double txMb;
  final Map<String, double> daily;

  /// True when we witnessed the counter reset that opened this cycle,
  /// so `startedAt` is the real first day (the first day's cumulative
  /// value is then attributable to that day).
  final bool startKnown;

  const CycleUsage({
    required this.id,
    required this.startedAt,
    required this.lastAt,
    required this.usedMb,
    required this.rxMb,
    required this.txMb,
    required this.daily,
    required this.startKnown,
  });

  /// The router's counter is cumulative for the CALENDAR month, so a
  /// cycle's window is that month — not the day the app happened to
  /// start watching after a counter reset.
  CycleUsage atMonthStart() {
    final parts = id.split('-');
    if (parts.length != 2) return this;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return this;
    final start = DateTime(y, m);
    if (startedAt == start) return this;
    return CycleUsage(
      id: id,
      startedAt: start,
      lastAt: lastAt,
      usedMb: usedMb,
      rxMb: rxMb,
      txMb: txMb,
      daily: daily,
      startKnown: startKnown,
    );
  }

  /// 'Oct 2026' from the `yyyy-MM` id. A mid-month counter reset gets a
  /// `-rN` segment suffix so it can never collide with the month's own
  /// id; it reads 'Nov 2026 · reset 2' instead of a second 'Nov 2026'.
  String get label {
    var base = id;
    int? segment;
    final suffixed = RegExp(r'^(.+)-r(\d+)$').firstMatch(id);
    if (suffixed != null) {
      base = suffixed.group(1)!;
      segment = int.tryParse(suffixed.group(2)!);
    }
    final parts = base.split('-');
    if (parts.length != 2) return id;
    final m = int.tryParse(parts[1]);
    if (m == null || m < 1 || m > 12) return id;
    final month = '${_months[m - 1]} ${parts[0]}';
    return segment == null ? month : '$month · reset $segment';
  }

  /// Days with at least one sample — the honest denominator for
  /// per-day averages (a calendar span would count days we slept
  /// through as usage days).
  int get daysObserved => math.max(1, daily.length);

  double get avgPerDayMb => usedMb / daysObserved;

  /// The burn rate the forecast actually uses. When the cycle start
  /// was witnessed, every day's delta is real and the plain average
  /// is honest. When the app joined mid-cycle, the first observed
  /// day carries pre-join usage in its cumulative, so it is excluded:
  /// trend = (used - firstDayCumulative) / (days - 1). Single-day,
  /// mid-cycle joins have no measurable trend and fall back to the
  /// plain average (the UI gates the forecast display until a second
  /// day lands — see [hasTrend]).
  double get trendPerDayMb {
    if (startKnown || daily.length <= 1) return avgPerDayMb;
    final keys = daily.keys.toList()..sort();
    final firstCum = daily[keys.first] ?? 0;
    final rest = math.max(0.0, usedMb - firstCum);
    return rest / (daily.length - 1);
  }

  /// True when a forecast is worth showing: a witnessed start, or at
  /// least two observed days to measure a trend from.
  bool get hasTrend => startKnown || daily.length >= 2;

  /// Rough end-of-month estimate: observed burn rate × calendar length
  /// of the month the cycle last reported in. Genuinely rough on day
  /// one (see [trendPerDayMb]) — the UI labels it as an estimate.
  double projectedMb() => trendPerDayMb * UsageHistory.daysInMonth(lastAt);

  /// Per-day usage derived from consecutive daily cumulatives. The
  /// first day's delta is only known when the cycle's start was
  /// witnessed ([startKnown]); otherwise it is 0 — attributing the
  /// pre-join total to one bar would be a lie.
  List<UsageDay> dailyDeltas() {
    final keys = daily.keys.toList()..sort();
    final out = <UsageDay>[];
    double? prev;
    for (final k in keys) {
      final cum = daily[k] ?? 0;
      final delta = prev == null
          ? (startKnown ? cum : 0.0)
          : math.max(0.0, cum - prev);
      prev = cum;
      out.add(UsageDay(day: DateTime.parse(k), mb: delta));
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'startedAt': startedAt.toIso8601String(),
    'lastAt': lastAt.toIso8601String(),
    'usedMb': usedMb,
    'rxMb': rxMb,
    'txMb': txMb,
    'daily': daily,
    'startKnown': startKnown,
  };

  factory CycleUsage.fromJson(Map<String, dynamic> j) => CycleUsage(
    id: '${j['id'] ?? ''}',
    startedAt:
        DateTime.tryParse('${j['startedAt']}') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    lastAt:
        DateTime.tryParse('${j['lastAt']}') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    usedMb: (j['usedMb'] as num?)?.toDouble() ?? 0,
    rxMb: (j['rxMb'] as num?)?.toDouble() ?? 0,
    txMb: (j['txMb'] as num?)?.toDouble() ?? 0,
    daily: (j['daily'] is Map)
        ? (j['daily'] as Map).map(
            (k, v) => MapEntry('$k', (v as num?)?.toDouble() ?? 0),
          )
        : {},
    startKnown: j['startKnown'] == true,
  );
}

/// One day's derived usage (see [CycleUsage.dailyDeltas]).
class UsageDay {
  final DateTime day;
  final double mb;
  const UsageDay({required this.day, required this.mb});
}

/// Ledger: the live cycle plus archived ones (newest first). All
/// mutations are pure — [record] returns a new instance, `identical`
/// result means "nothing changed, don't rewrite storage".
class UsageHistory {
  static const key = 'usage_history_v1';

  /// Immutable, one-time copy of the ledger as it existed when the
  /// fixed build first launched. Written once and NEVER touched again —
  /// even if the live ledger is later edited, the original bytes remain
  /// recoverable. Included in the app's backup export.
  static const safetyKey = 'usage_history_safety_v1';

  /// One-time marker for the "one record per calendar month" migration.
  static const monthlyMigrationKey = 'usage_monthly_v2';

  /// One-time marker for anchoring cycles to their calendar month.
  static const monthAnchorKey = 'usage_monthly_v3';

  /// One-time marker for restoring a month's daily series from the
  /// safety snapshot (the archived duplicates held the early days).
  static const dailyRestoreKey = 'usage_monthly_v4';

  /// Two years of monthly cycles is plenty; the records are tiny but
  /// the cap keeps a runaway `daily` map from growing forever.
  static const maxCycles = 24;

  /// Counter jitter tolerance: a dip within this margin is noise, not
  /// a reset (matches the poller's 1 MB rollover threshold).
  static const dropToleranceMb = 1.0;

  /// Kept per cycle: ~62 days covers even a doubled-up billing month.
  static const maxDaysPerCycle = 62;

  final CycleUsage? current;
  final List<CycleUsage> past;

  const UsageHistory({this.current, this.past = const []});

  const UsageHistory.empty() : current = null, past = const [];

  bool get hasData => current != null || past.isNotEmpty;

  /// Fold one counter sample in. [cumMb] is the firmware's monthly
  /// total (rx+tx), [rxMb]/[txMb] the individual sides. Callers must
  /// never fabricate a 0 for unreadable counters — an unparseable
  /// counter sampled as 0 would archive a healthy cycle as "rolled
  /// over" (see [parseMonthlyUsage]).
  UsageHistory record(
    double cumMb,
    double rxMb,
    double txMb,
    DateTime at, {
    double dropMb = dropToleranceMb,
  }) {
    if (cumMb.isNaN || cumMb.isInfinite || cumMb < 0) return this;
    final day = dayKey(at);
    final cur = current;
    if (cur == null) {
      return UsageHistory(
        current: CycleUsage(
          id: _cycleId(at),
          startedAt: at,
          lastAt: at,
          usedMb: cumMb,
          rxMb: rxMb,
          txMb: txMb,
          daily: {day: cumMb},
          startKnown: false,
        ),
        past: past,
      );
    }
    if (cumMb >= cur.usedMb - 0.05) {
      // Same cycle, grew (or held steady): refresh the day's
      // cumulative and raise the peaks. rx/tx peak independently —
      // their sum may briefly disagree with the total peak, which is
      // fine, they are separate facts.
      return UsageHistory(
        current: CycleUsage(
          id: cur.id,
          startedAt: cur.startedAt,
          lastAt: at,
          usedMb: math.max(cur.usedMb, cumMb),
          rxMb: math.max(cur.rxMb, rxMb),
          txMb: math.max(cur.txMb, txMb),
          daily: _withDay(cur.daily, day, cumMb),
          startKnown: cur.startKnown,
        ),
        past: past,
      );
    }
    if (cur.usedMb - cumMb <= dropMb) return this; // jitter, not a reset
    // A counter drop INSIDE the same calendar month is a bad read or a
    // manual reset, not a new month. The router's counter for that
    // month is the authoritative figure, so keep its peak and never
    // archive a duplicate of the same month. Only a real month
    // boundary closes the ledger cycle.
    if (monthKey(at) == monthKey(cur.startedAt)) return this;
    return UsageHistory(
      current: CycleUsage(
        id: _cycleId(at),
        startedAt: at,
        lastAt: at,
        usedMb: cumMb,
        rxMb: rxMb,
        txMb: txMb,
        daily: {day: cumMb},
        startKnown: true,
      ),
      past: [cur, ...past].take(maxCycles).toList(),
    );
  }

  /// Unique id for a cycle opened at [at]. A real monthly rollover
  /// keeps the plain `yyyy-MM` id; a mid-month counter reset gets a
  /// `-rN` suffix so no two cycles ever share an id (and therefore a
  /// display label).
  String _cycleId(DateTime at) {
    final base = monthKey(at);
    final ids = <String>{
      if (current != null) current!.id,
      ...past.map((c) => c.id),
    };
    var n = 1;
    while (ids.contains(n == 1 ? base : '$base-r$n')) {
      n++;
    }
    return n == 1 ? base : '$base-r$n';
  }

  Map<String, double> _withDay(Map<String, double> daily, String day, double cum) {
    final next = {...daily, day: cum};
    if (next.length <= maxDaysPerCycle) return next;
    final keys = next.keys.toList()..sort();
    for (final k in keys.take(next.length - maxDaysPerCycle)) {
      next.remove(k);
    }
    return next;
  }

  String encode() => jsonEncode({
    'current': current?.toJson(),
    'past': past.map((c) => c.toJson()).toList(),
  });

  /// Parse stored JSON. Never throws: a corrupt payload or a bad row
  /// degrades to "empty" instead of blocking launch.
  factory UsageHistory.decode(String? raw) {
    if (raw == null || raw.isEmpty) return const UsageHistory.empty();
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return const UsageHistory.empty();
      CycleUsage? current;
      final cj = j['current'];
      if (cj is Map) {
        try {
          current = CycleUsage.fromJson(Map<String, dynamic>.from(cj));
        } catch (_) {}
      }
      final past = <CycleUsage>[];
      if (j['past'] is List) {
        for (final e in (j['past'] as List)) {
          if (e is! Map) continue;
          try {
            past.add(CycleUsage.fromJson(Map<String, dynamic>.from(e)));
          } catch (_) {
            // One bad row must not kill the whole history.
          }
        }
      }
      return UsageHistory(
        current: current,
        past: past.take(maxCycles).toList(),
      );
    } catch (_) {
      return const UsageHistory.empty();
    }
  }

  static Future<UsageHistory> load() async {
    final prefs = await SharedPreferences.getInstance();
    return UsageHistory.decode(prefs.getString(key));
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, encode());
  }

  /// Write a one-time, byte-for-byte snapshot of the ledger as it was
  /// before this build touched anything. An existing snapshot is never
  /// overwritten, so calling this on every launch is safe.
  static Future<bool> ensureSafetySnapshot() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(safetyKey)) return false;
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return false;
    await prefs.setString(safetyKey, raw);
    return true;
  }

  /// One-time migration to honest per-month records. The router's
  /// monthly counter for the LIVE month already holds that month's
  /// usage, so archived duplicates of the live month are redundant.
  /// Older months keep the highest counter seen for them — never a
  /// sum of reads that were really the same cumulative counter.
  UsageHistory consolidateMonths() {
    final live = current;
    final liveMonth = live != null ? monthKey(live.startedAt) : null;
    final kept = <String, CycleUsage>{};
    for (final c in past) {
      final key = monthKey(c.startedAt);
      if (key == liveMonth) continue; // the live counter already holds it
      final prev = kept[key];
      if (prev == null || c.usedMb > prev.usedMb) kept[key] = c;
    }
    final keys = kept.keys.toList()..sort();
    return UsageHistory(
      current: live,
      past: [for (final k in keys.reversed) kept[k]!],
    );
  }

  /// Run [consolidateMonths] once, after the safety snapshot exists.
  /// The original bytes stay in [safetyKey] no matter what.
  static Future<bool> ensureMonthlyRecords() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(monthlyMigrationKey)) return false;
    final raw = prefs.getString(key);
    if (raw != null && raw.isNotEmpty) {
      await UsageHistory.decode(raw).consolidateMonths().save();
    }
    await prefs.setBool(monthlyMigrationKey, true);
    return true;
  }

  /// Anchor every cycle to the first of its calendar month, so the
  /// visible range is 'Nov 1 to 30' rather than a reset-day artifact.
  static Future<bool> ensureMonthAnchors() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(monthAnchorKey)) return false;
    final raw = prefs.getString(key);
    if (raw != null && raw.isNotEmpty) {
      final h = UsageHistory.decode(raw);
      final next = UsageHistory(
        current: h.current?.atMonthStart(),
        past: h.past.map((c) => c.atMonthStart()).toList(),
      );
      await next.save();
    }
    await prefs.setBool(monthAnchorKey, true);
    return true;
  }

  /// Restore each month's daily series from the original safety
  /// snapshot. The duplicated mid-month archives held the early days;
  /// dropping them left the chart starting on the reset day. Totals
  /// are untouched — only the day-by-day cumulative is rebuilt, with
  /// the largest reading kept for each day (a cumulative counter never
  /// goes down).
  static Future<bool> ensureMonthDaily() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(dailyRestoreKey)) return false;
    final originalRaw = prefs.getString(safetyKey);
    final liveRaw = prefs.getString(key);
    if (originalRaw == null ||
        originalRaw.isEmpty ||
        liveRaw == null ||
        liveRaw.isEmpty) {
      await prefs.setBool(dailyRestoreKey, true);
      return false;
    }
    final original = UsageHistory.decode(originalRaw);
    final sources = <CycleUsage>[
      if (original.current != null) original.current!,
      ...original.past,
    ];
    final live = UsageHistory.decode(liveRaw);

    CycleUsage rebuild(CycleUsage c) {
      final month = monthKey(c.startedAt);
      final daily = <String, double>{};
      void fold(CycleUsage s) {
        if (monthKey(s.startedAt) != month) return;
        for (final e in s.daily.entries) {
          final prev = daily[e.key];
          if (prev == null || e.value > prev) daily[e.key] = e.value;
        }
      }

      for (final s in sources) {
        fold(s);
      }
      fold(c); // the live ledger wins where it has newer readings
      if (daily.length > maxDaysPerCycle) {
        final days = daily.keys.toList()..sort();
        for (final d in days.take(daily.length - maxDaysPerCycle)) {
          daily.remove(d);
        }
      }
      return CycleUsage(
        id: c.id,
        startedAt: c.startedAt,
        lastAt: c.lastAt,
        usedMb: c.usedMb,
        rxMb: c.rxMb,
        txMb: c.txMb,
        daily: daily,
        startKnown: c.startKnown,
      );
    }

    final next = UsageHistory(
      current: live.current == null ? null : rebuild(live.current!),
      past: live.past.map(rebuild).toList(),
    );
    await next.save();
    await prefs.setBool(dailyRestoreKey, true);
    return true;
  }

  /// Collapse raw cycles into one record per calendar month, oldest
  /// first. A counter reset inside a month creates several raw cycles;
  /// this is the view people actually want — one row per month with the
  /// parts summed. Pure: stored records are never rewritten.
  static List<CycleUsage> byMonth(List<CycleUsage> cycles) {
    if (cycles.isEmpty) return const [];
    final groups = <String, List<CycleUsage>>{};
    for (final c in cycles) {
      groups.putIfAbsent(monthKey(c.startedAt), () => <CycleUsage>[]).add(c);
    }
    final keys = groups.keys.toList()..sort();
    final out = <CycleUsage>[];
    for (final key in keys) {
      final parts = groups[key]!..sort(
        (a, b) => a.startedAt.compareTo(b.startedAt),
      );
      final daily = <String, double>{};
      var offset = 0.0;
      for (final p in parts) {
        for (final e in p.daily.entries) {
          daily[e.key] = offset + e.value;
        }
        offset += p.usedMb;
      }
      if (daily.length > maxDaysPerCycle) {
        final days = daily.keys.toList()..sort();
        for (final d in days.take(daily.length - maxDaysPerCycle)) {
          daily.remove(d);
        }
      }
      var end = parts.first.lastAt;
      for (final p in parts) {
        if (p.lastAt.isAfter(end)) end = p.lastAt;
      }
      out.add(CycleUsage(
        id: key,
        startedAt: parts.first.startedAt,
        lastAt: end,
        usedMb: parts.fold<double>(0, (a, c) => a + c.usedMb),
        rxMb: parts.fold<double>(0, (a, c) => a + c.rxMb),
        txMb: parts.fold<double>(0, (a, c) => a + c.txMb),
        daily: daily,
        startKnown: parts.first.startKnown,
      ));
    }
    return out;
  }

  /// Display labels for archived cycles. Old builds gave two mid-month
  /// counter-reset windows the same `yyyy-MM` id, so both read
  /// 'Nov 2026'. Disambiguate in the VIEW only — the stored records are
  /// never rewritten.
  static List<String> labels(List<CycleUsage> cycles) {
    final counts = <String, int>{};
    for (final c in cycles) {
      counts[c.id] = (counts[c.id] ?? 0) + 1;
    }
    return [
      for (final c in cycles) ...[
        (counts[c.id] ?? 0) <= 1
            ? c.label
            : () {
                final a = c.startedAt;
                final b = c.lastAt;
                final span = (a.year == b.year && a.month == b.month)
                    ? '${_months[a.month - 1]} ${a.day}–${b.day}'
                    : '${shortDate(a)}–${shortDate(b)}';
                return '${c.label} · $span';
              }(),
      ],
    ];
  }

  /// Drop archived cycles only — the live cycle keeps tracking.
  UsageHistory clearedPast() => UsageHistory(current: current);

  // ── Key/label helpers (pure + tested) ───────────────────────────

  /// 'yyyy-MM-dd', locale-independent.
  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// 'yyyy-MM', locale-independent cycle id.
  static String monthKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}';

  static int daysInMonth(DateTime d) => DateTime(d.year, d.month + 1, 0).day;

  /// Monthly-counter sample guard: returns (totalMb, rxMb, txMb) only
  /// when the firmware reported BOTH counters as valid numbers. A
  /// missing or unparseable side yields null — callers skip the sample.
  /// Treating a half-read as 0 is what makes a healthy cycle look like
  /// it rolled over and archives a phantom month mid-cycle.
  static (double, double, double)? parseMonthlyUsage(Map<String, dynamic> s) {
    final rxRaw = '${s['monthly_rx_bytes'] ?? ''}'.trim();
    final txRaw = '${s['monthly_tx_bytes'] ?? ''}'.trim();
    if (rxRaw.isEmpty || txRaw.isEmpty) return null;
    final rxBytes = num.tryParse(rxRaw);
    final txBytes = num.tryParse(txRaw);
    if (rxBytes == null || txBytes == null || rxBytes < 0 || txBytes < 0) {
      return null;
    }
    final rx = zu.bytesToMb(rxBytes);
    final tx = zu.bytesToMb(txBytes);
    return (rx + tx, rx, tx);
  }
}
