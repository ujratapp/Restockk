import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'alert.dart';
import 'auto_print.dart';
import 'prefs.dart';
import 'time_keypad.dart';
import 'config.dart';
import 'home.dart';
import 'items_page.dart' show editItemById;
import 'opening_page.dart';
import 'order_share.dart' show sortAsChosen;
import 'photos.dart';
import 'slip.dart';
import 'tally_sync.dart';

/// Store inbox: new orders arrive here by themselves (live).
/// helper = store helper: only approved / packed orders, no prices.
class OrdersPage extends StatefulWidget {
  final bool helper;
  const OrdersPage({super.key, this.helper = false});

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  late String _filter = widget.helper ? 'approved' : 'placed';
  Map<String, String> _partyNames = {};
  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;
  String? _error;
  RealtimeChannel? _channel;
  Timer? _timer;
  Set<String> _seenNew = {};
  Map<String, int> _seenShort = {};
  bool _first = true;
  int _toPush = 0; // orders waiting for "Push to invoice"

  @override
  void initState() {
    super.initState();
    _load();
    // instant updates when the database tells us; plus a check every 15 seconds as a backup
    _channel = supabase
        .channel('orders-inbox')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'orders',
          callback: (_) => _load(quiet: true),
        )
        .subscribe();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _load(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_channel != null) supabase.removeChannel(_channel!);
    super.dispose();
  }

  bool _busy = false;
  Future<void> _load({bool quiet = false}) async {
    if (_busy) return;
    _busy = true;
    if (!quiet) {
      setState(() {
        _loading = _orders.isEmpty;
        _error = null;
      });
    }
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('orders').select().order('placed_at', ascending: false).limit(400),
        supabase.rpc('order_party_names'),
      ]);
      _orders = List<Map<String, dynamic>>.from(res[0] as List);
      if (!widget.helper && Me.isStaff) {
        try {
          _toPush = (await supabase.rpc('tally_push_waiting') as num?)?.toInt() ?? 0;
        } catch (_) {
          _toPush = 0; // database update 15 not run yet
        }
      }
      _partyNames = {for (final p in res[1] as List) '${p['id']}': '${p['name']}'};
      _error = null;
      // sound + message: manager = new orders and short items; packer = new orders to pack
      String no(String id) => '#${_orders.firstWhere((o) => '${o['id']}' == id)['order_no']}';
      final newIds = {
        for (final o in _orders)
          if (o['status'] == (widget.helper ? 'approved' : 'placed')) '${o['id']}',
      };
      final fresh = newIds.difference(_seenNew);
      final shorts = {
        for (final o in _orders)
          if ((o['short_count'] as int? ?? 0) > 0 && ['approved', 'packed'].contains(o['status']))
            '${o['id']}': o['short_count'] as int,
      };
      final moreShort = [
        for (final e in shorts.entries)
          if ((_seenShort[e.key] ?? 0) < e.value) e.key,
      ];
      if (!_first && mounted) {
        final msgs = <String>[
          if (fresh.isNotEmpty)
            widget.helper
                ? (fresh.length == 1 ? 'New order to pack: ${no(fresh.first)}' : '${fresh.length} new orders to pack')
                : (fresh.length == 1 ? 'New order received' : '${fresh.length} new orders received'),
          if (!widget.helper && moreShort.isNotEmpty)
            'Packer marked SHORT items on order ${moreShort.map(no).join(', ')}',
        ];
        if (msgs.isNotEmpty) {
          ding();
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(msgs.join('\n')),
            duration: const Duration(seconds: 6),
          ));
        }
      }
      _seenNew = newIds;
      _seenShort = shorts;
      _first = false;
    } catch (e) {
      if (!quiet || _orders.isEmpty) _error = niceError(e);
    }
    _busy = false;
    if (mounted) setState(() => _loading = false);
  }

  /// Releases the bills of DISPATCHED orders to Tally (made by the store computer).
  Future<void> _pushInvoices() async {
    if (_toPush == 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('No dispatched orders are waiting for invoicing. Orders can be invoiced after dispatch.')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Push to invoice?'),
        content: Text('$_toPush dispatched ${_toPush == 1 ? 'order' : 'orders'} will be invoiced in Tally now, '
            'with the quantities that were dispatched.\n\n'
            'Orders that are approved or packed but not dispatched yet wait until they are dispatched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Push to invoice')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final done = (await supabase.rpc('tally_push_invoices') as num?)?.toInt() ?? 0;
      // tell the store computer to make the bills NOW (it checks every 30 seconds)
      try {
        await supabase.from('settings')
            .upsert({'key': 'bills_request', 'value': DateTime.now().toUtc().toIso8601String()});
      } catch (_) {}
      if (Platform.isWindows && TallySync.instance.auto.value) TallySync.instance.sendBills();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('$done ${done == 1 ? 'order' : 'orders'} sent for invoicing. '
                'The store computer makes the bills in Tally within about a minute, '
                'and they show in the outlet app right after (needs Tally open).')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
    _load(quiet: true);
  }

  List<(String, String)> get _filters => widget.helper
      ? const [('approved', 'To pack'), ('packed', 'Packed'), ('dispatched', 'Dispatched')]
      : const [
          ('placed', 'New'),
          ('approved', 'Approved'),
          ('packed', 'Packed'),
          ('dispatched', 'Dispatched'),
          ('all', 'All'),
        ];

  @override
  Widget build(BuildContext context) {
    final all = _orders;
    int count(String st) => all.where((o) => o['status'] == st).length;
    final shown = _filter == 'all' ? all : all.where((o) => o['status'] == _filter).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.helper ? 'Packing & dispatch' : 'Orders'),
        actions: [
          if (!widget.helper)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: FilledButton.tonalIcon(
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const OpeningListPage()))
                    .then((_) => _load(quiet: true)),
                icon: const Icon(Icons.add_business_outlined),
                label: const Text('New outlet goods'),
              ),
            ),
          if (!widget.helper && Me.isStaff)
            MediaQuery.sizeOf(context).width < 600
                ? IconButton(
                    tooltip: 'Push to invoice',
                    onPressed: _pushInvoices,
                    icon: Badge(
                      isLabelVisible: _toPush > 0,
                      label: Text('$_toPush'),
                      child: const Icon(Icons.receipt_long_outlined),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: FilledButton.icon(
                      onPressed: _pushInvoices,
                      icon: const Icon(Icons.receipt_long_outlined),
                      label: Text(_toPush > 0 ? 'Push to invoice ($_toPush)' : 'Push to invoice'),
                    ),
                  ),
          if (widget.helper) const HindiToggle(),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _load()),
          if (widget.helper) const LogoutButton(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('Could not load orders: $_error'),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: () => _load(), child: const Text('Try again')),
                  ]),
                )
              : Column(children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Row(children: [
                      for (final f in _filters)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(f.$1 == 'all' ? f.$2 : '${f.$2} (${count(f.$1)})'),
                            selected: _filter == f.$1,
                            onSelected: (_) => setState(() => _filter = f.$1),
                          ),
                        ),
                    ]),
                  ),
                  Expanded(
                    child: shown.isEmpty
                        ? Center(
                            child: Text(_filter == 'placed' ? 'No new orders right now.' : 'Nothing here.',
                                style: TextStyle(color: Colors.grey.shade700)),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: shown.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 6),
                            itemBuilder: (_, i) => _tile(shown[i]),
                          ),
                  ),
                ]),
    );
  }

  Widget _tile(Map<String, dynamic> o) {
    final status = '${o['status']}';
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => OrderDetailPage(orderId: '${o['id']}', helper: widget.helper)),
        ).then((_) => _load(quiet: true)),
        leading: CircleAvatar(
          backgroundColor: statusColor(status).withValues(alpha: 0.15),
          child: Icon(statusIcon(status), color: statusColor(status)),
        ),
        title: widget.helper
            ? Text.rich(TextSpan(children: [
                TextSpan(text: '${_partyNames['${o['party_id']}'] ?? '…'}\n',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                TextSpan(text: 'किसका ऑर्डर · ऑर्डर नं. #${o['order_no']}',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
              ]))
            : Text('#${o['order_no']}  ·  ${_partyNames['${o['party_id']}'] ?? '…'}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          when(o['placed_at']),
          statusLabel[status] ?? status,
          if (o['opening'] == true) 'NEW OUTLET',
          if (o['booking'] == true) o['paid_at'] == null ? 'BOOKING · payment pending' : 'BOOKING · paid',
          if (o['printed_at'] != null) 'Printed',
          if (!widget.helper && (o['short_count'] as int? ?? 0) > 0) 'SHORT ${o['short_count']}',
          if (o['boxes'] != null) '${o['boxes']} box(es)',
          if (o['bus_no'] != null) 'Bus ${o['bus_no']}',
          if (!widget.helper && status != 'placed' && status != 'rejected' && status != 'cancelled')
            o['tally_status'] == 'sent'
                ? 'In Tally'
                : o['tally_status'] == 'error'
                    ? 'Tally problem'
                    : 'Tally waiting',
        ].join('  ·  ')),
        trailing: widget.helper
            ? const Icon(Icons.chevron_right)
            : Text(rs(o['total']), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ),
    );
  }
}

