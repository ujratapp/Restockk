import 'package:flutter/material.dart';

import 'config.dart';
import 'home.dart';
import 'photos.dart';

/// Outlet's shop: every product shows as available, no stock and no prices
/// (the bill comes later). Machines are prepaid, so they keep their price.
class ShopPage extends StatefulWidget {
  final VoidCallback onOrdered;
  const ShopPage({super.key, required this.onOrdered});

  @override
  State<ShopPage> createState() => _ShopPageState();
}

class _ShopPageState extends State<ShopPage> {
  List<Map<String, dynamic>> _items = [];
  final Map<String, double> _cart = {}; // item id -> qty
  final _search = TextEditingController();
  String _cat = 'All';
  static const _usualCat = '★ My usual';
  // how many of my recent orders had each product (my most-ordered products go on top)
  Map<String, int> _usual = {};
  static String _key(Map<String, dynamic> i) =>
      '${i['name'] ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  int _uses(Map<String, dynamic> i) => _usual[_key(i)] ?? 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // my own rates (price level) and stock status
      _items = List<Map<String, dynamic>>.from(await supabase.rpc('my_shop') as List)
        ..sort((a, b) {
          final c = '${a['category']}'.compareTo('${b['category']}');
          return c != 0 ? c : '${a['name']}'.compareTo('${b['name']}');
        });
      try {
        _usual = {
          for (final r in List<Map<String, dynamic>>.from(await supabase.rpc('my_usual') as List))
            '${r['product']}': (r['times'] as num? ?? 0).toInt(),
        };
      } catch (_) {
        _usual = {}; // database update 18 not run yet
      }
      // drop cart lines for items that went out of stock
      _cart.removeWhere((id, _) => !_items.any((i) => i['id'] == id && shopVisible(i)));
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Map<String, dynamic>? _item(String id) {
    for (final i in _items) {
      if (i['id'] == id) return i;
    }
    return null;
  }

  // only machines (prepaid booking) show money in the shop
  double get _total => _cart.entries
      .where((e) => _item(e.key) != null && isMachine(_item(e.key)!))
      .fold(0, (t, e) => t + e.value * n(_item(e.key)?['rate']));

  void _set(String id, double q) => setState(() {
        if (q <= 0) {
          _cart.remove(id);
        } else {
          _cart[id] = q;
        }
      });

