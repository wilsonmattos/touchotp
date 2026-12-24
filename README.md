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

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/vault-dark.png"><img src="Design/screenshots/vault.png" width="640" alt="The vault, listing accounts with their icons"></picture>

**The command line**

```text
$ otp github
TouchOTP   1 / 1

 1  GitHub  ·  alex@example.com  ·  Work  ·  github.com

↑ ↓  Move    1–1 or Return  View    Esc  Close
```

- **Touch ID to open.** Your accounts are encrypted with a key held by your Mac's security chip.
- **Finds the right code.** It matches the website in front of you.
- **Adds accounts quickly.** Drag a box around a QR code on your screen, pick an image, or paste a key.
- **Forgives a wrong click.** A deleted account waits in TouchOTP's own Trash for 30 days, and one click puts it back.
- **Works with your other Macs.** Optional encrypted backup and sync through your own iCloud, with 30 days of copies.
- **Shares with people you trust.** Send one account to someone else who uses TouchOTP; only their devices can open it.
- **A PIN when Touch ID can't.** An optional Access PIN of your own.
- **Works offline.** Codes never need the internet.

There is also an [iPhone and iPad app](#the-iphone-app). It is in private testing and cannot be downloaded yet.

**Contents:** [Install](#install) · [Updates](#updates) · [First account](#add-your-first-account) · [Get a code](#get-a-code) · [The vault](#the-vault) · [The Trash](#the-trash) · [Icons](#account-icons) · [Settings](#settings) · [Access PIN](#access-pin) · [iCloud and other Macs](#icloud-backup-and-several-macs) · [Backups](#backups-you-keep-yourself) · [Phone](#put-an-account-on-your-phone) · [Share](#share-an-account-with-a-person) · [iPhone app](#the-iphone-app) · [Terminal](#using-touchotp-in-terminal) · [Troubleshooting](#troubleshooting) · [Security](#security-decisions) · [Build it yourself](#build-it-yourself)

## Install

You need an Apple silicon Mac with Touch ID and macOS 13 or newer. Scanning a QR code from your screen needs macOS 14.

1. Open the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest) and download the **TouchOTP .dmg** file. You can ignore the source code files beside it.
2. Open the file and drag TouchOTP onto **Applications**.
3. Open TouchOTP. A **shield** appears in the menu bar, and an icon appears in the Dock.

The app is signed by Rapid Crush, Inc. and checked by Apple.

From version 2.0, TouchOTP [updates itself](#updates). **To update an older version,** quit it from the shield, then install the new version the same way and choose **Replace**. You do this once. Your accounts and settings stay. The version you have, with its build number, such as 2.7.3 (2026122104), is at the bottom of the shield menu. If several Macs share your accounts, update all of them at the same time. Versions before 1.6 have no [Trash](#the-trash), so an account you delete there can only be put back from a Mac that has 1.6 and still had the account.

> [!IMPORTANT]
> Keep your current authenticator until a TouchOTP code has signed you in, and save each site's recovery codes. Then turn on [iCloud](#icloud-backup-and-several-macs) in Settings or [export a backup](#backups-you-keep-yourself). If Touch ID or your Mac is lost, nothing else opens your accounts.

### Updates

TouchOTP looks for a new version when you first open it and then about once a day.

- **When there is one,** nothing pops up. The shield in the menu bar is filled in, and its menu says **Update to** and the version. Choose that line to see a link to what is new and to install it. TouchOTP closes, replaces itself and opens again. Your accounts, settings and permissions stay.
- **To look now,** choose **Check for Updates…** from the shield or **Check Now** in Settings.
- **To have updates install by themselves,** turn on **Install updates automatically** in Settings. TouchOTP downloads a new version and installs it once nobody has used the Mac for two minutes. If you quit it before that, it installs then, and you open it again yourself.
- **To turn it off,** turn off **Check for updates automatically** in Settings. TouchOTP then never looks by itself and downloads nothing by itself. **Check for Updates…** still works when you choose it. A version that was already downloaded is still installed when you quit TouchOTP.

An update never interrupts you. It waits while the vault, a form or a setup QR is open, while an `otp` command is running, and while a copied code is waiting to be cleared.

Updates come from this project's [releases](https://github.com/wilsonmattos/touchotp/releases) on GitHub. GitHub sees that a copy of TouchOTP asked, and the internet address it asked from. The request does not say which version you have, and nothing about you, your Mac or your accounts. TouchOTP installs only what is signed with the project's own update key. See [Security decisions](#security-decisions).

A copy that you [built yourself](#build-it-yourself) has no updater, and neither menu nor Settings mention one. The `otp` command never looks for updates.

### The shield menu

| Menu item | What it does |
| --- | --- |
| **Open vault** | See every account, copy a code, or open one to edit, share or delete it. The [Trash](#the-trash) is a button at the bottom left of its window |
| **Add account** | Type or paste a setup key |
| **Scan QR from screen** | Drag a box around a QR code you can see |
| **Add from QR image** | Pick a saved picture of a QR code |
| **Export encrypted backup** | Save all accounts to a file with a File Password |
| **Import encrypted backup** | Add accounts from a backup file |
| **Settings…** | Look, Access PIN, iCloud, Devices, Daily Backups, export and import, People, the shortcut and updates |
| **Check for Updates…** | Look for a new version now. When one was found, this line says **Update to** and its number |

## Add your first account

Websites call this two-factor authentication, 2FA, or an authenticator app. You usually find it under the site's security settings.

1. On the website, choose **Authenticator app** and leave its QR code on the screen.
2. Press **Control–Option–O**. The first time, macOS asks to let TouchOTP control your browser. Allow it, so TouchOTP can read the website's address.
3. Choose **Add code**, then **Scan QR from screen**.

   <picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/add-code-dark.png"><img src="Design/screenshots/add-code.png" width="640" alt="Three ways to add a code: scan the screen, choose an image, or enter a key"></picture>

4. The first time, macOS also asks for **Screen Recording** access. Allow it, quit and reopen TouchOTP, and start again from step 2.
5. Drag a box around the QR code, including its white border. Press Esc to cancel.
6. Check the name and username, then choose **Save**. Save asks for no Touch ID, because the touch that opened the vault covers it.
7. The new account opens with its code showing. Press **Return** to copy it, then paste it on the website to finish.

TouchOTP reads the selected area once, on your Mac. It saves no picture and sends nothing anywhere.

### Other ways to add an account

When you start from the shield or the `otp` command, TouchOTP asks for Touch ID once, before the form opens. Each way ends with the new account's code on the screen.

- **A setup key.** If the site offers "Can't scan?", copy its key and choose **Add account** from the shield. This needs no extra permissions and works on macOS 13.
- **A picture.** Choose **Add from QR image** and pick a PNG, JPEG, TIFF or HEIC file. Delete the picture afterward, because anyone who has it can make your codes.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/add-account-dark.png"><img src="Design/screenshots/add-account.png" width="640" alt="The Add account form"></picture>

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

1. On a sign-in page, press **Control–Option–O** and use Touch ID. The vault opens with the accounts for that website, and the site shows as a tag in the filter. Click the **✕** on the tag, or press Delete with the filter empty, to see the rest. **Clear** at the right end of the filter removes the tag, any pills and anything you typed.
2. Click an account, or use the arrow keys and press Return. (If you typed something in the filter, the first Return turns it into a pill, and the next one opens the account.) Its code shows without another touch.
3. Press **Return** to copy the code, then paste it on the website with Command–V. The vault closes.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/vault-site-dark.png"><img src="Design/screenshots/vault-site.png" width="640" alt="The vault showing the one account for github.com, with the site as a tag in the filter, a Clear link, an Add code button and Trash at the bottom left"></picture>

The copied code is cleared from the clipboard after 30 seconds, unless you have copied something else since. You can also [paste it on your iPhone or iPad](#copy-on-one-device-paste-on-another). A code copied in its last second or two may be refused, so wait for the next one if the bar is almost empty.

You can also click the Dock icon, or choose **Open vault** from the shield, to see every account. Type any part of a site, username, address, tag or note in **Filter**. To look for several things at once, see [Search with pills](#search-with-pills).

If the website has no code saved yet, the vault says **No codes saved for this site** and offers **Add code**. If TouchOTP could not read the website's address, the line at the top says why, for example that browser access is off.

| Key | In the vault |
| --- | --- |
| ↑ ↓ | Move through the list |
| Return | With text in the filter, turn it into a pill; with the filter empty, open an account, then copy its code |
| Comma | Turn the text in the filter into a pill |
| Command–N | Add a code for this website |
| Delete, with the filter empty | Take off the last pill, then the site tag, to see every account |
| Command–E | Edit the account whose code is showing |
| ← or Delete | Back to the list |
| Esc | Close |

The vault closes when you switch to another app, and after three minutes without use (one minute on an account's page). It also closes the moment your Mac goes to sleep, the screen locks or the screen saver starts, whatever is open in it. Opening it again asks for Touch ID.

**Browsers:** Safari, Safari Technology Preview, Chrome (also Beta, Dev and Canary), Edge, Brave, Chromium, Vivaldi and Arc, with one or several profiles open. In other browsers, including Firefox, the shortcut opens the full list to search. TouchOTP reads the address of the front tab once, when you press the shortcut, and keeps no history. When you scan a QR code on a web page, it reads that window's address to fill in the site. It never fills in or submits a page. If the site can't be read, the line above the list says why.

A site address you type in an account matches that site and the other names of the same domain: `example.com` or `www.example.com` both match `login.example.com`, and an account saved for `login.example.com` also shows on `accounts.example.com`. The closest match comes first (see below).

> [!NOTE]
> Matching is a convenience and not protection from fake websites. Check the address before you paste a code.

### How matching works

TouchOTP walks up from the address in front of you. On `mail.google.com` it lists, in this order:

1. Accounts saved for `mail.google.com` itself (`www.` makes no difference).
2. Accounts saved for the domains above it, the nearest first: on `a.b.google.com`, `b.google.com` comes before `google.com`.
3. Accounts saved for other names of the same domain, such as `myaccount.google.com`.

Within each step, the order is the same as in a search.

It never goes past the domain someone registered. `google.co.uk` and `google.com` are different sites, and on `example.co.uk` nothing saved for another name ending in `.co.uk` matches. The same holds for hosting addresses shared by many people, such as `github.io` or `herokuapp.com`: one person's page never matches another's. Some sign-in services give each customer company a name under the service's own domain, such as `acme.okta.com`, and most of those domains are not on the list: there an account saved for one company's name also shows on another company's page, after the closer matches. TouchOTP knows where a domain ends from the [Public Suffix List](https://publicsuffix.org), a copy of which is built into the app and never fetched from the internet. IP addresses and single names such as `localhost` match only themselves. If you added the code on one address and sign in on another, edit the account and correct the address.

### Custom login addresses

Some companies sign in through a separate address, such as `sso.example.net/team`. Put it in **Custom Login URL** and the account matches there as well as on its main address. It comes before every other match, but only on that exact host, never on the names around it. A path matches whole parts and is case-sensitive: `sso.example.net/team` covers `/team` and `/team/mfa` but not `/teamwork`. TouchOTP uses the address only for matching and never opens it. Ports and anything after `?` or `#` are removed.

## The vault

Choose **Open vault** from the shield, click the Dock icon, or press the shortcut. The vault opens centered, just below the menu bar, on the screen you are using, with the whole window in view. Account pages, forms and the Trash open in the same place. One touch opens it, and that touch covers everything you do there until it closes. The one exception is **Show setup QR…**, which asks again. The vault closes when you switch to another app, and after three minutes without use (one minute on an account's page). Its own account pages, forms and questions do not count as switching away. When the Mac goes to sleep, the screen locks or the screen saver starts, every window of the vault closes at once: the list, the account page, the add and edit forms, the Trash and any question. Anything you typed in a form and had not saved is thrown away. After you wake or unlock the Mac, opening the vault asks for Touch ID again.

Drag an edge or a corner to make the vault larger. It opens at that size next time, still centered below the menu bar, and the account page and the Trash share it. Zooming with the green button, or a smaller screen, does not change the size it remembers. Settings and forms keep their fixed size.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/vault-dark.png"><img src="Design/screenshots/vault.png" width="640" alt="The vault, listing every account, with a filter, an Add code button and Trash at the bottom left"></picture>

Along the top is the **Filter**. Type any part of a site, username, address, tag or note. On a website the site shows there as a tag, which **✕**, **Delete** on an empty filter or **Clear** removes. **Add code** (Command–N) is beside the filter, and **Trash** is at the bottom left.

### Search with pills

Words you type with spaces between them must all match, so `work laptop` finds accounts that have both. To search for several different things, type one, then press a comma or **Return** to turn it into a pill. The accounts listed are those that match any of the pills, and a small gray **or** shows between them. A pill can hold several words, and an account must match all of them. For example, the pills `work laptop` and `alex` list accounts that match both work and laptop, plus accounts that match alex. The text you are still typing counts as one more pill.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/vault-pills-dark.png"><img src="Design/screenshots/vault-pills.png" width="640" alt="The vault filter with two pills, work billing and bank, and the word fam still being typed, with a small gray or between each; the list shows the three accounts that match any of them"></picture>

- The **✕** on a pill takes it off. **Delete** in an empty filter takes off the last pill, then the site tag. **Clear** removes the site tag, every pill and the text.
- Return with text in the filter makes the pill. Return with an empty filter opens the selected account, as before.
- The site tag still limits the list to that website's accounts. Pills then choose among them.
- With more pills than fit, the filter scrolls to the end instead of growing, and a long pill shows its two ends with … between them.

Choose an account to see its code and everything you can do with it:

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/account-dark.png"><img src="Design/screenshots/account.png" width="640" alt="An account page with its code, Edit, Show setup QR, Share via TouchOTP and Delete"></picture>

- **Copy code** copies it, like Return, and closes the vault.
- **Edit…** changes its name, address, tags or notes.
- **Show setup QR…** displays the QR code to add this account to your phone.
- **Share via TouchOTP** sends this account to someone in your People, see [Share an account](#share-an-account-with-a-person).
- **Delete…** asks first, then moves it to TouchOTP's own [Trash](#the-trash). This does not turn off two-factor sign-in on the website, so do that first or you may be locked out.

**To change an account's key,** for example after resetting it on the website, add the new QR code as a new account, sign in with it, and then delete the old one.

## The Trash

A deleted account stays in TouchOTP for 30 days, so a mistake is easy to undo. This is a list inside the app. It has nothing to do with your Mac's Trash, and emptying one does not touch the other.

Click **Trash** at the bottom left of the vault window, or type `otp trash`. From the vault it opens without another touch; `otp trash` asks for one. **← Vault** at the top takes you to the vault, also without another touch.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/trash-dark.png"><img src="Design/screenshots/trash.png" width="640" alt="The Trash, listing three deleted accounts with their days left, each with Put Back and Delete for Good, and a Vault button at the top"></picture>

- **Put Back** returns the account exactly as it was, in one click. A line at the top then says that it is back in your list.
- **Delete for Good…** asks, then erases that account now.
- **Empty Trash…** asks, then erases all of them now.

| Key | In the Trash |
| --- | --- |
| ↑ ↓ | Select an account |
| Return | Put it back |
| Delete | Delete it for good, after asking |
| ← | Go to the vault |
| Esc | Close |

After 30 days an account is erased the next time you open TouchOTP. Accounts in the Trash give no codes, and they are not in the vault's list or in backups you export. If a search in the vault finds nothing but the Trash has a match, it says how many and offers **Open Trash**. The window closes after two minutes, when you switch to another app, or when the Mac goes to sleep, the screen locks or the screen saver starts.

With [iCloud](#icloud-backup-and-several-macs) on, all your connected Macs share the Trash, so you can delete on one and put back on another. A Mac that still has TouchOTP 1.4 has no Trash. What you delete there goes to the Trash of an updated Mac that still has the account, once you open TouchOTP on it.

**What "for good" means.** When you delete for good, this Mac keeps nothing of the account in its vault, its Trash or its iCloud file. Older copies can be in other places:

| Place | Until when |
| --- | --- |
| Your other connected Macs | You open TouchOTP there |
| Daily copies in iCloud, from days when you still had the account | That Mac has made 30 newer ones. It makes one on each day with changes, so a Mac that is never used keeps its copies |
| The iCloud file of a Mac you disconnected or sold | You delete the file |
| Backups you exported, and Time Machine | You delete them |
| A Mac with iCloud turned off that still has the account | You delete it there too. If you turn iCloud on there first, the account comes back to the Trash of every connected Mac for 30 days |

So daily copies can still hold an account that you deleted for good. If someone may have seen its key, reset two-factor sign-in on the website. That makes every old copy useless.

## Account icons

Every account starts with a colored letter. With **Show website icons** on, TouchOTP asks the account's own website for its icon when you add or edit the account. It tries the full address first, then each parent domain up to the main one.

To choose your own, open the account in the vault and click its icon:

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/account-icon-dark.png"><img src="Design/screenshots/account-icon.png" width="640" alt="An account's icon selected, with Paste and Get from website"></picture>

- Press **Command–V** or click **Paste** to use a copied picture, an image file, or an app you copied in Finder.
- **Get from website** fetches the site's icon now.
- **Use letter**, or the Delete key, goes back to the letter.

Icons are stored inside your encrypted vault and included in backups.

## Settings

Choose **Settings…** from the shield, or click the gear in any TouchOTP window. Settings opens centered below the menu bar, like the vault. While it is open, it stays where you move it.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/settings-dark.png"><img src="Design/screenshots/settings.png" width="560" alt="Settings on the Mac, scrolled to the iCloud group: iCloud is on for 2 Macs, with rows for Recovery Key, Devices, Daily Backups and Turn Off iCloud, and one Done button at the bottom"></picture>

Settings is one page of groups, with one **Done** at the bottom. A row with an arrow opens a page of its own inside the same window, with its own buttons at the bottom; Esc goes back one step. Questions, such as whether to turn iCloud off, come up over the page, and the safe answer is the strong button.

**Touch ID in Settings.** On the Mac, opening Settings from the shield asks for Touch ID once. Opening it from the gear of an unlocked vault asks for nothing. No page asks again while Settings stays open. Ten actions still ask once each, every time: Show, Copy and Change Recovery Key, Change Access PIN (setting a first PIN counts), Turn Off Access PIN, Export, Remove a device, Start Over in iCloud, Delete the iCloud Copy (including Delete the Rest) and Turn Off iCloud. Sleep, a locked screen, the screen saver and 180 seconds without use close Settings and forget anything typed or shown, as the vault does. Clicking away to another app closes the open page and forgets what was typed or shown there, and forgets the unlock: the Settings list stays, and the next page asks once. If Touch ID does not work, the Access PIN opens everything in Settings except those ten.

| Group | What is in it |
| --- | --- |
| **Look** | Match System, Light or Dark |
| **Unlock** | **Access PIN**, a PIN of your own for when Touch ID cannot open TouchOTP. See [Access PIN](#access-pin) |
| **iCloud** | Off: what iCloud does, and **Turn On** (or **Connect** when another device is already there). On: whether it is working, then **Recovery Key**, **Devices**, **Daily Backups** and **Turn Off iCloud**. See [iCloud backup and several Macs](#icloud-backup-and-several-macs) |
| **Backup** | **Export** and **Import**, see [Backups you keep yourself](#backups-you-keep-yourself) |
| **Sharing** | **People**, see [Share an account with a person](#share-an-account-with-a-person) |
| **Mac** | **Keyboard shortcut**: click it and press the new keys. A function key such as F6 works alone. Esc cancels, and **Reset** brings back Control–Option–O. **Show icon in Dock**: clicking the Dock icon opens the vault; the shield is always in the menu bar. **Show website icons**: asks each account's website for its icon; with this off, TouchOTP uses the internet only for iCloud, for [updates](#updates), and when you click **Get from website**. **Start at login**: opens TouchOTP quietly so the shortcut is ready; your vault stays locked |
| **Updates** | **Check for updates automatically** looks on GitHub about once a day; with it off, TouchOTP looks only when you ask. **Install updates automatically** is off at first and installs a new version while you are away from your Mac. **Check Now** looks right away |
| **About** | The version, with its build number |

The iPhone and iPad app has the same Settings, full screen, see [The iPhone app](#the-iphone-app).

## Access PIN

An Access PIN is a second way into TouchOTP, for when Touch ID or Face ID does not recognize you or cannot be used right now. It is optional, it has 6 to 32 digits, and you choose it yourself. Touch ID or Face ID always comes first: the PIN is offered only after it was canceled, did not recognize you, is locked out after too many tries, is turned off or has no finger or face set up.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/access-pin-dark.png"><img src="Design/screenshots/access-pin.png" width="560" alt="The Set Access PIN page in the Mac's Settings, with a field for the PIN, a field to enter it again, and Not Now and Save"></picture>

<p>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-access-pin-dark.png"><img src="Design/screenshots/iphone-access-pin.png" width="230" alt="The iPhone lock screen with the Unlock button and, below it, Use Access PIN"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-access-pin-entry-dark.png"><img src="Design/screenshots/iphone-access-pin-entry.png" width="230" alt="The iPhone asking for the Access PIN, with Open and Use Face ID below the field"></picture>
</p>

- **Set it up.** Open **Settings** and choose **Access PIN** under **Unlock**. On the iPhone and iPad, TouchOTP also offers it once when your first account is saved. Enter the PIN twice; on the iPhone and iPad, then use Face ID or Touch ID once more. Rows such as 123456, 987654 or 000000 are refused.
- **Use it.** When Touch ID or Face ID did not open TouchOTP, choose **Use Access PIN** on the iPhone or iPad. On the Mac the PIN window opens by itself.
- **Not your passcode.** Do not use your iPhone passcode or your Mac's login password. Somebody who has watched you type it could then open your codes too. Your device passcode never opens TouchOTP in place of the PIN.
- **The try limit.** After 5 wrong tries TouchOTP makes you wait 1 minute, then 5, 15 and 60 minutes after each further wrong try. After 10 wrong tries the PIN is turned off until Touch ID or Face ID opens TouchOTP again. Any opening starts the count again from nothing. A restart of the device does not shorten a wait.
- **The app counts the tries, not the chip.** The PIN works through a second key in your device's security chip, so a copied vault or Keychain cannot be tried on another device. Apple documents no try limit of its own for such a key, so TouchOTP keeps the count in this device's Keychain and counts every try before the chip sees it. A count that cannot be read counts as all tries used. Someone who could run code as TouchOTP on your unlocked device could get past that count, which is why the PIN has at least 6 digits.
- **Only on this device.** Each device has its own PIN, or none. Nothing about it, not even its length, goes to iCloud, a backup file or the clipboard. It also works only while the device has a passcode.
- **When Face ID changes on the iPhone or iPad.** With iCloud on, the right PIN opens TouchOTP and trusts the new face, as the Recovery Key does. With iCloud off, the one-hour wait still applies. After 10 wrong PINs or a Face ID lockout the Recovery Key does not open TouchOTP; only Touch ID or Face ID does.
- **Change it or turn it off** on the same page: **Change Access PIN**, or **Turn Off Access PIN**. Setting a first PIN, changing it and turning it off each want Touch ID or Face ID once more, even on the Mac while Settings is open, and turning it off asks first. Its key is erased. A PIN also stops working when its vault is set aside with **Start Again**.

## iCloud backup and several Macs

Turn this on once and every change is backed up by itself. It is also how several Macs share the same accounts.

**On your first Mac**

1. Open **Settings** and choose **Turn On** in the **iCloud** group.
2. The group then says **iCloud is on**, how many Macs are connected and when it last updated.
3. Choose **Recovery Key**, then **Show Recovery Key**, and save a copy in your password manager. It is what opens your backup if you ever lose access to your Apple account. Nobody can reset it. Then choose **Saved**. Until you do, the page offers **Later** and **Saved**, and the **Recovery Key** row says **Not saved yet**.

**On each other Mac**

1. Sign in to the same Apple account, with iCloud Drive and **Passwords & Keychain** turned on in your iCloud settings.
2. Install TouchOTP, open **Settings**, and choose **Connect** in the **iCloud** group. Opening an empty vault offers the same thing.
3. Accounts from both Macs are combined.

If the new Mac asks for the Recovery Key, enter your newest one, which **Settings → Recovery Key** shows on a Mac that is connected.

**Good to know**

- Files are encrypted on your Mac before they reach iCloud. The Recovery Key is not your Apple password.
- Changes arrive when you open the vault on the other Mac, usually within a minute of being made.
- **Deleting an account moves it to the [Trash](#the-trash) on every connected Mac.** Putting it back returns it on all of them.
- **Connecting a Mac never takes an account away for good.** If that Mac still has an account that you deleted on another one, the account goes to the Trash for 30 days, even if you had deleted it for good. TouchOTP tells you and offers to open the Trash. An account that you put back on that Mac while iCloud was off stays in the list.
- Each Mac keeps its own vault, so your codes work without iCloud or the internet.
- **A Mac restored from a backup** can have an older Recovery Key than its own file in iCloud. It takes the newer key from iCloud Keychain when it can, and otherwise asks you for it. Until then it does not write over that file. After you restore a Mac, open TouchOTP on another device first and let iCloud finish.
- **While iCloud has a newer copy of this device's own file,** for example after a restore, TouchOTP does not write over it, however long it takes. Your changes are saved on the device and are sent once the file has come. If it never comes, turn iCloud off on this device and on again. An account that you changed meanwhile can then show the version from iCloud, so check it afterward. TouchOTP can only go by what iCloud tells the device: a newer copy that iCloud does not know of yet cannot be seen.
- The files are in **iCloud Drive → TouchOTP**. Please leave them where they are. To remove them, use [Delete the iCloud Copy](#delete-the-icloud-copy).
- **Turn Off iCloud** asks with three choices. **Keep the iCloud Copy** stops sending and receiving on this device and leaves what is in iCloud for your other devices. **Delete the iCloud Copy** erases it, see [below](#delete-the-icloud-copy). **Leave It On**, the strong button, changes nothing. Either way your accounts stay here.
- [Devices](#devices) lists every device that uses your iCloud copy, and [Daily Backups](#bring-back-an-account) brings back an account from an earlier day.
- You can [change the Recovery Key](#change-the-recovery-key) when you want a new one, and [start over in iCloud](#if-you-lost-your-recovery-key) when nobody has it anymore.

### Devices

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/devices-dark.png"><img src="Design/screenshots/devices.png" width="560" alt="The Devices page on the Mac: this MacBook Pro with Rename, and an iPhone last used on Dec 18, 2026 with Remove"></picture>

**Settings → Devices** lists every device that uses your iCloud copy, by name, with when it was last used.

- **This device** has **Rename**. The name is kept in this device's own file in iCloud, and your other devices show it once they are connected.
- **Every other device** has **Remove**, for one you do not use anymore. It asks first and says when that device was last used, and Face ID or Touch ID comes before the question, on the Mac too. The device's file and its daily copies go from iCloud. Its own accounts stay on it, and if TouchOTP opens there again with iCloud on, it joins again.
- To stop syncing the device in your hand, use **Turn Off iCloud** instead.

### Change the Recovery Key

Choose **Recovery Key** in the **iCloud** group of Settings, then **Change Recovery Key** at the bottom of that page, on the Mac, the iPhone or the iPad. Do it for example when somebody may have seen the old one. The key is changed only while this device's own file in iCloud is up to date. If it is not, TouchOTP says so, changes nothing, and you try again a little later.

1. **A warning** says that a new key is made and that the old one stops working once your devices have the new one. Then Touch ID or Face ID, asked again even if Settings is already open. Without it nothing changes.
2. **The new key is shown at once** on the same page, marked **Not saved yet**, with **Later** and **Saved**. Save it in your password manager, then choose **Saved**. It goes into iCloud Keychain beside the old one, which stays there but no longer connects a new device.
3. **This device seals its files in iCloud again**: its own file and its daily copies, each written as a new file, checked, and only then put in place. A small note, locked with the old key, tells your other devices that a new key exists. It never holds the key itself.

**What your other devices do.** At their next visit each one reads the note. When the new key has arrived through iCloud Keychain, it takes it by itself and seals its own files again. Otherwise it goes on with the old key, which the device that changed it can still read, and asks for the new one in the **iCloud** group of Settings: on the Mac, **Type the New Recovery Key**; on the iPhone and iPad, **Enter New Recovery Key**. The old key is refused there. If two devices change the key at about the same time, the change that reached iCloud first counts on every device, and the other one says in Settings that its key was replaced and shows the one in use. Exported backups have their own File Password and are not affected.

**Two keys in use.** If two of your devices end up with two different Recovery Keys, both say so in Settings. It can take two minutes while iCloud is still bringing a file. One of them says to connect with the other one's key: **Reconnect** does that in one step when iCloud Keychain has the key, and otherwise you type it. The other one keeps its key. If you cannot connect the other device, for example because it is lost, you can still type its key here with **Type Another Recovery Key**.

### If you lost your Recovery Key

When no device has the Recovery Key and a device cannot open your files in iCloud, the page that asks for it also offers **Start Over in iCloud**, below the field for the key, on the Mac, the iPhone and the iPad. It is offered only while iCloud is off on that device and the files there do not open. Update TouchOTP on every device first, because an older version may still use the old key.

1. **A warning** says what happens. Then Touch ID or Face ID, asked again even if Settings is already open. Without it nothing changes.
2. **Everything TouchOTP has in iCloud is set aside.** The device files, the daily copies and the notes are moved, unchanged, into a folder of their own, named like `Set Aside 2026-12-20 15.30.12`. Nothing is erased. If iCloud names a file and has not brought it after two minutes, Start Over goes on without it, and the warning says that such a file may hold accounts that are not here.
3. **This device begins a new iCloud copy** with a new Recovery Key, shown at once, and its accounts go into it.

The folder that was set aside is never read as anybody's iCloud again, never changed, and never erased by TouchOTP, except by [Delete the iCloud Copy](#delete-the-icloud-copy). It takes up space in iCloud until then.

If Start Over cannot finish, everything goes back where it was and your other devices keep syncing. Anything that cannot go back stays, unchanged, in a folder named **Not Put Back**: TouchOTP names the folder, and you leave it there and try Start Over again. If TouchOTP quits in the middle, choose **Start Over in iCloud** again to finish. If Start Over is not offered, wait a minute and choose **Turn On**.

**What your other devices see.** A device that still has the old key notices at its next visit that its key was set aside. It then reads, writes and sends nothing in iCloud, so the two keys never mix. Its accounts and its Trash stay as they are, and it keeps working. Settings says **TouchOTP was started over** and asks for the new key. The old key is refused there. Once it has the new key, its accounts come together with the new iCloud copy, as on any new device.

### A Recovery Key that was replaced

A key that **Change Recovery Key** or **Start Over in iCloud** replaced connects nothing. It may still open the file of a device in iCloud that was not used since (files that a Start Over set aside do not count), and you can still get the accounts in it.

1. On a device that is not connected, type the old key where TouchOTP asks for the Recovery Key. If TouchOTP offers **Connect** in one touch, choose **Type Another Recovery Key** first.
2. TouchOTP asks before it adds anything. If another device has the newer key, choose **Cancel** and connect with that one.
3. Choose **Get My Accounts**. When a file could not be read, the button says **Go On Without It** or **Go On Without Them**.

- Only accounts that are not in your list and not in your Trash come, judged by the account and by its setup key. An account that is here stays as it is. If the old files have another version of it, TouchOTP names it.
- Nothing connects, nothing in iCloud changes, and the old key is not kept. People and daily backups are not read.
- Accounts that you deleted since may come back.
- Connect with your newest key afterward. If you change one of these accounts before that, the version in iCloud can replace your change.

### Delete the iCloud copy

TouchOTP can remove everything it keeps in your iCloud by itself.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/delete-icloud-copy-dark.png"><img src="Design/screenshots/delete-icloud-copy.png" width="560" alt="The Delete the iCloud Copy page in the Mac's Settings, listing two devices that may still use iCloud, each with Remove, and Cancel and a Delete button that is not yet available"></picture>

1. On the device you keep, open **Settings**, choose **Turn Off iCloud**, then **Delete the iCloud Copy**.
2. **The page** says what happens: everything TouchOTP keeps in iCloud is erased, the files of your devices, the daily copies and any **Set Aside** folders. On the Mac that is the whole TouchOTP folder in iCloud Drive. Your accounts and the Trash stay on this device. Your other devices keep their own accounts, but stop syncing.
3. **Only when no other device uses iCloud.** A device counts until it turned iCloud off itself (**Turn Off iCloud**, **Keep the iCloud Copy**, which tells the others) or was removed. The page lists each device that still counts, with **Remove** beside it. Turn iCloud off there first, or remove it here. **Check Again** looks once more. Until then **Delete** stays unavailable. The same while iCloud has not brought the newest file of this device, because it may hold an account that is nowhere else.
4. **Delete** asks once more. Touch ID or Face ID is asked too, at the moment you delete and again even on the Mac where Settings is already open. Without it nothing changes.
5. This device turns iCloud off first, as **Turn Off iCloud** does. Then everything in iCloud is erased: a **Not Put Back** folder first, then the device files, and only at the end the Recovery Key in iCloud Keychain. If that folder cannot be erased, nothing else is, and the page says so. The page says how much was erased.

If something cannot be erased, the page says so, nothing on this device changes, the Recovery Key stays in iCloud Keychain, and Settings offers **Delete the Rest**, also after TouchOTP was closed in between. Delete the Rest erases whatever is still in TouchOTP's iCloud folder. It does not check your devices again: if another device turned iCloud on in between, that new iCloud copy is erased too. Every device keeps its own accounts.

**A device that comes back later** with iCloud on and finds nothing there keeps every account and its Trash, and erases and sends nothing. It turns iCloud off by itself (a Mac only when the folder is still empty ten minutes after it first looked, since right after signing in to iCloud again a folder can look empty for a while) and Settings says that **the iCloud copy was deleted**. **Turn On** then begins a new iCloud copy with a new Recovery Key, and other devices join it as usual. The same happens when TouchOTP's data was deleted in your iCloud settings.

### Bring back an account

**Deleted in the last 30 days?** Open the vault, click **Trash**, then **Put Back**. That is all.

**No longer in the Trash?** With iCloud on, TouchOTP also keeps one copy for each day with changes, up to the newest 30, in **iCloud Drive → TouchOTP → History**.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/daily-backups-dark.png"><img src="Design/screenshots/daily-backups.png" width="560" alt="The Daily Backups page on the Mac, listing three days, the newest first"></picture>

The easy way is **Settings → Daily Backups**, on the Mac, the iPhone or the iPad. It lists the days, the newest first; it asks for no Touch ID once Settings is open. Open one: it shows by name each account that day had and your list does not. Choose one to bring it back, with its setup key, as an import would. Nothing else changes.

To open a whole day as a file instead:

1. Choose **Import encrypted backup** from the shield. It opens the History folder.
2. Pick a file from a day when you still had the account. The Recovery Key is filled in for you on a connected Mac.
3. Missing accounts are added. An account whose setup key is already in your list is skipped, also when you changed it since that day.

The full rules are in [Design/SYNC.md](Design/SYNC.md).

## Backups you keep yourself

An exported file is useful as an extra copy outside iCloud, or to move accounts without it.

1. Choose **Export encrypted backup** from the shield and pick a place to save the file.
2. Choose a File Password and enter it twice, then choose **Export**. We recommend a strong one of 12 or more characters, because it protects the backup; TouchOTP does not enforce any rule. This File Password is only for this file, and is not your Recovery Key.
3. Use Touch ID. TouchOTP reads the file back to make sure it works.

Keep the file and its File Password in separate places. To use it, choose **Import encrypted backup** on any Mac with TouchOTP, pick the file and enter its File Password. An account whose setup key is already in your list is skipped, also when you edited it since the backup, and nothing already there is replaced. An exported file is a snapshot and does not update itself.

A server or a slow USB drive does not stop the app: it copies in the background and says when the file is there, and a copy that has begun to write goes on over a lock. If TouchOTP quits before the copy is done, it tells you at the next opening that the file may not be saved.

## Put an account on your phone

1. Open the account and choose **Show setup QR…**.
2. Read the warning, then use Touch ID again.
3. In the authenticator app on your phone, add an account by scanning a QR code, and point the camera at your Mac.
4. Check that both show the same code.

The QR code hides after 30 seconds, when you switch apps, or when the Mac goes to sleep, the screen locks or the screen saver starts. **Anyone who photographs it can make your codes,** so stop any screen sharing first. If someone may have seen it, reset two-factor sign-in on the website.

Some apps ignore unusual settings. If the codes differ, check the number of digits and seconds.

## Share an account with a person

Give one account to someone else who uses TouchOTP, near you or far away, through any way of sending a file: Messages, Mail, AirDrop or Files. Only that person's devices can open it. A share or card you receive in Files on an iPhone or iPad opens straight in TouchOTP, and so does one you open on a Mac from Messages, Mail or Finder. In Messages on an iPhone or iPad, save it to Files first: touch and hold the file, tap **More**, choose **Save to Files**, then tap the file in the Files app. Tapping the file in Messages, or choosing TouchOTP in the share sheet there, does not open it. AirDrop always puts the file in Downloads (in Files on an iPhone or iPad, a rule from Apple that no app can change): tap it there once, or double-click it on a Mac, and TouchOTP opens. The file stays in Downloads afterward, because TouchOTP never deletes your files. A share opens only once and only for 24 hours, so you can delete the file once you have added the account. It is in **Settings → Sharing → People**, and **Share via TouchOTP** on an account's page, on the Mac (**Share via TouchOTP…**), the iPhone and the iPad. There is no server: the file travels the way you send it.

**Add the person first.** Each of you has a card: your name and the public keys of your devices, signed by one of them. A card names no devices and says nothing about what devices you have.

- **Together:** one of you chooses **Show My Code**, the other **Scan Their Code**. On an iPhone or iPad the camera scans the code, and being there is the proof, so the person is added at once. On a Mac, Scan Their Code selects the code on your screen, as Scan QR from screen does. A code on a screen may be a picture someone sent, so the Mac shows 6 words to check. **My Code** shows the same 6 words under the code on every device, and the person showing it reads them out. Add them only if every word is the same.
- **Apart:** choose **Send My Card** and send the file. When they open it, both screens show the same 6 words. Call each other and read them. They add you only if every word is the same. If the words differ, the card may not be yours, so do not add it.
- **Both ways, with one call:** after you open someone's card, TouchOTP offers **Send Your Card Back**. The 6 words come from both cards, so reading them once checks both directions. When you both confirm them, each of you has added the other.

The file TouchOTP makes for **Send My Card** or **Send Your Card Back** is temporary. It is erased once you have sent it or closed the share sheet, after 5 minutes at the latest, or when TouchOTP locks. A share sheet or share menu that is still open closes then. If the page is still open, **Send Again** (on a Mac after a reply, **Send Your Card Again**) makes a new one.

<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/people-dark.png"><img src="Design/screenshots/people.png" width="560" alt="People in Settings on the Mac, with the people you share with"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/words-dark.png"><img src="Design/screenshots/words.png" width="560" alt="Check the 6 Words on the Mac, with Send Your Card Back"></picture>

<p>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-people-dark.png"><img src="Design/screenshots/iphone-people.png" width="230" alt="People on the iPhone, with the people you share with"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-words-dark.png"><img src="Design/screenshots/iphone-words.png" width="230" alt="Check the 6 Words on the iPhone, with Send Your Card Back"></picture>
</p>

The name in People is your own name for that person. It starts as the name on their card, you can change it at any time, and a new card from them never changes it. If their card says something else, their page shows **Calls themselves: …**.

When the person gets a new phone, their old device signs a new card that includes it, and TouchOTP updates them without the 6 words. If they lost all their devices, add them again, with the 6 words or nearby. People are the same on all your devices through iCloud, encrypted like your accounts.

**Share an account.** Open the account, choose **Share via TouchOTP** and pick the person. TouchOTP seals the account for each of their devices and hands the file to the share sheet, named **TouchOTP Share** so the site shows in no preview. It carries the site, the username, the address, the setup key with its settings and the icon. Notes and tags stay with you.

**Save it as a file.** On a Mac, the share menu also has **Save as File…**, for Send My Card, Send Your Card Back and Share via TouchOTP. It saves the file in a folder you choose, so you can send it any other way, and TouchOTP never deletes that saved file. A slow drive does not stop the app, and the file appears whole or not at all.

**Every share carries your card.** If the person already trusts you, opening the share updates your entry quietly and the name they gave you stays. If they do not, the share still opens, but it never adds you to their People. You could not read them the 6 words from a share, so a card inside a file proves nothing about who sent it. New people are added only from their card or their QR code. After you reinstall TouchOTP or choose Start Again, your contacts see that device's card as new and check the 6 words once.

**What the 24 hours do and do not promise.**

- **A captured file never opens** anywhere but on that person's devices. Whoever carries it, or finds it later in Messages or Mail, cannot read it. Encryption does that, not the time limit.
- **TouchOTP refuses it after 24 hours**, with 2 minutes of room for clocks that differ, and says why: "This share expired at 3:41 PM. Ask Alex to share it again." It also opens only once on all of the person's devices.
- **The time limit is not an undo.** It sets how long a lost or borrowed device of theirs could still open the file. A share you have sent cannot be taken back: for those 24 hours they can add the account, even if you change your mind.
- **They need TouchOTP 2.7.5 or newer.** An older version refuses a new share and says it was changed after it was made.
- **The deadline is kept by TouchOTP** on the person's device, by that device's clock. It is not a lock inside the file. Somebody who controls one of their devices could still open the file later, so share only with someone you trust with the account.
- **Your temporary copy is erased** once you have sent it or closed the share sheet, after 5 minutes, or when TouchOTP locks, whichever comes first. A file you save with **Save as File…** is yours: TouchOTP never deletes it.
- **Once added, it is theirs.** They can make codes for as long as the website accepts that setup key. To take it back, reset two-factor sign-in on the website.

A file made for a device the person no longer has says to ask you to share it again.

## The iPhone app

TouchOTP for iPhone shows the same accounts as your Macs. **It is in private testing and cannot be downloaded yet.** Its code is in [`iOS/`](iOS), and you can [build it yourself](#build-the-iphone-app). It needs iOS 18 or newer, a passcode, and Face ID or Touch ID.

<p>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-codes-dark.png"><img src="Design/screenshots/iphone-codes.png" width="230" alt="The iPhone app, listing accounts with their codes"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-trash-dark.png"><img src="Design/screenshots/iphone-trash.png" width="230" alt="The Trash on the iPhone, with Put Back and Delete for Good for each account"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-face-changed-dark.png"><img src="Design/screenshots/iphone-face-changed.png" width="230" alt="The iPhone app asking for the Recovery Key because Face ID changed"></picture>
</p>

<p>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-settings-dark.png"><img src="Design/screenshots/iphone-settings.png" width="230" alt="Settings on the iPhone: Look with Match System, Light and Dark, Show website icons and Hide codes, Unlock with Access PIN, and one Done button at the bottom"></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="Design/screenshots/iphone-devices-dark.png"><img src="Design/screenshots/iphone-devices.png" width="230" alt="The Devices page on the iPhone: this iPhone with Rename, and an iPad and a Mac, each with when it was last used and Remove"></picture>
</p>

- **Get a code.** Touch an account anywhere to copy its code. iOS clears it after 30 seconds. Touch the **i** to see the account, edit it, show its setup QR, share it or delete it.
- **Hide codes.** Turn this on in Settings if others can see your screen. The list then shows no codes and no **i**. Touch an account to open it and see its code. It is off at first, and each device has its own setting.
- **Add an account.** Point the camera at a QR code, choose a photo, paste, or type the key.
- **Locked when you are not using it.** Face ID or Touch ID opens it. It locks when you leave the app, and after three minutes without a touch.
- **The same Trash.** A deleted account waits for 30 days. With iCloud on, you can delete it on the iPhone and put it back on a Mac, or the other way round.
- **The same backups.** It exports and imports the same `.touchotp` files.
- **Settings** covers the whole screen, with the same groups as on the Mac: Look (with **Show website icons** and **Hide codes**), Unlock (**Access PIN**), iCloud (**Recovery Key**, **Devices**, **Daily Backups**, **Turn Off iCloud**), Backup (**Export**, **Import**, **Trash**), Sharing (**People**, see [Share an account](#share-an-account-with-a-person)) and About (with the privacy policy and help). Each page opens full screen with its own buttons at the bottom, and **Done** closes Settings.

**How it syncs.** It uses the same encrypted files in your own iCloud as [your Macs](#icloud-backup-and-several-macs), with the same Recovery Key. Each device writes only its own file and reads the others. The iPhone keeps its own vault, so codes work without the internet. iCloud is optional. Without it, the iPhone app works on its own.

**When Face ID changes.** Someone who knows your iPhone passcode could add their own face and open your apps with it. So TouchOTP remembers which faces were set up. If that changes, it asks for your Recovery Key once before it opens. Your Mac shows it under **Settings → Recovery Key**. An iOS update can also cause the question. With iCloud off there is no Recovery Key, so TouchOTP waits one hour instead. The same goes for fingers on an iPhone with Touch ID.

Keep the Recovery Key somewhere that has its own password. A password manager on the same iPhone that opens with the same face does not help.

### Copy on one device, paste on another

A code you copy on your iPhone or iPad can be pasted on your Mac, and the other way round. This is Apple's Universal Clipboard. The devices must be near each other and signed in to the same Apple Account, with Bluetooth and Wi-Fi on. If nothing arrives, see [what Apple says both devices need](https://support.apple.com/102430).

The device you copied on clears the code after 30 seconds. TouchOTP cannot clear it on the other device, where it may stay longer. A Recovery Key you copy travels the same way, from a Mac too, and clears after the same 30 seconds. TouchOTP copies no other password.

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

The Terminal list closes after 60 seconds.

### Every command

| Command | What it does |
| --- | --- |
| `otp` or `otp list` | List every account |
| `otp words` | Search names, usernames, addresses, tags and notes |
| `otp search words` | Search for a word that is also a command, such as `otp search trash` |
| `otp vault` | Open the vault window |
| `otp trash` | Open the Trash window, to put a deleted account back |
| `otp add` | Add an account with a setup key or link |
| `otp scan` | Drag a box around a QR code on screen (macOS 14) |
| `otp qr` | Add an account from a picture of a QR code |
| `otp edit` | Choose an account and edit it |
| `otp remove` | Choose an account and move it to TouchOTP's Trash |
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
| The shortcut shows every account, not the website's | Read the line above the list. If it says browser access is off, allow your browser in **System Settings → Privacy & Security → Automation → TouchOTP**. If it names the site, add that address to the account |
| The shortcut does nothing | Check that the shield is in the menu bar. Another app may use the same keys, so choose new ones in Settings |
| Scanning keeps asking for permission | Turn on TouchOTP in **Privacy & Security → Screen & System Audio Recording**, then quit and reopen it. If it still asks, remove TouchOTP from that list and allow it again |
| The scanner finds no code | Include the white border and only one QR code. Sign-in and passkey QR codes are a different kind and don't work |
| A website refuses the code | Wait for the next code, and check that your Mac sets its clock automatically in **General → Date & Time** |
| Touch ID is unavailable | Open the lid or use a keyboard with Touch ID. Unlock your Mac with its password first if it has just restarted |
| A new Mac doesn't offer to connect | Check that both Macs use the same Apple account with iCloud Drive on, then wait a few minutes |
| The shield menu has no **Check for Updates…** | Your version is older than 2.0, or you built it yourself. Install the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest) by hand, or build again |
| An update cannot be installed | Move TouchOTP to **Applications** and open it from there, not from the disk image. Otherwise install the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest) by hand |
| "This share has expired" | Ask the sender to share it again; a share opens for 24 hours |
| "This share was changed" | Update to TouchOTP 2.7.5 or newer and open the file again. If it still says so, ask the sender to share it again |
| "Sharing is not available on this Mac" | Your copy was built from source. Install the [latest release](https://github.com/wilsonmattos/touchotp/releases/latest) |
| Settings says the iCloud update failed | Your accounts are safe on this Mac. TouchOTP tries again the next time you open the vault or make a change. If it says that a file is still downloading, or that iCloud has newer changes, wait a minute and open the vault again |
| "The Recovery Key was changed on another device" | Your accounts here are kept. Choose **Enter New Recovery Key** and type the new key, which that device shows in Settings, see [Change the Recovery Key](#change-the-recovery-key) |
| "TouchOTP was started over on another device" | Another device chose **Start Over in iCloud**. Your accounts here are kept. Enter the new key to connect. If no device has it, turn iCloud off on this device and on again. See [If you lost your Recovery Key](#if-you-lost-your-recovery-key) |
| "iCloud has another Recovery Key" | The files in iCloud use a key that this device never had. Your accounts here are kept. Type that key to connect. If no other device has it, turn iCloud off on this device and on again |
| "Another device uses a different Recovery Key" | See **Two keys in use** under [Change the Recovery Key](#change-the-recovery-key) |
| "iCloud has not brought the newest TouchOTP file of this device yet" | Your changes are kept on this device and are sent once the file has come. Check that the device is online. If it never comes, turn iCloud off on this device and on again |
| "This Recovery Key was replaced by a newer one" | Enter the newer key. A device that is still connected shows it under **Settings → Recovery Key**. If no device has it, see [If you lost your Recovery Key](#if-you-lost-your-recovery-key). For accounts that only the old key opens, see [A Recovery Key that was replaced](#a-recovery-key-that-was-replaced) |
| Nobody has the Recovery Key anymore | Choose **Start Over in iCloud** where TouchOTP asks for it. What is in iCloud is set aside, not erased, and this device starts a new iCloud copy with its own accounts. Update TouchOTP on every device first, because an older version may still use the old key. |
| "The iCloud copy was deleted" | Another device chose **Delete the iCloud Copy**, or TouchOTP's data was deleted in your iCloud settings. Your accounts here are kept. **Turn On** begins a new iCloud copy |
| "Deleting the iCloud copy did not finish" | Part of it could not be erased. Nothing on this device changed. Choose **Delete the Rest** in Settings |
| **Delete** is not available in Delete the iCloud Copy | Another device still uses iCloud. The page lists it. Turn iCloud off there, or **Remove** it, then **Check Again**. Or iCloud has not brought the newest file of this device yet, and the page says so |

Still stuck? [Open an issue](https://github.com/wilsonmattos/touchotp/issues/new/choose), and never include setup keys, QR codes, live codes or backup files.

### Uninstall

1. Make sure you can sign in to every account another way.
2. Turn off **Start at login** in Settings, quit TouchOTP, and move it from Applications to the Mac's Trash.
3. To erase your accounts as well, including those in TouchOTP's own Trash, delete the folder `~/Library/Application Support/TouchOTP`. To remove your files from iCloud too, first choose **Settings → Turn Off iCloud → Delete the iCloud Copy** on the last device that uses it, see [Delete the iCloud copy](#delete-the-icloud-copy). This cannot be undone.

## Build it yourself

You need recent Apple Command Line Tools (run `xcode-select --install`). Your copy has no third-party code in it. The one piece of outside data is the Public Suffix List in `Sources/Suffixes.swift` (see [License](#license)). In the project folder run

```bash
bash install.sh
otp doctor
```

The installer builds for your Mac, runs the tests, signs the app, and puts it in Applications, which needs an administrator account but no sudo. It also installs the `otp` command. `bash install.sh --test` builds and tests without installing, and `--dmg` makes a disk image in `dist/`.

Your build is signed only for your Mac. macOS may ask for browser and screen access again after each rebuild, and a new Mac asks for the Recovery Key instead of connecting through iCloud Keychain. It has no Access PIN and no sharing either, because both need the Keychain that only the released app is signed for; Settings does not show them. It also keeps its iCloud files in a separate folder from released versions. Set `TOUCHOTP_SIGN_IDENTITY` to use your own signing identity.

**Updates are only in released copies,** because an update is signed for the released app. To update your own copy, pull the new code and run `bash install.sh` again. `bash install.sh --updater` builds the app the way it is released, to check that part, and installs nothing. It downloads the [Sparkle](https://sparkle-project.org) framework once, in one fixed version with a fixed checksum, into `.build/`.

### Build the iPhone app

Everything below runs on a Mac with macOS 15 or newer, uses demo accounts only, and needs no Apple account.

```bash
bash iOS/test.sh                     # tests the app's logic; Command Line Tools are enough
bash iOS/check.sh                    # compiles the app and checks its rules; needs Xcode
bash iOS/sim.sh shot full list       # a picture from the iOS simulator; needs Xcode
bash iOS/sim.sh stop
```

`sim.sh` uses the iPhone 18 Pro simulator and puts its pictures in `.build/shots`. The names of the demo accounts and screens are at the top of `iOS/App/Logic/DemoServices.swift`.

**To run it on your own iPhone** you need a paid Apple Developer membership, because iCloud is not available to free accounts. The names in this project belong to the released app, so use your own:

1. Open `iOS/TouchOTP.xcodeproj` in Xcode and choose your own team and bundle identifier.
2. Create an iCloud container of your own. Put its name in `iOS/Config/TouchOTP.entitlements`, `iOS/Config/Info.plist` and `Sources/Cloud.swift`, in place of `iCloud.com.rapidcrush.touchotp`.
3. Change the Keychain group in `iOS/Config/TouchOTP.entitlements` to your bundle identifier.

Such a build has its own iCloud folder. It does not share accounts with released versions, or with a Mac app that `install.sh` built. Use an exported backup to move accounts. `iOS/archive.sh` makes the maintainer's test builds and is not needed for this.

## Security decisions

* All metadata and secrets are encrypted together. Apple CryptoKit performs AES-256-GCM using a key derived by HKDF-SHA256 from Secure Enclave P-256 key agreement. The local envelope includes the hardware-wrapped private key representation and a public peer key. The plaintext private key is never requested. Apple controls biometric authorization of the private operation. The app never handles fingerprint data.
* A fresh LAContext is created for each vault opening. The biometric rule is `.biometryAny` plus `.privateKeyUsage`, with no configured password or Watch alternative. Fingerprint changes do not intentionally invalidate access. Anyone enrolled for your Mac user can unlock it. Keep the Mac login secure.
* The optional Access PIN is a second Secure Enclave P-256 key whose rule is `.privateKeyUsage` plus `.applicationPassword`, accessible only while the device has a passcode and only on this device. The PIN reaches the chip through `LAContext.setCredential(_:type:.applicationPassword)` with no prompt. The vault key is sealed to it by P-256 key agreement, HKDF-SHA256 and AES-256-GCM, authenticated with a hash of the vault's header, so a PIN of a vault that was set aside opens nothing. Wrong tries are counted in this device's Keychain, never synchronized, before the chip is asked. `bash iOS/check.sh pin` fails the build when any other key rule appears.
* Sharing uses two more Secure Enclave P-256 keys per device (key agreement and signing), with the rule `.privateKeyUsage`, this device only, while unlocked. A share is sealed per receiving device with an ephemeral P-256 key, ECDH, HKDF-SHA256 and AES-256-GCM; the header binds the version, share ID, sender name, time made and deadline, and the sending device signs the whole file. A card is signed by one of the owner's devices and names no devices. The 6 words are PBKDF2-HMAC-SHA256 (100,000 rounds) over the card keys, or over both cards for a reply: 54 bits. The 24-hour limit and the one-time open are enforced by the receiving app, not by the file. A device's sharing keys are deleted when its vault is erased or a new vault is made there, so a device handed on cannot sign as its old owner.
* Backups use independent AES-256-GCM encryption with a random 32-byte salt, PBKDF2-HMAC-SHA256 with 1,200,000 iterations, NFC-normalized UTF-8 password bytes and a random nonce. The authenticated header fixes the format version and salt. This prevents silent tampering, but cannot stop someone with a copy trying weak passwords offline.
* Copying a code marks the pasteboard transient and concealed. Universal Clipboard may offer the code to nearby devices of the same Apple Account, because a code is worthless soon after. A copied Recovery Key may travel like a code, from the Mac as from the iPhone and iPad. A File Password is never copied: you type it. A short-lived helper attempts to clear the copied value after 30 seconds, provided the pasteboard is unchanged. The full 30 seconds leaves time to paste a code copied just before rollover, though a site may refuse an expired code. The cleanup is best effort and covers only the Mac you copied on, not a device that received the code. On the iPhone and iPad, iOS removes the copy after 30 seconds. Clipboard history tools can ignore markers and other local processes may read the code. Exclude the app from clipboard managers. Never put setup secrets or Recovery Keys in shell arguments.
* Decrypted accounts exist in application memory during use. While the vault is open, its accounts stay decrypted so that opening or adding one needs no second touch. Adding from the shield or `otp` unlocks the vault before the form, and it stays unlocked while you fill the form in. The accounts are dropped when the vault closes, and the vault closes when the Mac goes to sleep, the screen locks or the screen saver starts, with every form, question and file dialog open in it. Showing a setup QR always asks for Touch ID again. Swift does not guarantee wiping all copies. The idle time limits apply to the vault and code windows, not to forms and file dialogs, so a form you leave open on an unlocked Mac stays open until you close it. Close dialogs before leaving your Mac. A compromised login, malware, clipboard monitoring, screen capture and a malicious replacement app are outside this design's protection. Use separate factors for sensitive administrator accounts.
* Released downloads are signed with an Apple Developer ID, use the hardened runtime and are notarized by Apple. A build of your own is signed only for your Mac.
* Released copies update themselves with [Sparkle](https://sparkle-project.org), the only third-party code in the app. Both the list of updates and the disk image must carry an Ed25519 signature made with the project's update key, whose public half is inside the app. The signature is checked before the disk image is opened. Sparkle can accept a disk image with another key if it has the same Apple Developer ID. TouchOTP turns that off, so neither GitHub nor a stolen Apple certificate is enough to send you an update. The price is that a lost key means one update by hand for everyone. An older version, a list made for another app and an installer package are refused. The updater runs only in the menu bar app, never in an `otp` command. Whoever controls the update key and the release page could still ship a bad update, as with any app that updates itself.

The steps used to check TouchOTP on a Mac are in [TESTING.md](TESTING.md). TouchOTP has not had an independent security audit. Please [report weaknesses privately](SECURITY.md).

## License

[MIT](LICENSE). Copyright (c) 2026 Rapid Crush, Inc. Free to use, change and share, with no warranty.

`Sources/Suffixes.swift` is a copy of the [Public Suffix List](https://publicsuffix.org) and stays under its own license, the [Mozilla Public License 2.0](https://mozilla.org/MPL/2.0/). `Design/suffixes.swift` makes it from a newer list.

Released copies include [Sparkle](https://sparkle-project.org) 2.11.0, under the [MIT license](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE) and those of the parts it contains. The full text is in the app, in `Contents/Resources/Sparkle-LICENSE.txt`.

TouchOTP is an independent project, not affiliated with or endorsed by Apple. Touch ID is a trademark of Apple Inc.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and report security problems [privately](SECURITY.md).
