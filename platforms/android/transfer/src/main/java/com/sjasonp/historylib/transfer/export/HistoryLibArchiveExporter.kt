package com.sjasonp.historylib.transfer.export

import com.sjasonp.historylib.core.model.HistoryRecord
import com.sjasonp.historylib.transfer.archive.HlzChunkIndex
import com.sjasonp.historylib.transfer.archive.HlzEncryption
import com.sjasonp.historylib.transfer.archive.HlzIndexes
import com.sjasonp.historylib.transfer.archive.HlzManifest
import com.sjasonp.historylib.transfer.archive.HlzTimeRange
import com.sjasonp.historylib.transfer.archive.JsonLines
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.BufferedOutputStream
import java.io.FilterOutputStream
import java.io.OutputStream
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.util.TreeMap
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class HistoryLibArchiveExporter {
    suspend fun exportTo(
        forEachBatch: suspend (suspend (List<HistoryRecord>) -> Unit) -> Unit,
        out: OutputStream,
        appVersion: String,
        exportTimeUsec: Long,
        password: CharArray?,
    ): Long {
        val target = if (password == null) out else HlzEncryption.encryptingOutputStream(out, password)
        var totalRecords = 0L
        var minTs = Long.MAX_VALUE
        var maxTs = Long.MIN_VALUE
        val dayCounts = TreeMap<Int, Long>()

        ZipOutputStream(target).use { zip ->
            val nonClosingZip = NonClosingOutputStream(zip)
            val chunkIndexes = mutableListOf<HlzChunkIndex>()
            var chunkId = 0L
            var chunkPath = ""
            var chunkDigest: MessageDigest? = null
            var chunkOut: BufferedOutputStream? = null
            var bufferedCount = 0L
            var bufferMin = Long.MAX_VALUE
            var bufferMax = Long.MIN_VALUE

            fun openChunkIfNeeded() {
                if (chunkOut != null) return
                chunkId++
                chunkPath = "chunks/%08d.jsonl".format(chunkId)
                zip.putNextEntry(ZipEntry(chunkPath))
                val digest = MessageDigest.getInstance("SHA-256")
                chunkDigest = digest
                chunkOut = BufferedOutputStream(DigestOutputStream(nonClosingZip, digest), STREAM_BUFFER_BYTES)
                bufferedCount = 0L
                bufferMin = Long.MAX_VALUE
                bufferMax = Long.MIN_VALUE
            }

            fun closeCurrentChunk() {
                val outStream = chunkOut ?: return
                outStream.flush()
                val sha256 = toHex(chunkDigest!!.digest())
                zip.closeEntry()
                chunkIndexes += HlzChunkIndex(
                    id = chunkId,
                    path = chunkPath,
                    record_count = bufferedCount,
                    min_ts = bufferMin,
                    max_ts = bufferMax,
                    sha256 = sha256,
                )
                chunkOut = null
                chunkDigest = null
                bufferedCount = 0L
            }

            forEachBatch { batch ->
                for (record in batch) {
                    openChunkIfNeeded()
                    val ts = record.visitedAtUsec
                    totalRecords++
                    if (ts < minTs) minTs = ts
                    if (ts > maxTs) maxTs = ts
                    dayCounts.merge(dayIntKey(ts), 1L, Long::plus)

                    val bytes = JsonLines.recordToLine(record).toByteArray(Charsets.UTF_8)
                    val stream = chunkOut!!
                    stream.write(bytes)
                    stream.write('\n'.code)
                    bufferedCount++
                    if (ts < bufferMin) bufferMin = ts
                    if (ts > bufferMax) bufferMax = ts
                    if (bufferedCount >= CHUNK_TARGET_RECORDS) closeCurrentChunk()
                }
            }
            closeCurrentChunk()

            writeJsonEntry(
                zip,
                "manifest.json",
                JsonLines.json.encodeToString(
                    HlzManifest.serializer(),
                    HlzManifest(
                        created_at_usec = exportTimeUsec,
                        app_version = appVersion,
                        record_count = totalRecords,
                        chunk_count = chunkIndexes.size.toLong(),
                        time_range_usec = if (totalRecords == 0L) null else HlzTimeRange(minTs, maxTs),
                        indexes = HlzIndexes(
                            chunks = "indexes/chunks.json",
                            years = "indexes/years.json",
                            months = "indexes/months.json",
                            days = "indexes/days.json",
                        ),
                    ),
                ),
            )
            writeJsonEntry(
                zip,
                "indexes/chunks.json",
                JsonLines.json.encodeToString(ListSerializer(HlzChunkIndex.serializer()), chunkIndexes),
            )
            writeJsonEntry(zip, "indexes/days.json", JsonLines.json.encodeToString(JsonArray.serializer(), dayBuckets(dayCounts)))
            writeJsonEntry(zip, "indexes/months.json", JsonLines.json.encodeToString(JsonArray.serializer(), monthBuckets(dayCounts)))
            writeJsonEntry(zip, "indexes/years.json", JsonLines.json.encodeToString(JsonArray.serializer(), yearBuckets(dayCounts)))
        }
        return totalRecords
    }

    private fun dayIntKey(usec: Long): Int {
        val seconds = Math.floorDiv(usec, 1_000_000L)
        val micros = Math.floorMod(usec, 1_000_000L).toInt()
        val date = Instant.ofEpochSecond(seconds, micros * 1000L).atZone(ZoneOffset.UTC).toLocalDate()
        return date.year * 10_000 + date.monthValue * 100 + date.dayOfMonth
    }

    private fun formatDayKey(key: Int): String {
        val year = key / 10_000
        val month = (key / 100) % 100
        val day = key % 100
        val sb = StringBuilder(10)
        appendPadded4(sb, year)
        sb.append('-')
        appendPadded2(sb, month)
        sb.append('-')
        appendPadded2(sb, day)
        return sb.toString()
    }

    private fun formatMonthKey(key: Int): String {
        val year = key / 100
        val month = key % 100
        val sb = StringBuilder(7)
        appendPadded4(sb, year)
        sb.append('-')
        appendPadded2(sb, month)
        return sb.toString()
    }

    private fun appendPadded4(sb: StringBuilder, value: Int) {
        if (value < 10) sb.append("000")
        else if (value < 100) sb.append("00")
        else if (value < 1_000) sb.append('0')
        sb.append(value)
    }

    private fun appendPadded2(sb: StringBuilder, value: Int) {
        if (value < 10) sb.append('0')
        sb.append(value)
    }

    private fun writeJsonEntry(zip: ZipOutputStream, name: String, content: String) {
        zip.putNextEntry(ZipEntry(name))
        zip.write(content.toByteArray(Charsets.UTF_8))
        zip.closeEntry()
    }

    private fun dayBuckets(days: Map<Int, Long>): JsonArray = buildJsonArray {
        days.forEach { (day, count) ->
            add(buildJsonObject { put("day", formatDayKey(day)); put("record_count", count) })
        }
    }

    private fun monthBuckets(days: Map<Int, Long>): JsonArray {
        val months = TreeMap<Int, Long>()
        days.forEach { (day, count) -> months.merge(day / 100, count, Long::plus) }
        return buildJsonArray {
            months.forEach { (month, count) ->
                add(buildJsonObject { put("month", formatMonthKey(month)); put("record_count", count) })
            }
        }
    }

    private fun yearBuckets(days: Map<Int, Long>): JsonArray {
        val years = TreeMap<Int, Long>()
        days.forEach { (day, count) -> years.merge(day / 10_000, count, Long::plus) }
        return buildJsonArray {
            years.forEach { (year, count) ->
                add(buildJsonObject { put("year", year); put("record_count", count) })
            }
        }
    }

    private class NonClosingOutputStream(out: OutputStream) : FilterOutputStream(out) {
        override fun write(b: ByteArray, off: Int, len: Int) {
            out.write(b, off, len)
        }

        override fun close() {
            // Keep the enclosing ZipOutputStream open across chunks.
        }
    }

    companion object {
        private const val CHUNK_TARGET_RECORDS = 50_000
        private const val STREAM_BUFFER_BYTES = 64 * 1024
        private val HEX_CHARS = "0123456789abcdef".toCharArray()

        private fun toHex(bytes: ByteArray): String {
            val out = CharArray(bytes.size * 2)
            for (i in bytes.indices) {
                val v = bytes[i].toInt() and 0xFF
                out[i * 2] = HEX_CHARS[v ushr 4]
                out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
            }
            return String(out)
        }
    }
}
