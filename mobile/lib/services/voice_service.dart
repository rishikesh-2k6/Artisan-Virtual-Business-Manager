import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'api_service.dart';
import 'localization_service.dart';

/// Speaks prompts and listens to answers in the artisan's chosen language.
/// Listening: when the server has Sarvam AI speech to text, the answer is recorded and
/// transcribed there (all 22 languages + English); otherwise, or if that fails, the
/// phone's own recognizer is used (works offline once the language pack is installed).
class VoiceService {
  /// Languages Android's voice engine cannot speak: the server reads these aloud
  /// (Sarvam AI for Odia, Assamese, Manipuri; Amazon Polly for Maithili, Bodo, Santali).
  static const Set<String> serverVoiceLanguages = {'or', 'as', 'mni', 'mai', 'brx', 'sat'};

  final FlutterTts _tts = FlutterTts();
  final AudioPlayer _player = AudioPlayer();
  final Map<String, Uint8List> _audioCache = {}; // same prompts repeat a lot
  final SpeechToText _stt = SpeechToText();
  final AudioRecorder _recorder = AudioRecorder();
  Completer<void>? _stopRecording;
  bool? _serverStt;
  DateTime _serverSttCheckedAt = DateTime.fromMillisecondsSinceEpoch(0);

  static const int _sampleRate = 16000; // Sarvam works best with 16 kHz mono
  bool _sttReady = false;
  bool _sttInitTried = false;
  List<String> _sttLocales = [];

  String _norm(String id) => id.replaceAll('_', '-').toLowerCase();

  /// Speak [text] in the current app language (or the nearest installed voice).
  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    if (serverVoiceLanguages.contains(appState.language.code) && await _speakOnServer(text)) return;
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

  /// Plays server audio for [text]; false if it could not (then the phone voice is tried).
  Future<bool> _speakOnServer(String text) async {
    final key = '${appState.language.code}|$text';
    var audio = _audioCache[key];
    if (audio == null) {
      audio = await apiService.speakOnServer(text);
      if (audio == null) return false;
      if (_audioCache.length > 150) _audioCache.remove(_audioCache.keys.first);
      _audioCache[key] = audio;
    }
    try {
      await _tts.stop();
      await _player.stop();
      // Ends when the audio finishes or is stopped (e.g. the artisan taps to answer).
      final done = _player.onPlayerStateChanged
          .firstWhere((st) => st == PlayerState.completed || st == PlayerState.stopped);
      await _player.play(BytesSource(audio, mimeType: 'audio/mpeg'));
      // Wait until it finishes, like the phone voice, so listening starts after it.
      await done.timeout(const Duration(seconds: 60), onTimeout: () => PlayerState.stopped);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopSpeaking() async {
    try {
      await _tts.stop();
      await _player.stop();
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
  /// [onPartial] receives live words (phone recognizer) or a status hint (server).
  Future<String?> listenOnce({void Function(String words)? onPartial}) async {
    await stopSpeaking();
    final fromServer = await _listenWithServer(onPartial);
    if (fromServer != null) return fromServer;
    return _listenOnDevice(onPartial);
  }

  Future<bool> _serverSttAvailable() async {
    final stale = DateTime.now().difference(_serverSttCheckedAt) > const Duration(minutes: 1);
    if (_serverStt == null || (_serverStt == false && stale)) {
      _serverStt = await apiService.serverHasSpeechToText();
      _serverSttCheckedAt = DateTime.now();
    }
    return _serverStt!;
  }

  /// Records one answer (stops after ~2.5 s of silence, or 29 s max, or a tap) and
  /// transcribes it with Sarvam on the server. Returns null to fall back to the phone.
  Future<String?> _listenWithServer(void Function(String words)? onPartial) async {
    if (kIsWeb || !await _serverSttAvailable()) return null;
    try {
      if (!await _recorder.hasPermission()) return null;
      final pcm = BytesBuilder(copy: false);
      final stream = await _recorder.startStream(const RecordConfig(
          encoder: AudioEncoder.pcm16bits, sampleRate: _sampleRate, numChannels: 1));
      final stopped = Completer<void>();
      _stopRecording = stopped;
      final audioSub = stream.listen(pcm.add);
      var heardVoice = false;
      var quietMs = 0;
      const tickMs = 200;
      final levelSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: tickMs))
          .listen((level) {
        if (level.current > -38) {
          heardVoice = true;
          quietMs = 0;
        } else {
          quietMs += tickMs;
        }
        final silentEnough = heardVoice ? quietMs >= 2500 : quietMs >= 7000;
        if (silentEnough && !stopped.isCompleted) stopped.complete();
      });
      onPartial?.call('🎙️ …');
      await Future.any([stopped.future, Future<void>.delayed(const Duration(seconds: 29))]);
      await levelSub.cancel();
      await _recorder.stop();
      await audioSub.cancel();
      _stopRecording = null;

      final samples = pcm.takeBytes();
      if (samples.length < _sampleRate) return ''; // under 0.5 s: nothing was said
      onPartial?.call('⏳ …');
      return await apiService.transcribeAnswer(_wavFromPcm16(samples));
    } catch (_) {
      _stopRecording = null;
      return null;
    }
  }

  /// Wraps raw 16-bit mono PCM in a WAV header so the server can read it.
  Uint8List _wavFromPcm16(Uint8List pcm) {
    final header = ByteData(44);
    void ascii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        header.setUint8(offset + i, text.codeUnitAt(i));
      }
    }
    ascii(0, 'RIFF');
    header.setUint32(4, 36 + pcm.length, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little); // PCM chunk size
    header.setUint16(20, 1, Endian.little); // PCM format
    header.setUint16(22, 1, Endian.little); // mono
    header.setUint32(24, _sampleRate, Endian.little);
    header.setUint32(28, _sampleRate * 2, Endian.little); // byte rate
    header.setUint16(32, 2, Endian.little); // block align
    header.setUint16(34, 16, Endian.little); // bits per sample
    ascii(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);
    return (BytesBuilder(copy: false)
          ..add(header.buffer.asUint8List())
          ..add(pcm))
        .takeBytes();
  }

  Future<String?> _listenOnDevice(void Function(String words)? onPartial) async {
    if (!await _ensureStt()) return null; // null = mic / recognizer unavailable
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
    final recording = _stopRecording;
    if (recording != null && !recording.isCompleted) recording.complete(); // ends the recording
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
