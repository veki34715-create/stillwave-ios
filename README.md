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

## Install on iPhone

Prebuilt IPAs are on the [Releases page](https://github.com/veki34715-create/stillwave-ios/releases/latest)
of https://github.com/veki34715-create/stillwave-ios. Assets are named `stillwave-<version>.ipa`;
the version in the repository is 1.2.1, so the next release will be `stillwave-1.2.1.ipa`
(the previous one was `stillwave-1.2.0.ipa`).

The prebuilt IPA is **unsigned**. Apple's own tools and installers that expect a pre-signed
app will report that `embedded.mobileprovision` is missing from the bundle; that file is
added only when the app is signed with an Apple certificate, so an unsigned build never
contains a valid one.

- **Sideloadly / AltStore / SideStore**: sign in with your Apple ID; the tool re-signs the
  app and embeds its own provisioning profile. A free Apple ID signs for 7 days, then the
  app must be refreshed.
- **ESign / Feather / Scarlet**: re-sign the IPA with your own certificate and profile.
- **TrollStore**: on supported iOS versions, installs the unsigned IPA directly.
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
