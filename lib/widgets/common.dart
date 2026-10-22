import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

final _money = NumberFormat.currency(locale: 'de_DE', symbol: '€');
final _dateFmt = DateFormat('dd.MM.yyyy', 'de_DE');
final _shortDate = DateFormat('dd.MM.', 'de_DE');

String fmtMoney(double v) => _money.format(v);
String fmtDate(DateTime? d) => d == null ? '–' : _dateFmt.format(d);
String fmtShort(DateTime? d) => d == null ? '' : _shortDate.format(d);

/// "12,50" / "12.50" / "1.234,56" -> 1234.56
double? parseMoney(String s) {
  var t = s.trim().replaceAll('€', '').replaceAll(' ', '');
  if (t.isEmpty) return null;
  if (t.contains(',') && t.contains('.')) t = t.replaceAll('.', '');
  t = t.replaceAll(',', '.');
  return double.tryParse(t);
}

Color amountColor(BuildContext ctx, double v) =>
    v < 0 ? Colors.red.shade700 : (v > 0 ? Colors.green.shade700 : Theme.of(ctx).colorScheme.onSurface);

class MoneyText extends StatelessWidget {
  final double value;
  final bool signed;
  final TextStyle? style;
  final bool colored;
  const MoneyText(this.value, {super.key, this.signed = false, this.style, this.colored = false});
  @override
  Widget build(BuildContext context) {
    final s = (signed && value > 0 ? '+' : '') + fmtMoney(value);
    return Text(s, style: (style ?? const TextStyle()).copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
      color: colored ? amountColor(context, value) : style?.color,
    ));
  }
}

class MoneyField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final bool allowNegative;
  const MoneyField({super.key, required this.controller, required this.label, this.autofocus = false, this.allowNegative = true});
  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        autofocus: autofocus,
        decoration: InputDecoration(labelText: label, suffixText: '€'),
        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(allowNegative ? r'[0-9,.\-]' : r'[0-9,.]'))],
        validator: (v) => parseMoney(v ?? '') == null ? 'Betrag eingeben' : null,
      );
}

/// Datumsauswahl mit direktem Sprung zu Monat und Jahr (die Flutter-Standardauswahl kann im Kopf
/// nur das Jahr wechseln) und einem Eingabefeld zum Tippen (TT.MM.JJJJ). null = abgebrochen.
Future<DateTime?> pickDate(BuildContext context, {DateTime? initial, DateTime? first, DateTime? last}) {
  final firstDate = first ?? DateTime(2015), lastDate = last ?? DateTime(2060);
  var shown = initial ?? DateTime.now();
  if (shown.isBefore(firstDate)) shown = firstDate;
  if (shown.isAfter(lastDate)) shown = lastDate;
  final typed = TextEditingController(text: fmtDate(shown));
  String? typedError;
  const monthNames = ['Januar', 'Februar', 'März', 'April', 'Mai', 'Juni', 'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember'];
  return showDialog<DateTime>(
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, setD) {
      void jump(int year, int month) {
        final day = shown.day.clamp(1, DateTime(year, month + 1, 0).day);
        var d = DateTime(year, month, day);
        if (d.isBefore(firstDate)) d = firstDate;
        if (d.isAfter(lastDate)) d = lastDate;
        setD(() { shown = d; typed.text = fmtDate(d); typedError = null; });
      }
      void prevMonth() => jump(shown.month == 1 ? shown.year - 1 : shown.year, shown.month == 1 ? 12 : shown.month - 1);
      void nextMonth() => jump(shown.month == 12 ? shown.year + 1 : shown.year, shown.month == 12 ? 1 : shown.month + 1);
      return AlertDialog(
        contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
        content: SizedBox(width: 360, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Row(children: [
            IconButton(tooltip: 'Vormonat', icon: const Icon(Icons.chevron_left), onPressed: prevMonth),
            Expanded(child: DropdownButtonFormField<int>(
              key: ValueKey('m${shown.month}'), initialValue: shown.month, isExpanded: true,
              decoration: const InputDecoration(labelText: 'Monat'),
              items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(monthNames[m - 1]))],
              onChanged: (m) { if (m != null) jump(shown.year, m); },
            )),
            const SizedBox(width: 8),
            SizedBox(width: 100, child: DropdownButtonFormField<int>(
              key: ValueKey('y${shown.year}'), initialValue: shown.year,
              decoration: const InputDecoration(labelText: 'Jahr'),
              items: [for (var y = firstDate.year; y <= lastDate.year; y++) DropdownMenuItem(value: y, child: Text('$y'))],
              onChanged: (y) { if (y != null) jump(y, shown.month); },
            )),
            IconButton(tooltip: 'Folgemonat', icon: const Icon(Icons.chevron_right), onPressed: nextMonth),
          ])),
          const SizedBox(height: 4),
          CalendarDatePicker(
            key: ValueKey(shown), initialDate: shown, firstDate: firstDate, lastDate: lastDate,
            onDateChanged: (d) => Navigator.pop(c, d),
          ),
          Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 4), child: TextField(
            controller: typed,
            decoration: InputDecoration(labelText: 'Oder tippen: TT.MM.JJJJ', errorText: typedError, isDense: true),
            keyboardType: TextInputType.datetime,
            onSubmitted: (v) {
              final m = RegExp(r'^\s*(\d{1,2})\.(\d{1,2})\.(\d{2,4})\s*$').firstMatch(v);
              final y = m == null ? null : int.parse(m[3]!) + (m[3]!.length == 2 ? 2000 : 0);
              final d = m == null ? null : DateTime(y!, int.parse(m[2]!), int.parse(m[1]!));
              if (d == null || d.month != int.parse(m![2]!) || d.isBefore(firstDate) || d.isAfter(lastDate)) { setD(() => typedError = 'Ungültiges Datum'); return; }
              Navigator.pop(c, d);
            },
          )),
        ]))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, DateTime.now()), child: const Text('Heute')),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Abbrechen')),
        ],
      );
    }),
  );
}

