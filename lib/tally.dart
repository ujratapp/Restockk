import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

/// Talks to Tally Prime on this computer (or the store network) through its built-in
/// XML connection (F1 > Settings > Connectivity: "Both", port 9000).
class Tally {
  final String url;
  Tally(this.url);

  /// Last raw answer from Tally (shown on the test screen when something is not understood)
  String lastRaw = '';

  /// Sends one XML request, returns Tally's answer as text.
  /// Uses a plain connection and reads until Tally hangs up: Tally's own "size" header
  /// is often wrong, which makes normal web requests fail half way.
  Future<String> post(String body, {Duration timeout = const Duration(seconds: 40)}) async =>
      _decode(await postBytes(body, timeout: timeout));

  /// Same as [post], but returns Tally's answer as raw bytes (e.g. a PDF).
  Future<List<int>> postBytes(String body, {Duration timeout = const Duration(seconds: 40)}) async {
    final uri = Uri.parse(url.contains('://') ? url : 'http://$url');
    final host = uri.host.isEmpty ? 'localhost' : uri.host;
    final port = uri.hasPort ? uri.port : 9000;
    final payload = utf8.encode(body);
    Socket socket;
    try {
      socket = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
    } on SocketException {
      throw Exception('Tally is not reachable at $url. Is Tally open, and is its connection turned on '
          '(F1 > Settings > Connectivity > "Both", port 9000)?');
    }
    final bytes = <int>[];
    try {
      socket.add(ascii.encode('POST / HTTP/1.1\r\n'
          'Host: $host:$port\r\n'
          'Content-Type: text/xml; charset=utf-8\r\n'
          'Content-Length: ${payload.length}\r\n'
          'Connection: close\r\n\r\n'));
      socket.add(payload);
      await socket.flush();
      await for (final chunk in socket.timeout(timeout)) {
        bytes.addAll(chunk);
      }
    } on TimeoutException {
      if (bytes.isEmpty) throw Exception('Tally did not answer within ${timeout.inSeconds} seconds.');
    } finally {
      socket.destroy();
    }
    // cut off the reply's header lines (everything before the first empty line)
    var start = 0;
    for (var k = 0; k + 3 < bytes.length; k++) {
      if (bytes[k] == 13 && bytes[k + 1] == 10 && bytes[k + 2] == 13 && bytes[k + 3] == 10) {
        start = k + 4;
        break;
      }
    }
    final head = ascii.decode(bytes.sublist(0, start), allowInvalid: true).toLowerCase();
    var data = bytes.sublist(start);
    if (head.contains('transfer-encoding: chunked')) data = _unchunk(data);
    return data;
  }

  static List<int> _unchunk(List<int> b) {
    final out = <int>[];
    var i = 0;
    while (i < b.length) {
      var j = i;
      while (j + 1 < b.length && !(b[j] == 13 && b[j + 1] == 10)) {
        j++;
      }
      final size = int.tryParse(ascii.decode(b.sublist(i, j), allowInvalid: true).split(';').first.trim(), radix: 16) ?? 0;
      if (size == 0) break;
      final from = j + 2;
      final to = (from + size).clamp(0, b.length);
      out.addAll(b.sublist(from, to));
      i = to + 2;
    }
    return out;
  }

