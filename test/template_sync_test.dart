import 'dart:io';
import 'package:finanzen/models.dart';
import 'package:finanzen/repo.dart';
import 'package:finanzen/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Repo pc;
  final now = DateTime.now();
  Month at(List<Month> ms, int offset) { // offset 0 = aktueller Monat
    final (y, m) = Period.monthFor(now, 1);
    final d = DateTime(y, m + offset);
    return ms.firstWhere((x) => x.year == d.year && x.month == d.month);
  }

  Future<Repo> device(String name, String remote, {bool createNew = false}) async {
    final saved = workingDirOverride;
    workingDirOverride = (await Directory('${tmp.path}/$name').create()).path;
    final d = Repo();
    await d.open(DbLocation(remote, 'test.db'), createNew: createNew);
    workingDirOverride = saved;
    return d;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Repo.initPlatform();
    tmp = await Directory.systemTemp.createTemp('finanzen_vorlagen');
    workingDirOverride = (await Directory('${tmp.path}/work').create()).path; // auch für Sicherungen
    pc = await device('pc', '${tmp.path}/test.db', createNew: true);
    await pc.saveSettings(Settings(periodStartDay: 1, netIncome: 3000, defaultWeekBudget: 50));
  });
  tearDown(() async { await pc.close(); await tmp.delete(recursive: true); });

  Future<Recurring> tpl(String section, String name, double amount, {int? day}) =>
      pc.addRecurring(Recurring(id: '', section: section, name: name, amount: amount, dueDay: day));
  Future<void> resetMonths() async {
    for (final m in await pc.months()) { await pc.deleteMonth(m.id); }
    final d = DateTime(now.year, now.month + 1);
    await pc.ensureMonth(now.year, now.month);
    await pc.ensureMonth(d.year, d.month);
  }

  group('Derselbe Monat auf zwei Geräten angelegt', () {
    late Repo phone;
    setUp(() async {
      await tpl('fixed', 'Miete', 950);
      await tpl('credit', 'Rate', 10, day: 5);
      await tpl('credit', 'Rate', 18, day: 15); // gleicher Name, andere Vorlage
      await tpl('budget', 'Getränke', 100);
      await pc.flush();
      phone = await device('phone', '${tmp.path}/test.db');
    });
    tearDown(() => phone.close());

    Future<void> syncBoth() async {
      await pc.flush();
      for (var i = 0; i < 3; i++) {
        await phone.checkRemote(); await phone.flush();
        await pc.checkRemote(); await pc.flush();
      }
    }

    test('Posten und Wochen bleiben einfach, Bezahltes und Bearbeitetes gewinnt, beide Geräte gleich', () async {
      final a = await pc.ensureMonth(2030, 6);
      final b = await phone.ensureMonth(2030, 6);
      final pd = await phone.monthData(b);
      await phone.setPaid(pd.of(Section.fixed).single.id, true);
      final week = pd.budgets.first..spent = 20;
      await phone.updateBudget(week);
      await syncBoth();
      final ids = <Set<String>>[];
      for (final dev in [pc, phone]) {
        final d = await dev.monthData((await dev.months()).singleWhere((x) => x.year == 2030));
        expect(d.of(Section.fixed).single.paid, isTrue);
        expect(d.of(Section.credit).map((e) => e.amount), [10, 18]);
        expect(d.budgets.where((x) => x.name == 'Getränke').length, 1);
        expect(d.budgets.length, Period.of(2030, 6, 1).weeks().length + 1);
        expect(d.budgets.firstWhere((x) => x.name == week.name).spent, 20);
        ids.add({...d.entries.map((e) => e.id), ...d.budgets.map((e) => e.id)});
      }
      expect(ids[0], ids[1]);
      expect(a.id, isNot(b.id));
    });

    test('verschieden hohe bezahlte Posten werden nicht verworfen', () async {
      final a = await pc.ensureMonth(2030, 6);
      final b = await phone.ensureMonth(2030, 6);
      for (final (dev, m, v) in [(pc, a, 950.0), (phone, b, 960.0)]) {
        final e = (await dev.monthData(m)).of(Section.fixed).single;
        await dev.updateEntry(e..paid = true..amount = v);
      }
      await syncBoth();
      final d = await pc.monthData((await pc.months()).singleWhere((x) => x.year == 2030));
      expect(d.of(Section.fixed).map((e) => e.amount).toSet(), {950, 960});
    });

    test('eigener Zeitraum des einen Geräts bleibt erhalten', () async {
      await pc.ensureMonth(2030, 6);
      final b = await phone.ensureMonth(2030, 6);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await phone.setMonthPeriod(b, DateTime(2030, 6, 1), DateTime(2030, 7, 2), recalcWeeks: false);
      await syncBoth();
      for (final dev in [pc, phone]) {
        expect((await dev.months()).singleWhere((x) => x.year == 2030).periodTo, DateTime(2030, 7, 2));
      }
    });

    test('von Hand angelegte gleichnamige Posten bleiben', () async {
      final a = await pc.ensureMonth(2030, 6);
      for (var i = 0; i < 2; i++) {
        await pc.addEntry(Entry(id: '', monthId: a.id, section: Section.other, name: 'Amazon', amount: 9, paid: true, sortOrder: i));
      }
      await syncBoth();
      expect((await phone.monthData((await phone.months()).singleWhere((x) => x.year == 2030))).of(Section.other).length, 2);
    });
  });

  test('Abgleich ordnet gleichnamige Vorlagen über die ID zu', () async {
    final a = await tpl('credit', 'Rate', 10, day: 5);
    final b = await tpl('credit', 'Rate', 18, day: 15);
    await resetMonths();
    final cur = at(await pc.months(), 0);
    for (var i = 0; i < 2; i++) { expect((await pc.syncTemplates(cur)).isEmpty, isTrue); }
    final d = await pc.monthData(cur);
    expect({for (final e in d.of(Section.credit)) e.templateId: e.amount}, {a.id: 10, b.id: 18});
  });

  test('Betrag zurück in die Vorlage: Folgemonat zieht mit, Bezahltes, Angepasstes und Vergangenes nicht', () async {
    final strom = await tpl('fixed', 'Strom', 77);
    final gas = await tpl('fixed', 'Gas', 50);
    await resetMonths();
    final past = DateTime(now.year, now.month - 1), later = DateTime(now.year, now.month + 2);
    await pc.ensureMonth(past.year, past.month);
    await pc.ensureMonth(later.year, later.month);
    final ms = await pc.months();
    Future<Entry> entry(int off, Recurring t) async => (await pc.monthData(at(ms, off))).entries.singleWhere((e) => e.templateId == t.id);
    await pc.setPaid((await entry(2, strom)).id, true);
    await pc.updateEntry((await entry(1, gas))..amount = 55);
    await pc.updateTemplateFrom(strom.id, at(ms, 0), amount: 90);
    await pc.updateTemplateFrom(gas.id, at(ms, 0), amount: 60);
    final t = await pc.templateOf(strom.id);
    expect((t!.amount, t.name, t.active), (90, 'Strom', true));
    expect((await entry(-1, strom)).amount, 77);
    expect((await entry(1, strom)).amount, 90);
    expect((await entry(2, strom)).amount, 77, reason: 'bezahlt');
    expect((await entry(1, gas)).amount, 55, reason: 'von Hand angepasst');
    expect((await entry(2, gas)).amount, 60);
  });

  test('Name und Abbuchungstag zurück in die Vorlage, Budget ebenso', () async {
    final rate = await tpl('credit', 'Rate', 20, day: 5);
    final drinks = await tpl('budget', 'Getränke', 100);
    await resetMonths();
    final ms = await pc.months();
    await pc.updateTemplateFrom(rate.id, at(ms, 0), name: 'Rate neu', dueDay: 31);
    await pc.updateTemplateFrom(drinks.id, at(ms, 0), amount: 120);
    expect((await pc.templateOf(rate.id))!.dueDay, 31);
    final next = at(ms, 1), d = await pc.monthData(next);
    final e = d.of(Section.credit).single;
    expect((e.name, e.amount), ('Rate neu', 20));
    expect(e.dueDate, Period.of(next.year, next.month, 1).dueDateFor(31));
    expect(d.budgets.singleWhere((b) => b.templateId == drinks.id).budget, 120);
  });

  test('Folgemonat mit eigenem Zeitraum: Fälligkeit zieht innerhalb dieses Zeitraums mit', () async {
    final rate = await tpl('credit', 'Rate', 20, day: 5);
    await resetMonths();
    var ms = await pc.months();
    final from = DateTime(at(ms, 1).year, at(ms, 1).month, 3), to = DateTime(from.year, from.month + 1, 4);
    await pc.setMonthPeriod(at(ms, 1), from, to);
    ms = await pc.months();
    await pc.updateTemplateFrom(rate.id, at(ms, 0), dueDay: 2);
    expect((await pc.monthData(at(ms, 1))).of(Section.credit).single.dueDate, DateTime(from.year, from.month + 1, 2));
  });

  test('Monatlich wiederholen: Vorlage, Verknüpfung, Folgemonate bis zur letzten Buchung, nichts doppelt', () async {
    await resetMonths();
    final later = DateTime(now.year, now.month + 2);
    await pc.ensureMonth(later.year, later.month);
    final ms = await pc.months();
    Entry rate(Month m, double v) => Entry(id: '', monthId: m.id, section: Section.credit, name: 'OTTO', amount: v, paid: false, sortOrder: 0);
    final post = await pc.addEntry(rate(at(ms, 0), 20));
    final same = await pc.addEntry(rate(at(ms, 1), 20));   // schon von Hand vorgetragen
    final other = await pc.addEntry(rate(at(ms, 1), 33));  // anderer Kauf, gleicher Name
    final end = at(ms, 1).period(1).to;
    final t = await pc.makeRecurring(post.id, at(ms, 0),
        Recurring(id: '', section: 'credit', name: 'OTTO', amount: 20, dueDay: 7, endDate: end));
    final saved = (await pc.templateOf(t.id))!;
    expect((saved.name, saved.amount, saved.dueDay, saved.endDate, saved.active), ('OTTO', 20, 7, end, true));
    expect((await pc.monthData(at(ms, 0))).of(Section.credit).single.templateId, t.id);
    final next = (await pc.monthData(at(ms, 1))).of(Section.credit);
    expect({for (final e in next) e.id: e.templateId}, {same.id: t.id, other.id: null});
    expect((await pc.monthData(at(ms, 2))).of(Section.credit), isEmpty, reason: 'nach der letzten Buchung');
    expect((await pc.syncTemplates(at(ms, 0))).added, 0);
  });

  test('Monatlich wiederholen: Bargeld-Posten und Fälligkeit im Folgemonat', () async {
    await resetMonths();
    final ms = await pc.months();
    final next = at(ms, 1);
    final b = await pc.addBudget(Budget(id: '', monthId: at(ms, 0).id, name: 'Kino', budget: 30, spent: 30, sortOrder: 9));
    final t = await pc.makeRecurring(b.id, at(ms, 0), Recurring(id: '', section: 'budget', name: 'Kino', amount: 30));
    final e = await pc.addEntry(Entry(id: '', monthId: at(ms, 0).id, section: Section.credit, name: 'Rate', amount: 5, paid: true, sortOrder: 0));
    await pc.makeRecurring(e.id, at(ms, 0), Recurring(id: '', section: 'credit', name: 'Rate', amount: 5, dueDay: 31));
    final d = await pc.monthData(next);
    final k = d.budgets.singleWhere((x) => x.templateId == t.id);
    expect((k.budget, k.spent), (30, 0));
    final r = d.of(Section.credit).single;
    expect((r.paid, r.dueDate), (false, next.period(1).dueDateFor(31)));
  });

  test('Vorlage mit löschen: offene Folgeposten weg, bezahlte und aktueller Monat bleiben', () async {
    final abo = await tpl('fixed', 'Abo', 10);
    await resetMonths();
    final later = DateTime(now.year, now.month + 2);
    await pc.ensureMonth(later.year, later.month);
    final ms = await pc.months();
    Future<int> count(int off) async => (await pc.monthData(at(ms, off))).of(Section.fixed).length;
    await pc.setPaid((await pc.monthData(at(ms, 2))).of(Section.fixed).single.id, true);
    await pc.deleteTemplateFrom(abo.id, at(ms, 0));
    expect(await pc.templateOf(abo.id), isNull);
    expect([await count(0), await count(1), await count(2)], [1, 0, 1]);
  });

  test('Rückwirkung nur ab dem aktuellen Monat', () async {
    final past = DateTime(now.year, now.month - 1);
    final p = await pc.ensureMonth(past.year, past.month);
    expect(await pc.isCurrentOrLater(p), isFalse);
    await pc.setMonthPeriod(p, DateTime(past.year, past.month), DateTime(now.year, now.month, now.day));
    expect(await pc.isCurrentOrLater((await pc.months()).firstWhere((x) => x.id == p.id)), isTrue);
    expect(await pc.isCurrentOrLater(at(await pc.months(), 0)), isTrue);
    expect(await pc.isCurrentOrLater(at(await pc.months(), 1)), isTrue);
  });
}
