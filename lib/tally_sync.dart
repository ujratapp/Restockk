import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';
import 'tally.dart';

/// Keeps WrapStock in step with Tally (store computer only).
/// Stage 2: READS from Tally: items, stock, rates (all price levels), parties, balances.
/// Stage 3: makes the Bill of Supply in Tally for approved orders (when switched on: test copies or real).
class TallySync {
  TallySync._();
  static final instance = TallySync._();

  /// true while the owner is viewing the app as someone else
  bool paused = false;

  /// Shown on the Tally screen
  final status = ValueNotifier<String>('');
  final busy = ValueNotifier<bool>(false);
  final auto = ValueNotifier<bool>(false);
  final billStatus = ValueNotifier<String>('');
  Timer? _timer;
  Timer? _billTimer;
  Timer? _askTimer;
  Timer? _watchTimer;
  bool _billing = false;
  // Automatic sync runs ONCE A DAY at a set time (default 8:00 PM), not every 15 minutes:
  // reading all of Tally while people work in it was freezing Tally. "Sync now" still works any time.
  static const defaultTime = '20:00';
  final syncAt = ValueNotifier<String>(defaultTime); // HH:mm, shared in settings 'tally_sync_time'
  DateTime _timeReadAt = DateTime(2000);
  static const billEvery = Duration(minutes: 2);

  Future<File> _flag() async => File('${(await getApplicationSupportDirectory()).path}/tally_auto.txt');

  /// Called when the store screen opens: starts automatic sync if it was switched on here.
  Future<void> start() async {
    if (!Platform.isWindows) return;
    try {
      auto.value = await (await _flag()).exists();
    } catch (_) {}
    _schedule();
  }

  Future<void> setAuto(bool on) async {
    auto.value = on;
    try {
      final f = await _flag();
      if (on) {
        await f.writeAsString('on');
      } else if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
    _schedule();
    if (on) syncNow();
  }

  void _schedule() {
    _timer?.cancel();
    _billTimer?.cancel();
    _askTimer?.cancel();
    if (auto.value) {
      _timer = Timer.periodic(const Duration(minutes: 1), (_) => _dailyCheck());
      _dailyCheck();
      _billTimer = Timer.periodic(billEvery, (_) => sendBills());
      // "Sync now" pressed on another computer or phone: the store PC checks every 30 seconds
      _askTimer = Timer.periodic(const Duration(seconds: 30), (_) => _checkAsk());
      sendBills();
    }
  }

  Future<File> _lastDayFile() async => File('${(await getApplicationSupportDirectory()).path}/tally_last_auto.txt');

  /// Load the daily sync time (shared by all computers and phones).
  Future<void> loadSyncTime() async {
    try {
      final v = await _setting('tally_sync_time');
      if (v != null && RegExp(r'^\d{1,2}:\d{2}$').hasMatch(v.trim())) syncAt.value = v.trim();
    } catch (_) {}
    _timeReadAt = DateTime.now();
  }

  Future<void> setSyncTime(String hhmm) async {
    syncAt.value = hhmm;
    await supabase.from('settings').upsert({'key': 'tally_sync_time', 'value': hhmm});
  }

  /// Every minute on the store PC: time for today's sync, and not done yet today?
  Future<void> _dailyCheck() async {
    if (!auto.value || busy.value || paused || _billing) return;
    if (DateTime.now().difference(_timeReadAt) > const Duration(minutes: 10)) await loadSyncTime();
    final parts = syncAt.value.split(':');
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, int.tryParse(parts[0]) ?? 20, int.tryParse(parts[1]) ?? 0);
    if (now.isBefore(at)) return;
    final today = DateFormat('yyyy-MM-dd').format(now);
    try {
      final f = await _lastDayFile();
      if (await f.exists() && (await f.readAsString()).trim() == today) return;
      await f.writeAsString(today);
    } catch (_) {
      return;
    }
    await syncNow();
  }

  Future<String?> _setting(String k) async =>
      (await supabase.from('settings').select().eq('key', k).maybeSingle())?['value']?.toString();

  /// Read back the bills just made in Tally and save them for the outlet app.
  Future<String> _readBack(Tally t, List<Map<String, dynamic>> sent, bool test) async {
    var saved = 0;
    final byCompany = <String, List<Map<String, dynamic>>>{};
    for (final s in sent) {
      byCompany.putIfAbsent('${s['company']}|${s['firm']}', () => []).add(s);
    }
    for (final g in byCompany.values) {
      final dates = [for (final s in g) DateTime.tryParse('${s['date']}') ?? DateTime.now()]..sort();
      final ledgers = {for (final s in g) '${s['ledger']}'}.toList();
      final list = await t.vouchers('${g.first['company']}', dates.first, dates.last, parties: ledgers);
      final r = await supabase.rpc('tally_add_entries',
          params: {'p_firm': g.first['firm'], 'p_entries': list, 'p_test': test});
      saved += ((r as Map?)?['entries'] as num? ?? 0).toInt();
    }
    return '$saved in the outlet app';
  }

