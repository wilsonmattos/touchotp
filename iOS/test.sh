#!/bin/bash
# Tests everything in iOS/App/Logic on this Mac, without a phone or a simulator.
#   bash iOS/test.sh            every test
#   bash iOS/test.sh T-46       the tests with that number; fails when there are none
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/touchotp-phone.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home"
shared=()
while IFS= read -r name; do if [ -n "$name" ]; then shared+=("Sources/$name"); fi; done < iOS/shared.txt
{
    echo 'import Foundation'
    echo '@main enum Main { @MainActor static func main() async {'
    # A test that waits for good must fail, not hang the pull request.
    echo '    Thread.detachNewThread { Thread.sleep(forTimeInterval:300); print("FAILED a test did not finish in 5 minutes"); exit(1) }'
    echo '    useOwnTemporaryFolder()'
    for f in iOS/Tests/*Tests.swift; do echo "    await $(basename "$f" .swift).run()"; done
    echo '    print("\(Checks.passed) passed, \(Checks.failed) failed")'
    echo '    exit(Checks.failed == 0 && Checks.passed > 0 ? 0 : 1)'
    echo '} }'
} > "$work/Main.swift"
# DEVELOPER_DIR is not needed here: the command line tools are enough.
# -disable-sandbox only lets the compiler expand macros inside another sandbox.
xcrun swiftc -swift-version 5 -parse-as-library -disable-sandbox -D DEBUG -D TESTING -target "$(uname -m)-apple-macos15.0" \
    "${shared[@]}" iOS/App/Logic/*.swift iOS/Tests/*.swift "$work/Main.swift" -o "$work/touchotp-phone-check"
# A home folder of its own, so no test can reach a real vault or iCloud folder, and a temporary folder of its own.
# Settings stay in memory: see UserDefaults in Tests/Support.swift.
TOUCHOTP_REPO="$PWD" TOUCHOTP_TEMP="$work" CFFIXED_USER_HOME="$work/home" "$work/touchotp-phone-check" "$@"
