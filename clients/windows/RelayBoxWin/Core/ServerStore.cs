using System.IO;
using System.Text.Json;

namespace RelayBoxWin.Core;

public sealed class ServerStore
{
    private sealed class StoreData
    {
        public List<ServerProfile> Profiles { get; set; } = [];
        public string? PreferredServerId { get; set; }
        public bool AskSaveLocation { get; set; } = false;
        public bool CollapseLongText { get; set; } = true;
    }

    private readonly string _filePath;
    private StoreData _data = new();

    public ServerStore()
    {
        var dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "RelayBox"
        );
        Directory.CreateDirectory(dir);
        _filePath = Path.Combine(dir, "servers.json");
        Load();
    }

    public List<ServerProfile> Profiles => _data.Profiles.ToList();

    public string? PreferredServerId
    {
        get => _data.PreferredServerId;
        set
        {
            _data.PreferredServerId = value;
            Save();
        }
    }

    public bool AskSaveLocation
    {
        get => _data.AskSaveLocation;
        set
        {
            _data.AskSaveLocation = value;
            Save();
        }
    }

    public bool CollapseLongText
    {
        get => _data.CollapseLongText;
        set
        {
            _data.CollapseLongText = value;
            Save();
        }
    }

    public List<ServerProfile> Upsert(ServerProfile profile)
    {
        var idx = _data.Profiles.FindIndex(p => p.Id == profile.Id);
        if (idx >= 0) _data.Profiles[idx] = profile;
        else _data.Profiles.Add(profile);
        Save();
        return Profiles;
    }

    public List<ServerProfile> Remove(string id)
    {
        _data.Profiles.RemoveAll(p => p.Id == id);
        if (_data.PreferredServerId == id) _data.PreferredServerId = null;
        Save();
        return Profiles;
    }

    private void Load()
    {
        if (!File.Exists(_filePath)) return;
        try
        {
            var json = File.ReadAllText(_filePath);
            _data = JsonSerializer.Deserialize<StoreData>(json) ?? new StoreData();
        }
        catch
        {
            _data = new StoreData();
        }
    }

    private void Save()
    {
        var json = JsonSerializer.Serialize(_data, new JsonSerializerOptions { WriteIndented = true });
        File.WriteAllText(_filePath, json);
    }
}
