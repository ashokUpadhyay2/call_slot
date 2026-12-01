import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart';
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../core/room_engine.dart';
import '../../models/member.dart';
import '../../models/saved_room.dart';
import '../../models/room_state.dart';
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
    this.meetingWith,
    this.availableFrom,
    this.availableMinutes,
  );
  final String name;
  final String meetingWith;
  final DateTime availableFrom;
  final int availableMinutes;
}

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
  final _with = TextEditingController();
  AvailabilityChoice _window = AvailabilityChoice.now(120);
  List<SavedRoom> _saved = const [];
  String? _picked;

  @override
  void initState() {
    super.initState();
    final app = AppScope.read(context);
    _saved = app.savedRooms;
    final start = widget.initial ?? _saved.firstOrNull;
    if (start != null) {
      _use(start);
    } else {
      _with.text = app.profile?.name ?? '';
    }
  }

  void _use(SavedRoom r) {
    _name.text = r.name;
    _with.text = r.meetingWith.isNotEmpty
        ? r.meetingWith
        : (AppScope.read(context).profile?.name ?? '');
    _window = _window.copyWith(minutes: r.minutes);
    _picked = r.key;
  }

  void _newRoom() {
    _name.clear();
    _with.text = AppScope.read(context).profile?.name ?? '';
    _picked = null;
  }

  @override
  void dispose() {
    _name.dispose();
    _with.dispose();
    super.dispose();
  }

  bool get _valid =>
      _name.text.trim().isNotEmpty && _window.isValid(DateTime.now());

  void _submit() {
    if (!_valid) return;
    final w = _window.resolve(DateTime.now());
    Navigator.pop(
      context,
      CreateRoomResult(_name.text.trim(), _with.text.trim(), w.from, w.minutes),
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
              : 'Guests on this Wi-Fi will see it instantly.',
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
        Text('WHO ARE PEOPLE MEETING?', style: T.overline),
        const SizedBox(height: 8),
        GlassField(
          controller: _with,
          hint: 'e.g. Priya (Manager)',
          icon: CupertinoIcons.person_crop_circle,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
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
/// for a number of minutes.
class AvailabilityChoice {
  const AvailabilityChoice._(
    this.at,
    this.minutes, {
    this.allowTomorrow = true,
  });

  factory AvailabilityChoice.now(int minutes) =>
      AvailabilityChoice._(null, minutes);
  factory AvailabilityChoice.at(
    DateTime at,
    int minutes, {
    bool allowTomorrow = true,
  }) => AvailabilityChoice._(at, minutes, allowTomorrow: allowTomorrow);

  /// Null means "from now".
  final DateTime? at;
  final int minutes;

  /// A picked time whose window is already over today means tomorrow.
  final bool allowTomorrow;

  AvailabilityChoice copyWith({
    DateTime? at,
    bool clearAt = false,
    int? minutes,
  }) => AvailabilityChoice._(
    clearAt ? null : (at ?? this.at),
    minutes ?? this.minutes,
    allowTomorrow: allowTomorrow,
  );

  ({DateTime from, int minutes}) resolve(DateTime now) {
    final at = this.at;
    if (at == null) return (from: now, minutes: minutes);
    var from = at;
    if (allowTomorrow && !from.add(Duration(minutes: minutes)).isAfter(now)) {
      from = from.add(const Duration(days: 1));
    }
    return (from: from, minutes: minutes);
  }

  bool isValid(DateTime now) {
    final r = resolve(now);
    return r.from.add(Duration(minutes: r.minutes)).isAfter(now);
  }
}

class AvailabilityPicker extends StatefulWidget {
  const AvailabilityPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final AvailabilityChoice value;
  final ValueChanged<AvailabilityChoice> onChanged;

  @override
  State<AvailabilityPicker> createState() => _AvailabilityPickerState();
}

class _AvailabilityPickerState extends State<AvailabilityPicker> {
  static const _presets = [60, 90, 120, 180, 240];
  static const _step = 30;
  late bool _picking = widget.value.at != null;

  AvailabilityChoice get v => widget.value;

  void _setMinutes(int m) {
    final clamped = m.clamp(
      RoomEngine.minWindowMinutes,
      RoomEngine.maxWindowMinutes,
    );
    if (clamped == v.minutes) return;
    HapticFeedback.selectionClick();
    widget.onChanged(v.copyWith(minutes: clamped));
  }

  DateTime _roundedNow() {
    final n = DateTime.now();
    final m = ((n.minute / 15).ceil() * 15);
    return DateTime(n.year, n.month, n.day, n.hour, m);
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final r = v.resolve(now);
    final until = r.from.add(Duration(minutes: r.minutes));
    final valid = v.isValid(now);
    final day = fmtRelativeDay(r.from, now);
    final summary = !valid
        ? 'That time has already passed'
        : 'Available ${fmtTimeRange(r.from, until, use24h: use24h)}${day == 'Today' ? '' : ' · ${day.toLowerCase()}'}';
    final down = v.minutes <= 60
        ? v.minutes - 15
        : ((v.minutes - 1) ~/ _step) * _step;
    final up = v.minutes < 60
        ? v.minutes + 15
        : (v.minutes ~/ _step + 1) * _step;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('WHEN ARE YOU AVAILABLE FOR MEETINGS?', style: T.overline),
        const SizedBox(height: 10),
        Row(
          children: [
            ChipButton(
              label: 'From now',
              icon: CupertinoIcons.bolt_fill,
              selected: v.at == null,
              onTap: () {
                setState(() => _picking = false);
                widget.onChanged(v.copyWith(clearAt: true));
              },
            ),
            const SizedBox(width: 8),
            ChipButton(
              label: v.at == null
                  ? 'Pick a time'
                  : 'From ${fmtTime(v.at!, use24h: use24h)}',
              icon: CupertinoIcons.clock,
              selected: v.at != null,
              onTap: () {
                setState(() => _picking = true);
                if (v.at == null)
                  widget.onChanged(v.copyWith(at: _roundedNow()));
              },
            ),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          child: _picking && v.at != null
              ? Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: SizedBox(
                    height: 150,
                    child: CupertinoTheme(
                      data: CupertinoThemeData(
                        brightness: Palette.brightness,
                        textTheme: CupertinoTextThemeData(
                          dateTimePickerTextStyle: TextStyle(
                            color: Palette.mint,
                            fontSize: 21,
                          ),
                        ),
                      ),
                      child: CupertinoDatePicker(
                        mode: CupertinoDatePickerMode.time,
                        minuteInterval: 5,
                        use24hFormat: use24h,
                        initialDateTime: DateTime(
                          v.at!.year,
                          v.at!.month,
                          v.at!.day,
                          v.at!.hour,
                          v.at!.minute - v.at!.minute % 5,
                        ),
                        onDateTimeChanged: (t) {
                          final today = DateTime.now();
                          widget.onChanged(
                            v.copyWith(
                              at: DateTime(
                                today.year,
                                today.month,
                                today.day,
                                t.hour,
                                t.minute,
                              ),
                            ),
                          );
                        },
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
              onTap: v.minutes > RoomEngine.minWindowMinutes
                  ? () => _setMinutes(down)
                  : null,
            ),
            Expanded(
              child: Center(
                child: RollingText(
                  fmtMinutes(v.minutes),
                  style: T.timer.copyWith(
                    fontSize: 44,
                    fontWeight: FontWeight.w300,
                  ),
                ),
              ),
            ),
            GlassIconButton(
              icon: CupertinoIcons.plus,
              size: 48,
              onTap: v.minutes < RoomEngine.maxWindowMinutes
                  ? () => _setMinutes(up)
                  : null,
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
              valid
                  ? CupertinoIcons.calendar
                  : CupertinoIcons.exclamationmark_circle,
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
}

/// The admin changes their available time for a live room.
class AvailabilitySheet extends StatefulWidget {
  const AvailabilitySheet({super.key, required this.session});
  final RoomSession session;

  @override
  State<AvailabilitySheet> createState() => _AvailabilitySheetState();
}

class _AvailabilitySheetState extends State<AvailabilitySheet> {
  late AvailabilityChoice _v = AvailabilityChoice.at(
    widget.session.toLocal(widget.session.state!.availableFrom),
    widget.session.state!.availableMinutes,
    allowTomorrow: false,
  );

  @override
  Widget build(BuildContext context) {
    final valid = _v.isValid(DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SheetTitle(
          'Your availability',
          'Staying longer? Extend it so more guests can join.',
        ),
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
                    'from': r.from
                        .add(widget.session.clockOffset)
                        .millisecondsSinceEpoch,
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
// Next meeting

/// The admin pencils in when they'll meet someone next.
class NextMeetingSheet extends StatefulWidget {
  const NextMeetingSheet({super.key, required this.name, this.initial = ''});
  final String name;
  final String initial;

  @override
  State<NextMeetingSheet> createState() => _NextMeetingSheetState();
}

class _NextMeetingSheetState extends State<NextMeetingSheet> {
  late final TextEditingController _custom;
  late final List<String> _presets = nextMeetingPresets(DateTime.now());

  @override
  void initState() {
    super.initState();
    _custom = TextEditingController(
      text: nextMeetingPresets(DateTime.now()).contains(widget.initial)
          ? ''
          : widget.initial,
    );
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SheetTitle(
        'Next meeting with ${widget.name}?',
        'A tentative time — they’ll see it, and it’s kept in history.',
      ),
      const SizedBox(height: 18),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var i = 0; i < _presets.length; i++)
            ChipButton(
                  label: _presets[i],
                  selected: _presets[i] == widget.initial,
                  onTap: () => Navigator.pop(context, _presets[i]),
                )
                .animate(delay: (30 * i).ms)
                .fadeIn(duration: 250.ms)
                .scaleXY(begin: 0.9, end: 1),
        ],
      ),
      const SizedBox(height: 16),
      GlassField(
        controller: _custom,
        hint: 'Or type it, e.g. “Friday after standup”',
        icon: CupertinoIcons.calendar,
        maxLength: 60,
        onChanged: (_) => setState(() {}),
        onSubmitted: (t) {
          if (t.trim().isNotEmpty) Navigator.pop(context, t.trim());
        },
      ),
      const SizedBox(height: 18),
      Row(
        children: [
          Expanded(
            child: GlassButton(
              label: widget.initial.isEmpty ? 'Not now' : 'Clear',
              expand: true,
              onTap: () =>
                  Navigator.pop(context, widget.initial.isEmpty ? null : ''),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: PrimaryButton(
              label: 'Save',
              height: 52,
              shimmer: false,
              icon: CupertinoIcons.checkmark_alt,
              onTap: _custom.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, _custom.text.trim()),
            ),
          ),
        ],
      ),
    ],
  );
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
  const JoinResult(this.minutes, this.note);
  final int minutes;
  final String note;
}

class JoinQueueSheet extends StatefulWidget {
  const JoinQueueSheet({
    super.key,
    required this.session,
    this.initialMinutes = 15,
    this.initialNote = '',
    this.editing = false,
    this.forName,
  });
  final RoomSession session;
  final int initialMinutes;
  final String initialNote;
  final bool editing;

  /// Set when the admin edits someone else's slot.
  final String? forName;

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
  /// plus what an existing slot already holds.
  int get _max {
    final st = widget.session.state;
    if (st == null) return RoomEngine.maxMinutes;
    final left =
        st.minutesLeft(widget.session.now()) +
        (widget.editing ? widget.initialMinutes : 0);
    return left.clamp(0, RoomEngine.maxMinutes);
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
    final full = max < 1;
    final tooLong = _minutes > max;
    final presets = [
      for (final p in _presets)
        if (p <= max) p,
    ];
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetTitle(
          widget.editing
              ? (widget.forName != null
                    ? 'Edit ${widget.forName}’s slot'
                    : 'Update your slot')
              : 'Join the queue',
          'How much time do you need${with_.isEmpty ? '' : ' with $with_'}?',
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
              if (full) {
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
          label: widget.editing
              ? 'Save changes'
              : (full ? 'Queue is full' : 'Join queue · $_minutes min'),
          icon: widget.editing
              ? CupertinoIcons.checkmark_alt
              : CupertinoIcons.arrow_right_circle_fill,
          onTap: full || tooLong
              ? null
              : () => Navigator.pop(
                  context,
                  JoinResult(_minutes, _note.text.trim()),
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
// Room menu

class RoomMenuSheet extends StatelessWidget {
  const RoomMenuSheet({super.key, required this.session});
  final RoomSession session;

  @override
  Widget build(BuildContext context) {
    final st = session.state!;
    final actions = [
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
      const SheetAction('history', CupertinoIcons.clock, 'Meeting history'),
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
          _SheetTitle('In the room', '${st.online.length} connected right now'),
          const SizedBox(height: 16),
          for (var i = 0; i < st.online.length; i++)
            Padding(
                  padding: const EdgeInsets.only(bottom: 12),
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
                        const Tag('ADMIN', icon: CupertinoIcons.star_fill),
                    ],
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
      final from = st?.entryById(widget.request.fromEntryId);
      final mine = st?.entryById(widget.request.toEntryId);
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

class _SwapSpot extends StatelessWidget {
  const _SwapSpot({required this.member, required this.position, this.isMe = false});
  final Member member;
  final int position;
  final bool isMe;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Avatar(member: member, size: 58, ring: isMe),
      const SizedBox(height: 6),
      Tag(isMe ? 'YOU · #$position' : '#$position', filled: isMe),
    ],
  );
}
