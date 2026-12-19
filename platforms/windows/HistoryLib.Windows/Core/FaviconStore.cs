using System.Collections.Concurrent;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;

namespace HistoryLib.Windows.Core;

public sealed class FaviconStore
{
    private const int MaxIconBytes = 512 * 1024;
    private const int MaxConcurrentFetches = 6;
    private static readonly TimeSpan NegativeCacheDuration = TimeSpan.FromHours(6);

    private readonly string _root;
    private readonly string _enabledFile;
    private readonly HttpClient _http;
    private readonly ConcurrentDictionary<string, string> _pathCache = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, DateTimeOffset> _negativeCache = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, Task<string?>> _inFlight = new(StringComparer.Ordinal);
    private readonly SemaphoreSlim _fetchSlots = new(MaxConcurrentFetches, MaxConcurrentFetches);
    private volatile bool _isEnabled;

    public FaviconStore() : this(null) { }

    public FaviconStore(string? baseDirectory)
    {
        var baseDir = string.IsNullOrWhiteSpace(baseDirectory)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HistoryLib")
            : baseDirectory;
        _root = Path.Combine(baseDir, "favicons");
        _enabledFile = Path.Combine(baseDir, "favicons.enabled");
        Directory.CreateDirectory(_root);
        _isEnabled = !File.Exists(_enabledFile) || File.ReadAllText(_enabledFile) != "0";
        _http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(5)
        };
    }

    public bool IsEnabled => _isEnabled;

    public void SetEnabled(bool enabled)
    {
        _isEnabled = enabled;
        var dir = Path.GetDirectoryName(_enabledFile);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        File.WriteAllText(_enabledFile, enabled ? "1" : "0");
    }

    public Task<string?> GetAsync(string url, CancellationToken cancellationToken = default)
    {
        if (!_isEnabled
            || !Uri.TryCreate(url, UriKind.Absolute, out var uri)
            || (uri.Scheme != "http" && uri.Scheme != "https")
            || string.IsNullOrWhiteSpace(uri.Host))
        {
            return Task.FromResult<string?>(null);
        }

        var host = uri.Host.Trim().ToLowerInvariant();
        if (_pathCache.TryGetValue(host, out var cachedPath))
        {
            if (File.Exists(cachedPath)) return Task.FromResult<string?>(cachedPath);
            _pathCache.TryRemove(host, out _);
        }

        if (_negativeCache.TryGetValue(host, out var retryAt))
        {
            if (DateTimeOffset.UtcNow < retryAt) return Task.FromResult<string?>(null);
            _negativeCache.TryRemove(host, out _);
        }

        var diskPath = Path.Combine(_root, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(host))).ToLowerInvariant() + ".ico");
        if (File.Exists(diskPath))
        {
            _pathCache[host] = diskPath;
            return Task.FromResult<string?>(diskPath);
        }

        var task = _inFlight.GetOrAdd(host, _ => FetchAndCacheAsync(host, uri.Scheme, diskPath, cancellationToken));
        return task;
    }

    private async Task<string?> FetchAndCacheAsync(string host, string scheme, string path, CancellationToken cancellationToken)
    {
        try
        {
            await _fetchSlots.WaitAsync(cancellationToken).ConfigureAwait(false);
            try
            {
                using var response = await _http.GetAsync(
                    $"{scheme}://{host}/favicon.ico",
                    HttpCompletionOption.ResponseHeadersRead,
                    cancellationToken
                ).ConfigureAwait(false);

                if (!response.IsSuccessStatusCode)
                {
                    _negativeCache[host] = DateTimeOffset.UtcNow + NegativeCacheDuration;
                    return null;
                }

                await using var source = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
                using var memory = new MemoryStream(4_096);
                var buffer = new byte[8_192];
                var total = 0;
                while (true)
                {
                    var read = await source.ReadAsync(buffer.AsMemory(0, buffer.Length), cancellationToken).ConfigureAwait(false);
                    if (read == 0) break;
                    total += read;
                    if (total > MaxIconBytes)
                    {
                        _negativeCache[host] = DateTimeOffset.UtcNow + NegativeCacheDuration;
                        return null;
                    }
                    memory.Write(buffer, 0, read);
                }

                if (total == 0)
                {
                    _negativeCache[host] = DateTimeOffset.UtcNow + NegativeCacheDuration;
                    return null;
                }

                Directory.CreateDirectory(_root);
                await File.WriteAllBytesAsync(path, memory.ToArray(), cancellationToken).ConfigureAwait(false);
                _pathCache[host] = path;
                return path;
            }
            finally
            {
                _fetchSlots.Release();
            }
        }
        catch
        {
            _negativeCache[host] = DateTimeOffset.UtcNow + NegativeCacheDuration;
            return null;
        }
        finally
        {
            _inFlight.TryRemove(host, out _);
        }
    }

    public void Clear()
    {
        _pathCache.Clear();
        _negativeCache.Clear();
        _inFlight.Clear();
        if (Directory.Exists(_root))
        {
            Directory.Delete(_root, true);
            Directory.CreateDirectory(_root);
        }
    }
}
