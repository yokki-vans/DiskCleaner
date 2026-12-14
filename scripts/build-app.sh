#!/bin/bash
# Сборка DiskCleaner.app: swift build (release) → бандл → ad-hoc подпись.
# Использование: scripts/build-app.sh [--install]   (--install копирует в ~/Applications)
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/DiskCleaner"
APP="build/DiskCleaner.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DiskCleaner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R "${BIN%/*}/DiskCleaner_DiskCleaner.bundle" Resources/ru.lproj "$APP/Contents/Resources/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP"
echo "Готово: $PWD/$APP"
if [ "${1:-}" = "--install" ]; then
  # В /Applications — чтобы приложение было видно в Launchpad, «Программах» и Spotlight.
  DEST="/Applications"
  [ -w "$DEST" ] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  pkill -x DiskCleaner 2>/dev/null || true
  rm -rf "$DEST/DiskCleaner.app"
  cp -R "$APP" "$DEST/"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/DiskCleaner.app"
  echo "Установлено: $DEST/DiskCleaner.app"
fi
