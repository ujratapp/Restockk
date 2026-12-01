import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'bus_alarm.dart';
import 'config.dart';
import 'home.dart';
import 'orders_page.dart' show statusColor, statusIcon;
import 'photos.dart';

/// Outlet: own orders with status and bus details.
class PartyOrdersPage extends StatefulWidget {
  const PartyOrdersPage({super.key});

  @override
  State<PartyOrdersPage> createState() => PartyOrdersPageState();
}

class PartyOrdersPageState extends State<PartyOrdersPage> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;
  String? _error;
  RealtimeChannel? _channel;
  Timer? _timer;
  Map<String, String> _lastStatus = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reload();
    // the store's changes show up by themselves (instantly, or within 20 seconds)
    _channel = supabase
        .channel('my-orders')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'orders',
          callback: (_) => reload(quiet: true),
        )
        .subscribe();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => reload(quiet: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (_channel != null) supabase.removeChannel(_channel!);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) reload(quiet: true);
  }

  Future<void> reload({bool quiet = false}) async {
    if (_busy) return;
    _busy = true;
    if (!quiet && mounted) {
      setState(() {
        _loading = _orders.isEmpty;
        _error = null;
      });
    }
    try {
      _orders = List<Map<String, dynamic>>.from(await supabase
          .from('orders')
          .select('*, order_lines(qty_ordered, qty, rate, amount, items(name, unit, outlet_unit))')
          .order('placed_at', ascending: false)
          .limit(100));
      _error = null;
      BusAlarm.sync(_orders);
      // tell the outlet when the store changed an order
      final now = {for (final o in _orders) '${o['id']}': '${o['status']}'};
      if (_lastStatus.isNotEmpty && mounted) {
        for (final o in _orders) {
          final before = _lastStatus['${o['id']}'];
          if (before != null && before != o['status']) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('Order #${o['order_no']}: ${_statusText('${o['status']}')}'),
              duration: const Duration(seconds: 5),
            ));
          }
        }
      }
      _lastStatus = now;
    } catch (e) {
      if (!quiet || _orders.isEmpty) _error = niceError(e);
    }
    _busy = false;
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _cancel(Map<String, dynamic> o) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Cancel order #${o['order_no']}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancel order')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await supabase.rpc('cancel_my_order', params: {'p_id': o['id']});
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
    reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My orders'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: reload),
          const LogoutButton(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : RefreshIndicator(
                  onRefresh: reload,
                  child: _orders.isEmpty
                      ? ListView(children: const [
                          SizedBox(height: 120),
                          Center(child: Text('No orders yet.')),
                        ])
                      : ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: _orders.length,
                          itemBuilder: (_, i) => _card(_orders[i]),
                        ),
                ),
    );
  }

  Widget _card(Map<String, dynamic> o) {
    final status = '${o['status']}';
    final lines = List<Map<String, dynamic>>.from(o['order_lines'] as List? ?? []);
    final changed = lines.any((l) => n(l['qty']) != n(l['qty_ordered']));
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ExpansionTile(
        leading: Icon(statusIcon(status), color: statusColor(status)),
        title: Text('Order #${o['order_no']}  ·  ${rs(o['total'])}', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${when(o['placed_at'])}  ·  ${_statusText(status)}',
            style: TextStyle(color: statusColor(status))),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Expanded(child: Text('${l['items']?['name'] ?? ''}')),
                if (n(l['qty']) != n(l['qty_ordered']))
                  Text('${qty(l['qty_ordered'])} → ',
                      style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                Text('${qty(l['qty'])} ${l['items']?['outlet_unit'] ?? l['items']?['unit'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
                SizedBox(width: 90, child: Text(rs(l['amount']), textAlign: TextAlign.right)),
              ]),
            ),
          if (changed && status != 'placed')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('The store changed some quantities.', style: TextStyle(color: Colors.orange.shade900)),
            ),
          if ('${o['store_note'] ?? ''}'.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Store: ${o['store_note']}', style: const TextStyle(fontStyle: FontStyle.italic)),
            ),
          if (status == 'dispatched')
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(8)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('On the way  ·  sent ${when(o['dispatched_at'])}',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green.shade900)),
                if ('${o['bus_name'] ?? ''}${o['bus_no'] ?? ''}'.isNotEmpty)
                  Text('Bus: ${[o['bus_name'], o['bus_no']].where((x) => x != null).join(' · ')}'),
                if (o['bus_driver_phone'] != null) Text('Phone: ${o['bus_driver_phone']}'),
                if (o['bus_departure'] != null) Text('Leaves: ${when(o['bus_departure'])}'),
                if (o['bus_arrival'] != null) Text('Reaches: ${when(o['bus_arrival'])}'),
                if (o['dispatch_note'] != null) Text('${o['dispatch_note']}'),
                if (o['boxes'] != null) Text('Boxes: ${o['boxes']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                if (o['plate_photo'] != null || o['boxes_photo'] != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(spacing: 12, runSpacing: 8, children: [
                      PhotoThumb(url: o['plate_photo'] as String?, label: 'Bus number plate'),
                      PhotoThumb(url: o['boxes_photo'] as String?, label: 'Your boxes'),
                    ]),
                  ),
              ]),
            ),
          if (status == 'placed')
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _cancel(o),
                icon: const Icon(Icons.close),
                label: const Text('Cancel order'),
              ),
            ),
        ],
      ),
    );
  }

  String _statusText(String s) => switch (s) {
        'placed' => 'Waiting for store approval',
        'approved' => 'Approved, being packed',
        'packed' => 'Packed, waiting for bus',
        'dispatched' => 'Dispatched',
        'rejected' => 'Rejected by store',
        'cancelled' => 'Cancelled',
        _ => s,
      };
}
