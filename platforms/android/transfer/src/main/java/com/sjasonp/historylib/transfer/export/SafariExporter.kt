package com.sjasonp.historylib.transfer.export

import com.sjasonp.historylib.core.model.HistoryRecord
import com.sjasonp.historylib.transfer.HistoryExportSplit
import com.sjasonp.historylib.transfer.archive.JsonLines
import java.io.BufferedWriter
import java.io.OutputStream
import java.io.OutputStreamWriter
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class SafariExporter {
    suspend fun exportTo(
        forEachBatch: suspend (suspend (List<HistoryRecord>) -> Unit) -> Unit,
        split: HistoryExportSplit,
        exportTimeUsec: Long,
        out: OutputStream,
    ): Long {
        var recordCount = 0L
        val zone = ZoneId.systemDefault()
        ZipOutputStream(out).use { zip ->
            if (split == HistoryExportSplit.SINGLE) {
                zip.putNextEntry(ZipEntry("History.json"))
                val writer = SafariJsonWriter(zip)
                writer.start(exportTimeUsec)
                forEachBatch { batch ->
                    for (record in batch) {
                        writer.write(record)
                        recordCount++
                    }
                }
                writer.finish()
                zip.closeEntry()
            } else {
                var currentBucket: String? = null
                var currentWriter: SafariJsonWriter? = null
                val bucketOccurrences = mutableMapOf<String, Int>()

                forEachBatch { batch ->
                    for (record in batch) {
                        val bucket = bucketKey(record, split, zone)
                        if (bucket != currentBucket) {
                            currentWriter?.let { active ->
                                active.finish()
                                zip.closeEntry()
                            }
                            val occ = (bucketOccurrences[bucket] ?: 0) + 1
                            bucketOccurrences[bucket] = occ
                            val entryName = if (occ == 1) "History-$bucket.json" else "History-$bucket-$occ.json"
                            zip.putNextEntry(ZipEntry(entryName))
                            val writer = SafariJsonWriter(zip)
                            writer.start(exportTimeUsec)
                            currentBucket = bucket
                            currentWriter = writer
                        }
                        currentWriter?.write(record)
                        recordCount++
                    }
                }

                currentWriter?.let { active ->
                    active.finish()
                    zip.closeEntry()
                }
            }
        }
        return recordCount
    }

    private fun bucketKey(record: HistoryRecord, split: HistoryExportSplit, zone: ZoneId): String {
        val local = record.localDateTime(zone)
        return when (split) {
            HistoryExportSplit.BY_YEAR -> formatYear(local.year)
            HistoryExportSplit.BY_MONTH -> formatMonth(local.year, local.monthValue)
            HistoryExportSplit.BY_DAY -> formatDay(local.year, local.monthValue, local.dayOfMonth)
            HistoryExportSplit.SINGLE -> "single"
        }
    }

    private fun HistoryRecord.localDateTime(zone: ZoneId): ZonedDateTime {
        val seconds = Math.floorDiv(visitedAtUsec, 1_000_000L)
        val micros = Math.floorMod(visitedAtUsec, 1_000_000L).toInt()
        return Instant.ofEpochSecond(seconds, micros * 1000L).atZone(zone)
    }

    private fun formatYear(year: Int): String {
        val sb = StringBuilder(4)
        appendPadded4(sb, year)
        return sb.toString()
    }

    private fun formatMonth(year: Int, month: Int): String {
        val sb = StringBuilder(7)
        appendPadded4(sb, year)
        sb.append('-')
        appendPadded2(sb, month)
        return sb.toString()
    }

    private fun formatDay(year: Int, month: Int, day: Int): String {
        val sb = StringBuilder(10)
        appendPadded4(sb, year)
        sb.append('-')
        appendPadded2(sb, month)
        sb.append('-')
        appendPadded2(sb, day)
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

    private class SafariJsonWriter(out: OutputStream) {
        private val writer = BufferedWriter(OutputStreamWriter(out, Charsets.UTF_8), 64 * 1024)
        private val lineBuffer = StringBuilder(256)
        private var first = true

        fun start(exportTimeUsec: Long) {
            writer.write(
                "{\"metadata\":{\"browser_name\":\"Safari\",\"data_type\":\"history\"," +
                    "\"schema_version\":1,\"export_time_usec\":$exportTimeUsec},\"history\":[",
            )
        }

        fun write(record: HistoryRecord) {
            if (!first) writer.write(','.code)
            first = false
            lineBuffer.setLength(0)
            lineBuffer.append("{\"url\":")
            JsonLines.appendJsonString(lineBuffer, record.url)
            lineBuffer.append(",\"time_usec\":").append(record.visitedAtUsec)
            lineBuffer.append(",\"visit_count\":").append(record.visitCount)
            lineBuffer.append(",\"title\":")
            JsonLines.appendJsonString(lineBuffer, record.title)
            record.sourceUrl?.let {
                lineBuffer.append(",\"source_url\":")
                JsonLines.appendJsonString(lineBuffer, it)
            }
            record.sourceTimeUsec?.let {
                lineBuffer.append(",\"source_time_usec\":").append(it)
            }
            record.destinationUrl?.let {
                lineBuffer.append(",\"destination_url\":")
                JsonLines.appendJsonString(lineBuffer, it)
            }
            record.destinationTimeUsec?.let {
                lineBuffer.append(",\"destination_time_usec\":").append(it)
            }
            record.latestVisitWasHttpGet?.let {
                lineBuffer.append(",\"latest_visit_was_http_get\":").append(it)
            }
            lineBuffer.append('}')
            writer.append(lineBuffer)
        }

        fun finish() {
            writer.write("]}")
            writer.flush()
        }
    }
}
