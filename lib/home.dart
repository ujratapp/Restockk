import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'alert.dart';
import 'auto_print.dart';
import 'app_lock.dart';
import 'app_version.dart';
import 'config.dart';
import 'items_page.dart';
import 'logins_page.dart';
import 'orders_page.dart';
import 'parties_page.dart';
import 'party_account.dart';
import 'party_orders.dart';
import 'password_page.dart';
import 'photos.dart' show cleanOldDispatchPhotos;
import 'shop_page.dart';
import 'tally_page.dart';
import 'tally_sync.dart';

/// Who is logged in (filled after login).
class Me {
  static String role = '';
  static String name = '';
  static String? partyId;
  static String partyName = '';
  static bool mustChange = false;
  static bool acting = false; // owner is viewing as someone else
  static String realRole = '';
  static VoidCallback? reloadHome;
  static bool get isStaff => role == 'admin' || role == 'store';
}

/// Loads the login's role and opens the right home screen.
class HomeGate extends StatefulWidget {
  const HomeGate({super.key});

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> {
  bool _loading = true;
  String? _error;
  Timer? _seen;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    Me.reloadHome = _load;
    _load();
    // which version this device uses, for the owner's list (sent at most once an hour)
    _life = AppLifecycleListener(onResume: reportVersion);
    _seen = Timer.periodic(const Duration(hours: 3), (_) => reportVersion());
  }

  @override
  void dispose() {
    _life.dispose();
    _seen?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      var me = Map<String, dynamic>.from(await supabase.rpc('whoami') as Map);
      if (me['role'] == null && me['has_admin'] != true) {
        // very first login of the owner
        await supabase.rpc('claim_admin', params: {'p_name': 'Owner'});
        me = Map<String, dynamic>.from(await supabase.rpc('whoami') as Map);
      }
      Me.role = me['active'] == false ? '' : '${me['role'] ?? ''}';
      Me.name = '${me['name'] ?? ''}';
      Me.partyId = me['party_id']?.toString();
      Me.partyName = '${me['party_name'] ?? ''}';
      Me.mustChange = me['must_change'] == true;
      Me.acting = me['acting'] == true;
      Me.realRole = '${me['real_role'] ?? ''}';
      TallySync.instance.paused = Me.acting;
      reportVersion();
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_error != null) {
      return _Message(text: 'Could not open: $_error', button: 'Try again', onTap: _load);
    }
    if (Me.mustChange && Me.role.isNotEmpty) {
      return ChangePasswordPage(first: true, onDone: _load);
    }
    final Widget shell;
    switch (Me.role) {
      case 'admin':
      case 'store':
        shell = const StoreShell();
      case 'helper':
        shell = const OrdersPage(helper: true);
      case 'party':
        shell = const PartyShell();
      case 'unit':
        return const _Message(text: 'The spice unit and local suppliers are now in the separate Workship app.');
      default:
        return const _Message(text: 'This login has no access yet. Ask the owner to give you access.');
    }
    final keyed = KeyedSubtree(key: ValueKey('${Me.role}|${Me.partyId}'), child: shell);
    if (!Me.acting) return keyed;
    final who = Me.role == 'party' ? Me.partyName : (roleNames[Me.role] ?? Me.role);
    return Column(children: [
      Material(
        color: Colors.deepOrange.shade700,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
            child: Row(children: [
              const Icon(Icons.visibility, color: Colors.white),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Viewing as: $who',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis),
              ),
              TextButton(
                onPressed: () => viewAsDialog(context),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                child: const Text('Switch', style: TextStyle(color: Colors.white)),
              ),
              FilledButton.tonal(
                onPressed: () => switchView(context, null),
                style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6)),
                child: const Text('Back to Owner'),
              ),
            ]),
          ),
        ),
      ),
      // the bar above already took the phone's status-bar space: don't leave it empty again below
      Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: keyed)),
    ]);
  }
}

