using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using CodexHUD.Core;

var installRoot = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, ".."));
var rootOption = Array.IndexOf(args, "--root");
if (rootOption >= 0 && rootOption + 1 < args.Length) installRoot = Path.GetFullPath(args[rootOption + 1]);
var stateRoot = Environment.GetEnvironmentVariable("CODEXHUD_STATE_DIR")
    ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CodexHUD");
Directory.CreateDirectory(stateRoot);
using var cancellation = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) => { e.Cancel = true; cancellation.Cancel(); };
var mutexName = "Local\\CodexHUD-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(stateRoot).ToUpperInvariant())))[..16];
using var singleton = new Mutex(true, mutexName, out var created);
if (!created) return;
using var processJob = new ProcessLifetimeJob();
var backend = new Backend(stateRoot);
var tasks = backend.RunAsync(cancellation.Token);
Process? shell = null;
try
{
    if (args.Contains("--probe"))
    {
        await Task.Delay(TimeSpan.FromSeconds(12), cancellation.Token);
        return;
    }
    var script = Path.Combine(installRoot, "ui", "GravityShell.ps1");
    if (!File.Exists(script)) throw new FileNotFoundException("CodexHUD UI missing", script);
    var start = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
        "WindowsPowerShell", "v1.0", "powershell.exe"))
    {
        UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden,
        WorkingDirectory = installRoot, RedirectStandardError = true, RedirectStandardOutput = true,
    };
    foreach (var argument in new[] { "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-WindowStyle", "Hidden", "-File", script })
        start.ArgumentList.Add(argument);
    start.Environment["CODEXHUD_STATE_DIR"] = stateRoot;
    start.Environment["CODEXHUD_INSTALL_ROOT"] = installRoot;
    shell = Process.Start(start) ?? throw new IOException("CodexHUD UI could not start");
    var shellErrors = shell.StandardError.ReadToEndAsync(cancellation.Token);
    var shellOutput = shell.StandardOutput.ReadToEndAsync(cancellation.Token);
    await shell.WaitForExitAsync(cancellation.Token);
    var errors = await shellErrors;
    _ = await shellOutput;
    Environment.ExitCode = shell.ExitCode;
    if (shell.ExitCode != 0)
        File.AppendAllText(Path.Combine(stateRoot, "host.log"), DateTimeOffset.Now.ToString("O") + " UI exited " + shell.ExitCode + ": " + errors[..Math.Min(errors.Length, 8192)] + Environment.NewLine);
}
catch (OperationCanceledException) { }
catch (Exception error)
{
    File.AppendAllText(Path.Combine(stateRoot, "host.log"), DateTimeOffset.Now.ToString("O") + " " + error.GetType().Name + ": " + error.Message + Environment.NewLine);
    Environment.ExitCode = 1;
}
finally
{
    cancellation.Cancel();
    try { if (shell is { HasExited: false }) shell.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
    try { await tasks; } catch (OperationCanceledException) { }
    shell?.Dispose();
    await backend.DisposeAsync();
}

internal sealed class Backend(string root) : IAsyncDisposable
{
    private readonly CodexRpcClient _rpc = new();
    private readonly LocalTokenUsageReader _local = new(cachePath: Path.Combine(root, "token-ledger.json"));
    private readonly ExchangeRatesClient _fx = new(Path.Combine(root,"exchange-rates.json"));
    private readonly object _sync = new();
    private AccountQuotaSnapshot? _quota;
    private AccountActivitySnapshot? _account;
    private LocalTokenSnapshot? _tokens;
    private ExchangeRateSnapshot _exchange = ExchangeRatesClient.Reference;
    private string? _error;

    public async Task RunAsync(CancellationToken token)
    {
        try
        {
            var cache = Path.Combine(root, "provider-cache.json");
            if (File.Exists(cache))
            {
                var saved = JsonSerializer.Deserialize<ProviderCache>(await File.ReadAllTextAsync(cache, token));
                _quota = saved?.Quota; _account = saved?.Account;
            }
        }
        catch (Exception error) when (error is IOException or JsonException) { }
        await Task.WhenAll(Task.Run(() => LocalLoop(token), token), Task.Run(() => AccountLoop(token), token),
            Task.Run(() => ExchangeLoop(token),token),Task.Run(() => WriteLoop(token), token));
    }
    private async Task ExchangeLoop(CancellationToken token)
    {
        while(!token.IsCancellationRequested)
        {
            var rates=await _fx.RefreshAsync(token);
            lock(_sync)_exchange=rates;
            await Task.Delay(TimeSpan.FromHours(1),token);
        }
    }

    private async Task LocalLoop(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try
            {
                var snapshot = await _local.RefreshAsync(token);
                lock (_sync) _tokens = snapshot;
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
            catch (Exception)
            { lock (_sync) _error = "Local statistics are temporarily unavailable"; }
            await Task.Delay(TimeSpan.FromSeconds(3), token);
        }
    }
    private async Task AccountLoop(CancellationToken token)
    {
        var nextQuota = DateTimeOffset.MinValue;
        var nextActivity = DateTimeOffset.MinValue;
        while (!token.IsCancellationRequested)
        {
            var manual = Path.Combine(root, "refresh.request");
            if (File.Exists(manual)) { try { File.Delete(manual); } catch (IOException) { } nextQuota = DateTimeOffset.MinValue; nextActivity = DateTimeOffset.MinValue; }
            try
            {
                if (DateTimeOffset.UtcNow >= nextQuota)
                {
                    var quota = await _rpc.ReadQuotaAsync(token);
                    lock (_sync) { _quota = quota; _error = null; }
                    nextQuota = DateTimeOffset.UtcNow.AddMinutes(1);
                }
                if (DateTimeOffset.UtcNow >= nextActivity)
                {
                    var activity = await _rpc.ReadActivityAsync(token);
                    lock (_sync) _account = activity;
                    nextActivity = DateTimeOffset.UtcNow.AddMinutes(5);
                    AccountQuotaSnapshot? quota;
                    lock (_sync) quota = _quota;
                    await AtomicWrite(Path.Combine(root, "provider-cache.json"), JsonSerializer.Serialize(new ProviderCache(quota, activity)), token);
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { return; }
            catch (Exception)
            { lock (_sync) _error = "Account refresh failed; showing cached values"; nextQuota = DateTimeOffset.UtcNow.AddSeconds(30); nextActivity = nextQuota; }
            await Task.Delay(TimeSpan.FromSeconds(1), token);
        }
    }
    private async Task WriteLoop(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            string json;
            lock (_sync) json = PanelStateAdapter.Build(_quota, _account, _tokens, DateTimeOffset.UtcNow, _error,_exchange).ToJsonString();
            try { await AtomicWrite(Path.Combine(root, "panel-state.json"), json, token); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            { lock (_sync) _error = "State storage temporarily unavailable"; }
            await Task.Delay(TimeSpan.FromSeconds(1), token);
        }
    }
    private static async Task AtomicWrite(string path, string text, CancellationToken token)
    {
        await File.WriteAllTextAsync(path + ".tmp", text, token);
        File.Move(path + ".tmp", path, true);
    }
    public ValueTask DisposeAsync() => _rpc.DisposeAsync();
    private sealed record ProviderCache(AccountQuotaSnapshot? Quota, AccountActivitySnapshot? Account);
}
