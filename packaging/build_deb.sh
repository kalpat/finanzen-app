#!/usr/bin/env bash
# Baut die Linux-Desktop-App und packt sie als .deb.
# Voraussetzung (einmalig):  sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsecret-1-dev
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/development/flutter/bin:$PATH"
# Ohne apt-Toolchain: micromamba-Umgebung nutzen (siehe packaging/env_mm.sh)
if ! command -v clang++ >/dev/null 2>&1 && [ -f packaging/env_mm.sh ]; then source packaging/env_mm.sh; fi

APP=finanzen
# GNOME ordnet Fenster über die Application-ID (linux/runner/my_application.h) dem Starter zu:
# Desktop-Datei und Icon müssen deshalb so heißen, sonst kein Andocken/Icon in der Taskleiste.
APP_ID=io.github.kalpat.finanzen
VERSION=$(grep -E '^version:' pubspec.yaml | sed -E 's/version: *([0-9.]+).*/\1/')
ARCH=amd64
OUT=build/deb
PKG="$OUT/${APP}_${VERSION}_${ARCH}"

# Manche Toolchains (conda-Sysroot) liefern eine Startdatei Scrt1.o mit dem Vermerk "braucht x86-64-v2/v3".
# Der landet sonst im Programm und verhindert den Start auf älteren CPUs, obwohl der Code selbst für jede
# x86-64-CPU gebaut ist. Deshalb eine Kopie ohne den Vermerk einbinden.
CRT=$("${CXX:-clang++}" -print-file-name=Scrt1.o)
if LC_ALL=C readelf -n "$CRT" 2>/dev/null | grep -qE "x86-64-v[234]"; then
  mkdir -p build/crt
  for f in Scrt1.o crt1.o; do
    objcopy --remove-section .note.gnu.property "$("${CXX:-clang++}" -print-file-name=$f)" "build/crt/$f"
  done
  export LDFLAGS="${LDFLAGS:-} -B'$PWD/build/crt'"
  rm -f build/linux/x64/release/CMakeCache.txt # LDFLAGS wirken nur beim ersten Konfigurieren
fi

flutter build linux --release

rm -rf "$OUT"; mkdir -p "$PKG/DEBIAN" "$PKG/opt/$APP" "$PKG/usr/bin" "$PKG/usr/share/applications" "$PKG/usr/share/icons/hicolor/256x256/apps"
cp -r build/linux/x64/release/bundle/. "$PKG/opt/$APP/"

# Prüfen: läuft auf jeder x86-64-CPU (kein "x86 ISA needed: v2/v3/v4" in einer Datei des Pakets)
for f in "$PKG/opt/$APP/$APP" "$PKG/opt/$APP"/lib/*.so; do
  if readelf -n "$f" 2>/dev/null | grep -E "x86 ISA needed:.*x86-64-v[234]" >/dev/null; then
    echo "FEHLER: $(basename "$f") verlangt eine neuere CPU (x86-64-v2+):"; readelf -n "$f" | grep "ISA needed"
    exit 1
  fi
done

# RPATH auf $ORIGIN beschränken, damit das Paket die System-GTK-Bibliotheken nutzt
# (die micromamba-Toolchain hängt sonst ihren eigenen lib-Pfad an)
PATCHELF=$(command -v patchelf || echo "$HOME/development/mm/root/envs/fluttertools/bin/patchelf")
if [ -x "$PATCHELF" ]; then
  "$PATCHELF" --set-rpath '$ORIGIN/lib' "$PKG/opt/$APP/$APP"
  for so in "$PKG/opt/$APP"/lib/*_plugin.so; do "$PATCHELF" --set-rpath '$ORIGIN' "$so"; done
fi
ln -s "/opt/$APP/$APP" "$PKG/usr/bin/$APP"
cp packaging/finanzen.png "$PKG/usr/share/icons/hicolor/256x256/apps/$APP_ID.png"

cat > "$PKG/usr/share/applications/$APP_ID.desktop" <<DESK
[Desktop Entry]
Name=Finanzen
Comment=Persönliche Finanzplanung
Exec=/opt/$APP/$APP
Icon=$APP_ID
Terminal=false
Type=Application
Categories=Office;Finance;
StartupWMClass=$APP_ID
StartupNotify=true
DESK

INSTALLED=$(du -sk "$PKG" | cut -f1)
cat > "$PKG/DEBIAN/control" <<CTRL
Package: $APP
Version: $VERSION
Section: misc
Priority: optional
Architecture: $ARCH
Installed-Size: $INSTALLED
Depends: libgtk-3-0, libglib2.0-0, libstdc++6, libsqlite3-0
Maintainer: kalpat <87571282+kalpat@users.noreply.github.com>
Description: Persönliche Finanzplanung
 Fixkosten, Kredite, Budgets, Sparkonto und Verliehenes – synchronisiert über Supabase.
CTRL

chmod 755 "$PKG/DEBIAN"
dpkg-deb --build --root-owner-group "$PKG"
echo
echo "Fertig: ${PKG}.deb"
echo "Installieren mit:  sudo apt install ./${PKG}.deb"
