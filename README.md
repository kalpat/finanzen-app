# Finanzen

Persönliche Finanzplanung als App für **Linux (.deb)** und **Android (APK)** – Ersatz für die
Excel-Tabelle `Finanzen_<Jahr>.xlsx`.

Die Daten liegen in **einer einzelnen Datenbank-Datei** (SQLite), wie bei KeePass: Du legst sie
beim ersten Start selbst an und entscheidest, wo sie liegt, z.B. im Google-Drive- oder
OneDrive-Ordner. Am Rechner öffnest du sie direkt aus dem synchronisierten Ordner, am Handy
über den Android-Dateidialog aus Google Drive / OneDrive. Kein Account, kein Server.

## Was drin ist

| Bereich | Entspricht in der Excel |
|---|---|
| Monat → Übersicht | Netto-Einkommen, Rest ohne Kredite, Ausgaben, REST, Gesamt-Offen |
| Monat → Fixkosten | Spalten D–F (Name, Betrag, noch offen → Häkchen „bezahlt“) |
| Monat → Kredite | Spalten H–K (Name, Betrag, offen, Fälligkeit) |
| Monat → Sonstige Ausgaben | Spalten M–N (Gutschriften als Minus) |
| Monat → Bargeld / Revolut Budget | Spalten P–T (Name, von, bis, Budget, übertragen) |
| Monat → Sparen | Spalten V–W („Zigaretten-Sparen“ der Excel, jetzt allgemein) |
| Sparkonto | Blatt „Sparkonto“ |
| Verliehen | Personen-Blätter – beliebig viele Personen, Buchungen in beide Richtungen, Aufräum-Angebot bei Saldo 0 |

## Vorlagen & Zahltag

Wiederkehrendes wird einmal unter **Vorlagen** hinterlegt: Netto-Einkommen, Fixkosten, Kredite
(optional mit Abbuchungstag) und zusätzliche Bar-Posten wie „Getränke“. Monate entstehen von
selbst: beim Öffnen werden der aktuelle und der nächste Monat angelegt, der Pfeil nach rechts
legt weitere an. Jeder neue Monat enthält alle aktiven Vorlagen als offene Posten plus die
Wochenbudgets.

**Laufzeit:** Fixkosten- und Kreditvorlagen können ein Datum „Letzte Buchung am“ haben. Ohne Datum
laufen sie unbegrenzt, bis sie deaktiviert oder gelöscht werden. Mit Datum werden sie in alle Monate
übernommen, deren Zeitraum spätestens an diesem Tag beginnt; danach gelten sie als abgelaufen und
stehen grau in der Liste, bis du sie löschst.

**Zahltag:** In den Einstellungen steht, an welchem Tag ein Monat beginnt. Mit „28.“ läuft der
„November“ vom 28.10. bis 27.11. Mo–So-Wochen gehören zu dem Monat, in dem die Mehrheit ihrer
Tage liegt. Fälligkeiten aus den Vorlagen landen automatisch im richtigen Zeitraum.

**Nicht bezahlbar:** Ein Fixkosten- oder Kreditposten lässt sich im Bearbeiten-Dialog als „Diesen
Monat nicht bezahlbar“ markieren. Er bleibt rot im Monat stehen, zählt dort nicht mehr mit und
wird im Folgemonat automatisch als zusätzlicher Posten vorgemerkt (orange, „Übernommen aus …“, fällig am ersten Tag des Folgemonats),
dort frei bearbeitbar (z.B. Mahngebühr). Markierung zurücknehmen entfernt die Vormerkung, solange
sie nicht bezahlt ist.

**Eigener Zeitraum je Monat:** Monatsmenü → „Zeitraum & Bargeldwochen…“. Beginn und Ende frei
wählbar (auch überlappend mit dem Nachbarmonat). Die Bargeldwochen werden dabei neu berechnet –
angebrochene Randwochen anteilig (Tage/7 × Wochenbudget) – und lassen sich danach einzeln anpassen.
Bereits übertragene Wochen und eigene Bargeld-Posten bleiben erhalten. „Standard verwenden“ setzt
den Monat auf den Zahltag-Zeitraum zurück.

**Vorlagen pflegen sich aus dem Monat heraus:** Änderst du im aktuellen oder einem späteren Monat einen
Posten, der aus einer Vorlage stammt, bietet der Dialog an, die Änderung in die Vorlage zu übernehmen.
Beträge sind vorgemerkt, Name und Abbuchungstag nicht (die weichen oft nur einmalig ab). Offene Posten in
schon angelegten Folgemonaten ziehen mit, solange sie noch den alten Vorlagenwert tragen. Beim Löschen
fragt die App, ob die Vorlage ebenfalls gelöscht werden soll. Von Hand angelegte Posten bleiben außen vor.

