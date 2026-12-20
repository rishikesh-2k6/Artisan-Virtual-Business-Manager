import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'localization_service.dart';

/// Speaks prompts and listens to answers in the artisan's chosen language using the
/// phone's own speech engines (works offline once the language pack is installed).
class VoiceService {
  final FlutterTts _tts = FlutterTts();
  final SpeechToText _stt = SpeechToText();
  bool _sttReady = false;
  bool _sttInitTried = false;
  List<String> _sttLocales = [];

  String _norm(String id) => id.replaceAll('_', '-').toLowerCase();

  /// Speak [text] in the current app language (or the nearest installed voice).
  Future<void> speak(String text) async {
    try {
      await _tts.stop();
      await _tts.awaitSpeakCompletion(true);
      for (final loc in appState.language.speechLocales) {
        final ok = await _tts.isLanguageAvailable(loc);
        if (ok == true || ok == 1) {
          await _tts.setLanguage(loc);
          break;
        }
      }
      await _tts.setSpeechRate(0.45);
      await _tts.speak(text);
    } catch (_) {
      // No TTS engine on this device: the text is still shown on screen.
    }
  }

  Future<void> stopSpeaking() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<bool> _ensureStt() async {
    if (_sttInitTried) return _sttReady;
    _sttInitTried = true;
    try {
      _sttReady = await _stt.initialize(onError: (_) {}, onStatus: (_) {});
      if (_sttReady) {
        _sttLocales = (await _stt.locales()).map((l) => l.localeId).toList();
      }
    } catch (_) {
      _sttReady = false;
    }
    return _sttReady;
  }

  String? _bestSttLocale() {
    final available = {for (final id in _sttLocales) _norm(id): id};
    for (final want in appState.language.speechLocales) {
      final hit = available[_norm(want)];
      if (hit != null) return hit;
    }
    // Match on language prefix (e.g. "hi") if the exact region is missing.
    for (final want in appState.language.speechLocales) {
      final prefix = _norm(want).split('-').first;
      for (final entry in available.entries) {
        if (entry.key.split('-').first == prefix) return entry.value;
      }
    }
    // Let the recognizer try the first preferred locale anyway (Android often accepts it).
    return appState.language.speechLocales.first.replaceAll('-', '_');
  }

  /// Listen once and return the final transcript ('' when nothing was heard).
  /// [onPartial] receives live words while the artisan is speaking.
  Future<String?> listenOnce({void Function(String words)? onPartial}) async {
    if (!await _ensureStt()) return null; // null = mic / recognizer unavailable
    await stopSpeaking();
    final done = Completer<String>();
    var latest = '';
    await _stt.listen(



      listenOptions: SpeechListenOptions(
        localeId: _bestSttLocale(),
        listenFor: const Duration(seconds: 30),
        pauseFor: const Duration(seconds: 4),
        partialResults: true, listenMode: ListenMode.dictation, cancelOnError: true),
      onResult: (SpeechRecognitionResult r) {
        latest = r.recognizedWords;
        onPartial?.call(latest);
        if (r.finalResult && !done.isCompleted) done.complete(latest);
      },
    );
    // Recognizer can stop on silence without a final result: poll until it is idle.
    unawaited(() async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      while (_stt.isListening && !done.isCompleted) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      if (!done.isCompleted) done.complete(latest);
    }());
    return done.future;
  }

  Future<void> stopListening() async {
    try {
      await _stt.stop();
    } catch (_) {}
  }
}

final VoiceService voiceService = VoiceService();

/// Converts any Indian-script digits to ASCII and returns the first number in [text].
double? parseSpokenNumber(String text) {
  const digitBlocks = [0x0966, 0x09E6, 0x0A66, 0x0AE6, 0x0B66, 0x0BE6, 0x0C66, 0x0CE6, 0x0D66, 0x06F0, 0x0660, 0x1C50, 0xABF0];
  final buf = StringBuffer();
  for (final rune in text.runes) {
    var mapped = rune;
    for (final base in digitBlocks) {
      if (rune >= base && rune <= base + 9) mapped = 0x30 + (rune - base);
    }
    buf.writeCharCode(mapped);
  }
  final match = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(buf.toString().replaceAll(',', ''));
  return match == null ? null : double.tryParse(match.group(0)!);
}
