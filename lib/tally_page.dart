import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;

import 'config.dart';
import 'home.dart';
import 'items_page.dart';
import 'tally.dart';
import 'tally_sync.dart';

/// Tally link (store computer): sync from Tally, and (when switched on) bills into Tally.
class TallyPage extends StatefulWidget {
  const TallyPage({super.key});

  @override
  State<TallyPage> createState() => _TallyPageState();
}

class _FirmResult {
  final Map<String, dynamic> firm;
  String? error;
  List<TallyItem> items = [];
  List<TallyLedger> debtors = [];
  List<String> salesLedgers = [];
  List<String> purchaseLedgers = [];
  List<(String, String)> vchTypes = [];
  List<String> godowns = [];
  _FirmResult(this.firm);
}

class _TallyPageState extends State<TallyPage> {
  final _url = TextEditingController(text: 'http://localhost:9000');
  List<Map<String, dynamic>> _firms = [];
  List<String> _companies = [];
  final List<_FirmResult> _results = [];
  bool _busy = false;
  String? _error;
  String? _status;
  String _raw = ''; // Tally's raw answer, shown when the company list is not understood
  String _mode = 'off'; // bills into Tally: off / test / live

  @override
  void initState() {
    super.initState();
    TallySync.instance.loadSyncTime();
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('firms').select().order('sort_order'),
        supabase.from('settings').select().eq('key', 'tally_url').maybeSingle(),
        supabase.from('settings').select().eq('key', 'tally_write').maybeSingle(),
      ]);
      _mode = '${(res[2] as Map?)?['value'] ?? 'off'}';
      _firms = List<Map<String, dynamic>>.from(res[0] as List);
      final u = (res[1] as Map?)?['value'];
      if (u != null && '$u'.isNotEmpty) _url.text = '$u';
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() {});
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _error = null;
      _status = 'Connecting to Tally…';
      _results.clear();
      _companies = [];
    });
    final t = Tally(_url.text.trim());
    try {
      await supabase.from('settings').upsert({'key': 'tally_url', 'value': _url.text.trim()});
    } catch (_) {}
    try {
      _companies = await t.companies();
      _raw = _companies.isEmpty ? t.lastRaw : '';
      setState(() => _status = _companies.isEmpty
          ? 'Tally did not give a company list. Trying each firm directly…'
          : 'Open companies: ${_companies.join(', ')}');
      for (final f in _firms) {
        final r = _FirmResult(f);
        _results.add(r);
        var company = '${f['tally_company']}';
        // same name ignoring capital letters: use Tally's exact spelling
        final match = _companies.where((c) => c.toLowerCase() == company.toLowerCase()).toList();
        if (match.isNotEmpty && match.first != company) {
          company = match.first;
          await _setCompany(f, company);
        }
        if (_companies.isNotEmpty && match.isEmpty) {
          r.error = 'Company "$company" is not open in Tally (or the name is different). Choose it above.';
          continue;
        }
        try {
          setState(() => _status = 'Reading ${f['name']}: stock items…');
          r.items = await t.stockItems(company);
          setState(() => _status = 'Reading ${f['name']}: parties…');
          r.debtors = await t.debtors(company);
          setState(() => _status = 'Reading ${f['name']}: ledgers and voucher types…');
          r.salesLedgers = await t.ledgersUnder(company, r'$$GroupSales');
          r.purchaseLedgers = await t.ledgersUnder(company, r'$$GroupPurchase');
          r.vchTypes = await t.voucherTypes(company);
          r.godowns = await t.godowns(company);
        } catch (e) {
          r.error = niceError(e);
        }
      }
      _status = 'Done. Nothing was changed in Tally.';
      await _saveReport();
    } catch (e) {
      _error = niceError(e);
      _status = null;
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Keeps a short summary in the database so it can be checked later.
  Future<void> _saveReport() async {
    final report = {
      'at': DateTime.now().toIso8601String(),
      'companies': _companies,
      'raw': _raw.length > 3000 ? _raw.substring(0, 3000) : _raw,
      'firms': [
        for (final r in _results)
          {
            'firm': r.firm['name'],
            'tally_company': r.firm['tally_company'],
            'error': r.error,
            'items': r.items.length,
            'items_sample': [
              for (final i in r.items.take(15))
                {'name': i.name, 'group': i.group, 'unit': i.unit, 'stock': i.stock, 'levels': i.levels},
            ],
            'items_with_rate': r.items.where((i) => i.levels.isNotEmpty).length,
            'items_in_stock': r.items.where((i) => i.stock > 0).length,
            'debtors': r.debtors.length,
            'debtors_sample': [
              for (final d in r.debtors.take(15))
                {'name': d.name, 'group': d.group, 'balance': d.balance, 'level': d.priceLevel},
            ],
            'sales_ledgers': r.salesLedgers,
            'purchase_ledgers': r.purchaseLedgers,
            'voucher_types': [
              for (final v in r.vchTypes)
                if (['Sales', 'Purchase', 'Receipt', 'Credit Note', 'Debit Note', 'Delivery Note', 'Receipt Note']
                    .contains(v.$2))
                  '${v.$1} (${v.$2})',
            ],
            'godowns': r.godowns,
          },
      ],
    };
    try {
      await supabase.from('settings').upsert({'key': 'tally_report', 'value': jsonEncode(report)});
    } catch (_) {}
  }

  Future<void> _setCompany(Map<String, dynamic> f, String company) async {
    try {
      await supabase.from('firms').update({'tally_company': company}).eq('id', f['id']);
      setState(() => f['tally_company'] = company);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  Future<void> _setMode(String m) async {
    if (m == 'live') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Make bills in the REAL companies?'),
          content: const Text('From now on every order sent with "Push to invoice" makes a Bill of Supply in the real '
              'Khatri Trading Company / Classic Food in Tally.\n\n'
              'Do this only after the test bills looked right.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, real companies')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await supabase.from('settings').upsert({'key': 'tally_write', 'value': m});
      setState(() => _mode = m);
      TallySync.instance.sendBills();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  Future<void> _editTestName(Map<String, dynamic> f) async {
    final c = TextEditingController(text: '${f['test_company'] ?? ''}');
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Test copy of ${f['name']}'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Company name in Tally (exactly)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
    try {
      await supabase.from('firms').update({'test_company': v}).eq('id', f['id']);
      setState(() => f['test_company'] = v);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  Widget _billsCard() {
    final admin = Me.role == 'admin';
    return Card(
      color: _mode == 'live' ? Colors.green.shade50 : (_mode == 'test' ? Colors.orange.shade50 : null),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(
              child: Text('Make the bill in Tally after "Push to invoice"',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            OutlinedButton.icon(
              onPressed: TallySync.instance.sendBills,
              icon: const Icon(Icons.send),
              label: const Text('Send bills now'),
            ),
          ]),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'off', label: Text('Off'), icon: Icon(Icons.block)),
              ButtonSegment(value: 'test', label: Text('TEST copies'), icon: Icon(Icons.science)),
              ButtonSegment(value: 'live', label: Text('REAL companies'), icon: Icon(Icons.verified)),
            ],
            selected: {_mode},
            onSelectionChanged: admin ? (v) => _setMode(v.first) : null,
          ),
          const SizedBox(height: 8),
          Text(_mode == 'off'
              ? 'Nothing is written to Tally.'
              : _mode == 'test'
                  ? 'Bills go ONLY into the test copies below. The real companies are not touched.'
                  : 'Bills go into the real companies.'),
          if (_mode != 'live')
            for (final f in _firms)
              Row(children: [
                Expanded(child: Text('Test copy of ${f['name']}:  "${f['test_company'] ?? ''}"')),
                if (admin) TextButton(onPressed: () => _editTestName(f), child: const Text('Change')),
              ]),
          const SizedBox(height: 4),
          Text('Only the computer with "Sync automatically" switched on sends bills (every 2 minutes, after "Push to invoice").',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
          ValueListenableBuilder<String>(
            valueListenable: TallySync.instance.billStatus,
            builder: (_, st, _) => st.isEmpty
                ? const SizedBox.shrink()
                : Padding(padding: const EdgeInsets.only(top: 6), child: Text(st)),
          ),
          const Divider(height: 20),
          const _TestBillsTile(),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Tally link')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          color: Colors.blue.shade50,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Text('Sync READS from Tally. Bills are written into Tally only when switched on below.\n'
                'Use it on the store computer where Tally is open with both companies.'),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(
                  child: Text('Sync items, stock, rates and party balances from Tally',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: TallySync.instance.busy,
                  builder: (_, busy, _) => FilledButton.icon(
                    // on the store PC: sync here. Anywhere else: ask the store PC to sync.
                    onPressed: busy
                        ? null
                        : (TallySync.instance.auto.value ? TallySync.instance.syncNow : TallySync.instance.askStoreSync),
                    icon: busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.sync),
                    label: Text(TallySync.instance.auto.value ? 'Sync now' : 'Sync now (store PC)'),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.date_range),
                  label: const Text('Sync a date range (older edits)'),
                  onPressed: () async {
                    final now = DateTime.now();
                    final r = await showDateRangePicker(
                      context: context,
                      firstDate: DateTime(now.month >= 4 ? now.year : now.year - 1, 4, 1),
                      lastDate: now,
                      helpText: 'Bills & payments to read again from Tally',
                    );
                    if (r == null) return;
                    await TallySync.instance.askRange(from: r.start, to: r.end);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('The store computer will read those dates from Tally (within 30 seconds).')));
                    }
                  },
                ),
                const Text('Every sync reads the last 7 days (with items). Older edits: use this.',
                    style: TextStyle(fontSize: 12, color: Colors.black54)),
              ]),
              ValueListenableBuilder<bool>(
                valueListenable: TallySync.instance.auto,
                builder: (_, on, _) => ValueListenableBuilder<String>(
                  valueListenable: TallySync.instance.syncAt,
                  builder: (_, at, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Sync automatically once a day at ${_time12(at)} (on this computer)'),
                    subtitle: const Text('Keep this on only on the store computer that has Tally. '
                        'Tally and Restockk must be open then. During the day use "Sync now" if needed.'),
                    value: on,
                    onChanged: (v) => TallySync.instance.setAuto(v),
                  ),
                ),
              ),
              ValueListenableBuilder<String>(
                valueListenable: TallySync.instance.syncAt,
                builder: (_, at, _) => TextButton.icon(
                  onPressed: () async {
                    final p = at.split(':');
                    final t = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay(hour: int.tryParse(p[0]) ?? 20, minute: int.tryParse(p[1]) ?? 0),
                      helpText: 'Daily Tally sync time',
                    );
                    if (t == null) return;
                    final v = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
                    try {
                      await TallySync.instance.setSyncTime(v);
                    } catch (e) {
                      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
                    }
                  },
                  icon: const Icon(Icons.schedule),
                  label: Text('Change time (now ${_time12(at)})'),
                ),
              ),
              ValueListenableBuilder<String>(
                valueListenable: TallySync.instance.status,
                builder: (_, st, _) => st.isEmpty ? const SizedBox.shrink() : Text(st),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        _billsCard(),
        const SizedBox(height: 8),
        if (Platform.isWindows && TallySync.instance.auto.value) ...[
          const _TallyPdfTest(),
          const SizedBox(height: 8),
        ],
        const Text('Check the connection (shows what Tally has):', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _url,
              decoration: const InputDecoration(labelText: 'Tally address', helperText: 'Same computer: http://localhost:9000'),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _test,
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18)),
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.wifi_tethering),
            label: const Text('Check Tally'),
          ),
        ]),
        if (_status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_status!)),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        if (_raw.isNotEmpty)
          Card(
            color: Colors.grey.shade100,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Tally\'s answer (please send a screenshot of this to Claude):',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                SelectableText(
                  _raw.length > 1500 ? '${_raw.substring(0, 1500)}…' : _raw,
                  style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
                ),
              ]),
            ),
          ),
        const SizedBox(height: 12),
        for (final f in _firms) _firmCard(f),
      ]),
    );
  }

  Widget _firmCard(Map<String, dynamic> f) {
    _FirmResult? r;
    for (final x in _results) {
      if (x.firm['id'] == f['id']) r = x;
    }
    final company = '${f['tally_company']}';
    final found = _companies.any((c) => c.toLowerCase() == company.toLowerCase());
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${f['name']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            if (_companies.isNotEmpty)
              Icon(found ? Icons.check_circle : Icons.error_outline,
                  color: found ? Colors.green.shade700 : Colors.red.shade700),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            const Text('Tally company: '),
            if (Me.role == 'admin' && _companies.isNotEmpty)
              DropdownButton<String>(
                value: _companies.contains(company) ? company : null,
                hint: Text('$company (not found) - choose'),
                items: [for (final c in _companies) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) {
                  if (v != null) _setCompany(f, v);
                },
              )
            else
              Text(company, style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
          if (r?.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(r!.error!, style: TextStyle(color: Colors.red.shade700)),
            ),
          if (r != null && r.error == null) ..._details(r),
        ]),
      ),
    );
  }

  List<Widget> _details(_FirmResult r) {
    Widget line(String a, String b) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 170, child: Text(a, style: TextStyle(color: Colors.grey.shade700))),
            Expanded(child: Text(b)),
          ]),
        );
    return [
      const Divider(),
      line('Stock items', '${r.items.length}  (in stock: ${r.items.where((i) => i.stock > 0).length})'),
      for (final lv in {for (final i in r.items) ...i.levels.keys})
        line('Rate in "$lv"', '${r.items.where((i) => i.levels.containsKey(lv)).length} items have a rate'),
      line('Parties per price level', () {
        final m = <String, int>{};
        for (final d in r.debtors) {
          final k = d.priceLevel.isEmpty ? '(none)' : d.priceLevel;
          m[k] = (m[k] ?? 0) + 1;
        }
        return m.entries.map((e) => '${e.key}: ${e.value}').join(',  ');
      }()),
      line('Parties (Sundry Debtors)', '${r.debtors.length}'),
      line('Sales ledgers', r.salesLedgers.isEmpty ? '-' : r.salesLedgers.join(', ')),
      line('Purchase ledgers', r.purchaseLedgers.isEmpty ? '-' : r.purchaseLedgers.join(', ')),
      line('Voucher types', [
        for (final v in r.vchTypes)
          if (['Sales', 'Purchase', 'Receipt'].contains(v.$2)) '${v.$1} (${v.$2})',
      ].join(', ')),
      line('Godowns', r.godowns.isEmpty ? '-' : r.godowns.join(', ')),
      const SizedBox(height: 10),
      const Text('First items', style: TextStyle(fontWeight: FontWeight.bold)),
      for (final i in [...r.items.where((i) => i.levels.isNotEmpty), ...r.items.where((i) => i.levels.isEmpty)].take(12))
        Text('•  ${i.name}  ·  ${i.unit}  ·  stock ${qty(i.stock)}  ·  '
            '${i.levels.isEmpty ? 'no rate' : i.levels.entries.map((e) => '${e.key} ${rs(e.value)}').join(', ')}'),
      const SizedBox(height: 10),
      const Text('First parties', style: TextStyle(fontWeight: FontWeight.bold)),
      for (final d in [...r.debtors.where((d) => d.priceLevel.isNotEmpty), ...r.debtors.where((d) => d.priceLevel.isEmpty)].take(10))
        Text('•  ${d.name}  ·  balance ${rs(d.balance.abs() < 0.005 ? 0 : d.balance)}'
            '${d.priceLevel.isEmpty ? '' : '  ·  price level: ${d.priceLevel}'}'),
    ];
  }
}


