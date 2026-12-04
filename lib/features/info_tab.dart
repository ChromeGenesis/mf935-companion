import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/capability.dart';
import '../core/theme.dart';
import '../core/usage_history.dart';
import '../core/widgets.dart';
import '../core/zte_client.dart';

/// Info tab: device information, traffic statistics + reset, data limit.
class InfoTab extends StatefulWidget {
  final ZteClient client;
  final bool connected;
  final void Function(String) log;

  /// Open the full-screen data-usage page (from the traffic header).
  final VoidCallback? onOpenUsage;

  /// Ledger feed for the honest daily average (measured trend, not
  /// day-of-month division). Null = no samples yet, shows '—'.
  final ValueListenable<UsageHistory>? usageFeed;

  const InfoTab({
    super.key,
    required this.client,
    required this.connected,
    required this.log,
    this.onOpenUsage,
    this.usageFeed,
  });

  @override
  State<InfoTab> createState() => _InfoTabState();
}

class _InfoTabState extends State<InfoTab> {
  Map<String, dynamic> _info = {};
  Map<String, dynamic> _stats = {};
  bool _busy = false;
  DateTime? _updatedAt;

  @override
  void initState() {
    super.initState();
    if (widget.connected) _load();
  }

  @override
  void didUpdateWidget(InfoTab old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) _load();
  }

  Future<void> _load() async {
    if (!widget.connected || _busy) return;
    setState(() => _busy = true);
    try {
      final results = await Future.wait([
        widget.client.getDeviceInfo(),
        widget.client.getTrafficStats(),
      ]);
      if (!mounted) return;
      setState(() {
        _info = Map<String, dynamic>.from(results[0] as Map);
        _stats = Map<String, dynamic>.from(results[1] as Map);
        _updatedAt = DateTime.now();
      });
      widget.log('device info + stats loaded');
    } catch (e) {
      widget.log('info load failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetCounter() async {
    final confirm = await confirmAction(
      context,
      icon: Icons.restart_alt,
      title: 'Reset data counter?',
      message:
          'Monthly up/down counters return to zero. The carrier bill is unaffected.',
      confirmLabel: 'Reset',
      danger: false,
    );
    if (!confirm) return;
    try {
      final ok = await widget.client.resetDataCounter();
      widget.log(
        ok
            ? 'data counter reset'
            : formatCommandFailure(
                command: 'RESET_DATA_COUNTER',
                result: 'error',
                next: 'Reload stats; carrier bill is unaffected.',
              ),
      );
    } catch (e) {
      widget.log('counter reset failed: $e');
    }
    _load();
  }

  /// Honest daily average from the usage ledger's measured trend —
  /// never day-of-month division, which invents usage on quiet days.
  String _dailyAverage() {
    final live = widget.usageFeed?.value.current;
    if (live != null && live.hasTrend) {
      return ZteClient.formatDataVolume(live.trendPerDayMb);
    }
    return '—';
  }

  /// dBm → 0..5 bars + plain-English quality. -1 when unknown.
  (int, String) _signalQuality() {
    final rssi = int.tryParse('${_info['rssi'] ?? ''}');
    if (rssi == null) return (-1, 'unknown');
    if (rssi >= -70) return (5, 'Excellent');
    if (rssi >= -80) return (4, 'Good');
    if (rssi >= -90) return (3, 'Fair');
    if (rssi >= -100) return (2, 'Weak');
    return (1, 'Barely there');
  }

  Widget _specRow(String label, String value, {Color? valueColor}) {
    final c = context.zc;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: TextStyle(color: c.textMuted, fontSize: 11.5),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '—' : value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: valueColor ?? c.textPrimary,
                fontSize: 12.5,
                fontWeight: valueColor != null
                    ? FontWeight.w600
                    : FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(ZteColors c, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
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
        Text(label, style: TextStyle(color: c.textMuted, fontSize: 10.5)),
      ],
    );
  }

  Widget _vline(ZteColors c) => Container(
        width: 1,
        height: 28,
        margin: const EdgeInsets.symmetric(horizontal: 12),
        color: c.borderSubtle,
      );

  Widget _livePill(ZteColors c, IconData icon, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 11, color: c.live),
        const SizedBox(width: 4),
        Text(
          value,
          style: TextStyle(
            color: c.textPrimary,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    if (!widget.connected) {
      return const EmptyState(
        icon: Icons.info_outline,
        title: 'Log in to see device info',
        subtitle: 'Model, firmware, network and traffic appear here.',
      );
    }
    final rxMb = ZteClient.bytesToMb(_stats['monthly_rx_bytes']);
    final txMb = ZteClient.bytesToMb(_stats['monthly_tx_bytes']);
    final rrx = double.tryParse('${_stats['realtime_rx_thrpt'] ?? ''}') ?? 0;
    final rtx = double.tryParse('${_stats['realtime_tx_thrpt'] ?? ''}') ?? 0;
    final mtime = int.tryParse('${_stats['monthly_time'] ?? ''}') ?? 0;
    final (bars, quality) = _signalQuality();
    final signalColor = bars >= 3 ? c.live : c.accentText;

    final deviceCard = GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                'DEVICE',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Refresh',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 40,
                  minHeight: 40,
                ),
                visualDensity: VisualDensity.compact,
                onPressed: _busy ? null : _load,
                icon: Icon(Icons.refresh, color: c.accentText, size: 17),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'ZTE MF935',
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          Text(
            'MTN Broadband 4G MiFi',
            style: TextStyle(color: c.textMuted, fontSize: 11.5),
          ),
          const SizedBox(height: 12),
          _specRow('IMEI', '${_info['imei'] ?? ''}'),
          _specRow('IMSI', '${_info['sim_imsi'] ?? ''}'),
          Divider(color: c.borderSubtle, height: 18),
          _specRow('Hardware', '${_info['hardware_version'] ?? ''}'),
          _specRow('Firmware', '${_info['cr_version'] ?? ''}'),
          _specRow('Web UI', '${_info['wa_inner_version'] ?? ''}'),
          Divider(color: c.borderSubtle, height: 18),
          _specRow('SSID', '${_info['SSID1'] ?? ''}'),
          _specRow('LAN IP', '${_info['lan_ipaddr'] ?? ''}'),
          _specRow('WAN IP', '${_info['wan_ipaddr'] ?? ''}'),
          _specRow('Link', '${_info['ppp_status'] ?? ''}'),
          _specRow('Network', '${_info['network_type'] ?? ''}'),
          _specRow('Max clients', '${_info['MAX_Access_num'] ?? ''}'),
          _specRow(
            'RSSI / RSRP',
            '${_info['rssi'] ?? ''} / ${_info['lte_rsrp'] ?? ''} dBm',
            valueColor: signalColor,
          ),
          Divider(color: c.borderSubtle, height: 18),
          Row(
            children: [
              Text(
                'Signal',
                style: TextStyle(color: c.textMuted, fontSize: 11.5),
              ),
              const Spacer(),
              SignalBars(level: bars, height: 14),
              const SizedBox(width: 7),
              Text(
                quality,
                style: TextStyle(
                  color: signalColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );

    final trafficCard = GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenUsage,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'TRAFFIC',
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.4,
                      ),
                    ),
                    if (widget.onOpenUsage != null) ...[
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right,
                        size: 15,
                        color: c.textMuted,
                      ),
                    ],
                  ],
                ),
              ),
              const Spacer(),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _busy ? null : _resetCounter,
                child: const Text('Reset'),
              ),
            ],
          ),
          if (_updatedAt != null)
            Text(
              'updated ${ZteClient.timeAgo(_updatedAt!)}',
              style: TextStyle(color: c.textMuted, fontSize: 10.5),
            ),
          const SizedBox(height: 8),
          Text(
            'THIS MONTH',
            style: TextStyle(
              color: c.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.4,
            ),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              ZteClient.formatDataVolume(rxMb + txMb),
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 34,
                height: 1.0,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _stat(c, 'Down', ZteClient.formatDataVolume(rxMb)),
              ),
              _vline(c),
              Expanded(
                child: _stat(c, 'Up', ZteClient.formatDataVolume(txMb)),
              ),
              _vline(c),
              Expanded(
                child: _stat(
                  c,
                  'Online',
                  '${(mtime / 3600).toStringAsFixed(1)} h',
                ),
              ),
            ],
          ),
          Divider(color: c.borderSubtle, height: 22),
          Row(
            children: [
              Text(
                'Live now',
                style: TextStyle(color: c.textMuted, fontSize: 11.5),
              ),
              const Spacer(),
              _livePill(c, Icons.south, ZteClient.formatRate(rrx)),
              const SizedBox(width: 12),
              _livePill(c, Icons.north, ZteClient.formatRate(rtx)),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                'Daily average',
                style: TextStyle(color: c.textMuted, fontSize: 10.5),
              ),
              const Spacer(),
              Text(
                _dailyAverage(),
                style: TextStyle(
                  color: c.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (_, cons) {
        if (cons.maxWidth <= 720) {
          return SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              children: [deviceCard, const SizedBox(height: 10), trafficCard],
            ),
          );
        }
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 12),
          child: SizedBox(
            height: cons.hasBoundedHeight && cons.maxHeight > 572
                ? cons.maxHeight - 12
                : 560,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 11, child: deviceCard),
                const SizedBox(width: 10),
                Expanded(flex: 10, child: trafficCard),
              ],
            ),
          ),
        );
      },
    );
  }
}
