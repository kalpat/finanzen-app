import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Wo die Datenbank-Datei liegt.
///  - Linux: direkter Pfad (z.B. ~/Google Drive/Finanzen/Finanzen.db)
///  - Android: Dokument-URI aus dem System-Dateidialog (Google Drive, OneDrive, SD-Karte …).
///    SQLite kann nicht direkt auf eine URI schreiben, deshalb wird die Datei in den
///    App-Speicher kopiert und nach jeder Änderung zurückgeschrieben.
class DbLocation {
  final String uri;        // Linux: Dateipfad, Android: content://-URI
  final String displayName;
  const DbLocation(this.uri, this.displayName);

  static const _kUri = 'db_uri';
  static const _kName = 'db_name';

  static Future<DbLocation?> loadLast() async {
    final prefs = await SharedPreferences.getInstance();
    final uri = prefs.getString(_kUri);
    if (uri == null || uri.isEmpty) return null;
    return DbLocation(uri, prefs.getString(_kName) ?? p.basename(uri));
  }

  Future<void> saveAsLast() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUri, uri);
    await prefs.setString(_kName, displayName);
  }

  static Future<void> clearLast() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kUri);
    await prefs.remove(_kName);
  }
}

const _defaultName = 'Finanzen.db';
const _typeGroup = XTypeGroup(label: 'Finanzen-Datenbank', extensions: ['db', 'sqlite']);
const _saf = MethodChannel('io.github.kalpat.finanzen/saf');

bool get isAndroid => !kIsWeb && Platform.isAndroid;

/// Dialog: vorhandene Datei öffnen. null = abgebrochen.
Future<DbLocation?> pickExisting() async {
  if (isAndroid) {
    final r = await _saf.invokeMapMethod<String, dynamic>('openDocument');
    if (r == null) return null;
    return DbLocation(r['uri'] as String, r['name'] as String);
  }
  final f = await openFile(acceptedTypeGroups: [_typeGroup]);
  if (f == null) return null;
  return DbLocation(f.path, p.basename(f.path));
}

/// Dialog: neue Datei anlegen (Ort + Name wählen). null = abgebrochen.
Future<DbLocation?> pickNew() async {
  if (isAndroid) {
    final r = await _saf.invokeMapMethod<String, dynamic>('createDocument', {'name': _defaultName});
    if (r == null) return null;
    return DbLocation(r['uri'] as String, r['name'] as String);
  }
  final loc = await getSaveLocation(acceptedTypeGroups: [_typeGroup], suggestedName: _defaultName);
  if (loc == null) return null;
  var path = loc.path;
  if (!path.toLowerCase().endsWith('.db') && !path.toLowerCase().endsWith('.sqlite')) path = '$path.db';
  return DbLocation(path, p.basename(path));
}

/// Lokaler Pfad, auf dem SQLite arbeitet – immer eine Arbeitskopie im App-Speicher.
/// Die eigentliche Datei (Google Drive, OneDrive, rclone-Mount, Netzlaufwerk …) wird nur
/// komplett gelesen/geschrieben: SQLite-Sperren über Netz-/FUSE-Dateisysteme hängen sonst.
/// Nur für Tests: Verzeichnis der Arbeitskopien überschreiben (kein Platform-Channel nötig).
String? workingDirOverride;

Future<String> localWorkingPath(DbLocation loc) async {
  final dir = workingDirOverride ?? (await getApplicationSupportDirectory()).path;
  return p.join(dir, 'work_${loc.uri.hashCode.toRadixString(16)}.db');
}

/// Kennung eines Dateizustands: (Größe, MD5). Inhaltsbasiert, damit ein fremder Upload sicher
/// von unserem eigenen unterscheidbar ist – Zeitstempel reichen dafür nicht (gleichzeitige Uploads).
typedef RemoteStamp = (int, String);

/// Kennung einer lokalen Datei (z.B. der Arbeitskopie, die wir gerade hochgeladen haben)
Future<RemoteStamp> localStamp(String path) async {
  final bytes = await File(path).readAsBytes();
  return (bytes.length, md5.convert(bytes).toString());
}

/// Desktop: Zugriffe auf die Remote-Datei laufen in kurzlebigen Hilfsprozessen (stat/cp/mv).
/// Ein hängender Zugriff auf ein Netz-/FUSE-Laufwerk blockiert so weder die Oberfläche noch
/// das Beenden der App – ein Kindprozess läuft einfach zu Ende, auch wenn die App schon weg ist.
Future<ProcessResult?> _run(List<String> cmd, {Duration timeout = const Duration(seconds: 20)}) async {
  try {
    // Process.run sammelt stdout/stderr vollständig; bei Timeout läuft der Prozess im Hintergrund weiter
    return await Process.run(cmd.first, cmd.sublist(1), environment: const {'LC_ALL': 'C'}).timeout(timeout);
  } on TimeoutException {
    return null;
  }
}

