library;

/// Shared constants for PC usage over the LAN.
///
/// The serving side lives in the `mf935-netmon` collector (Python,
/// systemd), so the phone can read this PC's usage even when the
/// desktop app is closed. The Flutter app only discovers and reads.
import 'dart:io';

/// Port the collector serves `/pc-usage` on.
const pcUsageSharePort = 18081;

/// First non-loopback IPv4 address, for the "http://…" hint. Prefers a
/// private LAN address so Tailscale/VPN addresses don't win the race.
Future<String?> lanIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    String? fallback;
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (addr.isLoopback || addr.isLinkLocal) continue;
        fallback ??= addr.address;
        if (_isPrivateV4(addr.address)) return addr.address;
      }
    }
    return fallback;
  } catch (_) {}
  return null;
}

bool _isPrivateV4(String ip) {
  final parts = ip.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((p) => p == null)) return false;
  final a = parts[0]!;
  final b = parts[1]!;
  if (a == 10) return true;
  if (a == 192 && b == 168) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  return false;
}
