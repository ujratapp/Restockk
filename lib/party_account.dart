import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:open_filex/open_filex.dart';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'config.dart';
import 'tally_sync.dart';
import 'home.dart';
import 'invoice_pdf.dart';
import 'orders_page.dart' show OrderDetailPage;

/// Ledger of one outlet (from Tally): amount due, credit limit, bills (with items) and payments,
/// running balance, PDF statement and PDF of each bill.
/// Outlet app: their own account. Store: pass [partyId] (+ name) to see any outlet.
class PartyAccountPage extends StatefulWidget {
  final String? partyId;
  final String? partyName;
  final bool showAppBar;
  const PartyAccountPage({super.key, this.partyId, this.partyName, this.showAppBar = true});

  @override
  State<PartyAccountPage> createState() => _PartyAccountPageState();
}

class _PartyAccountPageState extends State<PartyAccountPage> {
  List<Map<String, dynamic>> _entries = [];
  List<Map<String, dynamic>> _balances = [];
  double? _limit;
  bool _loading = true;
  String? _error;
  String _show = 'all'; // all / bills / payments
  bool _test = false; // trial period: bills from the TEST companies
  String? _ledgerFirm; // firm shown in the Ledger view
  Map<String, dynamic> _billParty = {}; // ledger name + state for the bill PDF

