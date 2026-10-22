#!/usr/bin/env bash
# Baut .deb (Linux) und .apk (Android) und veröffentlicht sie als GitHub-Release.
# Die installierten Apps finden das Release automatisch (Menü → „Nach Updates suchen“ bzw. beim Start).
# Vorher die Version in pubspec.yaml erhöhen. Aufruf: packaging/release.sh ["Was ist neu"]
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/development/flutter/bin:$PATH"
VERSION=$(grep -E '^version:' pubspec.yaml | sed -E 's/version: *([0-9.]+).*/\1/')
NOTES="${1:-Finanzen $VERSION}"
REPO=kalpat/finanzen-app

if gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
  echo "Release v$VERSION existiert schon – Version in pubspec.yaml erhöhen."; exit 1
fi
if [ -n "$(git status --porcelain)" ]; then echo "Uncommittete Änderungen – erst committen."; exit 1; fi

flutter test
packaging/build_deb.sh
flutter build apk --release

mkdir -p release
rm -f release/*.deb release/*.apk
cp "build/deb/finanzen_${VERSION}_amd64.deb" release/
cp build/app/outputs/flutter-apk/app-release.apk "release/Finanzen-${VERSION}.apk"

git push origin HEAD
gh release create "v$VERSION" -R "$REPO" --title "Finanzen $VERSION" --notes "$NOTES" \
  "release/finanzen_${VERSION}_amd64.deb" "release/Finanzen-${VERSION}.apk"
echo "Veröffentlicht: https://github.com/$REPO/releases/tag/v$VERSION"
