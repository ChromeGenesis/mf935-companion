library;

/// Speed-test card (SSOT): runs the [SpeedTestRunner] in Full (M-Lab
/// ndt7), Quick (fixed-size fallback) or Latency-only mode with an
/// animated live-rate meter, then shows the results with their named
/// server. First run per install asks for consent (the test consumes
/// real data); finished runs are logged and persisted to history.
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/dialogs.dart';
import '../core/signal_locator.dart';
import '../core/speed_history.dart';
import '../core/speed_test.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';
import '../core/zte_client.dart';

/// Speed-test throughput in the unit people know from Fast.com.
String _mbps(double bytesPerSec) {
  final mbps = bytesPerSec * 8 / 1e6;
  return '${mbps.toStringAsFixed(mbps < 10 ? 1 : 0)} Mbps';
}

class SpeedTestCard extends StatefulWidget {
  final bool connected;
  final void Function(String line) log;

  /// Optional modem handle: when present, each run records radio
  /// conditions at its start and end so the number can be compared
  /// later. Absent (tests, previews) simply skips the capture.
  final ZteClient? client;

  const SpeedTestCard({
    super.key,
    required this.connected,
    required this.log,
    this.client,
  });

  @override
  State<SpeedTestCard> createState() => _SpeedTestCardState();
}

class _SpeedTestCardState extends State<SpeedTestCard> {
  static const _consentKey = 'speed_test_consent';

  final _runner = SpeedTestRunner();
  SpeedPhase _phase = SpeedPhase.idle;
  double _progress = 0;
  double? _liveBps;
  SpeedTestMode _mode = SpeedTestMode.full;
  SpeedTestResult? _last;

  /// The stored record for [_last] (label + captured signal).
  SpeedRecord? _lastRecord;

  @override
  void dispose() {
    _runner.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    // First-use data-use warning: one consent, then never asked
    // again. The Full test is time-based (~10 s at line rate each
    // way), so fast links move real megabytes — the dialog says so.
    final prefs = await SharedPreferences.getInstance();
    final consented = prefs.getBool(_consentKey) ?? false;
    if (!consented && mounted) {
      final ok = await confirmAction(
        context,
        icon: Icons.speed,
        title: 'Run a speed test?',
        danger: false,
        message:
            'Full mode can use tens of MB of carrier data. Quick uses '
            'about 10 MB; latency uses almost none. Tests never run on '
            'their own.',
        confirmLabel: 'Run test',
      );
      if (!ok) return;
      await prefs.setBool(_consentKey, true);
    }

    final mode = _mode;
    // Radio conditions before the run: without this, a throughput number
    // cannot be compared with another one later.
    final start = await _sampleSignal();
    widget.log('speed test starting (${SpeedTestRunner.modeLabel(mode)})…');
    final r = await _runner.run((phase, progress, liveBps) {
      if (!mounted) return;
      setState(() {
        _phase = phase;
        _progress = progress;
        _liveBps = liveBps;
      });
    }, mode: mode);
    if (!mounted) return;
    setState(() {
      _last = r;
      _progress = 0;
      _liveBps = null;
    });
    if (r.error != null && r.error != 'cancelled') {
      widget.log('speed test failed: ${r.error}');
    } else if (r.error == 'cancelled') {
      widget.log('speed test cancelled');
    } else {
      // Persist finished runs for incident reports + best-time-of-day,
      // with the radio state at both ends of the run.
      final end = await _sampleSignal();
      final history = await SpeedHistory.load();
      final record = SpeedRecord.fromResult(
        r,
        rsrpStart: start?.$1,
        rsrpEnd: end?.$1,
        netStart: start?.$2 ?? '',
        netEnd: end?.$2 ?? '',
      );
      await history.added(record).save();
      if (mounted) setState(() => _lastRecord = record);
      widget.log(
        'speed test [${r.server}]: '
        '${r.latencyMs?.toStringAsFixed(0)} ms · '
        '${r.downloadBps == null ? '—' : _mbps(r.downloadBps!)} down · '
        '${r.uploadBps == null ? '—' : _mbps(r.uploadBps!)} up'
      );
    }
  }

