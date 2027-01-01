package `as`.ason.syncstr

import android.content.ComponentName
import android.content.Intent
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.TextView
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "en-w390dp-h844dp-night")
class LibraryUiTest {
    private val playback = Robolectric.buildService(PlaybackService::class.java)

    @Before fun bindPlayer() {
        val app = RuntimeEnvironment.getApplication()
        val service = playback.create().get()
        shadowOf(app).setComponentNameAndServiceForBindService(
            ComponentName(app, PlaybackService::class.java), service.onBind(Intent()))
    }

    @After fun releasePlayer() { playback.destroy() }

    private fun children(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { children(view.getChildAt(it)) }
        else emptyList()

    private fun string(id: Int) = RuntimeEnvironment.getApplication().getString(id)

    private fun settle() {
        catalogWorker.submit {}.get(5, TimeUnit.SECONDS)
        shadowOf(Looper.getMainLooper()).idleFor(100, TimeUnit.MILLISECONDS)
    }

    @Test fun invalidAddressKeepsSetupVisible() {
        Robolectric.buildActivity(MainActivity::class.java).setup().use { controller ->
            settle()
            val decor = controller.get().window.decorView
            val views = children(decor)
            views.filterIsInstance<EditText>().single().setText("http://music.example.test")
            assertTrue(views.filterIsInstance<TextView>().single { it.text.toString() == string(R.string.connect) }.performClick())
            assertTrue(children(decor).filterIsInstance<TextView>().any { it.text == controller.get().getString(R.string.bad_address) })
        }
    }

    private fun saveLibrary() {
        val app = RuntimeEnvironment.getApplication()
        val root = app.filesDir.resolve("host-v1").apply { mkdirs() }
        val store = HostStore(root)
        val hash = "a".repeat(64)
        root.resolve("active.json").writeText("""{"origin":"https://127.0.0.1:1","library":"test"}""")
        store.directory("test").resolve("catalog.json").writeText("""{
          "id":"test", "name":"Test", "marker":"one",
          "entries":[{"track":{"id":"song","title":"North","artist":"Echo","album":"Blue","albumId":"blue","duration":221,"size":3,"suffix":"mp3"},"sha256":"$hash"}],
          "organization":{"albums":[],"aliases":{},"tracks":[],"choices":[]},
          "playlists":[{"id":"empty","name":"Nothing yet","kind":"playlist","items":[]}],"conflictedPlaylists":[]
        }""")
        val local = requireNotNull(store.restore())
        store.remember(local.host, PlayQueue(local.catalog.songs, 0, position = 62000))
    }

    @Test @Config(qualifiers = "en-w844dp-h390dp-land-night") fun landscapePlayerShowsControlsWithoutScrolling() {
        saveLibrary()
        Robolectric.buildActivity(MainActivity::class.java).setup().use { controller ->
            settle()
            val decor = controller.get().window.decorView
            var view: View = children(decor).filterIsInstance<TextView>().first { it.text.toString() == "North" }
            while (!view.isClickable) view = view.parent as View
            check(view.performClick())
            settle()
            for (label in listOf(R.string.previous, R.string.play, R.string.next)) {
                val button = children(decor).first { it.contentDescription == string(label) }
                val visible = android.graphics.Rect()
                assertTrue(button.getGlobalVisibleRect(visible))
                assertEquals(button.height, visible.height())
            }
        }
    }

    @Test fun offlineLibraryOpensAlbumAndSearch() {
        saveLibrary()
        Robolectric.buildActivity(MainActivity::class.java).setup().use { controller ->
            settle()
            val decor = controller.get().window.decorView
            fun find(text: String) = children(decor).filterIsInstance<TextView>().first { it.text.toString() == text }
            fun click(label: String) {
                var view: View = find(label)
                while (!view.isClickable) view = view.parent as View
                check(view.performClick())
                settle()
            }
            click("North")
            assertTrue(find("1:02 / 3:41").isShown)
            assertFalse(playback.get().active)
            click(string(R.string.library))
            click(string(R.string.playlists))
            click("Nothing yet")
            assertTrue(find(string(R.string.empty)).isShown)
            click(string(R.string.library))
            click(string(R.string.albums))
            click("Blue")
            assertTrue(find(string(R.string.play)).isShown)
            click(string(R.string.search))
            children(decor).filterIsInstance<EditText>().single().setText("No match")
            settle()
            assertTrue(find(string(R.string.no_results)).isShown)
        }
    }
}
