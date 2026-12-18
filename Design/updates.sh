#!/bin/bash
# The updater of released copies. install.sh calls the first four.
#   updates.sh key <file>                  checks the signing key, before a long build
#   updates.sh fetch <folder>              puts Sparkle there, after checking its checksum
#   updates.sh embed <sparkle> <app> <identity> <timestamp option>
#                                          puts the framework into the app and signs it
#   updates.sh signed <app>                checks every program inside a signed app
#   updates.sh appcast <file> <disk image> makes dist/appcast.xml for a finished disk image
#
# <file> is signing/updates.txt, which git ignores. It says where in the Keychain the private key
# is, and holds nothing secret itself:
#   service <name of the Keychain entry>
#   account <its account>
# The key is an Ed25519 seed of 32 bytes in base64. It goes to Sparkle's tools through standard
# input: never into a command, a file or the screen.
set -euo pipefail
# Only the tools that come with macOS. Others with the same names can differ.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
root="$(cd "$(dirname "$0")/.." && pwd)"
plist="$root/Resources/Info.plist"
page=https://github.com/wilsonmattos/touchotp
# Change these together, after reading what is new in https://github.com/sparkle-project/Sparkle
sparkle_version=2.11.0
sparkle_sum=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e

fail() { echo "FAILED $1" >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp-updates.XXXXXXXX")"
mount=""
trap '[ -z "$mount" ] || hdiutil detach "$mount" -quiet -force || true; rm -rf "$work"' EXIT

sum_ok() { [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$sparkle_sum" ]; }
fetch() {       # fetch <folder>
    local kept="$root/.build/Sparkle-$sparkle_version.tar.xz"
    if [ ! -f "$kept" ] || ! sum_ok "$kept"; then
        echo "Downloading Sparkle ${sparkle_version}…"
        curl -sSfL --max-time 300 --retry 2 -o "$work/sparkle" \
            "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" || fail "Sparkle could not be downloaded."
        sum_ok "$work/sparkle" || fail "The download of Sparkle $sparkle_version has another checksum. Do not use it."
        mkdir -p "$root/.build"
        mv "$work/sparkle" "$kept"
    fi
    mkdir -p "$1"
    tar -xf "$kept" -C "$1"
}

embed() {       # embed <sparkle> <app> <identity> <timestamp option>
    local framework="$2/Contents/Frameworks/Sparkle.framework" part
    mkdir -p "$2/Contents/Frameworks"
    ditto "$1/Sparkle.framework" "$framework"
    # Only for sandboxed apps: https://sparkle-project.org/documentation/sandboxing/#removing-xpc-services
    rm -rf "$framework/XPCServices" "$framework/Versions/B/XPCServices"
    cp "$1/LICENSE" "$2/Contents/Resources/Sparkle-LICENSE.txt"
    # From the inside out, as that page says. The app itself is signed after this.
    for part in /Versions/B/Autoupdate /Versions/B/Updater.app ""; do
        codesign --force --sign "$3" --options runtime "$4" "$framework$part"
    done
}

# Apple refuses an app when one program in it lacks the hardened runtime, a timestamp or the team.
signed() {      # signed <app>
    local file facts team count=0
    codesign --verify --strict --deep "$1" || fail "The signature of $1 is not valid."
    team="$(codesign -dvv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    while IFS= read -r file; do
        case "$(file -b "$file")" in Mach-O*) ;; *) continue ;; esac
        count=$((count+1))
        facts="$(codesign -dvv "$file" 2>&1)" || fail "$file is not signed."
        grep -q '^CodeDirectory .*flags=[^ ]*runtime' <<<"$facts" || fail "$file has no hardened runtime."
        grep -qxF "TeamIdentifier=$team" <<<"$facts" || fail "$file is signed by another team."
        [ "$team" = "not set" ] || grep -q '^Timestamp=' <<<"$facts" || fail "$file has no timestamp."
    done < <(find "$1" -type f)
    [ "$count" = 4 ] || fail "$count programs in $1 instead of 4: the app, and Sparkle with its two helpers."
    echo "Signed: $count programs, all with the hardened runtime."
}

setting() { sed -n "s/^$1  *//p" "$names" | head -1 | tr -d '[:space:]'; }
read_names() {  # read_names <file>
    names="$1"
    [ -f "$names" ] || fail "$names is missing. The first lines of Design/updates.sh say what it holds."
    service="$(setting service)"; account="$(setting account)"
    [ -n "$service" ] && [ -n "$account" ] || fail "$names must name the Keychain entry of the key (service) and its account (account)."
    # Sparkle's tools print a key that they cannot read, so they only ever get one of the right form.
    private_key | grep -Eqx '[A-Za-z0-9+/]{43}=' || fail "The Keychain has no usable key for the entry that $names names."
}
private_key() { security find-generic-password -s "$service" -a "$account" -w 2>/dev/null; }

key() {         # key <file>
    read_names "$1"
    fetch "$work/sparkle-files"
    date > "$work/sample"
    private_key | "$work/sparkle-files/bin/sign_update" --ed-key-file - -p "$work/sample" > "$work/signature" || fail "Sparkle could not sign with the key."
    xcrun swift "$root/Design/updates-check.swift" sample "$plist" "$work/sample" "$(cat "$work/signature")" \
        || fail "The key in the Keychain is not the one whose public half is in Resources/Info.plist."
}

appcast() {     # appcast <file> <disk image>
    local image="$2" version name
    rm -f "$root/dist/appcast.xml"
    read_names "$1"
    [ -f "$image" ] || fail "There is no disk image at $image."
    # Stapling changes the file, so it has to come first.
    xcrun stapler validate -q "$image" || fail "$image is not notarized and stapled. Other Macs would refuse it."
    mkdir "$work/disk"
    hdiutil attach "$image" -readonly -nobrowse -noautoopen -quiet -mountpoint "$work/disk"
    mount="$work/disk"
    signed "$mount/TouchOTP.app"
    cp "$mount/TouchOTP.app/Contents/Info.plist" "$work/Info.plist"
    hdiutil detach "$mount" -quiet; mount=""
    version="$(plutil -extract CFBundleShortVersionString raw "$work/Info.plist")"
    name="TouchOTP-$version.dmg"
    [ "$(basename "$image")" = "$name" ] || fail "$image holds version $version, so it must be called $name."
    fetch "$work/sparkle-files"
    mkdir "$work/feed" "$work/home"
    cp "$image" "$work/feed/$name"
    # The text in the update window. It is part of the signed feed, so nothing more is loaded
    # until somebody clicks the link.
    printf 'Read [what is new in TouchOTP %s](%s/releases/tag/v%s).\n' "$version" "$page" "$version" > "$work/feed/TouchOTP-$version.md"
    private_key | CFFIXED_USER_HOME="$work/home" "$work/sparkle-files/bin/generate_appcast" --ed-key-file - \
        --download-url-prefix "$page/releases/download/v$version/" --link "$page/releases/tag/v$version" \
        --full-release-notes-url "$page/releases" --embed-release-notes --maximum-deltas 0 \
        -o "$work/appcast.xml" "$work/feed" || fail "Sparkle could not make the appcast."
    # Sparkle's own check reads the private key. This one knows only what is inside the app.
    xcrun swift "$root/Design/updates-check.swift" feed "$work/Info.plist" "$work/appcast.xml" "$image" "$page/releases/download/v$version/$name" \
        || fail "The appcast does not match the app in $image."
    mkdir -p "$root/dist"
    mv "$work/appcast.xml" "$root/dist/appcast.xml"
    chmod go+r "$root/dist/appcast.xml"
    echo "Created $root/dist/appcast.xml"
    echo "Attach both to the release v$version: $name and appcast.xml"
}

case "${1:-} $#" in
    "key 2"|"fetch 2"|"embed 5"|"signed 2"|"appcast 3") "$@" ;;
    *) sed -n '2,8p' "$0" >&2; exit 2 ;;
esac
