using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace HistoryLib.Windows.Core;

public sealed class HistoryStore
{
    private const int ExportChunkTargetRecords = 50_000;
    private const int StreamBufferSize = 64 * 1024;
    private const int MaxZipEntries = 10_000;
    private const long MaxZipExtractedBytes = 2L * 1024 * 1024 * 1024;
    private const string AppVersion = "1.4.1";

    private static readonly JsonSerializerOptions StorageJsonOptions = new() { WriteIndented = false };
    private static readonly JsonWriterOptions CompactWriterOptions = new() { Indented = false };
    private static readonly byte[] NewlineByte = [(byte)'\n'];

    private readonly string _file;
    private readonly object _gate = new();
    private List<HistoryRecord> _records = [];
    private Dictionary<string, HistoryRecord> _byUniqueKey = new(StringComparer.Ordinal);
    private HistoryRecord[] _snapshot = [];
    private Summary? _cachedSummary;

    public IReadOnlyList<HistoryRecord> Records => Volatile.Read(ref _snapshot);

    public HistoryStore() : this(null) { }

    public HistoryStore(string? storageFilePath)
    {
        _file = string.IsNullOrWhiteSpace(storageFilePath)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HistoryLib", "history.json")
            : storageFilePath;
        Load();
    }

    private void Load()
    {
        lock (_gate)
        {
            try
            {
                if (File.Exists(_file))
                {
                    using var stream = new FileStream(_file, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize);
                    _records = JsonSerializer.Deserialize<List<HistoryRecord>>(stream, StorageJsonOptions) ?? [];
                }
            }
            catch
            {
                _records = [];
            }

            _byUniqueKey = new Dictionary<string, HistoryRecord>(_records.Count, StringComparer.Ordinal);
            foreach (var record in _records)
            {
                if (!string.IsNullOrEmpty(record.UniqueKey))
                {
                    _byUniqueKey[record.UniqueKey] = record;
                }
            }
            PublishSnapshotLocked();
        }
    }

    private void SaveLocked()
    {
        var dir = Path.GetDirectoryName(_file);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tempFile = _file + ".tmp";
        using (var stream = new FileStream(tempFile, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize))
        {
            JsonSerializer.Serialize(stream, _records, StorageJsonOptions);
            stream.Flush();
        }
        File.Move(tempFile, _file, overwrite: true);
    }

    private void PublishSnapshotLocked()
    {
        Volatile.Write(ref _snapshot, _records.ToArray());
        _cachedSummary = null;
    }

    public Summary GetSummary()
    {
        lock (_gate)
        {
            if (_cachedSummary != null) return _cachedSummary;
            if (_records.Count == 0)
            {
                var empty = new Summary(0, 0, 0, 0, []);
                _cachedSummary = empty;
                return empty;
            }

            var firstDate = DateTime.MaxValue;
            var lastDate = DateTime.MinValue;
            var hostCounts = new Dictionary<string, int>(StringComparer.Ordinal);

            foreach (var record in _records)
            {
                var date = record.VisitedAt.Date;
                if (date < firstDate) firstDate = date;
                if (date > lastDate) lastDate = date;

                var host = ExtractLowercasedHost(record.Url) ?? "(unknown)";
                hostCounts.TryGetValue(host, out var current);
                hostCounts[host] = current + 1;
            }

            var days = Math.Max(1, (lastDate - firstDate).Days + 1);
            var months = Math.Max(1, (lastDate.Year - firstDate.Year) * 12 + lastDate.Month - firstDate.Month + 1);
            var years = Math.Max(1, lastDate.Year - firstDate.Year + 1);
            var top = hostCounts
                .OrderByDescending(kv => kv.Value)
                .ThenBy(kv => kv.Key, StringComparer.Ordinal)
                .Take(10)
                .Select(kv => (Host: kv.Key, Count: kv.Value))
                .ToArray();

            var summary = new Summary(_records.Count, (double)_records.Count / days, (double)_records.Count / months, (double)_records.Count / years, top);
            _cachedSummary = summary;
            return summary;
        }
    }

