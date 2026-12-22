import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';

import 'api.dart';
import 'pages/home.dart';
import 'pages/meeting.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();
  // Bật cây trợ năng trên web để trình đọc màn hình dùng được ngay.
  if (kIsWeb) WidgetsBinding.instance.ensureSemantics();
  await api.init();
  runApp(MaterialApp.router(
    title: 'K24 Meet',
    debugShowCheckedModeBanner: false,
    theme: lightTheme,
    routerConfig: GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const HomePage()),
      GoRoute(
        path: '/:code',
        builder: (_, s) => MeetingPage(key: ValueKey(s.pathParameters['code']), code: s.pathParameters['code']!),
      ),
    ], errorBuilder: (_, _) => const HomePage()),
  ));
}
