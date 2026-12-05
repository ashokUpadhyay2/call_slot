import 'dart:io';
import 'dart:typed_data';

const String kServiceType = '_callslot._tcp';
const int kPreferredPort = 47820;
/// Bumped when the room state or messages change shape. Hosts turn away
/// guests on an older version. v3: taking over a slot from outside the
/// queue, and the "time's up" alert.
const int kProtocolVersion = 3;

/// True for addresses that can only come from the local network:
/// loopback, link-local, RFC 1918 private ranges and IPv6 unique-local.
bool isPrivateAddress(InternetAddress a) {
  if (a.isLoopback || a.isLinkLocal) return true;
  final raw = a.rawAddress;
  if (a.type == InternetAddressType.IPv4) {
    return raw[0] == 10 ||
        (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31) ||
        (raw[0] == 192 && raw[1] == 168);
  }
  if (a.type == InternetAddressType.IPv6 && raw.length == 16) {
    final mapped = raw.sublist(0, 10).every((b) => b == 0) && raw[10] == 0xff && raw[11] == 0xff;
    if (mapped) {
      return isPrivateAddress(InternetAddress.fromRawAddress(Uint8List.fromList(raw.sublist(12))));
    }
    return (raw[0] & 0xfe) == 0xfc; // fc00::/7
  }
  return false;
}

/// How likely an interface is to be the Wi-Fi/Ethernet LAN. Negative means
/// cellular, VPN, AWDL or a bridge — never somewhere teammates are.
int _interfaceScore(String name) {
  final n = name.toLowerCase();
  var score = 0;
  if (n == 'en0' || n.startsWith('wlan')) score += 10;
  if (n.startsWith('en') || n.startsWith('eth')) score += 5;
  // vgate: OnePlus/Oppo's mobile-data gateway; clat/v4-: IPv4 over a mobile
  // IPv6 network; ppp: dial-up style links.
  if (const ['pdp', 'rmnet', 'utun', 'bridge', 'awdl', 'llw', 'tun', 'ccmni', 'vgate', 'clat', 'v4-', 'ppp']
      .any(n.contains)) {
    score -= 20;
  }
  return score;
}

/// Private IPv4 addresses with their interface score, best first.
Future<List<(int, String)>> _scoredIPv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final scored = <(int, String)>[
      for (final i in interfaces)
        for (final a in i.addresses)
          if (isPrivateAddress(a)) (_interfaceScore(i.name), a.address),
    ];
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return scored;
  } catch (_) {
    return const [];
  }
}

/// This device's private IPv4 addresses, Wi-Fi/Ethernet first.
Future<List<String>> localIPv4Addresses() async =>
    {for (final s in await _scoredIPv4()) s.$2}.toList();

/// Only the addresses on Wi-Fi/Ethernet-like interfaces (no cellular or VPN),
/// i.e. the networks worth scanning for rooms.
Future<List<String>> lanIPv4Addresses() async =>
    {for (final s in await _scoredIPv4()) if (s.$1 >= 0) s.$2}.toList();

/// A Wi-Fi as a phone on it sees it: the /24 networks of its addresses
/// ([lanIPv4Addresses]), e.g. "10.11.6". Null with none.
String? lanKey(Iterable<String> ips) {
  final nets = {
    for (final ip in ips)
      if (ip.split('.').length == 4) ip.substring(0, ip.lastIndexOf('.')),
  }.toList()
    ..sort();
  return nets.isEmpty ? null : nets.join(',');
}

/// Whether two [lanKey]s are the same Wi-Fi: they share a network.
bool sameLan(String? a, String? b) {
  if (a == null || b == null) return false;
  final mine = a.split(',').toSet();
  return b.split(',').any(mine.contains);
}

/// The room-alert topics a phone has seen on one Wi-Fi (see Push, in
/// core/push.dart): which Wi-Fi ([lanKey]) and the topics, most recent last.
/// Phones on the same Wi-Fi pass them to each other when they meet in a
/// room, so a network that reaches the internet through several addresses
/// is heard on all of them.
typedef WifiTopics = ({String lan, List<String> topics});

final RegExp _wifiTopic = RegExp(r'^wifi-[A-Za-z0-9_-]{22}$');
final RegExp _lan = RegExp(r'^\d{1,3}\.\d{1,3}\.\d{1,3}(,\d{1,3}\.\d{1,3}\.\d{1,3})*$');

/// [WifiTopics] as another phone sent them ([wifiTopicsJson]), keeping only
/// what looks like topics (at most 5); null if there are none.
WifiTopics? wifiTopicsFrom(Object? json) {
  if (json is! Map) return null;
  final lan = json['lan'];
  final topics = json['topics'];
  if (lan is! String || lan.length > 200 || !_lan.hasMatch(lan) || topics is! List) return null;
  final valid = {for (final t in topics) if (t is String && _wifiTopic.hasMatch(t)) t}.take(5).toList();
  return valid.isEmpty ? null : (lan: lan, topics: valid);
}

Map<String, Object> wifiTopicsJson(WifiTopics w) => {'lan': w.lan, 'topics': w.topics};

/// Every host address in the /24 around each of [own] (x.y.z.1 – x.y.z.254).
List<String> subnetHosts(Iterable<String> own) {
  final hosts = <String>{};
  for (final ip in own) {
    final p = ip.split('.');
    if (p.length != 4) continue;
    final prefix = '${p[0]}.${p[1]}.${p[2]}';
    for (var i = 1; i < 255; i++) {
      hosts.add('$prefix.$i');
    }
  }
  return hosts.toList();
}

Uri wsUri(String host, int port) => Uri(scheme: 'ws', host: host, port: port, path: '/ws');
Uri infoUri(String host, int port) => Uri(scheme: 'http', host: host, port: port, path: '/info');
