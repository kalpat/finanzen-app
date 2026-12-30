import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'models.dart';
import 'storage.dart';

const schemaSql = '''
create table if not exists meta (key text primary key, value text);
create table if not exists months (
  id text primary key, year integer not null, month integer not null,
  net_income real not null default 0, updated_at text, unique(year, month));
create table if not exists entries (
  id text primary key, month_id text not null references months(id) on delete cascade,
  section text not null, name text not null, amount real not null default 0,
  paid integer not null default 0, due_date text, sort_order integer not null default 0, created_at text);
create index if not exists entries_month_idx on entries(month_id, section, sort_order);
create table if not exists budgets (
  id text primary key, month_id text not null references months(id) on delete cascade,
  name text not null, date_from text, date_to text, budget real not null default 0,
  spent real not null default 0, sort_order integer not null default 0);
create table if not exists cigarette_savings (
  id text primary key, month_id text not null references months(id) on delete cascade,
  entry_date text not null, amount real not null default 0);
create table if not exists savings_account (
  id text primary key, entry_date text not null, label text not null,
  amount real not null default 0, sort_order integer not null default 0);
create table if not exists persons (id text primary key, name text not null, created_at text);
create table if not exists loans (
  id text primary key, person_id text not null references persons(id) on delete cascade,
  entry_date text not null, description text not null default '', amount real not null default 0, created_at text);
create index if not exists loans_person_idx on loans(person_id, entry_date);
create table if not exists settings (key text primary key, value text);
create table if not exists recurring (
  id text primary key, section text not null, name text not null, amount real not null default 0,
  due_day integer, active integer not null default 1, sort_order integer not null default 0);
insert or ignore into meta(key, value) values ('schema_version', '2');
''';

/// Tabellen, die zwischen Geräten zusammengeführt werden (Reihenfolge: Eltern vor Kindern)
const syncTables = ['settings', 'recurring', 'months', 'persons', 'entries', 'budgets', 'cigarette_savings', 'savings_account', 'loans'];

/// Pro Zeile eine Änderungszeit (ms seit 1970) und Löschvermerke, damit zwei Geräte zeilenweise
/// zusammengeführt werden können: die jüngere Änderung gewinnt, Löschungen bleiben Löschungen.
const syncSchemaSql = '''
create table if not exists tombstones (tbl text not null, id text not null, mtime integer not null, primary key (tbl, id));
''';

/// Millisekunden seit 1970 in SQLite (strftime('%s') hätte nur Sekunden)
const _nowMs = "cast((julianday('now') - 2440587.5) * 86400000 as integer)";

String _triggerSql(String t) {
  final idCol = t == 'settings' ? 'key' : 'id';
  return '''
drop trigger if exists ${t}_ins_mtime;
drop trigger if exists ${t}_upd_mtime;
drop trigger if exists ${t}_del_tomb;
create trigger ${t}_ins_mtime after insert on $t when new.mtime is null
  begin update $t set mtime = $_nowMs where $idCol = new.$idCol; end;
create trigger ${t}_upd_mtime after update on $t when new.mtime is old.mtime
  begin update $t set mtime = $_nowMs where $idCol = new.$idCol; end;
create trigger ${t}_del_tomb after delete on $t
  begin insert or replace into tombstones(tbl, id, mtime) values ('$t', old.$idCol, $_nowMs); end;
''';
}

/// Spalten, die bei älteren Dateien nachgezogen werden
const _migrations = [
  ('entries', 'template_id', 'text'),
  ('budgets', 'template_id', 'text'),
  ('entries', 'deferred', 'integer not null default 0'),
  ('entries', 'origin_id', 'text'),
  ('entries', 'origin_label', 'text'),
  ('recurring', 'end_date', 'text'),
  ('months', 'period_from', 'text'),
  ('months', 'period_to', 'text'),
  ('settings', 'mtime', 'integer'), ('recurring', 'mtime', 'integer'), ('months', 'mtime', 'integer'),
  ('persons', 'mtime', 'integer'), ('entries', 'mtime', 'integer'), ('budgets', 'mtime', 'integer'),
  ('cigarette_savings', 'mtime', 'integer'), ('savings_account', 'mtime', 'integer'), ('loans', 'mtime', 'integer'),
];

String newId() {
  final r = Random.secure();
  const hex = '0123456789abcdef';
  final s = List.generate(32, (_) => hex[r.nextInt(16)]).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-4${s.substring(13, 16)}-a${s.substring(17, 20)}-${s.substring(20)}';
}

String _now() => DateTime.now().toIso8601String();

/// Datenzugriff auf die SQLite-Datei. API bewusst identisch zur früheren Supabase-Variante,
/// damit die Screens unverändert bleiben.
class Repo {
  Database? _db;
  DbLocation? location;
  String? _workingPath;
  Timer? _poll;
  Timer? _pushTimer;
  Future<void>? _pushing;
  bool _dirty = false;
  bool _forceReplace = false;
  RemoteStamp? _remoteStamp;

  /// Feuert, wenn sich die Datenbank geändert hat (eigene Änderungen oder extern, z.B. vom Handy).
  final changes = StreamController<void>.broadcast();
  /// Fehler beim Zurückschreiben in die Cloud-Datei (Anzeige als Snackbar)
  final errors = StreamController<String>.broadcast();
  /// true, solange Änderungen noch nicht in der Cloud-Datei gelandet sind
  bool get hasPendingChanges => _dirty || _pushing != null;
  /// Zuletzt bekannter Zustand der Cloud-Datei (für Tests/Diagnose)
  RemoteStamp? get lastRemoteStamp => _remoteStamp;

  bool get isOpen => _db != null;
  Database get db => _db!;

