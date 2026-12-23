import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'config.dart';
import 'home.dart';

// =========================================================
// Self-update: every time WrapStock opens it checks the "app_versions" list.
// If a newer version is there: "Update now" downloads it and installs it.
//  - Windows: closes WrapStock, replaces the files, opens WrapStock again.
//  - Android: shows Android's normal "Update this app?" screen.
// =========================================================

String? get updatePlatform => Platform.isWindows ? 'windows' : (Platform.isAndroid ? 'android' : null);

bool _checking = false;

/// Windows: remove the "*.old" files left by the last update (called when WrapStock starts).
Future<void> cleanupOldUpdateFiles() async {
  if (!Platform.isWindows) return;
  try {
    final dir = Directory(File(Platform.resolvedExecutable).parent.path);
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.old')) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
}

/// Called once when the app opens. Silent when there is no update or no internet.
Future<void> checkForUpdate(BuildContext Function() contextOf) async {
  final key = updatePlatform;
  if (key == null || _checking) return;
  _checking = true;
  try {
    final info = await PackageInfo.fromPlatform();
    final mine = int.tryParse(info.buildNumber) ?? 0;
    final row = await latestRelease(key);
    if (row == null) return;
    final latest = (row['build'] as num).toInt();
    if (latest <= mine) return;
    if (row['owner_only'] == true) {
      // only the owner's phone / computer gets this one: wait until the login is known
      for (var k = 0; k < 30 && Me.realRole.isEmpty; k++) {
        await Future.delayed(const Duration(seconds: 1));
      }
      if (Me.realRole != 'admin') return;
    }
    String? lastFail;
    if (Platform.isWindows) {
      try {
        final tmp = await getTemporaryDirectory();
        final tried = File('${tmp.path}\\wrapstock_update_build.txt');
        final log = File('${tmp.path}\\wrapstock_update.log');
        if (await tried.exists() && (await tried.readAsString()).trim() == '$latest') {
          final text = await log.exists() ? (await log.readAsString()).trim() : '';
          lastFail = text.contains('OK')
              ? 'The new files were copied, but the old version still opened.'
              : (text.isEmpty ? 'The new files could not be put in place.' : text);
        }
      } catch (_) {}
    }
    final context = contextOf();
    if (!context.mounted) return;
    await showDialog(
      context: context,
      barrierDismissible: row['required'] != true,
      builder: (_) => _UpdateDialog(
        row: row,
        current: 'v${info.buildNumber}',
        lastFail: lastFail,
        folder: File(Platform.resolvedExecutable).parent.path,
      ),
    );
  } catch (_) {
    // no internet or no version list yet: just carry on
  } finally {
    _checking = false;
  }
}

class _UpdateDialog extends StatefulWidget {
  final Map<String, dynamic> row;
  final String current;
  final String? lastFail; // the last try to install this same version did not work
  final String folder;
  const _UpdateDialog({required this.row, required this.current, this.lastFail, this.folder = ''});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double? _progress; // null = not started
  String? _error;

  bool get _required => widget.row['required'] == true;

  Future<File> _download() async {
    final url = Uri.parse('${widget.row['url']}');
    final dir = await getTemporaryDirectory();
    final ext = Platform.isWindows ? 'zip' : 'apk';
    final file = File('${dir.path}${Platform.pathSeparator}wrapstock_update_${widget.row['build']}.$ext');
    // Resumes after a dropped connection (mobile data / Wi-Fi blips): up to 6 tries,
    // each one continuing from the bytes already saved.
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30);
    var got = 0, total = -1;
    if (await file.exists()) await file.delete();
    try {
      for (var attempt = 1;; attempt++) {
        try {
          var u = url;
          late HttpClientResponse res;
          for (var hop = 0; hop < 6; hop++) {
            final req = await client.getUrl(u);
            req.followRedirects = false;
            if (got > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$got-');
            res = await req.close().timeout(const Duration(seconds: 60));
            if (res.isRedirect && res.headers.value(HttpHeaders.locationHeader) != null) {
              await res.drain<void>();
              u = u.resolve(res.headers.value(HttpHeaders.locationHeader)!);
              continue;
            }
            break;
          }
          if (got > 0 && res.statusCode == 200) {
            got = 0; // server sent the whole file again: start the file over
          } else if (res.statusCode != 200 && res.statusCode != 206) {
            throw 'Download failed (error ${res.statusCode})';
          }
          if (total < 0) total = res.statusCode == 206 ? got + res.contentLength : res.contentLength;
          final sink = file.openWrite(mode: got > 0 ? FileMode.append : FileMode.write);
          try {
            await for (final chunk in res.timeout(const Duration(seconds: 45))) {
              sink.add(chunk);
              got += chunk.length;
              if (total > 0 && mounted) setState(() => _progress = got / total);
            }
          } finally {
            await sink.close();
          }
          if (total > 0 && got < total) throw 'incomplete';
          return file;
        } catch (e) {
          if (e is String && e.startsWith('Download failed')) rethrow;
          if (attempt >= 6) {
            throw 'The internet connection kept dropping during the download. '
                'Move to better signal / Wi-Fi and tap Update again.';
          }
          await Future.delayed(Duration(seconds: 2 * attempt));
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _update() async {
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      final file = await _download();
      if (Platform.isAndroid) {
        final r = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
        if (r.type != ResultType.done) {
          throw 'Could not open the installer. Allow "Install unknown apps" for Restockk and try again.';
        }
        if (mounted) Navigator.pop(context);
      } else if (Platform.isWindows) {
        await _installWindows(file);
      }
    } catch (e) {
      if (Platform.isWindows) {
        try {
          final tmp = await getTemporaryDirectory();
          await File('${tmp.path}\\wrapstock_update.log').writeAsString('ERROR $e\n', mode: FileMode.append);
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _progress = null;
          _error = '$e';
        });
      }
    }
  }

  /// Windows: unpack the update, then put the new files in place.
  /// Files of a running program cannot be overwritten but CAN be renamed, so each old file
  /// is renamed to "*.old" first (removed at the next start). No scripts are needed.
  Future<void> _installWindows(File zip) async {
    final exe = Platform.resolvedExecutable;
    final installDir = File(exe).parent.path;
    final tmp = await getTemporaryDirectory();
    final stage = Directory('${tmp.path}\\wrapstock_new');
    setState(() => _progress = 1);
    if (await stage.exists()) await stage.delete(recursive: true);
    await stage.create(recursive: true);
    final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final logFile = File('${tmp.path}\\wrapstock_update.log');
    await File('${tmp.path}\\wrapstock_update_build.txt').writeAsString('${widget.row['build']}');
    await logFile.writeAsString('Started ${DateTime.now()}\n');
    for (final f in archive) {
      // Windows zips use "\" and also list folders (names ending in "\"): skip folders
      final name = f.name.replaceAll('/', '\\');
      if (!f.isFile || name.isEmpty || name.endsWith('\\')) continue;
      final out = File('${stage.path}\\$name');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(f.content as List<int>);
    }
    // the zip may hold the files directly or inside one folder
    var src = stage.path;
    if (!await Directory('$src\\data').exists()) {
      final subs = stage.listSync().whereType<Directory>().toList();
      if (subs.isNotEmpty) src = subs.first.path;
    }
    if (!await File('$src\\wrapstock.exe').exists()) {
      throw 'The update file does not contain wrapstock.exe.';
    }
    final files = Directory(src).listSync(recursive: true).whereType<File>().toList();
    for (final f in files) {
      final rel = f.path.substring(src.length + 1);
      final target = File('$installDir\\$rel');
      await target.parent.create(recursive: true);
      if (await target.exists()) {
        try {
          await target.delete();
        } catch (_) {
          // a "*.old" from the last update can still be in use by a second open window: take a new name
          var old = File('${target.path}.old');
          for (var k = 2; await old.exists() && k < 50; k++) {
            try {
              await old.delete();
            } catch (_) {
              old = File('${target.path}.$k.old');
            }
          }
          await target.rename(old.path); // allowed even while in use
        }
      }
      await f.copy(target.path);
    }
    await logFile.writeAsString('OK copied ${files.length} files\n', mode: FileMode.append);
    await Process.start(exe, [], mode: ProcessStartMode.detached, workingDirectory: installDir);
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    // update details are not shown to users (owner's choice): only the version number
    const notes = '';
    final busy = _progress != null;
    return PopScope(
      canPop: !_required && !busy,
      child: AlertDialog(
        icon: const Icon(Icons.system_update, size: 40),
        title: Text('$appName v${widget.row['build']} is available'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('You have ${widget.current}.',
                  style: TextStyle(color: Colors.grey.shade700)),
              if (notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text("What's new", style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(notes),
              ],
              if (widget.lastFail != null) ...[
                const SizedBox(height: 10),
                Text('The last update did not install:\n${widget.lastFail}\n\n'
                    'Please close $appName and copy the new version into this folder by hand:\n${widget.folder}',
                    style: TextStyle(color: Colors.red.shade700)),
              ],
              if (_required) ...[
                const SizedBox(height: 10),
                Text('This update is required to keep using $appName.',
                    style: TextStyle(color: Colors.red.shade700)),
              ],
              if (busy) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: _progress == 0 ? null : _progress),
                const SizedBox(height: 4),
                Text(_progress == 0
                    ? 'Starting download…'
                    : _progress! >= 1
                        ? 'Installing…'
                        : 'Downloading ${(_progress! * 100).round()}%'),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
        actions: [
          if (!_required)
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('Later'),
            ),
          FilledButton.icon(
            onPressed: busy ? null : _update,
            icon: const Icon(Icons.download),
            label: const Text('Update now'),
          ),
        ],
      ),
    );
  }
}

// =========================================================
// Online builds: GitHub builds new versions and puts them at
// github.com/ujratapp/Restockk/releases. Each one has a small "version.json".
// The app takes whichever is newer: that, or the "app_versions" list
// (which "Publish app update" still fills, as before).
// =========================================================

const _onlineInfoUrl = 'https://github.com/ujratapp/Restockk/releases/latest/download/version.json';

/// Newest published version for [key] ('android', 'windows'...), or null.
Future<Map<String, dynamic>?> latestRelease(String key) async {
  Map<String, dynamic>? best;
  Object? listError;
  try {
    final r = await supabase
        .from('app_versions')
        .select()
        .eq('platform', key)
        .order('build', ascending: false)
        .limit(1)
        .maybeSingle();
    if (r != null) best = Map<String, dynamic>.from(r);
  } catch (e) {
    listError = e;
  }
  final online = await _onlineRelease(key);
  if (online != null &&
      (best == null || (online['build'] as int) > (best['build'] as num).toInt())) {
    best = online;
  }
  if (best == null && listError != null) throw listError;
  return best;
}

Future<Map<String, dynamic>?> _onlineRelease(String key) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(Uri.parse(_onlineInfoUrl));
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
    final url = (j['files'] as Map?)?[key];
    final build = j['build'];
    if (url == null || build is! num) return null;
    return {
      'platform': key,
      'version': '${j['version']}',
      'build': build.toInt(),
      'url': '$url',
      // first line "OWNER ONLY" = an update only for the owner's devices (outlets / store are not asked)
      'owner_only': '${j['notes'] ?? ''}'.trimLeft().toUpperCase().startsWith('OWNER ONLY'),
      'notes': '${j['notes'] ?? ''}'.trimLeft().toUpperCase().startsWith('OWNER ONLY')
          ? '${j['notes']}'.trimLeft().split('\n').skip(1).join('\n').trim()
          : j['notes'],
      'required': j['required'] == true,
    };
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}
