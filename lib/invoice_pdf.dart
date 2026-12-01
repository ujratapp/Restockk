import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'config.dart';

/// The bill PDF in the SAME layout as the firm's Tally invoice print.
/// All figures come from the bill as read from Tally (number, date, items, charges, total).
///
/// [firm]: firms row (name, tally_company, print_name, print_address, print_show_hsn)
/// [bill]: party_entries row (vch_no, vch_date, debit, items)
/// [partyName]: the outlet's ledger name in Tally;  [partyState]: e.g. "Gujarat" (may be empty)
Future<Uint8List> tallyInvoicePdf({
  required Map<String, dynamic> firm,
  required Map<String, dynamic> bill,
  required String partyName,
  String partyState = '',
}) async {
  final reg = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-Regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-Bold.ttf'));
  final boldIt = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-BoldItalic.ttf'));
  final it = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-Italic.ttf'));
  final rupee = pw.Font.ttf(await rootBundle.load('assets/fonts/DejaVuSans.ttf')); // has the ₹ sign

  pw.TextStyle st(double size, {bool b = false, bool i = false}) => pw.TextStyle(
        font: b && i ? boldIt : (b ? bold : (i ? it : reg)),
        fontSize: size,
        fontFallback: [rupee],
      );

  final firmName = '${(firm['print_name'] ?? '').toString().trim().isNotEmpty ? firm['print_name'] : (firm['tally_company'] ?? firm['name'] ?? '')}';
  final address = '${firm['print_address'] ?? ''}'.trim();
  final hsn = firm['print_show_hsn'] == true;
  final all = List<Map<String, dynamic>>.from((bill['items'] as List?) ?? []);
  final goods = [for (final x in all) if (x['charge'] != true) x];
  final charges = [for (final x in all) if (x['charge'] == true) x];
  final subTotal = goods.fold<double>(0, (t, x) => t + n(x['amount']));
  final total = n(bill['debit']);
  final units = {for (final x in goods) '${x['unit'] ?? ''}'.trim()};
  final totalQty = units.length == 1 && units.first.isNotEmpty
      ? '${qty(goods.fold<double>(0, (t, x) => t + n(x['qty'])))} ${units.first}'
      : '';
  final dated = DateFormat('d-MMM-yy').format(DateTime.parse('${bill['vch_date']}'));
  final m2 = NumberFormat('#,##,##0.00', 'en_IN');
  final stateLine = partyState.trim().isEmpty ? '' : '${partyState.trim()}, Code : ${gstStateCode(partyState)}';

  const line = PdfColors.black;
  const thin = pw.BorderSide(color: line, width: 0.6);

  pw.Widget cell(String label, String value, {bool right = false, bool bottom = true}) => pw.Container(
        height: 25,
        padding: const pw.EdgeInsets.fromLTRB(3, 2, 3, 1),
        decoration: pw.BoxDecoration(
            border: pw.Border(left: thin, bottom: bottom ? thin : pw.BorderSide.none)),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(label, style: st(7)),
          if (value.isNotEmpty) pw.Text(value, style: st(8, b: true)),
        ]),
      );

  pw.Widget partyBlock(String title) => pw.Container(
        width: double.infinity,
        padding: const pw.EdgeInsets.fromLTRB(3, 2, 3, 3),
        decoration: const pw.BoxDecoration(border: pw.Border(top: thin)),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(title, style: st(7)),
          pw.Text(partyName, style: st(8.5, b: true)),
          if (hsn && stateLine.isNotEmpty) pw.Text('State Name    : $stateLine', style: st(7.5)),
        ]),
      );

  // ---- header box: seller + parties on the left, invoice details on the right
  final header = pw.Container(
    decoration: const pw.BoxDecoration(border: pw.Border(left: thin, right: thin, top: thin)),
    child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Expanded(
        flex: 1,
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(3, 3, 3, 3),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(firmName, style: st(9, b: true)),
              for (final a in address.split('\n'))
                if (a.trim().isNotEmpty) pw.Text(a.trim(), style: st(7.5)),
            ]),
          ),
          partyBlock('Consignee (Ship to)'),
          partyBlock('Buyer (Bill to)'),
        ]),
      ),
      pw.Expanded(
        flex: 1,
        child: pw.Column(children: [
          pw.Row(children: [
            pw.Expanded(child: cell('Invoice No.', '${bill['vch_no'] ?? ''}')),
            pw.Expanded(child: cell('Dated', dated)),
          ]),
          pw.Row(children: [
            pw.Expanded(child: cell('Delivery Note', '')),
            pw.Expanded(child: cell('Mode/Terms of Payment', '')),
          ]),
          pw.Row(children: [
            pw.Expanded(child: cell('Reference No. & Date.', '')),
            pw.Expanded(child: cell('Other References', '')),
          ]),
          pw.Row(children: [
            pw.Expanded(child: cell("Buyer's Order No.", '')),
            pw.Expanded(child: cell('Dated', '')),
          ]),
          pw.Row(children: [
            pw.Expanded(child: cell('Dispatch Doc No.', '')),
            pw.Expanded(child: cell('Delivery Note Date', '')),
          ]),
          pw.Row(children: [
            pw.Expanded(child: cell('Dispatched through', '', bottom: false)),
            pw.Expanded(child: cell('Destination', '', bottom: false)),
          ]),
        ]),
      ),
    ]),
  );

  // ---- items table
  final widths = <int, pw.TableColumnWidth>{
    0: const pw.FlexColumnWidth(),
    if (hsn) 1: const pw.FixedColumnWidth(48),
  };
  final off = hsn ? 1 : 0;
  widths[1 + off] = const pw.FixedColumnWidth(56);
  widths[2 + off] = const pw.FixedColumnWidth(52);
  widths[3 + off] = const pw.FixedColumnWidth(24);
  widths[4 + off] = const pw.FixedColumnWidth(76);

  pw.Widget c(String t, {pw.TextAlign a = pw.TextAlign.left, bool b = false, bool i = false, double size = 8}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 1.5),
        child: pw.Text(t, textAlign: a, style: st(size, b: b, i: i)),
      );
  List<pw.Widget> row(String d, String q, String r, String per, String amt,
          {bool bd = true, bool ba = true, bool italicDesc = false, pw.TextAlign da = pw.TextAlign.left}) =>
      [
        c(d, b: bd, i: italicDesc, a: da),
        if (hsn) c(''),
        c(q, a: pw.TextAlign.right, b: true),
        c(r, a: pw.TextAlign.right),
        c(per, a: pw.TextAlign.center),
        c(amt, a: pw.TextAlign.right, b: ba),
      ];

  final lines = <pw.TableRow>[
    pw.TableRow(
      decoration: const pw.BoxDecoration(border: pw.Border(bottom: thin)),
      children: [
        c('Description of Goods', a: pw.TextAlign.center, size: 7.5),
        if (hsn) c('HSN/SAC', a: pw.TextAlign.center, size: 7.5),
        c('Quantity', a: pw.TextAlign.center, size: 7.5),
        c('Rate', a: pw.TextAlign.center, size: 7.5),
        c('per', a: pw.TextAlign.center, size: 7.5),
        c('Amount', a: pw.TextAlign.center, size: 7.5),
      ],
    ),
    pw.TableRow(children: [for (var k = 0; k < 5 + off; k++) pw.SizedBox(height: 6)]),
    for (final x in goods)
      pw.TableRow(
        children: row(
          '${x['name'] ?? ''}',
          '${qty(x['qty'])} ${x['unit'] ?? ''}'.trim(),
          n(x['rate']) == 0 ? '' : m2.format(n(x['rate'])),
          '${x['unit'] ?? ''}',
          m2.format(n(x['amount'])),
        ),
      ),
    if (charges.isNotEmpty) ...[
      pw.TableRow(children: [
        for (var k = 0; k < 4 + off; k++) pw.SizedBox(),
        pw.Container(
          margin: const pw.EdgeInsets.only(top: 2),
          decoration: const pw.BoxDecoration(border: pw.Border(top: thin)),
          child: c(m2.format(subTotal), a: pw.TextAlign.right),
        ),
      ]),
      for (final x in charges)
        pw.TableRow(
          children: row('${x['name'] ?? ''}', '', '', '', m2.format(n(x['amount'])),
              italicDesc: true, da: pw.TextAlign.right),
        ),
    ],
  ];
  final used = goods.length + charges.length * 1.0 + (charges.isNotEmpty ? 1 : 0);
  final filler = (330 - used * 13).clamp(0, 330).toDouble();
  if (filler > 0) {
    lines.add(pw.TableRow(children: [for (var k = 0; k < 5 + off; k++) pw.SizedBox(height: filler)]));
  }
  lines.add(pw.TableRow(
    decoration: const pw.BoxDecoration(border: pw.Border(top: thin, bottom: thin)),
    children: [
      c('Total', a: pw.TextAlign.right),
      if (hsn) c(''),
      c(totalQty, a: pw.TextAlign.right, b: true),
      c(''),
      c(''),
      c('₹ ${m2.format(total)}', a: pw.TextAlign.right, b: true, size: 9.5),
    ],
  ));

  final table = pw.Table(
    columnWidths: widths,
    border: const pw.TableBorder(left: thin, right: thin, top: thin, verticalInside: thin),
    children: lines,
  );

  // ---- amount in words, declaration, signatory
  final footer = pw.Container(
    decoration: const pw.BoxDecoration(border: pw.Border(left: thin, right: thin, bottom: thin)),
    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Padding(
        padding: const pw.EdgeInsets.fromLTRB(3, 2, 3, 0),
        child: pw.Row(children: [
          pw.Expanded(child: pw.Text('Amount Chargeable (in words)', style: st(7))),
          pw.Text('E. & O.E', style: st(7.5, i: true)),
        ]),
      ),
      pw.Padding(
        padding: const pw.EdgeInsets.fromLTRB(3, 2, 3, 8),
        child: pw.SizedBox(width: 230, child: pw.Text(amountInWords(total), style: st(8, b: true))),
      ),
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
        pw.Expanded(
          child: pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(3, 0, 3, 3),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('Declaration', style: st(7).copyWith(decoration: pw.TextDecoration.underline)),
              pw.Text(
                  'We declare that this invoice shows the actual price of the goods described and that all particulars are true and correct.',
                  style: st(7.5)),
            ]),
          ),
        ),
        pw.Expanded(
          child: pw.Container(
            height: 42,
            padding: const pw.EdgeInsets.all(3),
            decoration: const pw.BoxDecoration(border: pw.Border(left: thin, top: thin)),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('for $firmName', style: st(7.5, b: true)),
              pw.Spacer(),
              pw.Text('Authorised Signatory', style: st(7)),
            ]),
          ),
        ),
      ]),
    ]),
  );

  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(36, 22, 36, 22),
    build: (_) => [
      pw.Center(child: pw.Text('INVOICE', style: st(11, b: true))),
      pw.SizedBox(height: 2),
      header,
      table,
      footer,
      pw.SizedBox(height: 6),
      pw.Center(child: pw.Text('This is a Computer Generated Invoice', style: st(7.5))),
    ],
  ));
  return doc.save();
}

