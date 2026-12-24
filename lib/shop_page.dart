import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'config.dart';
import 'home.dart';
import 'order_share.dart';
import 'photos.dart';
import 'prefs.dart';
import 'regulars.dart';
import 'voice_match.dart';

// "soft sky & sand" colours (names kept from the first look)
const _ink = Color(0xFF1F2A37); // text
const _ink2 = Color(0xFF334155);
const _muted = Color(0xFF5B6675);
const _line = Color(0xFFE2E6EC);
const _bg = Color(0xFFF6F3EC); // warm cream
const _soft = Color(0xFFEAF1F8);
const _teal = Color(0xFF3A7BC0); // main blue
const _tealD = Color(0xFF24507D);
const _tealL = Color(0xFFEAF1F8);
const _sale = Color(0xFFE3EEF9);
const _btn = Color(0xFF2F6FB0); // main buttons
const _btnD = Color(0xFF24507D); // check order / see my order
const _peach = Color(0xFFE58A5C); // mic and avatar
const _shortL = Color(0xFFFDE7D3);
const _short = Color(0xFF8A3A00);
const _noteBg = Color(0xFFFFF6DB);
const _noteT = Color(0xFF5C4700);
const _rec = Color(0xFFC2410C);

/// Outlet's order screen: their most-used products one by one (from what they bought in the
/// last 3 months), Box / Pkt choice, a big mic for ordering by voice, and search for anything else.
/// No stock and no prices (the bill comes later). Machines are prepaid, so they keep their price.
class ShopPage extends StatefulWidget {
  final VoidCallback onOrdered;
  final ValueChanged<bool>? onOrdering; // true while the outlet has items in the order (hide bottom buttons)
  const ShopPage({super.key, required this.onOrdered, this.onOrdering});

  @override
  State<ShopPage> createState() => _ShopPageState();
}

class _ShopPageState extends State<ShopPage> {
  List<Map<String, dynamic>> _items = [];
  final Map<String, double> _cart = {}; // item id -> qty in the item's own unit (Pkt)
  final Map<String, bool> _boxMode = {}; // item id -> ordering in boxes on its card
  final Map<String, double> _draft = {}; // item id -> number on its card (boxes or units)
  Map<String, int> _usual = {}; // product -> times bought in the last 3 months
  Map<String, int> _box = {}; // product -> units in one box
  Map<String, String> _hi = {}; // product -> Hindi name
  List<Regular> _regulars = []; // bought regularly and due again now
  static final Map<String, String> _asked = {}; // outlet + product -> day of the reminder (once a day)
  Map<String, (double, String)> _pack = {}; // product -> sold only in packets: (units in one, name)
  final _search = TextEditingController();
  final _pages = PageController(viewportFraction: .94);
  int _page = 0;
  String? _msg;
  bool _msgOk = true;
  Timer? _msgTimer;
  bool _loading = true;
  String? _error;

  // voice
  final _stt = SpeechToText();
  bool _sttReady = false, _sttTried = false, _listening = false;
  String _heard = '';

  static String key(Map<String, dynamic> i) =>
      '${i['name'] ?? ''}'.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  int _uses(Map<String, dynamic> i) => _usual[key(i)] ?? 0;
  int boxOf(Map<String, dynamic> i) => isMachine(i) ? 0 : (_box[key(i)] ?? 0);
  String hiOf(Map<String, dynamic> i) => _hi[key(i)] ?? '';
  (double, String)? packOf(Map<String, dynamic> i) => _pack[key(i)];
  /// how much one tap of + adds (in Tally units)
  double stepOf(Map<String, dynamic> i) => packOf(i)?.$1 ?? 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _pages.dispose();
    _stt.cancel();
    _msgTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _items = List<Map<String, dynamic>>.from(await supabase.rpc('my_shop') as List)
        ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
      try {
        _usual = {
          for (final r in List<Map<String, dynamic>>.from(await supabase.rpc('my_usual') as List))
            '${r['product']}': (r['times'] as num? ?? 0).toInt(),
        };
      } catch (_) {
        _usual = {};
      }
      try {
        _regulars = [
          for (final r in List<Map<String, dynamic>>.from(await supabase.rpc('my_regulars') as List)) Regular.of(r),
        ];
      } catch (_) {
        _regulars = []; // database update 32 not run yet
      }
      try {
        final ex = List<Map<String, dynamic>>.from(await supabase.rpc('item_extras') as List);
        _box = {
          for (final r in ex)
            if ((r['box_qty'] as num? ?? 0) > 1) '${r['product']}': (r['box_qty'] as num).toInt(),
        };
        _hi = {
          for (final r in ex)
            if ('${r['name_hi'] ?? ''}'.trim().isNotEmpty) '${r['product']}': '${r['name_hi']}'.trim(),
        };
        _pack = {
          for (final r in ex)
            if ((r['pack_qty'] as num? ?? 0) > 0)
              '${r['product']}': ((r['pack_qty'] as num).toDouble(), '${r['pack_name'] ?? 'Pkt'}'),
        };
      } catch (_) {
        _box = {};
        _hi = {};
        _pack = {}; // database update 25/26 not run yet
      }
      _sounds.clear();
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

  /// "2 Box (24 Pkt)" or "5 Pkt"
  String label(Map<String, dynamic> i, double units) {
    final p = packOf(i);
    if (p != null && units > 0 && (units / p.$1) == (units / p.$1).roundToDouble()) {
      return '${qty(units / p.$1)} ${p.$2} (${qty(units)} ${i['unit']})';
    }
    final b = boxOf(i);
    if (b > 1 && units > 0 && units % b == 0) return '${qty(units / b)} Box (${qty(units)} ${i['unit']})';
    return '${qty(units)} ${i['unit']}';
  }

