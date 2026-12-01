import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Simple day + time picker for the packer: Today / Tomorrow and a big 0-9 keypad.
/// Type 6 3 0 for 6:30, 1 2 1 5 for 12:15. Then AM or PM.
Future<DateTime?> pickDayTime(BuildContext context, {required String title, DateTime? initial}) {
  return showDialog<DateTime>(
    context: context,
    builder: (_) => _DayTimeDialog(title: title, initial: initial),
  );
}

class _DayTimeDialog extends StatefulWidget {
  final String title;
  final DateTime? initial;
  const _DayTimeDialog({required this.title, this.initial});

  @override
  State<_DayTimeDialog> createState() => _DayTimeDialogState();
}

class _DayTimeDialogState extends State<_DayTimeDialog> {
  late final DateTime _today = DateUtils.dateOnly(DateTime.now());
  int _day = 0; // 0 = today, 1 = tomorrow
  int? _hour; // 1..12
  String _min = ''; // 0..2 digits
  bool _pm = false;
  bool _oneWait = false; // typed "1": waiting to see if it is 10, 11 or 12

  @override
  void initState() {
    super.initState();
    final i = widget.initial ?? DateTime.now();
    _pm = i.hour >= 12;
    if (widget.initial != null) {
      final d = DateUtils.dateOnly(i).difference(_today).inDays;
      _day = d == 1 ? 1 : 0;
      _hour = i.hour % 12 == 0 ? 12 : i.hour % 12;
      _min = i.minute.toString().padLeft(2, '0');
    }
  }

  void _digit(int d) {
    setState(() {
      if (_oneWait) {
        _oneWait = false;
        if (d <= 2) {
          _hour = 10 + d;
          return;
        }
        // "1" then 3..9: hour 1 and this digit starts the minutes
        _hour = 1;
        if (d <= 5) _min = '$d';
        return;
      }
      if (_hour == null) {
        if (d == 0) return;
        if (d == 1) {
          _hour = 1;
          _oneWait = true;
          return;
        }
        _hour = d;
        return;
      }
      if (_min.length >= 2) return;
      if (_min.isEmpty && d > 5) return; // minutes start with 0-5
      _min += '$d';
    });
  }

  void _back() {
    setState(() {
      if (_min.isNotEmpty) {
        _min = _min.substring(0, _min.length - 1);
      } else {
        _hour = null;
        _oneWait = false;
      }
    });
  }

  void _quick(String m) => setState(() {
        _oneWait = false;
        _min = m;
      });

  DateTime? get _value {
    if (_hour == null) return null;
    final m = int.tryParse(_min.padRight(2, '0')) ?? 0;
    final h = (_hour! % 12) + (_pm ? 12 : 0);
    final d = _today.add(Duration(days: _day));
    return DateTime(d.year, d.month, d.day, h, m);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _hour == null ? '--:--' : '$_hour:${_min.padRight(2, '_')}';
    Widget key(String label, VoidCallback onTap, {bool tonal = false}) => Padding(
          padding: const EdgeInsets.all(5),
          child: SizedBox(
            height: 60,
            child: tonal
                ? FilledButton.tonal(onPressed: onTap, child: Text(label, style: const TextStyle(fontSize: 22)))
                : OutlinedButton(
                    onPressed: onTap,
                    child: Text(label, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
                  ),
          ),
        );
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SegmentedButton<int>(
              segments: [
                ButtonSegment(value: 0, label: Text('Today ${DateFormat('d MMM').format(_today)}')),
                ButtonSegment(value: 1, label: Text('Tomorrow')),
              ],
              selected: {_day},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => _day = s.first),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(16)),
              child: Text(shown,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 48, fontWeight: FontWeight.w800, letterSpacing: 2)),
            ),
            const SizedBox(height: 10),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('AM (morning)', style: TextStyle(fontSize: 16))),
                ButtonSegment(value: true, label: Text('PM (after 12 noon)', style: TextStyle(fontSize: 16))),
              ],
              selected: {_pm},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => _pm = s.first),
            ),
            const SizedBox(height: 8),
            Row(children: [
              for (final m in ['00', '15', '30', '45'])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ActionChip(
                      label: Text(':$m'),
                      onPressed: _hour == null ? null : () => _quick(m),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 4),
            for (final row in [
              [1, 2, 3],
              [4, 5, 6],
              [7, 8, 9],
            ])
              Row(children: [for (final d in row) Expanded(child: key('$d', () => _digit(d)))]),
            Row(children: [
              Expanded(child: key('Clear', () => setState(() {
                    _hour = null;
                    _min = '';
                    _oneWait = false;
                  }), tonal: true)),
              Expanded(child: key('0', () => _digit(0))),
              Expanded(child: key('⌫', _back, tonal: true)),
            ]),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _value == null ? null : () => Navigator.pop(context, _value),
          child: Text(_value == null ? 'OK' : 'OK  ${DateFormat('h:mm a').format(_value!)}'),
        ),
      ],
    );
  }
}
