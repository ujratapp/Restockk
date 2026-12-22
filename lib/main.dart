import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_lock.dart';
import 'config.dart';
import 'home.dart';
import 'login_page.dart';
import 'prefs.dart';
import 'splash.dart';
import 'updater.dart';

/// Lets the update check show its message on top of any screen.
final appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
  await Prefs.load();
  await AppLock.load(); // optional fingerprint lock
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
        child: SafeArea(top: false, left: false, right: false, child: AppLockGate(appName: appName, child: child!)),
      ),
      home: const _Start(),
    );
  }
}


/// Opening screen first (same as DayClose), then login or the app.
class _Start extends StatefulWidget {
  const _Start();

  @override
  State<_Start> createState() => _StartState();
}

class _StartState extends State<_Start> {
  bool _splash = true;

  @override
  Widget build(BuildContext context) {
    if (_splash) return SplashScreen(onDone: () => setState(() => _splash = false));
    return StreamBuilder<AuthState>(
      stream: supabase.auth.onAuthStateChange,
      builder: (context, _) {
        final session = supabase.auth.currentSession;
        return session == null ? const LoginPage() : HomeGate(key: ValueKey(session.user.id));
      },
    );
  }
}

// ---------------- look: same as DayClose (dark top bar, teal) ----------------
// "soft sky & sand": calm blue, warm cream background, peach accent (easy on the eyes)
const kCoral = Color(0xFF2F6FB0); // main colour; name kept so old code still works
const kTeal = kCoral;
const kTealLight = Color(0xFFEAF1F8);
const kBar = Color(0xFF2E5C8A); // top bars
const kInk = Color(0xFF1F2A37); // text (dark slate, not black)
const kGrey = Color(0xFF5B6675);
const kLine = Color(0xFFE2E6EC);
const kSoft = Color(0xFFF1F4F8);
const kBg = Color(0xFFF6F3EC);

ThemeData restockkTheme() {
  final base = ColorScheme.fromSeed(seedColor: kCoral, brightness: Brightness.light);
  final cs = base.copyWith(
    primary: kCoral,
    onPrimary: Colors.white,
    primaryContainer: kTealLight,
    onPrimaryContainer: const Color(0xFF24507D),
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
    scaffoldBackgroundColor: kBg,
    dividerColor: kLine,
    dividerTheme: const DividerThemeData(color: kLine, thickness: 1, space: 1),
    textTheme: Typography.blackMountainView.apply(bodyColor: kInk, displayColor: kInk),
    appBarTheme: const AppBarTheme(
      backgroundColor: kBar,
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      shadowColor: kLine,
      centerTitle: false,
      titleTextStyle: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
        foregroundColor: kTeal,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: kCoral,
      foregroundColor: Colors.white,
      elevation: 2,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white,
      selectedColor: kTealLight,
      checkmarkColor: kTeal,
      labelStyle: const TextStyle(color: kInk, fontWeight: FontWeight.w500),
      secondaryLabelStyle: const TextStyle(color: Color(0xFF24507D), fontWeight: FontWeight.w600),
      side: const BorderSide(color: Color(0xFFDDDDDD)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      showCheckmark: false,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kTeal, width: 2)),
      labelStyle: const TextStyle(color: kGrey),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: kLine,
      indicatorColor: kTealLight,
      iconTheme: WidgetStateProperty.resolveWith((s) =>
          IconThemeData(color: s.contains(WidgetState.selected) ? kCoral : kGrey)),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? kCoral : kGrey)),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: Colors.white,
      indicatorColor: kTealLight,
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