  List<Map<String, dynamic>> get _deck {
    final d = _items.where((i) => shopVisible(i) && _uses(i) > 0).toList()
      ..sort((a, b) {
        final u = _uses(b) - _uses(a);
        return u != 0 ? u : '${a['name']}'.compareTo('${b['name']}');
      });
    return d;
  }

  /// short line on top of the card: green for 2 seconds (orange, longer, for a problem)
  void _flash(String m, {bool ok = true}) {
    _msgTimer?.cancel();
    setState(() {
      _msg = m;
      _msgOk = ok;
    });
    _msgTimer = Timer(Duration(milliseconds: ok ? 1200 : 4000), () {
      if (mounted) setState(() => _msg = null);
    });
  }

  void _add(Map<String, dynamic> i, double units, {String? how}) {
    if (units <= 0) return;
    _cart['${i['id']}'] = (_cart['${i['id']}'] ?? 0) + units;
    _search.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    _flash('✓ ${i['name']} — ${label(i, units)} जोड़ा गया${how == null ? '' : '  ($how)'}');
  }

  void _setCart(String id, double units) => setState(() {
        if (units <= 0) {
          _cart.remove(id);
        } else {
          _cart[id] = units;
        }
      });

  void _next() {
    final n = _deck.length;
    if (_page < n - 1) {
      _pages.animateToPage(_page + 1, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    } else {
      Future.delayed(const Duration(milliseconds: 1300), () {
        if (mounted && _msg == null) _flash('सारे रोज़ के सामान देख लिए। कुछ और चाहिए तो माइक दबाकर बोलें या टाइप करें।');
      });
    }
  }

  // ------------------------------------------------------------------ voice / typed orders
  static const _nums = {
    'a': 1, 'an': 1, 'one': 1, 'ek': 1, 'एक': 1, 'two': 2, 'दो': 2, 'three': 3, 'teen': 3, 'तीन': 3,
    'four': 4, 'char': 4, 'चार': 4, 'five': 5, 'paanch': 5, 'पाँच': 5, 'पांच': 5, 'six': 6, 'chhe': 6, 'छह': 6, 'छः': 6,
    'seven': 7, 'saat': 7, 'सात': 7, 'eight': 8, 'aath': 8, 'आठ': 8, 'nine': 9, 'nau': 9, 'नौ': 9, 'ten': 10, 'das': 10,
    'दस': 10, 'twelve': 12, 'barah': 12, 'बारह': 12, 'fifteen': 15, 'pandrah': 15, 'पंद्रह': 15, 'twenty': 20,
    'bees': 20, 'बीस': 20, 'pachees': 25, 'पच्चीस': 25, 'thirty': 30, 'tees': 30, 'तीस': 30, 'adha': .5, 'आधा': .5,
  };
  static const _boxWords = {'box', 'boxes', 'बॉक्स', 'बोक्स', 'डिब्बा', 'डिब्बे', 'डब्बा', 'peti', 'पेटी', 'dabba', 'carton'};
  static const _skipWords = {
    'pkt', 'packet', 'packets', 'पैकेट', 'पैकेट्स', 'पॉकेट', 'of', 'ka', 'ki', 'ke', 'की', 'का', 'के', 'and', 'aur', 'और',
    'chahiye', 'चाहिए', 'bhejo', 'भेजो', 'bhej', 'भेज', 'do', 'kar', 'कर', 'dena', 'देना', 'please', 'kg', 'किलो', 'piece', 'pcs',
  };

  /// "एक बॉक्स मेयोनीज़" -> (Mayonaise, 12 Pkt). null if no product matched.
  (Map<String, dynamic>, double)? _read(String text) {
    final words = text
        .toLowerCase()
        .replaceAll(RegExp(r'[.,!?“”"।]'), ' ')
        .replaceAllMapped(RegExp(r'(\d)([^\d\s.])'), (m) => '${m[1]} ${m[2]}') // "2बॉक्स" -> "2 बॉक्स"
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty);
    double n = 1;
    var box = false;
    final rest = <String>[];
    var prev = '';
    for (final w in words) {
      final d = double.tryParse(roman(w));
      final after = prev;
      prev = w;
      if (d != null) {
        n = d;
      } else if ((w == 'दो' || w == 'do') && (after == 'भेज' || after == 'bhej' || after == 'kar' || after == 'कर')) {
        // "भेज दो" = send, not two
      } else if (_nums.containsKey(w)) {
        n = _nums[w]!.toDouble();
      } else if (_boxWords.contains(w)) {
        box = true;
      } else if (!_skipWords.contains(w)) {
        rest.add(w);
      }
    }
    // product name: compared by sound, Hindi and English both (see voice_match.dart)
    final spoken = [for (final w in rest) if (w.length > 1) skeleton(w)]..removeWhere((x) => x.isEmpty);
    Map<String, dynamic>? best;
    double score = 0;
    for (final i in _items.where(shopVisible)) {
      var sc = matchScore(spoken, _soundOf(i));
      if (sc == 0) continue;
      sc += _uses(i) > 0 ? .15 + (_uses(i) / 1000) : 0; // prefer what they usually order
      if (sc > score) {
        score = sc;
        best = i;
      }
    }
    if (best == null || score < .66) return null;
    final p = packOf(best);
    if (p != null) return (best, n * p.$1); // "2 पैकेट पिज़्ज़ा चीज़" = 2 packets of 2 KG
    final b = boxOf(best);
    return (best, box && b > 1 ? n * b : n);
  }

  final Map<String, Set<String>> _sounds = {};
  Set<String> _soundOf(Map<String, dynamic> i) => _sounds.putIfAbsent('${i['id']}', () {
        final ws = [...words('${i['name']}'), ...words(hiOf(i))]
            .where((w) => !_boxWords.contains(w) && !_skipWords.contains(w) && w != 'box' && w != 'pkt' && w != 'का');
        return {for (final w in ws) skeleton(w)}..remove('');
      });

