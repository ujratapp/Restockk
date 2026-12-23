import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrapstock/order_share.dart';
import 'package:wrapstock/regulars.dart';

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
