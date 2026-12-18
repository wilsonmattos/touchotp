#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then echo "Build this project on macOS 13 or later." >&2; exit 1; fi
if [ "$(id -u)" = 0 ]; then echo "Run as your normal Mac login, without sudo." >&2; exit 1; fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Run xcode-select --install first and rerun this script after installation." >&2; exit 1
fi
# Released copies update themselves. The framework for that is downloaded, checked and added only
# here; a build from source has no part of it. Design/updates.sh explains signing/updates.txt.
updates="${TOUCHOTP_UPDATE_KEY:-signing/updates.txt}"
updater=""
case "${1:-}" in
--updater) updater=check ;;
--dmg)
    rm -f dist/appcast.xml
    if [ -f "$updates" ] || [ -n "${TOUCHOTP_UPDATE_KEY:-}" ]; then
        updater=release
        bash Design/updates.sh key "$updates"
    else echo "No $updates: this copy will not update itself."; fi ;;
esac
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export MACOSX_DEPLOYMENT_TARGET=13.0
app="$work/TouchOTP.app"
dst="/Applications/TouchOTP.app"
old="$HOME/Applications/TouchOTP.app"   # where versions before 1.4 were installed
cli="$HOME/.local/bin/otp"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
# 2.0 in Info.plist becomes 2.0.N, where N is the number of commits, so every
# committed change gives the app and its disk image a new version by itself.
build="$(git rev-list --count HEAD 2>/dev/null || true)"
if [ -n "$build" ]; then
    release="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
    plutil -replace CFBundleShortVersionString -string "$release.$build" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$build" "$app/Contents/Info.plist"
