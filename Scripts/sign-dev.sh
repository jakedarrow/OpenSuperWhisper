#!/bin/zsh
# Re-sign the local Debug build with a stable Apple Development identity.
#
# run.sh builds with CODE_SIGNING_ALLOWED=NO, which leaves the app ad-hoc
# signed. macOS ties Accessibility / Microphone grants to the code signature,
# and an ad-hoc signature changes on every rebuild, so the grants silently stop
# applying after each build. Signing with a real certificate keeps the identity
# stable, so permissions granted once keep working across rebuilds.
#
# Usage: Scripts/sign-dev.sh            (after ./run.sh build)
#        SIGN_IDENTITY="Apple Development: …" Scripts/sign-dev.sh

set -e
cd "$(dirname "$0")/.."

APP="build/Build/Products/Debug/OpenSuperWhisper.app"
ENTITLEMENTS="OpenSuperWhisper/OpenSuperWhisper.entitlements"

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
