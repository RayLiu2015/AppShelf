#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/AppIcon.iconset
app=".build/应用架.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
export MACOSX_DEPLOYMENT_TARGET=14.0
swiftc -O Sources/*.swift -o "$app/Contents/MacOS/AppShelf"
swiftc Sources/Library.swift Sources/Discovery.swift Sources/WebsiteIcon.swift Sources/Appearance.swift Scripts/Icon.swift -o .build/icon
.build/icon .build/AppIcon.iconset
iconutil --convert icns .build/AppIcon.iconset --output "$app/Contents/Resources/AppIcon.icns"
cp Scripts/task-runner Sources/task_bridge.py Sources/discover.py Sources/site_sync.py "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
