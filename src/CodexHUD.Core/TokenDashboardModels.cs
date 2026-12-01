namespace CodexHUD.Core;

public sealed record TokenBreakdown(long InputTokens, long CachedInputTokens, long OutputTokens)
{
    public static readonly TokenBreakdown Zero = new(0, 0, 0);
    public long TotalTokens => checked(InputTokens + OutputTokens);
    public long UncachedInputTokens => InputTokens - CachedInputTokens;
    public bool IsValid => InputTokens >= 0 && CachedInputTokens >= 0 && CachedInputTokens <= InputTokens
        && OutputTokens >= 0 && InputTokens <= long.MaxValue - OutputTokens;
    public TokenBreakdown Add(TokenBreakdown other) => new(checked(InputTokens + other.InputTokens),
        checked(CachedInputTokens + other.CachedInputTokens), checked(OutputTokens + other.OutputTokens));
    public TokenBreakdown Subtract(TokenBreakdown other) => new(InputTokens - other.InputTokens,
        CachedInputTokens - other.CachedInputTokens, OutputTokens - other.OutputTokens);
}

public sealed record LocalTokenSnapshot(
    TokenBreakdown Tokens, int Sessions, int AuxiliarySessions, long LatestSessionTokens,
    string? LatestModel, DateTimeOffset? LatestActivityAt, DateTimeOffset ObservedAt,
    int UnreadableFiles = 0, int InvalidRecords = 0, int DuplicateEvents = 0)
{
    public long TotalTokens => Tokens.TotalTokens;
    public long CachedInputTokens => Tokens.CachedInputTokens;
    public long UncachedInputTokens => Tokens.UncachedInputTokens;
    public long OutputTokens => Tokens.OutputTokens;
    public bool IsPartial => UnreadableFiles > 0 || InvalidRecords > 0;
    public LocalRunSnapshot? CurrentRun { get; init; }
    public bool SourceAvailable { get; init; } = true;
    public IReadOnlyList<ObservedUsage> Usage { get; init; } = [];
    public string? LatestSessionId { get; init; }
}

public sealed record ObservedUsage(string SessionId, string? TurnId, DateTimeOffset At,
    TokenBreakdown Tokens, string? Model, string? ServiceTier = null, long? RequestInputTokens = null, string? RootTurnId = null);

public sealed record DailyTokenBucket(DateOnly Date, long Tokens);

public static class QuotaPacing
{
    public static double? RemainingFraction(UsageWindow? window, DateTimeOffset now)
    {
        if (window?.ResetsAt is not { } reset || window.WindowDurationMinutes is not > 0)
            return null;
        var fraction = (reset - now).TotalMinutes / window.WindowDurationMinutes.Value;
        return fraction is > 0 and <= 1 ? fraction : null;
    }
}

