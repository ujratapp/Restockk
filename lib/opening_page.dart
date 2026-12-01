import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'config.dart';
import 'home.dart';
import 'orders_page.dart' show OrderDetailPage;

const _states = [
  'Rajasthan', 'Madhya Pradesh', 'Gujarat', 'Maharashtra', 'Bihar', 'Uttar Pradesh', 'Haryana', 'Delhi',
  'Punjab', 'Chhattisgarh', 'Karnataka', 'Telangana', 'West Bengal', 'Jharkhand', 'Odisha', 'Goa', 'Other',
];

/// Store: checklists of goods for new outlets (drafts and done).
class OpeningListPage extends StatefulWidget {
  const OpeningListPage({super.key});

  @override
  State<OpeningListPage> createState() => _OpeningListPageState();
}

class _OpeningListPageState extends State<OpeningListPage> {
  List<Map<String, dynamic>> _kits = [];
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
      _kits = List<Map<String, dynamic>>.from(await supabase
          .from('opening_kits')
          .select('*, parties(name), orders(order_no, status, total)')
          .order('updated_at', ascending: false)
          .limit(100));
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open([Map<String, dynamic>? kit]) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => OpeningKitPage(kit: kit)));
    _load();
  }

  Future<void> _delete(Map<String, dynamic> k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this draft?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await supabase.from('opening_kits').delete().eq('id', k['id']);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
    _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('New outlet goods'),
          actions: [IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load)],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _open(),
          icon: const Icon(Icons.playlist_add_check),
          label: const Text('Start new checklist'),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!))
                : _kits.isEmpty
                    ? const Center(
                        child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('No checklists yet.\nTap "Start new checklist" when a new outlet is opening.',
                            textAlign: TextAlign.center, style: TextStyle(fontSize: 16)),
                      ))
                    : ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
                        for (final k in _kits)
                          Card(
                            child: ListTile(
                              leading: Icon(
                                k['status'] == 'ordered' ? Icons.check_circle : Icons.edit_note,
                                color: k['status'] == 'ordered' ? Colors.green.shade700 : Colors.orange.shade800,
                              ),
                              title: Text('${k['parties']?['name'] ?? '(outlet not chosen yet)'}',
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(k['status'] == 'ordered'
                                  ? 'Order #${k['orders']?['order_no'] ?? ''}  ·  ${rs(k['orders']?['total'])}  ·  ${when(k['updated_at'])}'
                                  : 'Draft  ·  last saved ${when(k['updated_at'])}'
                                      '${k['created_by'] != null ? '  ·  ${k['created_by']}' : ''}'),
                              trailing: k['status'] == 'ordered'
                                  ? const Icon(Icons.chevron_right)
                                  : IconButton(
                                      tooltip: 'Delete draft',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => _delete(k),
                                    ),
                              onTap: () => _open(k),
                            ),
                          ),
                      ]),
      );
}

/// The checklist for one new outlet: blank quantities, only in-stock store items can be filled.
class OpeningKitPage extends StatefulWidget {
  final Map<String, dynamic>? kit;
  const OpeningKitPage({super.key, this.kit});

  @override
  State<OpeningKitPage> createState() => _OpeningKitPageState();
}

class _OpeningKitPageState extends State<OpeningKitPage> {
  List<Map<String, dynamic>> _lines = [];
  List<Map<String, dynamic>> _parties = [];
  List<Map<String, dynamic>> _allItems = [];
  bool _loading = true, _busy = false, _dirty = false;
  String? _error;

  String? _kitId;
  String _status = 'draft';
  String? _orderId;
  String? _partyId;

  // saved in opening_kits.data
  final Map<String, double> _qty = {}; // "lineId|itemId"
  final Map<String, double> _rate = {}; // itemId (only when the item has no price)
  final Map<String, bool> _done = {}; // lineId (lines not from the store)
  final Map<String, String> _notes = {}; // lineId
  final Map<String, List<String>> _extra = {}; // lineId -> extra item ids for this outlet
  final _note = TextEditingController();
  final _search = TextEditingController();
  final Map<String, TextEditingController> _ctl = {};
  Timer? _saveTimer;