class DateField extends StatelessWidget {
  final DateTime? value;
  final String label;
  final ValueChanged<DateTime?> onChanged;
  final bool clearable;
  const DateField({super.key, required this.value, required this.label, required this.onChanged, this.clearable = true});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final d = await pickDate(context, initial: value);
          if (d != null) onChanged(d);
        },
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            suffixIcon: clearable && value != null
                ? IconButton(icon: const Icon(Icons.clear), onPressed: () => onChanged(null))
                : const Icon(Icons.calendar_today, size: 18),
          ),
          child: Text(fmtDate(value)),
        ),
      );
}

Future<bool> confirm(BuildContext ctx, String title, String text, {String ok = 'Löschen'}) async {
  final r = await showDialog<bool>(
    context: ctx,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}

void snack(BuildContext ctx, String msg) {
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(msg)));
}

/// Fehler aus Supabase menschenlesbar anzeigen
Future<T?> guard<T>(BuildContext ctx, Future<T> Function() fn) async {
  try {
    return await fn();
  } catch (e) {
    snack(ctx, 'Fehler: $e');
    return null;
  }
}

class SectionCard extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  final VoidCallback? onAdd;
  /// Markierte Einträge: Zeile mit Anzahl/Summe erscheint, wenn gesetzt
  final SelectionSummary? selection;
  const SectionCard({super.key, required this.title, this.trailing, required this.children, this.onAdd, this.selection});
  @override
  Widget build(BuildContext context) => Card(
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Markierungsleiste liegt ÜBER der Kopfzeile: die Liste darunter verrutscht beim Markieren nicht
          Stack(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(children: [
                Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
                if (trailing != null) trailing!,
                if (onAdd != null) IconButton(tooltip: 'Hinzufügen', icon: const Icon(Icons.add), onPressed: onAdd),
              ]),
            ),
            if (selection != null && selection!.count > 0) Positioned.fill(child: _SelectionBar(selection!)),
          ]),
          ...children,
          const SizedBox(height: 8),
        ]),
      );
}

/// Zusammenfassung markierter Listeneinträge
class SelectionSummary {
  final int count;
  final int total;
  final double sum;
  final double? open;
  final VoidCallback onClear;
  final VoidCallback? onSelectAll;
  const SelectionSummary({required this.count, required this.total, required this.sum, this.open, required this.onClear, this.onSelectAll});
}

class _SelectionBar extends StatelessWidget {
  final SelectionSummary s;
  const _SelectionBar(this.s);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Container(
      color: cs.primaryContainer,
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      alignment: Alignment.centerLeft,
      child: Row(children: [
        Icon(Icons.done_all, size: 18, color: cs.onPrimaryContainer),
        const SizedBox(width: 8),
        Expanded(child: Wrap(spacing: 16, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('${s.count} von ${s.total} markiert', style: t.bodyMedium?.copyWith(color: cs.onPrimaryContainer)),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text('Summe ', style: t.bodyMedium?.copyWith(color: cs.onPrimaryContainer)),
            MoneyText(s.sum, style: t.titleMedium?.copyWith(color: cs.onPrimaryContainer)),
          ]),
          if (s.open != null) Row(mainAxisSize: MainAxisSize.min, children: [
            Text('davon offen ', style: t.bodyMedium?.copyWith(color: cs.onPrimaryContainer)),
            MoneyText(s.open!, style: t.titleMedium?.copyWith(color: s.open! > 0 ? Colors.orange.shade800 : Colors.green.shade700)),
          ]),
        ])),
        if (s.onSelectAll != null && s.count < s.total) TextButton(onPressed: s.onSelectAll, child: const Text('Alle')),
        IconButton(tooltip: 'Markierung aufheben', icon: const Icon(Icons.close), onPressed: s.onClear),
      ]),
    );
  }
}

class KeyValue extends StatelessWidget {
  final String label;
  final double value;
  final bool bold;
  final bool colored;
  const KeyValue(this.label, this.value, {super.key, this.bold = false, this.colored = false});
  @override
  Widget build(BuildContext context) {
    final style = bold ? Theme.of(context).textTheme.titleMedium : Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label, style: style)),
        MoneyText(value, style: style, colored: colored),
      ]),
    );
  }
}
