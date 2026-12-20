#!/bin/bash
# Called by install.sh --dmg with a built, signed app. Makes dist/TouchOTP-<version>.dmg
# with a window that says to drag the app onto Applications.
#
# Apple notarizes it when one of these says how to sign in:
#   TOUCHOTP_NOTARY_KEY=signing/upload.txt   the App Store Connect API key that
#                                            iOS/archive.sh uploads with; its
#                                            first lines explain that file
#   TOUCHOTP_NOTARY_PROFILE=<name>           made with notarytool store-credentials
set -euo pipefail
# Only the tools that come with macOS. Others with the same names can differ.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
app="$1"; sign="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
out="$root/dist/TouchOTP-$version.dmg"
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp-dmg.XXXXXXXX")"
mount=""
trap '[ -z "$mount" ] || hdiutil detach "$mount" -quiet -force || true; rm -rf "$work"' EXIT
mkdir -p "$root/dist" "$work/files/.background"
setting() { sed -n "s/^$1  *//p" "$TOUCHOTP_NOTARY_KEY" 2>/dev/null | head -1 | tr -d '[:space:]' || true; }
# Writes the key where only this script and notarytool read it. Never to the
# screen and never into a command, where other programs could see it. It is gone
# when the script ends.
key_login() {
    local service key issuer file="$work/login/key.p8"
    service="$(setting service)"; key="$(setting key)"; issuer="$(setting issuer)"
    if [ -z "$service" ] || [ -z "$key" ] || [ -z "$issuer" ]; then
        echo "$TOUCHOTP_NOTARY_KEY must name the Keychain entry of the API key (service), its key ID (key) and the issuer ID (issuer)." >&2; exit 1
    fi
    (
        umask 077
        mkdir "$work/login"
        {
            echo "-----BEGIN PRIVATE"" KEY-----"
            security find-generic-password -s "$service" -a "$key" -w 2>/dev/null | fold -w 64
            echo
            echo "-----END PRIVATE"" KEY-----"
        } | grep . > "$file" || true
    )
    openssl pkey -in "$file" -noout > /dev/null 2>&1 || { echo "The Keychain has no usable key for the entry that $TOUCHOTP_NOTARY_KEY names." >&2; exit 1; }
    login=(--key "$file" --key-id "$key" --issuer "$issuer")
}
login=()
if [ -n "${TOUCHOTP_NOTARY_KEY:-}" ]; then key_login
elif [ -n "${TOUCHOTP_NOTARY_PROFILE:-}" ]; then login=(--keychain-profile "$TOUCHOTP_NOTARY_PROFILE"); fi
# notarytool exits 0 even when Apple rejects a file, so read the status.
notarize() {
    xcrun notarytool submit "$1" "${login[@]}" --wait | tee "$work/notary.txt"
    grep -q 'status: Accepted' "$work/notary.txt" || { echo "Apple did not accept $1" >&2; exit 1; }
}
# From here on it is a copy: install.sh has started the app once to check it, and
# macOS does not let stapler change an app that was started.
cp -Rp "$app" "$work/files/TouchOTP.app"
app="$work/files/TouchOTP.app"
# Staple the app too, so it opens offline after it is dragged out of the image.
if [ ${#login[@]} -gt 0 ]; then
    ditto -c -k --keepParent "$app" "$work/app.zip"
    notarize "$work/app.zip"
    xcrun stapler staple "$app"
fi
ln -s /Applications "$work/files/Applications"
xcrun swift "$root/Design/dmg-background.swift" "$work/files/.background/background.tiff"
chmod -R go+rX "$work/files"
hdiutil create -quiet -volname TouchOTP -srcfolder "$work/files" -fs HFS+ -format UDRW "$work/rw.dmg"
mount="$(hdiutil attach "$work/rw.dmg" -readwrite -noverify -noautoopen | sed -n 's/.*\(\/Volumes\/.*\)$/\1/p' | head -1)"
# Finder can take a moment to notice a new disk.
for _ in $(seq 1 20); do
    [ "$(osascript -e 'on run argv' -e 'tell application "Finder" to exists disk (item 1 of argv)' -e 'end run' "$(basename "$mount")")" = true ] && break
    sleep 0.5
done
osascript - "$(basename "$mount")" <<'A'
on run argv
  tell application "Finder"
    tell disk (item 1 of argv)
      open
      set w to container window
      set current view of w to icon view
      set toolbar visible of w to false
      set statusbar visible of w to false
      set bounds of w to {300, 200, 900, 600}
      set o to icon view options of w
      set arrangement of o to not arranged
      set icon size of o to 128
      set text size of o to 13
      set background picture of o to file ".background:background.tiff"
      set position of item "TouchOTP.app" to {150, 190}
      set position of item "Applications" to {450, 190}
      -- People who show hidden files would otherwise see these over the artwork.
      repeat with hiddenName in {".background", ".fseventsd", ".DS_Store", ".Trashes"}
        try
          set position of item (hiddenName as text) to {300, 1200}
        end try
      end repeat
      update without registering applications
      delay 1
      close
    end tell
  end tell
end run
A
sync
hdiutil detach "$mount" -quiet; mount=""
# install.sh --dmg has already refused a second image of one version, unless it was given --replace.
[ ! -e "$out" ] || [ -n "${TOUCHOTP_REPLACE:-}" ] || { echo "FAILED $out exists already. Run install.sh --dmg --replace to make it again." >&2; exit 1; }
rm -f "$out"
hdiutil convert "$work/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -o "$out"
case "$sign" in
"Developer ID Application"*)
    codesign --force --sign "$sign" --timestamp "$out"
    if [ ${#login[@]} -gt 0 ]; then
        notarize "$out"
        xcrun stapler staple "$out"
        spctl --assess --type open --context context:primary-signature --verbose "$out"
    else echo "Signed but not notarized. To notarize it, see the first lines of Design/dmg.sh."; fi ;;
*) echo "Not signed with an Apple Developer ID: other Macs will block this copy." ;;
esac
echo "Created $out"