  bool get _locked => _status == 'ordered';

  @override
  void initState() {
    super.initState();
    final k = widget.kit;
    if (k != null) {
      _kitId = '${k['id']}';
      _status = '${k['status']}';
      _orderId = k['order_id']?.toString();
      _partyId = k['party_id']?.toString();
      final d = Map<String, dynamic>.from(k['data'] as Map? ?? {});
      (d['qty'] as Map? ?? {}).forEach((a, b) => _qty['$a'] = n(b));
      (d['rate'] as Map? ?? {}).forEach((a, b) => _rate['$a'] = n(b));
      (d['done'] as Map? ?? {}).forEach((a, b) => _done['$a'] = b == true);
      (d['notes'] as Map? ?? {}).forEach((a, b) => _notes['$a'] = '$b');
      (d['extra'] as Map? ?? {}).forEach((a, b) => _extra['$a'] = [for (final x in (b as List? ?? [])) '$x']);
      _note.text = '${d['note'] ?? ''}';
    }
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_dirty && !_locked) _save(quiet: true);
    for (final c in _ctl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Future.wait<dynamic>([
        supabase.rpc('kit_catalog'),
        supabase.from('parties').select('id, name, tally_ledger, phone').order('name'),
        supabase
            .from('items')
            .select('id, name, unit, rate, stock_qty, on_request, category, firms(name)')
            .eq('visible', true)
            .order('name'),
      ]);
      _lines = [for (final x in (res[0] as List)) Map<String, dynamic>.from(x as Map)];
      _parties = List<Map<String, dynamic>>.from(res[1] as List);
      _allItems = List<Map<String, dynamic>>.from(res[2] as List);
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Map<String, dynamic> get _data => {
        'qty': _qty,
        'rate': _rate,
        'done': _done,
        'notes': _notes,
        'extra': _extra,
        'note': _note.text,
      };

  void _changed() {
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () => _save(quiet: true));
    setState(() {});
  }

  Future<void> _save({bool quiet = false}) async {
    if (_locked) return;
    _saveTimer?.cancel();
    try {
      final row = {
        'party_id': _partyId,
        'data': _data,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'created_by': Me.name,
      };
      if (_kitId == null) {
        final r = await supabase.from('opening_kits').insert(row).select('id').single();
        _kitId = '${r['id']}';
      } else {
        await supabase.from('opening_kits').update(row).eq('id', _kitId!);
      }
      _dirty = false;
      if (!quiet && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Draft saved.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not saved: ${niceError(e)}')));
      }
    }
  }

  // ---------- items of a line ----------
  List<Map<String, dynamic>> _itemsOf(Map<String, dynamic> line) {
    final list = [for (final x in (line['items'] as List? ?? [])) Map<String, dynamic>.from(x as Map)];
    for (final id in _extra['${line['id']}'] ?? const <String>[]) {
      if (list.any((x) => '${x['id']}' == id)) continue;
      final it = _allItems.where((x) => '${x['id']}' == id).firstOrNull;
      if (it != null) {
        list.add({
          'id': it['id'],
          'name': it['name'],
          'firm': it['firms']?['name'],
          'unit': it['unit'],
          'rate': it['rate'],
          'stock': it['stock_qty'],
          'on_request': it['on_request'],
          'machine': '${it['category'] ?? ''}'.toLowerCase().startsWith('machine'),
        });
      }
    }
    return list;
  }

  bool _usable(Map<String, dynamic> it) => n(it['stock']) > 0 || it['on_request'] == true || it['machine'] == true;

  String _key(Map<String, dynamic> line, Map<String, dynamic> it) => '${line['id']}|${it['id']}';

  TextEditingController _c(String key, double? v) => _ctl.putIfAbsent(
      key, () => TextEditingController(text: v == null || v == 0 ? '' : qty(v)));