    public IReadOnlyList<HistoryRecord> Search(string query)
    {
        var snapshot = Records;
        if (string.IsNullOrWhiteSpace(query)) return snapshot;
        var term = query.Trim();
        var results = new List<HistoryRecord>();
        foreach (var record in snapshot)
        {
            if (record.Url.Contains(term, StringComparison.OrdinalIgnoreCase)
                || record.Title.Contains(term, StringComparison.OrdinalIgnoreCase))
            {
                results.Add(record);
            }
        }
        return results;
    }

    public void Delete(HistoryRecord record)
    {
        lock (_gate)
        {
            if (_byUniqueKey.Remove(record.UniqueKey, out var existing))
            {
                _records.Remove(existing);
                PublishSnapshotLocked();
                SaveLocked();
            }
        }
    }

    public void Clear()
    {
        lock (_gate)
        {
            _records.Clear();
            _byUniqueKey.Clear();
            PublishSnapshotLocked();
            SaveLocked();
        }
    }

    public async Task<ImportReport> ImportAsync(string path, CancellationToken cancellationToken = default, string? password = null)
    {
        if (File.Exists(path) && Path.GetExtension(path).Equals(".hlz", StringComparison.OrdinalIgnoreCase))
        {
            var isEncrypted = false;
            await using (var probe = File.OpenRead(path))
            {
                var magic = new byte[6];
                var read = await probe.ReadAsync(magic.AsMemory(0, 6), cancellationToken);
                isEncrypted = read == 6 && Encoding.ASCII.GetString(magic) == "HLZENC";
            }

            if (isEncrypted)
            {
                if (string.IsNullOrEmpty(password)) throw new InvalidDataException("This archive is password protected.");
                var decryptedPath = Path.Combine(Path.GetTempPath(), "historylib-dec-" + Guid.NewGuid().ToString("N") + ".hlz");
                try
                {
                    await using (var encStream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize))
                    await using (var decStream = new FileStream(decryptedPath, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize))
                    {
                        HlzEncryption.DecryptStream(encStream, decStream, password, cancellationToken);
                    }
                    return await ImportAsync(decryptedPath, cancellationToken);
                }
                finally
                {
                    try { File.Delete(decryptedPath); } catch { }
                }
            }
        }

