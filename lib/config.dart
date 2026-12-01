import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Restockk's own database (Supabase, Mumbai). The publishable key is safe inside the app:
// row security in the database decides what each login can see.
const supabaseUrl = 'https://apzbjbkgjkmajbnhsxtj.supabase.co';
const supabaseKey = 'sb_publishable_m5ZEf_5uO4jXj6a-fWB2Jw_KuT0pG4X';

/// Name shown in the app.
const appName = 'Restockk';
const appTagline = "Wrapstick's Ordering App";

/// Logins without an email (e.g. "qsr") become qsr@wrapstock.app behind the scenes.
const loginDomain = 'wrapstock.app';
String loginEmail(String user) {
  final u = user.trim().toLowerCase();
  return u.contains('@') ? u : '$u@$loginDomain';
}

String shortLogin(String? email) {
  final e = (email ?? '').toLowerCase();
  return e.endsWith('@$loginDomain') ? e.substring(0, e.length - loginDomain.length - 1) : e;
}

final supabase = Supabase.instance.client;

final money = NumberFormat('#,##,##0.##', 'en_IN');
String rs(dynamic v) => '₹${money.format(n(v))}';
double n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// Quantity without useless decimals: 5, 2.5, 0.25
String qty(dynamic v) {
  final d = n(v);
  return d == d.roundToDouble() ? d.toInt().toString() : d.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');
}

final dayFmt = DateFormat('dd MMM yyyy');
final timeFmt = DateFormat('dd MMM, hh:mm a');
String when(dynamic iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  return d == null ? '' : timeFmt.format(d.toLocal());
}

/// Order status words and colours, same everywhere
const statusLabel = {
  'placed': 'New',
  'approved': 'Approved',
  'packed': 'Packed',
  'dispatched': 'Dispatched',
  'rejected': 'Rejected',
  'cancelled': 'Cancelled',
};

/// Short readable error for the screen
String niceError(Object e) {
  if (e is PostgrestException) return e.message;
  if (e is AuthException) return e.message;
  final s = e.toString();
  if (s.contains('SocketException') || s.contains('Failed host lookup')) {
    return 'No internet. Check the connection and try again.';
  }
  return s.replaceFirst('Exception: ', '');
}
