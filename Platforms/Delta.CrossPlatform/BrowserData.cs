using System.Text.Json;
using System.Diagnostics;
using System.Security;
using System.Security.Cryptography;

namespace Delta.CrossPlatform;

internal sealed class BrowserItem
{
    public string Title { get; set; } = "";
    public string Url { get; set; } = "";
    public DateTimeOffset Date { get; set; } = DateTimeOffset.Now;
}

internal sealed class BrowserPreferences
{
    public string Homepage { get; set; } = "https://www.google.com";
    public string SearchEngine { get; set; } = "Google";
    public string NewTabMode { get; set; } = "home";
    public string StartupMode { get; set; } = "restore";
    public string Theme { get; set; } = "System";
    public double Zoom { get; set; } = 1.0;
    public bool SafeBrowsingEnabled { get; set; } = true;
    public string SafeBrowsingApiKey { get; set; } = "";
    public bool GoogleAIMode { get; set; } = false;
    public string DownloadFolder { get; set; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
}

internal sealed class BrowserData
{
    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };
    private static readonly byte[] EncryptionHeader = "DELTA-DPAPI-1\n"u8.ToArray();
    private static readonly byte[] OptionalEntropy = "Delta browser state v1"u8.ToArray();
    public static BrowserData Shared { get; } = new();
    private readonly string _dataDirectory;
    private readonly string _statePath;
    private bool _stateUnavailable;

    public BrowserPreferences Preferences { get; private set; } = new();
    public List<BrowserItem> Bookmarks { get; private set; } = [];
    public List<BrowserItem> History { get; private set; } = [];
    public List<string> OpenTabs { get; set; } = [];
    public string UserDataDirectory { get; }
    public string DownloadsDirectory => Preferences.DownloadFolder;
    public string DinoFile => Path.Combine(AppContext.BaseDirectory, "dino.html");

    public BrowserData()
    {
        _dataDirectory = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Delta");
        UserDataDirectory = Path.Combine(_dataDirectory, "WebView2");
        _statePath = Path.Combine(_dataDirectory, "browser-state.json");
        Directory.CreateDirectory(_dataDirectory);
        Load();
    }

    public void AddHistory(string title, string url)
    {
        if (!IsWebUrl(url)) return;

        History.Insert(0, new BrowserItem
        {
            Title = string.IsNullOrWhiteSpace(title) ? url : title[..Math.Min(512, title.Length)],
            Url = url
        });
        if (History.Count > 1000) History.RemoveRange(1000, History.Count - 1000);
        Save();
    }

