#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_dir/.build/module-cache"
test_flags=(--disable-xctest --disable-sandbox --scratch-path .build --cache-path .build/cache --config-path .build/config --security-path .build/security)
# Some Command Line Tools releases ship Testing without registering its macro plugin.
swiftc_path="$(xcrun --find swiftc)"
testing_plugin="$(dirname "$swiftc_path")/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [ -f "$testing_plugin" ]; then
    test_flags+=(-Xswiftc -load-plugin-library -Xswiftc "$testing_plugin")
fi
swift test "${test_flags[@]}"
