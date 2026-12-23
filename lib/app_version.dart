import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'config.dart';
import 'updater.dart';

/// This app's version number, e.g. 60 (0 until it is read).
final appBuild = ValueNotifier<int>(0);

Future<int> readAppBuild() async {
  if (appBuild.value == 0) {
    try {
      appBuild.value = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
    } catch (_) {}
  }
  return appBuild.value;
}

DateTime? _reported;
String? _reportedFor; // the login it was reported for

/// Tells the database which version this phone / computer uses (for the owner's list), at most once an hour.
Future<void> reportVersion() async {
  final build = await readAppBuild();
  final platform = updatePlatform;
  final user = supabase.auth.currentUser?.id;
  if (build == 0 || platform == null || user == null) return;
  if (_reportedFor == user && _reported != null && DateTime.now().difference(_reported!) < const Duration(hours: 1)) return;
  try {
    await supabase.rpc('app_seen', params: {'p_platform': platform, 'p_build': build});
    _reported = DateTime.now();
    _reportedFor = user;
  } catch (_) {
    // no internet, or database update 33 not run yet
  }
}

/// "Restockk version 60"
class VersionText extends StatelessWidget {
  final TextStyle? style;
  const VersionText({super.key, this.style});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: appBuild,
        builder: (_, b, _) => Text(b == 0 ? appName : '$appName version $b', style: style),
      );
}

/// One login with its phones / computers, newest use first.
class LoginVersions {
  final String role, name;
  final List<({String platform, int build, DateTime seen})> devices;
  const LoginVersions(this.role, this.name, this.devices);

  bool get never => devices.isEmpty;
  int get build => never ? 0 : devices.first.build; // the device used last
  bool isOld(int latest) => !never && build < latest;
}

/// Groups the database rows (one per device) into one entry per login:
/// old versions first, then not opened yet, then up to date.
List<LoginVersions> groupVersions(List<Map<String, dynamic>> rows, int latest) {
  final by = <String, LoginVersions>{};
  for (final r in rows) {
    final l = by.putIfAbsent('${r['user_id']}', () => LoginVersions('${r['role']}', '${r['name'] ?? ''}', []));
    final seen = DateTime.tryParse('${r['seen_at'] ?? ''}');
    if (r['build'] == null || seen == null) continue;
    l.devices.add((platform: '${r['platform']}', build: (r['build'] as num).toInt(), seen: seen));
  }
  for (final l in by.values) {
    l.devices.sort((a, b) => b.seen.compareTo(a.seen));
  }
  int rank(LoginVersions l) => (l.role == 'party' ? 10 : 0) + (l.isOld(latest) ? 0 : (l.never ? 1 : 2));
  return by.values.toList()
    ..sort((a, b) {
      final c = rank(a).compareTo(rank(b));
      return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
}

/// Owner only: the version used by the store and by each outlet, and when they last opened the app.
class AppVersionsPage extends StatefulWidget {
  const AppVersionsPage({super.key});

  @override
  State<AppVersionsPage> createState() => _AppVersionsPageState();
}

class _AppVersionsPageState extends State<AppVersionsPage> {
  List<LoginVersions> _rows = [];
  int _latest = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _latest = await readAppBuild();
      try {
        final r = await latestRelease(updatePlatform ?? 'android');
        final b = (r?['build'] as num?)?.toInt() ?? 0;
        if (b > _latest) _latest = b;
      } catch (_) {}
      final rows = List<Map<String, dynamic>>.from(await supabase.rpc('app_versions_seen') as List);
      _rows = groupVersions(rows, _latest);
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('App versions'), actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
        ]),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
                : VersionList(rows: _rows, latest: _latest),
      );
}

class VersionList extends StatelessWidget {
  final List<LoginVersions> rows;
  final int latest;
  const VersionList({super.key, required this.rows, required this.latest});

  static const _roles = {'admin': 'Owner', 'store': 'Store', 'helper': 'Packer', 'party': 'Outlet'};

  @override
  Widget build(BuildContext context) {
    final now = rows.where((l) => !l.never && !l.isOld(latest)).length;
    final old = rows.where((l) => l.isOld(latest)).length;
    final never = rows.where((l) => l.never).length;
    return ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 24), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Newest version: $latest', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('$now updated  ·  $old on an old version  ·  $never not seen yet'),
            if (never > 0)
              Text('"Not seen yet" = version 59 or older, or not opened since version 60.',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
          ]),
        ),
      ),
      for (final l in rows) _tile(l),
    ]);
  }

  Widget _tile(LoginVersions l) {
    final color = l.never ? Colors.grey.shade600 : (l.isOld(latest) ? Colors.orange.shade800 : Colors.green.shade700);
    String dev(({String platform, int build, DateTime seen}) d) =>
        '${d.platform == 'windows' ? 'Computer' : 'Phone'} v${d.build}  ·  last opened ${when(d.seen.toIso8601String())}';
    return Card(
      child: ListTile(
        title: Text(l.name.isEmpty ? (_roles[l.role] ?? l.role) : l.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          _roles[l.role] ?? l.role,
          if (l.never) 'Not seen yet' else ...l.devices.take(3).map(dev),
        ].join('\n')),
        trailing: Text(l.never ? '–' : 'v${l.build}',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color)),
      ),
    );
  }
}
