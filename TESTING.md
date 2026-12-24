# Verification guide

## What was run here

The build workspace was Linux x86-64. The portable Swift code was compiled with Swift 6.1.2 in Swift 5 language mode, the Swift Crypto 3.6.1 implementation of the CryptoKit API, and OpenSSL for the Linux PBKDF2 test shim. The Mac build uses Apple CryptoKit and CommonCrypto directly.

- 212 checks include all 18 RFC 6238 cases, rollover, Base32, token-link parsing, invalid secret rejection, metadata search, URL parsing and host boundaries, merge handling, an independently calculated PBKDF2 vector, AES-GCM authentication, round trips and corrupted or wrong-password backups.
- Four pseudo-terminal tests cover navigation, live redisplay, Return-only copy through a fake callback, backing out, Ctrl-C, automatic timeout and restoration of terminal echo.
- An additional temporary harness exercised file creation, reopening, stale-write rejection and deletion with a software P-256 test double. The production app includes no software fallback.
- Swift frontend syntax parsing, shell syntax, C terminal compilation and plist validation were run. These do not type-check the Mac frameworks, verify a Mac build or validate device security.

## Review fixes, checked on macOS 27.2

The Mac build passes 227 checks and the four terminal tests. The real menu controller, picker and setup QR window were also run on a Mac with demo accounts and no Touch ID. A second shortcut press while the picker is open no longer opens a second one, and the search field takes focus. Issuer variants, leftover Base32 bits and vaults or backups with one odd record are covered by the portable checks. The 30-second clipboard clear, focus after a Touch ID prompt, screen scanning and the Secure Enclave still need the manual checks below.

## The vault

1. Choose **Open vault** from the shield, click the Dock icon, and press the shortcut away from a browser. Each opens the vault after one Touch ID prompt. The shield menu has no **Find a code** item.
2. On a sign-in page of a site with a saved demo account, press the shortcut. Only that site's accounts are listed. Clicking the **✕** on the site tag in the filter, or pressing Delete with the filter empty, lists every account, and **Clear** at the right end of the filter removes the tag and any typed text. On a site without one, the vault says **No codes saved for this site** and offers **Add code**.
3. Open an account. Its code shows without a prompt. Choose **Edit…**, change the notes and save, then delete another demo account: neither asks for Touch ID. Choose **Show setup QR…**: it asks first, then asks for Touch ID.
4. Open the vault and click another app. The vault closes. Open it again: it asks for Touch ID.
5. Open the vault, then the account page, and put the Mac to sleep from the Apple menu. Wake it: the vault is gone, and opening it asks for Touch ID. Do the same with the Edit form open and some text typed in it (the text is gone and nothing was saved), with the Trash open, with a delete question open, and with the setup QR showing. Repeat it with **Lock Screen** from the Apple menu, and with the screen saver (start it from a hot corner or wait for it).
6. Open the vault, choose **Add code**, then **Scan QR from screen**, and scan `Tests/Public-demo-only.png`. **Save** asks for no Touch ID, and the new account's page opens with its code. **Vault** leads to the list with the account in it. Delete it, then scan again with **Scan QR from screen** in the shield menu: Touch ID is asked once, before the form. Cancel that prompt on another try: no form opens and nothing is saved.

## Updates in 2.0

Only a released copy has the updater. `bash install.sh --updater` builds one, checks the signature of every program in it and installs nothing. These steps need two releases, the older one installed in Applications. Use a Mac whose accounts are backed up.

1. Open the older version. Within a minute the shield is filled in and its menu says **Update to** and the new version. No window opens, and nothing takes the focus.
2. Open the vault, then choose that line. The vault stays, and the update window comes after you close it. Its link opens the release page.
3. Open the vault again while the update downloads. **Ready to Install** comes only after the vault is closed. Copy a code and choose **Install and Relaunch** right away: the app closes after the code has been cleared.
4. After it has opened again, the menu shows the new version. The accounts are there after one Touch ID prompt. Check the shortcut on a website, a QR scan, **Start at login** in Settings and in System Settings, and that iCloud says it is on. macOS must not ask again for access to the browser or the screen.
5. Choose **Check for Updates…**. It says that you have the newest version.
6. Turn off **Check for updates automatically**. **Install updates automatically** goes off with it and cannot be turned on. Quit and open the app: it does not look. **Check for Updates…** still does.
7. With both switches on and an older version installed, leave the Mac alone. After two minutes the new version is running.

## Trash in 1.6

