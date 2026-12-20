import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

/// One of the 22 Scheduled Indian Languages + English (Bhashini language codes).
class AppLanguage {
  final String code;
  final String englishName;
  final String nativeName;

  /// Device speech locales to try, best first (for speech-to-text and text-to-speech).
  /// Languages without an Android voice fall back to the closest widely installed one.
  final List<String> speechLocales;
  final bool rtl;

  const AppLanguage({
    required this.code,
    required this.englishName,
    required this.nativeName,
    required this.speechLocales,
    this.rtl = false,
  });
}

const List<AppLanguage> kSupportedLanguages = [
  AppLanguage(code: 'en', englishName: 'English', nativeName: 'English', speechLocales: ['en-IN', 'en-US']),
  AppLanguage(code: 'hi', englishName: 'Hindi', nativeName: 'हिन्दी', speechLocales: ['hi-IN']),
  AppLanguage(code: 'bn', englishName: 'Bengali', nativeName: 'বাংলা', speechLocales: ['bn-IN', 'bn-BD']),
  AppLanguage(code: 'te', englishName: 'Telugu', nativeName: 'తెలుగు', speechLocales: ['te-IN']),
  AppLanguage(code: 'mr', englishName: 'Marathi', nativeName: 'मराठी', speechLocales: ['mr-IN']),
  AppLanguage(code: 'ta', englishName: 'Tamil', nativeName: 'தமிழ்', speechLocales: ['ta-IN']),
  AppLanguage(code: 'ur', englishName: 'Urdu', nativeName: 'اردو', speechLocales: ['ur-IN', 'ur-PK'], rtl: true),
  AppLanguage(code: 'gu', englishName: 'Gujarati', nativeName: 'ગુજરાતી', speechLocales: ['gu-IN']),
  AppLanguage(code: 'kn', englishName: 'Kannada', nativeName: 'ಕನ್ನಡ', speechLocales: ['kn-IN']),
  AppLanguage(code: 'or', englishName: 'Odia', nativeName: 'ଓଡ଼ିଆ', speechLocales: ['or-IN']),
  AppLanguage(code: 'ml', englishName: 'Malayalam', nativeName: 'മലയാളം', speechLocales: ['ml-IN']),
  AppLanguage(code: 'pa', englishName: 'Punjabi', nativeName: 'ਪੰਜਾਬੀ', speechLocales: ['pa-IN', 'pa-Guru-IN']),
  AppLanguage(code: 'as', englishName: 'Assamese', nativeName: 'অসমীয়া', speechLocales: ['as-IN', 'bn-IN']),
  AppLanguage(code: 'mai', englishName: 'Maithili', nativeName: 'मैथिली', speechLocales: ['mai-IN', 'hi-IN']),
  AppLanguage(code: 'sat', englishName: 'Santali', nativeName: 'ᱥᱟᱱᱛᱟᱲᱤ', speechLocales: ['sat-IN', 'hi-IN']),
  AppLanguage(code: 'ks', englishName: 'Kashmiri', nativeName: 'کٲشُر', speechLocales: ['ks-IN', 'ur-IN'], rtl: true),
  AppLanguage(code: 'ne', englishName: 'Nepali', nativeName: 'नेपाली', speechLocales: ['ne-NP', 'ne-IN', 'hi-IN']),
  AppLanguage(code: 'kok', englishName: 'Konkani', nativeName: 'कोंकणी', speechLocales: ['kok-IN', 'mr-IN']),
  AppLanguage(code: 'sd', englishName: 'Sindhi', nativeName: 'سنڌي', speechLocales: ['sd-IN', 'ur-IN'], rtl: true),
  AppLanguage(code: 'doi', englishName: 'Dogri', nativeName: 'डोगरी', speechLocales: ['doi-IN', 'hi-IN']),
  AppLanguage(code: 'mni', englishName: 'Manipuri', nativeName: 'ꯃꯩꯇꯩꯂꯣꯟ', speechLocales: ['mni-IN', 'bn-IN']),
  AppLanguage(code: 'brx', englishName: 'Bodo', nativeName: 'बड़ो', speechLocales: ['brx-IN', 'hi-IN']),
  AppLanguage(code: 'sa', englishName: 'Sanskrit', nativeName: 'संस्कृतम्', speechLocales: ['sa-IN', 'hi-IN']),
];

AppLanguage languageByCode(String code) =>
    kSupportedLanguages.firstWhere((l) => l.code == code, orElse: () => kSupportedLanguages[1]);

/// Canonical product categories. The English name is what the backend stores;
/// the key is what the UI shows in the artisan's language.
class CraftCategory {
  final String id;
  final String backendName;
  final String labelKey;
  final IconData icon;
  const CraftCategory(this.id, this.backendName, this.labelKey, this.icon);
}

const List<CraftCategory> kCategories = [
  CraftCategory('textiles', 'Handloom & Textiles', 'cat_textiles', Icons.checkroom),
  CraftCategory('pottery', 'Pottery & Terracotta', 'cat_pottery', Icons.emoji_food_beverage),
  CraftCategory('wood', 'Woodcraft', 'cat_wood', Icons.chair),
  CraftCategory('bamboo', 'Bamboo & Cane', 'cat_bamboo', Icons.grass),
  CraftCategory('jewelry', 'Jewelry & Metalcraft', 'cat_jewelry', Icons.diamond),
  CraftCategory('painting', 'Paintings & Folk Art', 'cat_painting', Icons.palette),
];

