#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.build/module-cache"
package_flags=(--disable-sandbox --scratch-path .build --cache-path .build/cache --config-path .build/config --security-path .build/security -debug-info-format none)

swift build "${package_flags[@]}" --configuration release --arch arm64 --product QobuzDownloaderX
binary_dir="$(swift build "${package_flags[@]}" --configuration release --arch arm64 --show-bin-path)"
app="$project_dir/dist/QobuzDownloaderX.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/QobuzDownloaderX" "$app/Contents/MacOS/QobuzDownloaderX"
cp "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/THIRD_PARTY_NOTICES.md" "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"
cp "$project_dir/ThirdParty/qobine-LICENSE.txt" "$app/Contents/Resources/qobine-LICENSE.txt"
for lproj in "$project_dir/Resources"/*.lproj; do
    [ -d "$lproj" ] || continue
    cp -R "$lproj" "$app/Contents/Resources/"
done

iconset="$project_dir/Resources/AppIcon.iconset"
if [ -f "$project_dir/Resources/AppIcon.icns" ]; then
    cp "$project_dir/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
elif [ -d "$iconset" ]; then
    iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
else
    icon_source="$project_dir/Resources/AppIcon.png"
    if [ -f "$icon_source" ]; then
        iconset="$project_dir/.build/AppIcon.iconset"
        mkdir -p "$iconset"
        for size in 16 32 128 256 512; do
            sips -z "$size" "$size" "$icon_source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
            double=$((size * 2))
            sips -z "$double" "$double" "$icon_source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
        done
        iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
    fi
fi

# Remove quarantine inherited from previously downloaded/extracted copies so
# Gatekeeper does not block a locally built bundle.
xattr -cr "$app"

# Distribution signing: set QBDLX_SIGN_IDENTITY to a "Developer ID Application"
# certificate, or let the script find one in the login keychain. Without a
# Developer ID the app is ad-hoc signed, which is fine locally but is not a
# distributable, notarizable build.
sign_identity="${QBDLX_SIGN_IDENTITY:-}"
if [ -z "$sign_identity" ]; then
    sign_identity="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application[^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [ -n "$sign_identity" ]; then
    printf 'Signing with: %s\n' "$sign_identity"
    codesign --force --options runtime --timestamp --sign "$sign_identity" "$app"
else
    printf 'Signing ad-hoc (no Developer ID Application certificate found)\n'
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

# Optional notarization: create a keychain profile once with
#   xcrun notarytool store-credentials QBDLX --apple-id ... --team-id ... --password ...
# then build with QBDLX_NOTARY_PROFILE=QBDLX.
if [ -n "${QBDLX_NOTARY_PROFILE:-}" ]; then
    case "$sign_identity" in
        "Developer ID Application:"*)
            notarize_zip="$project_dir/dist/.QobuzDownloaderX-notarize.zip"
            ditto -c -k --sequesterRsrc --keepParent "$app" "$notarize_zip"
            xcrun notarytool submit "$notarize_zip" \
                --keychain-profile "$QBDLX_NOTARY_PROFILE" --wait
            rm -f "$notarize_zip"
            xcrun stapler staple "$app"
            codesign --verify --strict "$app"
            ;;
        *)
            printf 'Notarization skipped: a Developer ID Application signature is required.\n' >&2
            ;;
    esac
fi

package_dir="$project_dir/dist/QobuzDownloaderX-macOS"
rm -rf "$package_dir"
mkdir -p "$package_dir"
ditto "$app" "$package_dir/QobuzDownloaderX.app"
cp "$project_dir/scripts/Launch QobuzDownloaderX.command" "$package_dir/Launch QobuzDownloaderX.command"
chmod +x "$package_dir/Launch QobuzDownloaderX.command"
ditto -c -k --sequesterRsrc --keepParent "$package_dir" "$project_dir/dist/QobuzDownloaderX-macOS-arm64.zip"
rm -rf "$package_dir"
tar -czf "$project_dir/dist/QobuzDownloaderX-source.tar.gz" \
    --exclude=.build --exclude=dist --exclude=.swiftpm --exclude=.DS_Store \
    -C "$project_dir/.." "$(basename "$project_dir")"
printf 'Built: %s\n' "$app"
