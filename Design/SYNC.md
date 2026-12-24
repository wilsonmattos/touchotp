# iCloud backup and several Macs

One feature does both jobs. It is off until someone turns it on in Settings.

## What is stored where

- Each Mac writes one file, `TouchOTP-<device>.touchotp`, in the app's own iCloud container (`iCloud.com.rapidcrush.touchotp`), which appears in iCloud Drive as a TouchOTP folder. Builds without Apple's provisioning profile use an ordinary `TouchOTP` folder in iCloud Drive, so they do not share with released builds by themselves. Each Mac writes only its own file and reads all of them. Two Macs never write the same file, so iCloud never makes conflict copies.
- Every file is complete. It uses the normal password backup format (PBKDF2-HMAC-SHA256, 1,200,000 rounds, AES-256-GCM), so **Import encrypted backup** can open it.
- The Recovery Key is generated, at about 148 bits, unless the user types their own. It is kept, with the key derived from it, inside the vault that Touch ID protects. It is never in preferences or logs.
- A copy of the Recovery Key goes into iCloud Keychain, which Apple encrypts end to end, so a new Mac can connect by itself. Only TouchOTP signed by the same developer can read it. This means that someone who controls the Apple account and a trusted device can connect a Mac of their own. Builds without Apple's provisioning profile skip this and ask for the Recovery Key.
- The live vault stays locked to its own Mac. Nothing encrypted with a device key is shared.

- `TouchOTP/History` holds one dated copy for each day this Mac made or received changes, up to the newest 30. Each is a complete backup with the same Recovery Key. Import fills it in by itself on a Mac where iCloud is on.

## When it runs

- After a change is saved locally, the Mac updates its own file. If that did not happen, because iCloud was in trouble or the app ended too early, the next unlock sees that the file and the vault differ and writes it again.
- A device never writes over its own file while that file knows something that the vault does not: a newer change, or a deleted account. That happens when the vault came back from an older copy, when the Trash beside it cannot be read, or when another window saved while this one waited for Touch ID. The file may then be the last place that has an account. The same goes while iCloud has the file but has not downloaded it, and while iCloud has a newer copy of it than the one that is here: a restored Mac can have an old copy of this file beside its old vault, and only the newer one tells. This wait has no end, because iCloud Drive can take hours. After two minutes Settings names the way out: turning iCloud off and on gives the device a new ID and a new file, and the old file is then read as any other device's, whenever it comes. It is listed in Devices, where it can be removed. The Recovery Key is not changed, and Delete the iCloud Copy is refused, while it is unread. Everything can be opened, changed and saved on the device meanwhile. The next visit that can read the file combines both and sends the result. Settings says so until then. If there is no such file, or nobody can open it because it is damaged, there is nothing to wait for and the device sends as usual. The same while the file is here and the system cannot read it.
- A file of its own that is locked with a Recovery Key that the vault never had is never written over either, by any path. The vault then came back from a copy that is older than a change of the key, and the file may be the last place that has an account. The device reads, writes and sends nothing in iCloud and asks for that key. When iCloud Keychain has it and a note leads to it, the device takes it by itself. With it the device reads its own file like any other and combines both.
- When the vault is unlocked, the Mac reads the files and combines them. Its own is one of them. There is no background process, because a locked vault cannot be read.
- A problem with iCloud never stops the vault from opening or saving. Settings shows it, and the next unlock or change tries again. iCloud downloads files only when asked, so the menu app asks every 30 seconds and when the Mac wakes. Opening the vault waits up to two seconds for a newer file, then goes ahead with what is here.
- Before a combined result replaces the vault, the previous one is kept beside it as `vault.previous`, locked to the same Mac.

## How changes combine

