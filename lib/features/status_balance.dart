library;

/// Status-tab data-balance presentation (SSOT): one big remaining
/// number, one quiet bundle line, and an expiry pill. Stateless —
/// [StatusTab] owns the snapshot lifecycle. Parsed results only — the
/// raw modem reply lives exclusively in Settings.
import 'package:flutter/material.dart';

import '../core/expiry_widgets.dart';
import '../core/models.dart';
import '../core/theme.dart';
import '../core/ui_kit.dart';
import '../core/zte_utils.dart';

class BalanceSection extends StatelessWidget {
  final DataBalance? balance;
  final bool busy;
  final bool connected;
  final VoidCallback? onRefresh;

  /// Carrier-specific query code shown in hints (MTN *323*4#,
  /// Airtel *323*1#). Purely informational — the dial itself lives in
  /// [ZteClient.fetchDataBalance].
  final String balanceCode;

  const BalanceSection({
    super.key,
    required this.balance,
    required this.busy,
    required this.connected,
    this.onRefresh,
    this.balanceCode = '*323*1#',
  });

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    final b = balance;
    // Biggest bundle: quota bars are relative shares of this. The modem
    // never reports plan totals, so absolute % would be a guess.
    final maxMb = (b?.bundles ?? const <DataBundle>[]).fold<double>(
      0,
      (m, x) => x.mb > m ? x.mb : m,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              'DATA BALANCE',
              style: TextStyle(
                color: c.textMuted,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.4,
              ),
            ),
            const Spacer(),
            if (b != null)
              Text(
                timeAgo(b.fetchedAt),
                style: TextStyle(color: c.textMuted, fontSize: 10.5),
              ),
            const SizedBox(width: 4),
            if (busy)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                tooltip: 'Re-check ($balanceCode)',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 40,
                  minHeight: 40,
                ),
                visualDensity: VisualDensity.compact,
                onPressed: (!connected || busy) ? null : onRefresh,
                icon: Icon(Icons.refresh, color: c.accentText, size: 17),
              ),
          ],
        ),
        if (b == null && !busy)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    connected
                        ? 'Dial $balanceCode to read the carrier balance.'
                        : 'Log in, then check the real balance.',
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _CheckButton(
                  enabled: connected && !busy,
                  onTap: onRefresh,
                ),
              ],
            ),
          )
        else if (b != null) ...[
          const SizedBox(height: 7),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          formatDataVolume(b.totalMb),
                          maxLines: 1,
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 32,
                            height: 1.0,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      'left',
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (b.nextExpiry != null) ...[
                const SizedBox(width: 8),
                ExpiryDial(bundle: b.nextExpiry!, compact: true),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            b.bundles.isEmpty
                ? 'could not parse — see Settings raw log'
                : b.bundles.length == 1
                    ? b.bundles.first.name
                    : '${b.bundles.length} bundles',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.textSecondary, fontSize: 12),
          ),
          if (b.bundles.length > 1) ...[
            const SizedBox(height: 6),
            for (final bundle in b.bundles)
              Opacity(
                opacity: bundle.exhausted ? 0.45 : 1,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              bundle.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.textSecondary,
                                fontSize: 11.5,
                                decoration: bundle.exhausted
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                          ),
                          Text(
                            formatDataVolume(bundle.mb),
                            style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          ExpiryChip(bundle: bundle),
                        ],
                      ),
                      if (!bundle.exhausted && maxMb > 0) ...[
                        const SizedBox(height: 3),
                        ShareBar(
                          fraction: bundle.mb / maxMb,
                          color: c.accentText,
                          height: 3,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }
}

class _CheckButton extends StatelessWidget {
  final bool enabled;
  final VoidCallback? onTap;

  const _CheckButton({required this.enabled, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: c.accent.withAlpha(30),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: c.accent.withAlpha(100)),
          ),
          child: Text(
            'Check',
            style: TextStyle(
              color: enabled ? c.accentText : c.textMuted,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

/// Expiry chip: "exhausted" (grey, precedence over everything) for empty
/// bundles, red when expired, amber under 3 days, muted otherwise,
/// "expiry?" when unknown instead of guessing.
class ExpiryChip extends StatelessWidget {
  final DataBundle bundle;

  const ExpiryChip({super.key, required this.bundle});

  @override
  Widget build(BuildContext context) {
    final c = context.zc;
    if (bundle.exhausted) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: c.textMuted.withAlpha(20),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: c.textMuted.withAlpha(50)),
        ),
        child: Text(
          'exhausted',
          style: TextStyle(
            color: c.textMuted,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    final exp = bundle.expiry;
    if (exp == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: c.textMuted.withAlpha(24),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: c.textMuted.withAlpha(60)),
        ),
        child: Text(
          'expiry?',
          style: TextStyle(
            color: c.textMuted,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    final days = exp.difference(DateTime.now()).inDays;
    final Color color;
    final String label;
    if (days < 0) {
      color = c.danger;
      label = 'expired';
    } else if (days < 3) {
      color = c.accentText;
      label = days == 0 ? 'today' : '${days}d left';
    } else {
      color = c.textMuted;
      label = '${days}d left';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(30),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