/// Localized label for a category name coming back from the backend.
String categoryLabel(String? backendName) {
  final name = (backendName ?? '').toLowerCase();
  for (final c in kCategories) {
    if (c.backendName.toLowerCase() == name || name.contains(c.id)) return appState.t(c.labelKey);
  }
  return backendName ?? '';
}

/// Global app state: language, verified artisan profile (one-time login), server URL.
/// Persisted with SharedPreferences so the artisan picks a language and logs in only once.
class AppState extends ChangeNotifier {
  static const _kLang = 'lang';
  static const _kApi = 'api_base_url';
  static const _kProfile = 'artisan_profile';

  SharedPreferences? _prefs;
  AppLanguage _language = kSupportedLanguages[1];
  String _apiBaseUrl = const String.fromEnvironment('API_BASE_URL', defaultValue: 'http://10.0.2.2:8000');
  Map<String, dynamic>? _profile;
  Map<String, String> _strings = {};
  Map<String, String> _english = {};
  bool _hasChosenLanguage = false;

  AppLanguage get language => _language;
  String get apiBaseUrl => _apiBaseUrl;

  static const _builtInApi = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://10.0.2.2:8000');
  static const _builtInStorefront = String.fromEnvironment('STOREFRONT_URL');

  /// The buyer shop page to share. AWS builds get the CloudFront storefront baked
  /// in; if the server address was changed (e.g. to the laptop server), use that
  /// server's own /storefront-ui page instead.
  String get storefrontUrl =>
      usingAwsServer ? _builtInStorefront : '${_apiBaseUrl.replaceAll(RegExp(r'/+$'), '')}/storefront-ui';

  /// True when talking to the AWS stack this APK was built for. There, buyers only
  /// see listings an admin has verified; the laptop server has no review step.
  bool get usingAwsServer =>
      _builtInStorefront.isNotEmpty &&
      _apiBaseUrl.replaceAll(RegExp(r'/+$'), '') == _builtInApi.replaceAll(RegExp(r'/+$'), '');
  bool get isVerified => _profile != null;
  bool get hasChosenLanguage => _hasChosenLanguage;
  String get artisanName => (_profile?['name'] ?? '').toString();
  String get artisanPhone => (_profile?['phone'] ?? '+919876543210').toString();
  String get artisanId => (_profile?['artisanId'] ?? '').toString();
  String get aadhaarMasked => (_profile?['aadhaarMasked'] ?? '').toString();
  String get occupationKey => (_profile?['occupationKey'] ?? 'occ_weaver').toString();
  TextDirection get textDirection => _language.rtl ? TextDirection.rtl : TextDirection.ltr;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    _english = await _loadStrings('en');
    final savedLang = _prefs!.getString(_kLang);
    if (savedLang != null) {
      _hasChosenLanguage = true;
      _language = languageByCode(savedLang);
    }
    _apiBaseUrl = _prefs!.getString(_kApi) ?? _apiBaseUrl;
    final rawProfile = _prefs!.getString(_kProfile);
    if (rawProfile != null) _profile = jsonDecode(rawProfile) as Map<String, dynamic>;
    _strings = await _loadStrings(_language.code);
  }

  Future<Map<String, String>> _loadStrings(String code) async {
    try {
      final raw = await rootBundle.loadString('assets/i18n/$code.json');
      return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }

  Future<void> setLanguage(AppLanguage lang) async {
    _language = lang;
    _hasChosenLanguage = true;
    _strings = await _loadStrings(lang.code);
    await _prefs?.setString(_kLang, lang.code);
    notifyListeners();
  }

  Future<void> setApiBaseUrl(String url) async {
    _apiBaseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    await _prefs?.setString(_kApi, _apiBaseUrl);
    notifyListeners();
  }

  Future<void> saveVerifiedProfile({
    required String name,
    required String phone,
    required String aadhaarMasked,
    required String occupationKey,
    required String artisanId,
  }) async {
    _profile = {
      'name': name,
      'phone': phone,
      'aadhaarMasked': aadhaarMasked,
      'occupationKey': occupationKey,
      'artisanId': artisanId,
      'verifiedAt': DateTime.now().toIso8601String(),
    };
    await _prefs?.setString(_kProfile, jsonEncode(_profile));
    notifyListeners();
  }

  /// Profile returned by the server after sign-up or login (see backend artisan_auth.py).
  Future<void> saveServerProfile(Map<String, dynamic> p) async {
    final last4 = (p['aadhaarLast4'] ?? '').toString();
    _profile = {
      'name': (p['name'] ?? '').toString(),
      'phone': (p['phone'] ?? '').toString(),
      'aadhaarMasked': last4.isEmpty ? '' : 'XXXX XXXX $last4',
      'occupationKey': (p['craft'] ?? 'occ_weaver').toString(),
      'artisanId': '',
      'verifiedAt': (p['createdAt'] ?? DateTime.now().toIso8601String()).toString(),
      'serverAccount': true,
    };
    await _prefs?.setString(_kProfile, jsonEncode(_profile));
    notifyListeners();
  }

  /// True when this profile came from a server account (not the laptop test mode).
  bool get hasServerAccount => _profile?['serverAccount'] == true;

  Future<void> logout() async {
    _profile = null;
    await _prefs?.remove(_kProfile);
    notifyListeners();
  }

  /// Localized string with {placeholder} substitution. Falls back to English, then the key.
  String t(String key, [Map<String, Object?> params = const {}]) {
    var s = _strings[key] ?? _english[key] ?? key;
    params.forEach((k, v) => s = s.replaceAll('{$k}', '${v ?? ''}'));
    return s;
  }
}

final AppState appState = AppState();
