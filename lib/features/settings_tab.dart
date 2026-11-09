library;

/// Settings tab (SSOT): the device-management surface, decluttered into
/// collapsible glass sections. Connection + Appearance stay on the
/// surface (the things people actually touch); Power & device,
/// Monitoring, Reports and Advanced fold away behind quiet headers —
/// every card still exists, nothing was removed. Also archives the
/// verbose raw USSD balance replies that used to clutter the primary
/// screen, and hosts the theme mode + accent color switchers.
import 'dart:async';

import 'package:flutter/material.dart';

import '../core/capability.dart';
import '../core/conn_timeline.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import '../core/zte_client.dart';
import '../main.dart' show ZteApp;
import 'advanced_card.dart';
import 'dashboard_panels.dart';
import 'device_intel_card.dart';
import 'incident_card.dart';
import 'timeline_card.dart';
import 'monitor_modes_card.dart';
import 'smart_alerts_card.dart';
import 'status_devices.dart';

class SettingsTab extends StatefulWidget {
  final ZteClient client;
  final bool connected;

  // Connection panel state (owned by the shell, shared with Status).
  final TextEditingController ipCtrl;
  final TextEditingController passCtrl;
  final bool busy;
  final int cooldownLeft;
  final String loginMessage;
  final bool? loginOk;
  final VoidCallback onLogin;
  final VoidCallback onTest;
  final VoidCallback onPasswordSubmit;

  // Diagnostics panel state (owned by the shell).
  final List<String> logLines;
  final VoidCallback onClearLog;

  /// Connection timeline entries (newest first) and its clear action.
  final List<ConnEvent> timelineEvents;
  final VoidCallback onClearTimeline;
  final Future<void> Function() onExportDiagnostics;
  final VoidCallback onTestAlert;
  final Map<String, String> unsupported;

  // Raw balance-reply archive (owned by the shell, fed by StatusTab).
  final List<String> balanceRawLog;
  final VoidCallback onClearBalanceLog;

  final void Function(String) log;

  /// Route a native toast (dashboard-owned).
  final Future<void> Function(String title, String body) notify;

  /// Restart polling (monitor mode changed interval/toggles).
  final VoidCallback? onMonitorChanged;

  /// Smart-alert toggles changed: refresh the cached copy the
  /// poller tick evaluates against.
  final VoidCallback? onSmartAlertsChanged;

  /// Re-apply the loopback API toggle immediately.
  final VoidCallback? onApiChanged;

  /// Report a firmware rejection once so the shell can latch it in the
  /// capability matrix instead of retrying.
  final void Function(String goformId, String reason)? onUnsupported;

  const SettingsTab({
    super.key,
    required this.client,
    required this.connected,
    required this.ipCtrl,
    required this.passCtrl,
    required this.busy,
    required this.cooldownLeft,
    required this.loginMessage,
    required this.loginOk,
    required this.onLogin,
    required this.onTest,
    required this.onPasswordSubmit,
    required this.logLines,
    required this.onClearLog,
    required this.timelineEvents,
    required this.onClearTimeline,
    required this.onExportDiagnostics,
    required this.onTestAlert,
    required this.balanceRawLog,
    required this.onClearBalanceLog,
    required this.log,
    required this.notify,
    this.onMonitorChanged,
    this.onSmartAlertsChanged,
    this.onApiChanged,
    this.unsupported = const {},
    this.onUnsupported,
  });

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  // Power management (relocated from the Status tab).
  String _powerSave = '';
  String _wifiCoverage = '';
  int? _wifiSleepMinutes; // null = firmware did not report
  bool _powerBusy = false;

  @override
  void initState() {
    super.initState();
    if (widget.connected) _loadPowerSave();
  }

