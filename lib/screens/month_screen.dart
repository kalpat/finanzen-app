import 'package:flutter/material.dart';
import '../models.dart';
import '../repo.dart';
import '../widgets/common.dart';
import '../widgets/sync_dialog.dart';
import '../widgets/selection.dart';
import '../widgets/template_sync.dart';

/// Monatsansicht – entspricht einem Monatsblatt der Excel.
class MonthScreen extends StatefulWidget {
  final int version;
  /// Zusätzliche Menüpunkte (Neu laden, andere Datenbank) – auf dem Handy im Monatsmenü, da keine AppBar
  final List<PopupMenuEntry<String>> extraItems;
  final void Function(String value)? onExtra;
  const MonthScreen({super.key, required this.version, this.extraItems = const [], this.onExtra});
  @override
  State<MonthScreen> createState() => _MonthScreenState();
}

class _MonthScreenState extends State<MonthScreen> with TickerProviderStateMixin, ListSelection<MonthScreen> {
  List<Month> _months = [];
  Month? _current;
  MonthData? _data;
  Settings _settings = Settings();
  bool _loading = true;
  late final TabController _tabsWide = TabController(length: 5, vsync: this);
  late final TabController _tabsNarrow = TabController(length: 6, vsync: this);

  @override
  void dispose() { _tabsWide.dispose(); _tabsNarrow.dispose(); super.dispose(); }

  @override
  void initState() { super.initState(); _init(); }

  @override
  void didUpdateWidget(covariant MonthScreen old) {
    super.didUpdateWidget(old);
    if (old.version != widget.version) _reload();
  }

  Future<void> _init() async {
    final months = await guard(context, repo.months);
    if (months == null || !mounted) return;
    _settings = await repo.settings();
    final (cy, cm) = Period.monthFor(DateTime.now(), _settings.periodStartDay);
    Month? cur = months.where((m) => m.year == cy && m.month == cm).firstOrNull;
    cur ??= months.isNotEmpty ? months.last : null;
    setState(() { _months = months; _current = cur; _loading = false; });
    await _reload();
  }

  Future<void> _reload() async {
    final months = await guard(context, repo.months);
    if (months == null || !mounted) return;
    _settings = await repo.settings();
    _months = months;
    if (_current != null) _current = months.where((m) => m.id == _current!.id).firstOrNull ?? (months.isNotEmpty ? months.last : null);
    if (_current == null) { setState(() => _data = null); return; }
    final d = await guard(context, () => repo.monthData(_current!));
    if (d != null && mounted) setState(() => _data = d);
  }

  Future<void> _select(Month m) async {
    setState(() { _current = m; _data = null; selClearAll(); });
    await _reload();
  }

  Future<void> _touch() async {
    if (_current != null) await repo.touch(_current!.id);
    await _reload();
  }

  // ---------- Monat anlegen / löschen ----------
  /// Pfeil nach rechts hinter dem letzten Monat: Folgemonat aus den Vorlagen anlegen.
  Future<void> _nextMonth() async {
    final i = _months.indexOf(_current!);
    if (i < _months.length - 1) { await _select(_months[i + 1]); return; }
    final last = _months.last;
    final y = last.month == 12 ? last.year + 1 : last.year;
    final m = last.month == 12 ? 1 : last.month + 1;
    final created = await guard(context, () => repo.ensureMonth(y, m));
    if (created != null) { _months = await repo.months(); await _select(_months.firstWhere((x) => x.id == created.id)); }
  }

