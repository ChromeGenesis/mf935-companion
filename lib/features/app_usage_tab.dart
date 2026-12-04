library;

/// "What went where" as its own tab, on both platforms — each showing
/// what its OS actually exposes:
///
/// - Android: per-app mobile + Wi-Fi bytes over exact windows (5m–7d or
///   custom), with search, hide-system toggle, sort, real icons + labels,
///   and foreground screen time. Needs the system Usage-access grant.
/// - Desktop (Linux): per-app totals persisted by the `mf935-netmon`
///   systemd collector (nethogs → JSON). The app only reads the local
///   snapshot, so it needs no root at runtime. Falls back to a setup
///   card when the collector has not written anything yet.
///
/// Fully on-device in both cases: nothing leaves the machine.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/app_data_usage.dart';
import '../core/pc_usage_history.dart';
import '../core/pc_usage_share.dart';
import '../core/platform.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

enum _Sort { total, down, up }

class AppUsageTab extends StatefulWidget {
  final AppDataUsageSource source;

  /// Mobile only: ask the router which devices are on this Wi-Fi, so a
  /// PC sharing its usage can be found without typing an IP.
  final Future<List<({String ip, String name})>> Function()? scanPcHosts;

  const AppUsageTab({
    super.key,
    this.source = const AppDataUsageSource(),
    this.scanPcHosts,
  });

  @override
  State<AppUsageTab> createState() => _AppUsageTabState();
}

class _AppUsageTabState extends State<AppUsageTab> {
  // Android state.
  bool? _granted;
  bool _busy = false;
  UsageRange? _range = UsageRange.h24;
  DateTime? _customStart;
  DateTime? _customEnd;
  String _query = '';
  bool _hideSystem = true;
  _Sort _sort = _Sort.total;
  List<AppNetUsage> _apps = const [];
  Map<String, List<int>> _icons = const {};
  Map<String, int> _screenMs = const {};
  /// Icons are expensive to fetch (one platform call each); keep them
  /// across range switches so the list never flashes back to letter tiles.
  final Map<String, List<int>> _iconCache = {};
  String? _error;
  final _searchCtrl = TextEditingController();

  // Desktop state: the collector writes a JSON snapshot; the app polls it.
  PcUsageSnapshot? _pcHistory;
  int _pcRangeDays = 0; // 0 = today, 7, 30, -1 = all time
  Timer? _pcTimer;

  // Desktop: LAN sharing ("Phone access").
  String? _lanIp;

  // Mobile: a PC found on the same Wi-Fi.
  PcUsageSnapshot? _remotePc;
  String? _remoteName;
  int _source = 0; // 0 = this phone, 1 = remote PC
  bool _scanningPc = false;

  @override
  void initState() {
    super.initState();
    if (isDesktop) {
      _startPcPoll();
      _loadLanIp();
    } else {
      _check();
      if (widget.scanPcHosts != null) {
        unawaited(_findPc(quiet: true));
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _pcTimer?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------- Android ---

  (DateTime, DateTime) get _window {
    final now = DateTime.now();
    if (_range != null) {
      return (now.subtract(_range!.duration), now);
    }
    return (
      _customStart ?? now.subtract(const Duration(days: 1)),
      _customEnd ?? now
    );
  }

  String get _windowLabel {
    if (_range != null) return 'last ${_range!.label}';
    final s = _customStart, e = _customEnd;
    if (s == null || e == null) return 'custom';
    String d(DateTime t) => '${t.day}/${t.month}/${t.year % 100}';
    return '${d(s)} → ${d(e)}';
  }

  Future<void> _check() async {
    try {
      final granted = await widget.source.hasPermission();
      if (!mounted) return;
      setState(() => _granted = granted);
      if (granted) _load();
    } catch (_) {
      if (mounted) setState(() => _granted = false);
    }
  }

  Future<void> _grant() async {
    try {
      await widget.source.grantPermission();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 500));
    _check();
  }

  Future<void> _pickCustom() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
      initialDateRange: DateTimeRange(
        start: _customStart ?? now.subtract(const Duration(days: 7)),
        end: _customEnd ?? now,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _range = null;
      _customStart = picked.start;
      _customEnd =
          picked.end.add(const Duration(hours: 23, minutes: 59, seconds: 59));
    });
    _load();
  }

