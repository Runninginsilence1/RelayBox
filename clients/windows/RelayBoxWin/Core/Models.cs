using System.Text.Json.Serialization;
using System.Web;

namespace RelayBoxWin.Core;

public sealed class ServerProfile
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = "";

    [JsonPropertyName("name")]
    public string Name { get; set; } = "";

    [JsonPropertyName("host")]
    public string Host { get; set; } = "";

    [JsonPropertyName("port")]
    public int Port { get; set; } = 9527;

    [JsonPropertyName("token")]
    public string Token { get; set; } = "";

    [JsonIgnore]
    public string BaseUrl => $"http://{Host}:{Port}";

    public string ToPairingUri() =>
        $"relaybox://pair?id={Uri.EscapeDataString(Id)}&name={Uri.EscapeDataString(Name)}&host={Uri.EscapeDataString(Host)}&port={Port}&token={Uri.EscapeDataString(Token)}";

    public override string ToString() => $"{Name} ({Host}:{Port})";

    public static ServerProfile? ParsePairingUri(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (!Uri.TryCreate(raw.Trim(), UriKind.Absolute, out var uri)) return null;
        if (!string.Equals(uri.Scheme, "relaybox", StringComparison.OrdinalIgnoreCase)) return null;

        var qs = HttpUtility.ParseQueryString(uri.Query);
        var id = qs["id"];
        var host = qs["host"];
        var portStr = qs["port"];
        var token = qs["token"];
        var name = qs["name"];

        if (string.IsNullOrWhiteSpace(id) || string.IsNullOrWhiteSpace(host) ||
            !int.TryParse(portStr, out var port) || string.IsNullOrWhiteSpace(token))
        {
            return null;
        }

        return new ServerProfile
        {
            Id = id,
            Name = string.IsNullOrWhiteSpace(name) ? host : name,
            Host = host,
            Port = port,
            Token = token
        };
    }
}

public sealed class RelayMessage
{
    [JsonPropertyName("id")]
    public long Id { get; set; }

    [JsonPropertyName("type")]
    public string Type { get; set; } = "text";

    [JsonPropertyName("text")]
    public string Text { get; set; } = "";

    [JsonPropertyName("file_name")]
    public string? FileName { get; set; }

    [JsonPropertyName("file_size")]
    public long FileSize { get; set; }

    [JsonPropertyName("mime_type")]
    public string? MimeType { get; set; }

    [JsonPropertyName("width")]
    public int Width { get; set; }

    [JsonPropertyName("height")]
    public int Height { get; set; }

    [JsonPropertyName("has_thumb")]
    public bool HasThumb { get; set; }

    [JsonPropertyName("device_name")]
    public string DeviceName { get; set; } = "Unknown";

    [JsonPropertyName("pinned")]
    public bool Pinned { get; set; }

    [JsonPropertyName("created_at")]
    public DateTime CreatedAt { get; set; }

    [JsonIgnore]
    public bool IsImage => string.Equals(Type, "image", StringComparison.OrdinalIgnoreCase);

    [JsonIgnore]
    public bool IsFile => string.Equals(Type, "file", StringComparison.OrdinalIgnoreCase);

    [JsonIgnore]
    public bool IsVideo
    {
        get
        {
            if (!string.IsNullOrEmpty(MimeType) && MimeType.StartsWith("video/", StringComparison.OrdinalIgnoreCase))
                return true;
            if (!string.IsNullOrEmpty(FileName))
            {
                var lower = FileName.ToLowerInvariant();
                return lower.EndsWith(".mp4") || lower.EndsWith(".mov") || lower.EndsWith(".m4v") ||
                       lower.EndsWith(".mkv") || lower.EndsWith(".webm") || lower.EndsWith(".avi");
            }
            return false;
        }
    }

    [JsonIgnore]
    public string FormattedSize
    {
        get
        {
            if (FileSize <= 0) return "";
            string[] units = ["B", "KB", "MB", "GB"];
            double n = FileSize;
            int i = 0;
            while (n >= 1024 && i < units.Length - 1)
            {
                n /= 1024;
                i++;
            }
            return i == 0 ? $"{(long)n} B" : $"{n:0.0} {units[i]}";
        }
    }

    [JsonIgnore]
    public string FormattedTime => CreatedAt.ToLocalTime().ToString("MM-dd HH:mm");
}

public sealed class MessagesPage
{
    [JsonPropertyName("messages")]
    public List<RelayMessage> Messages { get; set; } = [];

    [JsonPropertyName("has_more")]
    public bool HasMore { get; set; }
}

public sealed class ServerPing
{
    [JsonPropertyName("server_id")]
    public string ServerId { get; set; } = "";

    [JsonPropertyName("name")]
    public string Name { get; set; } = "";

    [JsonPropertyName("version")]
    public string Version { get; set; } = "";
}
