import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'bus_alarm.dart';
import 'config.dart';
import 'prefs.dart';

// =====================================================================
// LOCAL SUPPLIERS (owner only)
// Kirana, eggs, milk & paneer… supply Wrapstick QSR and Wrapstick 1 No. and are paid every ~15 days.
// Photograph their slips → the slip reader reads them → sums and rates are checked against
// the supplier's usual rates → saved in a ledger. Payments reduce the outstanding.
// When the outstanding reaches the supplier's limit: red "Pay now" + phone notification.
// Database: update 30 (ls_* tables, owner only). Reader: edge function "read-slip".
// =====================================================================

const _red = Color(0xFFC62828);
const _green = Color(0xFF2E7D32);
const _amber = Color(0xFFB26A00);
final _dfShort = DateFormat('d MMM');
final _dfLong = DateFormat('d MMM yyyy');

String _ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
DateTime? _date(dynamic v) => v == null ? null : DateTime.tryParse('$v');

/// "Pay now" notification: once a day per supplier, when the owner's app loads the list
Future<void> _payAlerts(List<Map<String, dynamic>> list) async {
  final today = _ymd(DateTime.now());
  for (final s in list.where((s) => s['over_limit'] == true)) {
    final key = 'ls_alert_${s['id']}';
    if (Prefs.text(key) == today) continue;
    await Prefs.setText(key, today);
    await BusAlarm.alert(
      9100000 + (s['name'].hashCode & 0xFFFF),
      'Pay ${s['name']}',
      'Outstanding ${rs(s['outstanding'])} has reached the limit of ${rs(s['pay_limit'])}.',
    );
  }
}

/// Count of suppliers over their limit (for the red badge on the tab)
Future<int> localSuppliersDue() async {
  try {
    final r = await supabase.from('ls_balance').select('id, name, outstanding, pay_limit, over_limit').eq('active', true);
    final list = List<Map<String, dynamic>>.from(r as List);
    await _payAlerts(list);
    return list.where((s) => s['over_limit'] == true).length;
  } catch (_) {
    return 0;
  }
}

class LocalSuppliersPage extends StatefulWidget {
  const LocalSuppliersPage({super.key});

  @override
  State<LocalSuppliersPage> createState() => _LocalSuppliersPageState();
}

class _LocalSuppliersPageState extends State<LocalSuppliersPage> {
  List<Map<String, dynamic>> _list = [];
  bool _loading = true;
  String? _error;
  bool _showOff = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await supabase.from('ls_balance').select().order('name');
      _list = List<Map<String, dynamic>>.from(r as List);
      _list.sort((a, b) {
        final o = (b['over_limit'] == true ? 1 : 0) - (a['over_limit'] == true ? 1 : 0);
        return o != 0 ? o : n(b['outstanding']).compareTo(n(a['outstanding']));
      });
      _error = null;
      _payAlerts(_list.where((s) => s['active'] == true).toList());
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final shown = _list.where((s) => _showOff || s['active'] == true).toList();
    final total = _list.where((s) => s['active'] == true).fold<double>(0, (a, s) => a + n(s['outstanding']));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Local suppliers'),
        actions: [
          IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (v) => setState(() => _showOff = !_showOff),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: 'off', checked: _showOff, child: const Text('Show switched-off suppliers')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          if (await editSupplier(context, null) == true) _load();
        },
        icon: const Icon(Icons.add),
        label: const Text('Supplier'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 90), children: [
                if (_error != null)
                  Card(color: Colors.red.shade50, child: Padding(padding: const EdgeInsets.all(12), child: Text(_error!))),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      const Icon(Icons.account_balance_wallet_outlined, size: 30),
                      const SizedBox(width: 12),
                      const Expanded(child: Text('Total to pay\n(local suppliers)', style: TextStyle(fontSize: 13))),
                      Text(rs(total), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                    ]),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 6, 4, 6),
                  child: Text('Only you (owner) can see this. Photograph a supplier\'s slip → it is read and checked → added to their account.',
                      style: TextStyle(fontSize: 12, color: Colors.black54)),
                ),
                for (final s in shown) _card(s),
                if (shown.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No suppliers yet.'))),
              ]),
            ),
    );
  }

  Widget _card(Map<String, dynamic> s) {
    final out = n(s['outstanding']), lim = n(s['pay_limit']);
    final over = s['over_limit'] == true;
    final frac = lim > 0 ? (out / lim).clamp(0.0, 1.0) : 0.0;
    final off = s['active'] != true;
    return Card(
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14), side: BorderSide(color: over ? _red : Colors.transparent, width: 2)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => SupplierLedgerPage(supplierId: '${s['id']}')));
          _load();
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text('${s['name']}${off ? '  (off)' : ''}',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: off ? Colors.black45 : null)),
              ),
              if (over)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: _red, borderRadius: BorderRadius.circular(20)),
                  child: const Text('PAY NOW', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                ),
            ]),
            const SizedBox(height: 6),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(rs(out), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: over ? _red : null)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(lim > 0 ? 'of ${rs(lim)} limit' : 'no limit set',
                    style: const TextStyle(color: Colors.black54, fontSize: 13)),
              ),
            ]),
            if (lim > 0) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: frac,
                  minHeight: 7,
                  backgroundColor: Colors.black12,
                  color: over ? _red : (frac > .8 ? _amber : _green),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              [
                '${s['slips'] ?? 0} slips',
                if (s['last_slip'] != null) 'last slip ${_dfShort.format(_date(s['last_slip'])!)}',
                s['last_paid'] != null ? 'last paid ${_dfShort.format(_date(s['last_paid'])!)}' : 'not paid yet',
              ].join('  ·  '),
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ]),
        ),
      ),
    );
  }
}