  void _tryText(String text, String how) {
    final r = _read(text);
    if (r == null) {
      _flash('“$text” — सामान नहीं मिला। नाम दोबारा बोलें या लिखें, जैसे “2 box tandoori”.', ok: false);
    } else if (how == 'बोलकर') {
      _confirmSpoken(r.$1, r.$2, text); // speech can be misheard: show it first
    } else {
      _add(r.$1, r.$2, how: how);
    }
  }

  /// After speaking: show the product the app understood, with photo and quantity.
  /// Yes → into the cart. No → the words go into the search box to pick the right one.
  Future<void> _confirmSpoken(Map<String, dynamic> i, double units, String heard) async {
    final pack = packOf(i);
    final b = boxOf(i);
    final step = pack != null ? pack.$1 : (b > 1 && units % b == 0 ? b.toDouble() : 1.0);
    var u = units <= 0 ? step : units;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('आपने बोला: “$heard”', textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 13)),
              const SizedBox(height: 4),
              const Text('क्या यही सामान चाहिए? · Is this the right product?',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  height: 170,
                  child: ColoredBox(
                    color: _soft,
                    child: NetPhoto(url: i['image_url'] as String?, fit: BoxFit.contain, icon: Icons.fastfood_outlined),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text('${i['name']}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              if (hiOf(i).isNotEmpty)
                Text(hiOf(i), textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, color: _ink2)),
              const SizedBox(height: 10),
              Row(children: [
                _square('−', false, () => set(() => u = (u - step).clamp(step, 99999))),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    height: 52,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(border: Border.all(color: _teal, width: 2), borderRadius: BorderRadius.circular(16)),
                    child: Text(label(i, u), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 10),
                _square('+', true, () => set(() => u = u + step)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  flex: 2,
                  child: SizedBox(
                    height: 52,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(c, false),
                      style: OutlinedButton.styleFrom(
                          foregroundColor: _short,
                          side: const BorderSide(color: _short, width: 2),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                      child: const Text('नहीं · No', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 3,
                  child: SizedBox(
                    height: 52,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      style: FilledButton.styleFrom(
                          backgroundColor: _btn, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                      child: const Text('हाँ, जोड़ें · Yes, add', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (ok == true) {
      _add(i, u, how: 'बोलकर');
    } else {
      // not the right one: show the words in the search box, so the right product can be tapped
      setState(() => _search.text = heard);
      _flash('सही सामान नीचे से चुनें, या फिर से बोलें · Pick the right one below, or speak again', ok: false);
    }
  }

  Future<void> _mic() async {
    if (_listening) {
      await _stt.stop();
      return;
    }
    if (!_sttTried) {
      _sttTried = true;
      try {
        _sttReady = await _stt.initialize(
          onStatus: (s) {
            // the words are handled when the FINAL result comes (onResult); here only the button state
            if (s == 'done' && mounted && _listening) {
              Future.delayed(const Duration(milliseconds: 900), () {
                if (mounted && _listening) {
                  setState(() => _listening = false);
                  if (_heard.trim().isNotEmpty) _tryText(_heard, 'बोलकर');
                }
              });
            }
          },
          onError: (e) {
            if (mounted) setState(() => _listening = false);
          },
        );
      } catch (_) {
        _sttReady = false;
      }
    }
    if (!_sttReady) {
      if (mounted) {
        _flash('इस फ़ोन में बोलकर ऑर्डर नहीं हो पा रहा। माइक की अनुमति दें, या नाम लिखकर खोजें।', ok: false);
      }
      return;
    }
    setState(() {
      _listening = true;
      _heard = '';
    });
    String? locale;
    try {
      final ls = await _stt.locales();
      locale = ls.any((l) => l.localeId.toLowerCase().startsWith('hi')) ? ls.firstWhere((l) => l.localeId.toLowerCase().startsWith('hi')).localeId : null;
    } catch (_) {}
    await _stt.listen(
      localeId: locale,
      listenFor: const Duration(seconds: 15),
      pauseFor: const Duration(seconds: 4),
      onResult: (r) {
        if (!mounted) return;
        setState(() => _heard = r.recognizedWords);
        if (r.finalResult && _listening) {
          setState(() => _listening = false);
          if (r.recognizedWords.trim().isNotEmpty) _tryText(r.recognizedWords, 'बोलकर');
        }
      },
    );
  }

  // ------------------------------------------------------------------ type a quantity
  Future<double?> _askNumber(String title, String unit, double now) async {
    final c = TextEditingController(text: now > 0 ? qty(now) : '');
    return showDialog<double>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'कितना · Quantity', suffixText: unit),
          onSubmitted: (_) => Navigator.pop(d, double.tryParse(c.text.trim()) ?? 0),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, double.tryParse(c.text.trim()) ?? 0), child: const Text('OK')),
        ],
      ),
    );
  }

  /// "aaj Mayonaise nahin chahiye?": regular products that are due but not in this order.
  /// Each product is asked once a day. Returns false if the outlet closed it to stay in the shop.
  static String get _today => DateTime.now().toIso8601String().substring(0, 10);
  static String _mark(Map<String, dynamic> i) => '${Me.partyId}|${key(i)}';
  Future<bool> _remind() async {
    if (_cart.keys.every((id) => _item(id) == null || isMachine(_item(id)!))) return true; // only a machine booking
    final day = _today;
    final missing = <RegularLine>[];
    for (final r in _regulars) {
      for (final i in _items) {
        if (key(i) != r.product || !shopVisible(i) || isMachine(i)) continue;
        if (_cart.keys.any((id) => _item(id) != null && key(_item(id)!) == r.product)) break;
        if (_asked[_mark(i)] == day) break;
        final units = usualUnits(r.usualQty, stepOf(i));
        missing.add(RegularLine(item: i, hindi: hiOf(i), units: units, label: label(i, units)));
        break;
      }
      if (missing.length == 8) break;
    }
    if (missing.isEmpty) return true;
    for (final m in missing) {
      _asked[_mark(m.item)] = day;
    }
    final add = await askRegulars(context, missing);
    if (add == null) return false;
    for (final m in add) {
      _setCart('${m.item['id']}', m.units);
    }
    return true;
  }

  Future<void> _openReview() async {
    if (!await _remind() || !mounted) return;
    final placed = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => _ReviewPage(
          lines: [
            for (final e in _cart.entries)
              if (_item(e.key) != null) (_item(e.key)!, e.value),
          ],
          box: boxOf,
          pack: packOf,
          hi: hiOf,
          label: label,
          onChange: _setCart,
        ),
      ),
    );
    if (placed != null) {
      for (final id in _cart.keys) {
        final i = _item(id);
        if (i != null) _asked[_mark(i)] = _today; // ordered today: no reminder in a second order
      }
      setState(() {
        _cart.clear();
        _draft.clear();
      });
      if (placed == 'more') _flash('ऑर्डर भेज दिया गया ✓  और कुछ चाहिए तो जोड़ें।');
      if (placed == 'orders') widget.onOrdered();
    } else {
      setState(() {});
    }
  }

  // ------------------------------------------------------------------ screen
  bool _toldOrdering = false;

  @override
  Widget build(BuildContext context) {
    final deck = _deck;
    final count = _cart.length;
    if ((count > 0) != _toldOrdering) {
      _toldOrdering = count > 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onOrdering?.call(_toldOrdering));
    }
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        toolbarHeight: 56,
        titleSpacing: 12,
        title: Row(children: [
          CircleAvatar(
            radius: 17,
            backgroundColor: _peach,
            child: Text(_initials(Me.partyName),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(Me.partyName.isEmpty ? 'Order' : Me.partyName,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const Text('कल के लिए ऑर्डर · रात तक भेज दें', style: TextStyle(fontSize: 11.5, color: Color(0xFFA7B3AC))),
            ]),
          ),
        ]),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          const LogoutButton(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : Column(children: [
                  if (deck.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: Row(children: [
                        const Expanded(
                          child: Text('आपके रोज़ के सामान · Your most used products',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _muted)),
                        ),
                        Text('${(_page + 1).clamp(1, deck.length)} / ${deck.length}',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _teal)),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                            value: (_page + 1) / deck.length, minHeight: 4, color: _teal, backgroundColor: _line),
                      ),
                    ),
                  ],
                  // the card fills exactly the space left: nothing hides behind the search box
                  Expanded(
                    child: Stack(children: [
                      if (deck.isNotEmpty)
                        PageView.builder(
                          controller: _pages,
                          itemCount: deck.length,
                          onPageChanged: (p) => setState(() => _page = p),
                          itemBuilder: (_, k) => Padding(
                            padding: const EdgeInsets.fromLTRB(5, 0, 5, 6),
                            child: _card(deck[k], k),
                          ),
                        )
                      else
                        const Padding(
                          padding: EdgeInsets.all(18),
                          child: Text('नीचे माइक बटन दबाकर बोलें, या सामान का नाम टाइप करें।',
                              style: TextStyle(color: _muted, fontSize: 15, height: 1.5)),
                        ),
                      // short green line for 2 seconds after adding
                      if (_msg != null)
                        Positioned(
                          left: 18,
                          right: 18,
                          top: 8,
                          child: IgnorePointer(
                            child: Material(
                              elevation: 3,
                              color: _msgOk ? _sale : _shortL,
                              borderRadius: BorderRadius.circular(14),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                child: Text(_msg!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontWeight: FontWeight.w600, color: _msgOk ? _tealD : _short)),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                  _results(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                    child: SizedBox(
                      width: double.infinity,
                      height: 44,
                      child: OutlinedButton.icon(
                        onPressed: _openAll,
                        icon: const Icon(Icons.grid_view_rounded, size: 20),
                        label: Text('सभी सामान देखें · All products (${_items.where(shopVisible).length})',
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                        style: OutlinedButton.styleFrom(
                            foregroundColor: _teal,
                            backgroundColor: Colors.white,
                            side: const BorderSide(color: _teal, width: 2),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                      ),
                    ),
                  ),
                  _inputBar(),
                  if (count > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: SizedBox(
                      height: 52,
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: count == 0 ? null : _openReview,
                        style: FilledButton.styleFrom(
                          backgroundColor: _btnD,
                          disabledBackgroundColor: const Color(0xFFA9B4C2),
                          disabledForegroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        child: Text(count == 0 ? 'सामान जोड़ें · Add items' : 'ऑर्डर चेक करें · Check order ($count) →',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ),
                ]),
    );
  }

  static String _initials(String s) {
    final w = s.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    if (w.isEmpty) return 'R';
    return (w.first[0] + (w.length > 1 ? w[1][0] : '')).toUpperCase();
  }

  Widget _card(Map<String, dynamic> i, int k) {
    final id = '${i['id']}';
    final b = boxOf(i);
    final machine = isMachine(i);
    final pack = packOf(i);
    final inBox = pack == null && b > 1 && (_boxMode[id] ?? true);
    final cnt = _draft[id] ?? 1;
    final units = pack != null ? cnt * pack.$1 : (inBox ? cnt * b : cnt);
    final unitName = pack != null ? pack.$2 : (inBox ? 'Box' : '${i['unit']}');
    final inCart = _cart[id];
    final hi = hiOf(i);
    Widget seg(bool on, String t, String s, VoidCallback tap) => Expanded(
          child: InkWell(
            onTap: tap,
            borderRadius: BorderRadius.circular(14),
            child: Container(
              height: 50,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? _tealL : Colors.white,
                border: Border.all(color: on ? _teal : _line, width: 2),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(t, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
                Text(s, style: const TextStyle(fontSize: 11.5, color: _muted)),
              ]),
            ),
          ),
        );
    final details = Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${i['name']}',
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        if (hi.isNotEmpty)
          Text(hi, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14.5, color: _ink2)),
        Text(machine
            ? 'Prepaid booking · ${n(i['rate']) > 0 ? '${rs(i['rate'])} / ${i['unit']}' : 'price on approval'}'
            : [
                k < 3 ? '★ आपका टॉप प्रोडक्ट · One of your top products' : 'आपका रोज़ का सामान · Your regular product',
                if (pack != null) '1 ${pack.$2} = ${qty(pack.$1)} ${i['unit']}',
              ].join('  ·  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: _muted)),
        const SizedBox(height: 10),
        if (pack == null && b > 1) ...[
          Row(children: [
            seg(inBox, 'Box · बॉक्स', '1 बॉक्स में $b ${i['unit']}', () {
              setState(() {
                _boxMode[id] = true;
                _draft[id] = (units / b).ceilToDouble().clamp(1, 9999);
              });
            }),
            const SizedBox(width: 8),
            seg(!inBox, 'Single ${i['unit']}', 'एक-एक', () {
              setState(() {
                _boxMode[id] = false;
                _draft[id] = units;
              });
            }),
          ]),
          const SizedBox(height: 8),
        ],
        Row(children: [
          _square('−', false, () => setState(() => _draft[id] = (cnt - 1).clamp(0, 99999))),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: () async {
                final v = await _askNumber('${i['name']}', unitName, cnt);
                if (v != null) setState(() => _draft[id] = v);
              },
              borderRadius: BorderRadius.circular(16),
              child: Container(
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(border: Border.all(color: _teal, width: 2), borderRadius: BorderRadius.circular(16)),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: qty(cnt), style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w700)),
                  TextSpan(
                      text: '  $unitName',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: _muted)),
                ])),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _square('+', true, () => setState(() => _draft[id] = cnt + 1)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            flex: 2,
            child: SizedBox(
              height: 50,
              child: OutlinedButton(
                onPressed: _next,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  side: const BorderSide(color: _line, width: 2),
                  foregroundColor: _ink2,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                child: const Text('Skip · ज़रूरत नहीं', textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: SizedBox(
          height: 50,
          child: FilledButton(
            onPressed: () {
              if (units > 0) {
                _cart[id] = units;
                _flash('✓ ${i['name']} — ${label(i, units)} जोड़ा गया');
              }
              _next();
            },
            style: FilledButton.styleFrom(backgroundColor: _btn, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
            child: Text(inCart != null ? 'बदलें · Update →' : 'जोड़ें · Add →',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
            ),
          ),
        ]),
      ]),
    );
    // the photo fills the whole area: a soft blurred copy fills the sides, the sharp photo on top
    final url = i['image_url'] as String?;
    final photo = Stack(fit: StackFit.expand, children: [
      if (url != null && url.isNotEmpty) ...[
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: NetPhoto(url: url, fit: BoxFit.cover, icon: Icons.fastfood_outlined),
        ),
        const ColoredBox(color: Color(0x33FFFFFF)),
      ] else
        const ColoredBox(color: _soft),
      Padding(
        padding: const EdgeInsets.all(6),
        child: NetPhoto(url: url, fit: BoxFit.contain, icon: Icons.fastfood_outlined),
      ),
      if (inCart != null)
        Positioned(
          right: 10,
          top: 10,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: _teal, borderRadius: BorderRadius.circular(12)),
            child: Text('✓ ${label(i, inCart)}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
          ),
        ),
    ]);
    return Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(builder: (context, c) {
        final need = pack == null && b > 1 ? 288.0 : 230.0; // height of everything under the photo
        if (c.maxHeight >= need + 70) {
          // photo takes whatever space is left (at most 220)
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: photo), // photo gets all the free space: no empty gap
            details,
          ]);
        }
        // very small screen: small photo and the card scrolls
        return SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(height: 70, child: photo),
            details,
          ]),
        );
      }),
    );
  }

  Widget _square(String t, bool filled, VoidCallback onTap) => SizedBox(
        width: 54,
        height: 52,
        child: filled
            ? FilledButton(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                    backgroundColor: _teal, padding: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                child: Text(t, style: const TextStyle(fontSize: 26)),
              )
            : OutlinedButton(
                onPressed: onTap,
                style: OutlinedButton.styleFrom(
                    foregroundColor: _ink,
                    padding: EdgeInsets.zero,
                    side: const BorderSide(color: _line, width: 2),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                child: Text(t, style: const TextStyle(fontSize: 26)),
              ),
      );

  /// every product the outlet can order, by category, with its own search
  Future<void> _openAll() async {
    final q = TextEditingController();
    String cat = '';
    await Navigator.of(context).push(MaterialPageRoute(builder: (ctx) {
      return StatefulBuilder(builder: (ctx, setLocal) {
        final all = _items.where(shopVisible).toList();
        final cats = (all.map((i) => '${i['category'] ?? ''}'.trim()).where((c) => c.isNotEmpty).toSet().toList()..sort());
        final words = q.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
        final list = all
            .where((i) => cat.isEmpty || '${i['category'] ?? ''}'.trim() == cat)
            .where((i) => words.every('${i['name']} ${hiOf(i)} ${i['category']}'.toLowerCase().contains))
            .toList()
          ..sort((a, b) {
            final c = '${a['category'] ?? ''}'.compareTo('${b['category'] ?? ''}');
            return c != 0 ? c : '${a['name']}'.compareTo('${b['name']}');
          });
        final count = _cart.length;
        final rows = <Widget>[];
        String last = '\u0000';
        for (final i in list) {
          final c = '${i['category'] ?? ''}'.trim();
          if (c != last && cat.isEmpty) {
            rows.add(Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text(c.isEmpty ? 'Other' : c,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _teal, letterSpacing: .3)),
            ));
          }
          last = c;
          rows.add(Container(color: Colors.white, child: _row(i, after: () => setLocal(() {}))));
        }
        return Scaffold(
          backgroundColor: _bg,
          appBar: AppBar(title: const Text('सभी सामान · All products')),
          body: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: TextField(
                controller: q,
                onChanged: (_) => setLocal(() {}),
                decoration: InputDecoration(
                  hintText: 'सामान का नाम लिखें · Type a product name',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: q.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => setLocal(q.clear)),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                ),
              ),
            ),
            if (cats.length > 1)
              SizedBox(
                height: 46,
                child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 10), children: [
                  for (final c in ['', ...cats])
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
                      child: ChoiceChip(
                        label: Text(c.isEmpty ? 'सब · All' : c),
                        selected: cat == c,
                        onSelected: (_) => setLocal(() => cat = c),
                      ),
                    ),
                ]),
              ),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Text('कुछ नहीं मिला · Nothing found', style: TextStyle(color: _muted)))
                  : ListView(padding: const EdgeInsets.only(bottom: 12), children: rows),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: SizedBox(
                  height: 52,
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: FilledButton.styleFrom(
                        backgroundColor: _btnD, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                    child: Text(count == 0 ? '← वापस · Back' : '← वापस · Back ($count सामान कार्ट में)',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ),
          ]),
        );
      });
    }));
    q.dispose();
    if (mounted) setState(() {});
  }

  /// one product line with + Box / + Pkt buttons (search results and the All products page)
  Widget _row(Map<String, dynamic> i, {bool fromSearch = false, VoidCallback? after}) => Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: _line))),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${i['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text([
                          if (hiOf(i).isNotEmpty) hiOf(i),
                          if (packOf(i) != null)
                            '1 ${packOf(i)!.$2} = ${qty(packOf(i)!.$1)} ${i['unit']}'
                          else if (boxOf(i) > 1)
                            '1 Box = ${boxOf(i)} ${i['unit']}'
                          else
                            'Per ${i['unit']}',
                          if ((_cart['${i['id']}'] ?? 0) > 0) '✓ ${label(i, _cart['${i['id']}']!)}',
                        ].join(' · '),
                            style: const TextStyle(fontSize: 12, color: _muted)),
                      ]),
                    ),
                    if (packOf(i) == null && boxOf(i) > 1) ...[
                      FilledButton(
                        onPressed: () {
                          _add(i, boxOf(i).toDouble());
                          after?.call();
                        },
                        style: FilledButton.styleFrom(backgroundColor: _teal, minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 12)),
                        child: const Text('+ Box'),
                      ),
                      const SizedBox(width: 6),
                    ],
                    OutlinedButton(
                      onPressed: () async {
                        final r = fromSearch ? _read(_search.text) : null;
                        if (r != null && r.$1['id'] == i['id'] && double.tryParse(_search.text.trim().split(' ').first) != null) {
                          _add(i, r.$2);
                          return;
                        }
                        final p = packOf(i);
                        final v = await _askNumber('${i['name']}', p?.$2 ?? '${i['unit']}', 1);
                        if (v != null && v > 0) {
                          _add(i, v * (p?.$1 ?? 1));
                          after?.call();
                        }
                      },
                      style: OutlinedButton.styleFrom(
                          foregroundColor: _teal, side: const BorderSide(color: _teal, width: 2), minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 12)),
                      child: Text('+ ${packOf(i)?.$2 ?? i['unit']}'),
                    ),
                  ]),
                );

  Widget _results() {
    final words = _search.text
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.length > 1 && double.tryParse(w) == null && !_boxWords.contains(w) && !_skipWords.contains(w))
        .toList();
    if (words.isEmpty) return const SizedBox.shrink();
    final found = _items
        .where((i) => shopVisible(i) && words.every('${i['name']} ${hiOf(i)} ${i['category']}'.toLowerCase().contains))
        .toList()
      ..sort((a, b) => _uses(b) - _uses(a));
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      constraints: const BoxConstraints(maxHeight: 240),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [BoxShadow(color: Color(0x260E1512), blurRadius: 20, offset: Offset(0, 6))],
      ),
      child: found.isEmpty
          ? const Padding(padding: EdgeInsets.all(14), child: Text('कुछ नहीं मिला · Nothing found', style: TextStyle(color: _muted)))
          : ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
              for (final i in found.take(8)) _row(i, fromSearch: true),
            ]),
    );
  }

  Widget _inputBar() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(children: [
          if (_listening)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: _noteBg, borderRadius: BorderRadius.circular(14)),
              child: Text(_heard.isEmpty ? 'सुन रहे हैं… बोलिए, जैसे “एक बॉक्स मेयोनीज़”' : '“$_heard”',
                  style: const TextStyle(color: _noteT, fontWeight: FontWeight.w600)),
            ),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                onSubmitted: (t) {
                  if (t.trim().isNotEmpty) _tryText(t, 'लिखकर');
                },
                textInputAction: TextInputAction.done,
                style: const TextStyle(fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'माइक बटन दबाकर बोलें, या टाइप करें – 2 Box Tandoori',
                  hintMaxLines: 2,
                  hintStyle: const TextStyle(fontSize: 13, color: _muted),
                  filled: true,
                  fillColor: Colors.white,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_search.clear)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                  focusedBorder:
                      OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: const BorderSide(color: _teal, width: 2)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: 'बोलकर ऑर्डर करें · Order by voice',
              child: Material(
                color: _listening ? _rec : _peach,
                shape: const CircleBorder(),
                elevation: 4,
                shadowColor: _peach.withValues(alpha: .45),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _mic,
                  child: SizedBox(
                    width: 60,
                    height: 60,
                    child: Icon(_listening ? Icons.stop_rounded : Icons.mic_rounded, color: Colors.white, size: 30),
                  ),
                ),
              ),
            ),
          ]),
        ]),
      );
}

