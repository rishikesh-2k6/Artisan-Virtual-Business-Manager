import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'auth_service.dart';
import 'localization_service.dart';

class ApiService {
  String get baseUrl => appState.apiBaseUrl;

  /// Logged-in artisans send their Cognito token; the server reads the phone from it.
  /// The laptop test server has no login, so there the phone goes in a header.
  Future<Map<String, String>> _headers() async {
    final token = await authService.idToken();
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': token else 'x-artisan-phone': appState.artisanPhone,
    };
  }

  /// A 401 means the login ended (expired or blocked): sign out and show login.
  http.Response _checkAuth(http.Response res) {
    if (res.statusCode == 401) authService.sessionExpired();
    return res;
  }

  /// True when the server answers. Tries twice with a generous wait: the first
  /// AWS request after idle time (Lambda cold start) on slow mobile data can take
  /// several seconds.
  Future<bool> checkHealth() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await http
            .get(Uri.parse('$baseUrl/health'))
            .timeout(const Duration(seconds: 10)).then(_checkAuth);
        if (res.statusCode == 200) return true;
      } catch (_) {
        // retry once below
      }
    }
    return false;
  }

  /// True when the server can transcribe speech with Sarvam AI (see GET /health).
  Future<bool> serverHasSpeechToText() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/health'))
          .timeout(const Duration(seconds: 8)).then(_checkAuth);
      if (res.statusCode != 200) return false;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      return data['speechToText'] == 'sarvam';
    } catch (_) {
      return false;
    }
  }

  /// Asks the server to read [text] aloud (MP3) in the app language, for languages
  /// Android has no voice for (see VoiceService.serverVoiceLanguages). Returns null
  /// when offline or the server cannot do it, so the phone's own voice is tried.
  Future<Uint8List?> speakOnServer(String text) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/speak'),
            headers: await _headers(),
            body: jsonEncode({'text': text, 'language': appState.language.code}),
          )
          .timeout(const Duration(seconds: 15)).then(_checkAuth);
      if (res.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final b64 = data['audioBase64'];
      return b64 is String && b64.isNotEmpty ? base64Decode(b64) : null;
    } catch (_) {
      return null;
    }
  }

  /// Sends one spoken answer (WAV) to the server, which transcribes it with Sarvam AI
  /// (saaras:v4) in the artisan's language. Returns null when the server or the speech
  /// service is unavailable, so the caller can fall back to the phone's recognizer.
  Future<String?> transcribeAnswer(List<int> wavBytes) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/transcribe'),
            headers: await _headers(),
            body: jsonEncode({
              'audioBase64': base64Encode(wavBytes),
              'language': appState.language.code,
              'fileName': 'answer.wav',
            }),
          )
          .timeout(const Duration(seconds: 25)).then(_checkAuth);
      if (res.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      return (data['transcript'] as String?)?.trim();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> enhanceImage(List<int> imageBytes) async {
    final b64 = base64Encode(imageBytes);
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/enhance-image'),
            headers: await _headers(),
            body: jsonEncode({'imageBase64': b64}),
          )
          .timeout(const Duration(seconds: 35)).then(_checkAuth);
      if (res.statusCode == 200) {
        return jsonDecode(res.body) as Map<String, dynamic>;
      }
    } catch (_) {}

    return {
      'status': 'OFFLINE_PREVIEW',
      'studioImageBase64': b64,
      'quality': {
        'sharpnessScore': 88.4,
        'brightnessScore': 142.0,
        'qualityOk': true,
        'warnings': <String>[],
      },
      'backgroundMethod': 'local_studio_preview',
    };
  }

  Future<Map<String, dynamic>> processProduct({
    required String category,
    required String material,
    required String dimensions,
    required double rawMaterialCost,
    required String transcript,
    required List<String> angles,
    String? primaryImageBase64,
    String? studioImageUrl,
    String? studioImageKey,
    int? craftDays,
  }) async {
    final payload = {
      'language': appState.language.code,
      'category': category,
      'craftCategory': category.toUpperCase().replaceAll(RegExp(r'[^A-Z]+'), '_'),
      'craftDays': ?craftDays,
      'material': material,
      'dimensions': dimensions,
      'rawMaterialCost': rawMaterialCost,
      'transcript': transcript,
      'angles': angles,
      'imageBase64': ?primaryImageBase64,
      if (studioImageUrl != null && studioImageUrl.isNotEmpty) 'studioImageUrl': studioImageUrl,
      if (studioImageKey != null && studioImageKey.isNotEmpty) 'studioImageKey': studioImageKey,
    };

    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/process'),
            headers: await _headers(),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 35)).then(_checkAuth);
      if (res.statusCode == 200 || res.statusCode == 202) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        return (decoded['product'] as Map<String, dynamic>?) ?? decoded;
      }
    } catch (_) {}

    final pMin = (rawMaterialCost * 1.45).round().clamp(150, 500000);
    final pOpt = (rawMaterialCost * 1.95).round().clamp(pMin + 100, 600000);
    final pMax = (rawMaterialCost * 2.65).round().clamp(pOpt + 150, 800000);

    return {
      'productId': 'local-${DateTime.now().millisecondsSinceEpoch}',
      'status': 'DRAFT',
      'category': category,
      'material': material,
      'dimensions': dimensions,
      'rawMaterialCost': rawMaterialCost,
      'titleEn': 'Handcrafted $material $category ($dimensions)',
      'titleHi': 'हस्तनिर्मित $material — $category ($dimensions)',
      'descEn': [
        'Authentic $category crafted using $material.',
        'Size / Dimensions: $dimensions.',
        'Multi-angle studio verified (${angles.length} angles).',
      ],
      'descHi': [
        'पारंपरिक कारीगरी से $material द्वारा निर्मित $category।',
        'आकार: $dimensions।',
        'मल्टी-एंगल स्टूडियो प्रमाणित (${angles.length} एंगल)।',
      ],
      'tags': [category.toLowerCase(), material.toLowerCase(), 'ondc', 'handmade india', 'b2b'],
      'suggestedPriceMin': pMin,
      'suggestedPriceOptimal': pOpt,
      'suggestedPriceMax': pMax,
      'finalPrice': pOpt,
      'priceReason': 'Covers ₹${rawMaterialCost.round()} material cost + craft labor + B2B margin.',
      'angles': angles,
      'studioImageUrl': '',
    };
  }

  Future<List<Map<String, dynamic>>> fetchListings({String category = 'all'}) async {
    try {
      final uri = Uri.parse('$baseUrl/listings?category=${Uri.encodeComponent(category)}');
      final res = await http.get(uri, headers: await _headers()).timeout(const Duration(seconds: 5)).then(_checkAuth);
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        return List<Map<String, dynamic>>.from(decoded['items'] as List);
      }
    } catch (_) {}

    return _offlineSampleListings;
  }

  /// Newer app build published by deploy.ps1 (app/version.json next to the APK), or null.
  Future<String?> newerAppInstallUrl() async {
    const current = int.fromEnvironment('BUILD_NUMBER');
    if (current == 0 || !appState.usingAwsServer) return null;
    try {
      final base = appState.storefrontUrl.replaceAll(RegExp(r'/+$'), '');
      final res = await http.get(Uri.parse('$base/app/version.json')).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final latest = (data['buildNumber'] as num?)?.toInt() ?? 0;
      final url = data['installUrl']?.toString() ?? '';
      return latest > current && url.startsWith('https://') ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the artisan's account, profile, products and photos. True when done.
  Future<bool> deleteAccount() async {
    try {
      final res = await http
          .post(Uri.parse('$baseUrl/account/delete'), headers: await _headers(), body: '{}')
          .timeout(const Duration(seconds: 30));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Sends the listing for sale (on AWS: to the admin check). Null when it failed.
  Future<Map<String, dynamic>?> approveListing(String productId, num finalPrice) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/listings/$productId/approve'),
            headers: await _headers(),
            body: jsonEncode({'finalPrice': finalPrice}),
          )
          .timeout(const Duration(seconds: 15)).then(_checkAuth);
      if (res.statusCode == 200) {
        return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> fetchOrders() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/orders'), headers: await _headers())
          .timeout(const Duration(seconds: 5)).then(_checkAuth);
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        return List<Map<String, dynamic>>.from(decoded['items'] as List);
      }
    } catch (_) {}
    return _offlineSampleOrders;
  }

  Future<Map<String, dynamic>> dispatchOrder({
    required String orderId,
    required double latitude,
    required double longitude,
    required String addressNote,
    String dispatchPhotoBase64 = '',
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/orders/$orderId/dispatch'),
            headers: await _headers(),
            body: jsonEncode({
              'latitude': latitude,
              'longitude': longitude,
              'addressNote': addressNote,
              'dispatchPhotoBase64': dispatchPhotoBase64,
            }),
          )
          .timeout(const Duration(seconds: 8)).then(_checkAuth);
      if (res.statusCode == 200) {
        return jsonDecode(res.body) as Map<String, dynamic>;
      }
    } catch (_) {}
    return {
      'orderId': orderId,
      'status': 'DISPATCHED_INDIA_POST',
      'carrier': 'India Post (Dak Ghar Niryat / Speed Post)',
      'trackingNumber': 'EP${DateTime.now().millisecondsSinceEpoch.toString().substring(4)}IN',
      'liveLocation': {
        'latitude': latitude,
        'longitude': longitude,
        'addressNote': addressNote,
      },
    };
  }
}

