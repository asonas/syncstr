# Android implementation

[Handoff](../README.md) · [Screen index](../screens/README.md#android) · [Build](../../apps/android/README.md#build)

The client uses Kotlin views. Start with [MainActivity.kt](../../apps/android/app/src/main/java/as/ason/syncstr/MainActivity.kt), [MusicViews.kt](../../apps/android/app/src/main/java/as/ason/syncstr/MusicViews.kt) and [strings.xml](../../apps/android/app/src/main/res/values/strings.xml). The proposals do not require a Compose migration or an iOS navigation model.

| Design | Native entry | Preserve |
|---|---|---|
| [Recently Added](../screens/android-recently-added.elyx) and [listening](../screens/android-listening.elyx) | `render`, `albums`, `rows`, `detail`, `open`, `back`, `bottom`; [LibraryPresentation.kt](../../apps/android/app/src/main/java/as/ason/syncstr/LibraryPresentation.kt) | Existing route stack, scroll positions, tab state, hidden albums, playlist ordering and unavailable rows |
| `fullPlayer` | `playerPage`, `playerChanged`, [PlaybackService.kt](../../apps/android/app/src/main/java/as/ason/syncstr/PlaybackService.kt), [PlayQueue.kt](../../apps/android/app/src/main/java/as/ason/syncstr/PlayQueue.kt) | The service owns audio. Keep queue identity, seek behavior, shuffle, repeat cycle and system media controls. A recreated activity must not start playback. |
| [Setup](../screens/android-setup.elyx) | `settings`, `inspect`, `refresh`, `display`, [HostStore.kt](../../apps/android/app/src/main/java/as/ason/syncstr/HostStore.kt) | HTTPS origin, returned name and library ID, explicit confirmation and retention of the previous catalog on failure |

The welcome screen is a proposed entry into the existing connection flow. Do not infer QR scanning, a local-folder importer, host writes or Apple cache controls from other boards. Keep system bars and gestures native. Use the client's dimensions, resources and theme rather than treating Elyx coordinates as raw device pixels.

## Verification

Follow the [Android app guide](../../apps/android/README.md) for Gradle tasks, SDK and signing requirements. For a remote build with local device verification, load `syncstr-android-dev` first and use the [documented loop](../../apps/android/README.md#remote-build-and-local-device-loop). Do not publish device or account details.

Check Back from the player, keyboard insets, large text, TalkBack labels, activity recreation, interrupted downloads and reconnecting with a retained catalog. Separate compilation, unit tests and lint from installation, lock-screen controls, audio interruption and audible playback on hardware.