/// "INR One Thousand Two Hundred Eighty Four Only" (Indian system, like Tally)
String amountInWords(double v) {
  const ones = [
    '', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten', 'Eleven', 'Twelve',
    'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen', 'Seventeen', 'Eighteen', 'Nineteen'
  ];
  const tens = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety'];
  String two(int n) => n < 20 ? ones[n] : '${tens[n ~/ 10]}${n % 10 > 0 ? ' ${ones[n % 10]}' : ''}';
  String three(int n) {
    final h = n ~/ 100, r = n % 100;
    return [if (h > 0) '${ones[h]} Hundred', if (r > 0) two(r)].join(' ');
  }

  String words(int n) {
    if (n == 0) return 'Zero';
    final parts = <String>[];
    final crore = n ~/ 10000000;
    n %= 10000000;
    final lakh = n ~/ 100000;
    n %= 100000;
    final thousand = n ~/ 1000;
    n %= 1000;
    if (crore > 0) parts.add('${words(crore)} Crore');
    if (lakh > 0) parts.add('${two(lakh)} Lakh');
    if (thousand > 0) parts.add('${two(thousand)} Thousand');
    if (n > 0) parts.add(three(n));
    return parts.join(' ');
  }

  final rupees = v.abs().floor();
  final paise = ((v.abs() - rupees) * 100).round();
  return 'INR ${words(rupees)}${paise > 0 ? ' and ${two(paise)} paise' : ''} Only';
}

