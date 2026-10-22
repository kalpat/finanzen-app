import 'package:flutter/material.dart';
import '../models.dart';
import '../repo.dart';
import 'common.dart';

/// Dialog „Vorlagen mit Monat abgleichen“: Monate und Bereiche wählen, optional Aufräumen.
Future<void> showSyncDialog(BuildContext context, {Month? preselect}) async {
  final months = await guard(context, repo.months);
  if (months == null || !context.mounted) return;
  if (months.isEmpty) { snack(context, 'Noch kein Monat vorhanden.'); return; }
  final st = await repo.settings();
  final (cy, cm) = Period.monthFor(DateTime.now(), st.periodStartDay);
  final selected = <String>{
    if (preselect != null) preselect.id
    else ...months.where((m) => m.year > cy || (m.year == cy && m.month >= cm)).map((m) => m.id),
  };
  final sections = <String>{'credit'};
  var removeStale = true;

  final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
    title: const Text('Vorlagen mit Monat abgleichen'),
    content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Bereiche', style: Theme.of(c).textTheme.labelLarge),
      for (final (key, label) in [('fixed', 'Fixkosten'), ('credit', 'Kredite'), ('budget', 'Bargeld / Budget')])
        CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(label), value: sections.contains(key),
            onChanged: (v) => setS(() { if (v == true) sections.add(key); else sections.remove(key); })),
      const SizedBox(height: 8),
      Text('Monate', style: Theme.of(c).textTheme.labelLarge),
      for (final m in months.reversed) CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero,
          title: Text(m.label), value: selected.contains(m.id),
          onChanged: (v) => setS(() { if (v == true) selected.add(m.id); else selected.remove(m.id); })),
      const Divider(),
      CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: removeStale, onChanged: (v) => setS(() => removeStale = v ?? false),
          title: const Text('Nicht mehr vorgesehene Posten entfernen'),
          subtitle: const Text('Nur unbezahlte Posten, die aus einer gelöschten, inaktiven oder abgelaufenen Vorlage stammen.', style: TextStyle(fontSize: 12))),
      const SizedBox(height: 4),
      const Text('Fehlende Posten werden ergänzt, Beträge und Fälligkeiten noch offener Posten angepasst. '
          'Bezahlte Posten bleiben unverändert.', style: TextStyle(fontSize: 12)),
    ]))),
    actions: [
      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
      FilledButton(onPressed: selected.isEmpty || sections.isEmpty ? null : () => Navigator.pop(c, true), child: const Text('Abgleichen')),
    ],
  )));
  if (ok != true || !context.mounted) return;
  var total = const SyncResult();
  for (final m in months.where((m) => selected.contains(m.id))) {
    final r = await guard(context, () => repo.syncTemplates(m, sections: sections, removeStale: removeStale));
    if (r != null) total = total + r;
  }
  if (context.mounted) snack(context, '${selected.length == 1 ? 'Monat' : '${selected.length} Monate'} abgeglichen: ${total.text}');
}
