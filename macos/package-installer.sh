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
mkdir "$build/downloads" "$build/payload" "$build/python"

# The optional cache is read-only. Cached files are checked just like downloads.
asset() {
    name="$1"
    sha256="$2"
    url="$3"
    file="$build/downloads/$name"
    if [ -n "${SOREKANA_DOWNLOAD_CACHE:-}" ] && [ -f "$SOREKANA_DOWNLOAD_CACHE/$name" ]; then
        cp "$SOREKANA_DOWNLOAD_CACHE/$name" "$file"
    else
        printf 'Downloading %s\n' "$name" >&2
        /usr/bin/curl -q --fail --silent --show-error --location --retry 2 \
            --proto '=https' --proto-redir '=https' --output "$file" "$url"
    fi
    printf '%s  %s\n' "$sha256" "$file" | /usr/bin/shasum --check --status || {
        printf 'SHA-256 mismatch for %s\n' "$name" >&2
        return 1
    }
    printf '%s\n' "$file"
}

python_archive="$(asset 'cpython-3.14.11+20261211-aarch64-apple-darwin-pgo+lto-full.tar.zst' \
    'c88fd7744ea4bed98844996d84e43656545c247fe708ee040fdc57e93acff07e' \
    'https://github.com/astral-sh/python-build-standalone/releases/download/20261211/cpython-3.14.11%2B20261211-aarch64-apple-darwin-pgo%2Blto-full.tar.zst')"
runtime_version='b12974'
runtime_release="llama-$runtime_version"
runtime_archive="$(asset "$runtime_release-bin-macos-arm64.tar.gz" \
    'b266784179d9528b05762fa2b1721fddd9d928eddca3c4a8e6b10b6ead57dbdc' \
    "https://github.com/ggml-org/llama.cpp/releases/download/$runtime_version/$runtime_release-bin-macos-arm64.tar.gz")"
model_url='https://huggingface.co/yuuki14202028/kanakanji-edge-33m/resolve/da588df2db17e5ab69316986823806ec5f911450'
weights="$(asset 'kanakanji-edge-33m-Q8_0.gguf' \
    '924b1a0e2b95a17208366048071b9fd259364f24fbc6090f0e4fd680f8bdb146' \
    "$model_url/kanakanji-edge-33m-Q8_0.gguf")"
model_license="$(asset 'kanakanji-edge-33m-LICENSE' \
    'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30' "$model_url/LICENSE")"

# The pinned executable is standalone. Keep its standard library and notices,
# and omit build files, test data, package installers, and desktop Python tools.
python_stdlib='python/install/lib/python3.14'
/usr/bin/tar -xf "$python_archive" -C "$build/python" --strip-components 1 \
    --exclude='*/__pycache__' \
    --exclude="$python_stdlib/config-*" \
    --exclude="$python_stdlib/test" \
    --exclude="$python_stdlib/site-packages" \
    --exclude="$python_stdlib/ensurepip" \
    --exclude="$python_stdlib/venv" \
    --exclude="$python_stdlib/idlelib" \
    --exclude="$python_stdlib/_pyrepl" \
    --exclude="$python_stdlib/tkinter" \
    --exclude="$python_stdlib/turtle.py" \
    --exclude="$python_stdlib/turtledemo" \
    --exclude="$python_stdlib/lib-dynload/_tkinter.*" \
    --exclude="$python_stdlib/xml" \
    --exclude="$python_stdlib/xmlrpc" \
    --exclude="$python_stdlib/lib-dynload/pyexpat.*" \
    --exclude="$python_stdlib/lib-dynload/_elementtree.*" \
    --exclude="$python_stdlib/lib-dynload/_test*" \
    --exclude="$python_stdlib/lib-dynload/_ctypes_test.*" \
    --exclude="$python_stdlib/lib-dynload/_xxtestfuzz.*" \
    --exclude="$python_stdlib/lib-dynload/xxsubtype.*" \
    --exclude="$python_stdlib/lib-dynload/_remote_debugging.*" \
    python/install/bin/python3 python/install/bin/python3.14 "$python_stdlib" python/licenses
app_source="$(SOREKANA_INCLUDE_LEXICON=1 SOREKANA_PACKAGE_ZIP=0 sh "$project/macos/package.sh")"
app="$build/payload/Sorekana.app"
/usr/bin/ditto --norsrc --noextattr --noacl "$app_source" "$app"
info="$app/Contents/Info.plist"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info")"
revision="$(/usr/bin/plutil -extract CFBundleVersion raw "$info")"
minimum="$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$info")"
resources="$app/Contents/Resources"
assets="$resources/SorekanaRuntime"
mkdir -p "$assets/runtime" "$assets/models"
mv "$build/python/install" "$assets/python"
mv "$build/python/licenses" "$assets/python/licenses"
/usr/bin/tar -xf "$runtime_archive" -C "$assets/runtime" --strip-components 1 \
    --include="$runtime_release/llama-completion" --include="$runtime_release/LICENSE" \
    --include="$runtime_release/libllama-completion-impl.dylib" --include="$runtime_release/libllama-common*.dylib" \
    --include="$runtime_release/libllama.*.dylib" --include="$runtime_release/libggml*.dylib"
cp "$project/macos/Licenses/cpp-httplib-LICENSE.txt" \
    "$project/macos/Licenses/nlohmann-json-LICENSE.txt" "$assets/runtime/"
cp "$weights" "$model_license" "$assets/models/"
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
trap - EXIT HUP INT TERM
printf '%s\n' "$pkg"
