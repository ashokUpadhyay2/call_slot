import 'package:call_slot/core/room_engine.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_event.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/sheets/sheets.dart';
import 'package:call_slot/ui/widgets/transitions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _priya = Member(id: 'priya', name: 'Priya Sharma');
const _ana = Member(id: 'ana', name: 'Ana Lopez');
const _ben = Member(id: 'ben', name: 'Ben Okafor');
const _cat = Member(id: 'cat', name: 'Cat Lee');

/// The admin's side of a room, run straight on a [RoomEngine].
class _AdminSession extends RoomSession {
  _AdminSession(this.engine);
  final RoomEngine engine;

  @override
  RoomState get state => engine.state;
  @override
  LinkStatus get status => LinkStatus.live;
  @override
  Member get self => _priya;
  @override
  bool get isHost => true;
  @override
  Stream<RoomEvent> get events => const Stream.empty();
  @override
  String get roomId => engine.state.id;
  @override
  String get displayName => engine.state.name;
  @override
  String get displayEmoji => engine.state.emoji;

  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    engine.apply(self.id, {...payload, 't': type}, now());
    notifyListeners();
  }

  @override
  Future<void> close({bool end = true}) async {}
}

void main() {
  late _AdminSession s;

  setUp(() {
    final now = DateTime.now();
    final e = RoomEngine(
      RoomState(
        id: 'r1',
        name: 'Weekly 1:1s',
        emoji: '💬',
        meetingWith: '',
        host: _priya,
        createdAt: now,
        availableFrom: now,
        availableMinutes: 120,
      ),
      now: now,
    );
    e.setOnline([_ana, _ben, _cat]);
    s = _AdminSession(e);
    // Ana has had her meeting.
    s.engine.apply('ana', {'t': 'join', 'minutes': 10, 'note': 'Promo'}, now);
    s.send('start', {'id': s.state.entryOf('ana')!.id});
    s.send('finish', {'id': s.state.entryOf('ana')!.id});
  });

  Future<Future<String?>> open(WidgetTester t, Member m) async {
    late BuildContext ctx;
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox.expand();
      }),
    ));
    final met = s.state.completed.where((e) => e.member.id == m.id).firstOrNull;
    final result = showGlassSheet<String>(ctx, builder: (_) => MemberActionsSheet(member: m, session: s, met: met));
    await t.pumpAndSettle();
    return result;
  }

  testWidgets('the admin calls someone back in after their meeting', (t) async {
    final result = await open(t, _ana);
    expect(find.text('Call Ana back in now'), findsOneWidget);
    expect(find.textContaining('Starts a 10m meeting with Ana now'), findsOneWidget);
    expect(find.textContaining('took'), findsOneWidget);
    await t.tap(find.text('Call Ana back in now'));
    await t.pumpAndSettle();
    expect(await result, 'pull');
  });

  testWidgets('during a meeting, the call goes in next', (t) async {
    s.engine.apply('ben', {'t': 'join', 'minutes': 15}, DateTime.now());
    s.send('start', {'id': s.state.entryOf('ben')!.id});
    await open(t, _cat);
    expect(find.text('Call Cat in next'), findsOneWidget);
    expect(find.textContaining('as soon as your meeting with Ben ends'), findsOneWidget);
  });

  testWidgets('someone who left the room can’t be called in', (t) async {
    s.engine.setOnline([_ben, _cat]);
    await open(t, _ana);
    expect(find.text('Not in the room right now'), findsOneWidget);
    expect(find.textContaining('needs to be in the room'), findsOneWidget);
    expect(find.text('Call Ana back in now'), findsNothing);
  });
}
