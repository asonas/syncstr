package `as`.ason.syncstr

import android.app.Instrumentation
import android.media.MediaPlayer
import android.os.Bundle
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Exercise a disposable profile, never the listener's saved library. */
class PlaybackCheck : Instrumentation() {
    private lateinit var args: Bundle
    override fun onCreate(arguments: Bundle?) {
        args = requireNotNull(arguments)
        start()
    }

    override fun onStart() {
        val results = Bundle()
        var player: MediaPlayer? = null
        val run = runCatching {
            val store = HostStore(targetContext.filesDir.resolve("check-host-v1"))
            val online = args.getString("phase") == "online"
            val snapshot = if (online) {
                val origin = hostOrigin(requireNotNull(args.getString("origin")))
                val info = store.inspect(origin)
                check(info.library == args.getString("library"))
                store.refresh(Host(origin, info.library))
            } else {
                check(args.getString("phase") == "offline")
                requireNotNull(store.restore())
            }
            val track = snapshot.catalog.all.single { it.objectId == args.getString("track") }
            if (online) store.save(snapshot.host, track)
            check(track.pin in store.saved(snapshot.host))
            val file = requireNotNull(store.local(snapshot.host, track))
            val ready = CountDownLatch(1)
            runOnMainSync {
                val mp = MediaPlayer()
                player = mp
                file.inputStream().use { mp.setDataSource(it.fd) }
                mp.setVolume(0f, 0f)
                mp.setOnPreparedListener { it.start(); ready.countDown() }
                mp.setOnErrorListener { _, _, _ -> ready.countDown(); true }
                mp.prepareAsync()
            }
            check(ready.await(10, TimeUnit.SECONDS)) { "Playback prepare timed out" }
            Thread.sleep(1000)
            var advanced = false
            runOnMainSync { advanced = player!!.isPlaying && player!!.currentPosition > 0 }
            check(advanced) { "Playback did not advance" }
        }
        runOnMainSync { player?.release() }
        if (run.isSuccess) results.putString("result", "Verified saved audio and advancing muted playback")
        else results.putString("error", run.exceptionOrNull()?.javaClass?.simpleName)
        finish(if (run.isSuccess) -1 else 0, results)
    }
}
