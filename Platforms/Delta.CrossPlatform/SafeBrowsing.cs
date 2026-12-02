using System.Collections.Concurrent;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace Delta.CrossPlatform;

internal static class SafeBrowsing
{
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromMilliseconds(1500) };
    private static readonly ConcurrentDictionary<string, (DateTimeOffset Expires, string? Threat)> Cache = new();
    private static readonly string[] ThreatTypes =
    [
        "MALWARE", "SOCIAL_ENGINEERING", "UNWANTED_SOFTWARE", "POTENTIALLY_HARMFUL_APPLICATION"
    ];

    public static async Task<string?> CheckAsync(string url, string apiKey)
    {
        if (string.IsNullOrWhiteSpace(apiKey)) return null;
        var now = DateTimeOffset.UtcNow;
        foreach (var entry in Cache)
        {
            if (entry.Value.Expires <= now) Cache.TryRemove(entry.Key, out _);
        }
        if (Cache.TryGetValue(url, out var cached))
            return cached.Threat;

        var endpoint = "https://safebrowsing.googleapis.com/v4/threatMatches:find?key=" +
                       Uri.EscapeDataString(apiKey);
        var payload = JsonSerializer.Serialize(new
        {
            client = new { clientId = "delta-browser", clientVersion = "1.0" },
            threatInfo = new
            {
                threatTypes = ThreatTypes,
                platformTypes = new[] { "ANY_PLATFORM" },
                threatEntryTypes = new[] { "URL" },
                threatEntries = new[] { new { url } }
            }
        });

        try
        {
            using var response = await Client.PostAsync(
                endpoint,
                new StringContent(payload, Encoding.UTF8, "application/json"));
            if (!response.IsSuccessStatusCode)
            {
                Console.Error.WriteLine($"Delta Safe Browsing lookup returned HTTP {(int)response.StatusCode}; allowing navigation.");
                return null;
            }
            if (response.Content.Headers.ContentLength > 256 * 1024)
                return null;
            await using var stream = await response.Content.ReadAsStreamAsync();
            using var document = await JsonDocument.ParseAsync(stream);
            string? threat = null;
            if (document.RootElement.TryGetProperty("matches", out var matches) &&
                matches.ValueKind == JsonValueKind.Array && matches.GetArrayLength() > 0 &&
                matches[0].TryGetProperty("threatType", out var type))
                threat = type.GetString();
            Cache[url] = (now.AddMinutes(20), threat);
            return threat;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException)
        {
            Console.Error.WriteLine($"Delta Safe Browsing lookup failed ({ex.GetType().Name}); allowing navigation.");
            return null;
        }
    }

    public static string ApiKey(string configured) =>
        Environment.GetEnvironmentVariable("DELTA_SAFE_BROWSING_API_KEY") is { Length: > 0 } key
            ? key : configured;
}
