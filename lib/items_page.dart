import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'config.dart';
import 'photos.dart';
import 'tally_sync.dart';

/// All store items (later filled from Tally automatically). Manager can rename for the app,
/// set category, hide an item from outlets, and (until the Tally link is on) type rate and stock.
class ItemsPage extends StatefulWidget {
  const ItemsPage({super.key});

  @override
  State<ItemsPage> createState() => _ItemsPageState();
}

class _ItemsPageState extends State<ItemsPage> {
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _firms = [];
  final _search = TextEditingController();
  String? _firm; // null = both firms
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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('items').select('*, item_prices(level, rate)').order('category').order('name'),
        supabase.from('firms').select().order('sort_order'),
      ]);
      _items = List<Map<String, dynamic>>.from(res[0] as List);
      _firms = List<Map<String, dynamic>>.from(res[1] as List);
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  String _firmName(dynamic id) =>
      '${_firms.firstWhere((f) => f['id'] == id, orElse: () => {'name': '-'})['name']}';

  List<Map<String, dynamic>> get _shown {
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return _items.where((i) {
      if (_firm != null && i['firm_id'] != _firm) return false;
      final hay = '${i['name']} ${i['tally_name']} ${i['category']}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
  }

  Future<void> _edit([Map<String, dynamic>? item]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ItemForm(item: item, firms: _firms, categories: {
        for (final i in _items) '${i['category']}',
      }.toList()..sort()),
    );
    if (saved == true) _load();
  }

  Future<void> _toggle(Map<String, dynamic> i, bool v) async {
    setState(() => i['visible'] = v);
    try {
      await supabase.from('items').update({'visible': v}).eq('id', i['id']);
    } catch (e) {
      setState(() => i['visible'] = !v);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  /// Uploads many item photos at once: a folder with photos.txt (file <TAB> K/C <TAB> item name) + the photos.
  Future<void> _importPhotos() async {
    final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Choose the item photos folder');
    if (dir == null || !mounted) return;
    final listFile = File('$dir${Platform.pathSeparator}photos.txt');
    if (!await listFile.exists()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('photos.txt is not in that folder. Choose the folder from Claude.')));
      return;
    }
    final rows = [
      for (final l in await listFile.readAsLines())
        if (l.split('\t').length >= 3) l.split('\t'),
    ];
    String? firmId(String letter) {
      for (final f in _firms) {
        final name = '${f['name']}'.toLowerCase();
        if (letter == 'K' && name.startsWith('khatri')) return '${f['id']}';
        if (letter == 'C' && name.startsWith('classic')) return '${f['id']}';
      }
      return null;
    }

    final progress = ValueNotifier<String>('Starting…');
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Uploading photos'),
        content: Row(children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator()),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, _) => Text(v))),
        ]),
      ),
    );
    var done = 0;
    final problems = <String>[];
    for (var k = 0; k < rows.length; k++) {
      final r = rows[k];
      final file = File('$dir${Platform.pathSeparator}${r[0].trim()}');
      final fid = firmId(r[1].trim());
      final name = r[2].trim().toLowerCase();
      progress.value = '${k + 1} of ${rows.length}: ${r[2].trim()}';
      Map<String, dynamic>? item;
      for (final i in _items) {
        if ('${i['firm_id']}' == fid && '${i['name']}'.trim().toLowerCase() == name) item = i;
      }
      if (item == null || !await file.exists()) {
        problems.add(r[2].trim());
        continue;
      }
      try {
        final url = await uploadPhoto(await file.readAsBytes(), 'items/${item['id']}.jpg');
        await supabase.from('items').update({'image_url': url}).eq('id', item['id']);
        item['image_url'] = url;
        done++;
      } catch (e) {
        problems.add('${r[2].trim()} (${niceError(e)})');
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    await _load();
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('$done photos uploaded'),
        content: problems.isEmpty
            ? const Text('All done. Outlets see the photos in the shop now.')
            : SizedBox(
                width: 420,
                child: SingleChildScrollView(child: Text('Not done (${problems.length}):\n${problems.join('\n')}')),
              ),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Items'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          if (Platform.isWindows)
            IconButton(
              tooltip: 'Import photos (folder from Claude)',
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _importPhotos,
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add item')),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Search item, Tally name or category',
                        isDense: true,
                      ),
                    ),
                  ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(children: [
                      ChoiceChip(
                        label: Text('Both firms (${_items.length})'),
                        selected: _firm == null,
                        onSelected: (_) => setState(() => _firm = null),
                      ),
                      for (final f in _firms)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: ChoiceChip(
                            label: Text('${f['name']} (${_items.where((i) => i['firm_id'] == f['id']).length})'),
                            selected: _firm == f['id'],
                            onSelected: (_) => setState(() => _firm = f['id']),
                          ),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: shown.isEmpty
                        ? const Center(child: Text('No items yet. They will come from Tally, or tap "Add item".'))
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                            itemCount: shown.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, k) {
                              final i = shown[k];
                              final stock = n(i['stock_qty']);
                              return ListTile(
                                onTap: () => _edit(i),
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: NetPhoto(
                                      url: i['image_url'] as String?, width: 44, height: 44, icon: Icons.fastfood_outlined),
                                ),
                                title: Text('${i['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text([
                                  '${i['category']}',
                                  _firmName(i['firm_id']),
                                  'Tally: ${i['tally_name']}',
                                  if (i['on_request'] == true) 'On request',
                                  if ((i['only_parties'] as List?)?.isNotEmpty ?? false)
                                    'Only ${(i['only_parties'] as List).length} outlet(s)',
                                  for (final p in (i['item_prices'] as List? ?? [])) '${p['level']} ${rs(p['rate'])}',
                                  if (n(i['rate']) <= 0 && i['on_request'] != true)
                                    n(i['bill_rate']) > 0 ? 'No Tally price: last bill ${rs(i['bill_rate'])}' : 'No Tally price: rate typed while packing',
                                ].join('  ·  ')),
                                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text('${rs(i['rate'])} / ${i['unit']}',
                                          style: const TextStyle(fontWeight: FontWeight.w600)),
                                      Text('Stock ${qty(stock)}',
                                          style: TextStyle(
                                              color: stock > 0 ? Colors.green.shade800 : Colors.red.shade700)),
                                    ],
                                  ),
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: 'Show to outlets',
                                    child: Switch(value: i['visible'] == true, onChanged: (v) => _toggle(i, v)),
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

/// Edit one item from anywhere (order screen). true = saved.
Future<bool> editItemById(BuildContext context, String id) async {
  final res = await Future.wait<dynamic>([
    supabase.from('items').select('*, item_prices(level, rate)').eq('id', id).single(),
    supabase.from('firms').select().order('sort_order'),
    supabase.from('items').select('category'),
  ]);
  if (!context.mounted) return false;
  final cats = {for (final r in res[2] as List) '${r['category']}'}.toList()..sort();
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _ItemForm(
      item: Map<String, dynamic>.from(res[0] as Map),
      firms: List<Map<String, dynamic>>.from(res[1] as List),
      categories: cats,
    ),
  );
  return saved == true;
}

class _ItemForm extends StatefulWidget {
  final Map<String, dynamic>? item;
  final List<Map<String, dynamic>> firms;
  final List<String> categories;
  const _ItemForm({this.item, required this.firms, required this.categories});

  @override
  State<_ItemForm> createState() => _ItemFormState();
}

class _ItemFormState extends State<_ItemForm> {
  late final _name = TextEditingController(text: '${widget.item?['name'] ?? ''}');
  late final _tally = TextEditingController(text: '${widget.item?['tally_name'] ?? ''}');
  late final _cat = TextEditingController(text: '${widget.item?['category'] ?? ''}');
  late final _unit = TextEditingController(text: '${widget.item?['unit'] ?? 'Kg'}');
  late final _outletUnit = TextEditingController(text: '${widget.item?['outlet_unit'] ?? ''}');
  late final _nameHi = TextEditingController(text: '${widget.item?['name_hi'] ?? ''}');
  late final _rate = TextEditingController(text: widget.item == null ? '' : qty(widget.item!['rate']));
  late final _stock = TextEditingController(text: widget.item == null ? '' : qty(widget.item!['stock_qty']));
  late String? _firm = widget.item?['firm_id'] ?? (widget.firms.isEmpty ? null : widget.firms.first['id']);
  bool _saving = false;
  String? _error;
  late bool _onRequest = widget.item?['on_request'] == true;
  late String? _image = widget.item?['image_url'] as String?;
  bool _uploading = false;
  // exclusive product: only these outlets see it (empty = all outlets)
  late List<String> _only = [for (final p in (widget.item?['only_parties'] as List? ?? [])) '$p'];
  late final List<String> _only0 = List.of(_only);
  List<Map<String, dynamic>> _parties = [];

  // all items (name shown to outlets -> Tally items) for linking
  List<Map<String, dynamic>> _all = [];

  @override
  void initState() {
    super.initState();
    _loadParties();
    _loadAll();
    _name.addListener(() => setState(() {}));
  }

  Future<void> _loadAll() async {
    try {
      final r = await supabase.from('items').select('id, name, tally_name, firm_id, stock_qty, firms(name)');
      if (mounted) setState(() => _all = List<Map<String, dynamic>>.from(r as List));
    } catch (_) {}
  }

  static String _k(dynamic s) => '${s ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// the other Tally items that outlets see as the same product
  List<Map<String, dynamic>> get _linked => [
        for (final i in _all)
          if (_k(i['name']) == _k(_name.text) && _k(i['name']).isNotEmpty && i['id'] != widget.item?['id']) i,
      ];

  Future<void> _pickProduct() async {
    final names = {for (final i in _all) '${i['name']}'.trim()}.where((x) => x.isNotEmpty).toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final q = TextEditingController();
    final pick = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final w = q.text.toLowerCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
        final list = names.where((n) => w.every(n.toLowerCase().contains)).take(80).toList();
        return AlertDialog(
          title: const Text('Link to an outlet product'),
          content: SizedBox(
            width: 420,
            height: 440,
            child: Column(children: [
              TextField(
                controller: q,
                autofocus: true,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search product'),
                onChanged: (_) => set(() {}),
              ),
              Expanded(
                child: ListView(children: [
                  for (final n in list)
                    ListTile(
                      dense: true,
                      title: Text(n),
                      subtitle: Text(
                        _all.where((i) => _k(i['name']) == _k(n)).map((i) => '${i['tally_name']}').join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(c, n),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        );
      }),
    );
    if (pick != null) _name.text = pick;
  }

  Future<void> _loadParties() async {
    try {
      final r = await supabase.from('parties').select('id, name').eq('active', true).order('name');
      if (mounted) setState(() => _parties = List<Map<String, dynamic>>.from(r as List));
    } catch (_) {}
  }

  String get _onlyText {
    if (_only.isEmpty) return 'All outlets';
    final names = [
      for (final id in _only) '${_parties.firstWhere((p) => '${p['id']}' == id, orElse: () => {'name': '?'})['name']}'
    ];
    return names.join(', ');
  }

  Future<void> _pickOutlets() async {
    if (_parties.isEmpty) await _loadParties();
    if (!mounted) return;
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => OutletPicker(parties: _parties, selected: _only),
    );
    if (picked != null) setState(() => _only = picked);
  }

  Future<void> _pickImage() async {
    final bytes = await pickPhoto(context);
    if (bytes == null) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final key = widget.item?['id'] ?? DateTime.now().millisecondsSinceEpoch;
      final url = await uploadPhoto(bytes, 'items/$key.jpg');
      setState(() => _image = url);
    } catch (e) {
      setState(() => _error = 'Photo not saved: ${niceError(e)}');
    }
    if (mounted) setState(() => _uploading = false);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final tally = _tally.text.trim().isEmpty ? name : _tally.text.trim();
    if (name.isEmpty || _firm == null) {
      setState(() => _error = 'Enter the item name and choose the firm.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final data = {
      'name': name,
      'tally_name': tally,
      'firm_id': _firm,
      'category': _cat.text.trim().isEmpty ? 'Other' : _cat.text.trim(),
      'unit': _unit.text.trim().isEmpty ? 'Nos' : _unit.text.trim(),
      'outlet_unit': _outletUnit.text.trim().isEmpty ? null : _outletUnit.text.trim(),
      'name_hi': _nameHi.text.trim().isEmpty ? null : _nameHi.text.trim(),
      'rate': double.tryParse(_rate.text.trim()) ?? 0,
      'stock_qty': double.tryParse(_stock.text.trim()) ?? 0,
      'on_request': _onRequest,
      'image_url': _image,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      if (widget.item == null) {
        await supabase.from('items').insert(data);
      } else {
        await supabase.from('items').update(data).eq('id', widget.item!['id']);
        final same = _only.length == _only0.length && _only.toSet().containsAll(_only0);
        if (!same) {
          await supabase.rpc('set_item_outlets', params: {'p_item': widget.item!['id'], 'p_parties': _only});
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _error = niceError(e).contains('duplicate') ? 'This Tally name already exists in this firm.' : niceError(e);
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.item == null ? 'Add item' : 'Edit item'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: _image == null
                    ? NetPhoto(width: 96, height: 96, icon: Icons.fastfood_outlined)
                    : InkWell(
                        onTap: () => showPhoto(context, _image!),
                        child: NetPhoto(url: _image, width: 96, height: 96),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Photo (outlets see it in the shop)'),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, children: [
                    FilledButton.tonalIcon(
                      onPressed: _uploading || _saving ? null : _pickImage,
                      icon: _uploading
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.add_a_photo_outlined, size: 18),
                      label: Text(_image == null ? 'Add photo' : 'Change'),
                    ),
                    if (_image != null)
                      TextButton(
                        onPressed: _uploading ? null : () => setState(() => _image = null),
                        child: const Text('Remove'),
                      ),
                  ]),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _firm,
              decoration: const InputDecoration(labelText: 'Firm (Tally company)'),
              items: [
                for (final f in widget.firms) DropdownMenuItem(value: '${f['id']}', child: Text('${f['name']}')),
              ],
              onChanged: (v) => setState(() => _firm = v),
            ),
            const SizedBox(height: 10),
            TextField(
                controller: _name,
                decoration: const InputDecoration(
                  labelText: 'Name shown to outlets',
                  helperText: 'Same name in different firms or brands = ONE product for outlets '
                      '(the order takes the one that has stock; staff can change or split it)',
                  helperMaxLines: 2,
                )),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _all.isEmpty ? null : _pickProduct,
                icon: const Icon(Icons.link, size: 18),
                label: const Text('Link to another product / change link'),
              ),
            ),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.blueGrey.shade50, borderRadius: BorderRadius.circular(10)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Outlets see "${_name.text.trim()}". Tally items in it:',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                Text('• ${_tally.text.trim().isEmpty ? _name.text.trim() : _tally.text.trim()}  (this item)',
                    style: const TextStyle(fontSize: 12.5)),
                for (final i in _linked)
                  Text('• ${i['tally_name']}  ·  ${(i['firms'] as Map?)?['name'] ?? ''}  ·  stock ${qty(i['stock_qty'])}',
                      style: const TextStyle(fontSize: 12.5)),
                if (_linked.isEmpty)
                  const Text('No other Tally item is linked. To join it with another, use "Link to another product".',
                      style: TextStyle(fontSize: 12, color: Colors.black54)),
              ]),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nameHi,
              decoration: const InputDecoration(
                labelText: 'Hindi name (for the packer)',
                hintText: 'e.g. फ्रेंच फ्राइज़',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _tally,
              // an item that came from Tally keeps its Tally name: change that in Tally itself
              readOnly: widget.item != null,
              decoration: InputDecoration(
                labelText: 'Exact name in Tally',
                hintText: 'Empty = same as above',
                helperText: widget.item != null
                    ? 'Change this in Tally (comes with the next sync). To change what outlets see, edit "Name shown to outlets".'
                    : null,
                helperMaxLines: 3,
                suffixIcon: widget.item != null ? const Icon(Icons.lock_outline, size: 18) : null,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _cat,
              decoration: const InputDecoration(labelText: 'Category (e.g. Spices, Sauces)'),
            ),
            if (widget.categories.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final c in widget.categories)
                    ActionChip(
                      label: Text(c),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => _cat.text = c),
                    ),
                ]),
              ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: _unit, decoration: const InputDecoration(labelText: 'Unit (Tally)'))),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _outletUnit,
                  decoration: const InputDecoration(labelText: 'Unit shown to outlets', hintText: 'Empty = Tally unit'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _rate,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Selling rate', prefixText: '₹ '),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _stock,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Stock'),
                ),
              ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('On request (equipment etc.)'),
              subtitle: const Text('Always available to order, no stock check. If there is no rate, '
                  'the manager enters the price when approving.'),
              value: _onRequest,
              onChanged: (v) => setState(() => _onRequest = v),
            ),
            if (widget.item != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_only.isEmpty ? Icons.storefront_outlined : Icons.lock_outline,
                    color: _only.isEmpty ? null : Colors.deepPurple),
                title: const Text('Only for these outlets'),
                subtitle: Text(_only.isEmpty ? 'All outlets (empty = everyone sees it)' : _onlyText,
                    style: TextStyle(color: _only.isEmpty ? null : Colors.deepPurple, fontWeight: _only.isEmpty ? null : FontWeight.w600)),
                trailing: const Icon(Icons.edit_outlined),
                onTap: _saving ? null : _pickOutlets,
              ),
            const SizedBox(height: 6),
            Text('Rate and stock are updated from Tally by the Tally sync.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _saving || _uploading ? null : _save, child: const Text('Save')),
      ],
    );
  }
}


