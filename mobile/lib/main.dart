import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'screens/language_screen.dart';
import 'screens/login_screen.dart';
import 'services/localization_service.dart';
import 'widgets/common.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appState.init();
  // One-time flow: language -> verification -> home. Later launches open home directly.
  final Widget start = !appState.hasChosenLanguage
      ? const LanguageScreen()
      : !appState.isVerified
          ? const LoginScreen()
          : const HomeScreen();
  runApp(ArtisanVbmApp(start: start));
}

class ArtisanVbmApp extends StatelessWidget {
  final Widget start;
  const ArtisanVbmApp({super.key, required this.start});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: appState.t('app_title'),
          theme: buildAppTheme(),
          builder: (context, child) => AppScope(
            child: Directionality(textDirection: appState.textDirection, child: child!),
          ),
          home: start,
        );
      },
    );
  }
}