  Future<void> _typeQty(Map<String, dynamic> i) async {
    final c = TextEditingController(text: _cart[i['id']] == null ? '' : qty(_cart[i['id']]));
    final v = await showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${i['name']}'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Quantity', suffixText: '${i['unit']}'),
          onSubmitted: (_) => Navigator.pop(d, double.tryParse(c.text.trim()) ?? 0),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(d, double.tryParse(c.text.trim()) ?? 0),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (v != null) _set('${i['id']}', v);
  }

  Future<void> _openCart() async {
    final placed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => _CartPage(
          lines: [
            for (final e in _cart.entries)
              if (_item(e.key) != null) (_item(e.key)!, e.value),
          ],
          onChange: _set,
        ),
      ),
    );
    if (placed == true) {
      setState(_cart.clear);
      widget.onOrdered();
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    // categories with the most items available come first; machines (on request) always last
    final avail = <String, int>{};
    for (final i in _items.where(shopVisible)) {
      avail['${i['category']}'] = (avail['${i['category']}'] ?? 0) + (i['in_stock'] == true ? 1 : 0);
    }
    int last(String c) => c.toLowerCase().startsWith('machine') ? 2 : (c.toLowerCase() == 'others' ? 1 : 0);
    final order = avail.keys.toList()
      ..sort((a, b) {
        final l = last(a) - last(b);
        if (l != 0) return l;
        final n = avail[b]! - avail[a]!;
        return n != 0 ? n : a.compareTo(b);
      });
    final rank = {for (var k = 0; k < order.length; k++) order[k]: k};
    final cats = ['All', if (_usual.isNotEmpty) _usualCat, ...order];
    final words = _search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final shown = _items.where((i) {
      if (!shopVisible(i)) return false;
      if (_cat == _usualCat) {
        if (_uses(i) == 0) return false;
      } else if (_cat != 'All' && i['category'] != _cat) {
        return false;
      }
      return words.every('${i['name']} ${i['category']}'.toLowerCase().contains);
    }).toList()
      ..sort((a, b) {
        // my most-ordered products first
        final u = _uses(b) - _uses(a);
        if (u != 0) return u;
        final r = (rank['${a['category']}'] ?? 0) - (rank['${b['category']}'] ?? 0);
        if (r != 0) return r;
        // in-stock first
        final s = (b['in_stock'] == true ? 1 : 0) - (a['in_stock'] == true ? 1 : 0);
        return s != 0 ? s : '${a['name']}'.compareTo('${b['name']}');
      });
    final count = _cart.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(Me.partyName.isEmpty ? 'Shop' : Me.partyName),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          const LogoutButton(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: CustomScrollView(slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                        child: TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search),
                            hintText: 'Search items (e.g. cheese, wrap, box)',
                            isDense: true,
                          ),
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                        child: Row(children: [
                          for (final c in cats)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(c),
                                selected: _cat == c,
                                onSelected: (_) => setState(() => _cat = c),
                              ),
                            ),
                        ]),
                      ),
                    ),
                    if (shown.isEmpty)
                      const SliverFillRemaining(child: Center(child: Text('No items found.')))
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 100),
                        sliver: SliverGrid.builder(
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 220,
                            mainAxisExtent: 310,
                            mainAxisSpacing: 22,
                            crossAxisSpacing: 16,
                          ),
                          itemCount: shown.length,
                          itemBuilder: (_, k) => _card(shown[k]),
                        ),
                      ),
                  ]),
                ),
      bottomNavigationBar: count == 0
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                child: _CartBar(count: count, total: _total, onTap: _openCart),
              ),
            ),
    );
  }

  Widget _card(Map<String, dynamic> i) {
    final id = '${i['id']}';
    final onRequest = i['on_request'] == true;
    final machine = isMachine(i);
    final q = _cart[id] ?? 0;
    final scheme = Theme.of(context).colorScheme;
    const ink = Color(0xFF222222);
    const grey = Color(0xFF717171);
    // clean modern card: big rounded photo, text below, no box around
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: q > 0 ? scheme.primary : Colors.transparent, width: 2.5),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(q > 0 ? 15 : 18),
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(
                color: const Color(0xFFF7F7F7),
                child: NetPhoto(url: i['image_url'] as String?, icon: Icons.fastfood_outlined),
              ),
              if (machine || onRequest)
                Positioned(
                  left: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2))],
                    ),
                    child: Text(machine ? 'Prepaid booking' : 'On request',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: ink)),
                  ),
                ),
              if (q > 0)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(20)),
                    child: Text('${qty(q)} in cart',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white)),
                  ),
                ),
            ]),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            height: 38,
            child: Text('${i['name']}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14.5, height: 1.3, fontWeight: FontWeight.w700, color: ink)),
          ),
          Text(
              machine
                  ? (n(i['rate']) > 0 ? '${rs(i['rate'])} / ${i['unit']}' : 'Price on approval')
                  : 'Per ${i['unit']}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: machine ? FontWeight.w700 : FontWeight.w400,
                  color: machine ? ink : grey)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: SizedBox(
          height: 40,
          child: q == 0
              ? (machine
                  ? FilledButton.icon(
                      onPressed: () => _set(id, 1),
                      style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                      icon: const Icon(Icons.event_available, size: 18),
                      label: const Text('Book to Buy'),
                    )
                  : OutlinedButton.icon(
                      onPressed: () => _set(id, 1),
                      style: OutlinedButton.styleFrom(padding: EdgeInsets.zero),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add'),
                    ))
              : Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: ink),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.remove, size: 18, color: ink),
                      onPressed: () => _set(id, q - 1),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => _typeQty(i),
                        child: Center(
                          child: Text('${qty(q)} ${i['unit']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink)),
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.add, size: 18, color: scheme.primary),
                      onPressed: () => _set(id, q + 1),
                    ),
                  ]),
                ),
        ),
      ),
    ]);
  }

}

/// Machines are booked (prepaid) and sent later, even when not in stock.
bool isMachine(Map<String, dynamic> i) => '${i['category']}'.toLowerCase().startsWith('machine');

/// Shown in the shop: in stock (or on request), and all machines.
bool shopVisible(Map<String, dynamic> i) => i['in_stock'] == true || isMachine(i);

class _CartPage extends StatefulWidget {
  final List<(Map<String, dynamic>, double)> lines;
  final void Function(String id, double qty) onChange;
  const _CartPage({required this.lines, required this.onChange});

  @override
  State<_CartPage> createState() => _CartPageState();
}

class _CartPageState extends State<_CartPage> {
  late final List<(Map<String, dynamic>, double)> _lines = [...widget.lines];
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  // money only for prepaid machine bookings
  double get _total => _lines.where((l) => isMachine(l.$1)).fold(0, (t, l) => t + l.$2 * n(l.$1['rate']));
  bool get _hasBooking => _lines.any((l) => isMachine(l.$1));

  void _change(int k, double q) {
    final id = '${_lines[k].$1['id']}';
    widget.onChange(id, q);
    setState(() {
      if (q <= 0) {
        _lines.removeAt(k);
      } else {
        _lines[k] = (_lines[k].$1, q);
      }
    });
  }

