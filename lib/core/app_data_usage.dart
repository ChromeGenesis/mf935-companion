library;

/// On-device per-app data usage (Android only): what each app on THIS
/// phone consumed, over real time ranges — the "what went where, when
/// and how much" view. Reads the platform's own counters through the
/// `usage_stats` plugin (UsageStatsManager + NetworkStatsManager), so
/// ranges are exact query windows, not hourly buckets.
///
/// The desktop build has no phone radios and no such API: this feature
/// is Android-only by platform capability, and the UI says so there
/// instead of showing an empty card.
import 'package:usage_stats/usage_stats.dart';

import 'zte_utils.dart' as zu;

/// One app's traffic in a queried window.
class AppNetUsage {
  final String packageName;
  final String label;
  final bool isSystemApp;
  final int rxBytes;
  final int txBytes;

  const AppNetUsage({
    required this.packageName,
    required this.label,
    required this.isSystemApp,
    required this.rxBytes,
    required this.txBytes,
  });

  int get total => rxBytes + txBytes;

  String get totalLabel => zu.formatDataVolume(total / (1024 * 1024));
  String get detailLabel =>
      '↓ ${zu.formatDataVolume(rxBytes / (1024 * 1024))} · '
      '↑ ${zu.formatDataVolume(txBytes / (1024 * 1024))}';
}

/// Time windows offered by the UI. Passed straight to the platform
/// query — exact windows, no bucketing.
enum UsageRange { m5, m30, h1, h24, d7 }

extension UsageRangeX on UsageRange {
  String get label => switch (this) {
    UsageRange.m5 => '5m',
    UsageRange.m30 => '30m',
    UsageRange.h1 => '1h',
    UsageRange.h24 => '24h',
    UsageRange.d7 => '7d',
  };

  Duration get duration => switch (this) {
    UsageRange.m5 => const Duration(minutes: 5),
    UsageRange.m30 => const Duration(minutes: 30),
    UsageRange.h1 => const Duration(hours: 1),
    UsageRange.h24 => const Duration(hours: 24),
    UsageRange.d7 => const Duration(days: 7),
  };
}

/// Merges per-transport rows into one entry per app and sorts by total,
/// biggest first. Pure: unit-tested without the platform channel.
/// [labels] maps package → display label (real store labels on device);
/// unknown packages fall back to [fallbackLabel].
List<AppNetUsage> mergeAppUsage(
  List<({String package, int rx, int tx})> rows,
  Map<String, ({String label, bool system})> labels,
) {
  final rx = <String, int>{};
  final tx = <String, int>{};
  for (final r in rows) {
    rx[r.package] = (rx[r.package] ?? 0) + r.rx;
    tx[r.package] = (tx[r.package] ?? 0) + r.tx;
  }
  final out = <AppNetUsage>[
    for (final pkg in rx.keys)
      AppNetUsage(
        packageName: pkg,
        label: labels[pkg]?.label ?? fallbackLabel(pkg),
        isSystemApp: labels[pkg]?.system ?? false,
        rxBytes: rx[pkg]!,
        txBytes: tx[pkg] ?? 0,
      ),
  ];
  out.sort((a, b) => b.total.compareTo(a.total));
  return out;
}

/// Human screen time: "45s", "12m", "3h 20m", "2d 4h".
String formatScreenTime(int ms) {
  final s = ms ~/ 1000;
  if (s < 60) return '${s}s';
  if (s < 3600) return '${s ~/ 60}m';
  if (s < 86400) {
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }
  return '${s ~/ 86400}d ${(s % 86400) ~/ 3600}h';
}

/// Search predicate over label + package. Case-insensitive, matches
/// partial words so "tube" finds the YouTube clients.
bool matchesQuery(AppNetUsage app, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return app.label.toLowerCase().contains(q) ||
      app.packageName.toLowerCase().contains(q);
}
/// `com.zhiliaoapp.musically` → "Musically".
/// Last-resort display name when the store label is unavailable:
/// `com.zhiliaoapp.musically` → "Musically".
String fallbackLabel(String package) {
  var name = package;
  for (final prefix in ['com.', 'org.', 'net.', 'io.', 'app.']) {
    if (name.startsWith(prefix)) {
      name = name.substring(prefix.length);
      break;
    }
  }
  const generic = {'android', 'app', 'mobile', 'client'};
  final parts = name.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return package;
  var tail = parts.last;
  if (generic.contains(tail.toLowerCase()) && parts.length > 1) {
    tail = parts.firstWhere(
      (p) => !generic.contains(p.toLowerCase()),
      orElse: () => parts.first,
    );
  }
  return tail
      .replaceAll(RegExp(r'[_-]+'), ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + w.substring(1))
      .join(' ');
}

/// Thin platform access, kept injectable for tests.
class AppDataUsageSource {
  const AppDataUsageSource();

  Future<bool> hasPermission() async =>
      await UsageStats.checkUsagePermission() ?? false;

  Future<void> grantPermission() => UsageStats.grantUsagePermission();

  Future<UsageWindow> windowFor(UsageRange range) async {
    final end = DateTime.now();
    return UsageWindow(start: end.subtract(range.duration), end: end);
  }

  Future<List<NetworkInfo>> queryNetwork(
    DateTime start,
    DateTime end,
  ) => UsageStats.queryNetworkUsageStats(start, end);

  Future<Map<String, ({String label, bool system})>> labelsFor(
    Iterable<String> packages,
  ) async {
    final out = <String, ({String label, bool system})>{};
    for (final pkg in packages) {
      try {
        final info = await UsageStats.getAppInfo(pkg);
        if (info != null) {
          out[pkg] = (
            label: (info.appName?.isNotEmpty ?? false)
                ? info.appName!
                : fallbackLabel(pkg),
            system: info.isSystemApp,
          );
        }
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, List<int>>> iconsFor(Iterable<String> packages) async {
    final out = <String, List<int>>{};
    for (final pkg in packages) {
      try {
        final icon = await UsageStats.getAppIcon(pkg);
        if (icon != null && icon.isNotEmpty) out[pkg] = icon;
      } catch (_) {}
    }
    return out;
  }

  /// Foreground screen time per package (ms) in [start]..[end].
  /// Same permission as the network query; missing entries mean the
  /// app never came to the foreground in the window.
  Future<Map<String, int>> foregroundMs(
    DateTime start,
    DateTime end,
  ) async {
    try {
      final agg = await UsageStats.queryAndAggregateUsageStats(start, end);
      return {
        for (final e in agg.entries)
          if (e.value.totalTimeInForegroundMs != null &&
              e.value.totalTimeInForegroundMs! > 0)
            e.key: e.value.totalTimeInForegroundMs!,
      };
    } catch (_) {
      return const {};
    }
  }
}

class UsageWindow {
  final DateTime start;
  final DateTime end;
  const UsageWindow({required this.start, required this.end});
}
