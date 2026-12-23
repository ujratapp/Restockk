import 'package:flutter/material.dart';

import 'config.dart';
import 'photos.dart';

/// A product this outlet buys regularly and that is due again now (database: my_regulars).
class Regular {
  final String product; // same key as in the shop: lower-case name
  final double usualQty; // what they usually take, in Tally units
  const Regular(this.product, this.usualQty);
  factory Regular.of(Map<String, dynamic> r) => Regular('${r['product']}', n(r['usual_qty']));
}

/// One product in the reminder, ready to add.
class RegularLine {
  final Map<String, dynamic> item;
  final String hindi, label; // label: "2 Box (24 Pkt)"
  final double units;
  const RegularLine({required this.item, required this.hindi, required this.units, required this.label});
}

/// usual quantity in whole packets: 3 KG of a 2 KG packet -> 4 KG, never less than one packet
double usualUnits(double usual, double step) => usual <= step ? step : (usual / step).ceil() * step;

/// Reminder from the bottom, before the order is checked. Returns the products to add (empty: none
/// needed today), or null if it was closed to go back to the shop.
Future<List<RegularLine>?> askRegulars(BuildContext context, List<RegularLine> lines) => showModalBottomSheet<List<RegularLine>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (_) => RegularsSheet(lines: lines),
    );

class RegularsSheet extends StatefulWidget {
  final List<RegularLine> lines;
  const RegularsSheet({super.key, required this.lines});

  @override
  State<RegularsSheet> createState() => _RegularsSheetState();
}

class _RegularsSheetState extends State<RegularsSheet> {
  static const _ink = Color(0xFF1F2A37), _muted = Color(0xFF5B6675), _line = Color(0xFFE2E6EC);
  static const _teal = Color(0xFF3A7BC0), _dark = Color(0xFF24507D), _soft = Color(0xFFEAF1F8);
  final Set<int> _on = {};

  @override
  Widget build(BuildContext context) {
    final one = widget.lines.length == 1 ? widget.lines.first : null;
    final oneName = one == null ? '' : (one.hindi.isNotEmpty ? one.hindi : '${one.item['name']}');
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(one != null ? 'आज $oneName नहीं चाहिए?' : 'आज ये सामान नहीं चाहिए?',
                  style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: _ink, height: 1.3)),
              Text(one != null ? "Don't you need ${one.item['name']} today?" : "Don't you need these today?",
                  style: const TextStyle(fontSize: 13.5, color: _muted)),
              const SizedBox(height: 4),
              const Text('आप अक्सर मँगाते हैं, पर इस ऑर्डर में नहीं है।', style: TextStyle(fontSize: 14.5, color: _ink)),
            ]),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
              for (var k = 0; k < widget.lines.length; k++) _row(k),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: SizedBox(
              height: 54,
              child: FilledButton(
                onPressed: () => Navigator.pop(context, [for (var k = 0; k < widget.lines.length; k++) if (_on.contains(k)) widget.lines[k]]),
                style: FilledButton.styleFrom(
                    backgroundColor: _dark, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                child: Text(_on.isEmpty ? 'नहीं, आज नहीं चाहिए · Not today →' : 'आगे बढ़ें · Continue (+${_on.length}) →',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _row(int k) {
    final l = widget.lines[k];
    final on = _on.contains(k);
    return Container(
      color: on ? _soft : null,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 14),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: _line))),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: NetPhoto(url: l.item['image_url'] as String?, width: 48, height: 48, icon: Icons.fastfood_outlined),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${l.item['name']}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: _ink)),
              if (l.hindi.isNotEmpty) Text(l.hindi, style: const TextStyle(fontSize: 14, color: Color(0xFF334155))),
              Text('अक्सर ${l.label}', style: const TextStyle(fontSize: 12.5, color: _muted)),
            ]),
          ),
          const SizedBox(width: 8),
          on
              ? OutlinedButton.icon(
                  onPressed: () => setState(() => _on.remove(k)),
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('जुड़ गया'),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: _teal, side: const BorderSide(color: _teal, width: 2), minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 12)),
                )
              : FilledButton(
                  onPressed: () => setState(() => _on.add(k)),
                  style: FilledButton.styleFrom(
                      backgroundColor: _teal, minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 14)),
                  child: const Text('+ जोड़ें', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ),
        ]),
      ),
    );
  }
}