- Each account has a counter and the ID of the Mac that changed it last. The higher counter wins, and the device ID settles a draw. Clocks are not used.
- A removal is remembered the same way, so an account deleted on one Mac is deleted on all of them and does not come back from another. A change newer than the removal keeps the account. The account itself waits in the Trash, see below.
- If two Macs edit one account before seeing each other's change, one whole version wins. The setup key cannot be edited, so codes are never affected.
- Identical accounts that were imported separately become one.

## The Trash

This is a section inside TouchOTP, not the Mac's Trash. A deleted account waits there for 30 days and can be put back as it was, on any device that shares accounts through iCloud. After that, or with **Delete for Good**, it is gone.

**What is stored.** Each deletion has a record: the account's ID, the mark of its removal, the mark of its last change, the time, and a copy of the account. When the copy is gone, the rest stays as long as the removal mark does. Deleted accounts are never in the account list of any file, because earlier versions show a code for everything they find there.

- On the device the records are in `trash.v1` beside the vault, sealed with the vault's key under a header of their own. They are not in the vault file: 1.4 cannot open anything but the account list when iCloud is off, and its next save would drop everything it does not know.
- In iCloud they are one more field in the device's own file, `trash`. Earlier versions skip it. Without deleted accounts the field is left out.
- With iCloud off, a record also remembers the removal mark it had in iCloud (`undone`). When the account is put back, only that note stays, until iCloud is turned on again. It never leaves the device.
- `clock.v1`, beside the vault, holds two earlier times at which the app was open. Nothing in it is secret. See below.
- The daily copies and exported backups never hold the Trash.

**Writing.** Two files cannot change in one step. An account that is deleted is written to the Trash before it leaves the vault. One that is put back leaves the Trash after the vault has it. Wherever the app ends in between, each account is in at least one of the two, and the vault is right about what is live. A Trash file that cannot be read never keeps the vault from opening. It is renamed to `trash.old-<time>` before a new one is written. If it can be read again by then, its records stay, and an account that was deleted for good stays gone. The app goes on with what was written, not with what it had in mind. Only a record that was read when the vault was opened can be deleted for good. Deleting for good, or the end of the 30 days, also deletes a `vault.previous` that cannot be read, because it may hold the key. No other save deletes it for that reason.

**How it combines.**

- The record with the higher removal mark counts. For the same removal, the copy with the newest change is kept, so an edit made elsewhere is not lost.
- Putting back is an ordinary change with a new mark. It wins over the removal on every device, and over deleting for good, whichever came first.
- Deleting for good leaves a note without a copy, so an old file cannot bring the account back.
- An earlier version that deletes an account leaves no record. The next updated device that still has the account keeps the copy, dated on that day.
- With iCloud off there are no marks. Those records get one that loses to every other, so connecting never deletes an account on another device because of this device's Trash.
- Turning iCloud on takes nothing away for good. An account that is live on this device and was deleted elsewhere in the meantime goes to the Trash with 30 new days, on all devices, even if the others deleted it for good. So its key is back in their files until those 30 days are over or somebody deletes it again. The vault notes when iCloud was turned on (`since`). So this also holds when the file with the removal arrives only later. If the clock was not believed on that day, the note is 0, and the device counts as still connecting until its clock is believed. Earlier versions skip that note and drop it with their next save. The app says which accounts went to the Trash this way and offers to open it.
- An account that was put back while iCloud was off stays in the list when iCloud is turned on. Putting back is the newer change, so it outranks the deletion it took back, on every device. A deletion made elsewhere after that one still counts.
- If an account was deleted elsewhere and later also here, while iCloud was off, it keeps the days of the later deletion.
- Two copies of one account that become one leave nothing in the Trash.

**The 30 days.** This is the only place where a clock counts. Each device judges by its own clock, when the vault is opened or saved, and never forces the result on the others. Clocks can be wrong, and then the days must not be lost:

