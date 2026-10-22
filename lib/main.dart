import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'repo.dart';
import 'screens/home_screen.dart';
import 'screens/start_screen.dart';
import 'storage.dart';

/// Linux: Einstellungen/Arbeitskopien einer früheren App-Kennung übernehmen (Ordner
/// „<irgendwas>.finanzen“ mit gespeicherter Datenbank-Auswahl), falls der aktuelle leer ist.
Future<void> _migrateOldAppDir() async {
  if (!Platform.isLinux) return;
  final home = Platform.environment['HOME'];
  if (home == null) return;
  final dataHome = Directory(Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share');
  final newDir = await getApplicationSupportDirectory();
  if (newDir.existsSync() && newDir.listSync().isNotEmpty) return;
  try {
    for (final d in dataHome.listSync().whereType<Directory>()) {
      if (d.path == newDir.path || !d.path.endsWith('.finanzen')) continue;
      if (!File('${d.path}/shared_preferences.json').existsSync()) continue;
      if (newDir.existsSync()) newDir.deleteSync();
      d.renameSync(newDir.path);
      return;
    }
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _migrateOldAppDir();
  await initializeDateFormatting('de_DE');
  Repo.initPlatform();
  String? openError;
  final last = await DbLocation.loadLast();
  if (last != null) {
    try {
      await repo.open(last);
    } catch (e) {
      openError = 'Zuletzt benutzte Datei „${last.displayName}“ konnte nicht geöffnet werden: $e';
    }
  }
  runApp(FinanzenApp(openError: openError));
}

class FinanzenApp extends StatefulWidget {
  final String? openError;
  const FinanzenApp({super.key, this.openError});
  @override
  State<FinanzenApp> createState() => _FinanzenAppState();
}

class _FinanzenAppState extends State<FinanzenApp> {
  int _gen = 0;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF00695C);
    return MaterialApp(
      title: 'Finanzen',
      debugShowCheckedModeBanner: false,
      locale: const Locale('de', 'DE'),
      supportedLocales: const [Locale('de', 'DE'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true, brightness: Brightness.light,
          inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true)),
      darkTheme: ThemeData(colorSchemeSeed: seed, useMaterial3: true, brightness: Brightness.dark,
          inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true)),
      home: repo.isOpen
          ? HomeScreen(key: ValueKey(_gen), onSwitchDb: () async { await repo.close(); setState(() => _gen++); })
          : StartScreen(error: widget.openError, onOpened: () => setState(() => _gen++)),
    );
  }
}
