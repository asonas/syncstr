import XCTest

final class ArtworkPickerTests: XCTestCase {
    func testArtworkPluginAvailability() {
#if DEBUG
        XCTAssertTrue(ArtworkSearchPlugins.available() is MusicBrainzArtworkSearch)
#else
        XCTAssertNil(ArtworkSearchPlugins.available())
#endif
    }

#if DEBUG
    func testSearchTextIsNotReadAsLuceneOperators() {
        XCTAssertEqual(MusicBrainzArtworkSearch.query("Splatoon ORIGINAL SOUNDTRACK -Splatune-"),
                       #"Splatoon ORIGINAL SOUNDTRACK \-Splatune\-"#)
        XCTAssertEqual(MusicBrainzArtworkSearch.query(#"A/B: "C" (D)"#), #"A\/B\: \"C\" \(D\)"#)
    }

    func testReleasesShowWhatTellsAnOfficialCDFromLookalikes() throws {
        let json = #"""
        {"releases":[
          {"id":"28a319e4-4edb-4d5d-9e80-db796d96f2d7","title":"Splatune","status":"Official","date":"2015-10-21",
           "country":"JP","track-count":61,"artist-credit":[{"name":"A","joinphrase":" & "},{"name":"B"}],
           "label-info":[{"catalog-number":"ABCD-0001","label":{"name":"Label"}},{"catalog-number":"ABCD-0002","label":null}]},
          {"id":"b8beb852-d5e2-4b35-a8e4-2c2660f66d18","title":"Splatune","status":"Pseudo-Release",
           "disambiguation":"translation","track-count":61}
        ]}
        """#
        let releases = try MusicBrainzArtworkSearch.releases(Data(json.utf8))
        XCTAssertEqual(releases.map(\.title), ["Splatune", "Splatune (translation)"])
        XCTAssertEqual(releases[0].artist, "A & B")
        XCTAssertEqual(releases[0].details, "Official · 2015-10-21 · JP · Label ABCD-0001, ABCD-0002 · 61 tracks")
        XCTAssertEqual(releases[1].details, "Pseudo-Release · 61 tracks")
        XCTAssertEqual(releases[0].thumbnail.absoluteString,
                       "https://coverartarchive.org/release/28a319e4-4edb-4d5d-9e80-db796d96f2d7/front-250")
    }
#endif
}
