#!/bin/bash
# Checks the iPhone and iPad app without building, signing or starting it.
#   bash iOS/check.sh                                                   every check
#   bash iOS/check.sh debug|release|demo|red|dashes|private|layers|icon|reasons|version|number|devices|pin   one of them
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
        # The version is set by hand, three parts, in Resources/Info.plist (the Mac app) and in the iPhone project.
        # The build number and the commit come from the scripts; see number.sh.
        local line wrong project=iOS/TouchOTP.xcodeproj/project.pbxproj each ios mac shape
        line="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
        [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version: \"$line\" has not three parts, such as 2.5.0"
        wrong="$(grep -o 'MARKETING_VERSION = [^;]*' "$project" | grep -vxF "MARKETING_VERSION = $line" || true)"
        [ -z "$wrong" ] || fail "version: the Mac app is $line and the iPhone project says ${wrong//$'\n'/, }"
        [ "$(grep -o 'MARKETING_VERSION = [^;]*' "$project" | wc -l | tr -d ' ')" = 2 ] || fail "version: Debug and Release of the iPhone project must both name it"
        # The iPhone app has no number of its own: its build number and commit are build settings.
        [ "$(plutil -extract CFBundleShortVersionString raw iOS/Config/Info.plist)" = '$(MARKETING_VERSION)' ] &&
            [ "$(plutil -extract CFBundleVersion raw iOS/Config/Info.plist)" = '$(CURRENT_PROJECT_VERSION)' ] &&
            [ "$(plutil -extract TouchOTPCommit raw iOS/Config/Info.plist)" = '$(TOUCHOTP_COMMIT)' ] || fail "version: iOS/Config/Info.plist has a number or a commit of its own"
        # Only AppVersion.swift reads the build number, to show it.
        local reading=()
        for each in Sources/*.swift "${app[@]}"; do case "$each" in */AppVersion.swift) ;; *) reading+=("$each") ;; esac; done
        none version "the build number in the words of the screens; use AppVersion.shown" 'CFBundleVersion' "${reading[@]}"
        # Both scripts take the version and the build number from number.sh alone, so one commit gives both apps the same.
        for each in install.sh iOS/archive.sh; do
            [ "$(grep -c '^\. \./number\.sh$' "$each")" = 1 ] || fail "version: $each does not take its numbers from number.sh"
        done
        if grep -nE 'rev-list|MARKETING_VERSION = ' install.sh iOS/archive.sh >&2; then fail "version: a script makes a number of its own"; fi
        ios="$(bash iOS/archive.sh version)" || fail "version: iOS/archive.sh version failed"
        mac="$(bash install.sh version)" || fail "version: install.sh version failed"
        [ "$ios" = "$mac" ] || fail "version: the iPhone app would be $ios and the Mac app $mac"
        shape='^[0-9.]+ [(][0-9]{10}[)] from commit [0-9a-f]{7}$'
        [[ "$ios" =~ $shape ]] && [ "${ios%% *}" = "$line" ] || fail "version: the scripts say \"$ios\"" ;;
    number)
        # The build numbers of number.sh, on a made-up dist folder and a made-up day. The real dist is never written.
        local at="$work/number" got
        try() { TOUCHOTP_NUMBER_ROOT="$at" TOUCHOTP_TODAY="$1" bash -c '. ./number.sh; '"$2" 2>/dev/null; }
        mkdir -p "$at/dist/ios/2.0.32"
        : > "$at/dist/TouchOTP-2.0.99.dmg"
        [ "$(try 20261220 'known_numbers' | sort -n | tail -1)" = 99 ] || fail "number: a disk image of an older version does not count"
        [ "$(try 20261220 'next_number aaa 2.5.0')" = 2026122001 ] || fail "number: the first build of a day is not 01"
        [ "$(try 20261220 'reserve_number aaa 2.5.0 ios')" = 2026122001 ] || fail "number: the first reserved number of a day is not 01"
        [ "$(try 20261220 'reserve_number aaa 2.5.0 mac')" = 2026122001 ] && [ "$(wc -l < "$at/dist/builds.txt" | tr -d ' ')" = 1 ] || fail "number: the Mac app of the same commit does not share the reserved number"
        [ "$(try 20261220 'next_number aaa 2.5.0')" = 2026122001 ] || fail "number: the Mac app of the same commit does not get the same number"
        [ "$(try 20261220 'next_number bbb 2.5.0')" = 2026122002 ] || fail "number: another commit does not get the next serial"
        mkdir -p "$at/dist/ios/2.5.0-2026122007"; printf 'version  2.5.0\nbuild    2026122007\n' > "$at/dist/ios/2.5.0-2026122007/about.txt"
        [ "$(try 20261220 'next_number bbb 2.5.0')" = 2026122008 ] || fail "number: a build in dist/ios does not count"
        [ "$(try 20261221 'next_number bbb 2.5.0')" = 2026122101 ] || fail "number: a new day does not start at 01"
        if got="$(try 20261219 'next_number bbb 2.5.0')"; then fail "number: a day before the last build gave $got"; fi
        # A build made after minute-named trial builds (dist/ios/202612171545) must still be possible.
        mkdir -p "$at/dist/ios/202612171545"; printf 'version  1.0\nbuild    202612171545\n' > "$at/dist/ios/202612171545/about.txt"
        [ "$(try 20261222 'next_number ccc 2.5.0')" = 2026122201 ] || fail "number: a build number too large for Apple blocks the next one"
        echo "2026122399 2.5.0 ccc ios 2026-12-23T23:00:00Z" >> "$at/dist/builds.txt"
        if got="$(try 20261223 'next_number ddd 2.5.0')"; then fail "number: a 100th build of one day gave $got"; fi
        [ "$(try 20261224 'echo $((2026122499 < 2147483647))')" = 1 ] || fail "number: a build number does not fit below 2^31"
        [ "$(try 20261224 'trial_number' | grep -cE '^[0-9]+$')" = 1 ] || fail "number: a trial build does not take the number of commits"
        [ "$(wc -l < "$at/dist/builds.txt" | tr -d ' ')" = 2 ] || fail "number: a number was written down by something else than reserve_number"
        rm -rf "$at"
        # Builds that start at the same moment: six commits at once on one made-up dist folder. Each must get its own
        # number, written down when it is chosen, and no lock may be left behind. A lock that a dead build left is cleared.
        local at2="$work/parallel" i numbers="" want=""
        mkdir -p "$at2/dist"
        for i in 1 2 3 4 5 6; do
            ( TOUCHOTP_NUMBER_ROOT="$at2" TOUCHOTP_TODAY=20261220 bash -c ". ./number.sh; reserve_number commit$i 2.5.0 ios" > "$work/p$i" 2>&1 ) &
        done
        wait
        for i in 1 2 3 4 5 6; do numbers+="$(sort "$work"/p[1-6] | sed -n ${i}p) "; want+="202612200$i "; done
        [ "$numbers" = "$want" ] || fail "number: six builds that started together got: $numbers"
        [ "$(wc -l < "$at2/dist/builds.txt" | tr -d ' ')" = 6 ] || fail "number: six builds did not write six lines"
        [ ! -e "$at2/dist/.number.lock" ] || fail "number: a build left its lock behind"
        mkdir "$at2/dist/.number.lock"; touch -t 202001010000 "$at2/dist/.number.lock"
        [ "$(TOUCHOTP_NUMBER_ROOT="$at2" TOUCHOTP_TODAY=20261220 bash -c '. ./number.sh; reserve_number commit7 2.5.0 mac' 2>/dev/null)" = 2026122007 ] || fail "number: a lock left by a dead build is not cleared"
        rm -rf "$at2"
        # A second image of one version: refused before anything is built, unless --replace is given. A scratch folder
        # with only what install.sh needs up to that point; the disk image in it must stay as it was.
        local img="$work/image" said
        mkdir -p "$img/Resources" "$img/dist"
        cp install.sh number.sh "$img/"; cp Resources/Info.plist "$img/Resources/"
        echo first > "$img/dist/TouchOTP-$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist).dmg"
        if said="$(cd "$img" && bash install.sh --dmg 2>&1)"; then fail "number: a second image of one version was made"; fi
        case "$said" in *"exists already"*"--replace"*) ;; *) fail "number: the refusal of a second image does not say what to do: $said" ;; esac
        [ "$(cat "$img"/dist/TouchOTP-*.dmg)" = first ] || fail "number: the first image was changed"
        said="$(cd "$img" && bash install.sh --dmg --replace 2>&1 || true)"
        case "$said" in *"exists already"*) fail "number: --replace was refused" ;; esac
        [ "$(cat "$img"/dist/TouchOTP-*.dmg)" = first ] || fail "number: the first image was changed before anything was built"
        rm -rf "$img"
        # What the apps show: "2.5.0 (2026122001)", from one file that is the same in both apps.
        cmp -s Sources/AppVersion.swift iOS/App/Logic/AppVersion.swift || fail "number: Sources/AppVersion.swift and iOS/App/Logic/AppVersion.swift differ"
        grep -q 'AppVersion\.shown' Sources/main.swift && grep -q 'AppVersion\.shown' iOS/App/Setup/SettingsView.swift || fail "number: the Mac app or the iPhone app does not show AppVersion.shown"
        mkdir -p "$work/shown"
        cat > "$work/shown/main.swift" <<'SWIFT'