  Future<void> _place() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // machines go in their own (prepaid booking) order
      final normal = _lines.where((l) => !isMachine(l.$1)).toList();
      final booked = _lines.where((l) => isMachine(l.$1)).toList();
      final note = _note.text.trim();
      Future<Map<String, dynamic>> place(List<(Map<String, dynamic>, double)> ls, String? extra) async =>
          Map<String, dynamic>.from(await supabase.rpc('place_order', params: {
            'p_lines': [
              for (final l in ls) {'item_id': l.$1['id'], 'qty': l.$2},
            ],
            'p_note': [if (extra != null) extra, if (note.isNotEmpty) note].join('\n'),
          }) as Map);
      Map<String, dynamic>? r, rb;
      if (normal.isNotEmpty) r = await place(normal, null);
      if (booked.isNotEmpty) rb = await place(booked, 'PREPAID BOOKING (machines)');
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.check_circle, color: Colors.green.shade700, size: 48),
          title: Text([
            if (r != null) 'Order #${r['order_no']}',
            if (rb != null) 'Booking #${rb['order_no']}',
          ].join(' and ') + ' placed'),
          content: Text([
            if (r != null) 'Order #${r['order_no']}: the store will check and approve it. The invoice comes in the app.',
            if (rb != null)
              'Machine booking #${rb['order_no']}: ${rs(rb['total'])}. Please make the payment. '
                  'The store sends the machines after payment.',
            'You can follow everything in "My orders".',
          ].join('\n\n')),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _error = niceError(e);
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Your cart')),
      body: _lines.isEmpty
          ? const Center(child: Text('Cart is empty.'))
          : ListView(padding: const EdgeInsets.all(12), children: [
              for (var k = 0; k < _lines.length; k++)
                Card(
                  child: ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: NetPhoto(
                          url: _lines[k].$1['image_url'] as String?, width: 48, height: 48, icon: Icons.fastfood_outlined),
                    ),
                    title: Text('${_lines[k].$1['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(isMachine(_lines[k].$1)
                        ? (n(_lines[k].$1['rate']) > 0
                                ? '${qty(_lines[k].$2)} ${_lines[k].$1['unit']} × ${rs(_lines[k].$1['rate'])}'
                                : '${qty(_lines[k].$2)} ${_lines[k].$1['unit']}  ·  price on approval') +
                            '\nPrepaid booking'
                        : '${qty(_lines[k].$2)} ${_lines[k].$1['unit']}'),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (isMachine(_lines[k].$1))
                        Text(rs(_lines[k].$2 * n(_lines[k].$1['rate'])),
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: _busy ? null : () => _change(k, _lines[k].$2 - 1),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: _busy ? null : () => _change(k, _lines[k].$2 + 1),
                      ),
                    ]),
                  ),
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _note,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Note for the store (optional)'),
              ),
              const SizedBox(height: 16),
              if (_hasBooking)
                Row(children: [
                  const Text('Machine booking amount', style: TextStyle(fontSize: 16)),
                  const Spacer(),
                  Text(rs(_total), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                ]),
              const SizedBox(height: 4),
              Text('Your invoice comes in the app after the store packs your order.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
              if (_hasBooking)
                Container(
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                      color: Colors.deepPurple.shade50, borderRadius: BorderRadius.circular(10)),
                  child: const Row(children: [
                    Icon(Icons.event_available, color: Colors.deepPurple),
                    SizedBox(width: 8),
                    Expanded(
                        child: Text('Machines are booked first and paid in advance. '
                            'The store sends them after your payment.')),
                  ]),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : _place,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
                label: const Text('Place order', style: TextStyle(fontSize: 16)),
              ),
            ]),
    );
  }
}


/// The "cart" ribbon at the bottom of the shop: count on the left, total + View cart on the right.
class _CartBar extends StatelessWidget {
  final int count;
  final double total;
  final VoidCallback onTap;
  const _CartBar({required this.count, required this.total, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.primary,
      elevation: 6,
      shadowColor: cs.primary.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 60,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: cs.onPrimary.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
                child: Icon(Icons.shopping_bag_outlined, color: cs.onPrimary, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('$count ${count == 1 ? 'item' : 'items'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: cs.onPrimary, fontSize: 16, fontWeight: FontWeight.w700)),
                  if (total > 0)
                    Text(rs(total),
                        maxLines: 1, style: TextStyle(color: cs.onPrimary.withValues(alpha: 0.85), fontSize: 13)),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(color: cs.onPrimary, borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('View cart', style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 6),
                  Icon(Icons.arrow_forward_rounded, size: 18, color: cs.primary),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
