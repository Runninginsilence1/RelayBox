using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace RelayBoxWin.Core;

public sealed class RelayBoxClient : IDisposable
{
    public RelayBoxApi Api { get; } = new();
    public DownloadManager Downloads { get; }
    public ServerStore Store { get; } = new();
    public string DeviceName { get; } = Environment.MachineName;

    public RelayBoxClient()
    {
        Downloads = new DownloadManager(Api);
    }

    public ServerProfile? ActiveServer { get; private set; }
    public bool IsConnected { get; private set; }
    public List<RelayMessage> Messages { get; } = [];
    public bool HasMore { get; private set; }

    public event Action? StateChanged;
    public event Action<string>? StatusChanged;

    private CancellationTokenSource? _wsCts;

    public async Task AutoConnectAsync()
    {
        var profiles = Store.Profiles;
        if (profiles.Count == 0)
        {
            ActiveServer = null;
            IsConnected = false;
            StateChanged?.Invoke();
            return;
        }

        var ordered = profiles.ToList();
        if (!string.IsNullOrEmpty(Store.PreferredServerId))
        {
            var idx = ordered.FindIndex(p => p.Id == Store.PreferredServerId);
            if (idx > 0)
            {
                var pref = ordered[idx];
                ordered.RemoveAt(idx);
                ordered.Insert(0, pref);
            }
        }

        var reachable = await Api.FindReachableServerAsync(ordered);
        if (reachable != null)
        {
            if (ActiveServer?.Id != reachable.Id || ActiveServer.Host != reachable.Host || !IsConnected)
            {
                await SelectServerAsync(reachable);
            }
            else
            {
                await SyncIncrementalAsync();
            }
        }
        else
        {
            IsConnected = false;
            StatusChanged?.Invoke("当前局域网未检测到可用的服务端");
            StateChanged?.Invoke();
        }
    }

    public async Task SelectServerAsync(ServerProfile profile)
    {
        Store.PreferredServerId = profile.Id;
        StopWebSocket();
        ActiveServer = profile;
        Messages.Clear();
        HasMore = false;
        await LoadInitialMessagesAsync();
        StartWebSocket(profile);
    }

    public async Task LoadInitialMessagesAsync()
    {
        if (ActiveServer == null) return;
        try
        {
            var page = await Api.ListMessagesAsync(ActiveServer, limit: 50);
            Messages.Clear();
            Messages.AddRange(page.Messages);
            HasMore = page.HasMore;
            StatusChanged?.Invoke("");
            StateChanged?.Invoke();
        }
        catch (Exception ex)
        {
            StatusChanged?.Invoke($"加载失败: {ex.Message}");
        }
    }

    public async Task LoadOlderMessagesAsync()
    {
        if (ActiveServer == null || !HasMore || Messages.Count == 0) return;
        try
        {
            var page = await Api.ListMessagesAsync(ActiveServer, beforeId: Messages[0].Id, limit: 50);
            Messages.InsertRange(0, page.Messages);
            HasMore = page.HasMore;
            StateChanged?.Invoke();
        }
        catch (Exception ex)
        {
            StatusChanged?.Invoke(ex.Message);
        }
    }

    public async Task SyncIncrementalAsync()
    {
        if (ActiveServer == null) return;
        if (Messages.Count == 0)
        {
            await LoadInitialMessagesAsync();
            return;
        }
        try
        {
            var lastId = Messages[^1].Id;
            var page = await Api.ListMessagesAsync(ActiveServer, afterId: lastId, limit: 200);
            foreach (var m in page.Messages) UpsertMessage(m);
            StateChanged?.Invoke();
        }
        catch { }
    }

    public async Task SendTextAsync(string text)
    {
        if (ActiveServer == null || string.IsNullOrWhiteSpace(text)) return;
        var msg = await Api.SendTextAsync(ActiveServer, text.Trim(), DeviceName);
        UpsertMessage(msg);
        StateChanged?.Invoke();
    }

    public async Task UploadStreamAsync(Stream stream, long length, string fileName, string mimeType, Action<double>? onProgress = null)
    {
        if (ActiveServer == null) return;
        var msg = await Api.UploadStreamAsync(ActiveServer, stream, length, fileName, mimeType, DeviceName, onProgress);
        UpsertMessage(msg);
        StateChanged?.Invoke();
    }

    public async Task TogglePinAsync(RelayMessage msg)
    {
        if (ActiveServer == null) return;
        var updated = await Api.SetPinnedAsync(ActiveServer, msg.Id, !msg.Pinned);
        UpsertMessage(updated);
        StateChanged?.Invoke();
    }

    public async Task DeleteMessageAsync(RelayMessage msg)
    {
        if (ActiveServer == null) return;
        await Api.DeleteMessageAsync(ActiveServer, msg.Id);
        Messages.RemoveAll(x => x.Id == msg.Id);
        StateChanged?.Invoke();
    }

    private void StartWebSocket(ServerProfile profile)
    {
        StopWebSocket();
        _wsCts = new CancellationTokenSource();
        var ct = _wsCts.Token;

        _ = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                using var ws = new ClientWebSocket();
                try
                {
                    await ws.ConnectAsync(Api.WebSocketUri(profile, DeviceName), ct);
                    IsConnected = true;
                    StatusChanged?.Invoke("");
                    StateChanged?.Invoke();
                    await SyncIncrementalAsync();

                    var buf = new byte[16 * 1024];
                    var sb = new StringBuilder();
                    while (ws.State == WebSocketState.Open && !ct.IsCancellationRequested)
                    {
                        var res = await ws.ReceiveAsync(buf, ct);
                        if (res.MessageType == WebSocketMessageType.Close) break;
                        sb.Append(Encoding.UTF8.GetString(buf, 0, res.Count));
                        if (res.EndOfMessage)
                        {
                            HandleWsMessage(sb.ToString());
                            sb.Clear();
                        }
                    }
                }
                catch when (ct.IsCancellationRequested)
                {
                    break;
                }
                catch
                {
                    IsConnected = false;
                    StateChanged?.Invoke();
                }

                if (!ct.IsCancellationRequested)
                {
                    try { await Task.Delay(2500, ct); } catch { break; }
                }
            }
        }, ct);
    }

    private void HandleWsMessage(string raw)
    {
        try
        {
            using var doc = JsonDocument.Parse(raw);
            var ev = doc.RootElement.GetProperty("event").GetString();
            var data = doc.RootElement.GetProperty("data");
            if (ev is "message.created" or "message.updated")
            {
                var msg = JsonSerializer.Deserialize<RelayMessage>(data.GetRawText());
                if (msg != null)
                {
                    UpsertMessage(msg);
                    StateChanged?.Invoke();
                }
            }
            else if (ev == "message.deleted")
            {
                var id = data.GetProperty("id").GetInt64();
                Messages.RemoveAll(m => m.Id == id);
                StateChanged?.Invoke();
            }
        }
        catch { }
    }

    private void UpsertMessage(RelayMessage msg)
    {
        var idx = Messages.FindIndex(x => x.Id == msg.Id);
        if (idx >= 0) Messages[idx] = msg;
        else
        {
            Messages.Add(msg);
            Messages.Sort((a, b) => a.Id.CompareTo(b.Id));
        }
    }

    public void StopWebSocket()
    {
        _wsCts?.Cancel();
        _wsCts?.Dispose();
        _wsCts = null;
        IsConnected = false;
    }

    public void Dispose() => StopWebSocket();
}
