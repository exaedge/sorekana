#!/bin/sh
set -eu

project="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)"
package_root="$project/.local/packages"
test "$(/usr/bin/uname -m)" = arm64 || {
    printf '%s\n' 'Build the Sorekana installer on an Apple Silicon Mac.' >&2
    exit 1
}
lexicon="$project/.local/dictionaries/ja-lexicon"
if [ ! -f "$lexicon/words.sqlite3" ] || [ ! -f "$lexicon/NOTICE.txt" ]; then
    printf '%s\n' 'Prepare the release dictionary with python3 tools/build_ja_lexicon.py before building the installer.' >&2
    exit 1
fi
mkdir -p "$package_root"
build="$(mktemp -d "$package_root/sorekana-installer.XXXXXX")"
trap 'rm -rf -- "$build"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$build/payload"
app_source="$(SOREKANA_LEGACY_GGUF=0 SOREKANA_INCLUDE_LEXICON=1 SOREKANA_PACKAGE_ZIP=0 sh "$project/macos/package.sh")"
app="$build/payload/Sorekana.app"
/usr/bin/ditto --norsrc --noextattr --noacl "$app_source" "$app"
info="$app/Contents/Info.plist"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info")"
revision="$(/usr/bin/plutil -extract CFBundleVersion raw "$info")"
minimum="$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$info")"
resources="$app/Contents/Resources"
cp "$project/LICENSE" "$project/THIRD_PARTY_NOTICES.md" "$resources/"

/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"

identifier='com.exaedge.sorekana.installer'
package_version="$version.$revision"
/usr/bin/pkgbuild --analyze --root "$build/payload" "$build/components.plist" >&2
/usr/bin/plutil -replace 0.BundleIsRelocatable -bool NO "$build/components.plist"
/usr/bin/plutil -replace 0.BundleOverwriteAction -string upgrade "$build/components.plist"
/usr/bin/pkgbuild --root "$build/payload" --component-plist "$build/components.plist" \
    --install-location '/Library/Input Methods' --identifier "$identifier" --version "$package_version" \
    "$build/SorekanaInputMethod.pkg" >&2

# The install location is relative to the current user's home directory.
cat > "$build/Distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Sorekana</title>
    <options customize="never" hostArchitectures="arm64"/>
    <domains enable_anywhere="false" enable_currentUserHome="true" enable_localSystem="false"/>
    <volume-check>
        <allowed-os-versions><os-version min="$minimum"/></allowed-os-versions>
    </volume-check>
    <conclusion file="Finish.txt"/>
    <choices-outline><line choice="sorekana"/></choices-outline>
    <choice id="sorekana" visible="false"><pkg-ref id="$identifier"/></choice>
    <pkg-ref id="$identifier" version="$package_version">SorekanaInputMethod.pkg</pkg-ref>
</installer-gui-script>
EOF
pkg="$build/Sorekana-$version-macos-arm64.pkg"
/usr/bin/productbuild --distribution "$build/Distribution.xml" --package-path "$build" \
    --resources "$project/macos/Installer" "$pkg" >&2
# Inspect the final payload after signing and packaging, before returning its path.
check="$build/expanded"
pkgutil --expand-full "$pkg" "$check"
python3 - "$check" <<'CHECK'
import os
import sys
from pathlib import Path

hits = 0
for path in Path(sys.argv[1]).rglob("*"):
    if path.is_symlink():
        data = os.fsencode(path.readlink())
    elif path.is_file():
        data = path.read_bytes()
    else:
        continue
    hits += sum(data.count("/Users/".encode(enc)) for enc in ("utf8", "utf-16le", "utf-16be"))
if hits:
    sys.exit(f"Installer rejected: {hits} home directory references")
CHECK
trap - EXIT HUP INT TERM
printf '%s\n' "$pkg"