/// Trial period: these outlets see the bills from the TEST companies in their app.
class _TestBillsTile extends StatefulWidget {
  const _TestBillsTile();

  @override
  State<_TestBillsTile> createState() => _TestBillsTileState();
}

class _TestBillsTileState extends State<_TestBillsTile> {
  List<Map<String, dynamic>> _parties = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await supabase.from('parties').select('id, name, test_bills').eq('active', true).order('name');
      if (mounted) setState(() => _parties = List<Map<String, dynamic>>.from(r as List));
    } catch (e) {
      if (mounted) setState(() => _error = 'Run database update 18 first.');
    }
  }

  List<Map<String, dynamic>> get _on => [for (final p in _parties) if (p['test_bills'] == true) p];

  Future<void> _pick() async {
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => OutletPicker(
        parties: _parties,
        selected: [for (final p in _on) '${p['id']}'],
        title: 'TEST bills in the outlet app',
        noneText: 'Nothing ticked = all outlets see their real bills.',
        someText: 'outlet(s) will see TEST bills.',
        clearLabel: 'None',
      ),
    );
    if (picked == null) return;
    setState(() => _busy = true);
    try {
      await supabase.rpc('set_test_bill_parties', params: {'p_parties': picked});
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Saved. The store computer reads their TEST bills at the next sync.')));
      }
    } catch (e) {
      if (mounted) setState(() => _error = niceError(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(Icons.science_outlined, color: _on.isEmpty ? null : Colors.purple.shade700),
      title: const Text('TEST bills in the outlet app (trial)', style: TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text(_error ??
          (_on.isEmpty
              ? 'Off. Outlets see their real bills.'
              : '${_on.map((p) => p['name']).join(', ')} see bills, ledger and amount due from the TEST companies.')),
      trailing: _busy
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.edit_outlined),
      onTap: _busy || _error != null ? null : _pick,
    );
  }
}