The portable checks cover the trash rules: 30 days, wrong clocks, deleting on one device and putting back on another, deleting for good, and old files. They also play thousands of random histories with several devices and check that all of them end with the same accounts. The windows need a Mac. Use demo accounts such as the public RFC test key below, never a real one.

**On one Mac**

1. Open the vault and delete a demo account. The question must say that it goes to the Trash in TouchOTP and that you have 30 days. Press Return: nothing is deleted. Ask again and press Esc: the same. Then choose **Delete**.
2. The Trash button at the bottom left of the vault now says **Trash (1)**. The account is not in the vault's list, in `otp list` or in a new exported backup. The Mac's own Trash in the Dock has nothing new. The shield menu has no Trash item.
3. Click **Trash (1)**. Expect no prompt and **30 days left**. Choose **Put Back**. There must be no prompt, the window stays open, and a line at the top says that the account **is back in your list**. Choose **← Vault**: the vault opens without a prompt and lists the account. Opening it asks for nothing, and it gives the same code as before.
4. Delete it again and search for it in the vault. It is not listed, and **Open Trash** is offered below. Close the vault, then open the Trash with `otp trash`: it asks for Touch ID once. Choose **Delete for Good…**, then Cancel. The account must still be there, and the arrow keys and Esc must still work. Do it again and confirm. It is gone, and the window says **Trash is empty**.
5. Delete two accounts and choose **Empty Trash…**. The question must name TouchOTP's Trash and say how many accounts will be deleted. Confirm it.
6. Open the Trash and switch to another app. It must close. Open it again and wait two minutes. It must close. Do both once more with a question open: the question closes too, and nothing is deleted.
7. Cancel the Touch ID prompt of the Trash. Nothing opens and no message appears.

**On two devices with iCloud on**

1. Delete a demo account on the first. Wait a minute and open the Trash on the second. The account is there with the same days left.
2. Put it back on the second. Open the vault on the first: it is back, with the same code.
3. Delete it again and delete it for good on the first. After the second has been opened once, it is in neither Trash.
4. Turn iCloud off on one device. Its Trash must keep its accounts. Put one back there, then turn iCloud on again: it stays in the list, and comes back on the other device.
5. Turn iCloud off on one device, delete an account on the other, and turn iCloud on again. A message must say that the account went to the Trash, and its button must open the Trash.

**With a device that still has 1.4**

1. Delete a demo account on the updated device. On the old one it disappears from the list, as before.
2. Put it back on the updated device. It returns on the old one.
3. Delete it on the old device, then open TouchOTP on the updated one. The account is in the Trash there, with 30 days left.
4. Add and edit an account on the old device. Nothing in the Trash of the updated one may change.

## The iPhone app

GitHub runs the first two of these for every pull request.

- `bash iOS/test.sh` runs the app's logic on a Mac without a phone: locking, the vault file, iCloud, adding accounts, the Trash and the Face ID check. Every test has a number, and `bash iOS/test.sh T-137` runs only the ones with that number.
- `bash iOS/check.sh` compiles the app for a real iPhone without signing it. It also checks that the release build has no demo accounts, that no screen uses red, that Apple's privacy list is complete, that the Mac app and the iPhone app have one version (`version`), and that build numbers follow their rules, on made-up data (`number`).
- `bash iOS/sim.sh shot <accounts> <screen> [dark] [big]` takes a picture in the simulator, for example `shot trash trash dark`. A picture proves nothing until somebody has looked at it.

The simulator has no security chip, no camera and no real iCloud. So these need a signed build on a real iPhone. Use demo accounts.

1. Open the app. It must ask for Face ID before any code is visible. Cancel: no code, and a button to try again. Open the app switcher: the preview must show no codes.
2. Leave the app and come back. It asks again. Leave it in front for three minutes without touching it. It locks.
3. Scan `Tests/Public-demo-only.png` from another screen and save the account. Compare its code with the Mac app across a change of code.
4. Touch the account, wait 30 seconds and paste. Nothing may be pasted, unless you copied something else.
5. Choose **Show setup QR**. It asks for Face ID again and hides after 30 seconds, and when you leave the app or record the screen.
6. Turn iCloud on with a Mac that already uses it. The accounts of both must be on both. Then go through **On two devices with iCloud on** above, with the iPhone as one of them.
7. Turn on Airplane Mode. Codes still work. Edit an account, then go online and open the app again. The change reaches the Mac.
8. Add another face in the iPhone's settings. TouchOTP must ask for the Recovery Key and must not open with a wrong one. With the right one it opens, and does not ask again. Repeat with iCloud off: it opens after one hour. Remove the extra face afterward.
9. Set the largest text size. Every button can be reached, and no code is cut off.

