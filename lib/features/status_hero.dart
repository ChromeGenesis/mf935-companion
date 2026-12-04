library;

/// Status-tab hero card (SSOT): carrier + vitals on top, the balance as
/// the one big number beneath, and a quiet inline throughput strip.
///
/// The old card stacked a 78px battery ring, a Locate pill, a balance
/// block and three boxed metric chips — four competing focal points.
/// This version keeps one: the remaining data.
import 'package:flutter/material.dart';

import 'status_balance.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';

class StatusHero extends StatelessWidget {
  final bool highlighted;
  final int? battery;
  final bool charging;
  final String provider;
  final String netLine;
  final int? signal;

  /// Live metrics strip: month usage / live down / live up.
  final List<(IconData, String, String)> metrics;

  /// Opens the full-screen usage page — the whole strip is one tap target.
  final VoidCallback? onOpenMetrics;
  final BalanceSection balance;

  /// Launch the router signal-locator tool.
  final VoidCallback? onOpenSignalLocator;

  const StatusHero({
    super.key,
    required this.highlighted,
    required this.battery,
    required this.charging,
    required this.provider,
    required this.netLine,
    required this.signal,
    required this.metrics,
    required this.balance,
    this.onOpenMetrics,
    this.onOpenSignalLocator,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GlassCard(
      highlighted: highlighted,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: LayoutBuilder(
        builder: (ctx, cons) {
          final wide = cons.maxWidth > 560;

          final identity = Row(
            children: [
              BatteryRing(
                percent: battery,
                charging: charging,
                size: 58,
                strokeWidth: 6,
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            provider,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                            ),
                          ),
                        ),
                        if (onOpenSignalLocator != null) ...[
                          const SizedBox(width: 8),
                          _LocatePill(onTap: onOpenSignalLocator!),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      netLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        SignalBars(level: signal ?? -1, height: 15),
                        const SizedBox(width: 7),
                        Text(
                          signal == null ? 'signal n/a' : 'signal $signal/5',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );

          final strip = _MetricStrip(
            metrics: metrics,
            onTap: onOpenMetrics,
          );

          if (wide) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 11, child: identity),
                      Container(
                        width: 1,
                        margin: const EdgeInsets.symmetric(horizontal: 18),
                        color: c.borderSubtle,
                      ),
                      Expanded(flex: 10, child: balance),
                    ],
                  ),
                ),
                if (metrics.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Divider(color: c.borderSubtle, height: 1),
                  const SizedBox(height: 12),
                  strip,
                ],
              ],
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              identity,
              const SizedBox(height: 14),
              Divider(color: c.borderSubtle, height: 1),
              const SizedBox(height: 14),
              balance,
              if (metrics.isNotEmpty) ...[
                const SizedBox(height: 14),
                Divider(color: c.borderSubtle, height: 1),
                const SizedBox(height: 12),
                strip,
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Small, quiet locator trigger: an action, not a second headline.
class _LocatePill extends StatelessWidget {
  final VoidCallback onTap;
  const _LocatePill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Tooltip(
      message: 'Signal locator — find the best spot for the router',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: c.chip,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: c.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.near_me_outlined, size: 13, color: c.accentText),
                const SizedBox(width: 5),
                Text(
                  'Locate',
                  style: TextStyle(
                    color: c.accentText,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Three inline facts, separated by hairlines — no boxes, no equal-weight
/// tiles. The whole strip opens the usage page.
class _MetricStrip extends StatelessWidget {
  final List<(IconData, String, String)> metrics;
  final VoidCallback? onTap;

  const _MetricStrip({required this.metrics, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Row(
        children: [
          for (var i = 0; i < metrics.length; i++) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 27,
                margin: const EdgeInsets.symmetric(horizontal: 12),
                color: c.borderSubtle,
              ),
            Expanded(child: _InlineMetric(m: metrics[i])),
          ],
          Icon(
            Icons.chevron_right,
            size: 16,
            color: c.textMuted.withAlpha(150),
          ),
        ],
      ),
    );
  }
}

class _InlineMetric extends StatelessWidget {
  final (IconData, String, String) m;

  const _InlineMetric({required this.m});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(m.$1, size: 12, color: c.textMuted),
            const SizedBox(width: 5),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  m.$2,
                  maxLines: 1,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          m.$3,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: c.textMuted, fontSize: 10.5),
        ),
      ],
    );
  }
}
