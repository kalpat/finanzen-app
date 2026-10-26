// Datenmodelle – 1:1 zu den Supabase-Tabellen in supabase/schema.sql

double _d(dynamic v) => v == null ? 0 : (v is num ? v.toDouble() : double.tryParse(v.toString()) ?? 0);
DateTime? _date(dynamic v) => v == null ? null : DateTime.tryParse(v.toString());
String? _dateStr(DateTime? d) => d == null ? null : d.toIso8601String().substring(0, 10);

const monthNames = [
  'Januar', 'Februar', 'März', 'April', 'Mai', 'Juni',
  'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember',
];

class Month {
  final String id;
  final int year;
  final int month;
  double netIncome;
  DateTime? updatedAt;
  /// Eigener Zeitraum dieses Monats (sonst aus dem Zahltag der Einstellungen)
  DateTime? periodFrom;
  DateTime? periodTo;
  Month({required this.id, required this.year, required this.month, required this.netIncome, this.updatedAt,
    this.periodFrom, this.periodTo});
  factory Month.fromMap(Map<String, dynamic> m) => Month(
        id: m['id'], year: m['year'], month: m['month'],
        netIncome: _d(m['net_income']), updatedAt: _date(m['updated_at']),
        periodFrom: _date(m['period_from']), periodTo: _date(m['period_to']));
  String get label => '${monthNames[month - 1]} $year';
  bool get hasCustomPeriod => periodFrom != null && periodTo != null;
  /// Gültiger Zeitraum: eigener, sonst Standard aus dem Zahltag
  Period period(int startDay) => hasCustomPeriod ? Period(periodFrom!, periodTo!) : Period.of(year, month, startDay);
}

enum Section { fixed, credit, other }

extension SectionX on Section {
  String get db => name; // 'fixed' | 'credit' | 'other'
  String get title => switch (this) {
        Section.fixed => 'Fixkosten',
        Section.credit => 'Kredite',
        Section.other => 'Sonstige Ausgaben',
      };
  bool get hasPaid => this != Section.other;
  bool get hasDue => this == Section.credit;
  static Section fromDb(String s) => Section.values.firstWhere((e) => e.name == s);
}

class Entry {
  final String id;
  final String monthId;
  final Section section;
  String name;
  double amount;
  bool paid;
  DateTime? dueDate;
  int sortOrder;
  String? templateId;
  /// Diesen Monat nicht bezahlbar: bleibt sichtbar, zählt nicht mit, wird im Folgemonat vorgemerkt
  bool deferred;
  /// Gesetzt, wenn dieser Posten aus einem verschobenen Posten des Vormonats übernommen wurde
  String? originId;
  String? originLabel;
  Entry({required this.id, required this.monthId, required this.section, required this.name,
    required this.amount, required this.paid, this.dueDate, required this.sortOrder, this.templateId,
    this.deferred = false, this.originId, this.originLabel});
  factory Entry.fromMap(Map<String, dynamic> m) => Entry(
        id: m['id'], monthId: m['month_id'], section: SectionX.fromDb(m['section']),
        name: m['name'] ?? '', amount: _d(m['amount']), paid: m['paid'] == true || m['paid'] == 1,
        dueDate: _date(m['due_date']), sortOrder: m['sort_order'] ?? 0, templateId: m['template_id'],
        deferred: m['deferred'] == 1 || m['deferred'] == true, originId: m['origin_id'], originLabel: m['origin_label']);
  Map<String, dynamic> toInsert() => {
        'month_id': monthId, 'section': section.db, 'name': name, 'amount': amount,
        'paid': paid ? 1 : 0, 'due_date': _dateStr(dueDate), 'sort_order': sortOrder, 'template_id': templateId,
        'deferred': deferred ? 1 : 0, 'origin_id': originId, 'origin_label': originLabel,
      };
  bool get isCarried => originId != null;
  /// Noch offen = weder bezahlt noch verschoben
  double get open => (paid || deferred) ? 0 : amount;
}

class Budget {
  final String id;
  final String monthId;
  String name;
  DateTime? dateFrom;
  DateTime? dateTo;
  double budget;
  double spent;
  int sortOrder;
  String? templateId;
  Budget({required this.id, required this.monthId, required this.name, this.dateFrom, this.dateTo,
    required this.budget, required this.spent, required this.sortOrder, this.templateId});
  factory Budget.fromMap(Map<String, dynamic> m) => Budget(
        id: m['id'], monthId: m['month_id'], name: m['name'] ?? '',
        dateFrom: _date(m['date_from']), dateTo: _date(m['date_to']),
        budget: _d(m['budget']), spent: _d(m['spent']), sortOrder: m['sort_order'] ?? 0, templateId: m['template_id']);
  Map<String, dynamic> toInsert() => {
        'month_id': monthId, 'name': name, 'date_from': _dateStr(dateFrom), 'date_to': _dateStr(dateTo),
        'budget': budget, 'spent': spent, 'sort_order': sortOrder, 'template_id': templateId,
      };
  double get remaining => budget - spent;
}