## Access PIN

`bash iOS/test.sh T-440` to `T-448` check the rules on a Mac with a stand-in chip and Keychain, and `bash iOS/check.sh pin` reads the key rules. Only a real device shows that the chip itself takes the PIN. Use demo accounts, and a PIN you use nowhere else.

**iPhone (and iPad)**

1. Set an Access PIN in **Settings → Access PIN**. Face ID or Touch ID is asked once more before it is kept.
2. Lock the app and open it again. Cancel Face ID. **Use Access PIN** appears below **Unlock**. Enter the PIN: the codes open without Face ID.
3. Lock again, cancel Face ID, and enter a wrong PIN 5 times. TouchOTP says to wait 1 minute, and no field is shown during the wait. Then enter the right PIN: it opens, and the count starts again.
4. Cancel Face ID and try your iPhone passcode as the PIN. It must not open.
5. In **Settings → Access PIN** choose **Turn Off Access PIN**, then **Turn Off**, and use Face ID. Lock the app and cancel Face ID: **Use Access PIN** is gone.

**Mac**

1. Open **Settings**, choose **Access PIN** under **Unlock**, enter a PIN twice, choose **Save**. Settings is already unlocked, so Touch ID is not asked again.
2. Open the vault and cancel Touch ID. The **Access PIN** window opens. Enter the PIN: the vault opens.
3. Open the vault again, cancel Touch ID, and choose **Cancel** in the PIN window. Nothing opens and no message appears.
4. In **Settings → Access PIN** choose **Turn Off Access PIN**, then **Turn Off**, and use Touch ID. Open the vault and cancel Touch ID: no PIN window opens.

A copy built from the source cannot keep the PIN, because it is not signed for the Mac's own Keychain. The row is not shown there.

## Mac Settings and Touch ID in 2.7.4

Use demo accounts only.

1. Open **Settings** from the shield. Touch ID is asked once. Visit Devices, Daily Backups, People, Access PIN and the iCloud group: no page asks again.
2. Open the vault, unlock it, and click the gear. Settings opens with no prompt.
3. In Settings, do each of these and check that each asks for Touch ID once, every time: Show Recovery Key, Copy Recovery Key, Change Recovery Key, Change Access PIN, Turn Off Access PIN, Export, Remove (a device), Start Over in iCloud, Delete the iCloud Copy (also Delete the Rest) and Turn Off iCloud. Setting a first Access PIN asks too. Delete the iCloud Copy asks at the moment you delete. Cancel the prompt: nothing changes.
4. With Settings open, put the Mac to sleep, then wake it. Repeat with Lock Screen and the screen saver. Settings must be gone, and anything typed or shown (a Recovery Key, a PIN, a File Password) must be gone with it.
5. Open a Settings page and type something in it, click another app, then come back. The page is closed and what you typed or showed is gone, the Settings list is still there, and the next page asks for Touch ID once. Its pages then stay quiet. Leave Settings alone for 180 seconds: it closes.
6. Cancel Touch ID when Settings opens and use the Access PIN. Everything in Settings works except the ten actions in step 3, which still need Touch ID.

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
7. Export a test backup. Import with an incorrect File Password first. Verify that no records change. Import on the other Mac with the right File Password, compare codes and check that repeating the import adds no duplicates. Edit the notes of one account and import again: it is skipped, and your edit stays.
8. When satisfied, remove disposable records. Pilot a low-risk account with its recovery method available. Do not depend solely on this build for access.

If a build or device check fails, preserve the error text, macOS version and output of `xcrun swiftc --version`. Never share your setup QR, backup file, password, recovery codes, or screenshots containing active credentials.

## Sharing in 2.7