  Future<void> _load() async {
    if (_busy) return;
    // Re-check: a revoked grant otherwise reads as all-zeros.
    try {
      if (!await widget.source.hasPermission()) {
        if (mounted) setState(() => _granted = false);
        return;
      }
    } catch (_) {}
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final (start, end) = _window;
      final rows = await widget.source.queryNetwork(start, end);
      // Rank by actual traffic first. The platform returns rows in its
      // own order, so the old `packages.take(40)` could spend the whole
      // icon budget on background system apps and leave every visible
      // row with a letter tile.
      final totals = <String, int>{};
      for (final r in rows) {
        final pkg = r.packageName;
        if (pkg == null) continue;
        totals[pkg] = (totals[pkg] ?? 0) +
            (r.rxTotalBytesValue ?? 0) +
            (r.txTotalBytesValue ?? 0);
      }
      final ranked = totals.entries.where((e) => e.value > 0).toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final packages = ranked.map((e) => e.key).toList();
      // Labels for everything the list can show; icons for the top 80
      // (the list caps there) plus anything already cached.
      final iconsWanted = packages
          .take(80)
          .where((p) => !_iconCache.containsKey(p))
          .toList();
      final results = await Future.wait([
        widget.source.labelsFor(packages.take(120)),
        iconsWanted.isEmpty
            ? Future<Map<String, List<int>>>.value(const {})
            : widget.source.iconsFor(iconsWanted),
        widget.source.foregroundMs(start, end),
      ]);
      final merged = mergeAppUsage(
        [
          for (final r in rows)
            (
              package: r.packageName ?? 'unknown',
              rx: r.rxTotalBytesValue ?? 0,
              tx: r.txTotalBytesValue ?? 0,
            ),
        ],
        results[0] as Map<String, ({String label, bool system})>,
      );
      // The plugin emits a row per installed app, zeros included.
      merged.removeWhere((a) => a.total == 0);
      _iconCache.addAll(results[1] as Map<String, List<int>>);
      if (!mounted) return;
      setState(() {
        _apps = merged;
        _icons = {
          for (final a in merged)
            if (_iconCache[a.packageName] != null)
              a.packageName: _iconCache[a.packageName]!,
        };
        _screenMs = results[2] as Map<String, int>;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------- Desktop ---

  void _startPcPoll() {
    _loadPcHistory();
    _pcTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _loadPcHistory(),
    );
  }

  Future<void> _loadPcHistory() async {
    final snap = await PcUsageSnapshot.load();
    if (!mounted) return;
    if (snap != null) {
      setState(() => _pcHistory = snap);
    }
  }

  Future<void> _loadLanIp() async {
    final ip = await lanIpv4();
    if (mounted) setState(() => _lanIp = ip);
  }

  // --------------------------------------------------------- Mobile PC ---

  Future<void> _findPc({bool quiet = false}) async {
    final scan = widget.scanPcHosts;
    if (isDesktop || scan == null || _scanningPc) return;
    setState(() => _scanningPc = true);
    try {
      final hosts = await scan();
      final results = await Future.wait([
        for (final host in hosts) _probePc(host),
      ]);
      for (final found in results) {
        if (found == null) continue;
        if (!mounted) return;
        setState(() {
          _remotePc = found.snap;
          _remoteName = found.name;
          _pcHistory = found.snap;
          if (!quiet) _source = 1;
        });
        return;
      }
      if (!quiet && mounted) {
        setState(() {
          _remotePc = null;
          _remoteName = null;
          _pcHistory = null;
          _source = 0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No PC sharing found. Turn on Phone access in the PC app.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _scanningPc = false);
    }
  }

  Future<({String ip, String name, PcUsageSnapshot snap})?> _probePc(
    ({String ip, String name}) host,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 700);
    try {
      final req = await client.getUrl(
        Uri.parse(
          'http://${host.ip}:$pcUsageSharePort/pc-usage',
        ),
      );
      final res = await req.close().timeout(const Duration(seconds: 2));
      if (res.statusCode != 200) return null;
      final raw = await res.transform(utf8.decoder).join();
      final snap = PcUsageSnapshot.parse(raw);
      if (snap == null || !snap.hasHistory) return null;
      return (ip: host.ip, name: host.name, snap: snap);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ------------------------------------------------------------- UI -----

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    if (isDesktop) {
      return _pcUsageBody(c);
    }
    final pcReady = _remotePc != null;
    final source = pcReady ? _source : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SectionLabel('App usage'),
            const Spacer(),
            if (_scanningPc)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: 'Find PC on this Wi-Fi',
                visualDensity: VisualDensity.compact,
                onPressed: () => _findPc(),
                icon: Icon(
                  Icons.lan_outlined,
                  size: 18,
                  color: c.accentText,
                ),
              ),
            if (source == 1)
              IconButton(
                tooltip: 'Refresh PC usage',
                visualDensity: VisualDensity.compact,
                onPressed: () => _findPc(),
                icon: Icon(Icons.refresh, size: 18, color: c.accentText),
              )
            else if (_busy)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: 'Refresh app usage',
                visualDensity: VisualDensity.compact,
                onPressed: _granted == true ? _load : null,
                icon: Icon(Icons.refresh, size: 18, color: c.accentText),
              ),
          ],
        ),
        if (pcReady) ...[
          const SizedBox(height: 2),
          PillSwitcher<int>(
            expanded: true,
            selected: source,
            onChanged: (i) => setState(() => _source = i),
            options: [
              const PillOption(
                value: 0,
                label: 'This phone',
                icon: Icons.smartphone,
              ),
              PillOption(
                value: 1,
                label: _pcLabel(),
                icon: Icons.laptop_mac,
              ),
            ],
          ),
          const SizedBox(height: 8),
        ] else
          const SizedBox(height: 8),
        Expanded(
          child: source == 1 && _remotePc != null
              ? _pcUsageBody(c, showHeader: false)
              : (_granted != true
                  ? SingleChildScrollView(
                      child: GlassCard(
                        padding: const EdgeInsets.all(14),
                        child: _gate(c),
                      ),
                    )
                  : _androidBody(c)),
        ),
      ],
    );
  }

  String _pcLabel() {
    final name = _remoteName;
    if (name == null || name.isEmpty) return 'PC';
    return name.length <= 14 ? name : '${name.substring(0, 13)}…';
  }

  Widget _gate(ZteColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'See what each app used on this phone. Allow Usage access once '
          'in Settings. Nothing leaves the phone.',
          style: TextStyle(color: c.textSecondary, fontSize: 12, height: 1.4),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: _grant,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: c.accent.withAlpha(45),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.accent),
            ),
            child: Text(
              _granted == false
                  ? 'Open Usage-access settings'
                  : 'Check access',
              style: TextStyle(
                color: c.accentText,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _androidBody(ZteColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchCtrl,
          onChanged: (v) => setState(() => _query = v),
          style: TextStyle(color: c.textPrimary, fontSize: 13),
          decoration: InputDecoration(
            filled: false,
            isDense: true,
            hintText: 'Search apps…',
            hintStyle: TextStyle(color: c.textMuted, fontSize: 13),
            prefixIcon:
                Icon(Icons.search_rounded, size: 17, color: c.textMuted),
            suffixIcon: _query.isEmpty
                ? null
                : InkWell(
                    onTap: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                    child: Icon(Icons.close_rounded,
                        size: 16, color: c.textMuted),
                  ),
            contentPadding: const EdgeInsets.symmetric(vertical: 10),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in UsageRange.values)
              _chip(c, r.label, _range == r, () {
                setState(() {
                  _range = r;
                  _customStart = null;
                  _customEnd = null;
                });
                _load();
              }),
            _chip(
              c,
              _range == null ? _windowLabel : 'Custom',
              _range == null,
              _pickCustom,
              icon: Icons.date_range_rounded,
            ),
          ],
        ),
        if (_range == UsageRange.m5 || _range == UsageRange.m30)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Short windows can miss the last few seconds.',
              style: TextStyle(color: c.textMuted, fontSize: 10.5),
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _chip(c, 'Hide system', _hideSystem,
                () => setState(() => _hideSystem = !_hideSystem)),
            _chip(c, 'By total', _sort == _Sort.total,
                () => setState(() => _sort = _Sort.total)),
            _chip(c, 'By down', _sort == _Sort.down,
                () => setState(() => _sort = _Sort.down)),
            _chip(c, 'By up', _sort == _Sort.up,
                () => setState(() => _sort = _Sort.up)),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(child: _androidList(c)),
      ],
    );
  }

  Widget _androidList(ZteColors c) {
    if (_error != null) {
      return Center(
        child: Text(_error!, style: TextStyle(color: c.danger, fontSize: 12)),
      );
    }
    var apps = _apps.where((a) => matchesQuery(a, _query)).toList();
    if (_hideSystem) apps = apps.where((a) => !a.isSystemApp).toList();
    switch (_sort) {
      case _Sort.total:
        break; // merged pre-sorted desc
      case _Sort.down:
        apps = [...apps]
          ..sort((a, b) => (b.rxBytes).compareTo(a.rxBytes));
      case _Sort.up:
        apps = [...apps]
          ..sort((a, b) => (b.txBytes).compareTo(a.txBytes));
    }
    final total = apps.fold(0, (s, a) => s + a.total);
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${apps.length} apps · ${_fmt(total)} · $_windowLabel · exact window',
            style: TextStyle(color: c.textMuted, fontSize: 11.5),
          ),
          const SizedBox(height: 8),
          if (apps.isEmpty && !_busy)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _query.isEmpty
                    ? 'No app moved data in $_windowLabel.'
                    : 'No apps match "$_query".',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: apps.length > 80 ? 80 : apps.length,
                itemBuilder: (context, i) => _appRow(c, apps[i]),
              ),
            ),
          if (apps.length > 80)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '+${apps.length - 80} more — search to narrow.',
                style: TextStyle(color: c.textMuted, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pcUsageBody(ZteColors c, {bool showHeader = true}) {
    final history = _pcHistory;
    if (history == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showHeader) ...[
            const SectionLabel('PC data usage'),
            const SizedBox(height: 8),
          ],
          if (isDesktop && Platform.isLinux) ...[
            _shareCard(c),
            const SizedBox(height: 10),
          ],
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: _pcSetup(c),
          ),
        ],
      );
    }
    final apps = history.ranked(_pcRangeDays)
        .where((a) => !_isConnectionTuple(a.app))
        .toList();
    final total = history.totalBytes(_pcRangeDays);
    final byApp = <String, ({double rx, double tx})>{};
    for (final l in history.live) {
      if (l.rate <= 0 || _isConnectionTuple(l.app)) continue;
      final prev = byApp[l.app] ?? (rx: 0.0, tx: 0.0);
      byApp[l.app] = (rx: prev.rx + l.recvKb, tx: prev.tx + l.sentKb);
    }
    final live = byApp.entries.toList()
      ..sort((a, b) {
        final ar = a.value.rx + a.value.tx;
        final br = b.value.rx + b.value.tx;
        return br.compareTo(ar);
      });
    final topLive = live.take(3).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader) ...[
          Row(
            children: [
              const SectionLabel('PC data usage'),
              const Spacer(),
              if (history.updated != null)
                Text(
                  'updated ${_ago(history.updated!)}',
                  style: TextStyle(color: c.textMuted, fontSize: 10.5),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (isDesktop && Platform.isLinux) ...[
          _shareCard(c),
          const SizedBox(height: 10),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (days, label) in const [
              (0, 'Today'),
              (7, '7 days'),
              (30, '30 days'),
              (-1, 'All time'),
            ])
              _chip(
                c,
                label,
                _pcRangeDays == days,
                () => setState(() => _pcRangeDays = days),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: GlassCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${apps.length} app${apps.length == 1 ? '' : 's'} · '
                  '${_fmt(total)} · ${pcRangeLabel(_pcRangeDays)}',
                  style: TextStyle(color: c.textMuted, fontSize: 11.5),
                ),
                if (topLive.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 14,
                    runSpacing: 4,
                    children: [
                      for (final l in topLive)
                        Text(
                          '${_prettyApp(l.key)} ↓${_fmtRate(l.value.rx)} '
                          '↑${_fmtRate(l.value.tx)}',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 10.5,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                if (apps.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'No app moved data in ${pcRangeLabel(_pcRangeDays)} yet.',
                      style: TextStyle(color: c.textMuted, fontSize: 12),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      itemCount: apps.length > 60 ? 60 : apps.length,
                      itemBuilder: (context, i) => _pcAppRow(c, apps[i]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _shareCard(ZteColors c) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Row(
        children: [
          Icon(Icons.phonelink, size: 18, color: c.accentText),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Phone access',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  _lanIp == null
                      ? 'Your phone can see this usage on the same Wi-Fi.'
                      : 'Phone: http://$_lanIp:$pcUsageSharePort',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textMuted, fontSize: 10.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _pcSetup(ZteColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Track what each app uses on this PC',
          style: TextStyle(
            color: c.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'The collector keeps per-app totals locally. Install it once '
          'from the repo:',
          style: TextStyle(color: c.textSecondary, fontSize: 12, height: 1.4),
        ),
        const SizedBox(height: 8),
        SelectableText(
          'sudo tool/setup_pc_usage.sh',
          style: TextStyle(
            color: c.accentText,
            fontSize: 12,
            fontFamily: 'monospace',
          ),
        ),
        const SizedBox(height: 10),
        InkWell(
          onTap: _loadPcHistory,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: c.accent.withAlpha(40),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: c.accent.withAlpha(110)),
            ),
            child: Text(
              'Check again',
              style: TextStyle(
                color: c.accentText,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  static final _connectionTuple = RegExp(
    r'^\d{1,3}(?:\.\d{1,3}){3}:\d+-\d{1,3}(?:\.\d{1,3}){3}:\d+$',
  );

  bool _isConnectionTuple(String name) =>
      _connectionTuple.hasMatch(name.trim());

  Widget _pcAppIcon(ZteColors c, String name) {
    final asset = _pcIconAsset(name);
    if (asset != null) {
      if (asset == 'chrome' || asset == 't3' || asset == 'firmware') {
        return Container(
          width: 30,
          height: 30,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: c.chip,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Image.asset(
            'assets/app_icons/$asset.png',
            fit: BoxFit.contain,
          ),
        );
      }
      return Container(
        width: 30,
        height: 30,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: c.chip,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.borderSubtle),
        ),
        child: SvgPicture.asset(
          'assets/app_icons/$asset.svg',
          fit: BoxFit.contain,
          colorFilter: _pcIconTint(name)
              ? ColorFilter.mode(c.textPrimary, BlendMode.srcIn)
              : null,
        ),
      );
    }
    final icon = _pcFallbackIcon(name);
    if (icon != null) {
      return Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: c.chip,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.borderSubtle),
        ),
        child: Icon(icon, size: 15, color: c.textSecondary),
      );
    }
    final label = _prettyApp(name);
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label.isEmpty ? '?' : label[0].toUpperCase(),
        style: TextStyle(
          color: c.textMuted,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  /// Process-name prefixes → bundled icon slug. Order matters for
  /// overlaps (obsidian before obs, vscode before code).
  static const _pcIconPrefixes = <String, String>{
    'chrome': 'chrome',
    'chromium': 'chromium',
    'browse': 'chrome',
    'firefox': 'firefox',
    'brave': 'brave',
    'git': 'git',
    'node': 'node',
    'npm': 'npm',
    'dart': 'dart',
    'curl': 'curl',
    'adb': 'android',
    'opencode': 'opencode',
    't3': 't3',
    'claude': 'claude',
    'snap': 'snap',
    'tailscale': 'tailscale',
    'cli': 'bash',
    'bash': 'bash',
    'vscode': 'vscode',
    'code': 'vscode',
    'neovim': 'neovim',
    'nvim': 'neovim',
    'next': 'next',
    'vim': 'vim',
    'cursor': 'cursor',
    'zed': 'zed',
    'python': 'python',
    'java': 'java',
    'docker': 'docker',
    'containerd': 'docker',
    'go': 'go',
    'rust': 'rust',
    'cargo': 'rust',
    'discord': 'discord',
    'slack': 'slack',
    'telegram': 'telegram',
    'spotify': 'spotify',
    'steam': 'steam',
    'obsidian': 'obsidian',
    'obs': 'obs',
    'gimp': 'gimp',
    'gnome': 'gnome',
    'blender': 'blender',
    'figma': 'figma',
    'notion': 'notion',
    'zoom': 'zoom',
    'signal': 'signal',
    'whatsapp': 'whatsapp',
    'vlc': 'vlc',
    'thunderbird': 'thunderbird',
    'libreoffice': 'libreoffice',
    'soffice': 'libreoffice',
    'inkscape': 'inkscape',
    'androidstudio': 'androidstudio',
    'android-studio': 'androidstudio',
    'studio': 'androidstudio',
    'bun': 'bun',
    'deno': 'deno',
    'pnpm': 'pnpm',
    'yarn': 'yarn',
    'flutter': 'flutter',
  };

  String? _pcIconAsset(String name) {
    final n = name.toLowerCase();
    if (n == 'gh' || n.startsWith('gh ')) return 'github';
    if (n.contains('fwupd')) return 'firmware';
    if (n.contains('chrome')) return 'chrome';
    if (n.contains('chromium')) return 'chromium';
    for (final e in _pcIconPrefixes.entries) {
      if (n.startsWith(e.key)) return e.value;
    }
    return null;
  }

  /// Monochrome marks get tinted to the theme; full-color brand marks
  /// keep their own fills.
  static const _pcTintAssets = <String>{
    'opencode',
    'curl',
    'github',
    'bash',
    'tailscale',
    'notion',
    'deno',
    'bun',
    'yarn',
    'rust',
    'cursor',
    'zed',
    'inkscape',
    'next',
    'gnome',
  };

  bool _pcIconTint(String name) {
    final asset = _pcIconAsset(name);
    return asset != null && _pcTintAssets.contains(asset);
  }

  IconData? _pcFallbackIcon(String name) {
    final n = name.toLowerCase();
    if (n.startsWith('https')) return Icons.lock_outline;
    if (n.startsWith('http')) return Icons.public;
    if (n.contains('unknown')) return Icons.lan_outlined;
    if (n.contains('code') || n.contains('deepai')) return Icons.code;
    return null;
  }

  Widget _pcAppRow(ZteColors c, PcAppUsage app) {
    final (rx, tx) = app.splitForDays(_pcRangeDays);
    final total = app.bytesForDays(_pcRangeDays);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          _pcAppIcon(c, app.app),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _prettyApp(app.app),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '↓ ${_fmt(rx)} · ↑ ${_fmt(tx)}'
                  '${app.lastSeen != null ? ' · ${_ago(app.lastSeen!)}' : ''}',
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            _fmt(total),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: c.accentText,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  static const _pcPrettyPrefixes = <String, String>{
    'chrome': 'Chrome',
    'chromium': 'Chromium',
    'browse': 'Browse',
    'firefox': 'Firefox',
    'brave': 'Brave',
    'git': 'Git',
    'node': 'Node.js',
    'npm': 'npm',
    'dart': 'Dart',
    'curl': 'curl',
    'adb': 'ADB',
    'opencode': 'OpenCode',
    't3': 'T3',
    'claude': 'Claude',
    'snap': 'Snap',
    'tailscale': 'Tailscale',
    'cli': 'CLI',
    'bash': 'Bash',
    'vscode': 'VS Code',
    'code': 'VS Code',
    'neovim': 'Neovim',
    'nvim': 'Neovim',
    'next': 'Next.js',
    'vim': 'Vim',
    'cursor': 'Cursor',
    'zed': 'Zed',
    'python': 'Python',
    'java': 'Java',
    'docker': 'Docker',
    'containerd': 'Docker',
    'go': 'Go',
    'rust': 'Rust',
    'cargo': 'Rust',
    'discord': 'Discord',
    'slack': 'Slack',
    'telegram': 'Telegram',
    'spotify': 'Spotify',
    'steam': 'Steam',
    'obsidian': 'Obsidian',
    'obs': 'OBS',
    'gimp': 'GIMP',
    'gnome': 'GNOME',
    'blender': 'Blender',
    'figma': 'Figma',
    'notion': 'Notion',
    'zoom': 'Zoom',
    'signal': 'Signal',
    'whatsapp': 'WhatsApp',
    'vlc': 'VLC',
    'thunderbird': 'Thunderbird',
    'libreoffice': 'LibreOffice',
    'soffice': 'LibreOffice',
    'inkscape': 'Inkscape',
    'androidstudio': 'Android Studio',
    'android-studio': 'Android Studio',
    'studio': 'Android Studio',
    'bun': 'Bun',
    'deno': 'Deno',
    'pnpm': 'pnpm',
    'yarn': 'Yarn',
    'flutter': 'Flutter',
  };

  String _prettyApp(String name) {
    if (name.isEmpty) return 'Unknown';
    final n = name.toLowerCase();
    if (n == 'gh' || n.startsWith('gh ')) return 'GitHub';
    if (n.contains('fwupd')) return 'Firmware updater';
    if (n.contains('chrome')) return 'Chrome';
    if (n.contains('chromium')) return 'Chromium';
    if (n.startsWith('https')) return 'HTTPS';
    if (n.startsWith('http')) return 'HTTP';
    if (n.contains('unknown')) return 'Unknown TCP';
    for (final e in _pcPrettyPrefixes.entries) {
      if (n.startsWith(e.key)) return e.value;
    }
    final base = name.replaceAll(RegExp(r'\.(exe|bin)$'), '');
    if (base.isEmpty) return 'Unknown';
    return base[0].toUpperCase() + base.substring(1);
  }

  String _fmtRate(double kbPerSec) {
    final mb = kbPerSec / 1024;
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB/s';
    return '${kbPerSec.toStringAsFixed(0)} KB/s';
  }

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  Widget _chip(
    ZteColors c,
    String label,
    bool active,
    VoidCallback onTap, {
    IconData? icon,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? c.accent.withAlpha(40) : c.surface.withAlpha(80),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color:
                active ? c.accent.withAlpha(120) : c.border.withAlpha(50),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon,
                  size: 13,
                  color: active ? c.accentText : c.textSecondary),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: active ? c.accentText : c.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _appIcon(ZteColors c, AppNetUsage app) {
    final fallback = Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        app.label.isEmpty ? '?' : app.label[0].toUpperCase(),
        style: TextStyle(
          color: c.textMuted,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final icon = _icons[app.packageName];
    if (icon == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.memory(
        Uint8List.fromList(icon),
        width: 30,
        height: 30,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  Widget _appRow(ZteColors c, AppNetUsage app) {
    final screen = _screenMs[app.packageName];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          _appIcon(c, app),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  app.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '${app.detailLabel}'
                  '${screen != null ? ' · ${formatScreenTime(screen)} on screen' : ''}',
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            app.totalLabel,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: c.accentText,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  String _fmt(int bytes) {
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
    return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  }
}
