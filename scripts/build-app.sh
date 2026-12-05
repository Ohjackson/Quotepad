#!/bin/bash
# Builds Quotepad.app into ./build.noindex. With --install, replaces /Applications/Quotepad.app and launches it.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build.noindex/Quotepad.app" # .noindex keeps Spotlight from listing a second copy
VERSION="1.0"

swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Quotepad "$APP/Contents/MacOS/Quotepad"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ko</string>
    </array>
    <key>CFBundleIdentifier</key>
    <string>dev.micheal.Quotepad</string>
    <key>CFBundleName</key>
    <string>Quotepad</string>
    <key>CFBundleDisplayName</key>
    <string>Quotepad</string>
    <key>CFBundleExecutable</key>
    <string>Quotepad</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

# A real signing identity keeps the app's identity the same across builds, so the Keychain's
# "Always Allow" (for a todo server's sign-in) sticks. Set QUOTEPAD_SIGN_IDENTITY to choose one;
# otherwise the first Apple Development certificate is used, or an ad-hoc signature without one
# (which macOS treats as a new app on every build).
IDENTITY="${QUOTEPAD_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Apple Development/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP${IDENTITY:+ (signed with a development certificate)}"

if [[ "${1:-}" == "--install" ]]; then
    DEST="/Applications/Quotepad.app"
    # Graceful quit (SIGTERM) so the running copy flushes its notes first.
    pkill -TERM -x Quotepad 2>/dev/null || true
    for _ in {1..20}; do pgrep -x Quotepad >/dev/null || break; sleep 0.1; done
    rm -rf "$DEST" "$HOME/Applications/Quotepad.app" # older versions installed per-user
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
