#!/bin/sh
set -eu
case "$0" in /*) script=$0 ;; *) script=$PWD/$0 ;; esac
cd -P "$(dirname "$script")"
cd -P ..
root=$PWD
export CLANG_MODULE_CACHE_PATH="$root/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
swift build --build-system native --disable-sandbox --scratch-path .build -c release
bin=$(swift build --build-system native --disable-sandbox --scratch-path .build -c release --show-bin-path)
app=dist/SpaceDS.app
mkdir -p dist
touch dist/.metadata_never_index
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/SpaceDS" "$app/Contents/MacOS/SpaceDS"
cp -R "$bin/SpaceDS_SpaceDS.bundle" "$app/Contents/Resources/"
cp scripts/SpaceDS.icns "$app/Contents/Resources/SpaceDS.icns"
cp scripts/Info.plist "$app/Contents/Info.plist"
if [ -n "${SPACEDS_RELEASE_VERSION:-}" ]; then
    if ! printf '%s\n' "$SPACEDS_RELEASE_VERSION" | LC_ALL=C grep -Ex '[0-9]+\.[0-9]+\.[0-9]+' >/dev/null; then
        printf 'Invalid SpaceDS release version: %s\n' "$SPACEDS_RELEASE_VERSION" >&2
        exit 1
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SPACEDS_RELEASE_VERSION" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $SPACEDS_RELEASE_VERSION" "$app/Contents/Info.plist"
fi
codesign --force --sign "${SPACEDS_SIGNING_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
zip=dist/SpaceDS.zip
ditto -c -k --keepParent "$app" "$zip"
unzip -tq "$zip"
printf '%s\n' "$root/$app" "$root/$zip"
