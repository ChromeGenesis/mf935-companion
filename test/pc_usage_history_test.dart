import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zte_mf935_app/core/pc_usage_history.dart';

String _dayKey(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-'
    '${t.month.toString().padLeft(2, '0')}-'
    '${t.day.toString().padLeft(2, '0')}';

void main() {
  final now = DateTime.now();
  final today = _dayKey(now);
  final yesterday = _dayKey(now.subtract(const Duration(days: 1)));

  final payload = jsonEncode({
    'updated': '2026-12-02T18:00:00+01:00',
    'apps': {
      'firefox': {
        'rx': 1000,
        'tx': 500,
        'last': 1796230880,
        'days': {
          today: {'rx': 100, 'tx': 50},
          yesterday: {'rx': 900, 'tx': 450},
        },
      },
      'curl': {
        'rx': 200,
        'tx': 20,
        'last': 1796230880,
        'days': {
          today: {'rx': 200, 'tx': 20},
        },
      },
    },
    'live': [
      {'app': 'curl', 'pid': 42, 'sentKb': 1.5, 'recvKb': 12.0},
      {'app': 'firefox', 'pid': 7, 'sentKb': 0.5, 'recvKb': 2.0},
    ],
  });

  group('PcUsageSnapshot', () {
    test('parses totals, daily buckets and live rates', () {
      final snap = PcUsageSnapshot.parse(payload);
      expect(snap, isNotNull);
      expect(snap!.apps.length, 2);
      expect(snap.apps.first.app, 'firefox');
      expect(snap.apps.first.total, 1500);
      expect(snap.apps.first.bytesForDays(-1), 1500);
      expect(snap.apps.first.bytesForDays(0), 150);
      expect(snap.apps.first.bytesForDays(7), 1500);
      expect(snap.apps.first.splitForDays(0), (100, 50));
      expect(snap.totalBytes(0), 370);
      expect(snap.live.length, 2);
      expect(snap.live.first.app, 'curl');
      expect(snap.live.first.rate, 13.5);
      expect(snap.updated, isNotNull);
    });

    test('ranks apps by the selected window', () {
      final snap = PcUsageSnapshot.parse(payload)!;
      final todayRanked = snap.ranked(0);
      expect(todayRanked.first.app, 'curl');
      final allRanked = snap.ranked(-1);
      expect(allRanked.first.app, 'firefox');
    });

    test('empty or malformed payloads are null', () {
      expect(PcUsageSnapshot.parse(''), isNull);
      expect(PcUsageSnapshot.parse('not json'), isNull);
      expect(PcUsageSnapshot.parse('{}'), isNotNull);
    });
  });
}
