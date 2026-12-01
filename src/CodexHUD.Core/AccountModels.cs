namespace CodexHUD.Core;

public sealed record UsageWindow(int RemainingPercent, int UsedPercent, DateTimeOffset? ResetsAt, long? WindowDurationMinutes);
public sealed record QuotaGroup(string Id, string Name, UsageWindow? FiveHour, UsageWindow? Weekly);
public sealed record AccountQuotaSnapshot(IReadOnlyList<QuotaGroup> Groups, DateTimeOffset ObservedAt);
public sealed record AccountActivitySnapshot(long? Tokens, IReadOnlyList<DailyTokenBucket>? DailyUsage, DateTimeOffset ObservedAt);
public sealed record LocalRunSnapshot(string SessionId, string Id, DateTimeOffset StartedAt, DateTimeOffset? CompletedAt,
    bool IsRunning, TokenBreakdown Tokens, int Steps, long PeakTokens)
{
    public IReadOnlyList<string> IncludedSessionIds { get; init; } = [];
    public string? RootTurnId { get; init; }
}
