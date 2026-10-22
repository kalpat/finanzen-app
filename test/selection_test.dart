import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:finanzen/widgets/common.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() => initializeDateFormatting('de_DE'));

  testWidgets('Markierungsleiste zeigt Anzahl, Summe, offen und hebt auf', (tester) async {
    var cleared = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SectionCard(
      title: 'Kredite',
      selection: SelectionSummary(count: 2, total: 5, sum: 413.47, open: 20.47, onClear: () => cleared = true, onSelectAll: () {}),
      children: const [Text('x')],
    ))));
    expect(find.text('2 von 5 markiert'), findsOneWidget);
    expect(find.textContaining('413,47'), findsOneWidget);
    expect(find.textContaining('20,47'), findsOneWidget);
    expect(find.text('Alle'), findsOneWidget);
    await tester.tap(find.byTooltip('Markierung aufheben'));
    expect(cleared, isTrue);
  });

  testWidgets('Ohne Markierung keine Leiste', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SectionCard(title: 'Kredite', children: [Text('x')]))));
    expect(find.textContaining('markiert'), findsNothing);
  });
}
