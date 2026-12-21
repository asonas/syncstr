package `as`.ason.syncstr

import com.google.gson.Gson
import java.io.Reader

/** Display text for missing album and artist names; resolved from resources by the caller. */
internal data class CatalogLabels(val unknownAlbum: String = "Unknown album", val unknownArtist: String = "Unknown artist")

internal val hashPattern = Regex("[a-f0-9]{64}")

data class Audio(val hash: String, val size: Long, val suffix: String)
internal data class Playlist(val id: String, val parent: String?, val name: String, val folder: Boolean,
    val conflicted: Boolean, val items: List<MusicItem>)

internal class Catalog private constructor(
    val id: String,
    val name: String,
    val marker: String,
    val all: List<MusicItem>,
    val playlists: List<Playlist>,
) {
    val etag = "W/\"$id.$marker\""
    val songs = all.filterNot { it.hidden }.sortedBy { it.title.lowercase() }
    val albums = LibraryPresentation.groups(songs, true)
    val recent = albums.sortedByDescending { album -> album.members.maxOf { it.addedAt } }
    val hidden = LibraryPresentation.groups(all.filter { it.hidden }, true)
    val artists = LibraryPresentation.groups(songs, false)

    companion object {
        // Decode only the fields the reader needs. The original response is cached on disk.
        fun read(reader: Reader, labels: CatalogLabels = CatalogLabels()): Catalog {
            val body = Gson().fromJson(reader, Document::class.java)
            require(body.id.isNotBlank() && body.name.isNotBlank() && body.marker.isNotBlank())
            val org = body.organization
            val records = org.tracks.associateBy { it.id }
            val titles = org.albums.associate { it.id to it.title }
            val retired = org.choices.flatMap { it.parents }.toSet()
            val choices = org.choices.filterNot { it.id in retired }.groupBy {
                it.kind to if (it.kind == "membership") org.track(it.subject) else org.album(it.subject)
            }
            fun choice(kind: String, id: String) = choices[kind to id]?.map { it.value }?.distinct()?.singleOrNull()
            val membership = body.entries.associate { entry ->
                val id = org.track(entry.track.id)
                val album = choice("membership", id) ?: records[id]?.importedAlbumID ?: entry.track.albumId
                id to album?.let(org::album)
            }
            val covers = org.covers(membership, records)
            val seen = HashSet<String>()
            val index = HashMap<Pair<String, String>, MusicItem>()
            val tracks = body.entries.map { entry ->
                val t = entry.track
                require(t.id.isNotBlank() && seen.add(t.id) && t.title.isNotBlank())
                require(hashPattern.matches(entry.sha256) && t.size in 1..20L * 1024 * 1024 * 1024)
                require(t.suffix in audioTypes)
                val key = org.track(t.id)
                val album = membership[key]
                val cover = album?.let { choice("artwork", it) ?: covers[it] }?.takeIf(hashPattern::matches)
                val item = MusicItem(t.id, album, (titles[album] ?: t.album).orEmpty().ifBlank { labels.unknownAlbum },
                    t.artist.orEmpty().ifBlank { labels.unknownArtist }, records[key]?.imported?.albumArtist, t.title.trim(),
                    t.discNumber, t.track, Audio(entry.sha256, t.size, t.suffix), cover,
                    (t.duration * 1000).toInt(), t.addedAt,
                    album != null && choices["visibility" to album].orEmpty().any { it.value == "true" })
                index[key to entry.sha256] = item
                item
            }
            val playlists = body.playlists.map { list ->
                val conflicted = list.id in body.conflictedPlaylists
                val items = list.items.map { ref ->
                    val occurrence = "${list.id}:${ref.id}"
                    val track = ref.trackId?.let { index[org.track(it) to ref.sha256.orEmpty()] }
                    // Keep missing and repeated entries in their original positions.
                    track?.copy(occurrence = occurrence, title = ref.title, artist = ref.artist ?: track.artist,
                        album = ref.album ?: track.album, audio = if (conflicted) null else track.audio)
                        ?: MusicItem(occurrence, null, ref.album.orEmpty(), ref.artist.orEmpty(), null,
                            ref.title, 0, 0)
                }
                Playlist(list.id, list.parent, list.name, list.kind == "folder", conflicted, items)
            }.sortedWith(compareBy<Playlist>({ !it.folder }, { it.name.toByteArray().toString(Charsets.ISO_8859_1) }, { it.id }))
            return Catalog(body.id, body.name, body.marker, tracks, playlists)
        }
    }
}

