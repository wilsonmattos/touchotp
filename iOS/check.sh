#!/bin/bash
# Checks the iPhone and iPad app without building, signing or starting it.
#   bash iOS/check.sh                                                   every check
#   bash iOS/check.sh debug|release|demo|red|dashes|private|layers|icon|reasons|version|devices   one of them
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp-check.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAILED $1" >&2; exit 1; }

shared=()
while IFS= read -r name; do if [ -n "$name" ]; then shared+=("Sources/$name"); fi; done < iOS/shared.txt
app=()
while IFS= read -r file; do app+=("$file"); done < <(find iOS/App -name '*.swift' | sort)

compile() {     # compile <swiftc options>
    xcrun -sdk iphoneos swiftc -parse-as-library -swift-version 5 -module-name TouchOTP -disable-sandbox \
        -target arm64-apple-ios18.0 "$@" "${shared[@]}" "${app[@]}"
}
# The project names the shared files one by one. Both lists must agree.
same_files() {
    local project=iOS/TouchOTP.xcodeproj/project.pbxproj
    sed -n 's|.*/\* \([A-Za-z]*\.swift\) in Sources \*/ = {isa = PBXBuildFile.*|\1|p' "$project" | sort > "$work/built"
    grep -v '^$' iOS/shared.txt | sort > "$work/listed"
    diff "$work/listed" "$work/built" >&2 || fail "$1: the project and iOS/shared.txt name different shared files"
}
# Prints every match and fails when there is one.
none() {        # none <name> <what is wrong> <pattern> <files…>
    local name="$1" wrong="$2" pattern="$3"; shift 3
    if [ $# = 0 ]; then fail "$name: no files to look at"; fi
    if grep -nE -- "$pattern" "$@" /dev/null >&2; then fail "$name: $wrong"; fi
}

check() {
    case "$1" in
    debug) same_files debug; compile -typecheck -D DEBUG || fail "debug: does not compile" ;;
    release) same_files release; compile -typecheck || fail "release: does not compile" ;;
    demo)
        compile -emit-object -O -whole-module-optimization -o "$work/app.o" || fail "demo: does not compile"
        nm -a "$work/app.o" > "$work/symbols"
        grep -q AppModel "$work/symbols" || fail "demo: the symbol list is not usable"
        if grep -m 5 Demo "$work/symbols" >&2; then fail "demo: the Release app contains demo code"; fi
        strings -a "$work/app.o" > "$work/strings"
        if grep -m 5 -e '-demo-only' "$work/strings" >&2; then fail "demo: the Release app contains demo keys"; fi ;;
    red)
        none red "red, or a system style that iOS draws in red" '\.red\b|systemRed|\.destructive|onDelete|swipeActions' "${app[@]}"
        local plain=() f
        for f in "${app[@]}"; do case "$f" in */Theme.swift|*/Components.swift) ;; *) plain+=("$f") ;; esac; done
        none red "a color of its own; use Theme" '\b(UI)?Color\(red:' "${plain[@]}" ;;
    dashes)
        local words=()
        while IFS= read -r f; do words+=("$f"); done < <(find iOS \( -name '*.swift' -o -name '*.plist' -o -name '*.xcprivacy' \) -type f)
        none dashes "an em dash" "$(printf '\342\200\224')" "${words[@]}" ;;
    private)
        # Written in pieces, so this file does not find itself.
        local all=() home='/Us''ers/|/ho''me/'
        while IFS= read -r f; do all+=("$f"); done < <(find iOS -type f ! -name '*.png' ! -path '*/xcuserdata/*' ! -name .DS_Store)
        none private "a home folder path" "$home" "${all[@]}" ;;
    layers)
        local screens=()
        for f in "${app[@]}"; do case "$f" in iOS/App/Logic/*|iOS/App/Live.swift) ;; *) screens+=("$f") ;; esac; done
        none layers "a screen goes around AppModel" '\bCloud\.|\bCloudKey\b|\bDeviceVault|\bLAContext\b|\bBackup\.|\bSecItem|\bUIPasteboard\b|\bSiteIcon\b|model\.services' "${screens[@]}" ;;
    icon)
        local set=iOS/App/Assets.xcassets/AppIcon.appiconset name facts
        name="$(sed -n 's/.*"filename" *: *"\([^"]*\)".*/\1/p' "$set/Contents.json" | head -1)"
        [ -n "$name" ] && [ -f "$set/$name" ] || fail "icon: the picture is missing"
        facts="$(sips -g pixelWidth -g pixelHeight -g hasAlpha "$set/$name")"
        case "$facts" in *"pixelWidth: 1024"*"pixelHeight: 1024"*"hasAlpha: no"*) ;; *) echo "$facts" >&2; fail "icon: not 1024 by 1024 without transparency" ;; esac ;;
    reasons)
        # Apple refuses an app that uses one of these without giving a reason in its privacy
        # manifest. The names are from Apple's page about NSPrivacyAccessedAPIType.
        local manifest=iOS/App/PrivacyInfo.xcprivacy category pattern uses
        while read -r category pattern; do
            uses="$(sed 's|//.*||' "${shared[@]}" "${app[@]}" | grep -E -- "$pattern" || true)"
            if grep -q "<string>NSPrivacyAccessedAPICategory$category</string>" "$manifest"; then
                [ -n "$uses" ] || fail "reasons: the manifest explains $category, and nothing uses it"
            elif [ -n "$uses" ]; then
                echo "$uses" >&2; fail "reasons: the manifest does not explain $category"
            fi
        done <<'LIST'