  String get _name => widget.partyName ?? Me.partyName;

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
      try {
        _billParty = Map<String, dynamic>.from(
            (await supabase.rpc('party_bill_info', params: {'p_party': widget.partyId})) as Map? ?? {});
      } catch (_) {
        _billParty = {}; // database update 19 not run yet
      }
      try {
        _test = (await supabase.rpc('party_test_bills', params: {'p_party': widget.partyId})) == true;
      } catch (_) {
        _test = false; // database update 18 not run yet
      }
      var q1 = supabase
          .from(_test ? 'party_entries_test' : 'party_entries')
          .select('*, firms(name, tally_company, print_name, print_address, print_show_hsn, sales_ledger)');
      var q2 = supabase
          .from(_test ? 'party_balances_test' : 'party_balances')
          .select('*, firms(name, tally_company, print_name, print_address, print_show_hsn, sales_ledger)');
      // ledger: this financial year (bill details / PDFs only for the last 30 days)
      final now = DateTime.now();
      final yearStart = DateTime(now.month >= 4 ? now.year : now.year - 1, 4, 1);
      q1 = q1.gte('vch_date', yearStart.toIso8601String().substring(0, 10));
      // always show ONE outlet's account: the outlet opened by staff, or this login's own outlet
      final pid = widget.partyId ?? Me.partyId;
      if (pid == null || pid.isEmpty) {
        throw Exception('No outlet selected on this device. Use "Switch" to choose the outlet again.');
      }
      q1 = q1.eq('party_id', pid);
      q2 = q2.eq('party_id', pid);
      final res = await Future.wait<dynamic>([
        q1.order('vch_date', ascending: false).order('synced_at', ascending: false).limit(1000),
        q2,
        widget.partyId == null
            ? supabase.rpc('my_credit')
            : supabase.from('parties').select('credit_limit').eq('id', widget.partyId!).maybeSingle(),
      ]);
      _entries = List<Map<String, dynamic>>.from(res[0] as List);
      _balances = List<Map<String, dynamic>>.from(res[1] as List);
      final c = res[2] as Map?;
      final l = c == null ? null : (c['limit'] ?? c['credit_limit']);
      _limit = l == null ? null : n(l);
    } catch (e) {
      _error = niceError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  bool _tallyBusy = false;

  /// Store / owner: the store computer reads only this outlet's bills and payments (whole year).
  Future<void> _refreshFromTally() async {
    setState(() => _tallyBusy = true);
    final msg = ScaffoldMessenger.of(context);
    try {
      await TallySync.instance.askRange(partyId: widget.partyId);
      msg.showSnackBar(const SnackBar(content: Text('Asked the store computer to read this outlet from Tally…')));
      String st = '';
      for (var i = 0; i < 40; i++) {
        await Future.delayed(const Duration(seconds: 5));
        st = '${(await supabase.from('settings').select().eq('key', 'entries_request_status').maybeSingle())?['value'] ?? ''}';
        if (st.startsWith('Done') || st.startsWith('Problem')) break;
      }
      if (!mounted) return;
      msg.showSnackBar(SnackBar(
          content: Text(st.startsWith('Done') || st.startsWith('Problem')
              ? st
              : 'The store computer has not answered yet (is it on with Restockk and Tally open?)')));
      await _load();
    } catch (e) {
      msg.showSnackBar(SnackBar(content: Text(niceError(e))));
    } finally {
      if (mounted) setState(() => _tallyBusy = false);
    }
  }

  double get _outstanding => _balances.fold(0, (t, b) => t + n(b['outstanding']));

  DateTime? get _syncedAt {
    DateTime? d;
    for (final b in _balances) {
      final x = DateTime.tryParse('${b['synced_at']}');
      if (x != null && (d == null || x.isAfter(d))) d = x;
    }
    return d;
  }

  /// balance after each entry, worked back from today's amount due
  Map<String, double> get _running {
    final out = <String, double>{};
    var bal = _outstanding;
    for (final e in _entries) {
      out['${e['id']}'] = bal;
      bal -= n(e['debit']) - n(e['credit']);
    }
    return out;
  }

  // ---------------- PDFs ----------------

  /// The statement in the same layout as Tally's "Ledger Account" print, one per firm.
  Future<Uint8List> _statementPdf(PdfPageFormat format) {
    final now = DateTime.now();
    final yearStart = DateTime(now.month >= 4 ? now.year : now.year - 1, 4, 1);
    return tallyLedgerPdf(
      sections: [
        for (final b in _balances)
          {
            'firm': b['firms'],
            'closing': n(b['outstanding']),
            'entries': [for (final e in _entries) if (e['firm_id'] == b['firm_id']) e],
          },
      ],
      partyName: '${_billParty['ledger'] ?? _name}',
      partyAddress: '${_billParty['address'] ?? ''}',
      partyPhone: '${_billParty['phone'] ?? ''}',
      from: yearStart,
      to: now,
      note: _test ? 'TRIAL - from the TEST companies' : '',
    );
  }

  /// The bill in the same layout as the firm's Tally invoice print (data as read from Tally).
  Future<Uint8List> _billPdf(Map<String, dynamic> e) => tallyInvoicePdf(
        firm: Map<String, dynamic>.from((e['firms'] as Map?) ?? {}),
        bill: e,
        partyName: '${_billParty['ledger'] ?? _name}',
        partyState: '${_billParty['state'] ?? ''}',
      );

  // ---------------- screens ----------------

  static const _ownBillPdf = true; // Tally-layout PDF

  // bill details and PDFs are kept for the last 30 days only
  static bool _recent(Map<String, dynamic> e) =>
      !DateTime.parse('${e['vch_date']}').isBefore(DateTime.now().subtract(const Duration(days: 30)));

  /// The ledger as in Tally ("Ledger Account"): one firm at a time, opening balance, every bill and
  /// payment with Dr/Cr, running balance, totals and closing balance.
  Widget _ledgerView() {
    if (_balances.isEmpty && _entries.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: Text('The ledger will show here after the next Tally sync.')),
      );
    }
    final firms = <String, Map<String, dynamic>>{
      for (final b in _balances) '${b['firm_id']}': {'firm': b['firms'] ?? {}, 'closing': n(b['outstanding'])},
    };
    for (final e in _entries) {
      firms.putIfAbsent('${e['firm_id']}', () => {'firm': e['firms'] ?? {}, 'closing': 0.0});
    }
    final ids = firms.keys.toList();
    final sel = ids.contains(_ledgerFirm) ? _ledgerFirm! : ids.first;
    final firm = Map<String, dynamic>.from(firms[sel]!['firm'] as Map);
    final closing = n(firms[sel]!['closing']);
    final rows = [for (final e in _entries) if ('${e['firm_id']}' == sel) e]
      ..sort((a, b) => '${a['vch_date']}'.compareTo('${b['vch_date']}'));
    final dr = rows.fold<double>(0, (t, e) => t + n(e['debit']));
    final cr = rows.fold<double>(0, (t, e) => t + n(e['credit']));
    final opening = closing - dr + cr;
    final now = DateTime.now();
    final yearStart = DateTime(now.month >= 4 ? now.year : now.year - 1, 4, 1);
    final d = DateFormat('d-MMM-yy');
    final m2 = NumberFormat('#,##,##0.00', 'en_IN'); // as in Tally
    String amt(double v) => v == 0 ? '' : m2.format(v);
    String bal(double v) => v == 0 ? '0.00' : '${m2.format(v.abs())} ${v >= 0 ? 'Dr' : 'Cr'}';
    final firmName = '${(firm['print_name'] ?? '').toString().isNotEmpty ? firm['print_name'] : (firm['name'] ?? '')}';
    const ink = Color(0xFF222222), grey = Color(0xFF717171);
    const zebra = Color(0xFFF4F4F4);

    // phone: date goes under the particulars and the number columns are narrower, so it all fits
    final phone = MediaQuery.of(context).size.width < 600;
    final wNum = phone ? 72.0 : 100.0;
    final wBal = phone ? 88.0 : 120.0;
    final fs = phone ? 11.5 : 13.0;
    final numSt = TextStyle(fontSize: fs, color: ink, fontFeatures: const [FontFeature.tabularFigures()]);
    final small = TextStyle(fontSize: phone ? 10.5 : 12, color: grey);

    var i = 0;
    Widget row({
      required String date,
      required String drcr,
      required String title,
      String sub = '',
      double debit = 0,
      double credit = 0,
      String balance = '',
      bool bold = false,
      Color? bg,
      VoidCallback? onTap,
    }) {
      final k = i;
      i += 1;
      final Color color = bg ?? (k.isOdd ? zebra : Colors.white);
      final dateText = [date, drcr].where((x) => x.isNotEmpty).join('  ');
      return Material(
        color: color,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: phone ? 8 : 12, vertical: phone ? 7 : 9),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (!phone) SizedBox(width: 96, child: Text(dateText, style: small)),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: fs + 0.5, fontWeight: FontWeight.w700, color: ink)),
                  if (phone && dateText.isNotEmpty) Text(dateText, style: small),
                  if (sub.isNotEmpty) Text(sub, style: small, maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
              SizedBox(
                width: wNum,
                child: Text(amt(debit),
                    textAlign: TextAlign.right, style: numSt.copyWith(fontWeight: bold ? FontWeight.w700 : null)),
              ),
              SizedBox(
                width: wNum,
                child: Text(amt(credit),
                    textAlign: TextAlign.right, style: numSt.copyWith(fontWeight: bold ? FontWeight.w700 : null)),
              ),
              SizedBox(
                width: wBal,
                child: Text(balance, textAlign: TextAlign.right, style: numSt.copyWith(color: grey)),
              ),
            ]),
          ),
        ),
      );
    }

    Widget head(String t, {double? w, TextAlign a = TextAlign.right}) {
      final x = Text(t, textAlign: a, style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700, color: ink));
      return w == null ? Expanded(child: x) : SizedBox(width: w, child: x);
    }

    var run = opening;
    final body = <Widget>[
      // heading, as on Tally's ledger print
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
        child: Column(children: [
          Text(firmName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: ink)),
          Text('${_billParty['ledger'] ?? _name}', style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
          Text('Ledger Account', style: small),
          Text('${d.format(yearStart)} to ${d.format(now)}', style: small),
        ]),
      ),
      Container(
        padding: EdgeInsets.symmetric(horizontal: phone ? 8 : 12, vertical: 8),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: ink), bottom: BorderSide(color: ink))),
        child: Row(children: [
          if (!phone) head('Date', w: 96, a: TextAlign.left),
          head('Particulars', a: TextAlign.left),
          head('Debit', w: wNum),
          head('Credit', w: wNum),
          head('Balance', w: wBal),
        ]),
      ),
      row(
        date: d.format(yearStart),
        drcr: opening > 0 ? 'Cr' : (opening < 0 ? 'Dr' : ''),
        title: 'Opening Balance',
        debit: opening > 0 ? opening : 0,
        credit: opening < 0 ? -opening : 0,
        balance: bal(opening),
        bold: true,
      ),
    ];
    for (final e in rows) {
      final dv = n(e['debit']), cv = n(e['credit']);
      run += dv - cv;
      var part = '${e['particulars'] ?? ''}'.trim();
      if (part.isEmpty) part = dv > 0 ? '${firm['sales_ledger'] ?? 'Sales'}' : '${e['vch_type'] ?? ''}';
      final isBill = dv > 0 && _recent(e) && (e['items'] as List?)?.isNotEmpty == true;
      body.add(row(
        date: d.format(DateTime.parse('${e['vch_date']}')),
        drcr: dv > 0 ? 'Cr' : 'Dr',
        title: part,
        sub: '${e['vch_type'] ?? ''} · No. ${e['vch_no'] ?? '-'}${isBill ? ' · tap for bill' : ''}',
        debit: dv,
        credit: cv,
        balance: bal(run),
        onTap: isBill ? () => _openBill(e) : null,
      ));
    }
    final totDr = dr + (opening > 0 ? opening : 0);
    final totCr = cr + (opening < 0 ? -opening : 0);
    body.addAll([
      Container(height: 1, color: ink),
      row(date: '', drcr: '', title: 'Total', debit: totDr, credit: totCr, bold: true, bg: Colors.white),
      row(
        date: '',
        drcr: closing >= 0 ? 'Dr' : 'Cr',
        title: 'Closing Balance',
        debit: closing < 0 ? -closing : 0,
        credit: closing > 0 ? closing : 0,
        bold: true,
        bg: const Color(0xFFFFE8EC),
      ),
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (ids.length > 1)
        Wrap(spacing: 8, children: [
          for (final id in ids)
            ChoiceChip(
              label: Text('${(firms[id]!['firm'] as Map)['name'] ?? ''}'),
              selected: id == sel,
              onSelected: (_) => setState(() => _ledgerFirm = id),
            ),
        ]),
      const SizedBox(height: 6),
      Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => _statementTo('save'),
            icon: const Icon(Icons.download_rounded),
            label: const Text('Download PDF'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => _statementTo('share'),
            icon: const Icon(Icons.share_outlined),
            label: const Text('Share'),
          ),
        ),
      ]),
    ]);
  }

  void _openBill(Map<String, dynamic> e) {
    final recent = _recent(e);
    final items = recent ? List<Map<String, dynamic>>.from((e['items'] as List?) ?? []) : <Map<String, dynamic>>[];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (c, scroll) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
          Text('${e['vch_type']} No. ${e['vch_no'] ?? ''}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          Text([
            dayFmt.format(DateTime.parse('${e['vch_date']}')),
            '${e['firms']?['name'] ?? ''}',
            if (e['reference'] != null) 'Order ${e['reference']}',
          ].join('  ·  ')),
          const SizedBox(height: 12),
          if (!recent)
            const Text('Bill details are kept for 30 days. For this older bill please contact the store.')
          else if (items.isEmpty)
            const Text('No item details in this entry.'),
          for (final i in items)
            if (i['charge'] == true)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${i['name']}', style: const TextStyle(fontStyle: FontStyle.italic)),
                trailing: Text(rs(i['amount'])),
              )
            else
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${i['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${qty(i['qty'])} ${i['unit'] ?? ''} × ${rs(i['rate'])}'),
                trailing: Text(rs(i['amount']), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
          const Divider(),
          Row(children: [
            const Expanded(child: Text('Total', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
            Text(rs(e['debit']), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 16),
          // the bill PDF must be Tally's own print: Restockk's own PDF is switched off for now
          if (recent && _ownBillPdf)
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () async => _savePdf(await _billPdf(e), _billFileName(e)),
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('Download PDF'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async =>
                      Printing.sharePdf(bytes: await _billPdf(e), filename: _billFileName(e)),
                  icon: const Icon(Icons.share_outlined),
                  label: const Text('Share'),
                ),
              ),
            ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final due = _outstanding;
    final synced = _syncedAt;
    final over = _limit != null && _limit! > 0 && due >= _limit!;
    final run = _running;
    final shown = _entries.where((e) {
      if (_show == 'bills') return n(e['debit']) > 0;
      if (_show == 'payments') return n(e['credit']) > 0;
      return true;
    }).toList();
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(child: Text(_error!))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  if (_test)
                    Card(
                      color: Colors.purple.shade50,
                      child: ListTile(
                        leading: Icon(Icons.science_outlined, color: Colors.purple.shade700),
                        title: const Text('TRIAL: bills from the TEST companies',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: const Text('These are the Restockk test bills, not the real accounts.'),
                      ),
                    ),
                  Card(
                    color: due > 0 ? Colors.red.shade50 : Colors.green.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(due > 0 ? 'Amount to pay' : (due < 0 ? 'Advance with the store' : 'Nothing due'),
                            style: const TextStyle(fontSize: 15)),
                        Text(rs(due.abs()),
                            style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.bold,
                              color: due > 0 ? Colors.red.shade800 : Colors.green.shade800,
                            )),
                        for (final b in _balances)
                          Text('${b['firms']?['name'] ?? ''}: ${rs(b['outstanding'])}',
                              style: TextStyle(color: Colors.grey.shade800)),
                        if (_limit != null && _limit! > 0) ...[
                          const SizedBox(height: 8),
                          LinearProgressIndicator(
                            value: (due / _limit!).clamp(0, 1).toDouble(),
                            minHeight: 8,
                            borderRadius: BorderRadius.circular(4),
                            color: over ? Colors.red.shade700 : Colors.orange.shade700,
                            backgroundColor: Colors.white,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            over
                                ? 'Credit limit ${rs(_limit)} reached. Kindly make the payment.'
                                : 'Credit limit ${rs(_limit)}  ·  ${rs(_limit! - due)} left',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: over ? Colors.red.shade800 : Colors.grey.shade800,
                            ),
                          ),
                        ],
                        Text('Ledger for this financial year. Bill details and PDFs: last 30 days only. Save the ones you need; for older bills please contact the store.',
                            style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                        if (synced != null)
                          Text('As per accounts on ${when(synced.toIso8601String())}',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'all', label: Text('Ledger')),
                      ButtonSegment(value: 'bills', label: Text('Bills')),
                      ButtonSegment(value: 'payments', label: Text('Payments')),
                    ],
                    selected: {_show},
                    onSelectionChanged: (v) => setState(() => _show = v.first),
                  ),
                  const SizedBox(height: 8),
                  if (!widget.showAppBar && _entries.isNotEmpty && _show != 'all')
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _shareStatement,
                        icon: const Icon(Icons.picture_as_pdf_outlined),
                        label: const Text('PDF statement'),
                      ),
                    ),
                  if (_show == 'all')
                    _ledgerView()
                  else ...[
                    if (shown.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('Bills and payments will show here after the next Tally sync.')),
                      ),
                    for (final e in shown) _row(e, run['${e['id']}']),
                  ],
                ]),
              );
    if (!widget.showAppBar) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.partyId == null ? 'मेरे बिल और खाता · My Bills & Account' : _name),
        actions: [
          if (widget.partyId == null) const LogoutButton(),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          if (widget.partyId != null && Me.isStaff)
            IconButton(
              tooltip: 'Refresh this outlet from Tally (whole year)',
              icon: _tallyBusy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cloud_sync_outlined),
              onPressed: _tallyBusy ? null : _refreshFromTally,
            ),
          IconButton(
            tooltip: 'PDF statement',
            icon: const Icon(Icons.picture_as_pdf_outlined),
            onPressed: _entries.isEmpty ? null : _shareStatement,
          ),
        ],
      ),
      body: body,
    );
  }

  /// Statement PDF: choose Download or Share.
  Future<void> _shareStatement() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Account statement (PDF)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          ListTile(
            leading: const Icon(Icons.download_rounded),
            title: const Text('Download'),
            subtitle: const Text('Save the PDF on this device'),
            onTap: () => Navigator.pop(c, 'save'),
          ),
          ListTile(
            leading: const Icon(Icons.share_outlined),
            title: const Text('Share'),
            subtitle: const Text('WhatsApp, e-mail…'),
            onTap: () => Navigator.pop(c, 'share'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (choice == null) return;
    await _statementTo(choice);
  }

  /// Ledger PDF: 'save' = download on this device, 'share' = WhatsApp, e-mail...
  Future<void> _statementTo(String choice) async {
    final bytes = await _statementPdf(PdfPageFormat.a4);
    final name = 'Statement_${DateTime.now().toIso8601String().substring(0, 10)}.pdf';
    if (choice == 'save') {
      await _savePdf(bytes, name);
    } else {
      await Printing.sharePdf(bytes: bytes, filename: name);
    }
  }

  /// Bill file name: outlet name + bill date, e.g. "Bissau_211126.pdf"
  String _billFileName(Map<String, dynamic> e) {
    final who = '${_billParty['ledger'] ?? _name}'
        .replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    final d = DateFormat('ddMMyy').format(DateTime.parse('${e['vch_date']}'));
    return '${who.isEmpty ? 'Bill' : who}_$d.pdf';
  }

  /// Save a PDF on this device (the user picks where; on phones usually Downloads), then offer to open it.
  Future<void> _savePdf(Uint8List bytes, String name) async {
    try {
      final Object? res = await FilePicker.saveFile(
        dialogTitle: 'Save PDF',
        fileName: name,
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        bytes: bytes, // phones: the picker writes the file itself
      );
      if (res == null) return; // cancelled
      // the picker gives a file location (Uri) or a path, depending on the version / device
      String where;
      if (res is Uri) {
        where = res.scheme == 'file' || res.scheme.isEmpty ? res.toFilePath() : res.toString();
      } else {
        where = res.toString();
      }
      if ((Platform.isWindows || Platform.isMacOS || Platform.isLinux) && !where.contains('://')) {
        if (!where.toLowerCase().endsWith('.pdf')) where = '$where.pdf';
        await File(where).writeAsBytes(bytes);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Saved: $name'),
        action: SnackBarAction(label: 'Open', onPressed: () => OpenFilex.open(where)),
      ));
    } catch (err) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: ${niceError(err)}')));
    }
  }

  Widget _row(Map<String, dynamic> e, double? balance) {
    final dr = n(e['debit']);
    final cr = n(e['credit']);
    final isBill = dr > 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        onTap: isBill ? () => _openBill(e) : null,
        leading: Icon(isBill ? Icons.receipt_long_outlined : Icons.payments_outlined,
            color: isBill ? Colors.orange.shade800 : Colors.green.shade700),
        title: Text('${e['vch_type']}${e['vch_no'] != null ? ' No. ${e['vch_no']}' : ''}'),
        subtitle: Text([
          dayFmt.format(DateTime.parse('${e['vch_date']}')),
          '${e['firms']?['name'] ?? ''}',
          if (e['reference'] != null) 'Order ${e['reference']}',
          if (isBill && _recent(e) && (e['items'] as List?)?.isNotEmpty == true)
            '${(e['items'] as List).where((x) => x['charge'] != true).length} items · tap to see',
        ].where((t) => t.isNotEmpty).join('  ·  ')),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(isBill ? rs(dr) : '- ${rs(cr)}',
                style: TextStyle(fontWeight: FontWeight.w600, color: isBill ? null : Colors.green.shade800)),
            if (balance != null && _show == 'all')
              Text('Bal ${rs(balance)}', style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
          ],
        ),
      ),
    );
  }
}

