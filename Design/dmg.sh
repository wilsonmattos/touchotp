#!/bin/bash
# Called by install.sh --dmg with a built, signed app. Makes dist/TouchOTP-<version>.dmg
# with a window that says to drag the app onto Applications.
set -euo pipefail
app="$1"; sign="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
out="$root/dist/TouchOTP-$version.dmg"
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp-dmg.XXXXXXXX")"
mount=""
trap '[ -z "$mount" ] || hdiutil detach "$mount" -quiet -force || true; rm -rf "$work"' EXIT
mkdir -p "$root/dist" "$work/files/.background"
# notarytool exits 0 even when Apple rejects a file, so read the status.
notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$TOUCHOTP_NOTARY_PROFILE" --wait | tee "$work/notary.txt"
    grep -q 'status: Accepted' "$work/notary.txt" || { echo "Apple did not accept $1" >&2; exit 1; }
}
# Staple the app too, so it opens offline after it is dragged out of the image.
if [ -n "${TOUCHOTP_NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$app" "$work/app.zip"
    notarize "$work/app.zip"
    xcrun stapler staple "$app"
fi
cp -Rp "$app" "$work/files/"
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
rm -f "$out"
hdiutil convert "$work/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -o "$out"
case "$sign" in
"Developer ID Application"*)
    codesign --force --sign "$sign" --timestamp "$out"
    if [ -n "${TOUCHOTP_NOTARY_PROFILE:-}" ]; then
        notarize "$out"
        xcrun stapler staple "$out"
        spctl --assess --type open --context context:primary-signature --verbose "$out"
    else echo "Signed but not notarized. Set TOUCHOTP_NOTARY_PROFILE to notarize."; fi ;;
*) echo "Not signed with an Apple Developer ID: other Macs will block this copy." ;;
esac
echo "Created $out"
