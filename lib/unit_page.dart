import 'package:flutter/material.dart';

import 'config.dart';

/// Manufacturing unit (spices). Owner only: recipes are secret.
/// Stock · Make a batch · Send to store (= purchase bill in Tally) · Setup
class UnitPage extends StatefulWidget {
  const UnitPage({super.key});

  @override
  State<UnitPage> createState() => _UnitPageState();
}

class _UnitPageState extends State<UnitPage> {
  List<Map<String, dynamic>> _materials = [];
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _recipes = [];
  List<Map<String, dynamic>> _batches = [];
  List<Map<String, dynamic>> _sends = [];
  List<Map<String, dynamic>> _storeItems = [];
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
      final r = await Future.wait<dynamic>([
        supabase.from('unit_materials').select().eq('active', true).order('name'),
        supabase.from('unit_products').select('*, items(name, tally_name, unit, firms(name))').eq('active', true).order('name'),
        supabase.from('unit_recipes').select(),
        supabase.from('unit_batches').select('*, unit_products(name, unit)').order('created_at', ascending: false).limit(40),
        supabase.from('unit_transfers').select('*, unit_products(name, unit)').order('created_at', ascending: false).limit(120),
        supabase.from('items').select('id, name, unit, firms(name)').order('name'),
      ]);
      _materials = List<Map<String, dynamic>>.from(r[0] as List);
      _products = List<Map<String, dynamic>>.from(r[1] as List);
      _recipes = List<Map<String, dynamic>>.from(r[2] as List);
      _batches = List<Map<String, dynamic>>.from(r[3] as List);
      _sends = List<Map<String, dynamic>>.from(r[4] as List);
      _storeItems = List<Map<String, dynamic>>.from(r[5] as List);
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _run(Future<void> Function() job, String done) async {
    try {
      await job();
      _snack(done);
      await _load();
    } catch (e) {
      _snack(niceError(e));
    }
  }

  Map<String, dynamic>? _mat(String id) => _materials.where((m) => '${m['id']}' == id).firstOrNull;

  List<Map<String, dynamic>> _recipeOf(String productId) =>
      _recipes.where((r) => '${r['product_id']}' == productId).toList();

