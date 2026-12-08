import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart';
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../core/push.dart';
import '../../core/room_engine.dart';
import '../../core/room_watch.dart';
import '../../models/member.dart';
import '../../models/saved_room.dart';
import '../../models/room_state.dart';
import '../../net/ble/ble_host.dart';
import '../../net/host_session.dart';
import '../../net/net_utils.dart';
import '../../net/room_session.dart';
import '../../theme/app_theme.dart';
import '../widgets/avatar.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/island.dart';
import '../widgets/liquid_selector.dart';
import '../widgets/pressable.dart';
import '../widgets/ripples.dart';
import '../widgets/rolling_text.dart';
import '../widgets/transitions.dart';

// -----------------------------------------------------------------------------
// Shared bits

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.title, [this.subtitle]);
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: T.title.copyWith(fontSize: 24)),
      if (subtitle != null) ...[
        const SizedBox(height: 4),
        Text(
          subtitle!,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.65)),
        ),
      ],
    ],
  );
}

class SheetAction {
  const SheetAction(this.id, this.icon, this.label, {this.destructive = false});
  final String id;
  final IconData icon;
  final String label;
  final bool destructive;
}

class _ActionList extends StatelessWidget {
  const _ActionList(this.actions);
  final List<SheetAction> actions;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var i = 0; i < actions.length; i++)
        Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Pressable(
                onTap: () => Navigator.of(context).pop(actions[i].id),
                pressedScale: 0.97,
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    color: actions[i].destructive
                        ? Palette.pine.withValues(alpha: 0.45)
                        : Palette.mint.withValues(alpha: 0.06),
                    border: Border.all(
                      color: Palette.mint.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        actions[i].icon,
                        color: actions[i].destructive
                            ? Palette.mint
                            : Palette.sage,
                        size: 22,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          actions[i].label,
                          style: T.headline.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        CupertinoIcons.chevron_right,
                        size: 14,
                        color: Palette.sage.withValues(alpha: 0.6),
                      ),
                    ],
                  ),
                ),
              ),
            )
            .animate(delay: (40 * i).ms)
            .fadeIn(duration: 300.ms)
            .moveY(begin: 12, end: 0, curve: Curves.easeOutCubic),
    ],
  );
}

Future<bool> confirmGlass(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  IconData icon = CupertinoIcons.exclamationmark_circle,
}) async {
  final ok = await showGlassSheet<bool>(
    context,
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(icon, size: 40, color: Palette.sage).animate().scaleXY(
          begin: 0.4,
          end: 1,
          duration: 700.ms,
          curve: Curves.elasticOut,
        ),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center, style: T.title),
        const SizedBox(height: 8),
        Text(
          message,
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(
              child: GlassButton(
                label: 'Cancel',
                expand: true,
                onTap: () => Navigator.pop(context, false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: PrimaryButton(
                label: confirmLabel,
                height: 52,
                shimmer: false,
                onTap: () => Navigator.pop(context, true),
              ),
            ),
          ],
        ),
      ],
    ),
  );
  return ok ?? false;
}

// -----------------------------------------------------------------------------
// Create room

class CreateRoomResult {
  const CreateRoomResult(
    this.name,
    this.agenda,
    this.availableFrom,
    this.availableMinutes,
  );
  final String name;
  final String agenda;
  final DateTime availableFrom;
  final int availableMinutes;
}

/// Agendas offered with one tap when opening a room.
const kAgendaPresets = [
  'Technical Discussions',
  'Admin Discussions',
  'Management Discussions',
];

/// Opens a room. The admin's earlier rooms are offered (and the most recent
/// one, or [initial], filled in), so a regular room only needs its time.
class CreateRoomSheet extends StatefulWidget {
  const CreateRoomSheet({super.key, this.initial});

  /// A saved room to open again.
  final SavedRoom? initial;

  @override
  State<CreateRoomSheet> createState() => _CreateRoomSheetState();
}

class _CreateRoomSheetState extends State<CreateRoomSheet> {
  final _name = TextEditingController();
  final _agenda = TextEditingController();
  AvailabilityChoice _window = AvailabilityChoice.now(120);
  List<SavedRoom> _saved = const [];
  String? _picked;

  @override
  void initState() {
    super.initState();
    _saved = AppScope.read(context).savedRooms;
    final start = widget.initial ?? _saved.firstOrNull;
    if (start != null) _use(start);
  }

  void _use(SavedRoom r) {
    _name.text = r.name;
    _agenda.text = r.agenda;
    _window = _window.copyWith(minutes: r.minutes);
    _picked = r.key;
  }

  void _newRoom() {
    _name.clear();
    _agenda.clear();
    _picked = null;
  }

