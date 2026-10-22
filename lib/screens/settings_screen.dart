import 'package:flutter/material.dart';
import '../models.dart';
import '../repo.dart';
import '../widgets/common.dart';
import '../widgets/sync_dialog.dart';
import '../widgets/selection.dart';

/// Vorlagen & Einstellungen: Zahltag, Netto, Wochenbudget, wiederkehrende Posten.
class SettingsScreen extends StatefulWidget {
  final int version;
  const SettingsScreen({super.key, required this.version});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with ListSelection<SettingsScreen> {
  Settings? _settings;
  List<Recurring>? _items;

  @override
  void initState() { super.initState(); _load(); }

  @override
  void didUpdateWidget(covariant SettingsScreen old) {
    super.didUpdateWidget(old);
    if (old.version != widget.version) _load();
  }

  Future<void> _load() async {
    final s = await guard(context, repo.settings);
    final r = await guard(context, repo.recurring);
    if (mounted && s != null && r != null) setState(() { _settings = s; _items = r; });
  }

  Future<void> _editSettings() async {
    final s = _settings!;
    final net = TextEditingController(text: s.netIncome.toStringAsFixed(2).replaceAll('.', ','));
    final week = TextEditingController(text: s.defaultWeekBudget.toStringAsFixed(2).replaceAll('.', ','));
    var day = s.periodStartDay;
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: const Text('Einstellungen'),
      content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        DropdownButtonFormField<int>(
          initialValue: day,
          decoration: const InputDecoration(labelText: 'Monat beginnt am (Zahltag)'),
          items: [for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text(d == 1 ? '1. (Kalendermonat)' : '$d. des Vormonats'))],
          onChanged: (v) => setS(() => day = v ?? day)),
        const SizedBox(height: 6),
        Text(day == 1 ? 'Monate laufen vom 1. bis zum Monatsende.'
            : 'Beispiel: „November“ läuft vom $day. Oktober bis zum ${day - 1}. November.',
            style: Theme.of(c).textTheme.bodySmall),
        const SizedBox(height: 16),
        MoneyField(controller: net, label: 'Netto-Einkommen (Vorgabe für neue Monate)', allowNegative: false),
        const SizedBox(height: 12),
        MoneyField(controller: week, label: 'Bargeld-Budget pro Woche', allowNegative: false),
      ]))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(c, true); }, child: const Text('Speichern')),
      ])));
    if (ok == true) {
      await guard(context, () => repo.saveSettings(Settings(
          periodStartDay: day, netIncome: parseMoney(net.text)!, defaultWeekBudget: parseMoney(week.text)!)));
      _load();
    }
  }

  Future<void> _edit(String section, [Recurring? r]) async {
    final name = TextEditingController(text: r?.name ?? '');
    final amount = TextEditingController(text: r == null ? '' : r.amount.toStringAsFixed(2).replaceAll('.', ','));
    final day = TextEditingController(text: r?.dueDay?.toString() ?? '');
    var active = r?.active ?? true;
    var endDate = r?.endDate;
    final form = GlobalKey<FormState>();
    final title = Recurring(id: '', section: section, name: '', amount: 0).sectionTitle;
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: Text(r == null ? '$title: neue Vorlage' : '$title: Vorlage bearbeiten'),
      content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: name, autofocus: r == null, decoration: const InputDecoration(labelText: 'Bezeichnung'),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Bezeichnung eingeben' : null),
        const SizedBox(height: 12),
        MoneyField(controller: amount, label: section == 'budget' ? 'Budget' : 'Betrag', allowNegative: false),
        if (section != 'budget') ...[
          const SizedBox(height: 12),
          TextFormField(controller: day, keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Abbuchung am Tag (1–31, optional)'),
              validator: (v) { if (v == null || v.trim().isEmpty) return null; final n = int.tryParse(v); return (n == null || n < 1 || n > 31) ? '1 bis 31' : null; }),
          const SizedBox(height: 12),
          DateField(value: endDate, label: 'Letzte Buchung am (leer = unbegrenzt)', onChanged: (d) => setS(() => endDate = d)),
          if (endDate != null) Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Wird in Monate übernommen, deren Zeitraum spätestens am ${fmtDate(endDate)} beginnt. Danach gilt die Vorlage als abgelaufen.',
                style: Theme.of(c).textTheme.bodySmall)),
        ],
        const SizedBox(height: 8),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Aktiv (in neue Monate übernehmen)'),
            value: active, onChanged: (v) => setS(() => active = v)),
      ]))),
      actions: [
        if (r != null) TextButton(onPressed: () async {
          if (await confirm(c, 'Vorlage löschen?', '„${r.name}“ wird aus den Vorlagen entfernt. Bestehende Monate bleiben unverändert.')) {
            await guard(context, () => repo.deleteRecurring(r.id));
            if (c.mounted) Navigator.pop(c, true);
          }
        }, child: const Text('Löschen')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () async {
          if (!form.currentState!.validate()) return;
          final nr = Recurring(id: r?.id ?? '', section: section, name: name.text.trim(), amount: parseMoney(amount.text)!,
              dueDay: section == 'budget' ? null : int.tryParse(day.text.trim()), active: active,
              endDate: section == 'budget' ? null : endDate,
              sortOrder: r?.sortOrder ?? (_items?.where((x) => x.section == section).length ?? 0));
          await guard(context, () => r == null ? repo.addRecurring(nr) : repo.updateRecurring(nr));
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Speichern')),
      ])));
    if (ok == true) _load();
  }

  Widget? _subtitle(Recurring r, int startDay) {
    final parts = <String>[];
    if (r.dueDay != null) parts.add('Abbuchung am ${r.dueDay}.');
    if (r.endDate != null) parts.add(r.isExpired(startDay) ? 'abgelaufen am ${fmtDate(r.endDate)}' : 'letzte Buchung ${fmtDate(r.endDate)}');
    if (parts.isEmpty) return null;
    return Text(parts.join(' · '), style: r.isExpired(startDay) ? TextStyle(color: Colors.red.shade700) : null);
  }

  @override
  Widget build(BuildContext context) {
    final s = _settings;
    final items = _items;
    if (s == null || items == null) return const Center(child: CircularProgressIndicator());
    Widget section(String key, String title) {
      final rows = items.where((r) => r.section == key).toList();
      final sum = rows.where((r) => r.active && !r.isExpired(s.periodStartDay)).fold<double>(0, (a, r) => a + r.amount);
      final ids = rows.map((r) => r.id).toList();
      final byId = {for (final r in rows) r.id: r};
      final sel = selOf(key);
      return SectionCard(
        title: title,
        trailing: MoneyText(sum, style: Theme.of(context).textTheme.titleMedium),
        onAdd: () => _edit(key),
        selection: selSummary(key, ids, (id) => byId[id]!.amount),
        children: [
          if (rows.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Keine Vorlagen', style: TextStyle(color: Colors.grey))),
          for (final r in rows) ListTile(
            dense: true, visualDensity: VisualDensity.compact,
            selected: sel.contains(r.id),
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.6),
            leading: Switch(value: r.active, onChanged: (v) async { r.active = v; await guard(context, () => repo.updateRecurring(r)); _load(); }),
            title: Text(r.name, style: TextStyle(color: (r.active && !r.isExpired(s.periodStartDay)) ? null : Colors.grey)),
            subtitle: _subtitle(r, s.periodStartDay),
            trailing: MoneyText(r.amount, style: r.isExpired(s.periodStartDay) ? const TextStyle(color: Colors.grey, decoration: TextDecoration.lineThrough) : null),
            onTap: () => selTap(key, ids, r.id, () => _edit(key, r)),
            onLongPress: () => selLongPress(key, r.id),
          ),
        ],
      );
    }
    bool counts(Recurring r) => r.active && !r.isExpired(s.periodStartDay);
    final fixed = items.where((r) => counts(r) && r.section == 'fixed').fold<double>(0, (a, r) => a + r.amount);
    final credit = items.where((r) => counts(r) && r.section == 'credit').fold<double>(0, (a, r) => a + r.amount);
    return RefreshIndicator(
      onRefresh: _load,
      child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Card(child: Column(children: [
            ListTile(
              title: const Text('Einstellungen'),
              subtitle: Text(s.periodStartDay == 1
                  ? 'Kalendermonat · Netto ${fmtMoney(s.netIncome)} · ${fmtMoney(s.defaultWeekBudget)} pro Woche'
                  : 'Zahltag ${s.periodStartDay}. · Netto ${fmtMoney(s.netIncome)} · ${fmtMoney(s.defaultWeekBudget)} pro Woche'),
              trailing: const Icon(Icons.edit),
              onTap: _editSettings,
            ),
            const Divider(height: 1),
            KeyValue('Bleibt nach Fixkosten und Krediten', s.netIncome - fixed - credit, bold: true, colored: true),
            const SizedBox(height: 8),
          ])),
          Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
              child: Row(children: [
                Expanded(child: Text('Wiederkehrende Posten werden automatisch in jeden neuen Monat übernommen. '
                    'Bestehende Monate ändern sich erst durch einen Abgleich.', style: Theme.of(context).textTheme.bodySmall)),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(onPressed: () => showSyncDialog(context), icon: const Icon(Icons.sync), label: const Text('Mit Monat abgleichen')),
              ])),
          section('fixed', 'Fixkosten'),
          section('credit', 'Kredite'),
          section('budget', 'Bargeld / Budget (zusätzlich zu den Wochen)'),
          const SizedBox(height: 24),
        ],
      ))),
    );
  }
}