/// GST state code (e.g. Gujarat -> 24), as printed by Tally
String gstStateCode(String state) {
  const codes = {
    'jammu and kashmir': '01', 'himachal pradesh': '02', 'punjab': '03', 'chandigarh': '04',
    'uttarakhand': '05', 'haryana': '06', 'delhi': '07', 'rajasthan': '08', 'uttar pradesh': '09',
    'bihar': '10', 'sikkim': '11', 'arunachal pradesh': '12', 'nagaland': '13', 'manipur': '14',
    'mizoram': '15', 'tripura': '16', 'meghalaya': '17', 'assam': '18', 'west bengal': '19',
    'jharkhand': '20', 'odisha': '21', 'chhattisgarh': '22', 'madhya pradesh': '23', 'gujarat': '24',
    'dadra and nagar haveli and daman and diu': '26', 'maharashtra': '27', 'karnataka': '29', 'goa': '30',
    'lakshadweep': '31', 'kerala': '32', 'tamil nadu': '33', 'puducherry': '34',
    'andaman and nicobar islands': '35', 'telangana': '36', 'andhra pradesh': '37', 'ladakh': '38',
  };
  return codes[state.trim().toLowerCase()] ?? '';
}

/// The account statement in the same layout as Tally's "Ledger Account" print, one page (or more) per firm.
/// [sections]: for each firm: {'firm': firms row, 'closing': amount due now (+ = Dr), 'entries': [party_entries rows]}
Future<Uint8List> tallyLedgerPdf({
  required List<Map<String, dynamic>> sections,
  required String partyName,
  String partyAddress = '',
  String partyPhone = '',
  required DateTime from,
  required DateTime to,
  String note = '',
}) async {
  final reg = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-Regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/LiberationSans-Bold.ttf'));
  pw.TextStyle st(double size, {bool b = false}) => pw.TextStyle(font: b ? bold : reg, fontSize: size);
  final d = DateFormat('d-MMM-yy');
  final m2 = NumberFormat('#,##,##0.00', 'en_IN');
  String amt(double v) => v == 0 ? '' : m2.format(v);
  String bal(double v) => v == 0 ? '' : '${m2.format(v.abs())} ${v >= 0 ? 'Dr' : 'Cr'}';
  const thin = pw.BorderSide(width: 0.6);

  final doc = pw.Document();
  for (final s in sections) {
    final firm = Map<String, dynamic>.from((s['firm'] as Map?) ?? {});
    final firmName = '${(firm['print_name'] ?? '').toString().trim().isNotEmpty ? firm['print_name'] : (firm['tally_company'] ?? firm['name'] ?? '')}';
    final firmPlace = '${firm['print_address'] ?? ''}'.split('\n').first.trim();
    final rows = List<Map<String, dynamic>>.from((s['entries'] as List?) ?? [])
      ..sort((a, b) => '${a['vch_date']}'.compareTo('${b['vch_date']}'));
    final closing = n(s['closing']);
    final dr = rows.fold<double>(0, (t, e) => t + n(e['debit']));
    final cr = rows.fold<double>(0, (t, e) => t + n(e['credit']));
    final opening = closing - dr + cr;
    final salesLedger = '${firm['sales_ledger'] ?? 'Sales'}';

    // column layout
    const w = <int, pw.TableColumnWidth>{
      0: pw.FixedColumnWidth(44), // date
      1: pw.FixedColumnWidth(14), // Dr / Cr
      2: pw.FlexColumnWidth(), // particulars
      3: pw.FixedColumnWidth(70), // vch type
      4: pw.FixedColumnWidth(48), // vch no
      5: pw.FixedColumnWidth(64), // debit
      6: pw.FixedColumnWidth(64), // credit
      7: pw.FixedColumnWidth(70), // balance
    };
    pw.Widget c(String t, {bool b = false, pw.TextAlign a = pw.TextAlign.left, double size = 7.5}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 1.2),
        child: pw.Text(t, textAlign: a, style: st(size, b: b)));

    var run = opening;
    final table = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(border: pw.Border(top: thin, bottom: thin)),
        children: [
          c('Date', a: pw.TextAlign.center),
          c(''),
          c('Particulars', b: true),
          c('Vch Type'),
          c('Vch No.', a: pw.TextAlign.right),
          c('Debit', b: true, a: pw.TextAlign.right),
          c('Credit', b: true, a: pw.TextAlign.right),
          c('Balance', a: pw.TextAlign.right),
        ],
      ),
      if (opening != 0)
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [
            c(d.format(from)),
            c(opening > 0 ? 'Cr' : 'Dr'),
            c('Opening Balance', b: true),
            c(''),
            c(''),
            c(opening > 0 ? amt(opening) : '', b: true, a: pw.TextAlign.right),
            c(opening < 0 ? amt(-opening) : '', b: true, a: pw.TextAlign.right),
            c(''),
          ],
        ),
    ];
    for (final e in rows) {
      final dv = n(e['debit']), cv = n(e['credit']);
      run += dv - cv;
      var part = '${e['particulars'] ?? ''}'.trim();
      if (part.isEmpty && dv > 0 && '${e['vch_type']}'.toLowerCase().contains('sale')) part = salesLedger;
      table.add(pw.TableRow(children: [
        c(d.format(DateTime.parse('${e['vch_date']}'))),
        c(dv > 0 ? 'Cr' : 'Dr'),
        c(part, b: true),
        c('${e['vch_type'] ?? ''}', b: true),
        c('${e['vch_no'] ?? ''}', a: pw.TextAlign.right),
        c(amt(dv), a: pw.TextAlign.right),
        c(amt(cv), a: pw.TextAlign.right),
        c(bal(run), a: pw.TextAlign.right),
      ]));
    }
    final totDr = dr + (opening > 0 ? opening : 0);
    final totCr = cr + (opening < 0 ? -opening : 0);
    pw.Widget topLine(String t, {bool b = false}) => pw.Container(
        decoration: const pw.BoxDecoration(border: pw.Border(top: thin)), child: c(t, b: b, a: pw.TextAlign.right));
    table.add(pw.TableRow(children: [
      c(''), c(''), c(''), c(''), c(''),
      topLine(amt(totDr)),
      topLine(amt(totCr)),
      c(''),
    ]));
    table.add(pw.TableRow(children: [
      c(''),
      c(closing >= 0 ? 'Dr' : 'Cr'),
      c('      Closing Balance', b: true),
      c(''), c(''),
      c(closing < 0 ? amt(-closing) : '', a: pw.TextAlign.right),
      c(closing > 0 ? amt(closing) : '', a: pw.TextAlign.right),
      c(''),
    ]));
    final grand = totDr + (closing < 0 ? -closing : 0);
    pw.Widget dbl(String t) => pw.Container(
        decoration: const pw.BoxDecoration(border: pw.Border(top: thin, bottom: pw.BorderSide(width: 1.4))),
        child: c(t, b: true, a: pw.TextAlign.right));
    table.add(pw.TableRow(children: [
      c(''), c(''), c(''), c(''), c(''),
      dbl(amt(grand)),
      dbl(amt(grand)),
      c(''),
    ]));

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(30, 50, 30, 30),
      header: (ctx) => pw.Align(
          alignment: pw.Alignment.centerRight, child: pw.Text('Page ${ctx.pageNumber}', style: st(7))),
      build: (_) => [
        pw.Center(
          child: pw.Column(children: [
            pw.Text(firmName, style: st(10, b: true)),
            if (firmPlace.isNotEmpty)
              pw.Text(firmPlace, style: st(7.5).copyWith(decoration: pw.TextDecoration.underline)),
            pw.SizedBox(height: 4),
            pw.Text(partyName, style: st(10, b: true)),
            pw.Text('Ledger Account', style: st(7.5)),
            pw.SizedBox(height: 3),
            for (final a in partyAddress.split('\n'))
              if (a.trim().isNotEmpty) pw.Text(a.trim(), style: st(7.5)),
            if (partyPhone.trim().isNotEmpty) pw.Text('mobile no ${partyPhone.trim()}', style: st(7.5)),
            pw.SizedBox(height: 8),
            pw.Text('${d.format(from)} to ${d.format(to)}', style: st(7.5)),
            if (note.isNotEmpty) pw.Text(note, style: st(7, b: true)),
          ]),
        ),
        pw.SizedBox(height: 10),
        pw.Table(columnWidths: w, children: table),
      ],
    ));
  }
  return doc.save();
}
