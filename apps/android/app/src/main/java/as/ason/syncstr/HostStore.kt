package `as`.ason.syncstr

import com.google.gson.Gson
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.Proxy
import java.net.URI
import java.net.URL
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.zip.GZIPInputStream
import javax.net.ssl.HttpsURLConnection

internal data class Host(val origin: String, val library: String)
internal data class LibraryInfo(val library: String, val name: String)
internal data class Snapshot(val host: Host, val catalog: Catalog)
internal class LibraryChanged : IOException()
internal class HostBusy(val seconds: Int) : IOException()

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun digest(value: String) = MessageDigest.getInstance("SHA-256").digest(value.toByteArray()).hex()
private fun File.hash(): String {
    val digest = MessageDigest.getInstance("SHA-256")
    inputStream().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            digest.update(buffer, 0, n)
        }
    }
    return digest.digest().hex()
}

private fun File.replaceWith(staged: File) {
    Files.move(staged.toPath(), toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
}

internal fun File.writeJson(value: Any) {
    val temp = File.createTempFile("update", ".tmp", parentFile)
    try {
        temp.bufferedWriter().use { Gson().toJson(value, it) }
        replaceWith(temp)
    } finally {
        temp.delete()
    }
}

internal fun hostOrigin(address: String): String {
    val text = address.trim()
    require(text.none { it.isWhitespace() || it.isISOControl() || it in "\\@%?#" })
    val uri = URI(text)
    require(uri.scheme.equals("https", true) && !uri.host.isNullOrBlank() &&
        uri.rawUserInfo == null && (uri.rawPath == "" || uri.rawPath == "/") &&
        !uri.rawAuthority.endsWith(':') && (uri.port == -1 || uri.port in 1..65535))
    return "https://" + uri.host.lowercase() + if (uri.port == -1 || uri.port == 443) "" else ":${uri.port}"
}

private fun InputStream.copyBounded(file: File, limit: Long, append: Boolean = false,
    progress: (Long) -> Unit = {}) {
    var size = if (append) file.length() else 0L
    java.io.FileOutputStream(file, append).use { out ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            if (Thread.currentThread().isInterrupted) throw InterruptedException()
            val n = read(buffer)
            if (n < 0) break
            size += n
            require(size <= limit)
            out.write(buffer, 0, n)
            progress(size)
        }
        out.fd.sync()
    }
}

// Catalog and audio changes run on the serial library executor. Artwork has its own small pool.
internal class HostStore(private val root: File, private val labels: () -> CatalogLabels = { CatalogLabels() }) {
    private val active = root.resolve("active.json")
    @Volatile private var retryAt = 0L
    @Volatile private var limitedOrigin = ""