/// add / edit a supplier (name, phone, limit, payment cycle, outlets, notes, on/off)
Future<bool?> editSupplier(BuildContext context, Map<String, dynamic>? s) async {
  final name = TextEditingController(text: '${s?['name'] ?? ''}');
  final phone = TextEditingController(text: '${s?['phone'] ?? ''}');
  final lim = TextEditingController(text: s == null || n(s['pay_limit']) == 0 ? '' : qty(s['pay_limit']));
  final days = TextEditingController(text: '${s?['pay_days'] ?? 15}');
  final outlets = TextEditingController(text: '${s?['outlets'] ?? 'Wrapstick QSR, Wrapstick 1 No.'}');
  final notes = TextEditingController(text: '${s?['notes'] ?? ''}');
  var active = s == null || s['active'] == true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text(s == null ? 'New local supplier' : 'Edit supplier'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name')),
              TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone (optional)')),
              TextField(
                controller: lim,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Pay when outstanding reaches ₹', helperText: 'You get a "Pay now" alert at this amount'),
              ),
              TextField(controller: days, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Usually paid every (days)')),
              TextField(controller: outlets, decoration: const InputDecoration(labelText: 'Supplies outlets (comma separated)')),
              TextField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notes (optional)')),
              if (s != null)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Active'),
                  subtitle: const Text('Switch off a supplier you no longer use (the account stays)'),
                  value: active,
                  onChanged: (v) => set(() => active = v),
                ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    ),
  );
  if (ok != true || name.text.trim().isEmpty) return false;
  final row = {
    'name': name.text.trim(),
    'phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
    'pay_limit': double.tryParse(lim.text.trim()) ?? 0,
    'pay_days': int.tryParse(days.text.trim()) ?? 15,
    'outlets': outlets.text.trim().isEmpty ? 'Wrapstick QSR, Wrapstick 1 No.' : outlets.text.trim(),
    'notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
    'active': active,
  };
  try {
    if (s == null) {
      await supabase.from('ls_suppliers').insert(row);
    } else {
      await supabase.from('ls_suppliers').update(row).eq('id', s['id']);
    }
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$e'.contains('duplicate') ? 'A supplier with this name already exists.' : 'Could not save: $e')));
    }
    return false;
  }
}

// ===================== ONE SUPPLIER: ledger =====================
class SupplierLedgerPage extends StatefulWidget {
  final String supplierId;
  const SupplierLedgerPage({super.key, required this.supplierId});

  @override
  State<SupplierLedgerPage> createState() => _SupplierLedgerPageState();
}