  /// Store PC: someone asked for a sync from elsewhere?
  Future<void> _checkAsk() async {
    if (busy.value || paused || _billing) return;
    try {
      // "Push to invoice" pressed anywhere: make the bills now
      final bills = await _setting('bills_request');
      if (bills != null && bills.isNotEmpty && bills != await _setting('bills_request_done')) {
        await supabase.from('settings').upsert({'key': 'bills_request_done', 'value': bills});
        await sendBills();
      }
    } catch (_) {}
    if (busy.value || paused || _billing) return;
    try {
      // "Update from Tally" pressed in Workship: only the suppliers' balances (light on Tally)
      final cr = await _setting('creditors_request');
      if (cr != null && cr.isNotEmpty && cr != await _setting('creditors_request_done')) {
        await supabase.from('settings').upsert({'key': 'creditors_request_done', 'value': cr});
        await syncCreditors();
      }
    } catch (_) {}
    if (busy.value || paused || _billing) return;
    try {
      final req = await _setting('sync_request');
      if (req == null || req.isEmpty || req == await _setting('sync_request_done')) return;
      await supabase.from('settings').upsert({'key': 'sync_request_done', 'value': req});
      await syncNow();
    } catch (_) {}
  }

  /// Any computer or phone without Tally: ask the store PC to sync now, then show its result here.
  Future<void> askStoreSync() async {
    try {
      await supabase.from('settings')
          .upsert({'key': 'sync_request', 'value': DateTime.now().toUtc().toIso8601String()});
      status.value = 'Asked the store computer to sync (it starts within 30 seconds)…';
      final before = await _setting('sync_status');
      var tries = 0;
      _watchTimer?.cancel();
      _watchTimer = Timer.periodic(const Duration(seconds: 10), (tm) async {
        tries++;
        final now = await _setting('sync_status');
        if (now != null && now != before) {
          status.value = 'Store computer: $now';
          tm.cancel();
        } else if (tries >= 30) {
          status.value = 'The store computer did not answer in 5 minutes. '
              'Is Restockk open there, with "Sync automatically" on?';
          tm.cancel();
        }
      });
    } catch (e) {
      status.value = 'Could not ask the store computer: ${niceError(e)}';
    }
  }

  Future<String> _creditorsOf(Tally t, Map<String, dynamic> f) async {
    final list = await t.creditors('${f['tally_company']}');
    await supabase.rpc('tally_set_creditors', params: {
      'p_firm': f['id'],
      'p_rows': [
        for (final c in list) {'name': c.name, 'group': c.group, 'balance': c.balance},
      ],
    });
    return '${f['name']}: ${list.length} suppliers';
  }

  /// Suppliers' balances only (asked from Workship). Light: one ledger list per firm.
  Future<void> syncCreditors() async {
    if (busy.value || paused || _billing) return;
    busy.value = true;
    final done = <String>[];
    try {
      final url = await _setting('tally_url');
      final t = Tally(url ?? 'http://localhost:9000');
      final firms = List<Map<String, dynamic>>.from(await supabase.from('firms').select().order('sort_order'));
      final open = (await t.companies()).map((c) => c.toLowerCase()).toSet();
      for (final f in firms) {
        if (open.isNotEmpty && !open.contains('${f['tally_company']}'.toLowerCase())) continue;
        status.value = 'Reading ${f['name']} suppliers from Tally…';
        try {
          done.add(await _creditorsOf(t, f));
        } catch (e) {
          done.add('${f['name']}: suppliers not read: ${niceError(e)}');
        }
        await Future.delayed(const Duration(seconds: 3));
      }
    } catch (e) {
      done.add('Tally not reachable: ${niceError(e)}');
    } finally {
      final msg = '${DateFormat('d MMM, h:mm a').format(DateTime.now())} · ${done.join(' · ')}';
      status.value = 'Suppliers: $msg';
      try {
        await supabase.from('settings').upsert({'key': 'creditors_status', 'value': msg});
      } catch (_) {}
      busy.value = false;
    }
  }

