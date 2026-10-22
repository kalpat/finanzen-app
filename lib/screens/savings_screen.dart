import 'package:flutter/material.dart';
import '../models.dart';
import '../repo.dart';
import '../widgets/common.dart';

/// Sparkonto: Startstand + monatliche Ein-/Auszahlungen, Summe = aktueller Stand.
class SavingsScreen extends StatefulWidget {
  final int version;
  const SavingsScreen({super.key, required this.version});
  @override
  State<SavingsScreen> createState() => _SavingsScreenState();
}

class _SavingsScreenState extends State<SavingsScreen> {
  List<SavingsEntry>? _rows;

  @override
  void initState() { super.initState(); _load(); }

  @override
  void didUpdateWidget(covariant SavingsScreen old) {
    super.didUpdateWidget(old);
    if (old.version != widget.version) _load();
  }

  Future<void> _load() async {
    final r = await guard(context, repo.savings);
    if (r != null && mounted) setState(() => _rows = r);
  }

  Future<void> _edit([SavingsEntry? s]) async {
    final label = TextEditingController(text: s?.label ?? '');
    final amount = TextEditingController(text: s == null ? '' : s.amount.toStringAsFixed(2).replaceAll('.', ','));
    var date = s?.date ?? DateTime.now();
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
        title: Text(s == null ? 'Sparkonto-Buchung' : 'Buchung bearbeiten'),
        content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextFormField(controller: label, autofocus: s == null, decoration: const InputDecoration(labelText: 'Bezeichnung'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Bezeichnung eingeben' : null),
          const SizedBox(height: 12),
          MoneyField(controller: amount, label: 'Betrag (+ Einzahlung / − Auszahlung)'),
          const SizedBox(height: 12),
          DateField(value: date, label: 'Datum', clearable: false, onChanged: (d) => setS(() => date = d ?? date)),
        ])),
        actions: [
          if (s != null) TextButton(
            onPressed: () async {
              if (await confirm(c, 'Buchung löschen?', '„${s.label}“ wird entfernt.')) {
                await guard(context, () => repo.deleteSaving(s.id));
                if (c.mounted) Navigator.pop(c, true);
              }
            },
            child: const Text('Löschen')),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
          FilledButton(onPressed: () async {
            if (!form.currentState!.validate()) return;
            final e = SavingsEntry(id: s?.id ?? '', date: date, label: label.text.trim(),
                amount: parseMoney(amount.text)!, sortOrder: s?.sortOrder ?? (_rows?.length ?? 0));
            await guard(context, () => s == null ? repo.addSaving(e) : repo.updateSaving(e));
            if (c.mounted) Navigator.pop(c, true);
          }, child: const Text('Speichern')),
        ],
      )),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (rows == null) return const Center(child: CircularProgressIndicator());
    final total = rows.fold<double>(0, (a, r) => a + r.amount);
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _load,
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 700), child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Card(child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
              const Expanded(child: Text('Aktueller Stand', style: TextStyle(fontSize: 18))),
              MoneyText(total, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold), colored: true),
            ]))),
            const SizedBox(height: 8),
            if (rows.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Noch keine Buchungen. Lege mit + den Startstand an.', textAlign: TextAlign.center)),
            for (final r in rows) ListTile(
              title: Text(r.label),
              subtitle: Text(fmtDate(r.date)),
              trailing: MoneyText(r.amount, signed: true, colored: true),
              onTap: () => _edit(r),
            ),
            const SizedBox(height: 80),
          ],
        ))),
      ),
      floatingActionButton: FloatingActionButton(onPressed: () => _edit(), child: const Icon(Icons.add)),
    );
  }
}
