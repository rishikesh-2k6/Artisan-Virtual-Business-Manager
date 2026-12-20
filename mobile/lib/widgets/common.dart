import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../screens/language_screen.dart';
import '../services/localization_service.dart';
import '../services/voice_service.dart';

const kBrown = Color(0xFF92400E);
const kAmber = Color(0xFFB45309);
const kGreen = Color(0xFF15803D);
const kBlue = Color(0xFF1D4ED8);
const kRust = Color(0xFF7C2D12);
const kCream = Color(0xFFFAF7F2);
const kBorder = Color(0xFFE5DDD0);

ThemeData buildAppTheme() => ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: kBrown),
      scaffoldBackgroundColor: kCream,
      appBarTheme: const AppBarTheme(backgroundColor: kBrown, foregroundColor: Colors.white),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );

/// Speaker icon that reads [text] aloud in the chosen language (for artisans who cannot read).
class SpeakButton extends StatelessWidget {
  final String text;
  final Color? color;
  final double size;
  const SpeakButton(this.text, {super.key, this.color, this.size = 26});

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: appState.t('listen'),
        icon: Icon(Icons.volume_up_rounded, color: color ?? kBrown, size: size),
        onPressed: () => voiceService.speak(text),
      );
}

/// Large, high-contrast primary button used for every main action.
class BigButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color color;
  final bool busy;
  const BigButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color = kGreen,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 60,
        width: double.infinity,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: color,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          icon: busy
              ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5))
              : Icon(icon, size: 28),
          label: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          onPressed: busy ? null : onPressed,
        ),
      );
}

/// App bar action that shows the current language and opens the picker.
class LanguageAction extends StatelessWidget {
  const LanguageAction({super.key});

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context); // redraw with the new language name after switching
    return TextButton.icon(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LanguageScreen(popOnSelect: true)),
        ),
        icon: const Icon(Icons.translate, color: Colors.white),
        label: Text(appState.language.nativeName, style: const TextStyle(color: Colors.white)),
      );
  }
}

void showMessage(BuildContext context, String text, {bool speak = true, Color? color}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text, style: const TextStyle(fontSize: 16)), backgroundColor: color));
  if (speak) voiceService.speak(text);
}

/// Placed above the Navigator; screens call [AppScope.watch] in build() so every open
/// screen redraws in the new language the moment the artisan switches it.
class AppScope extends InheritedNotifier<AppState> {
  AppScope({super.key, required super.child}) : super(notifier: appState);

  static AppState watch(BuildContext context) {
    context.dependOnInheritedWidgetOfExactType<AppScope>();
    return appState;
  }
}


/// Opens the privacy policy published next to the storefront (storefront/privacy.html).
Future<void> openPrivacyPolicy(BuildContext context) async {
  final base = appState.storefrontUrl.replaceAll(RegExp(r'/storefront-ui$'), '').replaceAll(RegExp(r'/+$'), '');
  final ok = await launchUrl(Uri.parse('$base/privacy.html'), mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) showMessage(context, appState.t('auth_offline'), color: Colors.red[700]);
}
