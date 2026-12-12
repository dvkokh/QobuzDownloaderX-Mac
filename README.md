# QobuzDownloaderX for macOS

<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="QobuzDownloaderX app icon">
</p>

<p align="center">
  <b>A native SwiftUI Qobuz downloader for Apple Silicon.</b><br>
  No .NET, Wine, Rosetta, CefSharp or bundled media libraries.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/arch-arm64-lightgrey" alt="arm64">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <img src="https://img.shields.io/badge/license-GPL--3.0-green" alt="GPL-3.0">
</p>

<p align="center">
  <a href="README.ru.md">Русский</a>
</p>

---

## About

This is a native macOS port of [ImAiiR/QobuzDownloaderX](https://github.com/ImAiiR/QobuzDownloaderX), with feature work adapted from [orbittwz/qbdLX](https://github.com/orbittwz/qbdLX). The original Windows Forms application and the .NET/Win32 stack do not run natively on macOS, so this version is written independently in Swift and SwiftUI.

The application downloads music from [Qobuz](https://www.qobuz.com/) using your own Qobuz account. A paid Qobuz subscription is required; a free account cannot download music. This is an unofficial client and is not affiliated with, endorsed by, or certified by Qobuz.

## Features

- Native SwiftUI interface, `arm64` only, macOS 14 or newer.
- Qobuz login through an embedded `WKWebView` login page or a saved `user_auth_token`.
- Sessions are stored in Keychain, password is never read or stored by the app; multiple saved accounts.
- Search across albums, tracks, playlists, artists and labels, with pagination.
- Account favorites for albums, tracks, artists and labels, with per-type toolbar filtering.
- Artist and label catalog preview with album/single/EP filters and multi-selection.
- Persistent download queue, album groups, multi-select, retry of failed tracks, skip-existing.
- MP3 320 kbps and FLAC up to 16/44.1, 24/96 and 24/192, limited by the account and the service response.
- Legacy `track/getFileUrl` downloads and the newer `session/start` → `file/url` → CMAF protocol, with automatic fallback.
- Parallel CMAF segment downloads, retry for 429/5xx and temporary network errors.
- Vorbis Comment (FLAC) and ID3v2.4 (MP3) tags with Unicode, embedded artwork, separate cover files and album booklets.
- Streaming audio copy; files are written to a temporary file and published atomically. No re-encoding.
- Native macOS toolbar, full-height sidebar, scroll-edge effect, system colors and controls.
- 10 UI languages: English, Chinese, French, German, Italian, Japanese, Korean, Portuguese, Russian and Spanish. Automatic selection follows the macOS language.
- No FFmpeg, .NET or third-party runtime is required to run the app.

## Requirements

- macOS 14 Sonoma or newer.
- Apple Silicon Mac (M1 or newer).
- A Qobuz account with an active subscription for downloads.
- To build from source: Xcode or Apple Command Line Tools with Swift 6+.

## Install a prebuilt build

**Current version: 0.4.1.** The `Release/` directory contains a ready-to-use archive:

- [Download QobuzDownloaderX-macOS-arm64.zip](Release/QobuzDownloaderX-macOS-arm64.zip)
- [Download QobuzDownloaderX-macOS-arm64-0.4.1.dmg](Release/QobuzDownloaderX-macOS-arm64-0.4.1.dmg)
- [SHA-256 checksums](Release/SHA256SUMS.txt)

The same files can be attached to a GitHub Release.

1. Download and unzip the archive. You get `QobuzDownloaderX.app` and `Launch QobuzDownloaderX.command`.
2. Run `Launch QobuzDownloaderX.command` **once**. It removes the quarantine attribute, re-signs the app ad-hoc if necessary, and opens it.
3. Move `QobuzDownloaderX.app` to `/Applications` if desired.

Alternatively, open the DMG, drag `QobuzDownloaderX.app` to **Applications**, run `Launch Fix` once, and open the app.

If Gatekeeper blocks the `.command` file, right-click it and choose **Open**, or run:

```bash
bash "Launch QobuzDownloaderX.command"
```

Alternatively, remove quarantine manually:

```bash
xattr -cr QobuzDownloaderX.app
open QobuzDownloaderX.app
```

The build is ad-hoc signed and **not notarized**. Gatekeeper may require the one-time approval above on a new Mac. For public distribution, use a Developer ID certificate and notarization; see [Gatekeeper and distribution](#gatekeeper-and-distribution).

## Build from source

```bash
git clone https://github.com/dvkokh/QobuzDownloaderX-Mac.git
cd QobuzDownloaderX-Mac

bash scripts/test.sh
bash scripts/build-app.sh
open dist/QobuzDownloaderX.app
```

`build-app.sh` produces:

- `dist/QobuzDownloaderX.app`
- `dist/QobuzDownloaderX-macOS-arm64.zip`
- `dist/QobuzDownloaderX-source.tar.gz`

The project has no Swift Package Manager dependencies. If the project folder was moved or renamed after building, remove the build cache (`rm -rf .build`) because SwiftPM caches absolute paths.

Optional: install FFmpeg at `/opt/homebrew/bin/ffmpeg` to enable the audio validation tests. Without it, the tests that compare decoded PCM and tag round-trips are skipped.

## Usage

1. Start the app and choose **Login to the Qobuz website** or **Token**.
2. Paste a Qobuz link, drop a link into the window, or press `⇧⌘V`. Multiple links can be separated by spaces or newlines.
3. In the search or favorites view, press the round **+** button to add an album, track, playlist or release selection to the queue. A green checkmark means it is already queued; press it again to remove the item.
4. Use the toolbar for quality selection, download/stop, removing finished items and clearing the queue.
5. Settings (`⌘,`) contain the download folder, naming templates, tags, artwork/booklets and language.

Supported links include `play.qobuz.com`, `open.qobuz.com`, `www.qobuz.com` store pages, Qobuz favorites pages, links without a scheme, `.webloc` files and the `qbdLX://add?url=…` URL scheme.

## Project structure

```
Sources/QobuzCore/            API, models, downloader, streaming protocols, tags
Sources/QobuzDownloaderXMac/  SwiftUI app, login, queue, search, settings
Tests/QobuzCoreTests/         unit and audio integration tests
Resources/                    Info.plist, icons, localized .lproj resources
ThirdParty/                   third-party license texts
scripts/                      build, test, icon and first-launch scripts
Release/                      prebuilt archive for manual installation
FORK_COMPARISON.md            feature comparison with the Windows forks
THIRD_PARTY_NOTICES.md        attribution and third-party notices
```

The Xcode package is `Package.swift`. The minimum deployment target is macOS 14.

## Gatekeeper and distribution

macOS adds the `com.apple.quarantine` extended attribute to files downloaded by browsers, mail clients and cloud clients. An ad-hoc signed app is fine locally, but Gatekeeper will not treat it as a trusted downloaded app on another Mac.

Options:

- Transfer the app via USB, `scp`/`rsync`, local network, or build from source on the target Mac. These methods normally do not add quarantine.
- Approve the app once via right-click → **Open**, or clear the attribute with `xattr -cr`.
- For proper public distribution, sign with **Developer ID Application** and notarize. A paid Apple Developer Program membership is required.

Create a notarytool profile once:

```bash
xcrun notarytool store-credentials QBDLX \
  --apple-id you@example.com \
  --team-id TEAMID \
  --password <app-specific-password>
```

Then build with a Developer ID and notarization:

```bash
QBDLX_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
QBDLX_NOTARY_PROFILE=QBDLX \
bash scripts/build-app.sh
```

The script signs with hardened runtime and a timestamp, submits the archive to Apple, staples the ticket, verifies the app and recreates the final zip. Without these environment variables the build stays ad-hoc.

Do not disable Gatekeeper globally.

## Qobuz API and limitations

Qobuz can change its API, web player bundles, app IDs or streaming endpoints at any time. The application discovers public web-player parameters at runtime or accepts user-provided parameters; no Qobuz app ID, signing secret or content key is hardcoded in the native sources.

The app does not bypass region restrictions, subscription limits or account entitlements. It does not include code to obtain content that the account cannot access. Quality and availability are determined by Qobuz and the account.

External login providers may restrict embedded browsers. If the Qobuz website login does not complete, use the token login method.

This port has been built and tested locally, but Qobuz responses can differ by account, region and time. Test with your own account before relying on it.

## Legal

This application uses the Qobuz API but is not endorsed, certified or otherwise approved by Qobuz. Qobuz and its trademarks belong to their respective owners. The Qobuz name, logo and original artwork are not covered by the GPL license for this port; they remain the property of their owners.

Use this application only for content you have the right to download. You are responsible for complying with Qobuz's terms of service and local law.

## Credits and license

- Original project and application icon: [ImAiiR/QobuzDownloaderX](https://github.com/ImAiiR/QobuzDownloaderX). This repository contains the native macOS port; the upstream Windows sources and artwork are not included.
- Feature work and browser-login workflow: [orbittwz/qbdLX](https://github.com/orbittwz/qbdLX).
- QBZ/CMAF protocol research and implementations: [SofusA/qobine](https://github.com/SofusA/qobine), GPL-3.0.
- The Windows version, its resources and its original artwork keep their original terms.

The native Swift port is distributed under **GNU GPL v3.0**. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

# Disclaimer & Legal
I will not be responsible for how you use QBDLX (QobuzDownloaderX). 

This program DOES NOT include...
- Code to bypass Qobuz's region restrictions.
- Qobuz app IDs or secrets.

QBDLX does not publish any of Qobuz's private secrets or app IDs. It contains regular expressions and other code to dynamically grab them from Qobuz's web player's *publicly available*  JavaScript, which is not rehosted, but grabbed client side. Scraping public data is not a violation of the Computer Fraud and Abuse Act (USA) according to the Ninth Court of Appeals, [case # 17-16783](http://cdn.ca9.uscourts.gov/datastore/opinions/2019/09/09/17-16783.pdf) (see page 29). 

QBDLX uses the Qobuz API, but is not endorsed, certified or otherwise approved in any way by Qobuz.

Qobuz brand and name is the registered trademark of its respective owner.

QBDLX has no partnership, sponsorship or endorsement with Qobuz.

By using QBDLX, you agree to the following: http://static.qobuz.com/apps/api/QobuzAPI-TermsofUse.pdf