Color statusColor(String s) => switch (s) {
      'placed' => Colors.orange.shade800,
      'approved' => Colors.blue.shade700,
      'packed' => Colors.purple.shade600,
      'dispatched' => Colors.green.shade700,
      _ => Colors.grey.shade600,
    };

IconData statusIcon(String s) => switch (s) {
      'placed' => Icons.fiber_new_outlined,
      'approved' => Icons.thumb_up_alt_outlined,
      'packed' => Icons.inventory_outlined,
      'dispatched' => Icons.local_shipping_outlined,
      'rejected' => Icons.block,
      _ => Icons.close,
    };

// ------------------------------------------------------------------
/// One order: check items, change quantities, approve, print, pack, dispatch.
class OrderDetailPage extends StatefulWidget {
  final String orderId;
  final bool helper;
  const OrderDetailPage({super.key, required this.orderId, this.helper = false});

  @override
  State<OrderDetailPage> createState() => _OrderDetailPageState();
}

class _OrderDetailPageState extends State<OrderDetailPage> {
  Map<String, dynamic>? _order;
  List<Map<String, dynamic>> _lines = [];
  List<Map<String, dynamic>> _invoices = [];
  Map<String, dynamic> _options = {}; // line id -> other companies of the same product
  final Map<String, TextEditingController> _qty = {};
  final Map<String, TextEditingController> _rate = {};
  final _note = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  String? _error;

  bool get _staff => !widget.helper && Me.isStaff;
  String get _status => '${_order?['status'] ?? ''}';
  /// packer (or manager) is packing this order: tick items, short items
  bool get _packing => ['approved', 'packed'].contains(_status) && (widget.helper || Me.isStaff);
  int get _ticked => _lines.where((l) => n(l['qty']) > 0 && l['packed'] == true).length;
  int get _toPack => _lines.where((l) => n(l['qty']) > 0).length;

