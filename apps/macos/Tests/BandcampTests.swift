#if DEBUG
import AVFoundation
import Foundation
import Testing
import WebKit
#if os(iOS)
@testable import Syncstr
#endif

struct BandcampTests {
    @Test(.serialized, arguments: [false, true])
    @MainActor func webKitPreviewPausesLibraryOnlyAfterPlaybackAndStopsWhenLeaving(detached: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalMusicStore(root: root)
        var players: [AVPlayer] = []
        let library = Library(makePlayer: { url in
            let player = AVPlayer(url: url)
            player.isMuted = true
            players.append(player)
            return player
        }, localStore: store, pathMonitor: nil)
        defer { library.closeLibrary() }
#if os(iOS)
        let playback = PhonePlayback(library: library)
        defer { withExtendedLifetime(playback) {} }
#endif
        try store.prepare()
        // PCM silence, mono, 8 kHz, 16-bit, eight seconds.
        let header: [UInt8] = [82,73,70,70,36,244,1,0,87,65,86,69,102,109,116,32,
                              16,0,0,0,1,0,1,0,64,31,0,0,128,62,0,0,2,0,16,0,100,97,116,97,0,244,1,0]
        let wav = Data(header) + Data(repeating: 0, count: 128_000)
        let track = Track(id: "one", title: "One", artist: "Fixture", duration: 8, suffix: "wav", size: UInt64(wav.count))
        let entry = LocalEntry(track: track, sha256: LocalMusicStore.digest(wav), artwork: nil)
        try showHostCatalog(LocalCatalog(id: "preview", name: "Music", entries: [entry]), in: library)
        try wav.write(to: store.fileURL(entry))
        try store.database().saveAudioPin(entry)
        library.startAlbum([track])
        for _ in 0..<240 where !library.playing || library.position == 0 { try await Task.sleep(for: .milliseconds(25)) }
        let player = try #require(players.first)
        try #require(library.playing && library.position > 0)
        let browser = BandcampBrowser()
        browser.attach(to: library)
        // Only this test view may load the synthetic, offline document.
        let view = browser.webView
        view.navigationDelegate = nil
        let watcher = Task { await browser.watchPlayback() }
        defer { watcher.cancel(); browser.detach() }
        let url = "data:audio/wav;base64,\(wav.base64EncodedString())"
        let page = detached
            ? "<script>window.preview = new Audio('\(url)'); preview.loop = true</script>"
            : "<audio loop src='\(url)'></audio><script>window.preview = document.querySelector('audio')</script>"
        view.loadHTMLString(page, baseURL: nil)
        for _ in 0..<200 where view.isLoading { try await Task.sleep(for: .milliseconds(25)) }
        // Check the loaded page explicitly, even if the background poll has not run yet.
        let startedBeforePlay = await browser.isPreviewPlaying()
        #expect(!startedBeforePlay)
        let libraryStillPlaying = library.playing
        #expect(libraryStillPlaying)
        try await view.evaluateJavaScript("void preview.play()")
        for _ in 0..<200 where library.playing { try await Task.sleep(for: .milliseconds(25)) }
        #expect(await browser.isPreviewPlaying())
        let position = player.currentTime().seconds
        #expect(library.canResumeAfterPreview && player.rate == 0 && library.queue == [track])
        // A late end callback cannot advance the queue after a preview took over.
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await Task.sleep(for: .milliseconds(75))
        #expect(library.canResumeAfterPreview && library.position < 8)
#if os(iOS)
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        ])
#else
        library.pauseForAudioInterruption()
#endif
        for _ in 0..<100 {
            if await view.requestMediaPlaybackState() != .playing { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await view.requestMediaPlaybackState() != .playing)
        #expect(library.canResumeAfterPreview && player.rate == 0)
        try await view.evaluateJavaScript("void preview.play()")
        for _ in 0..<100 {
            if await view.requestMediaPlaybackState() == .playing { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await view.requestMediaPlaybackState() == .playing)
        library.resumePlayback()
        for _ in 0..<200 where !library.playing { try await Task.sleep(for: .milliseconds(25)) }
        #expect(await view.requestMediaPlaybackState() != .playing)
        #expect(library.playing && players.count == 1 && player.currentTime().seconds >= position)
        #expect(library.queue == [track] && !library.canResumeAfterPreview)
        library.pause()
        try await view.evaluateJavaScript("void preview.play()")
        for _ in 0..<100 {
            if await view.requestMediaPlaybackState() == .playing { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await view.requestMediaPlaybackState() == .playing)
        browser.detach()
        for _ in 0..<100 {
            if await view.requestMediaPlaybackState() != .playing { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await view.requestMediaPlaybackState() != .playing)
        #expect(library.bandcampBrowser == nil && !library.hasPlaybackIntent && !library.canResumeAfterPreview)
    }

    @Test func onlyPublicBandcampPagesOpenInThePlayer() throws {
        for page in ["https://bandcamp.com/discover/ambient/digital", "https://artist.bandcamp.com/album/blue",
                     "https://artist.bandcamp.com/track/blue", "https://bandcamp.com/search?q=tones"] {
            #expect(BandcampPage.canBrowse(try #require(URL(string: page))))
        }
        for page in ["http://bandcamp.com/discover", "https://notbandcamp.com/discover",
                     "https://bandcamp.com.example.test/discover", "https://bandcamp.com:9000/",
                     "https://name@bandcamp.com/", "file:///album/blue", "https://bandcamp.com/settings",
                     "https://bandcamp.com/api/subsonic", "https://artist.bandcamp.com/checkout"] {
            #expect(!BandcampPage.canBrowse(try #require(URL(string: page))))
        }
        let search = BandcampPage.search("C++ & A# 青")
        #expect(search.absoluteString.contains("C%2B%2B"))
        #expect(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems == [
            URLQueryItem(name: "q", value: "C++ & A# 青")
        ])
    }

    @Test func wishlistKeepsOnlyCanonicalReleaseLinks() throws {
        let page = try #require(URL(string: "https://artist.bandcamp.com/album/blue/?from=discover#top"))
        let canonical = try #require(URL(string: "https://artist.bandcamp.com/album/blue"))
        let other = try #require(URL(string: "https://artist.bandcamp.com/track/blue"))
        let payload = try JSONEncoder().encode([page, canonical, BandcampPage.discover, BandcampPage.fanSettings])
        var wishlist = BandcampWishlist(data: payload)
        #expect(wishlist.links == [canonical])
        wishlist = try BandcampWishlist(data: wishlist.toggling(other))
        #expect(wishlist.links == [other, canonical])
        wishlist = try BandcampWishlist(data: wishlist.toggling(page))
        #expect(wishlist.links == [other])
    }
}
#endif