class CigSaving {
  final String id;
  final String monthId;
  DateTime date;
  double amount;
  CigSaving({required this.id, required this.monthId, required this.date, required this.amount});
  factory CigSaving.fromMap(Map<String, dynamic> m) => CigSaving(
        id: m['id'], monthId: m['month_id'], date: _date(m['entry_date']) ?? DateTime.now(), amount: _d(m['amount']));
  Map<String, dynamic> toInsert() => {'month_id': monthId, 'entry_date': _dateStr(date), 'amount': amount};
}

class SavingsEntry {
  final String id;
  DateTime date;
  String label;
  double amount;
  int sortOrder;
  SavingsEntry({required this.id, required this.date, required this.label, required this.amount, required this.sortOrder});
  factory SavingsEntry.fromMap(Map<String, dynamic> m) => SavingsEntry(
        id: m['id'], date: _date(m['entry_date']) ?? DateTime.now(), label: m['label'] ?? '',
        amount: _d(m['amount']), sortOrder: m['sort_order'] ?? 0);
  Map<String, dynamic> toInsert() => {'entry_date': _dateStr(date), 'label': label, 'amount': amount, 'sort_order': sortOrder};
}

class Person {
  final String id;
  String name;
  double balance; // Summe der Loans (wird clientseitig berechnet)
  int count;
  Person({required this.id, required this.name, this.balance = 0, this.count = 0});
  factory Person.fromMap(Map<String, dynamic> m) => Person(id: m['id'], name: m['name'] ?? '');
}

class Loan {
  final String id;
  final String personId;
  DateTime date;
  String description;
  double amount; // > 0 geborgt, < 0 zurückgezahlt
  Loan({required this.id, required this.personId, required this.date, required this.description, required this.amount});
  factory Loan.fromMap(Map<String, dynamic> m) => Loan(
        id: m['id'], personId: m['person_id'], date: _date(m['entry_date']) ?? DateTime.now(),
        description: m['description'] ?? '', amount: _d(m['amount']));
  Map<String, dynamic> toInsert() =>
      {'person_id': personId, 'entry_date': _dateStr(date), 'description': description, 'amount': amount};
}

/// Alle Daten eines Monats + berechnete Übersicht (entspricht Block A/B und V der Excel)
class MonthData {
  final Month month;
  final List<Entry> entries;
  final List<Budget> budgets;
  final List<CigSaving> cigs;
  MonthData(this.month, this.entries, this.budgets, this.cigs);

  /// Kredite nach Fälligkeit (ohne Datum zuletzt), andere Bereiche nach Reihenfolge
  List<Entry> of(Section s) {
    final list = entries.where((e) => e.section == s).toList();
    if (s == Section.credit) {
      list.sort((a, b) {
        if (a.dueDate == null && b.dueDate == null) return a.sortOrder.compareTo(b.sortOrder);
        if (a.dueDate == null) return 1;
        if (b.dueDate == null) return -1;
        final c = a.dueDate!.compareTo(b.dueDate!);
        return c != 0 ? c : a.sortOrder.compareTo(b.sortOrder);
      });
    } else {
      list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    }
    return list;
  }
  /// Summe ohne verschobene Posten (die zählen in diesem Monat nicht)
  double total(Section s) => of(s).where((e) => !e.deferred).fold(0, (a, e) => a + e.amount);
  double open(Section s) => of(s).fold(0, (a, e) => a + e.open);
  double deferredTotal(Section s) => of(s).where((e) => e.deferred).fold(0, (a, e) => a + e.amount);
  double get deferredAll => deferredTotal(Section.fixed) + deferredTotal(Section.credit);
  double get budgetTotal => budgets.fold(0, (a, b) => a + b.budget);
  double get budgetSpent => budgets.fold(0, (a, b) => a + b.spent);
  double get cigTotal => cigs.fold(0, (a, c) => a + c.amount);

  double get restOhneKredite => month.netIncome - total(Section.fixed);
  double get ausgaben => total(Section.fixed) + total(Section.credit) + total(Section.other) + budgetTotal;
  double get rest => month.netIncome - ausgaben;
  /// Was noch vom Konto abgehen muss: offene Fixkosten + offene Kredite + noch nicht übertragenes Budget
  double get gesamtOffen => open(Section.fixed) + open(Section.credit) + (budgetTotal - budgetSpent);
}

// ---------- Einstellungen & Vorlagen ----------

/// Globale Einstellungen (Tabelle settings, key/value)
class Settings {
  /// Tag, an dem ein Monat beginnt (Zahltag). 1 = Kalendermonat. 28 = "November" läuft 28.10.–27.11.
  int periodStartDay;
  double defaultWeekBudget;
  double netIncome;
  Settings({this.periodStartDay = 1, this.defaultWeekBudget = 50, this.netIncome = 0});

  factory Settings.fromMap(Map<String, String> m) => Settings(
        periodStartDay: int.tryParse(m['period_start_day'] ?? '') ?? 1,
        defaultWeekBudget: double.tryParse(m['default_week_budget'] ?? '') ?? 50,
        netIncome: double.tryParse(m['net_income'] ?? '') ?? 0);
  Map<String, String> toMap() => {
        'period_start_day': '$periodStartDay',
        'default_week_budget': '$defaultWeekBudget',
        'net_income': '$netIncome',
      };
}

