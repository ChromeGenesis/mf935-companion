library;

/// "What went where" as its own tab, on both platforms — each showing
/// what its OS actually exposes:
///
/// - Android: per-app mobile + Wi-Fi bytes over exact windows (5m–7d or
///   custom), with search, hide-system toggle, sort, real icons + labels,
///   and foreground screen time. Needs the system Usage-access grant.
/// - Desktop (Linux): live per-process up/down rates from kernel
///   counters (`/proc/<pid>/net/dev`), no root for own processes.
///   Cumulative history needs privileges the app will not ask for, so
///   the tab says live-only instead of faking totals.
///
/// Fully on-device in both cases: nothing leaves the machine.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/app_data_usage.dart';
import '../core/pc_usage.dart';
import '../core/platform.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

enum _Sort { total, down, up }

class AppUsageTab extends StatefulWidget {
  final AppDataUsageSource source;

  const AppUsageTab({super.key, this.source = const AppDataUsageSource()});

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
  String? _error;
  final _searchCtrl = TextEditingController();

  // Desktop live state.
  List<ProcTraffic>? _pcTraffic;
  Timer? _pcTimer;
  List<ProcNetSample> _prev = const [];

  @override
  void initState() {
    super.initState();
    if (isDesktop) {
      _startPcPoll();
    } else {
      _check();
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
      final packages = {
        for (final r in rows)
          if (r.packageName != null) r.packageName!,
      };
      final results = await Future.wait([
        widget.source.labelsFor(packages),
        widget.source.iconsFor(packages.take(40)),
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
      if (!mounted) return;
      setState(() {
        _apps = merged;
        _icons = results[1] as Map<String, List<int>>;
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
    _prev = snapshotAll();
    _pcTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final now = snapshotAll();
      final diff = diffSnapshots(_prev, now, const Duration(seconds: 2));
      _prev = now;
      if (mounted) setState(() => _pcTraffic = diff);
    });
  }

  // ------------------------------------------------------------- UI -----

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SectionLabel('Data usage'),
            const Spacer(),
            if (_busy && !isDesktop)
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(c.accentText),
                ),
              )
            else if (_granted == true && !isDesktop)
              InkWell(
                onTap: _load,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(
                    'Refresh',
                    style: TextStyle(
                      color: c.accentText,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (isDesktop)
          Expanded(child: _pcList(c))
        else if (_granted != true)
          GlassCard(
            padding: const EdgeInsets.all(14),
            child: _gate(c),
          )
        else
          Expanded(child: _androidBody(c)),
      ],
    );
  }

  Widget _gate(ZteColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'See exactly what each app on this phone consumed — over the '
          'last 5 minutes up to 7 days, or any custom span. Needs the '
          'system Usage-access toggle (one switch in Settings, granted '
          'once). Reading is fully on-device: nothing leaves the phone.',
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
              'Short windows are approximate: edge buckets are dropped '
              'while the live one is still open.',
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

  Widget _pcList(ZteColors c) {
    final traffic = _pcTraffic;
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Live per-process rates on this PC — no root, own processes. '
            'Cumulative history needs privileges this app will not ask for.',
            style: TextStyle(color: c.textMuted, fontSize: 11.5),
          ),
          const SizedBox(height: 8),
          if (traffic == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Sampling processes…',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
            )
          else if (traffic.where((t) => t.rate > 0).isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Quiet right now — no process moved data in the window.',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              ),
            )
          else
            Expanded(
              child: ListView(
                children: [
                  for (final t
                      in traffic.where((t) => t.rate > 0).take(25))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              procDisplayName(t.name, t.pid),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '↓${_fmt(t.rxPerSec.round())}/s '
                            '↑${_fmt(t.txPerSec.round())}/s',
                            style: TextStyle(
                              color: c.textMuted,
                              fontSize: 10.5,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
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

  Widget _appRow(ZteColors c, AppNetUsage app) {
    final icon = _icons[app.packageName];
    final screen = _screenMs[app.packageName];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          if (icon != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                Uint8List.fromList(icon),
                width: 30,
                height: 30,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            )
          else
            Container(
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
            ),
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
