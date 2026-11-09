import 'package:flutter_test/flutter_test.dart';

import 'package:zte_mf935_app/core/models.dart';
import 'package:zte_mf935_app/core/zte_utils.dart';
import 'package:zte_mf935_app/features/status_devices.dart';

void main() {
  group('Wi-Fi coverage modes (probed live on MF935 firmware)', () {
    test('the real string domain normalizes to itself', () {
      expect(normalizeWifiCoverageMode('short_mode'), 'short_mode');
      expect(normalizeWifiCoverageMode('standard_mode'), 'standard_mode');
      expect(normalizeWifiCoverageMode('long_mode'), 'long_mode');
    });

    test('legacy numeric app values map to their intended modes', () {
      expect(normalizeWifiCoverageMode('0'), 'short_mode');
      expect(normalizeWifiCoverageMode('1'), 'standard_mode');
      expect(normalizeWifiCoverageMode('2'), 'long_mode');
    });

    test('unknown junk lands on Standard, never crashes', () {
      expect(normalizeWifiCoverageMode('middle_mode'), 'standard_mode');
      expect(normalizeWifiCoverageMode(''), 'standard_mode');
      expect(normalizeWifiCoverageMode('  long_mode '), 'long_mode');
    });

    test('the option table carries the real firmware values', () {
      expect(
        wifiCoverageOptions.map((o) => o.$1).toSet(),
        {'short_mode', 'standard_mode', 'long_mode'},
      );
    });
  });

  group('hostNameList parsing (EDIT_HOSTNAME aliases)', () {
    test('parses the live shape: devices list of {hostname, mac}', () {
      final names = parseHostNameList({
        'devices': [
          {'hostname': 'Mum', 'mac': '28:3D:E8:E3:1B:DC'},
          {'hostname': 'MSI', 'mac': '86:08:30:41:FE:7A'},
        ],
      });
      expect(names['28:3D:E8:E3:1B:DC'], 'Mum');
      expect(names['86:08:30:41:FE:7A'], 'MSI');
    });

    test('tolerates empty, string-only and corrupt payloads', () {
      expect(parseHostNameList({'hostNameList': ''}), isEmpty);
      expect(parseHostNameList({'hostNameList': null}), isEmpty);
      expect(parseHostNameList(null), isEmpty);
      expect(
        parseHostNameList({
          'devices': [
            {'hostname': 'x'}, // no mac
            'garbage', // not a map
            {'hostname': 'ok', 'mac': 'AA:BB'},
          ],
        }),
        {'AA:BB': 'ok'},
      );
    });

    test('device display name prefers the firmware alias', () {
      const d = AttachedDevice(
        mac: 'aa:bb',
        hostname: 'android-xyz',
        ip: '192.168.0.2',
      );
      expect(displayName(d), 'android-xyz');
      expect(displayName(d, aliases: {'AA:BB': 'Mum'}), 'Mum');
      expect(displayName(d, aliases: {'AA:BB': ''}), 'android-xyz');
    });
  });

  group('WlanInfo', () {
    test('auth labels and open-network detection', () {
      const wpa = WlanInfo(
        ssid: 'Genesis 4G',
        authMode: 'WPAPSKWPA2PSK',
        hideSsid: '0',
        encrypType: 'TKIPAES',
        maxStations: '4',
        noForwarding: '0',
      );
      expect(wpa.isOpen, isFalse);
      expect(wpa.authLabel, 'WPA/WPA2');
      const open = WlanInfo(
        ssid: 'Free',
        authMode: 'OPEN',
        hideSsid: '0',
        encrypType: 'NONE',
        maxStations: '4',
        noForwarding: '0',
      );
      expect(open.isOpen, isTrue);
      expect(open.authLabel, 'Open (no password)');
    });
  });
}
