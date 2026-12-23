import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';

import 'config.dart';
import 'home.dart';
import 'order_share.dart' show sortAsChosen;
import 'slip.dart';

/// true if an approved order has no challan printed since its approval
bool needsPrint(Map<String, dynamic> o, DateTime since) {
  final approved = DateTime.tryParse('${o['approved_at'] ?? ''}');
  final printed = DateTime.tryParse('${o['printed_at'] ?? ''}');
  if (o['status'] != 'approved' || approved == null || approved.isBefore(since)) return false;
  return printed == null || printed.isBefore(approved);
}

/// Prints the challan by itself when an order is approved, also when it was approved on a phone.
/// Works on the Windows computer where a challan printer was chosen, while Restockk is open with the
/// store / owner login. An order is claimed in the database first, so two computers never both print it.
class AutoPrint {
  AutoPrint._();
  static final instance = AutoPrint._();

  Timer? _timer;
  bool _busy = false, _again = false;
  final Map<String, int> _tries = {};

  /// kept on this computer: "off", or the time from which approved orders are printed
  Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/auto_print.txt');

  Future<DateTime?> _since() async {
    final f = await _file();
    final t = await f.exists() ? (await f.readAsString()).trim() : '';
    if (t == 'off') return null;
    final first = DateTime.tryParse(t);
    if (first != null) return first;
    final now = DateTime.now().toUtc(); // first time: do not print old orders
    await f.writeAsString(now.toIso8601String());
    return now;
  }

  Future<bool> isOn() async => await _since() != null;

  Future<void> setOn(bool on) async =>
      (await _file()).writeAsString(on ? DateTime.now().toUtc().toIso8601String() : 'off');

  void start() {
    if (!Platform.isWindows) return;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => check());
    check();
  }

  Future<void> check() async {
    if (!Platform.isWindows || !Me.isStaff || Me.acting || supabase.auth.currentUser == null) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _run();
      } while (_again);
    } catch (_) {
      // no internet: tried again in 10 seconds
    } finally {
      _busy = false;
    }
  }

  Future<void> _run() async {
    var since = await _since();
    final printer = await savedPrinter();
    if (since == null || printer == null) return;
    // computer was off for long: older orders are printed by hand
    final oldest = DateTime.now().toUtc().subtract(const Duration(hours: 18));
    if (since.isBefore(oldest)) since = oldest;
    final rows = List<Map<String, dynamic>>.from(await supabase
        .from('orders')
        .select('id, status, approved_at, printed_at')
        .eq('status', 'approved')
        .gte('approved_at', since.toIso8601String())
        .order('approved_at'));
    for (final o in rows) {
      if (needsPrint(o, since) && (_tries['${o['id']}'] ?? 0) < 3) await _print(o, printer);
    }
  }

  Future<void> _print(Map<String, dynamic> o, Printer printer) async {
    final id = '${o['id']}';
    final approved = DateTime.parse('${o['approved_at']}').toUtc();
    // never earlier than the approval, even if this computer's clock is slow
    var at = DateTime.now().toUtc();
    if (!at.isAfter(approved)) at = approved.add(const Duration(seconds: 1));
    final mine = await supabase
        .from('orders')
        .update({'printed_at': at.toIso8601String()})
        .eq('id', id)
        .eq('status', 'approved')
        .or('printed_at.is.null,printed_at.lt."${approved.toIso8601String()}"')
        .select('id');
    if (mine.isEmpty) return; // another computer prints it
    _tries[id] = (_tries[id] ?? 0) + 1;
    var ok = false;
    try {
      final order = await supabase.from('orders').select('*, parties(name)').eq('id', id).single();
      final lines = List<Map<String, dynamic>>.from(
          await supabase.from('order_lines').select('*, items(name, unit, outlet_unit)').eq('order_id', id));
      sortAsChosen(lines);
      ok = await printSlipTo(printer, order, lines);
    } finally {
      // not printed: free it, so it is tried again (3 times)
      if (!ok) await supabase.from('orders').update({'printed_at': null}).eq('id', id);
    }
  }
}