**Monatlich wiederholen:** Dieser Schalter macht aus einem neuen oder vorhandenen Posten ohne Vorlage (Fixkosten,
Kredite, eigene Bargeld-Posten) gleich eine Vorlage, bei Fixkosten und Krediten auf Wunsch mit „Letzte Buchung am“.
Bereits angelegte Folgemonate bekommen den Posten ebenfalls.

Bestehende Monate ändern sich nicht von selbst. **Vorlagen → „Mit Monat abgleichen“** (oder im
Monatsmenü „Vorlagen abgleichen“) öffnet einen Dialog: Bereiche (Fixkosten, Kredite, Bargeld) und
Monate wählen. Fehlende Posten werden ergänzt, Beträge/Fälligkeiten noch offener Posten
nachgezogen; optional werden unbezahlte Posten entfernt, deren Vorlage gelöscht, inaktiv oder
abgelaufen ist. Bezahlte Posten bleiben immer unverändert.

## Einrichtung

1. **Excel importieren** (einmalig, erzeugt die fertige Datenbank-Datei):
   ```bash
   python3 tools/import_excel.py ~/Dokumente/Finanzen_<Name>_<Jahr>.xlsx --out "$HOME/Google Drive/Finanzen/Finanzen.db"
   ```
   Aus dem letzten Monat der Excel werden Vorlagen (Fixkosten, Kredite, Bar-Posten) und
   Einstellungen (Zahltag 28, Netto, Wochenbudget) abgeleitet, falls noch keine vorhanden sind.
   Der Import ist wiederholbar: vorhandene Monate werden ersetzt, alles andere bleibt.
2. **Linux:** App starten → „Vorhandene Datenbank öffnen“ → die Datei im Drive-Ordner wählen
   (funktioniert auch mit rclone-/FUSE-Mounts und Netzlaufwerken).
3. **Android:** APK installieren, App starten → „Vorhandene Datenbank öffnen“ → im Dateidialog
   links das Menü öffnen, Google Drive (oder OneDrive) wählen, die Datei antippen.

**So arbeitet die App mit der Datei:** SQLite läuft immer auf einer lokalen Arbeitskopie im
App-Speicher. Jede Änderung wird sofort lokal gespeichert, die Oberfläche wartet nie auf die Cloud.
Rund eine Sekunde später wird die Datei im Hintergrund in die Cloud geschrieben (erst als
Nachbardatei, dann umbenannt). Unter Linux laufen alle Zugriffe auf die Cloud-Datei in kleinen
Hilfsprozessen, damit ein hängendes Netzlaufwerk weder die Oberfläche noch das Beenden blockiert.

**Mehrere Geräte gleichzeitig:** Jede Zeile trägt ihre Änderungszeit, Löschungen werden vermerkt.
Hat ein anderes Gerät die Cloud-Datei zwischenzeitlich geschrieben (erkannt am Inhalts-Hash), wird
vor dem Upload zeilenweise zusammengeführt: die jüngere Änderung gewinnt, Löschungen setzen sich
durch, was nur auf einem Gerät existiert, bleibt. Haben zwei Geräte denselben Monat unabhängig
voneinander angelegt, bleibt pro Vorlage und Bargeldwoche nur ein Posten stehen (Bezahltes und
Bearbeitetes hat Vorrang). Linux prüft alle 15 Sekunden, Android alle 30
Sekunden und beim Zurückkehren in die App; „Neu laden“ erzwingt es. Die Android-App darf also offen bleiben.
Eine leere oder fremde Cloud-Datei kann lokale Daten nicht mehr auslöschen, sie wird nur
eingearbeitet. „Vorhandene Datenbank öffnen“ legt nie eine neue Datei an – bei Lesefehlern gibt
es eine Meldung.

**Sicherungen:** Vor jedem Upload wird die Arbeitskopie lokal gesichert (höchstens alle 10 Minuten,
die letzten 20 bleiben). Unter Linux entsteht zusätzlich neben der Datei ein Ordner `Backups` mit
Ständen im 30-Minuten-Abstand (die letzten 10). Menü → „Sicherungen…“ listet beide und stellt
einen Stand auf allen Geräten wieder her. Google Drive hält außerdem selbst alte Dateiversionen
vor (Drive-Web → Rechtsklick → „Versionen verwalten“).

Ohne Excel: „Neue Datenbank anlegen“ und von Hand befüllen.

