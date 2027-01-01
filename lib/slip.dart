import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'config.dart';

/// Last lines of every challan.
const challanChecker = 'KTC Store', challanMobile = '9116374740';

/// Page for the 80 mm roll. Thermal printers print only about 72 mm of the paper, so everything must
/// stay inside that. [printer] = what the chosen printer reports (paper size and its own margins).
PdfPageFormat slipFormat([PdfPageFormat? printer]) {
  const mm = PdfPageFormat.mm;
  const paper = 80 * mm, printable = 72 * mm, gapLeft = 1.5 * mm, gapRight = 3 * mm;
  var from = 0.0, to = printable, top = 0.0;
  // only trust sizes that look like an 80 mm roll (some drivers report A4)
  if (printer != null && printer.width > 65 * mm && printer.width < 90 * mm) {
    from = printer.marginLeft.clamp(0, 6 * mm).toDouble();
    top = printer.marginTop.clamp(0, 6 * mm).toDouble(); // the printer can not print above this
    final w = printer.width - printer.marginLeft - printer.marginRight;
    to = from + (w > 60 * mm && w < printable ? w : printable);
  }
  return PdfPageFormat(paper, double.infinity,
      marginLeft: from + gapLeft, marginRight: paper - to + gapRight, marginTop: top + 1, marginBottom: 6);
}

/// 80 mm DELIVERY CHALLAN: goes in the box with the goods so the outlet can check them.
/// Only item names and quantities (no prices). Quantity = what was actually packed.
Future<Uint8List> buildSlip(Map<String, dynamic> order, List<Map<String, dynamic>> lines, [PdfPageFormat? printer]) async {
  final doc = pw.Document();
  pw.MemoryImage? logo;
  try {
    logo = pw.MemoryImage((await rootBundle.load('assets/images/wrapstick_logo_bw.png')).buffer.asUint8List());
  } catch (_) {}
  final party = (order['parties'] is Map ? order['parties']['name'] : '') ?? '';
  final placed = DateTime.tryParse('${order['placed_at']}')?.toLocal();
  final packed = DateTime.tryParse('${order['packed_at'] ?? ''}')?.toLocal();
  final shown = lines.where((l) => n(l['qty']) > 0).toList();
  final storeNote = '${order['store_note'] ?? ''}'.trim();
  final boxes = order['boxes'];
  // always bold: thermal printers break up thin letters
  pw.TextStyle st(double size) => pw.TextStyle(fontSize: size, fontWeight: pw.FontWeight.bold);
  double sent(Map<String, dynamic> l) =>
      l['packed_qty'] != null && n(l['packed_qty']) < n(l['qty']) ? n(l['packed_qty']) : n(l['qty']);

  // Thermal printer drivers stop at their paper length (often 297 mm), which cut long orders off.
  // So the challan is made of pages of at most 270 mm; the printer prints them one after another.
  final f0 = slipFormat(printer);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat(f0.width, 270 * PdfPageFormat.mm,
        marginLeft: f0.marginLeft, marginRight: f0.marginRight, marginTop: f0.marginTop, marginBottom: f0.marginBottom),
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    header: (ctx) => ctx.pageNumber == 1
        ? pw.SizedBox()
        : pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 4),
            child: pw.Text('ORDER #${order['order_no']}  ·  $party  (continued)',
                textAlign: pw.TextAlign.center, style: st(10))),
    footer: (ctx) => ctx.pagesCount < 2
        ? pw.SizedBox()
        : pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}', textAlign: pw.TextAlign.center, style: st(8.5)),
    build: (ctx) => [
      if (logo != null) pw.Center(child: pw.Image(logo, width: 88)),
      if (logo != null) pw.SizedBox(height: 2),
      pw.Text(appName.toUpperCase(), textAlign: pw.TextAlign.center, style: st(10)),
      pw.Text(appTagline, textAlign: pw.TextAlign.center, style: st(7.5)),
      pw.SizedBox(height: 1),
      pw.Text('DELIVERY CHALLAN', textAlign: pw.TextAlign.center, style: st(9)),
      pw.SizedBox(height: 1),
      pw.Text('ORDER #${order['order_no']}', textAlign: pw.TextAlign.center, style: st(14.5)),
      pw.Text(
        [
          if (placed != null) 'Ordered ${timeFmt.format(placed)}',
          if (packed != null) 'Packed ${timeFmt.format(packed)}',
        ].join('\n'),
        textAlign: pw.TextAlign.center,
        style: st(9),
      ),
      pw.SizedBox(height: 3),
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        decoration: const pw.BoxDecoration(
          border: pw.Border(top: pw.BorderSide(width: 1), bottom: pw.BorderSide(width: 1)),
        ),
        child: pw.Text('$party', textAlign: pw.TextAlign.center, style: st(12.5)),
      ),
      pw.SizedBox(height: 4),
      pw.Row(children: [
        pw.SizedBox(width: 18, child: pw.Text('#', style: st(9))),
        pw.Expanded(child: pw.Text('ITEM', style: st(9))),
        pw.Text('QTY', style: st(9)),
      ]),
      pw.Divider(height: 4, thickness: 0.5),
      for (var k = 0; k < shown.length; k++)
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: 18, child: pw.Text('${shown[k]['no'] ?? k + 1}', style: st(11))),
            pw.Expanded(
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('${shown[k]['items']?['name'] ?? ''}', style: st(11)),
                if (sent(shown[k]) < n(shown[k]['qty']))
                  pw.Text('Short: ${qty(n(shown[k]['qty']) - sent(shown[k]))} less than ordered', style: st(8.5)),
              ]),
            ),
            pw.SizedBox(width: 6),
            pw.Text('${qty(sent(shown[k]))} ${shown[k]['items']?['outlet_unit'] ?? shown[k]['items']?['unit'] ?? ''}', style: st(11)),
          ]),
        ),
      pw.Divider(height: 6, thickness: 0.5),
      pw.Row(children: [
        pw.Expanded(child: pw.Text('${shown.length} items', style: st(9))),
        if (boxes != null) pw.Text('$boxes box(es)', style: st(9)),
      ]),
      if (storeNote.isNotEmpty) ...[pw.SizedBox(height: 4), pw.Text('Note: $storeNote', style: st(9))],
      pw.SizedBox(height: 4),
      pw.Text('The bill for this order comes separately.', style: st(8.5)),
      if ('${order['packed_by'] ?? ''}'.trim().isNotEmpty) ...[
        pw.SizedBox(height: 3),
        pw.Text('Packed by: ${order['packed_by']}', style: st(9)),
      ],
      pw.Divider(height: 7, thickness: 0.5),
      pw.Text('Checked and Verified by - $challanChecker', textAlign: pw.TextAlign.center, style: st(9)),
      pw.Text('Mobile: $challanMobile', textAlign: pw.TextAlign.center, style: st(9)),
    ],
  ));
  return doc.save();
}

