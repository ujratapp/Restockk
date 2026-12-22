import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// =====================================================================
// Optional fingerprint / face lock (same file in UJRAT, Restockk, DayClose+, Workship).
// Off until it is switched on on that phone. When on: the app asks for the fingerprint
// (or the phone's own PIN / pattern) when it opens, and when it comes back after 2 minutes
// away. The password is NOT stored: the normal login stays as it is; this only guards
// a phone that is already logged in. Android phones only.
// =====================================================================

class AppLock {
  static bool enabled = false;
  static File? _file;
  static final _auth = LocalAuthentication();

  /// true while the lock screen must cover the app
  static final ValueNotifier<bool> locked = ValueNotifier(false);

  /// call once at start, before runApp
  static Future<void> load() async {
    if (!Platform.isAndroid) return;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}${Platform.pathSeparator}app_lock.txt');
      enabled = await _file!.exists() && (await _file!.readAsString()).trim() == 'on';
      locked.value = enabled;
    } catch (_) {}
  }

  static Future<bool> available() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _ask(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(biometricOnly: false, stickyAuth: true),
      );
    } catch (_) {
      return false;
    }
  }

  static Future<bool> unlock(String appName) async {
    final ok = await _ask('Unlock $appName');
    if (ok) locked.value = false;
    return ok;
  }

  /// Turn the lock on/off on this phone. Returns an error text, or null when done.
  static Future<String?> setEnabled(bool on) async {
    if (on) {
      if (!await available()) return 'This phone has no fingerprint, face or screen lock set up.';
      if (!await _ask('Confirm to turn on the fingerprint lock')) return 'Not confirmed, the lock stays off.';
    }
    enabled = on;
    locked.value = false;
    try {
      await _file?.writeAsString(on ? 'on' : 'off');
    } catch (_) {}
    return null;
  }
}

/// Covers the whole app while it is locked (only when someone is logged in).
/// Put it in MaterialApp(builder: ...), around the app's own child.
class AppLockGate extends StatefulWidget {
  final String appName;
  final Widget child;
  const AppLockGate({super.key, required this.appName, required this.child});

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  DateTime? _awaySince;
  bool _asking = false;
  DateTime _askedAt = DateTime(2000);

  bool get _loggedIn {
    try {
      return Supabase.instance.client.auth.currentSession != null;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (AppLock.locked.value) WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!AppLock.enabled) return;
    // the fingerprint window itself sends the app to the background for a moment: ignore that
    if (_asking || DateTime.now().difference(_askedAt) < const Duration(seconds: 2)) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _awaySince ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final away = _awaySince;
      _awaySince = null;
      if (away != null && DateTime.now().difference(away) >= const Duration(minutes: 2) && _loggedIn) {
        AppLock.locked.value = true;
        _unlock();
      }
    }
  }

  Future<void> _unlock() async {
    if (_asking || !AppLock.locked.value) return;
    if (!_loggedIn) {
      AppLock.locked.value = false;
      return;
    }
    _asking = true;
    await AppLock.unlock(widget.appName);
    _askedAt = DateTime.now();
    _asking = false;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppLock.locked,
      builder: (context, locked, _) {
        if (!locked || !_loggedIn) return widget.child;
        return Stack(children: [
          // the app stays loaded underneath, hidden
          Offstage(child: widget.child),
          Positioned.fill(
            child: Material(
              color: const Color(0xFF1B2A33),
              child: SafeArea(
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.fingerprint, size: 96, color: Colors.white),
                    const SizedBox(height: 16),
                    Text(widget.appName,
                        style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    const Text('Locked · लॉक है', style: TextStyle(color: Colors.white70, fontSize: 15)),
                    const SizedBox(height: 28),
                    FilledButton.icon(
                      onPressed: _unlock,
                      icon: const Icon(Icons.lock_open),
                      label: const Text('Unlock · खोलें'),
                      style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF1B2A33),
                          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14)),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }
}

/// The on/off switch (opened from the app's menu).
Future<void> appLockDialog(BuildContext context) async {
  if (!Platform.isAndroid) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fingerprint lock is for phones.')));
    return;
  }
  await showDialog(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        icon: const Icon(Icons.fingerprint, size: 40),
        title: const Text('Fingerprint lock'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'When on, this app asks for your fingerprint (or the phone\'s PIN / pattern) when it opens '
              'and after 2 minutes away. Only on this phone.'),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Lock with fingerprint'),
            value: AppLock.enabled,
            onChanged: (v) async {
              final err = await AppLock.setEnabled(v);
              if (err != null && c.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
              set(() {});
            },
          ),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
      ),
    ),
  );
}
