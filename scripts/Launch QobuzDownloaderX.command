#!/bin/bash
set -euo pipefail
dir="$(cd "$(dirname "$0")" && pwd)"
app="$dir/QobuzDownloaderX.app"
if [ ! -d "$app" ]; then
    osascript -e 'display alert "QobuzDownloaderX.app не найден рядом со скриптом."'
    exit 1
fi
xattr -cr "$app" 2>/dev/null || true
if ! codesign --verify --strict "$app" >/dev/null 2>&1; then
    codesign --force --sign - "$app" >/dev/null 2>&1 || true
fi
open "$app"