  @override
  void didUpdateWidget(SettingsTab old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) _loadPowerSave();
  }

  Future<void> _loadPowerSave() async {
    if (!widget.connected) return;
    try {
      final results = await (
        widget.client.getPowerSave(),
        widget.client.getWifiCoverage(),
        widget.client.getWifiSleepMinutes(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _powerSave = results.$1;
        _wifiCoverage = results.$2;
        _wifiSleepMinutes = results.$3;
      });
    } catch (e) {
      widget.log('power settings load failed: $e');
    }
  }

  /// One-line outcome of the last power apply, rendered inside the card.
  String? _powerStatus;
  bool _powerStatusError = false;

  void _setPowerStatus(String line, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _powerStatus = line;
      _powerStatusError = error;
    });
  }

  /// Battery saver applies the moment a preset is picked; the card
  /// verifies with a read-back so the line states the firmware's truth,
  /// not the app's hope.
  Future<void> _onPowerSavePicked(String mode) async {
    if (!widget.connected || _powerBusy) return;
    setState(() => _powerSave = mode);
    _setPowerStatus('Applying battery saver…');
    setState(() => _powerBusy = true);
    try {
      final ok = await widget.client.setPowerSave(mode);
      if (!ok) {
        widget.onUnsupported?.call(
          'SET_AUTO_POWER_SAVE',
          'result=error on mode "$mode"',
        );
        _setPowerStatus(
          'Firmware rejected battery saver "$mode" — nothing changed.',
          error: true,
        );
        widget.log(
          formatCommandFailure(
            command: 'SET_AUTO_POWER_SAVE',
            result: 'error',
            next: 'Left at the previous mode.',
          ),
        );
      } else {
        final read = await widget.client.getPowerSave();
        _setPowerStatus(
          'Battery saver applied — device reports '
          '"${batterySaverLabel(read.isEmpty ? mode : read)}".',
        );
        widget.log('battery saver set to "${batterySaverLabel(mode)}"');
      }
    } catch (e) {
      _setPowerStatus('Battery saver write failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _powerBusy = false);
    }
  }

  /// Wi-Fi coverage applies immediately. A change restarts the WLAN
  /// (the goform endpoints hiccup for a few seconds — probed live), so
  /// the verification read waits and retries before claiming success.
  Future<void> _onCoveragePicked(String mode) async {
    if (!widget.connected || _powerBusy) return;
    setState(() => _wifiCoverage = mode);
    _setPowerStatus('Applying coverage — the Wi-Fi radio restarts…');
    setState(() => _powerBusy = true);
    try {
      final ok = await widget.client.setWifiCoverage(mode);
      if (!ok) {
        widget.onUnsupported?.call(
          'SET_WIFI_COVERAGE',
          'result=error on mode "$mode"',
        );
        _setPowerStatus(
          'Firmware rejected coverage "$mode" — nothing changed.',
          error: true,
        );
        widget.log(
          formatCommandFailure(
            command: 'SET_WIFI_COVERAGE',
            result: 'error',
            next: 'Left at the previous mode.',
          ),
        );
      } else {
        // The radio is bouncing; give it a beat, then verify with
        // retries so "applied" means the device agrees.
        String? read;
        for (var attempt = 0; attempt < 4; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 3));
          try {
            read = await widget.client.getWifiCoverage();
            if (read.isNotEmpty) break;
          } catch (_) {
            // Mid-restart hiccup — keep retrying.
          }
        }
        if (read == null || read.isEmpty) {
          _setPowerStatus(
            'Coverage change sent. The device is restarting its Wi-Fi — '
            'the new mode will show after it reconnects.',
          );
          widget.log('Wi-Fi coverage → "$mode" (read-back pending restart)');
        } else {
          final confirmed = normalizeWifiCoverageMode(read) == mode;
          _setPowerStatus(
            confirmed
                ? 'Coverage applied — device reports '
                    '"${_coverageLabel(read)}".'
                : 'Coverage sent, but device reports '
                    '"${_coverageLabel(read)}" — change may not have stuck.',
            error: !confirmed,
          );
          widget.log('Wi-Fi coverage set to "$mode" (read back "$read")');
        }
      }
    } catch (e) {
      _setPowerStatus('Coverage write failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _powerBusy = false);
    }
  }

  /// Wi-Fi sleep applies the moment a preset is picked (same verify
  /// pattern; the timer change may also bounce the radio briefly).
  Future<void> _onSleepPicked(int minutes) async {
    if (!widget.connected || _powerBusy) return;
    setState(() => _wifiSleepMinutes = minutes);
    _setPowerStatus('Applying Wi-Fi sleep…');
    setState(() => _powerBusy = true);
    try {
      final ok = await widget.client.setWifiSleep(minutes);
      if (!ok) {
        widget.onUnsupported?.call(
          'SET_WIFI_SLEEP',
          'result=error on ${minutes}m',
        );
        _setPowerStatus(
          'Firmware rejected Wi-Fi sleep ${minutes}m — nothing changed.',
          error: true,
        );
        widget.log(
          formatCommandFailure(
            command: 'SET_WIFI_SLEEP',
            result: 'error',
            next: 'Left at the previous timer.',
          ),
        );
      } else {
        int? read;
        for (var attempt = 0; attempt < 3; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 2));
          try {
            read = await widget.client.getWifiSleepMinutes();
            if (read != null) break;
          } catch (_) {}
        }
        _setPowerStatus(
          read == null
              ? 'Wi-Fi sleep set to $minutes min.'
              : read == minutes
              ? 'Wi-Fi sleep applied — device reports ${minutes}m.'
              : 'Sleep sent, but device reports ${read}m.',
          error: read != null && read != minutes,
        );
        widget.log('Wi-Fi sleep set to $minutes min');
      }
    } catch (e) {
      _setPowerStatus('Wi-Fi sleep write failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _powerBusy = false);
    }
  }

  static String _coverageLabel(String raw) => wifiCoverageOptions
      .firstWhere(
        (o) => o.$1 == normalizeWifiCoverageMode(raw),
        orElse: () => ('', raw, ''),
      )
      .$2;

  Future<void> _devicePowerAction(String kind) async {
    final confirm = await confirmAction(
      context,
      icon: kind == 'reboot' ? Icons.restart_alt : Icons.power_settings_new,
      title: kind == 'reboot' ? 'Reboot the MiFi?' : 'Shut down?',
      message: kind == 'reboot'
          ? 'WiFi drops for ~1 minute, then it comes back. The app will keep polling.'
          : 'The MiFi turns OFF. You will need to power it on physically.',
      confirmLabel: kind == 'reboot' ? 'Reboot' : 'Shut down',
    );
    if (!confirm) return;
    try {
      final raw = kind == 'reboot'
          ? await widget.client.reboot()
          : await widget.client.shutdown();
      widget.log('$kind sent. Modem said: $raw');
    } catch (e) {
      // Reboot/shutdown kills the HTTP connection mid-reply — a transport
      // error here usually MEANS it worked.
      widget.log('$kind sent (connection dropped as expected: $e)');
    }
  }

  @override
  Widget build(BuildContext context) {
    final conn = ConnectionPanel(
      ipCtrl: widget.ipCtrl,
      passCtrl: widget.passCtrl,
      busy: widget.busy,
      cooldownLeft: widget.cooldownLeft,
      connected: widget.connected,
      loginMessage: widget.loginMessage,
      loginOk: widget.loginOk,
      onLogin: widget.onLogin,
      onTest: widget.onTest,
      onPasswordSubmit: widget.onPasswordSubmit,
    );
    final timeline = TimelineCard(
      events: widget.timelineEvents,
      onClear: widget.onClearTimeline,
    );
    final log = DiagnosticsPanel(
      lines: widget.logLines,
      onClear: widget.onClearLog,
      onExport: widget.onExportDiagnostics,
      onTestAlert: widget.onTestAlert,
      unsupported: widget.unsupported,
    );

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 720;
          final deviceActions = DeviceActionsCard(
            connected: widget.connected,
            onAction: _devicePowerAction,
          );
          final wifi = _WifiAccessCard(
            client: widget.client,
            connected: widget.connected,
            log: widget.log,
            onUnsupported: widget.onUnsupported,
          );
          final power = PowerCard(
            powerSave: _powerSave,
            wifiCoverage: _wifiCoverage,
            wifiSleepMinutes: _wifiSleepMinutes,
            busy: _powerBusy,
            connected: widget.connected,
            statusLine: _powerStatus,
            statusIsError: _powerStatusError,
            onPowerSaveChanged: _onPowerSavePicked,
            onCoverageChanged: _onCoveragePicked,
            onSleepChanged: _onSleepPicked,
          );
          final rawLog = GlassCard(
            padding: const EdgeInsets.all(14),
            child: _BalanceRawLog(
              lines: widget.balanceRawLog,
              onClear: widget.onClearBalanceLog,
            ),
          );
          const appearance = _AppearanceCard();
          final intel = DeviceIntelCard(
            client: widget.client,
            connected: widget.connected,
            log: widget.log,
            notify: widget.notify,
          );
          final monitors = MonitorModesCard(
            onChanged: widget.onMonitorChanged,
          );
          final incident = IncidentCard(
            client: widget.client,
            connected: widget.connected,
            logLines: widget.logLines,
            unsupported: widget.unsupported,
            log: widget.log,
          );
          final advanced = AdvancedCard(
            client: widget.client,
            connected: widget.connected,
            log: widget.log,
            onApiChanged: widget.onApiChanged,
          );

          // Two surfaces stay on the surface (Connection, Appearance,
          // Device actions); everything else folds into four quiet
          // sections so the page reads calm while keeping every card.
          Widget section(String title, IconData icon, List<Widget> children) =>
              _SettingsSection(title: title, icon: icon, children: children);

          final sections = Column(
            children: [
              section('Power & device', Icons.router_outlined, [
                power,
                intel,
              ]),
              const SizedBox(height: 12),
              section('Monitoring', Icons.notifications_outlined, [
                SmartAlertsCard(
                  onChanged: widget.onSmartAlertsChanged,
                ),
                monitors,
              ]),
              const SizedBox(height: 12),
              section('Reports', Icons.description_outlined, [
                incident,
                timeline,
              ]),
              const SizedBox(height: 12),
              section('Advanced', Icons.tune, [
                advanced,
                rawLog,
                SizedBox(height: 260, child: log),
              ]),
            ],
          );

          if (wide) {
            return Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: conn),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        children: [
                          appearance,
                          const SizedBox(height: 10),
                          deviceActions,
                          const SizedBox(height: 10),
                          wifi,
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                sections,
              ],
            );
          }
          return Column(
            children: [
              conn,
              const SizedBox(height: 10),
              appearance,
              const SizedBox(height: 10),
              deviceActions,
              const SizedBox(height: 10),
              wifi,
              const SizedBox(height: 10),
              sections,
            ],
          );
        },
      ),
    );
  }
}

