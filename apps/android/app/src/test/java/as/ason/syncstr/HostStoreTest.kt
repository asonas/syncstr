package `as`.ason.syncstr

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class HostStoreTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun offlineRestartKeepsAnExactQueueAndIndependentSavesForSharedAudio() {
        val root = temp.newFolder()
        val store = HostStore(root)
        val hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        val host = Host("https://music.example.test", "test")
        root.resolve("active.json").writeText("""{"origin":"https://music.example.test","library":"test"}""")
        val dir = store.directory("test")
        dir.resolve("catalog.json").writeText("""{
          "id":"test", "name":"Test", "marker":"one",
          "entries":[{"track":{"id":"a","title":"One","size":3,"suffix":"mp3"},"sha256":"$hash"},
            {"track":{"id":"b","title":"Two","size":3,"suffix":"mp3"},"sha256":"$hash"}],
          "organization":{"albums":[],"aliases":{},"tracks":[],"choices":[]},
          "playlists":[],"conflictedPlaylists":[]
        }""")
        val audio = dir.resolve("audio").apply { mkdirs() }.resolve(hash)
        audio.writeText("abc")
        val (a, b) = store.restore()!!.catalog.all
        store.save(host, a)
        store.save(host, b)
        store.remove(host, a)
        val queue = PlayQueue(listOf(b, b.copy(occurrence = "again")), 1, Repeat.ALL, 1200)
        store.remember(host, queue)

        val restarted = HostStore(root)
        assertEquals(queue, restarted.resume(restarted.restore()!!))
        assertEquals(setOf(b.pin), restarted.saved(host))
        assertEquals(audio, restarted.local(host, b))
        audio.writeText("bad")
        assertNull(restarted.local(host, b))
        restarted.remove(host, b)
        assertFalse(audio.exists())
    }
}
