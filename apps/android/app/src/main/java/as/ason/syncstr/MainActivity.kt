package `as`.ason.syncstr

import android.app.Activity
import android.app.AlertDialog
import android.content.*
import android.media.AudioManager
import android.os.*
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.window.OnBackInvokedDispatcher
import android.view.*
import android.widget.*
import java.util.concurrent.Future

class MainActivity : Activity() {
    private enum class Page(val title: Int) {
        HOME(R.string.library), SEARCH(R.string.search), SETTINGS(R.string.settings),
        PLAYLISTS(R.string.playlists), PLAYLIST(R.string.playlists), ARTISTS(R.string.artists),
        ARTIST(R.string.artists), ALBUMS(R.string.albums), RECENT(R.string.recent),
        ALBUM(R.string.albums), SONGS(R.string.songs), HIDDEN(R.string.hidden),
        SAVED(R.string.saved), PLAYER(R.string.now_playing)
    }
    private data class Route(val page: Page, val id: String? = null, var scroll: Int = 0)
    private val history = mutableListOf(Route(Page.HOME))
    private val route get() = history.last()
    private val store by lazy { HostStore(filesDir.resolve("host-v1")) { CatalogLabels(getString(R.string.unknown_album), getString(R.string.unknown_artist)) } }
    private val ui by lazy { MusicViews(this, store) }
    private val main = Handler(Looper.getMainLooper())
    private lateinit var body: LinearLayout
    private lateinit var footer: LinearLayout
    private lateinit var status: TextView
    private lateinit var transfer: TextView
    private var list: ListView? = null
    private var snapshot: Snapshot? = null
    private var saved = emptySet<String>()
    private var restored: PlayQueue? = null
    private var service: PlaybackService? = null
    private var busy = false
    private var loaded = false
    private var saveTask: Future<*>? = null
    private var saveId = 0
    private var query = ""
    private var address = ""
    private var newest = false
    private var seek: SeekBar? = null
    // A phone in landscape: put covers beside the text and trim the bars so the controls stay on screen.
    private val short get() = resources.configuration.run { screenHeightDp < 480 && screenWidthDp >= 480 }
    private var time: TextView? = null
    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            service = (binder as PlaybackService.Connection).service.apply {
                observer = ::playerChanged
                snapshot?.let { attach(it.host, restored) }
            }
            playerChanged()
        }
        override fun onServiceDisconnected(name: ComponentName) {
            service = null
            playerChanged()
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (!ui.dark) setTheme(android.R.style.Theme_Material_Light_NoActionBar)
        volumeControlStream = AudioManager.STREAM_MUSIC
        state?.let {
            query = it.getString("query").orEmpty()
            address = it.getString("address").orEmpty()
            newest = it.getBoolean("newest")
            history.clear()
            repeat(it.getInt("depth")) { i ->
                history.add(Route(Page.valueOf(it.getString("page$i")!!), it.getString("id$i"), it.getInt("scroll$i")))
            }
            if (history.isEmpty()) history.add(Route(Page.HOME))
        }
        with(ui) {
            val root = column().apply { setBackgroundColor(base) }
            body = column()
            footer = column()
            status = label("", 14, muted).apply {
                maxLines = 3
                setPadding(dp(20), dp(6), dp(20), dp(6))
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
                visibility = View.GONE
            }
            transfer = label("", 14, accent).apply {
                gravity = Gravity.CENTER
                minimumHeight = dp(44)
                visibility = View.GONE
                setOnClickListener { cancelSave() }
            }
            root.addView(body, LinearLayout.LayoutParams(MATCH, 0, 1f))
            root.addView(status, MATCH, WRAP)
            root.addView(transfer, MATCH, WRAP)
            root.addView(footer, MATCH, WRAP)
            setContentView(root)
            if (Build.VERSION.SDK_INT >= 30) {
                if (Build.VERSION.SDK_INT < 35) window.setDecorFitsSystemWindows(false)
                val bars = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                window.insetsController?.setSystemBarsAppearance(if (dark) 0 else bars, bars)
                root.setOnApplyWindowInsetsListener { view, insets ->
                    val edges = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or
                        WindowInsets.Type.displayCutout())
                    view.setPadding(edges.left, edges.top, edges.right, edges.bottom)
                    insets
                }
            } else root.fitsSystemWindows = true
        }
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, ::back)
        }
        bindService(Intent(this, PlaybackService::class.java), connection, BIND_AUTO_CREATE)
        message(getString(R.string.refreshing))
        catalogWorker.execute {
            val local = runCatching { store.restore() }.getOrNull()
            val pins = local?.let { runCatching { store.saved(it.host) }.getOrNull() }.orEmpty()
            val queue = local?.let { runCatching { store.resume(it) }.getOrNull() }
            onMain {
                loaded = true
                if (local == null) {
                    history.clear()
                    history.add(Route(Page.SETTINGS))
                    message()
                    render()
                } else {
                    display(local, pins, queue)
                    refresh()
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        if (loaded && snapshot != null) refresh()
    }

    override fun onSaveInstanceState(out: Bundle) {
        super.onSaveInstanceState(out)
        out.putString("query", query)
        out.putString("address", address)
        out.putBoolean("newest", newest)
        route.scroll = list?.firstVisiblePosition ?: route.scroll
        out.putInt("depth", history.size)
        history.forEachIndexed { i, r ->
            out.putString("page$i", r.page.name)
            out.putString("id$i", r.id)
            out.putInt("scroll$i", r.scroll)
        }
    }

    override fun onDestroy() {
        saveTask?.cancel(true)
        service?.observer = null
        unbindService(connection)
        main.removeCallbacksAndMessages(null)
        ui.close()
        super.onDestroy()
    }

    private fun onMain(action: () -> Unit) {
        main.post { if (!isDestroyed && !isFinishing) action() }
    }

    private fun message(value: String = "") {
        status.text = value
        status.visibility = if (value.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun display(data: Snapshot, pins: Set<String>, queue: PlayQueue?) {
        snapshot = data
        ui.host = data.host
        saved = pins
        restored = queue
        service?.attach(data.host, queue)
        if (address.isEmpty()) address = data.host.origin
        render()
    }

    private fun failure(error: Throwable, fallback: Int) {
        message(when (error) {
            is LibraryChanged -> getString(R.string.library_changed)
            is HostBusy -> getString(R.string.busy, error.seconds)
            else -> getString(fallback)
        })
    }

    private fun inspect() {
        if (busy) return
        val origin = runCatching { hostOrigin(address) }.getOrElse {
            message(getString(R.string.bad_address))
            return
        }
        busy = true
        message(getString(R.string.connecting))
        catalogWorker.execute {
            val result = runCatching { store.inspect(origin) }
            onMain {
                busy = false
                message()
                result.onSuccess { info ->
                    AlertDialog.Builder(this).setTitle(R.string.confirm)
                        .setMessage(getString(R.string.confirm_info, info.name, origin, info.library))
                        .setNegativeButton(R.string.cancel, null)
                        .setPositiveButton(R.string.open) { _, _ -> refresh(Host(origin, info.library)) }.show()
                }.onFailure { failure(it, R.string.connect_failed) }
            }
        }
    }

    private fun refresh(confirmed: Host? = null) {
        if (busy) return
        val previous = snapshot
        val source = confirmed ?: previous?.host ?: return
        busy = true
        message(getString(R.string.refreshing))
        catalogWorker.execute {
            val result = runCatching { store.refresh(source, previous) }
            val changed = previous?.host != source
            val pins = if (changed) runCatching { store.saved(source) }.getOrNull() else null
            val queue = if (changed) result.getOrNull()?.let { runCatching { store.resume(it) }.getOrNull() } else null
            onMain {
                busy = false
                result.onSuccess { data ->
                    message()
                    if (confirmed != null) {
                        cancelSave()
                        address = source.origin
                        history.clear()
                        history.add(Route(Page.HOME))
                    }
                    if (changed) display(data, pins.orEmpty(), queue)
                    else if (previous !== data || confirmed != null) {
                        if (confirmed == null) route.scroll = list?.firstVisiblePosition ?: route.scroll
                        snapshot = data
                        render()
                    }
                }.onFailure { failure(it, if (confirmed != null) R.string.connect_failed else R.string.offline) }
            }
        }
    }

    private fun open(page: Page, id: String? = null, tab: Boolean = false) {
        route.scroll = list?.firstVisiblePosition ?: 0
        if (tab) history.clear()
        history.add(Route(page, id))
        render()
    }

    // API 33+ uses the platform dispatcher registered in onCreate.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Deprecated("For Android 12 and earlier")
    override fun onBackPressed() = back()

    private fun back() {
        if (history.size > 1) {
            history.removeAt(history.lastIndex)
            render()
        } else if (route.page != Page.HOME && snapshot != null) open(Page.HOME, tab = true)
        else finish()
    }
    private fun render(): Unit = with(ui) {
        list = null
        seek = null
        time = null
        main.removeCallbacks(tick)
        body.removeAllViews()
        val catalog = snapshot?.catalog
        val page = route.page
        val title = row().apply { setPadding(dp(if (history.size > 1) 4 else 20), dp(if (short) 0 else 8), dp(12), dp(if (short) 0 else 6)) }
        if (history.size > 1) {
            title.addView(icon(R.drawable.ic_chevron_left, accent, R.string.back, ::back), dp(48), dp(48))
        }
        title.addView(label(getString(page.title), if (history.size > 1) 21 else 28, bold = true), weight(dp(if (short) 44 else 54)))
        if (page == Page.HOME) {
            title.addView(icon(R.drawable.ic_clock, accent, R.string.recent) { open(Page.RECENT) }, dp(48), dp(48))
        }
        if (page == Page.ALBUMS || page == Page.SONGS) {
            title.addView(icon(R.drawable.ic_album_sort, accent, R.string.sort) {
                AlertDialog.Builder(this@MainActivity)
                    .setItems(arrayOf(getString(R.string.by_title), getString(R.string.by_added))) { _, index ->
                        newest = index == 1
                        route.scroll = 0
                        render()
                    }.show()
            }, dp(48), dp(48))
        }
        if (page == Page.HOME || page == Page.SETTINGS && catalog != null) {
            title.addView(icon(R.drawable.ic_refresh, accent, R.string.refresh) { refresh() }, dp(48), dp(48))
        }
        body.addView(title, MATCH, WRAP)
        when {
            page == Page.SETTINGS || catalog == null -> settings()
            page == Page.HOME -> {
                val header = column()
                fun category(destination: Page, image: Int) {
                    header.addView(link(getString(destination.title), image) { open(destination) })
                }
                category(Page.PLAYLISTS, R.drawable.ic_list)
                category(Page.ARTISTS, R.drawable.ic_users)
                category(Page.ALBUMS, R.drawable.ic_layers)
                category(Page.SONGS, R.drawable.ic_music)
                category(Page.HIDDEN, R.drawable.ic_eye_off)
                category(Page.SAVED, R.drawable.ic_folder)
                header.addView(row().apply {
                    setPadding(dp(20), dp(18), dp(16), dp(8))
                    addView(label(getString(R.string.recent), 20, bold = true), weight(dp(48)))
                    addView(label(getString(R.string.see_all), 14, accent).apply {
                        setOnClickListener { open(Page.RECENT) }
                    }, WRAP, dp(48))
                })
                albums(catalog.recent.take(12), header)
            }
            page == Page.SEARCH -> search(catalog)
            page == Page.ARTISTS -> rows(catalog.artists) { artist ->
                link(artist.title, R.drawable.ic_users) { open(Page.ARTIST, artist.id) }
            }
            page == Page.ARTIST -> {
                val artist = catalog.artists.find { it.id == route.id }
                if (artist == null) empty() else {
                    val ids = artist.members.map { it.objectId }.toSet()
                    albums(catalog.albums.filter { group -> group.members.any { it.objectId in ids } },
                        detail(artist.title, artist.members))
                }
            }
            page == Page.ALBUMS -> albums(if (newest) catalog.recent else catalog.albums)
            page == Page.RECENT -> albums(catalog.recent)
            page == Page.HIDDEN -> albums(catalog.hidden)
            page == Page.ALBUM -> {
                val group = catalog.albums.find { it.id == route.id } ?: catalog.hidden.find { it.id == route.id }
                if (group == null) empty()
                else songs(group.members, detail(group.title, group.members, group.credit), numbered = true)
            }
            page == Page.SONGS -> songs(if (newest) catalog.songs.sortedByDescending { it.addedAt } else catalog.songs)
            page == Page.SAVED -> songs(catalog.all.filter { it.pin in saved }, hint = R.string.no_saved)
            page == Page.PLAYLISTS -> {
                val lists = catalog.playlists
                val folders = lists.filter { it.folder }.map { it.id }.toSet()
                val header = lists.find { it.id == route.id }?.let {
                    label(it.name, 20, bold = true).apply { setPadding(dp(20), dp(12), dp(20), dp(12)) }
                }
                rows(lists.filter { it.parent == route.id || route.id == null && it.parent !in folders }, header) { item ->
                    link(item.name, if (item.folder) R.drawable.ic_folder else R.drawable.ic_list) {
                        open(if (item.folder) Page.PLAYLISTS else Page.PLAYLIST, item.id)
                    }
                }
            }
            page == Page.PLAYLIST -> {
                val item = catalog.playlists.find { it.id == route.id }
                if (item == null) empty() else songs(item.items, detail(item.name, item.items, conflict = item.conflicted))
            }
            page == Page.PLAYER -> playerPage()
        }
        bottom()
    }

    private fun link(name: String, image: Int, click: () -> Unit) = with(ui) {
        column().apply {
            setPadding(dp(20), 0, dp(20), 0)
            addView(row().apply {
                addView(icon(image, accent), dp(22), dp(22))
                addView(label(name).apply { setPadding(dp(14), 0, 0, 0) }, weight(dp(52)))
                addView(icon(R.drawable.ic_chevron_right, muted), dp(18), dp(18))
                setOnClickListener { click() }
            })
            addView(View(this@MainActivity).apply { setBackgroundColor(line) }, MATCH, 1)
        }
    }

    private fun notice(text: Int) = with(ui) {
        label(getString(text), 15, muted).apply {
            gravity = Gravity.CENTER
            maxLines = 3
            setPadding(dp(20), dp(24), dp(20), dp(24))
        }
    }

    private fun empty(text: Int = R.string.empty) = body.addView(notice(text), MATCH, WRAP)

    private fun <T> rows(items: List<T>, header: View? = null, hint: Int = R.string.empty, make: (T) -> View) {
        val view = ListView(this).apply {
            divider = null
            if (header != null) addHeaderView(header, null, false)
            if (items.isEmpty() && header != null) addHeaderView(notice(hint), null, false)
            adapter = object : BaseAdapter() {
                override fun getCount() = items.size
                override fun getItem(position: Int) = items[position]
                override fun getItemId(position: Int) = position.toLong()
                override fun getView(position: Int, convertView: View?, parent: ViewGroup) = make(items[position])
            }
            setSelection(route.scroll)
        }
        list = view
        if (items.isEmpty() && header == null) empty(hint)
        body.addView(view, MATCH, MATCH)
    }

    private fun albums(groups: List<MusicGroup>, header: View? = null) = with(ui) {
        val width = resources.configuration.screenWidthDp
        val columns = (width / 170).coerceIn(2, 6)
        val size = dp((width - 40 - (columns - 1) * 16) / columns)
        rows(groups.chunked(columns), header) { chunk ->
            row().apply {
                // Titles in different scripts have different heights; keep the covers level.
                gravity = Gravity.TOP
                isBaselineAligned = false
                setPadding(dp(12), dp(6), dp(12), dp(12))
                repeat(columns) { i ->
                    val group = chunk.getOrNull(i)
                    addView(column().apply {
                        setPadding(dp(8), 0, dp(8), 0)
                        if (group != null) {
                            addView(cover(group.members.first(), size), MATCH, size)
                            addView(label(group.title, 15, bold = true).apply { setPadding(0, dp(8), 0, 0) })
                            addView(label(group.credit, 13, muted))
                            setOnClickListener { open(Page.ALBUM, group.id) }
                        }
                    }, weight())
                }
            }
        }
    }

    /** Adds a row with the cover on the left and returns the column on its right. */
    private fun LinearLayout.coverBeside(track: MusicItem, size: Int): LinearLayout = with(ui) {
        val info = column()
        this@coverBeside.addView(row().apply {
            addView(cover(track, dp(size)))
            addView(info, weight().apply { marginStart = dp(20) })
        }, MATCH, WRAP)
        info
    }

    private fun detail(name: String, items: List<MusicItem>, credit: String? = null, conflict: Boolean = false) = with(ui) {
        column().apply {
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(if (short) 4 else 12), dp(20), dp(16))
            val beside = short && credit != null
            val align = if (beside) Gravity.START else Gravity.CENTER
            val info = if (beside) coverBeside(items.first(), 120) else this
            if (credit != null && !beside) addView(cover(items.first(), dp(210)))
            info.addView(label(name, 23, bold = true).apply {
                setPadding(0, dp(if (beside) 0 else 14), 0, dp(3))
                gravity = align
                maxLines = if (beside) 1 else 3
            })
            if (credit != null) {
                val artist = snapshot?.catalog?.artists?.find { it.title == credit }
                info.addView(label(credit, 17, if (artist == null) muted else accent).apply {
                    gravity = align
                    if (artist != null) setOnClickListener { open(Page.ARTIST, artist.id) }
                })
            }
            info.addView(label(if (conflict) getString(R.string.conflict) else resources.getQuantityString(R.plurals.count, items.size, items.size), 14, muted)
                .apply { gravity = align; setPadding(0, dp(if (beside) 0 else 4), 0, dp(if (beside) 6 else 14)); maxLines = 3 })
            val available = items.filter { it.audio != null }
            if (available.isNotEmpty()) info.addView(row().apply {
                addView(action(if (credit != null) R.string.play else R.string.play_all, true) {
                    play(available, available.first())
                }, weight())
                addView(Space(this@MainActivity), dp(12), 1)
                if (credit != null) addView(saveIcon(available, name), dp(48), dp(48))
                else addView(action(R.string.shuffle) { play(available.shuffled(), null) }, weight())
            }, MATCH, WRAP)
        }
    }

    private fun songs(items: List<MusicItem>, header: View? = null, numbered: Boolean = false,
        hint: Int = R.string.empty) = with(ui) {
        rows(items, header, hint) { track ->
            val current = service?.queue?.current
            val selected = current?.pin == track.pin &&
                (route.page != Page.PLAYER && route.page != Page.PLAYLIST || current.occurrence == track.occurrence)
            row().apply {
                setPadding(dp(18), dp(6), dp(6), dp(6))
                if (numbered) addView(label(track.number.takeIf { it > 0 }?.toString().orEmpty(), 14, muted), dp(28), dp(42))
                else addView(cover(track, dp(42)))
                addView(column().apply {
                    setPadding(dp(if (numbered) 0 else 12), 0, dp(6), 0)
                    addView(label(track.title, 16, if (selected) accent else ink))
                    addView(label(if (track.audio == null) getString(R.string.unavailable) else track.artist, 13, muted))
                }, weight())
                if (track.audio == null) alpha = 0.55f else {
                    if (track.duration > 0) addView(label(UiFormatting.clock(track.duration), 13, muted))
                    addView(saveIcon(listOf(track), track.title), dp(48), dp(48))
                    setOnClickListener { play(items, track) }
                }
            }
        }
    }

    private fun play(items: List<MusicItem>, item: MusicItem?) {
        val available = items.filter { it.audio != null }
        if (available.isEmpty()) return
        val index = if (item == null) 0 else available.indexOf(item)
        service?.setQueue(PlayQueue(available, index, service?.queue?.repeat ?: Repeat.OFF))
    }
    private fun input(hintId: Int, initial: String, change: (String) -> Unit) = with(ui) {
        EditText(this@MainActivity).apply {
            hint = getString(hintId)
            setText(initial)
            setSingleLine()
            textSize = 16f
            setTextColor(ink)
            setHintTextColor(muted)
            setPadding(dp(14), 0, dp(14), 0)
            background = rounded(panel, 14)
            minimumHeight = dp(52)
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) = change(s.toString())
            })
        }
    }

    private fun search(catalog: Catalog) = with(ui) {
        fun results() {
            if (body.childCount > 2) body.removeViews(2, body.childCount - 2)
            val term = query.trim()
            val matches = if (term.isEmpty()) catalog.songs else catalog.songs.filter {
                it.title.contains(term, true) || it.artist.contains(term, true) || it.album.contains(term, true)
            }
            songs(matches, hint = R.string.no_results)
        }
        body.addView(input(R.string.search_hint, query) {
            query = it
            route.scroll = 0
            results()
        }, LinearLayout.LayoutParams(MATCH, WRAP).apply { setMargins(dp(16), 0, dp(16), dp(12)) })
        results()
    }

    private fun settings() = with(ui) {
        val content = column().apply {
            setPadding(dp(20), dp(16), dp(20), dp(20))
            snapshot?.let { data ->
                addView(label(data.catalog.name, 22, bold = true))
                addView(label(data.host.origin, 15, accent).apply { maxLines = 3 })
                addView(label(resources.getQuantityString(R.plurals.count, data.catalog.songs.size, data.catalog.songs.size), 14, muted))
            }
            addView(label(getString(R.string.address), 18, bold = true).apply { setPadding(0, dp(24), 0, dp(8)) })
            addView(label(getString(R.string.intro), 15, muted).apply { maxLines = 8; setPadding(0, 0, 0, dp(16)) })
            addView(input(R.string.address_hint, address) { address = it }.apply {
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
                setOnEditorActionListener { _, _, _ -> inspect(); true }
            }, MATCH, WRAP)
            addView(Space(this@MainActivity), 1, dp(16))
            addView(action(R.string.connect, true, ::inspect), MATCH, WRAP)
        }
        body.addView(ScrollView(this@MainActivity).apply { addView(content) })
    }

    private fun saveIcon(items: List<MusicItem>, title: String): ImageView {
        val remove = items.all { it.pin in saved }
        return ui.icon(if (remove) R.drawable.ic_circle_check else R.drawable.ic_cloud_download,
            if (remove) ui.accent else ui.muted, if (remove) R.string.remove else R.string.save) {
            if (remove) {
                AlertDialog.Builder(this).setMessage(getString(R.string.remove_question, title))
                    .setNegativeButton(R.string.cancel, null)
                    .setPositiveButton(R.string.remove) { _, _ -> updateSaves(items, true) }.show()
            } else updateSaves(items.filterNot { it.pin in saved }, false)
        }
    }

    private fun cancelSave() {
        saveId++
        saveTask?.cancel(true)
        saveTask = null
        transfer.visibility = View.GONE
        val source = snapshot?.host ?: return
        audioWorker.execute {
            val pins = runCatching { store.saved(source) }.getOrNull() ?: return@execute
            onMain {
                if (snapshot?.host == source) {
                    saved = pins
                    list?.invalidateViews()
                }
            }
        }
    }

    private fun updateSaves(items: List<MusicItem>, remove: Boolean) {
        val source = snapshot?.host ?: return
        if (saveTask != null || items.isEmpty()) return
        val id = ++saveId
        fun perform(index: Int) {
            val item = items[index]
            transfer.visibility = View.VISIBLE
            fun show(percent: Int) {
                transfer.text = getString(R.string.saving, index + 1, items.size, percent, getString(R.string.cancel))
            }
            show(0)
            saveTask = audioWorker.submit {
                var last = -1
                val result = runCatching {
                    if (remove) store.remove(source, item)
                    else store.save(source, item) { n ->
                        val pct = (100 * n / item.audio!!.size).toInt()
                        if (last != pct) onMain { if (saveId == id) show(pct) }
                        last = pct
                    }
                }
                onMain {
                    if (saveId != id) return@onMain
                    saveTask = null
                    transfer.visibility = View.GONE
                    result.onSuccess {
                        saved = it
                        if (index < items.lastIndex) perform(index + 1)
                        else {
                            route.scroll = list?.firstVisiblePosition ?: route.scroll
                            render()
                        }
                    }.onFailure {
                        list?.invalidateViews()
                        failure(it, R.string.save_failed)
                    }
                }
            }
        }
        perform(0)
    }

    private fun playerChanged() {
        if (!loaded) return
        if (route.page == Page.PLAYER) {
            route.scroll = list?.firstVisiblePosition ?: route.scroll
            render()
        } else {
            bottom()
            list?.invalidateViews()
        }
        if (service?.error == true) message(getString(R.string.play_failed))
        else if (status.text == getString(R.string.play_failed)) message()
    }

    private fun toggleIcon(player: PlaybackService) = ui.icon(
        if (player.active) R.drawable.ic_filled_pause else R.drawable.ic_filled_play,
        ui.ink, if (player.active) R.string.pause else R.string.play, player::toggle)

    private fun playerPage(): Unit = with(ui) {
        val player = service
        val queue = player?.queue
        if (player == null || queue == null) {
            empty()
            return@with
        }
        val current = queue.current
        val header = column().apply {
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(22), dp(4), dp(22), dp(12))
            val beside = short
            val info = if (beside) coverBeside(current, 148) else this
            if (!beside) addView(cover(current, dp((resources.configuration.screenWidthDp - 76).coerceIn(120, 300))))
            info.addView(label(current.title, 22, bold = true).apply {
                setPadding(0, dp(if (beside) 0 else 16), 0, dp(2))
                maxLines = if (beside) 1 else 2
                gravity = if (beside) Gravity.START else Gravity.CENTER
            })
            info.addView(label(current.artist, 16, accent), WRAP, WRAP)
            seek = SeekBar(this@MainActivity).apply {
                contentDescription = getString(R.string.seek)
                thumbTintList = android.content.res.ColorStateList.valueOf(accent)
                progressTintList = thumbTintList
                setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                    override fun onStartTrackingTouch(bar: SeekBar) {}
                    override fun onProgressChanged(bar: SeekBar, i: Int, user: Boolean) {}
                    override fun onStopTrackingTouch(bar: SeekBar) = player.seek(bar.progress)
                })
            }
            info.addView(seek, MATCH, dp(if (beside) 36 else 44))
            time = label("", 13, muted)
            if (!beside) addView(time, WRAP, WRAP)
            info.addView(row().apply {
                addView(icon(R.drawable.ic_filled_skip_back, ink, R.string.previous) { player.step(-1) }, dp(54), dp(54))
                addView(toggleIcon(player), dp(if (beside) 54 else 76), dp(if (beside) 54 else 76))
                addView(icon(R.drawable.ic_filled_skip_forward, ink, R.string.next) { player.step(1) }, dp(54), dp(54))
                if (beside) addView(time, LinearLayout.LayoutParams(WRAP, WRAP).apply { marginStart = dp(12) })
            }, WRAP, WRAP)
            val repeatLabel = when (queue.repeat) {
                Repeat.OFF -> R.string.repeat_off
                Repeat.ALL -> R.string.repeat_all
                Repeat.ONE -> R.string.repeat_one
            }
            addView(row().apply {
                if (beside) setPadding(0, dp(8), 0, 0)
                addView(action(R.string.shuffle, click = player::shuffle), weight())
                addView(Space(this@MainActivity), dp(10), 1)
                addView(action(repeatLabel, click = player::cycleRepeat), weight())
            })
            addView(label(getString(R.string.queue), 20, bold = true).apply { setPadding(0, dp(24), 0, 0) }, MATCH, WRAP)
        }
        songs(queue.songs, header)
        tick.run()
    }

    private val tick = object : Runnable {
        override fun run() {
            val player = service ?: return
            val bar = seek ?: return
            bar.max = player.duration.coerceAtLeast(1)
            if (!bar.isPressed) bar.progress = player.position
            time?.text = getString(R.string.time, UiFormatting.clock(bar.progress), UiFormatting.clock(player.duration))
            main.postDelayed(this, 500)
        }
    }

    private fun bottom(): Unit = with(ui) {
        footer.removeAllViews()
        if (snapshot == null) return@with
        footer.setPadding(dp(14), dp(6), dp(14), dp(8))
        val player = service
        val track = player?.queue?.current
        if (player != null && track != null && route.page != Page.PLAYER) {
            footer.addView(row().apply {
                background = rounded(panel, 30)
                setPadding(dp(14), 0, dp(6), 0)
                addView(cover(track, dp(34)))
                addView(column().apply {
                    setPadding(dp(12), 0, dp(4), 0)
                    addView(label(track.title, 14, bold = true))
                    addView(label(track.artist, 12, muted))
                }, weight())
                addView(toggleIcon(player), dp(48), dp(48))
                addView(icon(R.drawable.ic_filled_skip_forward, ink, R.string.next) { player.step(1) }, dp(48), dp(48))
                minimumHeight = dp(56)
                setOnClickListener { open(Page.PLAYER) }
            }, MATCH, WRAP)
            footer.addView(Space(this@MainActivity), 1, dp(6))
        }
        footer.addView(row().apply {
            background = rounded(panel, 34)
            setPadding(dp(6), dp(5), dp(6), dp(5))
            fun tab(page: Page, image: Int) {
                val selected = history.first().page == page
                val tint = if (selected) accent else muted
                addView((if (short) row() else column()).apply {
                    gravity = Gravity.CENTER
                    minimumHeight = dp(if (short) 40 else 50)
                    if (selected) background = rounded(base, 28)
                    addView(icon(image, tint), dp(23), dp(23))
                    addView(label(getString(page.title), 11, tint, selected).apply {
                        if (short) setPadding(dp(8), 0, 0, 0)
                    }, WRAP, WRAP)
                    setOnClickListener { open(page, tab = true) }
                }, weight())
            }
            tab(Page.HOME, R.drawable.ic_layers)
            tab(Page.SEARCH, R.drawable.ic_search)
            tab(Page.SETTINGS, R.drawable.ic_settings)
        }, MATCH, WRAP)
    }
}