class _SupplierLedgerPageState extends State<SupplierLedgerPage> {
  Map<String, dynamic>? _s;
  List<Map<String, dynamic>> _slips = [], _pays = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([
        supabase.from('ls_balance').select().eq('id', widget.supplierId).single(),
        supabase.from('ls_slips').select().eq('supplier_id', widget.supplierId).order('slip_date', ascending: false).limit(300),
        supabase.from('ls_payments').select().eq('supplier_id', widget.supplierId).order('paid_on', ascending: false).limit(300),
      ]);
      _s = Map<String, dynamic>.from(r[0] as Map);
      _slips = List<Map<String, dynamic>>.from(r[1] as List);
      _pays = List<Map<String, dynamic>>.from(r[2] as List);
      _error = null;
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _addSlip() async {
    final saved = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => AddSlipPage(supplier: _s!)));
    if (saved == true) _load();
  }

  Future<void> _addPayment() async {
    final amt = TextEditingController(text: n(_s?['outstanding']) > 0 ? qty(_s!['outstanding']) : '');
    final note = TextEditingController();
    var when = DateTime.now();
    var mode = 'Cash';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Paid to ${_s!['name']}'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: amt,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount ₹', prefixIcon: Icon(Icons.currency_rupee)),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 6, children: [
                for (final m in const ['Cash', 'UPI', 'Bank'])
                  ChoiceChip(label: Text(m), selected: mode == m, onSelected: (_) => set(() => mode = m)),
              ]),
              TextButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                      context: c, initialDate: when, firstDate: DateTime(2025), lastDate: DateTime.now().add(const Duration(days: 1)));
                  if (d != null) set(() => when = d);
                },
                icon: const Icon(Icons.event),
                label: Text(_dfLong.format(when)),
              ),
              TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save payment')),
          ],
        ),
      ),
    );
    final a = double.tryParse(amt.text.trim()) ?? 0;
    if (ok != true || a <= 0) return;
    try {
      await supabase.from('ls_payments').insert({
        'supplier_id': widget.supplierId,
        'paid_on': _ymd(when),
        'amount': a,
        'mode': mode,
        'note': note.text.trim().isEmpty ? null : note.text.trim(),
      });
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
    }
  }

  Future<void> _deletePayment(Map<String, dynamic> p) async {
    final ok = await _sure(context, 'Delete this payment?', '${rs(p['amount'])} on ${_dfLong.format(_date(p['paid_on'])!)}');
    if (!ok) return;
    await supabase.from('ls_payments').delete().eq('id', p['id']);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    // ledger: newest first, with the balance after each entry
    final rows = <(DateTime, String, Map<String, dynamic>)>[
      for (final x in _slips) (_date(x['slip_date']) ?? DateTime(2000), 'slip', x),
      for (final x in _pays) (_date(x['paid_on']) ?? DateTime(2000), 'pay', x),
    ]..sort((a, b) {
        final c = a.$1.compareTo(b.$1);
        return c != 0 ? c : '${a.$3['created_at']}'.compareTo('${b.$3['created_at']}');
      });
    var bal = 0.0;
    final withBal = <((DateTime, String, Map<String, dynamic>), double)>[];
    for (final r in rows) {
      bal += r.$2 == 'slip' ? n(r.$3['total']) : -n(r.$3['amount']);
      withBal.add((r, bal));
    }
    final ledger = withBal.reversed.toList();
    final over = s?['over_limit'] == true;
    return Scaffold(
      appBar: AppBar(
        title: Text('${s?['name'] ?? ''}'),
        actions: [
          if (s != null)
            IconButton(
              tooltip: 'Edit supplier',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () async {
                if (await editSupplier(context, s) == true) _load();
              },
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : s == null
              ? Center(child: Text(_error ?? 'Not found'))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
                    Card(
                      color: over ? Colors.red.shade50 : null,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            const Expanded(child: Text('Outstanding', style: TextStyle(fontSize: 14))),
                            Text(rs(s['outstanding']),
                                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: over ? _red : null)),
                          ]),
                          if (over)
                            Text('Limit ${rs(s['pay_limit'])} reached: time to pay.',
                                style: const TextStyle(color: _red, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          Text(
                            [
                              'Slips ${rs(s['billed'])}',
                              'Paid ${rs(s['paid'])}',
                              n(s['pay_limit']) > 0 ? 'Limit ${rs(s['pay_limit'])}' : 'No limit (Edit to set)',
                              'Every ${s['pay_days']} days',
                            ].join('  ·  '),
                            style: const TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                          if ('${s['phone'] ?? ''}'.isNotEmpty)
                            Text('📞 ${s['phone']}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(children: [
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: FilledButton.icon(
                              onPressed: _addSlip, icon: const Icon(Icons.document_scanner_outlined), label: const Text('Add slip')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: FilledButton.tonalIcon(
                              onPressed: _addPayment, icon: const Icon(Icons.payments_outlined), label: const Text('Paid')),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 14),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4),
                      child: Text('Account (newest first)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    ),
                    if (ledger.isEmpty)
                      const Padding(padding: EdgeInsets.all(20), child: Text('No slips or payments yet.')),
                    for (final e in ledger) e.$1.$2 == 'slip' ? _slipRow(e.$1.$3, e.$2) : _payRow(e.$1.$3, e.$2),
                  ]),
                ),
    );
  }

  Widget _slipRow(Map<String, dynamic> x, double bal) {
    final flags = List<String>.from(x['flags'] as List? ?? []);
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: flags.isEmpty ? Colors.blueGrey.shade50 : Colors.orange.shade50,
          child: Icon(Icons.receipt_long, color: flags.isEmpty ? Colors.blueGrey : _amber),
        ),
        title: Text('Slip ${x['slip_no'] ?? ''}  ·  ${_dfShort.format(_date(x['slip_date'])!)}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          if ('${x['outlet'] ?? ''}'.isNotEmpty) '${x['outlet']}',
          if (flags.isNotEmpty) '⚠ ${flags.map(_flagText).join(', ')}',
          'balance ${rs(bal)}',
        ].join('\n')),
        isThreeLine: flags.isNotEmpty || '${x['outlet'] ?? ''}'.isNotEmpty,
        trailing: Text('+${rs(x['total'])}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        onTap: () async {
          final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => SlipViewPage(slip: x)));
          if (changed == true) _load();
        },
      ),
    );
  }

  Widget _payRow(Map<String, dynamic> p, double bal) => Card(
        color: Colors.green.shade50,
        child: ListTile(
          leading: const CircleAvatar(backgroundColor: Colors.white, child: Icon(Icons.payments, color: _green)),
          title: Text('Paid  ·  ${_dfShort.format(_date(p['paid_on'])!)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text([
            '${p['mode'] ?? ''}${'${p['note'] ?? ''}'.isNotEmpty ? ' · ${p['note']}' : ''}',
            'balance ${rs(bal)}',
          ].where((t) => t.isNotEmpty).join('\n')),
          trailing: Text('−${rs(p['amount'])}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: _green)),
          onLongPress: () => _deletePayment(p),
        ),
      );
}

