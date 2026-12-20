import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'localization_service.dart';

/// Result of a sign-up or login call.
class AuthResult {
  final bool ok;
  final String? error;
  final String? code;
  const AuthResult.success() : ok = true, error = null, code = null;
  const AuthResult.failure(this.error, [this.code]) : ok = false;
}

/// Artisan login session (Amazon Cognito, through the SAHAJ API).
///
/// - Tokens live in Android encrypted storage (Keystore), never in plain prefs.
/// - The 1-hour ID token is refreshed with the 30-day refresh token when needed.
/// - When the session can no longer be refreshed (expired, or blocked by an admin)
///   the artisan is signed out and sent back to the login screen.
/// - Laptop server mode (no /auth routes): the profile is kept on the phone only and
///   requests carry the x-artisan-phone header, as before.
class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  static const _storage = FlutterSecureStorage();
  static const _kId = 'sahaj_id_token';
  static const _kRefresh = 'sahaj_refresh_token';
  static const _kExpiry = 'sahaj_id_expiry';

  /// Lets the service open the login screen from anywhere when a session ends.
  final navigatorKey = GlobalKey<NavigatorState>();
  Widget Function()? loginScreenBuilder;

  String? _idToken;
  String? _refreshToken;
  DateTime _expiry = DateTime.fromMillisecondsSinceEpoch(0);
  Future<String?>? _refreshing;

  bool get hasSession => (_refreshToken ?? '').isNotEmpty;

  String get _base => appState.apiBaseUrl.replaceAll(RegExp(r'/+$'), '');

  Future<void> init() async {
    try {
      _idToken = await _storage.read(key: _kId);
      _refreshToken = await _storage.read(key: _kRefresh);
      final exp = int.tryParse(await _storage.read(key: _kExpiry) ?? '');
      if (exp != null) _expiry = DateTime.fromMillisecondsSinceEpoch(exp);
    } catch (_) {
      // Keystore reset (e.g. after a backup restore): start signed out.
      await _clearTokens();
    }
  }

  Future<void> _saveTokens(Map<String, dynamic> data) async {
    _idToken = data['idToken'] as String?;
    final refresh = data['refreshToken'] as String?;
    if (refresh != null && refresh.isNotEmpty) _refreshToken = refresh;
    final seconds = (data['expiresIn'] as num?)?.toInt() ?? 3600;
    _expiry = DateTime.now().add(Duration(seconds: seconds));
    await _storage.write(key: _kId, value: _idToken);
    await _storage.write(key: _kRefresh, value: _refreshToken);
    await _storage.write(key: _kExpiry, value: _expiry.millisecondsSinceEpoch.toString());
  }

  Future<void> _clearTokens() async {
    _idToken = null;
    _refreshToken = null;
    _expiry = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await _storage.deleteAll();
    } catch (_) {}
  }

  Future<AuthResult> _post(String path, Map<String, dynamic> body) async {
    try {
      final res = await http
          .post(Uri.parse('$_base$path'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      Map<String, dynamic> data = {};
      try {
        data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      } catch (_) {}
      if (res.statusCode == 404) return const AuthResult.failure(null, 'no_auth_server');
      if (res.statusCode != 200 && res.statusCode != 201) {
        return AuthResult.failure(data['error']?.toString(), data['code']?.toString());
      }
      await _saveTokens(data);
      final p = data['profile'];
      if (p is Map<String, dynamic>) await appState.saveServerProfile(p);
      return const AuthResult.success();
    } catch (_) {
      return const AuthResult.failure(null, 'offline');
    }
  }

  Future<AuthResult> signUp({
    required String name,
    required String phone,
    required String password,
    required String craft,
    required String aadhaarLast4,
  }) =>
      _post('/auth/signup', {
        'name': name,
        'phone': phone,
        'password': password,
        'craft': craft,
        'aadhaarLast4': aadhaarLast4,
        'language': appState.language.code,
      });

  Future<AuthResult> logIn({required String phone, required String password}) =>
      _post('/auth/login', {'phone': phone, 'password': password});

  /// A valid ID token, refreshed if it expires within 2 minutes. Null when signed out.
  Future<String?> idToken() async {
    if (!hasSession) return null;
    if (_idToken != null && DateTime.now().isBefore(_expiry.subtract(const Duration(minutes: 2)))) {
      return _idToken;
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String?> _refresh() async {
    try {
      final res = await http
          .post(Uri.parse('$_base/auth/refresh'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'refreshToken': _refreshToken}))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        await _saveTokens(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
        return _idToken;
      }
      if (res.statusCode == 401) await sessionExpired();
    } catch (_) {
      // Offline: keep the session; the request will fail and can be retried.
    }
    return null;
  }

  /// Called when the server says the login is no longer valid.
  Future<void> sessionExpired() async {
    if (!hasSession) return;
    await signOut();
    final nav = navigatorKey.currentState;
    final builder = loginScreenBuilder;
    if (nav != null && builder != null) {
      nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => builder()), (_) => false);
    }
  }

  Future<void> signOut() async {
    await _clearTokens();
    await appState.logout();
  }
}

final AuthService authService = AuthService.instance;