    public void Save()
    {
        if (_stateUnavailable)
        {
            Trace.TraceError("Delta did not save browser state because its encrypted data could not be opened.");
            return;
        }

        Directory.CreateDirectory(_dataDirectory);
        var state = new State
        {
            Preferences = Preferences,
            Bookmarks = Bookmarks,
            History = History,
            OpenTabs = OpenTabs.Where(IsRestorable).Take(20).ToList()
        };
        var temporaryPath = Path.Combine(_dataDirectory, $".browser-state-{Guid.NewGuid():N}.tmp");
        try
        {
            var plaintext = JsonSerializer.SerializeToUtf8Bytes(state, JsonOptions);
            if (plaintext.Length > 8 * 1024 * 1024)
                throw new InvalidDataException("Browser state exceeds the 8 MiB limit.");
            var protectedBytes = ProtectedData.Protect(
                plaintext, OptionalEntropy, DataProtectionScope.CurrentUser);
            var bytes = new byte[EncryptionHeader.Length + protectedBytes.Length];
            EncryptionHeader.CopyTo(bytes, 0);
            protectedBytes.CopyTo(bytes, EncryptionHeader.Length);
            using (var stream = new FileStream(
                       temporaryPath, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                       4096, FileOptions.WriteThrough))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporaryPath, _statePath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporaryPath)) File.Delete(temporaryPath);
        }
    }

    private void Load()
    {
        var migratePlaintextState = false;
        var stateFileExists = false;
        try
        {
            if (File.Exists(_statePath))
            {
                stateFileExists = true;
                var info = new FileInfo(_statePath);
                if (info.Length > 8 * 1024 * 1024 + 64 * 1024)
                    throw new InvalidDataException("Browser state exceeds the 8 MiB limit.");
                var bytes = File.ReadAllBytes(_statePath);
                var encrypted = bytes.AsSpan().StartsWith(EncryptionHeader);
                byte[] plaintext;
                if (encrypted)
                {
                    try
                    {
                        plaintext = ProtectedData.Unprotect(
                            bytes.AsSpan(EncryptionHeader.Length).ToArray(),
                            OptionalEntropy,
                            DataProtectionScope.CurrentUser);
                    }
                    catch (CryptographicException)
                    {
                        _stateUnavailable = true;
                        throw;
                    }
                }
                else
                {
                    plaintext = bytes;
                }
                if (plaintext.Length > 8 * 1024 * 1024)
                    throw new InvalidDataException("Browser state exceeds the 8 MiB limit.");
                var state = JsonSerializer.Deserialize<State>(plaintext)
                    ?? throw new InvalidDataException("Browser state is empty or invalid.");
                Preferences = state.Preferences ?? new BrowserPreferences();
                Bookmarks = NormalizeItems(state.Bookmarks, 500);
                History = NormalizeItems(state.History, 1000);
                OpenTabs = (state.OpenTabs ?? []).Where(IsRestorable).Take(20).ToList();
                migratePlaintextState = !encrypted;
            }
        }
        catch (CryptographicException ex)
        {
            _stateUnavailable = true;
            Trace.TraceError("Delta browser state could not be decrypted: {0}", ex);
            Preferences = new BrowserPreferences();
            Bookmarks = [];
            History = [];
            OpenTabs = [];
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException
                                   or SecurityException)
        {
            _stateUnavailable = stateFileExists;
            Trace.TraceError("Delta browser state is invalid: {0}", ex);
            Preferences = new BrowserPreferences();
            Bookmarks = [];
            History = [];
            OpenTabs = [];
        }

        if (!IsWebUrl(Preferences.Homepage)) Preferences.Homepage = "https://www.google.com";
        if (Preferences.SearchEngine is not ("Google" or "Bing" or "DuckDuckGo"))
            Preferences.SearchEngine = "Google";
        if (Preferences.NewTabMode is not ("home" or "about")) Preferences.NewTabMode = "home";
        if (Preferences.StartupMode is not ("restore" or "homepage" or "about"))
            Preferences.StartupMode = "restore";
        if (Preferences.Theme is not ("System" or "Light" or "Dark")) Preferences.Theme = "System";
        Preferences.Zoom = double.IsFinite(Preferences.Zoom) ? Math.Clamp(Preferences.Zoom, 0.5, 2.0) : 1.0;
        Preferences.SafeBrowsingApiKey = Preferences.SafeBrowsingApiKey.Length <= 512
            ? Preferences.SafeBrowsingApiKey.Trim() : "";
        if (string.IsNullOrWhiteSpace(Preferences.DownloadFolder) || Preferences.DownloadFolder.Length > 4096 ||
            Preferences.DownloadFolder.Contains('\0') ||
            !Path.IsPathFullyQualified(Preferences.DownloadFolder) ||
            !Directory.Exists(Preferences.DownloadFolder))
            Preferences.DownloadFolder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");

        if (Bookmarks.Count == 0)
        {
            Bookmarks =
            [
                new() { Title = "Google", Url = "https://www.google.com" },
                new() { Title = "YouTube", Url = "https://www.youtube.com" },
                new() { Title = "Wikipedia", Url = "https://www.wikipedia.org" },
                new() { Title = "GitHub", Url = "https://github.com" },
                new() { Title = "Roblox", Url = "https://www.roblox.com" }
            ];
        }
        Directory.CreateDirectory(Preferences.DownloadFolder);
        if (migratePlaintextState && !_stateUnavailable)
            Save();
    }

    private static List<BrowserItem> NormalizeItems(IEnumerable<BrowserItem>? items, int maximum) =>
        (items ?? []).Where(item => item is not null && item.Title is not null &&
                                     item.Title.Length <= 512 && IsWebUrl(item.Url))
            .Take(maximum)
            .ToList();

    private static bool IsWebUrl(string? value) =>
        value is { Length: > 0 and <= 4096 } &&
        Uri.TryCreate(value, UriKind.Absolute, out var uri) &&
        uri.Scheme is "http" or "https" && !string.IsNullOrWhiteSpace(uri.Host) &&
        string.IsNullOrEmpty(uri.UserInfo);

    private static bool IsRestorable(string? value) =>
        value is { Length: > 0 and <= 4096 } &&
        (IsWebUrl(value) || value.Equals("about:blank", StringComparison.OrdinalIgnoreCase));

    private sealed class State
    {
        public BrowserPreferences? Preferences { get; set; }
        public List<BrowserItem>? Bookmarks { get; set; }
        public List<BrowserItem>? History { get; set; }
        public List<string>? OpenTabs { get; set; }
    }
}