  void _cancel() {
    _runner.cancel();
  }

  /// Best-effort (rsrp, network type) snapshot. Null when the modem
  /// cannot be asked — a missing capture must never fail a speed test.
  Future<(int?, String)?> _sampleSignal() async {
    final client = widget.client;
    if (client == null) return null;
    try {
      final sample = await SignalSample.fromClient(client);
      return (sample.rsrp ?? sample.rssi, sample.networkType);
    } catch (_) {
      return null;
    }
  }

  /// Mark the place this run was taken, so the same spot can be found
  /// again. The record already carries the signal; the label is the
  /// human name for that location.
  Future<void> _markSpot() async {
    final record = _lastRecord;
    if (record == null) return;
    final ctrl = TextEditingController(text: record.label);
    final label = await showGlassModal<String>(
      context,
      icon: Icons.place_outlined,
      title: 'Mark this spot',
      subtitle: "Save this location's speed and signal.",
      body: TextField(
        controller: ctrl,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(
          labelText: 'Spot name',
          hintText: 'e.g. bedroom window',
          isDense: true,
        ),
        onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(ctrl.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
    // NOTE: no ctrl.dispose() — the pop transition still owns the
    // focused field for a frame after the future completes.
    if (label == null || !mounted) return;
    final history = await SpeedHistory.load();
    final renamed = SpeedHistory([
      for (final r in history.records)
        if (r.at == record.at) r.withLabel(label) else r,
    ]);
    await renamed.save();
    setState(() => _lastRecord = renamed.records.firstWhere(
      (r) => r.at == record.at,
      orElse: () => record.withLabel(label),
    ));
    widget.log('spot marked "${label.isEmpty ? 'untitled' : label}"');
  }

  /// Cautious diagnosis (Phase 4): signal problem vs carrier congestion
  /// is only ever a hint, never a verdict.
  String? _hint() {
    final r = _last;
    if (r == null || r.downloadBps == null) return null;
    if (r.downloadBps! * 8 / 1e6 < 1) {
      return 'Under 1 Mbps. A strong signal with slow speed usually '
          'means congestion.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final running = _phase == SpeedPhase.latency ||
        _phase == SpeedPhase.download ||
        _phase == SpeedPhase.upload;
    final r = _last;

    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.speed, size: 15, color: c.accentText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'SPEED TEST',
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              if (!running)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: !widget.connected ? null : _start,
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: const Text('Run test'),
                )
              else
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _cancel,
                  icon: Icon(Icons.close, size: 15, color: c.danger),
                  label: Text(
                    'Cancel',
                    style: TextStyle(color: c.danger, fontSize: 12),
                  ),
                ),
            ],
          ),
          if (running) ...[
            const SizedBox(height: 12),
            _SpeedProgress(
              phase: _phase,
              progress: _progress,
              liveBps: _liveBps,
            ),
          ],
          if (!running) ...[
            const SizedBox(height: 10),
            PillSwitcher<SpeedTestMode>(
              expanded: true,
              options: const [
                PillOption(
                  value: SpeedTestMode.full,
                  label: 'Full',
                  icon: Icons.hub_outlined,
                ),
                PillOption(
                  value: SpeedTestMode.quick,
                  label: 'Quick',
                  icon: Icons.bolt_outlined,
                ),
                PillOption(
                  value: SpeedTestMode.latency,
                  label: 'Latency',
                  icon: Icons.timelapse_outlined,
                ),
              ],
              selected: _mode,
              onChanged: (m) => setState(() => _mode = m),
            ),
            const SizedBox(height: 6),
            Text(
              SpeedTestRunner.modeHint(_mode),
              style: TextStyle(color: c.textMuted, fontSize: 11.5),
            ),
          ],
          if (!running && r != null) ...[
            const SizedBox(height: 12),
            _resultStrip(c, r),
            if (r.server.isNotEmpty && r.error == null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    r.provenance == 'ndt7'
                        ? Icons.verified_outlined
                        : Icons.warning_amber_outlined,
                    size: 12,
                    color: c.textMuted,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      r.server,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.textMuted, fontSize: 10.5),
                    ),
                  ),
                ],
              ),
            ],
            if (r.error != null) ...[
              const SizedBox(height: 8),
              Text(
                r.error == 'cancelled'
                    ? 'Cancelled. No result saved.'
                    : 'Test failed. ${r.error}',
                style: TextStyle(
                  color: r.error == 'cancelled' ? c.textMuted : c.danger,
                  fontSize: 11.5,
                ),
              ),
            ],
            if (_lastRecord != null &&
                (_lastRecord!.hasSignal || _lastRecord!.label.isNotEmpty)) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _lastRecord!.label.isEmpty
                          ? (_lastRecord!.signalLine.isEmpty
                              ? 'Unmarked spot'
                              : _lastRecord!.signalLine)
                          : [
                              _lastRecord!.label,
                              if (_lastRecord!.signalLine.isNotEmpty)
                                _lastRecord!.signalLine,
                            ].join(' · '),
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('speed-test-mark-spot'),
                    tooltip: _lastRecord!.label.isEmpty
                        ? 'Mark this spot'
                        : 'Rename spot',
                    visualDensity: VisualDensity.compact,
                    onPressed: _markSpot,
                    icon: Icon(
                      _lastRecord!.label.isEmpty
                          ? Icons.place_outlined
                          : Icons.place,
                      size: 18,
                      color: c.accentText,
                    ),
                  ),
                ],
              ),
            ],
            if (_hint() != null) ...[
              const SizedBox(height: 8),
              Text(
                _hint()!,
                style: TextStyle(
                  color: c.textSecondary,
                  fontSize: 11.5,
                  height: 1.35,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _resultStrip(ZteColors c, SpeedTestResult r) {
    final stats = <(String, String)>[
      if (r.jitterMs != null) ...[
        (
          r.latencyMs == null ? '—' : '${r.latencyMs!.toStringAsFixed(0)} ms',
          'latency',
        ),
        ('${r.jitterMs!.toStringAsFixed(1)} ms', 'jitter'),
      ] else ...[
        (
          r.latencyMs == null ? '—' : '${r.latencyMs!.toStringAsFixed(0)} ms',
          'latency',
        ),
        (
          r.downloadBps == null ? '—' : _mbps(r.downloadBps!),
          'download',
        ),
        (r.uploadBps == null ? '—' : _mbps(r.uploadBps!), 'upload'),
      ],
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < stats.length; i++) ...[
          if (i > 0)
            Container(
              width: 1,
              height: 28,
              margin: const EdgeInsets.symmetric(horizontal: 12),
              color: c.borderSubtle,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    stats[i].$1,
                    maxLines: 1,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  stats[i].$2,
                  style: TextStyle(color: c.textMuted, fontSize: 10.5),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Compact live progress: phase, rate and a thin bar. The old 148px
/// ring looked like a dashboard toy and left less room for the result.
class _SpeedProgress extends StatelessWidget {
  final SpeedPhase phase;
  final double progress;
  final double? liveBps;

  const _SpeedProgress({
    required this.phase,
    required this.progress,
    required this.liveBps,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final showRate =
        (phase == SpeedPhase.download || phase == SpeedPhase.upload) &&
        liveBps != null;
    final pct = (progress.clamp(0.0, 1.0) * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                SpeedTestRunner.phaseLabel(phase),
                style: TextStyle(color: c.textSecondary, fontSize: 12),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              showRate ? _mbps(liveBps!) : '$pct%',
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            minHeight: 6,
            backgroundColor: c.borderSubtle,
            valueColor: AlwaysStoppedAnimation(c.accent),
          ),
        ),
      ],
    );
  }
}
