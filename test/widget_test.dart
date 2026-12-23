import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrapstock/app_version.dart';
import 'package:wrapstock/auto_print.dart';
import 'package:wrapstock/order_share.dart';
import 'package:wrapstock/regulars.dart';
import 'package:wrapstock/slip.dart';
import 'package:pdf/pdf.dart';

Map<String, dynamic> line(int? seq, String name) => {'seq': seq, 'items': {'name': name}};
RegularLine reg(String name, String hi, double units, String label) =>
    RegularLine(item: {'id': name, 'name': name, 'image_url': null}, hindi: hi, units: units, label: label);

void main() {
  test('goods stay in the sequence in which they were chosen', () {
    final l = [line(12, 'Butter'), line(11, 'Tortilla'), line(13, 'Alloo Tikki')];
    sortAsChosen(l);
    expect([for (final x in l) '${x['no']} ${x['items']['name']}'], ['1 Tortilla', '2 Butter', '3 Alloo Tikki']);
  });

  test('the two brands of a split product stay together with one number', () {
    final l = [line(12, 'Butter'), line(11, 'Mayo B'), line(11, 'Mayo A')];
    sortAsChosen(l);
    expect([for (final x in l) '${x['no']} ${x['items']['name']}'], ['1 Mayo A', '1 Mayo B', '2 Butter']);
  });

  test('without the database update the old A-Z list still works', () {
    final l = [line(null, 'B'), line(null, 'A')];
    sortAsChosen(l);
    expect([for (final x in l) '${x['no']} ${x['items']['name']}'], ['1 A', '2 B']);
  });

  test('usual quantity in whole packets', () {
    expect(usualUnits(24, 1), 24);
    expect(usualUnits(3, 2), 4);
    expect(usualUnits(0, 2), 2);
  });

  test('challan stays inside the 72 mm a thermal printer can print', () {
    const mm = PdfPageFormat.mm;
    PdfPageFormat p(double w, double l, double r) => PdfPageFormat(w * mm, 500, marginLeft: l * mm, marginRight: r * mm);
    void check(PdfPageFormat? printer, double from, double to) {
      final f = slipFormat(printer);
      expect(f.marginLeft / mm, greaterThanOrEqualTo(from));
      expect((f.width - f.marginRight) / mm, lessThanOrEqualTo(to - 2));
      expect(f.availableWidth / mm, greaterThan(60));
    }

    check(null, 0, 72);
    check(p(80, 0, 0), 0, 72); // driver says it can print the whole paper
    check(p(80, 4, 4), 4, 76); // driver reports its real margins
    check(p(72, 0, 0), 0, 72);
    check(p(80, 0, 10), 0, 70);
    check(p(210, 5, 5), 0, 72); // driver reports A4
  });

  test('challan dots are pure black or white', () {
    // 4x2 pixels -> 2x1 dots: dark grey pair becomes black, light grey pair white, see-through is paper
    final px = Uint8List.fromList([for (final v in [60, 90, 200, 230, 70, 80, 210, 220]) ...[v, v, v, 255]]);
    final d = toDots(px, 4, 2, 2);
    expect((d.$2, d.$3), (2, 1));
    expect(d.$1, [0, 0, 0, 255, 255, 255, 255, 255]);
    expect(toDots(Uint8List(16), 2, 2, 2).$1, [255, 255, 255, 255]);
  });

  test('challan prints once after approval', () {
    final since = DateTime.utc(2026, 12, 23, 10);
    Map<String, dynamic> o(String st, String? a, String? p) => {'status': st, 'approved_at': a, 'printed_at': p};
    const ten = '2026-12-23T10:30:00.123456+00:00';
    expect(needsPrint(o('approved', ten, null), since), true);
    expect(needsPrint(o('approved', ten, '2026-12-23T10:29:00+00:00'), since), true); // printed before approval
    expect(needsPrint(o('approved', ten, '2026-12-23T10:30:05+00:00'), since), false);
    expect(needsPrint(o('approved', '2026-12-23T09:00:00+00:00', null), since), false); // old order
    expect(needsPrint(o('placed', null, null), since), false);
  });

  final versionRows = [
    {'user_id': 'a', 'role': 'party', 'name': 'Churu Wrapstick', 'platform': 'android', 'build': 60, 'seen_at': '2026-12-24T05:00:00Z'},
    {'user_id': 'b', 'role': 'party', 'name': 'Malsisar Wrapstick', 'platform': 'android', 'build': 60, 'seen_at': '2026-12-20T05:00:00Z'},
    {'user_id': 'b', 'role': 'party', 'name': 'Malsisar Wrapstick', 'platform': 'android', 'build': 61, 'seen_at': '2026-12-24T06:00:00Z'},
    {'user_id': 'c', 'role': 'party', 'name': 'Sikar Wrapstick', 'platform': null, 'build': null, 'seen_at': null},
    {'user_id': 'd', 'role': 'store', 'name': 'Store', 'platform': 'windows', 'build': 61, 'seen_at': '2026-12-24T06:00:00Z'},
  ];

  test('versions: store first, then old, not seen, updated outlets', () {
    final l = groupVersions(versionRows, 61);
    expect([for (final x in l) '${x.name} ${x.build}'], ['Store 61', 'Churu Wrapstick 60', 'Sikar Wrapstick 0', 'Malsisar Wrapstick 61']);
  });

  testWidgets('versions list on a phone', (t) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: VersionList(rows: groupVersions(versionRows, 61), latest: 61))));
    expect(find.text('2 updated  ·  1 on an old version  ·  1 not seen yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('reminder: add one product and continue', (t) async {
    t.view.physicalSize = const Size(412, 878);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    List<RegularLine>? got;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async => got = await askRegulars(c, [
            reg('Mayonaise', 'मेयोनीज़', 24, '2 Box (24 Pkt)'),
            reg('Bun 4"', 'बन 4 इंच', 8, '8 Pkt'),
          ]),
          child: const Text('go'),
        ),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.text('आज ये सामान नहीं चाहिए?'), findsOneWidget);
    await t.tap(find.text('+ जोड़ें').first);
    await t.pumpAndSettle();
    expect(find.text('जुड़ गया'), findsOneWidget);
    await t.tap(find.textContaining('Continue'));
    await t.pumpAndSettle();
    expect([for (final x in got!) '${x.item['name']} ${x.units}'], ['Mayonaise 24.0']);
  });

  testWidgets('reminder: many products fit a small phone', (t) async {
    t.view.physicalSize = const Size(340, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: RegularsSheet(lines: [for (var k = 0; k < 8; k++) reg('Tortilla (Box of 12 pkt) $k', 'टॉर्टिला', 5, '5 Box')]))));
    expect(t.takeException(), isNull);
  });
}
