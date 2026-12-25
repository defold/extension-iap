#!/bin/sh
# Run on macOS with Xcode and a local Defold engine build.
# DYNAMO_HOME=/path/to/defold/tmp/dynamo_home ./tests/run_restore.sh
# The invalid-context and throwing-listener tests deliberately log Lua errors.
set -eu
cd "$(dirname "$0")/.."
: "${DYNAMO_HOME:?Set DYNAMO_HOME to tmp/dynamo_home in a built Defold checkout}"
platform="$(uname -m)-macos"
mkdir -p build/restore

run_restore_test() {
    xcrun --sdk macosx clang++ -std=c++11 -g -fsanitize=address,undefined -fno-sanitize-recover=all \
        -fno-objc-arc -Wno-nontrivial-memcall \
        "-DDM_PLATFORM_$1" -DDLIB_LOG_DOMAIN='"IAP_TEST"' -Wno-deprecated-declarations \
        -I"$DYNAMO_HOME/sdk/include" -I"$DYNAMO_HOME/include" -I"$DYNAMO_HOME/ext/include" \
        "$2" extension-iap/src/iap_private.cpp \
        -L"$DYNAMO_HOME/lib/$platform" -L"$DYNAMO_HOME/ext/lib/$platform" \
        -lscript -llua -ldlib -lprofile_null -lddf -lresource -lgraphics_null -lgraphics_proto \
        -limage -lzip -ldmbedtls -lextension -llz4 -framework AppKit -framework StoreKit \
        -Wl,-dead_strip -o "build/restore/test_$1"
    "build/restore/test_$1"
}

run_restore_test IOS tests/ios/restore.mm
run_restore_test ANDROID tests/android/restore.cpp