  /// Fills the agenda with [preset], or clears it if it's already that.
  void _usePreset(String preset) {
    final text = _isPreset(preset) ? '' : preset;
    _agenda.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  bool _isPreset(String preset) =>
      _agenda.text.trim().toLowerCase() == preset.toLowerCase();

  @override
  void dispose() {
    _name.dispose();
    _agenda.dispose();
    super.dispose();
  }

  bool get _valid =>
      _name.text.trim().isNotEmpty && _window.isValid(DateTime.now());

  void _submit() {
    if (!_valid) return;
    final w = _window.resolve(DateTime.now());
    Navigator.pop(
      context,
      CreateRoomResult(_name.text.trim(), _agenda.text.trim(), w.from, w.minutes),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reopening = _picked != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetTitle(
          reopening ? 'Open room' : 'New room',
          reopening
              ? 'Just set when you’re available.'
              : 'Guests nearby or on this Wi-Fi will see it instantly.',
        ),
        if (_saved.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('YOUR ROOMS', style: T.overline),
          const SizedBox(height: 8),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              children: [
                for (final r in _saved) ...[
                  ChipButton(
                    label: r.name,
                    selected: r.key == _picked,
                    onTap: () => setState(() => _use(r)),
                  ),
                  const SizedBox(width: 8),
                ],
                ChipButton(
                  label: 'New room',
                  icon: CupertinoIcons.add,
                  selected: _picked == null,
                  onTap: () => setState(_newRoom),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 18),
        Text('ROOM NAME', style: T.overline),
        const SizedBox(height: 8),
        GlassField(
          controller: _name,

          icon: CupertinoIcons.textformat,
          autofocus: _saved.isEmpty,
          maxLength: 40,
          onChanged: (_) => setState(() {
            final key = _name.text.trim().toLowerCase();
            _picked = _saved.any((r) => r.key == key) ? key : null;
          }),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 14),
        Text('AGENDA', style: T.overline),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in kAgendaPresets)
              ChipButton(
                label: p,
                selected: _isPreset(p),
                shrinkToFit: true,
                onTap: () => setState(() => _usePreset(p)),
              ),
          ],
        ),
        const SizedBox(height: 10),
        GlassField(
          controller: _agenda,
          hint: 'Or type your own',
          icon: CupertinoIcons.list_bullet,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 20),
        AvailabilityPicker(
          value: _window,
          onChanged: (v) => setState(() => _window = v),
        ),
        const SizedBox(height: 22),
        PrimaryButton(
          label: reopening ? 'Open room' : 'Create room',
          icon: reopening ? CupertinoIcons.arrow_right : CupertinoIcons.add,
          onTap: _valid ? _submit : null,
        ),
        if (!reopening) ...[
          const SizedBox(height: 8),
          Text(
            'It’ll be saved under “Your rooms” so you can open it again in one tap.',
            textAlign: TextAlign.center,
            style: T.caption.copyWith(fontSize: 12),
          ),
        ],
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Availability

/// When the admin is available for meetings: starting now or at a set time,
/// for a number of minutes. A start time can never be in the past, except
/// that a window which has already begun may keep its start ([started]).
class AvailabilityChoice {
  const AvailabilityChoice._(this.at, this.minutes, {this.started});

  factory AvailabilityChoice.now(int minutes) => AvailabilityChoice._(null, minutes);
  factory AvailabilityChoice.at(DateTime at, int minutes) => AvailabilityChoice._(at, minutes);

  /// Changing a live room's window that starts at [from]: if it has already
  /// begun, its start can be kept.
  factory AvailabilityChoice.editing(DateTime from, int minutes, DateTime now) =>
      AvailabilityChoice._(from, minutes, started: from.isAfter(now) ? null : from);

  /// Null means "from now".
  final DateTime? at;
  final int minutes;

  /// The start of a window that is already under way.
  final DateTime? started;

  bool get keepsStart => started != null && at == started;

  AvailabilityChoice copyWith({DateTime? at, bool clearAt = false, int? minutes}) =>
      AvailabilityChoice._(clearAt ? null : (at ?? this.at), minutes ?? this.minutes, started: started);

  ({DateTime from, int minutes}) resolve(DateTime now) => (from: at ?? now, minutes: minutes);

  /// A picked start that has gone by (e.g. the sheet sat open for a while).
  bool startPassed(DateTime now) =>
      at != null && !keepsStart && at!.isBefore(now.subtract(RoomEngine.startGrace));

  bool isValid(DateTime now) {
    if (startPassed(now)) return false;
    final r = resolve(now);
    return r.from.add(Duration(minutes: r.minutes)).isAfter(now);
  }
}

/// The earliest time the picker offers: the next 5-minute mark after [now]
/// ("From now" covers the present).
DateTime _nextFive(DateTime now) {
  final t = DateTime(now.year, now.month, now.day, now.hour, now.minute);
  return t.add(Duration(minutes: 5 - t.minute % 5));
}

class AvailabilityPicker extends StatefulWidget {
  const AvailabilityPicker({super.key, required this.value, required this.onChanged});
  final AvailabilityChoice value;
  final ValueChanged<AvailabilityChoice> onChanged;

  @override
  State<AvailabilityPicker> createState() => _AvailabilityPickerState();
}

enum _Start { since, now, pick }

class _AvailabilityPickerState extends State<AvailabilityPicker> {
  static const _presets = [60, 90, 120, 180, 240];
  static const _step = 30;

  /// How far ahead a start can be picked.
  static const _daysAhead = 7;

  AvailabilityChoice get v => widget.value;

  _Start get _start => v.keepsStart
      ? _Start.since
      : v.at == null
          ? _Start.now
          : _Start.pick;

  void _setMinutes(int m) {
    final clamped = m.clamp(RoomEngine.minWindowMinutes, RoomEngine.maxWindowMinutes);
    if (clamped == v.minutes) return;
    HapticFeedback.selectionClick();
    widget.onChanged(v.copyWith(minutes: clamped));
  }

  /// A first suggestion when switching to "Pick a time": the next quarter hour.
  DateTime _suggested(DateTime now) => DateTime(now.year, now.month, now.day, now.hour, (now.minute ~/ 15 + 1) * 15);

  @override
  Widget build(BuildContext context) => TickBuilder(
        // Keeps "now" and the earliest pickable time current while open.
        interval: const Duration(seconds: 30),
        builder: _content,
      );

  Widget _content(BuildContext context) {
    final now = DateTime.now();
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final r = v.resolve(now);
    final until = r.from.add(Duration(minutes: r.minutes));
    final valid = v.isValid(now);
    final day = fmtRelativeDay(r.from, now);
    final summary = v.startPassed(now)
        ? 'That time has already passed — pick a later one'
        : !valid
            ? 'That time has already passed'
            : 'Available ${fmtTimeRange(r.from, until, use24h: use24h)}${day == 'Today' ? '' : ' · ${day.toLowerCase()}'}';
    final down = v.minutes <= 60 ? v.minutes - 15 : ((v.minutes - 1) ~/ _step) * _step;
    final up = v.minutes < 60 ? v.minutes + 15 : (v.minutes ~/ _step + 1) * _step;
    final earliest = _nextFive(now);
    final latest = DateTime(now.year, now.month, now.day + _daysAhead, 23, 55);
    final picked = v.at;
    if (_start == _Start.pick && picked != null && picked.isBefore(earliest.subtract(const Duration(minutes: 5)))) {
      // The sheet sat open past the picked time: move it to the earliest one.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.value.at == picked) widget.onChanged(widget.value.copyWith(at: earliest));
      });
    }
    final started = v.started;
    final pickedLabel = v.at == null || _start != _Start.pick
        ? 'Pick a time'
        : [
            if (fmtRelativeDay(v.at!, now) != 'Today') fmtRelativeDay(v.at!, now),
            'From ${fmtTime(v.at!, use24h: use24h)}',
          ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('WHEN ARE YOU AVAILABLE FOR MEETINGS?', style: T.overline),
        const SizedBox(height: 10),
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            children: [
              if (started != null) ...[
                ChipButton(
                  label: 'Since ${fmtTime(started, use24h: use24h)}',
                  icon: CupertinoIcons.checkmark_circle,
                  selected: _start == _Start.since,
                  onTap: () => widget.onChanged(v.copyWith(at: started)),
                ),
                const SizedBox(width: 8),
              ],
              ChipButton(
                label: 'From now',
                icon: CupertinoIcons.bolt_fill,
                selected: _start == _Start.now,
                onTap: () => widget.onChanged(v.copyWith(clearAt: true)),
              ),
              const SizedBox(width: 8),
              ChipButton(
                label: pickedLabel,
                icon: CupertinoIcons.clock,
                selected: _start == _Start.pick,
                onTap: () {
                  if (_start != _Start.pick) widget.onChanged(v.copyWith(at: _suggested(now)));
                },
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          child: _start == _Start.pick
              ? Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SizedBox(
                    height: 160,
                    child: CupertinoTheme(
                      data: CupertinoThemeData(
                        brightness: Palette.brightness,
                        textTheme: CupertinoTextThemeData(
                          dateTimePickerTextStyle: TextStyle(color: Palette.mint, fontSize: 20),
                        ),
                      ),
                      // The day is part of the wheel, and nothing before the
                      // next 5-minute mark can be picked.
                      child: CupertinoDatePicker(
                        key: ValueKey(earliest),
                        mode: CupertinoDatePickerMode.dateAndTime,
                        minuteInterval: 5,
                        use24hFormat: use24h,
                        minimumDate: earliest,
                        maximumDate: latest,
                        initialDateTime: _clampPick(v.at!, earliest, latest),
                        onDateTimeChanged: (t) => widget.onChanged(v.copyWith(at: t)),
                      ),
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
        const SizedBox(height: 16),
        Text('FOR HOW LONG?', style: T.overline),
        const SizedBox(height: 8),
        Row(
          children: [
            GlassIconButton(
              icon: CupertinoIcons.minus,
              size: 48,
              onTap: v.minutes > RoomEngine.minWindowMinutes ? () => _setMinutes(down) : null,
            ),
            Expanded(
              child: Center(
                child: RollingText(
                  fmtMinutes(v.minutes),
                  style: T.timer.copyWith(fontSize: 44, fontWeight: FontWeight.w300),
                ),
              ),
            ),
            GlassIconButton(
              icon: CupertinoIcons.plus,
              size: 48,
              onTap: v.minutes < RoomEngine.maxWindowMinutes ? () => _setMinutes(up) : null,
            ),
          ],
        ),
        const SizedBox(height: 12),
        LiquidSelector<int>(
          values: _presets,
          selected: v.minutes,
          onChanged: _setMinutes,
          label: (m) => m % 60 == 0 ? '${m ~/ 60}h' : '${m / 60}h',
          height: 50,
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              valid ? CupertinoIcons.calendar : CupertinoIcons.exclamationmark_circle,
              size: 16,
              color: Palette.sage,
            ),
            const SizedBox(width: 8),
            Flexible(child: Text(summary, style: T.callout)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Guests can only book up to this much time in total.',
          textAlign: TextAlign.center,
          style: T.caption.copyWith(fontSize: 12),
        ),
      ],
    );
  }

  /// The picker's starting point: [at] on a 5-minute mark, within range.
  static DateTime _clampPick(DateTime at, DateTime earliest, DateTime latest) {
    var t = DateTime(at.year, at.month, at.day, at.hour, at.minute - at.minute % 5);
    if (t.isBefore(earliest)) t = earliest;
    if (t.isAfter(latest)) t = latest;
    return t;
  }
}

/// The admin changes their available time for a live room.
class AvailabilitySheet extends StatefulWidget {
  const AvailabilitySheet({super.key, required this.session});
  final RoomSession session;

  @override
  State<AvailabilitySheet> createState() => _AvailabilitySheetState();
}

class _AvailabilitySheetState extends State<AvailabilitySheet> {
  late AvailabilityChoice _v = AvailabilityChoice.editing(
    widget.session.toLocal(widget.session.state!.availableFrom),
    widget.session.state!.availableMinutes,
    DateTime.now(),
  );

  @override
  Widget build(BuildContext context) {
    final valid = _v.isValid(DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SheetTitle('Your availability', 'Staying longer? Extend it so more guests can join.'),
        const SizedBox(height: 18),
        AvailabilityPicker(value: _v, onChanged: (v) => setState(() => _v = v)),
        const SizedBox(height: 22),
        PrimaryButton(
          label: 'Save availability',
          icon: CupertinoIcons.checkmark_alt,
          onTap: !valid
              ? null
              : () {
                  final r = _v.resolve(DateTime.now());
                  widget.session.send('set_window', {
                    'from': r.from.add(widget.session.clockOffset).millisecondsSinceEpoch,
                    'minutes': r.minutes,
                  });
                  Navigator.pop(context);
                },
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Join by address

class JoinAddressResult {
  const JoinAddressResult(this.host, this.port);
  final String host;
  final int port;
}

class JoinAddressSheet extends StatefulWidget {
  const JoinAddressSheet({super.key});
  @override
  State<JoinAddressSheet> createState() => _JoinAddressSheetState();
}

class _JoinAddressSheetState extends State<JoinAddressSheet> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '$kPreferredPort');

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  JoinAddressResult? get _parsed {
    var host = _host.text.trim();
    var port = int.tryParse(_port.text.trim()) ?? kPreferredPort;
    final m = RegExp(r'^(.+?)\s*:\s*(\d{2,5})$').firstMatch(host);
    if (m != null) {
      host = m.group(1)!;
      port = int.parse(m.group(2)!);
    }
    if (host.isEmpty || port <= 0 || port > 65535) return null;
    return JoinAddressResult(host, port);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _SheetTitle(
        'Join by address',
        'If a room doesn’t show up automatically, ask the host for the address under “Invite”.',
      ),
      const SizedBox(height: 20),
      Text('HOST ADDRESS', style: T.overline),
      const SizedBox(height: 8),
      GlassField(
        controller: _host,
        hint: '192.168.1.42',
        icon: CupertinoIcons.wifi,
        autofocus: true,
        keyboardType: TextInputType.url,
        textCapitalization: TextCapitalization.none,
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 14),
      Text('PORT', style: T.overline),
      const SizedBox(height: 8),
      GlassField(
        controller: _port,
        hint: '$kPreferredPort',
        icon: CupertinoIcons.number,
        keyboardType: TextInputType.number,
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 22),
      PrimaryButton(
        label: 'Connect',
        icon: CupertinoIcons.arrow_right_circle_fill,
        onTap: _parsed == null ? null : () => Navigator.pop(context, _parsed),
      ),
    ],
  );
}

// -----------------------------------------------------------------------------
// Profile

class ProfileSheet extends StatefulWidget {
  const ProfileSheet({super.key});
  @override
  State<ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<ProfileSheet> {
  late final TextEditingController _name;
  late final String _id;

  @override
  void initState() {
    super.initState();
    final p = AppScope.read(context).profile!;
    _name = TextEditingController(text: p.name);
    _id = p.id;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    final admin = app.isAdmin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: _SheetTitle('Your profile')),
            Tag(
              admin ? 'ADMIN' : 'GUEST',
              filled: admin,
              icon: admin
                  ? CupertinoIcons.star_fill
                  : CupertinoIcons.person_fill,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          admin
              ? 'Signed in as admin. You can create rooms and run meetings.'
              : 'Guests just need a name. This is how admins see you in their queue.',
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.65)),
        ),
        const SizedBox(height: 18),
        Center(
          child: Avatar(
            member: Member(id: _id, name: _name.text),
            size: 72,
            ring: true,
          ),
        ),
        const SizedBox(height: 18),
        GlassField(
          controller: _name,
          hint: 'Your name',
          icon: CupertinoIcons.person_fill,
          textCapitalization: TextCapitalization.words,
          maxLength: 32,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        ListenableBuilder(
          listenable: app,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingRow(
                icon: app.soundsOn ? CupertinoIcons.speaker_2_fill : CupertinoIcons.speaker_slash_fill,
                title: 'Sounds',
                subtitle: 'Joining a queue, meetings starting and ending',
                value: app.soundsOn,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  app.setSoundsOn(v);
                },
              ),
              const SizedBox(height: 8),
              _AppearanceRow(value: app.appearance, onChanged: app.setAppearance),
              if (roomAlertsSupported) ...[
                const SizedBox(height: 8),
                _RoomAlertsRow(
                  on: app.roomAlertsOn,
                  onChanged: app.setRoomAlertsOn,
                  muted: app.mutedAdmins,
                  onUnmute: (m) => app.setMuted(m, false),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        PrimaryButton(
          label: 'Save',
          icon: CupertinoIcons.checkmark_alt,
          onTap: _name.text.trim().length < 2
              ? null
              : () {
                  app.saveProfile(_name.text);
                  Navigator.pop(context);
                },
        ),
        const SizedBox(height: 10),
        GlassButton(
          label: admin ? 'Log out of admin' : 'Admin login',
          icon: admin
              ? CupertinoIcons.square_arrow_left
              : CupertinoIcons.lock_shield,
          expand: true,
          onTap: () => Navigator.pop(context, admin ? 'logout' : 'admin'),
        ),
      ],
    );
  }
}

/// Light, dark, or the phone's setting (the default).
class _AppearanceRow extends StatelessWidget {
  const _AppearanceRow({required this.value, required this.onChanged});
  final Appearance value;
  final ValueChanged<Appearance> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(18),
      color: Palette.mint.withValues(alpha: 0.06),
      border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              switch (value) {
                Appearance.system => CupertinoIcons.circle_lefthalf_fill,
                Appearance.light => CupertinoIcons.sun_max_fill,
                Appearance.dark => CupertinoIcons.moon_fill,
              },
              color: Palette.sage,
              size: 20,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Appearance', style: T.headline.copyWith(fontWeight: FontWeight.w500)),
                  Text(
                    switch (value) {
                      Appearance.system => 'Follows your phone’s light or dark setting',
                      Appearance.light => 'Always light',
                      Appearance.dark => 'Always dark',
                    },
                    style: T.caption.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: LiquidSelector<Appearance>(
            values: Appearance.values,
            selected: value,
            onChanged: onChanged,
            label: (a) => a.label,
            height: 44,
          ),
        ),
      ],
    ),
  );
}

/// "Room alerts": hearing when someone opens a room nearby, even with the app
/// closed. A switch, what (if anything) keeps alerts from arriving right
/// now, and the admins muted from the room screen, each with a way back.
class _RoomAlertsRow extends StatefulWidget {
  const _RoomAlertsRow({required this.on, required this.onChanged, required this.muted, required this.onUnmute});
  final bool on;
  final ValueChanged<bool> onChanged;
  final List<Member> muted;
  final ValueChanged<Member> onUnmute;

