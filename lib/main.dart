import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'core/env.dart';
import 'core/http.dart';
import 'core/theme.dart';
import 'core/util.dart';
import 'routes.dart';
import 'services/keys.dart';
import 'services/prefs.dart';
import 'services/remote.dart';
import 'services_ext/report.dart';
import 'widgets/common.dart';

/// Checks whether the device has working internet access at startup.
/// When online, the app opens on Shorts (`Routes.home`); when offline, it opens
/// directly on Offline Downloads (`Routes.offlineDownloads`).
Future<bool> _isOnline() async {
  try {
    final res = await InternetAddress.lookup('google.com')
        .timeout(const Duration(seconds: 2));
    if (res.isNotEmpty && res.first.rawAddress.isNotEmpty) return true;
  } catch (_) {}
  if (await Http.checkEntryHealth()) return true;
  return false;
}

Future<void> _restoreSession() async {
  try {
    final user = await Prefs.user;
    if (user == null || user.isEmpty || Api.apiUrl.isEmpty) return;
    final res = await Http.postJson(Api.apiUrl, {'email': user});
    if (res is Map && truthy(res['status']) && res['message'] == 'logged in') {
      RemoteService.instance.joinRoom();
      Report.collect();
    }
  } catch (_) {}
}

/// Port of app/_layout.tsx: providers (keys, remote), dark theme, the root
/// stack, and the socket connection that the RN app opened at import time.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // RN: userInterfaceStyle "dark", orientation "portrait".
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    systemNavigationBarColor: UkoColors.background,
    systemNavigationBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    statusBarIconBrightness: Brightness.light,
  ));

  final online = await _isOnline();
  if (online) {
    // KeyProvider: fetch safe keys in the background; screens await `ready`.
    KeyService.instance.loadKeys();
    // SOCKETS.connect() + RemoteProvider.
    RemoteService.instance.init();
    _restoreSession();
  }

  runApp(UkoApp(initialRoute: online ? Routes.home : Routes.offlineDownloads));
}

class UkoApp extends StatelessWidget {
  const UkoApp({super.key, this.initialRoute = Routes.home});

  final String initialRoute;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<KeyService>.value(value: KeyService.instance),
        ChangeNotifierProvider<RemoteService>.value(
            value: RemoteService.instance),
      ],
      child: MaterialApp(
        title: 'UKO',
        scaffoldMessengerKey: rootScaffoldMessengerKey,
        debugShowCheckedModeBanner: false,
        theme: buildUkoTheme(),
        darkTheme: buildUkoTheme(),
        themeMode: ThemeMode.dark,
        initialRoute: initialRoute,
        onGenerateRoute: onGenerateRoute,
      ),
    );
  }
}