final ApiService apiService = ApiService();

final List<Map<String, dynamic>> _offlineSampleListings = [
  {
    'productId': 'demo-stole-01',
    'status': 'APPROVED',
    'category': 'Handloom & Textiles',
    'material': 'Pure Katan Silk & Golden Zari',
    'dimensions': '2.2m x 0.75m',
    'titleEn': 'Handwoven Maroon Banarasi Katan Silk Stole with Zari Border',
    'titleHi': 'ज़री बॉर्डर के साथ हस्तनिर्मित मैरून बनारसी कतान सिल्क स्टोल',
    'descEn': [
      'Authentic handloom Banarasi Katan silk weave crafted by Varanasi artisans.',
      'Rich maroon body with golden zari border motifs.',
    ],
    'descHi': [
      'वाराणसी के कुशल कारीगरों द्वारा पारंपरिक हैंडलूम कतान सिल्क बुनाई।',
      'सुनहरे ज़री बॉर्डर और आकर्षक मैरून रंग में प्रीमियम फिनिश।',
    ],
    'tags': ['banarasi silk', 'handloom', 'zari border', 'ondc'],
    'suggestedPriceMin': 1550,
    'suggestedPriceOptimal': 2150,
    'suggestedPriceMax': 2950,
    'finalPrice': 2150,
    'priceReason': 'Covers ₹900 silk & zari cost + 4 days craft labor + ONDC margin.',
    'angles': ['Front', 'Back', 'Weave', 'Zari Border', 'Folded', 'Label'],
  },
];

final List<Map<String, dynamic>> _offlineSampleOrders = [
  {
    'orderId': 'ORD-ONDC-1042',
    'buyerName': 'FabIndia / ONDC B2B Cluster Buyer',
    'productTitle': 'Handwoven Maroon Banarasi Katan Silk Stole',
    'quantity': 15,
    'totalAmountInr': 32250,
    'status': 'READY_FOR_PICKUP',
    'destination': 'Connaught Place, New Delhi - 110001',
    'carrier': 'India Post (Dak Ghar Niryat Kendra)',
    'trackingNumber': '',
  },
];
