import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:workmanager/workmanager.dart';

import 'bus_alarm.dart';
import 'config.dart';

// =====================================================================
// Outlet phone, app CLOSED: Android wakes Restockk about every 15 minutes.
// It looks for orders the store has sent (dispatched), shows a notice once,
// and sets the alarm 15 minutes before the bus reaches.
// =====================================================================

const _task = 'restockk-bus-check';

@pragma('vm:entry-point')
void busCallbackDispatcher() {
  Workmanager().executeTask((task, input) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      try {
        await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
      } catch (_) {} // already started in this process
      await checkDispatchedOrders();
    } catch (_) {}
    return true;
  });
}

/// Start the 15-minute background check (outlet logins only).
Future<void> startBusBackground() async {
  if (!Platform.isAndroid) return;
  try {
    await Workmanager().initialize(busCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      _task,
      _task,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (_) {}
}

Future<void> stopBusBackground() async {
  if (!Platform.isAndroid) return;
  try {
    await Workmanager().cancelByUniqueName(_task);
  } catch (_) {}
}

Future<File> _seenFile() async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}bus_seen.json');

/// Also used while the app is open: notice once per dispatched order + bus alarms.
Future<void> checkDispatchedOrders() async {
  final sb = Supabase.instance.client;
  if (sb.auth.currentSession == null) return;
  final party = await sb.rpc('my_party');
  if (party == null) return; // not an outlet login
  final since = DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String();
  final orders = List<Map<String, dynamic>>.from(await sb
      .from('orders')
      .select('id, order_no, status, bus_name, bus_no, bus_driver_phone, bus_departure, bus_arrival, dispatched_at')
      .eq('party_id', '$party')
      .eq('status', 'dispatched')
      .gte('dispatched_at', since));
  final f = await _seenFile();
  final seen = <String>{};
  try {
    if (await f.exists()) seen.addAll(List<String>.from(jsonDecode(await f.readAsString()) as List));
  } catch (_) {}
  for (final o in orders) {
    final id = '${o['id']}';
    if (seen.contains(id)) continue;
    final bus = [o['bus_name'], o['bus_no']].where((x) => x != null && '$x'.trim().isNotEmpty).join(' · ');
    final arr = DateTime.tryParse('${o['bus_arrival'] ?? ''}')?.toLocal();
    String hm(DateTime d) => '${d.hour % 12 == 0 ? 12 : d.hour % 12}:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
    await BusAlarm.notify(o,
        'आपका सामान भेज दिया गया है 🚌${bus.isEmpty ? '' : ' $bus'}${arr == null ? '' : ' · ${hm(arr)} तक पहुँचेगा'}');
    seen.add(id);
  }
  await BusAlarm.sync(orders);
  // keep the list short
  final keep = seen.where((s) => orders.any((o) => '${o['id']}' == s)).toList();
  try {
    await f.writeAsString(jsonEncode(keep.isEmpty ? seen.take(50).toList() : keep));
  } catch (_) {}
}
