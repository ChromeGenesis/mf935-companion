library;

/// Automatic charge limiting via a Shelly smart plug on the same Wi-Fi.
///
/// Why this exists instead of a firmware setting: the MF935 exposes
/// battery reads only — no command cuts the charge circuit, and there is
/// no community firmware for this modem. But the charger hangs off a wall
/// socket, and a ~$15 Shelly plug (local HTTP API, no cloud) can switch
/// that socket. The app already polls the battery; closing the loop
/// through the plug is true automatic charge limiting with zero router
/// surgery and zero lithium fire risk.
///
/// Loop, evaluated every poller tick by [plugWantOn]:
/// - relay OFF (charger dark) while charging at/above the charge target;
/// - relay ON again once the cells fall to the resume level;
/// - deadband between the two: hold, so manual plug toggles stand and the
///   relay never flaps.
///
/// Safety posture: the relay defaults to ON (powered). The app only ever
/// commands OFF inside the cut condition and ON inside the restore
/// condition; anything else — feature off, no reading, plug unreachable —
/// leaves the plug exactly as found. A dead plug therefore fails safe to
/// normal charging, never to a drained MiFi.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Shelly API generation. Gen 1 (`/relay/0?turn=on`) is the original Plug;
/// Gen 2 (`/rpc/Switch.Set`) is Plus/Pro/Gen3 hardware.
enum PlugApi { gen1, gen2 }

String plugApiLabel(PlugApi a) => switch (a) {
  PlugApi.gen1 => 'Gen 1',
  PlugApi.gen2 => 'Gen 2 / Plus',
};

/// Persisted smart-plug setup. Disabled until the user enters a host.
class ChargePlugConfig {
  final bool enabled;
  final String host;
  final PlugApi api;
  final int resumePercent;

  const ChargePlugConfig({
    this.enabled = false,
    this.host = '',
    this.api = PlugApi.gen2,
    this.resumePercent = 70,
  });

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'host': host,
    'api': api.name,
    'resumePercent': resumePercent,
  };

  factory ChargePlugConfig.decode(String? raw) {
    const d = ChargePlugConfig();
    if (raw == null || raw.isEmpty) return d;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return d;
      final resume = (j['resumePercent'] as num?)?.toInt();
      return ChargePlugConfig(
        enabled: (j['enabled'] as bool?) ?? false,
        host: '${j['host'] ?? ''}'.trim(),
        api: PlugApi.values.asNameMap()[j['api']] ?? d.api,
        resumePercent: (resume == null || resume < 30 || resume > 95)
            ? d.resumePercent
            : resume,
      );
    } catch (_) {
      return d;
    }
  }

  static const key = 'charge_plug_v1';

  static Future<ChargePlugConfig> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return ChargePlugConfig.decode(prefs.getString(key));
    } catch (_) {
      return const ChargePlugConfig();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(toJson()));
    } catch (_) {}
  }
}

/// The relay state the plug SHOULD be in, or null to leave it alone.
/// Pure — the whole hysteresis policy in one testable place.
bool? plugWantOn({
  required bool enabled,
  required int? battery,
  required bool charging,
  required int target,
  required int resume,
}) {
  if (!enabled || battery == null) return null;
  if (charging && battery >= target) return false;
  if (battery <= resume) return true;
  // Deadband: hold — manual plug toggles stand, the relay never flaps.
  return null;
}

/// Speaks to the plug. The [fetch] seam keeps tests off the network.
class ChargePlugClient {
  final ChargePlugConfig config;
  final Future<String> Function(Uri url) fetch;

  ChargePlugClient(this.config, {Future<String> Function(Uri)? fetch})
    : fetch = fetch ?? _defaultFetch;

  static Future<String> _defaultFetch(Uri url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(url);
      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) throw StateError('HTTP ${res.statusCode}');
      return body;
    } finally {
      client.close();
    }
  }

  Uri _url(String path, [Map<String, String>? query]) {
    // Host may carry an explicit port ("192.168.0.50:8080"); default 80.
    var host = config.host;
    var port = 80;
    final colon = host.lastIndexOf(':');
    if (colon > 0 && !host.endsWith(']')) {
      final maybePort = int.tryParse(host.substring(colon + 1));
      if (maybePort != null) {
        port = maybePort;
        host = host.substring(0, colon);
      }
    }
    return Uri(
      scheme: 'http',
      host: host,
      port: port,
      path: path,
      queryParameters: query,
    );
  }

  /// Current relay state, or null when the plug cannot be read.
  Future<bool?> readRelay() async {
    try {
      if (config.api == PlugApi.gen1) {
        final j = jsonDecode(await fetch(_url('/relay/0')));
        if (j is Map) {
          final on = j['ison'];
          if (on is bool) return on;
        }
        return null;
      }
      final j = jsonDecode(
        await fetch(_url('/rpc/Switch.GetStatus', {'id': '0'})),
      );
      if (j is Map) {
        final on = j['output'];
        if (on is bool) return on;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Commands the relay and verifies the reported state matches. False on
  /// any failure — callers treat it as "plug unreachable, leave everything".
  Future<bool> setRelay(bool on) async {
    try {
      if (config.api == PlugApi.gen1) {
        final j = jsonDecode(
          await fetch(_url('/relay/0', {'turn': on ? 'on' : 'off'})),
        );
        return j is Map && j['ison'] == on;
      }
      final j = jsonDecode(
        await fetch(_url('/rpc/Switch.Set', {
          'id': '0',
          'on': on ? 'true' : 'false',
        })),
      );
      // Gen 2 answers {"was_on":…} — presence means the command landed.
      return j is Map && j.containsKey('was_on');
    } catch (_) {
      return false;
    }
  }
}
