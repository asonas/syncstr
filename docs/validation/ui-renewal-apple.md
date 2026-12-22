# UI renewal checks: macOS, iPhone and iPad

These checks cover the Apple part of the Elyx UI renewal described
in the [handoff note](../ui-renewal-apple-handoff.md). Record each result as
PASS, FAIL with the observed difference, or BLOCKED with the missing prerequisite.
Only passing items are checked. A passing build does not verify the screen.

The rules in [DESIGN.md](../../DESIGN.md) and the
[Elyx screen index](../../design/screens/README.md) are the expected results.
Report a difference from the design before changing the design or the code.

## Verification on 2026-12-20

Counts refer to checklist items. One defect can affect multiple items.
One failure records conflicting Mac grid radii in the checklist.

| Scope | PASS | FAIL | BLOCKED |
| --- | ---: | ---: | ---: |
| macOS | 18 | 2 | 0 |
| iPhone | 21 | 3 | 0 |
| iPad | 3 | 1 | 0 |
| Both platforms | 2 | 3 | 1 |
| Physical device | 0 | 0 | 3 |
| Total | 44 | 9 | 4 |

### Differences to reproduce

- [Mac playlist](#album-grid-and-play) — On track 2 of an A, B, A playlist,
  clicking the Play capsule restarts track 1 instead of pausing track 2.
- [Mac queue](#now-playing) — Increase the content width from 799 to 800 pt.
  Titles and artists disappear from all six rows.
- [iPhone landscape](#fixes-made-on-2026-12-20) — A long title pushes the
  controls below the screen. This also affects the long-title check.
- [iPhone seeking](#full-player) — Rotate mid-drag. The slider stops early.
- [iPhone navigation](#list-beside-the-album) — Open the artist from the
  album pane and go Back repeatedly. Both columns can show the same album.
- [iPad player](#ipad) — In full-screen landscape, opening the player
  puts the queue below the controls. A window resize can move it right.
- [Empty iPad library](#both-platforms) — Recently Added shows only a heading.
- [Mac grid radius](#both-platforms) — Two checklist items disagree. The
  app matches the 10 pt radius in DESIGN.md and the design reference.

### Test conditions

- The checklist follows `6bd3a9f`. Initial Mac and Simulator checks used
  `2597304`. The rechecks include settings from `53e1925` and the Mac
  library and player from `6df72e2`. The iPhone recheck used `b6b7140`.
  Mac onboarding and the shared connection flow were checked on `22ee824`.
  Unsigned Release builds for macOS and generic iOS devices succeeded
  on the original, settings and onboarding revisions.
- The Mac grid and Play checks used the updated `LibraryView` in an
  isolated XCTest window with synthetic data. The test copies loaded
  colors and icons from the test bundle. Layout and playback logic were
  unchanged. The original three-column grid also reproduced with the
  original resource lookups.
- The first Mac snapshots preset the settings tab and loading flag.
  The running app was also checked against a delayed test host. The bare
  XCTest runner lacked the tab icons in its main bundle. A second check
  used a SwiftUI test app with the Mac assets, native Settings scene,
  the original views and a temporary library. It displayed all four icons
  and reproduced the playlist problem with a click inside the test window.
- The signed Debug build ran on macOS 27.2.1 with Xcode 27.3. During setup,
  a second app copy opened briefly. The launcher stopped both copies and
  confirmed a single test process before the screen checks. The original
  build was restored afterward.
- All 6 launcher tests and 10 silent-audio cases in `LibraryCheck` passed.
  SyncstrMac initially reported 269 passes and one skip. After building
  the matching host and setting `SYNCSTR_HEADLESS_TEST_BINARY`, all 270
  tests passed, including the loopback interoperability check.
- A Mac run after the settings change failed one WebKit preview test
  during heavy system load. The subsequent runs, including the check on
  `22ee824`, passed all 270 tests.
  The test uses an eight-second silent file. The log does not establish
  why playback stopped. Several existing tests logged open SQLite files
  being unlinked in temporary fixture directories. The last independent
  view checks kept the fixtures until process exit and had no such warning.
- The iPhone 18 Pro and iPad Pro 13-inch (M5) simulators ran 27.0 (24A434)
  with Japanese and Japan selected in the runner. Each passed 14 of 15 UI
  cases initially. After the artist lookup fix, all 15 passed on both.
  The iPhone needed one retry. The iPad passed on the first attempt. The
  unit, responsiveness and second iPad runs used `22ee824`. All 19 tests
  for the local Simulator runner and its reporter passed.
- The initial iPad runner crashed preparing XCTest before a case ran.
  Separate build and execution steps worked on a fresh simulator. The
  updated run also used a fresh simulator.
- On the iPad, the Japanese run used the original iOS app and a test
  copy with `CFBundleLocalizations` set to `[ja, en]`, as on the Mac.
  Of 45 files, only the app plist differed. This one key changed the
  month names, relative times and storage values. The checklist rates
  the original app. The copy was used only to isolate the language issue.
- Xcode listed physical devices on the network. For these checks,
  no device was selected or changed. The only installed iOS Simulator
  runtime was 27.0. The iPhone Duo layout remains outside this run.
- Additional XCTest checks captured screenshots, accessibility trees and
  interaction results. Their exit status alone does not determine these
  visual results. A separate hosting test resized the iOS player
  view directly. Only the in-app checks exercised its presentation sheet.
- The public sample contained 18 tracks. A temporary catalog had 50 tracks
  on 30 albums across three months, long names, missing covers and mixed
  credits, with saved audio. Separate checks covered an empty library
  and a delayed response from a test host with 1,248 tracks.
- Both simulators logged an `AVAudioSession` main-thread warning. The shared
  `Library.activateAudio()` calls `setActive(true)` on the main actor.
  The responsiveness test covers catalog operations. It does not measure
  audio activation. The iOS build also warned about `InterruptionType`
  in `PhonePlayback.swift`.
- On some runs, Xcode could not locate `simctl` during diagnostic collection.
  One supplemental iPad run logged three passes but produced an
  empty test index. A repeat captured all three results and their images.
- Visual comparisons use DESIGN.md and the Elyx renders. The handoff
  exceptions and extra Debug tools alone do not count as failures.

## Preparation

- macOS: build and launch with the commands in the
  [macOS guide](../../apps/macos/README.md#build-and-run). Confirm that only one
  Syncstr process runs, from the new build.
- iPhone and iPad: use the
  [iOS verification guide](../../apps/ios/README.md#verification), or check the
  TestFlight build on a device. Record Simulator and device results separately.
- Library: the public sample library is enough for most checks. Choose
  **ホストに接続**, then **サンプルライブラリを試す**. A library with more than one
  month of additions, a long album or artist name, and an empty state are
  needed where noted.

## macOS

### Now Playing

Open an album, play a track, then open Now Playing from the floating player.

- [x] With the content at least 800 points wide, a 400-point column holds the
      cover, title, artist and album, seeking, transport and volume, and the
      queue sits beside it.
  - **PASS** At exactly 800 pt of content width, the player occupied 400 pt
    and the queue 288 pt. The 1,080 × 740 pt window kept the 400 pt column
    with a 364 pt cover. The cover reached 400 pt in the taller window. See
    the queue check for missing labels at the breakpoint.
- [x] Narrowing the window below 800 points stacks the deck above the queue,
      with the cover at most 240 points. Widening restores the two columns.
  - **PASS** Reducing the content from 800 to 799 pt put the queue below the
    controls and capped the cover at 240 pt. At 800 pt it moved back to the
    right. The queue kept all six tracks, with Track 01.1 paused at 1:35.
- [x] The floating player is hidden while Now Playing is open and comes back
      after leaving it.
  - **PASS** Opening Now Playing hid the floating player. Back restored it
    over the same album. Queue search cleared on exit. A second check inside
    the native test window returned to Track 01.2 at 0:43.
- [x] The transport row shows Shuffle, Previous, Play/Pause, Next and Repeat.
      Play/Pause is a blue circle. Shuffle and Repeat use the accent color when
      active. Repeat cycles off, all and one, and marks one.
  - **PASS** The five controls appeared in order. Play/Pause was blue.
    Shuffle and Repeat changed color. Repeat showed off, all, a marked 1,
    then off. Turning Shuffle off restored the original order and kept the
    position at 0:30.
- [x] Seeking shows the elapsed time on the left and the remaining time with a
      minus sign on the right. Dragging moves playback.
  - **PASS** Dragging changed the paused position from about 20.8 to 6.5
    seconds. The labels showed 0:06 and −0:30. Dragging the native slider
    from x = 338 to 528 pt moved a 2:10 test track from 0:30 to 1:35 and
    changed the remaining time from −1:40 to −0:35.
- [ ] The queue heading shows only the track count. Rows show the cover, the
      title above the artist, and the duration. The current row is highlighted.
  - **FAIL** At 800 pt of content width, all six titles and artist names
    disappeared. At 799 pt the rows stacked below the player and showed both
    labels. Returning to 800 pt hid them again. The heading still read 6曲.
    Covers, durations and the selection remained. The queue measured 288 pt.
    In `MacTrackRow`, fixed columns take 192 pt, gaps 80 pt and padding 16
    pt. This leaves no space for text, even on an unsaved track. We checked
    34 widths. At 870 pt, five of the six short test titles still ended in
    ellipses. All six fit at 871 pt.
- [x] Clicking a queue row plays that track.
  - **PASS** Clicking the second row started Passing Clouds and moved the
    highlight. In the native test window it started Track 01.2 on the
    six-track album. The timer advanced and the Pause button stopped
    playback.
- [x] A short window keeps the transport reachable by scrolling the deck.
  - **PASS** At 802 × 592 pt scrolling 180 pt exposed the queue below the
    transport. In the 1,080 × 592 pt window all five controls were visible
    beside the queue without scrolling.
- [x] A loading track shows progress. A failed track shows the reason, Retry
      and the diagnostic copy button.
  - **PASS** On the initial build, the full player lost the floating player's
    progress indicator during a delayed response. With `6df72e2`, the full
    player showed a spinner and 再生を準備中 at 1,132 × 852 pt. At 1,080 × 740 pt
    the spinner fit but the caption was clipped at the bottom. An unavailable
    track showed the reason, Retry and Copy Diagnostics. Retry reproduced the
    error.

### Artist browser

- [x] Artist rows are 52 points tall with the first album's cover in a
      36-point circle and the name in semibold. An artist with no cover shows
      the placeholder.
  - **PASS** Rows were 52 pt apart, covers were 36 pt circles, and names were
    semibold. Artist 03 showed a music note in place of a cover.
- [x] Each album shows a 184-point cover beside its title, track count and
      Shuffle, Play and Save, with the tracks below. In a narrow detail pane
      the cover stacks above the title.
  - **PASS** The 184 pt cover appeared beside the title and actions at 960 pt
    and above them at 854 pt. The saved action that was blank in the first
    run now shows a checkmark beside Play.
- [x] Save appears only when the artist's songs are the whole album, and its
      state matches the album detail page.
  - **PASS** A mixed album omitted Save. The unsaved and saved states matched
    the album detail. The initial Mac catalogs lacked `regen-circle-check`,
    so the menu reported 保存済み but its target was blank. The new Mac build
    includes the glyph. It appeared on the album and in both wide and narrow
    artist views.
- [x] Shuffle and Play start the artist's songs from that album.
  - **PASS** Clicking Play queued tracks 1, 3 and 5 from the six-track mixed
    album. Shuffle queued tracks 3, 1 and 5. The other artist’s tracks stayed
    out of the queue.

### Album grid and Play

- [x] Albums and Recently Added show covers with a 10-point radius, a
      15-point bold title and a 13-point artist. At the design's window width
      the grid has four 200-point columns.
  - **PASS** At the 1,132 × 852 pt Elyx size, Albums and Recently Added now
    show four covers across, alternating 200 and 199.5 pt with 20 pt gaps. At
    1,133 pt all four measured 200 pt. After lowering the minimum width to
    196 pt, both grids changed from three to four columns between 1,116 and
    1,117 pt. The 10 pt radius, bold 15 pt title and 13 pt artist match the
    design.
- [ ] Play in album, playlist and artist details is a 112-by-36-point
      capsule. While the album plays it reads 一時停止 and fits the capsule.
  - **FAIL** The 112 × 36 pt capsules fit 一時停止. Albums, artist details and a
    single-album playlist switched correctly. In a playlist with tracks from
    albums A, B and A, Next changed the label to 再生 while track 2 was
    playing. Clicking the capsule on track 2 restarted track 1 with the same
    three queue entries. Without clicking it, advancing to track 3 restored
    一時停止. `controlsAlbum` requires the first and current album keys to match
    even when every queue ID matches.

### Settings

- [x] The Library tab shows the host in a row with a blue 48-point tile, the
      name in bold and the address below.
  - **PASS** The host row showed a white layers glyph on a 48 pt blue tile
    and a bold name above the address.
- [x] The track count reads, for example, 1,248曲.
  - **PASS** The public sample read 18曲 and a synthetic catalog read 1,248曲.
- [x] **ホストを変更…** and **接続を解除…** share one row. Disconnect still asks
      for confirmation.
  - **PASS** Both actions shared one row. Canceling the disconnect alert in
    the running app left all 18 sample tracks. In the updated form the extra
    section heading was gone, Change Host was blue, Disconnect was red and
    the folder and Done actions sat below the host panel.

### Other Mac screens

Compare each screen with its Elyx design. List the visual differences before
adjusting the screen.

- [x] Settings: General, Storage and Advanced
  - **PASS** The native Settings window showed all four custom tab icons.
    Changing tabs displayed external-link arrows, a horizontal minus/plus
    control and the 再生診断 heading. The empty state showed no records. With
    test events the form showed two outcomes and Copy, without internal stage
    names. Delete All and Copy were neutral native buttons. The test host
    supplied its own version number.
- [x] Onboarding and connection
  - **PASS** At 840 pt the logo and artwork sat beside the welcome, scan,
    address, help and confirmation steps. At 800 pt Welcome kept two columns.
    At 799 pt both Welcome and confirmation stacked under the logo. The Mac
    uses the existing sleeve illustration. The board uses individual covers.
    The public sample reached confirmation. Edit Address restored the URL.
    The settings form still fits its sheet. The test window did not have
    keyboard focus, so Escape remains unverified.

## iPhone

### Fixes made on 2026-12-20

- [ ] Landscape full player: the transport row is visible without scrolling.
      The cover shrinks to fit and is never narrower than 96 points. Note
      whether the volume slider needs scrolling.
  - **FAIL** At 874 × 402 pt the 96 pt cover and all five buttons fit for a
    short title. Volume reached 34% without scrolling. The bottom 5 pt of its
    frame were clipped. With a four-line title and a long artist, Play began
    at y = 424 pt and volume at y = 520 pt. All five transport buttons and
    volume required scrolling. The recheck gave the same result.
- [x] Artist list: the title is large and collapses to inline on scroll.
  - **PASS** The large title became inline after an upward swipe. The bar
    went from 106 to 54 pt.

### Full player

- [x] Portrait: cover, title and artist, the track menu, seeking, the
      five-button transport, volume, then the queue below.
  - **PASS** After Rain showed artwork, metadata, track actions, a seek bar,
    all five controls, volume and the current queue row in order.
- [x] A window at least 700 points wide and wider than tall shows the queue
      beside the controls. Rotating back returns to one column with the same
      track, queue and position.
  - **PASS** At 874 × 402 pt the queue appeared to the right. Returning to
    402 × 874 pt placed the same six rows below the controls. Track 01.1
    stayed selected at 0:48 of 2:10 before, during and after the rotation.
    The earlier run kept 1:00.
- [ ] Rotate while dragging the seek slider. Note whether the drag ends early;
      the slider is recreated when the layout changes.
  - **FAIL** Two identical drags started at 0:03 of 2:10 while paused. The
    uninterrupted drag reached 1:28. Rotation started 1.15 s into a 5.53 s
    gesture and the slider stopped at 0:14. A new drag in landscape reached
    1:08. Both runs showed the same interruption.
- [x] Play, pause, Previous, Next, shuffle and the repeat cycle work in both
      layouts.
  - **PASS** Both layouts played and paused. Next selected Track 01.2 (2:20)
    and Previous returned to 01.1 (2:10). Shuffle toggled and Repeat cycled
    off, all, one, off. During playback the timer advanced from 0:39 to 0:40
    across rotation. Pause and resume worked in landscape.

### Library

- [x] Welcome page appears only with no connected or cached library. Both
      buttons enter the inspect-then-confirm connection flow.
  - **PASS** With `22ee824` a clean launch showed Welcome. Both the direct
    sample button and the host form inspected the sample before offering
    Connect. Cancel returned to Welcome. Connecting loaded all 18 tracks.
    Relaunching showed settings and the cached library, skipping Welcome.
- [x] Library landing keeps its category links above Recently Added. The newest
      month is a horizontal shelf of large covers.
  - **PASS** Categories and playlists appeared above the November shelf.
    Swiping it horizontally changed the visible covers from albums 01–02 to
    03–04. The first cover measured 228 pt.
- [x] Earlier months appear as rows. Needs a library with more than one month.
  - **PASS** October and September followed the shelf as 76 pt rows with 56
    pt covers and disclosure arrows. The Japanese run displayed English
    months. The iPad comparison changed `November 2026` to `2026年11月` when
    the test copy declared `ja` and `en`.
- [x] Accessibility text sizes replace the shelf with the month grid.
  - **PASS** Accessibility XXXL showed the first two albums in a single 362
    pt column at the same leading edge.
- [x] Artist rows show a circular cover and the album count.
  - **PASS** Circular covers and a music-note placeholder appeared with album
    counts. A long artist name wrapped onto four lines.
- [x] Album tiles and album detail match their designs.
  - **PASS** At 402 pt the updated grid had two 171 pt covers, a 20 pt gap
    and 20 pt margins. Previously the covers were 163 pt with a 28 pt gap.
    The centered 320 pt detail cover, metadata and separate actions matched.
    The grid also had a search field. Debug showed a Bandcamp button.
- [x] Settings matches its design: the host row with a blue tile, the
      track count with 曲, **ホストを変更** and **接続を解除**.
  - **PASS** The updated host row had a blue tile, name, address, 18曲, a blue
    Change Host action and a red Disconnect action. Both actions initially
    rendered black. Canceling the red confirmation preserved the library. The
    Japanese run still showed `Zero KB` and English relative times. Only the
    iPad copy declaring both languages showed `0 KB` and `7 秒前`.

### List beside the album

In a window at least 700 points wide, the list stays beside the album opened
from it. `PhoneRoot.listPath` hides the trailing album from the list's path
while the pane shows it, so check each of these:

- [x] Selecting another album replaces the pane and keeps the list in place.
  - **PASS** With Album 01 open, scrolling the left column and tapping Album
    02 replaced the right detail. The list stayed at Album 02 and the sort
    action remained available. The earlier build showed Album 01 in place of
    the list. The updated `browserPath` writes through the list path.
- [x] Back from the pane returns to the expected page.
  - **PASS** With one album open, Back on the list side returned to Library
    and closed the pane. After two selections, relaunching and rotating to
    portrait, one Back from Album 02 now returned to the grid. The earlier
    build took an extra step through Album 01.
- [ ] The artist link in the pane opens the artist, and Back returns.
  - **FAIL** In landscape, open Album 01, scroll the right pane, tap Artist
    01 and go Back. On returns 2 and 4 of four cycles, both columns still
    showed Album 01 after three seconds, with two album toolbars and no sort
    action. A second Back restored the grid and pane both times. In an
    independent run this also happened on the first return. Relaunching
    restored the expected layout.
- [x] Rotating to portrait shows the same album with its Back target, and
      rotating back restores the pane.
  - **PASS** Album 01 moved into the portrait stack with アルバム as its Back
    target. Landscape restored the list and right detail.
- [x] After quitting and relaunching, the same page and album are restored.
  - **PASS** A fresh launch restored the list and Album 01. After consecutive
    selections it restored the list and Album 02, including the long title
    and original Back target. The earlier two-detail state did not return.
- [x] Returning to the album grid scrolls back to the opened album.
  - **PASS** After selecting Album 15 in landscape, rotating and going Back,
    the tile was hittable near the middle of the portrait grid (center y =
    480 of 874 pt). The standard portrait-only test also passed. While the
    pane was open, the narrow left column still showed Album 13 from the same
    grid row with Album 15 offscreen.

### UI tests

These reach the changed player and the unconnected state. No CI workflow runs
them; use the [Simulator runner](../../apps/ios/README.md#verification).

- [x] `LibraryExperienceTests`
  - **PASS** All six cases passed on both simulators, including relaunch into
    a paused player and restoration of nested navigation.
- [x] `LibraryFlowTests`
  - **PASS** All five tests passed on each simulator after the artist lookup
    changed to `artist-Fixture Ensemble`. Previously, the visible label
    included the album count and the test failed before measuring. The
    updated scroll test measured three decelerations on each device,
    averaging 2.305 s on iPhone and 2.300 s on iPad.
- [x] `AppearanceFlowTests`
  - **PASS** All three cases passed on each simulator, including appearance
    persistence after relaunch. On iPhone the first attempt at the appearance
    test timed out looking for the sort button after waiting 60 s for the app
    to become idle. The automatic retry passed. The iPad needed no retry.
- [x] `StorePreviewTests`
  - **PASS** The opt-in public sample case passed on both simulators. It
    captured the grid, album and player on each device.
- [x] The iOS unit tests, `Syncstr` scheme
  - **PASS** The latest `Syncstr` run passed all 233 unit tests and the
    separate responsiveness check without retries. In the first run the
    non-detached WebKit preview case failed the `libraryStillPlaying`
    expectation with WKErrorDomain 4 and passed on retry.

## iPad

- [x] The category sidebar remains.
  - **PASS** At 1,376 × 1,032 pt the 240 pt sidebar stayed visible on
    Recently Added, Albums and Artists. Selection followed navigation while
    the detail scrolled independently.
- [ ] The full player uses the side-by-side layout in landscape and full
      screen, and one column in narrow Split View or Slide Over.
  - **FAIL** In the 1,376 × 1,032 pt landscape window the player opened as a
    928 × 968 pt sheet with the queue below. Rotating to portrait and back
    kept this layout. A 1,138 × 486 pt window produced a 928 × 422 pt sheet
    with the queue on the right. The 375 pt window stacked it again. After
    returning to full screen the sheet stayed at 928 × 926.5 pt with the
    queue on the right for seven seconds. Closing and reopening the player in
    that same window restored the taller sheet with the queue below.
    `PhoneNowPlaying` requires at least 700 pt and more width than height.
- [x] Resizing the window between the two player layouts keeps the track,
      queue and position.
  - **PASS** Resizing between layouts kept Track 01.1 and all six rows in
    order. The paused position stayed at 0:41 through a 375 × 909 pt resize
    and at 1:01 through a separate resize to 375 × 666 pt. All ten captures
    of the rotation, resize and reopen sequence showed 0:38 of 2:10, with the
    same selection and order. Another rotation kept 0:43 while paused. During
    playback the timer advanced from 0:46 to 0:48. A view test switched at
    700 and 699 pt and preserved track 2, all four IDs and 0:43. At 700 pt
    Shuffle and Repeat wrapped below the other buttons.
- [x] Album detail and Recently Added match their wide designs.
  - **PASS** The wide detail put a 320 pt cover next to the title, artist,
    count and actions. Tracks followed below. Recently Added grouped all
    three months into grids with up to six covers per row. The comparison
    used the adaptive rules in DESIGN.md. The Duo boards describe a different
    device.

## Both platforms

- [x] Light and dark appearance
  - **PASS** The Mac app switched appearance and returned to the system
    setting. Both simulators showed light and dark detail and settings views.
    The setting survived relaunch. In dark mode, tapping Track 01.2 after
    shuffling started that track and selected its new row, fifth on iPhone
    and sixth on iPad.
- [x] Dynamic Type, including accessibility sizes on iPhone and iPad
  - **PASS** At Accessibility XXXL, each simulator showed a single album
    column and stacked the player above the queue. The iPad sidebar wrapped
    the text of category links. Its album column measured 1,096 pt. Text grew
    and scrolling kept controls and the current queue row reachable.
- [ ] VoiceOver: transport buttons, Shuffle and Repeat state, seek position,
      queue rows and the current row
  - **BLOCKED** Spoken announcements and focus order require a VoiceOver
    session. The accessibility trees exposed all five control names, Shuffle
    selection, Repeat mode, elapsed and total time, and named queue rows. The
    selected row followed playback. On both simulators, audits for traits,
    descriptions and hit regions reported no issues on the dark player and
    queue.
- [ ] Long album, artist and track titles in the player, queue rows, shelf
      and artist rows
  - **FAIL** Long shelf credits used ellipses and the iPhone artist list
    wrapped the name. The player wrapped both fields. With long credits in
    phone landscape, the controls fell below the viewport. Queue rows
    truncated both fields while preserving the full accessible name. In the
    Mac queue, even short names disappeared at 800 pt of content width.
- [ ] Empty library and an empty queue
  - **FAIL** An empty catalog hid the player. The Mac and iPhone indicated
    that the library was empty. Albums displayed アルバムはありません on both
    simulators. The iPad opened Recently Added with just the heading. The
    detail in `PhoneRoot.recentAlbums` renders the grid directly, skipping
    the empty message in `catalog`. The isolated empty player showed
    曲を選んでください.
- [ ] Artwork radii: 4 points in album details and the Mac grid, 6 in queue
      rows, 7 in list rows and the iPhone mini-player, 10 in iPhone album
      tiles, 12 on the shelf, 14 in the full players, circular in artist rows
  - **FAIL** The checklist conflicts with itself. This line asks for 4 pt on
    the Mac grid. The Album grid and Play check, DESIGN.md and Elyx specify
    10 pt, which the Mac grid uses. The 4 pt value remains correct for album
    details. Other shapes matched `ArtworkRadius` and the visible screens,
    including circular artist covers. This is a documentation discrepancy.

## Physical device

- [ ] Audible playback, pause, resume, track changes and seeking
  - **BLOCKED** Requires a physical device with this build, a listener and an
    audio output.
- [ ] Background audio and lock-screen controls
  - **BLOCKED** The iOS Release build declares `audio` in
    `UIBackgroundModes`. Checking playback and lock-screen controls requires
    a physical device that can be backgrounded and locked.
- [ ] Rotation during playback
  - **BLOCKED** The iOS Release build declares both landscape orientations on
    iPhone and iPad. Playback continued on the simulators. This check
    requires rotating a physical device during playback.

## Not covered yet

- iPhone Duo needs an iOS 27.1 or later Simulator runtime. Until then, a
  landscape iPhone stands in for the wide layout. See the handoff note for the
  `ArrangementView` and `ReservedRegion` decision.
- Known differences from the designs are listed in the
  [handoff note](../ui-renewal-apple-handoff.md#known-differences-from-the-designs).
  They are not failures for these checks.
