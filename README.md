# CutManAI Mobile

iPhone app for CutManAI: sends the videomakers' footage to the CutManAI regia
server over the local network (HTTPS, pinned server key, numbered parts in a
background URLSession). Later also a pro camera.

- Swift 6, SwiftUI, iOS 17+, no third-party libraries.
- The Xcode project is generated from `project.yml` with XcodeGen.
- Server side: `cutman/mobile/` in the CutManAI repository.

## Languages (T16.36)

The app speaks the language of iOS: Italian, and English on a phone in English
or in any other language. There is no selector in the app: iOS has one for each
app, in Settings › CutManAI › Language.

- The key of a text is its Italian sentence, written in the code; the two
  languages are in `App/Localizable.xcstrings`, the permission questions in
  `App/InfoPlist.xcstrings`. A new text goes there, in both.
- One catalog, in the app: also the packages read it from `Bundle.main`.
  `swift test` compiles no catalog; there a text is its key, the Italian one
  the package tests expect.
- `python3 scripts/check-texts.py` fails for a text that is not in the catalog,
  a key without English, different placeholders or a key no longer used. It
  runs in `scripts/mac-test.sh`; the rules for the code are in its header.
- A language with more than two plural forms needs a change in the packages,
  where a plural is two whole sentences chosen in the code.
- The tests run in Italian (`-testLanguage it`); `LanguageTests` and
  `LanguageUITests` cover English and a phone in French.
- Never translated: names of files and folders, what is saved, what goes to the
  regia. The names of the regia's own buttons («Telefoni», «Accetta») stay in
  Italian, as they are on its screen.

## Hotspot regia (T16.22)

When the regia turns «Hotspot regia» on, its QR also carries `wifi_ssid`
and `wifi_pass` (contract v1.2). If no address of the QR answers, the app
asks iOS to join that network (`NEHotspotConfigurationManager`,
`App/Glue/LiveHotspot.swift`); if iOS does not, it shows the network's name,
«Copia password» (this device only, gone after 2 minutes) and keeps looking
for the regia on every Wi-Fi change, on return to the app and every 3
seconds. The password lives only in the Keychain, per regia, and goes with
«Scollega».

Joining by itself needs the **Hotspot Configuration** capability
(`com.apple.developer.networking.HotspotConfiguration`). The Personal Team
cannot sign it, so today the app has **no entitlements file** and the join
always falls back to the manual screen. With the paid developer account
(T16.17):

1. Developer portal › Identifiers › the app's identifier › enable
   «Hotspot Configuration».
2. Add `App/CutmanMobile.entitlements` with
   `com.apple.developer.networking.HotspotConfiguration = true`, and in
   `project.yml`, target `CutmanMobile`, `settings.base`:
   `CODE_SIGN_ENTITLEMENTS: App/CutmanMobile.entitlements`.
3. Remove the check `noEntitlementsYet` in
   `CutmanMobileTests/AppConfigurationTests.swift`, which today fails if an
   entitlements file is referenced.
