using System.Text.Json;
using CodexHUD.Core;

if (args.Length == 2 && args[0] == "--scan-local")
{ await TokenDashboardTests.RunLiveAsync(args[1]); return; }
await TokenDashboardTests.RunAsync();
EstimateTests.Run();
await ExchangeTests.RunAsync();
var now = new DateTimeOffset(2026, 12, 1, 12, 0, 0, TimeSpan.FromHours(8));
using var limits = JsonDocument.Parse("""{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1796101200},"secondary":{"usedPercent":19,"windowDurationMins":10080}}}}""");
var quota = CodexRpcClient.ParseQuota(limits.RootElement);
if (quota.Groups.Single().FiveHour?.RemainingPercent != 75) throw new Exception("Quota normalization failed");
var local = new LocalTokenSnapshot(new TokenBreakdown(1000, 800, 100), 2, 1, 1100, "model-example", now, now);
var account = new AccountActivitySnapshot(9999999999L, [new DailyTokenBucket(DateOnly.FromDateTime(now.LocalDateTime).AddDays(-1), 0)], now);
var state = PanelStateAdapter.Build(quota, account, local, now);
if ((long?)state["accountTokens"] != 9999999999L || (long?)state["totalTokens"] != 9999999999L)
    throw new Exception("Official account total not used");
if ((long?)state["totalInput"] + (long?)state["totalCache"] + (long?)state["totalOutput"] != 9999999999L)
    throw new Exception("Estimated category sum differs from account total");
if ((string?)state["todaySource"] != "local-real-time" || (long?)state["todayTokens"] != 0)
    throw new Exception("Missing official today did not use available local source");
if ((bool?)state["dailySparkline"]![5]!["known"] != true || (long?)state["dailySparkline"]![5]!["tokens"] != 0)
    throw new Exception("Explicit zero day lost");
if ((bool?)PanelStateAdapter.Build(null, null, null, now)["dataAvailable"] != false)
    throw new Exception("Missing local data treated as available");
var availabilityRoot = Path.Combine(Path.GetTempPath(), "codex-hud-availability-" + Guid.NewGuid());
Directory.CreateDirectory(availabilityRoot);
try
{
    var missingReader = new LocalTokenUsageReader([Path.Combine(availabilityRoot, "missing")], Path.Combine(availabilityRoot, "ledger.json"));
    var missing = await missingReader.RefreshAsync(CancellationToken.None);
    if (missing.SourceAvailable || !missing.IsPartial ||
        (bool?)PanelStateAdapter.Build(null, null, missing, now)["dataAvailable"] != false)
        throw new Exception("Unavailable source became a verified zero");
    var emptyReader = new LocalTokenUsageReader([availabilityRoot], Path.Combine(availabilityRoot, "empty-ledger.json"));
    var empty = await emptyReader.RefreshAsync(CancellationToken.None);
    if (!empty.SourceAvailable || empty.IsPartial || empty.TotalTokens != 0)
        throw new Exception("Readable empty source was not a verified zero");
}
finally { Directory.Delete(availabilityRoot, true); }
Console.WriteLine("PASS: accounting, archive reconciliation, replacement, offline cache, daily parsing and GravityHUD state contract.");
