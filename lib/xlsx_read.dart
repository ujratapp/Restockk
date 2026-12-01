import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Reads the FIRST sheet of an .xlsx file as rows of text (no Excel package needed).
/// Row/column positions are kept: empty cells come back as ''.
List<List<String>> readFirstSheet(List<int> bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  String? text(String path) {
    for (final f in zip) {
      if (f.name.replaceAll('\\', '/') == path) return utf8.decode(f.content as List<int>);
    }
    return null;
  }

  // which file is the first sheet
  var sheetPath = 'xl/worksheets/sheet1.xml';
  final wb = text('xl/workbook.xml');
  final rels = text('xl/_rels/workbook.xml.rels');
  if (wb != null && rels != null) {
    final first = XmlDocument.parse(wb).findAllElements('sheet').firstOrNull;
    final rid = first?.attributes.where((a) => a.name.local == 'id').firstOrNull?.value;
    for (final r in XmlDocument.parse(rels).findAllElements('Relationship')) {
      if (r.getAttribute('Id') == rid) {
        final t = r.getAttribute('Target') ?? '';
        sheetPath = t.startsWith('/') ? t.substring(1) : 'xl/$t';
      }
    }
  }

  final shared = <String>[];
  final ss = text('xl/sharedStrings.xml');
  if (ss != null) {
    for (final si in XmlDocument.parse(ss).findAllElements('si')) {
      shared.add(si.findAllElements('t').map((t) => t.innerText).join());
    }
  }

  final sheet = text(sheetPath);
  if (sheet == null) return [];
  int col(String ref) {
    var n = 0;
    for (final ch in ref.codeUnits) {
      if (ch < 65 || ch > 90) break;
      n = n * 26 + (ch - 64);
    }
    return n - 1;
  }

  final out = <List<String>>[];
  for (final row in XmlDocument.parse(sheet).findAllElements('row')) {
    final r = (int.tryParse(row.getAttribute('r') ?? '') ?? (out.length + 1)) - 1;
    while (out.length <= r) {
      out.add([]);
    }
    for (final c in row.findElements('c')) {
      final k = col(c.getAttribute('r') ?? 'A');
      final t = c.getAttribute('t');
      String v;
      if (t == 's') {
        v = shared.elementAtOrNull(int.tryParse(c.getElement('v')?.innerText ?? '') ?? -1) ?? '';
      } else if (t == 'inlineStr') {
        v = c.findAllElements('t').map((x) => x.innerText).join();
      } else {
        v = c.getElement('v')?.innerText ?? '';
        // 40000.0 -> 40000
        if (v.endsWith('.0')) v = v.substring(0, v.length - 2);
      }
      final line = out[r];
      while (line.length <= k) {
        line.add('');
      }
      line[k] = v.trim();
    }
  }
  return out;
}
