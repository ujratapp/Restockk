import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'home.dart';
import 'login_page.dart';
import 'prefs.dart';
import 'updater.dart';

/// Lets the update check show its message on top of any screen.
final appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
  await Prefs.load();
  runApp(const WrapStockApp());
  cleanupOldUpdateFiles();
  // Every time WrapStock opens: look for a newer version (after the first screen is up).
  Future.delayed(const Duration(seconds: 3), () {
    final ctx = appNavigatorKey.currentState?.overlay?.context;
    if (ctx != null) checkForUpdate(() => appNavigatorKey.currentState!.overlay!.context);
  });
}

class WrapStockApp extends StatelessWidget {
  const WrapStockApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: restockkTheme(),
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(top: false, left: false, right: false, child: child!),
      ),
      home: StreamBuilder<AuthState>(
        stream: supabase.auth.onAuthStateChange,
        builder: (context, _) {
          final session = supabase.auth.currentSession;
          return session == null ? const LoginPage() : HomeGate(key: ValueKey(session.user.id));
        },
      ),
    );
  }
}


// ---------------- look: clean modern (Airbnb style) ----------------
const kCoral = Color(0xFFFF385C);
const kInk = Color(0xFF222222);
const kGrey = Color(0xFF717171);
const kLine = Color(0xFFEBEBEB);
const kSoft = Color(0xFFF7F7F7);

ThemeData restockkTheme() {
  final base = ColorScheme.fromSeed(seedColor: kCoral, brightness: Brightness.light);
  final cs = base.copyWith(
    primary: kCoral,
    onPrimary: Colors.white,
    primaryContainer: const Color(0xFFFFE8EC),
    onPrimaryContainer: const Color(0xFFB0213F),
    secondary: kInk,
    onSecondary: Colors.white,
    secondaryContainer: const Color(0xFFF2F2F2),
    onSecondaryContainer: kInk,
    surface: Colors.white,
    onSurface: kInk,
    onSurfaceVariant: kGrey,
    surfaceTint: Colors.transparent,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: const Color(0xFFFCFCFC),
    surfaceContainer: kSoft,
    surfaceContainerHigh: const Color(0xFFF2F2F2),
    surfaceContainerHighest: const Color(0xFFEDEDED),
    outline: const Color(0xFFDDDDDD),
    outlineVariant: kLine,
  );
  final rounded12 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return ThemeData(
    useMaterial3: true,
    colorScheme: cs,
    scaffoldBackgroundColor: Colors.white,
    dividerColor: kLine,
    dividerTheme: const DividerThemeData(color: kLine, thickness: 1, space: 1),
    textTheme: Typography.blackMountainView.apply(bodyColor: kInk, displayColor: kInk),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.white,
      foregroundColor: kInk,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      shadowColor: kLine,
      centerTitle: false,
      titleTextStyle: TextStyle(color: kInk, fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: kLine)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: kCoral,
        foregroundColor: Colors.white,
        shape: rounded12,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: kInk,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: kInk)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kInk,
        side: const BorderSide(color: kInk),
        shape: rounded12,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: kInk,
        textStyle: const TextStyle(fontWeight: FontWeight.w600, decoration: TextDecoration.underline),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: kCoral,
      foregroundColor: Colors.white,
      elevation: 2,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white,
      selectedColor: kInk,
      checkmarkColor: Colors.white,
      labelStyle: const TextStyle(color: kInk, fontWeight: FontWeight.w500),
      secondaryLabelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
      side: const BorderSide(color: Color(0xFFDDDDDD)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      showCheckmark: false,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kSoft,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kInk, width: 1.5)),
      labelStyle: const TextStyle(color: kGrey),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: kLine,
      indicatorColor: const Color(0xFFFFE8EC),
      iconTheme: WidgetStateProperty.resolveWith((s) =>
          IconThemeData(color: s.contains(WidgetState.selected) ? kCoral : kGrey)),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? kCoral : kGrey)),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: Colors.white,
      indicatorColor: Color(0xFFFFE8EC),
      selectedIconTheme: IconThemeData(color: kCoral),
      unselectedIconTheme: IconThemeData(color: kGrey),
      selectedLabelTextStyle: TextStyle(color: kCoral, fontWeight: FontWeight.w700, fontSize: 12),
      unselectedLabelTextStyle: TextStyle(color: kGrey, fontWeight: FontWeight.w500, fontSize: 12),
    ),
    listTileTheme: const ListTileThemeData(iconColor: kInk),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: kInk,
      contentTextStyle: const TextStyle(color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? kInk : const Color(0xFFDDDDDD)),
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: kCoral),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? kInk : Colors.white),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : kInk),
        side: const WidgetStatePropertyAll(BorderSide(color: Color(0xFFDDDDDD))),
      ),
    ),
  );
}
