# iPhone, iPad and iPhone Duo implementation

[Handoff](../README.md) · [Screen index](../screens/README.md#iphone-and-ipad) · [Build and run](../../apps/ios/README.md#build-and-run)

## Locate the change

| Design | Start in native code | Preserve |
|---|---|---|
| [Listening](../screens/ios-listening.elyx) — `recent`, `albums`, `artists` | [PhoneRoot.swift](../../apps/ios/Sources/PhoneRoot.swift): `PhonePage`, `recentAlbumGrid`, `artistList`, `artistDetail`; [PhoneAlbumBrowser.swift](../../apps/ios/Sources/PhoneAlbumBrowser.swift) | Addition order, sort scope, origin album, scroll restoration and the existing tab paths |
| [Detail and save states](../screens/ios-album-detail.elyx) | `PhoneRoot.albumDetail`, `trackRow`, [PhoneTrackRowSurface.swift](../../apps/ios/Sources/PhoneTrackRowSurface.swift), [OfflineSaves.swift](../../apps/macos/OfflineSaves.swift) | Separate playback and save targets; progress, cancellation, retry and removal |
| `mini` on lists → `player` | `PhoneRoot.miniPlayer`, `PhonePlayerAccessory`, [PhoneNowPlaying.swift](../../apps/ios/Sources/PhoneNowPlaying.swift), [PhonePlayback.swift](../../apps/ios/Sources/PhonePlayback.swift) | One session, native bottom accessory, distinct open and pause actions, queue, errors and diagnostics |
| [Onboarding](../screens/ios-onboarding.elyx) | `PhoneRoot`, [HostConnectionView.swift](../../apps/macos/HostConnectionView.swift) | Inspect first; support manual input, links, sample library and QR where available. Keep a manual fallback when camera access is denied. |
| [Settings](../screens/ios-settings.elyx) | `PhoneRoot.settings`, [SettingsSections.swift](../../apps/macos/SettingsSections.swift), [Appearance.swift](../../apps/macos/Appearance.swift) | One native form. Keep settings distinct from the library path and preserve the current track. |

The `recent` shelf and richer artist rows are redesign proposals. Do not create two Recently Added routes or assume new backend fields. Use existing library data and fallbacks. Prefer native SwiftUI navigation, sheets, sliders and materials. The blue transport and compact mode buttons are visual proposals; preserve the full repeat cycle and accessibility values even if controls change form.

## iPhone Duo

Follow the [Duo handoff](../screens/ios-duo.md) and [board pairs](../screens/README.md#iphone-duo). Reuse the phone views. Keep the selected route and playback session above adaptive containers. Choose a layout using available space, not a hardware-name check. The Elyx rail depicts system placement, not a new custom tab bar. Check API availability and fallback behavior against [project.yml](../../apps/ios/project.yml) before using newer SDK features.

Test folding while a song is playing, while an album is selected and while an address is being edited. Check that folding does not restart audio, duplicate navigation, erase a draft or submit a connection. Test the regular iPad sidebar and compact iPhone independently.

## Verification

Use the [iOS verification guide](../../apps/ios/README.md#verification) and [mobile UI fixture](../../apps/ios/Sources/MobileUITestFixture.swift). Check Dynamic Type, VoiceOver, native tab minimization, long titles, scroll return, keyboard dismissal, light and dark appearances. Verify background audio and lock-screen behavior separately on hardware when allowed. Shared files under `apps/macos` can affect both Apple clients: report both. Do not infer Duo coverage from an ordinary iPhone simulator run.
