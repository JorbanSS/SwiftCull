#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/prepare.sh
swift build -c release
app="${SWIFTCULL_OUTPUT:-dist/SwiftCull.app}"
contents="$app/Contents"
assets="$contents/Resources"
vendor=.build/vendor/Image-ExifTool-13.68
mkdir -p "$contents/MacOS" "$assets/ExifTool"
cp "$(swift build -c release --show-bin-path)/SwiftCull" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
cp LICENSE "$assets/LICENSE.txt"
cp PRIVACY.md "$assets/PRIVACY.txt"
cp THIRD_PARTY_NOTICES.md "$assets/THIRD_PARTY_NOTICES.txt"
cp CHANGELOG.md "$assets/CHANGELOG.txt"
rm -f "$assets/CHANGELOG.md"
cp -R "$vendor"/{lib,exiftool,README} "$assets/ExifTool/"
pod2text /System/Library/Perl/5.34/pods/perlartistic.pod > "$assets/ExifTool/Artistic.txt"
mkdir -p .build/SwiftCull.iconset
swift Scripts/Icon.swift
iconutil -c icns .build/SwiftCull.iconset -o "$assets/SwiftCull.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
realpath "$app"
