library;

/// Persistent per-app PC data usage (Linux).
///
/// The `mf935-netmon` systemd service runs `nethogs` as root and writes
/// `/var/lib/mf935/pc_usage.json`. This file only reads that snapshot —
/// the app never needs root at runtime and never writes the file.
///
/// Why not /proc: `/proc/<pid>/net/dev` is per network namespace, so
/// every process in the default namespace reports the same interface
/// counters. nethogs uses packet capture to attribute bytes to the
/// actual process, which is what "which app used the data" needs.
import 'dart:convert';
import 'dart:io';

/// One app's accumulated PC traffic.
class PcAppUsage {
  final String app;
  final int rxBytes;
  final int txBytes;

  /// Epoch seconds of the last sample that moved bytes for this app.
  final int? lastEpoch;
  final DateTime? lastSeen;

  /// `yyyy-MM-dd` → bytes for that local day.
  final Map<String, ({int rx, int tx})> days;

  const PcAppUsage({
    required this.app,
    required this.rxBytes,
    required this.txBytes,
    this.lastEpoch,
    this.lastSeen,
    this.days = const {},
  });

  int get total => rxBytes + txBytes;

  /// Bytes inside the last [days] calendar days (0 = today only,
  /// -1 = all time).
  int bytesForDays(int days) {
    if (days < 0) return total;
    final now = DateTime.now();
    var rx = 0, tx = 0;
    for (var i = 0; i < (days == 0 ? 1 : days); i++) {
      final key = _dayKey(now.subtract(Duration(days: i)));
      final d = this.days[key];
      if (d != null) {
        rx += d.rx;
        tx += d.tx;
      }
    }
    return rx + tx;
  }

  /// Download/upload split inside the window, for the row caption.
  (int, int) splitForDays(int days) {
    if (days < 0) return (rxBytes, txBytes);
    final now = DateTime.now();
    var rx = 0, tx = 0;
    for (var i = 0; i < (days == 0 ? 1 : days); i++) {
      final key = _dayKey(now.subtract(Duration(days: i)));
      final d = this.days[key];
      if (d != null) {
        rx += d.rx;
        tx += d.tx;
      }
    }
    return (rx, tx);
  }
}

/// One live rate row (KB/s) from the latest nethogs sample.
class PcLiveRate {
  final String app;
  final int pid;
  final double sentKb;
  final double recvKb;

  const PcLiveRate({
    required this.app,
    required this.pid,
    required this.sentKb,
    required this.recvKb,
  });

  double get rate => sentKb + recvKb;
}

/// Parsed snapshot of the collector's JSON file.
class PcUsageSnapshot {
  final DateTime? updated;
  final List<PcAppUsage> apps;
  final List<PcLiveRate> live;

  const PcUsageSnapshot({
    required this.updated,
    required this.apps,
    required this.live,
  });

  static const path = '/var/lib/mf935/pc_usage.json';

  bool get hasHistory => apps.isNotEmpty;

  /// Apps ranked by traffic inside [days] (0 = today, -1 = all time).
  List<PcAppUsage> ranked(int days) {
    final list = [...apps]..sort(
        (a, b) => b.bytesForDays(days).compareTo(a.bytesForDays(days)),
      );
    return list.where((a) => a.bytesForDays(days) > 0).toList();
  }

  int totalBytes(int days) =>
      apps.fold<int>(0, (sum, a) => sum + a.bytesForDays(days));

  /// Read the collector output. Returns null when the service has not
  /// written anything yet (not installed, not running, or no traffic).
  static Future<PcUsageSnapshot?> load() async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return parse(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  /// Parse a collector JSON payload. Pure, so tests never touch /var.
  static PcUsageSnapshot? parse(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final apps = <PcAppUsage>[];
      final appsRaw = map['apps'];
      if (appsRaw is Map<String, dynamic>) {
        for (final entry in appsRaw.entries) {
          final v = entry.value;
          if (v is! Map<String, dynamic>) continue;
          final days = <String, ({int rx, int tx})>{};
          final daysRaw = v['days'];
          if (daysRaw is Map<String, dynamic>) {
            for (final d in daysRaw.entries) {
              final dv = d.value;
              if (dv is! Map<String, dynamic>) continue;
              days[d.key] = (
                rx: (dv['rx'] as num?)?.toInt() ?? 0,
                tx: (dv['tx'] as num?)?.toInt() ?? 0,
              );
            }
          }
          final last = (v['last'] as num?)?.toInt();
          apps.add(
            PcAppUsage(
              app: entry.key,
              rxBytes: (v['rx'] as num?)?.toInt() ?? 0,
              txBytes: (v['tx'] as num?)?.toInt() ?? 0,
              lastEpoch: last,
              lastSeen: last == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(last * 1000),
              days: days,
            ),
          );
        }
      }
      apps.sort((a, b) => b.total.compareTo(a.total));
      final live = <PcLiveRate>[];
      final liveRaw = map['live'];
      if (liveRaw is List) {
        for (final row in liveRaw) {
          if (row is! Map<String, dynamic>) continue;
          final app = row['app'];
          if (app is! String || app.isEmpty) continue;
          live.add(
            PcLiveRate(
              app: app,
              pid: (row['pid'] as num?)?.toInt() ?? 0,
              sentKb: (row['sentKb'] as num?)?.toDouble() ?? 0,
              recvKb: (row['recvKb'] as num?)?.toDouble() ?? 0,
            ),
          );
        }
        live.sort((a, b) => b.rate.compareTo(a.rate));
      }
      DateTime? updated;
      final u = map['updated'];
      if (u is String) updated = DateTime.tryParse(u);
      return PcUsageSnapshot(updated: updated, apps: apps, live: live);
    } catch (_) {
      return null;
    }
  }
}

String _dayKey(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-'
    '${t.month.toString().padLeft(2, '0')}-'
    '${t.day.toString().padLeft(2, '0')}';

/// Human label for a usage window (0 = today, -1 = all time).
String pcRangeLabel(int days) => switch (days) {
      0 => 'today',
      7 => 'last 7 days',
      30 => 'last 30 days',
      _ => 'all time',
    };
