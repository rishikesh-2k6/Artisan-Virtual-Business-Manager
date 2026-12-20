import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/localization_service.dart';
import '../services/voice_service.dart';
import '../widgets/common.dart';

/// Picks the listing text in the artisan's language: Bhashini translation if the backend
/// produced one, else Hindi for Hindi-belt languages, else English.
/// Where a listing stands, as the artisan should see it.
/// On the AWS server buyers only see listings an admin has verified.
enum ListingState { draft, waiting, onSale, rejected }

ListingState listingState(Map<String, dynamic> p) {
  if (p['status'] != 'APPROVED') return ListingState.draft;
  if (!appState.usingAwsServer) return ListingState.onSale;
  switch (p['verificationStatus']) {
    case 'VERIFIED':
      return ListingState.onSale;
    case 'REJECTED':
      return ListingState.rejected;
    default:
      return ListingState.waiting;
  }
}

({String label, IconData icon, Color color, Color bg}) listingStateStyle(ListingState s) {
  switch (s) {
    case ListingState.draft:
      return (label: appState.t('status_draft'), icon: Icons.edit_note, color: kBlue, bg: const Color(0xFFE0E7FF));
    case ListingState.waiting:
      return (label: appState.t('status_waiting'), icon: Icons.hourglass_top, color: kAmber, bg: const Color(0xFFFEF3C7));
    case ListingState.onSale:
      return (label: appState.t('status_approved'), icon: Icons.check_circle, color: kGreen, bg: const Color(0xFFDCFCE7));
    case ListingState.rejected:
      return (label: appState.t('status_rejected'), icon: Icons.cancel, color: Colors.red.shade700, bg: const Color(0xFFFEE2E2));
  }
}

String listingTitle(Map<String, dynamic> p) {
  final code = appState.language.code;
  if ((p['titleLocal'] ?? '').toString().isNotEmpty && p['localLanguage'] == code) return p['titleLocal'].toString();
  final hindiFirst = const {'hi', 'mai', 'doi', 'brx', 'sa', 'ne', 'kok', 'mr'}.contains(code);
  final t = hindiFirst ? (p['titleHi'] ?? p['titleEn']) : (p['titleEn'] ?? p['titleHi']);
  return (t ?? '').toString();
}

List<String> listingBullets(Map<String, dynamic> p) {
  final code = appState.language.code;
  if (p['descLocal'] is List && p['localLanguage'] == code) return List<String>.from(p['descLocal']);
  final hindiFirst = const {'hi', 'mai', 'doi', 'brx', 'sa', 'ne', 'kok', 'mr'}.contains(code);
  return List<String>.from((hindiFirst ? (p['descHi'] ?? p['descEn']) : (p['descEn'] ?? p['descHi'])) ?? const []);
}

class ReviewScreen extends StatefulWidget {
  final Map<String, dynamic> product;
  final Uint8List? localStudioBytes;

  const ReviewScreen({super.key, required this.product, this.localStudioBytes});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  late final TextEditingController _priceCtrl;
  bool _approving = false;
  late ListingState _state;

  /// Draft and rejected listings can still be changed and sent (again).
  bool get _editable => _state == ListingState.draft || _state == ListingState.rejected;

  Map<String, dynamic> get p => widget.product;

  @override
  void initState() {
    super.initState();
    _state = listingState(p);
    final opt = p['finalPrice'] ?? p['suggestedPriceOptimal'] ?? 0;
    _priceCtrl = TextEditingController(text: '${(opt as num).round()}');
    if (_state == ListingState.draft) WidgetsBinding.instance.addPostFrameCallback((_) => _speakSummary());
  }

  @override
  void dispose() {
    voiceService.stopSpeaking();
    _priceCtrl.dispose();
    super.dispose();
  }

  void _speakSummary() {
    voiceService.speak(appState.t('summary_tts', {'title': listingTitle(p), 'price': _priceCtrl.text}));
  }