  @override
  State<_RoomAlertsRow> createState() => _RoomAlertsRowState();
}

class _RoomAlertsRowState extends State<_RoomAlertsRow> {
  late final Future<WatchBlocker?> _blocker = RoomWatch.blocker();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(18),
      color: Palette.mint.withValues(alpha: 0.06),
      border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(widget.on ? CupertinoIcons.bell_fill : CupertinoIcons.bell_slash_fill, color: Palette.sage, size: 20),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Room alerts', style: T.headline.copyWith(fontWeight: FontWeight.w500)),
                  FutureBuilder<WatchBlocker?>(
                    future: _blocker,
                    builder: (context, snap) => Text(
                      !widget.on
                          ? 'Off: no alert when someone opens a room'
                          : switch (snap.data) {
                              // With push, rooms on the same Wi-Fi still reach this phone.
                              WatchBlocker.bluetoothOff when Push.ready =>
                                'Bluetooth is off: only rooms on your Wi-Fi can reach you',
                              WatchBlocker.bluetoothDenied when Push.ready =>
                                'Allow Bluetooth for Call Slot to hear about rooms nearby too',
                              WatchBlocker.bluetoothOff => 'Bluetooth is off, so alerts can’t reach you',
                              WatchBlocker.bluetoothDenied => 'Allow Bluetooth for Call Slot so alerts can reach you',
                              WatchBlocker.notificationsOff => 'Call Slot’s notifications are off',
                              null when Push.ready => 'When someone opens a room on your Wi-Fi or near you, even with Call Slot closed',
                              null => 'When someone opens a room near you, even with Call Slot closed',
                            },
                      style: T.caption.copyWith(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            CupertinoSwitch(
              value: widget.on,
              activeTrackColor: Palette.sage,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                widget.onChanged(v);
              },
            ),
          ],
        ),
        if (widget.on && widget.muted.isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 34),
            child: Text('MUTED', style: T.caption.copyWith(fontSize: 11, letterSpacing: 1.2, fontWeight: FontWeight.w700)),
          ),
          for (final m in widget.muted)
            Padding(
              padding: const EdgeInsets.only(left: 34),
              child: Row(
                children: [
                  Avatar(member: m, size: 26),
                  const SizedBox(width: 10),
                  Expanded(child: Text(m.name, style: T.callout, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 36),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      widget.onUnmute(m);
                    },
                    child: Text('Unmute', style: T.callout.copyWith(color: Palette.sage, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ),
        ],
      ],
    ),
  );
}

