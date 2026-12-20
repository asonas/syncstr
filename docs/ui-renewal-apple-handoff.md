# UI renewal handoff: macOS, iPhone and iPad

This note hands the Apple part of the Elyx UI renewal to the next coding
session. It records what the working tree contains, what was checked, and what
is left. Windows GPUI and Android are out of scope on this machine.

Read [AGENTS.md](../AGENTS.md), [DESIGN.md](../DESIGN.md),
[CODING_STANDARDS.md](../CODING_STANDARDS.md), the
[coding-agent handoff](../design/README.md) and the
[iOS](../design/handoff/ios.md) and [macOS](../design/handoff/macos.md) notes
before editing.

## Rules from the owner

- Reproduce the existing Elyx designs faithfully. Ask before changing a design.
- Keep the technology stack, data model, Host API, playback engine and
  connection flow. Do not remove features that the designs do not draw.
- Write repository documentation in English. Report to the owner in Japanese.
- Do not commit, push, open a pull request or distribute until told to.
- Do not overwrite uncommitted changes. Keep `design/` as the design source.
- A successful build is not visual or device verification. Report build,
  automated tests, Simulator checks and device checks separately.
- `macos-headless.elyx` is not part of this work.

## State of the working tree

`main` is at the commit that adds the Elyx designs, one commit ahead of
`origin/main`. Everything below is uncommitted. An untracked nested clone named
`syncstr/` sits in the repository root; it was the source of the design commit
and is not edited. Ask the owner before removing it.

| File | Change |
|---|---|
| `apps/macos/Appearance.swift` | Adds `ArtworkRadius`, shared by both Apple targets |
| `apps/ios/Sources/PhoneNowPlaying.swift` | `PhoneArtwork` takes a radius. New full player: five-button transport, blue Play/Pause circle, accent seek, icon volume slider, queue rows with covers. A window at least 700 points wide and wider than tall shows the queue beside the controls |
| `apps/ios/Sources/PhoneRoot.swift` | Welcome page, Recently Added shelf and rows, artist rows, mini-player sizing, list beside the opened album in wide windows, device check reduced to one `usesSidebar` property |
| `apps/ios/Sources/PhoneAlbumBrowser.swift` | Album tile radius and type sizes |
| `apps/macos/Syncstr.swift` | Now Playing in two columns, floating player hidden while it is open, queue rows with covers (`MacTrackRow.showsCover`), remaining time in `seeking`, `Artwork` takes a radius |
| `apps/ios/Sources/Assets.xcassets/` | `regen-repeat`, `regen-volume` and `OnboardingSleeves` copied from the Mac catalog; `syncstr-mark` made from `apps/desktop/assets/logo.svg` |
| `DESIGN.md` | Artwork radii, iPhone player, Recently Added, welcome page, adaptive layout and Mac Now Playing rules |

No Swift source file was added, so `project.yml` is unchanged. The generated
Xcode project was stale and has been regenerated once with XcodeGen.

## Decisions already approved by the owner

1. iPhone library landing keeps its category links; Recently Added below them
   uses the shelf.
2. Artwork radii follow the designs instead of the 4-pixel rule, and
   `DESIGN.md` records them.
3. The Mac floating player is hidden while Now Playing is open.
4. The queue heading shows no source name. The Mac shows the track count only.
5. The welcome page appears only when no library is connected or cached, and
   enters the existing inspect-then-confirm flow.
6. iPhone Duo adaptive layout is in scope and lives in the same iOS app.

## Verification so far

