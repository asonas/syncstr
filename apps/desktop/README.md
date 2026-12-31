# Syncstr Desktop

The Windows GPUI client reads the [Host API](../../docs/host-api-design.md)
over HTTPS and plays verified files through Windows MediaPlayer. The
[legacy Win32 client](../windows/README.md) still uses the cluster protocol.
On macOS this package runs the demo. On Windows, pass `--demo` to try search
and simulated playback with 5,000 fictional tracks.

## Connect on Windows

1. Join the host's Tailscale network. The tailnet policy must allow this
   device to reach its HTTPS service.
2. Enter the origin, for example `https://music.example.ts.net`, and choose
   **Check library** or press Enter. You can also pass `--host <https-origin>`.
3. Check the library name and address, then choose **Connect**.
   Use **Settings** to connect to another library. A failed connection leaves
   the previous catalog in place.

## Browse and play

The Windows reader follows the [macOS library layout](../../DESIGN.md#macos-ui-guidance)
inside a standard Windows window. The library opens with recently added
albums. Choose **See all** for the complete list by month. Search here for
artists, albums and tracks together, or use search within a section. The
sidebar also lists favorites, saved albums, listening history and host
playlists. Favorites and recent tracks are local to this library and profile.
History updates when playback starts. The album grid keeps its columns when
scrolling and switches to one column at Windows text scales of 150% or more.

Open an album to see tracks in disc and track order. Click a track to start
playback or choose **Play** to start with the first available track. Playlist
items retain their order and individual identity. A playable item must match
both the canonical track ID and the exact audio hash. Unavailable items remain
visible and are skipped during playback.

Playback starts after the entire audio file passes size and SHA-256 checks.
Use `--muted` for a silent playback check. The floating player shows the
current track, previous, play/pause and next. Pause and resume keep the
position. During preparation, Stop cancels the request. Open the player to
retry a failed track or choose saved music. Click the title there to open
the album or the artist to browse releases, change year order and play or
shuffle the artist's music. Unknown years sort last. The app uses catalog
tags and reads embedded dates and lyrics from verified audio when available.
**Output** opens Windows sound settings. Volume changes apply to this player.

Use **…** on a track to change its favorite or save state, play it next or
append it to the queue. Adding to an empty queue starts playback. In the
full player, drag the right handle to reorder tracks or choose **Remove** on
another entry to remove it from the queue. Editing the queue preserves the
current occurrence and position, including when a song appears twice.
Browsing, searching and sorting leave the queue intact.

## Offline use

The default Windows profile stores Host API data under
`%LOCALAPPDATA%/SyncstrDesktop/host-v1`. Use `--profile <directory>` for a
separate profile. Earlier v5 catalogs, credentials and saved files remain
separate. This client does not migrate those files.

The last catalog opens immediately on restart and refreshes in the background.
**Saved on this device** shows fully and partially saved albums. After a failed
connection, album playback skips unsaved tracks. A temporary playback cache
entry does not count as a save.

Use **…** to save a track or the download button beside **Play** to save the
remaining tracks in an album or playlist. Cancelling a group save keeps
completed tracks. Start the save again to finish the rest. **Refresh library**
retries pending saves after a successful refresh. Automatic retries wait on
cellular connections. Use the track menu to inspect a failure, retry manually
or withdraw the request. Confirming removal of a saved copy stops the affected
track and leaves the host unchanged. Tracks that share one audio file have
independent saves. The playback cache has a 10 GiB
budget per library, excluding explicit saves and the file in use.

## Disposable playback checks

Run `cargo +1.99.1 test --locked` for a local HTTPS check against a temporary
headless library, including a conditional refresh and offline replay of
verified bytes. Run `cargo +1.99.1 run --locked --example windows_audio`
to check native decoding, pause, seeking and resume with a generated WAV. The example
is muted unless you pass `-- --audible`.

## Language

The interface is available in English and Japanese. The app follows the
Windows display language (the first preferred UI language); any other language
falls back to English. There is no in-app language setting. Set
`SYNCSTR_LANG=en` or `SYNCSTR_LANG=ja` to override the language, for example
when testing. On macOS and other non-Windows builds the demo reads
`LC_ALL`, `LC_MESSAGES` and `LANG` instead.

All user-visible text lives in `src/i18n.rs` (the `Strings` struct) and one
table per language: `src/i18n/en.rs` is the source and `src/i18n/ja.rs` the
translation. Each table must define every message, so a missing translation
fails to compile. To add a language, add a `Locale` variant and a table, and
select it in `strings_for`. User data, host names and the product name are
not translated.

## Build and test

On a development machine with sufficient disk space and the platform's native
build tools installed, run from this directory:

```sh
rustup toolchain install 1.99.1 --profile minimal --component clippy
cargo +1.99.1 build --locked
cargo +1.99.1 test --locked
cargo +1.99.1 clippy --locked --all-targets -- -D warnings
cargo +1.99.1 run --locked
```

The package uses edition 2024 and requires Rust 1.99 or newer. CI pins Rust 1.99.1
and builds, tests and runs Clippy on `windows-2025`. CI does not cover the macOS demo.

Do not build or fetch dependencies on the resource-constrained implementation
machine. In particular, do not run Cargo build, check, test, fetch, or lockfile
generation there: fetching the Zed repository and compiling gpui can consume
several gigabytes. Do not use Simulator or Xcode builds there. Local validation
is restricted to `git diff --check` and file-specific checks such as
`rustfmt --edition 2024 --check src/model.rs`. Builds and tests first run in CI.

## Dependency pin and lockfile

Both `gpui` and `gpui_platform` use Zed revision
`4304dec732a75505066de5ce2dbbfb2bec369498`. Keep their adjacent git dependencies
in `Cargo.toml` on the same revision and update both together. The platform crate
provides application initialization for macOS and Windows. The crates.io gpui
release does not provide the accessibility APIs required by this scaffold.

The Windows backend is overridden by the repository-owned
[`vendor/gpui_windows`](vendor/gpui_windows/README.syncstr.md) crate from that
same revision. It includes the ASO-56 IME candidate-exclusion fix. Cargo applies
the override automatically during ordinary builds; no cache patching is needed.
When updating the two desktop pins, update the vendored crate and its four Zed
pins together. The vendor note records provenance, local changes and removal.

`Cargo.lock` records the dependency resolution. Keep it under
version control alongside `Cargo.toml`. Build, test, Clippy, and run commands use
`--locked` to preserve that resolution. CI cache keys include the OS, Rust
version, and lockfile hash; CI no longer uploads lockfile artifacts. When
dependencies change, update the lockfile on a build-capable machine and review
it with the manifest changes.

## Keyboard and accessibility

- Tab and Shift+Tab move focus between controls.
- In the song list, Up/Down and Page Up/Page Down move the selection.
  Home/End jump to the first/last result. Enter starts the selected available
  track. Space toggles the current player when the list has focus.
- Search supports selection, grapheme-aware deletion, clipboard shortcuts,
  and the native text-input handler with UTF-16 ranges and marked composition.
- Track rows expose their full labels and selection through UI Automation.
  The demo retains the original list and simulated Play/Pause button.

## Windows acceptance still required

CI compilation and model tests do not establish native interaction correctness.
Verify on Windows:

- Japanese IME composition, candidate placement, commit/cancel, and text selection.
- UI Automation roles, names, unique IDs, selected/focused state, and positions
  across all 5,000 tracks; repeat after filtering and with no results.
- Keyboard traversal in both directions, scrolling and paging, pointer selection,
  button activation, long queries, and narrow windows.
- SMTC integration and media keys, when implemented. Neither is implemented here;
  the demo does not register an OS media session.

Windows launch, search, keyboard traversal, paging and button activation were
checked on the merged scaffold. See the [Windows validation report](../../docs/validation/windows-gpui.md)
for the build, evidence and IME findings. The scaffold's initial candidate-position
fix and the vendored Windows backend fix are both active in this branch.

macOS may be used for development, but it cannot establish Windows IME, UI
Automation, SMTC, or media-key behavior. Native visual and interaction checks on
both platforms remain separate from CI builds and tests.
