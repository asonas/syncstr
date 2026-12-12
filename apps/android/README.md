# Syncstr for Android

The Kotlin app reads a single Syncstr Headless library over the
[HTTPS Host API](../../docs/host-api-design.md). It targets Android 9 and later.
There is no enrollment, LAN discovery, local music import or write access to
the host. The Android HTTP and media stacks handle transfers and playback.
Older JNI experiment sources and native build scripts are outside this build.
Existing cluster data is left untouched. Reconnect the library and save tracks
again in the new profile.

## Open a library

1. Connect the phone to the host's private network. For Tailscale, follow the
   [network guide](../../docs/tailscale-setup.md).
2. In Settings, enter an HTTPS origin such as `https://music.example.ts.net`.
   Check the returned name, origin and library ID before opening it. A new
   library at the same address requires confirmation.
3. Browse recent additions, albums, artists, songs and playlists. Search
   matches track, artist and album text. Hidden albums are listed separately.
   Playlists preserve repeated entries. Unlinked or outdated items and
   conflicted playlists are unavailable for playback.
4. Tap a track to play its list or use the album play button. The mini-player
   opens the queue, seek bar, shuffle and repeat controls. Android media
   controls use a media session and a foreground playback service.
5. Tap the download icon to save a track or album for offline playback.
   Completed saves survive cancellation. Tap the checkmark to remove the
   save. Audio shared by two saved tracks stays until both saves are removed.

The app refreshes the last catalog with an ETag at launch, on foreground
entry and on request. A failed refresh keeps the retained catalog. Covers
are fetched on demand. Playback waits for a complete audio file verified by
size and SHA-256. Incomplete transfers can resume on the next attempt.
Playback cache eviction protects explicit saves. A restored queue starts
paused and retains only matching track versions. Codec support depends on
the device. Screen lock, audio interruptions and audible playback require
separate device checks.

## Build

Use JDK 17 or 21, Android SDK platform 36 and Build Tools 36.0.0. Set
`JAVA_HOME` and `ANDROID_HOME`. The checked-in wrapper pins Gradle 8.13.
No NDK or Rust toolchain is required.

Run these commands from `apps/android` for a local build without a signing key.

```powershell
.\gradlew.bat --max-workers=2 testDebugUnitTest compileDebugAndroidTestKotlin lintDebug assembleRelease
```

Use `./gradlew` on Unix. The unsigned artifact is
`app/build/outputs/apk/release/app-release-unsigned.apk` with application ID
`as.ason.syncstr.android`. It cannot be installed as produced.
`testDebugUnitTest` includes Robolectric checks for setup and offline browsing.
`compileDebugAndroidTestKotlin` checks the instrumentation source without
executing it or installing an APK.

For a signed development build use the existing development key below.
Run `sh apps/android/build-development.sh` from the repository root with
mise, or use the wrapper on Windows from `apps/android`.

```powershell
.\gradlew.bat --max-workers=2 testDebugUnitTest assembleDebug assembleDebugAndroidTest lintDebug
```

- `app/build/outputs/apk/debug/app-debug.apk` uses `as.ason.syncstr.android.dev`
  and the label **Syncstr Dev**. It has separate app data.
- `app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk` runs
  development instrumentation.

## Stable development signing

The debug variant uses a dedicated keystore at
`$HOME/.local/share/syncstr/android-dev/development.keystore`, or the absolute
path in `SYNCSTR_ANDROID_DEV_KEYSTORE`. Provision the same key on authorized
build machines. Do not regenerate it when moving a checkout or changing hosts.
The alias is `androiddebugkey` and the development-only store/key passwords are
`android`; filesystem access and a protected backup safeguard this key. It is
not a store-release signing configuration.

For first-time setup only, after checking that no existing development identity
needs to be recovered:

```sh
umask 077
mkdir -p "$HOME/.local/share/syncstr/android-dev"
mise exec java@temurin-21.0.13+9.0.LTS -- keytool -genkeypair \
  -keystore "$HOME/.local/share/syncstr/android-dev/development.keystore" \
  -storetype PKCS12 -storepass android -keypass android \
  -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Syncstr Development,O=Syncstr,C=JP"
```

Keep the key out of Git, restrict its file to mode 0600, and establish a protected
backup before relying on retained app data. Record the expected certificate
SHA-256 and backup location privately. A signature mismatch requires restoring
the correct key; never uninstall to bypass it.

## Remote build and local device loop

Use one authoritative remote worktree and hand source changes between machines
through Git. The [remote plan](../../docs/android-remote-development-plan.md)
records ownership and acceptance; the repository skill
[`syncstr-android-dev`](../../.agents/skills/syncstr-android-dev/SKILL.md) guides
an iteration. General Herdr operations belong to the installed Herdr skill.

1. On the build host, run the build command above. Save the base revision and
   dirty-source patch, APK SHA-256, application ID, version, ABI and signing
   certificate alongside the artifact in private storage. Inspect identity with
   the SDK's `build-tools/36.0.0/aapt dump badging` and
   `apksigner verify --print-certs` (Java 21).
2. Retrieve the identified APK over SSH. Compare its local SHA-256 with the
   remote result before installing. Inspect its application ID and certificate
   against the configured development identity. Preserve these checks when
   automating retrieval; do not trust a filename alone.
3. Select the physical device explicitly. In the example below, replace the
   fictional serial and artifact path. Use `mise exec android-sdk@23.0 -- adb`
   if ADB is selected through mise. Check `adb devices -l` for authorization;
   an absent configured device leaves installation pending.

```sh
device_serial="example-device-serial"
adb -s "$device_serial" install -r /path/to/app-debug.apk
adb -s "$device_serial" shell am start -W \
  -n as.ason.syncstr.android.dev/as.ason.syncstr.MainActivity
adb -s "$device_serial" exec-out screencap -p > launch.png
app_pid=$(adb -s "$device_serial" shell pidof as.ason.syncstr.android.dev)
test -n "$app_pid" && adb -s "$device_serial" logcat -d --pid="$app_pid" > launch.log
```

Capture the screen after it settles and inspect the image, process logs and
launch result. Keep raw evidence private. The command sequence is not a claim
that the screen or playback succeeded.

Use a disposable test library for device checks. After installing the signed
development app and the matching test APK with `install -r -t`, select a
playable track longer than two seconds. Replace the example values below.
Disconnect networking before the second command.

```sh
adb -s "$device_serial" shell am instrument -w \
  -e phase online -e origin https://music.example.ts.net \
  -e library example-library -e track example-track \
  as.ason.syncstr.android.dev.test/as.ason.syncstr.PlaybackCheck

adb -s "$device_serial" shell am instrument -w \
  -e phase offline -e track example-track \
  as.ason.syncstr.android.dev.test/as.ason.syncstr.PlaybackCheck
```

The check uses its own profile. It verifies the library ID, saves the selected
track online and checks advancing muted MediaPlayer playback in both phases.
The offline phase reads only local data. Require `INSTRUMENTATION_CODE: -1`
for both runs. Verify audible output, queue progression, notification controls,
screen lock, pause on route loss, cold restart, accessibility and layout
separately. The earlier [M5 record](../../docs/cluster-android-m5.md) covers
the retired LAN client.
