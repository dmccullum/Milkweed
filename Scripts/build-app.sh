#!/bin/zsh
# Builds Milkweed.app (release), signs it with Developer ID and the hardened runtime, and with --install copies it
# to /Applications. No notarization (F16's shared release script does that later).
#
#   Scripts/build-app.sh             build/Milkweed.app, Developer ID signed
#   Scripts/build-app.sh --install   … and replace /Applications/Milkweed.app
#   SIGN_IDENTITY=- Scripts/build-app.sh   ad hoc signature (no hardened runtime), for machines without the cert
set -eu
cd "$(dirname "$0")/.."
CONFIGURATION=release
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Daniel McCullum (6RTKH54L72)}"
INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 64 ;;
    esac
done

swift build -c "$CONFIGURATION" --product MilkweedApp
swift build -c "$CONFIGURATION" --product MilkweedQuickLookExtension

APP="$PWD/build/Milkweed.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/SelfTest"
cp ".build/$CONFIGURATION/MilkweedApp" "$APP/Contents/MacOS/Milkweed"
# SwiftPM resource bundles sit next to the binary; test bundles stay behind.
for bundle in .build/$CONFIGURATION/*.bundle(N); do
    [[ "$bundle" == *Tests* ]] || cp -R "$bundle" "$APP/Contents/Resources/"
done
# Samples for `Milkweed --self-test`.
cp Tests/Fixtures/sample.md Tests/Fixtures/sample-crlf-bom.md "$APP/Contents/Resources/SelfTest/"

# SwiftPM stamps the binary's SDK version with the deployment target (26.0), so AppKit treats the app as built
# against the 26 SDK and withholds behavior that newer SDKs opt into. Record the real SDK; the minimum stays 26.0.
vtool -set-build-version macos 26.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$APP/Contents/MacOS/Milkweed" "$APP/Contents/MacOS/Milkweed"

# App icon (Icon Composer, from ../milkweed-icon), document icon and AccentColor (Moss) into Assets.car +
# Milkweed.icns. actool needs absolute paths.
xcrun actool "$PWD/Icon/Milkweed.icon" "$PWD/Resources/Assets.xcassets" "$PWD/Icon/MilkweedDocument.xcassets" \
    --compile "$APP/Contents/Resources" \
    --app-icon "Milkweed" \
    --accent-color "AccentColor" \
    --output-partial-info-plist "$PWD/build/assets-partial.plist" \
    --platform macosx --minimum-deployment-target 26.0 \
    --errors --warnings >/dev/null
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Quick Look preview extension: Finder's Space-bar preview, rendered like Live.
APPEX="$APP/Contents/PlugIns/MilkweedQuickLook.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp ".build/$CONFIGURATION/MilkweedQuickLookExtension" "$APPEX/Contents/MacOS/MilkweedQuickLook"
vtool -set-build-version macos 26.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$APPEX/Contents/MacOS/MilkweedQuickLook" "$APPEX/Contents/MacOS/MilkweedQuickLook"
cp Resources/QuickLook/Info.plist "$APPEX/Contents/Info.plist"
APPEX_ENTITLEMENTS="$PWD/Resources/QuickLook/QuickLook.entitlements"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --entitlements "$APPEX_ENTITLEMENTS" "$APPEX"
    codesign --force --sign - "$APP"
else
    # Inside-out with the hardened runtime and a secure timestamp: nested code first, deepest first. Never --deep.
    SIGN_ARGS=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
    nested=()
    for item in "$APP"/Contents/**/*(.N,/N); do
        [[ "$item" == "$APP/Contents/MacOS/Milkweed" ]] && continue
        case "$item" in
            *.framework|*.xpc|*.app|*.appex) nested+=("$item") ;;
            *) [[ -f "$item" ]] && file -b "$item" | grep -q 'Mach-O' && nested+=("$item") ;;
        esac
    done
    for item in ${(On)nested}; do
        [[ "$item" == "$APPEX/"* ]] && continue
        codesign "${SIGN_ARGS[@]}" "$item"
    done
    # Extensions must run sandboxed.
    codesign "${SIGN_ARGS[@]}" --entitlements "$APPEX_ENTITLEMENTS" "$APPEX"
    codesign "${SIGN_ARGS[@]}" "$APP"
fi

if (( INSTALL )); then
    if pgrep -xq Milkweed; then osascript -e 'tell application id "com.danielmccullum.Milkweed" to quit' || true; sleep 1; fi
    rm -rf /Applications/Milkweed.app
    ditto "$APP" /Applications/Milkweed.app
    echo /Applications/Milkweed.app
fi
echo "$APP"