/// A collapsible glass group. Header: icon chip + title + rotating
/// chevron; content folds away with an eased cross-fade so the page
/// opens calm and expands on demand.
class _SettingsSection extends StatefulWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;

  const _SettingsSection({
    required this.title,
    required this.icon,
    required this.children,
  });

  @override
  State<_SettingsSection> createState() => _SettingsSectionState();
}

class _SettingsSectionState extends State<_SettingsSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: c.accent.withAlpha(26),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: c.accent.withAlpha(80)),
                    ),
                    child: Icon(widget.icon, size: 16, color: c.accentText),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.title,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      Icons.expand_more,
                      size: 19,
                      color: c.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 180),
            sizeCurve: Curves.easeOut,
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < widget.children.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    widget.children[i],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Raw USSD/balance reply archive: verbose modem chatter lives here, out
/// of the primary screen. Only parsed results surface on Status.
class _BalanceRawLog extends StatelessWidget {
  final List<String> lines;
  final VoidCallback onClear;

  const _BalanceRawLog({required this.lines, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(child: SectionLabel('Raw data log')),
            InkWell(
              onTap: lines.isEmpty ? null : onClear,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text(
                  'clear',
                  style: TextStyle(color: c.textMuted, fontSize: 11.5),
                ),
              ),
            ),
          ],
        ),
        if (lines.isEmpty)
          Text(
            'No raw replies yet — every balance dial (MTN *323*4#, '
            'Airtel *323*1#) is archived here, '
            'full modem text, newest first. The Status card shows only '
            'parsed results.',
            style: TextStyle(color: c.textMuted, fontSize: 12),
          )
        else ...[
          Text(
            '${lines.length} entr${lines.length == 1 ? 'y' : 'ies'} — newest first.',
            style: TextStyle(color: c.textMuted, fontSize: 11.5),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: SingleChildScrollView(
              child: SelectableText(
                lines.join('\n\n'),
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 11.5,
                  height: 1.55,
                  color: c.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Appearance card: Light / Dark / Auto theme switcher plus the accent
/// palette picker. Both choices persist app-wide (see [ZteApp]). The
/// mode switcher drops below the label on narrow phones so the
/// "Appearance" title never wraps.
class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard();

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    // No saved choice yet → Auto. Fresh installs follow the system.
    final mode = ZteApp.maybeMode(context) ?? ThemeMode.system;
    final accent = ZteApp.maybeAccent(context) ?? ZteAccent.amber;
    final label = Row(
      mainAxisSize: MainAxisSize.min,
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
            switch (mode) {
              ThemeMode.light => Icons.light_mode_outlined,
              ThemeMode.dark => Icons.dark_mode_outlined,
              _ => Icons.brightness_auto_outlined,
            },
            size: 17,
            color: c.accentText,
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Appearance',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                switch (mode) {
                  ThemeMode.light => 'Light theme',
                  ThemeMode.dark => 'Dark theme',
                  _ => 'Auto · follows system',
                },
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.textMuted, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ],
    );
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (ctx, cons) {
              // Narrow (<400px): stack the switcher full-width underneath
              // so it never squeezes the title onto two lines.
              if (cons.maxWidth < 400) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    label,
                    const SizedBox(height: 10),
                    _ThemeSwitcher(selected: mode),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 8),
                  Expanded(child: _ThemeSwitcher(selected: mode)),
                ],
              );
            },
          ),
          Divider(color: c.borderSubtle, height: 22),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Accent color',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                accent.label,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              for (final a in ZteAccent.values)
                _AccentDot(accent: a, selected: a == accent),
            ],
          ),
        ],
      ),
    );
  }
}