/// Zeitraum eines Monats: bei Starttag s beginnt Monat M am s. des Vormonats und endet am (s-1). von M.
class Period {
  final DateTime from;
  final DateTime to;
  const Period(this.from, this.to);

  static int _clampDay(int year, int month, int day) {
    final last = DateTime(year, month + 1, 0).day;
    return day > last ? last : day;
  }

  static Period of(int year, int month, int startDay) {
    if (startDay <= 1) return Period(DateTime(year, month, 1), DateTime(year, month + 1, 0));
    final prevY = month == 1 ? year - 1 : year;
    final prevM = month == 1 ? 12 : month - 1;
    final from = DateTime(prevY, prevM, _clampDay(prevY, prevM, startDay));
    final to = DateTime(year, month, _clampDay(year, month, startDay)).subtract(const Duration(days: 1));
    return Period(from, to);
  }

  /// Zu welchem Monat (year, month) gehört ein Datum?
  static (int, int) monthFor(DateTime d, int startDay) {
    if (startDay <= 1 || d.day < _clampDay(d.year, d.month, startDay)) return (d.year, d.month);
    return d.month == 12 ? (d.year + 1, 1) : (d.year, d.month + 1);
  }

  bool contains(DateTime d) => !d.isBefore(from) && !d.isAfter(to);

  /// Fälligkeit für einen Vorlagen-Tag innerhalb dieses Zeitraums
  DateTime dueDateFor(int day) {
    var c = DateTime(from.year, from.month, _clampDay(from.year, from.month, day));
    if (c.isBefore(from)) c = DateTime(to.year, to.month, _clampDay(to.year, to.month, day));
    if (c.isAfter(to)) c = to;
    return c;
  }

  int get days => to.difference(from).inDays + 1;

  /// Alle Mo–So-Wochen, die den Zeitraum berühren, auf den Zeitraum zugeschnitten.
  /// Angebrochene Wochen am Rand sind kürzer als 7 Tage (für anteilige Budgets).
  List<Period> weeksClipped() {
    final out = <Period>[];
    var monday = DateTime(from.year, from.month, from.day).subtract(Duration(days: from.weekday - 1));
    while (!monday.isAfter(to)) {
      final sunday = monday.add(const Duration(days: 6));
      out.add(Period(monday.isBefore(from) ? from : monday, sunday.isAfter(to) ? to : sunday));
      monday = monday.add(const Duration(days: 7));
    }
    return out;
  }

  /// Mo–So-Wochen, deren Mehrheit der Tage (>= 4) in diesem Zeitraum liegt
  List<Period> weeks() {
    final out = <Period>[];
    var monday = from.subtract(Duration(days: from.weekday - 1));
    while (!monday.isAfter(to)) {
      final sunday = monday.add(const Duration(days: 6));
      var inside = 0;
      for (var i = 0; i < 7; i++) { if (contains(monday.add(Duration(days: i)))) inside++; }
      if (inside >= 4) out.add(Period(monday, sunday));
      monday = monday.add(const Duration(days: 7));
    }
    return out;
  }
}

/// Wiederkehrender Posten (Tabelle recurring). section: fixed | credit | budget
class Recurring {
  final String id;
  String section;
  String name;
  double amount;
  int? dueDay;
  bool active;
  int sortOrder;
  /// Letzte Buchung am (optional). null = läuft unbegrenzt.
  DateTime? endDate;
  Recurring({required this.id, required this.section, required this.name, required this.amount,
    this.dueDay, this.active = true, this.sortOrder = 0, this.endDate});
  factory Recurring.fromMap(Map<String, dynamic> m) => Recurring(
        id: m['id'], section: m['section'], name: m['name'] ?? '', amount: _d(m['amount']),
        dueDay: m['due_day'], active: m['active'] == 1 || m['active'] == true, sortOrder: m['sort_order'] ?? 0,
        endDate: _date(m['end_date']));
  Map<String, dynamic> toInsert() => {
        'section': section, 'name': name, 'amount': amount, 'due_day': dueDay,
        'active': active ? 1 : 0, 'sort_order': sortOrder, 'end_date': _dateStr(endDate),
      };
  /// Gilt die Vorlage für einen Monatszeitraum? (Zeitraum beginnt spätestens am Enddatum)
  bool appliesTo(Period p) => endDate == null || !p.from.isAfter(endDate!);
  /// Abgelaufen = Enddatum liegt vor dem Beginn des aktuellen Zeitraums
  bool isExpired(int startDay) {
    if (endDate == null) return false;
    final (y, m) = Period.monthFor(DateTime.now(), startDay);
    return !appliesTo(Period.of(y, m, startDay));
  }
  String get sectionTitle => switch (section) { 'fixed' => 'Fixkosten', 'credit' => 'Kredite', _ => 'Bargeld / Budget' };
}