        if (File.Exists(path) && (Path.GetExtension(path).Equals(".zip", StringComparison.OrdinalIgnoreCase)
            || Path.GetExtension(path).Equals(".hlz", StringComparison.OrdinalIgnoreCase)))
        {
            var temp = Path.Combine(Path.GetTempPath(), "historylib-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            try
            {
                ExtractZipSafely(path, temp, cancellationToken);
                ValidateHlzDirectory(temp);
                return await ImportAsync(temp, cancellationToken);
            }
            finally
            {
                try { Directory.Delete(temp, true); } catch { }
            }
        }

        var files = File.Exists(path)
            ? [path]
            : Directory.Exists(path)
                ? Directory.EnumerateFiles(path, "*.json", SearchOption.AllDirectories)
                    .Concat(Directory.EnumerateFiles(path, "*.jsonl", SearchOption.AllDirectories))
                    .ToArray()
                : [];

        var errors = new List<string>();
        var imported = 0;
        var merged = 0;
        var skipped = 0;
        var validFiles = 0;
        var format = "Unknown";
        var nowUsec = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000L;

        foreach (var file in files)
        {
            cancellationToken.ThrowIfCancellationRequested();
            try
            {
                var fileName = Path.GetFileName(file);
                if (file.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase))
                {
                    format = "HistoryLib";
                    validFiles++;
                    var pending = new List<PendingEntry>(1_000);
                    await using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize);
                    using var reader = new StreamReader(stream, Encoding.UTF8);
                    while (true)
                    {
                        cancellationToken.ThrowIfCancellationRequested();
                        var line = await reader.ReadLineAsync(cancellationToken);
                        if (line == null) break;
                        if (string.IsNullOrWhiteSpace(line)) continue;
                        using var lineDoc = JsonDocument.Parse(line);
                        var e = lineDoc.RootElement;
                        if (!e.TryGetProperty("u", out var u) || !e.TryGetProperty("ts", out var ts) || !TryGetInt64(ts, out var t))
                        {
                            skipped++;
                            continue;
                        }
                        var url = u.GetString()?.Trim();
                        if (string.IsNullOrWhiteSpace(url))
                        {
                            skipped++;
                            continue;
                        }
                        var browser = GetString(e, "sb");
                        if (string.IsNullOrWhiteSpace(browser)) browser = "Safari";
                        pending.Add(new PendingEntry(url, t, GetString(e, "t"), GetInt(e, "vc", 1), browser, fileName));
                        if (pending.Count >= 1_000)
                        {
                            FlushPending(pending, nowUsec, ref imported, ref merged);
                        }
                    }
                    FlushPending(pending, nowUsec, ref imported, ref merged);
                    continue;
                }

                await using var jsonStream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize);
                using var doc = await JsonDocument.ParseAsync(jsonStream, cancellationToken: cancellationToken);
                var root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }
                JsonElement entries;
                if (root.TryGetProperty("metadata", out var meta)
                    && meta.TryGetProperty("browser_name", out var bn)
                    && bn.GetString()?.Equals("Safari", StringComparison.OrdinalIgnoreCase) == true
                    && root.TryGetProperty("history", out var safari))
                {
                    format = "Safari";
                    entries = safari;
                }
                else if (root.TryGetProperty("Browser History", out var chrome))
                {
                    format = "Chrome Takeout";
                    entries = chrome;
                }
                else if (root.TryGetProperty("records", out var own))
                {
                    format = "HistoryLib";
                    entries = own;
                }
                else
                {
                    continue;
                }

                validFiles++;
                var browserName = format == "Safari" ? "Safari" : format.StartsWith("Chrome", StringComparison.Ordinal) ? "Chrome" : "HistoryLib";
                var batch = new List<PendingEntry>(1_000);
                foreach (var e in entries.EnumerateArray())
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    if (!e.TryGetProperty("url", out var urlNode) || !e.TryGetProperty("time_usec", out var timeNode) || !TryGetInt64(timeNode, out var time))
                    {
                        skipped++;
                        continue;
                    }
                    var url = urlNode.GetString()?.Trim();
                    if (string.IsNullOrWhiteSpace(url))
                    {
                        skipped++;
                        continue;
                    }
                    batch.Add(new PendingEntry(url, time, GetString(e, "title"), GetInt(e, "visit_count", 1), browserName, fileName));
                    if (batch.Count >= 1_000)
                    {
                        FlushPending(batch, nowUsec, ref imported, ref merged);
                    }
                }
                FlushPending(batch, nowUsec, ref imported, ref merged);
            }
            catch (Exception ex)
            {
                errors.Add(Path.GetFileName(file) + ": " + ex.Message);
            }
        }

        if (imported > 0 || merged > 0)
        {
            lock (_gate)
            {
                PublishSnapshotLocked();
                SaveLocked();
            }
        }

        return new(format, files.Length, validFiles, imported, merged, skipped, errors);
    }

    public Task ExportSafariAsync(string path)
    {
        return Task.Run(() =>
        {
            var records = Records.OrderBy(x => x.VisitedAtUsec).ToArray();
            var exportTimeUsec = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000L;
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);

            using var stream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize);
            using var writer = new Utf8JsonWriter(stream, CompactWriterOptions);
            writer.WriteStartObject();
            writer.WriteStartObject("metadata");
            writer.WriteString("browser_name", "Safari");
            writer.WriteString("data_type", "history");
            writer.WriteNumber("schema_version", 1);
            writer.WriteNumber("export_time_usec", exportTimeUsec);
            writer.WriteEndObject();
            writer.WriteStartArray("history");
            foreach (var x in records)
            {
                writer.WriteStartObject();
                writer.WriteString("url", x.Url);
                writer.WriteString("title", x.Title);
                writer.WriteNumber("time_usec", x.VisitedAtUsec);
                writer.WriteNumber("visit_count", Math.Max(1, x.VisitCount));
                writer.WriteEndObject();
            }
            writer.WriteEndArray();
            writer.WriteEndObject();
            writer.Flush();
        });
    }

    public Task ExportHistoryLibAsync(string path, string? password = null)
    {
        return Task.Run(() =>
        {
            var temp = Path.Combine(Path.GetTempPath(), "historylib-export-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(temp);
            try
            {
                var records = Records.OrderBy(x => x.VisitedAtUsec).ToArray();
                var chunksDir = Path.Combine(temp, "chunks");
                var indexesDir = Path.Combine(temp, "indexes");
                Directory.CreateDirectory(chunksDir);
                Directory.CreateDirectory(indexesDir);

                var chunkIndexList = new List<object>();
                var yearCounts = new SortedDictionary<int, long>();
                var monthCounts = new SortedDictionary<string, long>(StringComparer.Ordinal);
                var dayCounts = new SortedDictionary<string, long>(StringComparer.Ordinal);

                long globalMinTs = long.MaxValue;
                long globalMaxTs = long.MinValue;
                var chunkId = 0;

                for (var offset = 0; offset < records.Length; offset += ExportChunkTargetRecords)
                {
                    chunkId++;
                    var count = Math.Min(ExportChunkTargetRecords, records.Length - offset);
                    var chunkFileName = $"{chunkId:D8}.jsonl";
                    var chunkFullPath = Path.Combine(chunksDir, chunkFileName);
                    long chunkMinTs = long.MaxValue;
                    long chunkMaxTs = long.MinValue;

                    using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                    using (var chunkStream = new FileStream(chunkFullPath, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize))
                    {
                        using var lineStream = new MemoryStream(512);
                        for (var i = offset; i < offset + count; i++)
                        {
                            var x = records[i];
                            if (x.VisitedAtUsec < globalMinTs) globalMinTs = x.VisitedAtUsec;
                            if (x.VisitedAtUsec > globalMaxTs) globalMaxTs = x.VisitedAtUsec;
                            if (x.VisitedAtUsec < chunkMinTs) chunkMinTs = x.VisitedAtUsec;
                            if (x.VisitedAtUsec > chunkMaxTs) chunkMaxTs = x.VisitedAtUsec;

                            var utcDate = DateTimeOffset.FromUnixTimeSeconds(FloorDiv(x.VisitedAtUsec, 1_000_000L)).UtcDateTime;
                            var dayKey = $"{utcDate.Year:D4}-{utcDate.Month:D2}-{utcDate.Day:D2}";
                            var monthKey = $"{utcDate.Year:D4}-{utcDate.Month:D2}";
                            yearCounts[utcDate.Year] = yearCounts.GetValueOrDefault(utcDate.Year) + 1;
                            monthCounts[monthKey] = monthCounts.GetValueOrDefault(monthKey) + 1;
                            dayCounts[dayKey] = dayCounts.GetValueOrDefault(dayKey) + 1;

                            lineStream.SetLength(0);
                            using (var writer = new Utf8JsonWriter(lineStream, CompactWriterOptions))
                            {
                                writer.WriteStartObject();
                                writer.WriteString("u", x.Url);
                                writer.WriteNumber("ts", x.VisitedAtUsec);
                                writer.WriteString("t", x.Title);
                                writer.WriteNumber("vc", Math.Max(1, x.VisitCount));
                                writer.WriteString("uk", x.UniqueKey);
                                writer.WriteString("sb", x.SourceBrowser);
                                writer.WriteNumber("ia", x.ImportedAtUsec);
                                writer.WriteNumber("rt", x.RawTimeUsec);
                                if (!string.IsNullOrEmpty(x.SourceFileName)) writer.WriteString("sf", x.SourceFileName);
                                writer.WriteEndObject();
                                writer.Flush();
                            }
                            lineStream.Write(NewlineByte);
                            var buf = lineStream.GetBuffer();
                            var len = (int)lineStream.Length;
                            chunkStream.Write(buf, 0, len);
                            hasher.AppendData(buf, 0, len);
                        }
                    }

                    var sha = Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant();
                    chunkIndexList.Add(new
                    {
                        id = chunkId,
                        path = "chunks/" + chunkFileName,
                        record_count = count,
                        min_ts = chunkMinTs,
                        max_ts = chunkMaxTs,
                        sha256 = sha
                    });
                }

                WriteJsonFile(Path.Combine(indexesDir, "chunks.json"), chunkIndexList);
                WriteJsonFile(Path.Combine(indexesDir, "years.json"), yearCounts.Select(kv => new { year = kv.Key, record_count = kv.Value }).ToArray());
                WriteJsonFile(Path.Combine(indexesDir, "months.json"), monthCounts.Select(kv => new { month = kv.Key, record_count = kv.Value }).ToArray());
                WriteJsonFile(Path.Combine(indexesDir, "days.json"), dayCounts.Select(kv => new { day = kv.Key, record_count = kv.Value }).ToArray());

                var manifest = new
                {
                    format = "historylib",
                    format_version = 1,
                    created_at_usec = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000L,
                    app_name = "HistoryLib",
                    app_version = AppVersion,
                    record_schema = "hl_record_v1",
                    record_count = records.Length,
                    chunk_count = chunkId,
                    time_range_usec = records.Length == 0 ? null : new { min = globalMinTs, max = globalMaxTs },
                    chunk_encoding = "jsonl",
                    chunk_target_records = ExportChunkTargetRecords,
                    feature_flags = new[] { "prebuilt_time_indexes_v1" },
                    indexes = new
                    {
                        chunks = "indexes/chunks.json",
                        years = "indexes/years.json",
                        months = "indexes/months.json",
                        days = "indexes/days.json"
                    }
                };
                WriteJsonFile(Path.Combine(temp, "manifest.json"), manifest);

                var dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);

                var plainPath = Path.Combine(Path.GetTempPath(), "historylib-plain-" + Guid.NewGuid().ToString("N") + ".hlz");
                try
                {
                    ZipFile.CreateFromDirectory(temp, plainPath, CompressionLevel.Optimal, false);
                    if (string.IsNullOrEmpty(password))
                    {
                        File.Move(plainPath, path, overwrite: true);
                    }
                    else
                    {
                        using var plainStream = new FileStream(plainPath, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize);
                        using var outStream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize);
                        HlzEncryption.EncryptStream(plainStream, outStream, password);
                    }
                }
                finally
                {
                    try { if (File.Exists(plainPath)) File.Delete(plainPath); } catch { }
                }
            }
            finally
            {
                try { Directory.Delete(temp, true); } catch { }
            }
        });
    }

    private readonly record struct PendingEntry(string Url, long TimeUsec, string Title, int VisitCount, string Browser, string SourceFile);

    private void FlushPending(List<PendingEntry> pending, long nowUsec, ref int imported, ref int merged)
    {
        if (pending.Count == 0) return;
        lock (_gate)
        {
            foreach (var entry in pending)
            {
                var normalizedUrl = Normalize(entry.Url);
                var normalizedBrowser = entry.Browser.Trim().ToLowerInvariant();
                var visitedSec = FloorDiv(entry.TimeUsec, 1_000_000L);
                var canonicalKey = $"{normalizedUrl}|{visitedSec}|{normalizedBrowser}";

                HistoryRecord? existing = null;
                if (_byUniqueKey.TryGetValue(canonicalKey, out existing)
                    || _byUniqueKey.TryGetValue($"{normalizedUrl}|{visitedSec - 1}|{normalizedBrowser}", out existing)
                    || _byUniqueKey.TryGetValue($"{normalizedUrl}|{visitedSec + 1}|{normalizedBrowser}", out existing))
                {
                    existing.VisitCount += Math.Max(1, entry.VisitCount);
                    if (string.IsNullOrEmpty(existing.Title)) existing.Title = entry.Title;
                    merged++;
                }
                else
                {
                    var record = new HistoryRecord
                    {
                        UniqueKey = canonicalKey,
                        Url = entry.Url,
                        Title = entry.Title,
                        VisitedAtUsec = entry.TimeUsec,
                        RawTimeUsec = entry.TimeUsec,
                        VisitCount = Math.Max(1, entry.VisitCount),
                        SourceBrowser = entry.Browser,
                        SourceFileName = entry.SourceFile,
                        ImportedAtUsec = nowUsec
                    };
                    _records.Add(record);
                    _byUniqueKey[canonicalKey] = record;
                    imported++;
                }
            }
        }
        pending.Clear();
    }

    private static void ExtractZipSafely(string archivePath, string destinationDir, CancellationToken cancellationToken)
    {
        var fullRoot = Path.GetFullPath(destinationDir);
        var rootPrefix = fullRoot.EndsWith(Path.DirectorySeparatorChar)
            ? fullRoot
            : fullRoot + Path.DirectorySeparatorChar;
        var seenEntries = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long totalExtracted = 0;
        var entryCount = 0;

        using var archive = ZipFile.OpenRead(archivePath);
        foreach (var entry in archive.Entries)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (++entryCount > MaxZipEntries)
            {
                throw new InvalidDataException("Archive contains too many entries.");
            }
            var normalized = entry.FullName.Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar);
            var targetPath = Path.GetFullPath(Path.Combine(fullRoot, normalized));
            if (!targetPath.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("Archive contains a path outside the destination directory.");
            }
            if (string.IsNullOrEmpty(entry.Name))
            {
                Directory.CreateDirectory(targetPath);
                continue;
            }
            if (!seenEntries.Add(targetPath))
            {
                throw new InvalidDataException("Archive contains duplicate entry: " + entry.FullName);
            }
            var parent = Path.GetDirectoryName(targetPath);
            if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);

            using var source = entry.Open();
            using var destination = new FileStream(targetPath, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize);
            var buffer = new byte[StreamBufferSize];
            while (true)
            {
                var read = source.Read(buffer, 0, buffer.Length);
                if (read == 0) break;
                totalExtracted += read;
                if (totalExtracted > MaxZipExtractedBytes)
                {
                    throw new InvalidDataException("Archive exceeds maximum allowed extracted size.");
                }
                destination.Write(buffer, 0, read);
            }
        }
    }

    private static void ValidateHlzDirectory(string root)
    {
        var manifestPath = Path.Combine(root, "manifest.json");
        if (!File.Exists(manifestPath)) return;
        using var manifestStream = File.OpenRead(manifestPath);
        using var manifest = JsonDocument.Parse(manifestStream);
        var m = manifest.RootElement;
        if (!m.TryGetProperty("format", out var f)
            || !string.Equals(f.GetString(), "historylib", StringComparison.OrdinalIgnoreCase)
            || !m.TryGetProperty("format_version", out var v)
            || v.GetInt32() != 1)
        {
            throw new InvalidDataException("Unsupported HistoryLib archive.");
        }

        var indexPath = Path.Combine(root, "indexes", "chunks.json");
        if (!File.Exists(indexPath))
        {
            throw new InvalidDataException("HistoryLib archive is missing its chunk index.");
        }
        using var indexStream = File.OpenRead(indexPath);
        using var index = JsonDocument.Parse(indexStream);
        var chunks = index.RootElement.EnumerateArray().ToArray();
        var expected = m.TryGetProperty("chunk_count", out var cc) ? cc.GetInt32() : -1;
        if (expected != chunks.Length)
        {
            throw new InvalidDataException("HistoryLib chunk count is inconsistent.");
        }

        long records = 0;
        var ids = new HashSet<int>();
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var fullRoot = Path.GetFullPath(root);
        var rootPrefix = fullRoot.EndsWith(Path.DirectorySeparatorChar) ? fullRoot : fullRoot + Path.DirectorySeparatorChar;

        foreach (var c in chunks)
        {
            var id = c.GetProperty("id").GetInt32();
            var rel = c.GetProperty("path").GetString() ?? "";
            if (id < 1 || !ids.Add(id) || !paths.Add(rel))
            {
                throw new InvalidDataException("HistoryLib chunk index is not contiguous.");
            }
            var full = Path.GetFullPath(Path.Combine(fullRoot, rel.Replace('/', Path.DirectorySeparatorChar)));
            if (!full.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase) || !File.Exists(full))
            {
                throw new InvalidDataException("HistoryLib chunk path is invalid.");
            }

            string sha;
            using (var hashStream = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize))
            {
                sha = Convert.ToHexString(SHA256.HashData(hashStream)).ToLowerInvariant();
            }
            if (!string.Equals(sha, c.GetProperty("sha256").GetString(), StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("HistoryLib chunk checksum mismatch.");
            }

            long chunkRecords = 0;
            foreach (var line in File.ReadLines(full))
            {
                if (string.IsNullOrWhiteSpace(line))
                {
                    throw new InvalidDataException("HistoryLib chunk contains a blank line.");
                }
                using var record = JsonDocument.Parse(line);
                if (!record.RootElement.TryGetProperty("u", out var u)
                    || string.IsNullOrWhiteSpace(u.GetString())
                    || !record.RootElement.TryGetProperty("ts", out var ts)
                    || !TryGetInt64(ts, out _))
                {
                    throw new InvalidDataException("HistoryLib chunk contains an invalid record.");
                }
                chunkRecords++;
            }
            if (chunkRecords != c.GetProperty("record_count").GetInt64())
            {
                throw new InvalidDataException("HistoryLib chunk record count is inconsistent.");
            }
            records += chunkRecords;
        }

        if (ids.Count > 0 && !ids.SetEquals(Enumerable.Range(1, ids.Count)))
        {
            throw new InvalidDataException("HistoryLib chunk ids are not contiguous.");
        }
        if (m.TryGetProperty("record_count", out var rc) && rc.GetInt64() != records)
        {
            throw new InvalidDataException("HistoryLib record count is inconsistent.");
        }
    }

    private static void WriteJsonFile<T>(string path, T value)
    {
        using var stream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, StreamBufferSize);
        JsonSerializer.Serialize(stream, value, StorageJsonOptions);
    }

    private static string? ExtractLowercasedHost(string rawUrl)
    {
        var span = rawUrl.AsSpan().Trim();
        var delim = span.IndexOf("://", StringComparison.Ordinal);
        if (delim > 0)
        {
            var scheme = span[..delim];
            if (scheme.Equals("http", StringComparison.OrdinalIgnoreCase)
                || scheme.Equals("https", StringComparison.OrdinalIgnoreCase))
            {
                var authority = span[(delim + 3)..];
                var pathIdx = authority.IndexOfAny('/', '?', '#');
                if (pathIdx >= 0) authority = authority[..pathIdx];

                var safe = true;
                var colonIdx = -1;
                for (var i = 0; i < authority.Length; i++)
                {
                    var ch = authority[i];
                    if (ch == '@' || ch == '[' || ch == ']' || ch == '%' || ch == '\\' || ch <= ' ' || ch >= 0x7F)
                    {
                        safe = false;
                        break;
                    }
                    if (ch == ':')
                    {
                        if (colonIdx >= 0) { safe = false; break; }
                        colonIdx = i;
                    }
                }
                if (safe)
                {
                    var hostSpan = colonIdx >= 0 ? authority[..colonIdx] : authority;
                    if (hostSpan.Length > 0)
                    {
                        var portValid = true;
                        if (colonIdx >= 0)
                        {
                            for (var i = colonIdx + 1; i < authority.Length; i++)
                            {
                                if (authority[i] < '0' || authority[i] > '9') { portValid = false; break; }
                            }
                        }
                        if (portValid)
                        {
                            return hostSpan.ToString().ToLowerInvariant();
                        }
                    }
                }
            }
        }

        return Uri.TryCreate(span.ToString(), UriKind.Absolute, out var uri) && !string.IsNullOrWhiteSpace(uri.Host)
            ? uri.Host.Trim().ToLowerInvariant()
            : null;
    }

    private static string Normalize(string url)
    {
        var trimmed = url.Trim();
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var u))
        {
            return trimmed.ToLowerInvariant();
        }
        var b = new UriBuilder(u) { Fragment = "" };
        if ((string.Equals(u.Scheme, "http", StringComparison.OrdinalIgnoreCase) && u.Port == 80)
            || (string.Equals(u.Scheme, "https", StringComparison.OrdinalIgnoreCase) && u.Port == 443))
        {
            b.Port = -1;
        }
        if (string.IsNullOrEmpty(b.Path))
        {
            b.Path = "/";
        }
        else if (b.Path.Length > 1 && b.Path.EndsWith('/'))
        {
            b.Path = b.Path.TrimEnd('/');
            if (string.IsNullOrEmpty(b.Path)) b.Path = "/";
        }
        return b.Uri.AbsoluteUri;
    }

    private static long FloorDiv(long value, long divisor)
    {
        var q = value / divisor;
        var r = value % divisor;
        if (r != 0 && (r < 0) != (divisor < 0)) q--;
        return q;
    }

    private static bool TryGetInt64(JsonElement element, out long value)
    {
        if (element.ValueKind == JsonValueKind.Number && element.TryGetInt64(out value)) return true;
        return long.TryParse(element.ToString(), out value);
    }

    private static string GetString(JsonElement e, string name) =>
        e.TryGetProperty(name, out var n) && n.ValueKind == JsonValueKind.String ? n.GetString() ?? "" : "";

    private static int GetInt(JsonElement e, string name, int defaultValue) =>
        e.TryGetProperty(name, out var n)
            ? (n.ValueKind == JsonValueKind.Number && n.TryGetInt32(out var iv) ? iv : (int.TryParse(n.ToString(), out var pv) ? pv : defaultValue))
            : defaultValue;
}