import Foundation
func same(_ got: String,_ wanted: String) { if got != wanted { print("got \(got), wanted \(wanted)"); exit(1) } }
same(AppVersion.shown(["CFBundleShortVersionString":"2.5.0","CFBundleVersion":"2026122001"]),"2.5.0 (2026122001)")
same(AppVersion.shown(["CFBundleShortVersionString":"2.5.0"]),"2.5.0")
same(AppVersion.shown(["CFBundleShortVersionString":"2.5.0","CFBundleVersion":"2.5.0"]),"2.5.0")
SWIFT
        xcrun swiftc -o "$work/shown/run" "$work/shown/main.swift" Sources/AppVersion.swift 2>&1 | head -5 >&2
        "$work/shown/run" >&2 || fail "number: the apps do not say \"version (build)\""
        # Each Info.plist names its commit: the Mac app's is filled in by install.sh, the iPhone app's by the build setting.
        plutil -extract TouchOTPCommit raw Resources/Info.plist > /dev/null 2>&1 &&
            [ "$(plutil -extract TouchOTPCommit raw iOS/Config/Info.plist)" = '$(TOUCHOTP_COMMIT)' ] || fail "number: an Info.plist does not name its commit as TouchOTPCommit"
        grep -q 'TouchOTPCommit' install.sh && grep -q 'TOUCHOTP_COMMIT=' iOS/archive.sh || fail "number: a script does not write the commit into the app"
        # Every worktree writes the one record of the main checkout, so no worktree misses another one's numbers.
        local wt="$work/wt" here="$PWD"
        git init -q "$wt/main" && git -C "$wt/main" -c user.name=t -c user.email=t@t commit -q --allow-empty -m t && git -C "$wt/main" worktree add -q "$wt/side" 2>/dev/null
        local rec; rec="$(cd "$wt/side" && unset TOUCHOTP_NUMBER_ROOT && source "$here/number.sh" && number_record)"
        [ "$rec" = "$(cd "$wt/main" && pwd -P)/dist/builds.txt" ] || fail "number: a worktree writes its own record ($rec), which other worktrees never read" ;;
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
    pin)
        # Exactly four Secure Enclave keys in the Mac and the iPhone app, all made in Sources/DeviceVault.swift: the device
        # key with access(), the Access PIN key with pinAccess(), and the two sharing keys with shareAccess(). Comments do not count.
        local vault=Sources/DeviceVault.swift code=() f
        while IFS= read -r f; do code+=("$f"); done < <(find Sources iOS/App -name '*.swift' | sort)
        for f in "${code[@]}"; do sed 's|//.*||' "$f" > "$work/$(echo "$f" | tr / _)"; done
        sed 's|//.*||' "$vault" > "$work/vault"
        [ "$(cat "$work"/Sources_*.swift "$work"/iOS_App_*.swift | grep -c 'accessControl:' || true)" = 4 ] &&
            [ "$(grep -c 'accessControl:' "$work/vault" || true)" = 4 ] &&
            [ "$(grep -cF 'try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:shareAccess())' "$work/vault" || true)" = 1 ] &&
            [ "$(grep -cF 'try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable:false,accessControl:shareAccess())' "$work/vault" || true)" = 1 ] &&
            [ "$(grep -cF 'SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:access(),authenticationContext:ctx)' "$work/vault" || true)" = 1 ] &&
            [ "$(grep -cF 'SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable:false,accessControl:pinAccess(),authenticationContext:ctx)' "$work/vault" || true)" = 1 ] ||
            fail "pin: there must be exactly four Secure Enclave keys, all in $vault: one made with access(), one with pinAccess() and two with shareAccess()"
        [ "$(grep -l 'SecAccessControlCreateWithFlags' "$work"/Sources_*.swift "$work"/iOS_App_*.swift || true)" = "$work/Sources_DeviceVault.swift" ] &&
            [ "$(grep -c 'SecAccessControlCreateWithFlags' "$work/vault" || true)" = 3 ] ||
            fail "pin: a key's access rule is made outside $vault, or there are more than three"
        # The sharing keys: this device only, while it is unlocked, and nothing else. No face, no finger, no passcode.
        awk '/static func shareAccess\(\)/ { on = 1 } on { print } on && /return rule/ { exit }' "$work/vault" |
            sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep . > "$work/shareaccess" || true
        [ "$(grep -c '^#' "$work/shareaccess" || true)" = 0 ] &&
            [ "$(grep -c 'SecAccessControlCreateWithFlags' "$work/shareaccess" || true)" = 1 ] &&
            grep -qxF 'guard let rule = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage],&error) else {' "$work/shareaccess" ||
            fail "pin: the sharing keys' rule must be exactly [.privateKeyUsage] with kSecAttrAccessibleWhenUnlockedThisDeviceOnly"
        # Their handles stay in this device's own Keychain, never synchronized.
        local share="$work/Sources_ShareKeys.swift"
        grep -qF 'kSecAttrService:"com.rapidcrush.touchotp.share",kSecAttrAccount:"keys",' "$share" &&
            grep -qF 'kSecAttrSynchronizable:false,kSecUseDataProtectionKeychain:true' "$share" &&
            grep -qF 'kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly' "$share" &&
            [ "$(grep -c 'kSecAttrSynchronizable' "$share" || true)" = 1 ] ||
            fail "pin: the sharing keys' Keychain item must stay on this device, never synchronized"
        # The Access PIN key: only the PIN, only while this device has a passcode, and no condition (#if) at all.
        awk '/static func pinAccess\(\)/ { on = 1 } on { print } /return rule/ { exit }' "$work/vault" |
            sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep . > "$work/pinaccess" || true
        [ "$(grep -c '^#' "$work/pinaccess" || true)" = 0 ] &&
            [ "$(grep -c 'SecAccessControlCreateWithFlags' "$work/pinaccess" || true)" = 1 ] &&
            grep -qxF 'guard let rule = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,[.privateKeyUsage,.applicationPassword],&error) else {' "$work/pinaccess" ||
            fail "pin: the Access PIN key's rule must be exactly [.privateKeyUsage,.applicationPassword] with kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly"
        # The device key: a face or a finger only. Neither key may ever open with the device passcode.
        awk '/static func access\(\)/ { on = 1 } on { print } /return access/ { exit }' "$work/vault" |
            sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep . | tr -d '\n' > "$work/access" || true
        grep -qF 'SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage,.biometryAny],&error) else {' "$work/access" &&
            [ "$(grep -c '#' "$work/access" || true)" = 0 ] ||
            fail "pin: the device key's rule must be exactly [.privateKeyUsage,.biometryAny] with kSecAttrAccessibleWhenUnlockedThisDeviceOnly"
        none pin "a key rule that the device passcode could satisfy" '\.devicePasscode|\.userPresence|\.or\b' "$work/vault"
        # The PIN reaches the chip only through a context that may ask nobody, and the count stays on this device.
        local pin="$work/Sources_AccessPin.swift"
        grep -q 'ctx.interactionNotAllowed = true' "$pin" && grep -qF 'ctx.setCredential(Data(pin.utf8),type:.applicationPassword)' "$pin" ||
            fail "pin: the PIN must reach the chip through setCredential(.applicationPassword) with interactionNotAllowed"
        grep -qF 'kSecAttrService:"com.rapidcrush.touchotp.pin",kSecAttrAccount:account,kSecAttrSynchronizable:false,kSecUseDataProtectionKeychain:true' "$pin" &&
            grep -qF 'kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly' "$pin" &&
            [ "$(grep -c 'kSecAttrSynchronizable' "$pin" || true)" = 1 ] ||
            fail "pin: the Access PIN's Keychain items must stay on this device, never synchronized" ;;
    *) echo "Usage: bash iOS/check.sh [debug|release|demo|red|dashes|private|layers|icon|reasons|version|number|devices|pin]" >&2; exit 2 ;;
    esac
    echo "ok     $1"
}
if [ $# = 0 ]; then set -- red dashes private layers icon reasons version number devices pin debug release demo; fi
for word in "$@"; do check "$word"; done
