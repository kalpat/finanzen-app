# Finanzen-App – Hinweise für Claude

- Flutter-App (Linux + Android), Daten in einer SQLite-Datei (KeePass-Prinzip, Datei liegt z.B. in Google Drive). Siehe README.md.
- Toolchain: `export PATH=$HOME/development/flutter/bin:$PATH`, `ANDROID_HOME=$HOME/Android/Sdk`, JDK 17 unter /usr/lib/jvm/java-17-openjdk-amd64.
- Linux-Desktop-Build braucht clang/cmake/ninja/pkg-config/libgtk-3-dev (apt, sudo) – oder die micromamba-Umgebung `fluttertools` unter ~/development/mm (siehe packaging/env_mm.sh, falls vorhanden).
- Excel-Quelle: ~/Dokumente/Finanzen_<Name>_<Jahr>.xlsx (privat, nicht im Repo). Import via tools/import_excel.py erzeugt direkt die .db-Datei (braucht openpyxl, liegt im User-Site → `python3` ohne `-I`).
- Sprache der UI: Deutsch. Beträge mit Komma eingeben möglich (parseMoney).
- Nach Änderungen: `flutter analyze`, dann `flutter build apk --release`.
