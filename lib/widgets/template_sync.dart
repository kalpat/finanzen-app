import 'package:flutter/material.dart';
import '../models.dart';
import 'common.dart';

/// Vorlage hinter einem Monatsposten und welche Änderungen in sie übernommen werden sollen.
class TemplateLink {
  final Recurring template;
  bool amount = false, name = false, due = false;
  TemplateLink(this.template);
  bool get any => amount || name || due;
}

/// Erscheint im Bearbeiten-Dialog, sobald sich etwas geändert hat, das auch in der Vorlage steht.
/// Beträge sind vorgemerkt. Name und Tag nicht: die weichen oft nur einmalig ab (Wochenende, andere Rate).
class TemplateSyncBox extends StatefulWidget {
  final TemplateLink link;
  final TextEditingController name, amount;
  final String oldName;
  final double oldAmount;
  final DateTime? oldDue, due;
  const TemplateSyncBox({super.key, required this.link, required this.name, required this.amount,
    required this.oldName, required this.oldAmount, this.oldDue, this.due});
  @override
  State<TemplateSyncBox> createState() => _TemplateSyncBoxState();
}

class _TemplateSyncBoxState extends State<TemplateSyncBox> {
  bool _wantAmount = true, _wantName = false, _wantDue = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.name, widget.amount]),
    builder: (context, _) {
      final l = widget.link, t = l.template;
      final newAmount = parseMoney(widget.amount.text);
      final newName = widget.name.text.trim();
      final amountChanged = newAmount != null && newAmount >= 0 && newAmount != widget.oldAmount && newAmount != t.amount;
      final nameChanged = newName.isNotEmpty && newName != widget.oldName && newName != t.name;
      final dueChanged = widget.due != null && widget.due != widget.oldDue && widget.due!.day != t.dueDay;
      l.amount = amountChanged && _wantAmount;
      l.name = nameChanged && _wantName;
      l.due = dueChanged && _wantDue;
      if (!amountChanged && !nameChanged && !dueChanged) return const SizedBox.shrink();
      Widget box(String text, bool value, ValueChanged<bool> set) => CheckboxListTile(
          dense: true, contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading,
          title: Text(text), value: value, onChanged: (v) => setState(() => set(v ?? false)));
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Auch in die Vorlage übernehmen', style: Theme.of(context).textTheme.labelLarge),
          if (amountChanged) box('Betrag: ${fmtMoney(t.amount)} → ${fmtMoney(newAmount)}', _wantAmount, (v) => _wantAmount = v),
          if (nameChanged) box('Name: „${t.name}“ → „$newName“', _wantName, (v) => _wantName = v),
          if (dueChanged) box('Abbuchungstag: ${t.dueDay == null ? 'keiner' : '${t.dueDay}.'} → ${widget.due!.day}.', _wantDue, (v) => _wantDue = v),
          Text('Gilt auch für offene Posten in bereits angelegten Folgemonaten. Ohne Haken ändert sich nur dieser Monat.',
              style: Theme.of(context).textTheme.bodySmall),
        ]),
      );
    });
}

/// Auswahl im Dialog: aus dem Posten eine Vorlage machen, optional mit letzter Buchung.
class RepeatChoice {
  bool on = false;
  DateTime? endDate;
}

/// Schalter „Monatlich wiederholen“ für Posten ohne Vorlage. [day]: Abbuchungstag laut Fälligkeit.
class RepeatBox extends StatefulWidget {
  final RepeatChoice choice;
  final int? day;
  final bool withEnd;
  const RepeatBox({super.key, required this.choice, this.day, this.withEnd = true});
  @override
  State<RepeatBox> createState() => _RepeatBoxState();
}

class _RepeatBoxState extends State<RepeatBox> {
  @override
  Widget build(BuildContext context) {
    final c = widget.choice;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Monatlich wiederholen'),
          subtitle: Text('Legt eine Vorlage an${widget.day == null ? '' : ' (Abbuchung am ${widget.day}.)'}. '
              'Gilt auch für bereits angelegte Folgemonate.', style: const TextStyle(fontSize: 12)),
          value: c.on, onChanged: (v) => setState(() => c.on = v)),
      if (c.on && widget.withEnd) DateField(value: c.endDate, label: 'Letzte Buchung am (leer = unbegrenzt)',
          onChanged: (d) => setState(() => c.endDate = d)),
    ]);
  }
}

/// null = abgebrochen, false = nur in diesem Monat löschen, true = Vorlage ebenfalls löschen
Future<bool?> showDeleteWithTemplateDialog(BuildContext context,
    {required String title, required String name, required Recurring template, required String monthLabel}) =>
  showDialog<bool>(context: context, builder: (c) => AlertDialog(
    title: Text(title),
    content: Text('„$name“ stammt aus der Vorlage „${template.name}“ (${template.sectionTitle}).\n\n'
        'Soll auch die Vorlage gelöscht werden? Dann kommt der Posten in neuen Monaten nicht mehr vor und '
        'verschwindet aus bereits angelegten Folgemonaten, soweit er dort noch offen ist.'),
    actions: [
      TextButton(onPressed: () => Navigator.pop(c), child: const Text('Abbrechen')),
      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Auch Vorlage löschen')),
      FilledButton(onPressed: () => Navigator.pop(c, false), child: Text('Nur im $monthLabel')),
    ]));
