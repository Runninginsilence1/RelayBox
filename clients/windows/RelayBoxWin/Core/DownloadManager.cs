using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;

namespace RelayBoxWin.Core;

public enum DownloadState
{
    Downloading,
    Completed,
    Failed,
    Cancelled
}

public sealed class DownloadRecord
{
    public string Id { get; set; } = "";
    public long MessageId { get; set; }
    public string ServerId { get; set; } = "";
    public string FileName { get; set; } = "";
    public string MimeType { get; set; } = "application/octet-stream";
    public DownloadState State { get; set; } = DownloadState.Downloading;
    public long ReceivedBytes { get; set; }
    public long TotalBytes { get; set; }
    public string? LocalPath { get; set; }
    public string? ErrorMessage { get; set; }
    public DateTime UpdatedAt { get; set; } = DateTime.UtcNow;

    public double Progress => TotalBytes > 0
        ? Math.Clamp((double)ReceivedBytes / TotalBytes, 0.0, 1.0)
        : (State == DownloadState.Completed ? 1.0 : 0.0);

    public string FormattedProgress => TotalBytes > 0
        ? $"{FormatBytes(ReceivedBytes)} / {FormatBytes(TotalBytes)} · {(int)(Progress * 100)}%"
        : FormatBytes(ReceivedBytes);

    public static string FormatBytes(long bytes)
    {
        if (bytes <= 0) return "0 B";
        string[] units = ["B", "KB", "MB", "GB"];
        double n = bytes;
        int i = 0;
        while (n >= 1024 && i < units.Length - 1) { n /= 1024; i++; }
        return i == 0 ? $"{(long)n} B" : $"{n:0.0} {units[i]}";
    }
}

