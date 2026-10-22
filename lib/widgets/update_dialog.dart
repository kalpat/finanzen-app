import 'dart:io';
import 'package:flutter/material.dart';
import '../repo.dart';
import '../updater.dart';
import 'common.dart';

/// Automatische Prüfung (beim Start, höchstens alle 6 h)
Future<void> autoCheckForUpdate(BuildContext context) async {
  final info = await checkForUpdateThrottled();
  if (info != null && context.mounted) await offerUpdate(context, info);
}

/// Manuelle Prüfung über das Menü
Future<void> manualCheckForUpdate(BuildContext context) async {
  if (!updatesSupported) { snack(context, 'Updates gibt es nur für Linux und Android.'); return; }
  final current = await currentVersion();
  final info = await checkForUpdate();
  if (!context.mounted) return;
  if (info == null) { snack(context, 'Finanzen $current ist aktuell.'); return; }
  await offerUpdate(context, info);
}

Future<void> offerUpdate(BuildContext context, UpdateInfo info) async {
  final current = await currentVersion();
  if (!context.mounted) return;
  final choice = await showDialog<String>(context: context, builder: (c) => AlertDialog(
    title: Text('Update auf ${info.version}'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Installiert ist $current. Die neue Version wird heruntergeladen und installiert.'),
      if (info.notes.trim().isNotEmpty) ...[const SizedBox(height: 12), Text(info.notes.trim(), style: Theme.of(c).textTheme.bodySmall)],
      const SizedBox(height: 12),
      Text(Platform.isAndroid
          ? 'Android fragt anschließend „Installieren?“ – beim ersten Mal muss Finanzen das Installieren erlaubt werden.'
          : 'Zum Installieren wird nach deinem Passwort gefragt. Danach startet Finanzen neu.',
          style: Theme.of(c).textTheme.bodySmall),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(c, 'skip'), child: const Text('Diese Version überspringen')),
      TextButton(onPressed: () => Navigator.pop(c), child: const Text('Später')),
      FilledButton(onPressed: () => Navigator.pop(c, 'go'), child: const Text('Jetzt aktualisieren')),
    ],
  ));
  if (choice == 'skip') { await skipVersion(info.version); return; }
  if (choice != 'go' || !context.mounted) return;

  final progress = ValueNotifier<double?>(null);
  final status = ValueNotifier<String>('Wird heruntergeladen…');
  showDialog(context: context, barrierDismissible: false, builder: (c) => AlertDialog(
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      ValueListenableBuilder(valueListenable: status, builder: (_, s, _) => Text(s)),
      const SizedBox(height: 16),
      ValueListenableBuilder(valueListenable: progress, builder: (_, p, _) => LinearProgressIndicator(value: p)),
    ]),
  ));
  try {
    final file = await downloadUpdate(info, progress: (p) => progress.value = p);
    status.value = 'Wird installiert…';
    progress.value = null;
    await repo.flush(); // Daten sichern, bevor die App ersetzt wird
    await installUpdate(file);
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    if (Platform.isLinux && context.mounted) {
      await showDialog(context: context, barrierDismissible: false, builder: (c) => AlertDialog(
        title: const Text('Update installiert'),
        content: Text('Finanzen ${info.version} ist installiert und startet jetzt neu.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Neu starten'))],
      ));
      await repo.suspend();
      await restartApp();
    }
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      snack(context, 'Update nicht möglich: ${e is ProcessException ? e.message : e}');
    }
  }
}
