# TouchOTP for macOS

Two-factor codes on your Mac, unlocked with your fingerprint. TouchOTP lives in the menu bar, finds the right code for the website in front of you, and keeps everything in one encrypted vault. It is free and open source.

- **Touch ID for every unlock.** The vault key is tied to your Mac's Secure Enclave.
- **One shortcut.** Press Control–Option–O in your browser to find the code for that site, or change the shortcut in Settings.
- **Add a code in seconds.** Drag a box around the QR code on your screen, or paste a setup key.
- **Works with your other Macs.** Optional encrypted backup and sync through your own iCloud Drive, with 30 days of copies.
- **No account and no server of ours.**

## Install

You need an Apple silicon Mac with Touch ID and macOS 13 or newer. Scanning a QR code from the screen needs macOS 14.

1. Download the **TouchOTP .dmg** file from the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest). You do not need the source code files listed beside it.
2. Open it and drag TouchOTP onto **Applications**.
3. Open TouchOTP, then click the shield in the menu bar to add an account.

The app is signed by Rapid Crush, Inc. and checked by Apple. TouchOTP has not had an independent security audit.

**Before you rely on it:** keep your current authenticator until a TouchOTP code has signed you in, save each site's recovery codes, and turn on iCloud Backup & Sync or export a backup. There is no password that opens the vault if Touch ID or your Mac is lost.

## Build it yourself

You need recent Apple Command Line Tools (run `xcode-select --install`). There are no third-party packages. In the project folder run

```bash
bash install.sh
~/.local/bin/otp doctor
```

The installer builds for your Mac, runs the tests, signs the app and puts it in Applications, which needs an administrator account but no sudo. It also adds the `otp` command in ~/.local/bin, which the downloaded app does not include. `bash install.sh --test` builds and tests without installing, and `--dmg` makes a disk image in `dist/`.

`otp doctor` checks Touch ID with a public demo code in a throwaway vault. Expect two Touch ID requests. **Stop if it opens without your fingerprint or if the test fails.**

Your build is signed for your Mac only, so macOS may ask for browser and screen access again after each rebuild, and new Macs ask for the backup password instead of connecting by iCloud Keychain. Set TOUCHOTP_SIGN_IDENTITY to use your own signing identity. If `otp` is not found, add `export PATH="$HOME/.local/bin:$PATH"` to ~/.zshrc.

## Daily use

| Command | Result |
| --- | --- |
| `otp` or `otp list` | Show all accounts after Touch ID |
| `otp git work` | Match both terms across all metadata |
| `otp search export` | Search a word that is also a command |
| `otp vault` | See every account in one window, then choose one to copy, edit, show its setup QR or remove it. Choosing one asks for Touch ID again |
| `otp add` | Open a secure setup-key field and metadata form |
| `otp scan` | Drag a box around an on-screen setup QR (macOS 14+) |
| `otp show-qr [words]` | Select an existing account and reveal its setup QR |
| `otp qr` | Choose a local QR image containing one TOTP link |
| `otp edit` | Pick an account and change searchable metadata |
| `otp remove` | Pick and confirm local removal |
| `otp export` / `otp import` | Transfer an encrypted backup using native dialogs |
| `otp menu` | Start the menu bar app |
| `otp doctor` | Run an isolated device and clipboard check |

In Terminal use ↑/↓ or j/k, ←/→ to page, and 1–9 to view a row on the current page. Return on a row also opens it. **Only Return on the live code copies it.** The timer updates as the code rolls over. Press b to go back, Esc or q to exit. The picker closes after 60 seconds. Start another search to authenticate again. During an open picker session you can switch between accounts without a second fingerprint check. Use a local, unshared terminal. Avoid session logging, shared tmux sessions and screen recordings. Search terms typed as shell arguments can remain in history. Use the panel to search privately.