/// Owner only: act as another role / outlet (null = back to owner).
Future<void> switchView(BuildContext context, String? role, [String? partyId]) async {
  try {
    await supabase.rpc('act_as', params: {'p_role': role, 'p_party': partyId});
    Me.reloadHome?.call();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(niceError(e))));
    }
  }
}

/// Owner only: choose whose app to see.
Future<void> viewAsDialog(BuildContext context) async {
  List<Map<String, dynamic>> parties = [];
  try {
    // read the outlet list as owner (works while viewing as someone else too)
    parties = List<Map<String, dynamic>>.from(await supabase.rpc('act_parties'));
  } catch (_) {}
  if (!context.mounted) return;
  final search = TextEditingController();
  final picked = await showDialog<(String?, String?)>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final words = search.text.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
        final shown = parties.where((p) => words.every('${p['name']}'.toLowerCase().contains)).toList();
        return AlertDialog(
          title: const Text('View the app as'),
          content: SizedBox(
            width: 420,
            height: 520,
            child: Column(children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                ActionChip(
                    avatar: const Icon(Icons.verified_user_outlined),
                    label: const Text('Owner (me)'),
                    onPressed: () => Navigator.pop(c, (null, null))),
                ActionChip(
                    avatar: const Icon(Icons.store_outlined),
                    label: const Text('Store manager'),
                    onPressed: () => Navigator.pop(c, ('store', null))),
                ActionChip(
                    avatar: const Icon(Icons.inventory_outlined),
                    label: const Text('Packer'),
                    onPressed: () => Navigator.pop(c, ('helper', null))),
              ]),
              const Divider(height: 24),
              TextField(
                controller: search,
                onChanged: (_) => set(() {}),
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search), hintText: 'Or an outlet: search', isDense: true),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(children: [
                  for (final p in shown)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.storefront_outlined),
                      title: Text('${p['name']}'),
                      onTap: () => Navigator.pop(c, ('party', '${p['id']}')),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        );
      },
    ),
  );
  if (picked == null || !context.mounted) return;
  await switchView(context, picked.$1, picked.$2);
}

class _Message extends StatelessWidget {
  final String text;
  final String? button;
  final VoidCallback? onTap;
  const _Message({required this.text, this.button, this.onTap});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text(appName), actions: const [LogoutButton()]),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
              if (button != null) ...[
                const SizedBox(height: 16),
                FilledButton(onPressed: onTap, child: Text(button!)),
              ],
            ]),
          ),
        ),
      );
}

class LogoutButton extends StatelessWidget {
  const LogoutButton({super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Change password / Log out',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.account_circle_outlined),
            if (MediaQuery.sizeOf(context).width >= 600) ...[
              const SizedBox(width: 6),
              Text(Me.name.isEmpty ? 'Account' : Me.name),
            ],
            const Icon(Icons.arrow_drop_down),
          ]),
        ),
        onSelected: (v) async {
          if (v == 'view') {
            viewAsDialog(context);
            return;
          }
          if (v == 'pass') {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChangePasswordPage()));
            return;
          }
          if (v == 'lock') {
            appLockDialog(context);
            return;
          }
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Log out?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Stay')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Log out')),
              ],
            ),
          );
          if (ok == true) await supabase.auth.signOut();
        },
        itemBuilder: (_) => [
          if (Me.realRole == 'admin')
            const PopupMenuItem(
                value: 'view', child: ListTile(leading: Icon(Icons.visibility_outlined), title: Text('View as…'))),
          const PopupMenuItem(value: 'pass', child: ListTile(leading: Icon(Icons.password), title: Text('Change password'))),
          const PopupMenuItem(value: 'lock', child: ListTile(leading: Icon(Icons.fingerprint), title: Text('Fingerprint lock'))),
          const PopupMenuItem(value: 'out', child: ListTile(leading: Icon(Icons.logout), title: Text('Log out'))),
          const PopupMenuItem(
              enabled: false, height: 32, child: Center(child: VersionText(style: TextStyle(fontSize: 12.5, color: Colors.black54)))),
        ],
      );
}

