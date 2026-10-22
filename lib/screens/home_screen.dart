import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../repo.dart';
import '../storage.dart';
import '../widgets/common.dart';
import '../widgets/update_dialog.dart';
import 'month_screen.dart';
import 'persons_screen.dart';
import 'savings_screen.dart';
import 'settings_screen.dart';

/// Rahmen: Navigation (unten auf dem Handy, links auf dem Desktop) + Refresh bei Dateiänderungen.
class HomeScreen extends StatefulWidget {
  final Future<void> Function() onSwitchDb;
  const HomeScreen({super.key, required this.onSwitchDb});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _index = 0;
  StreamSubscription<void>? _sub;
  StreamSubscription<String>? _errSub;
  StreamSubscription<DbConflict>? _conflictSub;
  Timer? _updateTimer;
  /// Wird hochgezählt, wenn sich die Datenbank ändert -> Screens laden neu
  int _version = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = repo.changes.stream.listen((_) { if (mounted) setState(() => _version++); });
    _errSub = repo.errors.stream.listen((msg) { if (mounted) snack(context, msg); });
    _conflictSub = repo.conflicts.stream.listen((c) { if (mounted) _showConflict(c); });
    // Nach Updates schauen (beim Start und danach alle 6 Stunden)
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) autoCheckForUpdate(context); });
    _updateTimer = Timer.periodic(const Duration(hours: 6), (_) { if (mounted) autoCheckForUpdate(context); });
    if (repo.conflict != null) WidgetsBinding.instance.addPostFrameCallback((_) => _showConflict(repo.conflict!));
  }

  /// Cloud-Datei ist eine andere Datenbank als die lokale Kopie: Nutzer entscheidet.
  Future<void> _showConflict(DbConflict c) async {
    String desc(DbSummary s) => '${s.months} Monate, ${s.entries} Einträge, ${s.persons} Personen'
        '${s.lastChange != null ? ', letzte Änderung ${DateFormat('dd.MM. HH:mm', 'de_DE').format(s.lastChange!)}' : ''}';
    final choice = await showDialog<String>(context: context, barrierDismissible: false, builder: (ctx) => AlertDialog(
      title: const Text('Welche Datenbank soll gelten?'),
      content: Text('Die Datei in der Cloud ist eine andere Datenbank als die Kopie auf diesem Gerät '
          '(z.B. nach einer Wiederherstellung oder weil eine neue Datei angelegt wurde). '
          'Sie werden nicht automatisch vermischt.\n\n'
          'Cloud: ${desc(c.remote)}\n'
          'Dieses Gerät: ${desc(c.local)}\n\n'
          'Der nicht gewählte Stand wird vorher lokal gesichert (Menü → Sicherungen).'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 'local'), child: const Text('Meinen Stand hochladen')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'remote'), child: const Text('Cloud-Stand übernehmen')),
      ],
    ));
    if (choice == 'remote') await guard(context, repo.resolveTakeRemote);
    if (choice == 'local') await guard(context, repo.resolveKeepLocal);
    if (mounted) setState(() => _version++);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _errSub?.cancel();
    _conflictSub?.cancel();
    _updateTimer?.cancel();
    super.dispose();
  }

  /// App verlässt den Vordergrund: ausstehende Änderungen sofort in die Cloud-Datei schreiben.
  /// Zurück im Vordergrund: Cloud-Datei auf Änderungen vom anderen Gerät prüfen.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached || state == AppLifecycleState.hidden) {
      repo.suspend();
    }
    if (state == AppLifecycleState.resumed) repo.resume();
  }

  Future<void> _reload() async {
    await guard(context, repo.reload);
    if (mounted) setState(() => _version++);
  }

  List<PopupMenuEntry<String>> _menuItems() => [
        PopupMenuItem(value: 'file', enabled: false, child: Text(repo.location?.displayName ?? '')),
        const PopupMenuItem(value: 'reload', child: Text('Neu laden')),
        const PopupMenuItem(value: 'backups', child: Text('Sicherungen…')),
        const PopupMenuItem(value: 'switch', child: Text('Andere Datenbank öffnen')),
        const PopupMenuItem(value: 'update', child: Text('Nach Updates suchen')),
      ];

  void _onMenu(String v) {
    if (v == 'reload') _reload();
    if (v == 'backups') _showBackups();
    if (v == 'switch') widget.onSwitchDb();
    if (v == 'update') manualCheckForUpdate(context);
  }

  Future<void> _showBackups() async {
    final list = await guard(context, repo.backups);
    if (list == null || !mounted) return;
    final chosen = await showDialog<Backup>(context: context, builder: (c) => AlertDialog(
      title: const Text('Sicherungen'),
      content: SizedBox(
        width: 420,
        child: list.isEmpty
            ? const Text('Noch keine Sicherungen vorhanden. Sie entstehen automatisch beim Speichern.')
            : ListView(shrinkWrap: true, children: [
                for (final b in list) ListTile(
                  dense: true,
                  leading: Icon(b.remote ? Icons.cloud_outlined : Icons.phone_android),
                  title: Text(DateFormat('dd.MM.yyyy HH:mm', 'de_DE').format(b.time)),
                  subtitle: Text('${(b.size / 1024).round()} KB · ${b.remote ? 'Ordner „Backups“ neben der Datei' : 'lokal auf diesem Gerät'}'),
                  onTap: () => Navigator.pop(c, b),
                ),
              ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Schließen'))],
    ));
    if (chosen == null || !mounted) return;
    final ok = await confirm(context, 'Sicherung wiederherstellen?',
        'Der Stand vom ${DateFormat('dd.MM.yyyy HH:mm', 'de_DE').format(chosen.time)} ersetzt die aktuelle Datenbank '
        'auf allen Geräten. Der jetzige Stand wird vorher lokal gesichert.', ok: 'Wiederherstellen');
    if (!ok) return;
    await guard(context, () => repo.restoreBackup(chosen));
    if (mounted) { snack(context, 'Sicherung wiederhergestellt.'); setState(() => _version++); }
  }

  Widget _menu() => PopupMenuButton<String>(onSelected: _onMenu, itemBuilder: (_) => _menuItems());

  static const _dest = [
    (Icons.calendar_month, 'Monat'),
    (Icons.savings, 'Sparkonto'),
    (Icons.people, 'Verliehen'),
    (Icons.event_repeat, 'Vorlagen'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final menu = _menu();
    final body = IndexedStack(index: _index, children: [
      MonthScreen(version: _version, extraItems: wide ? const [] : _menuItems(), onExtra: wide ? null : _onMenu),
      SavingsScreen(version: _version),
      PersonsScreen(version: _version),
      SettingsScreen(version: _version),
    ]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _index,
            onDestinationSelected: (i) => setState(() => _index = i),
            labelType: NavigationRailLabelType.all,
            leading: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Icon(Icons.account_balance_wallet, size: 32)),
            trailing: Expanded(child: Align(alignment: Alignment.bottomCenter, child: Padding(padding: const EdgeInsets.only(bottom: 12), child: menu))),
            destinations: [for (final d in _dest) NavigationRailDestination(icon: Icon(d.$1), label: Text(d.$2))],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      appBar: _index == 0 ? null : AppBar(title: Text(_dest[_index].$2), actions: [menu]),
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [for (final d in _dest) NavigationDestination(icon: Icon(d.$1), label: d.$2)],
      ),
    );
  }
}