In the menu bar, click the shield for account actions. Each account shows a colored letter until you give it an icon: open it in the vault, click the icon and paste a picture, an image file or an app, the way a Get Info window works. **Get from website** asks that account's own website once. **Show website icons** in Settings does it whenever you add or edit an account. It is on by default. It asks the account's full hostname first, then each parent domain up to the main one, and stops at the first icon. Turn it off and TouchOTP makes no network requests of its own, apart from that button. No icon service is used, and icons are stored inside the encrypted vault. **Settings** has the keyboard shortcut (Control–Option–O unless you change it), Light, Dark or Match System, the Dock icon (on by default; clicking it opens the code finder) and Start at login. **Open vault** lists every account after one Touch ID check. The list holds names only. Choosing an account asks for Touch ID again, then shows its code with Edit, Show setup QR and Remove. To launch at login, turn on Start at login in Settings. To change the setup secret, add the replacement with a distinguishing tag, test it, then remove the old entry. Backups should be refreshed after changes.

## Add an account from a website

1. On the site's security page, choose **Authenticator app** and leave its setup QR visible. The scanner accepts standard TOTP enrollment codes. Login, passkey, payment and device-pairing QRs won't work.
2. With the site in front press **Control–Option–O**. Choose **Add code** (or **Add another code**) → **Scan QR from screen**. To skip automatic hostname detection, click the TouchOTP menu bar shield → **Scan QR from screen** instead. You can also run `otp scan` with the terminal beside the browser. Drag a box around one QR including its white border. Esc or right-click cancels. The app uses ScreenCaptureKit once, then decodes the selected area locally with Vision. It does not save a screenshot or send it to the clipboard. No browser Automation access is required for scanning.
3. First scan only, macOS may ask for Screen Recording access. Allow the requesting app under System Settings → Privacy & Security → Screen & System Audio Recording (called Screen Recording on earlier systems). Quit and reopen the requesting app and retry. Prefer the menu bar route so the permission is requested from the dedicated app. This is a broad OS permission. You may revoke it after enrollment. On macOS 13 or if you prefer not to grant permission, use the site's “Can't scan?” manual key in `otp add` or use `otp qr` with an existing image.
4. Review the issuer, username and hostname. The shortcut fills the host automatically for supported browsers. If you started from the menu or Terminal, enter the sign-in hostname manually. Save and authenticate with Touch ID. Use Find a code, select the account, and enter the displayed code on the original website to finish enrollment. Save recovery codes separately and refresh your encrypted backup.

## Show an existing account in Authy or another authenticator

Open the shield → **Open vault**, choose the account and click **Show setup QR…**, or use `otp show-qr github` with optional search terms. You can also click **Show setup QR…** below the live code in the Mac panel. Unlock the selector, choose the correct account, confirm the reusable-secret warning, and authenticate again. Canceling the second prompt should leave the QR hidden. A fresh vault opening is required and the selected entry must still match.

On your iPhone, open Authy → red **+** → **Scan QR Code**. Scan the Mac window and save the account. Check both apps show the same code at the same time, away from rollover. Some apps ignore nondefault periods, algorithms or digit counts. If they disagree, keep the original entry and verify the settings before relying on the new one.

The QR is generated locally from the active TOTP secret and settings. Its labels use the site and username, with colons changed to hyphens and “Account” substituted for a missing username. Tags, URL field and notes are omitted. There is no export to a file, terminal or clipboard from the reveal panel. Press **Hide now**, Return or Esc. It also closes on loss of focus or after 30 seconds.

**Keep the QR private.** Closing the window does not revoke a captured QR. Anyone who records or photographs it can generate future codes. Stop screen sharing and recording first. macOS cannot guarantee that other software won't capture the window. If exposed, rotate the authenticator secret on the original website and re-enroll your devices. Deleting a copy in an app does not revoke the other copies. The website does not need to be involved to add another copy as long as it still accepts that same TOTP secret.

## Browser shortcut

### Adding codes