  bool _lineFilled(Map<String, dynamic> line) {
    final items = _itemsOf(line);
    if (items.isEmpty) return _done['${line['id']}'] == true;
    return items.any((it) => (_qty[_key(line, it)] ?? 0) > 0) || _done['${line['id']}'] == true;
  }

  /// item id -> (item, total qty)
  Map<String, (Map<String, dynamic>, double)> get _orderLines {
    final out = <String, (Map<String, dynamic>, double)>{};
    for (final l in _lines) {
      for (final it in _itemsOf(l)) {
        final q = _qty[_key(l, it)] ?? 0;
        if (q <= 0 || !_usable(it)) continue;
        final id = '${it['id']}';
        out[id] = (it, (out[id]?.$2 ?? 0) + q);
      }
    }
    return out;
  }

  double _priceOf(Map<String, dynamic> it) => n(it['rate']) > 0 ? n(it['rate']) : (_rate['${it['id']}'] ?? 0);

  double get _total => _orderLines.values.fold(0, (t, x) => t + x.$2 * _priceOf(x.$1));

  // ---------- outlet ----------
  String get _partyName =>
      '${_parties.where((p) => '${p['id']}' == _partyId).firstOrNull?['name'] ?? ''}';

  Future<void> _chooseParty() async {
    final search = TextEditingController();
    final picked = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final w = search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty);
        final shown = _parties.where((p) => w.every('${p['name']}'.toLowerCase().contains)).toList();
        return AlertDialog(
          title: const Text('Which outlet?'),
          content: SizedBox(
            width: 420,
            height: 480,
            child: Column(children: [
              FilledButton.tonalIcon(
                onPressed: () => Navigator.pop(c, '+new'),
                icon: const Icon(Icons.add_business_outlined),
                label: const Text('New outlet (not in Tally yet)'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: search,
                autofocus: true,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search', isDense: true),
              ),
              Expanded(
                child: ListView(children: [
                  for (final p in shown)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.storefront_outlined),
                      title: Text('${p['name']}'),
                      onTap: () => Navigator.pop(c, '${p['id']}'),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        );
      }),
    );
    if (picked == null) return;
    if (picked == '+new') {
      final id = await _newOutlet();
      if (id == null) return;
      _partyId = id;
    } else {
      _partyId = picked;
    }
    _changed();
  }

  Future<String?> _newOutlet() async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final address = TextEditingController();
    final gstin = TextEditingController();
    final limit = TextEditingController(text: '50000');
    String state = 'Rajasthan';
    String? error;
    bool busy = false;
    return showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('New outlet'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(
                    labelText: 'Outlet name (as it should be in Tally)',
                    helperText: 'e.g. Jaipur Malviya Nagar Wrapstick',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(controller: phone, decoration: const InputDecoration(labelText: 'Phone')),
                const SizedBox(height: 10),
                TextField(
                  controller: address,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Address'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: state,
                  decoration: const InputDecoration(labelText: 'State'),
                  items: [for (final s in _states) DropdownMenuItem(value: s, child: Text(s))],
                  onChanged: (v) => state = v ?? state,
                ),
                const SizedBox(height: 10),
                TextField(controller: gstin, decoration: const InputDecoration(labelText: 'GSTIN (if any)')),
                const SizedBox(height: 10),
                TextField(
                  controller: limit,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Credit limit ₹'),
                ),
                const SizedBox(height: 12),
                Text(
                  'Restockk creates this outlet\'s ledger in Tally (under Sundry Debtors) by itself, '
                  'when its first bill goes to Tally.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final nm = name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
                      if (nm.length < 3) {
                        set(() => error = 'Enter the outlet name.');
                        return;
                      }
                      final same = _parties.where((p) =>
                          '${p['name']}'.toLowerCase() == nm.toLowerCase() ||
                          '${p['tally_ledger'] ?? ''}'.toLowerCase() == nm.toLowerCase());
                      if (same.isNotEmpty) {
                        set(() => error = 'This outlet already exists. Choose it from the list.');
                        return;
                      }
                      set(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        final r = await supabase
                            .from('parties')
                            .insert({
                              'name': nm,
                              'tally_ledger': nm,
                              'phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
                              'address': address.text.trim().isEmpty ? null : address.text.trim(),
                              'state': state == 'Other' ? null : state,
                              'gstin': gstin.text.trim().isEmpty ? null : gstin.text.trim().toUpperCase(),
                              'credit_limit': double.tryParse(limit.text.replaceAll(',', '').trim()),
                            })
                            .select('id, name, tally_ledger, phone')
                            .single();
                        _parties.add(Map<String, dynamic>.from(r));
                        _parties.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
                        if (c.mounted) Navigator.pop(c, '${r['id']}');
                      } catch (e) {
                        set(() {
                          error = niceError(e);
                          busy = false;
                        });
                      }
                    },
              child: const Text('Add outlet'),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- extra items / checklist changes ----------
  Future<Map<String, dynamic>?> _pickItem() async {
    final search = TextEditingController();
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final w = search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty);
        final shown = w.isEmpty
            ? <Map<String, dynamic>>[]
            : _allItems.where((i) => w.every('${i['name']}'.toLowerCase().contains)).take(60).toList();
        return AlertDialog(
          title: const Text('Add a store item'),
          content: SizedBox(
            width: 440,
            height: 460,
            child: Column(children: [
              TextField(
                controller: search,
                autofocus: true,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Type the item name'),
              ),
              Expanded(
                child: ListView(children: [
                  for (final i in shown)
                    ListTile(
                      dense: true,
                      title: Text('${i['name']}'),
                      subtitle: Text('${i['firms']?['name'] ?? ''}  ·  stock ${qty(i['stock_qty'])} ${i['unit'] ?? ''}'),
                      onTap: () => Navigator.pop(c, i),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        );
      }),
    );
  }

  Future<void> _lineMenu(Map<String, dynamic> line, String action) async {
    final id = '${line['id']}';
    try {
      if (action == 'add') {
        final it = await _pickItem();
        if (it == null) return;
        (_extra[id] ??= []).add('${it['id']}');
        _changed();
      } else if (action == 'always') {
        final it = await _pickItem();
        if (it == null) return;
        final ids = {...[for (final x in (line['item_ids'] as List? ?? [])) '$x'], '${it['id']}'}.toList();
        await supabase.from('kit_lines').update({'item_ids': ids}).eq('id', id);
        await _load();
      } else if (action == 'remove') {
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('Remove "${line['name']}" from the checklist?'),
            content: const Text('It will not show for future outlets either.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
            ],
          ),
        );
        if (ok != true) return;
        await supabase.from('kit_lines').update({'active': false}).eq('id', id);
        await _load();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  Future<void> _addLine(String section) async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Add to "$section"'),
        content: TextField(
          controller: name,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Checklist line (e.g. Hand Gloves)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    final inSection = _lines.where((l) => l['section'] == section);
    final sort = inSection.isEmpty ? 9000 : inSection.map((l) => (l['sort'] as num).toInt()).reduce((a, b) => a > b ? a : b) + 1;
    try {
      await supabase.from('kit_lines').insert({
        'section': section,
        'name': name.text.trim(),
        'sort': sort,
        'patterns': ['%${name.text.trim().toLowerCase()}%'],
      });
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  // ---------- copy from an earlier outlet ----------
  Future<void> _copyEarlier() async {
    try {
      final kits = List<Map<String, dynamic>>.from(await supabase
          .from('opening_kits')
          .select('id, data, updated_at, parties(name)')
          .neq('id', _kitId ?? '00000000-0000-0000-0000-000000000000')
          .order('updated_at', ascending: false)
          .limit(30));
      if (!mounted) return;
      if (kits.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No earlier checklist yet.')));
        return;
      }
      final k = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (c) => SimpleDialog(
          title: const Text('Copy quantities from'),
          children: [
            for (final kk in kits)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, kk),
                child: Text('${kk['parties']?['name'] ?? '(no outlet)'}  ·  ${when(kk['updated_at'])}'),
              ),
          ],
        ),
      );
      if (k == null) return;
      final d = Map<String, dynamic>.from(k['data'] as Map? ?? {});
      _qty.clear();
      for (final c in _ctl.values) {
        c.text = '';
      }
      (d['qty'] as Map? ?? {}).forEach((a, b) {
        _qty['$a'] = n(b);
        _ctl['$a']?.text = n(b) == 0 ? '' : qty(n(b));
      });
      (d['extra'] as Map? ?? {}).forEach((a, b) => _extra['$a'] = [for (final x in (b as List? ?? [])) '$x']);
      _changed();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Quantities copied. Items out of stock now are left out of the order.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  // ---------- printable checklist ----------
  Future<void> _print() async {
    final doc = pw.Document();
    final sections = <String, List<Map<String, dynamic>>>{};
    for (final l in _lines) {
      (sections['${l['section']}'] ??= []).add(l);
    }
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('Wrapstick  ·  Opening goods checklist',
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        pw.Text('Outlet: ${_partyName.isEmpty ? '-' : _partyName}     Date: ${when(DateTime.now().toIso8601String())}'),
        pw.SizedBox(height: 8),
      ]),
      build: (_) => [
        for (final s in sections.entries) ...[
          pw.Container(
            margin: const pw.EdgeInsets.only(top: 8, bottom: 2),
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            color: PdfColors.grey300,
            child: pw.Text(s.key, style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          ),
          for (final l in s.value) ...[
            () {
              final items = _itemsOf(l);
              final filled = [
                for (final it in items)
                  if ((_qty[_key(l, it)] ?? 0) > 0) '${it['name']}: ${qty(_qty[_key(l, it)])} ${it['unit'] ?? ''}',
              ];
              final note = _notes['${l['id']}'] ?? '';
              final tick = filled.isNotEmpty || _done['${l['id']}'] == true;
              return pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Container(
                    width: 10,
                    height: 10,
                    margin: const pw.EdgeInsets.only(top: 1, right: 6),
                    decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.8)),
                    child: tick ? pw.Center(child: pw.Text('x', style: const pw.TextStyle(fontSize: 8))) : null,
                  ),
                  pw.SizedBox(width: 170, child: pw.Text('${l['name']}', style: const pw.TextStyle(fontSize: 10))),
                  pw.Expanded(
                    child: pw.Text(
                      [...filled, if (note.isNotEmpty) note].join('  ·  '),
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ),
                ]),
              );
            }(),
          ],
        ],
        pw.SizedBox(height: 24),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text('Checked by: ____________'),
          pw.Text('Received by (outlet): ____________'),
        ]),
      ],
    ));
    final bytes = await doc.save();
    await Printing.sharePdf(bytes: bytes, filename: 'Opening_checklist_${_partyName.replaceAll(' ', '_')}.pdf');
  }

  // ---------- make the order ----------
  Future<void> _createOrder() async {
    if (_partyId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Choose the outlet first.')));
      return;
    }
    final lines = _orderLines;
    if (lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter at least one quantity.')));
      return;
    }
    final noPrice = [
      for (final x in lines.values)
        if (_priceOf(x.$1) <= 0) '${x.$1['name']}',
    ];
    if (noPrice.isNotEmpty) {
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Price missing'),
          content: Text('Enter the price for:\n• ${noPrice.join('\n• ')}'),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
      return;
    }
    final empty = [
      for (final l in _lines)
        if (!_lineFilled(l)) '${l['name']}',
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Create the order for $_partyName?'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${lines.length} items  ·  ${rs(_total)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              const Text('It is approved straight away: the packer gets it, the challan prints at packing '
                  'and the Tally bill is made.'),
              if (empty.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('${empty.length} checklist lines are still empty:',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.orange.shade900)),
                const SizedBox(height: 4),
                Text(empty.join(', '), style: const TextStyle(fontSize: 13)),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Go back and check')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create order')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await _save(quiet: true);
      final r = Map<String, dynamic>.from(await supabase.rpc('kit_place_order', params: {
        'p_kit': _kitId,
        'p_party': _partyId,
        'p_lines': [
          for (final x in lines.values)
            {'item_id': x.$1['id'], 'qty': x.$2, 'rate': n(x.$1['rate']) > 0 ? 0 : _priceOf(x.$1)},
        ],
        'p_note': _note.text,
      }) as Map);
      _status = 'ordered';
      _orderId = '${r['id']}';
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.check_circle, color: Colors.green.shade700, size: 48),
          title: Text('Order #${r['order_no']} made'),
          content: Text('${rs(r['total'])}  ·  approved.\nThe packer can start packing now.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
    if (mounted) setState(() => _busy = false);
  }