public sealed class DownloadManager
{
    private readonly RelayBoxApi _api;
    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromHours(2) };
    private readonly string _historyPath;
    private readonly string _defaultDir;
    private readonly object _lock = new();
    private readonly List<DownloadRecord> _records = [];
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _active = new();

    public event Action? Changed;

    public DownloadManager(RelayBoxApi api)
    {
        _api = api;
        var appDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "RelayBox");
        Directory.CreateDirectory(appDir);
        _historyPath = Path.Combine(appDir, "downloads.json");
        _defaultDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        Directory.CreateDirectory(_defaultDir);
        LoadHistory();
    }

    public List<DownloadRecord> Snapshot()
    {
        lock (_lock) return _records.ToList();
    }

    public int ActiveCount
    {
        get { lock (_lock) return _records.Count(r => r.State == DownloadState.Downloading); }
    }

    public DownloadRecord? Find(string serverId, long messageId)
    {
        var key = $"{serverId}-{messageId}";
        lock (_lock) return _records.FirstOrDefault(r => r.Id == key);
    }

    public void StartDownload(ServerProfile server, RelayMessage msg, string? customDestPath = null, Action<string>? onCompleted = null)
    {
        var key = $"{server.Id}-{msg.Id}";
        if (_active.TryRemove(key, out var oldCts)) { oldCts.Cancel(); oldCts.Dispose(); }

        var safeName = string.IsNullOrWhiteSpace(msg.FileName) ? $"relaybox-{msg.Id}.bin" : msg.FileName;
        foreach (var c in Path.GetInvalidFileNameChars()) safeName = safeName.Replace(c, '_');

        var finalPath = customDestPath ?? GetUniqueDownloadPath(_defaultDir, safeName);
        var partPath = finalPath + ".part";
        long existingOffset = File.Exists(partPath) ? new FileInfo(partPath).Length : 0;

        var rec = new DownloadRecord
        {
            Id = key,
            MessageId = msg.Id,
            ServerId = server.Id,
            FileName = safeName,
            MimeType = msg.MimeType ?? "application/octet-stream",
            State = DownloadState.Downloading,
            ReceivedBytes = existingOffset,
            TotalBytes = msg.FileSize,
            LocalPath = finalPath,
            UpdatedAt = DateTime.UtcNow
        };
        Upsert(rec);

        var cts = new CancellationTokenSource();
        _active[key] = cts;
        var url = _api.FileUrl(server, msg.Id);

        _ = Task.Run(async () =>
        {
            try
            {
                await StreamDownloadAsync(url, partPath, finalPath, existingOffset, msg.FileSize, (got, total) =>
                {
                    lock (_lock)
                    {
                        var r = _records.FirstOrDefault(x => x.Id == key);
                        if (r != null)
                        {
                            r.ReceivedBytes = got;
                            if (total > 0) r.TotalBytes = total;
                            r.UpdatedAt = DateTime.UtcNow;
                        }
                    }
                    Changed?.Invoke();
                }, cts.Token);

                lock (_lock)
                {
                    var r = _records.FirstOrDefault(x => x.Id == key);
                    if (r != null)
                    {
                        r.State = DownloadState.Completed;
                        if (r.TotalBytes > 0) r.ReceivedBytes = r.TotalBytes;
                        r.LocalPath = finalPath;
                        r.ErrorMessage = null;
                        r.UpdatedAt = DateTime.UtcNow;
                    }
                }
                SaveHistory();
                Changed?.Invoke();
                onCompleted?.Invoke(finalPath);
            }
            catch (OperationCanceledException)
            {
                lock (_lock)
                {
                    var r = _records.FirstOrDefault(x => x.Id == key);
                    if (r != null && r.State == DownloadState.Downloading)
                    {
                        r.State = DownloadState.Cancelled;
                        r.ErrorMessage = "已暂停（支持断点续传）";
                        r.UpdatedAt = DateTime.UtcNow;
                    }
                }
                SaveHistory();
                Changed?.Invoke();
            }
            catch (Exception ex)
            {
                lock (_lock)
                {
                    var r = _records.FirstOrDefault(x => x.Id == key);
                    if (r != null)
                    {
                        r.State = DownloadState.Failed;
                        r.ErrorMessage = ex.Message;
                        r.UpdatedAt = DateTime.UtcNow;
                    }
                }
                SaveHistory();
                Changed?.Invoke();
            }
            finally
            {
                if (_active.TryRemove(key, out var c)) c.Dispose();
            }
        }, cts.Token);
    }

    public void Cancel(string id)
    {
        if (_active.TryRemove(id, out var cts))
        {
            cts.Cancel();
            cts.Dispose();
        }
        lock (_lock)
        {
            var r = _records.FirstOrDefault(x => x.Id == id);
            if (r != null && r.State == DownloadState.Downloading)
            {
                r.State = DownloadState.Cancelled;
                r.ErrorMessage = "已暂停（支持断点续传）";
                r.UpdatedAt = DateTime.UtcNow;
            }
        }
        SaveHistory();
        Changed?.Invoke();
    }

    public void Remove(string id)
    {
        Cancel(id);
        lock (_lock) _records.RemoveAll(r => r.Id == id);
        SaveHistory();
        Changed?.Invoke();
    }

    public void ClearCompleted()
    {
        lock (_lock) _records.RemoveAll(r => r.State == DownloadState.Completed);
        SaveHistory();
        Changed?.Invoke();
    }

    private async Task StreamDownloadAsync(
        string url,
        string partPath,
        string finalPath,
        long existingOffset,
        long expectedTotal,
        Action<long, long> onProgress,
        CancellationToken ct)
    {
        long offset = existingOffset;
        using var req = new HttpRequestMessage(HttpMethod.Get, url);
        if (offset > 0)
        {
            req.Headers.Range = new RangeHeaderValue(offset, null);
        }

        using var resp = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
        long total = expectedTotal;

        if (resp.StatusCode == HttpStatusCode.PartialContent)
        {
            if (resp.Content.Headers.ContentRange?.Length is long crLen && crLen > 0)
                total = crLen;
        }
        else if (resp.StatusCode == HttpStatusCode.OK)
        {
            offset = 0;
            if (File.Exists(partPath)) File.Delete(partPath);
            if (resp.Content.Headers.ContentLength is long cl && cl > 0)
                total = cl;
        }
        else if (resp.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable)
        {
            if (File.Exists(partPath)) File.Delete(partPath);
            throw new IOException("断点已失效，请点继续下载重试");
        }
        else
        {
            resp.EnsureSuccessStatusCode();
        }

        Directory.CreateDirectory(Path.GetDirectoryName(finalPath)!);
        await using (var src = await resp.Content.ReadAsStreamAsync(ct))
        await using (var dst = new FileStream(partPath, offset > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None, 64 * 1024, true))
        {
            var buf = new byte[64 * 1024];
            long got = offset;
            var lastEmit = DateTime.MinValue;
            int read;
            while ((read = await src.ReadAsync(buf, ct)) > 0)
            {
                await dst.WriteAsync(buf.AsMemory(0, read), ct);
                got += read;
                var now = DateTime.UtcNow;
                if ((now - lastEmit).TotalMilliseconds >= 120)
                {
                    lastEmit = now;
                    onProgress(got, total);
                }
            }
            onProgress(got, total);
        }

        if (File.Exists(finalPath)) File.Delete(finalPath);
        File.Move(partPath, finalPath);
    }

    private static string GetUniqueDownloadPath(string dir, string fileName)
    {
        var candidate = Path.Combine(dir, fileName);
        if (!File.Exists(candidate)) return candidate;
        var baseName = Path.GetFileNameWithoutExtension(fileName);
        var ext = Path.GetExtension(fileName);
        int i = 1;
        while (File.Exists(candidate))
        {
            candidate = Path.Combine(dir, $"{baseName} ({i}){ext}");
            i++;
        }
        return candidate;
    }

    private void Upsert(DownloadRecord rec)
    {
        lock (_lock)
        {
            var idx = _records.FindIndex(r => r.Id == rec.Id);
            if (idx >= 0) _records[idx] = rec;
            else _records.Insert(0, rec);
        }
        SaveHistory();
        Changed?.Invoke();
    }

    private void LoadHistory()
    {
        if (!File.Exists(_historyPath)) return;
        try
        {
            var json = File.ReadAllText(_historyPath);
            var list = JsonSerializer.Deserialize<List<DownloadRecord>>(json) ?? [];
            foreach (var r in list)
            {
                if (r.State == DownloadState.Downloading)
                {
                    r.State = DownloadState.Cancelled;
                    r.ErrorMessage = "上次下载未完成（可断点续传）";
                }
            }
            lock (_lock)
            {
                _records.Clear();
                _records.AddRange(list.OrderByDescending(r => r.UpdatedAt));
            }
        }
        catch { }
    }

    private void SaveHistory()
    {
        try
        {
            List<DownloadRecord> copy;
            lock (_lock) copy = _records.ToList();
            File.WriteAllText(_historyPath, JsonSerializer.Serialize(copy, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch { }
    }
}
