import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../services/api_service.dart';
import '../services/image_quality.dart';
import '../services/localization_service.dart';
import '../services/voice_service.dart';
import '../widgets/common.dart';
import 'review_screen.dart';

/// Sample photos are a testing aid: shown in debug builds, or in a release built with
/// --dart-define=DEMO_TOOLS=true. Never in the normal release APK.
const bool kShowDemoTools = kDebugMode || bool.fromEnvironment('DEMO_TOOLS');

const _kAngles = [
  ('front', 'angle_front', Icons.crop_portrait),
  ('back', 'angle_back', Icons.flip),
  ('left', 'angle_left', Icons.switch_left),
  ('right', 'angle_right', Icons.switch_right),
  ('top', 'angle_top', Icons.vertical_align_top),
  ('closeup', 'angle_closeup', Icons.zoom_in),
  ('label', 'angle_label', Icons.sell),
];
const _kMinPhotos = 6;

class _Shot {
  final Uint8List bytes;
  final PhotoQuality quality;
  _Shot(this.bytes, this.quality);
}

enum _Q { describe, material, size, cost, days }

const _kQuestionKeys = {
  _Q.describe: 'bot_q_describe',
  _Q.material: 'bot_q_material',
  _Q.size: 'bot_q_size',
  _Q.cost: 'bot_q_cost',
  _Q.days: 'bot_q_days',
};

class _Msg {
  final bool fromBot;
  final String text;
  _Msg(this.fromBot, this.text);
}

/// "Add new product": 1) guided 7-angle photos with on-device blur/light check,
/// 2) AI studio enhancement + category, 3) voice Q&A bot in the artisan's language.
class CaptureScreen extends StatefulWidget {
  const CaptureScreen({super.key});

  @override
  State<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends State<CaptureScreen> {
  final _picker = ImagePicker();
  final List<_Shot?> _shots = List.filled(_kAngles.length, null);
  int _step = 0;

  // Step 2
  CraftCategory? _category;
  Uint8List? _studioBytes;
  String? _studioImageUrl;
  String? _studioImageKey; // S3 key on AWS, so /process reuses the enhanced photo
  bool _enhancing = false;

  // Step 3
  final List<_Msg> _chat = [];
  final Map<_Q, String> _answers = {};
  _Q? _currentQ;
  bool _listening = false;
  String _partial = '';
  final _typeCtrl = TextEditingController();
  final _chatScroll = ScrollController();
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _category = _categoryForOccupation(appState.occupationKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => _announcePhotoStep());
  }

  @override
  void dispose() {
    voiceService.stopListening();
    voiceService.stopSpeaking();
    _typeCtrl.dispose();
    _chatScroll.dispose();
    super.dispose();
  }

  CraftCategory _categoryForOccupation(String key) => switch (key) {
    'occ_potter' => kCategories[1],
    'occ_wood' => kCategories[2],
    'occ_metal' => kCategories[4],
    'occ_painter' => kCategories[5],
    _ => kCategories[0],
  };

  int get _photoCount => _shots.whereType<_Shot>().length;
  int get _nextSlot => _shots.indexWhere((s) => s == null);

  String _angleName(int i) => appState.t(_kAngles[i].$2);

  void _announcePhotoStep() {
    final slot = _nextSlot;
    if (slot < 0) return;
    voiceService.speak(appState.t('photo_guide', {'angle': _angleName(slot)}));
  }

  // ---------------------------------------------------------------- Step 1: photos
  Future<void> _capture(ImageSource source, {int? slot}) async {
    final target = slot ?? _nextSlot;
    if (target < 0) return;
    try {
      final file = await _picker.pickImage(source: source, imageQuality: 85, maxWidth: 1600);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final quality = await assessPhotoAsync(bytes);
      if (!mounted) return;
      setState(() => _shots[target] = _Shot(bytes, quality));
      if (quality.issue != PhotoIssue.ok) {
        showMessage(context, '${_angleName(target)}: ${appState.t(quality.messageKey)}', color: Colors.red[700]);
      } else if (_nextSlot >= 0) {
        voiceService.speak('${appState.t('q_ok')}. ${appState.t('photo_guide', {'angle': _angleName(_nextSlot)})}');
      } else {
        voiceService.speak(appState.t('q_ok'));
      }
    } catch (e) {
      if (mounted) showMessage(context, '$e', speak: false);
    }
  }

