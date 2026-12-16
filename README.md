<p align="center"><img src="Design/icon-a.svg" width="128" alt="TouchOTP icon: a white shield with a fingerprint"></p>

<h1 align="center">TouchOTP</h1>

<p align="center">Two-factor codes on your Mac, unlocked with your fingerprint.<br>
<b>A menu bar app and a command-line tool in one.</b><br>
<a href="https://github.com/wilsonmattos/touchotp/releases/latest"><b>Download for Mac</b></a></p>

TouchOTP keeps the codes you need to sign in to websites. It is free, open source, and has no account to create. Use it whichever way you like, because both share the same vault and the same Touch ID:

| | Graphical app (GUI) | Command line (CLI) |
| --- | --- | --- |
| **Where** | The menu bar, the Dock and your browser | Terminal, with the `otp` command |
| **Get a code** | Press Control–Option–O on a sign-in page | Type `otp github` |
| **Best for** | Everyday sign-ins, scanning QR codes, settings | Staying on the keyboard |
| **Guide** | [Start with the app](#add-your-first-account) | [Start in Terminal](#using-touchotp-in-terminal) |

**The app**

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/find-a-code-dark.png"><img src="Design/screenshots/find-a-code.png" width="530" alt="The code finder, listing accounts with their icons"></picture>

**The command line**

```text
$ otp github
TouchOTP   1 / 1

 1  GitHub  ·  alex@example.com  ·  Work  ·  github.com

↑ ↓  Move    1–1 or Return  View    Esc  Close
```

- **Touch ID every time.** Your accounts are encrypted with a key held by your Mac's security chip.
- **Finds the right code.** It matches the website in front of you.
- **Adds accounts quickly.** Drag a box around a QR code on your screen, pick an image, or paste a key.
- **Works with your other Macs.** Optional encrypted backup and sync through your own iCloud, with 30 days of copies.
- **Works offline.** Codes never need the internet.

**Contents:** [Install](#install) · [First account](#add-your-first-account) · [Get a code](#get-a-code) · [The vault](#the-vault) · [Icons](#account-icons) · [Settings](#settings) · [iCloud and other Macs](#icloud-backup-and-several-macs) · [Backups](#backups-you-keep-yourself) · [Phone](#put-an-account-on-your-phone) · [Terminal](#using-touchotp-in-terminal) · [Troubleshooting](#troubleshooting) · [Security](#security-decisions) · [Build it yourself](#build-it-yourself)

## Install

You need an Apple silicon Mac with Touch ID and macOS 13 or newer. Scanning a QR code from your screen needs macOS 14.

1. Open the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest) and download the **TouchOTP .dmg** file. You can ignore the source code files beside it.
2. Open the file and drag TouchOTP onto **Applications**.
3. Open TouchOTP. A **shield** appears in the menu bar, and an icon appears in the Dock.

The app is signed by Rapid Crush, Inc. and checked by Apple.

**To update,** quit TouchOTP from the shield, then install the new version the same way and choose **Replace**. Your accounts and settings stay. The version you have is at the bottom of the shield menu.

> [!IMPORTANT]
> Keep your current authenticator until a TouchOTP code has signed you in, and save each site's recovery codes. Then turn on [iCloud Backup & Sync](#icloud-backup-and-several-macs) or [export a backup](#backups-you-keep-yourself). If Touch ID or your Mac is lost, nothing else opens your accounts.

### The shield menu

| Menu item | What it does |
| --- | --- |
| **Find a code** | Search all your accounts and copy a code |
| **Open vault** | See every account, then open one to edit, share or remove it |
| **Add account** | Type or paste a setup key |
| **Scan QR from screen** | Drag a box around a QR code you can see |
| **Add from QR image** | Pick a saved picture of a QR code |
| **Export encrypted backup** | Save all accounts to a file with a password |
| **Import encrypted backup** | Add accounts from a backup file |
| **Settings…** | Appearance, shortcut, icons, iCloud and more |

## Add your first account

Websites call this two-factor authentication, 2FA, or an authenticator app. You usually find it under the site's security settings.

1. On the website, choose **Authenticator app** and leave its QR code on the screen.
2. Press **Control–Option–O**. The first time, macOS asks to let TouchOTP control your browser. Allow it, so TouchOTP can read the website's address.
3. Choose **Add code**, then **Scan QR from screen**.

   <picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/add-code-dark.png"><img src="Design/screenshots/add-code.png" width="530" alt="Three ways to add a code: scan the screen, choose an image, or enter a key"></picture>

4. The first time, macOS also asks for **Screen Recording** access. Allow it, quit and reopen TouchOTP, and start again from step 2.
5. Drag a box around the QR code, including its white border. Press Esc to cancel.
6. Check the name and username, then choose **Save** and use Touch ID.
7. Get the code from TouchOTP, as described below, and enter it on the website to finish.

TouchOTP reads the selected area once, on your Mac. It saves no picture and sends nothing anywhere.

### Other ways to add an account

- **A setup key.** If the site offers "Can't scan?", copy its key and choose **Add account** from the shield. This needs no extra permissions and works on macOS 13.
- **A picture.** Choose **Add from QR image** and pick a PNG, JPEG, TIFF or HEIC file. Delete the picture afterward, because anyone who has it can make your codes.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/add-account-dark.png"><img src="Design/screenshots/add-account.png" width="540" alt="The Add account form"></picture>

| Field | What to enter |
| --- | --- |
| **Site name** | Anything you will recognize, such as GitHub |
| **Username** | Helps when you have several accounts on one site |
| **Site URL** or **Host** | The sign-in address, such as `github.com`. This is how TouchOTP matches the website in front of you |
| **Custom Login URL** | Optional. A second address, for sites that sign in somewhere else. See [Custom login addresses](#custom-login-addresses) |
| **Tags** and **Notes** | Optional. You can search for both |
| **Setup key** | The key from the website, or a full `otpauth://totp/` link |
| **Algorithm, Digits, Seconds** | Leave these alone unless the site tells you otherwise |

TouchOTP works with standard time-based codes (TOTP): SHA-1, SHA-256 or SHA-512, 6 to 8 digits, and 5 to 300 seconds. It does not support counter-based codes (HOTP), push approvals, or passkeys. Moving from Authy? See [AUTHY.md](AUTHY.md).

## Get a code

1. On a sign-in page, press **Control–Option–O** and use Touch ID. You see the accounts for that website. Choose **Search all** to see the rest.
2. Click an account, or use the arrow keys and press Return.
3. Press **Return** to copy the code, then paste it on the website with Command–V.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/code-dark.png"><img src="Design/screenshots/code.png" width="530" alt="One account's code with the time left"></picture>

The copied code is cleared from the clipboard after 30 seconds, unless you have copied something else since. A code copied in its last second or two may be refused, so wait for the next one if the bar is almost empty.

You can also click the Dock icon, or choose **Find a code** from the shield, to search every account. Type any part of a site, username, address, tag or note.

| Key | In the code finder |
| --- | --- |
| ↑ ↓ | Move through the list |
| Return | Open an account, then copy its code |
| Command–N | Add a code for this website |
| Command–E | Edit the account whose code is showing |
| ← or Delete | Back to the list |
| Esc | Close |

The window closes after a minute, or when you switch to another app.

**Browsers:** Safari, Safari Technology Preview, Chrome, Chrome Beta, Edge, Brave, Chromium, Vivaldi and Arc. In other browsers, including Firefox, the shortcut opens the full list to search. TouchOTP reads the address of the front tab once, when you press the shortcut, and keeps no history. It never fills in or submits a page.

> [!NOTE]
> Matching is a convenience and not protection from fake websites. Check the address before you paste a code.

### How matching works

An account saved as `github.com` also matches `login.github.com`. Exact matches come first. Use the main domain for a site with several sign-in addresses, but avoid addresses shared by many unrelated people. If you added the code on one address and sign in on another, edit the account and correct the address.

### Custom login addresses

Some companies sign in through a separate address, such as `sso.example.net/team`. Put it in **Custom Login URL** and the account matches there as well as on its main address. A path matches whole parts and is case-sensitive: `sso.example.net/team` covers `/team` and `/team/mfa` but not `/teamwork`. TouchOTP uses the address only for matching and never opens it. Ports and anything after `?` or `#` are removed.

## The vault

Choose **Open vault** from the shield. One touch shows every account. The list holds names only, so it stays open for three minutes even when you switch apps.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/vault-dark.png"><img src="Design/screenshots/vault.png" width="640" alt="The vault, listing every account"></picture>

Choose an account and touch the sensor again to see its code and everything you can do with it:

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/account-dark.png"><img src="Design/screenshots/account.png" width="640" alt="An account page with its code, Edit, Show setup QR and Remove"></picture>

- **Copy code** copies it, like Return in the code finder.
- **Edit…** changes its name, address, tags or notes.
- **Show setup QR…** displays the QR code to add this account to your phone.
- **Remove…** deletes it from TouchOTP after asking. This does not turn off two-factor sign-in on the website, so do that first or you may be locked out.

**To change an account's key,** for example after resetting it on the website, add the new QR code as a new account, sign in with it, and then remove the old one.

## Account icons

Every account starts with a colored letter. With **Show website icons** on, TouchOTP asks the account's own website for its icon when you add or edit the account. It tries the full address first, then each parent domain up to the main one.

To choose your own, open the account in the vault and click its icon:

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/account-icon-dark.png"><img src="Design/screenshots/account-icon.png" width="640" alt="An account's icon selected, with Paste and Get from website"></picture>

- Press **Command–V** or click **Paste** to use a copied picture, an image file, or an app you copied in Finder.
- **Get from website** fetches the site's icon now.
- **Use letter**, or the Delete key, goes back to the letter.

Icons are stored inside your encrypted vault and included in backups.

## Settings

Choose **Settings…** from the shield, or click the gear in any TouchOTP window.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/settings-dark.png"><img src="Design/screenshots/settings.png" width="580" alt="The Settings window"></picture>

| Setting | What it does |
| --- | --- |
| **Appearance** | Light, dark, or the same as your Mac |
| **Keyboard shortcut** | Click it and press the new keys. A function key such as F6 works alone. Esc cancels, and **Reset** brings back Control–Option–O |
| **Show icon in Dock** | Clicking the Dock icon opens the code finder. The shield is always in the menu bar |
| **Show website icons** | Asks each account's website for its icon. With this off, TouchOTP uses the internet only for iCloud and when you click **Get from website** |
| **iCloud Backup & Sync** | Encrypted backup and sharing with your other Macs |
| **Start at login** | Opens TouchOTP quietly so the shortcut is ready. Your vault stays locked |

## iCloud backup and several Macs

Turn this on once and every change is backed up by itself. It is also how several Macs share the same accounts.

**On your first Mac**

1. Open **Settings** and choose **Turn On** beside **iCloud Backup & Sync**.
2. Use Touch ID. The setting then shows how many Macs are connected and when it last updated.
3. Choose **Show Backup Password** and save a copy in your password manager. It is what opens your backup if you ever lose access to your Apple account. Nobody can reset it.

**On each other Mac**

1. Sign in to the same Apple account, with iCloud Drive and **Passwords & Keychain** turned on in your iCloud settings.
2. Install TouchOTP, open **Settings**, and choose **Connect**. Opening an empty vault offers the same thing.
3. Use that Mac's Touch ID. Accounts from both Macs are combined.

If the new Mac asks for a password, enter the backup password from **Show Backup Password** on the first Mac.

**Good to know**

- Files are encrypted on your Mac before they reach iCloud. The backup password is not your Apple password.
- Changes arrive when you open the vault on the other Mac, usually within a minute of being made.
- **Removing an account removes it on every connected Mac.**
- Each Mac keeps its own vault, so your codes work without iCloud or the internet.
- The files are in **iCloud Drive → TouchOTP**. Please leave them where they are.

### Bring back an account

TouchOTP keeps one copy for each day with changes, up to the newest 30, in **iCloud Drive → TouchOTP → History**.

1. Choose **Import encrypted backup** from the shield. It opens the History folder.
2. Pick a file from a day when you still had the account. The password is filled in for you on a connected Mac.
3. Missing accounts are added. Accounts you have changed since that day appear a second time, so you can compare them and remove the one you don't want.

The full rules are in [Design/SYNC.md](Design/SYNC.md).

## Backups you keep yourself

An exported file is useful as an extra copy outside iCloud, or to move accounts without it.

1. Choose **Export encrypted backup** from the shield and pick a place to save the file.
2. Enter a password of at least 24 characters, twice. Let a password manager make one. This password is only for this file.
3. Use Touch ID. TouchOTP reads the file back to make sure it works.

Keep the file and its password in separate places. To use it, choose **Import encrypted backup** on any Mac with TouchOTP, pick the file and enter its password. Identical accounts are skipped, and nothing already there is replaced. An exported file is a snapshot and does not update itself.

## Put an account on your phone

1. Open the account and choose **Show setup QR…**.
2. Read the warning, then use Touch ID again.
3. In the authenticator app on your phone, add an account by scanning a QR code, and point the camera at your Mac.
4. Check that both show the same code.

The QR code hides after 30 seconds, or when you switch apps. **Anyone who photographs it can make your codes,** so stop any screen sharing first. If someone may have seen it, reset two-factor sign-in on the website.

Some apps ignore unusual settings. If the codes differ, check the number of digits and seconds.

## Using TouchOTP in Terminal

The `otp` command uses the same vault, with the same Touch ID.

### Set it up

If you installed the download, add this line to the file `~/.zshrc` and open a new Terminal window:

```bash
alias otp='/Applications/TouchOTP.app/Contents/MacOS/TouchOTP --cli'
```

If you built TouchOTP yourself, `otp` is already installed in `~/.local/bin`. If Terminal cannot find it, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`.

Try it with `otp help`.

### Get a code

```bash
otp              # list every account
otp github       # search, then choose
otp git work     # both words must match
```

After Touch ID you see a list like this:

```text
TouchOTP   1 / 2

 1  GitHub  ·  alex@example.com  ·  Work  ·  github.com
 2  Northwind Bank  ·  alex  ·  Personal  ·  bank.example.com

↑ ↓  Move    1–2 or Return  View    Esc  Close
```

Choose an account, then press Return on its code to copy it. Nothing is copied before that.

| Key | In the Terminal list |
| --- | --- |
| ↑ ↓ or j k | Move |
| ← → | Change page |
| 1 to 9, or Return | Show the code |
| Return on a code | Copy it and close |
| b | Back to the list |
| Esc or q | Close |

The list closes after 60 seconds.

### Every command

| Command | What it does |
| --- | --- |
| `otp` or `otp list` | List every account |
| `otp words` | Search names, usernames, addresses, tags and notes |
| `otp search words` | Search for a word that is also a command, such as `otp search export` |
| `otp vault` | Open the vault window |
| `otp add` | Add an account with a setup key or link |
| `otp scan` | Drag a box around a QR code on screen (macOS 14) |
| `otp qr` | Add an account from a picture of a QR code |
| `otp edit` | Choose an account and edit it |
| `otp remove` | Choose an account and remove it |
| `otp show-qr words` | Choose an account and show its setup QR code |
| `otp export` | Save an encrypted backup |
| `otp import` | Add accounts from an encrypted backup |
| `otp menu` | Start the menu bar app |
| `otp doctor` | Test Touch ID and encryption with a throwaway vault |
| `otp help` | Show the commands |

Commands that need a form or a file open a normal window. `otp scan` asks for Screen Recording access for your Terminal app, so the menu bar is the better way to scan.

**Privacy in Terminal:** what you type can stay in your shell history, so never put a setup key or password in a command. Codes show on screen, so avoid shared or recorded sessions. `otp` refuses to print codes into a file or another program.

### Check that everything works

`otp doctor` makes a temporary vault with a public demo code, and never touches yours. Expect two Touch ID requests. Choose the demo account and press Return on the code to test copying. **Stop using TouchOTP if it opens without your fingerprint or if the test fails,** and [report it privately](SECURITY.md).

## Troubleshooting

| Problem | What to try |
| --- | --- |
| The shortcut shows every account, not the website's | Allow your browser in **System Settings → Privacy & Security → Automation → TouchOTP** |
| The shortcut does nothing | Check that the shield is in the menu bar. Another app may use the same keys, so choose new ones in Settings |
| Scanning keeps asking for permission | Turn on TouchOTP in **Privacy & Security → Screen & System Audio Recording**, then quit and reopen it. If it still asks, remove TouchOTP from that list and allow it again |
| The scanner finds no code | Include the white border and only one QR code. Sign-in and passkey QR codes are a different kind and don't work |
| A website refuses the code | Wait for the next code, and check that your Mac sets its clock automatically in **General → Date & Time** |
| Touch ID is unavailable | Open the lid or use a keyboard with Touch ID. Unlock your Mac with its password first if it has just restarted |
| A new Mac doesn't offer to connect | Check that both Macs use the same Apple account with iCloud Drive on, then wait a few minutes |
| Settings says the iCloud update failed | Your accounts are safe on this Mac. TouchOTP tries again the next time you open the vault or make a change |

Still stuck? [Open an issue](https://github.com/wilsonmattos/touchotp/issues/new/choose), and never include setup keys, QR codes, live codes or backup files.

### Uninstall

1. Make sure you can sign in to every account another way.
2. Turn off **Start at login** in Settings, quit TouchOTP, and move it from Applications to the Trash.
3. To erase your accounts as well, delete the folder `~/Library/Application Support/TouchOTP`, and the TouchOTP folder in iCloud Drive if no other Mac uses it. This cannot be undone.

## Build it yourself

You need recent Apple Command Line Tools (run `xcode-select --install`). There are no third-party packages. In the project folder run

```bash
bash install.sh
otp doctor
```

The installer builds for your Mac, runs the tests, signs the app, and puts it in Applications, which needs an administrator account but no sudo. It also installs the `otp` command. `bash install.sh --test` builds and tests without installing, and `--dmg` makes a disk image in `dist/`.

Your build is signed only for your Mac. macOS may ask for browser and screen access again after each rebuild, and a new Mac asks for the backup password instead of connecting through iCloud Keychain. It also keeps its iCloud files in a separate folder from released versions. Set `TOUCHOTP_SIGN_IDENTITY` to use your own signing identity.

## Security decisions

* All metadata and secrets are encrypted together. Apple CryptoKit performs AES-256-GCM using a key derived by HKDF-SHA256 from Secure Enclave P-256 key agreement. The local envelope includes the hardware-wrapped private key representation and a public peer key. The plaintext private key is never requested. Apple controls biometric authorization of the private operation. The app never handles fingerprint data.
* A fresh LAContext is created for each vault opening. The biometric rule is `.biometryAny` plus `.privateKeyUsage`, with no configured password or Watch alternative. Fingerprint changes do not intentionally invalidate access. Anyone enrolled for your Mac user can unlock it. Keep the Mac login secure.
* Backups use independent AES-256-GCM encryption with a random 32-byte salt, PBKDF2-HMAC-SHA256 with 1,200,000 iterations, NFC-normalized UTF-8 password bytes and a random nonce. The authenticated header fixes the format version and salt. This prevents silent tampering, but cannot stop someone with a copy trying weak passwords offline.
* Copying marks the pasteboard local-only, transient and concealed. A short-lived helper attempts to clear the copied value after 30 seconds, provided the pasteboard is unchanged. The full 30 seconds leaves time to paste a code copied just before rollover, though a site may refuse an expired code. The cleanup is best effort. Clipboard history tools can ignore markers and other local processes may read the code. Exclude the app from clipboard managers. Never put setup secrets or backup passwords in shell arguments.
* Decrypted accounts exist in application memory during use. Swift does not guarantee wiping all copies. The 60-second limit applies to windows that show codes, not to forms and file dialogs. Close dialogs before leaving your Mac. A compromised login, malware, clipboard monitoring, screen capture and a malicious replacement app are outside this design's protection. Use separate factors for sensitive administrator accounts.
* Released downloads are signed with an Apple Developer ID, use the hardened runtime and are notarized by Apple. A build of your own is signed only for your Mac.

The steps used to check TouchOTP on a Mac are in [TESTING.md](TESTING.md). TouchOTP has not had an independent security audit. Please [report weaknesses privately](SECURITY.md).

## License

[MIT](LICENSE). Copyright (c) 2026 Rapid Crush, Inc. Free to use, change and share, with no warranty.

TouchOTP is an independent project, not affiliated with or endorsed by Apple. Touch ID is a trademark of Apple Inc.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and report security problems [privately](SECURITY.md).
