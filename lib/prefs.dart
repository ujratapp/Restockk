import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Small settings kept on this device only (not in the database).
class Prefs {
  /// Packer / helper: show product names in Hindi.
  static final hindi = ValueNotifier<bool>(false);

  static File? _file;
  static Map<String, dynamic> _data = {};

  static Future<void> load() async {
    if (kIsWeb) return;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}${Platform.pathSeparator}restockk_prefs.json');
      if (await _file!.exists()) {
        _data = Map<String, dynamic>.from(jsonDecode(await _file!.readAsString()) as Map);
      }
      hindi.value = _data['hindi'] == true;
    } catch (_) {}
  }

  /// a saved text value (e.g. the sender name for the WhatsApp share)
  static String text(String key) => '${_data[key] ?? ''}';
  static Future<void> setText(String key, String v) async {
    _data[key] = v;
    try {
      await _file?.writeAsString(jsonEncode(_data));
    } catch (_) {}
  }

  static Future<void> setHindi(bool v) async {
    hindi.value = v;
    _data['hindi'] = v;
    try {
      await _file?.writeAsString(jsonEncode(_data));
    } catch (_) {}
  }
}

/// Product name for the packer: Hindi when switched on and known.
String packName(Map? it) {
  if (it == null) return '';
  final hi = '${it['name_hi'] ?? ''}'.trim();
  return Prefs.hindi.value && hi.isNotEmpty ? hi : '${it['name'] ?? ''}';
}
