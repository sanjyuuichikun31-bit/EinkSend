#!/bin/bash
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
bundle="$stage/墨驿.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp AppIcon.icns Assets.car "$app/Resources/"
cat >"$app/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>EinkSend</string>
<key>CFBundleIdentifier</key><string>local.einkmate.connect</string>
<key>CFBundleName</key><string>墨驿</string>
<key>CFBundleDisplayName</key><string>墨驿</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>303</string>
<key>NSLocalNetworkUsageDescription</key><string>发现并连接局域网内的阅读器。</string>
<key>NSBonjourServices</key><array><string>_einksend._tcp</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSServices</key><array><dict>
<key>NSMenuItem</key><dict><key>default</key><string>发送至我的电纸书</string></dict>
<key>NSMessage</key><string>sendToEinkmate</string>
<key>NSPortName</key><string>EinkSend</string>
<key>NSSendFileTypes</key><array><string>public.data</string></array>
<key>NSRequiredContext</key><dict><key>NSApplicationIdentifier</key><string>com.apple.finder</string></dict>
</dict></array>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleIconFile</key><string>AppIcon</string>
</dict></plist>
PLIST
swiftc -target arm64-apple-macos14.0 -module-cache-path "$stage/ModuleCache" -parse-as-library Migration.swift Mac.swift Files.swift Entry.swift Menu.swift -o "$app/MacOS/EinkSend"
codesign --force -s - "$bundle"
codesign --verify --strict "$bundle"
ditto -c -k --norsrc --keepParent "$bundle" EinkSend-Mac-1.0.zip
