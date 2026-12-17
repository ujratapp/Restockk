import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'config.dart';
import 'tally_sync.dart';
import 'home.dart';
import 'logins_page.dart';
import 'party_account.dart';
import 'password_page.dart';
import 'xlsx_read.dart';

/// Outlets and franchisees. The Tally ledger name must match exactly (same in both firms).
class PartiesPage extends StatefulWidget {
  const PartiesPage({super.key});

  @override
  State<PartiesPage> createState() => _PartiesPageState();
}

class _PartiesPageState extends State<PartiesPage> {
  List<Map<String, dynamic>> _parties = [];
  Map<String, double> _due = {};
  Map<String, String> _logins = {};
  final _search = TextEditingController();
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    TallySync.instance.status.addListener(_afterSync);
  }

  // reload the list by itself when a Tally sync finishes
  void _afterSync() {
    if (mounted && TallySync.instance.status.value.startsWith('Last sync')) _load();
  }

  @override
  void dispose() {
    TallySync.instance.status.removeListener(_afterSync);
    _search.dispose();
    super.dispose();
  }

  bool _shareOn = true; // WhatsApp share after an outlet sends an order

  Future<void> _setShare(bool v) async {
    setState(() => _shareOn = v);
    try {
      await supabase.from('settings').upsert({'key': 'order_whatsapp', 'value': v ? 'on' : 'off'});
    } catch (e) {
      if (mounted) {
        setState(() => _shareOn = !v);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('parties').select().order('name'),
        supabase.from('party_balances').select('party_id, outstanding'),
        if (Me.role == 'admin') supabase.from('profiles').select('party_id, login').eq('role', 'party'),
      ]);
      _parties = List<Map<String, dynamic>>.from(res[0] as List);
      try {
        final w = await supabase.from('settings').select().eq('key', 'order_whatsapp').maybeSingle();
        _shareOn = '${w?['value'] ?? 'on'}'.trim().toLowerCase() != 'off';
      } catch (_) {}
      _due = {};
      for (final b in res[1] as List) {
        _due['${b['party_id']}'] = (_due['${b['party_id']}'] ?? 0) + n(b['outstanding']);
      }
      _logins = {};
      if (res.length > 2) {
        for (final p in res[2] as List) {
          if (p['party_id'] != null) _logins['${p['party_id']}'] = '${p['login'] ?? 'yes'}';
        }
      }
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _edit([Map<String, dynamic>? p]) async {
    final name = TextEditingController(text: '${p?['name'] ?? ''}');
    final ledger = TextEditingController(text: '${p?['tally_ledger'] ?? ''}');
    final phone = TextEditingController(text: '${p?['phone'] ?? ''}');
    final address = TextEditingController(text: '${p?['address'] ?? ''}');
    final limit = TextEditingController(text: p?['credit_limit'] == null ? '' : qty(p!['credit_limit']));
    bool active = p?['active'] != false;
    String? level = p?['price_level'];
    List<String> levels = [];
    try {
      final rows = await supabase.from('item_prices').select('level').limit(5000);
      levels = {for (final r in rows) '${r['level']}'}.toList()..sort();
    } catch (_) {}
    if (level != null && !levels.contains(level)) levels.add(level);
    if (!mounted) return;
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(p == null ? 'Add outlet / franchise' : 'Edit ${p['name']}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: name, decoration: const InputDecoration(labelText: 'Name in the app')),
                const SizedBox(height: 10),
                TextField(
                  controller: ledger,
                  decoration: const InputDecoration(
                    labelText: 'Exact ledger name in Tally',
                    hintText: 'Empty = same as above',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Phone'),
                ),
                const SizedBox(height: 10),
                TextField(controller: address, maxLines: 2, decoration: const InputDecoration(labelText: 'Address / city')),
                const SizedBox(height: 10),
                TextField(
                  controller: limit,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Credit limit ₹',
                    hintText: 'Empty = no limit',
                    helperText: 'The outlet is reminded to pay when the amount due reaches this',
                  ),
                ),
                DropdownButtonFormField<String?>(
                  initialValue: level,
                  decoration: const InputDecoration(labelText: 'Price level'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Normal rates')),
                    for (final l in levels) DropdownMenuItem<String?>(value: l, child: Text('$l rates')),
                  ],
                  onChanged: (v) => set(() => level = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Can order'),
                  value: active,
                  onChanged: (v) => set(() => active = v),
                ),
                if (error != null) Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                final nm = name.text.trim();
                if (nm.isEmpty) {
                  set(() => error = 'Enter the name.');
                  return;
                }
                final data = {
                  'name': nm,
                  'tally_ledger': ledger.text.trim().isEmpty ? nm : ledger.text.trim(),
                  'phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
                  'address': address.text.trim().isEmpty ? null : address.text.trim(),
                  'active': active,
                  'price_level': level,
                  'credit_limit': limit.text.trim().isEmpty ? null : double.tryParse(limit.text.trim().replaceAll(',', '')),
                };
                try {
                  if (p == null) {
                    await supabase.from('parties').insert(data);
                  } else {
                    await supabase.from('parties').update(data).eq('id', p['id']);
                  }
                  if (c.mounted) Navigator.pop(c, true);
                } catch (e) {
                  set(() => error = niceError(e).contains('duplicate')
                      ? 'Another party already has this Tally ledger name.'
                      : niceError(e));
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) _load();
  }

  /// Owner makes the app login for an outlet.
  Future<void> _makeLogin(Map<String, dynamic> p) async {
    final suggestion = '${p['name']}'
        .toLowerCase()
        .replaceAll('wrapstick', '')
        .replaceAll(RegExp(r'\(.*?\)'), '')
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
    final login = TextEditingController(text: suggestion);
    final pass = TextEditingController(text: easyPassword());
    String? error;
    bool busy = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('App login for ${p['name']}'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: login, decoration: const InputDecoration(labelText: 'Login name (no spaces)')),
              const SizedBox(height: 10),
              TextField(controller: pass, decoration: const InputDecoration(labelText: 'Password (6+ characters)')),
              const SizedBox(height: 8),
              Text('Give these two to the outlet. They make their own password at first login.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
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
                      if (l.isEmpty || l.contains(' ')) {
                        set(() => error = 'Login name without spaces.');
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
                          'name': p['name'],
                          'role': 'party',
                          'party_id': p['id'],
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
    if (ok == true) {
      _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Login made: ${login.text.trim().toLowerCase()}')),
        );
      }
    }
  }

  /// Owner: reads the filled "Restockk outlets" Excel on THIS computer and makes the logins,
  /// sets credit limits and phones. Passwords stay on this computer.
  Future<void> _importSheet() async {
    final res = await FilePicker.pickFiles(
      dialogTitle: 'Choose the filled outlets Excel',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );
    final path = res.isEmpty ? null : res.first.path;
    if (path == null || !mounted) return;
    List<List<String>> rows;
    try {
      rows = readFirstSheet(await File(path).readAsBytes());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not read the Excel: ${niceError(e)}')));
      }
      return;
    }
    if (rows.isEmpty) return;
    // columns by their heading
    final head = rows.first.map((h) => h.toLowerCase()).toList();
    int col(String word) => head.indexWhere((h) => h.contains(word));
    final cId = col('key'), cName = col('outlet'), cLogin = col('login'), cPass = col('password');
    final cLimit = col('credit'), cPhone = col('phone');
    if (cId < 0 || cLogin < 0 || cPass < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This is not the Restockk outlets sheet (columns missing).')));
      return;
    }
    String at(List<String> r, int c) => c >= 0 && c < r.length ? r[c].trim() : '';
    final progress = ValueNotifier<String>('Starting…');
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Setting up outlets'),
        content: Row(children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator()),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, _) => Text(v))),
        ]),
      ),
    );
    var logins = 0, updated = 0;
    final problems = <String>[];
    for (var k = 1; k < rows.length; k++) {
      final r = rows[k];
      final id = at(r, cId);
      if (id.isEmpty) continue;
      final p = _parties
          .where((x) => '${x['id']}' == id || '${x['tally_ledger'] ?? ''}'.toLowerCase() == id.toLowerCase())
          .firstOrNull;
      final name = p == null ? at(r, cName) : '${p['name']}';
      if (p == null) {
        problems.add('Row ${k + 1}: outlet not found ($name)');
        continue;
      }
      progress.value = '$k of ${rows.length - 1}: $name';
      // credit limit + phone
      final upd = <String, dynamic>{};
      final lim = at(r, cLimit).replaceAll(',', '').replaceAll('₹', '');
      if (lim.isNotEmpty) upd['credit_limit'] = double.tryParse(lim);
      final ph = at(r, cPhone);
      if (ph.isNotEmpty) upd['phone'] = ph;
      if (upd.isNotEmpty) {
        try {
          await supabase.from('parties').update(upd).eq('id', p['id']);
          updated++;
        } catch (e) {
          problems.add('$name: limit/phone not saved (${niceError(e)})');
        }
      }
      // login
      final login = at(r, cLogin).toLowerCase();
      final pass = at(r, cPass);
      if (login.isEmpty && pass.isEmpty) continue;
      final pid = '${p['id']}';
      if (_logins.containsKey(pid)) {
        problems.add('$name: already has a login (${_logins[pid]}), skipped');
        continue;
      }
      if (login.isEmpty || login.contains(' ')) {
        problems.add('$name: login name empty or has spaces');
        continue;
      }
      try {
        final uid = await createLogin(login, pass);
        await supabase.from('profiles').insert({
          'user_id': uid,
          'name': name,
          'role': 'party',
          'party_id': pid,
          'login': login,
          'must_change': true,
        });
        _logins[pid] = login;
        logins++;
      } catch (e) {
        problems.add('$name ($login): ${niceError(e)}');
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    await _load();
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('$logins logins made · $updated outlets updated'),
        content: problems.isEmpty
            ? const Text('All done. Give each outlet its login name and password.')
            : SizedBox(width: 460, child: SingleChildScrollView(child: Text(problems.join('\n')))),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final shown = _parties.where((p) => words.every('${p['name']} ${p['tally_ledger']}'.toLowerCase().contains)).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Outlets & franchisees'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          if (Me.role == 'admin' && Platform.isWindows)
            IconButton(
              tooltip: 'Import outlets sheet (logins, credit limits)',
              icon: const Icon(Icons.upload_file_outlined),
              onPressed: _importSheet,
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add')),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search', isDense: true),
                    ),
                  ),
                  if (Me.role == 'admin')
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: SwitchListTile(
                          secondary: const Icon(Icons.share_rounded, color: Color(0xFF25D366)),
                          title: const Text('WhatsApp share after order'),
                          subtitle: const Text('Outlets get a button to send their order list to the store WhatsApp group'),
                          value: _shareOn,
                          onChanged: _setShare,
                        ),
                      ),
                    ),
                  Expanded(
                    child: shown.isEmpty
                        ? const Center(child: Text('No parties yet. Tap "Add".'))
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                            itemCount: shown.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final p = shown[i];
                              final due = _due['${p['id']}'] ?? 0;
                              final login = _logins['${p['id']}'];
                              return ListTile(
                                onTap: () async {
                                  await Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PartyDetailPage(party: p, onEdit: () => _edit(p)),
                                    ),
                                  );
                                  _load();
                                },
                                leading: Icon(Icons.storefront,
                                    color: p['active'] == true ? null : Colors.grey.shade400),
                                title: Text('${p['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text([
                                  if ('${p['tally_ledger']}' != '${p['name']}') 'Tally: ${p['tally_ledger']}',
                                  if (p['price_level'] != null) '${p['price_level']} rates',
                                  if (p['active'] != true) 'Ordering off',
                                  if (p['credit_limit'] != null)
                                    due >= n(p['credit_limit']) ? 'OVER LIMIT ${rs(p['credit_limit'])}' : 'Limit ${rs(p['credit_limit'])}',
                                  if (Me.role == 'admin') login == null ? 'No app login' : 'Login: $login',
                                ].join('  ·  ')),
                                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Text(due == 0 ? '' : rs(due),
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: due > 0 ? Colors.red.shade700 : Colors.green.shade800)),
                                  if (Me.role == 'admin' && login == null)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: OutlinedButton(onPressed: () => _makeLogin(p), child: const Text('Make login')),
                                    ),
                                ]),
                              );
                            },
                          ),
                  ),
                ]),
    );
  }
}