- A clock from before this feature existed erases nothing and writes no date. The same goes for a clock that is behind a time at which this device was open before (`clock.v1`). A deletion made on it has no date and counts from the day a device with a sensible clock sees it.
- A clock that was ahead once and is right now looks the same. So such a device erases nothing until its clock has passed that time again or has run on for 30 days. It may keep an account up to 30 days longer.
- A device that was off for weeks, and whose clock stood still, cannot know. But the others can: a deletion that is news to a device cannot be older than the last time it was open, if that is two days ago or more and it was connected then. Such a deletion counts from now, or from that time if its own clock is not believed either. A file that takes more than two days to arrive has the same effect.
- A date that a device does not believe is still passed on. It may be its own clock that is wrong, and the others know better.
- A date more than two days ahead is not believed. It counts from the day it is noticed.
- A device whose clock is far ahead empties only its own Trash and gets the copies back from the others once its clock is right.

What remains:

- A single device that was off with its clock standing still loses the days it was off, if an account was deleted on it before the clock was set right.
- The protection against slow clocks needs a device that was open before with this version. If a device's clock is a month or more behind when it opens this version for the first time, and an account is deleted on it, the others can take the 30 days for over when they open this version for the first time too. Then the account is gone everywhere. This cannot happen before 2027-01-16, because no date before this feature existed is believed.
- If deleting for good never reached iCloud, and iCloud is turned off on that device before the next unlock, the device's old file keeps the key. Turning iCloud on again brings the account back to the Trash.
- If the Trash file cannot be read while something new is saved to it, a deletion that never reached iCloud is only in the `trash.old-<time>` file from then on. With iCloud off that is true of everything that was in the Trash. An account deleted for good just before may come back to the Trash. No account in the list is affected.
- If iCloud can never download the device's own file again, the device stops sending, and Settings says why. Deleting that file in iCloud Drive, or turning iCloud off and on, ends it.

The Trash keeps every setup key and all text, and up to 4 MB of icons, the newest deletions first.

**What is left after an account is gone for good**

| Place | Until |
|---|---|
| `vault.v1`, `trash.v1`, `vault.previous` and the device's own iCloud file | nothing is left once this device has saved |
| The same files of another device | that device is opened next |
| Daily copies from days when the account was still in the list | 30 newer copies exist. Each device makes one per day with changes and removes only its own, so on a device that is never used they stay |
| The iCloud file of a device that was disconnected or sold | somebody deletes it |
| Exported backups, Time Machine | you delete them |
| `vault.old-…`, `trash.old-…` | they stay. No app opens them |

## Changing the Recovery Key

Settings offers a quiet **Change Recovery Key** on a connected device: on the Recovery Key page, below the key, on the Mac, the iPhone and the iPad, while no new key is waiting to be entered. A warning says that a new key is made and that a device that does not receive it through iCloud Keychain asks for it, so it is saved first. Then Touch ID or Face ID. Without it nothing changes.

1. A new Recovery Key with a new salt is made. The vault takes it and keeps the old one beside it in `earlier`, marked as changed here. The new key goes into iCloud Keychain under an entry of its own (account `recovery-key-<first 8 bytes of its salt>`), so the first entry is never replaced. It is shown at once, "Not saved yet".
2. The next send writes a note, `Keys/<salt of the old key>`, sealed with the old key under a header of its own (`TouchOTP/key-note/1`). It holds only the salt of the new key, never a password, so it tells a device with the old key that the new one replaces it and is no second key made apart.
3. The same send seals this device's daily copies and then its own file again with the new key. Each is written as a new file outside the folder, read back, and only then put in the place of the old one in one step. An end at any moment leaves the old file or the new one, and the vault holds both keys throughout, so every file in iCloud can be read here. Every send repeats what is left.
4. The change is settled, and the old key is over, only when all of this holds: iCloud's list is complete; this device's daily copies and its own file are sealed with the new key, looked at after they were written; every note about an earlier key names a newer one and is sure of itself; no other change won over one made here (below); and every other device file that iCloud lists, also one that is still on its way, is here and sealed with the new key. A note is sure when iCloud says that the copy here is its newest and that it has left this device, and iCloud made no double of it, here or in its list. When iCloud says nothing of either, the note is still read and followed, and is not sure, and its doubles stay. A note that is here and is not iCloud's newest is fetched and not read, because iCloud may be about to put another device's note in its place. A device file sealed with a key that is not this device's shows that another device changed the same key and may have won, whatever the note says. Only the files themselves prove that the two keys became one. (A folder outside iCloud, as in the tests, has no other copy of anything, so its notes count as iCloud's newest and sent.)

   A device whose file says that it turned iCloud off holds nothing up: it writes nothing anymore. But a newer copy of its file may say that it is on again and still uses the old key. So for every device file iCloud is asked first whether the copy here is its newest, before a byte of it is read. When it is not, it is fetched, and nothing is settled. The other way around, a newer copy that lands between the reading and the question would settle the change on old bytes. When iCloud does not say, the copy counts as here. Nor is anything settled over a file that is not anymore the one that this visit read, or that has gone missing since: a device can come back, edit with the old key and turn iCloud off again in between, and its file then says "off" once more. The next visit reads it in full and decides.