  Future<void> _useSamplePhotos() async {
    final samples = await compute(_makeSamplePhotos, _kAngles.length);
    for (var i = 0; i < samples.length; i++) {
      _shots[i] = _Shot(samples[i], await assessPhotoAsync(samples[i]));
    }
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- Step 2: studio
  Future<void> _enhance() async {
    final front = _shots.firstWhere((s) => s != null)!;
    setState(() => _enhancing = true);
    final res = await apiService.enhanceImage(front.bytes);
    Uint8List? out;
    if (res['status'] == 'OK' && (res['studioImageBase64'] ?? '').toString().isNotEmpty) {
      out = base64Decode(res['studioImageBase64'] as String);
      _studioImageUrl = res['studioImageUrl'] as String?;
      _studioImageKey = res['studioImageKey'] as String?;
    } else {
      out = await compute(_localStudio, front.bytes); // offline fallback on the phone
    }
    if (!mounted) return;
    setState(() {
      _studioBytes = out;
      _enhancing = false;
    });
    voiceService.speak(appState.t('enhance_done'));
  }

  // ---------------------------------------------------------------- Step 3: voice bot
  void _startInterview() {
    _chat
      ..clear()
      ..add(_Msg(true, appState.t('bot_intro')));
    _answers.clear();
    _askNext();
  }

  void _askNext() {
    final next = _Q.values.where((q) => !_answers.containsKey(q)).firstOrNull;
    setState(() {
      _currentQ = next;
      if (next == null) {
        _chat.add(_Msg(true, appState.t('bot_done')));
      } else {
        _chat.add(_Msg(true, appState.t(_kQuestionKeys[next]!)));
      }
    });
    _scrollChat();
    final intro = _chat.length <= 2 ? '${appState.t('bot_intro')} ' : '';
    voiceService.speak(next == null ? appState.t('bot_done') : intro + appState.t(_kQuestionKeys[next]!));
  }

  void _submitAnswer(String raw) {
    final text = raw.trim();
    final q = _currentQ;
    if (q == null) return;
    if (text.isEmpty) {
      setState(() => _chat.add(_Msg(true, appState.t('bot_no_speech'))));
      voiceService.speak(appState.t('bot_no_speech'));
      _scrollChat();
      return;
    }
    if ((q == _Q.cost || q == _Q.days) && parseSpokenNumber(text) == null) {
      setState(() {
        _chat.add(_Msg(false, text));
        _chat.add(_Msg(true, appState.t(_kQuestionKeys[q]!)));
      });
      voiceService.speak(appState.t(_kQuestionKeys[q]!));
      _scrollChat();
      return;
    }
    setState(() => _chat.add(_Msg(false, text)));
    _answers[q] = text;
    _typeCtrl.clear();
    _askNext();
  }

  Future<void> _listen() async {
    if (_listening) {
      await voiceService.stopListening();
      return;
    }
    setState(() {
      _listening = true;
      _partial = '';
    });
    final heard = await voiceService.listenOnce(
      onPartial: (w) {
        if (mounted) setState(() => _partial = w);
      },
    );
    if (!mounted) return;
    setState(() {
      _listening = false;
      _partial = '';
    });
    if (heard == null) {
      showMessage(context, appState.t('mic_unavailable'));
      return;
    }
    _submitAnswer(heard);
  }

  void _scrollChat() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScroll.hasClients) {
        _chatScroll.animateTo(
          _chatScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _generate() async {
    setState(() => _submitting = true);
    voiceService.speak(appState.t('generating'));
    final front = _shots.firstWhere((s) => s != null)!;
    final cost = parseSpokenNumber(_answers[_Q.cost] ?? '') ?? 500;
    final days = parseSpokenNumber(_answers[_Q.days] ?? '')?.round();
    final transcript = [
      _answers[_Q.describe],
      _answers[_Q.material],
      _answers[_Q.size],
      if (days != null) '$days days of work',
    ].whereType<String>().join('. ');
    final result = await apiService.processProduct(
      category: _category!.backendName,
      material: _answers[_Q.material] ?? '',
      dimensions: _answers[_Q.size] ?? '',
      rawMaterialCost: cost,
      transcript: transcript,
      angles: [
        for (var i = 0; i < _kAngles.length; i++)
          if (_shots[i] != null) _kAngles[i].$1,
      ],
      primaryImageBase64: base64Encode(_studioBytes ?? front.bytes),
      studioImageUrl: _studioImageUrl,
      studioImageKey: _studioImageKey,
      craftDays: days,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    final product = result.product;
    if (product == null) {
      // Keep the photos and answers: the artisan just taps the button again.
      final key = switch (result.error) {
        'daily_limit' => 'daily_limit',
        'server' => 'process_server_error',
        _ => 'process_failed',
      };
      if (result.error != 'not_logged_in') showMessage(context, appState.t(key), color: Colors.red[700]);
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ReviewScreen(product: product, localStudioBytes: _studioBytes ?? front.bytes),
      ),
    );
  }

  void _goTo(int step) {
    setState(() => _step = step);
    if (step == 1) {
      voiceService.speak(appState.t('choose_category'));
    } else if (step == 2 && _chat.isEmpty) {
      _startInterview();
    }
  }

  // ---------------------------------------------------------------- UI
  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    final titles = ['step_photos', 'step_studio', 'step_voice'];
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kAmber,
        title: Text(appState.t('upload_title')),
        actions: const [LanguageAction()],
      ),
      body: Column(
        children: [
          Container(
            color: const Color(0xFFFEF3C7),
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${appState.t('step_count', {'n': _step + 1})} • ${appState.t(titles[_step])}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                    ),
                    SpeakButton(appState.t(titles[_step])),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (_step + 1) / 3,
                  color: kAmber,
                  backgroundColor: Colors.white,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
              ],
            ),
          ),
          Expanded(child: [_photoStep, _studioStep, _voiceStep][_step]()),
        ],
      ),
    );
  }

  Widget _photoStep() {
    final slot = _nextSlot;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (slot >= 0)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: kAmber, width: 2),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: const Color(0xFFFEF3C7),
                  child: Icon(_kAngles[slot].$3, color: kAmber, size: 30),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    appState.t('photo_guide', {'angle': _angleName(slot)}),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                SpeakButton(appState.t('photo_guide', {'angle': _angleName(slot)})),
              ],
            ),
          ),
        const SizedBox(height: 12),
        if (slot >= 0) ...[
          BigButton(
            icon: Icons.camera_alt,
            label: appState.t('add_camera'),
            color: kAmber,
            onPressed: () => _capture(ImageSource.camera),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _capture(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library),
                  label: Text(appState.t('add_gallery')),
                ),
              ),
              // Test helper only: real listings must use the artisan's own photos.
              if (kShowDemoTools) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: TextButton.icon(
                    onPressed: _useSamplePhotos,
                    icon: const Icon(Icons.auto_awesome),
                    label: Text(appState.t('demo_photos')),
                  ),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 12),
        Text(appState.t('photos_taken', {'n': _photoCount}), style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _kAngles.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 0.78,
          ),
          itemBuilder: (_, i) => _photoTile(i),
        ),
        const SizedBox(height: 16),
        if (_photoCount < _kMinPhotos)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              appState.t('need_photos'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey[700]),
            ),
          ),
        BigButton(
          icon: Icons.arrow_forward,
          label: appState.t('next'),
          onPressed: _photoCount >= _kMinPhotos ? () => _goTo(1) : null,
        ),
      ],
    );
  }

  Widget _photoTile(int i) {
    final shot = _shots[i];
    final bad = shot != null && shot.quality.issue != PhotoIssue.ok;
    final borderColor = shot == null ? kBorder : (bad ? Colors.red : kGreen);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _capture(ImageSource.camera, slot: i),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: 2),
        ),
        child: Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
                child: shot == null
                    ? Center(child: Icon(_kAngles[i].$3, color: Colors.grey[400], size: 34))
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(shot.bytes, fit: BoxFit.cover),
                          Positioned(
                            right: 4,
                            top: 4,
                            child: CircleAvatar(
                              radius: 12,
                              backgroundColor: bad ? Colors.red : kGreen,
                              child: Icon(bad ? Icons.priority_high : Icons.check, size: 16, color: Colors.white),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(4),
              child: Text(
                bad ? appState.t('retake') : _angleName(i),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: bad ? Colors.red[700] : null),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _studioStep() {
    final front = _shots.firstWhere((s) => s != null)!;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: _imageCard(appState.t('before'), front.bytes)),
            const SizedBox(width: 10),
            Expanded(
              child: _studioBytes == null
                  ? _placeholderCard(appState.t('after'))
                  : _imageCard(appState.t('after'), _studioBytes!, highlight: true),
            ),
          ],
        ),
        const SizedBox(height: 12),
        BigButton(
          icon: Icons.auto_fix_high,
          label: appState.t('enhance_btn'),
          color: kAmber,
          busy: _enhancing,
          onPressed: _enhance,
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                appState.t('choose_category'),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
            SpeakButton(appState.t('choose_category')),
          ],
        ),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 2.3,
          children: kCategories.map((c) {
            final sel = _category?.id == c.id;
            return InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                setState(() => _category = c);
                voiceService.speak(appState.t(c.labelKey));
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: sel ? kGreen : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: sel ? kGreen : kBorder, width: 2),
                ),
                child: Row(
                  children: [
                    Icon(c.icon, color: sel ? Colors.white : kGreen, size: 28),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        appState.t(c.labelKey),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.bold, color: sel ? Colors.white : null),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () => _goTo(0),
              icon: const Icon(Icons.arrow_back),
              label: Text(appState.t('back')),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: BigButton(icon: Icons.arrow_forward, label: appState.t('next'), onPressed: () => _goTo(2)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _imageCard(String label, Uint8List bytes, {bool highlight = false}) => Column(
    children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 4),
      AspectRatio(
        aspectRatio: 1,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: highlight ? kGreen : kBorder, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.memory(bytes, fit: BoxFit.contain),
        ),
      ),
    ],
  );

  Widget _placeholderCard(String label) => Column(
    children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 4),
      AspectRatio(
        aspectRatio: 1,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: kBorder, width: 2),
          ),
          child: const Icon(Icons.auto_awesome, size: 48, color: kAmber),
        ),
      ),
    ],
  );

  Widget _voiceStep() {
    final finished = _currentQ == null && _chat.isNotEmpty;
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            controller: _chatScroll,
            padding: const EdgeInsets.all(12),
            itemCount: _chat.length + (_listening && _partial.isNotEmpty ? 1 : 0),
            itemBuilder: (_, i) {
              if (i >= _chat.length) return _bubble(_Msg(false, _partial), faded: true);
              return _bubble(_chat[i]);
            },
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: kBorder)),
          ),
          child: finished
              ? BigButton(
                  icon: Icons.auto_awesome,
                  label: appState.t(_submitting ? 'generating' : 'generate_listing'),
                  busy: _submitting,
                  onPressed: _generate,
                )
              : Column(
                  children: [
                    // While the keyboard is open the artisan is typing: hide the big mic
                    // so the chat stays visible.
                    if (MediaQuery.viewInsetsOf(context).bottom == 0) ...[
                      GestureDetector(
                        onTap: _listen,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 250),
                          width: _listening ? 96 : 84,
                          height: _listening ? 96 : 84,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _listening ? Colors.red[700] : kBlue,
                            boxShadow: [
                              BoxShadow(
                                color: (_listening ? Colors.red : kBlue).withValues(alpha: 0.35),
                                blurRadius: _listening ? 24 : 10,
                                spreadRadius: _listening ? 6 : 1,
                              ),
                            ],
                          ),
                          child: Icon(_listening ? Icons.stop : Icons.mic, color: Colors.white, size: 46),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        appState.t(_listening ? 'listening' : 'tap_to_speak'),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _typeCtrl,
                            keyboardType: (_currentQ == _Q.cost || _currentQ == _Q.days)
                                ? TextInputType.number
                                : TextInputType.text,
                            decoration: InputDecoration(hintText: appState.t('type_answer'), isDense: true),
                            onSubmitted: _submitAnswer,
                          ),
                        ),
                        IconButton.filled(
                          tooltip: appState.t('send'),
                          onPressed: () => _submitAnswer(_typeCtrl.text),
                          icon: const Icon(Icons.send),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _bubble(_Msg m, {bool faded = false}) {
    final align = m.fromBot ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd;
    return Align(
      alignment: align,
      child: Opacity(
        opacity: faded ? 0.6 : 1,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 300),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          decoration: BoxDecoration(
            color: m.fromBot ? Colors.white : const Color(0xFFDBEAFE),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: m.fromBot ? kBorder : const Color(0xFF93C5FD)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.fromBot)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 6),
                  child: Icon(Icons.smart_toy, color: kAmber),
                ),
              Flexible(child: Text(m.text, style: const TextStyle(fontSize: 16))),
              if (m.fromBot) SpeakButton(m.text, size: 20) else const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// Offline studio fallback: auto-level light, then centre on a 1024x1024 white canvas.
Uint8List _localStudio(Uint8List bytes) {
  final src = img.decodeImage(bytes);
  if (src == null) return bytes;
  final gray = img.grayscale(img.copyResize(src, width: 200));
  var sum = 0.0;
  for (final p in gray) {
    sum += p.r;
  }
  final mean = sum / (gray.width * gray.height);
  final lit = img.adjustColor(
    img.copyResize(src, width: src.width > src.height ? 900 : null, height: src.height >= src.width ? 900 : null),
    brightness: (128 / mean.clamp(40, 220)).clamp(0.85, 1.4),
    contrast: 1.12,
    saturation: 1.06,
  );
  final canvas = img.Image(width: 1024, height: 1024)..clear(img.ColorRgb8(255, 255, 255));
  img.compositeImage(canvas, lit, dstX: (1024 - lit.width) ~/ 2, dstY: (1024 - lit.height) ~/ 2);
  return Uint8List.fromList(img.encodeJpg(canvas, quality: 90));
}

/// Sample product photos for emulators without a camera (a drawn clay pot, 7 angles).
List<Uint8List> _makeSamplePhotos(int count) {
  final out = <Uint8List>[];
  for (var i = 0; i < count; i++) {
    final im = img.Image(width: 640, height: 640);
    for (var y = 0; y < 640; y++) {
      for (var x = 0; x < 640; x++) {
        final noise = ((x * 7 + y * 13 + i * 31) % 17) - 8;
        im.setPixelRgb(x, y, 150 + noise, 160 + noise, 150 + noise);
      }
    }
    final cx = 320 + (i - 3) * 12;
    img.fillCircle(im, x: cx, y: 360, radius: 170 - i * 6, color: img.ColorRgb8(176, 84, 40));
    img.fillRect(im, x1: cx - 70, y1: 150, x2: cx + 70, y2: 230, color: img.ColorRgb8(150, 70, 32));
    for (var s = 0; s < 6; s++) {
      img.drawLine(
        im,
        x1: cx - 150,
        y1: 300 + s * 25,
        x2: cx + 150,
        y2: 300 + s * 25,
        color: img.ColorRgb8(240, 200, 120),
        thickness: 3,
      );
    }
    out.add(Uint8List.fromList(img.encodeJpg(im, quality: 88)));
  }
  return out;
}
