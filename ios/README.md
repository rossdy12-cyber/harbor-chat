# Harbor — iOS app (gothic vampire red/black)

SwiftUI app that talks to the same `bridge.py` as the web client: menu button in the top-left
opens the chat list, the log streams live, `cmp` compacts context.

```
HarborChat/
  HarborChatApp.swift   app entry, nav bar, ☰ button, state pill
  ChatView.swift        the log, composer, payload viewer, offline banner
  ThreadListView.swift  the sheet the menu button opens: every chat, searchable
  ChatStore.swift       polling, per-thread cursor, send/compact
  Models.swift          wire types + a tiny dynamic JSON value
  Theme.swift           palette: #0A0505 field, #8B0000 oxblood, #D7263D red, bone ink
  Info.plist            dark mode, ATS open for the tailnet bridge
project.yml             XcodeGen spec (bundle id com.harbor.chat, unsigned)
.github/workflows/ios.yml   builds an unsigned .ipa on a macOS runner
```

## Getting an .ipa

Swift needs Xcode, so the build has to happen on macOS. Three routes, cheapest first:

**1. GitHub Actions (no Mac needed).** Push this folder to a repo on `main`; the workflow runs
`xcodegen` → `xcodebuild` → zips `Payload/HarborChat.app` into `HarborChat.ipa` and uploads it
as an artifact. Download it, then sideload:

- **Sideloadly** (Windows) or **AltStore** — sign with a free Apple ID. Free accounts get a
  7-day certificate, so it needs re-signing weekly; a £79/yr developer account makes it a year.
- **TrollStore** if the device is on a supported iOS build — permanent, no signing at all.

**2. Any Mac.** `brew install xcodegen && cd ios && xcodegen generate`, open
`HarborChat.xcodeproj`, set your team, run on the phone.

**3. No build at all.** The PWA (`http://100.64.0.3:8787` → Add to Home Screen) already does
the same job with zero signing. The native app exists for the home-screen icon, the menu
sheet, and not being evicted from Safari's cache.

## Sending works

The bridge now speaks the app's real orchestration protocol (pairing token -> session cookie
-> websocket ticket -> `orchestration.dispatchCommand` with a `dispatchMode`), so `send` and
`cmp` in this app are fully live, not stubs.

## Configuration

The bridge address is an `@AppStorage("bridgeBase")` defaulting to `http://100.64.0.3:8787`.
If the PC's tailnet address changes, it's one line in `ChatStore.swift` (a Settings screen is
the obvious next addition).

`NSAllowsArbitraryLoads` is set because the bridge is plain HTTP on the tailnet; if you ever
put TLS in front of it, drop that key.

## Publishing to the Stark Store

The workflow builds, signs and exports, then publishes twice: to a GitHub Release (stable
`releases/latest/download/...` URLs the manifest points at) and — if a store endpoint is
configured — straight to the store.

### Secrets to add (repo → Settings → Secrets and variables → Actions)

| secret | what |
|---|---|
| `IOS_CERT_P12_BASE64` | your Apple Distribution `.p12`, base64: `base64 -i cert.p12 \| pbcopy` |
| `IOS_CERT_PASSWORD` | the `.p12` password |
| `IOS_PROFILE_BASE64` | the ad-hoc provisioning profile, base64 |
| `IOS_PROFILE_NAME` | profile name exactly as in the developer portal, e.g. `Harbor AdHoc` |
| `IOS_TEAM_ID` | 10-character team id |
| `STARK_STORE_UPLOAD_URL` | optional — base URL the store accepts `PUT <base>/<file>` at |
| `STARK_STORE_TOKEN` | optional — bearer token for that upload |

Without the certificate secrets the workflow still runs and produces an **unsigned** ipa
(useful for Smoke testing the build); with them you get a signed one, ad-hoc by default
(`EXPORT_METHOD: ad-hoc` at the top of the workflow — switch to `app-store` for TestFlight).

Ad-hoc needs your phone's UDID in the profile. For a paid account distributing through a
private store to a handful of devices that's normal; if you'd rather not manage UDIDs, use
`app-store` + TestFlight, or an Enterprise profile.

### If the store is just a folder

```powershell
.\publish.ps1 -Ipa ..\HarborChat.ipa -Store Z:\stark-storepps\harbor -BaseUrl https://stark.store/apps/harbor
```

That copies the ipa + icon, renders `manifest.plist` and `install.html` with the real URLs and
writes the checksum — no API needed.

### How the install page works

`install.html` is a single link to
`itms-services://?action=download-manifest&url=<base>/manifest.plist`; iOS reads the manifest,
fetches the ipa URL and installs. It must be opened in **Safari** (Chrome won't hand off to
`itms-services`), and the manifest + ipa must be reachable over **https** with a valid
certificate — that's why the manifest defaults to GitHub Releases rather than plain http.