Future<RemoteStamp?> remoteStamp(DbLocation loc) async {
  if (isAndroid) {
    final r = await _saf.invokeMapMethod<String, dynamic>('stat', {'uri': loc.uri});
    if (r == null) return null;
    final size = (r['size'] as num?)?.toInt() ?? 0;
    return (size, (r['md5'] as String?) ?? '');
  }
  // MISSING = existiert nicht (in Ordnung, z.B. neue Datei). Hängt/Fehler = null (nicht feststellbar).
  final r = await _run(['sh', '-c', 'if [ -e "\$1" ]; then stat -c %s "\$1"; md5sum "\$1" | cut -c1-32; else echo MISSING; fi', 'stat', loc.uri],
      timeout: const Duration(seconds: 20));
  if (r == null || r.exitCode != 0) return null;
  final out = (r.stdout as String).trim();
  if (out == 'MISSING') return (0, '');
  final parts = out.split('\n');
  if (parts.length != 2) return null;
  return (int.tryParse(parts[0].trim()) ?? 0, parts[1].trim());
}

/// Inhalt der Remote-Datei nach [targetPath] holen.
/// false = Datei ist leer (frisch angelegt). Nicht erreichbar/lesbar => Exception, NIE "leer":
/// aus einem Lesefehler darf keine neue, leere Datenbank entstehen, die dann alles überschreibt.
Future<bool> pullFromLocation(DbLocation loc, String targetPath) async {
  if (isAndroid) {
    final st = await remoteStamp(loc);
    final bytes = await _saf.invokeMethod<Uint8List>('readBytes', {'uri': loc.uri});
    if (bytes == null) throw FileSystemException('Datei nicht lesbar', loc.uri);
    if (bytes.isEmpty) {
      if (st != null && st.$1 > 0) throw FileSystemException('Datei wurde leer gelesen, ist aber ${st.$1} Bytes groß – bitte erneut versuchen', loc.uri);
      return false;
    }
    await File('$targetPath.tmp').writeAsBytes(bytes, flush: true);
    await File('$targetPath.tmp').rename(targetPath);
    return true;
  }
  final st = await remoteStamp(loc);
  if (st == null) throw FileSystemException('Datei nicht erreichbar (Netzlaufwerk antwortet nicht?)', loc.uri);
  if (st.$1 == 0) return false;
  final r = await _run(['cp', '-f', loc.uri, '$targetPath.tmp'], timeout: const Duration(minutes: 2));
  if (r == null) throw TimeoutException('Lesen von „${loc.displayName}“ dauert zu lange (Netzlaufwerk?)');
  if (r.exitCode != 0) throw FileSystemException('Lesen fehlgeschlagen: ${r.stderr}', loc.uri);
  final got = await File('$targetPath.tmp').length();
  if (got == 0) throw FileSystemException('Datei wurde leer gelesen, ist aber ${st.$1} Bytes groß', loc.uri);
  await File('$targetPath.tmp').rename(targetPath);
  return true;
}

/// Existiert die Remote-Datei mit Inhalt? (null = nicht feststellbar)
Future<bool?> remoteHasContent(DbLocation loc) async {
  final st = await remoteStamp(loc);
  if (st == null) return null;
  return st.$1 > 0;
}

/// Arbeitskopie zurück in die Remote-Datei schreiben.
/// [detached]: nicht auf das Ergebnis warten (beim Beenden der App).
Future<void> pushToLocation(DbLocation loc, String workingPath, {bool detached = false}) async {
  if (isAndroid) {
    final bytes = await File(workingPath).readAsBytes();
    await _saf.invokeMethod('writeBytes', {'uri': loc.uri, 'bytes': bytes});
    return;
  }
  // Schnappschuss der Arbeitskopie, damit SQLite währenddessen weiterschreiben darf
  final snap = '$workingPath.push';
  await File(workingPath).copy(snap);
  // erst Nachbardatei schreiben, dann umbenennen: kein halb geschriebener Zustand für andere Leser.
  // Danach Sicherung in <Ordner>/Backups/<name>_<Zeit>.db, höchstens alle 30 Minuten, die letzten 10 bleiben.
  final script = r"""
set -e
src="$1"; dst="$2"
cp -f "$src" "$dst.tmp" && (mv -f "$dst.tmp" "$dst" || cp -f "$dst.tmp" "$dst"); rm -f "$dst.tmp"
dir=$(dirname "$dst"); base=$(basename "$dst" .db); bdir="$dir/Backups"
if mkdir -p "$bdir" 2>/dev/null; then
  newest=$(ls -t "$bdir"/"$base"_*.db 2>/dev/null | head -1)
  if [ -z "$newest" ] || [ $(( $(date +%s) - $(stat -c %Y "$newest" 2>/dev/null || echo 0) )) -ge 1800 ]; then
    cp -f "$src" "$bdir/${base}_$(date +%Y-%m-%d_%H-%M).db" || true
    ls -t "$bdir"/"$base"_*.db 2>/dev/null | tail -n +11 | xargs -r rm -f
  fi
fi
rm -f "$src"
""";
  if (detached) {
    await Process.start('sh', ['-c', script, 'push', snap, loc.uri], mode: ProcessStartMode.detached);
    return;
  }
  final r = await _run(['sh', '-c', script, 'push', snap, loc.uri], timeout: const Duration(minutes: 2));
  if (r == null) return; // läuft im Hintergrund weiter; Stempel wird beim nächsten Poll nachgezogen
  if (r.exitCode != 0) throw FileSystemException('Schreiben fehlgeschlagen: ${r.stderr}', loc.uri);
}