/// Machines are booked (prepaid) and sent later, even when not in stock.
bool isMachine(Map<String, dynamic> i) => '${i['category']}'.toLowerCase().startsWith('machine');

/// Shown in the shop: in stock (or on request), and all machines.
bool shopVisible(Map<String, dynamic> i) => i['in_stock'] == true || isMachine(i);

/// Check the order before sending (Hindi names, Box / Pkt steps).
class _ReviewPage extends StatefulWidget {
  final List<(Map<String, dynamic>, double)> lines;
  final int Function(Map<String, dynamic>) box;
  final (double, String)? Function(Map<String, dynamic>) pack;
  final String Function(Map<String, dynamic>) hi;
  final String Function(Map<String, dynamic>, double) label;
  final void Function(String id, double qty) onChange;
  const _ReviewPage(
      {required this.lines, required this.box, required this.pack, required this.hi, required this.label, required this.onChange});

  @override
  State<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_ReviewPage> {
  late final List<(Map<String, dynamic>, double)> _lines = [...widget.lines];
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  double get _total => _lines.where((l) => isMachine(l.$1)).fold(0, (t, l) => t + l.$2 * n(l.$1['rate']));
  bool get _hasBooking => _lines.any((l) => isMachine(l.$1));

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _change(int k, double q) {
    widget.onChange('${_lines[k].$1['id']}', q);
    setState(() {
      if (q <= 0) {
        _lines.removeAt(k);
      } else {
        _lines[k] = (_lines[k].$1, q);
      }
    });
  }

  /// order list for the WhatsApp group (store and outlet match it)
  String _shareText(dynamic no, dynamic bookNo, String sender, List<(Map<String, dynamic>, double)> lines, String note) =>
      orderShareText(
        orderNos: [if (no != null) '#$no', if (bookNo != null) 'booking #$bookNo'].join(' · '),
        store: Me.partyName,
        sender: sender,
        when: DateTime.now(),
        lines: [
          for (final l in lines) ('${l.$1['name']}'.trim() + (isMachine(l.$1) ? ' (booking)' : ''), widget.label(l.$1, l.$2)),
        ],
        note: note,
      );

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
      final more = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => _PlacedPage(
                orderNo: r?['order_no'],
                bookingNo: rb?['order_no'],
                bookingTotal: rb?['total'],
                share: (sender) => _shareText(r?['order_no'], rb?['order_no'], sender, [...normal, ...booked], note))),
      );
      if (mounted) Navigator.pop(context, more == false ? 'more' : 'orders');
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
      backgroundColor: _bg,
      appBar: AppBar(title: const Text('ऑर्डर चेक करें · Check order')),
      body: _lines.isEmpty
          ? const Center(child: Text('कुछ नहीं चुना · Nothing in the order'))
          : ListView(padding: const EdgeInsets.all(14), children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                child: Column(children: [
                  for (var k = 0; k < _lines.length; k++) _row(k),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      child: const Text('+ और सामान जोड़ें · Add more'),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
              const Text('स्टोर के लिए कुछ लिखना हो तो (ज़रूरी नहीं)',
                  style: TextStyle(fontSize: 12, color: _muted, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              TextField(
                controller: _note,
                maxLines: 2,
                style: const TextStyle(fontSize: 16),
                decoration: const InputDecoration(hintText: 'जैसे: मेयो सुबह 6 बजे की बस से भेजें'),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(color: _noteBg, borderRadius: BorderRadius.circular(14)),
                child: const Text('रात को ही ऑर्डर कर दें, ताकि सामान कल समय पर पैक होकर पहुँचे। इस ऑर्डर का बिल, आपके पास सामान पहुँचने के बाद ऐप में “मेरे बिल और खाता” में दिखेगा।',
                    style: TextStyle(color: _noteT, fontSize: 13.5, height: 1.45)),
              ),
              if (_hasBooking) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFEFEAFB), borderRadius: BorderRadius.circular(14)),
                  child: Text('मशीन की बुकिंग: ${rs(_total)} पहले जमा करें। पेमेंट के बाद स्टोर मशीन भेजेगा।\n'
                      'Machines are paid in advance; the store sends them after payment.',
                      style: const TextStyle(color: Color(0xFF5B3FA8))),
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600)),
                ),
              const SizedBox(height: 16),
              SizedBox(
                height: 56,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _place,
                  style: FilledButton.styleFrom(backgroundColor: _teal, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                  icon: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.send),
                  label: Text('ऑर्डर भेजें · Place order (${_lines.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
              ),
            ]),
    );
  }

  Widget _row(int k) {
    final i = _lines[k].$1;
    final q = _lines[k].$2;
    final b = widget.box(i);
    final pk = widget.pack(i);
    final step = pk != null ? pk.$1 : ((b > 1 && q % b == 0) ? b.toDouble() : 1.0);
    final hi = widget.hi(i);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: _line))),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: NetPhoto(url: i['image_url'] as String?, width: 40, height: 40, icon: Icons.fastfood_outlined),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${i['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (hi.isNotEmpty) Text(hi, style: const TextStyle(fontSize: 14, color: _ink2)),
            if (pk != null)
              Text('${qty(q)} ${i['unit']} · 1 ${pk.$2} = ${qty(pk.$1)} ${i['unit']}', style: const TextStyle(fontSize: 12, color: _muted))
            else if (step > 1)
              Text('${qty(q)} पैकेट · 1 बॉक्स में $b पैकेट', style: const TextStyle(fontSize: 12, color: _muted))
            else if (isMachine(i))
              const Text('Prepaid booking', style: TextStyle(fontSize: 12, color: _muted)),
          ]),
        ),
        IconButton(
          tooltip: 'Less',
          visualDensity: VisualDensity.compact,
          onPressed: _busy ? null : () => _change(k, q - step),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(pk != null ? '${qty(q / pk.$1)} ${pk.$2}' : (step > 1 ? '${qty(q / b)} Box' : '${qty(q)} ${i['unit']}'),
              textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        IconButton(
          tooltip: 'More',
          visualDensity: VisualDensity.compact,
          onPressed: _busy ? null : () => _change(k, q + step),
          icon: const Icon(Icons.add_circle, color: _teal),
        ),
      ]),
    );
  }
}