/// One accent swatch. Selected = primary-colored ring + tick.
class _AccentDot extends StatelessWidget {
  final ZteAccent accent;
  final bool selected;

  const _AccentDot({required this.accent, required this.selected});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GestureDetector(
      onTap: () => ZteApp.setAccent(context, accent),
      child: Tooltip(
        message: accent.label,
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: accent.color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? c.textPrimary : c.borderSubtle,
              width: selected ? 2.5 : 1,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check,
                  size: 15,
                  color: accent.color.computeLuminance() > 0.55
                      ? Colors.black
                      : Colors.white,
                )
              : null,
        ),
      ),
    );
  }
}

/// Theme switcher shell: resolves [ZteApp.setThemeMode] with the real
/// context at tap time (a const switcher subtree cannot).
class _ThemeSwitcher extends StatelessWidget {
  final ThemeMode selected;

  const _ThemeSwitcher({required this.selected});

  @override
  Widget build(BuildContext context) {
    return PillSwitcher<ThemeMode>(
      expanded: true,
      options: const [
        PillOption(
          value: ThemeMode.light,
          label: 'Light',
          icon: Icons.light_mode_outlined,
        ),
        PillOption(
          value: ThemeMode.dark,
          label: 'Dark',
          icon: Icons.dark_mode_outlined,
        ),
        PillOption(
          value: ThemeMode.system,
          label: 'Auto',
          icon: Icons.brightness_auto_outlined,
        ),
      ],
      selected: selected,
      onChanged: (m) => ZteApp.setThemeMode(context, m),
    );
  }
}

