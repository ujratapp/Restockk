import 'dart:math';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

const _words = [
  'mango', 'tiger', 'lemon', 'river', 'pearl', 'tulip', 'cocoa', 'apple', 'panda', 'honey',
  'grape', 'maple', 'eagle', 'lotus', 'coral', 'sugar', 'peach', 'cloud', 'olive', 'amber',
];

/// Easy to read and type, e.g. "mango427".
String easyPassword() {
  final r = Random.secure();
  return '${_words[r.nextInt(_words.length)]}${100 + r.nextInt(900)}';
}

/// Lets the logged-in user set their own new password.
/// [first] = forced on first login (or after the owner reset it).
class ChangePasswordPage extends StatefulWidget {
  final bool first;
  final VoidCallback? onDone;
  const ChangePasswordPage({super.key, this.first = false, this.onDone});

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  final _p1 = TextEditingController();
  final _p2 = TextEditingController();
  bool _busy = false, _show = false;
  String? _error;

  /// First login: keep the password the store gave (changing it is optional).
  Future<void> _skip() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.rpc('password_changed');
      widget.onDone?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = niceError(e);
          _busy = false;
        });
      }
    }
  }

  Future<void> _save() async {
    final a = _p1.text.trim(), b = _p2.text.trim();
    if (a.length < 6) {
      setState(() => _error = 'Use at least 6 characters.');
      return;
    }
    if (a != b) {
      setState(() => _error = 'The two passwords are not the same.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.auth.updateUser(UserAttributes(password: a));
      await supabase.rpc('password_changed');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed.')));
      if (widget.onDone != null) {
        widget.onDone!();
      } else {
        Navigator.of(context).pop();
      }
    } on AuthException catch (e) {
      final m = e.message.toLowerCase();
      setState(() {
        _error = m.contains('different') || m.contains('same')
            ? 'Please choose a new password (not the old one).'
            : e.message;
        _busy = false;
      });
    } catch (e) {
      setState(() {
        _error = niceError(e);
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.first ? 'Set your own password' : 'Change password'),
          automaticallyImplyLeading: !widget.first,
          actions: [
            if (widget.first)
              TextButton(
                  onPressed: () => supabase.auth.signOut(),
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  child: const Text('Log out')),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(padding: const EdgeInsets.all(24), shrinkWrap: true, children: [
              if (widget.first)
                const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: Text(
                    'Welcome to Restockk! You can make your own password now, '
                    'or press "Skip" to keep the password the store gave you.',
                    style: TextStyle(fontSize: 16),
                  ),
                ),
              TextField(
                controller: _p1,
                obscureText: !_show,
                decoration: InputDecoration(
                  labelText: 'New password (6+ characters)',
                  suffixIcon: IconButton(
                    icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _p2,
                obscureText: !_show,
                decoration: const InputDecoration(labelText: 'Type it again'),
                onSubmitted: (_) => _busy ? null : _save(),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Save password'),
              ),
              if (widget.first) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _busy ? null : _skip,
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  child: const Text('Skip – keep my old password', style: TextStyle(fontSize: 16)),
                ),
              ],
            ]),
          ),
        ),
      );
}

/// Owner: give a login a new password. Shows the new password to pass on.
Future<void> resetPasswordDialog(BuildContext context, Map<String, dynamic> r) async {
  final pass = TextEditingController(text: easyPassword());
  String? error;
  bool busy = false;
  final done = await showDialog<String>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text('Reset password: ${r['name']}'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Login: ${r['login'] ?? ''}'),
            const SizedBox(height: 10),
            TextField(
              controller: pass,
              decoration: InputDecoration(
                labelText: 'New password',
                suffixIcon: IconButton(
                  tooltip: 'Make another',
                  icon: const Icon(Icons.refresh),
                  onPressed: () => pass.text = easyPassword(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Text('They will be asked to set their own password when they log in.',
                style: TextStyle(color: Colors.grey)),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    set(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await supabase.rpc('admin_reset_password',
                          params: {'p_user': r['user_id'], 'p_password': pass.text.trim()});
                      if (c.mounted) Navigator.pop(c, pass.text.trim());
                    } catch (e) {
                      set(() {
                        error = niceError(e);
                        busy = false;
                      });
                    }
                  },
            child: const Text('Reset'),
          ),
        ],
      ),
    ),
  );
  if (done == null || !context.mounted) return;
  await showDialog(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Password reset'),
      content: SelectableText('Login: ${r['login'] ?? ''}\nPassword: $done\n\nTell them this password.',
          style: const TextStyle(fontSize: 16)),
      actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
    ),
  );
}