/// Tick the outlets that may see an exclusive product.
class OutletPicker extends StatefulWidget {
  final List<Map<String, dynamic>> parties;
  final List<String> selected;
  final String title;
  final String noneText; // shown when nothing is ticked
  final String someText; // shown when some are ticked
  final String clearLabel;
  const OutletPicker({
    super.key,
    required this.parties,
    required this.selected,
    this.title = 'Only for these outlets',
    this.noneText = 'Nothing ticked = ALL outlets see this product.',
    this.someText = 'outlet(s) ticked. Only they see it.',
    this.clearLabel = 'All outlets',
  });

  @override
  State<OutletPicker> createState() => OutletPickerState();
}

class OutletPickerState extends State<OutletPicker> {
  late final Set<String> _sel = widget.selected.toSet();
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final p in widget.parties)
        // any word order: "wrapstick singhana" finds "Singhana Wrapstick"
        if (_q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).every('${p['name']}'.toLowerCase().contains)) p
    ];
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        height: 460,
        child: Column(children: [
          Text(_sel.isEmpty ? widget.noneText : '${_sel.length} ${widget.someText}',
              style: TextStyle(color: Colors.grey.shade700)),
          const SizedBox(height: 6),
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search outlet', isDense: true),
            onChanged: (v) => setState(() => _q = v.trim()),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: ListView(children: [
              for (final p in shown)
                CheckboxListTile(
                  dense: true,
                  value: _sel.contains('${p['id']}'),
                  title: Text('${p['name']}'),
                  onChanged: (v) => setState(() => v == true ? _sel.add('${p['id']}') : _sel.remove('${p['id']}')),
                ),
            ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => setState(_sel.clear), child: Text(widget.clearLabel)),
        TextButton(
            onPressed: () => setState(() => _sel.addAll([for (final p in widget.parties) '${p['id']}'])),
            child: const Text('Tick all')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, _sel.toList()), child: const Text('Done')),
      ],
    );
  }
}
