import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import 'app.dart';
import 'app_controller.dart';
import 'core/frame_stats.dart';
import 'theme/app_theme.dart';
import 'ui/widgets/glass.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Animate.restartOnHotReload = true;

  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // Phones stay portrait; tablets rotate freely.
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  final shortest = (view.physicalSize / view.devicePixelRatio).shortestSide;
  if (shortest < 600) {
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  }

  final controller = AppController();
  await Future.wait([controller.init(), LiquidGlassShader.load()]);
  // Light or dark as chosen (the phone's setting by default); the app keeps
  // it in step from here on.
  Palette.brightness = controller.appearance.resolve(WidgetsBinding.instance.platformDispatcher.platformBrightness);
  SystemChrome.setSystemUIOverlayStyle(systemBarsStyle());
  unawaited(controller.loadSounds());
  unawaited(controller.loadNotifications().then((_) => controller.startPush()));
  runApp(CallSlotApp(controller: controller));
  FrameStats.start();
}
