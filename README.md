# Stillwave for iOS

Stillwave is a free music player with Spotify, YouTube Music, Apple Music and SoundCloud
playlist import, synced lyrics, a Home feed, search, artist/album pages, radio-style "up
next", offline track caching, and lock-screen / Control Center controls with cover art.
It is not distributed on the App Store.

This repository contains the native iOS app (Swift + SwiftUI + WKWebView), a port of the Android app.

## Requirements

- macOS with Xcode 15 or newer
- iOS 15.0+ device or simulator
- An Apple ID / signing team for installing on a real iPhone

## Install on iPhone (no Mac needed)

The prebuilt IPA is **unsigned**, so it does not contain `embedded.mobileprovision`.
Apple only accepts an app after it has been signed with an Apple ID, which the steps
below do for you. Any free Apple ID works.

### Links

| What | Link |
| --- | --- |
| All releases | https://github.com/veki34715-create/stillwave-ios/releases/latest |
| Latest IPA (1.2.1), direct download | https://github.com/veki34715-create/stillwave-ios/releases/download/v1.2.1/stillwave-1.2.1.ipa |
| Sideloadly (easiest, needs a computer once) | https://sideloadly.io |
| AltStore (auto-refresh every 7 days) | https://altstore.io |
| SideStore (refresh on-device, no computer after setup) | https://sidestore.io |
| Scarlet (install and sign straight on the iPhone) | https://usescarlet.com |
| ESign (sign on the iPhone with your own certificate) | https://www.esign.app |
| TrollStore (permanent install, supported iOS versions only) | https://github.com/opa334/TrollStore |
| Apple ID sign-in page | https://account.apple.com |

### Option A - Sideloadly (easiest, works from Windows or macOS)

1. On your computer, download the IPA from the direct link above (or pick the newest
   `stillwave-<version>.ipa` on the releases page) and save it to your Desktop.
2. Download and install Sideloadly from https://sideloadly.io.
3. Connect your iPhone with a USB cable, unlock it, and tap **Trust** on the phone.
4. Open Sideloadly. Drag the `.ipa` file into the Sideloadly window and type your Apple ID.
5. Click **Start**. Enter your Apple ID password (if two-factor asks, create an
   app-specific password at https://account.apple.com and paste that instead).
6. On the iPhone, open **Settings > General > VPN & Device Management**, tap your Apple ID
   under Developer App, and tap **Trust**.
7. Open Stillwave on the home screen. A free Apple ID signs the app for 7 days; after that
   repeat steps 3-5 with the same Apple ID to re-sign it. No playlists or settings are lost.

### Option B - AltStore (signs it once, then refreshes itself)

1. Install AltStore from https://altstore.io on your computer and follow its setup to
   connect your iPhone and Apple ID.
2. Put the IPA from the links above somewhere the iPhone can reach (AirDrop, iCloud
   Drive or Files).
3. On the iPhone open AltStore, tap **My Apps > +**, pick the `.ipa` file and sign in with
   your Apple ID.
4. Open Stillwave. AltStore refreshes the signature every 7 days when the phone is on the
   same Wi-Fi as the computer.

### Option C - Scarlet or ESign (install fully on the iPhone)

1. Open https://usescarlet.com (Scarlet) or https://www.esign.app (ESign) in Safari on
   the iPhone and install the app.
2. Trust it under **Settings > General > VPN & Device Management** if iOS asks.
3. Download the IPA from the direct link above into the Files app.
4. Open Scarlet or ESign, tap import / install, choose the `.ipa` file, and sign it with
   your Apple ID (ESign) or the built-in certificate (Scarlet).

These free certificates are shared and Apple revokes them every few weeks; if the app
stops opening, repeat the step to re-sign it. The paid route (TestFlight or the App Store,
which lasts a year with no re-signing) needs a paid Apple Developer account and the
signing secrets described below.

### Other methods

- **TrollStore**: on iOS versions it supports, install the unsigned IPA directly and
  permanently (https://github.com/opa334/TrollStore).
- **Signed build from GitHub Actions**: to get an IPA that already contains
  `embedded.mobileprovision`, add the signing secrets below; the workflow builds with
  manual signing and embeds your profile.

## GitHub Actions builds

`.github/workflows/build-ipa.yml` runs on GitHub's macOS runner on a `v*` tag push or manual
dispatch. On a tag push it attaches the IPA to a GitHub Release; without signing secrets the
build is unsigned.

To produce a signed IPA, add all four secrets under **Settings > Secrets and variables > Actions**:

- `BUILD_CERTIFICATE_BASE64` - base64 of the `.p12` exported from Keychain Access
  (Apple Distribution or Apple Development certificate).
- `P12_PASSWORD` - the password set when exporting the `.p12`.
- `PROVISIONING_PROFILE_BASE64` - base64 of the `.mobileprovision` for bundle id
  `io.github.veki34715create.stillwave`; a development or ad-hoc profile must include the
  device UDID, a distribution profile does not. On macOS: `base64 -i file | pbcopy`.
- `TEAM_ID` - your Apple Developer Team ID.

## Build locally

1. Open `Stillwave.xcodeproj` in Xcode.
2. Select the **Stillwave** target, go to **Signing & Capabilities**, and pick your Team
   (change the bundle identifier if Xcode asks).
3. Connect your iPhone, choose it as the run destination, and press **Run** (Cmd-R).
4. For an installable `.ipa`, use **Product > Archive**, then in the Organizer choose
   **Distribute App > Development** (or **Ad Hoc**) and export.

To build an unsigned IPA from the command line (the same build the workflow uses):

```sh
xcodebuild -project Stillwave.xcodeproj -scheme Stillwave -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p Payload
cp -R build/DerivedData/Build/Products/Release-iphoneos/Stillwave.app Payload/
zip -qry stillwave-1.2.1.ipa Payload
```

## How it works

- The UI is the shared Stillwave web bundle (`Stillwave/WebAssets`), loaded from a small
  HTTP server bound to `127.0.0.1` inside the app (`Stillwave/Core/LocalServer.swift`).
- `Stillwave/Core/` is the Swift port of the app's music backend: YouTube Music lookup and
  search (`YT.swift`), lyrics (`Lyrics.swift`, `Lyrics`/`Musixmatch`/LRCLIB providers),
  playlist import and matching (`Imports.swift`), audio stream resolution (`Resolver.swift`),
  and chunked audio caching/proxying (`Audio.swift`).
- `PlayerBridge.swift` connects the web player to the iOS lock screen and Control Center:
  title, artist, cover art, progress bar, play/pause, next/previous track, and 15-second
  skip forward/back.
- `WebView.swift` hosts the web UI, bridges `window.StillwaveAndroid` calls from the page,
  and refuses navigation away from the local app.
- Audio keeps playing in the background and on the lock screen through the `audio`
  background mode and the `.playback` audio session.

## Notes

- On iOS the audio stream is resolved directly from YouTube Music's player API (no `yt-dlp`
  fallback, unlike desktop/Android).
- Device builds need your own signing team; the project ships without one.
