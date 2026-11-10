library;

/// Monitoring + battery card (SSOT): Desk/Travel mode, low-battery
/// threshold, notification toggles, and the drain-rate readout.
/// Self-contained prefs I/O; notifies [onChanged] after a save so the
/// shell can restart the poller with the new interval.
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/monitor_modes.dart';
import '../core/charge_plug.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

const _lowOptions = <int>[10, 15, 20, 25, 30];
const _targetOptions = <int>[60, 70, 80, 85, 90];
const _resumeOptions = <int>[50, 60, 70];

class MonitorModesCard extends StatefulWidget {
  final VoidCallback? onChanged;

  const MonitorModesCard({super.key, this.onChanged});

  @override
  State<MonitorModesCard> createState() => _MonitorModesCardState();
}

class _MonitorModesCardState extends State<MonitorModesCard> {
  MonitorSettings _settings = const MonitorSettings();
  ChargePlugConfig _plug = const ChargePlugConfig();
  final _hostCtrl = TextEditingController();
  String? _plugTest;
  List<BatterySample> _samples = const [];
  bool _ready = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    MonitorSettings s;
    ChargePlugConfig plug;
    List<BatterySample> samples = const [];
    try {
      s = await MonitorSettings.load();
      plug = await ChargePlugConfig.load();
      final prefs = await SharedPreferences.getInstance();
      samples = BatterySamples.decode(prefs.getString(BatterySamples.key));
    } catch (_) {
      s = const MonitorSettings();
      plug = const ChargePlugConfig();
    }
    if (mounted) {
      setState(() {
        _settings = s;
        _plug = plug;
        if (_hostCtrl.text.isEmpty) _hostCtrl.text = plug.host;
        _samples = samples;
        _ready = true;
      });
    }
  }

  Future<void> _save(MonitorSettings s) async {
    final modeChanged = s.mode != _settings.mode;
    setState(() {
      _settings = s;
      _busy = true;
    });
    try {
      await s.save();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
    if (modeChanged) widget.onChanged?.call();
  }

  Future<void> _savePlug(ChargePlugConfig p) async {
    setState(() {
      _plug = p;
      _plugTest = null;
      _busy = true;
    });
    try {
      await p.save();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
    widget.onChanged?.call();
  }

  /// Pings the plug and reports its relay state inline — proves the IP
  /// and API generation before the automation ever depends on them.
  Future<void> _testPlug() async {
    final cfg = ChargePlugConfig(
      enabled: _plug.enabled,
      host: _hostCtrl.text.trim(),
      api: _plug.api,
      resumePercent: _plug.resumePercent,
    );
    setState(() => _plugTest = '…');
    final state = await ChargePlugClient(cfg).readRelay();
    if (mounted) {
      setState(() => _plugTest =
          state == null ? 'unreachable' : (state ? 'on' : 'off'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final s = _settings;
    final drain = drainPerHour(_samples);
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: c.accent.withAlpha(30),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: c.accent.withAlpha(90)),
                ),
                child: Icon(
                  s.mode == MonitorMode.desk
                      ? Icons.desktop_windows_outlined
                      : Icons.luggage_outlined,
                  size: 17,
                  color: c.accentText,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(child: SectionLabel('Monitoring & battery')),
              if (_busy)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.accentText,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (!_ready)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(10),
                child: CircularProgressIndicator(),
              ),
            )
          else ...[
            PillSwitcher<MonitorMode>(
              expanded: true,
              options: const [
                PillOption(
                  value: MonitorMode.desk,
                  label: 'Desk',
                  icon: Icons.desktop_windows_outlined,
                ),
                PillOption(
                  value: MonitorMode.travel,
                  label: 'Travel',
                  icon: Icons.luggage_outlined,
                ),
              ],
              selected: s.mode,
              onChanged: (m) => _save(
                MonitorSettings(
                  mode: m,
                  lowBatteryPercent: s.lowBatteryPercent,
                  lowBatteryNotify: s.lowBatteryNotify,
                  fullBatteryNotify: s.fullBatteryNotify,
                  chargeTargetPercent: s.chargeTargetPercent,
                  chargeTargetNotify: s.chargeTargetNotify,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              monitorModeBlurb(s.mode),
              style: TextStyle(color: c.textMuted, fontSize: 11.5),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.battery_std_outlined, size: 15, color: c.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          'Drain rate',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      const ExplainTip(
                        title: 'Drain rate',
                        body:
                            'Battery percent lost per hour, computed from '
                            'samples the poller records on every tick while '
                            'the MiFi is unplugged. Needs at least two '
                            'samples spanning 5+ minutes — until then it '
                            'says "collecting…" rather than guessing. '
                            '"Holding charge" means the level is flat or '
                            'rising. Travel mode slows sampling, so the '
                            'estimate reacts slower there too.',
                      ),
                    ],
                  ),
                ),
                Text(
                  drain == null
                      ? 'collecting…'
                      : drain <= 0
                      ? 'holding charge'
                      : '${drain.toStringAsFixed(1)}%/h',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Low-battery alert at',
                    style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                  ),
                ),
                PillSwitcher<int>(
                  options: [
                    for (final p in _lowOptions)
                      PillOption(value: p, label: '$p%'),
                  ],
                  selected: s.lowBatteryPercent,
                  onChanged: (p) => _save(
                    MonitorSettings(
                      mode: s.mode,
                      lowBatteryPercent: p,
                      lowBatteryNotify: s.lowBatteryNotify,
                      fullBatteryNotify: s.fullBatteryNotify,
                      chargeTargetPercent: s.chargeTargetPercent,
                      chargeTargetNotify: s.chargeTargetNotify,
                    ),
                  ),
                ),
              ],
            ),
            _toggleRow(
              c,
              'Low-battery toast',
              s.lowBatteryNotify,
              (v) => _save(
                MonitorSettings(
                  mode: s.mode,
                  lowBatteryPercent: s.lowBatteryPercent,
                  lowBatteryNotify: v,
                  fullBatteryNotify: s.fullBatteryNotify,
                  chargeTargetPercent: s.chargeTargetPercent,
                  chargeTargetNotify: s.chargeTargetNotify,
                ),
              ),
            ),
            _toggleRow(
              c,
              'Full + held-at-100% toast',
              s.fullBatteryNotify,
              (v) => _save(
                MonitorSettings(
                  mode: s.mode,
                  lowBatteryPercent: s.lowBatteryPercent,
                  lowBatteryNotify: s.lowBatteryNotify,
                  fullBatteryNotify: v,
                  chargeTargetPercent: s.chargeTargetPercent,
                  chargeTargetNotify: s.chargeTargetNotify,
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          'Charge target',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      const ExplainTip(
                        title: 'Charge target',
                        body:
                            'The MiFi cannot stop charging itself — no '
                            'firmware command cuts the charge circuit. At '
                            'the target the app toasts "unplug" instead, '
                            'and escalates if it stays plugged 30+ min. '
                            '100% is covered by the full-battery toast.',
                      ),
                    ],
                  ),
                ),
                PillSwitcher<int>(
                  options: [
                    for (final p in _targetOptions)
                      PillOption(value: p, label: '$p%'),
                  ],
                  selected: s.chargeTargetPercent,
                  onChanged: (p) => _save(
                    MonitorSettings(
                      mode: s.mode,
                      lowBatteryPercent: s.lowBatteryPercent,
                      lowBatteryNotify: s.lowBatteryNotify,
                      fullBatteryNotify: s.fullBatteryNotify,
                      chargeTargetPercent: p,
                      chargeTargetNotify: s.chargeTargetNotify,
                    ),
                  ),
                ),
              ],
            ),
            _toggleRow(
              c,
              'Charge-target toast',
              s.chargeTargetNotify,
              (v) => _save(
                MonitorSettings(
                  mode: s.mode,
                  lowBatteryPercent: s.lowBatteryPercent,
                  lowBatteryNotify: s.lowBatteryNotify,
                  fullBatteryNotify: s.fullBatteryNotify,
                  chargeTargetPercent: s.chargeTargetPercent,
                  chargeTargetNotify: v,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.power_outlined, size: 15, color: c.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          'Smart plug cuts charger',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      const ExplainTip(
                        title: 'Smart plug automation',
                        body:
                            'True automatic charge limiting: a Shelly plug '
                            'on this Wi-Fi powers the MiFi charger. The '
                            'poller cuts it at your charge target and '
                            'restores it at the resume level. Needs the '
                            'plug IP below and its local API on (no cloud). '
                            'A dead plug fails safe — charging continues.',
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _plug.enabled,
                  activeThumbColor: c.accentText,
                  onChanged: (v) => _savePlug(
                    ChargePlugConfig(
                      enabled: v,
                      host: _hostCtrl.text.trim(),
                      api: _plug.api,
                      resumePercent: _plug.resumePercent,
                    ),
                  ),
                ),
              ],
            ),
            if (_plug.enabled) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hostCtrl,
                      keyboardType: TextInputType.text,
                      style: TextStyle(
                          color: c.textPrimary, fontSize: 12.5),
                      decoration: InputDecoration(
                        filled: false,
                        isDense: true,
                        labelText: 'Plug IP (e.g. 192.168.0.50)',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                      ),
                      onSubmitted: (_) => _savePlug(
                        ChargePlugConfig(
                          enabled: true,
                          host: _hostCtrl.text.trim(),
                          api: _plug.api,
                          resumePercent: _plug.resumePercent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PillSwitcher<PlugApi>(
                    options: [
                      for (final a in PlugApi.values)
                        PillOption(value: a, label: plugApiLabel(a)),
                    ],
                    selected: _plug.api,
                    onChanged: (a) => _savePlug(
                      ChargePlugConfig(
                        enabled: true,
                        host: _hostCtrl.text.trim(),
                        api: a,
                        resumePercent: _plug.resumePercent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Resume charging at',
                      style: TextStyle(
                          color: c.textSecondary, fontSize: 12.5),
                    ),
                  ),
                  PillSwitcher<int>(
                    options: [
                      for (final p in _resumeOptions)
                        PillOption(value: p, label: '$p%'),
                    ],
                    selected: _plug.resumePercent,
                    onChanged: (p) => _savePlug(
                      ChargePlugConfig(
                        enabled: true,
                        host: _hostCtrl.text.trim(),
                        api: _plug.api,
                        resumePercent: p,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  InkWell(
                    onTap: _testPlug,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Text(
                        'Test plug',
                        style: TextStyle(
                          color: c.accentText,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  if (_plugTest != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      _plugTest == '…'
                          ? 'probing…'
                          : 'plug reports: $_plugTest',
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _toggleRow(
    ZteColors c,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(color: c.textSecondary, fontSize: 12.5),
          ),
        ),
        Switch(
          value: value,
          activeThumbColor: c.accentText,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