**A key that is over** stays in the vault for good, in `over`, and only reads. Somebody may have seen it, and nobody writes with it anymore. A device file that comes late and is locked with it adds the accounts that are missing here: whose ID and whose setup key are not in the list, not in the Trash and not deleted here. It deletes, changes and removes nothing, and nothing else in it counts, not its Trash and not its People. Each account keeps the mark it has in that file. A Start Over that set a key aside, by a file or by a note, makes it over at once. A device that is given the new key after a Start Over reads the first file already this way. Versions up to 2.7.7 forgot such a key, and drop `over` when they save.

**Not while this device's file is missing.** The key can be changed only while the device's own file in iCloud is here and has everything the vault has. Otherwise no note could be written. The others would not hear of the change, and turning iCloud off and on would go back to the old key.

**Two changes at the same time.** A note is never written over: it is written beside its place and renamed into it in one step that fails when a note is there. That step sees only this device's copy of iCloud, so two devices that find no note can both write one; iCloud then keeps one in the place and turns the other into a double, such as `Keys/<salt> 2`. The note that iCloud keeps in its place wins, and a double never counts. It is the same rule on every device, because a device that sees no double trusts the note in the place; another rule, such as the lowest salt, could pick another key than a device that has already settled on the old one. A device whose note in the place is iCloud's newest and has left it removes the doubles here; until no double is left, here or in iCloud's list, every device keeps every old key in full.

**Which key a connected device goes on with.** One rule, in this order:

- Forward: a note says that its key was changed, and the new one is known to exist. It takes the last key that iCloud Keychain has along the notes, in one step, and never one that was replaced itself.
- Back: only for the unbroken run of changes that a person made on this device up to the key it has now, and only when another device's note is in the place of one of them. The earliest one decides, because all after it were made on a key that was replaced already. Only when a device file that is here has the key that won or one after it, and no other device here still has this device's key (one that turned iCloud off does not count). A key that is only in iCloud Keychain is no reason, and nobody is asked for one that was changed again. A lost change whose winner nobody here uses holds nothing up.
- Taking any key that was not made here ends the run, so what was lost before never undoes a later change. That is why this ends: each step goes forward along notes, which never form a circle because each names a key made later, or it empties the run, and only a person fills it again. A note never names its own key and is never written over.

The device then seals its files again and reads every device file again, since those that did not open before may open now. When its own change was replaced, Settings says so and offers to show the key.