private val audioTypes = setOf("mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac")
private class Document(val id: String, val name: String, val marker: String, val entries: List<Entry>,
    val organization: Organization, val playlists: List<ListDocument>, val conflictedPlaylists: Set<String>)
private class Entry(val track: Track, val sha256: String)
private class Track(val id: String, val title: String, val artist: String?, val album: String?,
    val albumId: String?, val discNumber: Int, val track: Int, val addedAt: Long, val duration: Double,
    val size: Long, val suffix: String)
private class Album(val id: String, val title: String)
private class Imported(val albumArtist: String?)
private class Record(val id: String, val importedAlbumID: String, val imported: Imported?,
    val discNumber: Int?, val trackNumber: Int?)
private class Choice(val id: String, val subject: String, val kind: String, val value: String?, val parents: List<String>)
private class ListDocument(val id: String, val parent: String?, val name: String, val kind: String, val items: List<Item>)
private class Item(val id: String, val trackId: String?, val sha256: String?, val title: String,
    val artist: String?, val album: String?)
private class Artwork(val candidates: List<Candidate>, val preferred: Map<String,String>?)
private class Candidate(val id: String, val track: String, val asset: String, val source: String,
    val context: String, val parents: List<String>)

private class Organization(val tracks: List<Record>, val albums: List<Album>, val choices: List<Choice>,
    val aliases: Map<String,String>, val automaticAliases: Map<String,String>?, val trackAliases: Map<String,String>?,
    val artwork: Artwork?) {
    private fun resolve(id: String, next: (String) -> String?): String {
        var key = id
        val visited = HashSet<String>()
        while (true) {
            val target = next(key) ?: return key
            require(visited.add(key)) { "Cyclic catalog alias" }
            key = target
        }
    }

    fun track(id: String) = resolve(id) { trackAliases?.get(it) }
    fun album(id: String) = resolve(id) { aliases[it] ?: automaticAliases?.get(it) }

    fun covers(membership: Map<String,String?>, records: Map<String,Record>): Map<String,String> {
        val images = artwork ?: return emptyMap()
        val retired = images.candidates.flatMap { it.parents }.toSet()
        val priority = listOf("embedded", "folder", "music", "legacy")
        fun rank(candidate: Candidate) = priority.indexOf(candidate.source).let { if (it < 0) priority.size else it }
        val ranked = images.candidates.filterNot { it.id in retired }.groupBy { track(it.track) }
        val result = mutableMapOf<String,String>()
        val choices = ranked.mapNotNull { (id, candidates) ->
            val album = membership[id] ?: return@mapNotNull null
            fun field(value: String) = "${value.toByteArray().size}:$value"
            fun preferred(candidate: Candidate): Boolean {
                val key = field(id) + field(candidate.source)
                val value = images.preferred?.get(key) ?: images.preferred?.get(key + field(candidate.context))
                return value == candidate.asset
            }
            val selected = candidates.minWith(compareBy({ rank(it) }, { !preferred(it) }, { it.context }, { it.id }))
            Triple(album, id, selected)
        }.sortedWith(compareBy({ rank(it.third) }, { records[it.second]?.discNumber ?: 1 },
            { records[it.second]?.trackNumber ?: Int.MAX_VALUE }, { it.second }))
        for ((album, _, cover) in choices) result.putIfAbsent(album, cover.asset)
        return result
    }
}
