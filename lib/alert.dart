import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// Short "ding" for new orders / short items (phone and PC).
final _player = AudioPlayer();

Future<void> ding() async {
  try {
    await _player.stop();
    await _player.play(AssetSource('sounds/ding.wav'));
  } catch (_) {
    SystemSound.play(SystemSoundType.alert);
  }
}
