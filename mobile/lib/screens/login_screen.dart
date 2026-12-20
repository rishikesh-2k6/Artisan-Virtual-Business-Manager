import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/aadhaar.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';
import 'home_screen.dart';

const kOccupationKeys = ['occ_weaver', 'occ_potter', 'occ_wood', 'occ_embroidery', 'occ_metal', 'occ_painter'];

/// Screen 2: one-time artisan trust verification (name, mobile + OTP, Aadhaar, craft).
/// Only the last 4 Aadhaar digits are stored. In test mode the OTP is shown on screen;
/// in production it is sent by SMS (Amazon Cognito / SNS) and Aadhaar is checked via
/// UIDAI e-KYC or DigiLocker through a licensed provider.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _nameCtrl = TextEditingController();
  final _mobileCtrl = TextEditingController();
  final _aadhaarCtrl = TextEditingController();
  final _cardCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  String _occupationKey = kOccupationKeys.first;
  bool _consent = false;
  String? _sentOtp;
  String? _error;

  @override
  void dispose() {
    for (final c in [_nameCtrl, _mobileCtrl, _aadhaarCtrl, _cardCtrl, _otpCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _validate() {
    if (_nameCtrl.text.trim().length < 2) return appState.t('name_invalid');
    if (!isValidIndianMobile(_mobileCtrl.text)) return appState.t('mobile_invalid');
    if (!isValidAadhaar(_aadhaarCtrl.text)) return appState.t('aadhaar_invalid');
    if (!_consent) return appState.t('consent_needed');
    return null;
  }

  void _sendOtp() {
    final err = _validate();
    setState(() => _error = err);
    if (err != null) {
      showMessage(context, err, color: Colors.red[700]);
      return;
    }
    final otp = (100000 + Random.secure().nextInt(900000)).toString();
    setState(() => _sentOtp = otp);
    showMessage(context, appState.t('otp_sent_demo', {'otp': otp}), speak: false);
  }

  Future<void> _verify() async {
    if (_otpCtrl.text.trim() != _sentOtp) {
      setState(() => _error = appState.t('otp_invalid'));
      showMessage(context, appState.t('otp_invalid'), color: Colors.red[700]);
      return;
    }
    final mobile = digitsOnly(_mobileCtrl.text);
    final ten = mobile.substring(mobile.length - 10);
    await appState.saveVerifiedProfile(
      name: _nameCtrl.text.trim(),
      phone: '+91$ten',
      aadhaarMasked: maskAadhaar(_aadhaarCtrl.text),
      occupationKey: _occupationKey,
      artisanId: _cardCtrl.text.trim(),
    );
    if (!mounted) return;
    showMessage(context, appState.t('verified_once'));
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const HomeScreen()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(title: Text(appState.t('trust_title')), actions: const [LanguageAction()]),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFDCFCE7),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF16A34A)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.verified_user, color: kGreen, size: 32),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(appState.t('qr_badge'),
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF14532D))),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(appState.t('trust_sub'),
                      style: TextStyle(fontSize: 15, color: Colors.grey[800], fontWeight: FontWeight.w600)),
                ),
                SpeakButton(appState.t('trust_sub')),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameCtrl,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: appState.t('name_label'), prefixIcon: const Icon(Icons.person)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _mobileCtrl,
              keyboardType: TextInputType.phone,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
              decoration: InputDecoration(
                labelText: appState.t('mobile_label'),
                prefixIcon: const Icon(Icons.phone_android),
                prefixText: '+91 ',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _aadhaarCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(12)],
              decoration: InputDecoration(
                labelText: appState.t('aadhaar_label'),
                helperText: appState.t('aadhaar_hint'),
                prefixIcon: const Icon(Icons.fingerprint),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _occupationKey,
              isExpanded: true,
              decoration: InputDecoration(labelText: appState.t('occupation_label'), prefixIcon: const Icon(Icons.handyman)),
              items: kOccupationKeys.map((k) => DropdownMenuItem(value: k, child: Text(appState.t(k)))).toList(),
              onChanged: (v) => setState(() => _occupationKey = v ?? _occupationKey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _cardCtrl,
              decoration: InputDecoration(labelText: appState.t('artisan_card_label'), prefixIcon: const Icon(Icons.badge)),
            ),
            CheckboxListTile(
              value: _consent,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(appState.t('consent')),
              onChanged: (v) => setState(() => _consent = v ?? false),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: TextStyle(color: Colors.red[700], fontWeight: FontWeight.bold)),
              ),
            if (_sentOtp == null)
              BigButton(icon: Icons.sms, label: appState.t('send_otp'), color: kBlue, onPressed: _sendOtp)
            else ...[
              TextField(
                controller: _otpCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.bold),
                decoration: InputDecoration(labelText: appState.t('otp_label'), prefixIcon: const Icon(Icons.lock)),
              ),
              const SizedBox(height: 14),
              BigButton(icon: Icons.verified, label: appState.t('verify_enter'), onPressed: _verify),
            ],
          ],
        ),
      ),
    );
  }
}
