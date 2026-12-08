import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/transitions.dart';
import 'home_screen.dart';

/// First screen, one form for everyone: a name, and the admin username and
/// password for whoever was given them. With those filled in it signs in
/// as the admin; left empty, it carries on as a guest.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, this.adminLogin = false, this.canGoBack = false});

  /// Opened from "Admin login" on a guest's profile: the name is already
  /// there, so start in the username field.
  final bool adminLogin;
  final bool canGoBack;

  /// Builds the lobby, where signing in leads. Tests swap in a stand-in: the
  /// real one starts looking for rooms on the network.
  @visibleForTesting
  static WidgetBuilder debugLobby = (_) => const HomeScreen();

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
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
    for (final c in [_name, _username, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Anything typed into the admin fields means signing in as the admin.
  bool get _asAdmin => _username.text.trim().isNotEmpty || _password.text.isNotEmpty;

  bool get _valid =>
      _name.text.trim().length >= 2 &&
      (!_asAdmin || (_username.text.trim().isNotEmpty && _password.text.isNotEmpty));

  Future<void> _continue() async {
    if (!_valid || _busy) return;
    FocusScope.of(context).unfocus();
    final app = AppScope.read(context);
    final asAdmin = _asAdmin;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    if (asAdmin) {
      error = await app.loginAdmin(name: _name.text, username: _username.text, password: _password.text);
    } else {
      await app.continueAsGuest(_name.text);
    }
    if (!mounted) return;
    if (error != null) {
      HapticFeedback.heavyImpact();
      setState(() {
        _busy = false;
        _error = error;
        _password.clear();
      });
      return;
    }
    HapticFeedback.mediumImpact();
    Navigator.of(context).pushAndRemoveUntil(LiquidPageRoute(builder: OnboardingScreen.debugLobby), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 700;
    // Shorter phones: a smaller logo keeps the button above the fold.
    final compact = !wide && size.height < 820;
    final asAdmin = _asAdmin;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: BackdropGroup(child: SafeArea(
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
                      PaletteLogo(width: wide ? 170 : (compact ? 96 : 120), animateIn: false),
                      SizedBox(height: compact ? 16 : 20),
                      Text('Call Slot', style: T.largeTitle.copyWith(fontSize: 40)),
                      const SizedBox(height: 8),
                      Text(
                        'Take turns, not queues.\nLine up for meetings from your desk.',
                        textAlign: TextAlign.center,
                        style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
                      ),
                      SizedBox(height: compact ? 20 : 26),
                      Glass(
                        radius: 32,
                        padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                        child: _form(),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 300),
                        child: _error == null
                            ? const SizedBox(width: double.infinity, height: 22)
                            : Padding(
                                padding: const EdgeInsets.fromLTRB(8, 12, 8, 2),
                                child: Row(
                                  children: [
                                    Icon(CupertinoIcons.exclamationmark_circle_fill, size: 16, color: Palette.mint),
                                    const SizedBox(width: 8),
                                    Expanded(child: Text(_error!, style: T.callout)),
                                  ],
                                ).animate(key: ValueKey(_error)).shakeX(hz: 5, amount: 3, duration: 350.ms),
                              ),
                      ),
                      const SizedBox(height: 10),
                      PrimaryButton(
                        label: asAdmin ? 'Log in as admin' : 'Continue as guest',
                        icon: asAdmin ? CupertinoIcons.lock_open_fill : CupertinoIcons.arrow_right,
                        busy: _busy,
                        onTap: _valid ? _continue : null,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(CupertinoIcons.lock_fill, size: 13, color: Palette.sage),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text('Rooms are only visible to people on your Wi-Fi.',
                                style: T.caption, textAlign: TextAlign.center),
                          ),
                        ],
                      ),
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
      )).animate().fadeIn(duration: 300.ms, curve: Curves.easeOut),
    );
  }

  void _changed(String _) => setState(() => _error = null);

  Widget _form() => AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('WHAT SHOULD WE CALL YOU?', style: T.overline),
            const SizedBox(height: 10),
            GlassField(
              controller: _name,
              hint: 'Your name',
              icon: CupertinoIcons.person_fill,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              maxLength: 32,
              onChanged: _changed,
            ),
            const SizedBox(height: 22),
            Text('ADMIN LOGIN · OPTIONAL', style: T.overline),
            const SizedBox(height: 10),
            GlassField(
              controller: _username,
              hint: 'Username',
              icon: CupertinoIcons.person_crop_circle,
              autofocus: widget.adminLogin,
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
            Text('Only if you were given an admin login. Guests leave these empty.', style: T.caption),
          ],
        ),
      );
}
