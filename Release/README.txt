QobuzDownloaderX for macOS — first launch
=========================================

1. Unzip the archive. You will get:
   - QobuzDownloaderX.app
   - Launch QobuzDownloaderX.command

2. Run Launch QobuzDownloaderX.command once. It removes the quarantine
   attribute, re-signs the app ad-hoc if needed, and opens it.

   If macOS blocks the .command file, right-click it and choose Open, or run:
   bash "Launch QobuzDownloaderX.command"

   Alternatively, run:
   xattr -cr QobuzDownloaderX.app
   open QobuzDownloaderX.app

3. Move QobuzDownloaderX.app to /Applications if you want to keep it.

This build is ad-hoc signed and not notarized. Gatekeeper may require the
one-time approval described above. Developer ID signing and notarization are
recommended for public distribution; see the main README.

Qobuz subscription required. This application is unofficial and is not
affiliated with Qobuz.
