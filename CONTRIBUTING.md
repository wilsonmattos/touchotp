# Contributing

Bug fixes and ideas are welcome. For anything larger than a small fix, open an issue first so nobody builds something that does not fit.

1. Fork the project and make one focused change.
2. Run `bash install.sh --test`. It builds and tests without installing.
3. Add a test in `Tests/main.swift` for changes to codes, parsing, encryption, backups or sync.
4. Open a pull request. The tests run by themselves, and the maintainer decides what goes in.

Please keep to these rules, which protect the people using the app:

- No third-party packages, analytics or new network requests without agreeing on them in an issue first.
- Changes to encryption, file formats, Touch ID or sync need a clear reason and must still open existing vaults and backups.
- Use demo accounts only. Never post setup keys, QR codes, live codes, backups or passwords.
- Text in the app is short, plain American English. Avoid red text, which some people cannot read on a dark background.

By contributing you agree that your work is shared under the project's [MIT license](LICENSE). Security problems go through [SECURITY.md](SECURITY.md), not a pull request.
