package `as`.ason.syncstr

import android.app.*
import android.content.*
import android.media.*
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.*
import java.util.concurrent.Executors
import java.util.concurrent.Future

internal val catalogWorker = Executors.newSingleThreadExecutor()
internal val audioWorker = Executors.newSingleThreadExecutor()

class PlaybackService : Service() {
    internal inner class Connection : Binder() { val service get() = this@PlaybackService }
    private val main = Handler(Looper.getMainLooper())
    private val store by lazy { HostStore(filesDir.resolve("host-v1")) { CatalogLabels(getString(R.string.unknown_album), getString(R.string.unknown_artist)) } }
    private val manager by lazy { getSystemService(AudioManager::class.java) }
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(attributes).setWillPauseWhenDucked(true)
        .setOnAudioFocusChangeListener { if (it < 0) pause() }.build()
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { pause() }
    }
    private lateinit var session: MediaSession
    private var player: MediaPlayer? = null
    private var prepared = false
    private var task: Future<*>? = null
    private var generation = 0
    private var foreground = false
    internal var host: Host? = null
        private set
    internal var queue: PlayQueue? = null
        private set
    internal var active = false
        private set
    internal var error = false
        private set
    internal val position get() = if (prepared) player!!.currentPosition else queue?.position ?: 0
    internal val duration get() = if (prepared) player!!.duration else queue?.current?.duration ?: 0
    internal var observer: (() -> Unit)? = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("playback", getString(R.string.now_playing), NotificationManager.IMPORTANCE_LOW))
        session = MediaSession(this, "Syncstr")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = play()
            override fun onPause() = pause()
            override fun onStop() = pause()
            override fun onSkipToNext() = step(1)
            override fun onSkipToPrevious() = step(-1)
            override fun onSeekTo(pos: Long) = seek(pos.toInt())
        })
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(noisy, filter, RECEIVER_NOT_EXPORTED)
        else registerReceiver(noisy, filter)
    }

    override fun onBind(intent: Intent): IBinder = Connection()

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            "play" -> play()
            "pause" -> pause()
            "next" -> step(1)
            "previous" -> step(-1)
        }
        if (!active) stopSelf(startId)
        return START_NOT_STICKY
    }

    internal fun attach(source: Host, restored: PlayQueue?) {
        if (host?.library != source.library) {
            pause()
            releasePlayer()
            queue = restored
            error = false
        }
        host = source
        publish()
    }

    internal fun setQueue(next: PlayQueue, autoplay: Boolean = true) {
        releasePlayer()
        queue = next
        active = false
        error = false
        if (autoplay) play() else publish()
    }

    internal fun shuffle() {
        queue = queue?.shuffled()
        publish()
    }

    internal fun cycleRepeat() {
        val current = queue ?: return
        queue = current.copy(repeat = Repeat.entries[(current.repeat.ordinal + 1) % Repeat.entries.size])
        publish()
    }

    internal fun step(direction: Int, completed: Boolean = false) {
        val current = queue ?: return
        val next = current.copy(position = position).step(direction, completed)
        if (next != null) setQueue(next, active)
        else if (completed) {
            pause()
            seek(0)
        }
    }

    internal fun seek(ms: Int) {
        val target = ms.coerceIn(0, duration.coerceAtLeast(0))
        if (prepared) player?.seekTo(target.toLong(), MediaPlayer.SEEK_CLOSEST)
        queue = queue?.copy(position = target)
        publish(target)
    }

    internal fun toggle() { if (active) pause() else play() }

    private fun play() {
        if (active) return
        val source = host ?: return
        val item = queue?.current ?: return
        active = true
        error = false
        if (!foreground) {
            startService(Intent(this, PlaybackService::class.java))
            foreground = true
        }
        publish()
        if (manager.requestAudioFocus(focus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            fail()
            return
        }
        if (prepared) {
            runCatching { player!!.start() }.onFailure { fail() }
            return
        }
        val token = ++generation
        task = audioWorker.submit {
            val result = runCatching {
                val file = store.acquire(source, item)
                store.trim(source, item.audio?.hash)
                file
            }
            main.post {
                if (token != generation) return@post
                runCatching {
                    val file = result.getOrThrow()
                    val mp = MediaPlayer()
                    player = mp
                    mp.setAudioAttributes(attributes)
                    file.inputStream().use { mp.setDataSource(it.fd) }
                    mp.setOnErrorListener { _, _, _ -> if (token == generation) fail(); true }
                    mp.setOnCompletionListener { if (token == generation) step(1, completed = true) }
                    mp.setOnPreparedListener {
                        if (token == generation) {
                            prepared = true
                            val start = queue?.position ?: 0
                            if (start in 1 until duration) mp.seekTo(start.toLong(), MediaPlayer.SEEK_CLOSEST)
                            mp.start()
                            publish()
                        }
                    }
                    mp.prepareAsync()
                }.onFailure { fail() }
            }
        }
    }

    private fun releasePlayer() {
        generation++
        task?.cancel(true)
        task = null
        prepared = false
        player?.release()
        player = null
    }

    private fun pause() {
        if (!active) return
        if (prepared) {
            player?.pause()
            queue = queue?.copy(position = position)
        } else releasePlayer()
        active = false
        manager.abandonAudioFocusRequest(focus)
        publish()
        stopForeground(STOP_FOREGROUND_REMOVE)
        foreground = false
        stopSelf()
    }

    private fun fail() {
        error = true
        releasePlayer()
        pause()
    }

    private fun publish(ms: Int = position) {
        observer?.invoke()
        val source = host ?: return
        session.isActive = queue != null
        val current = queue ?: return
        val item = current.current
        catalogWorker.execute { runCatching { store.remember(source, current.copy(position = ms)) } }
        session.setMetadata(MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, item.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, item.artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, item.album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, duration.toLong()).build())
        val state = when {
            error -> PlaybackState.STATE_ERROR
            !active -> PlaybackState.STATE_PAUSED
            !prepared -> PlaybackState.STATE_BUFFERING
            else -> PlaybackState.STATE_PLAYING
        }
        session.setPlaybackState(PlaybackState.Builder().setActions(
            PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SEEK_TO)
            .setState(state, ms.toLong(), if (active && prepared) 1f else 0f).build())
        if (!foreground) return
        fun command(name: String) = PendingIntent.getService(this, 0,
            Intent(this, PlaybackService::class.java).setAction(name), PendingIntent.FLAG_IMMUTABLE)
        val show = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        session.setSessionActivity(show)
        val notification = Notification.Builder(this, "playback")
            .setSmallIcon(R.drawable.ic_music).setContentTitle(item.title).setContentText(item.artist)
            .setContentIntent(show).setOnlyAlertOnce(true)
            .setStyle(Notification.MediaStyle().setMediaSession(session.sessionToken).setShowActionsInCompactView(0, 1, 2))
            .addAction(R.drawable.ic_filled_skip_back, getString(R.string.previous), command("previous"))
            .addAction(if (active) R.drawable.ic_filled_pause else R.drawable.ic_filled_play,
                getString(if (active) R.string.pause else R.string.play), command(if (active) "pause" else "play"))
            .addAction(R.drawable.ic_filled_skip_forward, getString(R.string.next), command("next"))
            .build()
        startForeground(1, notification)
    }

    override fun onDestroy() {
        observer = null
        pause()
        releasePlayer()
        unregisterReceiver(noisy)
        session.release()
        super.onDestroy()
    }
}
