#!/bin/zsh
set -e
cd "${0:A:h}"
app="${1:-$HOME/Applications/Paper to iPhone.app}"
rm -rf build && mkdir -p build/App.app/Contents/{MacOS,Resources}
contents=build/App.app/Contents
swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macos15.0 PaperToIPhone.swift -o $contents/MacOS/PaperToIPhone
cp ../paper-to-iphone.mjs ../viewer.html $contents/Resources/
cat > $contents/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PaperToIPhone</string>
<key>CFBundleIdentifier</key><string>co.coduo.paper-to-iphone</string>
<key>CFBundleName</key><string>Paper to iPhone</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSDownloadsFolderUsageDescription</key><string>Paper to iPhone picks up the frames that Paper exports to your Downloads folder.</string>
</dict></plist>
P
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" build/App.app
rm -rf "$app" && mkdir -p "${app:h}" && mv build/App.app "$app" && rm -rf build
echo "Installed $app"
