using System.Diagnostics;
using System.Globalization;
using System.Text.Json;

namespace CodexHUD.Core;

// Read-only official Codex app-server JSON-RPC transport, using the CLI's own login.
public sealed class CodexRpcClient : IAsyncDisposable
{
    private readonly SemaphoreSlim _serial = new(1, 1);
    private Process? _server;
    private long _sequence;
    private readonly string? _executable;
    public CodexRpcClient(string? executable = null) => _executable = executable;

    public async Task<AccountQuotaSnapshot> ReadQuotaAsync(CancellationToken token) =>
        ParseQuota(await QueryAsync("account/rateLimits/read", token).ConfigureAwait(false));
    public async Task<AccountActivitySnapshot> ReadActivityAsync(CancellationToken token) =>
        ParseActivity(await QueryAsync("account/usage/read", token).ConfigureAwait(false));

    private async Task<JsonElement> QueryAsync(string method, CancellationToken token)
    {
        await _serial.WaitAsync(token).ConfigureAwait(false);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        try
        {
            if (_server is null || _server.HasExited)
            {
                Stop();
                var start = new ProcessStartInfo(ResolveExecutable(), "app-server --stdio")
                {
                    UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden,
                    RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
                };
                _server = Process.Start(start) ?? throw new IOException("Codex app-server could not start");
                _ = _server.StandardError.ReadToEndAsync();
                await RequestAsync("initialize", new
                {
                    clientInfo = new { name = "codex-hud", version = "1.0.0" },
                    capabilities = new { experimentalApi = true },
                }, timeout.Token).ConfigureAwait(false);
                await _server.StandardInput.WriteLineAsync("{\"method\":\"initialized\",\"params\":{}}").ConfigureAwait(false);
                await _server.StandardInput.FlushAsync(timeout.Token).ConfigureAwait(false);
            }
            return await RequestAsync(method, null, timeout.Token).ConfigureAwait(false);
        }
        catch { Stop(); throw; }
        finally { _serial.Release(); }
    }

    private async Task<JsonElement> RequestAsync(string method, object? parameters, CancellationToken token)
    {
        var server = _server ?? throw new IOException("Codex transport unavailable");
        var id = ++_sequence;
        var request = parameters is null ? JsonSerializer.Serialize(new { id, method })
            : JsonSerializer.Serialize(new { id, method, @params = parameters });
        await server.StandardInput.WriteLineAsync(request.AsMemory(), token).ConfigureAwait(false);
        await server.StandardInput.FlushAsync(token).ConfigureAwait(false);
        while (true)
        {
            var line = await server.StandardOutput.ReadLineAsync(token).ConfigureAwait(false)
                ?? throw new IOException("Codex transport closed");
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            if (!root.TryGetProperty("id", out var responseId)) continue;
            if (root.TryGetProperty("method", out _))
            {
                // This provider cannot answer host-managed authentication or UI requests.
                await server.StandardInput.WriteLineAsync(JsonSerializer.Serialize(new
                { id = responseId.Clone(), error = new { code = -32601, message = "Read-only provider" } })).ConfigureAwait(false);
                await server.StandardInput.FlushAsync(token).ConfigureAwait(false);
                continue;
            }
            if (responseId.ValueKind != JsonValueKind.Number || !responseId.TryGetInt64(out var responseNumber) || responseNumber != id) continue;
            if (!root.TryGetProperty("result", out var result)) throw new IOException("Codex account query was rejected");
            return result.Clone();
        }
    }

    public static AccountActivitySnapshot ParseActivity(JsonElement result)
    {
        long? total = null;
        if (result.TryGetProperty("summary", out var summary) && summary.ValueKind == JsonValueKind.Object
            && Number(summary, "lifetimeTokens") is { } value && value >= 0) total = value;
        IReadOnlyList<DailyTokenBucket>? daily = null;
        if (result.TryGetProperty("dailyUsageBuckets", out var array) && array.ValueKind == JsonValueKind.Array)
        {
            var days = new Dictionary<DateOnly, long>();
            foreach (var item in array.EnumerateArray())
                if (item.ValueKind == JsonValueKind.Object && item.TryGetProperty("startDate", out var date)
                    && date.ValueKind == JsonValueKind.String
                    && DateOnly.TryParseExact(date.GetString(), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
                    && Number(item, "tokens") is { } count && count >= 0) days[day] = count;
            daily = days.OrderBy(pair => pair.Key).Select(pair => new DailyTokenBucket(pair.Key, pair.Value)).ToArray();
        }
        return new AccountActivitySnapshot(total, daily, DateTimeOffset.UtcNow);
    }

    public static AccountQuotaSnapshot ParseQuota(JsonElement result)
    {
        var groups = new List<QuotaGroup>();
        if (result.TryGetProperty("rateLimitsByLimitId", out var byId) && byId.ValueKind == JsonValueKind.Object)
        {
            foreach (var bucket in byId.EnumerateObject()) Add(bucket.Name, bucket.Value);
        }
        if (groups.Count == 0 && result.TryGetProperty("rateLimits", out var fallback)) Add("codex", fallback);
        return new AccountQuotaSnapshot(groups, DateTimeOffset.UtcNow);

        void Add(string id, JsonElement value)
        {
            if (value.ValueKind != JsonValueKind.Object) return;
            var primary = ReadWindow(value, "primary");
            var secondary = ReadWindow(value, "secondary");
            if (primary is null && secondary is null) return;
            var windows = new[] { primary, secondary };
            var name = value.TryGetProperty("limitName", out var label) && label.ValueKind == JsonValueKind.String
                ? label.GetString() : null;
            groups.Add(new QuotaGroup(id, string.IsNullOrWhiteSpace(name) ? "Codex" : name!,
                windows.FirstOrDefault(window => window?.WindowDurationMinutes == 300) ?? primary,
                windows.FirstOrDefault(window => window?.WindowDurationMinutes == 10080) ?? secondary));
        }
    }

    private static UsageWindow? ReadWindow(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var window) || window.ValueKind != JsonValueKind.Object
            || Number(window, "usedPercent") is not { } used) return null;
        var clamped = (int)Math.Clamp(used, 0, 100);
        DateTimeOffset? reset = null;
        if (Number(window, "resetsAt") is { } unix)
            try { reset = DateTimeOffset.FromUnixTimeSeconds(unix); } catch (ArgumentOutOfRangeException) { }
        return new UsageWindow(100 - clamped, clamped, reset, Number(window, "windowDurationMins"));
    }
    private static long? Number(JsonElement parent, string key) => parent.TryGetProperty(key, out var value)
        && value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var number) ? number : null;

    private string ResolveExecutable()
    {
        var configured = _executable ?? Environment.GetEnvironmentVariable("CODEXHUD_CODEX_PATH");
        if (!string.IsNullOrWhiteSpace(configured)) return configured;
        var bin = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OpenAI", "Codex", "bin");
        if (Directory.Exists(bin))
        {
            var path = Directory.EnumerateFiles(bin, "codex.exe", SearchOption.AllDirectories)
                .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
            if (path is not null) return path;
        }
        return "codex";
    }
    private void Stop()
    {
        try { if (_server is { HasExited: false }) _server.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
        _server?.Dispose(); _server = null;
    }
    public async ValueTask DisposeAsync()
    {
        await _serial.WaitAsync().ConfigureAwait(false);
        try { Stop(); } finally { _serial.Release(); }
    }
}