/// Who is logged in, change password, log out.
class AccountPage extends StatelessWidget {
  const AccountPage({super.key});

  Future<void> _logout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Log out?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Stay')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Log out')),
        ],
      ),
    );
    if (ok == true) await supabase.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final email = supabase.auth.currentUser?.email ?? '';
    final login = email.contains('@') ? email.split('@').first : email;
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.account_circle, size: 40),
            title: Text(Me.name.isEmpty ? login : Me.name, style: const TextStyle(fontSize: 18)),
            subtitle: Text('Login: $login'),
          ),
        ),
        const SizedBox(height: 12),
        if (Me.realRole == 'admin')
          Card(
            child: ListTile(
              leading: const Icon(Icons.visibility_outlined),
              title: const Text('View as…'),
              subtitle: const Text('See the app as the store manager, packer, unit or any outlet'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => viewAsDialog(context),
            ),
          ),
        if (Me.realRole == 'admin' && !Me.acting)
          Card(
            child: ListTile(
              leading: const Icon(Icons.system_update_alt),
              title: const Text('App versions'),
              subtitle: const Text('Which version the store and each outlet is using'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AppVersionsPage())),
            ),
          ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.password),
            title: const Text('Change password'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChangePasswordPage())),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.fingerprint),
            title: const Text('Fingerprint lock'),
            subtitle: const Text('Ask for the fingerprint when the app opens (this phone)'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => appLockDialog(context),
          ),
        ),
        Card(
          child: ListTile(
            leading: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
            title: Text('Log out', style: TextStyle(color: Theme.of(context).colorScheme.error)),
            onTap: () => _logout(context),
          ),
        ),
        const SizedBox(height: 16),
        Center(child: VersionText(style: TextStyle(color: Colors.grey.shade700))),
      ]),
    );
  }
}

/// Store manager / owner: Orders, Items, Parties (+ Logins for the owner)
class StoreShell extends StatefulWidget {
  const StoreShell({super.key});

  @override
  State<StoreShell> createState() => _StoreShellState();
}

class _StoreShellState extends State<StoreShell> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    AutoPrint.instance.start(); // challan on approval, where a printer was chosen
    TallySync.instance.start(); // automatic Tally sync, if switched on for this computer
    cleanOldDispatchPhotos(); // bus/boxes photos older than 7 days are not needed
  }

  @override
  Widget build(BuildContext context) {
    final pages = <(IconData, String, Widget)>[
      (Icons.receipt_long_outlined, 'Orders', const OrdersPage()),
      (Icons.inventory_2_outlined, 'Items', const ItemsPage()),
      (Icons.storefront_outlined, 'Parties', const PartiesPage()),
      if (Platform.isWindows) (Icons.sync_alt, 'Tally', const TallyPage()),
      if (Me.role == 'admin') (Icons.key_outlined, 'Logins', const LoginsPage()),
      (Icons.account_circle_outlined, 'Account', const AccountPage()),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final body = IndexedStack(index: _tab, children: [for (final p in pages) p.$3]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            labelType: NavigationRailLabelType.all,
            onDestinationSelected: (i) => setState(() => _tab = i),
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Icon(Icons.inventory_2, color: Theme.of(context).colorScheme.primary, size: 32),
            ),
            destinations: [
              for (final p in pages) NavigationRailDestination(icon: Icon(p.$1), label: Text(p.$2)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [for (final p in pages) NavigationDestination(icon: Icon(p.$1), label: p.$2)],
      ),
    );
  }
}

/// Outlet / franchise: Shop, My orders, My account
class PartyShell extends StatefulWidget {
  const PartyShell({super.key});

  @override
  State<PartyShell> createState() => _PartyShellState();
}

class _PartyShellState extends State<PartyShell> with WidgetsBindingObserver {
  int _tab = 0;
  bool _ordering = false; // outlet is filling an order: bottom buttons hidden for more space
  final _ordersKey = GlobalKey<PartyOrdersPageState>();

