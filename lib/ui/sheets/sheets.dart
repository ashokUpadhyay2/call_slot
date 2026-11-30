import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app.dart';
import '../../app_controller.dart';
import '../../core/format.dart';
import '../../models/member.dart';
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
            Text(subtitle!, style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.65))),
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
                    border: Border.all(color: Palette.mint.withValues(alpha: 0.08)),
                  ),
                  child: Row(
                    children: [
                      Icon(actions[i].icon, color: actions[i].destructive ? Palette.mint : Palette.sage, size: 22),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(actions[i].label, style: T.headline.copyWith(fontWeight: FontWeight.w500)),
                      ),
                      Icon(CupertinoIcons.chevron_right, size: 14, color: Palette.sage.withValues(alpha: 0.6)),
                    ],
                  ),
                ),
              ),
            ).animate(delay: (40 * i).ms).fadeIn(duration: 300.ms).moveY(begin: 12, end: 0, curve: Curves.easeOutCubic),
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
        Icon(icon, size: 40, color: Palette.sage)
            .animate()
            .scaleXY(begin: 0.4, end: 1, duration: 700.ms, curve: Curves.elasticOut),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center, style: T.title),
        const SizedBox(height: 8),
        Text(message, textAlign: TextAlign.center, style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7))),
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(child: GlassButton(label: 'Cancel', expand: true, onTap: () => Navigator.pop(context, false))),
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
  const CreateRoomResult(this.name, this.emoji, this.meetingWith);
  final String name;
  final String emoji;
  final String meetingWith;
}

class CreateRoomSheet extends StatefulWidget {
  const CreateRoomSheet({super.key});
  @override
  State<CreateRoomSheet> createState() => _CreateRoomSheetState();
}

class _CreateRoomSheetState extends State<CreateRoomSheet> {
  static const _emojis = ['☕️', '💬', '🎯', '🧭', '📈', '💡', '🌿', '🛋️', '🚪', '🗂️', '🧑‍💻', '📞'];
  final _name = TextEditingController();
  late final TextEditingController _with;
  String _emoji = _emojis.first;

