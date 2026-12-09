#!/usr/bin/env bash
# Builds and signs MeetScribe.app.
#
#   scripts/build.sh             build + sign  ->  build.noindex/MeetScribe.app
#   scripts/build.sh --test      run the unit tests first
#   scripts/build.sh --open      launch the built app afterwards
#   scripts/build.sh --install   copy to /Applications (or ~/Applications) and launch it
#
#   SIGN_IDENTITY="-"            force ad-hoc signing
#   CONFIG=Debug                 debug build
#
# Signing: macOS ties the Microphone and System Audio Recording permissions to the
# app's code signature. With an "Apple Development" (or Developer ID) certificate the
# signature stays the same across rebuilds, so you grant the permissions once.
# Ad-hoc signing ("-") changes on every build and macOS will ask again each time.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="MeetScribe"
BUNDLE_ID="com.lifetrenz.meetscribe"
CONFIG="${CONFIG:-Release}"
# The .noindex suffix keeps Spotlight from listing build copies of the app.
BUILD_DIR="$ROOT/build.noindex"
DERIVED="$BUILD_DIR/DerivedData"

RUN_TESTS=0
OPEN_APP=0
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    --open) OPEN_APP=1 ;;
    --install) INSTALL=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 1
fi

echo "==> Building the built-in help"
scripts/docs/build-help.sh

echo "==> Generating Xcode project"
xcodegen generate --quiet

if [ "$RUN_TESTS" = 1 ]; then
  echo "==> Running unit tests"
  xcodebuild test \
    -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
    -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    -quiet
fi

echo "==> Building ($CONFIG)"
xcodebuild build \
  -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
  -configuration "$CONFIG" \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  -quiet

PRODUCT="$DERIVED/Build/Products/$CONFIG/$APP_NAME.app"
APP="$BUILD_DIR/$APP_NAME.app"
rm -rf "$APP"
ditto "$PRODUCT" "$APP"

# Xcode registers every build product with Launch Services. Unsigned copies left in
# DerivedData would then compete for the meetscribe:// URL scheme (an `open
# meetscribe://stop` could launch a second, unsigned MeetScribe instead of reaching
# the running one), so keep only the signed copy registered.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for config in Debug Release; do
  stale="$DERIVED/Build/Products/$config/$APP_NAME.app"
  if [ -d "$stale" ]; then
    "$LSREGISTER" -u "$stale" >/dev/null 2>&1 || true
  fi
done

IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  # Select by SHA-1 hash (field 2), not by name: a re-issued certificate keeps the
  # same name, and codesign refuses a name that matches two valid certificates.
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Developer ID Application|Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
fi

echo "==> Signing"
# Nested code first (inside-out), then the app itself.
find "$APP/Contents" \( -name "*.dylib" -o -name "*.framework" \) -prune -print 2>/dev/null | while read -r nested; do
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$nested"
done
# Helper tools next to the main executable (the Claude connector).
for helper in "$APP/Contents/MacOS/"*; do
  [ "$(basename "$helper")" = "$APP_NAME" ] && continue
  [ -f "$helper" ] && codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$helper"
done
codesign --force --options runtime --timestamp=none \
  --entitlements "$APP_NAME/$APP_NAME.entitlements" \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

if [ "$IDENTITY" = "-" ]; then
  echo "    Signed ad-hoc: macOS will ask for permissions again after every rebuild."
else
  echo "    Signed with a stable certificate: permissions survive rebuilds."
fi
echo "==> Built $APP"

is_running() { pgrep -x "$APP_NAME" >/dev/null 2>&1; }

# A recording in progress (in the app's recordings folder), if any. Installing quits
# MeetScribe, which would end that meeting's recording early, so it is never done then.
recording_in_progress() {
  local file
  for file in "$HOME/Library/Application Support/MeetScribe/Recordings"/*/session.json; do
    [ -f "$file" ] || continue
    if /usr/bin/python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("status") == "recording" else 1)' "$file" 2>/dev/null; then
      basename "$(dirname "$file")"
      return 0
    fi
  done
  return 1
}

quit_running_app() {
  if is_running; then
    local busy
    if busy="$(recording_in_progress)"; then
      echo "MeetScribe is recording \"$busy\". Not quitting it: run this again after Stop & Save." >&2
      echo "(The new build is ready in $APP.)" >&2
      exit 3
    fi
    echo "==> Quitting the running copy (anything still saving finishes first)"
    open "meetscribe://quit" || true
    for _ in $(seq 1 120); do
      is_running || break
      sleep 0.5
    done
    if is_running; then
      echo "MeetScribe is still running (still saving?). Quit it from the menu bar and re-run." >&2
      exit 1
    fi
  fi
}

if [ "$INSTALL" = 1 ]; then
  DEST_DIR="/Applications"
  [ -w "$DEST_DIR" ] || DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
  quit_running_app
  rm -rf "$DEST_DIR/$APP_NAME.app"
  ditto "$APP" "$DEST_DIR/$APP_NAME.app"
  # The installed copy is the only one that should answer meetscribe:// links.
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "$DEST_DIR/$APP_NAME.app" >/dev/null 2>&1 || true
  echo "==> Installed $DEST_DIR/$APP_NAME.app"
  open "$DEST_DIR/$APP_NAME.app"
else
  "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
  if [ "$OPEN_APP" = 1 ]; then
    quit_running_app
    open "$APP"
  fi
fi