These need real devices, because AirDrop and iCloud cannot be tested in a simulator. Use two people with different Apple Accounts (one owner's devices share People), and demo accounts only.

1. AirDrop a share to an iPhone or iPad within 24 hours of making it. It lands in Files > Downloads. Tap it once: TouchOTP opens (after Face ID or Touch ID) on Shared With You, without the Share step. Choose Add Account, and check that the file is still in Downloads.
2. Person A chooses Send My Card and sends it. Person B opens it and chooses Send Your Card Back. A opens the reply. Both screens show the same 6 words; read them once on a call, both choose They Match, and check that each now has the other in People.
3. Add a person by code. On an iPhone or iPad choose **Show My Code** on one device and **Scan Their Code** on the other: the person is added at once. On a Mac choose **Scan Their Code** with the other device's code on screen: it shows 6 words, and the same 6 words are under **My Code** on the other device, on the Mac and the iPhone. Check that the words match, and that the Mac adds the person only after you confirm them.
4. Open a share more than 24 hours and 2 minutes after it was made (24 hours plus 2 minutes for clocks). It must say "This share expired at <time>. Ask <name> to share it again.", with the date before the time if the deadline was on an earlier day.

## Cards and shares in 2.7.5

On real devices, with demo accounts only.

1. On a Mac, open **Settings → Sharing → People**, choose **Add Person**, then **Send My Card**. The share menu opens with the card file. Send it, and check that it arrives.
2. On a Mac, open a card someone sent you and choose **Send Your Card Back**. The share menu opens with your card file. Send it, and check that it arrives.
3. Send a card from a Mac to a real iPhone by Messages. In Messages, touch and hold the file, tap **More**, choose **Save to Files**, then tap the file in the Files app. TouchOTP opens the card.
4. Do the same with a share, within 24 hours of making it. TouchOTP opens it on Shared With You.
5. On a Mac, choose **Save as File…** in the share menu from all three places: **Send My Card**, **Send Your Card Back**, and **Share via TouchOTP** on an account's page. Each time, pick a folder and choose **Save**. The file is there, stays there, and opens in TouchOTP on the other person's device.
6. Save a card again to the same folder under the same name. The Mac asks whether to replace it. Replace it once, and check that the new file opens.
7. With the save panel open, click another app, then come back. The panel is still there and **Save** still writes the file. In Settings, the page behind the panel may have gone back to the list.
8. With the save panel open, lock the screen (Control-Command-Q), then unlock. The panel is gone and nothing was saved.

## Windows and cards in 2.7.6

On a real Mac, with demo accounts only.

1. Open the vault with **Open vault** from the shield and with the keyboard shortcut. Open Settings with **Settings…** from the shield and with the gear in the vault. Each window is centered just below the menu bar, and all of it is on the screen.
2. Move Settings, then choose **Settings…** again: it stays where you put it. Close it and open it again: it is centered below the menu bar.
3. Drag a corner of the vault to make it larger, close it, quit TouchOTP and open it again: it has the same size and is centered below the menu bar. The account page and the Trash have that size too. Click the green button, close the vault and open it again: it has the size you dragged, not the zoomed one.
4. With a second display, if you have one: choose **Open vault** and **Settings…** from the shield on each display. They open on that display. Press the shortcut while typing on each display: the vault opens there. Leave Settings open on the second display and unplug it: Settings moves to the other screen, all of it in view.
5. Open a card someone sent you and choose **Send Your Card Back**. Close the share menu without sending: the page does not say that your card is on its way. Choose **Send Your Card Again** and send: now it does.
6. Choose **Send My Card**, close the share menu and leave the page open for 5 minutes. The page stays, and **Send Again** opens the share menu with a new file.
7. With iCloud on, open **Settings → Recovery Key** and choose **Show Recovery Key**. While Touch ID asks, close Settings, then approve: nothing opens. Open Settings again: no key is shown.

## Locks in 2.7.7

On real devices, with demo accounts only. No step here uses Start Over or Change Recovery Key.

1. iPhone, iCloud on: delete a demo account that an earlier day's backup has. Open **Settings → Daily Backups**, choose that day and the account, confirm, and lock the iPhone at once. The lock screen names no account. Unlock and open TouchOTP: the account is either back, whole, or still missing.
2. Mac: choose **Import encrypted backup** from the shield and, with its window open, lock the screen (Control-Command-Q). Unlock: the window is gone, nothing was imported, and opening the vault asks for Touch ID. Do the same with **Export encrypted backup**: no file was written.
3. iPhone: in **Settings → Access PIN**, set a PIN and lock the iPhone while Face ID asks. Unlock and open the page again: no PIN was set. With a PIN already set, do the same with **Change Access PIN**: the old PIN still works.

## Recovery Keys and locks in 2.8.0

On real devices. Use demo accounts only.

**Locks, panels and windows**

1. Mac: choose **Send My Card** and leave the share menu open. Lock the screen (Control-Command-Q) and unlock: the menu is gone and nothing was sent. Do the same from **Share via TouchOTP…** on an account's page. Then leave a share menu open for 5 minutes: it closes by itself.
2. Mac: save to a file server or a slow USB drive, once with **Export encrypted backup** and once with **Save as File…**. The app keeps working while it copies, and the file in that place opens. Try again and disconnect the drive or the network during the copy: TouchOTP says that it did not work, and there is no half file under that name. If a copy takes more than 10 seconds, quit TouchOTP during it: it waits up to 10 seconds, and at the next opening it says that the file may not be saved.
3. Mac: lock the screen with the panel of **Add from QR image** open, then with **Import encrypted backup**, then while drawing the box of **Scan QR from screen**. After you unlock, the panel or the box is gone and nothing was added.
4. iPhone: lock it with the file panel of **Import** open, with the place to save an **Export** open, and with the photo picker of **Add an account** open. After you unlock, the panel is gone and nothing was added or saved.
5. iPhone: choose **Show setup QR** and lock while Face ID asks. The question leaves the screen, and no code is shown after you unlock.
6. iPhone: with another device connected and iCloud off on this one, open the page that connects, choose **Type Another Recovery Key** if it shows only **Connect**, type part of a key, and lock. Open the page again: the field is empty.
7. iPhone, iCloud on: add another face in the iPhone's settings, open TouchOTP and leave the page that asks for the Recovery Key alone for 3 minutes. It locks. Remove the extra face afterward.
8. Mac with a second display: drag the vault larger on the larger display, then unplug that display with the vault open. The vault moves to the other screen, all of it in view. Plug the display in again: the vault has its size and place back. Do the same with Settings.

**Recovery Keys, once, with a test Apple Account**

Use a throwaway Apple Account and invented accounts, and export a backup first. These steps change or set aside what TouchOTP keeps in that iCloud.

1. Import: export a backup on the Mac, edit the notes of one account, then import the file. It says that there are no new accounts, and your edit is still there.
2. Get My Accounts: connect the Mac and the iPhone, and save the Recovery Key. Delete TouchOTP from the iPhone. On the Mac, choose **Change Recovery Key**. Install TouchOTP on the iPhone again, choose **Type Another Recovery Key** and type the old key. The question says that a newer key replaced this one. Lock the iPhone with the question open: after you unlock it is gone, and nothing was added. Ask again and choose **Get My Accounts**: the accounts are in the list, and iCloud is still off. Then **Connect**: no account is there twice.
3. Two changes at once: with the iPhone in Airplane Mode and the Mac offline, choose **Change Recovery Key** on both. Go online and open both, more than once. They end on one key, the one whose change lost says that the key was also changed on another device, and no account is gone.
4. A restored Mac: quit TouchOTP and copy the folder `~/Library/Application Support/TouchOTP` to another place. Open TouchOTP, change the Recovery Key, add an account, and check that Settings says that iCloud is on. Quit, put the old copy of the folder back in place of the new one, and open TouchOTP. It takes the new key by itself or asks for it, and then the added account is there again.
5. Start Over with one device offline: connect the Mac and the iPhone. Put the iPhone in Airplane Mode and add an account on it. On the Mac, choose **Turn Off iCloud**, **Keep the iCloud Copy**, remove the Recovery Key from iCloud Keychain, connect, and choose **Start Over in iCloud** where it asks for the key. Then take the iPhone online, open TouchOTP and wait two minutes. It says that TouchOTP was started over, and keeps every account, the new one too. Enter the new key: both devices have every account, none twice.

## iCloud key tools in 2.5

Use a throwaway Apple Account with demo accounts only; these steps change or erase everything TouchOTP keeps in that iCloud.

1. On a connected device choose Settings → Recovery Key → Change Recovery Key. The other devices take the new key from iCloud Keychain, or ask for it in Settings (Mac: Type the New Recovery Key; iPhone and iPad: Enter New Recovery Key), and refuse the old one.
2. Turn iCloud off on one device, remove the Recovery Key from iCloud Keychain, and connect it: where it asks for the key, Start Over in iCloud is offered. After it, a Set Aside folder holds the old files, and another device says TouchOTP was started over and asks for the new key.
3. Turn iCloud off on every other device with Keep the iCloud Copy (or Remove them on the page), then choose Turn Off iCloud → Delete the iCloud Copy on the last one. Delete becomes available only then. Afterward a device that comes back with iCloud on keeps its accounts and says the iCloud copy was deleted.

## Reproducing the Linux checks

Use a disposable empty scratch folder outside the source tree with the Swift Crypto 3.6.1 source unpacked into a child folder named swift-crypto. With Swift, gcc, OpenSSL development files and Python 3 installed, run

```bash
bash Tests/linux-test.sh /path/to/scratch
python3 Tests/terminal.py /path/to/scratch/.build/debug/Check
```

The test script writes a SwiftPM project in that scratch folder. Neither the Linux shim nor downloaded Swift Crypto is linked into the Mac app.