  Future<void> _newMonth() async {
    var year = DateTime.now().year;
    var month = DateTime.now().month;
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: const Text('Monat anlegen'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: DropdownButtonFormField<int>(
            initialValue: month, decoration: const InputDecoration(labelText: 'Monat'),
            items: [for (var i = 1; i <= 12; i++) DropdownMenuItem(value: i, child: Text(monthNames[i - 1]))],
            onChanged: (v) => setS(() => month = v ?? month))),
          const SizedBox(width: 12),
          SizedBox(width: 110, child: DropdownButtonFormField<int>(
            initialValue: year, decoration: const InputDecoration(labelText: 'Jahr'),
            items: [for (var y = DateTime.now().year - 1; y <= DateTime.now().year + 2; y++) DropdownMenuItem(value: y, child: Text('$y'))],
            onChanged: (v) => setS(() => year = v ?? year))),
        ]),
        const SizedBox(height: 8),
        const Text('Der Monat wird mit den Vorlagen (Fixkosten, Kredite, Wochenbudgets) gefüllt.', style: TextStyle(fontSize: 12)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Anlegen')),
      ],
    )));
    if (ok != true) return;
    if (_months.any((m) => m.year == year && m.month == month)) {
      await _select(_months.firstWhere((m) => m.year == year && m.month == month));
      return;
    }
    final created = await guard(context, () => repo.ensureMonth(year, month));
    if (created != null) { _months = await repo.months(); await _select(_months.firstWhere((m) => m.id == created.id)); }
  }

  /// Eigenen Zeitraum für den Monat festlegen, Bargeldwochen neu berechnen
  Future<void> _editPeriod() async {
    final m = _current!;
    final std = Period.of(m.year, m.month, _settings.periodStartDay);
    var cur = m.period(_settings.periodStartDay);
    var from = cur.from, to = cur.to;
    var recalc = true, prorate = true;
    String preview() {
      if (to.isBefore(from)) return 'Ende liegt vor dem Beginn.';
      final p = Period(from, to);
      final weeks = prorate ? p.weeksClipped() : p.weeks();
      final w = _settings.defaultWeekBudget;
      final parts = [for (final x in weeks) '${fmtShort(x.from)}–${fmtShort(x.to)}: ${fmtMoney(prorate && x.days < 7 ? (w * x.days / 7).roundToDouble() : w)}'];
      return '${p.days} Tage, ${weeks.length} Wochen:\n${parts.join('\n')}';
    }
    final ok = await showDialog<String>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: Text('Zeitraum ${m.label}'),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Standard laut Zahltag: ${fmtDate(std.from)} – ${fmtDate(std.to)}', style: Theme.of(c).textTheme.bodySmall),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DateField(value: from, label: 'Beginnt am', clearable: false, onChanged: (d) => setS(() => from = d ?? from))),
          const SizedBox(width: 8),
          Expanded(child: DateField(value: to, label: 'Endet am', clearable: false, onChanged: (d) => setS(() => to = d ?? to))),
        ]),
        const SizedBox(height: 8),
        CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: recalc, onChanged: (v) => setS(() => recalc = v ?? true),
            title: const Text('Bargeldwochen neu berechnen'),
            subtitle: const Text('Nicht übertragene Wochen werden ersetzt; Wochen mit Übertrag und eigene Posten bleiben.', style: TextStyle(fontSize: 12))),
        if (recalc) CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: prorate, onChanged: (v) => setS(() => prorate = v ?? true),
            title: const Text('Angebrochene Wochen anteilig'),
            subtitle: const Text('Randwochen bekommen Tage/7 des Wochenbudgets – sonst nur Wochen mit mindestens 4 Tagen im Zeitraum.', style: TextStyle(fontSize: 12))),
        if (recalc) Padding(padding: const EdgeInsets.only(top: 4), child: Text(preview(), style: Theme.of(c).textTheme.bodySmall)),
      ]))),
      actions: [
        if (m.hasCustomPeriod) TextButton(onPressed: () => Navigator.pop(c, 'reset'), child: const Text('Standard verwenden')),
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Abbrechen')),
        FilledButton(onPressed: to.isBefore(from) ? null : () => Navigator.pop(c, 'save'), child: const Text('Übernehmen')),
      ],
    )));
    if (ok == null) return;
    final isStd = ok == 'reset' || (from == std.from && to == std.to);
    await guard(context, () => repo.setMonthPeriod(m, isStd ? null : from, isStd ? null : to, recalcWeeks: recalc, prorate: prorate));
    await _reload();
  }

  Future<void> _syncTemplates() async {
    await showSyncDialog(context, preselect: _current);
    await _reload();
  }

  Future<void> _deleteMonth() async {
    final m = _current!;
    if (await confirm(context, '${m.label} löschen?', 'Alle Einträge dieses Monats werden gelöscht.')) {
      await guard(context, () => repo.deleteMonth(m.id));
      _current = null;
      await _init();
    }
  }

  // ---------- Dialoge ----------
  /// Verbindung zur Vorlage – nur wenn es sie noch gibt und der Monat der aktuelle oder ein späterer ist.
  Future<TemplateLink?> _templateLink(String? templateId) async {
    if (templateId == null) return null;
    return guard<TemplateLink?>(context, () async {
      final t = await repo.templateOf(templateId);
      return t != null && await repo.isCurrentOrLater(_current!) ? TemplateLink(t) : null;
    });
  }

  /// Angehakte Änderungen in die Vorlage übernehmen
  Future<void> _syncBack(TemplateLink l, String name, double amount, DateTime? due) async {
    if (!l.any || !mounted) return;
    await guard(context, () => repo.updateTemplateFrom(l.template.id, _current!,
        name: l.name ? name : null, amount: l.amount ? amount : null, dueDay: l.due ? due?.day : null));
    if (mounted) snack(context, 'Vorlage „${l.template.name}“ angepasst.');
  }

  static final _weekName = RegExp(r'^\s*Woche \d+\s*$');

  /// Auswahl „Monatlich wiederholen“ – nur im aktuellen oder einem späteren Monat
  Future<RepeatChoice?> _repeatChoice() async =>
      await guard(context, () => repo.isCurrentOrLater(_current!)) == true ? RepeatChoice() : null;

  Future<void> _makeRecurring(RepeatChoice c, String postId, String section, String name, double amount, int? day) async {
    if (!c.on || !mounted) return;
    final t = await guard(context, () => repo.makeRecurring(postId, _current!,
        Recurring(id: '', section: section, name: name, amount: amount, dueDay: day, endDate: c.endDate)));
    if (t != null && mounted) snack(context, 'Vorlage „${t.name}“ angelegt.');
  }

  /// null = abgebrochen, false = nur hier löschen, true = Vorlage ebenfalls löschen
  Future<bool?> _confirmDelete(BuildContext c, String title, String name, TemplateLink? link) async {
    if (link == null) return await confirm(c, title, '„$name“ wird entfernt.') ? false : null;
    return showDeleteWithTemplateDialog(c, title: title, name: name, template: link.template, monthLabel: _current!.label);
  }

  Future<void> _editNetIncome() async {
    final ctl = TextEditingController(text: _current!.netIncome.toStringAsFixed(2).replaceAll('.', ','));
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Netto-Einkommen'),
      content: Form(key: form, child: MoneyField(controller: ctl, label: 'Netto-Einkommen', autofocus: true)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () { if (form.currentState!.validate()) Navigator.pop(c, true); }, child: const Text('Speichern')),
      ]));
    if (ok == true) {
      await guard(context, () => repo.updateNetIncome(_current!.id, parseMoney(ctl.text)!));
      await _reload();
    }
  }

  Future<void> _editEntry(Section section, [Entry? e]) async {
    final name = TextEditingController(text: e?.name ?? '');
    final amount = TextEditingController(text: e == null ? '' : e.amount.toStringAsFixed(2).replaceAll('.', ','));
    var paid = e?.paid ?? !section.hasPaid;
    var deferred = e?.deferred ?? false;
    var due = e?.dueDate;
    final link = await _templateLink(e?.templateId);
    final repeat = section.hasPaid && link == null && !(e?.isCarried ?? false) ? await _repeatChoice() : null;
    if (!mounted) return;
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: Text(e == null ? '${section.title}: neu' : '${section.title}: bearbeiten'),
      content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: name, autofocus: e == null, decoration: const InputDecoration(labelText: 'Bezeichnung'),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Bezeichnung eingeben' : null),
        const SizedBox(height: 12),
        MoneyField(controller: amount, label: section == Section.other ? 'Betrag (Gutschrift als Minus)' : 'Betrag'),
        if (section.hasDue) ...[
          const SizedBox(height: 12),
          DateField(value: due, label: 'Fällig am', onChanged: (d) => setS(() => due = d)),
        ],
        if (link != null) TemplateSyncBox(link: link, name: name, amount: amount, oldName: e!.name, oldAmount: e.amount, oldDue: e.dueDate, due: due),
        if (repeat != null) RepeatBox(choice: repeat, day: section.hasDue ? due?.day : null),
        if (e != null && e.isCarried) Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: [
            Icon(Icons.history, size: 16, color: Colors.orange.shade800),
            const SizedBox(width: 6),
            Expanded(child: Text('Übernommen aus ${e.originLabel} – dort nicht bezahlbar.', style: TextStyle(fontSize: 12, color: Colors.orange.shade800))),
          ])),
        if (section.hasPaid) ...[
          const SizedBox(height: 8),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Bezahlt / abgebucht'),
              value: paid, onChanged: deferred ? null : (v) => setS(() => paid = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero,
              title: const Text('Diesen Monat nicht bezahlbar'),
              subtitle: const Text('Zählt hier nicht mit und wird im Folgemonat vorgemerkt.', style: TextStyle(fontSize: 12)),
              activeThumbColor: Colors.red.shade700,
              value: deferred, onChanged: (v) => setS(() { deferred = v; if (v) paid = false; })),
        ],
      ]))),
      actions: [
        if (e != null) TextButton(onPressed: () async {
          final choice = await _confirmDelete(c, 'Eintrag löschen?', e.name, link);
          if (choice == null) return;
          if (!mounted) return;
          await guard(context, () => repo.deleteEntry(e.id));
          if (choice && mounted) await guard(context, () => repo.deleteTemplateFrom(link!.template.id, _current!));
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Löschen')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () async {
          if (!form.currentState!.validate()) return;
          final entry = Entry(id: e?.id ?? '', monthId: _current!.id, section: section, name: name.text.trim(),
              amount: parseMoney(amount.text)!, paid: paid, dueDate: due,
              sortOrder: e?.sortOrder ?? (_data?.of(section).length ?? 0),
              templateId: e?.templateId, deferred: e?.deferred ?? false, originId: e?.originId, originLabel: e?.originLabel);
          Entry? saved;
          try {
            if (e == null) { saved = await repo.addEntry(entry); } else { await repo.updateEntry(entry); saved = entry; }
          } catch (err) {
            snack(context, 'Fehler: $err');
          }
          if (saved != null && link != null) await _syncBack(link, entry.name, entry.amount, entry.dueDate);
          if (saved != null && repeat != null) await _makeRecurring(repeat, saved.id, section.db, entry.name, entry.amount, due?.day);
          if (saved != null && deferred != (e?.deferred ?? false)) {
            final sv = saved;
            await guard(context, () => repo.setDeferred(sv, _current!, deferred));
          }
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Speichern')),
      ],
    )));
    if (ok == true) _touch();
  }

  Future<void> _editBudget([Budget? b]) async {
    final name = TextEditingController(text: b?.name ?? 'Woche ${(_data?.budgets.length ?? 0) + 1}');
    final budget = TextEditingController(text: b == null ? '50' : b.budget.toStringAsFixed(2).replaceAll('.', ','));
    final spent = TextEditingController(text: b == null ? '0' : b.spent.toStringAsFixed(2).replaceAll('.', ','));
    var from = b?.dateFrom;
    var to = b?.dateTo;
    final link = await _templateLink(b?.templateId);
    // Bargeldwochen entstehen ohnehin in jedem Monat neu
    final repeat = link == null && !_weekName.hasMatch(b?.name ?? '') ? await _repeatChoice() : null;
    if (!mounted) return;
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: Text(b == null ? 'Budget: neu' : 'Budget: bearbeiten'),
      content: Form(key: form, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Bezeichnung'),
            validator: (v) => (v == null || v.trim().isEmpty) ? 'Bezeichnung eingeben' : null),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DateField(value: from, label: 'von', onChanged: (d) => setS(() => from = d))),
          const SizedBox(width: 8),
          Expanded(child: DateField(value: to, label: 'bis', onChanged: (d) => setS(() => to = d))),
        ]),
        const SizedBox(height: 12),
        MoneyField(controller: budget, label: 'Budget', allowNegative: false),
        const SizedBox(height: 12),
        MoneyField(controller: spent, label: 'Übertragen / ausgegeben', allowNegative: false),
        if (link != null) TemplateSyncBox(link: link, name: name, amount: budget, oldName: b!.name, oldAmount: b.budget),
        if (repeat != null) ListenableBuilder(listenable: name, builder: (_, _) =>
            _weekName.hasMatch(name.text) ? const SizedBox.shrink() : RepeatBox(choice: repeat, withEnd: false)),
      ]))),
      actions: [
        if (b != null) TextButton(onPressed: () async {
          final choice = await _confirmDelete(c, 'Budget löschen?', b.name, link);
          if (choice == null) return;
          if (!mounted) return;
          await guard(context, () => repo.deleteBudget(b.id));
          if (choice && mounted) await guard(context, () => repo.deleteTemplateFrom(link!.template.id, _current!));
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Löschen')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () async {
          if (!form.currentState!.validate()) return;
          final nb = Budget(id: b?.id ?? '', monthId: _current!.id, name: name.text.trim(), dateFrom: from, dateTo: to,
              budget: parseMoney(budget.text)!, spent: parseMoney(spent.text)!, sortOrder: b?.sortOrder ?? (_data?.budgets.length ?? 0),
              templateId: b?.templateId);
          final savedId = await guard(context, () async {
            if (b == null) return (await repo.addBudget(nb)).id;
            await repo.updateBudget(nb);
            return b.id;
          });
          if (savedId != null && link != null) await _syncBack(link, nb.name, nb.budget, null);
          if (savedId != null && repeat != null && !_weekName.hasMatch(nb.name)) {
            await _makeRecurring(repeat, savedId, 'budget', nb.name, nb.budget, null);
          }
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Speichern')),
      ],
    )));
    if (ok == true) _touch();
  }

  Future<void> _editCig([CigSaving? s]) async {
    final amount = TextEditingController(text: s == null ? '' : s.amount.toStringAsFixed(2).replaceAll('.', ','));
    var date = s?.date ?? DateTime.now();
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, setS) => AlertDialog(
      title: const Text('Sparen'),
      content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
        DateField(value: date, label: 'Datum', clearable: false, onChanged: (d) => setS(() => date = d ?? date)),
        const SizedBox(height: 12),
        MoneyField(controller: amount, label: 'Gespart', autofocus: true),
      ])),
      actions: [
        if (s != null) TextButton(onPressed: () async {
          await guard(context, () => repo.deleteCig(s.id));
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Löschen')),
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Abbrechen')),
        FilledButton(onPressed: () async {
          if (!form.currentState!.validate()) return;
          final ns = CigSaving(id: s?.id ?? '', monthId: _current!.id, date: date, amount: parseMoney(amount.text)!);
          await guard(context, () => s == null ? repo.addCig(ns) : repo.updateCig(ns));
          if (c.mounted) Navigator.pop(c, true);
        }, child: const Text('Speichern')),
      ],
    )));
    if (ok == true) _touch();
  }

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final header = _monthHeader(context);
    if (_current == null) {
      return Column(children: [header, const Expanded(child: Center(child: Text('Noch kein Monat vorhanden – Menü oben rechts → „Bestimmten Monat anlegen“.')))]);
    }
    final d = _data;
    return Column(children: [
      header,
      Expanded(
        child: d == null
            ? const Center(child: CircularProgressIndicator())
            : LayoutBuilder(builder: (ctx, box) {
                final wide = box.maxWidth >= 1000;
                final sectionTabs = [
                  _tab('Fixkosten', d.open(Section.fixed) > 0 || d.deferredTotal(Section.fixed) > 0),
                  _tab('Kredite', d.open(Section.credit) > 0 || d.deferredTotal(Section.credit) > 0),
                  _tab('Sonstiges', false),
                  _tab('Bargeld', d.budgetTotal - d.budgetSpent > 0),
                  _tab('Sparen', false),
                ];
                final sectionViews = [
                  _tabList(_entries(d, Section.fixed)),
                  _tabList(_entries(d, Section.credit)),
                  _tabList(_entries(d, Section.other)),
                  _tabList(_budgets(d)),
                  _tabList(_cigs(d)),
                ];
                if (wide) {
                  // Desktop: Übersicht links fest, Bereiche rechts
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 360, child: ListView(padding: const EdgeInsets.all(12), children: [_overview(d)])),
                    Expanded(child: Column(children: [
                      Material(color: Theme.of(context).colorScheme.surface,
                          child: TabBar(controller: _tabsWide, tabs: sectionTabs)),
                      Expanded(child: TabBarView(controller: _tabsWide, children: sectionViews)),
                    ])),
                  ]);
                }
                // Handy: dünne Kennzahlen-Zeile, Übersicht als eigener Reiter
                return Column(children: [
                  _strip(d),
                  Material(
                    color: Theme.of(context).colorScheme.surface,
                    child: TabBar(controller: _tabsNarrow, isScrollable: true, tabAlignment: TabAlignment.start,
                        tabs: [const Tab(text: 'Übersicht'), ...sectionTabs]),
                  ),
                  Expanded(child: TabBarView(controller: _tabsNarrow, children: [
                    _tabList(_overview(d)),
                    ...sectionViews,
                  ])),
                ]);
              }),
      ),
    ]);
  }

  /// Eine Zeile mit den zwei wichtigsten Zahlen – immer sichtbar, auch in den Bereichs-Reitern
  Widget _strip(MonthData d) {
    final t = Theme.of(context).textTheme;
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(children: [
        Text('REST ', style: t.labelMedium),
        MoneyText(d.rest, style: t.titleSmall, colored: true),
        const Spacer(),
        Text('noch offen ', style: t.labelMedium),
        MoneyText(d.gesamtOffen, style: t.titleSmall?.copyWith(color: d.gesamtOffen > 0 ? Colors.orange.shade800 : Colors.green.shade700)),
      ]),
    );
  }

  Tab _tab(String text, bool dot) => Tab(child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(text),
        if (dot) ...[const SizedBox(width: 6), Container(width: 7, height: 7, decoration: BoxDecoration(color: Colors.orange.shade800, shape: BoxShape.circle))],
      ]));

  Widget _tabList(Widget card) => RefreshIndicator(
        onRefresh: _reload,
        child: ListView(padding: const EdgeInsets.all(12), children: [card, const SizedBox(height: 80)]));

  Widget _monthHeader(BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: SafeArea(
          bottom: false,
          child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            IconButton(
              tooltip: 'Vormonat', icon: const Icon(Icons.chevron_left),
              onPressed: _current == null || _months.indexOf(_current!) <= 0 ? null : () => _select(_months[_months.indexOf(_current!) - 1])),
            Expanded(child: DropdownButtonHideUnderline(child: DropdownButton<Month>(
              value: _current, isExpanded: true,
              selectedItemBuilder: (ctx) => [for (final m in _months) Align(alignment: Alignment.centerLeft, child: Column(
                mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(m.label, style: Theme.of(ctx).textTheme.titleMedium),
                  Text(_periodText(m), style: Theme.of(ctx).textTheme.bodySmall),
                ]))],
              items: [for (final m in _months) DropdownMenuItem(value: m, child: Text('${m.label}  ·  ${_periodText(m)}'))],
              onChanged: (m) { if (m != null) _select(m); },
            ))),
            IconButton(
              tooltip: _current != null && _months.indexOf(_current!) >= _months.length - 1 ? 'Folgemonat anlegen' : 'Folgemonat',
              icon: const Icon(Icons.chevron_right),
              onPressed: _current == null ? null : _nextMonth),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'sync') _syncTemplates();
                if (v == 'period') _editPeriod();
                if (v == 'new') _newMonth();
                if (v == 'delete') _deleteMonth();
                widget.onExtra?.call(v);
              },
              itemBuilder: (_) => [
                if (_current != null) ...const [
                  PopupMenuItem(value: 'period', child: Text('Zeitraum & Bargeldwochen…')),
                  PopupMenuItem(value: 'sync', child: Text('Vorlagen abgleichen')),
                  PopupMenuItem(value: 'new', child: Text('Bestimmten Monat anlegen')),
                  PopupMenuItem(value: 'delete', child: Text('Monat löschen')),
                ] else const PopupMenuItem(value: 'new', child: Text('Bestimmten Monat anlegen')),
                if (widget.extraItems.isNotEmpty) const PopupMenuDivider(),
                ...widget.extraItems,
              ]),
          ]),
        ),
        ),
      );

  String _periodText(Month m) {
    final p = m.period(_settings.periodStartDay);
    return '${fmtShort(p.from)} – ${fmtDate(p.to)}';
  }

  Widget _overview(MonthData d) {
    final t = Theme.of(context).textTheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('REST', style: t.labelSmall),
              MoneyText(d.rest, style: t.titleLarge, colored: true),
            ])),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Noch offen', style: t.labelSmall),
              MoneyText(d.gesamtOffen, style: t.titleLarge?.copyWith(color: d.gesamtOffen > 0 ? Colors.orange.shade800 : Colors.green.shade700)),
            ])),
          ]),
        ),
        const Divider(height: 1),
        ListTile(
          dense: true,
          title: const Text('Netto-Einkommen'),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            MoneyText(d.month.netIncome, style: t.titleMedium),
            const SizedBox(width: 4),
            const Icon(Icons.edit, size: 18),
          ]),
          onTap: _editNetIncome,
        ),
        KeyValue('Fixkosten', -d.total(Section.fixed)),
        KeyValue('Kredite', -d.total(Section.credit)),
        KeyValue('Sonstige Ausgaben', -d.total(Section.other)),
        KeyValue('Bargeld / Budget', -d.budgetTotal),
        if (d.deferredAll > 0) KeyValue('Nicht bezahlbar (in Folgemonat)', -d.deferredAll, colored: true),
        const Divider(),
        KeyValue('Rest-Budget ohne Kredite', d.restOhneKredite),
        KeyValue('Ausgaben gesamt', -d.ausgaben),
        KeyValue('REST', d.rest, bold: true, colored: true),
        KeyValue('Gesamt noch offen', d.gesamtOffen, bold: true),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Text('Aktualisiert: ${fmtDate(d.month.updatedAt)}', style: t.bodySmall),
        ),
      ]),
    );
  }

  Widget _entries(MonthData d, Section s) {
    final rows = d.of(s);
    final ids = rows.map((e) => e.id).toList();
    final byId = {for (final e in rows) e.id: e};
    final sel = selOf(s.db);
    final total = d.total(s);
    final open = d.open(s);
    return SectionCard(
      title: s.title,
      trailing: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
        MoneyText(total, style: Theme.of(context).textTheme.titleMedium),
        if (s.hasPaid) Text('offen: ${fmtMoney(open)}', style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: open > 0 ? Colors.orange.shade800 : Colors.green.shade700)),
        if (s.hasPaid && d.deferredTotal(s) > 0) Text('nicht bezahlbar: ${fmtMoney(d.deferredTotal(s))}',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.red.shade700)),
      ]),
      onAdd: () => _editEntry(s),
      selection: selSummary(s.db, ids, (id) => byId[id]!.deferred ? 0 : byId[id]!.amount, open: s.hasPaid ? (id) => byId[id]!.open : null),
      children: [
        if (rows.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Keine Einträge', style: TextStyle(color: Colors.grey))),
        for (final e in rows) ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          selected: sel.contains(e.id),
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.6),
          tileColor: e.deferred
              ? Colors.red.withValues(alpha: 0.14)
              : (e.isCarried ? Colors.orange.withValues(alpha: 0.14) : null),
          leading: s.hasPaid
              ? (e.deferred
                  ? Icon(Icons.block, color: Colors.red.shade700)
                  : Checkbox(value: e.paid, onChanged: (v) async { await guard(context, () => repo.setPaid(e.id, v ?? false)); _touch(); }))
              : null,
          title: Text(e.name, style: TextStyle(
              decoration: s.hasPaid && e.paid ? TextDecoration.lineThrough : null,
              color: e.deferred ? Colors.red.shade700 : (s.hasPaid && e.paid ? Colors.grey : null))),
          subtitle: e.deferred
              ? Text('Diesen Monat nicht bezahlbar – im Folgemonat vorgemerkt', style: TextStyle(color: Colors.red.shade700))
              : (e.isCarried
                  ? Text('Übernommen aus ${e.originLabel}', style: TextStyle(color: Colors.orange.shade800))
                  : (s.hasDue && e.dueDate != null ? Text('fällig ${fmtShort(e.dueDate)}') : null)),
          trailing: MoneyText(e.amount, colored: s == Section.other && e.amount < 0,
              style: e.deferred ? TextStyle(decoration: TextDecoration.lineThrough, color: Colors.red.shade700) : null),
          onTap: () => selTap(s.db, ids, e.id, () => _editEntry(s, e)),
          onLongPress: () => selLongPress(s.db, e.id),
        ),
      ],
    );
  }

  Widget _budgets(MonthData d) {
    final ids = d.budgets.map((b) => b.id).toList();
    final byId = {for (final b in d.budgets) b.id: b};
    final sel = selOf('budget');
    return SectionCard(
        title: 'Bargeld / Revolut Budget',
        trailing: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          MoneyText(d.budgetTotal, style: Theme.of(context).textTheme.titleMedium),
          Text('übertragen: ${fmtMoney(d.budgetSpent)}', style: Theme.of(context).textTheme.bodySmall),
        ]),
        onAdd: () => _editBudget(),
        selection: selSummary('budget', ids, (id) => byId[id]!.budget, open: (id) => byId[id]!.remaining),
        children: [
          if (d.budgets.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Keine Budgets', style: TextStyle(color: Colors.grey))),
          for (final b in d.budgets) ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            selected: sel.contains(b.id),
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.6),
            title: Text(b.name),
            subtitle: b.dateFrom != null || b.dateTo != null ? Text('${fmtShort(b.dateFrom)} – ${fmtShort(b.dateTo)}') : null,
            trailing: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
              MoneyText(b.budget),
              Text(b.spent == 0 ? 'offen' : '${fmtMoney(b.spent)} übertragen', style: Theme.of(context).textTheme.bodySmall),
            ]),
            onTap: () => selTap('budget', ids, b.id, () => _editBudget(b)),
            onLongPress: () => selLongPress('budget', b.id),
          ),
        ],
      );
  }

  Widget _cigs(MonthData d) {
    final ids = d.cigs.map((c) => c.id).toList();
    final byId = {for (final c in d.cigs) c.id: c};
    final sel = selOf('cig');
    return SectionCard(
        title: 'Sparen',
        trailing: MoneyText(d.cigTotal, style: Theme.of(context).textTheme.titleMedium),
        onAdd: () => _editCig(),
        selection: selSummary('cig', ids, (id) => byId[id]!.amount),
        children: [
          for (final c in d.cigs) ListTile(
            dense: true, visualDensity: VisualDensity.compact,
            selected: sel.contains(c.id),
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.6),
            title: Text(fmtDate(c.date)), trailing: MoneyText(c.amount),
            onTap: () => selTap('cig', ids, c.id, () => _editCig(c)),
            onLongPress: () => selLongPress('cig', c.id)),
        ],
      );
  }
}