Use **Control–Option–O** on the website with the menu app running. Choose **Add code** for a new site, or **Add another code** alongside existing matches. Press **Command–N** in the list to start adding. When the list is empty, Return works too. Choose **1** to scan the screen (macOS 14+), **2** for a QR image or **3** for a setup key or link. Esc returns to the list. Saving requires Touch ID. A first-time user can reach the add option with no vault yet.

The add form remembers the host at shortcut time, even if the tab changes or you search all accounts. Only the hostname goes into the URL field. For example, “https://login.team.example.org:8443/verify?state=123#step” becomes “login.team.example.org”. The scheme, port, path, query and fragment are discarded. A pasted replacement in the Host field is cleaned the same way. The QR issuer remains the site name when supplied.

If the setup and sign-in pages use different subdomains, you can correct the hostname before saving. Choose a shared parent domain only if you trust its subdomains. Use usernames and tags for accounts that share a host. Unsupported tabs and denied browser access leave the Host field blank for manual entry. Existing vault records and standalone manual URL fields are unchanged.

### Optional Custom Login URL

In Add account or Edit account, enter a stable alternate login host or host and path. Leave this field blank for the original behavior. The field is for local matching and text search only. TouchOTP never opens the URL, fetches it or submits a form. There is no Command–Return action. Regular Return on a displayed code still copies it.

For example, a record for **example.com** can include **sso.example.net/Team**. It matches that exact additional hostname at /Team and /Team/mfa, but not /Teamwork or /team. Matching uses case-sensitive path segments. Exact custom paths rank first, then the longest matching parent path, a custom hostname alone, the primary hostname and finally its parent-domain matches. The custom hint is additive. Other entries matching the primary hostname remain available.

The field is never filled from browsing activity. Only a manually supplied hostname and optional path are stored. An HTTP or HTTPS prefix, port, query parameters, fragment and trailing slash are removed. Avoid putting private identifiers or secrets in the path. The value is encrypted with the account and included in encrypted backups. It is omitted from setup QRs. Upgrade each Mac before editing or re-exporting newer entries, since older versions may discard the optional field when saving.

### Finding codes

1. Set **Site URL** to the sign-in host or parent domain for each relevant account. For example, use `github.com` to cover `github.com` and `login.github.com`. Avoid broad shared domains. The primary Site URL matches by hostname, ignoring the path and port. Usernames alone do not associate an account with a site.
2. With the menu app running and the browser in front, press **Control–Option–O**. Approve the macOS Automation request for that browser if desired. The app requests the front tab URL once, compares the hostname and path locally and does not save browser history. Recheck System Settings → Privacy & Security → Automation if permission is denied or after a rebuild.
3. Authenticate, review the hostname and choose from the matching accounts. Exact host matches rank ahead of eligible parent domains in the initial list. Click or press Return to view a code. Press Return again to copy, then paste manually with Command–V. Use the back arrow or Delete to return. Esc closes the panel.
4. An unrelated site yields an empty list until you choose **Search all**. Unsupported browsers, internal tabs and denied Automation permission fall back to manual search with an explicit label. The menu's Find command always searches all accounts.

The scripts target Safari, Safari Technology Preview, Chrome, Chrome Beta, Edge, Brave, Chromium, Vivaldi and Arc using their AppleScript interfaces. Browser builds vary. Firefox has no adapter in this version. No browser extension, Accessibility permission, background monitoring or automatic form submission. The active tab can change after detection. Check the address again before pasting. Site filtering is a convenience, not phishing protection.

## iCloud backup and several Macs

In **Settings → iCloud Backup & Sync** choose **Turn On** and use Touch ID. From then on each change updates an encrypted file in iCloud Drive → TouchOTP. On another Mac signed in to the same Apple account, install TouchOTP and choose **Connect**. The backup password that locks the files travels through iCloud Keychain, so there is nothing to type. Turn on **Passwords & Keychain** in your iCloud settings on each Mac for this. If you build TouchOTP yourself, or keep iCloud Keychain off, you type the password once instead. **Show Backup Password** displays it, and a copy in your password manager is what saves you if you lose your Apple account. Accounts are combined, and adds, edits and removals reach the other Macs the next time each one is unlocked. TouchOTP also keeps a dated copy in the History folder for each day with changes, up to the newest 30. To bring back an account, use **Import encrypted backup** and pick a day. Missing accounts are added, and ones you have changed since then appear a second time for you to compare. Each Mac still needs its own Touch ID. Nobody can reset the password. The rules are in [Design/SYNC.md](Design/SYNC.md).