/// A labelled switch, e.g. "Sounds".
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: () => onChanged(!value),
    pressedScale: 0.98,
    haptic: false,
    child: Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: Palette.mint.withValues(alpha: 0.06),
        border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Icon(icon, color: Palette.sage, size: 20),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: T.headline.copyWith(fontWeight: FontWeight.w500)),
                Text(subtitle, style: T.caption.copyWith(fontSize: 12)),
              ],
            ),
          ),
          CupertinoSwitch(
            value: value,
            activeTrackColor: Palette.sage,
            onChanged: onChanged,
          ),
        ],
      ),
    ),
  );
}

// -----------------------------------------------------------------------------
// Join queue / edit slot

class JoinResult {
  const JoinResult(this.minutes, this.note, {this.join = true});
  final int minutes;
  final String note;

  /// Taking over a slot: false to ask for it, true when the time fits in
  /// the queue after all, so it's an ordinary join.
  final bool join;
}

class JoinQueueSheet extends StatefulWidget {
  const JoinQueueSheet({
    super.key,
    required this.session,
    this.initialMinutes = 15,
    this.initialNote = '',
    this.editing = false,
    this.forName,
    this.takeover,
  });
  final RoomSession session;
  final int initialMinutes;
  final String initialNote;
  final bool editing;

  /// Set when the admin edits someone else's slot.
  final String? forName;

  /// The queue is full and this guest is asking for [takeover]'s slot.
  final QueueEntry? takeover;

  @override
  State<JoinQueueSheet> createState() => _JoinQueueSheetState();
}

class _JoinQueueSheetState extends State<JoinQueueSheet> {
  static const _presets = [5, 10, 15, 20, 30, 45, 60];
  late int _minutes = widget.initialMinutes;
  late final _note = TextEditingController(text: widget.initialNote);