/// WiFi access card (SSOT for the hotspot's name + password): shows the
/// live SSID/security as the firmware reports it, and edits both via
/// the stock "WiFi Basic" write (SET_WIFI_SSID1_SETTINGS, captured from
/// this firmware's own service.js — passphrase Base64-encoded). The
/// modem never returns the current password, so edits always type a new
/// one. Applying restarts the hotspot: every device (this computer
/// included) must reconnect with the new credentials.
class _WifiAccessCard extends StatefulWidget {
  final ZteClient client;
  final bool connected;
  final void Function(String line) log;
  final void Function(String goformId, String reason)? onUnsupported;

  const _WifiAccessCard({
    required this.client,
    required this.connected,
    required this.log,
    this.onUnsupported,
  });

  @override
  State<_WifiAccessCard> createState() => _WifiAccessCardState();
}

class _WifiAccessCardState extends State<_WifiAccessCard> {
  WlanInfo? _info;
  bool _busy = false;
  String? _status;
  bool _statusError = false;

  @override
  void initState() {
    super.initState();
    if (widget.connected) _load();
  }

  @override
  void didUpdateWidget(_WifiAccessCard old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) _load();
  }

  Future<void> _load() async {
    if (!widget.connected) return;
    try {
      final info = await widget.client.getWlanSettings();
      if (!mounted) return;
      setState(() => _info = info);
    } catch (e) {
      widget.log('wifi settings load failed: $e');
    }
  }

  Future<void> _edit() async {
    final info = _info;
    if (info == null || _busy) return;
    final result = await showGlassModal<(String, String)>(
      context,
      icon: Icons.wifi_lock_outlined,
      title: 'WiFi name & password',
      subtitle: 'Applies immediately — everything reconnects',
      body: _WifiForm(info: info),
    );
    if (result == null || !mounted) return;
    final (ssid, password) = result;
    final changedPass = !info.isOpen; // open networks send no password
    final proceed = await confirmAction(
      context,
      icon: Icons.wifi_tethering,
      title: 'Apply the new WiFi settings?',
      message: 'Every connected device drops off — including this '
          'computer — and must reconnect using '
          '"$ssid"${changedPass ? ' and the new password' : ''}. '
          'The MiFi stays reachable at 192.168.0.1 once you are back on.',
      confirmLabel: 'Apply',
    );
    if (!proceed || !mounted) return;
    setState(() {
      _busy = true;
      _status = 'Applying — the hotspot is restarting…';
      _statusError = false;
    });
    try {
      final ok = await widget.client.setWlanSettings(
        ssid: ssid,
        password: password,
        authMode: info.authMode,
        hideSsid: info.hideSsid,
        maxStations: info.maxStations,
        noForwarding: info.noForwarding,
      );
      if (!ok) {
        widget.onUnsupported?.call(
          'SET_WIFI_SSID1_SETTINGS',
          'result=error on SSID "$ssid"',
        );
        widget.log(
          formatCommandFailure(
            command: 'SET_WIFI_SSID1_SETTINGS',
            result: 'error',
            next: 'The hotspot kept its previous name and password.',
          ),
        );
        setState(() {
          _status = 'The modem rejected the change — nothing was modified.';
          _statusError = true;
        });
      } else {
        widget.log(
          'WiFi settings applied — hotspot restarting; reconnect to '
          '"$ssid"${changedPass ? ' with the new password' : ''}.',
        );
        setState(() {
          _status = 'Sent. The hotspot is restarting — reconnect this '
              'computer to "$ssid"${changedPass ? ' with the new password' : ''}, '
              'and the app will pick the session back up on its own.';
        });
      }
    } catch (e) {
      // The write usually lands even when the connection drops mid-reply
      // (the radio restarts under us). Say "sent", not "failed".
      widget.log('WiFi settings: connection dropped while applying ($e)');
      setState(() {
        _status = 'Connection dropped while applying — that usually means '
            'the change landed. Reconnect to "$ssid" to verify.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
      unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final info = _info;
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
                  Icons.wifi_outlined,
                  size: 17,
                  color: c.accentText,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(child: SectionLabel('WiFi access')),
              OutlinedButton.icon(
                onPressed: !widget.connected || _busy || info == null
                    ? null
                    : _edit,
                icon: const Icon(Icons.edit_outlined, size: 14),
                label: const Text('Change', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (info == null)
            Text(
              widget.connected
                  ? 'Reading the hotspot settings…'
                  : 'Log in to read the hotspot name and security.',
              style: TextStyle(color: c.textMuted, fontSize: 12.5),
            )
          else ...[
            _wifiRow(c, Icons.tag, 'Network name', info.ssid),
            _wifiRow(c, Icons.lock_outline, 'Security', info.authLabel),
            _wifiRow(c, Icons.group_outlined, 'Max devices', info.maxStations),
          ],
          if (_status != null) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _statusError ? Icons.error_outline : Icons.info_outline,
                  size: 13,
                  color: _statusError ? c.danger : c.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _status!,
                    style: TextStyle(
                      color: _statusError ? c.danger : c.textSecondary,
                      fontSize: 11.5,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _wifiRow(ZteColors c, IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 14, color: c.textMuted),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(color: c.textSecondary, fontSize: 12.5),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              value.isEmpty ? '—' : value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Name + new-password form for [_WifiAccessCard]. Returns (ssid,
/// password); the password field starts empty because the modem never
/// reveals the current one. Validation: SSID 1–32 chars, password 8+.
class _WifiForm extends StatefulWidget {
  final WlanInfo info;

  const _WifiForm({required this.info});

  @override
  State<_WifiForm> createState() => _WifiFormState();
}

class _WifiFormState extends State<_WifiForm> {
  late final TextEditingController _ssid = TextEditingController(
    text: widget.info.ssid,
  );
  final _pass = TextEditingController();
  bool _show = false;

  bool get _ssidValid =>
      _ssid.text.trim().isNotEmpty && _ssid.text.trim().length <= 32;
  bool get _passValid =>
      widget.info.isOpen || _pass.text.length >= 8;

  void _submit() {
    if (!_ssidValid || !_passValid) return;
    Navigator.of(context).pop((_ssid.text.trim(), _pass.text));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _ssid,
          keyboardType: TextInputType.text,
          maxLength: 32,
          decoration: const InputDecoration(
            labelText: 'Network name (SSID)',
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _pass,
          obscureText: !_show,
          keyboardType: TextInputType.visiblePassword,
          decoration: InputDecoration(
            labelText: widget.info.isOpen
                ? 'Password (open network)'
                : 'New password (min 8 characters)',
            isDense: true,
            suffixIcon: IconButton(
              icon: Icon(
                _show ? Icons.visibility_off : Icons.visibility,
                size: 18,
              ),
              onPressed: () => setState(() => _show = !_show),
            ),
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 4),
        Text(
          'The current password cannot be read back from the modem — '
          'type the new one in full.',
          style: TextStyle(
            color: context.zc.textMuted,
            fontSize: 11,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _ssidValid && _passValid ? _submit : null,
              child: const Text('Continue'),
            ),
          ],
        ),
      ],
    );
  }
}
