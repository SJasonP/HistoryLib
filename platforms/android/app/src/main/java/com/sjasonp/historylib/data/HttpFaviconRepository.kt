package com.sjasonp.historylib.data

import android.content.Context
import android.graphics.BitmapFactory
import android.util.LruCache
import com.sjasonp.historylib.core.repository.FaviconRepository
import com.sjasonp.historylib.core.repository.StorageUsage
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.security.MessageDigest
import java.util.Collections
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlin.coroutines.coroutineContext

class HttpFaviconRepository(context: Context) : FaviconRepository {
    private val appContext = context.applicationContext
    private val cacheDir = File(context.cacheDir, "favicons").apply { mkdirs() }
    private val activeConnections = Collections.synchronizedSet(mutableSetOf<HttpURLConnection>())
    private val memoryCache = object : LruCache<String, ByteArray>(MAX_MEMORY_CACHE_BYTES) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }
    private val negativeCache = ConcurrentHashMap<String, Long>()
    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<ByteArray?>>()
    private val fetchSemaphore = Semaphore(MAX_CONCURRENT_FETCHES)

    override suspend fun favicon(host: String): ByteArray? = withContext(Dispatchers.IO) {
        val normalized = host.trim().lowercase(Locale.ROOT)
        if (normalized.isBlank()) return@withContext null

        memoryCache.get(normalized)?.let { return@withContext it }

        val retryAt = negativeCache[normalized]
        if (retryAt != null) {
            if (System.currentTimeMillis() < retryAt) return@withContext null
            negativeCache.remove(normalized, retryAt)
        }

        val cacheFile = File(cacheDir, "${hash(normalized)}.bin")
        if (cacheFile.isFile) {
            val length = cacheFile.length()
            if (length in 1..MAX_ICON_BYTES) {
                val diskBytes = cacheFile.readBytes()
                memoryCache.put(normalized, diskBytes)
                return@withContext diskBytes
            }
            val now = System.currentTimeMillis()
            val expiresAt = cacheFile.lastModified() + NEGATIVE_CACHE_MILLIS
            if (length == 0L && now < expiresAt) {
                negativeCache[normalized] = expiresAt
                return@withContext null
            }
            cacheFile.delete()
        }

        val candidate = CompletableDeferred<ByteArray?>()
        val existing = inFlight.putIfAbsent(normalized, candidate)
        if (existing != null) {
            return@withContext existing.await()
        }

        try {
            val bytes = fetchSemaphore.withPermit {
                coroutineContext.ensureActive()
                fetch(normalized)
            }
            val result = if (bytes == null || !isDecodableImage(bytes)) {
                val expiresAt = System.currentTimeMillis() + NEGATIVE_CACHE_MILLIS
                negativeCache[normalized] = expiresAt
                cacheFile.writeBytes(byteArrayOf())
                null
            } else {
                memoryCache.put(normalized, bytes)
                cacheFile.writeBytes(bytes)
                bytes
            }
            candidate.complete(result)
            result
        } catch (error: Throwable) {
            candidate.completeExceptionally(error)
            throw error
        } finally {
            inFlight.remove(normalized, candidate)
        }
    }

    override suspend fun clear() = withContext(Dispatchers.IO) {
        inFlight.values.forEach { it.cancel() }
        inFlight.clear()
        memoryCache.evictAll()
        negativeCache.clear()
        activeConnections.toList().forEach { it.disconnect() }
        activeConnections.clear()
        cacheDir.listFiles()?.forEach { it.delete() }
        Unit
    }

    override suspend fun cacheUsageBytes(): Long = withContext(Dispatchers.IO) {
        cacheDir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
    }

    override suspend fun storageUsage(): StorageUsage = withContext(Dispatchers.IO) {
        val cacheBytes = cacheDir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
        val dataRoot = appContext.cacheDir.parentFile ?: appContext.filesDir
        val dataBytes = dataRoot.walkTopDown().filter { it.isFile }.sumOf { it.length() }
        StorageUsage(
            clearableBytes = cacheBytes,
            nonClearableBytes = (dataBytes - cacheBytes).coerceAtLeast(0L),
        )
    }

    private suspend fun fetch(host: String): ByteArray? {
        val candidates = listOf(
            "https://$host/favicon.ico",
            "https://$host/apple-touch-icon.png",
            "https://$host/apple-touch-icon-precomposed.png",
        )
        for (candidate in candidates) {
            coroutineContext.ensureActive()
            var connection: HttpURLConnection? = null
            try {
                var current = URL(candidate)
                repeat(MAX_REDIRECTS + 1) {
                    coroutineContext.ensureActive()
                    if (!isPublicHttpsUrl(current)) return@repeat
                    connection = current.openConnection() as HttpURLConnection
                    activeConnections += connection!!
                    connection!!.connectTimeout = 5_000
                    connection!!.readTimeout = 5_000
                    connection!!.instanceFollowRedirects = false
                    connection!!.requestMethod = "GET"
                    val code = connection!!.responseCode
                    if (code in 200..299) return readBounded(connection!!)
                    if (code !in 300..399) return@repeat
                    val location = connection!!.getHeaderField("Location") ?: return@repeat
                    val next = URL(current, location)
                    connection!!.let {
                        activeConnections -= it
                        it.disconnect()
                    }
                    connection = null
                    current = next
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                // try next candidate
            } finally {
                connection?.let {
                    activeConnections -= it
                    it.disconnect()
                }
            }
        }
        return null
    }

    private suspend fun readBounded(connection: HttpURLConnection): ByteArray? {
        val out = ByteArrayOutputStream()
        connection.inputStream.use { input ->
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            var total = 0
            while (true) {
                coroutineContext.ensureActive()
                val read = input.read(buffer)
                if (read == -1) break
                total += read
                if (total > MAX_ICON_BYTES) return null
                out.write(buffer, 0, read)
            }
        }
        return out.toByteArray()
    }

    private fun isPublicHttpsUrl(url: URL): Boolean {
        if (url.protocol.lowercase(Locale.ROOT) != "https" || url.userInfo != null || url.port !in listOf(-1, 443)) return false
        val targetHost = url.host?.trim()?.removeSuffix(".") ?: return false
        if (targetHost.isBlank() || targetHost.equals("localhost", true) || targetHost.endsWith(".local", true)) return false
        return runCatching { InetAddress.getAllByName(targetHost).all(::isPublicAddress) }.getOrDefault(false)
    }

    private fun isPublicAddress(address: InetAddress): Boolean =
        !address.isAnyLocalAddress &&
            !address.isLoopbackAddress &&
            !address.isLinkLocalAddress &&
            !address.isSiteLocalAddress &&
            !address.isMulticastAddress

    private fun isDecodableImage(bytes: ByteArray): Boolean {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        return try {
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            options.outWidth > 0 && options.outHeight > 0
        } catch (_: Exception) {
            false
        }
    }

    private fun hash(value: String): String {
        val digest = MessageDigest.getInstance("SHA-1").digest(value.toByteArray(Charsets.UTF_8))
        val out = CharArray(digest.size * 2)
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            out[i * 2] = HEX_CHARS[v ushr 4]
            out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
        }
        return String(out)
    }

    companion object {
        private const val MAX_ICON_BYTES = 5 * 1024 * 1024
        private const val MAX_MEMORY_CACHE_BYTES = 8 * 1024 * 1024
        private const val MAX_CONCURRENT_FETCHES = 6
        private const val MAX_REDIRECTS = 5
        private const val NEGATIVE_CACHE_MILLIS = 6 * 60 * 60 * 1000L
        private val HEX_CHARS = "0123456789abcdef".toCharArray()
    }
}
