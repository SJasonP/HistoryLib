package com.sjasonp.historylib.transfer.archive

import com.sjasonp.historylib.core.dedup.DedupSignature
import com.sjasonp.historylib.core.model.HistoryRecord
import com.sjasonp.historylib.transfer.json.FlexibleJson
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.io.BufferedReader
import java.io.InputStream
import java.io.InputStreamReader

object JsonLines {
    val json = Json { ignoreUnknownKeys = true }

    private val HEX_CHARS = "0123456789abcdef".toCharArray()

    fun appendJsonString(sb: StringBuilder, value: String) {
        sb.append('"')
        for (i in 0 until value.length) {
            when (val ch = value[i]) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch.code < 0x20) {
                    val code = ch.code
                    sb.append("\\u00")
                    sb.append(HEX_CHARS[(code ushr 4) and 0xF])
                    sb.append(HEX_CHARS[code and 0xF])
                } else {
                    sb.append(ch)
                }
            }
        }
        sb.append('"')
    }

    fun recordToLine(record: HistoryRecord): String {
        val sb = StringBuilder(256)
        sb.append("{\"u\":")
        appendJsonString(sb, record.url)
        sb.append(",\"ts\":").append(record.visitedAtUsec)
        sb.append(",\"t\":")
        appendJsonString(sb, record.title)
        sb.append(",\"vc\":").append(record.visitCount)
        sb.append(",\"uk\":")
        appendJsonString(sb, record.uniqueKey)
        sb.append(",\"sb\":")
        appendJsonString(sb, record.sourceBrowser)
        sb.append(",\"ia\":").append(record.importedAtUsec)
        if (record.rawTimeUsec != 0L) {
            sb.append(",\"rt\":").append(record.rawTimeUsec)
        }
        if (record.sourceFileName.isNotBlank()) {
            sb.append(",\"sf\":")
            appendJsonString(sb, record.sourceFileName)
        }
        record.sourceUrl?.let {
            sb.append(",\"su\":")
            appendJsonString(sb, it)
        }
        record.sourceTimeUsec?.let {
            sb.append(",\"st\":").append(it)
        }
        record.destinationUrl?.let {
            sb.append(",\"du\":")
            appendJsonString(sb, it)
        }
        record.destinationTimeUsec?.let {
            sb.append(",\"dt\":").append(it)
        }
        record.latestVisitWasHttpGet?.let {
            sb.append(",\"hg\":").append(it)
        }
        sb.append('}')
        return sb.toString()
    }

    fun recordFromObject(obj: JsonObject, defaultBrowser: String, importTimeUsec: Long): HistoryRecord? {
        val url = FlexibleJson.recordString(obj, "u")?.takeIf { it.isNotBlank() } ?: return null
        val ts = FlexibleJson.longOrNull(obj["ts"]) ?: return null
        val browser = FlexibleJson.recordString(obj, "sb")?.takeIf { it.isNotBlank() } ?: defaultBrowser
        val uniqueKey = FlexibleJson.recordString(obj, "uk")?.takeIf { it.isNotBlank() }
            ?: DedupSignature.from(url, ts, browser).canonicalKey()
        return HistoryRecord(
            uniqueKey = uniqueKey,
            url = url,
            title = FlexibleJson.recordString(obj, "t").orEmpty(),
            visitedAtUsec = ts,
            visitCount = (FlexibleJson.intOrNull(obj["vc"]) ?: 1).coerceAtLeast(1),
            sourceBrowser = browser,
            sourceFileName = FlexibleJson.recordString(obj, "sf").orEmpty(),
            rawTimeUsec = FlexibleJson.longOrNull(obj["rt"]) ?: 0L,
            sourceUrl = FlexibleJson.recordString(obj, "su"),
            sourceTimeUsec = FlexibleJson.longOrNull(obj["st"]),
            destinationUrl = FlexibleJson.recordString(obj, "du"),
            destinationTimeUsec = FlexibleJson.longOrNull(obj["dt"]),
            latestVisitWasHttpGet = FlexibleJson.booleanOrNull(obj["hg"]),
            importedAtUsec = FlexibleJson.longOrNull(obj["ia"]) ?: importTimeUsec,
        )
    }

    fun readLines(input: InputStream): Sequence<String> {
        return BufferedReader(InputStreamReader(input, Charsets.UTF_8)).lineSequence()
    }

    fun readBoundedLines(input: InputStream, maxLineBytes: Int = ZipSafe.MAX_RECORD_BYTES): Sequence<String> = sequence {
        var lineBuf = ByteArray(512)
        var lineLen = 0
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        val newline = '\n'.code.toByte()
        val carriageReturn = '\r'.code.toByte()

        fun ensureCapacity(required: Int) {
            if (required > maxLineBytes) throw ZipValidationException("JSONL record exceeds size limit")
            if (required <= lineBuf.size) return
            var newSize = lineBuf.size
            while (newSize < required) {
                newSize = minOf(maxLineBytes, newSize * 2)
            }
            lineBuf = lineBuf.copyOf(newSize)
        }

        while (true) {
            val read = input.read(buffer)
            if (read == -1) break
            var segStart = 0
            for (index in 0 until read) {
                if (buffer[index] == newline) {
                    val segLen = index - segStart
                    if (segLen > 0) {
                        ensureCapacity(lineLen + segLen)
                        System.arraycopy(buffer, segStart, lineBuf, lineLen, segLen)
                        lineLen += segLen
                    }
                    val effectiveLen = if (lineLen > 0 && lineBuf[lineLen - 1] == carriageReturn) lineLen - 1 else lineLen
                    yield(String(lineBuf, 0, effectiveLen, Charsets.UTF_8))
                    lineLen = 0
                    segStart = index + 1
                }
            }
            val tailLen = read - segStart
            if (tailLen > 0) {
                ensureCapacity(lineLen + tailLen)
                System.arraycopy(buffer, segStart, lineBuf, lineLen, tailLen)
                lineLen += tailLen
            }
        }
        if (lineLen > 0) {
            val effectiveLen = if (lineBuf[lineLen - 1] == carriageReturn) lineLen - 1 else lineLen
            yield(String(lineBuf, 0, effectiveLen, Charsets.UTF_8))
        }
    }
}
