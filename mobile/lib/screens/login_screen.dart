import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/aadhaar.dart';
import '../services/auth_service.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';
import 'home_screen.dart';

const kOccupationKeys = ['occ_weaver', 'occ_potter', 'occ_wood', 'occ_embroidery', 'occ_metal', 'occ_painter'];

/// Log in (mobile + password) or create a new artisan account.
///
/// Accounts live in Amazon Cognito (see backend/api/artisan_auth.py). Sign-up checks
/// the Aadhaar number on the phone (format + Verhoeff checksum) and sends only its last
/// 4 digits. The mobile number is confirmed with a test-mode OTP shown on screen:
/// real SMS needs a DLT-registered sender (see AWS_SETUP.md).
class LoginScreen extends StatefulWidget {
  final bool startWithSignup;
  const LoginScreen({super.key, this.startWithSignup = false});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  late bool _signup = widget.startWithSignup;

  final _nameCtrl = TextEditingController();
  final _mobileCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _aadhaarCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  String _occupationKey = kOccupationKeys.first;
  bool _consent = false;
  bool _showPassword = false;
  bool _busy = false;
  String? _sentOtp;
  String? _error;

  @override
  void dispose() {
    for (final c in [_nameCtrl, _mobileCtrl, _passwordCtrl, _aadhaarCtrl, _otpCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  String get _phone {
    final d = digitsOnly(_mobileCtrl.text);
    return '+91${d.length >= 10 ? d.substring(d.length - 10) : d}';
  }

  bool _passwordOk(String p) => p.length >= 8 && RegExp(r'[A-Za-z]').hasMatch(p) && RegExp(r'\d').hasMatch(p);

  void _fail(String message) {
    setState(() => _error = message);
    showMessage(context, message, color: Colors.red[700]);
  }

  String _messageFor(AuthResult r) {
    switch (r.code) {
      case 'invalid_phone':
        return appState.t('mobile_invalid');
      case 'weak_password':
        return appState.t('password_invalid');
      case 'account_exists':
        return appState.t('account_exists');
      case 'login_failed':
        return appState.t('login_failed');
      case 'account_blocked':
        return appState.t('account_blocked');
      case 'too_many_attempts':
        return appState.t('too_many_attempts');
      case 'offline':
        return appState.t('auth_offline');
      default:
        return r.error ?? appState.t('auth_offline');
    }
  }

  void _switchMode(bool signup) {
    setState(() {
      _signup = signup;
      _error = null;
      _sentOtp = null;
      _otpCtrl.clear();
      _passwordCtrl.clear(); // never carry a typed password across forms
    });
  }

  // ------------------------------------------------------------------ login
  Future<void> _login() async {
    if (!isValidIndianMobile(_mobileCtrl.text)) return _fail(appState.t('mobile_invalid'));
    if (_passwordCtrl.text.isEmpty) return _fail(appState.t('password_invalid'));
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await authService.logIn(phone: _phone, password: _passwordCtrl.text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.ok) return _enter(appState.t('welcome_back', {'name': appState.artisanName}));
    if (r.code == 'no_auth_server') return _fail(appState.t('no_auth_server'));
    _fail(_messageFor(r));
  }

  // ------------------------------------------------------------------ sign-up
  String? _validateSignup() {
    if (_nameCtrl.text.trim().length < 2) return appState.t('name_invalid');
    if (!isValidIndianMobile(_mobileCtrl.text)) return appState.t('mobile_invalid');
    if (!_passwordOk(_passwordCtrl.text)) return appState.t('password_invalid');
    if (!isValidAadhaar(_aadhaarCtrl.text)) return appState.t('aadhaar_invalid');
    if (!_consent) return appState.t('consent_needed');
    return null;
  }

  void _sendOtp() {
    final err = _validateSignup();
    if (err != null) return _fail(err);
    final otp = (100000 + Random.secure().nextInt(900000)).toString();
    setState(() {
      _sentOtp = otp;
      _error = null;
    });
    showMessage(context, appState.t('otp_sent_demo', {'otp': otp}), speak: false);
  }

  Future<void> _createAccount() async {
    final err = _validateSignup();
    if (err != null) return _fail(err);
    if (_otpCtrl.text.trim() != _sentOtp) return _fail(appState.t('otp_invalid'));
    setState(() {
      _busy = true;
      _error = null;
    });
    final aadhaar = digitsOnly(_aadhaarCtrl.text);
    final r = await authService.signUp(
      name: _nameCtrl.text.trim(),
      phone: _phone,
      password: _passwordCtrl.text,
      craft: _occupationKey,
      aadhaarLast4: aadhaar.substring(aadhaar.length - 4),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.ok) return _enter(appState.t('account_created'));
    if (r.code == 'no_auth_server') {
      // Laptop test server: no accounts there, keep the profile on this phone only.
      await appState.saveVerifiedProfile(
        name: _nameCtrl.text.trim(),
        phone: _phone,
        aadhaarMasked: maskAadhaar(_aadhaarCtrl.text),
        occupationKey: _occupationKey,
        artisanId: '',
      );
      return _enter(appState.t('account_created'));
    }
    if (r.code == 'account_exists') _switchMode(false);
    _fail(_messageFor(r));
  }

  void _enter(String message) {
    showMessage(context, message);
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const HomeScreen()), (_) => false);
  }

  // ------------------------------------------------------------------ UI
  Widget _mobileField() => TextField(
        controller: _mobileCtrl,
        keyboardType: TextInputType.phone,
        autofillHints: const [AutofillHints.telephoneNumberNational],
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
        decoration: InputDecoration(
          labelText: appState.t('mobile_label'),
          prefixIcon: const Icon(Icons.phone_android),
          prefixText: '+91 ',
        ),
      );

  Widget _passwordField() => TextField(
        controller: _passwordCtrl,
        obscureText: !_showPassword,
        autofillHints: [_signup ? AutofillHints.newPassword : AutofillHints.password],
        inputFormatters: [LengthLimitingTextInputFormatter(64)],
        decoration: InputDecoration(
          labelText: appState.t('password_label'),
          helperText: _signup ? appState.t('password_hint') : null,
          prefixIcon: const Icon(Icons.lock_outline),
          suffixIcon: IconButton(
            tooltip: appState.t('password_show'),
            icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _showPassword = !_showPassword),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(title: Text(appState.t(_signup ? 'tab_signup' : 'tab_login')), actions: const [LanguageAction()]),
      body: AbsorbPointer(
        absorbing: _busy,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: AutofillGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, icon: const Icon(Icons.login), label: Text(appState.t('tab_login'))),
                    ButtonSegment(value: true, icon: const Icon(Icons.person_add), label: Text(appState.t('tab_signup'))),
                  ],
                  selected: {_signup},
                  onSelectionChanged: (s) => _switchMode(s.first),
                ),
                const SizedBox(height: 16),
                if (_signup) ..._signupFields() else ..._loginFields(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Text(_error!, style: TextStyle(color: Colors.red[700], fontWeight: FontWeight.bold)),
                  ),
                if (_busy) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _loginFields() => [
        Row(
          children: [
            Expanded(
              child: Text(appState.t('login_sub'),
                  style: TextStyle(fontSize: 15, color: Colors.grey[800], fontWeight: FontWeight.w600)),
            ),
            SpeakButton(appState.t('login_sub')),
          ],
        ),
        const SizedBox(height: 14),
        _mobileField(),
        const SizedBox(height: 12),
        _passwordField(),
        const SizedBox(height: 18),
        BigButton(icon: Icons.login, label: appState.t('login_btn'), onPressed: _busy ? null : _login),
        TextButton(
          onPressed: () => showMessage(context, appState.t('forgot_password_help')),
          child: Text(appState.t('forgot_password')),
        ),
      ];

  List<Widget> _signupFields() => [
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
                child: Text(appState.t('trust_sub'),
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF14532D))),
              ),
              SpeakButton(appState.t('trust_sub')),
            ],
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _nameCtrl,
          textCapitalization: TextCapitalization.words,
          autofillHints: const [AutofillHints.name],
          inputFormatters: [LengthLimitingTextInputFormatter(60)],
          decoration: InputDecoration(labelText: appState.t('name_label'), prefixIcon: const Icon(Icons.person)),
        ),
        const SizedBox(height: 12),
        _mobileField(),
        const SizedBox(height: 12),
        _passwordField(),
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
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => openPrivacyPolicy(context),
            icon: const Icon(Icons.privacy_tip_outlined),
            label: Text(appState.t('privacy_policy')),
          ),
        ),
        CheckboxListTile(
          value: _consent,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(appState.t('consent')),
          onChanged: (v) => setState(() => _consent = v ?? false),
        ),
        if (_sentOtp == null)
          BigButton(icon: Icons.sms, label: appState.t('send_otp'), color: kBlue, onPressed: _sendOtp)
        else ...[
          TextField(
            controller: _otpCtrl,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.bold),
            decoration: InputDecoration(labelText: appState.t('otp_label'), prefixIcon: const Icon(Icons.sms)),
          ),
          const SizedBox(height: 14),
          BigButton(icon: Icons.verified, label: appState.t('create_account'), onPressed: _busy ? null : _createAccount),
        ],
      ];
}
