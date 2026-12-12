# Third-party notices

The macOS user interface and feature adaptations are written in Swift. No CefSharp, .NET, TagLib, FFmpeg or other third-party runtime is bundled with the application.

## QobuzDownloaderX / qbdLX

Original project and application icon: [ImAiiR/QobuzDownloaderX](https://github.com/ImAiiR/QobuzDownloaderX), revision `5d03043c91c7d84820dd318fafca5a30b861d070`.

Feature comparison and browser-login workflow: [orbittwz/qbdLX](https://github.com/orbittwz/qbdLX), revision `865cdbb6b948f9461102877f381ddf8a1bcc49f8` (v1.4.2). This fork is based on work by DJDoubleD. The Windows-specific browser, libraries and source files are not included in the macOS binary.

## qobine

The QBZ/CMAF wire format, session-key derivation and frame handling in `CMAF.swift` and `StreamCrypto.swift` are adapted from protocol research and implementations in [SofusA/qobine](https://github.com/SofusA/qobine), revision `4661c746e68051520a1c002bc3f0f4493178a909`, `qobuz-client/src/stream/{cmaf,crypto}.rs`.

qobine is distributed under the GNU General Public License, version 3. A copy is provided in `ThirdParty/qobine-LICENSE.txt` and in the application resources. The corresponding Swift sources, tests, build scripts and notices are provided alongside the binary in `QobuzDownloaderX-source.tar.gz`. The macOS application incorporating these adaptations is provided under GPL-3.0; this statement does not relicense upstream artwork or the untouched original Windows project.

## Qobuz

Qobuz and its trademarks belong to their respective owners. The QBDLX application icon is derived from the Qobuz application icon by adding a download symbol. This application uses the Qobuz API but is not certified by Qobuz. Application credentials are discovered at runtime or supplied by the user; no Qobuz app ID, signing secret or content key is hardcoded in the native sources.
