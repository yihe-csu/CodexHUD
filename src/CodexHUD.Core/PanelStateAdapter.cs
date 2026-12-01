using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CodexHUD.Core;

public static class PanelStateAdapter
{
    public static JsonObject Build(AccountQuotaSnapshot? quota, AccountActivitySnapshot? account,
        LocalTokenSnapshot? local, DateTimeOffset now, string? error = null, ExchangeRateSnapshot? exchange = null)
    {
        exchange ??= ExchangeRatesClient.Reference;
        var estimate = UsageEstimates.Build(account,local,now);
        var groups = quota?.Groups.Select(group => new
        {
            name = group.Name,
            fiveHour = Window(group.FiveHour, now), weekly = Window(group.Weekly, now),
        }).ToArray();
        var primary = quota?.Groups.FirstOrDefault(group => group.Id == "codex") ?? quota?.Groups.FirstOrDefault();
        var today = DateOnly.FromDateTime(now.LocalDateTime);
        var daily = account?.DailyUsage?.GroupBy(day => day.Date).ToDictionary(group => group.Key, group => group.Last().Tokens);
        long? todayCount = estimate.TodayTokens;
        var days = Enumerable.Range(-6, 7).Select(offset =>
        {
            var day = today.AddDays(offset);
            long? tokens = daily is not null && daily.TryGetValue(day, out var value) ? value : null;
            var observedDay = local?.Usage.Where(e => UsageEstimates.LocalDay(e.At) == day).ToArray() ?? [];
            var observedTotal = observedDay.Sum(e => e.Tokens.TotalTokens);
            var source = tokens.HasValue ? "official-account" : "unavailable";
            if(offset == 0){tokens=todayCount;source=estimate.TodaySource;}
            var cost=UsageEstimates.Price(observedDay);
            decimal? costUsd=offset == 0 ? estimate.TodayCost.Usd
                : tokens == 0 ? 0 : tokens is > 0 && observedTotal>0 ? cost.Usd*tokens.Value/observedTotal
                : tokens is > 0 && estimate.HistoricalSampleTokens>0 && account?.Tokens>0
                    ? estimate.AccountCost.Usd*tokens.Value/account.Tokens.Value : null;
            return new { date = day.ToString("MM-dd"), dateKey = day.ToString("yyyy-MM-dd"), tokens, costUsd, source, known = tokens.HasValue, isToday = offset == 0 };
        }).ToArray();
        var run = local?.CurrentRun;
        var turn = run is null ? null : new
        {
            convId = run.SessionId, id = run.Id, startMs = run.StartedAt.ToUnixTimeMilliseconds(),
            lastEventMs = (run.CompletedAt ?? now).ToUnixTimeMilliseconds(),
            isRunning = run.IsRunning, runState = run.IsRunning ? "RUNNING" : "COMPLETED",
            tokens = run.Tokens.TotalTokens, inputTokens = run.Tokens.UncachedInputTokens,
            cacheTokens = run.Tokens.CachedInputTokens, outputTokens = run.Tokens.OutputTokens,
            steps = run.Steps, peakTokens = run.PeakTokens,
            elapsedSeconds = (int)Math.Max(0, ((run.CompletedAt ?? now) - run.StartedAt).TotalSeconds),
            costUsd=estimate.RunCost.Usd, cacheSavedUsd=estimate.RunCost.SavedUsd,
            unknownTierTokens=estimate.RunCost.UnknownTierTokens,
        };
        var data = new
        {
            schemaVersion = 2, provider = "codex", ok = quota?.Groups.Count > 0,
            error = error ?? (quota is null ? "Waiting for Codex account statistics" : null), source = "codex-app-server+local-ledger", pricingAvailable = estimate.AccountCost.Usd is not null,
            dataAvailable = estimate.AccountComposition is not null, accountTokens = account?.Tokens,
            accountObservedAt = account?.ObservedAt, localObservedAt = local?.ObservedAt,
            quotaObservedAt = quota?.ObservedAt, dailySource = "official-account", donutSource = "local-records",
            isActive = run?.IsRunning == true, currentTurn = turn,
            totalTokens = account?.Tokens, totalInput = estimate.AccountComposition?.UncachedInputTokens,
            totalCache = estimate.AccountComposition?.CachedInputTokens, totalOutput = estimate.AccountComposition?.OutputTokens,
            localTotalTokens=local?.TotalTokens, accountCompositionEstimated=estimate.CompositionEstimated,
            sampleTokens=estimate.HistoricalSampleTokens, sampleThrough=estimate.SampleThrough,
            sampleCoverage=account?.Tokens>0 ? (decimal?)Math.Min(1m,(decimal)estimate.HistoricalSampleTokens/account.Tokens.Value) : null,
            inferredModelTokens=estimate.InferredModelTokens,
            unknownTierTokens=estimate.AccountCost.UnknownTierTokens, todayUnknownTierTokens=estimate.TodayCost.UnknownTierTokens,
            pricingAsOf=ApiPricingCatalog.AsOf, pricingSource=ApiPricingCatalog.Source,
            pricingBasis="Current API list price; Standard when tier is unknown; >272K input uses long context; undocumented models use sample rates",
            totalCostUsd=estimate.AccountCost.Usd, totalCacheSavedUsd=estimate.AccountCost.SavedUsd,
            cacheSavedUsd=estimate.AccountCost.SavedUsd,
            inputCostUsd=estimate.AccountCost.InputUsd, cacheCostUsd=estimate.AccountCost.CacheUsd,outputCostUsd=estimate.AccountCost.OutputUsd,
            todayCostUsd=estimate.TodayCost.Usd, todaySource=estimate.TodaySource, sessionCostUsd=estimate.SessionCost.Usd,
            exchangeRates=new { rates=exchange.Rates, asOf=exchange.AsOf, source=exchange.Source,
                isFallback=exchange.IsFallback, stale=exchange.AsOf is null || now-exchange.AsOf.Value>TimeSpan.FromHours(36) },
            todayTokens = todayCount, dailySparkline = days,
            conversations = local?.Sessions ?? 0, auxiliarySessions = local?.AuxiliarySessions ?? 0,
            sessionTokens = local?.LatestSessionTokens, currentModel = local?.LatestModel,
            localPartial = local?.IsPartial == true, localInvalidRecords = local?.InvalidRecords ?? 0,
            localUnreadableFiles = local?.UnreadableFiles ?? 0,
            activeGroupName = primary?.Name, fiveHour = Window(primary?.FiveHour, now), weekly = Window(primary?.Weekly, now),
            usageGroups = groups ?? [],
            weeklyFetchedAt = quota?.ObservedAt.ToUnixTimeMilliseconds() ?? 0,
            weeklyUpdatedAt = quota?.ObservedAt.ToLocalTime().ToString("HH:mm:ss") ?? "--",
            updatedAt = quota?.ObservedAt.ToLocalTime().ToString("HH:mm:ss") ?? "--",
            snapshotAt = now,
        };
        return (JsonObject)JsonSerializer.SerializeToNode(data)!;
    }

    private static object? Window(UsageWindow? window, DateTimeOffset now)
    {
        if (window is null) return null;
        return new
        {
            pct = window.RemainingPercent, resetTime = window.ResetsAt?.ToUniversalTime().ToString("O"),
            reset = Countdown(window.ResetsAt, now),
            timeRemainPct = QuotaPacing.RemainingFraction(window, now) is { } fraction ? (double?)(fraction * 100) : null,
        };
    }
    private static string Countdown(DateTimeOffset? reset, DateTimeOffset now)
    {
        if (reset is null) return "--";
        var until = reset.Value - now;
        if (until <= TimeSpan.Zero) return "--";
        if (until.TotalMinutes < 1) return "<1m";
        var minutes = (long)Math.Ceiling(until.TotalMinutes);
        if (minutes < 60) return $"{minutes}m";
        var hours = minutes / 60;
        if (hours < 24) return minutes % 60 > 0 ? $"{hours}h{minutes % 60}m" : $"{hours}h";
        return hours % 24 > 0 ? $"{hours / 24}d{hours % 24}h" : $"{hours / 24}d";
    }
}