    internal fun directory(library: String) = root.resolve(digest(library)).apply { mkdirs() }
    private fun <T> request(origin: String, path: String, tag: String? = null, offset: Long = 0,
        read: (HttpsURLConnection) -> T): T {
        val remaining = retryAt - System.currentTimeMillis()
        if (limitedOrigin == origin && remaining > 0) throw HostBusy((remaining / 1000 + 1).toInt())
        val url = URL(hostOrigin(origin) + "/api/v1/" + path)
        val connection = url.openConnection(Proxy.NO_PROXY) as HttpsURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 15_000
            connection.readTimeout = if (path.startsWith("audio/")) 60_000 else 15_000
            connection.setRequestProperty("Accept-Encoding", if (path == "catalog") "gzip" else "identity")
            if (offset > 0) {
                connection.setRequestProperty("Range", "bytes=$offset-")
                connection.setRequestProperty("If-Range", "\"${path.substringAfter('/')}\"")
            }
            if (tag != null) connection.setRequestProperty("If-None-Match", tag)
            if (connection.responseCode == 429) {
                val delay = connection.getHeaderFieldInt("Retry-After", 5).coerceIn(1, 300)
                limitedOrigin = origin
                retryAt = System.currentTimeMillis() + delay * 1000L
                throw HostBusy(delay)
            }
            return read(connection)
        } finally {
            connection.disconnect()
        }
    }

    fun inspect(origin: String): LibraryInfo = request(origin, "library") { connection ->
        require(connection.responseCode == 200)
        val bytes = connection.inputStream.use { input ->
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                require(output.size() + n <= 1024 * 1024)
                output.write(buffer, 0, n)
            }
            output.toByteArray()
        }
        Gson().fromJson(String(bytes, Charsets.UTF_8), LibraryInfo::class.java).also {
            require(it.library.isNotBlank() && it.name.isNotBlank())
        }
    }

    fun restore(): Snapshot? {
        if (!active.isFile) return null
        val host = Gson().fromJson(active.readText(), Host::class.java)
        require(hostOrigin(host.origin) == host.origin)
        val catalog = directory(host.library).resolve("catalog.json").bufferedReader().use { Catalog.read(it, labels()) }
        require(catalog.id == host.library)
        return Snapshot(host, catalog)
    }

    fun refresh(host: Host, cached: Snapshot? = null): Snapshot {
        val previous = cached?.takeIf { it.host == host }
        return request(host.origin, "catalog", previous?.catalog?.etag) { connection ->
            val tag = connection.getHeaderField("ETag")
            if (connection.responseCode == 304) {
                require(previous != null && previous.catalog.etag == tag)
                return@request previous
            }
            require(connection.responseCode == 200)
            val directory = directory(host.library)
            val temp = File.createTempFile("catalog", ".tmp", directory)
            try {
                val input = connection.inputStream
                val body = if (connection.contentEncoding.equals("gzip", true)) GZIPInputStream(input) else input
                body.use { it.copyBounded(temp, 256L * 1024 * 1024) }
                val catalog = temp.bufferedReader().use { Catalog.read(it, labels()) }
                if (catalog.id != host.library) throw LibraryChanged()
                require(catalog.etag == tag)
                directory.resolve("catalog.json").replaceWith(temp)
                if (previous == null) active.writeJson(host)
                Snapshot(host, catalog)
            } finally {
                temp.delete()
            }
        }
    }

    fun artwork(host: Host, hash: String): File {
        require(hashPattern.matches(hash))
        val dir = directory(host.library).resolve("artwork").apply { mkdirs() }
        val path = dir.resolve("$hash.jpg")
        if (path.isFile && path.length() <= 524288 && path.hash() == hash) return path
        val temp = File.createTempFile("image", ".tmp", dir)
        try {
            request(host.origin, "artwork/$hash") { response ->
                require(response.responseCode == 200)
                response.inputStream.use { it.copyBounded(temp, 524288) }
            }
            require(temp.hash() == hash)
            path.replaceWith(temp)
            return path
        } finally {
            temp.delete()
        }
    }

    fun local(host: Host, track: MusicItem): File? {
        val audio = requireNotNull(track.audio)
        require(hashPattern.matches(audio.hash))
        val dir = directory(host.library).resolve("audio").apply { mkdirs() }
        val dest = dir.resolve(audio.hash)
        if (dest.isFile && dest.length() == audio.size && dest.hash() == audio.hash) {
            dest.setLastModified(System.currentTimeMillis())
            return dest
        }
        return null
    }

    fun acquire(host: Host, track: MusicItem, progress: (Long) -> Unit = {}): File {
        local(host, track)?.let { return it }
        val audio = requireNotNull(track.audio)
        val dir = directory(host.library).resolve("audio")
        val dest = dir.resolve(audio.hash)
        val part = dir.resolve("${audio.hash}.part")
        if (part.length() >= audio.size) part.delete()
        val offset = part.length()
        request(host.origin, "audio/${audio.hash}", offset = offset) { response ->
            val append = response.responseCode == 206
            if (append) {
                require(offset > 0 && response.getHeaderField("Content-Range") ==
                    "bytes $offset-${audio.size - 1}/${audio.size}")
            } else require(response.responseCode == 200)
            require(response.contentLengthLong == audio.size - if (append) offset else 0L)
            response.inputStream.use { it.copyBounded(part, audio.size, append, progress) }
        }
        if (part.length() != audio.size || part.hash() != audio.hash) {
            part.delete()
            throw IOException("Audio verification failed")
        }
        dest.replaceWith(part)
        return dest
    }

    private fun pins(host: Host) = directory(host.library).resolve("saves.json")
    fun saved(host: Host): Set<String> {
        val file = pins(host)
        return if (file.exists()) Gson().fromJson(file.readText(), Array<String>::class.java).toSet() else emptySet()
    }

    fun save(host: Host, track: MusicItem, progress: (Long) -> Unit = {}): Set<String> {
        acquire(host, track, progress)
        return (saved(host) + track.pin).also { pins(host).writeJson(it) }
    }

    fun remove(host: Host, track: MusicItem): Set<String> {
        val remaining = saved(host) - track.pin
        pins(host).writeJson(remaining)
        val hash = requireNotNull(track.audio).hash
        if (remaining.none { it.endsWith(":$hash") }) directory(host.library).resolve("audio/$hash").delete()
        return remaining
    }

    fun trim(host: Host, currentHash: String?) {
        val protected = saved(host).mapTo(HashSet()) { it.substringAfterLast(':') }
        val files = directory(host.library).resolve("audio").listFiles().orEmpty()
            .filter { it.name !in protected && it.name != currentHash }.sortedBy { it.lastModified() }
        var total = files.sumOf { it.length() }
        for (file in files) {
            if (total <= 10L * 1024 * 1024 * 1024) break
            val length = file.length()
            if (file.delete()) total -= length
        }
    }
}
