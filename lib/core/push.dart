import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../firebase_options.dart';
import '../models/member.dart';

/// A push notification that arrived while Call Slot was on screen. (In the
/// background or closed, Android shows it in the shade by itself.)
typedef PushMessage = ({String title, String body});

/// An admin opened a room on this phone's Wi-Fi, heard while on screen.
typedef PushedRoom = ({Member admin, String roomId, String roomName});

/// Push notifications over the internet, through Firebase Cloud Messaging.
/// Unlike everything else in the app they don't need the admin nearby, and
/// they arrive with Call Slot closed.
///
/// Their main use is room alerts on the same Wi-Fi: each phone tells a small
/// Cloudflare Worker (push-server/) which Wi-Fi it's on ([wifiTopic]), and
/// an admin opening a room ([announceRoom]) has it send a message to every
/// phone there. Straight to each phone by its [installationId], which
/// arrives in a second or two, and to the Wi-Fi's topic as a backup (topic
/// messages can take a minute). With the app in the background or closed,
/// RoomPushService.kt turns that into the same alert as a room seen over
/// Bluetooth (RoomWatch.kt), one per room whichever comes first.
///
/// The Firebase project is callslot-e25d3 (lib/firebase_options.dart and
/// android/app/google-services.json, made by `flutterfire configure`).
/// Android only for now: iPhones also need an APNs key from an Apple
/// developer account. If Firebase can't start, the app works as before.
class Push {
  Push._();

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool _ready = false;

  /// Firebase is set up for this build and started.
  static bool get ready => _ready;

  static final StreamController<PushMessage> _foreground = StreamController.broadcast();
  static final StreamController<PushedRoom> _roomOpened = StreamController.broadcast();

  /// Pushes sent from the Firebase console that arrive while the app is on
  /// screen, for it to show itself.
  static Stream<PushMessage> get foreground => _foreground.stream;

  /// Rooms opening on this Wi-Fi, heard while the app is on screen.
  static Stream<PushedRoom> get roomOpened => _roomOpened.stream;

  static Future<void>? _starting;

  static const _kInstallationId = 'push_fid_v1';
  static String? _fid;
  static final StreamController<String> _registered = StreamController.broadcast();

  /// This install's Firebase Installation ID, once Firebase has given it:
  /// where room alerts are sent straight to. Kept across launches.
  static String? get installationId => _fid;

  /// [installationId] arriving, or changing.
  static Stream<String> get registered => _registered.stream;

  /// Starts Firebase and registers this phone for pushes. Safe to call more
  /// than once.
  static Future<void> start() => _starting ??= _start();

  static Future<void> _start() async {
    if (!supported) return;
    try {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    } catch (e) {
      debugPrint('CallSlot: push unavailable, Firebase didn’t start ($e)');
      return;
    }
    _ready = true;
    final messaging = FirebaseMessaging.instance;
    final prefs = await SharedPreferences.getInstance();
    _fid = prefs.getString(_kInstallationId);
    // Also where the Firebase console's "Send test message" sends to.
    messaging.onRegistered.listen((fid) {
      debugPrint('CallSlot: push installation id $fid');
      if (fid.isEmpty || fid == _fid) return;
      _fid = fid;
      unawaited(prefs.setString(_kInstallationId, fid));
      _registered.add(fid);
    });
    FirebaseMessaging.onMessage.listen(_onMessage);
    try {
      await messaging.register();
    } catch (e) {
      // No Google Play services, or no internet the first time: Firebase
      // keeps trying on its own and [onRegistered] fires once it gets there.
      debugPrint('CallSlot: push registration failed ($e)');
    }
  }

  static void _onMessage(RemoteMessage m) {
    final room = roomFrom(m.data);
    if (room != null) {
      _roomOpened.add(room);
      return;
    }
    final n = m.notification;
    final title = n?.title ?? m.data['title']?.toString() ?? '';
    final body = n?.body ?? m.data['body']?.toString() ?? '';
    if (title.isEmpty && body.isEmpty) return;
    _foreground.add((title: title, body: body));
  }

  /// The room in a "room opened" message from push-server/, or null
  /// for any other message.
  @visibleForTesting
  static PushedRoom? roomFrom(Map<String, dynamic> data) {
    if (data['kind'] != 'room_opened') return null;
    final adminId = data['adminId']?.toString() ?? '';
    final roomId = data['roomId']?.toString() ?? '';
    if (adminId.isEmpty || roomId.isEmpty) return null;
    return (
      admin: Member(id: adminId, name: data['adminName']?.toString() ?? ''),
      roomId: roomId,
      roomName: data['roomName']?.toString() ?? '',
    );
  }