String _flagText(String f) => switch (f) {
      'rate_up' => 'rate higher than usual',
      'calc' => 'line amount wrong',
      'total' => 'total does not add up',
      'edited' => 'total changed by hand',
      _ => f,
    };

Future<bool> _sure(BuildContext context, String title, String text) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              style: FilledButton.styleFrom(backgroundColor: _red),
              child: const Text('Delete')),
        ],
      ),
    ) ==
    true;

// ===================== ADD A SLIP: photo → read → check → save =====================
class _Line {
  final name = TextEditingController(), qty = TextEditingController(), unit = TextEditingController();
  final rate = TextEditingController(), amount = TextEditingController();
  double? usual;
  String? flag;
  _Line([Map<String, dynamic>? m]) {
    if (m == null) return;
    name.text = '${m['name'] ?? ''}';
    qty.text = m['qty'] == null ? '' : _num(m['qty']);
    unit.text = '${m['unit'] ?? ''}';
    rate.text = m['rate'] == null ? '' : _num(m['rate']);
    amount.text = m['amount'] == null ? '' : _num(m['amount']);
  }
  double? get q => double.tryParse(qty.text.trim());
  double? get r => double.tryParse(rate.text.trim());
  double get amt => double.tryParse(amount.text.trim()) ?? ((q ?? 0) * (r ?? 0));
  Map<String, dynamic> toJson() => {
        'name': name.text.trim(),
        'qty': q,
        'unit': unit.text.trim(),
        'rate': r,
        'amount': double.tryParse(amount.text.trim()),
        'usual_rate': usual,
        'flag': flag,
      };
  void dispose() {
    for (final c in [name, qty, unit, rate, amount]) {
      c.dispose();
    }
  }
}

