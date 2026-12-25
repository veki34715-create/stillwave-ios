# Stillwave for iOS

Stillwave is a free music player with Spotify, YouTube Music, Apple Music and SoundCloud playlist import, synced lyrics, a Home feed, search, artist/album pages, radio-style "up next", offline track caching, and lock-screen / Control Center controls with cover art.

This repository contains the native iOS app (Swift + SwiftUI + WKWebView), a port of the Android Stillwave app.

## Requirements

- macOS with Xcode 15 or newer
- iOS 15.0+ device or simulator
- An Apple ID / signing team for installing on a real iPhone

## Build and install

1. Open `Stillwave.xcodeproj` in Xcode.
2. Select the **Stillwave** target, go to **Signing & Capabilities**, and pick your Team (change the bundle identifier if Xcode asks).
3. Connect your iPhone, choose it as the run destination, and press **Run** (⌘R).
4. For an installable `.ipa`: **Product › Archive**, then in the Organizer choose **Distribute App › Development** (or **Ad Hoc**) and export.

The app is not distributed on the App Store. An `.ipa` can also be built from the command line on a Mac:

```
xcodebuild -project Stillwave.xcodeproj -scheme Stillwave -configuration Release -archivePath build/Stillwave.xcarchive archive
xcodebuild -exportArchive -archivePath build/Stillwave.xcarchive -exportPath build/ipa -exportOptionsPlist ExportOptions.plist
```

## How it works

- The UI is the shared Stillwave web bundle (`Stillwave/WebAssets`), loaded from a small HTTP server bound to `127.0.0.1` inside the app (`Core/LocalServer.swift`).
- `Core/` is the Swift port of the app's music backend: YouTube Music lookup and search (`YT.swift`), lyrics (`Lyrics.swift`, `Lyrics`/`Musixmatch`/LRCLIB providers), playlist import and matching (`Imports.swift`), audio stream resolution (`Resolver.swift`), and chunked audio caching/proxying (`Audio.swift`).
- `PlayerBridge.swift` connects the web player to the iOS lock screen and Control Center: title, artist, cover art, progress bar, play/pause, next/previous track, and 15-second skip forward/back.
- `WebView.swift` hosts the web UI, bridges `window.StillwaveAndroid` calls from the page, and refuses navigation away from the local app.
- Audio keeps playing in the background and on the lock screen through the `audio` background mode and the `.playback` audio session.

## Notes

- On iOS the audio stream is resolved directly from YouTube Music's player API (the `yt-dlp` fallback used on desktop/Android does not exist on iOS).
- Device builds need your own signing team; the project ships without one.