  @override
  void initState() {
    super.initState();
    _with = TextEditingController(text: AppScope.read(context).profile?.name ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _with.dispose();
    super.dispose();
  }

  bool get _valid => _name.text.trim().isNotEmpty;

  void _submit() {
    if (!_valid) return;
    Navigator.pop(context, CreateRoomResult(_name.text.trim(), _emoji, _with.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SheetTitle('New room', 'Teammates on this Wi-Fi will see it instantly.'),
        const SizedBox(height: 18),
        Center(
          child: Glass(
            radius: 48,
            width: 96,
            height: 96,
            highlight: true,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 500),
                transitionBuilder: (child, a) => ScaleTransition(
                  scale: CurvedAnimation(parent: a, curve: Curves.elasticOut),
                  child: FadeTransition(opacity: a, child: child),
                ),
                child: Text(_emoji, key: ValueKey(_emoji), style: const TextStyle(fontSize: 46)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 50,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: _emojis.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, i) => Pressable(
              onTap: () => setState(() => _emoji = _emojis[i]),
              pressedScale: 0.85,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                width: 50,
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _emojis[i] == _emoji ? Palette.mint.withValues(alpha: 0.22) : Palette.mint.withValues(alpha: 0.06),
                  border: Border.all(
                    color: _emojis[i] == _emoji ? Palette.mint : Palette.mint.withValues(alpha: 0.10),
                    width: _emojis[i] == _emoji ? 1.6 : 1,
                  ),
                ),
                child: Text(_emojis[i], style: const TextStyle(fontSize: 24, height: 1.1)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Text('ROOM NAME', style: T.overline),
        const SizedBox(height: 8),
        GlassField(
          controller: _name,
          hint: 'e.g. 1:1s with Priya',
          icon: CupertinoIcons.textformat,
          autofocus: true,
          maxLength: 40,
          onChanged: (_) => setState(() {}),
          textInputAction: TextInputAction.next,
        ),
        const SizedBox(height: 14),
        const Text('WHO ARE PEOPLE MEETING?', style: T.overline),
        const SizedBox(height: 8),
        GlassField(
          controller: _with,
          hint: 'e.g. Priya (Manager)',
          icon: CupertinoIcons.person_crop_circle,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 22),
        PrimaryButton(label: 'Create room', icon: CupertinoIcons.sparkles, onTap: _valid ? _submit : null),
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
          const Text('HOST ADDRESS', style: T.overline),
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
          const Text('PORT', style: T.overline),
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
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SheetTitle('Your profile', 'This is how teammates see you in rooms.'),
          const SizedBox(height: 18),
          Center(child: Avatar(member: Member(id: _id, name: _name.text), size: 72, ring: true)),
          const SizedBox(height: 18),
          GlassField(
            controller: _name,
            hint: 'Your name',
            icon: CupertinoIcons.person_fill,
            textCapitalization: TextCapitalization.words,
            maxLength: 32,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 22),
          PrimaryButton(
            label: 'Save',
            icon: CupertinoIcons.checkmark_alt,
            onTap: _name.text.trim().length < 2
                ? null
                : () {
                    AppScope.read(context).saveProfile(_name.text);
                    Navigator.pop(context);
                  },
          ),
        ],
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
  const JoinQueueSheet({super.key, required this.session, this.initialMinutes = 15, this.initialNote = '', this.editing = false, this.forName});
  final RoomSession session;
  final int initialMinutes;
  final String initialNote;
  final bool editing;

  /// Set when the host edits someone else's slot.
  final String? forName;

  @override
  State<JoinQueueSheet> createState() => _JoinQueueSheetState();
}

class _JoinQueueSheetState extends State<JoinQueueSheet> {
  static const _presets = [5, 10, 15, 20, 30, 45, 60];
  late int _minutes = widget.initialMinutes;
  late final _note = TextEditingController(text: widget.initialNote);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _set(int m) {
    final v = m.clamp(1, 240);
    if (v == _minutes) return;
    HapticFeedback.selectionClick();
    setState(() => _minutes = v);
  }

  int get _down => _minutes <= 5 ? _minutes - 1 : ((_minutes - 1) ~/ 5) * 5;
  int get _up => _minutes < 5 ? _minutes + 1 : (_minutes ~/ 5 + 1) * 5;

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final st = s.state;
    final with_ = st?.meetingWith.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetTitle(
          widget.editing ? (widget.forName != null ? 'Edit ${widget.forName}’s slot' : 'Update your slot') : 'Join the queue',
          'How long do you need${with_.isEmpty ? '' : ' with $with_'}?',
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            GlassIconButton(icon: CupertinoIcons.minus, size: 52, onTap: _minutes > 1 ? () => _set(_down) : null),
            Expanded(
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    RollingText('$_minutes', style: T.timer.copyWith(fontSize: 68, fontWeight: FontWeight.w200)),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10, left: 6),
                      child: Text('min', style: T.title.copyWith(color: Palette.sage)),
                    ),
                  ],
                ),
              ),
            ),
            GlassIconButton(icon: CupertinoIcons.plus, size: 52, onTap: _minutes < 240 ? () => _set(_up) : null),
          ],
        ),
        const SizedBox(height: 18),
        LiquidSelector<int>(values: _presets, selected: _minutes, onChanged: _set, label: (v) => '$v'),
        const SizedBox(height: 16),
        GlassField(
          controller: _note,
          hint: 'What’s it about? (optional)',
          icon: CupertinoIcons.text_bubble,
          maxLength: 120,
        ),
        if (!widget.editing && st != null) ...[
          const SizedBox(height: 16),
          TickBuilder(builder: (context) {
            final live = s.state ?? st;
            final sched = live.schedule(s.now());
            final pos = live.waiting.length + 1;
            final text = pos == 1 && live.active == null
                ? 'You’ll be up right away'
                : 'You’ll be #$pos · starts around ${fmtTime(s.toLocal(sched.freeAt))}';
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(CupertinoIcons.clock, size: 16, color: Palette.sage),
                const SizedBox(width: 8),
                Flexible(child: Text(text, style: T.callout)),
              ],
            );
          }),
        ],
        const SizedBox(height: 18),
        PrimaryButton(
          label: widget.editing ? 'Save changes' : 'Join queue · $_minutes min',
          icon: widget.editing ? CupertinoIcons.checkmark_alt : CupertinoIcons.arrow_right_circle_fill,
          onTap: () => Navigator.pop(context, JoinResult(_minutes, _note.text.trim())),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Entry actions

class EntryActionsSheet extends StatelessWidget {
  const EntryActionsSheet({super.key, required this.entry, required this.session});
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
    final actions = [
      if (isMe) const SheetAction('edit', CupertinoIcons.slider_horizontal_3, 'Change time or topic'),
      if (isMe && !last) const SheetAction('later', CupertinoIcons.arrow_down_circle, 'Let the next person go first'),
      if (isHost && !isMe && !first) const SheetAction('up', CupertinoIcons.arrow_up_circle, 'Move up'),
      if (isHost && !isMe && !last) const SheetAction('down', CupertinoIcons.arrow_down_circle, 'Move down'),
      if (isHost && !isMe) const SheetAction('edit', CupertinoIcons.slider_horizontal_3, 'Change their estimate'),
      if (isHost && st.active == null)
        SheetAction('start', CupertinoIcons.play_circle, isMe ? 'Start my session now' : 'Start their session now'),
      SheetAction(
        isMe ? 'leave' : 'remove',
        CupertinoIcons.xmark_circle,
        isMe ? 'Leave the queue' : 'Remove from queue',
        destructive: true,
      ),
    ];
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
      if (session.isHost) const SheetAction('invite', CupertinoIcons.person_badge_plus, 'Invite teammates'),
      const SheetAction('people', CupertinoIcons.person_2, 'People in the room'),
      if (session.isHost && st.history.isNotEmpty) const SheetAction('clear', CupertinoIcons.trash, 'Clear history'),
      if (session.isHost)
        const SheetAction('end', CupertinoIcons.power, 'End room for everyone', destructive: true)
      else
        const SheetAction('leave', CupertinoIcons.square_arrow_right, 'Leave room', destructive: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _EmojiBadge(st.emoji, size: 54),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(st.name, style: T.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(
                    [if (st.meetingWith.isNotEmpty) 'with ${st.meetingWith}', 'hosted by ${st.host.firstName}']
                        .join(' · '),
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

class _EmojiBadge extends StatelessWidget {
  const _EmojiBadge(this.emoji, {this.size = 46});
  final String emoji;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Palette.pine, Palette.forest],
          ),
          border: Border.all(color: Palette.mint.withValues(alpha: 0.25)),
        ),
        child: Text(emoji, style: TextStyle(fontSize: size * 0.48, height: 1.1)),
      );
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
                              st.online[i].id == session.selfId ? '${st.online[i].name} (you)' : st.online[i].name,
                              style: T.headline,
                            ),
                            Text(_statusOf(st, st.online[i].id), style: T.caption),
                          ],
                        ),
                      ),
                      if (st.online[i].id == st.host.id) const Tag('HOST', icon: CupertinoIcons.star_fill),
                    ],
                  ),
                ).animate(delay: (50 * i).ms).fadeIn(duration: 300.ms).moveX(begin: 18, end: 0),
            ],
          );
        },
      );

  String _statusOf(RoomState st, String id) {
    final e = st.entryOf(id);
    if (e == null) return 'Not in line';
    if (e.isActive) return 'In session now';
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
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: session, builder: (context, _) => _content(context));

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
              child: const Icon(CupertinoIcons.wifi, color: Palette.mint, size: 30),
            ),
          ),
        ),
        Text('Invite teammates', textAlign: TextAlign.center, style: T.title),
        const SizedBox(height: 6),
        Text(
          'Anyone on this Wi-Fi sees “${session.state.name}” in their Call Slot lobby automatically.',
          textAlign: TextAlign.center,
          style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
        ),
        const SizedBox(height: 22),
        const Text('OR JOIN BY ADDRESS', textAlign: TextAlign.center, style: T.overline),
        const SizedBox(height: 10),
        if (addresses.isEmpty)
          Text('You don’t seem to be on a local network.', textAlign: TextAlign.center, style: T.callout)
        else
          for (final ip in addresses)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Pressable(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: '$ip:${session.port}'));
                  Island.show(rootOverlay, title: 'Address copied', subtitle: '$ip:${session.port}',
                      icon: CupertinoIcons.doc_on_clipboard_fill);
                },
                child: Glass(
                  radius: 22,
                  elevated: false,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: ip),
                            TextSpan(text: ' : ${session.port}', style: TextStyle(color: Palette.sage)),
                          ]),
                          style: T.title.copyWith(fontFeatures: T.tabular, fontWeight: FontWeight.w600),
                        ),
                      ),
                      const Icon(CupertinoIcons.doc_on_doc, color: Palette.sage, size: 20),
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }
}
