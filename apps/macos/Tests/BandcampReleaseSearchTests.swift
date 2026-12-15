#if DEBUG && os(macOS)
import Foundation
import Testing

struct BandcampReleaseSearchTests {
    @Test func filtersUseQuotedValuesAndKeepLibraryTitlesOutOfTheRequest() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2025-03-01T01:00:00Z"))
        var query = BandcampReleaseQuery()
        #expect(query.request(offset: 0, today: date) == nil)
        query.period = .month
        #expect(query.fallback == BandcampPage.discover)
        query.artist = #" A+B "Live" "#
        query.label = "Example / Records"
        query.tag = "ambient"
        let url = try #require(query.request(offset: 50, today: date, timeZone: .gmt))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "musicbrainz.org" && url.absoluteString.contains("%2B"))
        #expect(items.first { $0.name == "offset" }?.value == "50")
        #expect(items.first { $0.name == "query" }?.value ==
            #"status:official AND artistname:"A\+B \"Live\"" AND label:"Example \/ Records" AND tag:"ambient" AND date:[2025-01-31 TO 2025-03-01]"#)
        #expect(query.fallback == BandcampPage.search(#"A+B "Live" Example / Records ambient"#))
    }

    @Test func comparesArtistAndTitleAcrossPagesAndShowsNewestEditionFirst() throws {
        let json = #"""
        {"count":5,"releases":[
          {"id":"00000000-0000-4000-8000-000000000001","title":"BLUE  SKY","artist-credit":[{"name":"Ensemble"}]},
          {"id":"00000000-0000-4000-8000-000000000002","title":"Blue Sky","date":"2018","artist-credit":[{"name":"Solo"}]},
          {"id":"00000000-0000-4000-8000-000000000003","title":"Dawn","date":"2021-01","artist-credit":[{"name":"Ensemble"}]},
          {"id":"00000000-0000-4000-8000-000000000004","title":"Dawn","date":"2022-12-05","artist-credit":[{"name":"Ensemble"}]}
        ]}
        """#
        var results = BandcampReleaseResults()
        let owned = Album(id: "local", title: "Blue Sky", artist: "ｅｎｓｅｍｂｌｅ", tracks: [])
        let page = try JSONDecoder().decode(MusicBrainzArtworkSearch.Document.self, from: Data(json.utf8))
        results.append(page, excluding: [owned])
        #expect(results.releases.map(\.artist) == ["Ensemble", "Solo"])
        #expect(results.releases.map(\.date) == ["2022-12-05", "2018"])
        #expect(results.hasMore && results.offset == 4)
        results.append(.init(count: 5, releases: [page.releases[2]]), excluding: [owned])
        #expect(!results.hasMore && results.offset == 5 && results.releases.count == 2)
    }

    @Test func labelDetailsOmitPlaceholdersAndKeepAvailableCatalogNumbers() throws {
        let json = #"""
        {"id":"00000000-0000-4000-8000-000000000001","title":"Dawn","label-info":[
          {"label":{"name":"[no label]"},"catalog-number":"[none]"},
          {"label":{"name":"[no label]"},"catalog-number":"DAWN-1"},
          {"label":{"name":"Fixture Records"},"catalog-number":"[none]"},
          {"label":{"name":"Example"},"catalog-number":"DAWN-2"}
        ]}
        """#
        let release = try JSONDecoder().decode(MusicBrainzArtworkSearch.Release.self, from: Data(json.utf8))
        #expect(release.labels == ["DAWN-1", "Fixture Records", "Example DAWN-2"])
    }

    @Test func onlyKnownDownloadStoresCanBecomeLinksForTheRequestedEdition() throws {
        let id = "00000000-0000-4000-8000-000000000001"
        let json = #"""
        {"id":"\#(id)","relations":[
          {"type":"purchase for download","url":{"resource":"https://fixture-ensemble.bandcamp.com/album/blue-sky?ref=sample"}},
          {"type":"purchase for download","url":{"resource":"https://fixture-ensemble.bandcamp.com/album/blue-sky"}},
          {"type":"purchase for download","url":{"resource":"https://ototoy.jp/_/default/p/000000"}},
          {"type":"purchase for download","url":{"resource":"https://mora.jp/package/0000/TEST"}},
          {"type":"purchase for download","url":{"resource":"https://music.apple.com/jp/album/000000"}},
          {"type":"streaming","url":{"resource":"https://fixture-ensemble.bandcamp.com/track/other"}},
          {"type":"purchase for download","url":{"resource":"https://music.apple.com.example.test/album/000000"}},
          {"type":"purchase for download","url":{"resource":"https://ototoy.jp/settings"}},
          {"type":"purchase for download","url":{"resource":"http://mora.jp/package/0000/TEST"}}
        ]}
        """#
        let stores = try BandcampStore.stores(in: Data(json.utf8), for: id)
        #expect(stores.map(\.name) == ["Bandcamp", "OTOTOY", "iTunes Store", "mora"])
        #expect(stores.first?.url.absoluteString == "https://fixture-ensemble.bandcamp.com/album/blue-sky")
        #expect(throws: CoverArtError.self) { try BandcampStore.stores(in: Data(json.utf8), for: "another") }
        #expect(BandcampStore.request("../album") == nil)
        #expect(BandcampStore.request(id)?.path == "/ws/2/release/" + id)
    }
}
#endif
