import 'package:flutter/material.dart';
import '../repo.dart';
import '../storage.dart';
import '../widgets/common.dart';

/// Erster Start / Datenbank wechseln: Datei neu anlegen oder vorhandene öffnen.
class StartScreen extends StatefulWidget {
  final VoidCallback onOpened;
  final String? error;
  const StartScreen({super.key, required this.onOpened, this.error});
  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  bool _busy = false;
  String? _error;

  @override
  void initState() { super.initState(); _error = widget.error; }

  Future<void> _open(Future<DbLocation?> Function() pick, {bool createNew = false}) async {
    setState(() { _busy = true; _error = null; });
    try {
      final loc = await pick();
      if (loc == null) return;
      if (createNew && (await remoteHasContent(loc) ?? false) && mounted) {
        final ok = await confirm(context, 'Datei ist nicht leer',
            '„${loc.displayName}“ enthält bereits Daten. Vorhandene Datenbank öffnen statt neu anlegen?', ok: 'Öffnen');
        if (!ok) return;
        createNew = false;
      }
      await repo.open(loc, createNew: createNew);
      widget.onOpened();
    } catch (e) {
      setState(() => _error = 'Konnte Datei nicht öffnen: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Finanzen')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ListView(shrinkWrap: true, children: [
                const Icon(Icons.account_balance_wallet, size: 72),
                const SizedBox(height: 16),
                const Text('Deine Finanzen liegen in einer einzelnen Datenbank-Datei. Lege sie dort ab, wo du sie '
                    'von allen Geräten erreichst, z.B. in deinem Google-Drive- oder OneDrive-Ordner.',
                    textAlign: TextAlign.center),
                const SizedBox(height: 32),
                FilledButton.icon(
                  onPressed: _busy ? null : () => _open(pickNew, createNew: true),
                  icon: const Icon(Icons.add), label: const Text('Neue Datenbank anlegen')),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _open(pickExisting),
                  icon: const Icon(Icons.folder_open), label: const Text('Vorhandene Datenbank öffnen')),
                if (_error != null) Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error), textAlign: TextAlign.center)),
                if (_busy) const Padding(padding: EdgeInsets.only(top: 20), child: Center(child: CircularProgressIndicator())),
                const SizedBox(height: 24),
                Text(isAndroid
                    ? 'Tipp: Im Dateidialog links das Menü öffnen und Google Drive / OneDrive auswählen.'
                    : 'Tipp: Datei z.B. unter ~/Google Drive/Finanzen/Finanzen.db ablegen.',
                    style: Theme.of(context).textTheme.bodySmall, textAlign: TextAlign.center),
              ]),
            ),
          ),
        ),
      );
}

/// Kleiner Helfer für den Snack bei Fehlern außerhalb des StartScreens
void showOpenError(BuildContext ctx, Object e) => snack(ctx, 'Fehler: $e');
