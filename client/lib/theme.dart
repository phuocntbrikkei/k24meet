import 'package:flutter/material.dart';

const brand = Color(0xFF0F766E);
const danger = Color(0xFFDC3B32);
const roomBg = Color(0xFF14171A);
const roomSurface = Color(0xFF23282D);

ThemeData _theme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: brand, brightness: b, primary: b == Brightness.light ? brand : null);
  const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12)));
  const pad = EdgeInsets.symmetric(horizontal: 20, vertical: 16);
  return ThemeData(
    colorScheme: b == Brightness.dark ? scheme.copyWith(surface: roomSurface) : scheme.copyWith(surface: Colors.white),
    scaffoldBackgroundColor: b == Brightness.dark ? roomBg : Colors.white,
    fontFamily: 'BeVietnamPro',
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: shape, padding: pad)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: shape, padding: pad)),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating, width: 420),
  );
}

final lightTheme = _theme(Brightness.light);
final darkTheme = _theme(Brightness.dark);

void toast(BuildContext context, String message) {
  final width = MediaQuery.sizeOf(context).width;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), width: width < 460 ? width - 32 : 420));
}
