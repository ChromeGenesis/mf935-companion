import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:zte_mf935_app/core/charge_plug.dart';

void main() {
  group('ChargePlugConfig', () {
    test('defaults are safe: disabled, empty host', () {
      const c = ChargePlugConfig();
      expect(c.enabled, isFalse);
      expect(c.host, isEmpty);
      expect(c.resumePercent, 70);
    });

    test('decode round-trips + clamps resume', () {
      final c = ChargePlugConfig.decode(
        '{"enabled":true,"host":" 192.168.0.50 ","api":"gen1","resumePercent":60}',
      );
      expect(c.enabled, isTrue);
      expect(c.host, '192.168.0.50');
      expect(c.api, PlugApi.gen1);
      expect(c.resumePercent, 60);
      expect(
        ChargePlugConfig.decode('{"resumePercent":5}').resumePercent,
        70,
      );
      expect(ChargePlugConfig.decode('junk').enabled, isFalse);
    });

    test('persists across load/save', () async {
      SharedPreferences.setMockInitialValues({});
      await const ChargePlugConfig(
        enabled: true,
        host: '192.168.0.50',
        resumePercent: 60,
      ).save();
      final loaded = await ChargePlugConfig.load();
      expect(loaded.enabled, isTrue);
      expect(loaded.host, '192.168.0.50');
      expect(loaded.resumePercent, 60);
    });
  });

  group('plugWantOn hysteresis', () {
    test('cuts at the target while charging', () {
      expect(
        plugWantOn(
          enabled: true,
          battery: 80,
          charging: true,
          target: 80,
          resume: 70,
        ),
        isFalse,
      );
    });

    test('restores at/below resume even mid-charge', () {
      expect(
        plugWantOn(
          enabled: true,
          battery: 70,
          charging: true,
          target: 80,
          resume: 70,
        ),
        isTrue,
      );
    });

    test('deadband holds: no flapping between resume and target', () {
      expect(
        plugWantOn(
          enabled: true,
          battery: 75,
          charging: true,
          target: 80,
          resume: 70,
        ),
        isNull,
      );
    });

    test('off and unreadable leave the plug alone', () {
      expect(
        plugWantOn(
          enabled: false,
          battery: 100,
          charging: true,
          target: 80,
          resume: 70,
        ),
        isNull,
      );
      expect(
        plugWantOn(
          enabled: true,
          battery: null,
          charging: true,
          target: 80,
          resume: 70,
        ),
        isNull,
      );
    });
  });

  group('ChargePlugClient', () {
    late HttpServer server;
    late List<String> hits;

    setUp(() async {
      hits = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits.add('${req.uri.path}?${req.uri.query}');
        req.response.headers.contentType = ContentType.json;
        final path = req.uri.path;
        if (path == '/relay/0') {
          final turn = req.uri.queryParameters['turn'];
          req.response.write(jsonEncode({
            'ison': turn == null ? true : turn == 'on',
          }));
        } else if (path == '/rpc/Switch.GetStatus') {
          req.response.write(jsonEncode({'output': true}));
        } else if (path == '/rpc/Switch.Set') {
          req.response.write(jsonEncode({'was_on': true}));
        } else {
          req.response.statusCode = 404;
          req.response.write('{}');
        }
        await req.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    ChargePlugConfig cfg(PlugApi api) => ChargePlugConfig(
      enabled: true,
      host: '127.0.0.1:${server.port}',
      api: api,
    );

    test('gen1 set + read hit the relay endpoint', () async {
      final client = ChargePlugClient(cfg(PlugApi.gen1));
      expect(await client.setRelay(false), isTrue);
      expect(await client.readRelay(), isTrue);
      expect(hits.any((h) => h.contains('turn=off')), isTrue);
    });

    test('gen2 set + read hit the rpc endpoints', () async {
      final client = ChargePlugClient(cfg(PlugApi.gen2));
      expect(await client.setRelay(true), isTrue);
      expect(await client.readRelay(), isTrue);
      expect(hits.any((h) => h.contains('Switch.Set')), isTrue);
    });

    test('unreachable plug fails safe', () async {
      final client = ChargePlugClient(
        const ChargePlugConfig(enabled: true, host: '127.0.0.1:1'),
      );
      expect(await client.setRelay(false), isFalse);
      expect(await client.readRelay(), isNull);
    });
  });
}
