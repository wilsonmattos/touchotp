# Security

TouchOTP protects people's sign-in codes, so please report weaknesses privately.

**Use [Report a vulnerability](https://github.com/wilsonmattos/touchotp/security/advisories/new).** Do not open a public issue or pull request first. Describe what an attacker could do, the version, and the steps to reproduce it with demo accounts. Never send real setup keys, codes, backups or passwords.

Fixes go into the latest release only. TouchOTP has not had an independent audit. This is a small free project with no bug bounty, and you will be credited if you want to be.

The design and its known limits are in the [README](README.md#security-decisions) and [Design/SYNC.md](Design/SYNC.md). Software already running as you, such as malware, is outside what TouchOTP can protect against. Ways around Touch ID, readable secrets on disk or in iCloud, and weaknesses in the backup format are very much in scope.

Official downloads come only from this project's [releases](https://github.com/wilsonmattos/touchotp/releases) and are signed by Rapid Crush, Inc. (team J946N9KNJQ).