  /// Reads both firms from Tally and saves them in WrapStock.
  Future<void> syncNow() async {
    if (busy.value || paused || _billing) return; // never two Tally jobs at the same time
    busy.value = true;
    final started = DateTime.now();
    try {
      final url = (await supabase.from('settings').select().eq('key', 'tally_url').maybeSingle())?['value'];
      final t = Tally('${url ?? 'http://localhost:9000'}');
      final firms = List<Map<String, dynamic>>.from(await supabase.from('firms').select().order('sort_order'));
      final open = (await t.companies()).map((c) => c.toLowerCase()).toSet();
      final done = <String>[];
      for (final f in firms) {
        final company = '${f['tally_company']}';
        if (open.isNotEmpty && !open.contains(company.toLowerCase())) {
          done.add('${f['name']}: not open in Tally');
          continue;
        }
        status.value = 'Reading ${f['name']} from Tally…';
        // one slow company must not stop the other one
        late final List<TallyItem> items;
        late final List<TallyLedger> parties;
        try {
          status.value = 'Reading ${f['name']} items from Tally…';
          items = await t.stockItems(company);
          await Future.delayed(const Duration(seconds: 5)); // let Tally breathe
          status.value = 'Reading ${f['name']} parties from Tally…';
          parties = await t.debtors(company);
        } catch (e) {
          done.add('${f['name']}: items / parties not read: ${niceError(e)}');
          continue;
        }
        // suppliers' balances (for Workship)
        try {
          await Future.delayed(const Duration(seconds: 3));
          status.value = 'Reading ${f['name']} suppliers from Tally…';
          await _creditorsOf(t, f);
        } catch (_) {} // database update 38 not run yet, or Tally slow: the rest goes on
        final normal = '${f['normal_level'] ?? 'Common'}';
        status.value = 'Saving ${f['name']}…';
        final r = await supabase.rpc('tally_sync_firm', params: {
          'p_firm': f['id'],
          'p_items': [
            for (final i in items)
              {
                'name': i.name,
                'guid': i.guid,
                'group': i.group,
                'unit': i.unit,
                'stock': i.stock,
                'rate': i.levels[normal] ?? i.rate,
                'levels': {
                  for (final e in i.levels.entries)
                    if (e.key != normal) e.key: e.value,
                },
              },
          ],
          'p_parties': [
            for (final p in parties) {'name': p.name, 'balance': p.balance},
          ],
        });
        final ren = (r['renamed'] as num?)?.toInt() ?? 0;
        done.add('${f['name']}: ${r['updated_items'] + r['new_items']} items${ren > 0 ? ' ($ren renamed in Tally)' : ''}, ${r['parties']} parties');
        // box sizes from Tally (alternate unit "Box") for the outlets' Box / Pkt choice
        try {
          final boxes = [
            for (final i in items)
              if (i.box > 1) {'name': i.name, 'box': i.box},
          ];
          if (boxes.isNotEmpty) await supabase.rpc('tally_set_boxes', params: {'p_firm': f['id'], 'p_rows': boxes});
        } catch (_) {} // database update 25 not run yet
        // bills and receipts of the outlets (for their ledger and invoices in the app).
        // Read in SMALL pieces so Tally never freezes: the year is filled 1 month per sync,
        // after that only the last 10 days are read again.
        try {
          final now = DateTime.now();
          final today = DateTime(now.year, now.month, now.day);
          // only the LAST 30 DAYS of bills are kept in Restockk (light on Tally);
          // older bills: outlets save the PDFs, or ask the store
          final fyStart = today.subtract(const Duration(days: 30));
          Future<String?> getS(String k) async =>
              (await supabase.from('settings').select().eq('key', k).maybeSingle())?['value']?.toString();
          final uptoKey = 'entries3_upto_${f['id']}'; // v3: read the last 30 days again (now with extra charges)
          final failKey = 'entries_fail_${f['id']}';
          await Future.delayed(const Duration(seconds: 10)); // let Tally breathe between requests
          final lastFail = DateTime.tryParse(await getS(failKey) ?? '');
          if (lastFail != null && now.difference(lastFail).inMinutes < 60) {
            done.add('bills: waiting a little (last try: ${await getS('entries_error_${f['id']}') ?? 'Tally was slow'})');
          } else {
            var upto = DateTime.tryParse(await getS(uptoKey) ?? '');
            if (upto != null && upto.isBefore(fyStart)) upto = fyStart.subtract(const Duration(days: 1));
            String day(DateTime x) => x.toIso8601String().substring(0, 10);
            // once a day sync: catch up in several small pieces (5 days each, a pause between them)
            for (var piece = 0; piece < 8; piece++) {
              final catchingUp = upto == null || upto!.isBefore(today.subtract(const Duration(days: 7)));
              late DateTime from, to;
              if (catchingUp) {
                from = upto == null ? fyStart : upto!.add(const Duration(days: 1));
                to = from.add(const Duration(days: 5));
                if (to.isAfter(today)) to = today;
              } else {
                from = today.subtract(const Duration(days: 7));
                if (from.isBefore(fyStart)) from = fyStart;
                to = today;
              }
              if (piece > 0) await Future.delayed(const Duration(seconds: 10)); // let Tally breathe
              status.value = 'Reading ${f['name']} bills ${day(from)} to ${day(to)}…';
              try {
                final list = await t.vouchers(company, from, to);
                final e = await supabase.rpc('tally_sync_entries', params: {
                  'p_firm': f['id'],
                  'p_from': day(from),
                  'p_to': day(to),
                  'p_entries': list,
                });
                if (catchingUp) {
                  await supabase.from('settings').upsert({'key': uptoKey, 'value': day(to)});
                  upto = to;
                }
                done.add('${e['entries']} bills/receipts saved, Tally sent ${list.length} (${day(from)} to ${day(to)})');
              } catch (e) {
                await supabase.from('settings').upsert({'key': failKey, 'value': now.toIso8601String()});
                await supabase.from('settings').upsert({'key': 'entries_error_${f['id']}', 'value': niceError(e)});
                rethrow;
              }
              if (!catchingUp) break; // up to date: the last 7 days were read again
            }
          }
        } catch (e) {
          done.add('bills not read: ${niceError(e)}');
        }
        // LEDGER for the rest of the financial year (before the last 30 days): no item lines, so it is light.
        // Read once, one month per sync; old bills keep only date / number / amount.
        try {
          final now = DateTime.now();
          final today = DateTime(now.year, now.month, now.day);
          final yearStart = DateTime(now.month >= 4 ? now.year : now.year - 1, 4, 1);
          final detailStart = today.subtract(const Duration(days: 30));
          final ledKey = 'ledger2_upto_${f['id']}'; // v2: read again for the "Particulars" column
          var upto = DateTime.tryParse(
              '${(await supabase.from('settings').select().eq('key', ledKey).maybeSingle())?['value'] ?? ''}');
          if (upto != null && upto.isBefore(yearStart)) upto = null; // new financial year
          final from = upto == null ? yearStart : upto.add(const Duration(days: 1));
          final end = detailStart.subtract(const Duration(days: 1));
          final lastFail = DateTime.tryParse(
              '${(await supabase.from('settings').select().eq('key', 'entries_fail_${f['id']}').maybeSingle())?['value'] ?? ''}');
          final tallySlow = lastFail != null && now.difference(lastFail).inMinutes < 60;
          if (!tallySlow && !from.isAfter(end)) {
            var to = from.add(const Duration(days: 30));
            if (to.isAfter(end)) to = end;
            String day(DateTime x) => x.toIso8601String().substring(0, 10);
            await Future.delayed(const Duration(seconds: 10)); // let Tally breathe
            status.value = 'Reading ${f['name']} ledger ${day(from)} to ${day(to)}…';
            final list = await t.vouchers(company, from, to, withItems: false);
            final e = await supabase.rpc('tally_sync_entries', params: {
              'p_firm': f['id'],
              'p_from': day(from),
              'p_to': day(to),
              'p_entries': list,
            });
            await supabase.from('settings').upsert({'key': ledKey, 'value': day(to)});
            done.add('ledger ${day(from)} to ${day(to)}: ${e['entries']} saved, Tally sent ${list.length}');
          }
          // a new financial year: drop the old year's entries
          await supabase.from('party_entries').delete().eq('firm_id', f['id'])
              .lt('vch_date', yearStart.toIso8601String().substring(0, 10));
        } catch (e) {
          done.add('ledger not read: ${niceError(e)}');
        }
      }
      // TEST bills in the app (trial period): read the TEST copy companies, only for the chosen outlets
      try {
        final testParties = [
          for (final p in List<Map<String, dynamic>>.from(
              await supabase.from('parties').select('tally_ledger').eq('test_bills', true)))
            if ('${p['tally_ledger'] ?? ''}'.trim().isNotEmpty) '${p['tally_ledger']}'.trim()
        ];
        if (testParties.isNotEmpty) {
          for (final f in firms) {
            final tc = '${f['test_company'] ?? ''}'.trim();
            if (tc.isEmpty || (open.isNotEmpty && !open.contains(tc.toLowerCase()))) continue;
            await Future.delayed(const Duration(seconds: 10)); // let Tally breathe
            status.value = 'Reading TEST bills from $tc…';
            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);
            // TEST companies: never read bills older than 1 Nov 2026 (keeps Tally and the database light)
            final nov1 = DateTime(2026, 11, 1);
            final last30 = today.subtract(const Duration(days: 30));
            final fyStart = last30.isAfter(nov1) ? last30 : nov1; // last 30 days, never before 1 Nov 2026
            final uptoKey = 'test_entries3_upto_${f['id']}';
            var upto = DateTime.tryParse(
                '${(await supabase.from('settings').select().eq('key', uptoKey).maybeSingle())?['value'] ?? ''}');
            if (upto != null && upto.isBefore(fyStart)) upto = fyStart.subtract(const Duration(days: 1));
            final catchingUp = upto == null || upto.isBefore(today.subtract(const Duration(days: 7)));
            final from = catchingUp
                ? (upto == null ? fyStart : upto.add(const Duration(days: 1)))
                : today.subtract(const Duration(days: 7));
            // few outlets: bigger steps are fine; many outlets: small steps so Tally never freezes
            final few = testParties.length <= 5;
            var to = catchingUp ? from.add(Duration(days: few ? 60 : 14)) : today;
            if (to.isAfter(today)) to = today;
            String day(DateTime x) => x.toIso8601String().substring(0, 10);
            final bal = await t.debtors(tc);
            final list = await t.vouchers(tc, from, to, parties: few ? testParties : null); // the server keeps only the ticked outlets
            final r = await supabase.rpc('tally_sync_test', params: {
              'p_firm': f['id'],
              'p_from': day(from),
              'p_to': day(to),
              'p_entries': list,
              'p_balances': [
                for (final p in bal)
                  if (testParties.any((x) => x.toLowerCase() == p.name.toLowerCase()))
                    {'name': p.name, 'balance': p.balance},
              ],
            });
            if (catchingUp) await supabase.from('settings').upsert({'key': uptoKey, 'value': day(to)});
            done.add('TEST ${f['name']}: ${r['entries']} saved, Tally sent ${list.length} (${day(from)} to ${day(to)})');
          }
        }
      } catch (e) {
        done.add('TEST bills not read: ${niceError(e)}');
      }
      final took = DateTime.now().difference(started);
      status.value = 'Last sync ${timeFmt.format(DateTime.now())} (took ${took.inMinutes < 1 ? '${took.inSeconds} sec' : '${took.inMinutes} min'})'
          '  ·  ${done.join('  ·  ')}';
    } catch (e) {
      status.value = 'Sync problem ${timeFmt.format(DateTime.now())}: ${niceError(e)}';
    }
    busy.value = false;
    // tell other computers / phones how it went
    if (auto.value) {
      try {
        await supabase.from('settings').upsert({'key': 'sync_status', 'value': status.value});
      } catch (_) {}
    }
    sendBills();
  }

