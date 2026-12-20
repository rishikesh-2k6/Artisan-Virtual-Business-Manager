import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:artisan_vbm/main.dart';
import 'package:artisan_vbm/screens/language_screen.dart';
import 'package:artisan_vbm/services/aadhaar.dart';
import 'package:artisan_vbm/services/image_quality.dart';
import 'package:artisan_vbm/services/localization_service.dart';
import 'package:artisan_vbm/services/voice_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _jpg(img.Image im) => Uint8List.fromList(img.encodeJpg(im, quality: 92));

img.Image _checkerboard(int value) {
  final im = img.Image(width: 640, height: 480);
  for (var y = 0; y < 480; y++) {
    for (var x = 0; x < 640; x++) {
      final on = ((x ~/ 20) + (y ~/ 20)).isEven;
      final v = on ? value : (value * 0.4).round();
      im.setPixelRgb(x, y, v, v, v);
    }
  }
  return im;
}

void main() {
  group('Aadhaar', () {
    test('accepts a Verhoeff-valid number and rejects typos', () {
      // 234123412346 is the commonly used Verhoeff-valid sample number.
      expect(isValidAadhaar('2341 2341 2346'), isTrue);
      expect(isValidAadhaar('234123412347'), isFalse); // wrong check digit
      expect(isValidAadhaar('134123412346'), isFalse); // cannot start with 1
      expect(isValidAadhaar('23412341234'), isFalse); // 11 digits
      expect(maskAadhaar('234123412346'), 'XXXX XXXX 2346');
    });

    test('mobile numbers', () {
      expect(isValidIndianMobile('9876543210'), isTrue);
      expect(isValidIndianMobile('+91 98765 43210'), isTrue);
      expect(isValidIndianMobile('5876543210'), isFalse);
      expect(isValidIndianMobile('98765'), isFalse);
    });
  });

  test('spoken numbers in Indian scripts', () {
    expect(parseSpokenNumber('लगभग ९०० रुपये'), 900);
    expect(parseSpokenNumber('௫௦௦ ரூபாய்'), 500);
    expect(parseSpokenNumber('around 1,250 rupees'), 1250);
    expect(parseSpokenNumber('4 days'), 4);
    expect(parseSpokenNumber('चार दिन'), isNull);
  });

  group('photo quality', () {
    test('sharp, well-lit photo passes', () {
      expect(assessPhoto(_jpg(_checkerboard(200))).issue, PhotoIssue.ok);
    });
    test('dark photo is flagged', () {
      expect(assessPhoto(_jpg(_checkerboard(50))).issue, PhotoIssue.dark);
    });
    test('blurry photo is flagged', () {
      final blurred = img.gaussianBlur(_checkerboard(200), radius: 12);
      expect(assessPhoto(_jpg(blurred)).issue, PhotoIssue.blurry);
    });
  });

  test('every language file has exactly the English keys', () {
    final en = (jsonDecode(File('assets/i18n/en.json').readAsStringSync()) as Map).keys.toSet();
    for (final lang in kSupportedLanguages) {
      final f = File('assets/i18n/${lang.code}.json');
      expect(f.existsSync(), isTrue, reason: 'missing ${f.path}');
      final map = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      expect(map.keys.toSet().difference(en), isEmpty, reason: '${lang.code}: extra keys');
      expect(en.difference(map.keys.toSet()), isEmpty, reason: '${lang.code}: missing keys');
      for (final e in map.entries) {
        final placeholders = RegExp(r'\{\w+\}').allMatches(e.value as String).map((m) => m[0]).toSet();
        final enValue = jsonDecode(File('assets/i18n/en.json').readAsStringSync())[e.key] as String;
        final enPlaceholders = RegExp(r'\{\w+\}').allMatches(enValue).map((m) => m[0]).toSet();
        expect(placeholders, enPlaceholders, reason: '${lang.code}.${e.key} placeholders');
      }
    }
  });

  testWidgets('first launch shows the 23-language picker', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(appState.init);
    await tester.pumpWidget(const ArtisanVbmApp(start: LanguageScreen()));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsWidgets);
    expect(find.text('हिन्दी'), findsWidgets);
  });
}
