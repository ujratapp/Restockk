import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'password_page.dart';
import 'publish_page.dart';

/// Makes a new login (without logging the owner out) and returns its user id.
Future<String> createLogin(String login, String password) async {
  if (password.length < 6) throw Exception('Password must be at least 6 characters.');
  final c = SupabaseClient(supabaseUrl, supabaseKey,
      // plain sign-up (no PKCE code storage needed), no auto-refresh: only used to create the login
      authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
  try {
    final r = await c.auth.signUp(email: loginEmail(login), password: password);
    final id = r.user?.id;
    if (id == null) throw Exception('Could not create the login.');
    if ((r.user?.identities ?? const []).isEmpty) throw Exception('This login name is already taken.');
    return id;
  } on AuthException catch (e) {
    if (e.message.toLowerCase().contains('already')) throw Exception('This login name is already taken.');
    rethrow;
  } finally {
    await c.dispose();
  }
}

const roleNames = {
  'admin': 'Owner (everything)',
  'store': 'Store manager',
  'helper': 'Packer / dispatcher (packing, bus details, photos)',
  'unit': 'Manufacturing unit',
  'party': 'Outlet / franchise',
};

/// Owner only: all logins, add staff logins, switch a login off.
class LoginsPage extends StatefulWidget {
  const LoginsPage({super.key});

  @override
  State<LoginsPage> createState() => _LoginsPageState();
}

class _LoginsPageState extends State<LoginsPage> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _rows = List<Map<String, dynamic>>.from(
          await supabase.from('profiles').select('*, parties!party_id(name)').order('role').order('name'));
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _add() async {
    final name = TextEditingController();
    final login = TextEditingController();
    final pass = TextEditingController(text: easyPassword());
    String role = 'store';
    String? error;
    bool busy = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New staff login'),
          content: SizedBox(
            width: 400,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: 'Role'),
                items: [
                  for (final r in ['store', 'helper', 'admin', if (role == 'unit') 'unit'])
                    DropdownMenuItem(value: r, child: Text(roleNames[r]!)),
                ],
                onChanged: (v) => set(() => role = v ?? 'store'),
              ),
              const SizedBox(height: 10),
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Person\'s name')),
              const SizedBox(height: 10),
              TextField(
                controller: login,
                decoration: const InputDecoration(labelText: 'Login name (e.g. storemgr)', helperText: 'No spaces'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pass,
                decoration: InputDecoration(
                  labelText: 'Password (6+ characters)',
                  helperText: 'They make their own password at first login',
                  suffixIcon: IconButton(
                      tooltip: 'Make one', icon: const Icon(Icons.refresh), onPressed: () => pass.text = easyPassword()),
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final l = login.text.trim().toLowerCase();
                      if (name.text.trim().isEmpty || l.isEmpty || l.contains(' ')) {
                        set(() => error = 'Enter a name and a login name without spaces.');
                        return;
                      }
                      set(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        final id = await createLogin(l, pass.text);
                        await supabase.from('profiles').insert({
                          'user_id': id,
                          'name': name.text.trim(),
                          'role': role,
                          'login': l,
                          'must_change': true,
                        });
                        if (c.mounted) Navigator.pop(c, true);
                      } catch (e) {
                        set(() {
                          error = niceError(e);
                          busy = false;
                        });
                      }
                    },
              child: const Text('Create login'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) _load();
  }

  Future<void> _toggle(Map<String, dynamic> r, bool on) async {
    try {
      await supabase.from('profiles').update({'active': on}).eq('user_id', r['user_id']);
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = supabase.auth.currentUser?.id;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Logins'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white70)),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PublishUpdatePage())),
              icon: const Icon(Icons.cloud_upload_outlined),
              label: const Text('Publish app update'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Staff login')),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : ListView(padding: const EdgeInsets.all(12), children: [
                  Text('Outlet logins are made from the Parties screen.',
                      style: TextStyle(color: Colors.grey.shade700)),
                  const SizedBox(height: 8),
                  for (final r in _rows)
                    Card(
                      child: ListTile(
                        leading: Icon(r['role'] == 'party' ? Icons.storefront : Icons.badge_outlined),
                        title: Text('${r['name']}${r['role'] == 'party' && (r['parties']?['name'] ?? r['name']) != r['name'] ? ' (${r['parties']?['name']})' : ''}'),
                        subtitle: Text('${roleNames[r['role']] ?? r['role']}'
                            '${(r['login'] ?? '').toString().isEmpty ? '' : '  ·  login: ${r['login']}'}'),
                        trailing: r['user_id'] == me
                            ? const Text('You')
                            : Row(mainAxisSize: MainAxisSize.min, children: [
                                if ((r['login'] ?? '').toString().isNotEmpty)
                                  IconButton(
                                    tooltip: 'Reset password',
                                    icon: const Icon(Icons.lock_reset),
                                    onPressed: () => resetPasswordDialog(context, r),
                                  ),
                                Switch(value: r['active'] == true, onChanged: (v) => _toggle(r, v)),
                              ]),
                      ),
                    ),
                ]),
    );
  }
}
