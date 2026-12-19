package com.sjasonp.historylib.data

import com.sjasonp.historylib.core.dedup.DedupSignature
import com.sjasonp.historylib.core.dedup.RecordMerger
import com.sjasonp.historylib.core.model.DayCount
import com.sjasonp.historylib.core.model.HistoryQuery
import com.sjasonp.historylib.core.model.HistoryRecord
import com.sjasonp.historylib.core.model.HistorySortOrder
import com.sjasonp.historylib.core.model.ImportRun
import com.sjasonp.historylib.core.model.SummarySnapshot
import com.sjasonp.historylib.core.model.TopSite
import com.sjasonp.historylib.core.repository.HistoryRepository
import com.sjasonp.historylib.core.repository.MergeResult
import com.sjasonp.historylib.core.repository.RecordTimeRange
import com.sjasonp.historylib.core.settings.AppSettingsRepository
import com.sjasonp.historylib.core.summary.SummaryCalculator
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

class RoomHistoryRepository(
    private val dao: HistoryDao,
    private val settingsRepository: AppSettingsRepository,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) : HistoryRepository {
    private val mutationMutex = Mutex()
    override fun observeHistory(query: HistoryQuery): Flow<List<HistoryRecord>> {
        val pattern = "%${query.searchText.trim().lowercase(Locale.ROOT)}%"
        val start = query.startUsecInclusive
        val end = query.endUsecExclusive
        val allowedBrowsers = query.sourceBrowsers.mapTo(HashSet()) { it.lowercase(Locale.ROOT) }
        val flow = when {
            query.searchText.isNotBlank() -> dao.observeSearch(pattern)
            start != null && end != null -> dao.observeRange(start, end)
            else -> dao.observeAll()
        }

        return flow
            .map { entities ->
                val models = entities.map { it.toModel() }
                val filtered = if (allowedBrowsers.isEmpty()) {
                    models
                } else {
                    models.filter { it.sourceBrowser.lowercase(Locale.ROOT) in allowedBrowsers }
                }
                if (query.sortOrder == HistorySortOrder.OLDEST_FIRST) filtered.reversed() else filtered
            }
            .flowOn(ioDispatcher)
    }

    override suspend fun loadHistoryPage(query: HistoryQuery, offset: Int, limit: Int): List<HistoryRecord> {
        require(offset >= 0)
        require(limit in 1..2_000)
        val start = query.startUsecInclusive
        val end = query.endUsecExclusive
        val allowedBrowsers = query.sourceBrowsers.mapTo(HashSet()) { it.lowercase(Locale.ROOT) }
        val rows = when {
            query.searchText.isNotBlank() -> dao.loadSearchPage(
                "%${query.searchText.trim().lowercase(Locale.ROOT)}%",
                offset,
                limit,
            )
            start != null && end != null -> dao.loadRangePage(start, end, offset, limit)
            else -> dao.loadPage(offset, limit)
        }
        return rows.map { it.toModel() }.let { records ->
            if (allowedBrowsers.isEmpty()) records
            else records.filter { it.sourceBrowser.lowercase(Locale.ROOT) in allowedBrowsers }
        }.let { records ->
            if (query.sortOrder == HistorySortOrder.OLDEST_FIRST) records.reversed() else records
        }
    }

    override fun observeSummary(): Flow<SummarySnapshot> {
        return dao.observeSummary()
            .map { entity ->
                if (entity == null) SummaryCalculator.empty(0L)
                else entity.toModel(parseTopSites(entity.topSitesJson))
            }
            .flowOn(ioDispatcher)
    }

    override fun observeDirectoryCounts(): Flow<List<DayCount>> {
        return dao.observeDirectoryCounts()
            .map { rows ->
                rows.map { DayCount(it.year, it.month, it.day, it.recordCount) }
            }
            .flowOn(ioDispatcher)
    }

    override fun observeImportRuns(): Flow<List<ImportRun>> {
        return dao.observeImportRuns()
            .map { rows -> rows.map { it.toModel() } }
            .flowOn(ioDispatcher)
    }

    override suspend fun count(query: HistoryQuery): Long {
        val start = query.startUsecInclusive
        val end = query.endUsecExclusive
        return if (start != null && end != null) {
            dao.countRange(start, end)
        } else {
            dao.countAll()
        }
    }

    override suspend fun forEachRecord(
        query: HistoryQuery,
        pageSize: Int,
        block: suspend (List<HistoryRecord>) -> Unit,
    ) {
        val start = query.startUsecInclusive
        val end = query.endUsecExclusive
        val searchPattern = if (query.searchText.isNotBlank()) {
            "%${query.searchText.trim().lowercase(Locale.ROOT)}%"
        } else {
            null
        }
        val allowedBrowsers = query.sourceBrowsers.mapTo(HashSet()) { it.lowercase(Locale.ROOT) }
        val limit = pageSize.coerceAtLeast(1)
        var lastTs = Long.MIN_VALUE
        var lastId = Long.MIN_VALUE

        while (true) {
            val rows = when {
                searchPattern != null -> dao.loadSearchAfter(searchPattern, lastTs, lastId, limit)
                start != null && end != null -> dao.loadRangeAfter(start, end, lastTs, lastId, limit)
                else -> dao.loadAllAfter(lastTs, lastId, limit)
            }
            if (rows.isEmpty()) break

            val models = buildList(rows.size) {
                for (entity in rows) {
                    if (allowedBrowsers.isEmpty() || entity.sourceBrowser.lowercase(Locale.ROOT) in allowedBrowsers) {
                        add(entity.toModel())
                    }
                }
            }
            if (models.isNotEmpty()) block(models)
            if (rows.size < limit) break
            val last = rows.last()
            lastTs = last.visitedAtUsec
            lastId = last.id
        }
    }

    override suspend fun merge(
        records: List<HistoryRecord>,
        onProgress: suspend (processed: Int, merged: Int) -> Unit,
    ): MergeResult = mutationMutex.withLock {
        if (records.isEmpty()) return@withLock MergeResult(0, 0)
        val tolerance = settingsRepository.settings.first().nearDuplicateToleranceSeconds

        class Prepared(
            val entity: HistoryRecordEntity,
            val canonicalKey: String,
            val matchingKeys: Set<String>,
        )

        val prepared = ArrayList<Prepared>(records.size)
        val candidateKeys = HashSet<String>(records.size * (tolerance * 2 + 1).coerceAtLeast(1))
        for (record in records) {
            val entity = HistoryRecordEntity.from(record)
            val signature = DedupSignature.from(entity.url, entity.visitedAtUsec, entity.sourceBrowser)
            val keys = signature.matchingKeys(tolerance)
            candidateKeys.addAll(keys)
            prepared.add(Prepared(entity, signature.canonicalKey(), keys))
        }

        val existing = HashMap<String, HistoryRecordEntity>(candidateKeys.size)
        for (chunk in candidateKeys.chunked(SQLITE_BIND_CHUNK_SIZE)) {
            for (entity in dao.findByUniqueKeys(chunk)) {
                existing[entity.uniqueKey] = entity
            }
        }

        val working = HashMap<String, HistoryRecordEntity>(prepared.size)
        var inserted = 0
        var merged = 0

        for (item in prepared) {
            val matchKey = item.matchingKeys.firstOrNull { key ->
                working.containsKey(key) || existing.containsKey(key)
            }
            if (matchKey != null) {
                val base = working[matchKey] ?: existing[matchKey]!!
                val mergedModel = RecordMerger.merged(base.toModel(), item.entity.toModel())
                working[matchKey] = HistoryRecordEntity.from(mergedModel, id = base.id)
                merged++
            } else {
                working[item.canonicalKey] = item.entity
                inserted++
            }
        }

        val toUpdate = ArrayList<HistoryRecordEntity>()
        val toInsert = ArrayList<HistoryRecordEntity>()
        for (entity in working.values) {
            if (entity.id != 0L) toUpdate.add(entity) else toInsert.add(entity)
        }
        dao.upsertMerged(toUpdate, toInsert)
        onProgress(inserted, merged)
        MergeResult(inserted, merged)
    }

    override suspend fun delete(uniqueKeys: Set<String>): Int = mutationMutex.withLock {
        val count = dao.deleteByUniqueKeysChunked(uniqueKeys)
        if (count > 0) refreshDerivedData()
        count
    }

    override suspend fun deleteRange(startUsecInclusive: Long, endUsecExclusive: Long): Int = mutationMutex.withLock {
        val count = dao.deleteRange(startUsecInclusive, endUsecExclusive)
        if (count > 0) refreshDerivedData()
        count
    }

    override suspend fun deleteAll(): Int = mutationMutex.withLock {
        val count = dao.deleteAll()
        if (count > 0) refreshDerivedData()
        count
    }

    override suspend fun recordTimeRangeUsec(): RecordTimeRange? {
        val range = dao.recordTimeRange()
        val earliest = range.minUsec ?: return null
        val latest = range.maxUsec ?: return null
        return RecordTimeRange(earliestUsec = earliest, latestUsec = latest)
    }

    override suspend fun regenerateSummary(nowUsec: Long) {
        val total = dao.totalRecords()
        val snapshot = if (total == 0L) {
            SummaryCalculator.empty(nowUsec)
        } else {
            val range = dao.timeRange()
            val topSites = dao.topSites().map { TopSite(it.host, it.cnt) }
            SummaryCalculator.compute(
                totalRecords = total,
                earliestVisitUsec = range.minUsec ?: 0L,
                latestVisitUsec = range.maxUsec ?: 0L,
                topSites = topSites,
                generatedAtUsec = nowUsec,
            )
        }
        dao.upsertSummary(
            SummarySnapshotEntity(
                totalRecords = snapshot.totalRecords,
                averagePerDay = snapshot.averagePerDay,
                averagePerMonth = snapshot.averagePerMonth,
                averagePerYear = snapshot.averagePerYear,
                earliestVisitUsec = snapshot.earliestVisitUsec,
                latestVisitUsec = snapshot.latestVisitUsec,
                generatedAtUsec = snapshot.generatedAtUsec,
                topSitesJson = topSitesJson(snapshot.topSites),
            ),
        )
    }

    override suspend fun regenerateDirectoryCounts(zoneId: String) {
        val rows = dao.directoryCountRows()
        val entities = rows.mapNotNull { row ->
            val year = row.year.toIntOrNull() ?: return@mapNotNull null
            val month = row.month.toIntOrNull() ?: return@mapNotNull null
            val day = row.day.toIntOrNull() ?: return@mapNotNull null
            DirectoryCountEntity(year = year, month = month, day = day, recordCount = row.recordCount)
        }
        dao.replaceDirectoryCounts(entities)
    }

    override suspend fun recordImportRun(run: ImportRun): Long =
        dao.insertImportRun(ImportRunEntity.from(run))

    override suspend fun cancelInterruptedImportRuns(finishedAtUsec: Long): Int =
        dao.cancelInterruptedImportRuns(finishedAtUsec)

    override suspend fun refreshDerivedData() {
        val now = System.currentTimeMillis() * 1000L
        regenerateSummary(now)
        regenerateDirectoryCounts(java.time.ZoneId.systemDefault().id)
    }

    private fun topSitesJson(sites: List<TopSite>): String {
        val array = JSONArray()
        sites.forEach { site ->
            array.put(JSONObject().put("host", site.host).put("count", site.count))
        }
        return array.toString()
    }

    private fun parseTopSites(json: String): List<TopSite> {
        if (json.isBlank()) return emptyList()
        return buildList {
            val array = JSONArray(json)
            for (i in 0 until array.length()) {
                val obj = array.getJSONObject(i)
                add(TopSite(host = obj.getString("host"), count = obj.getLong("count")))
            }
        }
    }

    companion object {
        private const val SQLITE_BIND_CHUNK_SIZE = 900
    }
}
