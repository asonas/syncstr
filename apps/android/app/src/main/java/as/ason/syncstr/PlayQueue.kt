package `as`.ason.syncstr

import com.google.gson.Gson

internal enum class Repeat { OFF, ALL, ONE }

internal data class PlayQueue(
    val songs: List<MusicItem>,
    val index: Int,
    val repeat: Repeat = Repeat.OFF,
    val position: Int = 0,
) {
    val current get() = songs[index]

    fun step(direction: Int, completed: Boolean = false): PlayQueue? {
        if (completed && repeat == Repeat.ONE || direction < 0 && position >= 3000) return copy(position = 0)
        val next = index + direction
        if (next in songs.indices) return copy(index = next, position = 0)
        if (repeat == Repeat.ALL) return copy(index = if (direction < 0) songs.lastIndex else 0, position = 0)
        return if (direction < 0) copy(position = 0) else null
    }

    fun shuffled() = copy(songs = listOf(current) + songs.filterIndexed { i, _ -> i != index }.shuffled(), index = 0)
}

// Persist exact versions and occurrences. Never substitute another revision after a refresh.
private data class Ref(val pin: String, val occurrence: String)
private data class Resume(val items: List<Ref>, val index: Int, val repeat: Repeat, val position: Int)

internal fun HostStore.remember(host: Host, queue: PlayQueue) {
    directory(host.library).resolve("queue.json").writeJson(Resume(
        queue.songs.map { Ref(it.pin, it.occurrence) }, queue.index, queue.repeat, queue.position))
}

internal fun HostStore.resume(snapshot: Snapshot): PlayQueue? {
    val file = directory(snapshot.host.library).resolve("queue.json")
    if (!file.exists()) return null
    val state = file.bufferedReader().use { Gson().fromJson(it, Resume::class.java) }
    val tracks = snapshot.catalog.all.associateBy { it.pin }
    if (state.items.getOrNull(state.index)?.pin !in tracks) return null
    var index = 0
    val songs = state.items.mapIndexedNotNull { i, item ->
        val track = tracks[item.pin] ?: return@mapIndexedNotNull null
        if (i < state.index) index++
        track.copy(occurrence = item.occurrence)
    }
    return PlayQueue(songs, index, state.repeat, state.position.coerceAtLeast(0))
}