Import-Regeln (geprüft gegen die Excel-Werte, alle Monate stimmen bis auf August überein):
- Steht bei einem Posten der Betrag nur in „noch offen“ (Betrag = 0), gilt dieser Wert als Betrag
  und der Posten als offen.
- Blätter Jan–Sep haben das ältere Budget-Layout (Q1 = Gesamt, R = Budget je Zeile, keine Daten).
  Zeilen ohne Namen werden „Woche n“ genannt.

## Bauen

Flutter SDK liegt unter `~/development/flutter`, Android SDK unter `~/Android/Sdk`.

```bash
export PATH="$HOME/development/flutter/bin:$PATH"

# Android (signiert mit android/finanzen-release.jks, Passwort in android/key.properties)
flutter build apk --release
#  -> build/app/outputs/flutter-apk/app-release.apk   (aufs Handy kopieren und installieren)

# Linux .deb (nutzt automatisch die micromamba-Toolchain aus packaging/env_mm.sh, kein apt nötig)
packaging/build_deb.sh
#  -> build/deb/finanzen_<version>_amd64.deb   (sudo apt install ./build/deb/finanzen_*.deb)
```

Versionsnummer in `pubspec.yaml` hochzählen, bevor eine neue APK/deb verteilt wird.
`android/finanzen-release.jks` und `android/key.properties` **nicht verlieren** – nur damit
signierte Updates lassen sich über die installierte App drüberinstallieren.

## Updates

Neue Versionen erscheinen als GitHub-Release in diesem Repository. Die App prüft beim Start und
danach alle 6 Stunden (Menü → „Nach Updates suchen“ jederzeit), lädt das passende Paket und
startet die Installation: unter Linux per Passwort-Dialog (pkexec) mit anschließendem Neustart,
unter Android über den System-Installer (einmalig „Unbekannte Apps installieren“ erlauben).

Veröffentlichen: Version in `pubspec.yaml` erhöhen, committen, dann `packaging/release.sh "Was ist neu"`.

## Ältere Rechner

Das Linux-Paket ist für jede 64-Bit-CPU gebaut (`-march=x86-64`, keine AVX-Pflicht);
`packaging/build_deb.sh` bricht ab, falls doch eine Datei eine höhere CPU-Stufe verlangt.
Grafikchips ohne OpenGL ES 3 (z.B. Intel HD Ironlake, MacBook Pro 2010) erkennt die App beim
Start und schaltet automatisch auf Mesas Software-Rendering um. Erzwingen/abschalten per
Umgebungsvariable `FINANZEN_SOFTWARE_GL=1` bzw. `=0`.

## Struktur

```
lib/main.dart              Start: zuletzt benutzte Datei öffnen oder StartScreen
lib/storage.dart           Dateiort (Linux-Pfad / Android-Dokument-URI), Dialoge, Lesen/Schreiben
lib/repo.dart              SQLite-Zugriff, Schema, Monat-aus-Vorlage, Änderungs-Stream
lib/models.dart            Datenmodelle + Monatsberechnung (MonthData)
lib/screens/               Start, Home (Navigation), Monat, Sparkonto, Verliehen
lib/widgets/common.dart    Geld-/Datumsformat, Eingabefelder, Dialog-Helfer
android/.../MainActivity.kt  Storage Access Framework (Datei wählen/anlegen, lesen, schreiben)
tools/import_excel.py      Excel -> Finanzen.db
packaging/build_deb.sh     Linux-Paket
test/                      Modell-, Repo- und Import-Tests (flutter test)
```

Kredite sind nach Fälligkeit sortiert (ohne Datum zuletzt), Fixkosten in Vorlagen-Reihenfolge.

**Markieren & Summieren:** In jeder Liste (Monat und Vorlagen) markiert Strg+Klick einzelne Einträge, Umschalt+Klick
einen Bereich, am Handy langes Drücken (danach genügt Antippen). Über der Liste erscheinen Anzahl,
Summe und davon offen; „Alle“ markiert die ganze Liste, ✕ hebt die Markierung auf. Ohne Markierung
öffnet ein Klick wie gewohnt den Eintrag.

## Berechnung (wie in der Excel)

- Rest ohne Kredite = Netto − Fixkosten
- Ausgaben = Fixkosten + Kredite + Sonstige + Budget
- REST = Netto − Ausgaben
- Gesamt-Offen = offene Fixkosten + offene Kredite + (Budget − übertragen)
  *(Abweichung: die Excel addiert T1 statt es abzuziehen – hier wird der noch nicht übertragene Rest gezählt.)*