  /// Tally may answer in UTF-16 or UTF-8.
  static String _decode(List<int> b) {
    if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
      final u = <int>[];
      for (var i = 2; i + 1 < b.length; i += 2) {
        u.add(b[i] | (b[i + 1] << 8));
      }
      return String.fromCharCodes(u);
    }
    if (b.length >= 2 && b[1] == 0 && b[0] != 0) {
      final u = <int>[];
      for (var i = 0; i + 1 < b.length; i += 2) {
        u.add(b[i] | (b[i + 1] << 8));
      }
      return String.fromCharCodes(u);
    }
    var s = utf8.decode(b, allowMalformed: true);
    if (s.startsWith('﻿')) s = s.substring(1);
    return s;
  }

  static String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  /// Tally sometimes puts characters into its XML that XML does not allow; clean them.
  static XmlDocument parse(String s) {
    final clean = s
        .replaceAll(RegExp(r'&#([0-8]|1[124-9]|2[0-9]|3[01]);'), ' ')
        .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), ' ');
    return XmlDocument.parse(clean);
  }

  /// A Tally "collection" (list) export with our own field list.
  Future<XmlDocument> collection({
    required String type,
    required List<String> fetch,
    String? company,
    String? childOf,
    bool belongsTo = false,
    String? filterFormula,
    Map<String, String> vars = const {},
    Duration timeout = const Duration(seconds: 40),
  }) async {
    final body = '''<ENVELOPE>
<HEADER><VERSION>1</VERSION><TALLYREQUEST>Export</TALLYREQUEST><TYPE>Collection</TYPE><ID>WSList</ID></HEADER>
<BODY><DESC>
<STATICVARIABLES>
<SVEXPORTFORMAT>\$\$SysName:XML</SVEXPORTFORMAT>
${company == null ? '' : '<SVCURRENTCOMPANY>${esc(company)}</SVCURRENTCOMPANY>'}
${vars.entries.map((e) => e.key.endsWith('DATE') ? '<${e.key} TYPE="Date">${esc(e.value)}</${e.key}>' : '<${e.key}>${esc(e.value)}</${e.key}>').join()}
</STATICVARIABLES>
<TDL><TDLMESSAGE>
<COLLECTION NAME="WSList" ISMODIFY="No">
<TYPE>$type</TYPE>
${childOf == null ? '' : '<CHILDOF>$childOf</CHILDOF>'}
${belongsTo ? '<BELONGSTO>Yes</BELONGSTO>' : ''}
<FETCH>${fetch.join(', ')}</FETCH>
${filterFormula == null ? '' : '<FILTERS>WSFilter</FILTERS>'}
</COLLECTION>
${filterFormula == null ? '' : '<SYSTEM TYPE="Formulae" NAME="WSFilter">${filterFormula.replaceAll('<', '&lt;').replaceAll('>', '&gt;')}</SYSTEM>'}
</TDLMESSAGE></TDL>
</DESC></BODY></ENVELOPE>''';
    final text = await post(body, timeout: timeout);
    lastRaw = text;
    if (text.contains('<LINEERROR>')) {
      final m = RegExp(r'<LINEERROR>(.*?)</LINEERROR>', dotAll: true).firstMatch(text);
      throw Exception('Tally said: ${m?.group(1)?.trim() ?? text}');
    }
    return parse(text);
  }

  // ===================== WRITING (Stage 3) =====================

  /// Sends one voucher to [company]. Returns what Tally did.
  Future<TallyImport> importVoucher(String company, String voucherXml, {String id = 'Vouchers'}) async {
    final body = '''<ENVELOPE>
<HEADER><VERSION>1</VERSION><TALLYREQUEST>Import</TALLYREQUEST><TYPE>Data</TYPE><ID>$id</ID></HEADER>
<BODY><DESC><STATICVARIABLES><SVCURRENTCOMPANY>${esc(company)}</SVCURRENTCOMPANY></STATICVARIABLES></DESC>
<DATA><TALLYMESSAGE xmlns:UDF="TallyUDF">
$voucherXml
</TALLYMESSAGE></DATA></BODY></ENVELOPE>''';
    final text = await post(body);
    lastRaw = text;
    int n(String tag) => int.tryParse(RegExp('<$tag>\\s*(-?\\d+)\\s*</$tag>').firstMatch(text)?.group(1) ?? '') ?? 0;
    final errs = [
      for (final m in RegExp(r'<LINEERROR>(.*?)</LINEERROR>', dotAll: true).allMatches(text))
        m.group(1)!.trim().replaceAll('&apos;', "'").replaceAll('&quot;', '"').replaceAll('&amp;', '&')
            .replaceAll('&lt;', '<').replaceAll('&gt;', '>'),
    ];
    return TallyImport(
      created: n('CREATED'),
      altered: n('ALTERED'),
      deleted: n('DELETED'),
      errors: n('ERRORS') + errs.length,
      lastId: RegExp(r'<LASTVCHID>\s*(\d+)\s*</LASTVCHID>').firstMatch(text)?.group(1),
      message: errs.isEmpty ? (text.contains('<RESPONSE>') || text.contains('<CREATED>') ? null : text.trim()) : errs.join(' / '),
    );
  }

  /// Bill number Tally gave to the voucher with this remote id (on that date).
  Future<String?> voucherNumber(String company, String remoteId, String yyyymmdd, {String? masterId}) async {
    final d = yyyymmdd; // Tally reads 20261125 as a date
    // all vouchers of that day; pick ours by Tally's id (MasterID) or our remote id
    final doc = await collection(
      type: 'Voucher',
      company: company,
      fetch: ['VoucherNumber', 'RemoteID', 'MasterID', 'Reference'],
      vars: {'SVFROMDATE': d, 'SVTODATE': d},
    );
    for (final v in doc.findAllElements('VOUCHER')) {
      String f(String tag) => (v.getElement(tag)?.innerText ?? v.getAttribute(tag) ?? '').trim();
      final mine = (masterId != null && f('MASTERID') == masterId) ||
          f('REMOTEID') == remoteId || v.getAttribute('REMOTEID') == remoteId;
      final no = f('VOUCHERNUMBER');
      if (mine && no.isNotEmpty) return no;
    }
    return null;
  }

  /// Companies open in Tally right now
  Future<List<String>> companies() async {
    final doc = await collection(type: 'Company', fetch: ['Name']);
    final names = <String>{};
    for (final c in doc.descendants.whereType<XmlElement>()) {
      if (c.name.local.toUpperCase() != 'COMPANY') continue;
      final n = (c.getAttribute('NAME') ?? c.getElement('NAME')?.innerText ?? '').trim();
      if (n.isNotEmpty) names.add(n);
    }
    return names.toList();
  }

  /// Stock items: name, unit, closing stock, latest selling rate (standard price list)
  Future<List<TallyItem>> stockItems(String company) async {
    final doc = await collection(
      type: 'StockItem',
      company: company,
      fetch: ['Name', 'GUID', 'Parent', 'BaseUnits', 'AdditionalUnits', 'Conversion', 'Denominator', 'ClosingBalance', 'StandardPriceList', 'FullPriceList'],
      timeout: const Duration(seconds: 150), // a big real company can take long to work out closing stock
    );
    final out = <TallyItem>[];
    for (final e in doc.findAllElements('STOCKITEM')) {
      final name = (e.getAttribute('NAME') ?? e.getElement('NAME')?.innerText ?? '').trim();
      if (name.isEmpty) continue;
      // latest standard selling price
      double rate = 0;
      DateTime? latest;
      for (final p in e.findAllElements('STANDARDPRICELIST.LIST')) {
        final d = parseDate(p.getElement('DATE')?.innerText ?? '');
        final r = number(p.getElement('RATE')?.innerText ?? '');
        if (r != 0 && (latest == null || (d != null && d.isAfter(latest)))) {
          rate = r;
          latest = d ?? latest;
        }
      }
      // price list rate for each price level (Common, Indore...): latest date, first quantity slab
      final levels = <String, double>{};
      final levelDate = <String, DateTime>{};
      for (final fp in e.findAllElements('FULLPRICELIST.LIST')) {
        final level = fp.getElement('PRICELEVEL')?.innerText.trim() ?? '';
        if (level.isEmpty) continue;
        final d = parseDate(fp.getElement('DATE')?.innerText ?? '') ?? DateTime(1900);
        double r = 0;
        for (final slab in fp.findAllElements('PRICELEVELLIST.LIST')) {
          r = number(slab.getElement('RATE')?.innerText ?? '');
          if (r != 0) break;
        }
        if (r == 0) continue;
        if (!levelDate.containsKey(level) || !d.isBefore(levelDate[level]!)) {
          levels[level] = r;
          levelDate[level] = d;
        }
      }
      // alternate unit "Box" (e.g. 1 Box = 12 Pkt): how many base units are in one box
      int box = 0;
      final alt = (e.getElement('ADDITIONALUNITS')?.innerText ?? '').trim().toLowerCase();
      if (alt.contains('box')) {
        final den = number(e.getElement('DENOMINATOR')?.innerText ?? '').abs();
        final conv = number(e.getElement('CONVERSION')?.innerText ?? '').abs();
        if (den > 0 && conv > 0) {
          final q = den >= conv ? den / conv : conv / den;
          if (q > 1 && q == q.roundToDouble()) box = q.round();
        }
      }
      out.add(TallyItem(
        guid: (e.getElement('GUID')?.innerText ?? '').trim(),
        box: box,
        levels: levels,
        name: name,
        group: e.getElement('PARENT')?.innerText.trim() ?? '',
        unit: e.getElement('BASEUNITS')?.innerText.trim() ?? '',
        stock: number(e.getElement('CLOSINGBALANCE')?.innerText ?? ''),
        rate: rate,
      ));
    }
    return out;
  }

  /// Party (Sundry Debtors) ledgers with closing balance. + = party owes us.
  Future<List<TallyLedger>> debtors(String company) async {
    final doc = await collection(
      type: 'Ledger',
      company: company,
      childOf: r'$$GroupSundryDebtors',
      belongsTo: true,
      fetch: ['Name', 'Parent', 'ClosingBalance', 'PriceLevel'],
      timeout: const Duration(seconds: 150), // closing balances of a big real company take time
    );
    return [
      for (final e in doc.findAllElements('LEDGER'))
        TallyLedger(
          name: (e.getAttribute('NAME') ?? '').trim(),
          group: e.getElement('PARENT')?.innerText.trim() ?? '',
          priceLevel: e.getElement('PRICELEVEL')?.innerText.trim() ?? '',
          // Tally writes debit balances as negative numbers
          balance: -number(e.getElement('CLOSINGBALANCE')?.innerText ?? ''),
        ),
    ].where((l) => l.name.isNotEmpty).toList();
  }

  /// Suppliers (Sundry Creditors) with what we owe them: credit balance = positive.
  Future<List<TallyLedger>> creditors(String company) async {
    final doc = await collection(
      type: 'Ledger',
      company: company,
      childOf: r'$$GroupSundryCreditors',
      belongsTo: true,
      fetch: ['Name', 'Parent', 'ClosingBalance'],
      timeout: const Duration(seconds: 150),
    );
    return [
      for (final e in doc.findAllElements('LEDGER'))
        TallyLedger(
          name: (e.getAttribute('NAME') ?? '').trim(),
          group: e.getElement('PARENT')?.innerText.trim() ?? '',
          // Tally writes credit balances as positive numbers: what we owe the supplier
          balance: number(e.getElement('CLOSINGBALANCE')?.innerText ?? ''),
        ),
    ].where((l) => l.name.isNotEmpty).toList();
  }

  /// Bills and receipts of the outlets (vouchers that have a party), between two dates.
  /// debit = the outlet owes more (invoice), credit = paid / credit note.
  /// [parties]: only these party ledgers (e.g. the outlets on TEST bills); null = all.
  /// [withItems]: false = ledger only (date, type, number, amount): much lighter for Tally.
  Future<List<Map<String, dynamic>>> vouchers(String company, DateTime from, DateTime to,
      {List<String>? parties, bool withItems = true}) async {
    final only = (parties == null || parties.isEmpty)
        ? ''
        : ' AND (${parties.map((p) => '\$PartyLedgerName = "${esc(p.replaceAll('"', ''))}"').join(' OR ')})';
    String ymd(DateTime x) =>
        '${x.year}${x.month.toString().padLeft(2, '0')}${x.day.toString().padLeft(2, '0')}';
    final doc = await collection(
      type: 'Voucher',
      company: company,
      // keep it light: only what the outlet ledger needs, only the dates asked for
      fetch: [
        'Date', 'VoucherTypeName', 'VoucherNumber', 'PartyLedgerName', 'Narration', 'GUID', 'Reference',
        'IsCancelled', 'IsOptional', 'AllLedgerEntries',
        if (withItems) 'AllInventoryEntries',
      ],
      filterFormula: r'NOT $$IsEmpty:$PartyLedgerName AND $Date >= ##SVFromDate AND $Date <= ##SVToDate' + only,
      vars: {'SVFROMDATE': ymd(from), 'SVTODATE': ymd(to)},
      timeout: const Duration(seconds: 150),
    );
    String tx(XmlElement e, String tag) => e.getElement(tag)?.innerText.trim() ?? '';
    final out = <Map<String, dynamic>>[];
    for (final v in doc.findAllElements('VOUCHER')) {
      if (tx(v, 'ISCANCELLED') == 'Yes' || tx(v, 'ISOPTIONAL') == 'Yes') continue;
      final party = tx(v, 'PARTYLEDGERNAME');
      final guid = tx(v, 'GUID');
      final date = tx(v, 'DATE');
      if (party.isEmpty || guid.isEmpty || date.length != 8) continue;
      // only the dates asked for (in case Tally sends more)
      final d = DateTime.tryParse('${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)}');
      if (d == null || d.isBefore(DateTime(from.year, from.month, from.day)) || d.isAfter(DateTime(to.year, to.month, to.day))) {
        continue;
      }
      // the party's own line decides debit / credit (Tally: negative = debit)
      double? amt;
      for (final le in v.descendantElements.where((x) => x.name.local.endsWith('LEDGERENTRIES.LIST'))) {
        if (tx(le, 'LEDGERNAME').toLowerCase() == party.toLowerCase()) {
          amt = number(tx(le, 'AMOUNT'));
          break;
        }
      }
      if (amt == null || amt == 0) continue;
      // invoice lines
      var inv = v.findElements('ALLINVENTORYENTRIES.LIST').toList();
      if (inv.isEmpty) inv = v.findElements('INVENTORYENTRIES.LIST').toList();
      final items = <Map<String, dynamic>>[];
      for (final i in inv) {
        final q = tx(i, 'BILLEDQTY').isNotEmpty ? tx(i, 'BILLEDQTY') : tx(i, 'ACTUALQTY');
        final qm = RegExp(r'(-?[\d.,]+)\s*(.*)').firstMatch(q.trim());
        items.add({
          'name': tx(i, 'STOCKITEMNAME'),
          'qty': number(qm?.group(1) ?? '').abs(),
          'unit': (qm?.group(2) ?? '').trim(),
          'rate': number(tx(i, 'RATE').split('/').first).abs(),
          'amount': number(tx(i, 'AMOUNT')).abs(),
        });
      }
      // other ledger lines on an item bill (e.g. "Transportation Charges"), as on Tally's invoice print
      if (items.isNotEmpty) {
        final salesLedgers = {
          for (final i in inv)
            for (final a in i.findElements('ACCOUNTINGALLOCATIONS.LIST')) tx(a, 'LEDGERNAME').toLowerCase()
        };
        for (final le in [...v.findElements('ALLLEDGERENTRIES.LIST'), ...v.findElements('LEDGERENTRIES.LIST')]) {
          final name = tx(le, 'LEDGERNAME');
          if (name.isEmpty || name.toLowerCase() == party.toLowerCase()) continue;
          if (salesLedgers.contains(name.toLowerCase())) continue;
          final a = number(tx(le, 'AMOUNT')); // Tally: credit (added to the bill) is positive
          if (a == 0) continue;
          // the sales ledger itself (when Tally lists it here too) is not a charge
          final goodsTotal = items.where((x) => x['charge'] != true).fold<double>(0, (t, x) => t + (x['amount'] as num));
          if ((a.abs() - goodsTotal).abs() < 0.5 || name.toLowerCase().contains('sale')) continue;
          items.add({'name': name, 'amount': a, 'charge': true});
        }
      }
      // "Particulars" as in Tally's ledger print: the other ledger of the voucher (Sales Account, Bank A/c...)
      var particulars = '';
      for (final i in inv) {
        for (final a in i.findElements('ACCOUNTINGALLOCATIONS.LIST')) {
          if (particulars.isEmpty) particulars = tx(a, 'LEDGERNAME');
        }
      }
      if (particulars.isEmpty) {
        // accounting vouchers (receipts...): the biggest other ledger, only when the other ledgers balance the party
        final others = [
          for (final le in [...v.findElements('ALLLEDGERENTRIES.LIST'), ...v.findElements('LEDGERENTRIES.LIST')])
            if (tx(le, 'LEDGERNAME').isNotEmpty && tx(le, 'LEDGERNAME').toLowerCase() != party.toLowerCase())
              (tx(le, 'LEDGERNAME'), number(tx(le, 'AMOUNT')))
        ];
        final sum = others.fold<double>(0, (t, o) => t + o.$2);
        if (others.isNotEmpty && (sum + amt).abs() < 0.5) {
          others.sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));
          particulars = others.first.$1;
        }
      }
      out.add({
        'guid': guid,
        'particulars': particulars,
        'type': tx(v, 'VOUCHERTYPENAME'),
        'no': tx(v, 'VOUCHERNUMBER'),
        'date': '${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)}',
        'party': party,
        'debit': amt < 0 ? -amt : 0,
        'credit': amt > 0 ? amt : 0,
        'narration': tx(v, 'NARRATION'),
        'reference': tx(v, 'REFERENCE'),
        if (items.isNotEmpty) 'items': items,
      });
    }
    return out;
  }

  /// Ledgers under a group (e.g. Sales Accounts)
  Future<List<String>> ledgersUnder(String company, String groupFormula) async {
    final doc = await collection(
      type: 'Ledger',
      company: company,
      childOf: groupFormula,
      belongsTo: true,
      fetch: ['Name'],
    );
    return [for (final e in doc.findAllElements('LEDGER')) (e.getAttribute('NAME') ?? '').trim()]
        .where((n) => n.isNotEmpty)
        .toList();
  }

  /// Voucher types with their main type (Sales, Purchase, Receipt...)
  Future<List<(String, String)>> voucherTypes(String company) async {
    final doc = await collection(type: 'VoucherType', company: company, fetch: ['Name', 'Parent']);
    return [
      for (final e in doc.findAllElements('VOUCHERTYPE'))
        ((e.getAttribute('NAME') ?? '').trim(), e.getElement('PARENT')?.innerText.trim() ?? ''),
    ].where((v) => v.$1.isNotEmpty).toList();
  }

  /// Batches of one stock item that still have stock (oldest first). Empty = not batch-wise / unknown.
  Future<List<({String name, String godown, double qty})>> batches(String company, String item) async {
    for (final type in ['Batch : StockItem', 'Batch']) {
      try {
        final doc = await collection(
          type: type,
          company: company,
          childOf: esc(item),
          fetch: ['Name', 'BatchName', 'GodownName', 'ClosingBalance', 'MfdOn'],
          timeout: const Duration(seconds: 20),
        );
        final out = <({String name, String godown, double qty, String mfd})>[];
        for (final e in doc.findAllElements('BATCH')) {
          final name = (e.getAttribute('NAME') ?? e.getElement('BATCHNAME')?.innerText ?? '').trim();
          final qty = number(e.getElement('CLOSINGBALANCE')?.innerText ?? '');
          if (name.isEmpty || qty <= 0) continue;
          out.add((
            name: name,
            godown: (e.getElement('GODOWNNAME')?.innerText ?? '').trim(),
            qty: qty,
            mfd: (e.getElement('MFDON')?.innerText ?? '').trim(),
          ));
        }
        if (out.isEmpty) continue;
        // oldest first; "Primary Batch" last
        out.sort((a, b) {
          final pa = a.name.toLowerCase() == 'primary batch', pb = b.name.toLowerCase() == 'primary batch';
          if (pa != pb) return pa ? 1 : -1;
          final c = a.mfd.compareTo(b.mfd);
          return c != 0 ? c : a.name.compareTo(b.name);
        });
        return [for (final b in out) (name: b.name, godown: b.godown, qty: b.qty)];
      } catch (_) {}
    }
    return [];
  }

  /// Godowns (stock locations)
  Future<List<String>> godowns(String company) async {
    final doc = await collection(type: 'Godown', company: company, fetch: ['Name']);
    return [for (final e in doc.findAllElements('GODOWN')) (e.getAttribute('NAME') ?? '').trim()]
        .where((n) => n.isNotEmpty)
        .toList();
  }

  /// "12.50 Kg", "-1,250.00", "250.00/Kg" -> number
  static double number(String s) {
    final m = RegExp(r'-?[\d,]*\.?\d+').firstMatch(s.replaceAll(' ', ''));
    if (m == null) return 0;
    return double.tryParse(m.group(0)!.replaceAll(',', '')) ?? 0;
  }

  /// Tally dates: 20261125
  static DateTime? parseDate(String s) {
    final t = s.trim();
    if (t.length != 8) return null;
    return DateTime.tryParse('${t.substring(0, 4)}-${t.substring(4, 6)}-${t.substring(6, 8)}');
  }
}

class TallyItem {
  final String name, group, unit;
  final String guid; // Tally's own id: stays the same when the accountant renames the item
  final double stock, rate;
  final Map<String, double> levels; // price level -> rate
  final int box; // base units in one Box (alternate unit in Tally), 0 = none
  TallyItem({
    this.guid = '',
    this.box = 0,
    required this.name,
    required this.group,
    required this.unit,
    required this.stock,
    required this.rate,
    this.levels = const {},
  });
}

class TallyLedger {
  final String name, group, priceLevel;
  final double balance;
  TallyLedger({required this.name, required this.group, required this.balance, this.priceLevel = ''});
}

class TallyImport {
  final int created, altered, deleted, errors;
  final String? lastId;
  final String? message;
  TallyImport({this.created = 0, this.altered = 0, this.deleted = 0, this.errors = 0, this.lastId, this.message});
  bool get ok => errors == 0 && (created + altered + deleted) > 0;
}
