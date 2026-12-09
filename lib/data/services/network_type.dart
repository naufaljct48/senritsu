import 'dart:io';

import '../models/theme_settings.dart';

enum NetworkKind { wifi, cellular }

// ponytail: interface-name heuristic. VPN tunnels (utun/tun) and "Wi-Fi
// without internet" (en0 up, traffic actually on pdp_ip0) are not
// distinguished; switch to connectivity_plus if that matters.
/// Cellular only on iOS/Android when a cellular interface has an address and
/// no Wi-Fi interface does. Desktop and anything unrecognised count as Wi-Fi.
NetworkKind classifyNetwork(Iterable<String> namesWithAddress, String os) {
  final (cellular, wifi) = switch (os) {
    'ios' => (['pdp_ip'], ['en']),
    'android' => (['rmnet', 'ccmni'], ['wlan']),
    _ => (const <String>[], const <String>[]),
  };
  bool any(List<String> prefixes) =>
      namesWithAddress.any((n) => prefixes.any(n.startsWith));
  return any(cellular) && !any(wifi) ? NetworkKind.cellular : NetworkKind.wifi;
}

NetworkKind _last = NetworkKind.wifi;
DateTime _checkedAt = DateTime.fromMillisecondsSinceEpoch(0);

/// Live network kind, cached ~10 s. [fresh] bypasses the cache.
Future<NetworkKind> currentNetworkKind({bool fresh = false}) async {
  final now = DateTime.now();
  if (!fresh && now.difference(_checkedAt) < const Duration(seconds: 10)) {
    return _last;
  }
  try {
    final interfaces = await NetworkInterface.list();
    _last = classifyNetwork(
      interfaces.where((i) => i.addresses.isNotEmpty).map((i) => i.name),
      Platform.operatingSystem,
    );
  } catch (_) {
    _last = NetworkKind.wifi;
  }
  _checkedAt = now;
  return _last;
}

/// The one answer to "is data saver active right now?".
class DataSaverPolicy {
  DataSaverMode mode;

  DataSaverPolicy({this.mode = DataSaverMode.cellularOnly});

  Future<bool> isActive() async => switch (mode) {
        DataSaverMode.off => false,
        DataSaverMode.always => true,
        DataSaverMode.cellularOnly =>
          await currentNetworkKind() == NetworkKind.cellular,
      };
}
