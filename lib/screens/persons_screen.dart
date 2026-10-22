import 'package:flutter/material.dart';
import '../models.dart';
import '../repo.dart';
import '../widgets/common.dart';

/// Verliehen: Personen mit Saldo. Positiv = die Person schuldet mir noch etwas.
class PersonsScreen extends StatefulWidget {
  final int version;
  const PersonsScreen({super.key, required this.version});
  @override
  State<PersonsScreen> createState() => _PersonsScreenState();
}

class _PersonsScreenState extends State<PersonsScreen> {
  List<Person>? _persons;

  @override
  void initState() { super.initState(); _load(); }

  @override
  void didUpdateWidget(covariant PersonsScreen old) {
    super.didUpdateWidget(old);
    if (old.version != widget.version) _load();
  }

  Future<void> _load() async {
    final p = await guard(context, repo.persons);
    if (p != null && mounted) setState(() => _persons = p);
  }

  Future<void> _addPerson() async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Neue Person'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Name'),
            onSubmitted: (v) => Navigator.pop(c, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Abbrechen')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Anlegen')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final p = await guard(context, () => repo.addPerson(name.trim()));
    await _load();
    if (p != null && mounted) _open(p);
  }

  Future<void> _open(Person p) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => PersonDetailScreen(person: p)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final persons = _persons;
    if (persons == null) return const Center(child: CircularProgressIndicator());
    final total = persons.fold<double>(0, (a, p) => a + p.balance);
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _load,
        child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 700), child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Card(child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
              const Expanded(child: Text('Insgesamt verliehen', style: TextStyle(fontSize: 18))),
              MoneyText(total, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold), colored: true),
            ]))),
            const SizedBox(height: 8),
            if (persons.isEmpty) const Padding(padding: EdgeInsets.all(24),
                child: Text('Noch keine Personen. Mit + eine Person anlegen und Buchungen erfassen.', textAlign: TextAlign.center)),
            for (final p in persons) ListTile(
              leading: CircleAvatar(child: Text(p.name.isEmpty ? '?' : p.name[0].toUpperCase())),
              title: Text(p.name),
              subtitle: Text(p.count == 0 ? 'keine Buchungen' : '${p.count} Buchungen'),
              trailing: MoneyText(p.balance, colored: true, style: const TextStyle(fontSize: 16)),
              onTap: () => _open(p),
            ),
            const SizedBox(height: 80),
          ],
        ))),
      ),
      floatingActionButton: FloatingActionButton(onPressed: _addPerson, child: const Icon(Icons.person_add)),
    );
  }
}

class PersonDetailScreen extends StatefulWidget {
  final Person person;
  const PersonDetailScreen({super.key, required this.person});
  @override
  State<PersonDetailScreen> createState() => _PersonDetailScreenState();
}

class _PersonDetailScreenState extends State<PersonDetailScreen> {
  List<Loan>? _loans;
  late String _name = widget.person.name;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load({bool checkZero = false}) async {
    final l = await guard(context, () => repo.loans(widget.person.id));
    if (l == null || !mounted) return;
    setState(() => _loans = l);
    if (checkZero && l.isNotEmpty && _balance.abs() < 0.005) _offerCleanup();
  }

  double get _balance => (_loans ?? []).fold(0, (a, l) => a + l.amount);

  /// Saldo ist 0 -> anbieten, alle Buchungen zu löschen.
  Future<void> _offerCleanup() async {
    final ok = await confirm(context, 'Alles ausgeglichen 🎉',
        '$_name schuldet dir nichts mehr. Sollen alle ${_loans!.length} Buchungen gelöscht werden?', ok: 'Ja, aufräumen');
    if (ok) {
      await guard(context, () => repo.clearLoans(widget.person.id));
      _load();
    }
  }

