#!/bin/zsh
# Compile Dynamic Island et crée DynamicIsland.app
#   ./build.sh            → build/DynamicIsland.app
#   ./build.sh --install  → copie aussi dans /Applications et (re)lance l'app
#   ./build.sh --release  → build/release/DynamicIsland.app + zip à publier (sans chemin local, sans mise à jour auto)
# L'app installée surveille build/ : un nouveau build y est détecté et installé automatiquement.
set -euo pipefail
cd "$(dirname "$0")"
SRC_DIR="$(pwd)"

MODE="${1:-}"
APP="build/DynamicIsland.app"
[[ "$MODE" == "--release" ]] && APP="build/release/DynamicIsland.app"
BUNDLE_ID="com.dynamicisland.mac"
VERSION="1.4.1"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
SIGN_ID="DynamicIsland Local Signing"

# Certificat local stable (une seule fois) : les autorisations macOS survivent aux recompilations.
./scripts/setup-signing.sh >/dev/null 2>&1 || true

echo "▸ Compilation (release)…"
swift build -c release --arch arm64

echo "▸ Assemblage de $APP (v$VERSION, build $BUILD_NUMBER)…"
STAGE="build/.staging/DynamicIsland.app"
rm -rf build/.staging
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
cp "$BIN_DIR/DynamicIsland" "$STAGE/Contents/MacOS/DynamicIsland"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
cp spicetify/dynamicIsland.js "$STAGE/Contents/Resources/dynamicIsland.js"
# Traductions de l'interface (langue du Mac ; anglais par défaut pour les autres langues).
cp -R Resources/Localization/*.lproj "$STAGE/Contents/Resources/"
# Pont « À l'écoute » système (MediaRemote via /usr/bin/perl).
clang -dynamiclib -fobjc-arc -O2 -arch arm64 -mmacosx-version-min=14.0 -framework Foundation -framework AppKit \
    -o "$STAGE/Contents/Resources/libDINowPlaying.dylib" helpers/NowPlayingBridge.m
cp helpers/nowplaying.pl "$STAGE/Contents/Resources/nowplaying.pl"

# Dossier des sources (mise à jour automatique sur la machine de développement) : jamais dans une release publiée.
SOURCE_KEY="    <key>DISourceDirectory</key><string>${SRC_DIR}</string>"
[[ "$MODE" == "--release" ]] && SOURCE_KEY=""

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array><string>en</string><string>fr</string><string>es</string><string>de</string><string>it</string></array>
    <key>CFBundleName</key><string>DynamicIsland</string>
    <key>CFBundleDisplayName</key><string>Dynamic Island</string>
    <key>CFBundleExecutable</key><string>DynamicIsland</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
${SOURCE_KEY}
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Dynamic Island pilote Spotify, lit les onglets YouTube de votre navigateur et lance vos raccourcis de concentration.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Dynamic Island affiche vos prochains événements de calendrier.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Dynamic Island affiche la connexion de vos AirPods et appareils Bluetooth ainsi que leur batterie.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Dynamic Island applique un volume logiciel au son envoyé vers votre TV ou écran HDMI, dont macOS ne peut pas régler le volume.</string>
</dict>
</plist>
PLIST

echo "▸ Signature…"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
    codesign --force --sign "$SIGN_ID" "$STAGE/Contents/Resources/libDINowPlaying.dylib"
    codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$STAGE"
else
    codesign --force --sign - --identifier "$BUNDLE_ID" "$STAGE"
fi

# Remplacement atomique (l'app installée peut surveiller ce dossier).
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
mv "$STAGE" "$APP"
rm -rf build/.staging

if [[ "$MODE" == "--release" ]]; then
    ZIP="build/release/DynamicIsland-${VERSION}.zip"
    rm -f "$ZIP"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
    echo "▸ Archive : $ZIP ($(du -h "$ZIP" | cut -f1))"
fi

if [[ "$MODE" == "--install" ]]; then
    echo "▸ Installation dans /Applications…"
    pkill -x DynamicIsland 2>/dev/null || true
    sleep 0.5
    rm -rf /Applications/DynamicIsland.app
    cp -R "$APP" /Applications/
    open /Applications/DynamicIsland.app
fi
echo "✓ Terminé : $APP"