  // ---------- screen ----------
  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_error != null) {
      return Scaffold(appBar: AppBar(title: const Text('New outlet goods')), body: Center(child: Text(_error!)));
    }
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final sections = <String, List<Map<String, dynamic>>>{};
    for (final l in _lines) {
      final hay = '${l['section']} ${l['name']} ${_itemsOf(l).map((i) => i['name']).join(' ')}'.toLowerCase();
      if (!words.every(hay.contains)) continue;
      (sections['${l['section']}'] ??= []).add(l);
    }
    final filled = _lines.where(_lineFilled).length;
    return Scaffold(
      appBar: AppBar(
        title: Text(_partyName.isEmpty ? 'New outlet goods' : _partyName),
        actions: [
          IconButton(tooltip: 'Print / share checklist', icon: const Icon(Icons.print_outlined), onPressed: _print),
          if (!_locked)
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'copy') _copyEarlier();
                if (v == 'save') _save();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'save', child: Text('Save draft now')),
                PopupMenuItem(value: 'copy', child: Text('Copy quantities from an earlier outlet')),
              ],
            ),
        ],
      ),
      body: Column(children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Column(children: [
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _locked ? null : _chooseParty,
                    icon: const Icon(Icons.storefront_outlined),
                    label: Text(_partyName.isEmpty ? 'Select new outlet' : _partyName,
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
                const SizedBox(width: 10),
                Text('$filled / ${_lines.length} lines', style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
              const SizedBox(height: 8),
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search), hintText: 'Search the checklist', isDense: true),
              ),
              if (_locked)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Icon(Icons.lock_outline, color: Colors.green.shade700),
                    const SizedBox(width: 6),
                    const Expanded(child: Text('Order made. This checklist is now locked.')),
                    if (_orderId != null)
                      TextButton(
                        onPressed: () => Navigator.push(context,
                            MaterialPageRoute(builder: (_) => OrderDetailPage(orderId: _orderId!))),
                        child: const Text('Open order'),
                      ),
                  ]),
                ),
            ]),
          ),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(10, 6, 10, 110), children: [
            for (final s in sections.entries)
              Card(
                child: ExpansionTile(
                  initiallyExpanded: true,
                  title: Text(s.key, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  subtitle: Text('${s.value.where(_lineFilled).length} of ${s.value.length} done'),
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  children: [
                    for (final l in s.value) _line(l),
                    if (!_locked)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => _addLine(s.key),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Add a line to this section'),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              enabled: !_locked,
              maxLines: 2,
              onChanged: (_) => _changed(),
              decoration: const InputDecoration(labelText: 'Note for the order (optional)'),
            ),
          ]),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Material(
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Row(children: [
              Expanded(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${_orderLines.length} items', style: TextStyle(color: Colors.grey.shade700)),
                  Text(rs(_total), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                ]),
              ),
              if (!_locked)
                _busy
                    ? const CircularProgressIndicator()
                    : FilledButton.icon(
                        onPressed: _createOrder,
                        icon: const Icon(Icons.receipt_long),
                        label: const Text('Create order'),
                      ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _line(Map<String, dynamic> l) {
    final id = '${l['id']}';
    final items = _itemsOf(l);
    final done = _lineFilled(l);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        border: Border.all(color: done ? Colors.green.shade300 : Colors.grey.shade300),
        borderRadius: BorderRadius.circular(10),
        color: done ? Colors.green.shade50.withValues(alpha: 0.5) : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 20, color: done ? Colors.green.shade700 : Colors.grey),
          const SizedBox(width: 8),
          Expanded(child: Text('${l['name']}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
          if (items.isEmpty)
            const Text('not from store', style: TextStyle(fontSize: 12, color: Colors.grey)),
          if (!_locked)
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: const Icon(Icons.more_vert, size: 20),
              onSelected: (v) => _lineMenu(l, v),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'add', child: Text('Add another store item (this outlet)')),
                if (Me.isStaff) const PopupMenuItem(value: 'always', child: Text('Always show a store item here')),
                if (Me.isStaff) const PopupMenuItem(value: 'remove', child: Text('Remove this line from checklist')),
              ],
            ),
        ]),
        if (items.isEmpty)
          Row(children: [
            Checkbox(
              value: _done[id] == true,
              onChanged: _locked
                  ? null
                  : (v) {
                      _done[id] = v == true;
                      _changed();
                    },
            ),
            const Text('Arranged'),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _ctl.putIfAbsent('note|$id', () => TextEditingController(text: _notes[id] ?? '')),
                enabled: !_locked,
                onChanged: (v) {
                  _notes[id] = v;
                  _changed();
                },
                decoration: const InputDecoration(hintText: 'Note (qty, bought locally…)', isDense: true),
              ),
            ),
          ]),
        for (final it in items) _itemRow(l, it),
      ]),
    );
  }

  Widget _itemRow(Map<String, dynamic> l, Map<String, dynamic> it) {
    final key = _key(l, it);
    final usable = _usable(it);
    final noPrice = n(it['rate']) <= 0;
    final stock = n(it['stock']);
    return Padding(
      padding: const EdgeInsets.only(left: 28, top: 4, right: 8),
      child: Opacity(
        opacity: usable ? 1 : 0.45,
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${it['name']}', style: const TextStyle(fontSize: 14)),
              Text(
                [
                  '${it['firm'] ?? ''}',
                  if (it['machine'] == true)
                    'machine'
                  else if (it['on_request'] == true)
                    'on request'
                  else if (stock > 0)
                    'stock ${qty(stock)} ${it['unit'] ?? ''}'
                  else
                    'out of stock',
                  if (!noPrice) '${rs(it['rate'])}/${it['unit'] ?? ''}',
                ].where((x) => x.isNotEmpty).join('  ·  '),
                style: TextStyle(
                  fontSize: 12,
                  color: usable ? (stock > 0 ? Colors.green.shade800 : Colors.grey.shade700) : Colors.red.shade700,
                ),
              ),
            ]),
          ),
          if (usable && noPrice)
            SizedBox(
              width: 90,
              child: TextField(
                controller: _c('rate|${it['id']}', _rate['${it['id']}']),
                enabled: !_locked,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (v) {
                  _rate['${it['id']}'] = double.tryParse(v.trim()) ?? 0;
                  _changed();
                },
                decoration: const InputDecoration(labelText: 'Price ₹', isDense: true),
              ),
            ),
          const SizedBox(width: 8),
          SizedBox(
            width: 90,
            child: TextField(
              controller: _c(key, _qty[key]),
              enabled: usable && !_locked,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (v) {
                final q = double.tryParse(v.trim()) ?? 0;
                if (q > 0) {
                  _qty[key] = q;
                } else {
                  _qty.remove(key);
                }
                _changed();
              },
              decoration: InputDecoration(
                labelText: 'Qty',
                isDense: true,
                errorText: usable && stock > 0 && !(it['on_request'] == true) && (_qty[key] ?? 0) > stock
                    ? 'only ${qty(stock)}'
                    : null,
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
