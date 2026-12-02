import 'dart:io' show Platform;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// The app's sound effects (synthesized chimes in assets/sounds).
enum Sfx {
  /// I joined a queue, or (for the admin) someone joined mine.
  queued('sounds/queued.wav'),

  /// A meeting started: mine as a guest, or any I run as the admin.
  started('sounds/started.wav'),

  /// A meeting was marked complete.
  ended('sounds/ended.wav'),

  /// The admin's available time ran out with people still in the queue.
  timeUp('sounds/time_up.wav');

  const Sfx(this.asset);
  final String asset;
}

/// Plays [Sfx] chimes, quietly: they follow the ring/silent switch, mix with
/// whatever else is playing instead of pausing it, and never throw (a missing
/// audio plugin, e.g. in tests, just means no sound).
class SoundEffects {
  final Map<Sfx, AudioPlayer> _players = {};
  bool _ready = false;

  bool enabled = true;

  Future<void> init() async {
    try {
      await AudioPlayer.global.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.notificationEvent,
          audioFocus: AndroidAudioFocus.none,
        ),
        // Ambient: silenced by the Silent switch, mixes with other audio.
        iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
      ));
      for (final s in Sfx.values) {
        final p = AudioPlayer(playerId: 'sfx_${s.name}');
        if (Platform.isAndroid) await p.setPlayerMode(PlayerMode.lowLatency);
        await p.setReleaseMode(ReleaseMode.stop);
        await p.setSource(AssetSource(s.asset));
        _players[s] = p;
      }
      _ready = true;
    } catch (e) {
      debugPrint('CallSlot: sounds unavailable ($e)');
    }
  }

  Future<void> play(Sfx s) async {
    if (!enabled || !_ready) return;
    final p = _players[s];
    if (p == null) return;
    try {
      await p.stop();
      await p.resume();
    } catch (e) {
      debugPrint('CallSlot: couldn’t play ${s.name} ($e)');
    }
  }
}
