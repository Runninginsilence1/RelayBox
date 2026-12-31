using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace RelayBoxWin.Core;

public sealed class RelayBoxApi
{
    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromMinutes(10) };
    private readonly HttpClient _pingHttp = new() { Timeout = TimeSpan.FromMilliseconds(700) };

    public async Task<ServerPing> PingAsync(string host, int port, CancellationToken ct = default)
    {
        var resp = await _pingHttp.GetAsync($"http://{host}:{port}/api/ping", ct);
        resp.EnsureSuccessStatusCode();
        var json = await resp.Content.ReadAsStringAsync(ct);
        return JsonSerializer.Deserialize<ServerPing>(json) ?? throw new InvalidOperationException("Invalid ping");
    }

    public async Task<ServerProfile?> FindReachableServerAsync(IEnumerable<ServerProfile> profiles, CancellationToken ct = default)
    {
        var list = profiles.ToList();
        if (list.Count == 0) return null;

        var tasks = list.Select(async p =>
        {
            try
            {
                var ping = await PingAsync(p.Host, p.Port, ct);
                return ping.ServerId == p.Id ? p : null;
            }
            catch
            {
                return null;
            }
        }).ToList();

        while (tasks.Count > 0)
        {
            var finished = await Task.WhenAny(tasks);
            tasks.Remove(finished);
            var found = await finished;
            if (found != null) return found;
        }
        return null;
    }

    public async Task<MessagesPage> ListMessagesAsync(ServerProfile profile, long beforeId = 0, long afterId = 0, int limit = 50, CancellationToken ct = default)
    {
        var sb = new StringBuilder($"{profile.BaseUrl}/api/messages?limit={limit}");
        if (beforeId > 0) sb.Append($"&before_id={beforeId}");
        if (afterId > 0) sb.Append($"&after_id={afterId}");

        using var req = new HttpRequestMessage(HttpMethod.Get, sb.ToString());
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", profile.Token);
        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
        var json = await resp.Content.ReadAsStringAsync(ct);
        return JsonSerializer.Deserialize<MessagesPage>(json) ?? new MessagesPage();
    }

    public async Task<RelayMessage> SendTextAsync(ServerProfile profile, string text, string deviceName, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { text, device_name = deviceName });
        using var req = new HttpRequestMessage(HttpMethod.Post, $"{profile.BaseUrl}/api/messages/text");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", profile.Token);
        req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
        var json = await resp.Content.ReadAsStringAsync(ct);
        return JsonSerializer.Deserialize<RelayMessage>(json)!;
    }

    public async Task<RelayMessage> UploadStreamAsync(
        ServerProfile profile,
        Stream stream,
        long length,
        string fileName,
        string mimeType,
        string deviceName,
        Action<double>? onProgress = null,
        CancellationToken ct = default)
    {
        using var form = new MultipartFormDataContent();
        form.Add(new StringContent(deviceName, Encoding.UTF8), "device_name");
        var fileContent = new ProgressStreamContent(stream, length, onProgress);
        fileContent.Headers.ContentType = MediaTypeHeaderValue.Parse(string.IsNullOrWhiteSpace(mimeType) ? "application/octet-stream" : mimeType);
        form.Add(fileContent, "file", fileName);

        using var req = new HttpRequestMessage(HttpMethod.Post, $"{profile.BaseUrl}/api/messages/file");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", profile.Token);
        req.Content = form;

        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
        var json = await resp.Content.ReadAsStringAsync(ct);
        return JsonSerializer.Deserialize<RelayMessage>(json)!;
    }

    public async Task<RelayMessage> SetPinnedAsync(ServerProfile profile, long id, bool pinned, CancellationToken ct = default)
    {
        var payload = JsonSerializer.Serialize(new { pinned });
        using var req = new HttpRequestMessage(HttpMethod.Patch, $"{profile.BaseUrl}/api/messages/{id}/pin");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", profile.Token);
        req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
        var json = await resp.Content.ReadAsStringAsync(ct);
        return JsonSerializer.Deserialize<RelayMessage>(json)!;
    }

    public async Task DeleteMessageAsync(ServerProfile profile, long id, CancellationToken ct = default)
    {
        using var req = new HttpRequestMessage(HttpMethod.Delete, $"{profile.BaseUrl}/api/messages/{id}");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", profile.Token);
        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();
    }

    public async Task<byte[]> DownloadBytesAsync(string url, CancellationToken ct = default)
    {
        return await _http.GetByteArrayAsync(url, ct);
    }

    public async Task DownloadToFileAsync(ServerProfile profile, long id, string destPath, CancellationToken ct = default)
    {
        using var resp = await _http.GetAsync(FileUrl(profile, id), HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();
        await using var src = await resp.Content.ReadAsStreamAsync(ct);
        await using var dst = File.Create(destPath);
        await src.CopyToAsync(dst, 64 * 1024, ct);
    }

    public string FileUrl(ServerProfile profile, long id, bool download = false)
    {
        var dl = download ? "&download=1" : "";
        return $"{profile.BaseUrl}/api/files/{id}?token={Uri.EscapeDataString(profile.Token)}{dl}";
    }

    public string ThumbUrl(ServerProfile profile, long id)
        => $"{profile.BaseUrl}/api/files/{id}/thumb?token={Uri.EscapeDataString(profile.Token)}";

    public Uri WebSocketUri(ServerProfile profile, string deviceName)
        => new($"ws://{profile.Host}:{profile.Port}/api/ws?token={Uri.EscapeDataString(profile.Token)}&device={Uri.EscapeDataString(deviceName)}");

    private sealed class ProgressStreamContent(Stream stream, long totalLength, Action<double>? onProgress) : HttpContent
    {
        protected override async Task SerializeToStreamAsync(Stream target, TransportContext? context)
        {
            var buffer = new byte[64 * 1024];
            long sent = 0;
            int read;
            while ((read = await stream.ReadAsync(buffer)) > 0)
            {
                await target.WriteAsync(buffer.AsMemory(0, read));
                sent += read;
                if (totalLength > 0)
                {
                    onProgress?.Invoke(Math.Clamp((double)sent / totalLength, 0.0, 1.0));
                }
            }
        }

        protected override bool TryComputeLength(out long length)
        {
            if (totalLength >= 0)
            {
                length = totalLength;
                return true;
            }
            length = 0;
            return false;
        }
    }
}
