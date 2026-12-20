#!/bin/bash
# Runs the iPhone and iPad app with made-up accounts in the simulator, without its window.
#   bash iOS/sim.sh build
#   bash iOS/sim.sh shot <scenario> <screen> [dark] [big] [touch] [hidden] [pin] [wait=N] [look=Dark] [device='iPhone 17e']
#                                               touch: with Touch ID, as most iPads have; hidden: with Hide codes on; pin: an Access PIN is set
#   bash iOS/sim.sh ipad                        the iPad's pictures, on the largest and the smallest one
#   bash iOS/sim.sh link                        the app receives a setup link
#   bash iOS/sim.sh start <scenario> <screen> [device=NAME]   leave it running
#   bash iOS/sim.sh ready [device=NAME]         is it running?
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
usage() { sed -n '2,14s/^# \{0,1\}//p' iOS/sim.sh >&2; exit 2; }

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
launch() {          # launch <scenario> <screen> [more launch arguments]
    grep -qE "case .*\b$1\b" iOS/App/Logic/DemoServices.swift || fail "no scenario is called $1"
    grep -qE "case .*\b$2\b" iOS/App/Logic/DemoServices.swift || fail "no screen is called $2"
    local arguments=(-demo "$1" -screen "$2")
    arguments+=("${@:3}")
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
    local scenario="$1" screen="$2" name="$1-$2" wait=3 dark="" big="" model="iPhone 18 Pro" more=() word
    shift 2
    for word in "$@"; do
        case "$word" in
        dark) dark=1; name+=-dark ;;
        big) big=1; name+=-big ;;
        touch) more+=(-touch YES); name+=-touch ;;
        hidden) more+=(-hideCodes YES); name+=-hidden ;;
        pin) more+=(-pin YES); name+=-pin ;;
        wait=*) wait="${word#wait=}"; name+="-wait$wait" ;;
        look=*) more+=(-look "${word#look=}"); name+="-look${word#look=}" ;;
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
    launch "$scenario" "$screen" ${more[@]+"${more[@]}"}
    sleep "$wait"
    picture "$name"
    usual_look
}
# The largest screen and the smallest one, upright: simctl cannot turn an iPad.
ipad() {
    local model
    for model in "iPad Pro 13-inch (M5)" "iPad mini (A20 Pro)"; do
        shot full detail touch device="$model"
        shot full detail touch dark device="$model"
        shot full detail touch big device="$model"
        shot digits list touch device="$model"
        shot empty list touch device="$model"
        shot lockedOut list touch device="$model"
        shot newFace list touch device="$model"
        shot cloudReady list touch device="$model"
        shot full add touch device="$model"
        shot cloudOn settings touch device="$model"
        shot trash trash touch device="$model"
    done
}
named() {           # named [device=NAME]: sets $device
    case "${1:-}" in "") find_device "iPhone 18 Pro" ;; device=*) find_device "${1#device=}" ;; *) usage ;; esac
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
ipad) ipad ;;
start)
    [ $# = 2 ] || [ $# = 3 ] || usage
    fresh; named "${3:-}"; boot; launch "$1" "$2"
    echo "ok     start" ;;
ready)
    named "${1:-}"
    booted "$device" && running "$device" || fail "ready: the app is not running"
    echo "ok     ready" ;;
link)
    # iOS gives these links to Apple's Passwords until the person picks another
    # app in Settings, and simctl cannot make that choice. So this shows what
    # TouchOTP does with a link, not that iOS delivers it. A made-up key.
    fresh; find_device "iPhone 18 Pro"; boot
    launch full list -link 'otpauth://totp/Maple%20Demo:alex@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Maple%20Demo'
    sleep 4
    picture link ;;
stop) stop ;;
pass) build; shot full list; stop ;;
*) usage ;;
esac
