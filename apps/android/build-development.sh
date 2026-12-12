#!/bin/sh
set -eu

android_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK directory}"
key=${SYNCSTR_ANDROID_DEV_KEYSTORE:-"$HOME/.local/share/syncstr/android-dev/development.keystore"}
test -f "$key" || { echo "Provision the stable development keystore before building: $key" >&2; exit 1; }
mise exec java@temurin-21.0.13+9.0.LTS gradle@8.13 -- \
    gradle -p "$android_root" --no-daemon --max-workers=2 \
    testDebugUnitTest assembleDebug assembleDebugAndroidTest lintDebug