  @override
  void initState() {
    super.initState();
    final max = _max;
    if (!widget.editing && max >= 1 && _minutes > max) _minutes = max;
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// The most this slot can be: what's left of the admin's available time,
  /// plus what an existing slot (mine, or the one I'm asking for) holds.
  int get _max {
    final st = widget.session.state;
    if (st == null) return RoomEngine.maxMinutes;
    final holds = widget.editing ? widget.initialMinutes : (_slot(st)?.minutes ?? 0);
    final left = st.minutesLeft(widget.session.now()) + holds;
    return left.clamp(0, RoomEngine.maxMinutes);
  }

  /// The slot being asked for, while it's still in line.
  QueueEntry? _slot(RoomState st) {
    final t = widget.takeover;
    if (t == null) return null;
    final e = st.entryById(t.id);
    return e != null && e.isWaiting ? e : null;
  }

  void _set(int m, int max) {
    final v = m.clamp(1, max < 1 ? 1 : max);
    if (v == _minutes) return;
    HapticFeedback.selectionClick();
    setState(() => _minutes = v);
  }

  int get _down => _minutes <= 5 ? _minutes - 1 : ((_minutes - 1) ~/ 5) * 5;
  int get _up => _minutes < 5 ? _minutes + 1 : (_minutes ~/ 5 + 1) * 5;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) =>
        TickBuilder(interval: const Duration(seconds: 15), builder: _content),
  );

  Widget _content(BuildContext context) {
    final s = widget.session;
    final st = s.state;
    final with_ = st == null
        ? ''
        : (st.meetingWith.trim().isEmpty
              ? st.host.firstName
              : st.meetingWith.trim());
    final max = _max;
    final taking = widget.takeover != null;
    final slot = st == null ? null : _slot(st);
    final gone = taking && slot == null;
    final full = max < 1 || gone;
    final tooLong = _minutes > max;
    final free = st == null ? 0 : st.minutesLeft(s.now());
    // Asking for a slot, but what's free now covers it: just join.
    final fits = taking && _minutes <= free;
    final presets = [
      for (final p in _presets)
        if (p <= max) p,
    ];
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final holder = widget.takeover?.member.firstName ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetTitle(
          taking
              ? 'Ask for $holder’s slot'
              : widget.editing
              ? (widget.forName != null
                    ? 'Edit ${widget.forName}’s slot'
                    : 'Update your slot')
              : 'Join the queue',
          taking
              ? (slot != null && _minutes < slot.minutes
                    ? 'The queue is full. If $holder agrees, you take their place for $_minutes min '
                          'and they go right after you with the other ${slot.minutes - _minutes} min.'
                    : 'The queue is full. If $holder agrees, you take their whole slot and they leave the queue.')
              : 'How much time do you need${with_.isEmpty ? '' : ' with $with_'}?',
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            GlassIconButton(
              icon: CupertinoIcons.minus,
              size: 52,
              onTap: _minutes > 1 ? () => _set(_down, max) : null,
            ),
            Expanded(
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    RollingText(
                      '$_minutes',
                      style: T.timer.copyWith(
                        fontSize: 68,
                        fontWeight: FontWeight.w200,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10, left: 6),
                      child: Text(
                        'min',
                        style: T.title.copyWith(color: Palette.sage),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            GlassIconButton(
              icon: CupertinoIcons.plus,
              size: 52,
              onTap: _minutes < max ? () => _set(_up, max) : null,
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (presets.isNotEmpty)
          LiquidSelector<int>(
            key: ValueKey(presets.length),
            values: presets,
            selected: _minutes,
            onChanged: (m) => _set(m, max),
            label: (v) => '$v',
          ),
        const SizedBox(height: 16),
        GlassField(
          controller: _note,
          hint: 'What’s it about? (optional)',
          icon: CupertinoIcons.text_bubble,
          maxLength: 120,
        ),
        if (st != null) ...[
          const SizedBox(height: 16),
          Builder(
            builder: (context) {
              final sched = st.schedule(s.now());
              final pos = st.waiting.length + 1;
              final String text;
              if (gone) {
                text = '$holder’s slot isn’t in line any more';
              } else if (taking && tooLong) {
                text = 'Up to ${fmtMinutes(max)} fits in $holder’s slot';
              } else if (fits) {
                text = 'There’s room for ${fmtMinutes(_minutes)} — you’ll just join the queue';
              } else if (taking) {
                final at = sched.etas[slot!.id];
                final spot = st.positionOf(slot.member.id) ?? 0;
                text = 'You’d be #$spot${at == null ? '' : ' · around ${fmtTime(s.toLocal(at), use24h: use24h)}'}'
                    ' · $holder has ${fmtMinutes(slot.minutes)}';
              } else if (full) {
                text =
                    'The queue is full — $with_’s available time is booked up';
              } else if (tooLong) {
                text =
                    'Only ${fmtMinutes(max)} is left in $with_’s available time';
              } else if (widget.editing) {
                text =
                    'Up to ${fmtMinutes(max)} fits in $with_’s available time';
              } else if (pos == 1 && st.active == null) {
                text = 'You’ll be first in line · ${fmtMinutes(max)} remaining';
              } else {
                text =
                    'You’ll be #$pos · around ${fmtTime(s.toLocal(sched.freeAt), use24h: use24h)} · ${fmtMinutes(max)} remaining';
              }
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    full || tooLong
                        ? CupertinoIcons.hourglass_tophalf_fill
                        : CupertinoIcons.clock,
                    size: 16,
                    color: Palette.sage,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      text,
                      style: T.callout,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
        const SizedBox(height: 18),
        PrimaryButton(
          label: taking && !fits
              ? (gone ? 'Slot is gone' : 'Ask $holder · $_minutes min')
              : widget.editing
              ? 'Save changes'
              : (full ? 'Queue is full' : 'Join queue · $_minutes min'),
          icon: taking && !fits
              ? CupertinoIcons.arrow_2_squarepath
              : widget.editing
              ? CupertinoIcons.checkmark_alt
              : CupertinoIcons.arrow_right_circle_fill,
          onTap: full || tooLong
              ? null
              : () => Navigator.pop(
                  context,
                  JoinResult(_minutes, _note.text.trim(), join: !taking || fits),
                ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Entry actions

class EntryActionsSheet extends StatelessWidget {
  const EntryActionsSheet({
    super.key,
    required this.entry,
    required this.session,
  });
  final QueueEntry entry;
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final st = session.state!;
    final isMe = entry.member.id == session.selfId;
    final isHost = session.isHost;
    final waiting = st.waiting;
    final idx = waiting.indexWhere((e) => e.id == entry.id);
    final first = idx == 0;
    final last = idx == waiting.length - 1;
    final mine = st.entryOf(session.selfId);
    final canSwap =
        !isHost && !isMe && mine != null && mine.isWaiting && entry.isWaiting;
    final now = session.now();
    // Outside a full queue: ask for this slot.
    final canTakeOver = !isHost && mine == null && entry.isWaiting && st.isFull(now) && !st.hasEnded(now);
    final outgoing = st.swapFrom(session.selfId);
    final askedThem = outgoing != null && outgoing.toEntryId == entry.id;
    final incoming = st
        .swapsTo(session.selfId)
        .where((s) => s.fromEntryId == entry.id)
        .firstOrNull;
    final actions = [
      if (isMe)
        const SheetAction(
          'edit',
          CupertinoIcons.slider_horizontal_3,
          'Change time or topic',
        ),
      if (isMe && outgoing != null)
        const SheetAction(
          'cancel_swap',
          CupertinoIcons.xmark,
          'Cancel my swap request',
        ),
      if (isMe && !last)
        const SheetAction(
          'later',
          CupertinoIcons.arrow_down_circle,
          'Let the next person go first',
        ),
      if (canSwap && incoming != null) ...[
        const SheetAction(
          'accept_swap',
          CupertinoIcons.arrow_up_arrow_down,
          'Accept their swap',
        ),
        const SheetAction(
          'decline_swap',
          CupertinoIcons.xmark_circle,
          'Decline their swap',
        ),
      ] else if (canSwap && askedThem)
        const SheetAction(
          'cancel_swap',
          CupertinoIcons.xmark,
          'Cancel swap request',
        )
      else if (canSwap)
        SheetAction(
          'swap',
          CupertinoIcons.arrow_2_squarepath,
          'Ask ${entry.member.firstName} to swap slots',
        ),
      if (canTakeOver && askedThem)
        const SheetAction('cancel_swap', CupertinoIcons.xmark, 'Cancel my request')
      else if (canTakeOver)
        SheetAction(
          'takeover',
          CupertinoIcons.arrow_2_squarepath,
          'Ask ${entry.member.firstName} for their slot',
        ),
      if (isHost && st.active == null)
        const SheetAction(
          'start',
          CupertinoIcons.play_circle,
          'Start their meeting now',
        ),
      if (isHost && !first)
        const SheetAction('up', CupertinoIcons.arrow_up_circle, 'Move up'),
      if (isHost && !last)
        const SheetAction(
          'down',
          CupertinoIcons.arrow_down_circle,
          'Move down',
        ),
      if (isHost)
        const SheetAction(
          'edit',
          CupertinoIcons.slider_horizontal_3,
          'Change their time',
        ),
      if (isMe || isHost)
        SheetAction(
          isMe ? 'leave' : 'remove',
          CupertinoIcons.xmark_circle,
          isMe ? 'Leave the queue' : 'Remove from queue',
          destructive: true,
        ),
    ];
    final myPos = mine == null
        ? 0
        : waiting.indexWhere((e) => e.id == mine.id) + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Avatar(member: entry.member, size: 54, ring: isMe),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(isMe ? 'Your spot' : entry.member.name, style: T.title),
                  const SizedBox(height: 2),
                  Text(
                    '#${idx + 1} in line · ${entry.minutes} min${entry.note.isEmpty ? '' : ' · ${entry.note}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (canTakeOver && !askedThem) ...[
          const SizedBox(height: 12),
          Text(
            'The queue is full. Ask ${entry.member.firstName} for some or all of their ${entry.minutes} min: '
            'you’ll take #${idx + 1}, and they keep whatever you don’t need, right after you. '
            'Ask for all of it and they leave the queue.',
            style: T.caption,
          ),
        ],
        if (canSwap && !askedThem && incoming == null) ...[
          const SizedBox(height: 12),
          Text(
            'If ${entry.member.firstName} agrees, you’ll take #${idx + 1} and they’ll take #$myPos.',
            style: T.caption,
          ),
        ],
        const SizedBox(height: 18),
        _ActionList(actions),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Someone outside the queue, for the admin

/// The admin tapped someone who isn't waiting in line: in the room but not
/// in the queue, or in the completed list. They can be called in, straight
/// into a meeting when none is in progress, otherwise next (see
/// [RoomEngine.pullMinutes]). Pops 'pull', 'availability' or nothing.
class MemberActionsSheet extends StatelessWidget {
  const MemberActionsSheet({super.key, required this.member, required this.session, this.met});
  final Member member;
  final RoomSession session;

  /// Their meeting that was tapped in the completed list, if it was.
  final QueueEntry? met;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          final st = session.state;
          if (st == null) return const SizedBox(height: 120);
          final now = session.now();
          final first = member.firstName;
          final here = st.online.any((m) => m.id == member.id);
          final current = st.entryOf(member.id);
          final inMeeting = current?.isActive ?? false;
          final active = st.active;
          final alreadyNext = active != null && current != null && st.waiting.firstOrNull?.id == current.id;
          final minutes = RoomEngine.pullMinutes(st, member.id, now);
          final noTime = current == null && minutes < RoomEngine.minMinutes;
          final canPull = here && !inMeeting && !alreadyNext && !noTime;
          final back = st.completed.any((e) => e.member.id == member.id);
          final last = met ?? st.completed.where((e) => e.member.id == member.id).firstOrNull;
          final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
          final status = inMeeting
              ? 'In a meeting with you now'
              : current != null
                  ? '#${st.positionOf(member.id)} in line · ${fmtMinutes(current.minutes)}'
                  : here
                      ? 'In the room, not in line'
                      : 'Not in the room right now';
          final String? why = !here
              ? '$first needs to be in the room to be called in.'
              : inMeeting
                  ? null
                  : alreadyNext
                      ? '$first is next, right after ${active.member.firstName}.'
                      : noTime
                          ? 'Your available time is booked up. Extend it to call $first in.'
                          : active == null
                              ? 'Starts a ${fmtMinutes(minutes)} meeting with $first now, ahead of anyone waiting. '
                                  'They’ll get a notification.'
                              : '$first goes in next, as soon as your meeting with ${active.member.firstName} ends. '
                                  'They’ll get a notification.';
          final again = back ? 'back in' : 'in';
          final actions = [
            if (canPull)
              SheetAction(
                'pull',
                active == null ? CupertinoIcons.play_circle : CupertinoIcons.arrow_up_circle,
                switch ((active == null, current != null)) {
                  (true, true) => 'Start their meeting now',
                  (true, false) => 'Call $first $again now',
                  (false, true) => 'Move them up next',
                  (false, false) => 'Call $first $again next',
                },
              ),
            if (here && noTime)
              const SheetAction('availability', CupertinoIcons.calendar_badge_plus, 'Change my availability'),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Avatar(member: member, size: 54, online: here),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(member.name, style: T.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 2),
                        Text(status, style: T.caption),
                        if (last != null && last.actual != null)
                          Text(
                            'Met at ${fmtTime(session.toLocal(last.startedAt!), use24h: use24h)} · '
                            'took ${fmtElapsed(last.actual!)}'
                            '${last.note.isEmpty ? '' : ' · ${last.note}'}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: T.caption,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (why != null) ...[
                const SizedBox(height: 12),
                Text(why, style: T.caption),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 18),
                _ActionList(actions),
              ] else
                const SizedBox(height: 8),
            ],
          );
        },
      );
}

// -----------------------------------------------------------------------------
// Room menu

class RoomMenuSheet extends StatelessWidget {
  const RoomMenuSheet({super.key, required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final st = session.state!;
    final alerts = !session.isHost && roomAlertsSupported;
    final hearing = alerts && AppScope.read(context).alertsFor(st.host.id);
    final actions = [
      if (alerts)
        SheetAction(
          'alerts',
          hearing ? CupertinoIcons.bell_slash : CupertinoIcons.bell,
          hearing
              ? 'Mute alerts when ${st.host.firstName} opens a room'
              : 'Alert me when ${st.host.firstName} opens a room',
        ),
      if (session.isHost)
        const SheetAction(
          'invite',
          CupertinoIcons.person_badge_plus,
          'Invite guests',
        ),
      if (session.isHost)
        const SheetAction(
          'availability',
          CupertinoIcons.calendar_badge_plus,
          'Change my availability',
        ),
      if (session.isHost) const SheetAction('history', CupertinoIcons.clock, 'Meeting history'),
      const SheetAction(
        'people',
        CupertinoIcons.person_2,
        'People in the room',
      ),
      if (session.isHost && st.history.isNotEmpty)
        const SheetAction(
          'clear',
          CupertinoIcons.trash,
          'Clear this room’s completed list',
        ),
      if (session.isHost)
        const SheetAction(
          'end',
          CupertinoIcons.power,
          'End room for everyone',
          destructive: true,
        )
      else
        const SheetAction(
          'leave',
          CupertinoIcons.square_arrow_right,
          'Leave room',
          destructive: true,
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const RoomBadge(size: 54),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    st.name,
                    style: T.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    [
                      if (st.agenda.trim().isNotEmpty) st.agenda.trim(),
                      if (st.meetingWith.isNotEmpty) 'with ${st.meetingWith}',
                      'admin: ${st.host.firstName}',
                    ].join(' · '),
                    style: T.caption,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _ActionList(actions),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// People

class PeopleSheet extends StatelessWidget {
  const PeopleSheet({super.key, required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final st = session.state;
      if (st == null) return const SizedBox(height: 120);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetTitle(
            'In the room',
            session.isHost && st.online.length > 1
                ? '${st.online.length} connected right now · tap someone to call them in'
                : '${st.online.length} connected right now',
          ),
          const SizedBox(height: 16),
          for (var i = 0; i < st.online.length; i++)
            Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Pressable(
                    // The admin can call anyone else in (see MemberActionsSheet).
                    onTap: session.isHost && st.online[i].id != session.selfId
                        ? () => Navigator.of(context).pop(st.online[i])
                        : null,
                    pressedScale: 0.97,
                    child: Row(
                    children: [
                      Avatar(member: st.online[i], size: 46, online: true),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              st.online[i].id == session.selfId
                                  ? '${st.online[i].name} (you)'
                                  : st.online[i].name,
                              style: T.headline,
                            ),
                            Text(
                              _statusOf(st, st.online[i].id),
                              style: T.caption,
                            ),
                          ],
                        ),
                      ),
                      if (st.online[i].id == st.host.id)
                        const Tag('ADMIN', icon: CupertinoIcons.star_fill)
                      else if (session.isHost)
                        Icon(CupertinoIcons.chevron_right, size: 14, color: Palette.sage.withValues(alpha: 0.6)),
                    ],
                  ),
                  ),
                )
                .animate(delay: (50 * i).ms)
                .fadeIn(duration: 300.ms)
                .moveX(begin: 18, end: 0),
        ],
      );
    },
  );

  String _statusOf(RoomState st, String id) {
    if (id == st.host.id) return 'Running the meetings';
    final e = st.entryOf(id);
    if (e == null) return 'Not in line';
    if (e.isActive) return 'In a meeting now';
    return '#${st.positionOf(id)} in line · ${e.minutes} min';
  }
}

// -----------------------------------------------------------------------------
// Invite

class InviteSheet extends StatelessWidget {
  const InviteSheet({super.key, required this.session});
  final HostSession session;

  // Rebuilds when the host's addresses change (e.g. it switched Wi-Fi).
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final addresses = session.addresses;
    final ble = session.bluetooth?.status;
    final (bleIcon, bleText) = switch (ble) {
      BleHostStatus.on => (
        CupertinoIcons.bluetooth,
        'Bluetooth is on: anyone within about 10 m sees it too, even on another network.',
      ),
      BleHostStatus.off => (CupertinoIcons.bluetooth, 'Turn on Bluetooth so people nearby see it without this Wi-Fi.'),
      BleHostStatus.unauthorized => (
        CupertinoIcons.bluetooth,
        'Allow Bluetooth for Call Slot in Settings so people nearby see it without this Wi-Fi.',
      ),
      BleHostStatus.starting => (CupertinoIcons.bluetooth, 'Starting Bluetooth…'),
      BleHostStatus.unsupported || null => (null, null),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Ripples(
            size: 150,
            child: Glass(
              radius: 34,
              width: 68,
              height: 68,
              child: Icon(
                CupertinoIcons.wifi,
                color: Palette.mint,
                size: 30,
              ),
            ),
          ),
        ),
        Text('Invite guests', textAlign: TextAlign.center, style: T.title),
        const SizedBox(height: 6),
        Text(
          'Anyone on this Wi-Fi sees “${session.state.name}” in their Call Slot lobby automatically.',
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        if (bleText != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Palette.mint.withValues(alpha: ble == BleHostStatus.on ? 0.08 : 0.04),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Palette.sage.withValues(alpha: ble == BleHostStatus.on ? 0.45 : 0.2)),
            ),
            child: Row(
              children: [
                Icon(bleIcon, size: 18, color: ble == BleHostStatus.on ? Palette.mint : Palette.sage),
                const SizedBox(width: 10),
                Expanded(child: Text(bleText, style: T.callout)),
              ],
            ),
          ),
        ],
        const SizedBox(height: 22),
        Text(
          'OR JOIN BY ADDRESS',
          textAlign: TextAlign.center,
          style: T.overline,
        ),
        const SizedBox(height: 10),
        if (addresses.isEmpty)
          Text(
            'You don’t seem to be on a local network.',
            textAlign: TextAlign.center,
            style: T.callout,
          )
        else
          for (final ip in addresses)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Pressable(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: '$ip:${session.port}'));
                  Island.show(
                    rootOverlay,
                    title: 'Address copied',
                    subtitle: '$ip:${session.port}',
                    icon: CupertinoIcons.doc_on_clipboard_fill,
                  );
                },
                child: Glass(
                  radius: 22,
                  elevated: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 16,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: ip),
                              TextSpan(
                                text: ' : ${session.port}',
                                style: TextStyle(color: Palette.sage),
                              ),
                            ],
                          ),
                          style: T.title.copyWith(
                            fontFeatures: T.tabular,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        CupertinoIcons.doc_on_doc,
                        color: Palette.sage,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Swap prompt

/// Pops up on its own when another guest asks to trade places, wherever the
/// guest is in the app. Closes itself if the request goes away (cancelled,
/// answered on the room screen, or one of the slots moved on).
class SwapPromptSheet extends StatefulWidget {
  const SwapPromptSheet({super.key, required this.session, required this.request});
  final RoomSession session;
  final SwapRequest request;

  @override
  State<SwapPromptSheet> createState() => _SwapPromptSheetState();
}

class _SwapPromptSheetState extends State<SwapPromptSheet> {
  bool _closed = false;

  RoomSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    s.removeListener(_check);
    super.dispose();
  }

  bool get _open =>
      s.status != LinkStatus.ended && (s.state?.swaps.any((r) => r.id == widget.request.id) ?? false);

  void _check() {
    if (!_open) _close();
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  void _answer(bool accept) {
    HapticFeedback.mediumImpact();
    s.send('swap_respond', {'id': widget.request.id, 'accept': accept});
    _close();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final st = s.state;
      final req = widget.request;
      final mine = st?.entryById(req.toEntryId);
      if (st != null && mine != null && req.takeover) return _takeover(context, st, mine);
      final from = req.fromEntryId == null ? null : st?.entryById(req.fromEntryId!);
      if (st == null || from == null || mine == null) return const SizedBox(height: 160);
      final w = st.waiting;
      final theirs = w.indexWhere((e) => e.id == from.id) + 1;
      final my = w.indexWhere((e) => e.id == mine.id) + 1;
      final etas = st.schedule(s.now()).etas;
      final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
      String at(String id) {
        final t = etas[id];
        return t == null ? '' : fmtTime(s.toLocal(t), use24h: use24h);
      }

      final earlier = theirs < my;
      final myNow = at(mine.id);
      final myAfter = at(from.id);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _SwapSpot(member: from.member, position: theirs),
              const SizedBox(width: 14),
              Icon(CupertinoIcons.arrow_2_squarepath, color: Palette.mint, size: 28)
                  .animate(onPlay: (c) => c.repeat())
                  .rotate(begin: 0, end: 0.5, duration: 900.ms, curve: Curves.easeInOutBack)
                  .then(delay: 1200.ms),
              const SizedBox(width: 14),
              _SwapSpot(member: mine.member, position: my, isMe: true),
            ],
          ).animate().fadeIn(duration: 300.ms).scaleXY(begin: 0.85, end: 1, curve: Curves.easeOutBack),
          const SizedBox(height: 18),
          Text(
            '${from.member.firstName} wants to swap slots',
            textAlign: TextAlign.center,
            style: T.title,
          ),
          const SizedBox(height: 6),
          Text(
            [
              'You’d move ${earlier ? 'up' : 'back'} from #$my to #$theirs',
              if (myNow.isNotEmpty && myAfter.isNotEmpty) 'around $myAfter instead of $myNow',
            ].join(' · '),
            textAlign: TextAlign.center,
            style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.75)),
          ),
          if (from.minutes != mine.minutes) ...[
            const SizedBox(height: 4),
            Text(
              '${from.member.firstName} asked for ${fmtMinutes(from.minutes)}, you for ${fmtMinutes(mine.minutes)}',
              textAlign: TextAlign.center,
              style: T.caption,
            ),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(
                child: GlassButton(label: 'Decline', expand: true, onTap: () => _answer(false)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: PrimaryButton(
                  label: 'Swap',
                  icon: CupertinoIcons.arrow_up_arrow_down,
                  height: 52,
                  shimmer: false,
                  onTap: () => _answer(true),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}

extension on _SwapPromptSheetState {
  /// Someone outside the full queue asks for my slot.
  Widget _takeover(BuildContext context, RoomState st, QueueEntry mine) {
    final req = widget.request;
    final asker = Member(id: req.fromMemberId, name: req.fromName);
    final my = st.positionOf(mine.member.id) ?? 0;
    // Asked for part of my slot: I keep the rest, right after them.
    final keeps = req.keptFrom(mine);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _SwapSpot(member: asker, label: 'OUTSIDE'),
            const SizedBox(width: 14),
            Icon(CupertinoIcons.arrow_right_arrow_left, color: Palette.mint, size: 26)
                .animate(onPlay: (c) => c.repeat(reverse: true))
                .moveX(begin: -3, end: 3, duration: 900.ms, curve: Curves.easeInOut),
            const SizedBox(width: 14),
            _SwapSpot(member: mine.member, position: my, isMe: true),
          ],
        ).animate().fadeIn(duration: 300.ms).scaleXY(begin: 0.85, end: 1, curve: Curves.easeOutBack),
        const SizedBox(height: 18),
        Text(
          keeps > 0
              ? '${req.fromFirstName} asks for ${fmtMinutes(req.minutes)} of your slot'
              : '${req.fromFirstName} wants your slot',
          textAlign: TextAlign.center,
          style: T.title,
        ),
        const SizedBox(height: 6),
        Text(
          keeps > 0
              ? 'The queue is full. If you agree, ${req.fromFirstName} takes #$my for '
                  '${fmtMinutes(req.minutes)} and you go right after with your other ${fmtMinutes(keeps)}.'
              : 'The queue is full. If you agree, ${req.fromFirstName} takes #$my '
                  '(${fmtMinutes(req.minutes)}) and you leave the queue.',
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.75)),
        ),
        if (req.note.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('“${req.note}”', textAlign: TextAlign.center, style: T.caption),
        ],
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(child: GlassButton(label: 'Keep my slot', expand: true, onTap: () => _answer(false))),
            const SizedBox(width: 10),
            Expanded(
              child: PrimaryButton(
                label: keeps > 0 ? 'Give ${fmtMinutes(req.minutes)}' : 'Give it up',
                icon: keeps > 0 ? CupertinoIcons.arrow_2_squarepath : CupertinoIcons.person_badge_minus,
                height: 52,
                shimmer: false,
                onTap: () => _answer(true),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SwapSpot extends StatelessWidget {
  const _SwapSpot({required this.member, this.position = 0, this.isMe = false, this.label});
  final Member member;
  final int position;
  final bool isMe;

  /// Instead of a position, e.g. for someone not in line.
  final String? label;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Avatar(member: member, size: 58, ring: isMe),
      const SizedBox(height: 6),
      Tag(label ?? (isMe ? 'YOU · #$position' : '#$position'), filled: isMe),
    ],
  );
}

// -----------------------------------------------------------------------------
// Ask for a slot

/// The queue is full: pick whose slot to ask for.
class PickSlotSheet extends StatelessWidget {
  const PickSlotSheet({super.key, required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final st = session.state;
      if (st == null) return const SizedBox(height: 120);
      final with_ = st.meetingWith.trim().isEmpty ? st.host.firstName : st.meetingWith.trim();
      final etas = st.schedule(session.now()).etas;
      final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
      final waiting = st.waiting;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetTitle(
            'Ask for a slot',
            '$with_’s time is fully booked. Pick someone in line — if they agree, you take their place.',
          ),
          const SizedBox(height: 16),
          if (waiting.isEmpty)
            Text('No one is waiting right now.', style: T.callout)
          else
            for (var i = 0; i < waiting.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Pressable(
                  onTap: () => Navigator.of(context).pop(waiting[i]),
                  pressedScale: 0.97,
                  child: Container(
                    height: 62,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      color: Palette.mint.withValues(alpha: 0.06),
                      border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
                    ),
                    child: Row(
                      children: [
                        Avatar(member: waiting[i].member, size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                waiting[i].member.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: T.headline,
                              ),
                              Text(
                                [
                                  '#${i + 1}',
                                  if (etas[waiting[i].id] != null)
                                    'around ${fmtTime(session.toLocal(etas[waiting[i].id]!), use24h: use24h)}',
                                ].join(' · '),
                                style: T.caption,
                              ),
                            ],
                          ),
                        ),
                        Tag(fmtMinutes(waiting[i].minutes)),
                        const SizedBox(width: 8),
                        Icon(CupertinoIcons.chevron_right, size: 14, color: Palette.sage.withValues(alpha: 0.6)),
                      ],
                    ),
                  ),
                ),
              ).animate(delay: (40 * i).ms).fadeIn(duration: 300.ms).moveY(begin: 12, end: 0),
        ],
      );
    },
  );
}