FileTimestamp \b(creationDate|modificationDate|fileModificationDate|contentModificationDate|creationDateKey|contentModificationDateKey)\b|\b(f?stat|lstat|fstatat|f?getattrlist|getattrlistat|getattrlistbulk)\(
SystemBootTime \b(systemUptime|mach_absolute_time)\b
DiskSpace \bvolume(Available|Total)Capacity|\b(systemFreeSize|systemSize)\b|\bf?statv?fs\(
ActiveKeyboards \bactiveInputModes\b
UserDefaults \b(UserDefaults|AppStorage)\b
LIST
        ;;
    version)
        # iOS/archive.sh adds the number of commits. A build from Xcode shows only
        # this, so the project must name the same version as the Mac app.
        local line wrong
        line="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
        wrong="$(grep -o 'MARKETING_VERSION = [^;]*' iOS/TouchOTP.xcodeproj/project.pbxproj | grep -vxF "MARKETING_VERSION = $line" || true)"
        [ -z "$wrong" ] && grep -q MARKETING_VERSION iOS/TouchOTP.xcodeproj/project.pbxproj || fail "version: the Mac app is $line and the iPhone project says $wrong"
        none version "the build number; the version already ends with it" 'CFBundleVersion' "${app[@]}" ;;
    devices)
        # Upright on the iPhone, every way round on the iPad, and never on a Mac: that has its own app.
        local project=iOS/TouchOTP.xcodeproj/project.pbxproj plist=iOS/Config/Info.plist setting count
        for setting in 'TARGETED_DEVICE_FAMILY = "1,2"' 'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD = NO' 'SUPPORTS_MACCATALYST = NO' 'SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"'; do
            count="$(grep -cF "${setting%% =*} = " "$project" || true)"
            [ "$count" = 2 ] && [ "$(grep -cF "$setting;" "$project" || true)" = 2 ] || fail "devices: the project must say $setting for Debug and Release, and nothing else"
        done
        [ "$(plutil -extract UISupportedInterfaceOrientations json -o - "$plist")" = '["UIInterfaceOrientationPortrait"]' ] || fail "devices: the iPhone app must stay upright"
        for setting in Portrait PortraitUpsideDown LandscapeLeft LandscapeRight; do
            plutil -extract UISupportedInterfaceOrientations~ipad json -o - "$plist" | grep -q "\"UIInterfaceOrientation$setting\"" || fail "devices: the iPad app must turn to $setting"
        done
        # With this an iPad would show the app only on the whole screen.
        if grep -q UIRequiresFullScreen "$plist"; then fail "devices: the iPad app must work beside other apps"; fi ;;
    *) echo "Usage: bash iOS/check.sh [debug|release|demo|red|dashes|private|layers|icon|reasons|version|devices]" >&2; exit 2 ;;
    esac
    echo "ok     $1"
}
if [ $# = 0 ]; then set -- red dashes private layers icon reasons version devices debug release demo; fi
for word in "$@"; do check "$word"; done
