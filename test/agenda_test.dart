import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:call_slot/app_controller.dart';
import 'package:call_slot/models/meeting_record.dart';
import 'package:call_slot/models/member.dart';
import 'package:call_slot/models/room_state.dart';
import 'package:call_slot/models/saved_room.dart';
import 'package:call_slot/net/client_session.dart';
import 'package:call_slot/net/host_session.dart';
import 'package:call_slot/net/net_utils.dart';
import 'package:call_slot/net/room_session.dart';
import 'package:call_slot/theme/app_theme.dart';
import 'package:call_slot/ui/sheets/sheets.dart';
import 'package:call_slot/ui/widgets/buttons.dart';
import 'package:call_slot/ui/widgets/transitions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _priya = Member(id: 'priya', name: 'Priya Sharma');

class _RealHttp extends HttpOverrides {}

Future<void> _until(bool Function() cond) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('the agenda is kept and passed along', () {
    test('rooms, saved rooms and meeting records carry it; older data has none', () {
      final room = RoomState(
        id: 'r1',
        name: 'Weekly 1:1s',
        emoji: '💬',
        meetingWith: '',
        agenda: 'Technical Discussions',
        host: _priya,
        createdAt: DateTime(2026, 12, 4, 9),
        availableFrom: DateTime(2026, 12, 4, 9),
        availableMinutes: 120,
      );
      final back = RoomState.fromJson(jsonDecode(jsonEncode(room.toJson())) as Map<String, dynamic>);
      expect(back.agenda, 'Technical Discussions');
      expect(back.copyWith(name: 'Renamed').agenda, 'Technical Discussions');
      expect(RoomState.fromJson(room.toJson()..remove('agenda')).agenda, '');

      final saved = SavedRoom(name: 'Weekly 1:1s', agenda: 'Admin Discussions', minutes: 90, usedAt: DateTime(2026));
      expect(SavedRoom.fromJson(saved.toJson()).agenda, 'Admin Discussions');
      // Saved before agendas: its "meeting with" is dropped.
      expect(SavedRoom.fromJson({'n': 'Old room', 'w': 'Priya (Manager)', 'min': 60, 'at': 0}).agenda, '');

      final entry = QueueEntry(
        id: 'e1',
        member: const Member(id: 'ana', name: 'Ana'),
        minutes: 15,
        status: EntryStatus.done,
        createdAt: DateTime(2026, 12, 4, 9),
        startedAt: DateTime(2026, 12, 4, 9),
        endedAt: DateTime(2026, 12, 4, 9, 14),
      );
      final rec = MeetingRecord.fromEntry(entry, room);
      expect(rec.agenda, 'Technical Discussions');
      expect(rec.meetingWith, 'Priya Sharma');
      expect(MeetingRecord.fromJson(rec.toJson()).agenda, 'Technical Discussions');
      expect(rec.copyWith(next: 'Next week').agenda, 'Technical Discussions');
      expect(MeetingRecord.fromJson(rec.toJson()..remove('ag')).agenda, '');
    });

    // Real sockets: the widget tests in this file swap in a fake HttpClient.
    test(
      'guests see the agenda, before joining (/info) and in the room',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final h = await HostSession.create(
          self: _priya,
          name: 'Weekly 1:1s',
          agenda: '  Management Discussions ',
          availableMinutes: 60,
          advertise: false,
        );
        final c = ClientSession(
          self: const Member(id: 'ana', name: 'Ana'),
          candidates: [wsUri('127.0.0.1', h.port)],
          displayName: 'Weekly 1:1s',
          displayEmoji: '💬',
        );
        try {
          final http = HttpClient();
          final res = await (await http.get('127.0.0.1', h.port, '/info')).close();
          final info = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
          http.close();
          expect(info['agenda'], 'Management Discussions');

          unawaited(c.connect());
          await _until(() => c.status == LinkStatus.live && c.state != null);
          expect(c.state!.agenda, 'Management Discussions');
        } finally {
          await c.close();
          await h.close();
        }
      }, _RealHttp()),
    );
  });

  group('create room sheet', () {
    Future<AppController> app(WidgetTester t) async {
      SharedPreferences.setMockInitialValues({'member_id': 'priya', 'member_name': 'Priya Sharma', 'role': 'admin'});
      final a = AppController();
      await t.runAsync(a.init);
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      return a;
    }

    Future<Future<CreateRoomResult?>> open(WidgetTester t, AppController a, {SavedRoom? initial}) async {
      late BuildContext ctx;
      await t.pumpWidget(
        AppScope(
          controller: a,
          child: MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: Builder(
                builder: (c) {
                  ctx = c;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      final result = showGlassSheet<CreateRoomResult>(ctx, builder: (_) => CreateRoomSheet(initial: initial));
      await t.pump(); // starts the slide-in
      await t.pump(const Duration(seconds: 1));
      return result;
    }

    String agendaText(WidgetTester t) => t.widget<EditableText>(find.byType(EditableText).at(1)).controller.text;
    bool chipOn(WidgetTester t, String label) => t.widget<ChipButton>(find.widgetWithText(ChipButton, label)).selected;

    Future<void> tapChip(WidgetTester t, String label) async {
      await t.ensureVisible(find.widgetWithText(ChipButton, label));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.widgetWithText(ChipButton, label));
      await t.pump(const Duration(milliseconds: 300));
    }

    testWidgets('asks for an agenda, not who people are meeting; presets fill it in', (t) async {
      final a = await app(t);
      final result = await open(t, a);

      expect(find.text('AGENDA'), findsOneWidget);
      expect(find.text('WHO ARE PEOPLE MEETING?'), findsNothing);
      for (final p in kAgendaPresets) {
        expect(find.widgetWithText(ChipButton, p), findsOneWidget);
      }
      expect(kAgendaPresets, ['Technical Discussions', 'Admin Discussions', 'Management Discussions']);
      expect(agendaText(t), '');

      await tapChip(t, 'Technical Discussions');
      expect(agendaText(t), 'Technical Discussions');
      expect(chipOn(t, 'Technical Discussions'), isTrue);

      // Another preset replaces it; tapping the chosen one again clears it.
      await tapChip(t, 'Admin Discussions');
      expect(agendaText(t), 'Admin Discussions');
      expect(chipOn(t, 'Technical Discussions'), isFalse);
      await tapChip(t, 'Admin Discussions');
      expect(agendaText(t), '');

      // A typed agenda of their own: no preset lit.
      await t.enterText(find.byType(EditableText).at(1), 'Q3 roadmap review');
      await t.pump();
      expect(kAgendaPresets.any((p) => chipOn(t, p)), isFalse);

      await tapChip(t, 'Management Discussions');
      await t.enterText(find.byType(EditableText).at(0), 'Weekly 1:1s');
      await t.pump();
      await t.ensureVisible(find.text('Create room'));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Create room'));
      await t.pump(const Duration(seconds: 1));

      final r = await result;
      expect(r?.name, 'Weekly 1:1s');
      expect(r?.agenda, 'Management Discussions');
    });

    testWidgets('a saved room opens with its last agenda', (t) async {
      final a = await app(t);
      final result = await open(
        t,
        a,
        initial: SavedRoom(name: 'Standup', agenda: 'Admin Discussions', minutes: 60, usedAt: DateTime(2026)),
      );
      expect(agendaText(t), 'Admin Discussions');
      expect(chipOn(t, 'Admin Discussions'), isTrue);

      await t.ensureVisible(find.text('Open room').last);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Open room').last);
      await t.pump(const Duration(seconds: 1));
      expect((await result)?.agenda, 'Admin Discussions');
    });
  });
}