/// After sending: big animated tick and one simple Hindi line.
class _PlacedPage extends StatefulWidget {
  final dynamic orderNo, bookingNo, bookingTotal;
  final String Function(String sender)? share;
  const _PlacedPage({this.orderNo, this.bookingNo, this.bookingTotal, this.share});

  @override
  State<_PlacedPage> createState() => _PlacedPageState();
}

class _PlacedPageState extends State<_PlacedPage> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..forward();
  late final _sender = TextEditingController(text: Prefs.text('sender'));
  String? _shareErr;

  /// WhatsApp share of the order list (owner can switch it off in Outlets)
  bool _shareOn = true;
  bool get _showShare => widget.share != null && _shareOn;

  @override
  void initState() {
    super.initState();
    orderShareOn().then((v) {
      if (mounted && !v) setState(() => _shareOn = false);
    });
  }

  @override
  void dispose() {
    _a.dispose();
    _sender.dispose();
    super.dispose();
  }

  Future<void> _whatsapp() async {
    final name = _sender.text.trim();
    if (name.isEmpty) {
      setState(() => _shareErr = 'अपना नाम लिखें · Type your name');
      return;
    }
    setState(() => _shareErr = null);
    await Prefs.setText('sender', name);
    final e = await openWhatsApp(widget.share!(name));
    if (e != null && mounted) setState(() => _shareErr = e);
  }

  double _part(double from, double to, [Curve c = Curves.easeOutCubic]) =>
      c.transform(((_a.value - from) / (to - from)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final no = [if (widget.orderNo != null) '${widget.orderNo}', if (widget.bookingNo != null) 'बुकिंग ${widget.bookingNo}'].join(' · ');
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, true);
      },
      child: Scaffold(
        backgroundColor: _bg,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: AnimatedBuilder(
                  animation: _a,
                  builder: (context, _) {
                    final pop = _part(0, .45, Curves.elasticOut);
                    final tick = _part(.3, .7);
                    final text = _part(.6, 1);
                    return Column(children: [
                      Transform.scale(
                        scale: .3 + .7 * pop,
                        child: Container(
                          width: 130,
                          height: 130,
                          decoration: BoxDecoration(
                            color: _teal,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: _teal.withValues(alpha: .35 * pop), blurRadius: 30, spreadRadius: 6)],
                          ),
                          child: CustomPaint(painter: _TickPainter(tick)),
                        ),
                      ),
                      const SizedBox(height: 28),
                      Opacity(
                        opacity: text,
                        child: Transform.translate(
                          offset: Offset(0, 16 * (1 - text)),
                          child: Column(children: [
                            const Text('आपका ऑर्डर स्टोर तक पहुँच गया है',
                                textAlign: TextAlign.center, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, height: 1.3)),
                            const SizedBox(height: 10),
                            const Text('आगे की सूचना के लिए ऐप नोटिफिकेशन देखते रहें',
                                textAlign: TextAlign.center, style: TextStyle(fontSize: 17, color: _ink2, height: 1.4)),
                            if (no.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Text('ऑर्डर नंबर $no', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: _tealD)),
                            ],
                            if (widget.bookingNo != null) ...[
                              const SizedBox(height: 8),
                              Text('मशीन बुकिंग: ${rs(widget.bookingTotal)} जमा करें। पेमेंट के बाद मशीन भेजी जाएगी।',
                                  textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFF5B3FA8))),
                            ],
                            if (_showShare) ...[
                              const SizedBox(height: 24),
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                                child: Column(children: [
                                  const Text('स्टोर ग्रुप में लिस्ट भेजें, ताकि दोनों मिलान कर सकें',
                                      textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: _ink2)),
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: _sender,
                                    textCapitalization: TextCapitalization.words,
                                    decoration: InputDecoration(
                                      labelText: 'भेजने वाले का नाम · Sender name',
                                      errorText: _shareErr,
                                      prefixIcon: const Icon(Icons.person_outline),
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    height: 52,
                                    child: FilledButton.icon(
                                      onPressed: _whatsapp,
                                      icon: const Icon(Icons.share_rounded),
                                      label: const Text('WhatsApp पर भेजें · Share on WhatsApp',
                                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                                      style: FilledButton.styleFrom(
                                          backgroundColor: const Color(0xFF25D366),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                                    ),
                                  ),
                                ]),
                              ),
                            ],
                            const SizedBox(height: 30),
                            SizedBox(
                              width: double.infinity,
                              height: 56,
                              child: FilledButton(
                                onPressed: () => Navigator.pop(context, true),
                                style: FilledButton.styleFrom(
                                    backgroundColor: _btnD, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                                child: const Text('मेरा ऑर्डर देखें · See my order →',
                                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('और ऑर्डर करें · Order more'),
                            ),
                          ]),
                        ),
                      ),
                    ]);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// White tick drawn stroke by stroke (progress 0..1)
class _TickPainter extends CustomPainter {
  final double t;
  _TickPainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0) return;
    final w = size.width;
    final a = Offset(w * .28, w * .53), b = Offset(w * .44, w * .68), c = Offset(w * .73, w * .36);
    final path = Path()..moveTo(a.dx, a.dy);
    const split = .4; // first short stroke, then the long one
    if (t <= split) {
      final p = Offset.lerp(a, b, t / split)!;
      path.lineTo(p.dx, p.dy);
    } else {
      path.lineTo(b.dx, b.dy);
      final p = Offset.lerp(b, c, (t - split) / (1 - split))!;
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * .085
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.t != t;
}