fi
cp Resources/TouchOTP.icns "$app/Contents/Resources/"
extra=()
if [ -n "$updater" ]; then
    bash Design/updates.sh fetch "$work/sparkle"
    extra=(-D UPDATER -F "$work/sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
else
    # Nothing, and no other program, should offer a released update for this copy.
    for name in $(/usr/libexec/PlistBuddy -c Print "$app/Contents/Info.plist" | sed -n 's/^ *\(SU[A-Za-z]*\) = .*/\1/p'); do
        plutil -remove "$name" "$app/Contents/Info.plist"
    done
fi
plutil -lint "$app/Contents/Info.plist" Resources/automation.plist
if [ "$updater" != check ]; then echo "Building and running offline tests…"; fi
xcrun clang -O2 -Wno-deprecated-declarations -c Sources/Terminal.c -o "$work/Terminal.o"
common=(-swift-version 5 -O -import-objc-header Sources/Terminal.h "$work/Terminal.o" -framework Carbon)
if [ "$updater" != check ]; then
    xcrun swiftc "${common[@]}" Sources/{Cipher,Model,Picker,QRCodec,SiteRead,Suffixes,Sync}.swift Tests/main.swift -framework CoreImage -framework Vision -o "$work/check"
    "$work/check"
fi
if [ "${1:-}" = --test ]; then
    if xcrun --find python3 >/dev/null 2>&1; then
       xcrun python3 Tests/terminal.py "$work/check"
    fi
fi
echo "Compiling native app and terminal picker…"
xcrun swiftc "${common[@]}" Sources/*.swift -o "$app/Contents/MacOS/TouchOTP" \
    -framework AppKit -framework SwiftUI -framework Security -framework LocalAuthentication -framework CoreImage -framework Vision -framework ScreenCaptureKit -framework ServiceManagement ${extra[@]+"${extra[@]}"}
# Prefer an Apple Developer ID, then the local certificate. Both keep macOS
# permissions across rebuilds. Ad hoc ties every permission to this exact build.
sign="${TOUCHOTP_SIGN_IDENTITY:-}"
if [ -z "$sign" ]; then
    found="$(security find-identity -p codesigning 2>/dev/null || true)"
    sign="$(printf '%s\n' "$found" | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
    if [ -z "$sign" ]; then case "$found" in *'"TouchOTP Local Signing"'*) sign="TouchOTP Local Signing" ;; *) sign=- ;; esac; fi
fi
case "$sign" in "Developer ID Application"*) stamp=--timestamp ;; *) stamp=--timestamp=none ;; esac
echo "Signing with: $sign"
if [ -n "$updater" ]; then
    case "$updater $sign" in "check "*|"release Developer ID Application"*) ;;
        *) echo "A copy that updates itself needs a Developer ID. macOS would not load the updater." >&2; exit 1 ;; esac
    bash Design/updates.sh embed "$work/sparkle" "$app" "$sign" "$stamp"
fi
# iCloud Keychain needs Apple's provisioning profile for this app ID. Without it
# the app still works and asks for the backup password on each new Mac.
rights=Resources/automation.plist
profile="${TOUCHOTP_PROFILE:-signing/TouchOTP.provisionprofile}"
case "$sign" in "Developer ID Application"*)
    if [ -f "$profile" ]; then cp "$profile" "$app/Contents/embedded.provisionprofile"; rights=Resources/developer-id.plist
    else echo "No provisioning profile: building without iCloud Keychain."; fi ;;
esac
codesign --force --sign "$sign" --options runtime "$stamp" --entitlements "$rights" "$app"
codesign --verify --strict --verbose "$app"
if [ -n "$updater" ]; then bash Design/updates.sh signed "$app"; fi
# macOS loads a framework into a hardened app only when both are signed by one team.
if [ -n "$updater" ] && [ "$stamp" = --timestamp=none ]; then echo "Not started: that needs a Developer ID."
else "$app/Contents/MacOS/TouchOTP" --help >/dev/null; fi
if [ "$updater" = check ]; then echo "The app builds with its updater. Nothing installed."; exit 0; fi
if [ "${1:-}" = --test ]; then echo "Tests and app build completed. Nothing installed."; exit 0; fi
if [ "${1:-}" = --dmg ]; then
    bash Design/dmg.sh "$app" "$sign"
    if [ -n "$updater" ]; then bash Design/updates.sh appcast "$updates" "dist/TouchOTP-$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist").dmg"; fi
    exit 0
fi
if [ -n "${1:-}" ]; then echo "Usage: bash install.sh [--test | --updater | --dmg]" >&2; exit 1; fi
if [ ! -w /Applications ]; then echo "Your account cannot write to /Applications. Use an administrator account." >&2; exit 1; fi
if [ -L "$cli" ] || { [ -e "$cli" ] && ! grep -q '^# TouchOTP CLI launcher' "$cli"; }; then
    echo "Refusing to replace the existing launcher at $cli. Move it first." >&2; exit 1
fi
# local.touchotp.app was the ID before the app had a Developer ID.
ours() {
    [ ! -L "$1" ] && [ -f "$1/Contents/Info.plist" ] || return 1
    case "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" in
        com.rapidcrush.touchotp|local.touchotp.app) return 0 ;; *) return 1 ;;
    esac
}
if [ -L "$dst" ] || [ -e "$dst" ] || [ -e "$old" ]; then
    if { [ -L "$dst" ] || [ -e "$dst" ]; } && ! ours "$dst"; then
        echo "Refusing to replace an unrelated app at $dst" >&2; exit 1
    fi
    # TOUCHOTP_WAIT=seconds waits here, after the build, for the app to quit.
    left="${TOUCHOTP_WAIT:-0}"
    if [ "$left" -gt 0 ] && pgrep -x -u "$(id -u)" TouchOTP >/dev/null; then echo "Built. Waiting for TouchOTP to quit…"; fi
    while [ "$left" -gt 0 ] && pgrep -x -u "$(id -u)" TouchOTP >/dev/null; do sleep 1; left=$((left-1)); done
    if pgrep -x -u "$(id -u)" TouchOTP >/dev/null; then
        echo "Quit TouchOTP and wait for any clipboard cleanup to finish, then retry." >&2; exit 1
    fi
fi
mkdir -p "$HOME/.local/bin"
prev=""
if [ -d "$dst" ]; then
    prev="$work/old.app"
    mv "$dst" "$prev"
fi
if ! mv "$app" "$dst"; then
    if [ -n "$prev" ]; then mv "$prev" "$dst" || trap - EXIT; fi
    exit 1
fi
install -m 700 Resources/otp "$cli"
if ours "$old"; then
    mv "$old" "$HOME/.Trash/TouchOTP (old copy $(date +%Y%m%d-%H%M%S)).app" && echo "Moved the old copy in ~/Applications to the Mac's Trash."
fi
echo "Installed. Run ~/.local/bin/otp doctor before adding accounts."
echo "To start the menu app, run: open /Applications/TouchOTP.app"
case ":${PATH}:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo 'For the short command, add this to ~/.zshrc: export PATH="$HOME/.local/bin:$PATH"' ;;
esac