String _num(dynamic v) {
  final d = n(v);
  return d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

class AddSlipPage extends StatefulWidget {
  final Map<String, dynamic> supplier;
  const AddSlipPage({super.key, required this.supplier});

  @override
  State<AddSlipPage> createState() => _AddSlipPageState();
}

class _AddSlipPageState extends State<AddSlipPage> {
  final List<Uint8List> _photos = [];
  final List<_Line> _lines = [];
  final _slipNo = TextEditingController(), _written = TextEditingController(), _note = TextEditingController();
  DateTime _when = DateTime.now();
  String? _outlet;
  bool _reading = false, _checking = false, _saving = false, _read = false;
  String? _readMsg, _readNotes, _model;
  bool? _addsUp;

  List<String> get _outlets => '${widget.supplier['outlets'] ?? ''}'
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  @override
  void initState() {
    super.initState();
    if (_outlets.length == 1) _outlet = _outlets.first;
  }

  @override
  void dispose() {
    for (final l in _lines) {
      l.dispose();
    }
    _slipNo.dispose();
    _written.dispose();
    _note.dispose();
    super.dispose();
  }

  double get _itemsTotal => _lines.fold(0, (a, l) => a + l.amt);
  double? get _writtenTotal => double.tryParse(_written.text.trim());
  double get _total => _writtenTotal ?? _itemsTotal;

  Future<void> _pick(ImageSource src) async {
    final p = ImagePicker();
    if (src == ImageSource.gallery) {
      final xs = await p.pickMultiImage(maxWidth: 2000, maxHeight: 2000, imageQuality: 80);
      for (final x in xs) {
        _photos.add(await x.readAsBytes());
      }
    } else {
      final x = await p.pickImage(source: src, maxWidth: 2000, maxHeight: 2000, imageQuality: 80);
      if (x != null) _photos.add(await x.readAsBytes());
    }
    if (mounted) setState(() {});
  }

  Future<void> _readSlip() async {
    if (_photos.isEmpty) return;
    setState(() {
      _reading = true;
      _readMsg = null;
    });
    try {
      final res = await supabase.functions.invoke('read-slip', body: {
        'images': [for (final b in _photos) {'image': base64Encode(b), 'mime': 'image/jpeg'}],
      });
      final j = Map<String, dynamic>.from(res.data as Map);
      if (j['error'] != null) throw j['error'];
      if (j['usable'] == false) {
        _readMsg = 'Photo not clear (${j['problem'] ?? ''}${'${j['problem_detail'] ?? ''}'.isNotEmpty ? ': ${j['problem_detail']}' : ''}). '
            'Retake it, or type the slip below.';
      }
      for (final l in _lines) {
        l.dispose();
      }
      _lines
        ..clear()
        ..addAll([for (final it in (j['items'] as List? ?? [])) _Line(Map<String, dynamic>.from(it as Map))]);
      if ('${j['bill_no'] ?? ''}'.isNotEmpty) _slipNo.text = '${j['bill_no']}';
      final d = DateTime.tryParse('${j['bill_date'] ?? ''}');
      if (d != null && d.isBefore(DateTime.now().add(const Duration(days: 1))) && d.isAfter(DateTime(2025))) _when = d;
      if (j['total'] != null) _written.text = _num(j['total']);
      _addsUp = j['adds_up'] as bool?;
      _readNotes = '${j['notes'] ?? ''}'.trim().isEmpty ? null : '${j['notes']}';
      _model = '${j['model'] ?? ''}';
      _read = true;
      await _check();
    } on FunctionException catch (e) {
      final d = e.details;
      _readMsg = 'Could not read: ${d is Map ? d['error'] ?? d : d ?? e.reasonPhrase}';
    } catch (e) {
      _readMsg = 'Could not read: $e';
    }
    if (mounted) setState(() => _reading = false);
  }

  /// compare each line with this supplier's usual rates (and check qty × rate = amount)
  Future<void> _check() async {
    if (_lines.isEmpty) return;
    setState(() => _checking = true);
    try {
      final r = await supabase.rpc('ls_check', params: {
        'p_supplier': widget.supplier['id'],
        'p_lines': [for (final l in _lines) l.toJson()],
        'p_date': _ymd(_when),
      });
      final list = List.from(r as List);
      for (var k = 0; k < list.length && k < _lines.length; k++) {
        final m = Map<String, dynamic>.from(list[k] as Map);
        _lines[k].usual = m['usual_rate'] == null ? null : n(m['usual_rate']);
        _lines[k].flag = m['flag'] as String?;
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Rate check failed: $e')));
    }
    if (mounted) setState(() => _checking = false);
  }

  List<String> get _slipFlags {
    final f = <String>{};
    for (final l in _lines) {
      if (l.flag == 'rate_up' || l.flag == 'calc') f.add(l.flag!);
    }
    final w = _writtenTotal;
    if (w != null && _lines.isNotEmpty && (w - _itemsTotal).abs() > 2) f.add('total');
    return f.toList();
  }

  Future<void> _save() async {
    final total = _total;
    if (total <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter the slip total (or its items).')));
      return;
    }
    if (_outlets.length > 1 && _outlet == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Choose which outlet got the goods.')));
      return;
    }
    setState(() => _saving = true);
    try {
      final paths = <String>[];
      final stamp = DateTime.now().millisecondsSinceEpoch;
      for (var k = 0; k < _photos.length; k++) {
        final path = '${widget.supplier['id']}/${_ymd(_when)}_${stamp}_${k + 1}.jpg';
        await supabase.storage
            .from('slips')
            .uploadBinary(path, _photos[k], fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: true));
        paths.add(path);
      }
      await supabase.rpc('ls_save_slip', params: {
        'p': {
          'supplier_id': widget.supplier['id'],
          'slip_date': _ymd(_when),
          'slip_no': _slipNo.text.trim(),
          'outlet': _outlet,
          'total': total,
          'written_total': _writtenTotal,
          'items_total': _lines.isEmpty ? null : _itemsTotal,
          'flags': _slipFlags,
          'photos': paths,
          'note': [_note.text.trim(), if (_readNotes != null) 'Reader: $_readNotes'].where((t) => t.isNotEmpty).join(' · '),
          'read_by': _read ? _model : 'manual',
          'lines': [for (final l in _lines) l.toJson()],
        }
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final up = _lines.where((l) => l.flag == 'rate_up').length;
    final bad = _lines.where((l) => l.flag == 'calc').length;
    final diff = _writtenTotal == null || _lines.isEmpty ? 0 : _writtenTotal! - _itemsTotal;
    return Scaffold(
      appBar: AppBar(title: Text('Slip · ${widget.supplier['name']}')),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 110), children: [
        // 1. photos
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('1. Photo of the slip (all pages)', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              if (_photos.isNotEmpty)
                SizedBox(
                  height: 110,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (var k = 0; k < _photos.length; k++)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Stack(children: [
                          ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.memory(_photos[k], height: 110, width: 85, fit: BoxFit.cover)),
                          Positioned(
                            right: 0,
                            top: 0,
                            child: InkWell(
                              onTap: () => setState(() => _photos.removeAt(k)),
                              child: const CircleAvatar(radius: 12, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 14, color: Colors.white)),
                            ),
                          ),
                        ]),
                      ),
                  ]),
                ),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                      onPressed: _reading ? null : () => _pick(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera),
                      label: const Text('Camera')),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                      onPressed: _reading ? null : () => _pick(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Gallery')),
                ),
              ]),
              const SizedBox(height: 8),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: _photos.isEmpty || _reading ? null : _readSlip,
                  icon: _reading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.auto_awesome),
                  label: Text(_reading ? 'Reading the slip…' : (_read ? 'Read again' : 'Read slip')),
                ),
              ),
              if (_readMsg != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_readMsg!, style: const TextStyle(color: _red))),
            ]),
          ),
        ),
        // 2. what the slip says
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Expanded(child: Text('2. Check the items', style: TextStyle(fontWeight: FontWeight.w700))),
                if (_lines.isNotEmpty)
                  TextButton.icon(
                    onPressed: _checking ? null : _check,
                    icon: _checking
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.fact_check_outlined, size: 18),
                    label: const Text('Check rates'),
                  ),
              ]),
              if (up > 0 || bad > 0)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(10)),
                  child: Text(
                    [
                      if (up > 0) '⚠ $up item${up == 1 ? '' : 's'} costlier than this supplier\'s usual rate',
                      if (bad > 0) '⚠ $bad line${bad == 1 ? '' : 's'} where qty × rate ≠ amount',
                    ].join('\n'),
                    style: const TextStyle(color: _amber, fontWeight: FontWeight.w600),
                  ),
                ),
              if (_lines.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('Read the slip, or add the items by hand (or just enter the total below).',
                      style: TextStyle(color: Colors.black54)),
                ),
              for (var k = 0; k < _lines.length; k++) _lineEditor(k),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _lines.add(_Line())),
                  icon: const Icon(Icons.add),
                  label: const Text('Add item'),
                ),
              ),
            ]),
          ),
        ),
        // 3. slip details and total
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('3. Slip details', style: TextStyle(fontWeight: FontWeight.w700)),
              Row(children: [
                Expanded(
                  child: TextButton.icon(
                    style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                    onPressed: () async {
                      final d = await showDatePicker(
                          context: context, initialDate: _when, firstDate: DateTime(2025), lastDate: DateTime.now().add(const Duration(days: 1)));
                      if (d != null) setState(() => _when = d);
                    },
                    icon: const Icon(Icons.event),
                    label: Text(_dfLong.format(_when)),
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: TextField(controller: _slipNo, decoration: const InputDecoration(labelText: 'Slip no.', isDense: true)),
                ),
              ]),
              if (_outlets.isNotEmpty)
                Wrap(spacing: 6, children: [
                  for (final o in _outlets) ChoiceChip(label: Text(o), selected: _outlet == o, onSelected: (_) => setState(() => _outlet = o)),
                ]),
              const SizedBox(height: 6),
              TextField(
                controller: _written,
                onChanged: (_) => setState(() {}),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Total written on the slip ₹',
                  helperText: _lines.isEmpty ? null : 'Items add up to ${rs(_itemsTotal)}',
                ),
              ),
              if (diff.abs() > 2)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    diff > 0
                        ? '⚠ Slip total is ${rs(diff)} MORE than its items. Check before saving.'
                        : '⚠ Slip total is ${rs(-diff)} less than its items.',
                    style: const TextStyle(color: _red, fontWeight: FontWeight.w700),
                  ),
                ),
              if (_addsUp == false && diff.abs() <= 2)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('⚠ The reader found the slip\'s own sums do not add up.', style: TextStyle(color: _amber)),
                ),
              TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note (optional)')),
            ]),
          ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          child: SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: _saving || _reading ? null : _save,
              child: _saving
                  ? const CircularProgressIndicator(color: Colors.white)
                  : Text('Save slip · add ${rs(_total)} to ${widget.supplier['name']}',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _lineEditor(int k) {
    final l = _lines[k];
    final color = switch (l.flag) { 'rate_up' => Colors.orange.shade50, 'calc' => Colors.red.shade50, _ => Colors.grey.shade50 };
    InputDecoration dec(String t) => InputDecoration(labelText: t, isDense: true, border: const OutlineInputBorder());
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
      child: Column(children: [
        Row(children: [
          Expanded(child: TextField(controller: l.name, decoration: dec('Item'), onChanged: (_) => setState(() {}))),
          IconButton(
            tooltip: 'Remove line',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => setState(() => _lines.removeAt(k).dispose()),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
              flex: 3,
              child: TextField(
                  controller: l.qty,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: dec('Qty'),
                  onChanged: (_) => setState(() {}))),
          const SizedBox(width: 6),
          Expanded(flex: 2, child: TextField(controller: l.unit, decoration: dec('Unit'))),
          const SizedBox(width: 6),
          Expanded(
              flex: 3,
              child: TextField(
                  controller: l.rate,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: dec('Rate'),
                  onChanged: (_) => setState(() {}))),
          const SizedBox(width: 6),
          Expanded(
              flex: 3,
              child: TextField(
                  controller: l.amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: dec('Amount'),
                  onChanged: (_) => setState(() {}))),
        ]),
        if (l.usual != null || l.flag != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                switch (l.flag) {
                  'rate_up' => '⚠ Usual rate ${rs(l.usual)} → now ${rs(l.r)} (+${rs((l.r ?? 0) - (l.usual ?? 0))})',
                  'calc' => '⚠ ${_num(l.q)} × ${_num(l.r)} = ${rs((l.q ?? 0) * (l.r ?? 0))}, slip says ${rs(l.amount.text)}',
                  'new' => 'First time from this supplier',
                  _ => 'Usual rate ${rs(l.usual)} ✓',
                },
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: l.flag == 'rate_up' || l.flag == 'calc' ? FontWeight.w700 : FontWeight.w500,
                    color: l.flag == 'rate_up' ? _amber : (l.flag == 'calc' ? _red : Colors.black54)),
              ),
            ),
          ),
      ]),
    );
  }
}

