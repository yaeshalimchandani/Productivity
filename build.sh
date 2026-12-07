#!/bin/zsh
# Build Week Widget into a .app bundle. Run `./build.sh install` to copy it
# into ~/Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP="build/Week Widget.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WeekWidget "$APP/Contents/MacOS/WeekWidget"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    DEST="$HOME/Applications/Week Widget.app"
    pkill -x WeekWidget 2>/dev/null && sleep 1 || true
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
