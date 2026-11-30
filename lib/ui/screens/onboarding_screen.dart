import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../app_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/buttons.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/transitions.dart';
import 'home_screen.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _name = TextEditingController();
  bool _saving = false;

  bool get _valid => _name.text.trim().length >= 2;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _continue() async {
    if (!_valid || _saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    await AppScope.read(context).saveProfile(_name.text);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(LiquidPageRoute(builder: (_) => const HomeScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                children: [
                  SizedBox(height: wide ? 40 : 8),
                  PaletteLogo(width: wide ? 190 : 140),
                  const SizedBox(height: 22),
                  Text('Call Slot', style: T.largeTitle.copyWith(fontSize: 40))
                      .animate(delay: 850.ms)
                      .fadeIn(duration: 600.ms)
                      .blurXY(begin: 14, end: 0, duration: 700.ms)
                      .moveY(begin: 16, end: 0, curve: Curves.easeOutCubic),
                  const SizedBox(height: 8),
                  Text(
                    'Take turns, not queues.\nLine up for the room from your desk.',
                    textAlign: TextAlign.center,
                    style: T.body.copyWith(color: Palette.mint.withValues(alpha: 0.7)),
                  ).animate(delay: 1000.ms).fadeIn(duration: 600.ms).moveY(begin: 10, end: 0),
                  const SizedBox(height: 30),
                  Glass(
                    radius: 32,
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                    child: Column(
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
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _continue(),
                        ),
                      ],
                    ),
                  )
                      .animate(delay: 1150.ms)
                      .fadeIn(duration: 600.ms)
                      .moveY(begin: 34, end: 0, duration: 700.ms, curve: Curves.easeOutCubic)
                      .blurXY(begin: 10, end: 0),
                  const SizedBox(height: 22),
                  PrimaryButton(
                    label: 'Get started',
                    icon: CupertinoIcons.arrow_right,
                    busy: _saving,
                    onTap: _valid ? _continue : null,
                  )
                      .animate(delay: 1350.ms)
                      .fadeIn(duration: 500.ms)
                      .scaleXY(begin: 0.9, end: 1, curve: Curves.easeOutBack),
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
                  ).animate(delay: 1550.ms).fadeIn(duration: 600.ms),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