**Two keys in use.** Every device file with a key that is not this device's, and that was not replaced, counts as a second key, also when this device had that key before, or two devices could each go on with a key of their own and nobody would know. Not that of a device that turned iCloud off. Both devices say so, after two minutes at the most when a note is still awaited. One that opens with an earlier key counts too when that key was replaced by another one than this device's: the notes do not lead its device here. One touch joins them: a key that nobody changed stays before one with a note about it, then the one with the lower salt, and only the other device offers the touch. A salt has no time in it. But both devices see the same salts and the same names of notes, so both pick the same key without anything new to remember and whatever iCloud Keychain has brought to one of them, and two people never swap keys past each other. The first key in iCloud Keychain would not do, because one device can have fewer of them than the other. Anybody can still type either key on either device.

Exports have their own File Password and are not touched. Copy works as for the Recovery Key itself: it may reach nearby devices through Universal Clipboard and is cleared after 30 seconds.

If another window of the app saves while the change settles, the new key is still shown; the next opening settles it.

**Other devices.** Each looks for a note sealed with its key at its next visit. When the new key has arrived through iCloud Keychain, it takes it by itself (on the iPhone and iPad only for the faces that were trusted for the old key), keeps the old one in `earlier`, and seals its own file and daily copies again in the same order. Without it, the device goes on with the old key, which the device that changed it can still read, and Settings asks for the new one. Joining with another key in any other way also keeps the old one until it is settled. A device whose own file is gone, or has a key it never had, does the same first; see "Deleting the iCloud copy".

## Which key connects a device

iCloud Keychain keeps every Recovery Key that was made, and none has a date, so what iCloud Drive holds decides.

- **Replaced for certain.** A Start Over set a device file with this key aside, or the notes lead from it to a key that is known to exist: one that locks a device file, at the top or in a `Set Aside …` or `Not Put Back …` folder, or that is in iCloud Keychain. Notes are read in `Keys` at the top and in those folders.
- **Probably replaced.** Its note names a key that is nowhere, that one was changed again and nobody here can read its note, and a device file at the top has a key that none of these notes names. That one is probably the newest. It can be a stranger's, and nobody can tell.
- **A note alone says nothing.** The device that wrote it may be lost, and with it the only copy of the new key. Then the old key connects as before.
- Neither certain nor probably replaced ever connects a device, typed or from iCloud Keychain, and neither is offered to another device. Age decides nothing.
- **A typed key** is tried on every device file at the top but those of this device's own key. Having been replaced is the only reason to refuse one that opens a file. On a device that is not connected it is no dead end either: what its files hold is handed over (`OldKey`), so those accounts can still be brought here. A connected device is asked for the newer one.
- **The newest key, typed, connects also when its only file never comes**: iCloud Keychain has it, it was not replaced, and every device file at the top never came or has a key that was changed. What was typed before makes no difference.
- **From iCloud Keychain** a key is taken only when it opens a device file at the top, or, with no such file, when it is the only one and iCloud shows no note and no folder of a Start Over. Never before iCloud's list is complete. Otherwise the device asks for the key. A key whose own note never comes is never taken by itself, and after its time holds up no other one. A set-aside device file that is missing holds up all of them.
- **Turn On** may begin a new copy when there is no device file at the top and every key in iCloud Keychain was replaced.
- **The waits.** Right after signing in, iCloud can look empty, so a device first gives it time: 10 seconds before it takes a key with no device file at the top, and 60 seconds when there is none after a Start Over or the key has no file to prove it. A device file, a set-aside file or a note that iCloud names and has not brought is waited for for two minutes from when it was first missed, as long as the app runs, also over a lock (`Arrivals`). Then nothing waits for it anymore and a visit begins by itself. A note that never came may have said that a key was replaced, so a key that is typed then counts as probably replaced. No key is ever taken because the time is up. Two waits have no end, because an account could be lost: for a device's own file at the top, which may know more than its vault, and for its own file in a `Set Aside …` folder, which says whether its key was set aside. On the Mac, which has no list of iCloud's own, the folder with its placeholders has to do.
- **A note that arrives alone**, after all device files, begins a visit too on the iPhone and iPad.

