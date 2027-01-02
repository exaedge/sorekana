#!/bin/sh
set -eu

project="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)"
source_dir="$project/macos"
package_root="$project/.local/packages"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_dir/Info.plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$source_dir/Info.plist")"
minimum_macos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$source_dir/Info.plist")"
if ! xcrun --sdk macosx --find actool >/dev/null 2>&1; then
    printf '%s\n' 'Building Sorekana.app requires Xcode with Icon Composer support.' >&2
    exit 1
fi
mkdir -p "$package_root"
build="$(mktemp -d "$package_root/sorekana-$version.XXXXXX")"
app="$build/Sorekana.app"

# Discard only this invocation's partial output.
trap 'rm -rf -- "$build"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
/usr/bin/plutil -lint "$source_dir/Info.plist" >&2
cp "$source_dir/Info.plist" "$app/Contents/Info.plist"
# Keep Apple's increasing CFBundleVersion independent of the visible Git revision.
# A source archive can supply the full commit SHA from its build environment.
if [ -n "${SOREKANA_SOURCE_SHA:-}" ]; then
    printf '%s\n' "$SOREKANA_SOURCE_SHA" | grep -Eq '^[0-9a-f]{40}$' || exit 1
    revision="$(printf '%.12s' "$SOREKANA_SOURCE_SHA")"
elif [ -e "$project/.git" ]; then
    revision="$(git -C "$project" rev-parse --short=12 HEAD)"
    if [ -n "$(git -C "$project" status --porcelain --untracked-files=normal -- macos ime.py)" ]; then
        revision="$revision-dirty"
    fi
else
    revision=local
fi
/usr/bin/plutil -insert SorekanaGitRevision -string "$revision" "$app/Contents/Info.plist"
set --
if [ "${SOREKANA_LEGACY_GGUF:-0}" = 0 ]; then
    set -- -D COREML_ONLY
else
    cp "$project/ime.py" "$app/Contents/Resources/ime.py"
fi
cp "$source_dir/Resources/ExaEdgeLogo.svg" "$app/Contents/Resources/ExaEdgeLogo.svg"
cp "$source_dir/Resources/AgentDictionarySchema.json" "$source_dir/Resources/AgentDictionaryExample.json" "$app/Contents/Resources/"
for locale in en ja; do
    mkdir "$app/Contents/Resources/$locale.lproj"
    for table in InfoPlist Localizable; do
        /usr/bin/plutil -convert binary1 \
            -o "$app/Contents/Resources/$locale.lproj/$table.strings" \
            "$source_dir/Resources/$locale.lproj/$table.strings"
    done
done

icon_metadata="$build/icon-metadata.plist"
xcrun --sdk macosx actool --compile "$app/Contents/Resources" \
    --app-icon SorekanaPreview --output-partial-info-plist "$icon_metadata" \
    --platform macosx --minimum-deployment-target "$minimum_macos" \
    --target-device mac --output-format human-readable-text --warnings --errors \
    "$source_dir/Resources/SorekanaPreview.icon" >&2
for key in CFBundleIconName CFBundleIconFile; do
    value="$(/usr/bin/plutil -extract "$key" raw -expect string "$icon_metadata")"
    /usr/bin/plutil -replace "$key" -string "$value" "$app/Contents/Info.plist"
done
rm "$icon_metadata"

for menu_icon in SorekanaMenu SorekanaMenuSelected; do
    menu_icon_source="$source_dir/Resources/Preview$menu_icon.png"
    /usr/bin/sips -z 16 16 "$menu_icon_source" --out "$build/menu.png" >/dev/null
    /usr/bin/sips -z 32 32 "$menu_icon_source" --out "$build/menu@2x.png" >/dev/null
    /usr/bin/sips -s format tiff -s dpiWidth 72 -s dpiHeight 72 \
        "$build/menu.png" --out "$build/menu.tiff" >/dev/null
    /usr/bin/sips -s format tiff -s dpiWidth 144 -s dpiHeight 144 \
        "$build/menu@2x.png" --out "$build/menu@2x.tiff" >/dev/null
    /usr/bin/tiffutil -cathidpicheck "$build/menu.tiff" "$build/menu@2x.tiff" \
        -out "$app/Contents/Resources/$menu_icon.tiff" >/dev/null
done
rm "$build/menu.png" "$build/menu@2x.png" "$build/menu.tiff" "$build/menu@2x.tiff"

lexicon="$project/.local/dictionaries/ja-lexicon"
if [ "${SOREKANA_INCLUDE_LEXICON:-1}" = 1 ] && [ -d "$lexicon" ]; then
    mkdir "$app/Contents/Resources/ja-lexicon"
    cp "$lexicon/words.sqlite3" "$lexicon/NOTICE.txt" "$app/Contents/Resources/ja-lexicon/"
fi

conversion="$project/.local/models/kanakanji-encdec-35m-coreml-int8"
conversion_resources="$app/Contents/Resources/conversion-model"
if [ ! -d "$conversion/encoder-int8.mlpackage" ] || [ ! -d "$conversion/decoder-int8.mlpackage" ]; then
    printf '%s\n' 'Core ML conversion assets are missing. Prepare them with tools/build_encdec_coreml.py (see docs/models.md).' >&2
    exit 1
fi
mkdir "$conversion_resources"
for component in encoder decoder; do
    xcrun --sdk macosx coremlcompiler compile "$conversion/$component-int8.mlpackage" "$conversion_resources" >&2
done
cp "$conversion/tokenizer.bin" "$conversion/vocab.json" "$conversion/kana_vocab.json" \
    "$conversion/LICENSE" "$conversion/NOTICE.txt" "$conversion_resources/"

decision="$project/.local/models/typo-decision-student-20261220"
if [ "${SOREKANA_INCLUDE_DECISION:-1}" = 1 ] && [ -d "$decision" ]; then
    decision_resources="$app/Contents/Resources/typo-decision"
    mkdir "$decision_resources"
    xcrun --sdk macosx coremlcompiler compile "$decision/student.mlpackage" "$decision_resources" >&2
    cp "$decision/tokenizer.bin" "$decision/LICENSE" "$decision/NOTICE.txt" "$decision_resources/"
fi

sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx swiftc "$@" -O -warnings-as-errors -sdk "$sdk" -target "arm64-apple-macos$minimum_macos" \
    -module-cache-path "$package_root/.swift-module-cache" \
    "$source_dir/Composition.swift" "$source_dir/Conversion.swift" "$source_dir/NativeConversion.swift" "$source_dir/CandidateHistory.swift" "$source_dir/TypoDecision.swift" "$source_dir/CandidatePanel.swift" \
    "$source_dir/CandidateReports.swift" "$source_dir/CandidateReportWindow.swift" \
    "$source_dir/AgentDictionary.swift" "$source_dir/AgentDictionaryCommands.swift" "$source_dir/AgentDictionaryWindow.swift" \
    "$source_dir/InterfaceLanguage.swift" "$source_dir/SettingsWindow.swift" "$source_dir/main.swift" \
    -o "$app/Contents/MacOS/$executable"
/usr/bin/codesign --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
set -- "$app"
if [ "${SOREKANA_PACKAGE_ZIP:-1}" = 1 ]; then
    zip="$build/Sorekana-$version-macos-arm64.zip"
    /usr/bin/ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$zip"
    set -- "$app" "$zip"
fi
trap - EXIT HUP INT TERM

printf '%s\n' "$@"