const _printerFile = 'slip_printer.txt';

Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/$_printerFile');

/// The challan printer chosen on this computer (null: none chosen yet).
Future<Printer?> savedPrinter() async {
  try {
    final f = await _file();
    final url = await f.exists() ? (await f.readAsString()).trim() : '';
    return url.isEmpty ? null : Printer(url: url);
  } catch (_) {
    return null;
  }
}

/// Straight to the printer, fitted to that printer's own print width.
Future<bool> printSlipTo(Printer printer, Map<String, dynamic> order, List<Map<String, dynamic>> lines) async =>
    await Printing.directPrintPdf(
      printer: printer,
      format: PdfPageFormat.roll80,
      name: 'Challan ${order['order_no']}',
      onLayout: (f) => buildSlip(order, lines, f),
    );

/// Prints the slip. On the store computer it goes straight to the chosen thermal printer
/// (chosen once); elsewhere the normal print screen opens.
Future<void> printSlip(BuildContext context, Map<String, dynamic> order, List<Map<String, dynamic>> lines,
    {bool choosePrinter = false}) async {
  final info = await Printing.info();
  if (info.canListPrinters && info.directPrint) {
    var printer = choosePrinter ? null : await savedPrinter();
    if (printer == null) {
      if (!context.mounted) return;
      printer = await Printing.pickPrinter(context: context, title: 'Choose the thermal (80 mm) challan printer');
      if (printer == null) return;
      try {
        await (await _file()).writeAsString(printer.url);
      } catch (_) {}
    }
    if (await printSlipTo(printer, order, lines)) return;
  }
  await Printing.layoutPdf(
    format: PdfPageFormat.roll80,
    name: 'Challan ${order['order_no']}',
    onLayout: (_) => buildSlip(order, lines),
  );
}
