# Security

TouchOTP protects people's sign-in codes, so please report weaknesses privately.

**Use [Report a vulnerability](https://github.com/wilsonmattos/touchotp/security/advisories/new).** Do not open a public issue or pull request first. Describe what an attacker could do, the version, and the steps to reproduce it with demo accounts. Never send real setup keys, codes, backups or passwords.

Fixes go into the latest release only. TouchOTP has not had an independent audit. This is a small free project with no bug bounty, and you will be credited if you want to be.

The design and its known limits are in the [README](README.md#security-decisions) and [Design/SYNC.md](Design/SYNC.md). Software already running as you, such as malware, is outside what TouchOTP can protect against. Ways around Touch ID or Face ID, readable secrets on disk or in iCloud, and weaknesses in the backup format are very much in scope. So is the iPhone app in `iOS/`, although it is still in private testing.

## Updates of the Mac app

Released copies update themselves from the releases on GitHub, with the open source framework Sparkle. An update is installed only if both the list of updates and the disk image are signed with the project's update key. That key is not on GitHub. A way to make TouchOTP install something else, to learn more from its requests than the internet address they come from, or to keep people from hearing of an update is in scope. Copies built from source have no updater.

A weakness in Sparkle itself is best reported to [its project](https://github.com/sparkle-project/Sparkle/security), and please tell us too.

## The iPhone app

It keeps its own vault, encrypted with a key that the iPhone's security chip holds and that opens only with Face ID or Touch ID. The passcode does not open it. The vault cannot be moved to another iPhone, and it is left out of iPhone backups. iCloud gets the same password-encrypted files as from a Mac.

**When Face ID changes.** The key opens for every face that is set up on the iPhone, so someone who knows the passcode could add their own. The app therefore remembers which faces it trusts and asks for the backup password when they change. Without iCloud there is no such password, and the app waits one hour. Please know its limits:

- This check is in the app. It is not part of the key.
- The faces that are set up when the app is first used are trusted. It cannot know about one that was added before.
- Whoever can read the backup password passes the check. So do not keep it only in a password manager that opens with the same face.
- The Mac app has no such check. Every finger that is set up for your Mac user opens the vault.

## Deleted accounts

A deleted account stays in TouchOTP's own Trash for 30 days, with its key, so it can be put back. It is encrypted like the vault, and opening it needs Touch ID, or Face ID on an iPhone. After that, or after **Delete for Good**, the key is erased from this device's vault, its Trash and its iCloud file the next time this device saves. The 30 days end when you next open TouchOTP, because a locked vault cannot be changed.

Encrypted copies with the key can remain in these places:

| Place | Until |
| --- | --- |
| The same files of another connected device | TouchOTP is opened there |
| Daily copies in iCloud, from days when the account was still in the list | 30 newer ones exist. Each device makes one per day with changes and removes only its own, so those of a device that is never used stay |
| The iCloud file of a device that was disconnected or sold | You delete it |
| Exported backups and Time Machine | You delete them |
| A device with iCloud turned off that still has the account | You delete it there too. When it connects, the account goes to the Trash of every connected device for 30 days |
| Files named `vault.old-…` or `trash.old-…` | You delete them. TouchOTP never opens them |

If a key may have been seen, reset two-factor sign-in on the website. Deleting the account in TouchOTP does not do that.

Official downloads come only from this project's [releases](https://github.com/wilsonmattos/touchotp/releases) and are signed by Rapid Crush, Inc. (team J946N9KNJQ).