  // ===================== Bills into Tally (Stage 3) =====================

  static String _amt(num v) => v.toStringAsFixed(2);
  static String _qty(num v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(3).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');

  /// The Bill of Supply as Tally XML (no tax: composition firms).
  static String _voucher(Map<String, dynamic> q, Map<String, dynamic> f, String action) {
    String e(Object? v) => Tally.esc('${v ?? ''}');
    final remote = 'wrapstock-${q['order_id']}-${q['firm_id']}';
    final date = '${q['bill_date']}';
    final type = e(f['sales_type']);
    if (action == 'Delete') {
      return '<VOUCHER REMOTEID="$remote" VCHTYPE="$type" ACTION="Delete">'
          '<DATE>$date</DATE><VOUCHERTYPENAME>$type</VOUCHERTYPENAME></VOUCHER>';
    }
    final party = e(q['party_ledger']);
    final sales = e(f['sales_ledger']);
    final godown = e(f['godown']);
    final ref = 'WS-${q['order_no']}';
    final lines = List<Map<String, dynamic>>.from(q['lines'] as List);
    num total = 0;
    final inv = StringBuffer();
    for (final l in lines) {
      final amount = (l['amount'] as num);
      total += amount;
      final unit = '${l['unit'] ?? ''}'.trim();
      final qty = ' ${_qty(l['qty'] as num)}${unit.isEmpty ? '' : ' $unit'}';
      final rate = '${_amt(l['rate'] as num)}${unit.isEmpty ? '' : '/$unit'}';
      inv.write('<ALLINVENTORYENTRIES.LIST>'
          '<STOCKITEMNAME>${e(l['item'])}</STOCKITEMNAME>'
          '<ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>'
          '<RATE>${e(rate)}</RATE><AMOUNT>${_amt(amount)}</AMOUNT>'
          '<ACTUALQTY>${e(qty)}</ACTUALQTY><BILLEDQTY>${e(qty)}</BILLEDQTY>'
          '<BATCHALLOCATIONS.LIST><GODOWNNAME>$godown</GODOWNNAME><BATCHNAME>Primary Batch</BATCHNAME>'
          '<AMOUNT>${_amt(amount)}</AMOUNT><ACTUALQTY>${e(qty)}</ACTUALQTY><BILLEDQTY>${e(qty)}</BILLEDQTY>'
          '</BATCHALLOCATIONS.LIST>'
          '<ACCOUNTINGALLOCATIONS.LIST><LEDGERNAME>$sales</LEDGERNAME><ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>'
          '<AMOUNT>${_amt(amount)}</AMOUNT></ACCOUNTINGALLOCATIONS.LIST>'
          '</ALLINVENTORYENTRIES.LIST>');
    }
    return '<VOUCHER REMOTEID="$remote" VCHTYPE="$type" ACTION="$action" OBJVIEW="Invoice Voucher View">'
        '<DATE>$date</DATE><EFFECTIVEDATE>$date</EFFECTIVEDATE>'
        '<VOUCHERTYPENAME>$type</VOUCHERTYPENAME>'
        '<PARTYLEDGERNAME>$party</PARTYLEDGERNAME><PARTYNAME>$party</PARTYNAME><BASICBUYERNAME>$party</BASICBUYERNAME>'
        '<REFERENCE>$ref</REFERENCE>'
        '<NARRATION>Restockk order ${q['order_no']}</NARRATION>'
        '<PERSISTEDVIEW>Invoice Voucher View</PERSISTEDVIEW><VCHENTRYMODE>Item Invoice</VCHENTRYMODE>'
        '<ISINVOICE>Yes</ISINVOICE>'
        '<LEDGERENTRIES.LIST><LEDGERNAME>$party</LEDGERNAME><ISDEEMEDPOSITIVE>Yes</ISDEEMEDPOSITIVE>'
        '<ISPARTYLEDGER>Yes</ISPARTYLEDGER><AMOUNT>-${_amt(total)}</AMOUNT>'
        '<BILLALLOCATIONS.LIST><NAME>$ref</NAME><BILLTYPE>New Ref</BILLTYPE><AMOUNT>-${_amt(total)}</AMOUNT></BILLALLOCATIONS.LIST>'
        '</LEDGERENTRIES.LIST>'
        '$inv'
        '</VOUCHER>';
  }

  Future<void> _done(Map<String, dynamic> q, String status, String target,
      {String? vchNo, String? guid, String? error}) async {
    await supabase.rpc('tally_invoice_done', params: {
      'p_order': q['order_id'],
      'p_firm': q['firm_id'],
      'p_status': status,
      'p_target': target,
      'p_vch_no': vchNo,
      'p_guid': guid,
      'p_error': error,
    });
  }

  /// Creates an outlet's ledger (under Sundry Debtors) in [company]. Returns null when done, else the problem.
  Future<String?> _makeLedger(Tally t, String company, String ledger, {String parent = 'Sundry Debtors'}) async {
    try {
      final p = await supabase.from('parties').select().eq('tally_ledger', ledger).maybeSingle() ?? {};
      String e(Object? v) => '${v ?? ''}'
          .trim()
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;')
          .replaceAll('"', '&quot;');
      final name = e(ledger);
      final address = '${p['address'] ?? ''}'.split(RegExp(r'[\n,]')).map((x) => x.trim()).where((x) => x.isNotEmpty);
      final xml = '<LEDGER NAME="$name" ACTION="Create">'
          '<NAME.LIST TYPE="String"><NAME>$name</NAME></NAME.LIST>'
          '<PARENT>${e(parent)}</PARENT>'
          '<ISBILLWISEON>Yes</ISBILLWISEON>'
          '${address.isEmpty ? '' : '<ADDRESS.LIST TYPE="String">${address.map((a) => '<ADDRESS>${e(a)}</ADDRESS>').join()}</ADDRESS.LIST>'}'
          '${'${p['state'] ?? ''}'.trim().isEmpty ? '' : '<LEDSTATENAME>${e(p['state'])}</LEDSTATENAME><COUNTRYNAME>India</COUNTRYNAME>'}'
          '${'${p['phone'] ?? ''}'.trim().isEmpty ? '' : '<LEDGERMOBILE>${e(p['phone'])}</LEDGERMOBILE>'}'
          '${'${p['gstin'] ?? ''}'.trim().isEmpty ? '' : '<PARTYGSTIN>${e(p['gstin'])}</PARTYGSTIN>'}'
          '</LEDGER>';
      final r = await t.importVoucher(company, xml, id: 'All Masters');
      if (r.ok || (r.message ?? '').toLowerCase().contains('already exist')) return null;
      return r.message ?? 'no answer from Tally';
    } catch (e) {
      return niceError(e);
    }
  }

  /// Spices from the manufacturing unit -> Purchase bills (from "Classic Foods Manufacturing Unit").
  Future<String> _sendPurchases(String mode) async {
    final queue = List<Map<String, dynamic>>.from(
        await supabase.rpc('unit_purchase_queue', params: {'p_target': mode}) as List);
    if (queue.isEmpty) return '';
    final url = (await supabase.from('settings').select().eq('key', 'tally_url').maybeSingle())?['value'];
    final t = Tally('${url ?? 'http://localhost:9000'}');
    final firms = {
      for (final f in List<Map<String, dynamic>>.from(await supabase.from('firms').select())) '${f['id']}': f,
    };
    final open = await t.companies();
    var made = 0, failed = 0, waiting = 0;
    for (final q in queue) {
      final f = firms['${q['firm_id']}'];
      if (f == null) continue;
      final want = '${mode == 'test' ? (f['test_company'] ?? '') : f['tally_company']}'.trim();
      String? company;
      for (final c in open) {
        if (c.toLowerCase() == want.toLowerCase()) company = c;
      }
      if (want.isEmpty || company == null) {
        waiting++;
        continue;
      }
      Future<void> done(String st, {String? no, String? guid, String? err}) => supabase.rpc('unit_purchase_done', params: {
            'p_group': q['group_id'],
            'p_status': st,
            'p_target': mode,
            'p_vch_no': no,
            'p_guid': guid,
            'p_error': err,
          });
      try {
        final ledger = '${q['party_ledger'] ?? ''}'.trim();
        var r = await t.importVoucher(company, _purchase(q, f));
        if (!r.ok &&
            (r.message ?? '').toLowerCase().contains('not exist') &&
            (r.message ?? '').toLowerCase().contains(ledger.toLowerCase())) {
          final p = await _makeLedger(t, company, ledger, parent: 'Sundry Creditors');
          if (p == null) r = await t.importVoucher(company, _purchase(q, f));
        }
        if (!r.ok && (r.message ?? '').toLowerCase().contains('exist') && !(r.message ?? '').toLowerCase().contains('not exist')) {
          r = await t.importVoucher(company, _purchase(q, f, action: 'Alter'));
        }
        if (!r.ok) {
          await done('error', err: r.message ?? 'no answer from Tally');
          failed++;
          continue;
        }
        final remote = 'restockk-unit-${q['group_id']}';
        String? no;
        try {
          no = await t.voucherNumber(company, remote, '${q['bill_date']}', masterId: r.lastId);
        } catch (_) {}
        await done('sent', no: no, guid: remote);
        made++;
      } catch (e) {
        await done('error', err: niceError(e));
        failed++;
      }
    }
    return 'spice purchases: $made done'
        '${failed > 0 ? ', $failed with a problem' : ''}'
        '${waiting > 0 ? ', $waiting waiting (company not open)' : ''}';
  }

  static String _purchase(Map<String, dynamic> q, Map<String, dynamic> f, {String action = 'Create'}) {
    String e(Object? v) => Tally.esc('${v ?? ''}');
    final remote = 'restockk-unit-${q['group_id']}';
    final date = '${q['bill_date']}';
    final type = e(f['purchase_type'] ?? 'Purchase');
    final party = e(q['party_ledger']);
    final purchase = e(f['purchase_ledger'] ?? 'Purchase A/c');
    final godown = e(f['godown']);
    final ref = 'RK-UNIT-${q['no']}';
    num total = 0;
    final inv = StringBuffer();
    for (final l in List<Map<String, dynamic>>.from(q['lines'] as List)) {
      final amount = (l['amount'] as num);
      total += amount;
      final unit = '${l['unit'] ?? ''}'.trim();
      final qty = ' ${_qty(l['qty'] as num)}${unit.isEmpty ? '' : ' $unit'}';
      final rate = '${_amt(l['rate'] as num)}${unit.isEmpty ? '' : '/$unit'}';
      inv.write('<ALLINVENTORYENTRIES.LIST>'
          '<STOCKITEMNAME>${e(l['item'])}</STOCKITEMNAME>'
          '<ISDEEMEDPOSITIVE>Yes</ISDEEMEDPOSITIVE>'
          '<RATE>${e(rate)}</RATE><AMOUNT>-${_amt(amount)}</AMOUNT>'
          '<ACTUALQTY>${e(qty)}</ACTUALQTY><BILLEDQTY>${e(qty)}</BILLEDQTY>'
          '<BATCHALLOCATIONS.LIST><GODOWNNAME>$godown</GODOWNNAME><BATCHNAME>Primary Batch</BATCHNAME>'
          '<AMOUNT>-${_amt(amount)}</AMOUNT><ACTUALQTY>${e(qty)}</ACTUALQTY><BILLEDQTY>${e(qty)}</BILLEDQTY>'
          '</BATCHALLOCATIONS.LIST>'
          '<ACCOUNTINGALLOCATIONS.LIST><LEDGERNAME>$purchase</LEDGERNAME><ISDEEMEDPOSITIVE>Yes</ISDEEMEDPOSITIVE>'
          '<AMOUNT>-${_amt(amount)}</AMOUNT></ACCOUNTINGALLOCATIONS.LIST>'
          '</ALLINVENTORYENTRIES.LIST>');
    }
    return '<VOUCHER REMOTEID="$remote" VCHTYPE="$type" ACTION="$action" OBJVIEW="Invoice Voucher View">'
        '<DATE>$date</DATE><EFFECTIVEDATE>$date</EFFECTIVEDATE>'
        '<VOUCHERTYPENAME>$type</VOUCHERTYPENAME>'
        '<PARTYLEDGERNAME>$party</PARTYLEDGERNAME><PARTYNAME>$party</PARTYNAME>'
        '<REFERENCE>$ref</REFERENCE>'
        '<NARRATION>Restockk spices from manufacturing unit (sending ${q['no']})</NARRATION>'
        '<PERSISTEDVIEW>Invoice Voucher View</PERSISTEDVIEW><VCHENTRYMODE>Item Invoice</VCHENTRYMODE>'
        '<ISINVOICE>Yes</ISINVOICE>'
        '<LEDGERENTRIES.LIST><LEDGERNAME>$party</LEDGERNAME><ISDEEMEDPOSITIVE>No</ISDEEMEDPOSITIVE>'
        '<ISPARTYLEDGER>Yes</ISPARTYLEDGER><AMOUNT>${_amt(total)}</AMOUNT>'
        '<BILLALLOCATIONS.LIST><NAME>$ref</NAME><BILLTYPE>New Ref</BILLTYPE><AMOUNT>${_amt(total)}</AMOUNT></BILLALLOCATIONS.LIST>'
        '</LEDGERENTRIES.LIST>'
        '$inv'
        '</VOUCHER>';
  }

  /// Makes / updates / deletes the bills of approved orders in Tally.
  Future<void> sendBills() async {
    if (_billing || paused || busy.value) return; // never two Tally jobs at the same time
    _billing = true;
    try {
      final mode = '${(await supabase.from('settings').select().eq('key', 'tally_write').maybeSingle())?['value'] ?? 'off'}';
      if (mode != 'test' && mode != 'live') {
        billStatus.value = 'Bills into Tally: switched OFF';
        return;
      }
      if (mode == 'test') {
        // trial: most outlets → TEST copies; outlets switched to "real companies" → REAL companies
        final a = await _billsFor('test');
        final b = await _billsFor('live', withUnit: false);
        billStatus.value = b.isEmpty ? a : '$a\n$b';
      } else {
        billStatus.value = await _billsFor('live');
      }
    } catch (e) {
      billStatus.value = 'Bills into Tally: problem ${timeFmt.format(DateTime.now())}: ${niceError(e)}';
    } finally {
      _billing = false;
    }
  }

  Future<String> _billsFor(String mode, {bool withUnit = true}) async {
    final dest = mode == 'test' ? 'TEST copies' : 'REAL companies';
    String unitMsg = '';
    if (withUnit) {
      try {
        unitMsg = await _sendPurchases(mode);
      } catch (e) {
        unitMsg = 'spice purchases: ${niceError(e)}';
      }
    }
    final queue = List<Map<String, dynamic>>.from(
        await supabase.rpc('tally_invoice_queue', params: {'p_target': mode}) as List);
    if (queue.isEmpty) {
      if (!withUnit) return ''; // the few outlets on REAL companies: nothing new
      return 'Bills into Tally ($dest): nothing waiting  ·  checked ${timeFmt.format(DateTime.now())}'
          '${unitMsg.isEmpty ? '' : '  ·  $unitMsg'}';
    }
    final url = (await supabase.from('settings').select().eq('key', 'tally_url').maybeSingle())?['value'];
    final t = Tally('${url ?? 'http://localhost:9000'}');
    final firms = {
      for (final f in List<Map<String, dynamic>>.from(await supabase.from('firms').select())) f['id']: f,
    };
    final open = await t.companies();
    var made = 0, failed = 0, waiting = 0;
    final notOpen = <String>{};
    final sent = <Map<String, dynamic>>[]; // bills made now: read them straight back for the outlet app
    for (final q in queue) {
      final f = firms[q['firm_id']];
      if (f == null) continue;
      final want = '${mode == 'test' ? (f['test_company'] ?? '') : f['tally_company']}'.trim();
      String? company;
      for (final c in open) {
        if (c.toLowerCase() == want.toLowerCase()) company = c;
      }
      if (want.isEmpty || company == null) {
        // never fall back to another company: wait until the right one is open
        notOpen.add(want.isEmpty ? '(no test company name for ${f['name']})' : want);
        waiting++;
        continue;
      }
      billStatus.value = 'Bills into Tally ($dest): order ${q['order_no']} → $company…';
      final remote = 'wrapstock-${q['order_id']}-${q['firm_id']}';
      try {
        if (q['status'] == 'cancel') {
          if (q['tally_guid'] == null) {
            await _done(q, 'deleted', mode);
            continue;
          }
          final r = await t.importVoucher(company, _voucher(q, f, 'Delete'));
          if (r.ok || (r.message ?? '').toLowerCase().contains('not exist')) {
            await _done(q, 'deleted', mode);
            made++;
          } else {
            await _done(q, 'error', mode, error: 'Could not delete in Tally: ${r.message ?? 'no answer'}');
            failed++;
          }
          continue;
        }
        if ((q['party_ledger'] ?? '').toString().trim().isEmpty) {
          await _done(q, 'error', mode,
              error: '${q['party_name']} has no Tally ledger name (Parties screen).');
          failed++;
          continue;
        }
        final lines = q['lines'] as List;
        if (lines.isEmpty || lines.any((l) => '${(l as Map)['item'] ?? ''}'.trim().isEmpty)) {
          await _done(q, 'error', mode, error: 'An item in this bill has no Tally name.');
          failed++;
          continue;
        }
        var action = q['tally_guid'] == null ? 'Create' : 'Alter';
        var r = await t.importVoucher(company, _voucher(q, f, action));
        // new outlet made in the app: create its ledger in this Tally company, then try again
        final ledger = '${q['party_ledger']}'.trim();
        if (!r.ok &&
            (r.message ?? '').toLowerCase().contains('not exist') &&
            (r.message ?? '').toLowerCase().contains(ledger.toLowerCase())) {
          billStatus.value = 'Bills into Tally ($dest): creating ledger "$ledger" in $company…';
          final made = await _makeLedger(t, company, ledger);
          if (made != null) {
            await _done(q, 'error', mode, error: 'Could not create the ledger "$ledger" in Tally: $made');
            failed++;
            continue;
          }
          r = await t.importVoucher(company, _voucher(q, f, action));
        }
        if (!r.ok && action == 'Create' && (r.message ?? '').toLowerCase().contains('exist')) {
          action = 'Alter'; // already made before (the app closed before saving the answer)
          r = await t.importVoucher(company, _voucher(q, f, action));
        }
        if (!r.ok) {
          final raw = t.lastRaw.trim();
          await _done(q, 'error', mode,
              error: r.message ?? (raw.length > 300 ? raw.substring(0, 300) : raw));
          failed++;
          continue;
        }
        String? no;
        try {
          no = await t.voucherNumber(company, remote, '${q['bill_date']}', masterId: r.lastId);
        } catch (_) {}
        await _done(q, 'sent', mode, vchNo: no, guid: remote);
        sent.add({'company': company, 'firm': q['firm_id'], 'ledger': ledger, 'date': '${q['bill_date']}'});
        made++;
      } catch (e) {
        await _done(q, 'error', mode, error: niceError(e));
        failed++;
      }
    }
    // show the new bills in the outlet app at once (only these outlets, only those days: very light)
    var shown = '';
    if (sent.isNotEmpty) {
      try {
        shown = await _readBack(t, sent, mode == 'test');
      } catch (e) {
        shown = 'outlet app: at the next sync (${niceError(e)})';
      }
    }
    return 'Bills into Tally ($dest) ${timeFmt.format(DateTime.now())}:  '
        '$made done${shown.isEmpty ? '' : '  ·  $shown'}'
        '${failed > 0 ? '  ·  $failed with a problem (see the order)' : ''}'
        '${waiting > 0 ? '  ·  $waiting waiting: open "${notOpen.join('", "')}" in Tally' : ''}'
        '${unitMsg.isEmpty ? '' : '  ·  $unitMsg'}';
  }
}
