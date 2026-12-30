import 'dart:io';
import 'package:finanzen/models.dart';
import 'package:finanzen/repo.dart';
import 'package:finanzen/screens/month_screen.dart';
import 'package:finanzen/storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bedienung im Monat: Änderungen und Löschen wirken nur nach Auswahl auf die Vorlage.
void main() {
  late Directory tmp;
  late Recurring strom;

  Future<void> step(WidgetTester t, [int ms = 20]) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(Duration(milliseconds: ms));
  }

  Future<void> settle(WidgetTester t) async { for (var i = 0; i < 25; i++) { await step(t); } }

  /// Datenbankzugriff in der Testzone: echte Ein-/Ausgabe und simulierte Uhr abwechselnd weiterdrehen,
  /// sonst warten beide aufeinander.
  Future<T> drive<T>(WidgetTester t, Future<T> Function() fn) async {
    T? result;
    Object? error;
    var done = false;
    fn().then((v) { result = v; done = true; }, onError: (Object e) { error = e; done = true; });
    for (var i = 0; i < 500 && !done; i++) { await step(t); }
    if (error != null) throw error!;
    if (!done) throw StateError('Datenbankzugriff nicht fertig geworden');
    return result as T;
  }

  Future<void> start(WidgetTester t, {String open = 'Strom'}) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await drive(t, () async {
      await initializeDateFormatting('de_DE');
      SharedPreferences.setMockInitialValues({});
      Repo.initPlatform();
      tmp = await Directory.systemTemp.createTemp('finanzen_dialog');
      workingDirOverride = (await Directory('${tmp.path}/w').create()).path;
      await repo.open(DbLocation('${tmp.path}/t.db', 't.db'), createNew: true);
      strom = await repo.addRecurring(Recurring(id: '', section: 'fixed', name: 'Strom', amount: 77));
      for (final m in await repo.months()) { await repo.syncTemplates(m); }
    });
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: MonthScreen(version: 0))));
    await settle(t);
    await t.tap(open == '+' ? find.byIcon(Icons.add).first : find.text(open));
    await settle(t);
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await drive(t, () async { await repo.close(); await tmp.delete(recursive: true); });
  }

  Future<(double?, List<double>)> state(WidgetTester t) => drive(t, () async {
        final amounts = <double>[];
        for (final m in await repo.months()) { amounts.addAll((await repo.monthData(m)).of(Section.fixed).map((e) => e.amount)); }
        return ((await repo.templateOf(strom.id))?.amount, amounts);
      });

  Finder amountField() => find.widgetWithText(TextFormField, 'Betrag');

  testWidgets('Betrag ändern: Vorlage und Folgemonat ziehen mit', (t) async {
    await start(t);
    expect(find.text('Auch in die Vorlage übernehmen'), findsNothing);
    await t.enterText(amountField(), '90');
    await t.pump();
    expect(find.text('Auch in die Vorlage übernehmen'), findsOneWidget);
    await t.tap(find.text('Speichern'));
    await settle(t);
    final (tpl, months) = await state(t);
    expect(tpl, 90);
    expect(months, [90, 90]);
    await stop(t);
  });

  testWidgets('Haken entfernt: nur dieser Monat', (t) async {
    await start(t);
    await t.enterText(amountField(), '90');
    await t.pump();
    await t.tap(find.byType(CheckboxListTile));
    await t.pump();
    await t.tap(find.text('Speichern'));
    await settle(t);
    final (tpl, months) = await state(t);
    expect(tpl, 77);
    expect(months, [90, 77]);
    await stop(t);
  });

  for (final on in [true, false]) {
    testWidgets('Neuer Posten, Monatlich wiederholen ${on ? 'an' : 'aus'}', (t) async {
      await start(t, open: '+');
      await t.enterText(find.widgetWithText(TextFormField, 'Bezeichnung'), 'Verein');
      await t.enterText(amountField(), '12,50');
      if (on) {
        await t.tap(find.text('Monatlich wiederholen'));
        await t.pump();
        expect(find.text('Letzte Buchung am (leer = unbegrenzt)'), findsOneWidget);
      }
      await t.tap(find.text('Speichern'));
      await settle(t);
      expect((await state(t)).$2.where((v) => v == 12.5).length, on ? 2 : 1);
      final names = (await drive(t, repo.recurring)).map((r) => r.name);
      expect(names.contains('Verein'), on);
      await stop(t);
    });
  }

  testWidgets('Posten aus einer Vorlage zeigen den Schalter nicht', (t) async {
    await start(t);
    expect(find.text('Monatlich wiederholen'), findsNothing);
    await stop(t);
  });

  for (final (label, tplLeft, left) in [('Auch Vorlage löschen', false, 0), ('Nur im', true, 1), ('Abbrechen', true, 2)]) {
    testWidgets('Löschen fragt nach der Vorlage: $label', (t) async {
      await start(t);
      await t.tap(find.text('Löschen'));
      await settle(t);
      await t.tap(find.textContaining(label).last);
      await settle(t);
      final (tpl, months) = await state(t);
      expect(tpl != null, tplLeft);
      expect(months.length, left);
      await stop(t);
    });
  }
}