**Get My Accounts** (`Sources/OldAccounts.swift`). A typed key that was replaced and opens a device file at the top, on a device that is not connected, connects nothing and is not kept. After a question, the accounts in the files that it opens are added to the vault in one save: each one whose ID and setup key are neither in the list nor in the Trash, in the newest version that those files have. One setup key gives one account, unless one file lists it twice side by side. What those files have in their Trash, or removed since, stays out, and nothing else of them comes: no deletions, no Trash, no device name, no People, no daily copies. An account that is here stays as it is, and is named when the old files have another version of it. With iCloud off a vault keeps no record of an account that was deleted for good, so such an account can come back, and the question says that deleted accounts may. iCloud is not written and no note changes. A lock before the write adds nothing. What came has no mark, so at a later connection iCloud's version of the same account wins, also over a change made here meanwhile.

## Starting over

For somebody who lost the Recovery Key. A device that is not connected, and finds TouchOTP files in iCloud that no key in its iCloud Keychain opens, offers **Start Over in iCloud** where it asks for the key. A connected device turns iCloud off first.

1. A warning says that what is in iCloud is set aside, not erased, that a device with the old key keeps its own accounts, and that this device starts a new iCloud copy with a new key. Start Over, or Cancel. Then Touch ID or Face ID.
2. Once every device file is here or had its two minutes, and on the iPhone and iPad once iCloud gave its whole list, every device file at the top, `History` and `Keys` are moved, byte for byte, into a folder of their own, such as `Set Aside 2026-12-20 15.30.12/`, the device files first. Anything else at the top stays. A file that never came goes along when the system can move it, and stays otherwise. The question before this says that iCloud has not brought every file and that they may hold accounts that are not here. When such a file comes later with a key that was set aside, it has no say. With another key there are two keys in use, and one touch joins them.
3. A new Recovery Key is made, this device connects with it, its accounts become the new iCloud copy, and the key is shown at once.

**When it cannot finish**, because a file will not move or the new copy cannot be made, everything goes back to where it was and the empty folder goes, so the other devices keep syncing. Nothing goes back over a file that came to the top meanwhile. What cannot go back stays, unchanged, in the folder, renamed from `Set Aside …` to `Not Put Back …`, so no device takes it for a Start Over and asks for a key that nobody has. If even the rename fails, the folder keeps its name. The device files go back last: a device that sees its own back goes on at once, and would make a new `History` or `Keys` in the place of the one still to come. TouchOTP then names the folder the files stayed in, says to leave it there, and to try Start Over again.

**When TouchOTP ends in the middle**, nothing is put back. Start Over is offered again where the key is asked for, also when every file left at the top has a key that was set aside, and doing it again finishes it. With no device file left at the top, Turn On begins the new copy, after a wait of a minute.

**The folder that was set aside** is never read as anybody's iCloud again, never written to, and never erased: not by the 30 days, not by Delete for Good, not by removing a device. Only Delete the iCloud Copy erases it, with everything else. A device whose own file stayed in a `Not Put Back …` folder, with no device file at the top, writes its file again: nothing was deleted, and iCloud stays on. What is read in these folders: the salt at the start of each device file, to know which keys were set aside; the key notes; and, when a typed key opens nothing at the top, the device files, to say that the key was replaced.

**A device that still has the old key** sees at its next visit that its salt is in such a folder. It then reads, writes and sends nothing in iCloud, so the two keys never mix. Its accounts and Trash stay and it keeps working, and the 30 days of its Trash still end in its own files. Settings says "TouchOTP was started over" and asks for the new key, typed or from iCloud Keychain. A key that was replaced is refused. A device that was away while its key was changed and then set aside learns the same from the note, which went along. The same goes for a device whose own file is in that folder with a key that still counts for it, while no device file at the top has one: the app had ended in the middle of a change of the key, so its new key is in no file. (With a key that is over it is only the old file of a device that joined the new copy long ago.) When no other device has a new key, the way on is to turn iCloud off there and on again, and Settings says so. Once connected, its accounts come together with the new copy as at any connection. While its own file in that folder is still on its way, it cannot tell yet and waits, writing nothing.

