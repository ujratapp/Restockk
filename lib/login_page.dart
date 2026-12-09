import 'package:flutter/material.dart';

import 'config.dart';
import 'splash.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> with SingleTickerProviderStateMixin {
  // logo block starts in the middle (where the opening screen ends), moves up, then the form appears
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))..forward();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _hide = true;
  String? _error;

  @override
  void dispose() {
    _a.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = 'Enter your login name and password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.auth.signInWithPassword(email: loginEmail(_user.text), password: _pass.text);
    } catch (e) {
      setState(() => _error = niceError(e).contains('Invalid login')
          ? 'Wrong login name or password.'
          : niceError(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Only for the very first start: the owner makes his own admin login.
  Future<void> _firstSetup() async {
    final email = TextEditingController();
    final pass = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('First-time setup (owner only)'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Make the owner (admin) login. This works only once, while no admin exists.'),
            const SizedBox(height: 12),
            TextField(controller: email, decoration: const InputDecoration(labelText: 'Your email')),
            const SizedBox(height: 10),
            TextField(
              controller: pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'New password (8+ characters)'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.auth.signUp(email: email.text.trim(), password: pass.text);
      // HomeGate then makes this login the admin (only if there is no admin yet)
    } catch (e) {
      setState(() => _error = niceError(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    const field = Color(0xFF16241E), edge = Color(0xFF2C3830), soft = Color(0xFF9FB3A9), glow = Color(0xFF2DD4BF);
    InputDecoration box(String hint, {Widget? suffix}) => InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: Color(0xFF56635B)),
          suffixIcon: suffix,
          suffixIconColor: soft,
          filled: true,
          fillColor: field,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: edge, width: 2)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: glow, width: 2)),
        );
    const label = TextStyle(fontSize: 12, color: soft, fontWeight: FontWeight.w600);
    final reduce = MediaQuery.of(context).disableAnimations;
    return Scaffold(
      backgroundColor: const Color(0xFF0E1512),
      body: Container(
        decoration: darkGlow,
        child: SafeArea(
          child: LayoutBuilder(builder: (context, box2) {
            final h = box2.maxHeight;
            final bh = BrandBlock.height(MediaQuery.sizeOf(context).width);
            final startTop = ((h - bh) / 2).clamp(0, h).toDouble();
            return AnimatedBuilder(
              animation: _a,
              builder: (context, _) {
                double part(double from, double to) =>
                    reduce ? 1 : const Cubic(.2, .7, .2, 1).transform(((_a.value - from) / (to - from)).clamp(0.0, 1.0));
                final up = part(0, .6); // logo block moves up
                final form = part(.45, .9); // fields appear
                final btn = part(.6, 1); // login button appears
                final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
                final endTop = keyboard ? 4.0 : 24.0;
                final scale = 1 - (keyboard ? .4 : .14) * up;
                return Column(children: [
                  SizedBox(height: startTop + (endTop - startTop) * up),
                  SizedBox(
                    height: bh * scale,
                    child: OverflowBox(
                      minHeight: bh,
                      maxHeight: bh,
                      child: Transform.scale(scale: scale, child: const BrandBlock()),
                    ),
                  ),
                  Expanded(
                    child: Opacity(
                      opacity: form,
                      child: Transform.translate(
                        offset: Offset(0, 24 * (1 - form)),
                        child: IgnorePointer(
                          ignoring: form < .5,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(28, 8, 28, 12),
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 420),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  const Text('Login · लॉगिन करें', style: TextStyle(color: soft, fontSize: 15)),
                                  const SizedBox(height: 14),
                                  const Text('Login ID', style: label),
                                  const SizedBox(height: 4),
                                  TextField(
                                    controller: _user,
                                    textInputAction: TextInputAction.next,
                                    autocorrect: false,
                                    cursorColor: glow,
                                    style: const TextStyle(fontSize: 17, color: Colors.white),
                                    decoration: box('e.g. wrapstick.qsr'),
                                  ),
                                  const SizedBox(height: 12),
                                  const Text('Password · पासवर्ड', style: label),
                                  const SizedBox(height: 4),
                                  TextField(
                                    controller: _pass,
                                    obscureText: _hide,
                                    cursorColor: glow,
                                    style: const TextStyle(fontSize: 17, color: Colors.white),
                                    onSubmitted: (_) => _busy ? null : _login(),
                                    decoration: box('••••••',
                                        suffix: IconButton(
                                          tooltip: _hide ? 'Show password' : 'Hide password',
                                          icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                                          onPressed: () => setState(() => _hide = !_hide),
                                        )),
                                  ),
                                  if (_error != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(_error!,
                                          style: const TextStyle(color: Color(0xFFFF8A80), fontWeight: FontWeight.w600)),
                                    ),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Opacity(
                    opacity: btn,
                    child: IgnorePointer(
                      ignoring: btn < .5,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 460),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            SizedBox(
                              height: 58,
                              width: double.infinity,
                              child: FilledButton(
                                onPressed: _busy ? null : _login,
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF0F766E),
                                  disabledBackgroundColor: const Color(0xFF0F5F58),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                ),
                                child: _busy
                                    ? const SizedBox(
                                        height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                    : const Text('Login · लॉगिन', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                              ),
                            ),
                            if (!keyboard)
                              TextButton(
                                onPressed: _busy ? null : _firstSetup,
                                style: TextButton.styleFrom(foregroundColor: soft),
                                child: const Text('First-time setup (owner)', style: TextStyle(fontSize: 12)),
                              ),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ]);
              },
            );
          }),
        ),
      ),
    );
  }
}
