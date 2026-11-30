import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../core/admin_auth.dart';
import '../../theme/app_theme.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/liquid_selector.dart';
import '../widgets/transitions.dart';
import 'home_screen.dart';

/// First screen: join as a guest with just a name, or sign in as an admin.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, this.startAsAdmin = false, this.canGoBack = false});

  /// Open on the admin tab (e.g. "Admin login" from a guest's profile).
  final bool startAsAdmin;
  final bool canGoBack;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late UserRole _role = widget.startAsAdmin ? UserRole.admin : UserRole.guest;
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final p = AppScope.read(context).profile;
    if (p != null) _name.text = p.name;
  }

  @override
  void dispose() {
    for (final c in [_name, _username, _password, _confirm, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _hasAdmin => AppScope.read(context).adminAccount != null;

  bool get _valid => switch (_role) {
        UserRole.guest => _name.text.trim().length >= 2,
        UserRole.admin when _hasAdmin => _username.text.trim().isNotEmpty && _password.text.isNotEmpty,
        UserRole.admin => _name.text.trim().length >= 2 &&
            _username.text.trim().length >= 3 &&
            _password.text.length >= 6 &&
            _password.text == _confirm.text &&
            (kAdminSetupCode.isEmpty || _code.text.trim().isNotEmpty),
      };

  String? get _hint {
    if (_role != UserRole.admin || _hasAdmin) return null;
    if (_username.text.isNotEmpty && _username.text.trim().length < 3) return 'Username needs at least 3 characters.';
    if (_password.text.isNotEmpty && _password.text.length < 6) return 'Password needs at least 6 characters.';
    if (_confirm.text.isNotEmpty && _confirm.text != _password.text) return 'Passwords don’t match.';
    return null;
  }

  Future<void> _continue() async {
    if (!_valid || _busy) return;
    FocusScope.of(context).unfocus();
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    switch (_role) {
      case UserRole.guest:
        await app.continueAsGuest(_name.text);
      case UserRole.admin when _hasAdmin:
        error = await app.loginAdmin(username: _username.text, password: _password.text);
      case UserRole.admin:
        error = await app.createAdmin(
          name: _name.text,
          username: _username.text,
          password: _password.text,
          setupCode: _code.text,
        );
    }
    if (!mounted) return;
    if (error != null) {
      HapticFeedback.heavyImpact();
      setState(() {
        _busy = false;
        _error = error;
        _password.clear();
        _confirm.clear();
      });
      return;
    }
    HapticFeedback.mediumImpact();
    Navigator.of(context).pushAndRemoveUntil(LiquidPageRoute(builder: (_) => const HomeScreen()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final label = switch (_role) {
      UserRole.guest => 'Continue as guest',
      UserRole.admin when _hasAdmin => 'Log in',
      UserRole.admin => 'Create admin account',
    };
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    children: [
                      SizedBox(height: wide ? 40 : 8),
                      PaletteLogo(width: wide ? 170 : 120, animateIn: !widget.canGoBack),
                      const SizedBox(height: 20),
                      Text('Call Slot', style: T.largeTitle.copyWith(fontSize: 40))
                          .animate(delay: widget.canGoBack ? 0.ms : 850.ms)
                          .fadeIn(duration: 600.ms)
                          .blurXY(begin: 14, end: 0, duration: 700.ms)
                          .moveY(begin: 16, end: 0, curve: Curves.easeOutCubic),
                      const SizedBox(height: 8),
                      Text(
                        'Take turns, not queues.\nLine up for meetings from your desk.',
                        textAlign: TextAlign.center,
                        style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
                      ).animate(delay: widget.canGoBack ? 100.ms : 1000.ms).fadeIn(duration: 600.ms).moveY(begin: 10, end: 0),
                      const SizedBox(height: 26),
                      LiquidSelector<UserRole>(
                        values: UserRole.values,
                        selected: _role,
                        label: (r) => r == UserRole.guest ? 'Guest' : 'Admin',
                        onChanged: (r) => setState(() {
                          _role = r;
                          _error = null;
                        }),
                      ).animate(delay: widget.canGoBack ? 150.ms : 1100.ms).fadeIn(duration: 500.ms),
                      const SizedBox(height: 14),
                      Glass(
                        radius: 32,
                        padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                        child: AnimatedSize(
                          duration: const Duration(milliseconds: 420),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 320),
                            child: KeyedSubtree(
                              key: ValueKey('$_role-$_hasAdmin'),
                              child: switch (_role) {
                                UserRole.guest => _guestForm(),
                                UserRole.admin when _hasAdmin => _loginForm(),
                                UserRole.admin => _setupForm(),
                              },
                            ),
                          ),
                        ),
                      )
                          .animate(delay: widget.canGoBack ? 200.ms : 1150.ms)
                          .fadeIn(duration: 600.ms)
                          .moveY(begin: 34, end: 0, duration: 700.ms, curve: Curves.easeOutCubic),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 300),
                        child: (_error ?? _hint) == null
                            ? const SizedBox(width: double.infinity, height: 22)
                            : Padding(
                                padding: const EdgeInsets.fromLTRB(8, 12, 8, 2),
                                child: Row(
                                  children: [
                                    const Icon(CupertinoIcons.exclamationmark_circle_fill, size: 16, color: Palette.mint),
                                    const SizedBox(width: 8),
                                    Expanded(child: Text((_error ?? _hint)!, style: T.callout)),
                                  ],
                                ).animate(key: ValueKey(_error ?? _hint)).shakeX(hz: 5, amount: 3, duration: 350.ms),
                              ),
                      ),
                      const SizedBox(height: 10),
                      PrimaryButton(
                        label: label,
                        icon: _role == UserRole.guest ? CupertinoIcons.arrow_right : CupertinoIcons.lock_open_fill,
                        busy: _busy,
                        onTap: _valid ? _continue : null,
                      ).animate(delay: widget.canGoBack ? 250.ms : 1350.ms).fadeIn(duration: 500.ms).scaleXY(begin: 0.9, end: 1, curve: Curves.easeOutBack),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(CupertinoIcons.lock_fill, size: 13, color: Palette.sage),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text('Rooms are only visible to people on your Wi-Fi.',
                                style: T.caption, textAlign: TextAlign.center),
                          ),
                        ],
                      ).animate(delay: widget.canGoBack ? 300.ms : 1550.ms).fadeIn(duration: 600.ms),
                    ],
                  ),
                ),
              ),
            ),
            if (widget.canGoBack)
              Positioned(
                left: 16,
                top: 8,
                child: GlassIconButton(icon: CupertinoIcons.chevron_back, onTap: () => Navigator.of(context).pop()),
              ),
          ],
        ),
      ),
    );
  }

  void _changed(String _) => setState(() => _error = null);

  Widget _guestForm() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('WHAT SHOULD WE CALL YOU?', style: T.overline),
          const SizedBox(height: 10),
          GlassField(
            controller: _name,
            hint: 'Your name',
            icon: CupertinoIcons.person_fill,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            maxLength: 32,
            onChanged: _changed,
            onSubmitted: (_) => _continue(),
          ),
          const SizedBox(height: 10),
          Text('No sign-in needed. Find a room nearby and join its queue.', style: T.caption),
        ],
      );

  Widget _loginForm() => AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('ADMIN LOGIN', style: T.overline),
            const SizedBox(height: 10),
            GlassField(
              controller: _username,
              hint: 'Username',
              icon: CupertinoIcons.person_crop_circle,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              onChanged: _changed,
            ),
            const SizedBox(height: 10),
            GlassField(
              controller: _password,
              hint: 'Password',
              icon: CupertinoIcons.lock_fill,
              obscure: true,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.password],
              onChanged: _changed,
              onSubmitted: (_) => _continue(),
            ),
            const SizedBox(height: 10),
            Text('Admins create rooms, start meetings and mark them complete.', style: T.caption),
          ],
        ),
      );

  Widget _setupForm() => AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('SET UP ADMIN ON THIS DEVICE', style: T.overline),
            const SizedBox(height: 10),
            GlassField(
              controller: _name,
              hint: 'Your name (shown to guests)',
              icon: CupertinoIcons.person_fill,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              maxLength: 32,
              onChanged: _changed,
            ),
            const SizedBox(height: 10),
            GlassField(
              controller: _username,
              hint: 'Username',
              icon: CupertinoIcons.person_crop_circle,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.newUsername],
              maxLength: 32,
              onChanged: _changed,
            ),
            const SizedBox(height: 10),
            GlassField(
              controller: _password,
              hint: 'Password (6+ characters)',
              icon: CupertinoIcons.lock_fill,
              obscure: true,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.newPassword],
              onChanged: _changed,
            ),
            const SizedBox(height: 10),
            GlassField(
              controller: _confirm,
              hint: 'Confirm password',
              icon: CupertinoIcons.lock_fill,
              obscure: true,
              textCapitalization: TextCapitalization.none,
              textInputAction: kAdminSetupCode.isEmpty ? TextInputAction.done : TextInputAction.next,
              onChanged: _changed,
              onSubmitted: kAdminSetupCode.isEmpty ? (_) => _continue() : null,
            ),
            if (kAdminSetupCode.isNotEmpty) ...[
              const SizedBox(height: 10),
              GlassField(
                controller: _code,
                hint: 'Admin setup code',
                icon: CupertinoIcons.number,
                obscure: true,
                textCapitalization: TextCapitalization.none,
                textInputAction: TextInputAction.done,
                onChanged: _changed,
                onSubmitted: (_) => _continue(),
              ),
            ],
            const SizedBox(height: 10),
            Text(
              'Admins create rooms, start meetings and mark them complete. '
              'Your password never leaves this device.',
              style: T.caption,
            ),
          ],
        ),
      );
}