  Future<void> _approve() async {
    setState(() => _approving = true);
    final id = (p['productId'] ?? 'demo').toString();
    final finalPrice = num.tryParse(_priceCtrl.text.trim()) ?? (p['suggestedPriceOptimal'] as num? ?? 1000);
    final result = await apiService.approveListing(id, finalPrice);
    if (!mounted) return;
    if (result == null) {
      setState(() => _approving = false);
      final key = switch (apiService.lastApproveError) {
        'not_saved' => 'listing_not_saved',
        'server' => 'process_server_error',
        _ => 'approve_failed',
      };
      showMessage(context, appState.t(key), color: Colors.red[700]);
      return;
    }
    setState(() {
      _approving = false;
      p['status'] = 'APPROVED';
      p['finalPrice'] = finalPrice;
      p['verificationStatus'] = result['verificationStatus'] ?? 'PENDING';
      p['verificationNote'] = '';
      _state = listingState(p);
    });
    showMessage(context, appState.t(_state == ListingState.onSale ? 'published_msg' : 'sent_for_check_msg'),
        color: kGreen);
  }

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    final title = listingTitle(p);
    final bullets = listingBullets(p);
    final studioUrl = (p['studioImageUrl'] ?? '').toString();
    final fullImgUrl = studioUrl.isEmpty ? '' : (studioUrl.startsWith('http') ? studioUrl : '${appState.apiBaseUrl}$studioUrl');
    final style = listingStateStyle(_state);
    final note = (p['verificationNote'] ?? '').toString().trim();

    return Scaffold(
      appBar: AppBar(backgroundColor: kGreen, title: Text(appState.t('review_title')), actions: const [LanguageAction()]),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            height: 240,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: kBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: widget.localStudioBytes != null
                ? Image.memory(widget.localStudioBytes!, fit: BoxFit.contain)
                : fullImgUrl.isNotEmpty
                    ? Image.network(fullImgUrl, fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Center(child: Icon(Icons.image, size: 64, color: kAmber)))
                    : const Center(child: Icon(Icons.image, size: 64, color: kAmber)),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              Chip(label: Text(categoryLabel(p['category']?.toString())), backgroundColor: const Color(0xFFFEF3C7)),
              Chip(
                avatar: Icon(style.icon, size: 18, color: style.color),
                label: Text(style.label),
                backgroundColor: style.bg,
              ),
            ],
          ),
          if (_state == ListingState.rejected && note.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFEE2E2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.red.shade300),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(appState.t('rejected_reason', {'reason': note}),
                        style: TextStyle(color: Colors.red.shade900, fontWeight: FontWeight.w600)),
                  ),
                  SpeakButton(appState.t('rejected_reason', {'reason': note})),
                ],
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(title, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold))),
              SpeakButton('$title. ${bullets.join('. ')}'),
            ],
          ),
          const SizedBox(height: 6),
          ...bullets.map(
            (b) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('•  ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  Expanded(child: Text(b, style: const TextStyle(fontSize: 15))),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFDCFCE7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF16A34A)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(appState.t('price_range'),
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF14532D), fontSize: 16)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _priceBox(appState.t('price_min'), p['suggestedPriceMin']),
                    _priceBox(appState.t('price_best'), p['suggestedPriceOptimal'], best: true),
                    _priceBox(appState.t('price_max'), p['suggestedPriceMax']),
                  ],
                ),
                if ((p['priceReason'] ?? '').toString().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(p['priceReason'].toString(), style: const TextStyle(fontSize: 13)),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _priceCtrl,
                  enabled: _editable,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(labelText: appState.t('your_price'), prefixText: '₹ '),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _speakSummary,
            icon: const Icon(Icons.volume_up),
            label: Text(appState.t('listen_summary')),
          ),
          const SizedBox(height: 12),
          BigButton(
            icon: switch (_state) {
              ListingState.onSale => Icons.verified,
              ListingState.waiting => Icons.hourglass_top,
              _ => Icons.check_circle,
            },
            label: appState.t(switch (_state) {
              ListingState.draft => 'approve_btn',
              ListingState.waiting => 'waiting_btn',
              ListingState.onSale => 'approved_live',
              ListingState.rejected => 'send_again_btn',
            }),
            busy: _approving,
            onPressed: _editable ? _approve : null,
          ),
        ],
      ),
    );
  }

  Widget _priceBox(String label, Object? value, {bool best = false}) => Expanded(
        child: InkWell(
          onTap: !_editable ? null : () => setState(() => _priceCtrl.text = '${(value as num? ?? 0).round()}'),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 3),
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: best ? kGreen : Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Text(label, style: TextStyle(fontSize: 12, color: best ? Colors.white : Colors.grey[800])),
                Text('₹${(value as num? ?? 0).round()}',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: best ? Colors.white : kGreen)),
              ],
            ),
          ),
        ),
      );
}
