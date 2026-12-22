# Bandcamp in the Apple apps

On Mac, open **Bandcamp** in the sidebar or **Bandcampで音楽を探す** on first launch.
On iPhone, choose **Bandcampで音楽を探す** in Library. On iPad, use the sidebar.
The [Mac](../../apps/macos/README.md#build-and-run) and [iOS](../../apps/ios/README.md#build-and-run)
build guides cover setup. Debug and Release builds, including TestFlight, contain the same Bandcamp features.
The Mac app's sandbox allows writing only to folders the listener selects.

## Discover and preview music

**見つける** opens [Bandcamp Discover](https://bandcamp.com/discover) in WebKit.
Use Bandcamp's controls to filter and play previews. Its cookie choices, availability
and [streaming limits](https://get.bandcamp.help/en/articles/15263360-what-are-streaming-limits-on-bandcamp)
apply. The app does not extract a catalog or audio from the page. Account and checkout
links can open in the browser after confirmation. The browser button opens the current public page.

Opening the page leaves library playback alone. WebKit can report playback while
a page prepares audio. Syncstr also checks the browser's Media Session playback
state before pausing the library. It keeps the track, position and queue. **元の曲を再開**
stops the preview before resuming library playback. Leaving the page stops the
preview and leaves the library paused. A track that was already paused stays paused.
Test the transition with real audio on each device.

Use the bookmark button on an artist's Bandcamp album or track page. **欲しいものリスト**
stores canonical links on the device, with query strings and fragments removed.
It is independent of the Bandcamp account and does not sync to the host.
Artist and album actions send the selected name or names to Bandcamp only when invoked.

## Find releases on Mac

In **リリース検索**, enter an artist, label, tag or date range, then click **検索**.
The artist page also offers **ライブラリにない作品を探す** to fill in the artist.
An explicit search sends those filters to [MusicBrainz](https://musicbrainz.org/doc/MusicBrainz_API/Search/ReleaseSearch).
The app compares artist and title with visible and hidden albums locally. Variations
in credits or titles may affect matching. Each page contains up to 50 releases before filtering.
The results show the newest edition among matches received so far.

**販売先を確認** requests [download links](https://musicbrainz.org/relationships/release-url)
for one release. A Bandcamp link opens in the player. Links to OTOTOY, mora and
the iTunes Store open externally. Registration is incomplete and does not guarantee
availability. Use **Bandcampで探す** for a direct search. If MusicBrainz is busy,
the search form also offers a direct Bandcamp search or Discover.

## Import purchases on Mac

On Mac, choose **購入済みの作品** in the sidebar, or open
**Bandcamp** and select **購入済み**. On first launch, use **Bandcampで音楽を探す**
and select **購入済み**. The connection form is on this tab.

- **ZIP・フォルダから取り込む** takes an album ZIP, an extracted folder or a single
  audio file. This works without an account. It creates a local album without
  associating it with a purchase.
- To browse purchases, open [Fan Settings](https://bandcamp.com/settings?pane=fan)
  using **Fan Settingsをブラウザで開く**. Generate a dedicated Subsonic username
  and password, enter them in Syncstr and choose **接続**. Keep the ordinary
  Bandcamp password out of Syncstr. The app checks the collection before
  saving credentials to this Mac's Keychain. It uses the
  [Bandcamp Subsonic service](https://blog.bandcamp.com/2026/07/16/discover-improvements-and-subsonic-implementation/)
  separately from the web view and the Syncstr host. Choose **取り込む** to
  request the album's audio. The service determines the format.
- To choose a specific format, [download the purchase](https://get.bandcamp.help/en/articles/15263100-where-do-i-download-my-purchase)
  from Bandcamp. Use **この作品のZIP・フォルダを選ぶ** in that album's menu.
  The app checks the song count, album and track titles against the collection.
  Missing tags can fall back to Bandcamp-style filenames. Ambiguous or incomplete
  matches fail before publication. Use the standalone import for files that cannot be matched.

Select the current music folder again to grant write access. Stored folder
bookmarks remain read-only. On first launch, the chosen destination becomes the music folder.
When connected to a host, **Macに保存** only saves files to the selected folder.
It leaves the host library unchanged. The app never uploads audio to the host.

Imports stage files in a hidden directory under the destination. They check playable
audio, archive entry counts and checksums, and reject duplicates in the destination
by file size and SHA-256. They publish one album directory after all checks succeed.
Existing files stay intact. The completion message reports the track count, format,
sample rate and bit depth where available. A scan failure leaves the saved files
in place so the listener can refresh the library.

A linked album carries a hidden `.syncstr-bandcamp.json` record with a hashed
account/album identifier, metadata and file hashes. **取り込み済み** requires
the recorded files to appear in the active music folder's catalog and match their hashes.
Use **更新** to recheck after moving or editing files. **連携を解除** deletes
the local credentials and leaves imported files and bookmarks in place.

## Verification

The [Mac tests](../../apps/macos/Tests/) and [Simulator tests](../../apps/ios/README.md#verification)
use synthetic audio, fictional links and local responses. The shared preview test
runs WebKit and a muted AVPlayer together, covering both an audio element in the
document and a player created with JavaScript. The UI test opens an offline fixture,
saves a release, reopens it and removes it. No account is needed for the automated checks.

Before App Store submission, verify the following with authorized content.

1. On Mac and a physical iPhone, listen for overlap when starting a preview.
   Check resume, a previously paused track, headphone removal and interruptions.
2. Compare a purchased album with an official FLAC download. Check codec,
   bit depth, sample rate, track count, artwork and tags. Confirm file integrity
   after interruption, retry, app restart and account disconnection.
3. Confirm permission for embedded previews and downloads. Review the
   [Bandcamp policy](https://get.bandcamp.help/en/articles/15263124-bandcamp-s-acceptable-use-and-moderation-policy)
   and [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
   for third-party content and storefront-specific purchase links.
