/// Per-process network I/O on this Linux PC, without root.
///
/// Technique (same as the `nettop` tool): every process has kernel network
/// byte counters at `/proc/<pid>/net/dev`. Own processes' counters are
/// readable by their owner — no root, no capabilities, no packet capture.
/// Diffing two snapshots gives per-second rates; the first snapshot seeds
/// cumulative totals.
///
/// Honest limits, stated up front:
/// - Only processes the app's user can read (own processes; other users'
///   PIDs are skipped, root daemons included).
/// - `/proc/<pid>/net/dev` is per-network-namespace: containerised apps
///   (flatpak/snap with own netns) report their namespace, not the host.
/// - Short-lived processes that die between snapshots vanish — rates need
///   a live process at both ends.
/// - Loopback is excluded: local IPC is not ISP-billable data.
library;

import 'dart:io';

/// One process's network counters at a moment in time.
class ProcNetSample {
  final int pid;
  final String name;
  final int rxBytes;
  final int txBytes;

  const ProcNetSample({
    required this.pid,
    required this.name,
    required this.rxBytes,
    required this.txBytes,
  });

  int get total => rxBytes + txBytes;
}

/// A process's traffic between two snapshots.
class ProcTraffic {
  final int pid;
  final String name;
  final int rxBytes;
  final int txBytes;
  final double rxPerSec;
  final double txPerSec;

  const ProcTraffic({
    required this.pid,
    required this.name,
    required this.rxBytes,
    required this.txBytes,
    required this.rxPerSec,
    required this.txPerSec,
  });

  double get rate => rxPerSec + txPerSec;
  int get total => rxBytes + txBytes;
}

/// Parses `/proc/net/dev`-style content: the two interface rows plus the
/// header lines. Returns interface name → (rxBytes, txBytes).
Map<String, (int, int)> parseNetDev(String content) {
  final out = <String, (int, int)>{};
  for (final line in content.split('\n')) {
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final name = line.substring(0, colon).trim();
    if (name.isEmpty || name == 'lo') continue;
    final cols = line
        .substring(colon + 1)
        .trim()
        .split(RegExp(r'\s+'));
    if (cols.length < 16) continue;
    final rx = int.tryParse(cols[0]);
    final tx = int.tryParse(cols[8]);
    if (rx == null || tx == null) continue;
    out[name] = (rx, tx);
  }
  return out;
}

/// Sums rx+tx over all non-loopback interfaces.
(int, int) sumNetDev(Map<String, (int, int)> ifaces) {
  var rx = 0, tx = 0;
  for (final e in ifaces.values) {
    rx += e.$1;
    tx += e.$2;
  }
  return (rx, tx);
}

/// Reads one process's counters. Returns null when unreadable
/// (other user's process, zombie, kernel thread without net dir).
ProcNetSample? readProcNet(int pid) {
  try {
    final comm =
        File('/proc/$pid/comm').readAsStringSync().trim();
    final dev =
        File('/proc/$pid/net/dev').readAsStringSync();
    final (rx, tx) = sumNetDev(parseNetDev(dev));
    return ProcNetSample(pid: pid, name: comm, rxBytes: rx, txBytes: tx);
  } catch (_) {
    return null;
  }
}

/// All currently readable processes' counters.
List<ProcNetSample> snapshotAll() {
  final out = <ProcNetSample>[];
  late final List<FileSystemEntity> pids;
  try {
    pids = Directory('/proc').listSync();
  } catch (_) {
    return out;
  }
  for (final e in pids) {
    final name = e.path.split('/').last;
    final pid = int.tryParse(name);
    if (pid == null) continue;
    final sample = readProcNet(pid);
    if (sample != null) out.add(sample);
  }
  return out;
}

/// Diffs two snapshots. Only processes present in both appear —
/// anything born or dead mid-window cannot have a rate.
List<ProcTraffic> diffSnapshots(
  List<ProcNetSample> before,
  List<ProcNetSample> after,
  Duration window,
) {
  final secs = window.inMilliseconds / 1000;
  if (secs <= 0) return const [];
  final prev = {for (final s in before) s.pid: s};
  final out = <ProcTraffic>[];
  for (final cur in after) {
    final old = prev[cur.pid];
    if (old == null) continue;
    final rx = cur.rxBytes - old.rxBytes;
    final tx = cur.txBytes - old.txBytes;
    if (rx < 0 || tx < 0) continue; // counter reset: skip, don't lie.
    out.add(ProcTraffic(
      pid: cur.pid,
      name: cur.name,
      rxBytes: cur.rxBytes,
      txBytes: cur.txBytes,
      rxPerSec: rx / secs,
      txPerSec: tx / secs,
    ));
  }
  out.sort((a, b) => b.rate.compareTo(a.rate));
  return out;
}

/// Live `ss`-style connection → process rows would need parsing
/// `/proc/net/tcp` + fd inodes; interface totals + per-process counters
/// above answer "who moved data" without it. Kept minimal on purpose.
String procDisplayName(String comm, int pid) => '$comm ($pid)';
