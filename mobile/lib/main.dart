import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'screens/language_screen.dart';
import 'screens/login_screen.dart';
import 'services/auth_service.dart';
import 'services/localization_service.dart';
import 'widgets/common.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appState.init();
  await authService.init();
  authService.loginScreenBuilder = () => const LoginScreen();
  // First launch: language -> log in / sign up -> home. Later launches open home while
  // the login is valid. On the AWS server an account (Cognito session) is required;
  // the laptop test server keeps the profile on the phone only.
  final loggedIn = appState.isVerified && (authService.hasSession || !appState.usingAwsServer);
  if (!loggedIn && appState.isVerified) await appState.logout();
  final Widget start = !appState.hasChosenLanguage
      ? const LanguageScreen()
      : !loggedIn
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
          navigatorKey: authService.navigatorKey,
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