/// ONE-TIME TEST: can Tally hand over its own printed bill as a PDF?
/// Tries a few ways, saves what Tally sends back, and reports the result.
class _TallyPdfTest extends StatefulWidget {
  const _TallyPdfTest();

  @override
  State<_TallyPdfTest> createState() => _TallyPdfTestState();
}

class _TallyPdfTestState extends State<_TallyPdfTest> {
  final _company = TextEditingController(text: 'Classic Food TEST');
  final _no = TextEditingController(text: '3');
  final _type = TextEditingController(text: 'Sales');
  bool _busy = false;
  final _lines = <String>[];

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _lines.clear();
    });
    final url = (await supabase.from('settings').select().eq('key', 'tally_url').maybeSingle())?['value'];
    final t = Tally('${url ?? 'http://localhost:9000'}');
    final now = DateTime.now();
    String ymd(DateTime x) => '${x.year}${x.month.toString().padLeft(2, '0')}${x.day.toString().padLeft(2, '0')}';
    final today = ymd(now);
    String esc(String s) => Tally.esc(s);
    final reports = ['Voucher', 'Printed Invoice', 'Simple Printed Invoice', 'Comprehensive Invoice'];
    final formats = {'PDF': r'$$SysName:PDF', 'HTML': r'$$SysName:HTML'};
    var k = 0;
    for (final r in reports) {
      for (final f in formats.entries) {
        k++;
        setState(() => _lines.add('$k. $r / ${f.key}: asking Tally…'));
        final body = '''<ENVELOPE><HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Data</TYPE><ID>${esc(r)}</ID></HEADER>
<BODY><DESC><STATICVARIABLES>
<SVEXPORTFORMAT>${f.value}</SVEXPORTFORMAT>
<SVCURRENTCOMPANY>${esc(_company.text.trim())}</SVCURRENTCOMPANY>
<SVFROMDATE>$today</SVFROMDATE><SVTODATE>$today</SVTODATE>
<VOUCHERTYPENAME>${esc(_type.text.trim())}</VOUCHERTYPENAME>
<SVVOUCHERTYPENAME>${esc(_type.text.trim())}</SVVOUCHERTYPENAME>
<VOUCHERNUMBER>${esc(_no.text.trim())}</VOUCHERNUMBER>
<SVVOUCHERNUMBER>${esc(_no.text.trim())}</SVVOUCHERNUMBER>
</STATICVARIABLES></DESC></BODY></ENVELOPE>''';
        String res;
        try {
          final b = await t.postBytes(body, timeout: const Duration(seconds: 20));
          final head = String.fromCharCodes(b.take(200)).replaceAll(RegExp(r'\s+'), ' ');
          final isPdf = b.length > 4 && String.fromCharCodes(b.take(4)) == '%PDF';
          final kind = isPdf ? 'PDF!' : (head.toLowerCase().contains('<html') ? 'HTML' : 'other');
          res = '${b.length} bytes, $kind';
          if (isPdf || kind == 'HTML') {
            final path = 'tests/tally_bill_$k.${isPdf ? 'pdf' : 'html'}';
            try {
              await supabase.storage.from('photos').uploadBinary(path, Uint8List.fromList(b),
                  fileOptions: FileOptions(upsert: true, contentType: isPdf ? 'application/pdf' : 'text/html'));
              res += ', saved: ${supabase.storage.from('photos').getPublicUrl(path)}';
            } catch (e) {
              res += ', not saved (${niceError(e)})';
            }
          } else {
            res += ': ${head.length > 120 ? head.substring(0, 120) : head}';
          }
        } catch (e) {
          res = 'error: ${niceError(e)}';
        }
        setState(() => _lines[_lines.length - 1] = '$k. $r / ${f.key}: $res');
        await Future.delayed(const Duration(seconds: 3)); // let Tally breathe
      }
    }
    try {
      await supabase.from('settings').upsert({'key': 'pdf_test', 'value': _lines.join('\n')});
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.blueGrey.shade50,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Test: can Tally give its bill as a PDF? (one-time test)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(flex: 3, child: TextField(controller: _company, decoration: const InputDecoration(labelText: 'Company in Tally'))),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: TextField(controller: _type, decoration: const InputDecoration(labelText: 'Voucher type'))),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: _no, decoration: const InputDecoration(labelText: 'Bill no.'))),
            const SizedBox(width: 8),
            FilledButton(onPressed: _busy ? null : _run, child: Text(_busy ? 'Testing…' : 'Test Tally PDF')),
          ]),
          const SizedBox(height: 6),
          Text('Uses a bill of TODAY. Takes about 1 minute. Nothing is changed in Tally.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
          for (final l in _lines) SelectableText(l, style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}

/// "20:00" → "8:00 PM"
String _time12(String hhmm) {
  final p = hhmm.split(':');
  final h = int.tryParse(p[0]) ?? 20, m = int.tryParse(p.length > 1 ? p[1] : '0') ?? 0;
  return '${h % 12 == 0 ? 12 : h % 12}:${m.toString().padLeft(2, '0')} ${h < 12 ? 'AM' : 'PM'}';
}