**A late file.** A device in the middle of a visit at that moment can write its file once more at the top, with its old key. A file locked with a replaced key is never offered as a key to connect to, also when the key had been changed before the Start Over, and Settings says that a device still uses the key that was set aside. A phone that does not have that key knows it by the name of its note. That device stops at its next visit.

## Deleting the iCloud copy

Turn Off offers **Keep the iCloud Copy** (turning off as before) and **Delete the iCloud Copy**, which has a page of its own.

**Turn Off writes a last word.** Before the vault leaves iCloud, the device's own file is written once more with `off: true` and without a daily copy. Earlier versions skip that field. Without that word, for example offline, the device still counts.

**When it may.** Only when no other device may still use the copy: every device file at the top, and on the iPhone and iPad every one in iCloud's list, except this device's own, counts unless it was read just now and says `off`. A file that is not here, cannot be read with this device's keys, or is from a newer version counts. The page lists those that count, with Remove (its file and daily copies go; what is on that device stays) and Check Again. The check comes right after a whole visit to iCloud, so every account that another readable device sent is here. A Start Over that set this device's key aside, or a list that is not complete, refuse too.

**The order**, so that nothing on any device is lost:

1. A plain warning, then Touch ID or Face ID (asked again even on the Mac where Settings is already open) and one more question.
2. The same check once more. A refusal changes nothing.
3. In one save the vault leaves iCloud as Turn Off does, and the device notes `cloudErasing`. From here on its vault and Trash are never touched.
4. Everything in the app's folder in iCloud is erased: a `Not Put Back …` folder first, or a device would find its own file there and write it again in the middle of this. When that folder cannot go, nothing after it is erased, the page says so, and Delete the Rest goes on later. Then the device files, then `History` and `Keys`, then the folders set aside, then anything this version does not know.
5. Only when nothing is left, every Recovery Key entry of TouchOTP in iCloud Keychain is removed, under the old and the new names, and the note goes. The page says how many device files, daily copies and folders were erased.

An end or a failure after step 3 leaves iCloud partly erased and the Recovery Key in iCloud Keychain. So does a key that iCloud Keychain would not remove. The note stays, also after a restart, and Settings offers **Delete the Rest**, which erases whatever is left in the folder after Touch ID or Face ID, and then the keys.

**What this accepts.** Delete checks once, before it starts, that no other device uses iCloud. Delete the Rest does not check again. If an erase is interrupted, and another device starts a new iCloud copy before Delete the Rest, that newer copy is erased too, with its Recovery Key in iCloud Keychain. No device loses an account: each keeps its own vault, and the device that comes back to an empty iCloud turns iCloud off, as below.

**A device that comes back.** A device that had sent its file (`cloudLast`), and finds, once iCloud's whole list is in, no file of any device and no folder set aside, reads that as the copy being deleted, never as deletions of its accounts. It keeps every account and its Trash, writes, sends and erases nothing there, turns iCloud off in one save, and notes `cloudGone`, so Settings says "The iCloud copy was deleted". Turning iCloud on again then begins a new copy. On the Mac, which has no list of iCloud's own, the folder can look empty for a while after signing in to iCloud again, so only the same answer at a second look, at least ten minutes after the first, counts. When its own file is gone and no file of another device can be read, the list may still name files that were just erased, so it waits and writes nothing, for as long as one of them can still come. A removed device joins again once it can read a file of another device. When every file that came has a key that it never had, the copy was begun again, or the key was changed after this device was removed. Then it says that the files in iCloud now use another Recovery Key and asks for it, or takes it by itself when a note leads to it and iCloud Keychain has it. When none of the files ever comes, it writes its own again. So does a device that finds no device file at all, but a folder that was set aside, which says that the copy was not deleted: after two minutes, and on the Mac, which has no list of iCloud's own, after ten. Since the device files go first, a device that comes back during step 4 stops as well. Deleting TouchOTP's data in the iCloud settings looks the same.

