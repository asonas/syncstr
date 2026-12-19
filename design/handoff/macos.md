# macOS implementation

[Handoff](../README.md) · [Screen index](../screens/README.md#macos) · [Build and run](../../apps/macos/README.md#build-and-run)

## Locate the change

| Design | Native entry | Preserve |
|---|---|---|
| [Recently Added](../screens/macos-recently-added.elyx) and [library](../screens/macos-library.elyx) | [Syncstr.swift](../../apps/macos/Syncstr.swift): `LibraryView.sidebar`, `albums`, `artists`, `artistDetail`, `MacTrackRow`, `LibrarySearchField` | Persistent destinations, selected artist, artwork menu, sorting, full-row hit areas and separate song-table styling |
| [Full player](../screens/macos-now-playing.elyx) | `LibraryView.playbackBar`, `nowPlaying`, `transport`, `seeking`; [LibraryNavigation.swift](../../apps/macos/LibraryNavigation.swift) | Keep library search independent from queue search. Clear queue search on exit. Return to the same browser state. |
| [Onboarding](../screens/macos-onboarding.elyx) | [Onboarding.swift](../../apps/macos/Onboarding.swift), [MusicFolder.swift](../../apps/macos/MusicFolder.swift), [HostConnectionView.swift](../../apps/macos/HostConnectionView.swift) | Folder choice reads originals in place. Cancel or failure must not discard the previous selection. Remote setup requires inspection and confirmation. |
| [Settings](../screens/macos-settings.elyx) | [SettingsView.swift](../../apps/macos/SettingsView.swift), [SettingsSections.swift](../../apps/macos/SettingsSections.swift), [PlaybackDiagnostics.swift](../../apps/macos/PlaybackDiagnostics.swift) | Four tabs, source-specific library controls, deletion and disconnect confirmations, diagnostic privacy warning |

The proposed player puts artwork and transport beside the queue. The current `nowPlaying` and floating bar are separate views. Decide which transport remains visible before adding another. Preserve `Library` as the state owner and keep seeking reachable in compact widths. Do not infer host-management requirements from [headless concepts](../screens/macos-headless.elyx).

## Verification

Read [macOS layout rules](../../DESIGN.md#macos-ui-guidance) and [Liquid Glass rules](../../DESIGN.md#apple-platforms-liquid-glass). Use native materials rather than simulating glass with Elyx preview fills. Compare wide and narrow layouts, the compact bar, last-row access, focused search, keyboard shortcuts outside text editing, full titles on hover, and current versus hovered tracks.

Follow [macOS verification](../../apps/macos/README.md#verification) and [launch requirements](../../CODING_STANDARDS.md#macos-verification-target). Launch or restart with `sh apps/macos/run.sh` from the repository root. Verify the intended executable and only one running instance before judging screenshots. Do not switch distribution containers or run destructive checks on a personal library. Inspect the iOS callers before changing shared views or playback logic.
