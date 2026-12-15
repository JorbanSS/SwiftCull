#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/vendor
cd .build/vendor
version=13.68
name=Image-ExifTool-$version
if [[ ! -f "$name/.verified" ]]; then
    hash=5924f8d1c12f1ac2327eaa0fc59516506d3ae14fdaf5e691b025a0946c2453ef
    check() { echo "$hash  cpan.tar.gz" | shasum -a 256 -c -; }
    if [[ ! -f cpan.tar.gz ]] || ! check; then
        curl -fLSs --retry 3 "https://cpan.metacpan.org/authors/id/E/EX/EXIFTOOL/$name.tar.gz" -o cpan.tar.gz ||
        curl -fLSs --retry 3 "https://downloads.sourceforge.net/project/exiftool/$name.tar.gz" -o cpan.tar.gz
        check
    fi
    tar xzf cpan.tar.gz
    test "$(perl "$name/exiftool" -config '' -ver)" = "$version"
    touch "$name/.verified"
fi