| Check | Result |
|---|---|
| iOS build, `Syncstr` scheme, iPhone 17 Simulator, iOS 27.0 | Passed. One existing deprecation warning in `PhonePlayback` |
| iOS screens against the public sample library | Welcome, sample connection and confirmation, library landing with shelf, artist list, album detail, full player, landscape player, landscape list beside album, return to portrait |
| iOS interactions | Play, pause, repeat cycle through one, shuffle toggle. Position survived rotation. The album stayed open with its Back target after rotation |
| macOS build and unit tests, `SyncstrMac` scheme | Passed on 2026-12-20: 213 tests, no failures, one skipped (the headless interoperability check needs `SYNCSTR_HEADLESS_TEST_BINARY`). `apps/macos/Syncstr.swift` compiled without warnings |
| iOS build for a generic device, `Syncstr` scheme, unsigned | Passed on 2026-12-20, also after the two iPhone fixes below. Same deprecation warning |
| iOS unit and UI tests | Not run. They need a Simulator |
| Mac app launched with these changes | Signed Debug build made with `apps/macos/build.sh` and started with `apps/macos/run.sh` on 2026-12-20; one process. No screen has been looked at yet |
| iPad, dark appearance, Dynamic Type, VoiceOver, long titles, empty library | Not checked |
| iPhone Duo Simulator | Not available: only iOS 27.0 runtimes are installed. Landscape iPhone stood in for the wide layout |
| Recently Added rows for earlier months | Not seen: the sample library has one month |
| Physical device, background audio, lock-screen controls | Not checked |
| Comparison with Elyx renders | Not done. The `.elyx` sources were read; no render tool was used |

## Next steps

The screen checks left from these steps are listed in
[UI renewal checks](validation/ui-renewal-apple.md).

1. Build and test both targets with the commands in the
   [macOS](../apps/macos/README.md#verification) and
   [iOS](../apps/ios/README.md#verification) guides. Fix compile errors in
   `apps/macos/Syncstr.swift` first; `nowPlaying`, `nowPlayingDeck`,
   `deckButton` and `nowPlayingQueue` are new and untested.
2. Launch the Mac app only as the
   [launch procedure](../apps/macos/README.md#build-and-run) allows. A copy of
   the app was running on this machine; do not start a second process on the
   same library without the owner's consent.
3. Check on screen the two iPhone fixes made on 2026-12-20. Both compile;
   neither has been seen running.
   - `PhoneNowPlaying.artworkSize` lets the cover shrink to 96 points, down
     from 200, so the transport row stays above the fold in the landscape
     player. The volume slider may still need scrolling there.
   - The artist list asks for a large title.
4. Check the risky parts:
   - `PhoneRoot.listPath` strips the trailing album from the navigation path
     while the album pane shows. Exercise selecting another album, Back, the
     artist link in the pane, restoration after relaunch, and
     `PhoneAlbumBrowser` scroll return.
   - Switching between the one-column and side-by-side player recreates the
     seek slider, so a drag in progress during a resize may end early.
   - UI tests that reach the player or the unconnected state:
     `LibraryExperienceTests`, `LibraryFlowTests`, `AppearanceFlowTests`,
     `StorePreviewTests`.
5. Finish the screens not yet touched: Mac library grid, artist browser,
   settings and onboarding; iOS album detail and settings. Their structure
   already matches the designs, so expect visual adjustments only.
6. Install an iOS 27.1 or later runtime and test on the iPhone Duo Simulator.
   Then decide whether to adopt `ArrangementView` for the player and
   `ReservedRegion` for the fold. Confirm their availability in the SDK and
   keep a fallback for iOS 27.0.
7. Update the app guides once behavior is verified.

## Known differences from the designs

- iPhone Duo, closed: the design opens the queue from a button in the side
  bar. The implementation keeps the queue below the player.
- iPhone Duo, open: the wide settings and onboarding layouts are not built.
- The welcome page reuses the Mac `OnboardingSleeves` image rather than three
  separate covers.
- iPad keeps its category sidebar, so one `userInterfaceIdiom` check remains
  in `PhoneRoot.usesSidebar`.
- An ordinary iPhone in landscape gets the list-and-album layout when its
  window is at least 700 points wide.

## Apple references for iPhone Duo

- [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo)
- [Prepare your app](https://developer.apple.com/iphone-duo/prepare/)

Points that shaped this work: apps built with the iOS 27 SDK resize
dynamically; the iOS 27.1 SDK extends content edge to edge and moves bars to
the side; layouts should follow size classes and available space rather than
the device idiom; standard split views adapt to the fold by themselves.
