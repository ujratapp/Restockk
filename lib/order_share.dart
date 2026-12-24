import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'prefs.dart';

/// WhatsApp share of an outlet's order list, so the outlet and the store can match it.
/// Used right after sending an order, and from "Mere Orders" for orders sent earlier.

/// Box / packet sizes per product (from database update 25/26), to write "2 Box (24 Pkt)".
class PackSizes {
  final Map<String, int> box;
  final Map<String, (double, String)> pack;
  const PackSizes(this.box, this.pack);
  static const empty = PackSizes({}, {});

  static String key(String name) => name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static Future<PackSizes> load() async {
    try {
      final ex = List<Map<String, dynamic>>.from(await supabase.rpc('item_extras') as List);
      return PackSizes({
        for (final r in ex)
          if ((r['box_qty'] as num? ?? 0) > 1) '${r['product']}': (r['box_qty'] as num).toInt(),
      }, {
        for (final r in ex)
          if ((r['pack_qty'] as num? ?? 0) > 0) '${r['product']}': ((r['pack_qty'] as num).toDouble(), '${r['pack_name'] ?? 'Pkt'}'),
      });
    } catch (_) {
      return empty;
    }
  }

  /// same wording as the order screen: "2 Box (24 Pkt)", "3 Pkt"
  String label(String name, double units, String unit) {
    final k = key(name);
    final p = pack[k];
    if (p != null && units > 0 && (units / p.$1) == (units / p.$1).roundToDouble()) {
      return '${qty(units / p.$1)} ${p.$2} (${qty(units)} $unit)';
    }
    final b = box[k] ?? 0;
    if (b > 1 && units > 0 && units % b == 0) return '${qty(units / b)} Box (${qty(units)} $unit)';
    return '${qty(units)} $unit';
  }
}

/// Goods in the sequence in which the outlet chose them (same as the WhatsApp message), and their
/// number in the list as l['no']. Two brands of one split product share the number.
void sortAsChosen(List<Map<String, dynamic>> lines) {
  // a brand the outlet chose (Sprite Can) is shown instead of the shared Tally item's name
  for (final l in lines) {
    final v = '${l['variant'] ?? ''}'.trim();
    if (v.isEmpty) continue;
    final it = Map<String, dynamic>.from((l['items'] as Map?) ?? {});
    it['name'] = v;
    it['name_hi'] = null;
    l['items'] = it;
  }
  String name(Map<String, dynamic> l) => '${(l['items'] as Map?)?['name'] ?? ''}';
  lines.sort((a, b) {
    final c = n(a['seq']).compareTo(n(b['seq']));
    return c != 0 ? c : name(a).compareTo(name(b));
  });
  var no = 0;
  dynamic last;
  for (final l in lines) {
    if (l['seq'] == null || l['seq'] != last) no++;
    last = l['seq'];
    l['no'] = no;
  }
}

/// the message: header lines, then a monospace table (WhatsApp ``` block) so the columns line up
String orderShareText({
  required String orderNos,
  required String store,
  required String sender,
  required DateTime when,
  required List<(String, String)> lines, // (item name, quantity text)
  String note = '',
}) {
  String pad(String t, int w) => t.length >= w ? t : t + ' ' * (w - t.length);
  const nameW = 18;
  final rows = <String>[];
  for (var k = 0; k < lines.length; k++) {
    final idx = pad('${k + 1}.', 4);
    final name = lines[k].$1.trim();
    final q = lines[k].$2;
    if (name.length <= nameW) {
      rows.add('$idx${pad(name, nameW)} $q');
    } else {
      rows.add('$idx$name');
      rows.add('${' ' * (4 + nameW)} $q');
    }
  }
  return [
    '*🛒 RESTOCKK ORDER${orderNos.isEmpty ? '' : ' $orderNos'}*',
    '*Demanding store:* $store',
    '*Sender name:* $sender',
    '*Date:* ${DateFormat('d MMM yyyy, h:mm a').format(when.toLocal())}',
    '*Items:* ${lines.length}',
    '```',
    '${pad('#', 4)}${pad('ITEM', nameW)} QTY',
    ...rows,
    '```',
    if (note.trim().isNotEmpty) '*Note:* ${note.trim()}',
    '_Store: please match this with the order in Restockk._',
  ].join('\n');
}

/// owner's switch (Outlets screen); on unless switched off
Future<bool> orderShareOn() async {
  try {
    return await supabase.rpc('order_share_on') != false;
  } catch (_) {
    return true;
  }
}

/// open WhatsApp with the text; the user then picks the store group. Returns an error text or null.
Future<String?> openWhatsApp(String text) async {
  try {
    final ok = await launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
    return ok ? null : 'WhatsApp नहीं खुला · Could not open WhatsApp';
  } catch (_) {
    return 'WhatsApp नहीं खुला · Could not open WhatsApp';
  }
}

/// ask the sender's name (remembered on this phone), then open WhatsApp with the order list
Future<void> shareOrderAsk(BuildContext context, String Function(String sender) build) async {
  final c = TextEditingController(text: Prefs.text('sender'));
  String? err;
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('WhatsApp पर भेजें · Share on WhatsApp'),
        content: TextField(
          controller: c,
          autofocus: c.text.isEmpty,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: 'भेजने वाले का नाम · Sender name',
            errorText: err,
            prefixIcon: const Icon(Icons.person_outline),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () {
              if (c.text.trim().isEmpty) {
                set(() => err = 'अपना नाम लिखें · Type your name');
                return;
              }
              Navigator.pop(ctx, c.text.trim());
            },
            icon: const Icon(Icons.share_rounded),
            label: const Text('WhatsApp'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF25D366)),
          ),
        ],
      ),
    ),
  );
  c.dispose();
  if (name == null) return;
  await Prefs.setText('sender', name);
  final e = await openWhatsApp(build(name));
  if (e != null && context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e)));
}
