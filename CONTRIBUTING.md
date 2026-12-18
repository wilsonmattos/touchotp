# Contributing

Bug fixes and ideas are welcome. For anything larger than a small fix, open an issue first so nobody builds something that does not fit.

1. Fork the project and make one focused change.
2. Run `bash install.sh --test`. It builds and tests the Mac app without installing it. If you changed `Sources/Updates.swift` or `Design/updates.sh`, also run `bash install.sh --updater`, which builds the app with its updater. If you changed something in `iOS/`, or a file in `Sources/` that `iOS/shared.txt` names, also run `bash iOS/check.sh` and `bash iOS/test.sh`. The [README](README.md#build-the-iphone-app) says what they need.
3. Add a test for changes to codes, parsing, encryption, backups, sync or the Trash. Tests for shared rules go in `Tests/main.swift`, and tests for the iPhone app in `iOS/Tests/`.
4. Open a pull request. The tests run by themselves, and the maintainer decides what goes in.

Please keep to these rules, which protect the people using the app:

- No third-party packages, analytics or new network requests without agreeing on them in an issue first. The one exception so far is Sparkle, which updates released copies of the Mac app.
- The Mac app and the iPhone app share the code that decides what is true: codes, encryption, sync and the Trash. Change it once, in `Sources/`. Screens are separate.
- Changes to encryption, file formats, Touch ID, Face ID or sync need a clear reason and must still open existing vaults and backups.
- Use demo accounts only. Never post setup keys, QR codes, live codes, backups or passwords.
- Text in the app is short, plain American English. Avoid red text, which some people cannot read on a dark background.
- On the iPhone, everything that can be touched is at least 52 points high, and every screen works at the largest text size. Look at it with `bash iOS/sim.sh shot <accounts> <screen> big`.
- If a change shows on a screen, keep the README and its pictures in step.
- `Sources/Updates.swift` is compiled only into released copies. Everything else must work without it.

## Making a release

Only the maintainer can do this. It needs the Developer ID, Apple's notary service and the update key, which are all in the Keychain of one Mac. The first lines of `Design/dmg.sh` and `Design/updates.sh` explain the two files in `signing/` that say where.

```bash
TOUCHOTP_NOTARY_KEY=signing/upload.txt bash install.sh --dmg
```

This leaves `TouchOTP-<version>.dmg` and `appcast.xml` in `dist/`. **Attach both to the release `v<version>` before publishing it.** Installed copies read `appcast.xml` from the latest release, so a release without it stops updates for everyone until it is added. Do not edit either file, because both are signed. If only the last step failed, repeat it with `bash Design/updates.sh appcast signing/updates.txt dist/TouchOTP-<version>.dmg`.

By contributing you agree that your work is shared under the project's [MIT license](LICENSE). Security problems go through [SECURITY.md](SECURITY.md), not a pull request.
