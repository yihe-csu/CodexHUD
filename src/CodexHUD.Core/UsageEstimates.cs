namespace CodexHUD.Core;

public sealed record UsageCost(decimal? Usd, decimal? SavedUsd, ApiRates? SampleRates, long InferredTokens)
{
    public decimal? InputUsd { get; init; }
    public decimal? CacheUsd { get; init; }
    public decimal? OutputUsd { get; init; }
    public long UnknownTierTokens { get; init; }
}
public sealed record EstimateSnapshot(TokenBreakdown? AccountComposition, UsageCost AccountCost,
    long HistoricalSampleTokens, DateOnly? SampleThrough, bool CompositionEstimated,
    long? TodayTokens, string TodaySource, UsageCost TodayCost, UsageCost RunCost,
    UsageCost SessionCost, long LocalTotalTokens, long InferredModelTokens);

public static class UsageEstimates
{
    private static readonly UsageCost Unknown = new(null,null,null,0);
    public static EstimateSnapshot Build(AccountActivitySnapshot? account, LocalTokenSnapshot? local, DateTimeOffset now)
    {
        var observed = local?.SourceAvailable == true ? local.Usage : [];
        var buckets = account?.DailyUsage;
        DateOnly? through = buckets?.Count > 0 ? buckets.Max(d => d.Date) : null;
        DateOnly? from = buckets?.Count > 0 ? buckets.Min(d => d.Date) : null;
        var history = observed.Where(e => (!through.HasValue || LocalDay(e.At) <= through)
            && (!from.HasValue || LocalDay(e.At) >= from)).ToArray();
        var sample = Sum(history);
        // Compatibility with numeric snapshots supplied by integrations without slices.
        if (observed.Count == 0 && local?.SourceAvailable == true) sample = local.Tokens;
        var allCost = Price(observed);
        var sampleCost = Price(history);
        var accountTotal = account?.Tokens;
        TokenBreakdown? composition = accountTotal == 0 ? TokenBreakdown.Zero
            : accountTotal is >= 0 && sample.TotalTokens > 0 ? Scale(sample, accountTotal.Value) : null;
        var accountCost = accountTotal == 0 ? new UsageCost(0,0,sampleCost.SampleRates,0) {InputUsd=0,CacheUsd=0,OutputUsd=0}
            : accountTotal is >= 0 && sample.TotalTokens > 0
                ? sampleCost with { Usd = sampleCost.Usd * accountTotal.Value / sample.TotalTokens,
                    SavedUsd = sampleCost.SavedUsd * accountTotal.Value / sample.TotalTokens,
                    InputUsd=sampleCost.InputUsd*accountTotal.Value/sample.TotalTokens,
                    CacheUsd=sampleCost.CacheUsd*accountTotal.Value/sample.TotalTokens,
                    OutputUsd=sampleCost.OutputUsd*accountTotal.Value/sample.TotalTokens }
                : Unknown;
        var today = DateOnly.FromDateTime(now.LocalDateTime);
        var todayObserved = observed.Where(e => LocalDay(e.At) == today).ToArray();
        var official = buckets?.LastOrDefault(d => d.Date == today);
        var live = local?.SourceAvailable == true ? (long?)Sum(todayObserved).TotalTokens : null;
        var todayCount = official?.Tokens ?? live;
        var todaySource = official is not null ? "official-account" : live is not null ? "local-real-time" : "unavailable";
        var dayCost = Price(todayObserved, allCost.SampleRates);
        if (official is not null)
        {
            if (official.Tokens == 0) dayCost = new(0,0,dayCost.SampleRates,0);
            else if (live > 0) dayCost = dayCost with { Usd = dayCost.Usd * official.Tokens / live.Value,
                SavedUsd = dayCost.SavedUsd * official.Tokens / live.Value };
            else if (sample.TotalTokens > 0) dayCost = sampleCost with { Usd = sampleCost.Usd * official.Tokens / sample.TotalTokens,
                SavedUsd = sampleCost.SavedUsd * official.Tokens / sample.TotalTokens };
            else dayCost = Unknown;
        }
        if (todayCount is null) dayCost = Unknown;
        var run = local?.CurrentRun;
        var runRootTurnId = run?.RootTurnId ?? run?.Id;
        var runUsage = run is null ? [] : observed.Where(e => MatchesRun(e.SessionId, e.TurnId, e.RootTurnId, e.At,
            run.SessionId, run.Id, runRootTurnId, run.StartedAt, run.CompletedAt, run.IncludedSessionIds)).ToArray();
        var runCost = run is null || (run.Tokens.TotalTokens>0 && runUsage.Length==0) ? Unknown : Price(runUsage, allCost.SampleRates);
        var session = observed.Where(e => e.SessionId == local?.LatestSessionId).ToArray();
        var sessionCost=local?.SourceAvailable != true || (local.LatestSessionTokens>0 && session.Length==0)
            ? Unknown : Price(session,allCost.SampleRates);
        return new(composition, accountCost, sample.TotalTokens, through, composition is not null && accountTotal > 0,
            todayCount,todaySource,dayCost,runCost,sessionCost,
            local?.TotalTokens ?? 0,allCost.InferredTokens);
    }
    public static DateOnly LocalDay(DateTimeOffset at) => DateOnly.FromDateTime(at.LocalDateTime);
    public static bool MatchesRun(string sessionId, string? turnId, string? rootTurnId, DateTimeOffset at,
        string runSessionId, string runId, string? runRootTurnId, DateTimeOffset startedAt, DateTimeOffset? completedAt,
        IReadOnlyCollection<string> includedChildSessions)
    {
        if (at < startedAt || (completedAt is not null && at > completedAt)) return false;
        if (sessionId == runSessionId) return turnId is null || turnId == runId;
        if (!includedChildSessions.Contains(sessionId)) return false;
        if (rootTurnId is not null && runRootTurnId is not null) return rootTurnId == runRootTurnId;
        return true;
    }
    private static TokenBreakdown Sum(IEnumerable<ObservedUsage> usage) =>
        usage.Aggregate(TokenBreakdown.Zero,(sum,item)=>sum.Add(item.Tokens));

