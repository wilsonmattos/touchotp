# Verification guide

## What was run here

The build workspace was Linux x86-64. The portable Swift code was compiled with Swift 6.1.2 in Swift 5 language mode, the Swift Crypto 3.6.1 implementation of the CryptoKit API, and OpenSSL for the Linux PBKDF2 test shim. The Mac build uses Apple CryptoKit and CommonCrypto directly.

- 212 checks include all 18 RFC 6238 cases, rollover, Base32, token-link parsing, invalid secret rejection, metadata search, URL parsing and host boundaries, merge handling, an independently calculated PBKDF2 vector, AES-GCM authentication, round trips and corrupted or wrong-password backups.
- Four pseudo-terminal tests cover navigation, live redisplay, Return-only copy through a fake callback, backing out, Ctrl-C, automatic timeout and restoration of terminal echo.
- An additional temporary harness exercised file creation, reopening, stale-write rejection and deletion with a software P-256 test double. The production app includes no software fallback.
- Swift frontend syntax parsing, shell syntax, C terminal compilation and plist validation were run. These do not type-check the Mac frameworks, verify a Mac build or validate device security.

## Review fixes, checked on macOS 27.2

The Mac build passes 227 checks and the four terminal tests. The real menu controller, picker and setup QR window were also run on a Mac with demo accounts and no Touch ID. A second shortcut press while the picker is open no longer opens a second one, and the search field takes focus. Issuer variants, leftover Base32 bits and vaults or backups with one odd record are covered by the portable checks. The 30-second clipboard clear, focus after a Touch ID prompt, screen scanning and the Secure Enclave still need the manual checks below.

## Login matching in 1.3

Checked decoding of a synthetic 1.2 encrypted vault payload and a 1.2 password backup using the 1.3 portable core. Verified an encrypted backup round trip with the new login match, removal of query and fragment, path boundaries, case sensitivity, ranking, matching on an alternate host, search and QR exclusion. No real user data or Apple device key was used.

Mac smoke test: edit a disposable entry, enter a test URL in Custom Login URL and confirm the saved value contains just the expected host and path. Visit that path in a supported browser and press Control–Option–O. Check its position in the results, then try a different sibling path. Confirm Command–Return has no action in the picker, Return still copies a displayed code and the browser never navigates. Clear the optional field and verify ordinary host matching remains.

## Browser enrollment checks in 1.2

Portable checks cover empty and existing accounts, exact and parent matches, lookalike hosts, a long redirect query, unsupported schemes, multiple accounts and the serialized hostname. On a Mac, open a test URL with a path, query and fragment. Use Control–Option–O, then Command–N. Try each enrollment method, checking the Host field. Canceling must leave the vault unchanged. Use the disposable QR below to save one entry. Reopen the picker to check the Add another code option. Try a search with no results and verify the option still reflects the site. Cancel before saving any duplicate secret. Inspect the saved URL through Edit account. Test Automation denied and confirm the field is empty. Never use a real sign-in link for a recorded test.

## QR checks in 1.1

The portable checks cover provisioning links, reserved characters and UTF-8, secret lengths, algorithms, periods, labels, and rejection of invalid and ambiguous inputs. Independently, three synthetic links produced by the Swift code were rendered with a separate QR library, read with ZXing and compared with PyOTP at a fixed time. All three reproduced the Swift codes. This does not test Authy itself. On macOS the installer also tests Core Image rendering through Vision using public test data.

After running doctor, use Tests/Public-demo-only.png in Preview as a harmless website stand-in. This is a PUBLIC RFC 6238 test key. Never attach it to a real account. With the image visible, use Scan QR from screen and select the white margin as well as the code. Check it identifies TouchOTP Demo and public-test@example.org. Confirm that canceling before saving adds nothing. Repeat, save the test entry, and try the QR file importer with the same image to verify duplicate protection.

Choose Show setup QR and cancel the second Touch ID prompt. No QR should appear. Repeat and approve. Verify that switching apps, Esc and the 30-second timeout each hide the QR on separate attempts. Confirm the clipboard did not change. If testing with Authy, use a disposable test entry and compare codes across a rollover. Remove test entries from both apps afterward. Test on a second display and with Screen Recording denied. If native verification fails, use a manual setup key until the issue is resolved.

## On each Mac before real accounts

1. Run `bash install.sh --test` to compile and check the Mac build without installing. The pseudo-terminal tests run when Apple's Python 3 is available. Then run `bash install.sh`. Both commands rebuild and run the portable suite.
2. From a local terminal run `~/.local/bin/otp doctor`. Two Touch ID prompts are expected. There must be no silent access to the reopened test vault. Retry and cancel authentication. Confirm cancellation gives no code. This does not touch the live file.
3. Open the menu app. For an optional disposable end-to-end test use **only** the public RFC test key below in a scratch macOS user account. It has no security value. Do not attach it to a real online account.

   Site name: Example  
   Username: demo  
   Site URL: example.org  
   Tags: test  
   Setup key: `GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ`

4. Use `otp demo`. Confirm one fingerprint prompt before showing results. Select with Return, watch the countdown and wait for a code change. The clipboard must remain unchanged until a second Return. Check that copying ordinary text afterward prevents cleanup from clearing the newer clipboard.
5. Open https://example.org in Safari or Chrome. Press Control–Option–O and grant Automation for that browser. Confirm the demo appears. Repeat on https://example.com and verify the scoped results are empty. Test Search all, the keyboard and closing on focus loss. Test a denied permission or an unsupported browser.
6. Test editing and searching the username, site name, URL, tags and notes. Add two accounts for one hostname with different keys to exercise the chooser. Confirm closing and reopening requires a new biometric prompt.
7. Export a test backup. Import with an incorrect password first. Verify that no records change. Import on the other Mac with the right password, compare codes and check that repeating the import adds no duplicates. Test a conflict by editing metadata first. Check that the original entry survives.
8. When satisfied, remove disposable records. Pilot a low-risk account with its recovery method available. Do not depend solely on this build for access.

If a build or device check fails, preserve the error text, macOS version and output of `xcrun swiftc --version`. Never share your setup QR, backup file, password, recovery codes, or screenshots containing active credentials.

## Reproducing the Linux checks

Use a disposable empty scratch folder outside the source tree with the Swift Crypto 3.6.1 source unpacked into a child folder named swift-crypto. With Swift, gcc, OpenSSL development files and Python 3 installed, run

```bash
bash Tests/linux-test.sh /path/to/scratch
python3 Tests/terminal.py /path/to/scratch/.build/debug/Check
```

The test script writes a SwiftPM project in that scratch folder. Neither the Linux shim nor downloaded Swift Crypto is linked into the Mac app.