## Encrypted transfer to your other Mac

1. On the first Mac run `otp export`. Choose a new file ending in .touchotp. Use a unique 32-character random password from a password manager. The app enforces a minimum of 24 characters after trimming and at least 10 distinct characters. Length and variety alone cannot ensure randomness.
2. Store the password separately. The export is decrypted and compared in memory, written without overwriting another file, then read back for verification. There is no password reset.
3. Transfer only the encrypted .touchotp file, for example with AirDrop. Install and run doctor on the second Mac. Run `otp import`, select the backup, enter its password and authenticate locally. Confirm the number of additions. The destination creates or reuses its own Secure Enclave key.
4. Compare codes on both Macs away from a rollover and test a login. Exact duplicates are skipped. Changed entries, including rotations or changed metadata, are retained alongside existing versions. Review before removing any duplicates. This is a snapshot, not live synchronization. Keep current backups and each site's recovery codes in a separate safe location.

The live file at ~/Library/Application Support/TouchOTP/vault.v1 is device-bound. Copying it to another Mac is not a recovery strategy. Losing access to the device or its key can strand the data without a password backup.

## Security decisions

* All metadata and secrets are encrypted together. Apple CryptoKit performs AES-256-GCM using a key derived by HKDF-SHA256 from Secure Enclave P-256 key agreement. The local envelope includes the hardware-wrapped private key representation and a public peer key. The plaintext private key is never requested. Apple controls biometric authorization of the private operation. The app never handles fingerprint data.
* A fresh LAContext is created for each vault opening. The biometric rule is `.biometryAny` plus `.privateKeyUsage`, with no configured password or Watch alternative. Fingerprint changes do not intentionally invalidate access. Anyone enrolled for your Mac user can unlock it. Keep the Mac login secure.
* Backups use independent AES-256-GCM encryption with a random 32-byte salt, PBKDF2-HMAC-SHA256 with 1,200,000 iterations, NFC-normalized UTF-8 password bytes and a random nonce. The authenticated header fixes the format version and salt. This prevents silent tampering, but cannot stop someone with a copy trying weak passwords offline.
* Copying marks the pasteboard local-only, transient and concealed. A short-lived helper attempts to clear the copied value after 30 seconds, provided the pasteboard is unchanged. The full 30 seconds leaves time to paste a code copied just before rollover, though a site may refuse an expired code. The cleanup is best effort. Clipboard history tools can ignore markers and other local processes may read the code. Exclude the app from clipboard managers. Never put setup secrets or backup passwords in shell arguments.
* Decrypted accounts exist in application memory during use. Swift does not guarantee wiping all copies. The 60-second limit applies to the picker, not editing and file dialogs. Close dialogs before leaving your Mac. A compromised login, malware, clipboard monitoring, screen capture and a malicious replacement app are outside this design's protection. Use separate factors for sensitive administrator accounts.
* Released downloads are signed with an Apple Developer ID, use the hardened runtime and are notarized by Apple. A build of your own is signed only for your Mac.

See [Authy migration](AUTHY.md) for enrollment and [Testing](TESTING.md) for the Mac checklist. To uninstall, quit TouchOTP, remove its optional login item and move the app and launcher to Trash. Preserve the separate vault directory unless you have verified another sign-in method and intentionally want to erase it.

## License

[MIT](LICENSE). Copyright (c) 2026 Rapid Crush, Inc. Free to use, change and share, with no warranty.

TouchOTP is an independent project, not affiliated with or endorsed by Apple. Touch ID is a trademark of Apple Inc.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and report security problems [privately](SECURITY.md).