/// Lokale Sicherungen der Arbeitskopie im App-Speicher: vor jedem Upload, höchstens alle
/// 10 Minuten, die letzten 20 bleiben. Schutz gegen Fehlbedienung und kaputte Cloud-Dateien.
class Backup {
  final File file;
  final DateTime time;
  final int size;
  final bool remote;
  Backup(this.file, this.time, this.size, {this.remote = false});
}

Future<Directory> _backupDir() async {
  final dir = Directory(p.join(workingDirOverride ?? (await getApplicationSupportDirectory()).path, 'backups'));
  await dir.create(recursive: true);
  return dir;
}

String _backupBase(DbLocation loc) => loc.displayName.replaceAll(RegExp(r'\.(db|sqlite)$', caseSensitive: false), '');

Future<void> writeLocalBackup(DbLocation loc, String workingPath, {bool force = false, int keep = 20}) async {
  final dir = await _backupDir();
  final base = _backupBase(loc);
  final existing = await listLocalBackups(loc);
  if (!force && existing.isNotEmpty && DateTime.now().difference(existing.first.time).inMinutes < 10) return;
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final name = '${base}_${now.year}-${two(now.month)}-${two(now.day)}_${two(now.hour)}-${two(now.minute)}-${two(now.second)}.db';
  await File(workingPath).copy(p.join(dir.path, name));
  final all = await listLocalBackups(loc);
  for (final b in all.skip(keep)) { try { await b.file.delete(); } catch (_) {} }
}

Future<List<Backup>> listLocalBackups(DbLocation loc) async {
  final dir = await _backupDir();
  final base = _backupBase(loc);
  final out = <Backup>[];
  await for (final e in dir.list()) {
    if (e is File && p.basename(e.path).startsWith('${base}_') && e.path.endsWith('.db')) {
      final st = await e.stat();
      out.add(Backup(e, st.modified, st.size));
    }
  }
  out.sort((a, b) => b.time.compareTo(a.time));
  return out;
}

/// Linux: Sicherungen im Ordner "Backups" neben der Cloud-Datei
Future<List<Backup>> listRemoteBackups(DbLocation loc) async {
  if (isAndroid) return [];
  final dir = Directory(p.join(p.dirname(loc.uri), 'Backups'));
  final base = _backupBase(loc);
  final r = await _run(['sh', '-c', r'ls -t "$1"/"$2"_*.db 2>/dev/null | while read f; do printf "%s\t%s\t%s\n" "$(stat -c %Y "$f")" "$(stat -c %s "$f")" "$f"; done', 'ls', dir.path, base],
      timeout: const Duration(seconds: 15));
  if (r == null || r.exitCode != 0) return [];
  final out = <Backup>[];
  for (final line in (r.stdout as String).split('\n')) {
    final parts = line.split('\t');
    if (parts.length != 3) continue;
    out.add(Backup(File(parts[2]), DateTime.fromMillisecondsSinceEpoch((int.tryParse(parts[0]) ?? 0) * 1000), int.tryParse(parts[1]) ?? 0, remote: true));
  }
  return out;
}

/// Sicherung (lokal oder remote) nach [targetPath] kopieren
Future<void> copyBackupTo(Backup b, String targetPath) async {
  if (b.remote) {
    final r = await _run(['cp', '-f', b.file.path, '$targetPath.tmp'], timeout: const Duration(minutes: 2));
    if (r == null || r.exitCode != 0) throw FileSystemException('Sicherung nicht lesbar', b.file.path);
    await File('$targetPath.tmp').rename(targetPath);
  } else {
    await b.file.copy(targetPath);
  }
}
