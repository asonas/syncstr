# UI renewal checks: macOS, iPhone and iPad

These checks cover the Apple part of the Elyx UI renewal described
in the [handoff note](../ui-renewal-apple-handoff.md). Builds and the macOS unit
tests have passed. Everything below still needs a person or a Simulator to look
at the screen. Record each result as PASS, FAIL with what was seen, or BLOCKED
with the missing prerequisite. A passing build is not a pass here.

The rules in [DESIGN.md](../../DESIGN.md) and the
[Elyx screen index](../../design/screens/README.md) are the expected results.
Report a difference from the design before changing the design or the code.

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

- [ ] With the content at least 800 points wide, a 400-point column holds the
      cover, title, artist and album, seeking, transport and volume, and the
      queue sits beside it.
- [ ] Narrowing the window below 800 points stacks the deck above the queue,
      with the cover at most 240 points. Widening restores the two columns.
- [ ] The floating player is hidden while Now Playing is open and comes back
      after leaving it.
- [ ] The transport row shows Shuffle, Previous, Play/Pause, Next and Repeat.
      Play/Pause is a blue circle. Shuffle and Repeat use the accent color when
      active. Repeat cycles off, all and one, and marks one.
- [ ] Seeking shows the elapsed time on the left and the remaining time with a
      minus sign on the right. Dragging moves playback.
- [ ] The queue heading shows only the track count. Rows show the cover, the
      title above the artist, and the duration. The current row is highlighted.
- [ ] Clicking a queue row plays that track.
- [ ] A short window keeps the transport reachable by scrolling the deck.
- [ ] A loading track shows progress. A failed track shows the reason, Retry
      and the diagnostic copy button.

### Artist browser

- [ ] Artist rows are 52 points tall with the first album's cover in a
      36-point circle and the name in semibold. An artist with no cover shows
      the placeholder.
- [ ] Each album shows a 184-point cover beside its title, track count and
      Shuffle, Play and Save, with the tracks below. In a narrow detail pane
      the cover stacks above the title.
- [ ] Save appears only when the artist's songs are the whole album, and its
      state matches the album detail page.
- [ ] Shuffle and Play start the artist's songs from that album.

### Album grid and Play

- [ ] Albums and Recently Added show covers with a 10-point radius, a
      15-point bold title and a 13-point artist. At the design's window width
      the grid has four 200-point columns.
- [ ] Play in album, playlist and artist details is a 112-by-36-point
      capsule. While the album plays it reads 一時停止 and fits the capsule.

### Settings

- [ ] The Library tab shows the host in a row with a blue 48-point tile, the
      name in bold and the address below.
- [ ] The track count reads, for example, 1,248曲.
- [ ] **ホストを変更…** and **接続を解除…** share one row. Disconnect still asks
      for confirmation.

### Other Mac screens

These screens were not changed. Compare each with its Elyx design and list the
visual differences before adjusting them.

- [ ] Settings: General, Storage and Advanced
- [ ] Onboarding and connection

## iPhone

### Fixes made on 2026-12-20

- [ ] Landscape full player: the transport row is visible without scrolling.
      The cover shrinks to fit and is never narrower than 96 points. Note
      whether the volume slider needs scrolling.
- [ ] Artist list: the title is large and collapses to inline on scroll.

### Full player

- [ ] Portrait: cover, title and artist, the track menu, seeking, the
      five-button transport, volume, then the queue below.
- [ ] A window at least 700 points wide and wider than tall shows the queue
      beside the controls. Rotating back returns to one column with the same
      track, queue and position.
- [ ] Rotate while dragging the seek slider. Note whether the drag ends early;
      the slider is recreated when the layout changes.
- [ ] Play, pause, Previous, Next, shuffle and the repeat cycle work in both
      layouts.

### Library

- [ ] Welcome page appears only with no connected or cached library. Both
      buttons enter the inspect-then-confirm connection flow.
- [ ] Library landing keeps its category links above Recently Added. The newest
      month is a horizontal shelf of large covers.
- [ ] Earlier months appear as rows. Needs a library with more than one month.
- [ ] Accessibility text sizes replace the shelf with the month grid.
- [ ] Artist rows show a circular cover and the album count.
- [ ] Album tiles and album detail match their designs.
- [ ] Settings matches its design: the host row with a blue tile, the
      track count with 曲, **ホストを変更** and **接続を解除**.

### List beside the album

In a window at least 700 points wide, the list stays beside the album opened
from it. `PhoneRoot.listPath` hides the trailing album from the list's path
while the pane shows it, so check each of these:

- [ ] Selecting another album replaces the pane and keeps the list in place.
- [ ] Back from the pane returns to the expected page.
- [ ] The artist link in the pane opens the artist, and Back returns.
- [ ] Rotating to portrait shows the same album with its Back target, and
      rotating back restores the pane.
- [ ] After quitting and relaunching, the same page and album are restored.
- [ ] Returning to the album grid scrolls back to the opened album.

### UI tests

These reach the changed player and the unconnected state. No CI workflow runs
them; use the [Simulator runner](../../apps/ios/README.md#verification).

- [ ] `LibraryExperienceTests`
- [ ] `LibraryFlowTests`
- [ ] `AppearanceFlowTests`
- [ ] `StorePreviewTests`
- [ ] The iOS unit tests, `Syncstr` scheme

## iPad

- [ ] The category sidebar remains.
- [ ] The full player uses the side-by-side layout in landscape and full
      screen, and one column in narrow Split View or Slide Over.
- [ ] Resizing the window between the two player layouts keeps the track,
      queue and position.
- [ ] Album detail and Recently Added match their wide designs.

## Both platforms

- [ ] Light and dark appearance
- [ ] Dynamic Type, including accessibility sizes on iPhone and iPad
- [ ] VoiceOver: transport buttons, Shuffle and Repeat state, seek position,
      queue rows and the current row
- [ ] Long album, artist and track titles in the player, queue rows, shelf
      and artist rows
- [ ] Empty library and an empty queue
- [ ] Artwork radii: 4 points in album details and the Mac grid, 6 in queue
      rows, 7 in list rows and the iPhone mini-player, 10 in iPhone album
      tiles, 12 on the shelf, 14 in the full players, circular in artist rows

## Physical device

- [ ] Audible playback, pause, resume, track changes and seeking
- [ ] Background audio and lock-screen controls
- [ ] Rotation during playback

## Not covered yet

- iPhone Duo needs an iOS 27.1 or later Simulator runtime. Until then, a
  landscape iPhone stands in for the wide layout. See the handoff note for the
  `ArrangementView` and `ReservedRegion` decision.
- Known differences from the designs are listed in the
  [handoff note](../ui-renewal-apple-handoff.md#known-differences-from-the-designs).
  They are not failures for these checks.
