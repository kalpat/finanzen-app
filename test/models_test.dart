import 'package:flutter_test/flutter_test.dart';
import 'package:finanzen/models.dart';
import 'package:finanzen/widgets/common.dart';

Entry e(Section s, double amount, {bool paid = false}) =>
    Entry(id: '', monthId: 'm', section: s, name: 'x', amount: amount, paid: paid, sortOrder: 0);

void main() {
  test('Monatsberechnung wie in der Excel (Oktober-Beispiel)', () {
    final m = Month(id: 'm', year: 2026, month: 10, netIncome: 3000.0);
    final d = MonthData(m, [
      e(Section.fixed, 950, paid: true), e(Section.fixed, 69.77), // Miete bezahlt, Strom offen
      e(Section.credit, 400, paid: true), e(Section.credit, 5.01),
      e(Section.other, 80), e(Section.other, -13.99),
    ], [
      Budget(id: '', monthId: 'm', name: 'Woche 1', budget: 50, spent: 0, sortOrder: 0),
      Budget(id: '', monthId: 'm', name: 'Woche 2', budget: 50, spent: 50, sortOrder: 1),
    ], []);
    expect(d.total(Section.fixed), closeTo(1019.77, 0.001));
    expect(d.open(Section.fixed), closeTo(69.77, 0.001));
    expect(d.restOhneKredite, closeTo(3000.0 - 1019.77, 0.001));
    expect(d.ausgaben, closeTo(1019.77 + 405.01 + 66.01 + 100, 0.001));
    expect(d.rest, closeTo(3000.0 - 1590.79, 0.001));
    // offen: Strom 69.77 + Kredit 5.01 + nicht übertragenes Budget 50
    expect(d.gesamtOffen, closeTo(69.77 + 5.01 + 50, 0.001));
  });

  test('parseMoney akzeptiert deutsche und englische Schreibweise', () {
    expect(parseMoney('12,50'), 12.5);
    expect(parseMoney('12.50'), 12.5);
    expect(parseMoney('1.234,56'), 1234.56);
    expect(parseMoney('-13,99 €'), -13.99);
    expect(parseMoney(''), isNull);
    expect(parseMoney('abc'), isNull);
  });

  test('Section-Mapping zur DB', () {
    expect(SectionX.fromDb('credit'), Section.credit);
    expect(Section.other.hasPaid, isFalse);
    expect(Section.credit.hasDue, isTrue);
  });
}
