#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/prepare.sh
swift build -c release
app="${SWIFTCULL_OUTPUT:-dist/SwiftCull.app}"
contents="$app/Contents"
assets="$contents/Resources"
vendor=.build/vendor/Image-ExifTool-13.68
mkdir -p "$contents/MacOS" "$contents/Helpers" "$assets/ExifTool"
bin="$(swift build -c release --show-bin-path)"
cp "$bin/SwiftCull" "$contents/MacOS/"
# Command-line helper ships inside the app bundle and is installed as a symlink from 设置 → 自动化.
cp "$bin/SwiftCullCLI" "$contents/Helpers/swiftcull"
codesign --force --sign - "$contents/Helpers/swiftcull"
# Older builds dropped a standalone binary next to the app; remove it so only the bundle remains.
rm -f "$(dirname "$app")/swiftcull"
cp Resources/Info.plist "$contents/"
mkdir -p "$assets/SwiftCull.lrplugin"
cp Resources/SwiftCull.lrplugin/*.lua "$assets/SwiftCull.lrplugin/"
cp CHANGELOG.md "$assets/CHANGELOG.md"
cp PRIVACY.md "$assets/PRIVACY.md"
cp THIRD_PARTY_NOTICES.md "$assets/THIRD_PARTY_NOTICES.md"
cp LICENSE "$assets/LICENSE.md"
rm -f "$assets/LICENSE.txt" "$assets/PRIVACY.txt" "$assets/THIRD_PARTY_NOTICES.txt" "$assets/CHANGELOG.txt" "$assets/LICENSE.pdf" "$assets/PRIVACY.pdf" "$assets/THIRD_PARTY_NOTICES.pdf" "$assets/CHANGELOG.pdf"
Scripts/stage-exiftool.sh "$assets/ExifTool"
pod2text /System/Library/Perl/5.34/pods/perlartistic.pod > "$assets/ExifTool/Artistic.txt"
mkdir -p .build/SwiftCull.iconset
swift Scripts/Icon.swift
iconutil -c icns .build/SwiftCull.iconset -o "$assets/SwiftCull.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
realpath "$app"
