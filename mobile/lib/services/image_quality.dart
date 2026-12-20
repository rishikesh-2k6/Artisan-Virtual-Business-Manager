
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

enum PhotoIssue { ok, dark, bright, blurry }

class PhotoQuality {
  final double brightness;
  final double sharpness;
  final PhotoIssue issue;
  const PhotoQuality(this.brightness, this.sharpness, this.issue);

  String get messageKey => switch (issue) {
        PhotoIssue.ok => 'q_ok',
        PhotoIssue.dark => 'q_dark',
        PhotoIssue.bright => 'q_bright',
        PhotoIssue.blurry => 'q_blurry',
      };
}

const double kMinBrightness = 60;
const double kMaxBrightness = 225;
const double kMinSharpness = 35;

/// Brightness (mean grey 0-255) and sharpness (variance of the Laplacian) measured on a
/// 320px copy, so it runs in well under a second on a low-end phone, fully offline.
PhotoQuality assessPhoto(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return const PhotoQuality(0, 0, PhotoIssue.ok);
  final small = img.grayscale(img.copyResize(decoded, width: 320));
  final w = small.width, h = small.height;
  final lum = List<double>.filled(w * h, 0);
  var sum = 0.0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = small.getPixel(x, y).r.toDouble();
      lum[y * w + x] = v;
      sum += v;
    }
  }
  final brightness = sum / (w * h);

  var n = 0, mean = 0.0, m2 = 0.0;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final lap = lum[i - w] + lum[i + w] + lum[i - 1] + lum[i + 1] - 4 * lum[i];
      n++;
      final d = lap - mean;
      mean += d / n;
      m2 += d * (lap - mean);
    }
  }
  final sharpness = n > 1 ? m2 / (n - 1) : 0.0;

  final issue = brightness < kMinBrightness
      ? PhotoIssue.dark
      : brightness > kMaxBrightness
          ? PhotoIssue.bright
          : sharpness < kMinSharpness
              ? PhotoIssue.blurry
              : PhotoIssue.ok;
  return PhotoQuality(brightness, sharpness, issue);
}

Future<PhotoQuality> assessPhotoAsync(Uint8List bytes) => compute(assessPhoto, bytes);
