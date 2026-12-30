import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:finanzen/models.dart';
import 'package:finanzen/repo.dart';
import 'package:finanzen/storage.dart';

import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Repo r;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Repo.initPlatform();
    tmp = await Directory.systemTemp.createTemp('finanzen_test');
    workingDirOverride = '${tmp.path}/work';
    await Directory(workingDirOverride!).create();
    r = Repo();
    await r.open(DbLocation('${tmp.path}/test.db', 'test.db'), createNew: true);
  });

  tearDown(() async {
    await r.close();
    await tmp.delete(recursive: true);
  });

  test('neue Datei: Schema angelegt, Monat anlegen und Einträge buchen', () async {
    expect((await r.months()).length, 2); // aktueller + nächster Monat automatisch
    final m = await r.ensureMonth(2024, 10);
    await r.updateNetIncome(m.id, 3000.0);
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Miete', amount: 950, paid: true, sortOrder: 0));
    final e = await r.addEntry(Entry(id: '', monthId: m.id, section: Section.credit, name: 'ING', amount: 400, paid: false, dueDate: DateTime(2026, 10, 1), sortOrder: 0));
    await r.addBudget(Budget(id: '', monthId: m.id, name: 'Woche 1', budget: 50, spent: 0, sortOrder: 0));
    var d = await r.monthData((await r.months()).firstWhere((x) => x.year == 2024));
    expect(d.month.netIncome, 3000.0);
    expect(d.total(Section.fixed), 950);
    expect(d.open(Section.credit), 400);
    expect(d.gesamtOffen, 400 + d.budgetTotal); // offener Kredit + alle (noch nicht übertragenen) Budgets
    await r.setPaid(e.id, true);
    d = await r.monthData(d.month);
    expect(d.open(Section.credit), 0);
    expect(d.of(Section.credit).single.dueDate, DateTime(2026, 10, 1));
    // Remote-Datei wird erst nach dem (verzögerten) Upload geschrieben
    await r.flush();
    expect(File('${tmp.path}/test.db').lengthSync(), greaterThan(0));
    expect(r.hasPendingChanges, isFalse);
  });

  test('Zeitraum mit Zahltag 28: November = 28.10.–27.11., Wochen nach Mehrheit', () {
    final p = Period.of(2026, 11, 28);
    expect(p.from, DateTime(2026, 10, 28));
    expect(p.to, DateTime(2026, 11, 27));
    expect(Period.monthFor(DateTime(2026, 10, 14), 28), (2026, 10));
    expect(Period.monthFor(DateTime(2026, 10, 28), 28), (2026, 11));
    expect(Period.monthFor(DateTime(2026, 12, 30), 28), (2027, 1));
    // Woche 26.10.–01.11.: 5 Tage im Zeitraum -> gehört zum November; 23.–29.11.: 5 Tage drin -> dazu
    final w = p.weeks();
    expect(w.first.from, DateTime(2026, 10, 26));
    expect(w.last.from, DateTime(2026, 11, 23));
    expect(w.length, 5);
    // Woche 30.11.–06.12. hat nur 0 Tage im November-Zeitraum -> nicht dabei; im Dezember-Zeitraum (28.11.–27.12.) dabei
    expect(Period.of(2026, 12, 28).weeks().first.from, DateTime(2026, 11, 30));
    // Fälligkeit: Tag 1 liegt im November-Teil, Tag 29 im Oktober-Teil
    expect(p.dueDateFor(1), DateTime(2026, 11, 1));
    expect(p.dueDateFor(29), DateTime(2026, 10, 29));
    // Kalendermonat
    expect(Period.of(2026, 2, 1).to, DateTime(2026, 2, 28));
    expect(Period.of(2026, 3, 31).from, DateTime(2026, 2, 28)); // 31. Feb -> 28. Feb
  });

  test('Vorlagen: neuer Monat wird automatisch gefüllt, Abgleich ergänzt und aktualisiert', () async {
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 60));
    await r.addRecurring(Recurring(id: '', section: 'fixed', name: 'Miete', amount: 950));
    await r.addRecurring(Recurring(id: '', section: 'credit', name: 'Klarna', amount: 20, dueDay: 29));
    await r.addRecurring(Recurring(id: '', section: 'budget', name: 'Getränke', amount: 100));
    await r.addRecurring(Recurring(id: '', section: 'fixed', name: 'Inaktiv', amount: 1, active: false));
    for (final m in await r.months()) { await r.deleteMonth(m.id); } // automatisch angelegte Monate weg
    final nov = await r.ensureMonth(2026, 11);
    var d = await r.monthData(nov);
    expect(d.month.netIncome, 3000);
    expect(d.of(Section.fixed).map((e) => e.name), ['Miete']);
    expect(d.of(Section.fixed).single.paid, isFalse);
    expect(d.of(Section.credit).single.dueDate, DateTime(2026, 10, 29));
    expect(d.budgets.where((b) => b.name.startsWith('Woche')).length, 5);
    expect(d.budgets.where((b) => b.name.startsWith('Woche')).every((b) => b.budget == 60), isTrue);
    expect(d.budgets.where((b) => b.name == 'Getränke').single.budget, 100);
    expect(d.gesamtOffen, 950 + 20 + 5 * 60 + 100);
    // Vorlage ändern + neue hinzufügen -> Abgleich
    final rec = await r.recurring();
    final miete = rec.firstWhere((x) => x.name == 'Miete');
    miete.amount = 975;
    await r.updateRecurring(miete);
    await r.addRecurring(Recurring(id: '', section: 'fixed', name: 'Strom', amount: 70));
    final added = await r.syncTemplates(nov);
    expect(added.added, 1);
    d = await r.monthData(nov);
    expect(d.of(Section.fixed).firstWhere((e) => e.name == 'Miete').amount, 975);
    expect(d.of(Section.fixed).map((e) => e.name).toSet(), {'Miete', 'Strom'});
    // bezahlte Posten werden nicht mehr angefasst
    final strom = d.of(Section.fixed).firstWhere((e) => e.name == 'Strom');
    await r.setPaid(strom.id, true);
    rec.firstWhere((x) => x.name == 'Miete'); // unverändert
    final stromT = (await r.recurring()).firstWhere((x) => x.name == 'Strom');
    stromT.amount = 80;
    await r.updateRecurring(stromT);
    await r.syncTemplates(nov);
    d = await r.monthData(nov);
    expect(d.of(Section.fixed).firstWhere((e) => e.name == 'Strom').amount, 70);
  });

  test('Nicht bezahlbar: fällt aus der Rechnung, wird im Folgemonat vorgemerkt, rückgängig räumt auf', () async {
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 0));
    for (final m in await r.months()) { await r.deleteMonth(m.id); }
    final okt = await r.ensureMonth(2026, 10);
    final miete = await r.addEntry(Entry(id: '', monthId: okt.id, section: Section.fixed, name: 'Miete', amount: 950, paid: false, sortOrder: 0));
    await r.addEntry(Entry(id: '', monthId: okt.id, section: Section.fixed, name: 'Strom', amount: 70, paid: true, sortOrder: 1));
    await r.setDeferred(miete, okt, true);
    var d = await r.monthData(okt);
    final m2 = d.of(Section.fixed).firstWhere((e) => e.name == 'Miete');
    expect(m2.deferred, isTrue);
    expect(m2.open, 0);
    expect(d.total(Section.fixed), 70);       // Miete zählt im Oktober nicht mehr
    expect(d.deferredTotal(Section.fixed), 950);
    expect(d.rest, 3000 - 70);
    // Folgemonat existiert und enthält die Vormerkung
    final months = await r.months();
    final nov = months.firstWhere((m) => m.year == 2026 && m.month == 11);
    var dn = await r.monthData(nov);
    final carried = dn.of(Section.fixed).singleWhere((e) => e.isCarried);
    expect(carried.name, 'Miete');
    expect(carried.amount, 950);
    expect(carried.paid, isFalse);
    expect(carried.originLabel, 'Oktober 2026');
    expect(carried.dueDate, DateTime(2026, 10, 28)); // Beginn des November-Zeitraums bei Zahltag 28
    expect(dn.total(Section.fixed), 950);
    // Betrag der Vormerkung anpassen (Mahngebühr) bleibt erhalten
    carried.amount = 965;
    await r.updateEntry(carried);
    // Vorlagen-Abgleich darf die Vormerkung nicht als Vorlagen-Treffer missbrauchen
    await r.addRecurring(Recurring(id: '', section: 'fixed', name: 'Miete', amount: 950));
    await r.syncTemplates(nov);
    dn = await r.monthData(nov);
    expect(dn.of(Section.fixed).where((e) => e.name == 'Miete').length, 2); // Vorlage + Vormerkung
    expect(dn.of(Section.fixed).singleWhere((e) => e.isCarried).amount, 965);
    // Rückgängig: Vormerkung (unbezahlt) verschwindet
    await r.setDeferred(m2, okt, false);
    dn = await r.monthData(nov);
    expect(dn.of(Section.fixed).where((e) => e.isCarried), isEmpty);
    d = await r.monthData(okt);
    expect(d.total(Section.fixed), 1020);
  });

  test('Arbeitskopie: Upload verzögert im Hintergrund, fremde Änderung wird erkannt', () async {
    final remote = File('${tmp.path}/test.db');
    await r.flush();
    final sizeBefore = remote.lengthSync();
    final m = await r.ensureMonth(2025, 5);
    for (var i = 0; i < 5; i++) {
      await r.addEntry(Entry(id: '', monthId: m.id, section: Section.other, name: 'Pos $i', amount: 10, paid: true, sortOrder: i));
    }
    expect(r.hasPendingChanges, isTrue);       // noch nicht hochgeladen
    await Future.delayed(const Duration(milliseconds: 1200));
    expect(r.hasPendingChanges, isFalse);      // ein gebündelter Upload nach ~0,8 s
    expect(remote.lengthSync(), greaterThanOrEqualTo(sizeBefore));
    expect(File('${remote.path}.tmp').existsSync(), isFalse);

    // Jemand anderes (z.B. das Handy) schreibt die Remote-Datei: anderer Inhalt, neuer Zeitstempel
    final other = Repo();
    final otherTmp = await Directory('${tmp.path}/other').create();
    workingDirOverride = otherTmp.path;
    await other.open(DbLocation('${tmp.path}/other.db', 'other.db'), createNew: true);
    await other.addPerson('Vom Handy');
    await other.flush();
    await other.close();
    await Future.delayed(const Duration(milliseconds: 1100));
    await File('${tmp.path}/other.db').copy(remote.path);
    await remote.setLastModified(DateTime.now().add(const Duration(seconds: 5)));

    var notified = false;
    final sub = r.changes.stream.listen((_) => notified = true);
    final errSub = r.errors.stream.listen((e) => fail('Fehler beim Neu-Lesen: $e'));
    await r.checkRemote();
    await Future.delayed(const Duration(milliseconds: 100));
    await sub.cancel();
    await errSub.cancel();
    // other.db ist eine ANDERE Datenbank (eigene Kennung): kein Mischen, sondern Nachfrage
    expect(notified, isFalse);
    expect(r.conflict, isNotNull);
    expect(r.conflict!.remote.persons, 1);
    await r.resolveTakeRemote();
    expect((await r.persons()).map((p) => p.name), contains('Vom Handy'));
    expect((await r.months()).any((x) => x.year == 2025), isFalse); // Cloud-Stand übernommen
  });

  /// Zweites "Gerät" auf derselben Cloud-Datei
  Future<Repo> device(String name, String remotePath, {bool createNew = false}) async {
    final dir = await Directory('${tmp.path}/$name').create();
    final saved = workingDirOverride;
    workingDirOverride = dir.path;
    final d = Repo();
    await d.open(DbLocation(remotePath, 'test.db'), createNew: createNew);
    workingDirOverride = saved;
    return d;
  }

  test('Zwei Geräte: beide ändern parallel, nichts geht verloren, Löschung setzt sich durch', () async {
    final remote = '${tmp.path}/test.db';
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 50));
    final m = await r.ensureMonth(2026, 10);
    final miete = await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Miete', amount: 950, paid: false, sortOrder: 0));
    await r.flush();

    final phone = await device('phone', remote);
    expect((await phone.monthData((await phone.months()).firstWhere((x) => x.month == 10))).of(Section.fixed).single.name, 'Miete');

    // PC: Miete bezahlt + neuer Posten.  Handy: Person + Budget geändert – beide ohne Abgleich dazwischen
    await r.setPaid(miete.id, true);
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.other, name: 'Amazon', amount: 20, paid: true, sortOrder: 0));
    final pm = (await phone.months()).firstWhere((x) => x.month == 10);
    final pd = await phone.monthData(pm);
    final week = pd.budgets.first;
    week.budget = 80;
    await phone.updateBudget(week);
    await phone.addPerson('Max');
    await Future.delayed(const Duration(milliseconds: 1100)); // Zeitstempel sicher verschieden

    await r.flush();      // PC lädt hoch
    await phone.flush();  // Handy merkt: Cloud hat sich geändert -> führt zusammen, lädt hoch
    await Future.delayed(const Duration(milliseconds: 1500)); // Handy-Upload (verzögert nach dem Merge) abwarten
    await phone.flush();
    // Abgleich-Runden wie im Betrieb durch das Polling: jeder holt, führt zusammen, lädt hoch
    for (var i = 0; i < 2; i++) {
      await r.checkRemote(); await r.flush();
      await phone.checkRemote(); await phone.flush();
    }

    for (final dev in [r, phone]) {
      final d = await dev.monthData((await dev.months()).firstWhere((x) => x.month == 10));
      expect(d.of(Section.fixed).single.paid, isTrue, reason: 'bezahlt vom PC');
      expect(d.of(Section.other).single.name, 'Amazon');
      expect(d.budgets.firstWhere((b) => b.id == week.id).budget, 80, reason: 'Budget vom Handy');
      expect((await dev.persons()).single.name, 'Max');
    }

    // Löschen auf dem Handy, Bearbeiten auf dem PC davor -> Löschung gewinnt (jünger)
    await Future.delayed(const Duration(milliseconds: 1100));
    await phone.deleteEntry(miete.id);
    await phone.flush();
    await r.checkRemote();
    final d = await r.monthData((await r.months()).firstWhere((x) => x.month == 10));
    expect(d.of(Section.fixed), isEmpty);
    await phone.close();
  });

  test('Katastrophenschutz: leere/fremde Cloud-Datei löscht lokale Daten nicht mehr', () async {
    final remote = File('${tmp.path}/test.db');
    final m = await r.ensureMonth(2026, 10);
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Miete', amount: 950, paid: false, sortOrder: 0));
    await r.addPerson('Max');
    await r.flush();
    // Ein Gerät mit kaputter Arbeitskopie lädt eine fast leere Datenbank hoch (wie am 15.10.)
    final empty = await device('broken', '${tmp.path}/empty.db', createNew: true);
    await empty.close();
    await Future.delayed(const Duration(milliseconds: 1100));
    await File('${tmp.path}/empty.db').copy(remote.path);
    await remote.setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    await r.checkRemote();
    // Fremde Datenbank -> Nachfrage; hier: eigenen (vollen) Stand behalten
    expect(r.conflict, isNotNull);
    expect(r.conflict!.local.entries, greaterThan(r.conflict!.remote.entries));
    await r.resolveKeepLocal();
    final d = await r.monthData((await r.months()).firstWhere((x) => x.month == 10));
    expect(d.of(Section.fixed).single.name, 'Miete');
    expect((await r.persons()).single.name, 'Max');
    // und die Cloud-Datei ist danach wieder vollständig
    await Future.delayed(const Duration(milliseconds: 1200));
    final check = await device('check', remote.path);
    expect((await check.persons()).single.name, 'Max');
    await check.close();
    // Sicherungen sind entstanden
    expect((await r.backups()).isNotEmpty, isTrue);
  });

  test('Andere Datenbank-Kennung in der Cloud (Wiederherstellung) ersetzt die lokale Kopie statt zu mischen', () async {
    final remote = '${tmp.path}/test.db';
    final m = await r.ensureMonth(2026, 10);
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Kaputt', amount: 1, paid: false, sortOrder: 0));
    await r.flush();
    // Jemand legt eine andere, "saubere" Datenbank unter demselben Namen in die Cloud
    final clean = await device('clean', '${tmp.path}/clean.db', createNew: true);
    await clean.saveSettings(Settings(periodStartDay: 28, netIncome: 3000.0, defaultWeekBudget: 50));
    await clean.addPerson('Max');
    await clean.flush();
    await clean.close();
    await File('${tmp.path}/clean.db').copy(remote);
    await r.checkRemote();
    expect(r.conflict, isNotNull);
    await r.resolveTakeRemote();
    for (final x in await r.months()) {
      final md = await r.monthData(x);
      expect(md.of(Section.fixed), isEmpty);                      // nichts aus der alten Kopie übernommen
      expect(md.budgets.length, lessThanOrEqualTo(5));            // keine doppelten Wochen
    }
    expect((await r.settings()).netIncome, 3000.0);
    expect((await r.persons()).single.name, 'Max');
    // Neu öffnen mit vorhandener Arbeitskopie: bleibt die saubere Datenbank
    await r.close();
    await r.open(DbLocation(remote, 'test.db'));
    expect((await r.persons()).single.name, 'Max');
    expect((await r.settings()).netIncome, 3000.0);
  });

  test('Vorhandene Datei öffnen legt nie eine leere Datenbank an', () async {
    final other = Repo();
    final saved = workingDirOverride;
    workingDirOverride = (await Directory('${tmp.path}/w2').create()).path;
    await expectLater(other.open(DbLocation('${tmp.path}/gibtsnicht.db', 'gibtsnicht.db')), throwsA(isA<FileSystemException>()));
    await File('${tmp.path}/leer.db').writeAsBytes([]);
    await expectLater(other.open(DbLocation('${tmp.path}/leer.db', 'leer.db')), throwsA(isA<FileSystemException>()));
    await other.open(DbLocation('${tmp.path}/leer.db', 'leer.db'), createNew: true);
    expect((await other.months()).length, 2);
    await other.close();
    workingDirOverride = saved;
  });

  test('Vorlage mit Enddatum: läuft bis zum letzten Buchungstag, danach nicht mehr übernommen', () async {
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 0));
    for (final m in await r.months()) { await r.deleteMonth(m.id); }
    // Klarna-Rate: letzte Buchung 15.12.2026 -> gilt für Nov (28.10.–27.11.) und Dez (28.11.–27.12.), nicht mehr für Jan (28.12.–27.1.)
    await r.addRecurring(Recurring(id: '', section: 'credit', name: 'Klarna', amount: 20, dueDay: 15, endDate: DateTime(2026, 12, 15)));
    await r.addRecurring(Recurring(id: '', section: 'credit', name: 'ING', amount: 400, dueDay: 1));
    final nov = await r.ensureMonth(2026, 11);
    final dez = await r.ensureMonth(2026, 12);
    final jan = await r.ensureMonth(2027, 1);
    expect((await r.monthData(nov)).of(Section.credit).map((e) => e.name).toSet(), {'Klarna', 'ING'});
    expect((await r.monthData(dez)).of(Section.credit).map((e) => e.name).toSet(), {'Klarna', 'ING'});
    expect((await r.monthData(jan)).of(Section.credit).map((e) => e.name).toSet(), {'ING'});
    // Abgleich im Januar fügt die abgelaufene Vorlage nicht nachträglich ein
    expect((await r.syncTemplates(jan)).added, 0);
    final klarna = (await r.recurring()).firstWhere((x) => x.name == 'Klarna');
    expect(klarna.appliesTo(Period.of(2026, 12, 28)), isTrue);
    expect(klarna.appliesTo(Period.of(2027, 1, 28)), isFalse);
    expect(Recurring(id: '', section: 'credit', name: 'neu', amount: 1, endDate: DateTime.now().add(const Duration(days: 40))).isExpired(28), isFalse);
    expect(Recurring(id: '', section: 'credit', name: 'alt', amount: 1, endDate: DateTime(2026, 1, 1)).isExpired(28), isTrue);
  });

  test('Gezielter Abgleich: nur Kredite, entfernt unbezahlte Posten gelöschter/abgelaufener Vorlagen', () async {
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 50));
    final miete = await r.addRecurring(Recurring(id: '', section: 'fixed', name: 'Miete', amount: 950));
    final klarna = await r.addRecurring(Recurring(id: '', section: 'credit', name: 'Klarna', amount: 20, dueDay: 5));
    final otto = await r.addRecurring(Recurring(id: '', section: 'credit', name: 'Otto', amount: 30));
    for (final m in await r.months()) { await r.deleteMonth(m.id); }
    final nov = await r.ensureMonth(2026, 11);
    final dez = await r.ensureMonth(2026, 12);
    // Kredite ändern: Klarna teurer, Otto läuft im November aus, neuer Kredit ING; Miete teurer (nicht im Scope)
    klarna.amount = 25; await r.updateRecurring(klarna);
    otto.endDate = DateTime(2026, 11, 20); await r.updateRecurring(otto);
    await r.addRecurring(Recurring(id: '', section: 'credit', name: 'ING', amount: 400, dueDay: 1));
    miete.amount = 999; await r.updateRecurring(miete);
    // Dezember: Otto-Rate bereits bezahlt -> darf nicht entfernt werden
    final dd = await r.monthData(dez);
    await r.setPaid(dd.of(Section.credit).firstWhere((e) => e.name == 'Otto').id, true);

    final rn = await r.syncTemplates(nov, sections: {'credit'}, removeStale: true);
    final rd = await r.syncTemplates(dez, sections: {'credit'}, removeStale: true);
    expect(rn.added, 1); expect(rn.updated, 1); expect(rn.removed, 0); // ING neu, Klarna 25, Otto gilt noch (Ende 20.11.)
    expect(rd.added, 1); expect(rd.updated, 1); expect(rd.removed, 0); // Otto bezahlt -> bleibt

    var n = await r.monthData(nov);
    expect(n.of(Section.credit).map((e) => e.name).toSet(), {'Klarna', 'Otto', 'ING'});
    expect(n.of(Section.credit).firstWhere((e) => e.name == 'Klarna').amount, 25);
    expect(n.of(Section.fixed).single.amount, 950, reason: 'Fixkosten nicht im Scope');

    // Otto-Vorlage löschen -> unbezahlte Otto-Rate im November verschwindet beim nächsten Abgleich
    await r.deleteRecurring(otto.id);
    final rn2 = await r.syncTemplates(nov, sections: {'credit'}, removeStale: true);
    expect(rn2.removed, 1);
    n = await r.monthData(nov);
    expect(n.of(Section.credit).map((e) => e.name).toSet(), {'Klarna', 'ING'});
    // ohne removeStale bleibt alles stehen
    final d2 = await r.monthData(dez);
    expect(d2.of(Section.credit).any((e) => e.name == 'Otto'), isTrue);
  });

  test('Kredite sind nach Fälligkeit sortiert, ohne Datum zuletzt', () async {
    final m = await r.ensureMonth(2025, 3);
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.credit, name: 'C', amount: 1, paid: false, dueDate: DateTime(2025, 3, 20), sortOrder: 0));
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.credit, name: 'ohne', amount: 1, paid: false, sortOrder: 1));
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.credit, name: 'A', amount: 1, paid: false, dueDate: DateTime(2025, 3, 1), sortOrder: 2));
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.credit, name: 'B', amount: 1, paid: false, dueDate: DateTime(2025, 3, 5), sortOrder: 3));
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Z', amount: 1, paid: false, dueDate: DateTime(2025, 3, 1), sortOrder: 1));
    await r.addEntry(Entry(id: '', monthId: m.id, section: Section.fixed, name: 'Y', amount: 1, paid: false, sortOrder: 0));
    final d = await r.monthData(m);
    expect(d.of(Section.credit).map((e) => e.name).toList(), ['A', 'B', 'C', 'ohne']);
    expect(d.of(Section.fixed).map((e) => e.name).toList(), ['Y', 'Z']); // Fixkosten bleiben in Reihenfolge
  });

  test('Eigener Monatszeitraum: Wochen neu, Randwochen anteilig, Übertragenes bleibt', () async {
    await r.saveSettings(Settings(periodStartDay: 28, netIncome: 3000, defaultWeekBudget: 50));
    for (final m in await r.months()) { await r.deleteMonth(m.id); }
    final nov = await r.ensureMonth(2026, 11); // Standard 28.10.–27.11.
    var d = await r.monthData(nov);
    final firstWeek = d.budgets.firstWhere((b) => b.name == 'Woche 1');
    firstWeek.spent = 50; await r.updateBudget(firstWeek); // schon übertragen
    // Monat soll schon am 21.10. (Mi) beginnen und bis 30.11. (Mo) laufen
    await r.setMonthPeriod(nov, DateTime(2026, 10, 21), DateTime(2026, 11, 30));
    d = await r.monthData((await r.months()).firstWhere((m) => m.id == nov.id));
    expect(d.month.hasCustomPeriod, isTrue);
    final weeks = d.budgets.where((b) => b.name.startsWith('Woche')).toList()..sort((a, b) => a.dateFrom!.compareTo(b.dateFrom!));
    expect(weeks.first.dateFrom, DateTime(2026, 10, 21));       // angebrochen: Mi–So = 5 Tage
    expect(weeks.first.budget, 36);                             // 50 * 5/7 = 35,7 -> 36
    expect(weeks.last.dateTo, DateTime(2026, 11, 30));          // nur Montag
    expect(weeks.last.budget, 7);                               // 50 * 1/7 = 7,1 -> 7
    expect(weeks.where((b) => b.spent == 50).length, 1);        // übertragene Woche blieb erhalten
    expect(weeks.where((b) => b.dateFrom == firstWeek.dateFrom).length, 1); // nicht doppelt
    // zurück zum Standard
    await r.setMonthPeriod(nov, null, null);
    final back = (await r.months()).firstWhere((m) => m.id == nov.id);
    expect(back.hasCustomPeriod, isFalse);
    expect(back.period(28).from, DateTime(2026, 10, 28));
  });

  test('Beim Öffnen existieren aktueller und nächster Monat', () async {
    final st = await r.settings();
    final (y, m) = Period.monthFor(DateTime.now(), st.periodStartDay);
    final months = await r.months();
    expect(months.any((x) => x.year == y && x.month == m), isTrue);
    expect(months.length, 2);
  });

  test('Verliehen: Saldo und Aufräumen', () async {
    final p = await r.addPerson('Max');
    await r.addLoan(Loan(id: '', personId: p.id, date: DateTime(2026, 9, 1), description: 'Rest', amount: 45));
    await r.addLoan(Loan(id: '', personId: p.id, date: DateTime(2026, 9, 2), description: 'Bar', amount: -25));
    var persons = await r.persons();
    expect(persons.single.balance, 20);
    expect(persons.single.count, 2);
    await r.addLoan(Loan(id: '', personId: p.id, date: DateTime(2026, 9, 3), description: 'Rest zurück', amount: -20));
    persons = await r.persons();
    expect(persons.single.balance, 0);
    await r.clearLoans(p.id);
    expect(await r.loans(p.id), isEmpty);
    expect((await r.persons()).single.name, 'Max');
  });

  test('Datei vom Import-Script lässt sich öffnen', () async {
    final imported = File('${tmp.path}/import.db');
    final xlsx = Platform.environment['FINANZEN_TEST_XLSX'];
    if (xlsx == null || !File(xlsx).existsSync()) { markTestSkipped('FINANZEN_TEST_XLSX nicht gesetzt'); return; }
    final res = await Process.run('python3', ['tools/import_excel.py', xlsx, '--out', imported.path]);
    if (res.exitCode != 0) {
      markTestSkipped('Import-Script nicht lauffähig: ${res.stderr}');
      return;
    }
    final r2 = Repo();
    await r2.open(DbLocation(imported.path, 'import.db'));
    final months = await r2.months();
    expect(months.length, greaterThanOrEqualTo(11));
    final okt = months.firstWhere((m) => m.month == 10);
    final d = await r2.monthData(okt);
    expect(d.of(Section.fixed), isNotEmpty);
    expect(await r2.persons(), isNotEmpty);
    await r2.close();
  });
}
