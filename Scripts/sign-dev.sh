#!/bin/zsh
# Turn the local Debug build into "OpenSuperWhisper Dev.app", signed with a
# stable Apple Development identity.
#
# run.sh builds with CODE_SIGNING_ALLOWED=NO, which leaves the app ad-hoc
# signed. macOS ties Accessibility / Microphone grants to the code signature,
# and an ad-hoc signature changes on every rebuild, so the grants silently stop
# applying after each build. Signing with a real certificate keeps the identity
# stable, so permissions granted once keep working across rebuilds.
#
# The build is renamed so it can't be mistaken for the installed app in
# Spotlight, the Dock or the menu bar. It keeps the same bundle ID, so it
# shares settings, history and downloaded models with the installed app; that
# is also why only one copy should run at a time.
#
# Usage: Scripts/sign-dev.sh            (after ./run.sh build)
#        Scripts/sign-dev.sh --run      (also quit other copies and launch it,
#                                        logging to build/dev.log)
#        SIGN_IDENTITY="Apple Development: …" Scripts/sign-dev.sh

set -e
cd "$(dirname "$0")/.."

PRODUCTS="build/Build/Products/Debug"
BUILT="$PRODUCTS/OpenSuperWhisper.app"
APP="$PRODUCTS/OpenSuperWhisper Dev.app"
ENTITLEMENTS="OpenSuperWhisper/OpenSuperWhisper.entitlements"

if [[ -d "$BUILT" ]]; then
    rm -rf "$APP"
    mv "$BUILT" "$APP"
fi
if [[ ! -d "$APP" ]]; then
    echo "No build found at $BUILT; run ./run.sh build first."
    exit 1
fi

PLIST="$APP/Contents/Info.plist"
for key in CFBundleName CFBundleDisplayName; do
    /usr/libexec/PlistBuddy -c "Set :$key 'OpenSuperWhisper Dev'" "$PLIST" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :$key string 'OpenSuperWhisper Dev'" "$PLIST"
done

if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY=$(security find-identity -p codesigning -v \
        | grep -m1 '"Apple Development' \
        | awk '{print $2}')
fi

if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "No Apple Development signing identity found; leaving the app ad-hoc signed."
    exit 1
fi

echo "Signing $APP with $SIGN_IDENTITY..."
codesign --force --deep --sign "$SIGN_IDENTITY" \
    --entitlements "$ENTITLEMENTS" \
    "$APP"
codesign --verify --deep --strict "$APP"
echo "Signed:"
codesign -dv "$APP" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier)=' | head -3

if [[ "$1" == "--run" ]]; then
    # Two copies fight over the hotkey and the shared settings.
    pkill -x OpenSuperWhisper 2>/dev/null && sleep 1 || true
    echo "Launching $APP (log: build/dev.log)"
    # Launch through LaunchServices, not by running the binary: a process
    # started from a terminal has the terminal as its "responsible" app, so
    # macOS checks the terminal's Accessibility grant instead of this app's.
    : > build/dev.log
    open -n -a "$PWD/$APP" --stdout "$PWD/build/dev.log" --stderr "$PWD/build/dev.log"
fi
