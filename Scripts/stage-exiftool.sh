#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Copy the complete vendor tree into a staging directory, then drop only the
# files that the app's read-only metadata queries do not need. The untouched
# vendor copy stays in .build/vendor for updates, tests and future features.
vendor=".build/vendor/Image-ExifTool-13.68"
dest="${1:?.build/stage-exiftool.sh <destination>}"

rm -rf "$dest"
mkdir -p "$dest"
cp -R "$vendor/lib" "$dest/lib"
cp "$vendor/exiftool" "$dest/exiftool"
cp "$vendor/README" "$dest/README"

et="$dest/lib/Image/ExifTool"

# Documentation and developer tools
find "$dest/lib" -name '*.pod' -delete
rm -f "$et/BuildTagLookup.pm" "$et/TagInfoXML.pm" "$et/HtmlDump.pm" \
      "$et/Validate.pm" "$et/Plot.pm"

# Unused optional features: localization, legacy charsets, geotagging tools.
# Keep XMP2.pl: reading JPEG/RAW files with embedded XMP loads it dynamically,
# and removing it makes ExifTool abort on those files.
rm -rf "$et/Lang" "$et/Charset"
rm -f "$et/Geolocation.dat" "$et/Geolocation.pm" "$et/Geotag.pm" \
      "$et/Shift.pl"

# Metadata writing plugins (the app only reads metadata; Writer.pl itself is
# still required by the reader path).
find "$et" -maxdepth 1 -name 'Write*.pl' ! -name 'Writer.pl' -delete

/usr/bin/perl "$dest/exiftool" -config '' -ver >/dev/null
