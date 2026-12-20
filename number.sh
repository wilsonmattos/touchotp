# The version and the build number of TouchOTP, for install.sh and iOS/archive.sh. Sourced by them, not run.
#
# The version is CFBundleShortVersionString in Resources/Info.plist, three parts such as 2.5.0, set by hand. The
# iPhone project names it again as MARKETING_VERSION in Debug and Release, and `bash iOS/check.sh version` compares
# the two. It changes only when the owner says so.
#
# The build number is the day of the build on this Mac, in New York time, and a serial of two digits: YYYYMMDDNN,
# such as 2026122001 for the first signed build of 2026-12-20. The serial starts at 01 each day and stops at 99.
# Apple compares CFBundleVersion as a number, so it has to rise with every build that is sent; 2026122001 is far
# below 2^31 (2147483647), the largest number Apple's tools take, and so is every number until the year 21474.
# Sparkle compares it too, so a copy with the build number 32 (2.0.32) is offered every number made here.
#
# Only signed builds take a number, and each is written into dist/builds.txt at the moment it is chosen, under a
# lock, so builds that start together get different numbers (reserve_number):
#   <number> <version> <commit> <app> <time>
# A number is never taken twice, with one exception: the iPhone and iPad app and the Mac app built from one commit
# share it, so the second script finds the number of the first one there. The numbers that exist are read from that
# record, from the builds in dist/ios, from the Mac disk images and the appcast in dist, of this worktree and of
# the main checkout, and the last build that was sent before this scheme (32, version 2.0.32) is the floor. A new
# number must be higher than all of them.
#
# Trial builds without a signature take the number of commits instead, and are never written down.

number_floor=32                                 # the last build TouchOTP sent before the day numbers: 2.0.32
number_zone="${TOUCHOTP_NUMBER_ZONE:-America/New_York}"
number_root="${TOUCHOTP_NUMBER_ROOT:-}"         # tests: one folder in place of the worktree and the main checkout

number_fail() { echo "FAILED $1" >&2; exit 1; }

# The dist folders to look in, once each.
number_places() {
    if [ -n "$number_root" ]; then echo "$number_root/dist"; return; fi
    local here main
    here="$(pwd -P)/dist"
    main="$(cd "$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")" && pwd -P)/dist"
    echo "$here"
    [ "$main" = "$here" ] || echo "$main"
}
# One record for every checkout: the main checkout's, where the lock is too, so no worktree misses another's numbers.
number_record() {
    if [ -n "$number_root" ]; then echo "$number_root/dist/builds.txt"; return; fi
    echo "$(cd "$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")" && pwd -P)/dist/builds.txt"
}

# project_version [commit]: the version as Resources/Info.plist says it, at that commit or in the file as it is.
project_version() {
    local line
    if [ -n "${1:-}" ]; then line="$(git show "$1:Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null || true)"
    else line="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist 2>/dev/null || true)"; fi
    [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || number_fail "\"$line\" is not a version. Resources/Info.plist must say three parts, such as 2.5.0."
    echo "$line"
}

