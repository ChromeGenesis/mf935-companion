import 'package:flutter_test/flutter_test.dart';
import 'package:zte_mf935_app/core/app_data_usage.dart';

void main() {
  group('mergeAppUsage', () {
    test('merges transports per app and sorts desc', () {
      final out = mergeAppUsage(
        [
          (package: 'com.a', rx: 100, tx: 50),
          (package: 'com.b', rx: 1000, tx: 0),
          (package: 'com.a', rx: 10, tx: 5),
        ],
        const {},
      );
      expect(out.length, 2);
      expect(out.first.packageName, 'com.b');
      expect(out.first.total, 1000);
      final a = out.last;
      expect(a.rxBytes, 110);
      expect(a.txBytes, 55);
      expect(a.total, 165);
    });

    test('uses real labels when known, falls back otherwise', () {
      final out = mergeAppUsage(
        [(package: 'com.zhiliaoapp.musically', rx: 10, tx: 0)],
        {
          'com.zhiliaoapp.musically': (
            label: 'TikTok',
            system: false,
          ),
        },
      );
      expect(out.single.label, 'TikTok');
      expect(out.single.isSystemApp, isFalse);
      final fallback = mergeAppUsage(
        [(package: 'com.example.my_app', rx: 1, tx: 0)],
        const {},
      );
      expect(fallback.single.label, 'My App');
    });

    test('empty in, empty out', () {
      expect(mergeAppUsage(const [], const {}), isEmpty);
    });
  });

  group('fallbackLabel', () {
    test('prefers the distinctive segment', () {
      expect(fallbackLabel('com.twitter.android'), 'Twitter');
      expect(fallbackLabel('com.zhiliaoapp.musically'), 'Musically');
      expect(fallbackLabel('com.android.vending'), 'Vending');
      expect(fallbackLabel('org.example.my_app'), 'My App');
    });
  });

  group('UsageRange', () {
    test('labels and durations', () {
      expect(UsageRange.m5.label, '5m');
      expect(UsageRange.d7.label, '7d');
      expect(UsageRange.m5.duration, const Duration(minutes: 5));
      expect(UsageRange.h24.duration, const Duration(hours: 24));
    });
  });

  group('screen time + search', () {
    test('formatScreenTime', () {
      expect(formatScreenTime(45000), '45s');
      expect(formatScreenTime(12 * 60 * 1000), '12m');
      expect(formatScreenTime((3 * 3600 + 20 * 60) * 1000), '3h 20m');
      expect(formatScreenTime(3 * 3600 * 1000), '3h');
      expect(formatScreenTime((2 * 86400 + 4 * 3600) * 1000), '2d 4h');
    });

    test('matchesQuery hits label and package, case-insensitive', () {
      const app = AppNetUsage(
        packageName: 'com.zhiliaoapp.musically',
        label: 'TikTok',
        isSystemApp: false,
        rxBytes: 1,
        txBytes: 0,
      );
      expect(matchesQuery(app, ''), isTrue);
      expect(matchesQuery(app, 'tok'), isTrue);
      expect(matchesQuery(app, 'TIKTOK'), isTrue);
      expect(matchesQuery(app, 'zhiliao'), isTrue);
      expect(matchesQuery(app, 'tube'), isFalse);
    });
  });
}
