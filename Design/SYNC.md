# iCloud backup and several Macs

One feature does both jobs. It is off until someone turns it on in Settings.

## What is stored where

- Each Mac writes one file, `TouchOTP-<device>.touchotp`, in the app's own iCloud container (`iCloud.com.rapidcrush.touchotp`), which appears in iCloud Drive as a TouchOTP folder. Builds without Apple's provisioning profile use an ordinary `TouchOTP` folder in iCloud Drive, so they do not share with released builds by themselves. Each Mac writes its own file and only reads the others. Two Macs never write the same file, so iCloud never makes conflict copies.
- Every file is complete. It uses the normal password backup format (PBKDF2-HMAC-SHA256, 1,200,000 rounds, AES-256-GCM), so **Import encrypted backup** can open it.
- The backup password is generated, at about 148 bits, unless the user types their own. It is kept, with the key derived from it, inside the vault that Touch ID protects. It is never in preferences or logs.
- A copy of the backup password goes into iCloud Keychain, which Apple encrypts end to end, so a new Mac can connect by itself. Only TouchOTP signed by the same developer can read it. This means that someone who controls the Apple account and a trusted device can connect a Mac of their own. Builds without Apple's provisioning profile skip this and ask for the password.
- The live vault stays locked to its own Mac. Nothing encrypted with a device key is shared.

- `TouchOTP/History` holds one dated copy for each day this Mac made or received changes, up to the newest 30. Each is a complete backup with the same password. Import fills in that password by itself on a Mac where iCloud is on.

## When it runs

- After a change is saved locally, the Mac updates its own file.
- When the vault is unlocked, the Mac reads the other files and combines them. There is no background process, because a locked vault cannot be read.
- A problem with iCloud never stops the vault from opening or saving. Settings shows it, and the next unlock or change tries again. iCloud downloads files only when asked, so the menu app asks every 30 seconds and when the Mac wakes. Opening the vault waits up to two seconds for a newer file, then goes ahead with what is here.
- Before a combined result replaces the vault, the previous one is kept beside it as `vault.previous`, locked to the same Mac.

## How changes combine

- Each account has a counter and the ID of the Mac that changed it last. The higher counter wins, and the device ID settles a draw. Clocks are not used.
- A removal is remembered the same way, so an account removed on one Mac does not come back from another. A change newer than the removal keeps the account.
- If two Macs edit one account before seeing each other's change, one whole version wins. The setup key cannot be edited, so codes are never affected.
- Identical accounts that were imported separately become one.

## Limits

- Sync copies removals too. The dated copies cover a mistake noticed within about a month of use. An exported backup kept elsewhere covers the rest.
- Anyone with the backup password and the files can read every account. Turning iCloud off on a lost Mac is not possible from another one, so reset the affected sites if a Mac is lost while unlocked.
- If every Mac is lost, the files can be opened only with the backup password.
