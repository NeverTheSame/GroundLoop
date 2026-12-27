#!/bin/bash
#
# Build a universal, Developer ID-signed, notarized and stapled GroundLoop.app
# and package it as dist/GroundLoop-<version>.zip for distribution outside the
# Mac App Store.
#
# One-time setup (see README "Releasing"):
#   1. A "Developer ID Application" certificate in your login keychain.
#   2. Notary credentials stored in the keychain:
#        xcrun notarytool store-credentials groundloop-notary
#
# Usage:
#   ./Scripts/release.sh            # full release: sign, notarize, staple, zip
#   ./Scripts/release.sh --dry-run  # ad-hoc sign, skip notarization (tests the build)
#
# Environment:
#   CODESIGN_IDENTITY  Signing identity. Defaults to the only
#                      "Developer ID Application" identity in the keychain.
#   NOTARY_PROFILE     notarytool keychain profile (default: groundloop-notary).
#
set -euo pipefail

cd "$(dirname "$0")/.."

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then
    DRY_RUN=1
elif [[ -n "${1:-}" ]]; then
    echo "usage: $0 [--dry-run]" >&2
    exit 2
fi

PRODUCT="groundloop-menubar"
APP_NAME="GroundLoop.app"
PLIST_SRC="Sources/groundloop-menubar/Resources/Info.plist"
RESOURCE_BUNDLE="GroundLoop_groundloop-menubar.bundle"
NOTARY_PROFILE="${NOTARY_PROFILE:-groundloop-notary}"
DIST_DIR="dist"
APP_DIR="$DIST_DIR/$APP_NAME"
CONTENTS="$APP_DIR/Contents"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_SRC")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST_SRC")"
ZIP_NAME="GroundLoop-$VERSION.zip"

# --- Signing identity -------------------------------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
    IDENTITY="-"
else
    if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
        IDS="$(security find-identity -v -p codesigning \
            | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | sort -u)"
        COUNT="$(printf '%s' "$IDS" | grep -c . || true)"
        if [[ "$COUNT" -eq 0 ]]; then
            echo "error: no 'Developer ID Application' identity in the keychain." >&2
            echo "       Create one in Xcode > Settings > Accounts > Manage Certificates." >&2
            exit 1
        elif [[ "$COUNT" -gt 1 ]]; then
            echo "error: several Developer ID identities found; set CODESIGN_IDENTITY:" >&2
            printf '       %s\n' "$IDS" >&2
            exit 1
        fi
        CODESIGN_IDENTITY="$IDS"
    fi
    if [[ "$CODESIGN_IDENTITY" != "Developer ID Application:"* ]]; then
        echo "error: CODESIGN_IDENTITY must be a 'Developer ID Application' identity," >&2
        echo "       got: $CODESIGN_IDENTITY" >&2
        exit 1
    fi
    IDENTITY="$CODESIGN_IDENTITY"

    if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        echo "error: notarytool profile '$NOTARY_PROFILE' not found or not working." >&2
        echo "       Run: xcrun notarytool store-credentials $NOTARY_PROFILE" >&2
        exit 1
    fi
fi

echo "==> GroundLoop $VERSION ($BUILD)"
echo "    identity: $IDENTITY"

# --- Build (universal) ------------------------------------------------------
echo "==> Building $PRODUCT (release, arm64 + x86_64)..."
ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c release --product "$PRODUCT" "${ARCH_FLAGS[@]}"
BIN_DIR="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

ARCHS="$(lipo -archs "$BIN_DIR/$PRODUCT")"
if [[ "$ARCHS" != *arm64* || "$ARCHS" != *x86_64* ]]; then
    echo "error: expected a universal binary, got: $ARCHS" >&2
    exit 1
fi

# --- Assemble ---------------------------------------------------------------
echo "==> Assembling $APP_DIR..."
rm -rf "$DIST_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN_DIR/$PRODUCT" "$CONTENTS/MacOS/$PRODUCT"
cp "$PLIST_SRC" "$CONTENTS/Info.plist"
if [[ ! -d "$BIN_DIR/$RESOURCE_BUNDLE" ]]; then
    echo "error: resource bundle not found at $BIN_DIR/$RESOURCE_BUNDLE" >&2
    exit 1
fi
cp -R "$BIN_DIR/$RESOURCE_BUNDLE" "$CONTENTS/Resources/"

# --- Sign -------------------------------------------------------------------
echo "==> Code-signing..."
SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
if [[ $DRY_RUN -eq 0 ]]; then
    SIGN_FLAGS+=(--timestamp)   # notarization requires a secure timestamp
fi
codesign "${SIGN_FLAGS[@]}" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [[ $DRY_RUN -eq 1 ]]; then
    ditto -c -k --keepParent "$APP_DIR" "$DIST_DIR/$ZIP_NAME"
    echo
    echo "Dry run complete (ad-hoc signed, NOT notarized):"
    echo "    $DIST_DIR/$ZIP_NAME"
    exit 0
fi

# --- Notarize ---------------------------------------------------------------
UPLOAD_ZIP="$DIST_DIR/upload.zip"
ditto -c -k --keepParent "$APP_DIR" "$UPLOAD_ZIP"

echo "==> Submitting to Apple notary service (this can take a few minutes)..."
RESULT="$(xcrun notarytool submit "$UPLOAD_ZIP" \
    --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
echo "$RESULT"
SUB_ID="$(printf '%s' "$RESULT" | plutil -extract id raw -o - - 2>/dev/null || true)"
STATUS="$(printf '%s' "$RESULT" | plutil -extract status raw -o - - 2>/dev/null || true)"
rm -f "$UPLOAD_ZIP"

if [[ "$STATUS" != "Accepted" ]]; then
    echo "error: notarization status: ${STATUS:-unknown}" >&2
    if [[ -n "$SUB_ID" ]]; then
        echo "==> Notary log:" >&2
        xcrun notarytool log "$SUB_ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fi
    exit 1
fi

# --- Staple and verify ------------------------------------------------------
echo "==> Stapling ticket..."
xcrun stapler staple "$APP_DIR"
xcrun stapler validate "$APP_DIR"

echo "==> Gatekeeper assessment..."
spctl --assess --type execute --verbose=4 "$APP_DIR"

# Zip again: the uploaded zip predates the staple.
ditto -c -k --keepParent "$APP_DIR" "$DIST_DIR/$ZIP_NAME"
SHA="$(shasum -a 256 "$DIST_DIR/$ZIP_NAME" | awk '{print $1}')"

echo
echo "Release ready:"
echo "    $DIST_DIR/$ZIP_NAME"
echo "    sha256: $SHA"
