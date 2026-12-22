# syncstr for iPhone and iPad

A SwiftUI player for a host library, targeting iOS 27 or later. Both Apple targets share the catalog, host API client, playback, and offline-save code in `apps/macos/`.

Debug builds open [Bandcamp Discover](../../docs/validation/bandcamp.md) from Library on iPhone and the sidebar on iPad. The player keeps the queue during previews. A local wishlist stores release links on this device.

## Library entry and offline saves

Each window remembers the open library page, including the path to an album, artist or playlist. Use Back to retrace that path after a relaunch. A new library opens on Recently Added on iPad and the Library page with recent additions on iPhone.

Choose **ホストに接続** then **サンプルライブラリを試す** to preview the public, read-only sample library. Confirm the displayed name to browse, play, and save music. Settings provides support and privacy links.

Choose **Connect to host**, enter its address or scan its address QR code, and confirm the library. The app reads the host's `/api/v1`. After disconnecting, you can still browse the last host catalog and play saved audio.

Save tracks or albums near playback controls. Requests and completed results survive restart. The app shows connection waiting, Wi-Fi waiting, progress, partial results, retry, and cancellation. Automatic resumption runs while the app is active and follows the cellular policy. Cancellation keeps successful tracks; album additions require another explicit Save. Save removal frees managed audio and its cache copy, keeps the host library entry, and confirms playback interruption. Earlier versions could import local files; the first launch after updating removes that catalog and any imported audio that no host entry or saved track shares. Installs that still kept only the older `catalog.json` keep their imported audio files. **Delete all saved music** in Settings removes them along with saved music; it is available once at least one track is saved.