  Future<void> _tick(Map<String, dynamic> l, bool packed, {double? packedQty}) async {
    final before = (l['packed'], l['packed_qty']);
    setState(() {
      l['packed'] = packed;
      l['packed_qty'] = packedQty != null && packedQty < n(l['qty']) ? packedQty : null;
    });
    try {
      await supabase.rpc('pack_line', params: {'p_line': l['id'], 'p_packed': packed, 'p_packed_qty': packedQty});
    } catch (e) {
      setState(() {
        l['packed'] = before.$1;
        l['packed_qty'] = before.$2;
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  Future<void> _short(Map<String, dynamic> l) async {
    final it = l['items'] as Map? ?? {};
    final c = TextEditingController(text: l['packed_qty'] == null ? '' : qty(l['packed_qty']));
    final v = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Short: ${it['name'] ?? ''}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('To send: ${qty(l['qty'])} ${it['unit'] ?? ''}'),
          const SizedBox(height: 8),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'How much did you pack?', suffixText: '${it['unit'] ?? ''}'),
          ),
          const SizedBox(height: 6),
          Text('The manager will see it and correct the bill.', style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, double.tryParse(c.text.trim()) ?? 0), child: const Text('Save')),
        ],
      ),
    );
    if (v != null) await _tick(l, true, packedQty: v);
  }
  bool get _editable => _staff && ['placed', 'approved', 'packed', 'dispatched'].contains(_status);

  @override
  void initState() {
    super.initState();
    Prefs.hindi.addListener(_hindiChanged);
    _load();
    _loadPrint();
  }

  void _hindiChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Prefs.hindi.removeListener(_hindiChanged);
    for (final c in [..._qty.values, ..._rate.values]) {
      c.dispose();
    }
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await Future.wait<dynamic>([
        supabase.from('orders').select('*, parties(name, phone, address)').eq('id', widget.orderId).single(),
        supabase.rpc('order_party_names'),
        supabase
            .from('order_lines')
            .select('*, items(name, name_hi, unit, outlet_unit, tally_name, stock_qty, firm_id, pack_qty, pack_name, firms(name))')
            .eq('order_id', widget.orderId),
        if (!widget.helper)
          supabase.from('order_invoices').select('*, firms(name)').eq('order_id', widget.orderId),
      ]);
      _order = Map<String, dynamic>.from(res[0] as Map);
      if (_order!['parties'] == null) {
        // packer: outlet name from the names-only list
        for (final p in res[1] as List) {
          if ('${p['id']}' == '${_order!['party_id']}') _order!['parties'] = Map<String, dynamic>.from(p as Map);
        }
      }
      _lines = List<Map<String, dynamic>>.from(res[2] as List);
      sortAsChosen(_lines); // same sequence and numbers as the outlet's WhatsApp list
      _invoices = widget.helper ? [] : List<Map<String, dynamic>>.from(res[3] as List);
      if (_canSwap) {
        try {
          _options = Map<String, dynamic>.from(
              await supabase.rpc('order_options', params: {'p_order': widget.orderId}) as Map);
        } catch (_) {
          _options = {}; // database update 15 not run yet
        }
      }
      for (final l in _lines) {
        _qty.putIfAbsent('${l['id']}', () => TextEditingController()).text = qty(l['qty']);
        _rate.putIfAbsent('${l['id']}', () => TextEditingController()).text = n(l['rate']) == 0 ? '' : qty(l['rate']);
      }
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  double _lineQty(Map<String, dynamic> l) =>
      double.tryParse(_qty['${l['id']}']?.text.trim() ?? '') ?? n(l['qty']);

  double _lineRate(Map<String, dynamic> l) =>
      double.tryParse(_rate['${l['id']}']?.text.trim() ?? '') ?? (_rate['${l['id']}']?.text.trim().isEmpty == true ? 0.0 : n(l['rate']));

  double get _total => _lines.fold(0, (t, l) => t + _lineQty(l) * _lineRate(l));

  List<Map<String, dynamic>> get _changes => [
        for (final l in _lines)
          if (_lineQty(l) != n(l['qty']) || _lineRate(l) != n(l['rate']))
            {'line_id': l['id'], 'qty': _lineQty(l), 'rate': _lineRate(l)},
      ];

  Future<void> _run(Future<void> Function() job, String done) async {
    setState(() => _busy = true);
    try {
      await job();
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  bool get _canSwap => (widget.helper || Me.isStaff) && ['placed', 'approved', 'packed'].contains(_status);

  /// Manager / packer: send this product from another company.
  Future<void> _swap(Map<String, dynamic> l) async {
    final opts = List<Map<String, dynamic>>.from((_options['${l['id']}'] as List?) ?? []);
    final it = l['items'] as Map? ?? {};
    final pick = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('${it['name'] ?? ''}: change brand / split'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('Now: ${(it['firms'] as Map?)?['name'] ?? ''}  ·  stock ${qty(it['stock_qty'])}',
                style: TextStyle(color: Colors.grey.shade700)),
          ),
          for (final o in opts)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, '${o['id']}'),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${o['firm'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${o['tally_name'] ?? o['name']}'),
                trailing: Text('Stock ${qty(o['stock'])}',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: n(o['stock']) >= _lineQty(l) ? Colors.green.shade800 : Colors.red.shade700)),
              ),
            ),
        ],
      ),
    );
    if (pick == null || !mounted) return;
    final opt = opts.firstWhere((x) => '${x['id']}' == pick);
    final lineQty = n(l['qty']);
    final qc = TextEditingController(
        text: qty(n(opt['stock']) > 0 && n(opt['stock']) < lineQty ? n(opt['stock']) : lineQty));
    final q = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Send from ${opt['firm'] ?? ''}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${opt['tally_name'] ?? opt['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('Stock ${qty(opt['stock'])} ${opt['unit'] ?? ''}', style: TextStyle(color: Colors.grey.shade700)),
          const SizedBox(height: 12),
          Text('This line: ${qty(lineQty)}. How many from this brand?'),
          const SizedBox(height: 6),
          TextField(
            controller: qc,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              helperText: 'All = change the brand.  Less = split (the rest stays on the first brand).',
              helperMaxLines: 2,
            ),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, double.tryParse(qc.text.trim())), child: const Text('OK')),
        ],
      ),
    );
    if (q == null || q <= 0) return;
    if (q >= lineQty) {
      await _run(() async {
        await supabase.rpc('swap_line_item', params: {'p_line': l['id'], 'p_item': pick});
      }, 'Brand changed.');
    } else {
      await _run(() async {
        await supabase.rpc('split_line', params: {'p_line': l['id'], 'p_item': pick, 'p_qty': q});
      }, 'Split: ${qty(q)} from ${opt['firm'] ?? ''}, ${qty(lineQty - q)} stays.');
    }
  }

  bool get _booking => _order?['booking'] == true;
  bool get _paid => _order?['paid_at'] != null;

  Future<void> _editItem(Map<String, dynamic> l) async {
    try {
      final saved = await editItemById(context, '${l['item_id']}');
      if (!saved || !mounted) return;
      final keepQ = {for (final e in _qty.entries) e.key: e.value.text};
      final keepR = {for (final e in _rate.entries) e.key: e.value.text};
      await _load();
      if (!mounted) return;
      setState(() {
        for (final e in keepQ.entries) _qty[e.key]?.text = e.value;
        for (final e in keepR.entries) _rate[e.key]?.text = e.value;
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }

  bool get _canAdd => _staff && ['placed', 'approved', 'packed'].contains(_status);

  /// The store adds goods the outlet forgot (shown as "Added by store").
  Future<void> _addItem() async {
    List<Map<String, dynamic>> all;
    try {
      all = List<Map<String, dynamic>>.from(
          await supabase.rpc('store_item_choices', params: {'p_order': widget.orderId}) as List);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
      return;
    }
    all.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    if (!mounted) return;
    final pick = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (c) {
        var q = '';
        return StatefulBuilder(builder: (c, set) {
          final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
          final list = all
              .where((r) {
                final t = '${r['name']} ${r['tally_name']}'.toLowerCase();
                return words.every(t.contains);
              })
              .take(60)
              .toList();
          return AlertDialog(
            title: const Text('Add item'),
            content: SizedBox(
              width: 480,
              height: 460,
              child: Column(children: [
                TextField(
                  autofocus: true,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search item'),
                  onChanged: (v) => set(() => q = v),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: list.isEmpty
                      ? const Center(child: Text('Nothing found'))
                      : ListView.builder(
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final r = list[i];
                            final sub = [
                              if ('${r['tally_name'] ?? ''}'.isNotEmpty && r['tally_name'] != r['name']) '${r['tally_name']}',
                              'Stock ${qty(r['stock_qty'])} ${r['unit'] ?? ''}',
                              if (n(r['rate']) > 0) '${rs(r['rate'])} / ${r['unit'] ?? ''}',
                            ].join('  ·  ');
                            return ListTile(
                              dense: true,
                              title: Text('${r['name']}'),
                              subtitle: Text(sub),
                              onTap: () => Navigator.pop(c, r),
                            );
                          },
                        ),
                ),
              ]),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
          );
        });
      },
    );
    if (pick == null || !mounted) return;
    final qc = TextEditingController();
    final howMany = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${pick['name']}'),
        content: TextField(
          controller: qc,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Quantity to send (${pick['unit'] ?? ''})'),
          onSubmitted: (v) => Navigator.pop(d, double.tryParse(v.trim())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, double.tryParse(qc.text.trim())), child: const Text('Add')),
        ],
      ),
    );
    if (howMany == null || howMany <= 0 || !mounted) return;
    // keep quantities / rates typed but not saved yet
    final keepQ = {for (final e in _qty.entries) e.key: e.value.text};
    final keepR = {for (final e in _rate.entries) e.key: e.value.text};
    String added = '';
    try {
      added = '${await supabase.rpc('store_add_line', params: {'p_order': widget.orderId, 'p_id': pick['id'], 'p_qty': howMany})}';
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
      return;
    }
    await _load();
    if (!mounted) return;
    setState(() {
      for (final l in _lines) {
        final id = '${l['id']}';
        if (id == added) continue; // the line just added / increased
        if (keepQ.containsKey(id)) _qty[id]!.text = keepQ[id]!;
        if (keepR.containsKey(id)) _rate[id]!.text = keepR[id]!;
      }
    });
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Added ${qty(howMany)} ${pick['unit'] ?? ''} ${pick['name']}.')));
    }
  }

  Future<void> _markPaid() async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Payment received?'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Order amount: ${rs(_order?['total'])}'),
            const SizedBox(height: 10),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'How paid (e.g. UPI 25,000 on 26 Nov)'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, received')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await supabase.rpc('booking_paid', params: {'p_id': widget.orderId, 'p_note': note.text, 'p_paid': true});
    }, 'Payment marked. You can approve the order now.');
  }

  Future<void> _undoPaid() => _run(() async {
        await supabase.rpc('booking_paid', params: {'p_id': widget.orderId, 'p_paid': false});
      }, 'Payment mark removed.');

  bool _autoOn = false, _hasPrinter = false;
  Future<void> _loadPrint() async {
    if (!Platform.isWindows) return;
    final on = await AutoPrint.instance.isOn();
    final p = await savedPrinter();
    if (!mounted) return;
    setState(() {
      _autoOn = on;
      _hasPrinter = p != null;
    });
  }

  Future<void> _choosePrinter() async {
    await _print(choose: true);
    // start from now: a newly chosen printer must not print the whole day's orders
    if (await AutoPrint.instance.isOn()) await AutoPrint.instance.setOn(true);
    await _loadPrint();
  }

  String get _printHint => !Platform.isWindows
      ? 'Approved. The store computer prints the challan.'
      : !_autoOn
          ? 'Approved. The packer can start packing.'
          : _hasPrinter
              ? 'Approved. Printing the challan.'
              : 'Approved. To print the challan, choose the printer from the ⋮ menu.';

  Future<void> _approve() => _run(() async {
        await supabase.rpc('approve_order', params: {
          'p_id': widget.orderId,
          'p_lines': [
            for (final l in _lines) {'line_id': l['id'], 'qty': _lineQty(l), 'rate': _lineRate(l)},
          ],
          'p_note': _note.text,
        });
        // the challan: at once from this computer; approved on a phone, the store computer prints it
        AutoPrint.instance.check();
      }, _printHint);

  Future<void> _saveChanges() => _run(() async {
        await supabase.rpc('change_order', params: {
          'p_id': widget.orderId,
          'p_lines': _changes,
          'p_note': _note.text,
        });
      }, 'Changes saved. The Tally invoice will be updated.');

  Future<void> _reject() async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Reject order #${_order!['order_no']}?'),
        content: TextField(
          controller: reason,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Reason (the outlet will see it)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Reject')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await supabase.rpc('reject_order', params: {'p_id': widget.orderId, 'p_reason': reason.text});
    }, 'Order rejected');
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(Icons.delete_outline, color: Colors.red.shade700, size: 36),
        title: Text('Delete order #${_order!['order_no']}?'),
        content: const Text('This order was never approved. It will be removed for the store and the outlet.\n\n'
            'This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await supabase.rpc('delete_order', params: {'p_id': widget.orderId});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Order #${_order!['order_no']} deleted.')));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
      }
    }
  }

  Future<void> _print({bool choose = false}) async {
    if (_order == null) return;
    try {
      await printSlip(context, _order!, _lines, choosePrinter: choose);
      await supabase.from('orders').update({'printed_at': DateTime.now().toUtc().toIso8601String()}).eq(
          'id', widget.orderId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Print problem: ${niceError(e)}')));
      }
    }
  }

  Future<void> _packed() async {
    final boxes = TextEditingController(text: _order?['boxes'] == null ? '' : '${_order!['boxes']}');
    final missing = _toPack - _ticked;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Packed'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (missing > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text('$missing item(s) are not ticked yet.',
                  style: TextStyle(color: Colors.orange.shade900, fontWeight: FontWeight.bold)),
            ),
          TextField(
            controller: boxes,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Number of boxes / bags'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Mark packed')),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await supabase.rpc('mark_packed_boxes', params: {
        'p_id': widget.orderId,
        'p_boxes': int.tryParse(boxes.text.trim()) ?? 0,
      });
      await _load();
      // no print here: the challan is already printed when the order is approved (24 Dec 2026).
      // To print again, use the 🖨 button.
    }, 'Packed.');
  }

  Future<void> _dispatch() async {
    final o = _order!;
    final busName = TextEditingController(text: '${o['bus_name'] ?? ''}');
    final busNo = TextEditingController(text: '${o['bus_no'] ?? ''}');
    final phone = TextEditingController(text: '${o['bus_driver_phone'] ?? ''}');
    final note = TextEditingController(text: '${o['dispatch_note'] ?? ''}');
    final boxes = TextEditingController(text: o['boxes'] == null ? '' : '${o['boxes']}');
    String? plate = o['plate_photo'] as String?;
    String? boxesPhoto = o['boxes_photo'] as String?;
    var uploading = '';
    DateTime? dep = DateTime.tryParse('${o['bus_departure'] ?? ''}')?.toLocal() ?? DateTime.now();
    DateTime? arr = DateTime.tryParse('${o['bus_arrival'] ?? ''}')?.toLocal();

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Dispatch details'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: busName, decoration: const InputDecoration(labelText: 'Bus / transport name')),
                const SizedBox(height: 10),
                TextField(
                  controller: busNo,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'Bus number (e.g. RJ18 PA 1234)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: boxes,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Number of boxes / bags'),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  for (final (k, label, url) in [
                    ('plate', 'Bus number plate', plate),
                    ('boxes', 'Boxes on the bus', boxesPhoto),
                  ])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: InkWell(
                          onTap: uploading.isNotEmpty
                              ? null
                              : () async {
                                  final bytes = await pickPhoto(c);
                                  if (bytes == null) return;
                                  set(() => uploading = k);
                                  try {
                                    final link = await uploadPhoto(
                                        bytes, 'dispatch/${o['order_no']}_${k}_${DateTime.now().millisecondsSinceEpoch}.jpg');
                                    set(() {
                                      if (k == 'plate') {
                                        plate = link;
                                      } else {
                                        boxesPhoto = link;
                                      }
                                    });
                                  } catch (e) {
                                    if (c.mounted) {
                                      ScaffoldMessenger.of(c).showSnackBar(
                                          SnackBar(content: Text('Photo not saved: ${niceError(e)}')));
                                    }
                                  }
                                  set(() => uploading = '');
                                },
                          child: Column(children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: uploading == k
                                  ? const SizedBox(height: 90, child: Center(child: CircularProgressIndicator()))
                                  : NetPhoto(url: url, height: 90, width: double.infinity, icon: Icons.add_a_photo_outlined),
                            ),
                            const SizedBox(height: 4),
                            Text(url == null ? '$label (tap)' : label,
                                textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                          ]),
                        ),
                      ),
                    ),
                ]),
                const SizedBox(height: 10),
                TextField(
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Driver / conductor phone'),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final v = await pickDayTime(c, title: 'Bus leaves at', initial: dep);
                        if (v == null) return;
                        set(() => dep = v);
                      },
                      icon: const Icon(Icons.schedule, size: 18),
                      label: Text(dep == null ? 'Leaves at' : 'Leaves ${timeFmt.format(dep!)}'),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final v = await pickDayTime(c, title: 'Bus reaches at', initial: arr);
                        if (v == null) return;
                        set(() => arr = v);
                      },
                      icon: const Icon(Icons.flag_outlined, size: 18),
                      label: Text(arr == null ? 'Reaches at (expected)' : 'Reaches ${timeFmt.format(arr!)}'),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                TextField(
                  controller: note,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Other details (seat, parcel no., etc.)'),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: uploading.isNotEmpty
                  ? null
                  : () {
                      // the outlet's alarm needs the time the bus reaches (not for self pickup)
                      final self = RegExp(r'^\s*(self|pickup|pick up|khud)\b', caseSensitive: false).hasMatch(busName.text);
                      if (arr == null && !self) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text('Please set "Reaches at" — the outlet gets an alarm 15 minutes before the bus. '
                                '(For self pickup write SELF in the bus name.)')));
                        return;
                      }
                      Navigator.pop(c, true);
                    },
              child: const Text('Save & dispatch'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(
      () async {
        await supabase.rpc('dispatch_order', params: {
          'p_id': widget.orderId,
          'p_bus_name': busName.text,
          'p_bus_no': busNo.text,
          'p_driver_phone': phone.text,
          'p_departure': dep?.toUtc().toIso8601String(),
          'p_arrival': arr?.toUtc().toIso8601String(),
          'p_note': note.text,
          'p_boxes': int.tryParse(boxes.text.trim()) ?? 0,
          'p_plate_photo': plate,
          'p_boxes_photo': boxesPhoto,
        });
      },
      'Dispatched. The outlet can see the bus details.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final o = _order;
    return Scaffold(
      appBar: AppBar(
        title: Text(o == null ? 'Order' : 'Order #${o['order_no']}'),
        actions: [
          if (_packing) const HindiToggle(),
          if (o != null)
            IconButton(tooltip: 'Print delivery challan', icon: const Icon(Icons.print_outlined), onPressed: () => _print()),
          if (o != null && _staff)
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'printer') _choosePrinter();
                if (v == 'auto') AutoPrint.instance.setOn(!_autoOn).then((_) => _loadPrint());
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'printer', child: Text('Choose challan printer')),
                if (Platform.isWindows)
                  CheckedPopupMenuItem(value: 'auto', checked: _autoOn, child: const Text('Print challan on approval')),
              ],
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(padding: const EdgeInsets.all(16), children: [
                      _header(o!),
                      const SizedBox(height: 12),
                      _linesCard(),
                      if (_canAdd)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: _busy ? null : _addItem,
                              icon: const Icon(Icons.add_shopping_cart),
                              label: const Text('Add item the outlet forgot'),
                            ),
                          ),
                        ),
                      if (_staff) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _note,
                          enabled: _editable,
                          decoration: InputDecoration(
                            labelText: 'Store note (the outlet will see it)',
                            hintText: '${o['store_note'] ?? ''}',
                          ),
                        ),
                      ],
                      if (_invoices.isNotEmpty) ...[const SizedBox(height: 12), _tallyCard()],
                      if (o['dispatched_at'] != null) ...[const SizedBox(height: 12), _busCard(o)],
                      const SizedBox(height: 16),
                      _buttons(),
                      const SizedBox(height: 40),
                    ]),
                  ),
                ),
    );
  }

  Widget _header(Map<String, dynamic> o) {
    final p = o['parties'] as Map? ?? {};
    final note = '${o['note'] ?? ''}'.trim();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (widget.helper || _packing)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.indigo.shade50, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('यह माल किसको भेजना है · Send to', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                Text('${p['name'] ?? '—'}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
                if ('${p['address'] ?? ''}'.trim().isNotEmpty) Text('पता: ${p['address']}'),
                if ('${p['phone'] ?? ''}'.trim().isNotEmpty) Text('फ़ोन: ${p['phone']}'),
              ]),
            ),
          Row(children: [
            Expanded(
              child: Text(widget.helper || _packing ? 'ऑर्डर #${o['order_no']}' : '${p['name'] ?? ''}',
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            ),
            Chip(
              label: Text(statusLabel[_status] ?? _status),
              backgroundColor: statusColor(_status).withValues(alpha: 0.12),
              side: BorderSide(color: statusColor(_status)),
            ),
          ]),
          Text('Ordered ${when(o['placed_at'])}'
              '${o['approved_at'] != null ? '  ·  Approved ${when(o['approved_at'])}' : ''}'
              '${o['printed_at'] != null ? '  ·  Printed' : ''}'),
          if ('${p['phone'] ?? ''}'.isNotEmpty) Text('Phone: ${p['phone']}'),
          if (o['booking'] == true)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: (o['paid_at'] == null ? Colors.deepPurple : Colors.green).shade50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(children: [
                Icon(o['paid_at'] == null ? Icons.hourglass_top : Icons.verified,
                    color: o['paid_at'] == null ? Colors.deepPurple : Colors.green.shade700),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(o['paid_at'] == null
                      ? 'PREPAID MACHINE BOOKING: waiting for payment. Approve (and bill) only after payment.'
                      : 'Payment received ${when(o['paid_at'])}'
                          '${o['paid_by'] != null ? ' · by ${o['paid_by']}' : ''}'
                          '${'${o['paid_note'] ?? ''}'.isNotEmpty ? '\n${o['paid_note']}' : ''}'),
                ),
              ]),
            ),
          if (note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Outlet note: $note', style: const TextStyle(fontStyle: FontStyle.italic)),
            ),
          if ('${o['store_note'] ?? ''}'.isNotEmpty)
            Text('Store note: ${o['store_note']}', style: const TextStyle(fontStyle: FontStyle.italic)),
        ]),
      ),
    );
  }

  bool get _narrow => MediaQuery.sizeOf(context).width < 600;

  Widget _linesCard() {
    final showMoney = !widget.helper;
    return Card(
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: _narrow
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_packing ? 'Item   (packed $_ticked of $_toPack)' : 'Item',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Row(children: [
                    if (_packing) const SizedBox(width: 44),
                    const Expanded(flex: 2, child: Text('Asked', textAlign: TextAlign.right, style: TextStyle(fontSize: 12))),
                    Expanded(
                        flex: 3,
                        child: Text(_editable ? 'Send' : 'Qty',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
                    if (showMoney && _editable)
                      const Expanded(flex: 3, child: Text('Rate ₹', textAlign: TextAlign.center, style: TextStyle(fontSize: 12))),
                    if (showMoney)
                      const Expanded(flex: 3, child: Text('Amount', textAlign: TextAlign.right, style: TextStyle(fontSize: 12))),
                  ]),
                ])
              : Row(children: [
            if (_packing) const SizedBox(width: 44),
            Expanded(
              child: Text(_packing ? 'Item   (packed $_ticked of $_toPack)' : 'Item',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 70, child: Text('Asked', textAlign: TextAlign.right)),
            SizedBox(
              width: 110,
              child: Text(_editable ? 'Send' : 'Qty',
                  textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            if (showMoney && _editable)
              const SizedBox(width: 110, child: Text('Rate ₹', textAlign: TextAlign.center)),
            if (showMoney) const SizedBox(width: 90, child: Text('Amount', textAlign: TextAlign.right)),
          ]),
        ),
        const Divider(height: 1),
        for (final l in _lines) _lineRow(l, showMoney),
        if (showMoney) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Text('${_lines.where((l) => _lineQty(l) > 0).length} items'),
              const Spacer(),
              Text('Total  ${rs(_total)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ]),
          ),
        ],
      ]),
    );
  }

  Widget _lineRow(Map<String, dynamic> l, bool showMoney) {
    final it = l['items'] as Map? ?? {};
    final stock = n(it['stock_qty']);
    final asked = n(l['qty_ordered']);
    final changed = _lineQty(l) != asked;
    final short = l['packed_qty'] != null && n(l['packed_qty']) < n(l['qty']);
    final checkbox = _packing
        ? SizedBox(
            width: 44,
            child: n(l['qty']) <= 0
                ? const SizedBox.shrink()
                : Checkbox(
                    value: l['packed'] == true,
                    onChanged: _busy ? null : (v) => _tick(l, v == true),
                  ),
          )
        : null;
    final Widget info = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text('${l['no']}. ${packName(it)}',
                    style: TextStyle(
                      fontSize: Prefs.hindi.value ? 18 : null,
                      fontWeight: FontWeight.w600,
                      decoration: _packing && l['packed'] == true && !short ? TextDecoration.lineThrough : null,
                    )),
              ),
              if (_staff && !_packing)
                IconButton(
                  tooltip: 'Edit item (name, Hindi name, photo, box…)',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  icon: Icon(Icons.edit_outlined, color: Colors.blueGrey.shade600),
                  onPressed: _busy ? null : () => _editItem(l),
                ),
              if (_packing && n(l['qty']) > 0)
                IconButton(
                  tooltip: 'Short / packed less',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  icon: Icon(Icons.report_gmailerrorred_outlined, color: Colors.orange.shade800),
                  onPressed: _busy ? null : () => _short(l),
                ),
            ]),
            if (Prefs.hindi.value && packName(it) != '${it['name'] ?? ''}')
              Text('${it['name'] ?? ''}', style: TextStyle(fontSize: 12.5, color: Colors.grey.shade800)),
            if ((_staff || widget.helper) && '${it['tally_name'] ?? ''}'.isNotEmpty && it['tally_name'] != it['name'])
              Text('${it['tally_name']}', style: TextStyle(fontSize: 12, color: Colors.blueGrey.shade700)),
            if (n(it['pack_qty']) > 1)
              Text(
                  'Asked ${qty(asked / n(it['pack_qty']))} ${it['pack_name'] ?? 'Pkt'} = ${qty(asked)} ${it['unit'] ?? ''}'
                  '  ·  1 ${it['pack_name'] ?? 'Pkt'} = ${qty(it['pack_qty'])} ${it['unit'] ?? ''}',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Colors.indigo.shade700)),
            if (l['by_store'] == true)
              Text('Added by store', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.teal.shade800)),
            if (short)
              Text('SHORT: packed ${qty(l['packed_qty'])} of ${qty(l['qty'])} ${it['unit'] ?? ''}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.orange.shade900)),
            Text(
              [
                if (showMoney && !_editable) '${rs(l['rate'])} / ${it['unit'] ?? ''}',
                if (showMoney && _editable) 'per ${it['unit'] ?? ''}',
                if (_staff) 'Stock ${qty(stock)}',
                if (_staff) '${(it['firms'] as Map?)?['name'] ?? ''}',
              ].where((t) => t.isNotEmpty).join('  ·  '),
              style: TextStyle(
                fontSize: 12,
                color: _staff && stock < _lineQty(l) ? Colors.red.shade700 : Colors.grey.shade700,
              ),
            ),
            if (widget.helper && !_staff)
              Text('${(it['firms'] as Map?)?['name'] ?? ''}  ·  stock ${qty(stock)}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            if (_canSwap && ((_options['${l['id']}'] as List?)?.isNotEmpty ?? false))
              TextButton.icon(
                onPressed: _busy ? null : () => _swap(l),
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact, padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
                icon: const Icon(Icons.swap_horiz, size: 18),
                label: Text('Change brand / split (${(_options['${l['id']}'] as List).length} more)'),
              ),
          ]);
    final cells = <Widget>[
        SizedBox(width: 70, child: Text('${qty(asked)} ${it['unit'] ?? ''}', textAlign: TextAlign.right)),
        SizedBox(
          width: 110,
          child: _editable
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: TextField(
                    controller: _qty['${l['id']}'],
                    textAlign: TextAlign.center,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: changed ? Colors.deepOrange.shade800 : null,
                    ),
                    decoration: const InputDecoration(isDense: true),
                  ),
                )
              : Text('${qty(l['qty'])} ${it['unit'] ?? ''}',
                  textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        ),
        if (showMoney && _editable)
          SizedBox(
            width: 110,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                controller: _rate['${l['id']}'],
                textAlign: TextAlign.center,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'price',
                  errorText: _lineQty(l) > 0 && _lineRate(l) <= 0 ? 'enter' : null,
                ),
              ),
            ),
          ),
        if (showMoney)
          SizedBox(width: 90, child: Text(rs(_lineQty(l) * _lineRate(l)), textAlign: TextAlign.right)),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: _narrow
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [if (checkbox != null) checkbox, Expanded(child: info)]),
              const SizedBox(height: 6),
              Row(children: [
                if (checkbox != null) const SizedBox(width: 44),
                for (final c in cells) Expanded(flex: c is SizedBox && c.width == 70 ? 2 : 3, child: (c as SizedBox).child!),
              ]),
            ])
          : Row(children: [if (checkbox != null) checkbox, Expanded(child: info), ...cells]),
    );
  }

  Widget _tallyCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(child: Text('Tally bills', style: TextStyle(fontWeight: FontWeight.bold))),
              if (_invoices.any((i) => i['status'] == 'error' || (i['status'] == 'cancel' && i['error'] != null)))
                TextButton.icon(
                  onPressed: () async {
                    try {
                      await supabase.rpc('tally_invoice_retry', params: {'p_order': widget.orderId});
                      await _load();
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
                      }
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
            ]),
            const SizedBox(height: 6),
            for (final inv in _invoices)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Icon(
                    inv['status'] == 'sent'
                        ? Icons.check_circle
                        : inv['status'] == 'error'
                            ? Icons.error_outline
                            : Icons.schedule,
                    size: 18,
                    color: inv['status'] == 'sent'
                        ? Colors.green.shade700
                        : inv['status'] == 'error'
                            ? Colors.red.shade700
                            : Colors.orange.shade800,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_invText(inv))),
                ]),
              ),
          ]),
        ),
      );

  String _invText(Map<String, dynamic> inv) {
    final firm = (inv['firms'] as Map?)?['name'] ?? '';
    final String state;
    switch ('${inv['status']}') {
      case 'sent':
        final place = inv['tally_target'] == 'test' ? 'in Tally TEST copy' : 'in Tally';
        state = inv['tally_vch_no'] != null ? '$place (No. ${inv['tally_vch_no']})' : place;
      case 'error':
        state = 'Tally problem: ${inv['error'] ?? ''}';
      case 'cancel':
        state = inv['error'] != null ? 'to be deleted from Tally: ${inv['error']}' : 'to be deleted from Tally';
      default:
        state = 'waiting for the Tally link';
    }
    return '$firm: ${rs(inv['amount'])}  ·  $state';
  }

  Widget _busCard(Map<String, dynamic> o) => Card(
        color: Colors.green.shade50,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.local_shipping, color: Colors.green.shade800),
              const SizedBox(width: 8),
              Text('Dispatched ${when(o['dispatched_at'])}', style: const TextStyle(fontWeight: FontWeight.bold)),
            ]),
            const SizedBox(height: 6),
            if ('${o['bus_name'] ?? ''}${o['bus_no'] ?? ''}'.isNotEmpty)
              Text('Bus: ${[o['bus_name'], o['bus_no']].where((x) => x != null).join(' · ')}'),
            if (o['bus_driver_phone'] != null) Text('Phone: ${o['bus_driver_phone']}'),
            if (o['bus_departure'] != null) Text('Leaves: ${when(o['bus_departure'])}'),
            if (o['bus_arrival'] != null) Text('Reaches: ${when(o['bus_arrival'])}'),
            if (o['dispatch_note'] != null) Text('${o['dispatch_note']}'),
            if (o['boxes'] != null) Text('Boxes: ${o['boxes']}'),
            if (o['dispatched_by'] != null) Text('By: ${o['dispatched_by']}', style: TextStyle(color: Colors.grey.shade700)),
            if (o['plate_photo'] != null || o['boxes_photo'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(spacing: 12, children: [
                  PhotoThumb(url: o['plate_photo'] as String?, label: 'Number plate'),
                  PhotoThumb(url: o['boxes_photo'] as String?, label: 'Boxes'),
                ]),
              ),
          ]),
        ),
      );

  Widget _buttons() {
    final b = <Widget>[];
    if (_busy) return const Center(child: CircularProgressIndicator());
    if (_staff && _status == 'placed' && _booking && !_paid) {
      b.add(FilledButton.icon(
        onPressed: _markPaid,
        style: FilledButton.styleFrom(backgroundColor: Colors.deepPurple),
        icon: const Icon(Icons.payments_outlined),
        label: const Text('Payment received'),
      ));
    }
    if (_staff && _status == 'placed' && _booking && _paid) {
      b.add(TextButton(onPressed: _undoPaid, child: const Text('Undo payment')));
    }
    if (_staff && _status == 'placed' && (!_booking || _paid)) {
      b.add(FilledButton.icon(
        onPressed: _approve,
        icon: const Icon(Icons.check),
        label: const Text('Approve'),
      ));
    }
    if (_staff && _status == 'placed') {
      b.add(OutlinedButton.icon(onPressed: _reject, icon: const Icon(Icons.block), label: const Text('Reject')));
    }
    // never approved (waiting / rejected / cancelled): the store may delete it. Approved orders: no delete.
    if (_staff && ['placed', 'rejected', 'cancelled'].contains(_status)) {
      b.add(TextButton.icon(
        onPressed: _busy ? null : _delete,
        style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
        icon: const Icon(Icons.delete_outline),
        label: const Text('Delete order'),
      ));
    }
    if (['approved', 'packed', 'dispatched'].contains(_status) && _staff && _changes.isNotEmpty) {
      b.add(FilledButton.tonalIcon(
        onPressed: _saveChanges,
        icon: const Icon(Icons.save_outlined),
        label: const Text('Save quantity changes'),
      ));
    }
    if (_packing) {
      b.add(FilledButton.icon(
        onPressed: _packed,
        icon: const Icon(Icons.inventory_outlined),
        label: Text(_status == 'packed' ? 'Change boxes (${_order?['boxes'] ?? '-'})' : 'Mark packed'),
      ));
    }
    if ((_staff || widget.helper) && ['approved', 'packed', 'dispatched'].contains(_status)) {
      b.add(FilledButton.icon(
        onPressed: _dispatch,
        icon: const Icon(Icons.local_shipping_outlined),
        label: Text(_status == 'dispatched' ? 'Edit bus details' : 'Dispatch (bus details)'),
      ));
    }
    return Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.end, children: b);
  }
}


/// अ / A button: product names in Hindi (for the packer). Saved on this device.
class HindiToggle extends StatelessWidget {
  const HindiToggle({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: Prefs.hindi,
        builder: (context, on, _) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: on
              ? FilledButton(
                  onPressed: () => Prefs.setHindi(false),
                  style: FilledButton.styleFrom(minimumSize: const Size(44, 36), padding: const EdgeInsets.symmetric(horizontal: 10)),
                  child: const Text('हिंदी ✓', style: TextStyle(fontSize: 15)),
                )
              : OutlinedButton(
                  onPressed: () => Prefs.setHindi(true),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white70),
                      minimumSize: const Size(44, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 10)),
                  child: const Text('हिंदी', style: TextStyle(fontSize: 15)),
                ),
        ),
      );
}
