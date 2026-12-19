package com.sjasonp.historylib.transfer.export

import com.sjasonp.historylib.core.model.HistoryRecord
import com.sjasonp.historylib.transfer.HistoryExportSplit
import com.sjasonp.historylib.transfer.import.SafariImporter
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.time.Instant
import java.util.zip.ZipInputStream

class SafariExporterTest {
    @Test
    fun exportsAllSplitsInSinglePassAndRoundTrips() {
        val records = listOf(
            record("https://one.example/a", Instant.parse("2024-01-15T10:00:00Z"), "A"),
            record("https://two.example/b", Instant.parse("2024-01-16T10:00:00Z"), "B"),
            record("https://three.example/c", Instant.parse("2024-02-01T10:00:00Z"), "C"),
            record("https://four.example/d", Instant.parse("2025-05-20T10:00:00Z"), "D"),
        )
        val exporter = SafariExporter()
        val importer = SafariImporter()

        for (split in listOf(
            HistoryExportSplit.SINGLE,
            HistoryExportSplit.BY_YEAR,
            HistoryExportSplit.BY_MONTH,
            HistoryExportSplit.BY_DAY,
        )) {
            var passCount = 0
            val out = ByteArrayOutputStream()
            val exported = runBlocking {
                exporter.exportTo(
                    forEachBatch = { block ->
                        passCount++
                        block(records.subList(0, 2))
                        block(records.subList(2, 4))
                    },
                    split = split,
                    exportTimeUsec = 1_700_000_000_000_000L,
                    out = out,
                )
            }
            assertEquals("split=$split should scan exactly once", 1, passCount)
            assertEquals(records.size.toLong(), exported)

            val parsedRecords = mutableListOf<HistoryRecord>()
            ZipInputStream(ByteArrayInputStream(out.toByteArray())).use { zip ->
                while (true) {
                    val entry = zip.nextEntry ?: break
                    val entryBytes = zip.readBytes()
                    parsedRecords += importer.parse(ByteArrayInputStream(entryBytes), entry.name, 10L).filterNotNull()
                    zip.closeEntry()
                }
            }
            assertEquals("split=$split record count mismatch", records.size, parsedRecords.size)
        }
    }

    private fun record(url: String, instant: Instant, title: String): HistoryRecord {
        val usec = instant.epochSecond * 1_000_000L + instant.nano / 1_000L
        return HistoryRecord(
            uniqueKey = "$url|${instant.epochSecond}|safari",
            url = url,
            title = title,
            visitedAtUsec = usec,
            visitCount = 1,
            sourceBrowser = "Safari",
            sourceFileName = "History.json",
            rawTimeUsec = usec,
            importedAtUsec = 1L,
        )
    }
}