Settings groups Library, Saved Music, Playback Cache, Appearance, and Playback Diagnostics with the version. Saved Music includes the cellular preference for automatic transfers and deleting all saved music; Playback Cache sets the limit and clears the cache. See [Settings](../../DESIGN.md#settings).

## Player behavior

On iPad, a native split view keeps library categories available in a sidebar and
collapses to one-column navigation in narrow windows. Album grids adapt to the
available width, with one column at accessibility text sizes. Details place
artwork beside metadata in wide layouts and above it in compact layouts.

The album browser provides title/artist sorting and ascending/descending order.
A tap opens details, and returning centers the opened album. The host catalog is
read-only: hidden albums come from the host and are listed, not edited.

Playback failures offer **Copy Diagnostics** in the player; Settings also lists
recent attempts, each with its own copy action. JSONL exports preserve retry ancestry and redaction. Logs retain
up to 20 attempts and 5 MB on the device. A loading player keeps its Play control
disabled while reporting preparation progress.

Tap a track to start a queue from its displayed list, or Album Play to start that album from the beginning. Browsing and search do not change the active queue. The mini-player appears after a track is selected; tap its metadata to open the full-player sheet and inspect or select from the queue. Playback controls are independent of that navigation.

Previous restarts the track at three seconds or later, otherwise moves back. Paused navigation stays paused and does not acquire audio until Play. Queue completion retains the last track. Track, position, queue order, shuffle, and repeat restore paused after relaunch. Interruptions and unexpected output disconnections pause without automatic resumption.

Unsaved audio is acquired and verified before playback. Preparation has a cancellation action; failures require manual retry. The playback cache is separate from explicit offline saves, has a configurable 10 GB default limit, and never evicts original or explicitly saved audio. Background playback and remote controls follow the same transport rules; physical interruption, output-route, and cellular behavior require device verification.

## Build and run

Use Xcode and an iOS Simulator. [project.yml](project.yml) is the XcodeGen source of truth.

```sh
mise exec -- xcodegen generate --spec apps/ios/project.yml
open apps/ios/Syncstr.xcodeproj
```

Choose the `Syncstr` scheme and an iPhone Simulator, then run. Open the address of a reachable host and confirm the library.

For a physical device, set the signing team and bundle ID in `project.yml` to match your Apple Developer registration, regenerate the project, and select the connected iPhone. Keep credentials and signing private keys outside the repository.

## TestFlight and Xcode Cloud

Track `project.yml` and [Package.resolved](Syncstr.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). The Mac app and its tests use ZIPFoundation. The iOS targets share the project and its package lock. Other generated project files, workspace files, and shared schemes are excluded. [ci_post_clone.sh](ci_scripts/ci_post_clone.sh) installs XcodeGen if needed and generates the project after cloning. The Xcode Cloud connection manifest remains tracked.

Xcode Cloud disables automatic package resolution. After changing package dependencies, resolve them locally and commit the updated `Package.resolved`. Before pushing, regenerate the project and verify resolution with an empty package checkout directory:

```sh
mise exec -- xcodegen generate --spec apps/ios/project.yml
package_checkouts=$(mktemp -d)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -resolvePackageDependencies -project apps/ios/Syncstr.xcodeproj \
  -scheme SyncstrMac -disableAutomaticPackageResolution \
  -onlyUsePackageVersionsFromResolvedFile \
  -clonedSourcePackagesDirPath "$package_checkouts"
```

Connect the repository through Xcode's Integrate → Create Workflow. Configure:

- Source: this repository's `main` branch
- Project: `apps/ios/Syncstr.xcodeproj`
- Scheme: `Syncstr`
- Start condition: changes to `main`
- Action: iOS Archive with **TestFlight and App Store** deployment preparation for a release candidate
- Post-action: distribute to your internal test group

The workflow's project path remains `apps/ios/Syncstr.xcodeproj`, even though it is generated after cloning. Do not use the directory or `project.yml` as that setting.

The same YAML defines the `SyncstrMac` scheme. See the [macOS distribution guide](../macos/README.md#testflight-and-xcode-cloud). Check Cloud build completion and TestFlight delivery in App Store Connect separately from local build success.

## Implemented behavior

- The library combines artist, album, and track navigation with an adaptive album grid. Album details place artwork and metadata above or beside Play and the ordered track list. Accessibility text sizes use a single album column.
- The library landing page and **Recently Added** show albums in shared addition order. A newly added member track moves its album forward; metadata edits, downloads, and restores preserve the original track addition time. Undated legacy albums follow dated additions in stable album-ID order.
- Album Shuffle starts a shuffled album queue; Play starts the album in disc/track order. Artist names with a catalog destination open artist albums, centered on the originating album.
- Search covers tracks, albums, and artists.
- Selecting a track plays the originating list in order. The native glass mini-player opens Now Playing as a sheet, with pause/resume, previous/next, seeking, and a track save menu.
- Track save actions use a fixed-width menu: dots for unsaved tracks, progress for pending saves, a check for saved tracks, and an alert for failure. The menu exposes waiting reasons, retry, removal, and explicitly named album-wide cancellation. Tap the title to play. Playback preparation has a separate spinner next to the title.
- On iPhone, downward scrolling minimizes the native tab bar and moves the mini-player into the bottom row. Upward scrolling restores it. iPad retains its floating player.
- Playback uses verified received files. The catalog and audio survive restarts without a network. Disconnecting retains saved audio files.
- Lock-screen and Control Center integration expose artwork, track information, playback position, pause/resume, previous/next, and seeking. Artwork loads asynchronously and is cleared when the selected track has no artwork.
- Playback activates the audio session's playback category. Background audio is declared; screen locking, audio-route changes, and interruptions require physical-device verification.

Host playlists support browsing, playback, and offline saves.

## Assets

The app icon is exported from the [selected design](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=12-2). The [1024px iOS frame](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=15-2) extends its background to the edges; the OS applies rounded corners.

App-owned navigation and playback icons use original SVGs from [Regen Icons](https://github.com/kazdenc/regen-icons), pinned to revision `64c0e165c3ce6d5c9d7329acf5762306f86d6b1d`. Download-state icons use its `cloud-download` and `circle-check`. Its MIT license is preserved in [Licenses/RegenIcons.txt](Licenses/RegenIcons.txt) and bundled with the app. System navigation chrome remains native. See [DESIGN.md](../../DESIGN.md) for layout and typography rules.

## Verification

The [Verification workflow](../../.github/workflows/verification.yml) runs on pull
requests and pushes to main. It runs macOS tests and the focused headless
regression tests and Clippy. Simulator tests run only when started manually in the
[Weekly Simulator workflow](../../.github/workflows/weekly-simulator.yml): select
**Actions > Weekly Simulator > Run workflow**, or use
`gh workflow run weekly-simulator.yml`. The weekly schedule was removed on
2026-12-22 because booted Simulators overload the hosted runner image
([actions/runner-images#15553](https://github.com/actions/runner-images/issues/15553)).
Check that issue before starting a run.
Unit and isolated responsiveness tests run on iPhone only; UI tests run on both
iPhone and iPad. The former `run-simulator` PR label no longer starts tests.
Persistent failures create a `needs-triage` issue in the Syncstr Linear project;
subsequent failures comment on the existing open weekly failure issue. Each report
links the run and lists devices and failing tests. The workflow summary also lists
flaky tests that pass on retry. It uses GitHub's
[Xcode 27 image](https://github.blog/changelog/2026-10-15-xcode-27-runner-image-generally-available/).
Xcode Cloud remains the distribution workflow; its Archive action does not
replace these regression tests.

For the same Simulator verification locally, install XcodeGen and the iOS 27.0
runtime, select Xcode, then run from the repository root:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  python3 apps/ios/scripts/verify_simulator.py --device iphone
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  python3 apps/ios/scripts/verify_simulator.py --device ipad
```

Each run creates its own Simulator, reboots it after initial data migration,
and deletes it on success or failure. Before each test phase,
the runner checks readiness and boots the same owned device again if Xcode left
it shut down. Boot-status and readiness checks allow 420 seconds. Boot/restart
preparation failures are classified as Simulator infrastructure
failures; after cleanup, verification retries once with a fresh device. Actual
test failures rerun once with `-retry-tests-on-failure -test-iterations 2`, with
both test iterations in the same result bundle. Preparation attempts keep separate logs, timings, and
`result.json` files, including the failed stage and whether a retry is scheduled.
If XCTest exits unexpectedly and skips a failed test's second iteration, the
runner reruns only failed tests with fewer than two recorded attempts, once,
on the same Simulator. The fallback has its own result bundle and retry metadata.
Passing fallback tests appear as flaky; a repeated crash, failure, skipped test,
or another test that already exhausted its retry still fails the run.
Cleanup has a 60-second timeout per command. UI execution and its crash fallback
each allow 1800 seconds; unit, responsiveness, and other commands retain their
1200-second limits, and boot-status and readiness checks allow 420 seconds. Completed UI phases
in weekly runs 42438084095 and 42454766252 took 901.740–1126.470 seconds;
run 42434464322 hit the old 1200-second UI limit without a readable result.
The 1800-second limit gives the largest completed phase about 60% headroom.
Since 2026-11-20 a first boot on hosted runners took 160–201 seconds, and weekly
run 46323253338 hit the old 180-second boot-status limit on both attempts before
any test ran. The 420-second limit is about twice the longest wait observed.

The CI job allows 100 minutes. Across those three weekly runs, the largest
measured non-UI job duration was 1480.530 seconds (iPhone run 42454766252:
2607 seconds total minus 1126.470 seconds UI). Subtract both UI and UI fallback
execution when computing this baseline. The budget is 1480.530 + 1800 + 1800 +
900 seconds of headroom = 5980.530 seconds (99.676 minutes), rounded up to
100 minutes. Per-command limits detect hangs; the outer job limit covers this
measured recovery budget rather than the sum of every command ceiling firing
at once. Non-UI timings include setup, cleanup, and artifact handling; fresh-device
recovery remains subject to the outer guard. Existing
Simulators are not reset or reconfigured. Tests run serially in Japanese with the
Japan region; the library experience test fixes portrait orientation. Fresh iPad
devices avoid inherited multitasking window sizes. UI queries use album/control
identifiers or exact fixture titles rather than punctuation in combined labels.
The fictional catalog uses fixed addition dates, keeping its first albums stable
across launches. Album actions wait for hittability before interacting.
The main-actor responsiveness measurement runs in a separate test invocation so
other Swift Testing tasks cannot consume its 200 ms scheduling budget. The
threshold and test remain unchanged on both Apple platforms.

Logs, environment metadata, result status, and `.xcresult` bundles are retained
under `.build/verification/<run>/`. CI uploads them for seven days, including on
failure. Local results remain until explicitly removed. DerivedData is reused
under `.build/SimulatorDerivedData/`. Use `--only-testing
SyncstrUITests/LibraryExperienceTests` to limit UI tests while retaining iPhone unit tests.
The runner's process-boundary tests are:

```sh
python3 -m unittest discover -s apps/ios/scripts/tests -v
```

The `SyncstrUITests` scheme checks album sorting, search and keyboard focus,
appearance, and failure-log copying on iPhone and iPad Simulators. It launches a
Debug-only fictional catalog in a temporary directory via `--ui-fixture`. The
fixture is a host catalog retained after disconnecting, so the app shows it
without a connection. Ordinary launches never select this fixture. TestFlight and
Release builds do not include the fixture.

For interactive debugging, select `Syncstr` for unit tests or `SyncstrUITests`
for UI tests in Xcode. Use the runner above for the same isolation and result
collection as CI.

Audio fixtures cover offline restoration of a disconnected host catalog, saved-audio availability, AVPlayer playback, and Now Playing updates. Tests use temporary storage and do not use production credentials.

Manually verify connecting by host address, album browsing, your own sample tracks, audible playback, seeking, and offline startup after restart. Record Simulator results separately from physical-device playback.

Through TestFlight, verify album saves from the host, saved-state indicators, playback after locking the screen, and lock-screen controls. After loading the library, disconnect the network and verify playback of saved tracks.
