library;

/// "Data path" card: three rungs — gateway, DNS, HTTPS — so a dead
/// connection is localised instead of guessed at. Sits on the Status tab
/// under the tools that measure.
///
/// The probe runs once automatically when a session comes up (so the
/// first thing a user sees when the internet is broken is *where* it is
/// broken) and on demand after that. It never runs on a timer: this is a
/// diagnostic, not a poll.
import 'package:flutter/material.dart';

import '../core/reachability.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

class InternetCheckCard extends StatefulWidget {
  final bool connected;

  /// Injectable so tests and previews never touch the network.
  final InternetProbe probe;

  /// Fired with every completed probe (the connection timeline records it).
  final void Function(ProbeResult result)? onResult;

  /// While true, the balance USSD op owns the radio: the probe waits
  /// instead of racing it, because a balance dial intermittently blocks
  /// the very network the probe measures.
  final bool balanceBusy;

  /// Quiet period after a balance op releases the radio before the queued
  /// probe fires. The USSD's data blockage lingers past its reply; 3s keeps
  /// the probe from grading the aftermath. Injectable so tests need not
  /// wait out the real delay.
  final Duration settleDelay;

  final void Function(String) log;

  const InternetCheckCard({
    super.key,
    required this.connected,
    required this.probe,
    required this.log,
    this.onResult,
    this.balanceBusy = false,
    this.settleDelay = const Duration(seconds: 5),
  });

  @override
  State<InternetCheckCard> createState() => _InternetCheckCardState();
}

class _InternetCheckCardState extends State<InternetCheckCard> {
  ProbeResult? _result;
  bool _busy = false;

  /// Probe deferred until the balance op releases the radio.
  bool _pendingRun = false;

  /// True while the post-balance settle timer runs. Kept separate from
  /// [_busy] so the header can say "settling…" instead of spinning as if
  /// the probe itself were in flight.
  bool _settling = false;

  @override
  void initState() {
    super.initState();
    if (widget.connected && !widget.balanceBusy) _run();
    if (widget.connected && widget.balanceBusy) _pendingRun = true;
  }

  @override
  void didUpdateWidget(InternetCheckCard old) {
    super.didUpdateWidget(old);
    // One probe per session: reconnecting is exactly when the answer
    // changes, and repeating it every rebuild would be noise.
    if (widget.connected && !old.connected) {
      if (widget.balanceBusy) {
        _pendingRun = true;
      } else {
        _run();
      }
    }
    // Balance op finished while a probe waited: let the radio settle first.
    // A balance dial blocks the data connection, and the blockage lingers
    // past the reply — probing the instant it clears blames the data path
    // for the USSD's own aftermath.
    if (_pendingRun &&
        old.balanceBusy &&
        !widget.balanceBusy &&
        widget.connected) {
      _pendingRun = false;
      _runSettled();
    }
  }

  /// Fires the probe after [InternetCheckCard.settleDelay] so a just-released
  /// radio stabilises before it is measured. Shows "settling…" meanwhile;
  /// a re-armed balance op re-queues instead of racing.
  Future<void> _runSettled() async {
    if (_busy || _settling || !widget.connected) return;
    setState(() => _settling = true);
    widget.log('data path: balance done — letting the radio settle…');
    await Future<void>.delayed(widget.settleDelay);
    if (!mounted) return;
    setState(() => _settling = false);
    await _run();
  }

  Future<void> _run() async {
    if (_busy || _settling || !widget.connected) return;
    if (widget.balanceBusy) {
      // The balance dial owns the radio right now: queue behind it
      // instead of racing it. The balance flip fires the probe.
      if (!_pendingRun) {
        setState(() => _pendingRun = true);
        widget.log('data path: holding for the balance check…');
      }
      return;
    }
    setState(() {
      _busy = true;
      _pendingRun = false;
    });
    try {
      final r = await widget.probe.run(gatewayOk: widget.connected);
      if (!mounted) return;
      final v = r.info;
      setState(() => _result = r);
      widget.log('data path: ${v.headline.toLowerCase()}');
      widget.onResult?.call(r);
    } catch (e) {
      widget.log('data path probe failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final r = _result;
    final v = r?.info;
    final ok = v?.verdict == InternetVerdict.ok;
    final headlineColor =
        v == null ? c.textMuted : (ok ? c.live : c.danger);
    final routerOk = r?.gatewayOk ?? (widget.connected ? true : null);
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                'CONNECTION PATH',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                ),
              ),
              const Spacer(),
              _testAction(c),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _node(c, 'Router', routerOk),
              _connector(c, r?.dnsOk),
              _node(c, 'DNS', r?.dnsOk),
              _connector(c, r?.httpsOk),
              _node(c, 'HTTPS', r?.httpsOk),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            v == null
                ? 'Checking whether traffic gets past the modem…'
                : v.headline,
            style: TextStyle(
              color: headlineColor,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.1,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            v == null
                ? 'Reachable is not the same as online — this test asks both.'
                : v.detail,
            style: TextStyle(
              color: c.textMuted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _testAction(ZteColors c) {
    if (_busy || _settling) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              valueColor: AlwaysStoppedAnimation(c.textMuted),
            ),
          ),
          const SizedBox(width: 7),
          Text(
            _settling ? 'settling…' : 'testing…',
            style: TextStyle(color: c.textMuted, fontSize: 11),
          ),
        ],
      );
    }
    // Idle and queued both keep the key so the tap target is stable.
    final active = widget.connected && !_pendingRun;
    return InkWell(
      key: const Key('data-path-test'),
      onTap: widget.connected ? _run : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _pendingRun ? Icons.hourglass_empty : Icons.refresh,
              size: 13,
              color: active ? c.accentText : c.textMuted,
            ),
            const SizedBox(width: 5),
            Text(
              widget.connected
                  ? (_pendingRun ? 'waiting' : 'Test')
                  : 'Offline',
              style: TextStyle(
                color: active ? c.accentText : c.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One stop on the path. Unknown rungs (never tested) read grey,
  /// never green: an untested fact must not look like a passing one.
  Widget _node(ZteColors c, String label, bool? ok) {
    final color = ok == null
        ? c.textMuted.withAlpha(110)
        : (ok ? c.live : c.danger);
    return SizedBox(
      width: 54,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: color.withAlpha(22),
              shape: BoxShape.circle,
              border: Border.all(color: color.withAlpha(105)),
            ),
            child: Icon(
              ok == null
                  ? Icons.remove
                  : (ok ? Icons.check : Icons.close),
              size: 13,
              color: color,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            label,
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _connector(ZteColors c, bool? ok) {
    final color = ok == null
        ? c.textMuted.withAlpha(70)
        : (ok ? c.live.withAlpha(160) : c.danger.withAlpha(160));
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.only(top: 12.5, left: 5, right: 5),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 260),
          height: 1.5,
          color: color,
        ),
      ),
    );
  }
}