/// Store: one outlet: account (ledger, bills, payments) + its orders.
class PartyDetailPage extends StatelessWidget {
  final Map<String, dynamic> party;
  final VoidCallback? onEdit;
  const PartyDetailPage({super.key, required this.party, this.onEdit});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text('${party['name']}'),
          actions: [
            if (onEdit != null)
              IconButton(tooltip: 'Edit outlet', icon: const Icon(Icons.edit_outlined), onPressed: onEdit),
          ],
          bottom: const TabBar(tabs: [
            Tab(icon: Icon(Icons.account_balance_wallet_outlined), text: 'Account & bills'),
            Tab(icon: Icon(Icons.receipt_long_outlined), text: 'Orders'),
          ]),
        ),
        body: TabBarView(children: [
          PartyAccountPage(partyId: '${party['id']}', partyName: '${party['name']}', showAppBar: false),
          _PartyOrdersList(partyId: '${party['id']}'),
        ]),
      ),
    );
  }
}

class _PartyOrdersList extends StatefulWidget {
  final String partyId;
  const _PartyOrdersList({required this.partyId});

  @override
  State<_PartyOrdersList> createState() => _PartyOrdersListState();
}

class _PartyOrdersListState extends State<_PartyOrdersList> {
  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _orders = List<Map<String, dynamic>>.from(await supabase
          .from('orders')
          .select('id, order_no, status, total, placed_at, tally_vch_no, boxes, bus_no')
          .eq('party_id', widget.partyId)
          .order('placed_at', ascending: false)
          .limit(300));
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_orders.isEmpty) return const Center(child: Text('No orders from this outlet yet.'));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _orders.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, k) {
          final o = _orders[k];
          return ListTile(
            onTap: () async {
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => OrderDetailPage(orderId: '${o['id']}')));
              _load();
            },
            title: Text('Order #${o['order_no']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text([
              when(o['placed_at']),
              '${o['status']}',
              if (o['tally_vch_no'] != null) 'Bill ${o['tally_vch_no']}',
              if (o['bus_no'] != null) 'Bus ${o['bus_no']}',
            ].join('  ·  ')),
            trailing: Text(rs(o['total']), style: const TextStyle(fontWeight: FontWeight.w600)),
          );
        },
      ),
    );
  }
}