## Devices and daily backups

Settings has a Devices page and a Daily Backups page while iCloud is on (2.6). Both read only, except Remove.

**A device's name** is in its own file, as `name`, beside the accounts. The person sets it with Rename on that device; until then it is the Mac's computer name, or iPhone or iPad. It is kept in the vault with the Recovery Key and goes out with the next send. It is one line of 1 to 40 characters, never made from an account, a key or a password. A name that is missing, too long or strange is read as no name, and never costs the file's accounts. Earlier versions skip the field.

**The Devices page** lists this device first, then every other device file at the top, and on the iPhone and iPad every one in iCloud's list. Each shows the name in its file and when the file last changed, which is the last time that device was opened after a change anywhere. A file that is not here yet, or that this device's keys do not open, has no name ("Another device"). A file that says `off` says "iCloud is off there". **Remove** is the Remove of Delete the iCloud Copy: after Touch ID or Face ID (on the Mac when the page opens) and a question whose safe answer is Keep It, the device's file and its daily copies go from iCloud. Nothing else changes: its accounts and removals already reached the others, and every account and the Trash stay on every device. That device keeps its own vault, and the next time it is opened with iCloud on it finds its file gone and sends it again. This device has no Remove: it turns iCloud off instead.

**The Daily Backups page** lists the days of this device's own copies in `History`, at most 30, the newest first. A day opens with the Recovery Key in the vault, or one it replaced and still keeps; a copy locked with any other key says so and changes nothing. A day shows, by name, the accounts it has whose setup key the list does not, and the screens never get a key. Touching one adds it as an import does: with its key, never a second time, and out of the Trash if it was there, as a change of this device that reaches the others.

## People and shares

People live in `sharing` (SharingBook, Sharing.swift) inside the vault, in `people.v1` beside it, and in the device's own iCloud file, sealed with the Recovery Key like the accounts. Exports carry accounts only. The iCloud copy holds the owner's name on cards with its stamp, the people with their labels and keys, the public halves of this device's sharing keys (the private halves never leave its Secure Enclave), the digests of the owner's own cards from the last 30 days, so a reply to a card made on another of the owner's devices is recognized, and the IDs of the shares taken on any of the owner's devices, kept 30 days, so a share opens only once. The list of the owner's other devices and the newest card are never sent. Merging: the owner's name and each person take the copy with the higher stamp; share IDs and card digests are joined; the owner's other devices are read from their files. If the owner added one person twice before the copies met, the records that share a key fold into the one with the lowest ID. It keeps only the keys every record has (never the union), the label with the highest stamp and the oldest card's name, and the others become removed marks. Records with no key in common are left as they are.

## Limits

- Sync copies deletions too. The Trash covers a mistake noticed within 30 days. The dated copies cover about a month of use. An exported backup kept elsewhere covers the rest.
- A device without this version has no Trash. What is deleted on it can be put back from an updated device that still had the account.
- A folder that a Start Over set aside takes up space in iCloud until Delete the iCloud Copy erases it.
- A device that turned iCloud off and on again, and whose new file has not arrived on the deleting device yet, can be counted as off from its old file. Its files are then erased with the rest. Nothing on it is lost: it finds the copy deleted and stops.
- When the Recovery Key is changed, the daily copies of a device that is never opened again stay locked with the old key. Import asks for that key to open them.
- Whether erasing the folder also erases files that are not downloaded on that device, and how long iCloud's list goes on naming erased files, is known only from a real iCloud. Until the list stops naming them, a device that comes back waits.
- Anyone with the Recovery Key and the files can read every account. Turning iCloud off on a lost Mac is not possible from another one, so reset the affected sites if a Mac is lost while unlocked.
- If every Mac is lost, the files can be opened only with the Recovery Key.