  // ---------------------------------------------------------------------------
  // Room alerts on the same Wi-Fi

  /// The Cloudflare Worker in push-server/ (`npx wrangler deploy`). Empty:
  /// room alerts over Wi-Fi are off for this build.
  static const _server = String.fromEnvironment(
    'PUSH_URL',
    defaultValue: 'https://call-slot-alerts.srivastavamadhwansh.workers.dev',
  );

  /// Sent with every request so stray traffic is turned away (the
  /// CALLSLOT_PUSH_KEY secret on the server). Anything compiled into the app
  /// can be read out of it; what really limits these requests is that each
  /// one only ever reaches the network it comes from. Override per build:
  ///
  ///   flutter run --dart-define=PUSH_KEY=...
  static const _key = String.fromEnvironment('PUSH_KEY', defaultValue: 'nwcWHN3st-jJMrj8q-m8iQ6D-mj62BPa');

  /// The topic for the Wi-Fi this phone is on, as the server sees it now (by
  /// the network's public IPv4 address). A network with more than one
  /// internet line has a topic for each and switches between them, so the
  /// app keeps every one it sees on a Wi-Fi: [known], the others seen on
  /// this one. The server remembers this phone as listening on all of them,
  /// for rooms opening there to be sent straight to it. Null without
  /// internet.
  static Future<String?> wifiTopic({List<String> known = const []}) async {
    final r = await _post('/network', {'fid': ?_fid, 'topics': known});
    final topic = r?['topic'];
    return topic is String && topic.isNotEmpty ? topic : null;
  }

  /// Tells the server to stop sending room alerts straight to this phone
  /// (room alerts off, or signed out). False if it couldn't be reached.
  static Future<bool> forget() async {
    final fid = _fid;
    if (fid == null) return true;
    return await _post('/forget', {'fid': fid}) != null;
  }

  /// Starts hearing about rooms opening on [topic]'s network.
  static Future<bool> listen(String topic) => _topic(topic, subscribe: true);

  /// Stops hearing about rooms opening on [topic]'s network.
  static Future<bool> stopListening(String topic) => _topic(topic, subscribe: false);

  static Future<bool> _topic(String topic, {required bool subscribe}) async {
    if (!_ready) return false;
    try {
      final m = FirebaseMessaging.instance;
      await (subscribe ? m.subscribeToTopic(topic) : m.unsubscribeFromTopic(topic));
      return true;
    } catch (e) {
      debugPrint('CallSlot: couldn’t ${subscribe ? 'listen to' : 'leave'} the Wi-Fi’s room alerts ($e)');
      return false;
    }
  }

  /// Tells everyone listening on this phone's Wi-Fi that [admin] opened a
  /// room: under the topic the request comes from, and [topics] (the others
  /// seen on this Wi-Fi); not this phone itself. Once sent, the topic it
  /// came from (for the app to keep); null if it wasn't.
  static Future<String?> announceRoom({
    required Member admin,
    required String roomId,
    required String roomName,
    List<String> topics = const [],
  }) async {
    final r = await _post('/opened', {
      'adminId': admin.id,
      'adminName': admin.name,
      'roomId': roomId,
      'roomName': roomName,
      'topics': topics,
      'fid': ?_fid,
    });
    final topic = r?['topic'];
    return r?['ok'] == true && topic is String ? topic : null;
  }

  static Future<Map<String, dynamic>?> _post(String path, Map<String, Object?> body) async {
    if (!_ready || _server.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    // Over IPv4 only: the server tells networks apart by their public IPv4
    // address. A phone's IPv6 address is its own, so it says nothing about
    // who else is on the same Wi-Fi.
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      final v4 = await InternetAddress.lookup(uri.host, type: InternetAddressType.IPv4);
      if (v4.isEmpty) throw SocketException('No IPv4 address for ${uri.host}');
      return SecureSocket.startConnect(v4.first, uri.port);
    };
    try {
      final req = await client.postUrl(Uri.parse('$_server$path'));
      req.headers.contentType = ContentType.json;
      req.headers.set('x-callslot-key', _key);
      req.write(jsonEncode(body));
      final res = await req.close().timeout(const Duration(seconds: 20));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      if (res.statusCode != HttpStatus.ok) {
        debugPrint('CallSlot: room alerts server said ${res.statusCode} to $path ($text)');
        return null;
      }
      final json = jsonDecode(text);
      return json is Map<String, dynamic> ? json : null;
    } catch (e) {
      debugPrint('CallSlot: room alerts server unreachable ($e)');
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