  // ===================== STOCK =====================
  Widget _stockTab() => ListView(padding: const EdgeInsets.all(12), children: [
        _head('Spices ready (made, not yet sent)'),
        if (_products.isEmpty) const Text('No spices yet. Add them in Setup.'),
        for (final p in _products)
          Card(
            child: ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: Text('${p['name']}'),
              subtitle: Text(p['items'] == null
                  ? 'Not linked to a store item (Setup)'
                  : 'Store item: ${p['items']['name']} (${p['items']['firms']?['name'] ?? ''})  ·  price ${rs(p['transfer_rate'])}/${p['unit']}'),
              trailing: Text('${qty(p['stock_qty'])} ${p['unit']}',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ),
          ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _head('Raw materials')),
          TextButton.icon(onPressed: () => _editMaterial(), icon: const Icon(Icons.add), label: const Text('Material')),
        ]),
        if (_materials.isEmpty) const Text('No raw materials yet. Tap "+ Material".'),
        for (final m in _materials)
          Card(
            child: ListTile(
              leading: Icon(Icons.grass,
                  color: n(m['stock_qty']) <= n(m['low_level']) ? Colors.red.shade700 : Colors.green.shade700),
              title: Text('${m['name']}'),
              subtitle: Text('avg cost ${rs(m['avg_rate'])}/${m['unit']}'
                  '${n(m['low_level']) > 0 && n(m['stock_qty']) <= n(m['low_level']) ? '  ·  LOW' : ''}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${qty(m['stock_qty'])} ${m['unit']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                FilledButton.tonal(onPressed: () => _receive(m), child: const Text('Received')),
              ]),
              onLongPress: () => _editMaterial(m),
            ),
          ),
      ]);

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Text(t, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      );

  Future<void> _receive(Map<String, dynamic> m) async {
    final q = TextEditingController(), rate = TextEditingController(), sup = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${m['name']} received'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: q,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Quantity (${m['unit']})')),
            const SizedBox(height: 8),
            TextField(
                controller: rate,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Cost per ${m['unit']} ₹ (optional)')),
            const SizedBox(height: 8),
            TextField(controller: sup, decoration: const InputDecoration(labelText: 'From (optional)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(
        () => supabase.rpc('unit_receive', params: {
              'p_material': m['id'],
              'p_qty': double.tryParse(q.text.trim()) ?? 0,
              'p_rate': double.tryParse(rate.text.trim()) ?? 0,
              'p_date': null,
              'p_supplier': sup.text,
              'p_bill': null,
              'p_note': null,
            }),
        'Stock added.');
  }

  // ===================== MAKE A BATCH =====================
  String? _makeProduct;
  final _makeQty = TextEditingController();
  final Map<String, TextEditingController> _use = {};

  void _fillUse() {
    final q = double.tryParse(_makeQty.text.trim()) ?? 0;
    for (final r in _recipeOf(_makeProduct ?? '')) {
      final id = '${r['material_id']}';
      (_use[id] ??= TextEditingController()).text = q > 0 ? qty(n(r['qty_per_unit']) * q) : '';
    }
  }

  Widget _makeTab() {
    final p = _products.where((x) => '${x['id']}' == _makeProduct).firstOrNull;
    final recipe = _recipeOf(_makeProduct ?? '');
    return ListView(padding: const EdgeInsets.all(12), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<String>(
              initialValue: _makeProduct,
              decoration: const InputDecoration(labelText: 'Spice made'),
              items: [for (final x in _products) DropdownMenuItem(value: '${x['id']}', child: Text('${x['name']}'))],
              onChanged: (v) => setState(() {
                _makeProduct = v;
                _fillUse();
              }),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _makeQty,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(_fillUse),
              decoration: InputDecoration(labelText: 'Quantity made (${p?['unit'] ?? 'Kg'})'),
            ),
            if (p != null) ...[
              const SizedBox(height: 14),
              Text(recipe.isEmpty ? 'No recipe yet (Setup). Enter what you used:' : 'Materials used (from the recipe, you can change):',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              for (final m in (recipe.isEmpty ? _materials : recipe.map((r) => _mat('${r['material_id']}')).whereType<Map<String, dynamic>>()))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Expanded(child: Text('${m['name']}  (stock ${qty(m['stock_qty'])} ${m['unit']})')),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _use.putIfAbsent('${m['id']}', () => TextEditingController()),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(isDense: true, suffixText: '${m['unit']}'),
                      ),
                    ),
                  ]),
                ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _saveBatch,
                icon: const Icon(Icons.check),
                label: const Text('Save batch'),
              ),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 12),
      _head('Recent batches'),
      for (final b in _batches)
        Card(
          child: ListTile(
            title: Text('#${b['batch_no']}  ·  ${b['unit_products']?['name'] ?? ''}'),
            subtitle: Text('${b['made_on']}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${qty(b['qty'])} ${b['unit_products']?['unit'] ?? ''}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              IconButton(
                tooltip: 'Undo this batch',
                icon: const Icon(Icons.undo),
                onPressed: () async {
                  final ok = await _confirm('Undo batch #${b['batch_no']}?',
                      'The materials go back to stock and the spice stock goes down.');
                  if (ok) await _run(() => supabase.rpc('unit_delete_batch', params: {'p_batch': b['id']}), 'Batch removed.');
                },
              ),
            ]),
          ),
        ),
    ]);
  }

  Future<void> _saveBatch() async {
    final q = double.tryParse(_makeQty.text.trim()) ?? 0;
    if (_makeProduct == null || q <= 0) return _snack('Choose the spice and the quantity made.');
    final inputs = [
      for (final e in _use.entries)
        if ((double.tryParse(e.value.text.trim()) ?? 0) > 0) {'material_id': e.key, 'qty': double.parse(e.value.text.trim())},
    ];
    await _run(() async {
      final no = await supabase.rpc('unit_make_batch', params: {
        'p_product': _makeProduct,
        'p_qty': q,
        'p_date': null,
        'p_inputs': inputs,
        'p_note': null,
      });
      _makeQty.clear();
      for (final c in _use.values) {
        c.clear();
      }
      _snack('Batch #$no saved.');
    }, 'Stock updated.');
  }

  // ===================== SEND TO STORE =====================
  final Map<String, TextEditingController> _sendQty = {};
  final Map<String, TextEditingController> _sendRate = {};

  Widget _sendTab() {
    final ready = _products.where((p) => n(p['stock_qty']) > 0).toList();
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final t in _sends) {
      (groups['${t['group_id'] ?? t['id']}'] ??= []).add(t);
    }
    return ListView(padding: const EdgeInsets.all(12), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Send spices to the store', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('Becomes a Purchase bill in Tally from "Classic Foods Manufacturing Unit". Store stock goes up.',
                style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
            if (ready.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 10), child: Text('Nothing ready. Make a batch first.')),
            for (final p in ready)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Expanded(child: Text('${p['name']}\nready ${qty(p['stock_qty'])} ${p['unit']}')),
                  SizedBox(
                    width: 100,
                    child: TextField(
                      controller: _sendQty.putIfAbsent('${p['id']}', () => TextEditingController()),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(labelText: 'Qty', isDense: true, suffixText: '${p['unit']}'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 100,
                    child: TextField(
                      controller: _sendRate.putIfAbsent('${p['id']}',
                          () => TextEditingController(text: n(p['transfer_rate']) > 0 ? qty(p['transfer_rate']) : '')),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Price ₹', isDense: true),
                    ),
                  ),
                ]),
              ),
            if (ready.isNotEmpty) ...[
              const SizedBox(height: 14),
              FilledButton.icon(onPressed: _send, icon: const Icon(Icons.local_shipping_outlined), label: const Text('Send to store')),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 12),
      _head('Sent to store'),
      for (final g in groups.entries) _sendCard(g.key, g.value),
    ]);
  }

  Widget _sendCard(String group, List<Map<String, dynamic>> ts) {
    final first = ts.first;
    final st = '${first['tally_status']}';
    final total = ts.fold<double>(0, (t, x) => t + n(x['amount']));
    final color = st == 'sent' ? Colors.green.shade700 : (st == 'error' ? Colors.red.shade700 : Colors.orange.shade800);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
                child: Text('Sending ${ts.map((x) => x['transfer_no']).reduce((a, b) => (a as int) < (b as int) ? a : b)}  ·  ${first['sent_on']}',
                    style: const TextStyle(fontWeight: FontWeight.bold))),
            Text(rs(total), style: const TextStyle(fontWeight: FontWeight.bold)),
          ]),
          for (final t in ts)
            Text('${t['unit_products']?['name'] ?? ''}: ${qty(t['qty'])} ${t['unit_products']?['unit'] ?? ''} × ${rs(t['rate'])}'),
          const SizedBox(height: 4),
          Row(children: [
            Icon(st == 'sent' ? Icons.check_circle : (st == 'error' ? Icons.error : Icons.schedule), size: 18, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                st == 'sent'
                    ? 'In Tally${first['tally_target'] == 'test' ? ' TEST copy' : ''}${first['tally_vch_no'] != null ? ' · bill ${first['tally_vch_no']}' : ''}'
                    : st == 'error'
                        ? 'Tally problem: ${first['tally_error'] ?? ''}'
                        : 'Waiting for Tally (store PC)',
                style: TextStyle(color: color),
              ),
            ),
            if (st == 'error')
              TextButton(
                onPressed: () => _run(() => supabase.rpc('unit_purchase_retry', params: {'p_group': group}), 'Will try again.'),
                child: const Text('Try again'),
              ),
            if (st != 'sent')
              TextButton(
                onPressed: () async {
                  if (await _confirm('Cancel this sending?', 'The spices go back to "ready" stock.')) {
                    await _run(() => supabase.rpc('unit_cancel_send', params: {'p_group': group}), 'Cancelled.');
                  }
                },
                child: const Text('Cancel'),
              ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _send() async {
    final lines = [
      for (final p in _products)
        if ((double.tryParse(_sendQty['${p['id']}']?.text.trim() ?? '') ?? 0) > 0)
          {
            'product_id': p['id'],
            'qty': double.parse(_sendQty['${p['id']}']!.text.trim()),
            'rate': double.tryParse(_sendRate['${p['id']}']?.text.trim() ?? '') ?? 0,
          },
    ];
    if (lines.isEmpty) return _snack('Enter a quantity.');
    await _run(() async {
      final r = Map<String, dynamic>.from(
          await supabase.rpc('unit_send', params: {'p_lines': lines, 'p_date': null, 'p_note': null}) as Map);
      for (final c in _sendQty.values) {
        c.clear();
      }
      _snack('Sent. ${r['bills']} purchase bill(s) will go to Tally.');
    }, 'Sent to store.');
  }

  // ===================== SETUP =====================
  Widget _setupTab() => ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          Expanded(child: _head('Spices')),
          TextButton.icon(onPressed: () => _editProduct(), icon: const Icon(Icons.add), label: const Text('Spice')),
        ]),
        for (final p in _products)
          Card(
            child: ListTile(
              title: Text('${p['name']}'),
              subtitle: Text([
                p['items'] == null ? 'NOT linked to a store item' : 'Store item: ${p['items']['name']}',
                'price ${rs(p['transfer_rate'])}/${p['unit']}',
                '${_recipeOf('${p['id']}').length} materials in recipe',
              ].join('  ·  ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'Recipe', icon: const Icon(Icons.menu_book_outlined), onPressed: () => _editRecipe(p)),
                IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: () => _editProduct(p)),
              ]),
            ),
          ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _head('Raw materials')),
          TextButton.icon(onPressed: () => _editMaterial(), icon: const Icon(Icons.add), label: const Text('Material')),
        ]),
        for (final m in _materials)
          Card(
            child: ListTile(
              title: Text('${m['name']}'),
              subtitle: Text('unit ${m['unit']}${n(m['low_level']) > 0 ? '  ·  warn below ${qty(m['low_level'])}' : ''}'),
              trailing: IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () => _editMaterial(m)),
            ),
          ),
      ]);

  Future<void> _editMaterial([Map<String, dynamic>? m]) async {
    final name = TextEditingController(text: '${m?['name'] ?? ''}');
    final unit = TextEditingController(text: '${m?['unit'] ?? 'Kg'}');
    final low = TextEditingController(text: m == null || n(m['low_level']) == 0 ? '' : qty(m['low_level']));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(m == null ? 'New raw material' : 'Edit ${m['name']}'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
            TextField(controller: unit, decoration: const InputDecoration(labelText: 'Unit (Kg, g, Ltr, pc)')),
            TextField(
                controller: low,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Warn when stock is below (optional)')),
          ]),
        ),
        actions: [
          if (m != null)
            TextButton(
              onPressed: () async {
                final sure = await showDialog<bool>(
                  context: c,
                  builder: (c2) => AlertDialog(
                    title: Text('Remove ${m['name']}?'),
                    content: const Text('It will no longer show in raw materials, recipes or batches.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c2, false), child: const Text('Keep')),
                      FilledButton(
                          onPressed: () => Navigator.pop(c2, true),
                          style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                          child: const Text('Remove')),
                    ],
                  ),
                );
                if (sure != true) return;
                await supabase.from('unit_materials').update({'active': false}).eq('id', m['id']);
                if (c.mounted) Navigator.pop(c, null);
                _load();
              },
              style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
              child: const Text('Remove'),
            ),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) {
      if (ok == true) _load();
      return;
    }
    final row = {
      'name': name.text.trim(),
      'unit': unit.text.trim().isEmpty ? 'Kg' : unit.text.trim(),
      'low_level': double.tryParse(low.text.trim()) ?? 0,
    };
    await _run(
        () async => m == null
            ? await supabase.from('unit_materials').insert(row)
            : await supabase.from('unit_materials').update(row).eq('id', m['id']),
        'Saved.');
  }

  Future<void> _editProduct([Map<String, dynamic>? p]) async {
    final name = TextEditingController(text: '${p?['name'] ?? ''}');
    final unit = TextEditingController(text: '${p?['unit'] ?? 'Kg'}');
    final price = TextEditingController(text: p == null || n(p['transfer_rate']) == 0 ? '' : qty(p['transfer_rate']));
    String? itemId = p?['item_id']?.toString();
    final search = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final w = search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty);
        final shown = w.isEmpty
            ? <Map<String, dynamic>>[]
            : _storeItems.where((i) => w.every('${i['name']}'.toLowerCase().contains)).take(30).toList();
        final linked = _storeItems.where((i) => '${i['id']}' == itemId).firstOrNull;
        return AlertDialog(
          title: Text(p == null ? 'New spice' : 'Edit ${p['name']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(controller: name, decoration: const InputDecoration(labelText: 'Spice name (e.g. Blazing Spice)')),
                TextField(controller: unit, decoration: const InputDecoration(labelText: 'Unit (Kg, Pkt)')),
                TextField(
                  controller: price,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Price the store pays (₹ per unit)'),
                ),
                const SizedBox(height: 14),
                Text(linked == null ? 'Same item in the store / Tally: not chosen' : 'Store item: ${linked['name']} (${linked['firms']?['name'] ?? ''})',
                    style: TextStyle(fontWeight: FontWeight.w600, color: linked == null ? Colors.red.shade700 : null)),
                TextField(
                  controller: search,
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find the store item', isDense: true),
                ),
                for (final i in shown)
                  ListTile(
                    dense: true,
                    title: Text('${i['name']}'),
                    subtitle: Text('${i['firms']?['name'] ?? ''}  ·  ${i['unit'] ?? ''}'),
                    onTap: () => set(() {
                      itemId = '${i['id']}';
                      search.clear();
                    }),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        );
      }),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    final row = {
      'name': name.text.trim(),
      'unit': unit.text.trim().isEmpty ? 'Kg' : unit.text.trim(),
      'transfer_rate': double.tryParse(price.text.trim()) ?? 0,
      'item_id': itemId,
    };
    await _run(
        () async => p == null
            ? await supabase.from('unit_products').insert(row)
            : await supabase.from('unit_products').update(row).eq('id', p['id']),
        'Saved.');
  }

  Future<void> _editRecipe(Map<String, dynamic> p) async {
    final ctl = <String, TextEditingController>{
      for (final m in _materials)
        '${m['id']}': TextEditingController(
            text: () {
              final r = _recipeOf('${p['id']}').where((x) => '${x['material_id']}' == '${m['id']}').firstOrNull;
              return r == null ? '' : qty(r['qty_per_unit']);
            }()),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Recipe: 1 ${p['unit']} of ${p['name']}'),
        content: SizedBox(
          width: 420,
          height: 460,
          child: _materials.isEmpty
              ? const Text('Add raw materials first.')
              : ListView(children: [
                  const Text('How much of each material goes into ONE unit. Leave empty if not used.'),
                  for (final m in _materials)
                    Row(children: [
                      Expanded(child: Text('${m['name']}')),
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: ctl['${m['id']}'],
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(isDense: true, suffixText: '${m['unit']}'),
                        ),
                      ),
                    ]),
                ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save recipe')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await supabase.from('unit_recipes').delete().eq('product_id', p['id']);
      final rows = [
        for (final e in ctl.entries)
          if ((double.tryParse(e.value.text.trim()) ?? 0) > 0)
            {'product_id': p['id'], 'material_id': e.key, 'qty_per_unit': double.parse(e.value.text.trim())},
      ];
      if (rows.isNotEmpty) await supabase.from('unit_recipes').insert(rows);
    }, 'Recipe saved.');
  }

  Future<bool> _confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes')),
          ],
        ),
      ) ==
      true;

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 4,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Manufacturing unit'),
            actions: [IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load)],
            bottom: const TabBar(tabs: [
              Tab(icon: Icon(Icons.inventory_outlined), text: 'Stock'),
              Tab(icon: Icon(Icons.blender_outlined), text: 'Make'),
              Tab(icon: Icon(Icons.local_shipping_outlined), text: 'Send'),
              Tab(icon: Icon(Icons.tune), text: 'Setup'),
            ]),
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text(_error!))
                  : TabBarView(children: [_stockTab(), _makeTab(), _sendTab(), _setupTab()]),
        ),
      );
}
