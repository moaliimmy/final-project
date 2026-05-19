import 'package:flutter_tts/flutter_tts.dart';
import '../models/drowsiness_state.dart';

class TtsService {
  final FlutterTts _flutterTts = FlutterTts();
  bool _isSpeaking = false;
  DateTime? _lastSpokenTime;
  final Duration _normalCooldown = const Duration(seconds: 8);
  final Duration _dangerCooldown = const Duration(seconds: 2);
  DrowsinessSeverity? _lastSeverity;

  TtsService() {
    _initTts();
  }

  Future<void> _initTts() async {
    await _flutterTts.setLanguage("en-US");
    await _flutterTts.setSpeechRate(0.40); // Calibrated baseline speech rate (slower/clearer)
    await _flutterTts.setVolume(1.0);
    await _flutterTts.setPitch(1.0);
    await _flutterTts.awaitSpeakCompletion(true);

    _flutterTts.setCompletionHandler(() {
      _isSpeaking = false;
    });
  }

  Future<void> speakWarning(DrowsinessSeverity severity) async {
    if (severity == DrowsinessSeverity.safe) {
      _lastSeverity = severity;
      return;
    }

    final now = DateTime.now();
    final timeSinceLastSpeech = _lastSpokenTime != null
        ? now.difference(_lastSpokenTime!)
        : Duration.zero;

    final cooldown = (severity == DrowsinessSeverity.danger || severity == DrowsinessSeverity.emergency)
        ? _dangerCooldown
        : _normalCooldown;

    if (_isSpeaking) {
      if ((severity == DrowsinessSeverity.danger || severity == DrowsinessSeverity.emergency) &&
          (_lastSeverity == DrowsinessSeverity.tired || _lastSeverity == DrowsinessSeverity.safe)) {
        await _flutterTts.stop();
        _isSpeaking = false;
      } else {
        return;
      }
    }

    if (!_isSpeaking && timeSinceLastSpeech < cooldown && _lastSeverity == severity) {
      return;
    }

    _isSpeaking = true;
    _lastSpokenTime = now;
    _lastSeverity = severity;

    String message;
    switch (severity) {
      case DrowsinessSeverity.tired:
        await _flutterTts.setPitch(0.95);
        await _flutterTts.setSpeechRate(0.40); // Slower, relaxed warning rate
        message = "Your eyes look tired. Please stay focused and take breaks if needed.";
        break;
      case DrowsinessSeverity.danger:
        await _flutterTts.setPitch(1.15);
        await _flutterTts.setSpeechRate(0.45); // Urgent but clearly paced cadence
        message = "WAKE UP IMMEDIATELY! SAFETY ALERT! Your drowsiness level is critical!";
        break;
      case DrowsinessSeverity.emergency:
        await _flutterTts.setPitch(1.20);
        await _flutterTts.setSpeechRate(0.48); // Maximum emergency vocal velocity cap
        message = "SOS TRIGGERED! Please pull over safely immediately! Emergency services are being contacted!";
        break;
      default:
        _isSpeaking = false;
        return;
    }

    await _flutterTts.speak(message);
  }

  Future<void> speakSpeedWarning({bool isTesting = false}) async {
    final now = DateTime.now();
    // Use a strict 3-second cooldown for tests, 5 for real driving
    final cooldown = isTesting ? const Duration(seconds: 3) : const Duration(seconds: 5);

    // Bulletproof time-based cooldown.
    // We completely ignore the buggy `_isSpeaking` boolean flag here so it never locks up!
    if (_lastSpokenTime != null && now.difference(_lastSpokenTime!) < cooldown) {
      return;
    }

    // FIXED: Lock the timestamp BEFORE the delay so rapid loops don't trigger multiple times
    _lastSpokenTime = now;

    // FIXED: Wait 0.8 seconds for the dashboard "beep" to finish playing before starting the voice.
    // This entirely prevents Android's Audio Focus system from muting the speech engine!
    await Future.delayed(const Duration(milliseconds: 800));

    await _flutterTts.setPitch(1.10);
    await _flutterTts.setSpeechRate(0.42);
    await _flutterTts.speak("Warning! Speed limit exceeded. Please slow down.");
  }

  Future<void> stop() async {
    await _flutterTts.stop();
    _isSpeaking = false;
    _lastSeverity = DrowsinessSeverity.safe;
  }

  bool get isSpeaking => _isSpeaking;
}