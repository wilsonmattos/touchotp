# Moving from Authy

## What is possible

Twilio's consumer Authy app has no supported token import or export. Its desktop app reached end of life on March 19, 2024. The similarly named seed export API is a restricted migration facility for service providers moving to Twilio Verify. It does not provide a personal backup download. I found no supported bulk route for a personal iPhone vault. Unofficial approaches are version-dependent and can expose every setup secret. TouchOTP does not read Authy's private data, ask for your Authy login, or decrypt Authy backups.

A rotating code is a short-lived result. To generate future codes the Mac needs a site's TOTP setup secret, normally shown once in a QR code or as a manual setup key. An Authy backup password, screenshot of the rotating digits or recovery code cannot substitute for that key. Push approvals and proprietary provider integrations need a supported alternative from the provider.

## Lowest-risk migration

1. Keep Authy working and stay signed in. Start with one noncritical account. Confirm the site's recovery options and save recovery codes somewhere separate from this Mac. Do not upload QR codes, setup links or keys to chat or online converters.
2. Use the account's actual security settings. If available, add a second authenticator while keeping the existing factor. Otherwise look for a replace or reconfigure option. Some services require resetting authenticator enrollment, immediately invalidating previous codes. Avoid disabling the only working factor without a verified way back in.
3. Run `otp add` and use the provider's manual setup key or standard otpauth://totp link in the protected field. Set site name, username, URL and tags. Use SHA-1, six digits and 30 seconds only when appropriate for that provider. A link supplies its own settings. On macOS 14 or newer, choose **Scan QR from screen** and drag around the setup QR. For an existing image, `otp qr` accepts a single QR image file and decodes it locally. An image is a reusable secret. Prefer the manual key, avoid synced screenshot locations, and remove temporary images and clipboard history.
4. To keep Authy and TouchOTP on the same standard TOTP enrollment where the provider permits it, you may scan the same setup QR in both apps during enrollment. You can also use **Show setup QR** later in TouchOTP to add a still-active entry to Authy without resetting 2FA. Read the [privacy precautions](README.md#show-an-existing-account-in-authy-or-another-authenticator) first. Two separate enrollments normally produce different codes, which is expected.
5. Verify a Mac-generated code with the site. Test an independent login before removing anything. Avoid replaying a code the site just accepted. Confirm that Authy or another recovery option still works. Replace saved recovery codes with newly issued ones if applicable.
6. Export an encrypted TouchOTP backup and test the import on the other Mac. Never delete an Authy entry merely because an entry with the same name appears in TouchOTP.

TouchOTP supports ordinary RFC 6238 tokens using SHA-1, SHA-256 and SHA-512 with 6–8 digits and periods of 5–300 seconds. Setup keys must decode to 10–512 bytes. HOTP, Authy push, SMS, vendor-specific tokens, Google migration bundles and proprietary backup formats are outside this version.

## Sources

- [Twilio instructions for scanning a setup QR](https://help.twilio.com/articles/19753413823643)
- [Standard authenticator URI format](https://github.com/google/google-authenticator/wiki/Key-Uri-Format)
- [Apple warning about window capture exclusions](https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none)

- [Twilio consumer import and export policy](https://help.twilio.com/hc/en-us/articles/19753420684059-Export-or-Import-Tokens-in-the-Authy-app-Not-Supported)
- [Twilio desktop retirement](https://help.twilio.com/articles/22771146070299)
- [Twilio service-provider migration API scope](https://www.twilio.com/docs/authy/export-totp-secret-seed-for-migrating-to-verify-totp)
- [RFC 6238 and reference vectors](https://www.rfc-editor.org/rfc/rfc6238)
- [Apple biometric access control](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/biometryany)
- [Apple Secure Enclave keys](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave)
- [OWASP password derivation guidance](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html)
