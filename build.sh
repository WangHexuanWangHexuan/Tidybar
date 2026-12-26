#!/bin/bash
# Compile et crée Tidybar.app (à lancer sur un Mac sous macOS 27, avec Xcode ou les Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=Tidybar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Tidybar "$APP/Contents/MacOS/Tidybar"
cp Ressources/Tidybar.icns "$APP/Contents/Resources/"   # dessinée par tools/icone.swift
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.local.tidybar</string>
  <key>CFBundleName</key><string>Tidybar</string>
  <key>CFBundleExecutable</key><string>Tidybar</string>
  <key>CFBundleIconFile</key><string>Tidybar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
# « - » : signature simple. install.sh peut fournir un certificat local (voir README).
codesign --force --sign "${TIDY_IDENTITY:--}" "$APP"
echo "Compilation réussie : $(pwd)/$APP"
