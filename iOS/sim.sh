#!/bin/bash
# Runs the iPhone app with made-up accounts in the simulator, without its window.
#   bash iOS/sim.sh build
#   bash iOS/sim.sh shot <scenario> <screen> [dark] [big] [wait=N] [look=Dark] [device='iPhone 17e']
#   bash iOS/sim.sh link                        the app receives a setup link
#   bash iOS/sim.sh start <scenario> <screen>   leave it running
#   bash iOS/sim.sh ready                       is it running?
#   bash iOS/sim.sh stop
#   bash iOS/sim.sh pass                        build, one picture, stop
# Scenarios and screens are in iOS/App/Logic/DemoServices.swift. Pictures go to
# .build/shots. A picture proves nothing until somebody has looked at it.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
id=com.rapidcrush.touchotp
dir=.build/sim                  # what this script built and started
shots=.build/shots
app="$dir/Build/Products/Debug-iphonesimulator/TouchOTP.app"
mkdir -p "$dir" "$shots"
fail() { echo "FAILED $1" >&2; exit 1; }
usage() { sed -n '2,12s/^# \{0,1\}//p' iOS/sim.sh >&2; exit 2; }

# One at a time: two pictures at once would show each other's app.
if [ -z "${TOUCHOTP_SIM_TURN:-}" ]; then
    status=0
    TOUCHOTP_SIM_TURN=1 lockf -k -t 900 "${TMPDIR:-/tmp}/touchotp-sim.lock" bash iOS/sim.sh "$@" || status=$?
    if [ "$status" = 75 ]; then fail "another run of sim.sh did not finish in 15 minutes"; fi
    exit "$status"
fi

build() {
    if ! xcodebuild -project iOS/TouchOTP.xcodeproj -scheme TouchOTP -configuration Debug -sdk iphonesimulator \
        -destination 'generic/platform=iOS Simulator' -derivedDataPath "$dir" CODE_SIGNING_ALLOWED=NO \
        OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' build > "$dir/build.log" 2>&1; then
        grep -E 'error:|BUILD FAILED' "$dir/build.log" | sort -u | head -20 >&2 || true
        fail "build: the whole log is in $dir/build.log"
    fi
    touch "$dir/built"
    echo "ok     build"
}
# Never take a picture of old code.
fresh() {
    if [ ! -d "$app" ] || [ ! -f "$dir/built" ] ||
       [ -n "$(find iOS/App iOS/Config iOS/TouchOTP.xcodeproj Sources -type f -newer "$dir/built" ! -path '*/xcuserdata/*' ! -name .DS_Store | head -1)" ]; then build; fi
}
find_device() {     # find_device <name>: sets $device
    device="$(xcrun simctl list devices available | awk -v name="$1" '
        { line = $0; sub(/^ +/,"",line) }
        index(line,name " (") == 1 && match(line,/[0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+/) { print substr(line,RSTART,RLENGTH); exit }')"
    [ -n "$device" ] || fail "no simulator is called $1"
}
# The whole answer is read before searching: grep -q would break the pipe.
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
booted() { has "$(xcrun simctl list devices booted)" "$1"; }
running() { has "$(xcrun simctl spawn "$1" launchctl list 2>/dev/null || true)" "UIKitApplication:$id["; }
boot() {
    if ! booted "$device"; then
        xcrun simctl boot "$device" || fail "the simulator did not start"
        echo "$device" >> "$dir/started"
    fi
    xcrun simctl bootstatus "$device" > "$dir/boot.log" 2>&1 || fail "the simulator did not finish starting"
}
launch() {          # launch <scenario> <screen> [look] [link]
    grep -qE "case .*\b$1\b" iOS/App/Logic/DemoServices.swift || fail "no scenario is called $1"
    grep -qE "case .*\b$2\b" iOS/App/Logic/DemoServices.swift || fail "no screen is called $2"
    local arguments=(-demo "$1" -screen "$2")
    if [ -n "${3:-}" ]; then arguments+=(-look "$3"); fi
    if [ -n "${4:-}" ]; then arguments+=(-link "$4"); fi
    # Every start is a first start, so no picture depends on the one before it.
    xcrun simctl uninstall "$device" "$id"
    xcrun simctl install "$device" "$app"
    xcrun simctl launch --terminate-running-process "$device" "$id" "${arguments[@]}" > "$dir/launch.log" 2>&1 ||
        { cat "$dir/launch.log" >&2; fail "the app did not start"; }
}
picture() {         # picture <name>
    local file="$shots/$1.png"
    rm -f "$file"
    running "$device" || fail "the app is not running, so there is nothing to see"
    xcrun simctl io "$device" screenshot --type=png "$file" > "$dir/picture.log" 2>&1 || { cat "$dir/picture.log" >&2; fail "no picture"; }
    [ -s "$file" ] || fail "the picture is empty"
    echo "$file"
}
usual_look() {      # also after a failure
    trap - EXIT
    xcrun simctl ui "$device" appearance "$old_look" || true
    xcrun simctl ui "$device" content_size "$old_size" || true
}
shot() {
    [ $# -ge 2 ] || usage
    local scenario="$1" screen="$2" name="$1-$2" wait=3 look="" dark="" big="" model="iPhone 18 Pro" word
    shift 2
    for word in "$@"; do
        case "$word" in
        dark) dark=1; name+=-dark ;;
        big) big=1; name+=-big ;;
        wait=*) wait="${word#wait=}"; name+="-wait$wait" ;;
        look=*) look="${word#look=}"; name+="-look$look" ;;
        device=*) model="${word#device=}"; name+="-$(printf %s "$model" | tr ' ' '_')" ;;
        *) usage ;;
        esac
    done
    case "$wait" in ''|*[!0-9]*) usage ;; esac
    fresh
    find_device "$model"
    boot
    old_look="$(xcrun simctl ui "$device" appearance)"
    old_size="$(xcrun simctl ui "$device" content_size)"
    trap usual_look EXIT
    xcrun simctl ui "$device" appearance "$([ -n "$dark" ] && echo dark || echo light)"
    xcrun simctl ui "$device" content_size "$([ -n "$big" ] && echo accessibility-extra-extra-extra-large || echo large)"
    launch "$scenario" "$screen" "$look"
    sleep "$wait"
    picture "$name"
    usual_look
}
stop() {
    local each
    if [ ! -f "$dir/started" ]; then echo "ok     nothing to stop"; return; fi
    while IFS= read -r each; do
        if booted "$each"; then xcrun simctl shutdown "$each"; fi
    done < "$dir/started"
    rm -f "$dir/started"
    echo "ok     stop"
}

word="${1:-}"
if [ $# -gt 0 ]; then shift; fi
case "$word" in
build) build ;;
shot) shot "$@" ;;
start)
    [ $# = 2 ] || usage
    fresh; find_device "iPhone 18 Pro"; boot; launch "$1" "$2"
    echo "ok     start" ;;
ready)
    find_device "iPhone 18 Pro"
    booted "$device" && running "$device" || fail "ready: the app is not running"
    echo "ok     ready" ;;
link)
    # iOS gives these links to Apple's Passwords until the person picks another
    # app in Settings, and simctl cannot make that choice. So this shows what
    # TouchOTP does with a link, not that iOS delivers it. A made-up key.
    fresh; find_device "iPhone 18 Pro"; boot
    launch full list "" 'otpauth://totp/Maple%20Demo:alex@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Maple%20Demo'
    sleep 4
    picture link ;;
stop) stop ;;
pass) build; shot full list; stop ;;
*) usage ;;
esac
