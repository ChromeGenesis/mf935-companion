import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:zte_mf935_app/core/advanced.dart';
import 'package:zte_mf935_app/core/data_plan.dart';
import 'package:zte_mf935_app/core/theme.dart';
import 'package:zte_mf935_app/core/ui_kit.dart';
import 'package:zte_mf935_app/core/usage_history.dart';
import 'package:zte_mf935_app/core/zte_client.dart';
import 'package:zte_mf935_app/features/usage_page.dart';

CycleUsage cycle({
  String id = '2026-10',
  DateTime? startedAt,
  DateTime? lastAt,
  double usedMb = 100,
  double rxMb = 60,
  double txMb = 40,
  Map<String, double>? daily,
  bool startKnown = false,
}) =>
    CycleUsage(
      id: id,
      startedAt: startedAt ?? DateTime(2026, 10, 1, 8),
      lastAt: lastAt ?? DateTime(2026, 10, 20, 8),
      usedMb: usedMb,
      rxMb: rxMb,
      txMb: txMb,
      daily: daily ?? {},
      startKnown: startKnown,
    );

void main() {
  group('UsageHistory ledger', () {
    test('first sample opens a cycle, marked join-mid-cycle', () {
      var h = const UsageHistory.empty();
      final t0 = DateTime(2026, 10, 1, 8);
      h = h.record(100, 60, 40, t0);
      expect(h.current, isNotNull);
      expect(h.current!.usedMb, 100);
      expect(h.current!.rxMb, 60);
      expect(h.current!.txMb, 40);
      expect(h.current!.startKnown, isFalse,
          reason: 'the app cannot know the carrier cycle began today');
      expect(h.current!.id, '2026-10');
      expect(h.past, isEmpty);
    });

    test('growing samples raise the peaks and extend the daily map', () {
      final t0 = DateTime(2026, 10, 1, 8);
      var h = const UsageHistory.empty().record(100, 60, 40, t0);
      h = h.record(250, 150, 100, t0.add(const Duration(days: 1)));
      expect(h.current!.usedMb, 250);
      expect(h.current!.rxMb, 150);
      expect(h.current!.daily.length, 2);
      // Counter held steady on the same day: no new day entry.
      h = h.record(
        250,
        150,
        100,
        t0.add(const Duration(days: 1, hours: 2)),
      );
      expect(h.current!.daily.length, 2);
      expect(h.current!.lastAt, t0.add(const Duration(days: 1, hours: 2)));
    });

    test('a dip inside the tolerance is jitter, not a rollover', () {
      final t0 = DateTime(2026, 10, 1, 8);
      var h = const UsageHistory.empty().record(100, 60, 40, t0);
      final jitter = h.record(99.5, 60, 39.5, t0.add(const Duration(minutes: 1)));
      expect(identical(jitter, h), isTrue,
          reason: 'no-op samples must not rewrite storage');
    });

    test('a counter drop archives the cycle and opens a witnessed one', () {
      final t0 = DateTime(2026, 10, 1, 8);
      final t1 = t0.add(const Duration(hours: 1));
      var h = const UsageHistory.empty().record(100, 60, 40, t0);
      h = h.record(250, 150, 100, t1);
      h = h.record(3, 2, 1, t0.add(const Duration(days: 32)));
      expect(h.past.length, 1);
      expect(h.past.first.usedMb, 250,
          reason: 'the peak is the best estimate of the finished month');
      expect(h.past.first.lastAt, t1, reason: 'ended at its last good sample');
      expect(h.past.first.id, '2026-10');
      expect(h.current!.startKnown, isTrue,
          reason: 'we saw the reset, so this cycle start is real');
      expect(h.current!.usedMb, 3);
      expect(h.current!.id, '2026-11');
    });

    test('daily deltas: unknown baseline day zeroed, negatives floored', () {
      final notKnown = CycleUsage(
        id: '2026-10',
        startedAt: DateTime(2026, 10, 1, 8),
        lastAt: DateTime(2026, 10, 3, 8),
        usedMb: 60,
        rxMb: 40,
        txMb: 20,
        daily: const {
          '2026-10-01': 50.0,
          '2026-10-02': 60.0,
          '2026-10-03': 55.0,
        },
        startKnown: false,
      );
      // App joined mid-cycle: day one's 50 MB predates tracking, and a
      // lower cumulative (counter jitter) never becomes a negative bar.
      expect(
        notKnown.dailyDeltas().map((d) => d.mb).toList(),
        [0, 10, 0],
      );

      final known = CycleUsage(
        id: '2026-10',
        startedAt: DateTime(2026, 10, 1),
        lastAt: DateTime(2026, 10, 3),
        usedMb: 115,
        rxMb: 70,
        txMb: 45,
        daily: const {
          '2026-10-01': 50.0,
          '2026-10-02': 60.0,
          '2026-10-03': 55.0,
        },
        startKnown: true,
      );
      expect(
        known.dailyDeltas().map((d) => d.mb).toList(),
        [50, 10, 0],
        reason: 'witnessed start: the first day owns its cumulative',
      );
    });

    test('archive cap: history keeps the newest 24 cycles', () {
      var h = const UsageHistory.empty();
      var at = DateTime(2026, 1, 1);
      double cum = 10;
      for (var i = 0; i < 30; i++) {
        h = h.record(cum, cum * 0.6, cum * 0.4, at);
        cum += 1000;
        at = at.add(const Duration(days: 5));
        h = h.record(cum, cum * 0.6, cum * 0.4, at);
        at = at.add(const Duration(days: 30));
        h = h.record(10, 6, 4, at); // drop → archive
        cum = 10;
      }
      expect(h.past.length, UsageHistory.maxCycles);
      expect(
        h.past.first.lastAt.isAfter(h.past.last.lastAt),
        isTrue,
        reason: 'newest first',
      );
    });

    test('daily map caps at 62 entries inside one long cycle', () {
      var h = const UsageHistory.empty();
      var at = DateTime(2026, 9, 1);
      double cum = 10;
      for (var i = 0; i < 80; i++) {
        cum += 50;
        at = at.add(const Duration(days: 1));
        h = h.record(cum, cum * 0.6, cum * 0.4, at);
      }
      expect(h.current!.daily.length, UsageHistory.maxDaysPerCycle);
    });

    test('decode: corrupt payloads degrade to empty, good JSON round-trips',
        () {
      expect(UsageHistory.decode(null).hasData, isFalse);
      expect(UsageHistory.decode('').hasData, isFalse);
      expect(UsageHistory.decode('garbage').hasData, isFalse);
      expect(UsageHistory.decode('{"a":1}').hasData, isFalse);

      final history = UsageHistory(
        current: cycle(daily: const {'2026-10-20': 100.0}),
        past: [
          cycle(id: '2026-09', usedMb: 2048, lastAt: DateTime(2026, 9, 30)),
          cycle(id: '2026-08', usedMb: 3072, lastAt: DateTime(2026, 8, 31)),
        ],
      );
      final back = UsageHistory.decode(history.encode());
      expect(back.current!.usedMb, 100);
      expect(back.past.length, 2);
      expect(back.past.first.label, 'Sep 2026');
      expect(back.past.first.usedMb, 2048);
      expect(back.past.last.id, '2026-08');

      // One corrupt row must not kill the whole history.
      final partial = UsageHistory.decode(
        '{"current":null,"past":[{"id":"2026-09","startedAt":"bogus",'
        '"lastAt":"bogus","usedMb":5,"rxMb":3,"txMb":2,"daily":{}},'
        '"not-a-row"]}',
      );
      expect(partial.past.length, 1);
    });

    test('save + load round-trips through prefs', () async {
      SharedPreferences.setMockInitialValues({});
      expect((await UsageHistory.load()).hasData, isFalse);
      final history = UsageHistory(
        current: cycle(daily: const {'2026-10-20': 100.0}),
        past: [cycle(id: '2026-09', usedMb: 2048)],
      );
      await history.save();
      final loaded = await UsageHistory.load();
      expect(loaded.current!.usedMb, 100);
      expect(loaded.past.single.id, '2026-09');
    });

    test('clearedPast drops archives, keeps the live cycle', () {
      final history = UsageHistory(
        current: cycle(),
        past: [cycle(id: '2026-09')],
      );
      final cleared = history.clearedPast();
      expect(cleared.past, isEmpty);
      expect(cleared.current!.usedMb, history.current!.usedMb);
    });

    test('labels, month lengths, short dates', () {
      expect(cycle(id: '2026-10').label, 'Oct 2026');
      expect(cycle(id: '2026-01').label, 'Jan 2026');
      expect(cycle(id: 'weird').label, 'weird');
      expect(UsageHistory.daysInMonth(DateTime(2026, 2, 10)), 28);
      expect(UsageHistory.daysInMonth(DateTime(2028, 2, 10)), 29);
      expect(UsageHistory.daysInMonth(DateTime(2026, 12, 15)), 31);
      expect(shortDate(DateTime(2026, 9, 28)), 'Sep 28');
      expect(shortDate(DateTime(2026, 11, 3)), 'Nov 3');
      expect(UsageHistory.dayKey(DateTime(2026, 3, 4)), '2026-03-04');
      expect(UsageHistory.monthKey(DateTime(2026, 3, 4)), '2026-03');
    });

    test('a mid-month counter drop never archives a second month', () {
      final t0 = DateTime(2026, 11, 1, 8);
      var h = const UsageHistory.empty().record(100, 60, 40, t0);
      h = h.record(301300, 180000, 121300, DateTime(2026, 11, 22, 8));
      // A bad read / manual reset inside November: keep November's peak.
      final afterDrop = h.record(600, 360, 240, DateTime(2026, 11, 22, 9));
      expect(identical(afterDrop, h), isTrue);
      expect(afterDrop.past, isEmpty);
      expect(afterDrop.current!.usedMb, 301300);
      // The router counter keeps climbing for the same month.
      h = afterDrop.record(356600, 210000, 146600, DateTime(2026, 11, 26, 8));
      expect(h.past, isEmpty);
      expect(h.current!.id, '2026-11');
      expect(h.current!.usedMb, 356600);
      // A REAL month boundary still closes the cycle.
      h = h.record(1200, 700, 500, DateTime(2026, 12, 1, 8));
      expect(h.past.single.id, '2026-11');
      expect(h.past.single.usedMb, 356600);
      expect(h.current!.id, '2026-12');
    });

    test('migration drops duplicate live-month archives and keeps one '
        'record per closed month', () async {
      SharedPreferences.setMockInitialValues({});
      final november = cycle(
        id: '2026-11',
        usedMb: 312300,
        startedAt: DateTime(2026, 11, 1),
        lastAt: DateTime(2026, 11, 23),
      );
      final october = cycle(
        id: '2026-10',
        usedMb: 297000,
        startedAt: DateTime(2026, 10, 1),
        lastAt: DateTime(2026, 10, 31),
      );
      final live = cycle(
        id: '2026-11',
        usedMb: 356600,
        startedAt: DateTime(2026, 11, 23),
        lastAt: DateTime(2026, 11, 26),
        daily: const {'2026-11-26': 356600.0},
      );
      final history = UsageHistory(
        current: live,
        past: [
          november,
          cycle(
            id: '2026-11',
            usedMb: 301300,
            startedAt: DateTime(2026, 11, 2),
            lastAt: DateTime(2026, 11, 22),
          ),
          october,
        ],
      );
      final fixed = history.consolidateMonths();
      expect(fixed.past.map((c) => c.id).toList(), ['2026-10']);
      expect(fixed.past.single.usedMb, 297000);
      expect(fixed.current!.usedMb, 356600);
      // The router's counter, not the sum of duplicated archives.
      expect(
        fixed.past.fold<double>(0, (a, c) => a + c.usedMb) +
            fixed.current!.usedMb,
        653600,
      );
      // The pre-migration bytes survive in the safety snapshot.
      await history.save();
      await UsageHistory.ensureSafetySnapshot();
      expect(
        (await SharedPreferences.getInstance())
            .getString(UsageHistory.safetyKey),
        history.encode(),
      );
    });

    test('month anchors replace reset-day starts with the calendar month',
        () async {
      SharedPreferences.setMockInitialValues({});
      final c = cycle(
        id: '2026-11',
        startedAt: DateTime(2026, 11, 23, 9),
        lastAt: DateTime(2026, 11, 30, 8),
      );
      expect(c.atMonthStart().startedAt, DateTime(2026, 11));
      expect(c.atMonthStart().usedMb, c.usedMb);
      final h = UsageHistory(
        current: c,
        past: [
          cycle(
            id: '2026-10',
            startedAt: DateTime(2026, 10, 31),
            lastAt: DateTime(2026, 10, 31),
          ),
        ],
      );
      await h.save();
      expect(await UsageHistory.ensureMonthAnchors(), isTrue);
      final loaded = await UsageHistory.load();
      expect(loaded.current!.startedAt, DateTime(2026, 11));
      expect(loaded.past.single.startedAt, DateTime(2026, 10));
      expect(await UsageHistory.ensureMonthAnchors(), isFalse);
    });

    test('daily series is restored from the safety snapshot', () async {
      SharedPreferences.setMockInitialValues({});
      final early = cycle(
        id: '2026-11',
        usedMb: 301300,
        startedAt: DateTime(2026, 11, 1),
        lastAt: DateTime(2026, 11, 22),
        daily: const {'2026-11-01': 100.0, '2026-11-22': 301300.0},
      );
      final mid = cycle(
        id: '2026-11',
        usedMb: 312300,
        startedAt: DateTime(2026, 11, 22),
        lastAt: DateTime(2026, 11, 23),
        daily: const {'2026-11-23': 312300.0},
        startKnown: true,
      );
      await UsageHistory(current: mid, past: [early]).save();
      await UsageHistory.ensureSafetySnapshot();
      // The month migration dropped the early duplicate.
      await UsageHistory(
        current: cycle(
          id: '2026-11',
          usedMb: 398100,
          startedAt: DateTime(2026, 11, 1),
          lastAt: DateTime(2026, 11, 30),
          daily: const {
            '2026-11-28': 390000.0,
            '2026-11-30': 398100.0,
          },
        ),
      ).save();
      expect(await UsageHistory.ensureMonthDaily(), isTrue);
      final fixed = await UsageHistory.load();
      expect(fixed.current!.daily['2026-11-01'], 100.0);
      expect(fixed.current!.daily['2026-11-22'], 301300.0);
      expect(fixed.current!.daily['2026-11-23'], 312300.0);
      expect(fixed.current!.daily['2026-11-30'], 398100.0);
      expect(fixed.current!.usedMb, 398100); // total never changed
      expect(await UsageHistory.ensureMonthDaily(), isFalse);
    });

    test('archived cycles collapse to one row per calendar month', () {
      final nov1 = cycle(
        id: '2026-11',
        usedMb: 301300,
        rxMb: 180000,
        txMb: 121300,
        startedAt: DateTime(2026, 11, 1),
        lastAt: DateTime(2026, 11, 22),
        daily: const {'2026-11-01': 100.0, '2026-11-22': 301300.0},
      );
      final nov2 = cycle(
        id: '2026-11-r2',
        usedMb: 312300,
        rxMb: 187000,
        txMb: 125300,
        startedAt: DateTime(2026, 11, 22, 9),
        lastAt: DateTime(2026, 11, 23),
        daily: const {'2026-11-22': 600.0, '2026-11-23': 312300.0},
        startKnown: true,
      );
      final oct = cycle(
        id: '2026-10',
        usedMb: 297000,
        startedAt: DateTime(2026, 10, 1),
        lastAt: DateTime(2026, 10, 31),
      );
      final months = UsageHistory.byMonth([nov2, oct, nov1]);
      expect(months.map((m) => m.label).toList(), ['Oct 2026', 'Nov 2026']);
      final nov = months.last;
      expect(nov.usedMb, 613600);
      expect(nov.rxMb, 367000);
      expect(nov.txMb, 246600);
      expect(nov.daily['2026-11-22'], 301900.0);
      expect(nov.daily['2026-11-23'], 613600.0);
      // Nothing was rewritten in the stored cycles.
      expect(nov1.usedMb, 301300);
      expect(nov2.usedMb, 312300);
    });

    test('legacy duplicate ids are disambiguated in the view only', () {
      final a = cycle(
        id: '2026-11',
        usedMb: 301300,
        startedAt: DateTime(2026, 11, 1),
        lastAt: DateTime(2026, 11, 22),
      );
      final b = cycle(
        id: '2026-11',
        usedMb: 312300,
        startedAt: DateTime(2026, 11, 22),
        lastAt: DateTime(2026, 11, 23),
      );
      expect(
        UsageHistory.labels([b, a]),
        ['Nov 2026 · Nov 22–23', 'Nov 2026 · Nov 1–22'],
      );
      // Nothing was rewritten: both records still carry the same id.
      final encoded = UsageHistory(current: null, past: [b, a]).encode();
      expect(
        UsageHistory.decode(encoded).past.map((c) => c.id).toList(),
        ['2026-11', '2026-11'],
      );
    });

    test('safety snapshot is one-time and byte-for-byte', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await UsageHistory.ensureSafetySnapshot(), isFalse);
      final h = const UsageHistory.empty().record(
        100,
        60,
        40,
        DateTime(2026, 11, 1),
      );
      await h.save();
      expect(await UsageHistory.ensureSafetySnapshot(), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(UsageHistory.safetyKey), h.encode());
      // A later edit cannot touch the snapshot.
      await const UsageHistory.empty().save();
      expect(await UsageHistory.ensureSafetySnapshot(), isFalse);
      expect(
        (await SharedPreferences.getInstance()).getString(UsageHistory.safetyKey),
        h.encode(),
      );
    });

    test('backup includes the usage ledger, snapshot and alert line',
        () async {
      SharedPreferences.setMockInitialValues({});
      final h = const UsageHistory.empty().record(
        100,
        60,
        40,
        DateTime(2026, 11, 1),
      );
      await h.save();
      await UsageHistory.ensureSafetySnapshot();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('usage_alert_mb', 4096);
      final raw = await buildBackup();
      expect(raw, contains('usage_history_v1'));
      expect(raw, contains('usage_history_safety_v1'));
      expect(raw, contains('num:4096.0'));

      SharedPreferences.setMockInitialValues({});
      final n = await restoreBackup(raw);
      expect(n, greaterThanOrEqualTo(3));
      final loaded = await UsageHistory.load();
      expect(loaded.current!.usedMb, 100);
      expect(
        (await SharedPreferences.getInstance()).getDouble('usage_alert_mb'),
        4096,
      );
    });

    test('counter guard: a half-read or garbled counter is skipped', () {
      expect(UsageHistory.parseMonthlyUsage({}), isNull);
      expect(UsageHistory.parseMonthlyUsage({'monthly_rx_bytes': ''}), isNull);
      expect(UsageHistory.parseMonthlyUsage({'monthly_tx_bytes': '1'}), isNull);
      expect(
        UsageHistory.parseMonthlyUsage({
          'monthly_rx_bytes': '1',
          'monthly_tx_bytes': 'oops',
        }),
        isNull,
      );
      final s = UsageHistory.parseMonthlyUsage({
        'monthly_rx_bytes': '1048576',
        'monthly_tx_bytes': '2097152',
      });
      expect(s!.$1, 3);
      expect(s.$2, 1);
      expect(s.$3, 2);
    });
  });

  group('Usage page', () {
    final seeded = UsageHistory(
      current: cycle(
        usedMb: 90,
        rxMb: 60,
        txMb: 30,
        daily: const {
          '2026-10-04': 10.0,
          '2026-10-05': 25.0,
          '2026-10-06': 60.0,
          '2026-10-07': 61.0,
          '2026-10-08': 90.0,
        },
      ),
      past: [
        cycle(id: '2026-09', usedMb: 2048, startedAt: DateTime(2026, 9, 1), lastAt: DateTime(2026, 9, 30, 9)),
        cycle(id: '2026-08', usedMb: 3072, startedAt: DateTime(2026, 8, 1), lastAt: DateTime(2026, 8, 31, 9)),
      ],
    );

    UsagePage page({
      required ValueNotifier<UsageHistory> feed,
      ValueNotifier<double?>? alertFeed,
      void Function(double?)? onAlert,
      ValueNotifier<DataPlanState?>? planFeed,
      ValueNotifier<DataBalance?>? balanceFeed,
      void Function(DataPlanState?)? onPlan,
    }) {
      SharedPreferences.setMockInitialValues({});
      return UsagePage(
        client: ZteClient(),
        connected: true,
        usageFeed: feed,
        alertFeed: alertFeed ?? ValueNotifier<double?>(40 * 1024),
        onAlertChanged: onAlert ?? (_) {},
        planFeed: planFeed ?? ValueNotifier<DataPlanState?>(null),
        balanceFeed: balanceFeed ?? ValueNotifier<DataBalance?>(null),
        onPlanChanged: onPlan ?? (_) {},
        onSample: (_, _, _) {},
        onClearHistory: () {},
        log: (_) {},
      );
    }

    Future<void> pump(WidgetTester tester, Widget child, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildZteTheme(brightness: Brightness.dark),
          home: child,
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders used number, breakdown, chart and history on '
        'desktop width', (tester) async {
      await pump(
        tester,
        page(feed: ValueNotifier<UsageHistory>(seeded)),
        const Size(980, 1400),
      );
      // Hero: big used number + the alert-line fraction.
      expect(find.text('90 MB'), findsWidgets); // hero + live month row
      expect(find.text('used'), findsOneWidget);
      // Alert-line ring shows the fraction; the pill and the hero
      // overline both show the observed range, not the full month.
      expect(find.text('0%'), findsOneWidget);
      expect(find.text('Oct 1 to 20'), findsWidgets);
      // Breakdown rows: down/up split.
      expect(find.text('Downloaded'), findsOneWidget);
      expect(find.text('Uploaded'), findsOneWidget);
      expect(find.text('60 MB'), findsOneWidget);
      expect(find.text('30 MB'), findsOneWidget);
      // Chart corners span the billing month, not the samples.
      expect(find.text('Oct 1'), findsOneWidget);
      expect(find.text('Oct 31'), findsOneWidget);
      // History rows for both archived months.
      expect(find.text('HISTORY'), findsOneWidget);
      expect(find.text('Sep 2026'), findsOneWidget);
      expect(find.text('Aug 2026'), findsOneWidget);
      expect(find.text('Alert at 40.0 GB'), findsOneWidget);
    });

    testWidgets('renders without overflow on a narrow phone', (tester) async {
      await pump(
        tester,
        page(feed: ValueNotifier<UsageHistory>(seeded)),
        const Size(720, 1280),
      );
      expect(find.text('90 MB'), findsWidgets); // hero + live month row
      expect(find.text('Aug 2026'), findsOneWidget);
    });

    testWidgets('empty ledger shows honest empty states', (tester) async {
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(const UsageHistory.empty()),
          alertFeed: ValueNotifier<double?>(null),
        ),
        const Size(980, 1400),
      );
      expect(find.text('No usage observed yet'), findsOneWidget);
      // No history section at all when nothing has been archived.
      expect(find.text('HISTORY'), findsNothing);
      expect(find.textContaining('Set a usage alert'), findsOneWidget);
    });

    testWidgets('alert editor saves a GB line and reports it', (tester) async {
      double? saved;
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          onAlert: (mb) => saved = mb,
        ),
        const Size(980, 1400),
      );
      await tester.tap(find.text('Alert at 40.0 GB'));
      await tester.pumpAndSettle();
      expect(find.text('Usage alert line'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '25');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved, 25 * 1024);
    });

    testWidgets('tapping an archived month re-aims the page at it',
        (tester) async {
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
        ),
        const Size(980, 1400),
      );
      await tester.tap(find.text('Sep 2026'));
      await tester.pumpAndSettle();
      // The hero now shows the archived month's total, and the alert
      // fraction disappears (it only applies to the live cycle).
      expect(find.text('2.0 GB'), findsWidgets, reason: 'hero + history row both show it');
      expect(find.textContaining('of 40.0 GB'), findsNothing);
      expect(find.textContaining('ended Sep 30'), findsWidgets, reason: 'hero caption + history row');
    });

    test('trend skips the unknown first day for mid-cycle joins', () {
      // Joined mid-cycle: day one's 10 MB predates tracking.
      final mid = cycle(
        usedMb: 90,
        daily: const {
          '2026-10-04': 10.0,
          '2026-10-05': 25.0,
          '2026-10-06': 90.0,
        },
        startKnown: false,
      );
      expect(mid.hasTrend, isTrue);
      expect(mid.trendPerDayMb, 40);
      expect(mid.projectedMb(), 40 * 31);
      // Single observed day, unknown baseline: no measurable trend.
      final one = cycle(
        usedMb: 50,
        daily: const {'2026-10-04': 50.0},
        startKnown: false,
      );
      expect(one.hasTrend, isFalse);
      // Witnessed start: day one owns its cumulative.
      final known = cycle(
        usedMb: 90,
        daily: const {'2026-10-04': 10.0, '2026-10-05': 25.0},
        startKnown: true,
      );
      expect(known.trendPerDayMb, 45);
    });

    testWidgets('plan card derives everything from one setup',
        (tester) async {
      final plan = DataPlanState(
        carrier: 'Airtel',
        name: 'SmartCash',
        planName: '6.5 GB',
        quotaMb: 6.5 * 1024,
        validityDays: 13,
        priceNaira: 1000,
        startedAt: DateTime(2026, 10, 6, 8),
        baselineMb: 0,
      );
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
          planFeed: ValueNotifier<DataPlanState?>(plan),
          balanceFeed: ValueNotifier<DataBalance?>(
            DataBalance(
              bundles: [
                DataBundle(
                  name: 'SmartCash',
                  mb: 4300,
                  expiry: DateTime.now().add(const Duration(days: 9)),
                ),
              ],
              raw: 'raw',
              fetchedAt: DateTime.now().subtract(const Duration(hours: 2)),
            ),
          ),
        ),
        const Size(980, 1800),
      );
      // 90 MB used of 6656: ~6.4 GB left, validity chip, pencil.
      expect(find.text('PLAN'), findsOneWidget);
      expect(find.textContaining('SmartCash'), findsOneWidget);
      expect(find.textContaining('Airtel · 6.5 GB'), findsOneWidget);
      expect(find.text('6.4 GB'), findsOneWidget);
      expect(find.text('left'), findsOneWidget);
      expect(find.text('Top up'), findsNothing);
      expect(find.text('Edit'), findsNothing);
      // Carrier cross-check is the marker on the plan bar, no extra line.
      final bars = tester.widgetList<ShareBar>(find.byType(ShareBar));
      expect(bars.any((b) => b.markerFraction != null), isTrue);
      // Money reads as value left, mirroring the data figure.
      expect(find.textContaining('≈₦986'), findsOneWidget);
      expect(find.textContaining('of ₦1,000'), findsOneWidget);
      // The pencil opens setup; MTN chip + save flow through.
      // (First edit icon in tree order is the plan card's own.)
      await tester.tap(find.byIcon(Icons.edit_outlined).first);
      await tester.pumpAndSettle();
      expect(find.text('Edit plan'), findsOneWidget);
      await tester.tap(find.text('MTN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    });

    testWidgets('empty plan slot invites one-time setup', (tester) async {
      DataPlanState? saved;
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
          onPlan: (p) => saved = p,
        ),
        const Size(980, 1800),
      );
      expect(find.text('Track a data plan'), findsOneWidget);
      await tester.tap(find.text('Track a data plan'));
      await tester.pumpAndSettle();
      expect(find.text('Only what the modem cannot know'), findsOneWidget);
      expect(find.text('9mobile'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
      await tester.tap(find.text('Start tracking'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.carrier, 'Airtel');
      expect(saved!.quotaMb, 6.5 * 1024);
      expect(saved!.title, 'Data plan');
    });

    testWidgets('plan card collapses to a slim row and back',
        (tester) async {
      final plan = DataPlanState(
        carrier: 'Airtel',
        name: 'SmartCash',
        planName: '6.5 GB',
        quotaMb: 6.5 * 1024,
        validityDays: 13,
        priceNaira: 1000,
        startedAt: DateTime.now().subtract(const Duration(days: 1)),
        baselineMb: 0,
      );
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
          planFeed: ValueNotifier<DataPlanState?>(plan),
        ),
        const Size(980, 1800),
      );
      expect(find.textContaining('On track'), findsOneWidget);
      await tester.tap(find.byTooltip('Hide plan'));
      await tester.pumpAndSettle();
      // Slim row: name + value, verdict and bar folded away.
      expect(find.textContaining('SmartCash'), findsWidgets);
      expect(find.textContaining('On track'), findsNothing);
      await tester.tap(find.byTooltip('Show plan'));
      await tester.pumpAndSettle();
      expect(find.textContaining('On track'), findsOneWidget);
    });

    testWidgets('hero caption shows the forecast', (tester) async {
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
        ),
        const Size(980, 1800),
      );
      // Cost moved to the plan card; the hero carries freshness + pace.
      expect(find.textContaining('on pace for'), findsOneWidget);
    });

    testWidgets('plan + balance + sheets survive realistic data',
        (tester) async {
      DataPlanState? saved;
      final plan = DataPlanState(
        carrier: 'Airtel',
        name: 'SmartCash',
        planName: '6.5 GB',
        quotaMb: 6.5 * 1024,
        validityDays: 13,
        priceNaira: 1000,
        startedAt: DateTime.now().subtract(const Duration(days: 3)),
        baselineMb: 0,
      );
      final balance = DataBalance(
        bundles: [
          DataBundle(
            name: 'SmartCash',
            mb: 4300,
            expiry: DateTime.now().add(const Duration(days: 9)),
          ),
        ],
        raw: 'raw',
        fetchedAt: DateTime.now().subtract(const Duration(hours: 2)),
      );
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
          planFeed: ValueNotifier<DataPlanState?>(plan),
          balanceFeed: ValueNotifier<DataBalance?>(balance),
          onPlan: (p) => saved = p,
        ),
        const Size(980, 1800),
      );
      // Verdict derives from the measured trend; the carrier cross-check
      // is the marker on the plan bar, not a second text row.
      expect(find.textContaining('On track'), findsOneWidget);
      expect(find.textContaining('Carrier says'), findsNothing);
      final planBars = tester.widgetList<ShareBar>(find.byType(ShareBar));
      expect(planBars.any((b) => b.markerFraction != null), isTrue);
      // Bottom sheet opens with spend + months + lifetime estimate.
      await tester.tap(find.text('ALL TIME'));
      await tester.pumpAndSettle();
      expect(find.text('BY MONTH'), findsOneWidget);
      expect(find.text('Spent on bundles'), findsOneWidget);
      expect(find.text('Est. lifetime cost'), findsOneWidget);
      // September's 2.0 GB prices itself at the plan rate.
      expect(find.textContaining('≈₦308'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('BY MONTH'), findsNothing);
      // Pencil opens setup; swapping the carrier chip saves through.
      await tester.tap(find.byIcon(Icons.edit_outlined).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('MTN'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved!.carrier, 'MTN');
      expect(saved!.name, 'SmartCash');
    });

    testWidgets('all-time totals open the full breakdown', (tester) async {
      await pump(
        tester,
        page(
          feed: ValueNotifier<UsageHistory>(seeded),
          alertFeed: ValueNotifier<double?>(null),
        ),
        const Size(980, 1800),
      );
      await tester.tap(find.text('ALL TIME'));
      await tester.pumpAndSettle();
      expect(
        find.text('Every megabyte this app has seen'),
        findsOneWidget,
      );
      expect(find.text('BY MONTH'), findsOneWidget);
      expect(find.text('Monthly average'), findsOneWidget);
      expect(find.textContaining('Biggest'), findsOneWidget);
    });
  });
}
