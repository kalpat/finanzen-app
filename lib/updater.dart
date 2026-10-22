import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Öffentliches Repository mit den fertigen Paketen (GitHub Releases)
const updateRepo = 'kalpat/finanzen-app';
const _channel = MethodChannel('io.github.kalpat.finanzen/update');

class UpdateInfo {
  final String version;
  final String notes;
  final String assetName;
  final Uri downloadUrl;
  final int size;
  UpdateInfo(this.version, this.notes, this.assetName, this.downloadUrl, this.size);
}

/// "1.10.2" -> [1, 10, 2]; vergleicht numerisch
int compareVersions(String a, String b) {
  List<int> parse(String v) => v.replaceFirst(RegExp(r'^v'), '').split(RegExp(r'[.+-]')).take(3).map((p) => int.tryParse(p) ?? 0).toList();
  final x = parse(a), y = parse(b);
  for (var i = 0; i < 3; i++) {
    final c = (i < x.length ? x[i] : 0).compareTo(i < y.length ? y[i] : 0);
    if (c != 0) return c;
  }
  return 0;
}

Future<String> currentVersion() async => (await PackageInfo.fromPlatform()).version;

bool get updatesSupported => Platform.isLinux || Platform.isAndroid;

/// Neueste Version auf GitHub abfragen. null = keine neuere Version (oder kein passendes Paket).
Future<UpdateInfo?> checkForUpdate() async {
  if (!updatesSupported) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest'));
    req.headers.set('Accept', 'application/vnd.github+json');
    req.headers.set('User-Agent', 'finanzen-app');
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return null;
    final json = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
    final tag = (json['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^v'), '');
    if (tag.isEmpty || compareVersions(tag, await currentVersion()) <= 0) return null;
    final want = Platform.isAndroid ? '.apk' : '_amd64.deb';
    for (final a in (json['assets'] as List? ?? const [])) {
      final name = a['name'] as String? ?? '';
      if (name.endsWith(want)) {
        return UpdateInfo(tag, json['body'] as String? ?? '', name, Uri.parse(a['browser_download_url'] as String), (a['size'] as num?)?.toInt() ?? 0);
      }
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Automatische Prüfung höchstens alle [interval]
Future<UpdateInfo?> checkForUpdateThrottled({Duration interval = const Duration(hours: 6)}) async {
  final prefs = await SharedPreferences.getInstance();
  final last = DateTime.fromMillisecondsSinceEpoch(prefs.getInt('update_last_check') ?? 0);
  if (DateTime.now().difference(last) < interval) return null;
  await prefs.setInt('update_last_check', DateTime.now().millisecondsSinceEpoch);
  final info = await checkForUpdate();
  if (info != null && prefs.getString('update_skip') == info.version) return null;
  return info;
}

Future<void> skipVersion(String v) async => (await SharedPreferences.getInstance()).setString('update_skip', v);

/// Paket herunterladen; [progress] 0..1
Future<File> downloadUpdate(UpdateInfo info, {void Function(double)? progress}) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}/finanzen-update');
  await dir.create(recursive: true);
  final file = File('${dir.path}/${info.assetName}');
  final client = HttpClient();
  try {
    final req = await client.getUrl(info.downloadUrl);
    req.headers.set('User-Agent', 'finanzen-app');
    final res = await req.close();
    if (res.statusCode != 200) throw HttpException('Download fehlgeschlagen (${res.statusCode})');
    final total = res.contentLength > 0 ? res.contentLength : info.size;
    final sink = file.openWrite();
    var got = 0;
    await for (final chunk in res) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) progress?.call(got / total);
    }
    await sink.close();
    if (info.size > 0 && await file.length() != info.size) throw const FileSystemException('Download unvollständig');
    return file;
  } finally {
    client.close(force: true);
  }
}

/// Installation starten.
/// Linux: pkexec apt install (Passwort-Dialog), danach Neustart der App.
/// Android: System-Installer (ein Tipp auf „Installieren“; beim ersten Mal Erlaubnis für Finanzen).
Future<void> installUpdate(File file) async {
  if (Platform.isAndroid) {
    await _channel.invokeMethod('installApk', {'path': file.path});
    return;
  }
  final r = await Process.run('pkexec', ['apt', 'install', '-y', '--allow-downgrades', file.path]);
  if (r.exitCode != 0) {
    throw ProcessException('pkexec', ['apt', 'install'], (r.stderr as String).trim().isEmpty ? 'Installation abgebrochen' : (r.stderr as String).trim(), r.exitCode);
  }
}

/// Linux: neu installierte Version starten und diese beenden
Future<void> restartApp() async {
  if (!Platform.isLinux) return;
  await Process.start('/opt/finanzen/finanzen', const [], mode: ProcessStartMode.detached);
  exit(0);
}
