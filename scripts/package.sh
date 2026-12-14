#!/bin/bash
# Сборка дистрибутива DiskCleaner для передачи другим людям:
#   универсальный бинарник (Apple Silicon + Intel) → .app, подписанный Developer ID (hardened runtime)
#   → dist/DiskCleaner-<версия>.dmg (перетащить в «Программы») и dist/DiskCleaner-<версия>.pkg (установщик).
#
# Нотаризация (чтобы на чужом Mac не было предупреждения Gatekeeper) — если задан профиль notarytool:
#   NOTARY_PROFILE=diskcleaner-notary scripts/package.sh
# Профиль создаётся один раз командой (спросит пароль приложения Apple ID):
#   xcrun notarytool store-credentials diskcleaner-notary --apple-id <ваш Apple ID> --team-id 7CP7TR63XN
set -euo pipefail
cd "$(dirname "$0")/.."

APP_ID="${APP_SIGN_ID:-Developer ID Application: Yevhenii Svistunov (7CP7TR63XN)}"
PKG_ID="${PKG_SIGN_ID:-Developer ID Installer: Yevhenii Svistunov (7CP7TR63XN)}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)
STAGE="build/dist-stage"
APP="$STAGE/DiskCleaner.app"
mkdir -p dist
rm -rf "$STAGE"; mkdir -p "$STAGE"

echo "▸ Универсальная сборка $VERSION"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/DiskCleaner"
lipo -info "$BIN"

echo "▸ Бандл"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DiskCleaner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R "${BIN%/*}/DiskCleaner_DiskCleaner.bundle" Resources/ru.lproj "$APP/Contents/Resources/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

xattr -cr "$APP"   # без расширенных атрибутов: в .pkg иначе попадают служебные файлы ._*
echo "▸ Подпись приложения: $APP_ID"
codesign --force --options runtime --timestamp \
  --entitlements Resources/DiskCleaner.entitlements --sign "$APP_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "▸ DMG"
DMG="dist/DiskCleaner-$VERSION.dmg"
DMG_SRC="$STAGE/dmg"; mkdir -p "$DMG_SRC"
ditto --noextattr --noqtn "$APP" "$DMG_SRC/DiskCleaner.app"
ln -s /Applications "$DMG_SRC/Applications"
rm -f "$DMG"
hdiutil create -volname "DiskCleaner $VERSION" -srcfolder "$DMG_SRC" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$APP_ID" "$DMG"

echo "▸ PKG (установка в /Applications)"
PKG="dist/DiskCleaner-$VERSION.pkg"
PKG_ROOT="$STAGE/pkgroot"; mkdir -p "$PKG_ROOT"
ditto --noextattr --noqtn "$APP" "$PKG_ROOT/DiskCleaner.app"
COMPONENTS="$STAGE/components.plist"
pkgbuild --analyze --root "$PKG_ROOT" "$COMPONENTS" >/dev/null
# Не «переезжать» на другую копию с тем же bundle ID (например, сборку в папке проекта) — ставить строго в /Applications
/usr/libexec/PlistBuddy -c "Delete :0:BundleIsRelocatable" "$COMPONENTS" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$COMPONENTS"
rm -f "$PKG"
COPYFILE_DISABLE=1 pkgbuild --root "$PKG_ROOT" --component-plist "$COMPONENTS" --install-location /Applications \
  --identifier "$BUNDLE_ID" --version "$VERSION" --sign "$PKG_ID" --timestamp "$PKG" >/dev/null

if [ -n "${NOTARY_PROFILE:-}" ]; then
  for f in "$DMG" "$PKG"; do
    echo "▸ Нотаризация $f"
    xcrun notarytool submit "$f" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$f"
  done
else
  echo "⚠︎ Без нотаризации: на других Mac первый запуск потребует «Открыть всё равно» в Настройках → Конфиденциальность и безопасность."
  echo "  Чтобы нотаризовать: NOTARY_PROFILE=<профиль> scripts/package.sh (см. комментарий в начале скрипта)."
fi

echo "▸ Готово:"
ls -lh "$DMG" "$PKG"
shasum -a 256 "$DMG" "$PKG"