  Future<void> _edit({Loan? loan, bool repayment = false}) async {
    final desc = TextEditingController(text: loan?.description ?? (repayment ? 'Rückzahlung' : ''));
    final amount = TextEditingController(text: loan == null ? '' : loan.amount.abs().toStringAsFixed(2).replaceAll('.', ','));
    var date = loan?.date ?? DateTime.now();
    var isRepay = loan == null ? repayment : loan.amount < 0;
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
        title: Text(loan == null ? 'Buchung für $_name' : 'Buchung bearbeiten'),
        content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.call_made), label: Text('Geborgt')),
              ButtonSegment(value: true, icon: Icon(Icons.call_received), label: Text('Zurück')),
            ],
            selected: {isRepay},
            onSelectionChanged: (s) => setS(() => isRepay = s.first),
          ),
          const SizedBox(height: 12),
          TextFormField(controller: desc, decoration: const InputDecoration(labelText: 'Wofür?')),
          const SizedBox(height: 12),
          MoneyField(controller: amount, label: 'Betrag', autofocus: loan == null, allowNegative: false),
          const SizedBox(height: 12),
          DateField(value: date, label: 'Datum', clearable: false, onChanged: (d) => setS(() => date = d ?? date)),
        ])),
        actions: [
          if (loan != null) TextButton(
            onPressed: () async {
              if (await confirm(c, 'Buchung löschen?', '„${loan.description}“ (${fmtMoney(loan.amount)}) wird entfernt.')) {
                await guard(context, () => repo.deleteLoan(loan.id));
                if (c.mounted) Navigator.pop(c, true);
              }
            },
            child: const Text('Löschen')),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
          FilledButton(onPressed: () async {
            if (!form.currentState!.validate()) return;
            final v = parseMoney(amount.text)!.abs() * (isRepay ? -1 : 1);
            final l = Loan(id: loan?.id ?? '', personId: widget.person.id, date: date, description: desc.text.trim(), amount: v);
            await guard(context, () => loan == null ? repo.addLoan(l) : repo.updateLoan(l));
            if (c.mounted) Navigator.pop(c, true);
          }, child: const Text('Speichern')),
        ],
      )),
    );
    if (ok == true) _load(checkZero: true);
  }

  Future<void> _rename() async {
    final ctl = TextEditingController(text: _name);
    final v = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      title: const Text('Umbenennen'),
      content: TextField(controller: ctl, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Abbrechen')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Speichern')),
      ]));
    if (v == null || v.trim().isEmpty) return;
    await guard(context, () => repo.renamePerson(widget.person.id, v.trim()));
    setState(() => _name = v.trim());
  }

  Future<void> _deletePerson() async {
    if (await confirm(context, 'Person löschen?', '$_name und alle Buchungen werden gelöscht.')) {
      await guard(context, () => repo.deletePerson(widget.person.id));
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loans = _loans;
    return Scaffold(
      appBar: AppBar(title: Text(_name), actions: [
        PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'rename') _rename();
            if (v == 'clear') _offerCleanup();
            if (v == 'delete') _deletePerson();
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'rename', child: Text('Umbenennen')),
            if (loans != null && loans.isNotEmpty) const PopupMenuItem(value: 'clear', child: Text('Alle Buchungen löschen')),
            const PopupMenuItem(value: 'delete', child: Text('Person löschen')),
          ],
        ),
      ]),
      body: loans == null
          ? const Center(child: CircularProgressIndicator())
          : Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 700), child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [
                  Expanded(child: Text(_balance > 0 ? 'Schuldet mir noch' : (_balance < 0 ? 'Ich schulde' : 'Ausgeglichen'),
                      style: const TextStyle(fontSize: 18))),
                  MoneyText(_balance.abs(), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                ]))),
                const SizedBox(height: 8),
                if (loans.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Keine offenen Buchungen.', textAlign: TextAlign.center)),
                for (final l in loans) ListTile(
                  leading: Icon(l.amount < 0 ? Icons.call_received : Icons.call_made,
                      color: l.amount < 0 ? Colors.green.shade700 : Colors.red.shade700),
                  title: Text(l.description.isEmpty ? (l.amount < 0 ? 'Rückzahlung' : 'Geborgt') : l.description),
                  subtitle: Text(fmtDate(l.date)),
                  trailing: MoneyText(l.amount.abs(), style: const TextStyle(fontSize: 16)),
                  onTap: () => _edit(loan: l),
                ),
                const SizedBox(height: 100),
              ],
            ))),
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, children: [
        FloatingActionButton.small(heroTag: 'repay', tooltip: 'Rückzahlung', onPressed: () => _edit(repayment: true), child: const Icon(Icons.call_received)),
        const SizedBox(height: 8),
        FloatingActionButton.extended(heroTag: 'lend', onPressed: () => _edit(), icon: const Icon(Icons.call_made), label: const Text('Geborgt')),
      ]),
    );
  }
}
