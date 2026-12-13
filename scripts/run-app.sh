#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Build Commit+ (Debug) and open it, choosing which Firebase it talks to.
#
#   scripts/run-app.sh                          # the Firebase emulators on this Mac (the default)
#   ENV_HOST=local EMULATOR_HOST=192.168.1.20 scripts/run-app.sh   # … or on another Mac
#   ENV_HOST=prod scripts/run-app.sh            # the real project, macgit
#   FOREGROUND=1 scripts/run-app.sh             # run attached to this terminal, logs here
#
# Start the emulators first, from ../landing-page (Auth :9099, Firestore :8080):
#   firebase emulators:start --only auth,firestore
#
# The backend is the build setting COMMIT_PLUS_BACKEND (Info.plist CommitPlusBackend, read by
# FirebaseBootstrap), so the built app stays on that side however it is opened. Release builds
# ignore it. Builds go to Xcode's own DerivedData, so there is one Debug app on this Mac; a later
# Xcode build of the same app goes back to its default backend.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

ENV_HOST="${ENV_HOST:-local}"
case "$ENV_HOST" in
  local)
    HOST="${EMULATOR_HOST:-127.0.0.1}"
    BACKEND="emulator:$HOST"
    SIDE="emulators at $HOST"
    if ! nc -z -G 2 "$HOST" 8080 >/dev/null 2>&1 || ! nc -z -G 2 "$HOST" 9099 >/dev/null 2>&1; then
      echo "warning: no Firestore (:8080) or Auth (:9099) emulator at $HOST." >&2
      echo "         Start them in ../landing-page: firebase emulators:start --only auth,firestore" >&2
    fi
    ;;
  prod)
    BACKEND=""
    SIDE="production (macgit)"
    ;;
  *)
    echo "ENV_HOST=$ENV_HOST: use local or prod." >&2
    exit 1
    ;;
esac

echo "==> Building (Debug), Firebase: $SIDE"
xcodebuild build \
  -project "$ROOT/macgit.xcodeproj" \
  -scheme macgit \
  -configuration Debug \
  -destination 'platform=macOS' \
  -quiet \
  COMMIT_PLUS_BACKEND="$BACKEND"

PRODUCTS="$(xcodebuild -project "$ROOT/macgit.xcodeproj" -scheme macgit -configuration Debug \
  -destination 'platform=macOS' -showBuildSettings 2>/dev/null \
  | awk -F' = ' '$1 ~ /^ *BUILT_PRODUCTS_DIR$/ { print $2; exit }')"
APP="$PRODUCTS/Commit+.app"

echo "==> Opening $APP"
if [ -n "${FOREGROUND:-}" ]; then
  exec "$APP/Contents/MacOS/Commit+"
fi
open -n "$APP"