  static void initPlatform() {
    if (!kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
  }

  /// Datei öffnen. [createNew] nur für „Neue Datenbank anlegen“: dann darf die Datei leer sein.
  /// Beim Öffnen einer vorhandenen Datei wird NIE eine leere Datenbank erzeugt – lieber ein Fehler.
  Future<void> open(DbLocation loc, {bool createNew = false}) async {
    await close();
    final path = await localWorkingPath(loc);
    final incoming = '$path.incoming';
    final hasRemote = await pullFromLocation(loc, incoming);
    if (!hasRemote && !createNew) {
      throw FileSystemException('„${loc.displayName}“ ist leer oder nicht lesbar – keine Datenbank. '
          'Zum Anlegen einer neuen Datei „Neue Datenbank anlegen“ verwenden.', loc.uri);
    }
    final hadWorking = File(path).existsSync() && File(path).lengthSync() > 0;
    if (hasRemote && !hadWorking) {
      await File(incoming).rename(path);
    }
    _remoteStamp = await remoteStamp(loc);
    _db = await _openDb(path);
    location = loc;
    _workingPath = path;
    await loc.saveAsLast();
    await writeLocalBackup(loc, path);
    if (hasRemote && hadWorking) {
      if (await _sameDatabase(incoming)) {
        // Arbeitskopie von letztem Mal (evtl. mit nicht hochgeladenen Änderungen) mit Cloud-Stand zusammenführen
        final changed = await _mergeFrom(incoming);
        if (changed) _dirty = true;
        try { File(incoming).deleteSync(); } catch (_) {}
      } else {
        // andere Datenbank (z.B. wiederhergestellter Stand oder versehentlich neu angelegt): Nutzer entscheidet
        await _raiseConflict(incoming);
      }
    }
    // Doppelte Vorlagen-Posten aus früheren Zusammenführungen aufräumen
    if (await _removeDuplicates()) _dirty = true;
    // Aktuellen und nächsten Monat automatisch bereitstellen
    final st = await settings();
    final (y, m) = Period.monthFor(DateTime.now(), st.periodStartDay);
    final changed = await _materialize(y, m, st) | await _materialize(m == 12 ? y + 1 : y, m == 12 ? 1 : m + 1, st);
    if ((!hasRemote || changed || _dirty) && conflict == null) { _dirty = true; await flush(); }
    _startPolling();
  }

  /// [side]: Nebenverbindung (eingehende Datei, Zusammenfassung) – sqflite würde sonst für
  /// denselben Pfad dieselbe Instanz liefern und close() die Hauptverbindung schließen.
  Future<Database> _openDb(String path, {bool side = false}) async {
    final d = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(
      singleInstance: !side,
      onConfigure: (d) => d.execute('pragma foreign_keys = on'),
    ));
    for (final st in schemaSql.split(';')) { if (st.trim().isNotEmpty) await d.execute(st); }
    for (final (table, col, type) in _migrations) {
      final cols = await d.rawQuery('pragma table_info($table)');
      if (!cols.any((c) => c['name'] == col)) await d.execute('alter table $table add column $col $type');
    }
    for (final st in syncSchemaSql.split(';')) { if (st.trim().isNotEmpty) await d.execute(st); }
    for (final t in syncTables) {
      for (final st in _triggerSql(t).split(';\n')) { if (st.trim().isNotEmpty) await d.execute(st); }
    }
    await d.execute("update meta set value = '3' where key = 'schema_version'");
    // Eindeutige Kennung der Datenbank: Arbeitskopie und Cloud-Datei müssen dieselbe tragen,
    // sonst sind es verschiedene Datenbanken und dürfen nicht zusammengeführt werden.
    await d.execute("insert or ignore into meta(key, value) values ('db_id', ?)", [newId()]);
    return d;
  }

  Future<String?> _dbIdOf(String path) async {
    final d = await _openDb(path, side: true);
    try {
      final r = await d.query('meta', where: "key = 'db_id'");
      return r.isEmpty ? null : r.first['value'] as String;
    } finally {
      await d.close();
    }
  }

  /// Gehören Arbeitskopie und eingehende Datei zur selben Datenbank?
  Future<bool> _sameDatabase(String incoming) async {
    final mine = (await db.query('meta', where: "key = 'db_id'")).firstOrNull?['value'] as String?;
    final theirs = await _dbIdOf(incoming);
    return mine != null && mine == theirs;
  }

