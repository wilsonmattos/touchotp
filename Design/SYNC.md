# iCloud backup and several Macs

One feature does both jobs. It is off until someone turns it on in Settings.

## What is stored where

- Each Mac writes one file, `TouchOTP-<device>.touchotp`, in the app's own iCloud container (`iCloud.com.rapidcrush.touchotp`), which appears in iCloud Drive as a TouchOTP folder. Builds without Apple's provisioning profile use an ordinary `TouchOTP` folder in iCloud Drive, so they do not share with released builds by themselves. Each Mac writes only its own file and reads all of them. Two Macs never write the same file, so iCloud never makes conflict copies.
- Every file is complete. It uses the normal password backup format (PBKDF2-HMAC-SHA256, 1,200,000 rounds, AES-256-GCM), so **Import encrypted backup** can open it.
- The backup password is generated, at about 148 bits, unless the user types their own. It is kept, with the key derived from it, inside the vault that Touch ID protects. It is never in preferences or logs.
- A copy of the backup password goes into iCloud Keychain, which Apple encrypts end to end, so a new Mac can connect by itself. Only TouchOTP signed by the same developer can read it. This means that someone who controls the Apple account and a trusted device can connect a Mac of their own. Builds without Apple's provisioning profile skip this and ask for the password.
- The live vault stays locked to its own Mac. Nothing encrypted with a device key is shared.

- `TouchOTP/History` holds one dated copy for each day this Mac made or received changes, up to the newest 30. Each is a complete backup with the same password. Import fills in that password by itself on a Mac where iCloud is on.

## When it runs

- After a change is saved locally, the Mac updates its own file. If that did not happen, because iCloud was in trouble or the app ended too early, the next unlock sees that the file and the vault differ and writes it again.
- A device never writes over its own file while that file knows something that the vault does not: a newer change, or a deleted account. That happens when the vault came back from an older copy, when the Trash beside it cannot be read, or when another window saved while this one waited for Touch ID. The file may then be the last place that has an account. The same goes while iCloud has the file but has not downloaded it. Everything can be opened, changed and saved on the device meanwhile. The next visit that can read the file combines both and sends the result. Settings says so until then. If there is no such file, or nobody can open it, there is nothing to wait for and the device sends as usual.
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

## Limits

- Sync copies deletions too. The Trash covers a mistake noticed within 30 days. The dated copies cover about a month of use. An exported backup kept elsewhere covers the rest.
- A device without this version has no Trash. What is deleted on it can be put back from an updated device that still had the account.
- Anyone with the backup password and the files can read every account. Turning iCloud off on a lost Mac is not possible from another one, so reset the affected sites if a Mac is lost while unlocked.
- If every Mac is lost, the files can be opened only with the backup password.
