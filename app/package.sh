#!/bin/zsh
set -e
cd "${0:A:h}"
identity="${1:?Usage: package.sh <Developer ID identity or SHA-1>}"
version=v22.23.2
node="node-$version-darwin-arm64"
out="${PWD:h}/dist"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

curl -fsSL "https://nodejs.org/dist/$version/$node.tar.gz" -o "$work/$node.tar.gz"
(cd "$work" && curl -fsSL "https://nodejs.org/dist/$version/SHASUMS256.txt" | grep " $node.tar.gz\$" | shasum -a 256 -c -)
tar -xzf "$work/$node.tar.gz" -C "$work" "$node/bin/node" "$node/LICENSE"

app="$work/dmg/Paper to iPhone.app"
./build.sh "$app"
cp "$work/$node/bin/node" "$app/Contents/MacOS/node"
cp "$work/$node/LICENSE" "$app/Contents/Resources/node-LICENSE.txt"
cat > "$work/node.entitlements" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.cs.allow-jit</key><true/>
<key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
</dict></plist>
P
codesign --force --options runtime --timestamp --entitlements "$work/node.entitlements" --sign "$identity" "$app/Contents/MacOS/node"
codesign --force --options runtime --timestamp --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

ln -s /Applications "$work/dmg/Applications"
mkdir -p "$out"
hdiutil create -quiet -ov -volname "Paper to iPhone" -srcfolder "$work/dmg" -format UDZO "$out/Paper to iPhone.dmg"
codesign --sign "$identity" --timestamp "$out/Paper to iPhone.dmg"
echo "Packaged $out/Paper to iPhone.dmg"
