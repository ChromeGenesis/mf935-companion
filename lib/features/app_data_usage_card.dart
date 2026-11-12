library;

/// "What went where" — per-app data on THIS phone, with real time ranges.
/// Android-only: the desktop app has no radios and the platform exposes
/// no such API there, so the Data page mounts this card only on Android.
///
/// Needs the system Usage-access grant (one toggle in Settings, not a
/// runtime dialog). Until granted, the card explains and deep-links.
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/app_data_usage.dart';
import '../core/platform.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

class AppDataUsageCard extends StatefulWidget {
  final AppDataUsageSource source;

  const AppDataUsageCard({super.key, this.source = const AppDataUsageSource()});

  @override
  State<AppDataUsageCard> createState() => _AppDataUsageCardState();
}

class _AppDataUsageCardState extends State<AppDataUsageCard> {
  bool? _granted;
  bool _busy = false;
  UsageRange _range = UsageRange.h24;
  List<AppNetUsage> _apps = const [];
  Map<String, List<int>> _icons = const {};
  int _total = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (isDesktop) return;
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
    // Re-check on return: the system screen is outside the app.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    _check();
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final window = await widget.source.windowFor(_range);
      final rows = await widget.source.queryNetwork(window.start, window.end);
      final merged = mergeAppUsage(
        [
          for (final r in rows)
            (
              package: r.packageName ?? 'unknown',
              rx: r.rxTotalBytesValue ?? 0,
              tx: r.txTotalBytesValue ?? 0,
            ),
        ],
        await widget.source.labelsFor({
          for (final r in rows)
            if (r.packageName != null) r.packageName!,
        }),
      );
      Map<String, List<int>> icons = const {};
      try {
        icons = await widget.source.iconsFor(
          merged.take(30).map((a) => a.packageName),
        );
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _apps = merged;
        _icons = icons;
        _total = merged.fold(0, (s, a) => s + a.total);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const SectionLabel('On this phone'),
              const Spacer(),
              if (_busy)
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(c.accentText),
                  ),
                )
              else if (_granted == true)
                InkWell(
                  onTap: _load,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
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
          const SizedBox(height: 4),
          if (_granted != true)
            _gate(context, c)
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in UsageRange.values)
                  _rangeChip(context, c, r),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_apps.length} apps · ${_fmt(_total)} in ${_range.label} · '
              'exact query window',
              style: TextStyle(color: c.textMuted, fontSize: 11.5),
            ),
            const SizedBox(height: 8),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: c.danger, fontSize: 11.5),
              )
            else if (_apps.isEmpty && !_busy)
              Text(
                'No app moved data in this window.',
                style: TextStyle(color: c.textMuted, fontSize: 12),
              )
            else
              for (final app in _apps.take(40)) _row(context, c, app),
            if (_apps.length > 40)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '+${_apps.length - 40} more in this window.',
                  style: TextStyle(color: c.textMuted, fontSize: 11),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _gate(BuildContext context, ZteColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'See exactly what each app on this phone consumed — over the '
          'last 5 minutes up to 7 days. Needs the system Usage-access '
          'toggle (one switch in Settings, granted once). Reading is '
          'fully on-device: nothing leaves the phone.',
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

  Widget _rangeChip(BuildContext context, ZteColors c, UsageRange r) {
    final active = r == _range;
    return InkWell(
      onTap: () {
        if (r == _range) return;
        setState(() => _range = r);
        _load();
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? c.accent.withAlpha(40)
              : c.surface.withAlpha(80),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active
                ? c.accent.withAlpha(120)
                : c.border.withAlpha(50),
          ),
        ),
        child: Text(
          r.label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: active ? c.accentText : c.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, ZteColors c, AppNetUsage app) {
    final icon = _icons[app.packageName];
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
                  app.detailLabel,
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

  String _fmt(int bytes) => _fmtMb(bytes / (1024 * 1024));

  String _fmtMb(double mb) {
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
    return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  }
}
