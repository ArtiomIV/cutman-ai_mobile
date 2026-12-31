# Hotspot regia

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
