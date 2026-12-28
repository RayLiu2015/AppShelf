#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/probe.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Probe.app/Contents/MacOS"
cat > "$tmp/Probe.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.appshelf.test.${tmp:t}</string>
<key>CFBundleName</key><string>Probe</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>LSUIElement</key><true/>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
cat > "$tmp/main.swift" <<'SWIFT'
import AppKit
let app=NSApplication.shared
let file=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("opened")
DispatchQueue.main.asyncAfter(deadline:.now()+0.2) {
    try! Data("yes".utf8).write(to:file)
    app.terminate(nil)
}
app.run()
SWIFT
swiftc "$tmp/main.swift" -o "$tmp/Probe.app/Contents/MacOS/Probe"
codesign --force --sign - "$tmp/Probe.app"
swiftc Sources/Library.swift Sources/Discovery.swift Sources/Shelf.swift Sources/TaskStore.swift Tests/Launch.swift -o "$tmp/runner"
"$tmp/runner" "$tmp"
