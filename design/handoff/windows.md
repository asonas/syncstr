# Windows GPUI implementation

[Handoff](../README.md) · [Screen index](../screens/README.md#windows-gpui) · [Build and test](../../apps/desktop/README.md#build-and-test)

Target `apps/desktop`, not the legacy Win32 client in `apps/windows`. The boards share design components with macOS; inherited Swift symbols are not Rust implementation targets.

| Design | Native entry | Preserve |
|---|---|---|
| [Recently Added](../screens/windows-gpui-recently-added.elyx) | [shell.rs](../../apps/desktop/src/reader/shell.rs): `sidebar`, `toolbar`, `sort_options`, `render` | Native window chrome, keyboard focus, favorites, history, saved music and playlists |
| [Listening](../screens/windows-gpui-listening.elyx) — `albums`, `artists` | [browse.rs](../../apps/desktop/src/reader/browse.rs): `artist_browser`, `artist_header`; [actions.rs](../../apps/desktop/src/reader/actions.rs): `album_controls` | Stable grid during scrolling, selected artist, library-specific state and unavailable playlist entries |
| `player` and floating `mini` | [player.rs](../../apps/desktop/src/reader/player.rs): `mini`, `full_controls`, `transport`, `seek`; [queue.rs](../../apps/desktop/src/reader/queue.rs) | Duplicate queue occurrences, seek, stop during preparation, retry, volume steps, output selection, lyrics and queue switching |
| [Onboarding](../screens/windows-gpui-onboarding.elyx) and [settings](../screens/windows-gpui-settings.elyx) | [onboarding.rs](../../apps/desktop/src/reader/onboarding.rs): `onboarding`, `connection`, `guide`, `library_settings` | Source-specific modal content, cancellation, host identity checks and the previous catalog on failure |

Use the existing GPUI palette and text-input handling. The frame caption and window buttons illustrate placement only. Do not replace native chrome with the mock SVG. Check text scaling at 150% and above, where the album grid should become one column. Exercise Tab, Enter, Escape, Back and playback keys without intercepting editing in the address or search field.

## Verification

Observe the [resource restrictions](../../apps/desktop/README.md#build-and-test) before running tools. On a constrained implementation machine use only permitted file checks; do not fetch dependencies or run Cargo. On a suitable machine use the guide's pinned toolchain, locked build/tests and Clippy. A demo run on macOS is not Windows playback verification. Report [Windows acceptance](../../apps/desktop/README.md#windows-acceptance-still-required), audio and accessibility checks separately.
