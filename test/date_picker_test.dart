import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:finanzen/widgets/common.dart';

Widget host(Widget child) => MaterialApp(
      locale: const Locale('de', 'DE'),
      supportedLocales: const [Locale('de', 'DE')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: Scaffold(body: child),
    );

void main() {
  setUpAll(() => initializeDateFormatting('de_DE'));

  testWidgets('Datumsauswahl: Monat/Jahr springen, Tippen, Heute', (tester) async {
    DateTime? picked;
    await tester.pumpWidget(host(Builder(builder: (ctx) => TextButton(
        onPressed: () async => picked = await pickDate(ctx, initial: DateTime(2026, 10, 17)), child: const Text('open')))));
    await tester.tap(find.text('open')); await tester.pumpAndSettle();
    expect(find.text('Oktober'), findsOneWidget);
    // Jahr wechseln -> Kalender zeigt Oktober 2028
    await tester.tap(find.text('2026')); await tester.pumpAndSettle();
    await tester.tap(find.text('2028').last); await tester.pumpAndSettle();
    expect(find.text('Oktober 2028'), findsOneWidget);
    // Monat wechseln -> Februar 2028
    await tester.tap(find.text('Oktober')); await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Februar').last); await tester.pumpAndSettle();
    await tester.tap(find.text('Februar').last, warnIfMissed: false); await tester.pumpAndSettle();
    expect(find.text('Februar 2028'), findsOneWidget);
    // Folgemonat-Pfeil
    await tester.tap(find.byTooltip('Folgemonat')); await tester.pumpAndSettle();
    expect(find.text('März 2028'), findsOneWidget);
    // Tag antippen
    await tester.tap(find.text('5')); await tester.pumpAndSettle();
    expect(picked, DateTime(2028, 3, 5));

    // Tippen
    await tester.tap(find.text('open')); await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '1.1.27');
    await tester.testTextInput.receiveAction(TextInputAction.done); await tester.pumpAndSettle();
    expect(picked, DateTime(2027, 1, 1));

    // Ungültig bleibt offen, Heute schließt
    await tester.tap(find.text('open')); await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '31.02.2027');
    await tester.testTextInput.receiveAction(TextInputAction.done); await tester.pumpAndSettle();
    expect(find.text('Ungültiges Datum'), findsOneWidget);
    await tester.tap(find.text('Heute')); await tester.pumpAndSettle();
    expect(picked!.day, DateTime.now().day);
  });
}