// ===================== VIEW A SAVED SLIP =====================
class SlipViewPage extends StatefulWidget {
  final Map<String, dynamic> slip;
  const SlipViewPage({super.key, required this.slip});

  @override
  State<SlipViewPage> createState() => _SlipViewPageState();
}

class _SlipViewPageState extends State<SlipViewPage> {
  List<Map<String, dynamic>> _lines = [];
  List<String> _urls = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await supabase.from('ls_slip_lines').select().eq('slip_id', widget.slip['id']).order('line_no');
      _lines = List<Map<String, dynamic>>.from(r as List);
      final paths = List<String>.from(widget.slip['photos'] as List? ?? []);
      if (paths.isNotEmpty) {
        final signed = await supabase.storage.from('slips').createSignedUrls(paths, 3600);
        _urls = [for (final s in signed) s.signedUrl];
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _delete() async {
    final s = widget.slip;
    if (!await _sure(context, 'Delete this slip?', '${rs(s['total'])} on ${_dfLong.format(_date(s['slip_date'])!)} will be removed from the account.')) {
      return;
    }
    try {
      final paths = List<String>.from(s['photos'] as List? ?? []);
      await supabase.from('ls_slips').delete().eq('id', s['id']);
      if (paths.isNotEmpty) {
        try {
          await supabase.storage.from('slips').remove(paths);
        } catch (_) {}
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not delete: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.slip;
    final flags = List<String>.from(s['flags'] as List? ?? []);
    return Scaffold(
      appBar: AppBar(
        title: Text('Slip ${s['slip_no'] ?? ''} · ${_dfShort.format(_date(s['slip_date'])!)}'),
        actions: [IconButton(tooltip: 'Delete slip', onPressed: _delete, icon: const Icon(Icons.delete_outline))],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(12), children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text('${s['outlet'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600))),
                      Text(rs(s['total']), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                    ]),
                    if (s['written_total'] != null || s['items_total'] != null)
                      Text(
                        [
                          if (s['written_total'] != null) 'written ${rs(s['written_total'])}',
                          if (s['items_total'] != null) 'items ${rs(s['items_total'])}',
                        ].join('  ·  '),
                        style: const TextStyle(color: Colors.black54, fontSize: 12),
                      ),
                    for (final f in flags) Text('⚠ ${_flagText(f)}', style: const TextStyle(color: _amber, fontWeight: FontWeight.w600)),
                    if ('${s['note'] ?? ''}'.isNotEmpty) Text('${s['note']}', style: const TextStyle(fontSize: 12)),
                  ]),
                ),
              ),
              if (_lines.isNotEmpty)
                Card(
                  child: Column(children: [
                    for (final l in _lines)
                      ListTile(
                        dense: true,
                        tileColor: l['flag'] == 'rate_up' ? Colors.orange.shade50 : (l['flag'] == 'calc' ? Colors.red.shade50 : null),
                        title: Text('${l['name']}'),
                        subtitle: Text([
                          '${l['qty'] == null ? '' : qty(l['qty'])} ${l['unit'] ?? ''} × ${l['rate'] == null ? '?' : rs(l['rate'])}',
                          if (l['usual_rate'] != null) 'usual ${rs(l['usual_rate'])}',
                          if (l['flag'] == 'rate_up') '⚠ costlier',
                          if (l['flag'] == 'calc') '⚠ amount wrong',
                        ].join('  ·  ')),
                        trailing: Text(rs(l['amount']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                  ]),
                ),
              for (final u in _urls)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: InteractiveViewer(maxScale: 5, child: Image.network(u, fit: BoxFit.contain)),
                  ),
                ),
            ]),
    );
  }
}
