package `as`.ason.syncstr

import android.app.Activity
import android.content.res.Configuration
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.LruCache
import android.view.*
import android.widget.*
import java.lang.ref.WeakReference
import java.util.concurrent.Executors
import kotlin.math.roundToInt

internal const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
internal const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT

internal class MusicViews(val activity: Activity, private val store: HostStore) {
    val dark = activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    val base = (if (dark) 0xff232426 else 0xfff5f6f8).toInt()
    val panel = (if (dark) 0xff121214 else 0xffffffff).toInt()
    val line = (if (dark) 0xff45464d else 0xffdcdfe6).toInt()
    val ink = (if (dark) 0xffffffff else 0xff202126).toInt()
    val muted = (if (dark) 0xffa6a8ad else 0xff5c6069).toInt()
    val accent = (if (dark) 0xff76a3ff else 0xff235fc8).toInt()
    val blue = 0xff1253ff.toInt()
    var host: Host? = null
    private val worker = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())
    private val pending = mutableMapOf<String, MutableList<WeakReference<ImageView>>>()
    private val cache = object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }

    fun close() {
        worker.shutdownNow()
        pending.clear()
        cache.evictAll()
    }

    fun dp(size: Int) = (size * activity.resources.displayMetrics.density).roundToInt()
    fun weight(height: Int = WRAP) = LinearLayout.LayoutParams(0, height, 1f)
    fun rounded(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    fun row() = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
    fun column() = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    fun label(value: CharSequence, size: Int = 16, color: Int = ink, bold: Boolean = false) = TextView(activity).apply {
        text = value
        textSize = size.toFloat()
        setTextColor(color)
        if (bold) setTypeface(Typeface.DEFAULT, Typeface.BOLD)
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        gravity = Gravity.CENTER_VERTICAL
    }

    fun icon(id: Int, tint: Int, description: Int = 0, action: (() -> Unit)? = null) = ImageView(activity).apply {
        setImageResource(id)
        setColorFilter(tint)
        scaleType = ImageView.ScaleType.FIT_CENTER
        val margin = dp(if (action == null) 0 else 11)
        setPadding(margin, margin, margin, margin)
        if (description != 0) contentDescription = activity.getString(description)
        if (action != null) {
            isFocusable = true
            setBackgroundResource(android.R.drawable.list_selector_background)
            setOnClickListener { action() }
        }
    }

    fun action(title: Int, primary: Boolean = false, click: () -> Unit) =
        label(activity.getString(title), 15, if (primary) Color.WHITE else accent, true).apply {
            gravity = Gravity.CENTER
            minimumHeight = dp(48)
            setPadding(dp(8), 0, dp(8), 0)
            background = rounded(if (primary) blue else panel, 15)
            isFocusable = true
            setOnClickListener { click() }
        }

    fun cover(track: MusicItem, size: Int) = icon(R.drawable.ic_music, muted).apply {
        background = rounded(line, if (size > dp(64)) 10 else 5)
        clipToOutline = true
        layoutParams = LinearLayout.LayoutParams(size, size)
        val pad = size / 3
        setPadding(pad, pad, pad, pad)
        val hash = track.cover ?: return@apply
        val source = host ?: return@apply
        val bitmap = cache.get(hash)
        if (bitmap != null) {
            showCover(bitmap)
            return@apply
        }
        val waiters = pending.getOrPut(hash) { mutableListOf() }
        waiters.add(WeakReference(this))
        if (waiters.size > 1) return@apply
        worker.execute {
            val result = runCatching {
                val path = store.artwork(source, hash).path
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, bounds)
                require(bounds.outMimeType == "image/jpeg" && bounds.outWidth in 1..400 && bounds.outHeight in 1..400)
                BitmapFactory.decodeFile(path)
            }.getOrNull()
            main.post {
                val targets = pending.remove(hash) ?: return@post
                if (result != null) {
                    cache.put(hash, result)
                    targets.forEach { it.get()?.showCover(result) }
                }
            }
        }
    }

    private fun ImageView.showCover(image: Bitmap) {
        setPadding(0, 0, 0, 0)
        clearColorFilter()
        scaleType = ImageView.ScaleType.CENTER_CROP
        setImageBitmap(image)
    }
}
