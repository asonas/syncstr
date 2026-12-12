package `as`.ason.syncstr

import org.junit.Assert.*
import org.junit.Test

class HostCatalogTest {
    @Test fun connectionsUseOnlyHttpsOrigins() {
        assertEquals("https://music.example.test", hostOrigin(" HTTPS://Music.Example.Test:443/ "))
        listOf("http://music", "https://user@music", "https://music/path", "https://music?key=x",
            "https://music#anchor", "https://music:0", "https://music:").forEach {
            assertTrue(it, runCatching { hostOrigin(it) }.isFailure)
        }
    }

    @Test fun hiddenMembershipAndExactPlaylistVersionsSurviveAliases() {
        val hash = "a".repeat(64)
        val cover = "b".repeat(64)
        val catalog = Catalog.read("""{
          "id":"test", "name":"Test", "marker":"one",
          "entries":[{"track":{"id":"raw","title":"Song","size":3,"suffix":"mp3"},"sha256":"$hash"},
            {"track":{"id":"other","title":"Another","size":3,"suffix":"mp3"},"sha256":"$hash"}],
          "organization":{"albums":[{"id":"joined","title":"Hidden"}],"aliases":{"first":"joined"},
            "trackAliases":{"raw":"canonical","former":"canonical"},
            "tracks":[{"id":"canonical","importedAlbumID":"first"}],
            "choices":[{"id":"hide","kind":"visibility","subject":"joined","value":"true","parents":[]}],
            "artwork":{"candidates":[{"id":"art","source":"embedded","track":"former","asset":"$cover","context":"album","parents":[]}]}},
          "playlists":[{"id":"p","name":"List","kind":"manual","items":[
            {"id":"1","trackId":"former","sha256":"$hash","title":"Song"},
            {"id":"2","trackId":"canonical","sha256":"$hash","title":"Song"},
            {"id":"3","trackId":"other","sha256":"$cover","title":"Stale"},
            {"id":"4","title":"Unlinked"}]}],"conflictedPlaylists":[]
        }""".reader())
        assertEquals("other", catalog.songs.single().objectId)
        assertEquals("Hidden", catalog.hidden.single().title)
        val items = catalog.playlists.single().items
        assertEquals("raw", items.first().objectId)
        assertEquals(cover, items.first().cover)
        assertEquals(listOf(hash, hash, null, null), items.map { it.audio?.hash })
        assertNotEquals(items[0].occurrence, items[1].occurrence)
        assertNotEquals(catalog.songs.single().pin, items[0].pin)
    }
}
