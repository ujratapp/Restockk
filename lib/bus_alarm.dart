import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Outlet phone: alarm 15 minutes before the bus with their order reaches.
/// Set again every time the outlet's orders are loaded (the app checks every 20 seconds while open).
class BusAlarm {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false, _tried = false;
  static final Map<int, DateTime> _set = {};
  static final Set<int> _shown = {};

  static bool get supported => !kIsWeb && Platform.isAndroid;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'bus_arrival',
      'Bus arrival',
      channelDescription: 'Alarm 15 minutes before the bus with your order reaches',
      importance: Importance.max,
      priority: Priority.high,
      category: AndroidNotificationCategory.alarm,
      playSound: true,
      enableVibration: true,
    ),
  );

  static Future<void> init() async {
    if (!supported || _ready || _tried) return;
    _tried = true;
    try {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
          const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
      _ready = true;
      try {
        // asking needs the app on screen; in the background check this is skipped
        final a = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await a?.requestNotificationsPermission();
      } catch (_) {}
    } catch (e) {
      debugPrint('Bus alarm could not start: $e');
    }
  }

  /// owner: "time to pay" a local supplier
  static Future<void> alert(int id, String title, String body) async {
    if (!supported) return;
    await init();
    if (!_ready) return;
    try {
      await _plugin.show(
        id,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails('pay_alert', 'Supplier payments',
              channelDescription: 'Local supplier outstanding reached its limit',
              importance: Importance.high, priority: Priority.high),
        ),
      );
    } catch (e) {
      debugPrint('Pay alert: $e');
    }
  }

  /// phone notification when the store changes an order's status (approved, packed, sent…)
  static Future<void> notify(Map<String, dynamic> o, String text) async {
    if (!supported) return;
    await init();
    if (!_ready) return;
    final no = (o['order_no'] as num?)?.toInt() ?? 0;
    try {
      await _plugin.show(8000000 + no, 'ऑर्डर नंबर $no', text, _details);
    } catch (e) {
      debugPrint('Order notification: $e');
    }
  }

  static Future<void> sync(List<Map<String, dynamic>> orders) async {
    if (!supported) return;
    await init();
    if (!_ready) return;
    final now = DateTime.now().toUtc();
    for (final o in orders) {
      final no = (o['order_no'] as num?)?.toInt();
      if (no == null) continue;
      final id = 7000000 + no;
      final arr = DateTime.tryParse('${o['bus_arrival'] ?? ''}')?.toUtc();
      try {
        if (o['status'] != 'dispatched' || arr == null || !arr.isAfter(now)) {
          if (_set.remove(id) != null) await _plugin.cancel(id);
          continue;
        }
        final at = arr.subtract(const Duration(minutes: 15));
        final bus = [o['bus_name'], o['bus_no']].where((x) => x != null && '$x'.trim().isNotEmpty).join(' · ');
        const title = 'बस 15 मिनट में पहुँचेगी';
        final body = 'Order #$no${bus.isEmpty ? '' : ' · $bus'} · '
            '${DateFormat('h:mm a').format(arr.toLocal())} पर पहुँचेगी। सामान लेने के लिए तैयार रहें।';
        if (!at.isAfter(now)) {
          // less than 15 minutes left: tell once now
          if (_shown.add(id)) await _plugin.show(id, title, body, _details);
          continue;
        }
        if (_set[id] == at) continue;
        final when = tz.TZDateTime.from(at, tz.UTC);
        try {
          await _plugin.zonedSchedule(id, title, body, when, _details,
              androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
              uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
        } catch (_) {
          await _plugin.zonedSchedule(id, title, body, when, _details,
              androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
              uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
        }
        _set[id] = at;
      } catch (e) {
        debugPrint('Bus alarm for order $no: $e');
      }
    }
  }
}