    public static UsageCost Price(IReadOnlyList<ObservedUsage> usage, ApiRates? fallback = null)
    {
        decimal cost=0,saved=0,inputWeight=0,cacheWeight=0,outputWeight=0,weight=0,inp=0,cac=0,output=0;
        decimal inputCount=0,cacheCount=0,outputCount=0;
        long unknownTierTokens = 0;
        var unknown=TokenBreakdown.Zero;
        foreach(var item in usage)
        {
            if(!ApiPricingCatalog.IsExplicitServiceTier(item.ServiceTier)) unknownTierTokens += item.Tokens.TotalTokens;
            if(ApiPricingCatalog.For(item) is not { } rates) { unknown=unknown.Add(item.Tokens);continue; }
            cost+=rates.Cost(item.Tokens);saved+=rates.Saved(item.Tokens);
            inp+=item.Tokens.UncachedInputTokens*rates.Input/1_000_000m;
            cac+=item.Tokens.CachedInputTokens*rates.Cache/1_000_000m;
            output+=item.Tokens.OutputTokens*rates.Output/1_000_000m;
            var w=item.Tokens.TotalTokens;
            inputWeight+=rates.Input*w;cacheWeight+=rates.Cache*w;outputWeight+=rates.Output*w;weight+=w;
            inputCount+=item.Tokens.UncachedInputTokens;cacheCount+=item.Tokens.CachedInputTokens;outputCount+=item.Tokens.OutputTokens;
        }
        var sampleRates=weight>0 ? new ApiRates(
            inputCount>0 ? inp*1_000_000m/inputCount : inputWeight/weight,
            cacheCount>0 ? cac*1_000_000m/cacheCount : cacheWeight/weight,
            outputCount>0 ? output*1_000_000m/outputCount : outputWeight/weight) : fallback;
        if(unknown.TotalTokens>0)
        {
            if(sampleRates is null)return new(null,null,null,unknown.TotalTokens) { UnknownTierTokens=unknownTierTokens };
            cost+=sampleRates.Cost(unknown);saved+=sampleRates.Saved(unknown);
            inp+=unknown.UncachedInputTokens*sampleRates.Input/1_000_000m;
            cac+=unknown.CachedInputTokens*sampleRates.Cache/1_000_000m;
            output+=unknown.OutputTokens*sampleRates.Output/1_000_000m;
        }
        return new(cost,saved,sampleRates,unknown.TotalTokens) { InputUsd=inp,CacheUsd=cac,OutputUsd=output,UnknownTierTokens=unknownTierTokens };
    }
    public static TokenBreakdown Scale(TokenBreakdown sample, long target)
    {
        if(target==0)return TokenBreakdown.Zero;
        if(sample.TotalTokens<=0 || target<0)throw new ArgumentOutOfRangeException(nameof(target));
        var raw=new[]{(decimal)sample.UncachedInputTokens*target/sample.TotalTokens,
            (decimal)sample.CachedInputTokens*target/sample.TotalTokens,(decimal)sample.OutputTokens*target/sample.TotalTokens};
        var values=raw.Select(x=>(long)decimal.Floor(x)).ToArray();
        var remaining=target-values.Sum();
        foreach(var index in Enumerable.Range(0,3).OrderByDescending(i=>raw[i]-values[i]).Take((int)remaining)) values[index]++;
        return new(values[0]+values[1],values[1],values[2]);
    }
}