  // ---- credit limit reminder: when the app opens, comes back, and every 2 hours ----
  double? _limit;
  double _due = 0;
  DateTime? _lastShown;
  Timer? _creditTimer;
  bool get _over => _limit != null && _limit! > 0 && _due >= _limit!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.delayed(const Duration(seconds: 2), () => _checkCredit(force: true));
    _creditTimer = Timer.periodic(const Duration(hours: 2), (_) => _checkCredit(force: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _creditTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkCredit();
  }

  Future<void> _checkCredit({bool force = false}) async {
    try {
      final r = await supabase.rpc('my_credit') as Map?;
      if (r == null || !mounted) return;
      setState(() {
        _limit = r['limit'] == null ? null : n(r['limit']);
        _due = n(r['outstanding']);
      });
      // remind again on coming back only if the last reminder was 30+ minutes ago
      final recent = _lastShown != null && DateTime.now().difference(_lastShown!).inMinutes < 30;
      if (!_over || (!force && recent) || !mounted) return;
      _lastShown = DateTime.now();
      ding();
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, size: 40, color: Colors.red.shade700),
          title: const Text('Credit limit reached'),
          content: Text('Your outlet has reached the credit limit of ${rs(_limit)}.\n\n'
              'Amount due: ${rs(_due)}\n\nKindly make the payment.'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(c);
                setState(() => _tab = 2);
              },
              child: const Text('See my account'),
            ),
            FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK')),
          ],
        ),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      ShopPage(
        onOrdered: () {
          setState(() => _tab = 1);
          _ordersKey.currentState?.reload();
        },
        onOrdering: (v) {
          if (mounted && v != _ordering) setState(() => _ordering = v);
        },
      ),
      PartyOrdersPage(key: _ordersKey),
      const PartyAccountPage(),
    ];
    return Scaffold(
      body: Column(children: [
        if (_over)
          Material(
            color: Colors.red.shade700,
            child: SafeArea(
              bottom: false,
              child: InkWell(
                onTap: () => setState(() => _tab = 2),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.white),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Credit limit ${rs(_limit)} reached · Due ${rs(_due)} · Kindly make the payment',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        Expanded(child: IndexedStack(index: _tab, children: pages)),
      ]),
      // big clear Hindi buttons for kitchen staff (DayClose style)
      bottomNavigationBar: _tab == 0 && _ordering
          ? null
          : _PartyNav(
        tab: _tab,
        onTap: (i) {
          setState(() => _tab = i);
          if (i == 1) _ordersKey.currentState?.reload();
        },
      ),
    );
  }
}


class _PartyNav extends StatelessWidget {
  final int tab;
  final ValueChanged<int> onTap;
  const _PartyNav({required this.tab, required this.onTap});

  static const _items = [
    (Icons.add_shopping_cart_rounded, 'नए ऑर्डर के लिए क्लिक करें', 'Click for New Order'),
    (Icons.local_shipping_outlined, 'मेरे ऑर्डर', 'My Orders'),
    (Icons.receipt_long_outlined, 'मेरे बिल और खाता', 'My Bills & Account'),
  ];

  @override
  Widget build(BuildContext context) {
    const teal = Color(0xFF2F6FB0), muted = Color(0xFF5B6675);
    return Material(
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFE2E6EC)))),
          child: Row(children: [
            for (var i = 0; i < _items.length; i++)
              Expanded(
                child: InkWell(
                  onTap: () => onTap(i),
                  child: SizedBox(
                    height: 88,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Container(
                        width: 56,
                        height: 32,
                        decoration: BoxDecoration(
                          color: i == tab ? const Color(0xFFEAF1F8) : Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(_items[i].$1, color: i == tab ? teal : muted),
                      ),
                      const SizedBox(height: 2),
                      Text(_items[i].$2,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, height: 1.15, fontWeight: i == tab ? FontWeight.w700 : FontWeight.w600,
                              color: i == tab ? teal : muted)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(_items[i].$3,
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, height: 1.1, color: i == tab ? teal : muted)),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