  /// Kurzbeschreibung eines Datenbankstands für den Konflikt-Dialog
  Future<DbSummary> summarize(String path) async {
    final own = path == _workingPath;
    final d = own ? db : await _openDb(path, side: true);
    try {
      int cnt(List<Map<String, Object?>> r) => (r.first.values.first as num).toInt();
      final months = cnt(await d.rawQuery('select count(*) from months'));
      final entries = cnt(await d.rawQuery('select count(*) from entries'));
      final persons = cnt(await d.rawQuery('select count(*) from persons'));
      final last = (await d.rawQuery('select max(mtime) as m from entries')).first['m'] as num?;
      return DbSummary(months: months, entries: entries, persons: persons,
          lastChange: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last.toInt()));
    } finally {
      if (!own) await d.close();
    }
  }

  /// Offener Konflikt: Cloud-Datei ist eine andere Datenbank als die Arbeitskopie.
  DbConflict? conflict;
  final conflicts = StreamController<DbConflict>.broadcast();

  Future<void> _raiseConflict(String incoming) async {
    if (conflict != null) { try { File(incoming).deleteSync(); } catch (_) {} return; }
    final c = DbConflict(incoming, await summarize(_workingPath!), await summarize(incoming));
    conflict = c;
    conflicts.add(c);
  }

  /// Konflikt lösen: Cloud-Stand übernehmen (lokale Kopie wird vorher gesichert)
  Future<void> resolveTakeRemote() async {
    final c = conflict;
    if (c == null) return;
    conflict = null;
    await _replaceWorkingWith(c.incomingPath);
    _remoteStamp = await remoteStamp(location!);
  }

  /// Konflikt lösen: eigenen Stand behalten und in die Cloud schreiben
  Future<void> resolveKeepLocal() async {
    final c = conflict;
    if (c == null) return;
    conflict = null;
    try { File(c.incomingPath).deleteSync(); } catch (_) {}
    _dirty = true;
    _forceReplace = true;
    await flush();
  }

  /// Eingehende Datei komplett übernehmen (andere Datenbank-Kennung): Arbeitskopie ersetzen.
  Future<void> _replaceWorkingWith(String incoming) async {
    final loc = location!;
    final path = _workingPath!;
    await writeLocalBackup(loc, path, force: true);
    await _db?.close();
    _db = null;
    await File(incoming).rename(path);
    _db = await _openDb(path);
    _dirty = false;
    changes.add(null);
  }

  // ---------- Zusammenführen ----------
  /// Zeilenweise Zusammenführung einer anderen Fassung der Datenbank (Datei [otherPath]) in die
  /// Arbeitskopie. Regeln: neuere Änderungszeit gewinnt; Löschvermerke löschen, sofern die Zeile
  /// nicht danach noch geändert wurde; was nur hier existiert, bleibt. Gibt true zurück, wenn
  /// sich die Arbeitskopie geändert hat.
  Future<bool> _mergeFrom(String otherPath) async {
    final d = db;
    final other = await _openDb(otherPath, side: true); // Schema/Trigger auch dort sicherstellen
    await other.close();
    await d.execute("attach database ? as other", [otherPath]);
    var changed = false;
    try {
      await d.execute('begin');
      // Monate: gleicher Monat mit anderer id (beide Geräte haben ihn angelegt) -> id der anderen Seite umbiegen
      final idMap = <String, String>{};
      for (final r in await d.rawQuery('select o.id as oid, m.id as mid from other.months o join main.months m on m.year = o.year and m.month = o.month and m.id <> o.id')) {
        idMap[r['oid'] as String] = r['mid'] as String;
      }
      int mt(Object? v) => v == null ? 0 : (v as num).toInt();
      for (final t in syncTables) {
        final idCol = t == 'settings' ? 'key' : 'id';
        final rows = await d.rawQuery('select * from other.$t');
        for (final row in rows) {
          final r = Map<String, Object?>.from(row);
          final id = r[idCol] as String;
          if (t == 'months' && idMap.containsKey(id)) {
            // Doppelter Monat: nur Netto übernehmen, wenn jünger
            final local = (await d.query('months', where: 'id = ?', whereArgs: [idMap[id]])).first;
            if (mt(r['mtime']) > mt(local['mtime'])) {
              await d.update('months', {'net_income': r['net_income'], 'period_from': r['period_from'], 'period_to': r['period_to'],
                'updated_at': r['updated_at'], 'mtime': r['mtime']}, where: 'id = ?', whereArgs: [idMap[id]]);
              changed = true;
            }
            continue;
          }
          if (r.containsKey('month_id') && idMap.containsKey(r['month_id'])) r['month_id'] = idMap[r['month_id']];
          final tomb = await d.query('tombstones', where: 'tbl = ? and id = ?', whereArgs: [t, id]);
          if (tomb.isNotEmpty && mt(tomb.first['mtime']) >= mt(r['mtime'])) continue; // hier gelöscht, danach nicht geändert
          final local = await d.query(t, where: '$idCol = ?', whereArgs: [id]);
          if (local.isEmpty) {
            if (r['mtime'] == null) r['mtime'] = 0;
            try { await d.insert(t, r); changed = true; } catch (_) { /* z.B. Unique-Konflikt: lokal behalten */ }
          } else if (mt(r['mtime']) > mt(local.first['mtime'])) {
            await d.update(t, r, where: '$idCol = ?', whereArgs: [id]);
            changed = true;
          }
        }
      }
      // Löschvermerke der anderen Seite anwenden
      for (final tb in await d.rawQuery('select * from other.tombstones')) {
        final t = tb['tbl'] as String;
        final id = tb['id'] as String;
        final tm = mt(tb['mtime']);
        if (!syncTables.contains(t)) continue;
        final idCol = t == 'settings' ? 'key' : 'id';
        final local = await d.query(t, where: '$idCol = ?', whereArgs: [id]);
        if (local.isNotEmpty && mt(local.first['mtime']) <= tm) {
          await d.delete(t, where: '$idCol = ?', whereArgs: [id]);
          changed = true;
        }
        await d.execute('insert into tombstones(tbl, id, mtime) values (?, ?, ?) on conflict(tbl, id) do update set mtime = max(mtime, excluded.mtime)', [t, id, tm]);
      }
      await d.execute('commit');
    } catch (e) {
      await d.execute('rollback');
      rethrow;
    } finally {
      await d.execute('detach database other');
    }
    if (await _removeDuplicates()) changed = true;
    return changed;
  }

  /// Haben zwei Geräte denselben Monat unabhängig voneinander angelegt, bringt jedes seinen eigenen
  /// Satz Vorlagen-Posten und Bargeldwochen mit. Pro Monat und Vorlage bleibt einer stehen: bezahlt
  /// vor nicht bezahlbar vor bearbeitet vor unberührt. Bei Gleichstand entscheidet die ID, damit alle
  /// Geräte denselben behalten. Mehrere bezahlte Posten mit verschiedenen Beträgen bleiben alle stehen.
  Future<bool> _removeDuplicates() async {
    final d = db;
    int mt(Map<String, Object?> r) => (r['mtime'] as num?)?.toInt() ?? 0;
    // Unberührt = Änderungszeit entspricht der Anlagezeit. created_at ist Ortszeit ohne Zone, mtime UTC:
    // Verglichen wird modulo 15 Minuten, damit jedes Gerät in jeder Zeitzone gleich entscheidet.
    bool edited(Map<String, Object?> r) {
      final c = DateTime.tryParse('${r['created_at']}Z');
      return c != null && (mt(r) - c.millisecondsSinceEpoch + 1000) % (15 * 60 * 1000) > 3000;
    }
    int entryRank(Map<String, Object?> r) => r['paid'] == 1 ? 3 : r['deferred'] == 1 ? 2 : edited(r) ? 1 : 0;
    final drop = <(String, String)>[];

    final entries = <String, List<Map<String, Object?>>>{};
    for (final r in await d.query('entries', where: 'template_id is not null and origin_id is null')) {
      entries.putIfAbsent('${r['month_id']}|${r['template_id']}', () => []).add(r);
    }
    for (final g in entries.values.where((g) => g.length > 1)) {
      g.sort((a, b) {
        final rank = entryRank(b).compareTo(entryRank(a));
        if (rank != 0) return rank;
        final time = entryRank(a) == 0 ? 0 : mt(b).compareTo(mt(a));
        return time != 0 ? time : (a['id'] as String).compareTo(b['id'] as String);
      });
      for (final r in g.skip(1)) {
        if (r['paid'] == 1 && r['amount'] != g.first['amount']) continue;
        drop.add(('entries', r['id'] as String));
      }
    }

    final budgets = <String, List<Map<String, Object?>>>{};
    for (final r in await d.query('budgets', where: 'template_id is not null or date_from is not null')) {
      final key = r['template_id'] ?? '${r['name']}|${r['date_from']}|${r['date_to']}';
      budgets.putIfAbsent('${r['month_id']}|$key', () => []).add(r);
    }
    for (final g in budgets.values.where((g) => g.length > 1)) {
      double spent(Map<String, Object?> r) => (r['spent'] as num).toDouble();
      g.sort((a, b) {
        final used = (spent(b) != 0 ? 1 : 0).compareTo(spent(a) != 0 ? 1 : 0);
        return used != 0 ? used : (a['id'] as String).compareTo(b['id'] as String);
      });
      for (final r in g.skip(1)) {
        if (spent(r) != 0 && spent(r) != spent(g.first)) continue;
        drop.add(('budgets', r['id'] as String));
      }
    }

    if (drop.isEmpty) return false;
    final b = d.batch();
    for (final (table, id) in drop) { b.delete(table, where: 'id = ?', whereArgs: [id]); }
    await b.commit(noResult: true);
    return true;
  }

  // ---------- Sicherungen ----------
  Future<List<Backup>> backups() async {
    final loc = location;
    if (loc == null) return [];
    final local = await listLocalBackups(loc);
    final remote = await listRemoteBackups(loc);
    return [...local, ...remote]..sort((a, b) => b.time.compareTo(a.time));
  }

  /// Sicherung komplett übernehmen (ersetzt Arbeitskopie und Cloud-Datei, kein Zusammenführen).
  Future<void> restoreBackup(Backup b) async {
    final loc = location!;
    final path = _workingPath!;
    await flush();
    await writeLocalBackup(loc, path, force: true); // aktuellen Stand vorher sichern
    _poll?.cancel();
    await _db?.close();
    _db = null;
    await copyBackupTo(b, path);
    _db = await _openDb(path);
    _dirty = true;
    _forceReplace = true;
    changes.add(null);
    await flush();
    _startPolling();
  }

  // ---------- Einstellungen ----------
  Future<Settings> settings() async {
    final rows = await db.query('settings');
    return Settings.fromMap({for (final r in rows) r['key'] as String: r['value'] as String});
  }

  Future<void> saveSettings(Settings s) => _write((d) async {
        final b = d.batch();
        s.toMap().forEach((k, v) => b.insert('settings', {'key': k, 'value': v}, conflictAlgorithm: ConflictAlgorithm.replace));
        await b.commit(noResult: true);
      });

  // ---------- Vorlagen ----------
  Future<List<Recurring>> recurring() async =>
      (await db.query('recurring', orderBy: 'section, sort_order, name collate nocase')).map(Recurring.fromMap).toList();
  Future<Recurring> addRecurring(Recurring r) async {
    final id = newId();
    await _write((d) => d.insert('recurring', {...r.toInsert(), 'id': id}));
    return Recurring(id: id, section: r.section, name: r.name, amount: r.amount, dueDay: r.dueDay, active: r.active, sortOrder: r.sortOrder);
  }
  Future<void> updateRecurring(Recurring r) => _write((d) => d.update('recurring', r.toInsert(), where: 'id = ?', whereArgs: [r.id]));
  Future<void> deleteRecurring(String id) => _write((d) => d.delete('recurring', where: 'id = ?', whereArgs: [id]));

  /// Vorlage, aus der ein Monatsposten entstanden ist (null = keine oder inzwischen gelöscht).
  Future<Recurring?> templateOf(String? templateId) async {
    if (templateId == null) return null;
    final r = await db.query('recurring', where: 'id = ?', whereArgs: [templateId]);
    return r.isEmpty ? null : Recurring.fromMap(r.first);
  }

  /// Ist [m] der aktuelle oder ein späterer Monat? Nur dort wirken Änderungen auf Vorlagen zurück.
  /// Ein Monat mit eigenem, längerem Zeitraum gilt bis zu dessen Ende als aktuell.
  Future<bool> isCurrentOrLater(Month m) async {
    final now = DateTime.now(), startDay = (await settings()).periodStartDay;
    final (y, mo) = Period.monthFor(now, startDay);
    return m.year * 12 + m.month >= y * 12 + mo || !m.period(startDay).to.isBefore(DateTime(now.year, now.month, now.day));
  }

  /// Änderungen an einem Monatsposten in seine Vorlage übernehmen. Nur die übergebenen Felder ändern
  /// sich. Schon angelegte Monate nach [m] ziehen mit, soweit ihr Posten noch offen ist und dort den
  /// alten Vorlagenwert trägt; von Hand Angepasstes und Bezahltes bleibt.
  Future<void> updateTemplateFrom(String templateId, Month m, {String? name, double? amount, int? dueDay}) async {
    final t = await templateOf(templateId);
    if (t == null) return;
    final st = await settings();
    final day = t.section == 'budget' ? null : dueDay;
    await _write((d) => d.transaction((tx) async {
      await tx.update('recurring', {'name': ?name, 'amount': ?amount, 'due_day': ?day}, where: 'id = ?', whereArgs: [t.id]);
      for (final next in await _monthsAfter(tx, m)) {
        if (t.section == 'budget') {
          for (final b in (await tx.query('budgets', where: 'month_id = ? and template_id = ? and spent = 0', whereArgs: [next.id, t.id])).map(Budget.fromMap)) {
            final upd = {if (name != null && b.name == t.name) 'name': name, if (amount != null && b.budget == t.amount) 'budget': amount};
            if (upd.isNotEmpty) await tx.update('budgets', upd, where: 'id = ?', whereArgs: [b.id]);
          }
          continue;
        }
        final period = next.period(st.periodStartDay);
        final oldDue = t.dueDay == null ? null : period.dueDateFor(t.dueDay!);
        for (final e in (await tx.query('entries', where: _openFromTemplate, whereArgs: [next.id, t.id])).map(Entry.fromMap)) {
          final upd = {
            if (name != null && e.name == t.name) 'name': name,
            if (amount != null && e.amount == t.amount) 'amount': amount,
            if (day != null && e.dueDate == oldDue) 'due_date': period.dueDateFor(day).toIso8601String().substring(0, 10),
          };
          if (upd.isNotEmpty) await tx.update('entries', upd, where: 'id = ?', whereArgs: [e.id]);
        }
      }
    }));
  }

  /// Aus einem Monatsposten (Tabelle entries oder budgets) eine Vorlage machen: Posten verknüpfen und in
  /// schon angelegte Monate nach [m] übernehmen. Steht er dort bereits von Hand (gleicher Name und
  /// Betrag, noch offen), wird er verknüpft statt doppelt angelegt.
  Future<Recurring> makeRecurring(String postId, Month m, Recurring r) async {
    final startDay = (await settings()).periodStartDay;
    final t = Recurring.fromMap({...r.toInsert(), 'id': newId()});
    final isBudget = t.section == 'budget';
    final table = isBudget ? 'budgets' : 'entries';
    await _write((d) => d.transaction((tx) async {
      final order = await tx.rawQuery('select coalesce(max(sort_order), -1) + 1 as n from recurring where section = ?', [t.section]);
      t.sortOrder = (order.first['n'] as num).toInt();
      await tx.insert('recurring', {...t.toInsert(), 'id': t.id});
      await tx.update(table, {'template_id': t.id}, where: 'id = ?', whereArgs: [postId]);
      final known = {for (final x in await tx.query('recurring', columns: ['id'])) x['id']};
      for (final next in await _monthsAfter(tx, m)) {
        final period = next.period(startDay);
        if (!t.appliesTo(period)) continue;
        final open = isBudget
            ? await tx.query('budgets', where: 'month_id = ? and name = ? and budget = ? and spent = 0', whereArgs: [next.id, t.name, t.amount])
            : await tx.query('entries', where: 'month_id = ? and section = ? and name = ? and amount = ? and paid = 0 and deferred = 0 and origin_id is null',
                whereArgs: [next.id, t.section, t.name, t.amount]);
        final same = open.where((x) => !known.contains(x['template_id'])).firstOrNull;
        if (same != null) {
          await tx.update(table, {'template_id': t.id}, where: 'id = ?', whereArgs: [same['id']]);
        } else if (isBudget) {
          await tx.insert('budgets', {...Budget(id: '', monthId: next.id, name: t.name, dateFrom: period.from, dateTo: period.to,
              budget: t.amount, spent: 0, sortOrder: 100 + t.sortOrder, templateId: t.id).toInsert(), 'id': newId()});
        } else {
          await tx.insert('entries', {...Entry(id: '', monthId: next.id, section: SectionX.fromDb(t.section), name: t.name, amount: t.amount,
              paid: false, dueDate: t.dueDay == null ? null : period.dueDateFor(t.dueDay!), sortOrder: t.sortOrder, templateId: t.id).toInsert(),
              'id': newId(), 'created_at': _now()});
        }
      }
    }));
    return t;
  }

  /// Vorlage löschen und ihre noch offenen Posten in den Monaten nach [m] mit entfernen.
  Future<void> deleteTemplateFrom(String templateId, Month m) => _write((d) => d.transaction((tx) async {
        await tx.delete('recurring', where: 'id = ?', whereArgs: [templateId]);
        for (final next in await _monthsAfter(tx, m)) {
          await tx.delete('entries', where: _openFromTemplate, whereArgs: [next.id, templateId]);
          await tx.delete('budgets', where: 'month_id = ? and template_id = ? and spent = 0', whereArgs: [next.id, templateId]);
        }
      }));

  static const _openFromTemplate = 'month_id = ? and template_id = ? and paid = 0 and deferred = 0 and origin_id is null';

  Future<List<Month>> _monthsAfter(DatabaseExecutor d, Month m) async =>
      (await d.query('months', where: 'year * 12 + month > ?', whereArgs: [m.year * 12 + m.month])).map(Month.fromMap).toList();

  /// Monat anlegen, falls er fehlt, und mit Vorlagen füllen. true = etwas geändert.
  Future<bool> _materialize(int year, int month, Settings st) async {
    final ex = await db.query('months', where: 'year = ? and month = ?', whereArgs: [year, month]);
    if (ex.isNotEmpty) return false;
    final id = newId();
    await db.insert('months', {'id': id, 'year': year, 'month': month, 'net_income': st.netIncome, 'updated_at': _now()});
    await _applyTemplates(Month(id: id, year: year, month: month, netIncome: st.netIncome), st, createWeeks: true);
    changes.add(null);
    return true;
  }

  /// Monat sicherstellen (öffentlich, z.B. Pfeil nach rechts) – aus Vorlagen gefüllt.
  Future<Month> ensureMonth(int year, int month) async {
    final st = await settings();
    if (await _materialize(year, month, st)) _schedulePush();
    return Month.fromMap((await db.query('months', where: 'year = ? and month = ?', whereArgs: [year, month])).first);
  }

  /// Vorlagen auf einen bestehenden Monat anwenden: fehlende Posten ergänzen, Beträge und
  /// Fälligkeiten noch offener Posten nachziehen. [sections] schränkt auf Bereiche ein
  /// ('fixed', 'credit', 'budget'); [removeStale] entfernt unbezahlte Posten, deren Vorlage es
  /// nicht mehr gibt, die inaktiv ist oder deren Enddatum vor dem Monat liegt.
  Future<SyncResult> syncTemplates(Month m, {Set<String>? sections, bool removeStale = false}) async {
    final st = await settings();
    final r = await _applyTemplates(m, st, createWeeks: false, sections: sections, removeStale: removeStale);
    _schedulePush();
    changes.add(null);
    return r;
  }

  Future<SyncResult> _applyTemplates(Month m, Settings st, {required bool createWeeks, Set<String>? sections, bool removeStale = false}) async {
    final period = m.period(st.periodStartDay);
    bool inScope(String section) => sections == null || sections.contains(section);
    final all = await recurring();
    final templates = all.where((r) => r.active && r.appliesTo(period) && inScope(r.section)).toList();
    final entries = (await db.query('entries', where: 'month_id = ?', whereArgs: [m.id])).map(Entry.fromMap).toList();
    final budgets = (await db.query('budgets', where: 'month_id = ?', whereArgs: [m.id])).map(Budget.fromMap).toList();
    var added = 0, updated = 0, removed = 0;
    final b = db.batch();
    final appliedIds = templates.map((t) => t.id).toSet();
    // Mehrere Vorlagen dürfen gleich heißen (z.B. zwei Raten beim selben Händler). Zugeordnet wird deshalb
    // über die Vorlagen-ID; nur Posten ohne gültige Vorlage werden ersatzweise über den Namen übernommen,
    // und jeder höchstens einmal.
    final templateIds = all.map((t) => t.id).toSet();
    final claimed = <String>{};
    for (final t in templates) {
      if (t.section == 'budget') {
        final hit = budgets.where((x) => x.templateId == t.id).firstOrNull ??
            budgets.where((x) => !templateIds.contains(x.templateId) && !claimed.contains(x.id) && x.name.toLowerCase() == t.name.toLowerCase()).firstOrNull;
        if (hit == null) {
          b.insert('budgets', {...Budget(id: '', monthId: m.id, name: t.name, dateFrom: period.from, dateTo: period.to,
              budget: t.amount, spent: 0, sortOrder: 100 + t.sortOrder, templateId: t.id).toInsert(), 'id': newId()});
          added++;
        } else {
          claimed.add(hit.id);
          final upd = <String, Object?>{'template_id': t.id};
          if (hit.spent == 0 && hit.budget != t.amount) { upd['budget'] = t.amount; updated++; }
          b.update('budgets', upd, where: 'id = ?', whereArgs: [hit.id]);
        }
        continue;
      }
      final section = SectionX.fromDb(t.section);
      final own = entries.where((e) => e.section == section && !e.isCarried);
      final hit = own.where((e) => e.templateId == t.id).firstOrNull ??
          own.where((e) => !templateIds.contains(e.templateId) && !claimed.contains(e.id) && e.name.toLowerCase() == t.name.toLowerCase()).firstOrNull;
      final due = t.dueDay == null ? null : period.dueDateFor(t.dueDay!);
      if (hit == null) {
        b.insert('entries', {...Entry(id: '', monthId: m.id, section: section, name: t.name, amount: t.amount, paid: false,
            dueDate: due, sortOrder: t.sortOrder, templateId: t.id).toInsert(), 'id': newId(), 'created_at': _now()});
        added++;
      } else {
        claimed.add(hit.id);
        final upd = <String, Object?>{'template_id': t.id};
        var changed = false;
        if (!hit.paid && hit.amount != t.amount) { upd['amount'] = t.amount; changed = true; }
        if (!hit.paid && due != null && hit.dueDate != due) { upd['due_date'] = due.toIso8601String().substring(0, 10); changed = true; }
        if (!hit.paid && hit.name != t.name && hit.templateId == t.id) { upd['name'] = t.name; changed = true; }
        if (changed) updated++;
        b.update('entries', upd, where: 'id = ?', whereArgs: [hit.id]);
      }
    }
    if (removeStale) {
      // Unbezahlte, nicht verschobene Posten aus Vorlagen, die für diesen Monat nicht (mehr) gelten
      for (final e in entries) {
        if (e.templateId == null || e.paid || e.deferred || e.isCarried || !inScope(e.section.db)) continue;
        if (appliedIds.contains(e.templateId)) continue;
        b.delete('entries', where: 'id = ?', whereArgs: [e.id]);
        removed++;
      }
      for (final bu in budgets) {
        if (bu.templateId == null || bu.spent != 0 || !inScope('budget')) continue;
        if (appliedIds.contains(bu.templateId)) continue;
        b.delete('budgets', where: 'id = ?', whereArgs: [bu.id]);
        removed++;
      }
    }
    if (createWeeks && budgets.isEmpty) {
      var n = 1;
      for (final w in period.weeks()) {
        b.insert('budgets', {...Budget(id: '', monthId: m.id, name: 'Woche $n', dateFrom: w.from, dateTo: w.to,
            budget: st.defaultWeekBudget, spent: 0, sortOrder: n).toInsert(), 'id': newId()});
        n++;
      }
    }
    await b.commit(noResult: true);
    return SyncResult(added: added, updated: updated, removed: removed);
  }

  /// App wird beendet/minimiert: Upload losgelöst anstoßen, nicht darauf warten.
  Future<void> suspend() async {
    _poll?.cancel();
    _poll = null;
    await flush(detached: true);
  }

  /// Zurück im Vordergrund: Polling wieder aufnehmen und Remote prüfen.
  Future<void> resume() async {
    if (location == null) return;
    _startPolling();
    await checkRemote();
  }

  Future<void> close() async {
    _poll?.cancel();
    _poll = null;
    await flush();
    await _db?.close();
    _db = null;
    location = null;
  }

  /// Remote-Datei regelmäßig auf fremde Änderungen prüfen (anderes Gerät).
  void _startPolling() {
    _poll?.cancel();
    // Android: Hash-Prüfung liest die Datei über den Drive-Provider, deshalb seltener als am Desktop
    _poll = Timer.periodic(Duration(seconds: isAndroid ? 30 : 15), (_) => checkRemote());
  }

  /// Hat sich die Remote-Datei geändert (anderes Gerät)? Dann zusammenführen.
  Future<void> checkRemote() async {
    final loc = location;
    if (loc == null || _pushing != null || _merging || conflict != null) return;
    try {
      final st = await remoteStamp(loc);
      if (st == null || st == _remoteStamp) return;
      await _mergeRemote();
    } catch (e) {
      errors.add('Datei „${loc.displayName}“ konnte nicht abgeglichen werden: $e');
    }
  }

  bool _merging = false;

  /// Cloud-Stand holen und in die Arbeitskopie einarbeiten; eigene Änderungen bleiben erhalten.
  Future<void> _mergeRemote() async {
    final loc = location!;
    final path = _workingPath!;
    _merging = true;
    try {
      final incoming = '$path.incoming';
      final has = await pullFromLocation(loc, incoming);
      final stampBefore = await remoteStamp(loc);
      if (!has) return; // leere Cloud-Datei: lokal behalten, beim nächsten Upload wieder füllen
      if (!await _sameDatabase(incoming)) {
        // Jemand hat eine andere Datenbank (z.B. Wiederherstellung) in die Cloud gelegt: Nutzer entscheidet
        _remoteStamp = stampBefore;
        await _raiseConflict(incoming);
        return;
      }
      await writeLocalBackup(loc, path);
      final changed = await _mergeFrom(incoming);
      try { File(incoming).deleteSync(); } catch (_) {}
      _remoteStamp = stampBefore;
      if (changed) changes.add(null);
      // Wenn wir Dinge haben, die die Cloud nicht hat, hochladen
      _schedulePush();
    } finally {
      _merging = false;
    }
  }

  /// Neu laden: Cloud-Stand abgleichen (Android: beim Zurückkehren in die App).
  Future<void> reload() async {
    final loc = location;
    if (loc == null) return;
    await flush();
    try {
      await _mergeRemote();
    } catch (e) {
      errors.add('Abgleich fehlgeschlagen: $e');
    }
  }

  /// Zurückschreiben verzögert anstoßen: mehrere schnelle Änderungen = ein Upload.
  void _schedulePush() {
    _dirty = true;
    _pushTimer?.cancel();
    _pushTimer = Timer(const Duration(milliseconds: 800), () { flush(); });
  }

  /// Ausstehende Änderungen jetzt in die Remote-Datei schreiben. Aufrufer in _write warten
  /// nicht darauf, deshalb blockiert ein langsames Netzlaufwerk die Oberfläche nicht.
  Future<void> flush({bool detached = false}) async {
    _pushTimer?.cancel();
    if (conflict != null) return; // erst entscheiden, dann wieder hochladen
    if (_pushing != null) await _pushing;
    if (!_dirty || location == null || _workingPath == null) return;
    _dirty = false;
    final loc = location!;
    final path = _workingPath!;
    _pushing = () async {
      try {
        // Hat ein anderes Gerät seit dem letzten Abgleich geschrieben? Erst zusammenführen, dann hochladen.
        if (!detached && !_forceReplace) {
          final st = await remoteStamp(loc);
          if (st != null && _remoteStamp != null && st != _remoteStamp) await _mergeRemote();
        }
        _forceReplace = false;
        await writeLocalBackup(loc, path);
        final pushed = await localStamp(path); // Kennung dessen, was wir hochladen
        await pushToLocation(loc, path, detached: detached);
        _remoteStamp = pushed; // nicht nachlesen: könnte schon der Upload eines anderen Geräts sein
      } catch (e) {
        _dirty = true; // beim nächsten Mal erneut versuchen
        errors.add('Speichern in „${loc.displayName}“ fehlgeschlagen: $e');
      }
    }();
    try { await _pushing; } finally { _pushing = null; }
  }

  /// Schreibende Operation: lokal ausführen, Listener sofort informieren, Upload im Hintergrund.
  Future<T> _write<T>(Future<T> Function(Database d) fn) async {
    final r = await fn(db);
    _schedulePush();
    changes.add(null);
    return r;
  }

  // ---------- Monate ----------
  Future<List<Month>> months() async =>
      (await db.query('months', orderBy: 'year, month')).map(Month.fromMap).toList();

  /// Eigenen Zeitraum für einen Monat setzen (null/null = zurück zum Standard aus dem Zahltag).
  /// [recalcWeeks]: Bargeldwochen neu erzeugen – nicht übertragene Wochen werden ersetzt,
  /// Wochen mit Übertrag und eigene Bargeld-Posten bleiben. [prorate]: angebrochene Wochen am
  /// Rand anteilig (Tage/7 × Wochenbudget, auf ganze Euro gerundet), sonst nur Wochen mit
  /// Mehrheit der Tage im Zeitraum.
  Future<void> setMonthPeriod(Month m, DateTime? from, DateTime? to, {bool recalcWeeks = true, bool prorate = true}) async {
    final st = await settings();
    String? iso(DateTime? d) => d?.toIso8601String().substring(0, 10);
    await _write((d) async {
      await d.update('months', {'period_from': iso(from), 'period_to': iso(to), 'updated_at': _now()}, where: 'id = ?', whereArgs: [m.id]);
      if (!recalcWeeks) return;
      final period = (from != null && to != null) ? Period(from, to) : Period.of(m.year, m.month, st.periodStartDay);
      final budgets = (await d.query('budgets', where: 'month_id = ?', whereArgs: [m.id])).map(Budget.fromMap).toList();
      final weekRe = RegExp(r'^Woche \d+$');
      final kept = <Budget>[];
      for (final b in budgets) {
        if (b.templateId == null && weekRe.hasMatch(b.name) && b.spent == 0) {
          await d.delete('budgets', where: 'id = ?', whereArgs: [b.id]);
        } else if (weekRe.hasMatch(b.name)) {
          kept.add(b);
        }
      }
      final weeks = prorate ? period.weeksClipped() : period.weeks();
      var n = 1;
      for (final w in weeks) {
        // Woche mit bereits übertragenem Geld für denselben Zeitraum nicht doppelt anlegen
        final dup = kept.any((k) => k.dateFrom != null && k.dateTo != null &&
            !k.dateTo!.isBefore(w.from) && !k.dateFrom!.isAfter(w.to));
        if (!dup) {
          final amount = prorate && w.days < 7 ? (st.defaultWeekBudget * w.days / 7).roundToDouble() : st.defaultWeekBudget;
          await d.insert('budgets', {...Budget(id: '', monthId: m.id, name: 'Woche $n', dateFrom: w.from, dateTo: w.to,
              budget: amount, spent: 0, sortOrder: n).toInsert(), 'id': newId()});
        }
        n++;
      }
      // eigene Bargeld-Posten aus Vorlagen auf den neuen Zeitraum ziehen
      await d.update('budgets', {'date_from': iso(period.from), 'date_to': iso(period.to)},
          where: 'month_id = ? and template_id is not null and spent = 0', whereArgs: [m.id]);
    });
  }

  Future<void> updateNetIncome(String monthId, double v) =>
      _write((d) => d.update('months', {'net_income': v, 'updated_at': _now()}, where: 'id = ?', whereArgs: [monthId]));

  Future<void> touch(String monthId) =>
      _write((d) => d.update('months', {'updated_at': _now()}, where: 'id = ?', whereArgs: [monthId]));

  Future<void> deleteMonth(String monthId) => _write((d) => d.delete('months', where: 'id = ?', whereArgs: [monthId]));

  Future<MonthData> monthData(Month m0) async {
    // Monat immer frisch lesen (Netto-Einkommen / Aktualisiert könnten sich geändert haben)
    final mrow = await db.query('months', where: 'id = ?', whereArgs: [m0.id]);
    final m = mrow.isEmpty ? m0 : Month.fromMap(mrow.first);
    final e = await db.query('entries', where: 'month_id = ?', whereArgs: [m.id], orderBy: 'sort_order');
    final b = await db.query('budgets', where: 'month_id = ?', whereArgs: [m.id], orderBy: 'sort_order');
    final c = await db.query('cigarette_savings', where: 'month_id = ?', whereArgs: [m.id], orderBy: 'entry_date');
    return MonthData(m, e.map(Entry.fromMap).toList(), b.map(Budget.fromMap).toList(), c.map(CigSaving.fromMap).toList());
  }

  // ---------- Einträge ----------
  Future<Entry> addEntry(Entry e) async {
    final id = newId();
    await _write((d) => d.insert('entries', {...e.toInsert(), 'id': id, 'created_at': _now()}));
    return Entry(id: id, monthId: e.monthId, section: e.section, name: e.name, amount: e.amount, paid: e.paid, dueDate: e.dueDate, sortOrder: e.sortOrder);
  }
  Future<void> updateEntry(Entry e) => _write((d) => d.update('entries', e.toInsert(), where: 'id = ?', whereArgs: [e.id]));
  Future<void> deleteEntry(String id) => _write((d) => d.delete('entries', where: 'id = ?', whereArgs: [id]));
  Future<void> setPaid(String id, bool paid) => _write((d) => d.update('entries', {'paid': paid ? 1 : 0}, where: 'id = ?', whereArgs: [id]));

  /// Posten als "diesen Monat nicht bezahlbar" markieren: bleibt im Monat (rot, zählt nicht),
  /// wird im Folgemonat als zusätzlicher Posten vorgemerkt. Rückgängig entfernt die Vormerkung,
  /// sofern sie dort noch nicht bezahlt wurde.
  Future<void> setDeferred(Entry e, Month m, bool deferred) async {
    if (deferred) {
      final ny = m.month == 12 ? m.year + 1 : m.year;
      final nm = m.month == 12 ? 1 : m.month + 1;
      final next = await ensureMonth(ny, nm);
      // Übernommene Posten sind am ersten Tag des Folgemonats-Zeitraums fällig
      final st = await settings();
      final dueNext = next.period(st.periodStartDay).from;
      await _write((d) async {
        await d.update('entries', {'deferred': 1, 'paid': 0}, where: 'id = ?', whereArgs: [e.id]);
        final exists = await d.query('entries', where: 'origin_id = ?', whereArgs: [e.id]);
        if (exists.isEmpty) {
          await d.insert('entries', {
            ...Entry(id: '', monthId: next.id, section: e.section, name: e.name, amount: e.amount, paid: false,
                dueDate: dueNext, sortOrder: 1000 + e.sortOrder, originId: e.id, originLabel: m.label).toInsert(),
            'id': newId(), 'created_at': _now(),
          });
        }
      });
    } else {
      await _write((d) async {
        await d.update('entries', {'deferred': 0}, where: 'id = ?', whereArgs: [e.id]);
        await d.delete('entries', where: 'origin_id = ? and paid = 0', whereArgs: [e.id]);
      });
    }
  }

  // ---------- Budgets ----------
  Future<Budget> addBudget(Budget b) async {
    final id = newId();
    await _write((d) => d.insert('budgets', {...b.toInsert(), 'id': id}));
    return Budget(id: id, monthId: b.monthId, name: b.name, dateFrom: b.dateFrom, dateTo: b.dateTo, budget: b.budget, spent: b.spent, sortOrder: b.sortOrder);
  }
  Future<void> updateBudget(Budget b) => _write((d) => d.update('budgets', b.toInsert(), where: 'id = ?', whereArgs: [b.id]));
  Future<void> deleteBudget(String id) => _write((d) => d.delete('budgets', where: 'id = ?', whereArgs: [id]));

  // ---------- Sparen (pro Monat) ----------
  Future<void> addCig(CigSaving c) => _write((d) => d.insert('cigarette_savings', {...c.toInsert(), 'id': newId()}));
  Future<void> updateCig(CigSaving c) => _write((d) => d.update('cigarette_savings', c.toInsert(), where: 'id = ?', whereArgs: [c.id]));
  Future<void> deleteCig(String id) => _write((d) => d.delete('cigarette_savings', where: 'id = ?', whereArgs: [id]));

  // ---------- Sparkonto ----------
  Future<List<SavingsEntry>> savings() async =>
      (await db.query('savings_account', orderBy: 'entry_date, sort_order')).map(SavingsEntry.fromMap).toList();
  Future<void> addSaving(SavingsEntry s) => _write((d) => d.insert('savings_account', {...s.toInsert(), 'id': newId()}));
  Future<void> updateSaving(SavingsEntry s) => _write((d) => d.update('savings_account', s.toInsert(), where: 'id = ?', whereArgs: [s.id]));
  Future<void> deleteSaving(String id) => _write((d) => d.delete('savings_account', where: 'id = ?', whereArgs: [id]));

  // ---------- Verliehen ----------
  Future<List<Person>> persons() async {
    final rows = await db.rawQuery('''
      select p.id, p.name, coalesce(sum(l.amount), 0) as balance, count(l.id) as cnt
      from persons p left join loans l on l.person_id = p.id group by p.id order by p.name collate nocase''');
    return rows.map((r) => Person(id: r['id'] as String, name: r['name'] as String,
        balance: (r['balance'] as num).toDouble(), count: (r['cnt'] as num).toInt())).toList();
  }
  Future<Person> addPerson(String name) async {
    final id = newId();
    await _write((d) => d.insert('persons', {'id': id, 'name': name, 'created_at': _now()}));
    return Person(id: id, name: name);
  }
  Future<void> renamePerson(String id, String name) => _write((d) => d.update('persons', {'name': name}, where: 'id = ?', whereArgs: [id]));
  Future<void> deletePerson(String id) => _write((d) => d.delete('persons', where: 'id = ?', whereArgs: [id]));

  Future<List<Loan>> loans(String personId) async =>
      (await db.query('loans', where: 'person_id = ?', whereArgs: [personId], orderBy: 'entry_date, created_at')).map(Loan.fromMap).toList();
  Future<void> addLoan(Loan l) => _write((d) => d.insert('loans', {...l.toInsert(), 'id': newId(), 'created_at': _now()}));
  Future<void> updateLoan(Loan l) => _write((d) => d.update('loans', l.toInsert(), where: 'id = ?', whereArgs: [l.id]));
  Future<void> deleteLoan(String id) => _write((d) => d.delete('loans', where: 'id = ?', whereArgs: [id]));
  Future<void> clearLoans(String personId) => _write((d) => d.delete('loans', where: 'person_id = ?', whereArgs: [personId]));
}

class DbSummary {
  final int months, entries, persons;
  final DateTime? lastChange;
  DbSummary({required this.months, required this.entries, required this.persons, this.lastChange});
}

class DbConflict {
  final String incomingPath;
  final DbSummary local;
  final DbSummary remote;
  DbConflict(this.incomingPath, this.local, this.remote);
}

class SyncResult {
  final int added, updated, removed;
  const SyncResult({this.added = 0, this.updated = 0, this.removed = 0});
  SyncResult operator +(SyncResult o) => SyncResult(added: added + o.added, updated: updated + o.updated, removed: removed + o.removed);
  bool get isEmpty => added == 0 && updated == 0 && removed == 0;
  String get text {
    if (isEmpty) return 'Alles aktuell – nichts zu tun.';
    final parts = <String>[];
    if (added > 0) parts.add('$added ergänzt');
    if (updated > 0) parts.add('$updated angepasst');
    if (removed > 0) parts.add('$removed entfernt');
    return parts.join(', ');
  }
}

final repo = Repo();