# Every build number that exists, one per line: in the record, in the about.txt of each iPhone build and in the
# names of older builds (dist/ios/2.0.32 and TouchOTP-2.0.32.dmg were build 32), and in the appcast.
numbers_found() {
    local place each name
    echo "$number_floor"
    while IFS= read -r place; do
        [ -f "$place/builds.txt" ] && awk '$1 ~ /^[0-9]+$/ { print $1 }' "$place/builds.txt"
        [ -f "$place/appcast.xml" ] && sed -n 's/.*<sparkle:version>\([0-9][0-9]*\)<\/sparkle:version>.*/\1/p' "$place/appcast.xml"
        for each in "$place"/ios/* "$place"/TouchOTP-*.dmg; do
            [ -e "$each" ] || continue
            [ -d "$each" ] && [ -f "$each/about.txt" ] && sed -n 's/^build  *\([0-9][0-9]*\)$/\1/p' "$each/about.txt"
            name="$(basename "$each" .dmg)"; name="${name#TouchOTP-}"
            if [[ "$name" =~ ^[0-9]+\.[0-9]+\.([0-9]+)$ ]]; then echo "${BASH_REMATCH[1]}"; fi
            if [[ "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+-([0-9]+)$ ]]; then echo "${BASH_REMATCH[1]}"; fi
        done
    done < <(number_places)
    return 0
}

# Apple takes no build number of 2^31 or more, so the early unsent builds that were named after the minute
# (dist/ios/202612171545) cannot have been accepted, and do not count.
known_numbers() { numbers_found | awk '$1 + 0 < 2147483647'; }

# recorded_number <commit> <version>: the number that a signed build of this commit and version took already.
recorded_number() {
    local place
    while IFS= read -r place; do
        [ -f "$place/builds.txt" ] && awk -v c="$1" -v v="$2" '$3 == c && $2 == v { print $1; exit }' "$place/builds.txt"
    done < <(number_places) | awk 'NR == 1'
}

# pick_number <commit> <version>: the number a new signed build would take. Reads only.
pick_number() {
    local found today highest serial
    today="${TOUCHOTP_TODAY:-$(TZ="$number_zone" date +%Y%m%d)}"
    [[ "$today" =~ ^[0-9]{8}$ ]] || number_fail "\"$today\" is not a day."
    highest="$(known_numbers | sort -n | tail -1)"
    serial="$(known_numbers | awk -v d="$today" 'length($1) == 10 && substr($1,1,8) == d { n = substr($1,9,2)+0; if (n > m) m = n } END { print m+1 }')"
    [ "$serial" -le 99 ] || number_fail "99 builds were made on $today already. The next one has to wait for tomorrow."
    found="$today$(printf '%02d' "$serial")"
    [ "$found" -gt "$highest" ] || number_fail "the next build number $found is not higher than $highest, which exists already. Check the clock of this Mac."
    echo "$found"
}

# next_number <commit> <version>: the number of the next signed build of this commit, for `version` and for tests.
# Writes nothing, so two of them at the same time can say the same; a build takes its number with reserve_number.
next_number() {
    local found
    found="$(recorded_number "$1" "$2")"
    if [ -n "$found" ]; then echo "$found"; return; fi
    pick_number "$1" "$2"
}

# One lock for every checkout of this project on this Mac: the dist folder of the main checkout. A build that
# died while holding it is not waited for longer than two minutes.
number_lock_dir() { if [ -n "$number_root" ]; then echo "$number_root/dist/.number.lock"; else echo "$(number_places | tail -1)/.number.lock"; fi; }
number_lock() {
    local lock waited=0 age
    lock="$(number_lock_dir)"
    mkdir -p "$(dirname "$lock")"
    until mkdir "$lock" 2>/dev/null; do
        age=$(( $(date +%s) - $(stat -f %m "$lock" 2>/dev/null || date +%s) ))
        if [ "$age" -gt 120 ]; then rmdir "$lock" 2>/dev/null || true; continue; fi
        waited=$((waited + 1))
        [ "$waited" -le 600 ] || number_fail "another build has held $lock for a minute. If no build is running, remove that folder."
        sleep 0.1
    done
}

# reserve_number <commit> <version> <app>: the number for a signed build of this commit, written down at once.
# Choosing and writing down are one step under the lock, so builds that start together get different numbers.
# The Mac app and the iPhone app of one commit find the number of the first one and share it. A build that
# fails afterwards keeps its number, and so does its next try; a gap is fine, a number is never used twice.
reserve_number() {
    (
        number_lock
        trap 'rmdir "$(number_lock_dir)" 2>/dev/null || true' EXIT
        local found record
        found="$(recorded_number "$1" "$2")"
        if [ -z "$found" ]; then
            found="$(pick_number "$1" "$2")" || exit 1
            record="$(number_record)"
            mkdir -p "$(dirname "$record")"
            echo "$found $2 $1 $3 $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$record"
        fi
        echo "$found"
    )
}

# A trial build without a signature: the number of commits, never written down.
trial_number() { git rev-list --count "${1:-HEAD}"; }
