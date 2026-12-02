using System.Buffers;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace CodexHUD.Core;

// Numeric-only append ledger: conversation text is neither retained nor cached.
public sealed class LocalTokenUsageReader
{
    private const int CacheVersion = 7;
    private const int MaxLineBytes = 16 * 1024 * 1024;
    private readonly string[] _roots;
    private readonly string _cachePath;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private Ledger? _ledger;
    public LocalTokenSnapshot? Current { get; private set; }

    public LocalTokenUsageReader(string[]? roots = null, string? cachePath = null)
    {
        var codexRoot = Environment.GetEnvironmentVariable("CODEX_HOME");
        if (string.IsNullOrWhiteSpace(codexRoot))
            codexRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        _roots = roots ?? [Path.Combine(codexRoot, "sessions"), Path.Combine(codexRoot, "archived_sessions")];
        _cachePath = cachePath ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "CodexHUD", "local-token-ledger.json");
    }

    public async Task<LocalTokenSnapshot> RefreshAsync(CancellationToken cancellationToken)
    {
        await _gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            _ledger ??= await LoadAsync(cancellationToken).ConfigureAwait(false);
            var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var unreadable = 0;
            var availableRoots = 0;
            foreach (var root in _roots)
            {
                try
                {
                    if (Directory.Exists(root))
                    {
                        foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
                            paths.Add(Path.GetFullPath(file));
                        availableRoots++;
                    }
                    else if (_ledger.Files.Keys.Any(path => path.StartsWith(Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar)
                        + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)))
                        unreadable++;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { unreadable++; }
            }
            // If enumeration failed, retain cached files as stale/partial instead of dropping their totals.
            if (unreadable > 0)
                foreach (var path in _ledger.Files.Keys) paths.Add(path);
            var dirty = false;
            foreach (var path in paths)
            {
                cancellationToken.ThrowIfCancellationRequested();
                try
                {
                    var info = new FileInfo(path);
                    if (!info.Exists) { unreadable++; continue; }
                    _ledger.Files.TryGetValue(path, out var entry);
                    var sameIdentity = entry is not null && info.Length >= entry.Offset
                        && await MatchesTailAsync(path, entry, cancellationToken).ConfigureAwait(false);
                    if (sameIdentity && entry!.Length == info.Length && entry.WriteTicks == info.LastWriteTimeUtc.Ticks)
                        continue;
                    if (!sameIdentity || entry is null || info.Length < entry.Length || (info.Length == entry.Length && info.LastWriteTimeUtc.Ticks != entry.WriteTicks))
                        entry = new FileLedger { SessionId = Path.GetFileNameWithoutExtension(path) };
                    await ScanAsync(path, entry, info.Length, cancellationToken).ConfigureAwait(false);
                    entry.Length = info.Length;
                    entry.WriteTicks = info.LastWriteTimeUtc.Ticks;
                    entry.TailHash = await ReadTailHashAsync(path, entry.Offset, cancellationToken).ConfigureAwait(false);
                    _ledger.Files[path] = entry;
                    dirty = true;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                { unreadable++; }
            }
            foreach (var removed in _ledger.Files.Keys.Where(p => !paths.Contains(p)).ToArray())
            { _ledger.Files.Remove(removed); dirty = true; }
            var available = _ledger.Files.Count > 0 || (availableRoots > 0 && paths.Count == 0);
            if (!available) unreadable = Math.Max(1, unreadable);
            Current = Aggregate(_ledger.Files.Values, unreadable) with { SourceAvailable = available };
            if (dirty) await SaveAsync(_ledger, cancellationToken).ConfigureAwait(false);
            return Current;
        }
        finally { _gate.Release(); }
    }

    private static async Task ScanAsync(string path, FileLedger entry, long length, CancellationToken cancellationToken)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read,
            FileShare.ReadWrite | FileShare.Delete, 128 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
        stream.Position = entry.Offset;
        var buffer = ArrayPool<byte>.Shared.Rent(128 * 1024);
        var pending = new ArrayBufferWriter<byte>();
        var oversized = false;
        var oversizedRelevant = false;
        long cursor = entry.Offset;
        try
        {
            while (cursor < length)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var read = await stream.ReadAsync(buffer.AsMemory(0, (int)Math.Min(buffer.Length, length - cursor)), cancellationToken).ConfigureAwait(false);
                if (read == 0) break;
                var start = 0;
                for (var i = 0; i < read; i++)
                {
                    if (buffer[i] != (byte)'\n') continue;
                    Append(buffer.AsSpan(start, i - start));
                    if (!oversized) ProcessLine(pending.WrittenSpan, entry);
                    else if (oversizedRelevant) entry.InvalidRecords++;
                    pending.Clear();
                    oversized = false;
                    entry.Offset = cursor + i + 1;
                    start = i + 1;
                }
                Append(buffer.AsSpan(start, read - start));
                cursor += read;
            }
            // Do not commit an incomplete final line; the next refresh rereads it from Offset.
        }
        finally { ArrayPool<byte>.Shared.Return(buffer); }

        void Append(ReadOnlySpan<byte> bytes)
        {
            if (oversized) return;
            if (pending.WrittenCount + bytes.Length > MaxLineBytes)
            {
                oversized = true;
                oversizedRelevant = IsUsagePrefix(pending.WrittenSpan);
                pending.Clear(); return;
            }
            pending.Write(bytes);
        }
    }

    private static bool IsUsagePrefix(ReadOnlySpan<byte> prefix)
    {
        try
        {
            var reader = new Utf8JsonReader(prefix, isFinalBlock: false, state: default);
            while (reader.Read())
            {
                if (reader.TokenType != JsonTokenType.PropertyName || !reader.ValueTextEquals("type")) continue;
                var depth = reader.CurrentDepth;
                if (!reader.Read() || reader.TokenType != JsonTokenType.String) continue;
                if (depth == 1 && (reader.ValueTextEquals("compacted") || reader.ValueTextEquals("response_item"))) return false;
                if (depth == 2) return reader.ValueTextEquals("token_count");
            }
        }
        catch (JsonException) { }
        return true;
    }

    private static void ProcessLine(ReadOnlySpan<byte> line, FileLedger entry)
    {
        if (line.IndexOf("token_count"u8) < 0 && line.IndexOf("session_meta"u8) < 0 && line.IndexOf("turn_context"u8) < 0
            && line.IndexOf("task_started"u8) < 0 && line.IndexOf("task_complete"u8) < 0 && line.IndexOf("turn_aborted"u8) < 0
            && line.IndexOf("thread_settings_applied"u8) < 0)
            return;
        try
        {
            using var document = JsonDocument.Parse(line.ToArray());
            var root = document.RootElement;
            if (!root.TryGetProperty("type", out var kind) || !root.TryGetProperty("payload", out var payload)
                || payload.ValueKind != JsonValueKind.Object) return;
            if (kind.GetString() == "session_meta")
            {
                entry.SessionId = String(payload, "id") ?? entry.SessionId;
                entry.StartedAt = Timestamp(payload, "timestamp") ?? entry.StartedAt;
                entry.ParentSessionId = String(payload, "parent_thread_id");
                entry.Auxiliary = String(payload, "parent_thread_id") is not null
                    || (payload.TryGetProperty("source", out var source) && source.ValueKind == JsonValueKind.Object && source.TryGetProperty("subagent", out _));
                return;
            }
            if (kind.GetString() == "turn_context")
            {
                var newTurnId = String(payload, "turn_id");
                var payloadRootId = String(payload, "root_turn_id");
                var turnChanged = newTurnId is not null && !string.Equals(newTurnId, entry.CurrentTurnId, StringComparison.Ordinal);
                if (turnChanged)
                {
                    ApplyPendingSettings(entry);
                    entry.CurrentTurnId = newTurnId;
                    entry.CurrentRootTurnId = payloadRootId;
                }
                else
                {
                    entry.CurrentTurnId = newTurnId ?? entry.CurrentTurnId;
                    entry.CurrentRootTurnId = payloadRootId ?? entry.CurrentRootTurnId;
                }
                if (payloadRootId is not null && entry.CurrentTurnId is not null)
                {
                    for (var i = 0; i < entry.Runs.Count; i++)
                        if (string.Equals(entry.Runs[i].Id, entry.CurrentTurnId, StringComparison.Ordinal))
                            entry.Runs[i] = entry.Runs[i] with { RootTurnId = payloadRootId };
                    for (var i = 0; i < entry.Events.Count; i++)
                        if (string.Equals(entry.Events[i].TurnId, entry.CurrentTurnId, StringComparison.Ordinal) && entry.Events[i].RootTurnId is null)
                            entry.Events[i] = entry.Events[i] with { RootTurnId = payloadRootId };
                }
                entry.Model = String(payload, "model") ?? entry.Model;
                entry.ServiceTier = String(payload, "service_tier") ?? String(payload, "speed") ?? entry.ServiceTier;
                return;
            }
            if (kind.GetString() == "event_msg" && String(payload, "type") == "thread_settings_applied")
            {
                var targetThread = String(payload, "thread_id");
                if (targetThread is not null && !string.IsNullOrEmpty(entry.SessionId)
                    && !string.Equals(targetThread, entry.SessionId, StringComparison.Ordinal))
                    return;
                var isFullSettings = payload.TryGetProperty("thread_settings", out var ts) && ts.ValueKind == JsonValueKind.Object;
                var settings = isFullSettings ? ts : payload;
                var model = String(settings, "model");
                var hasTier = settings.TryGetProperty("service_tier", out var tierProp) || settings.TryGetProperty("speed", out tierProp);
                var tierVal = hasTier && tierProp.ValueKind == JsonValueKind.String ? tierProp.GetString() : null;
                var updateTier = hasTier || isFullSettings;
                if (entry.InTurn)
                {
                    if (model is not null) entry.PendingModel = model;
                    if (updateTier) { entry.PendingServiceTier = tierVal; entry.HasPendingServiceTier = true; }
                }
                else
                {
                    if (model is not null) entry.Model = model;
                    if (updateTier) entry.ServiceTier = tierVal;
                }
                return;
            }
            if (kind.GetString() == "event_msg" && String(payload, "type") is "task_started" or "task_complete" or "turn_aborted")
            {
                if (Timestamp(root, "timestamp") is { } time)
                {
                    var eventKind = String(payload, "type")!;
                    var payloadTurnId = String(payload, "turn_id");
                    var payloadRootId = String(payload, "root_turn_id");
                    if (eventKind == "task_started")
                    {
                        var isNewTurn = payloadTurnId is not null && !string.Equals(payloadTurnId, entry.CurrentTurnId, StringComparison.Ordinal);
                        ApplyPendingSettings(entry);
                        entry.InTurn = true;
                        var turnId = payloadTurnId ?? entry.CurrentTurnId;
                        if (isNewTurn) entry.CurrentRootTurnId = payloadRootId;
                        else if (payloadRootId is not null) entry.CurrentRootTurnId = payloadRootId;
                        if (turnId is not null)
                        {
                            entry.CurrentTurnId = turnId;
                            entry.Runs.Add(new RunEvent(turnId, eventKind, time, entry.CurrentRootTurnId ?? turnId));
                        }
                    }
                    else
                    {
                        var turnId = payloadTurnId ?? entry.CurrentTurnId;
                        var runRoot = payloadRootId ?? (string.Equals(turnId, entry.CurrentTurnId, StringComparison.Ordinal) ? entry.CurrentRootTurnId : null);
                        if (turnId is not null)
                        {
                            entry.CurrentTurnId = turnId;
                            entry.Runs.Add(new RunEvent(turnId, eventKind, time, runRoot ?? turnId));
                        }
                        entry.InTurn = false;
                        entry.CurrentRootTurnId = null;
                        ApplyPendingSettings(entry);
                    }
                }
                return;
            }
            if (kind.GetString() != "event_msg" || String(payload, "type") != "token_count"
                || !payload.TryGetProperty("info", out var info) || info.ValueKind != JsonValueKind.Object) return;
            if (!info.TryGetProperty("total_token_usage", out var totalElement) || ReadUsage(totalElement) is not { } total
                || Timestamp(root, "timestamp") is not { } at)
            { entry.InvalidRecords++; return; }
            if (entry.Previous == total) return;
            entry.Previous = total;
            var lastUsage = info.TryGetProperty("last_token_usage", out var last) ? ReadUsage(last) : null;
            var keyText = string.Create(CultureInfo.InvariantCulture,
                $"{at.UtcTicks}:{total.InputTokens}:{total.CachedInputTokens}:{total.OutputTokens}");
            var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(keyText)));
            entry.Events.Add(new UsageEvent(key, total, lastUsage, at, entry.Model, entry.CurrentTurnId, entry.ServiceTier, entry.CurrentRootTurnId));
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException or FormatException or OverflowException)
        { entry.InvalidRecords++; }
    }

    private static TokenBreakdown? ReadUsage(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.Object || !Number(value, "input_tokens", out var input)
            || !Number(value, "cached_input_tokens", out var cached) || !Number(value, "output_tokens", out var output)) return null;
        var result = new TokenBreakdown(input, cached, output);
        if (!result.IsValid) return null;
        return Number(value, "total_tokens", out var declared) && declared != result.TotalTokens ? null : result;
    }

    private static LocalTokenSnapshot Aggregate(IEnumerable<FileLedger> files, int unreadable)
    {
        var sessions = new Dictionary<string, SessionTotal>(StringComparer.Ordinal);
        var contributions = new Dictionary<string, Contribution>(StringComparer.Ordinal);
        var total = TokenBreakdown.Zero;
        var allFiles = files.ToArray();
        var invalid = allFiles.Sum(file => file.InvalidRecords);
        var duplicates = 0;
        foreach (var group in allFiles.GroupBy(file => file.SessionId).OrderBy(g => g.Min(file => file.StartedAt)).ThenBy(g => g.Key, StringComparer.Ordinal))
        {
            var session = new SessionTotal { Auxiliary = group.Any(file => file.Auxiliary) };
            sessions[group.Key] = session;
            // Cluster files that share a common event AND remain monotonically non-decreasing when merged
            // (reconciles complementary/overlapping archives without double-counting), while keeping
            // independent cumulative baselines (e.g. interleaved streams) strictly isolated.
            var clusters = BuildBaselineClusters(group.OrderBy(f => f.StartedAt).ThenByDescending(f => f.Events.Count));
            foreach (var cluster in clusters)
            {
                UsageEvent? previous = null;
                foreach (var entry in cluster)
                {
                    if (previous?.Total == entry.Total) continue;
                    var delta = previous is null ? null : entry.Total.Subtract(previous.Total);
                    var reliable = delta?.IsValid == true;
                    if (!reliable) delta = entry.Last;
                    var candidate = delta is { IsValid: true } ? new Contribution(delta, group.Key, entry.At, entry.Model,
                        reliable ? previous!.At : null, entry.TurnId, entry.ServiceTier, entry.Last?.InputTokens ?? delta.InputTokens, entry.RootTurnId) : null;
                    previous = entry;
                    if (candidate is null) { invalid++; continue; }
                    if (candidate.Usage.TotalTokens == 0) continue;
                    if (contributions.TryGetValue(entry.Key, out var old))
                    {
                        duplicates++;
                        // Prefer a known, closer preceding snapshot from the same baseline while preserving metadata from either copy.
                        var winner = candidate.PreviousAt is not null && (old.PreviousAt is null || candidate.PreviousAt > old.PreviousAt)
                            ? candidate : old;
                        var other = ReferenceEquals(winner, candidate) ? old : candidate;
                        contributions[entry.Key] = winner with
                        {
                            Model = winner.Model ?? other.Model,
                            TurnId = winner.TurnId ?? other.TurnId,
                            ServiceTier = winner.ServiceTier ?? other.ServiceTier,
                            RootTurnId = winner.RootTurnId ?? other.RootTurnId
                        };
                    }
                    else contributions[entry.Key] = candidate;
                }
            }
        }
        foreach (var entry in contributions.Values)
        {
            total = total.Add(entry.Usage);
            var session = sessions[entry.SessionId];
            session.Tokens = checked(session.Tokens + entry.Usage.TotalTokens);
                if (session.LatestAt is null || entry.At >= session.LatestAt)
                { session.LatestAt = entry.At; session.Model = entry.Model; }
        }
        var latest = sessions.Values.Where(s => !s.Auxiliary && s.Tokens > 0).OrderByDescending(s => s.LatestAt).FirstOrDefault();
        var run = BuildRun(allFiles, contributions.Values);
        return new LocalTokenSnapshot(total, sessions.Values.Count(s => !s.Auxiliary && s.Tokens > 0),
            sessions.Values.Count(s => s.Auxiliary && s.Tokens > 0), latest?.Tokens ?? 0, latest?.Model, latest?.LatestAt,
            DateTimeOffset.UtcNow, unreadable, invalid, duplicates)
        {
            CurrentRun = run, LatestSessionId = sessions.FirstOrDefault(p => ReferenceEquals(p.Value, latest)).Key,
            Usage = contributions.Values.Select(e => new ObservedUsage(e.SessionId,e.TurnId,e.At,e.Usage,e.Model,e.ServiceTier,e.RequestInputTokens,e.RootTurnId)).ToArray()
        };
    }

    private static void ApplyPendingSettings(FileLedger entry)
    {
        if (entry.PendingModel is not null) { entry.Model = entry.PendingModel; entry.PendingModel = null; }
        if (entry.HasPendingServiceTier) { entry.ServiceTier = entry.PendingServiceTier; entry.PendingServiceTier = null; entry.HasPendingServiceTier = false; }
    }

    private static UsageEvent MergeUsageEvents(IEnumerable<UsageEvent> group)
    {
        UsageEvent? first = null;
        TokenBreakdown? last = null;
        string? model = null, turnId = null, serviceTier = null, rootTurnId = null;
        foreach (var e in group)
        {
            first ??= e;
            last ??= e.Last;
            model ??= e.Model;
            turnId ??= e.TurnId;
            serviceTier ??= e.ServiceTier;
            rootTurnId ??= e.RootTurnId;
        }
        return first! with { Last = last, Model = model, TurnId = turnId, ServiceTier = serviceTier, RootTurnId = rootTurnId };
    }

    private static List<List<UsageEvent>> BuildBaselineClusters(IEnumerable<FileLedger> files)
    {
        var clusters = new List<(HashSet<string> Keys, List<UsageEvent> Events)>();
        foreach (var file in files)
        {
            var ordered = file.Events.GroupBy(e => e.Key)
                .Select(MergeUsageEvents)
                .OrderBy(e => e.At).ToList();
            foreach (var segment in SplitMonotonicSegments(ordered))
                clusters.Add((new HashSet<string>(segment.Select(e => e.Key), StringComparer.Ordinal), segment));
        }
        bool merged;
        do
        {
            merged = false;
            for (var i = 0; i < clusters.Count && !merged; i++)
            {
                for (var j = i + 1; j < clusters.Count; j++)
                {
                    var sharesKey = clusters[j].Events.Any(e => clusters[i].Keys.Contains(e.Key));
                    var headRepeat = !sharesKey && (IsTruncatedHeadRepeat(clusters[i].Events, clusters[j].Events)
                        || IsTruncatedHeadRepeat(clusters[j].Events, clusters[i].Events));
                    if (!sharesKey && !headRepeat) continue;
                    var candidate = clusters[i].Events.Concat(clusters[j].Events)
                        .GroupBy(e => e.Key)
                        .Select(MergeUsageEvents)
                        .OrderBy(e => e.At).ToList();
                    if (!IsCompatibleSingleStream(candidate, allowZeroDeltaAtTotal: headRepeat)) continue;
                    foreach (var e in clusters[j].Events) clusters[i].Keys.Add(e.Key);
                    clusters[i] = (clusters[i].Keys, candidate);
                    clusters.RemoveAt(j);
                    merged = true;
                    break;
                }
            }
        } while (merged);
        return clusters.Select(c => c.Events).ToList();
    }

    private static bool IsTruncatedHeadRepeat(List<UsageEvent> anchor, List<UsageEvent> tail)
    {
        if (anchor.Count == 0 || tail.Count == 0) return false;
        var head = tail[0];
        return anchor.Any(a => a.Total == head.Total && a.At <= head.At);
    }

    private static List<List<UsageEvent>> SplitMonotonicSegments(List<UsageEvent> ordered)
    {
        var segments = new List<List<UsageEvent>>();
        List<UsageEvent>? current = null;
        UsageEvent? prev = null;
        foreach (var e in ordered)
        {
            var split = false;
            if (prev is not null && prev.Total != e.Total)
            {
                var delta = e.Total.Subtract(prev.Total);
                if (!delta.IsValid || (e.Last is { IsValid: true } last && !delta.Subtract(last).IsValid))
                    split = true;
            }
            if (current is null || split)
            {
                current = [];
                segments.Add(current);
            }
            current.Add(e);
            prev = e;
        }
        return segments;
    }

    private static bool IsCompatibleSingleStream(List<UsageEvent> ordered, bool allowZeroDeltaAtTotal = false)
    {
        for (var i = 1; i < ordered.Count; i++)
        {
            var delta = ordered[i].Total.Subtract(ordered[i - 1].Total);
            if (!delta.IsValid) return false;
            if (delta.TotalTokens == 0)
            {
                if (!allowZeroDeltaAtTotal) return false;
                continue;
            }
            if (ordered[i].Last is { IsValid: true } last && !delta.Subtract(last).IsValid) return false;
        }
        return true;
    }

    private static readonly TimeSpan ActiveRunStaleWindow = TimeSpan.FromMinutes(30);

    private static LocalRunSnapshot? BuildRun(FileLedger[] files, IEnumerable<Contribution> contributions)
    {
        var contributionList = contributions as IList<Contribution> ?? contributions.ToList();
        var starts = files.Where(file => !file.Auxiliary).SelectMany(file => file.Runs
            .Where(run => run.Kind == "task_started").Select(run => (File: file, Event: run))).ToList();
        if (starts.Count == 0) return null;

        var sessionLatestActivity = new Dictionary<string, DateTimeOffset>(StringComparer.Ordinal);
        void TrackActivity(string sessionId, DateTimeOffset at)
        {
            if (!sessionLatestActivity.TryGetValue(sessionId, out var prev) || at > prev)
                sessionLatestActivity[sessionId] = at;
        }
        foreach (var file in files)
        {
            foreach (var r in file.Runs) TrackActivity(file.SessionId, r.At);
            foreach (var e in file.Events) TrackActivity(file.SessionId, e.At);
        }
        foreach (var c in contributionList) TrackActivity(c.SessionId, c.At);

        var latestObservedAt = sessionLatestActivity.Values.DefaultIfEmpty(DateTimeOffset.MinValue).Max();
        var staleCutoff = latestObservedAt > DateTimeOffset.MinValue + ActiveRunStaleWindow
            ? latestObservedAt - ActiveRunStaleWindow
            : DateTimeOffset.MinValue;

        var candidates = starts.Select(s =>
        {
            var sid = s.File.SessionId;
            var sessionRuns = files.Where(f => f.SessionId == sid).SelectMany(f => f.Runs).ToList();
            var ended = sessionRuns
                .Where(run => run.Id == s.Event.Id && run.Kind != "task_started" && run.At >= s.Event.At)
                .OrderByDescending(run => run.At).FirstOrDefault();
            var superseded = sessionRuns.Any(run =>
                run.Kind == "task_started" && run.Id != s.Event.Id && run.At > s.Event.At);
            var lastAct = sessionLatestActivity.TryGetValue(sid, out var act) && act > s.Event.At ? act : s.Event.At;
            var isFreshActive = ended is null && !superseded && lastAct >= staleCutoff;
            return (Start: s, Ended: ended, LastActivity: lastAct, IsFreshActive: isFreshActive);
        }).ToList();

        // Prefer actively running non-stale turns over shorter side turns that started later and already completed.
        var picked = candidates
            .Where(c => c.IsFreshActive)
            .OrderByDescending(c => c.LastActivity)
            .ThenByDescending(c => c.Start.Event.At)
            .FirstOrDefault();
        if (picked.Start.File is null)
        {
            picked = candidates
                .OrderByDescending(c => c.Ended?.At ?? c.Start.Event.At)
                .ThenByDescending(c => c.Start.Event.At)
                .FirstOrDefault();
        }
        var start = picked.Start;
        if (start.File is null) return null;
        var sessionId = start.File.SessionId;
        var endedRun = picked.Ended;
        var included = new HashSet<string>(StringComparer.Ordinal) { sessionId };
        bool changed;
        do
        {
            changed = false;
            foreach (var file in files)
                if (file.ParentSessionId is not null && included.Contains(file.ParentSessionId) && included.Add(file.SessionId)) changed = true;
        } while (changed);
        var childSessions = included.Where(id => id != sessionId).ToArray();
        var runRootTurnId = start.Event.RootTurnId ?? start.Event.Id;
        var usage = TokenBreakdown.Zero;
        long peak = 0;
        var steps = 0;
        foreach (var contribution in contributionList)
        {
            if (!UsageEstimates.MatchesRun(contribution.SessionId, contribution.TurnId, contribution.RootTurnId, contribution.At,
                sessionId, start.Event.Id, runRootTurnId, start.Event.At, endedRun?.At, childSessions)) continue;
            usage = usage.Add(contribution.Usage);
            peak = Math.Max(peak, contribution.Usage.TotalTokens);
            steps++;
        }
        return new LocalRunSnapshot(sessionId, start.Event.Id, start.Event.At, endedRun?.At, endedRun is null, usage, steps, peak)
        { IncludedSessionIds = childSessions, RootTurnId = runRootTurnId };
    }

    private async Task<Ledger> LoadAsync(CancellationToken cancellationToken)
    {
        try
        {
            await using var stream = File.OpenRead(_cachePath);
            var ledger = await JsonSerializer.DeserializeAsync<Ledger>(stream, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (ledger?.Version == CacheVersion && ledger.Files is not null && ledger.Files.Values.All(file =>
                file is not null && file.Events is not null && file.Offset >= 0 && file.Length >= file.Offset
                && file.Events.All(e => e is not null && e.Total is { IsValid: true } && !string.IsNullOrEmpty(e.Key)))) return ledger;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { }
        return new Ledger();
    }

    private static async Task<bool> MatchesTailAsync(string path, FileLedger entry, CancellationToken token) =>
        !string.IsNullOrEmpty(entry.TailHash) && entry.TailHash == await ReadTailHashAsync(path, entry.Offset, token).ConfigureAwait(false);

    private static async Task<string> ReadTailHashAsync(string path, long offset, CancellationToken token)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 4096, true);
        var start = Math.Max(0, offset - 1024);
        stream.Position = start;
        var bytes = new byte[(int)(offset - start)];
        await stream.ReadExactlyAsync(bytes, token).ConfigureAwait(false);
        return Convert.ToHexString(SHA256.HashData(bytes));
    }

    private async Task SaveAsync(Ledger ledger, CancellationToken cancellationToken)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(_cachePath))!);
            var temp = _cachePath + ".tmp";
            await using (var stream = File.Create(temp))
                await JsonSerializer.SerializeAsync(stream, ledger, cancellationToken: cancellationToken).ConfigureAwait(false);
            File.Move(temp, _cachePath, overwrite: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    private static bool Number(JsonElement value, string key, out long number)
    { number = 0; return value.TryGetProperty(key, out var property) && property.ValueKind == JsonValueKind.Number && property.TryGetInt64(out number); }
    private static string? String(JsonElement value, string key) => value.TryGetProperty(key, out var property) && property.ValueKind == JsonValueKind.String ? property.GetString() : null;
    private static DateTimeOffset? Timestamp(JsonElement value, string key) =>
        DateTimeOffset.TryParse(String(value, key), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var time) ? time : null;

    public sealed class Ledger
    {
        public int Version { get; set; } = CacheVersion;
        public Dictionary<string, FileLedger> Files { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    }
    public sealed class FileLedger
    {
        public string SessionId { get; set; } = "";
        public string? ParentSessionId { get; set; }
        public bool Auxiliary { get; set; }
        public DateTimeOffset StartedAt { get; set; }
        public long Offset { get; set; }
        public long Length { get; set; }
        public long WriteTicks { get; set; }
        public int InvalidRecords { get; set; }
        public string? Model { get; set; }
        public string? ServiceTier { get; set; }
        public TokenBreakdown? Previous { get; set; }
        public string? TailHash { get; set; }
        public List<UsageEvent> Events { get; set; } = [];
        public string? CurrentTurnId { get; set; }
        public string? CurrentRootTurnId { get; set; }
        public bool InTurn { get; set; }
        public string? PendingModel { get; set; }
        public string? PendingServiceTier { get; set; }
        public bool HasPendingServiceTier { get; set; }
        public List<RunEvent> Runs { get; set; } = [];
    }
    public sealed record UsageEvent(string Key, TokenBreakdown Total, TokenBreakdown? Last, DateTimeOffset At, string? Model,
        string? TurnId = null, string? ServiceTier = null, string? RootTurnId = null);
    public sealed record RunEvent(string Id, string Kind, DateTimeOffset At, string? RootTurnId = null);
    private sealed record Contribution(TokenBreakdown Usage, string SessionId, DateTimeOffset At, string? Model, DateTimeOffset? PreviousAt,
        string? TurnId, string? ServiceTier, long RequestInputTokens, string? RootTurnId = null);
    private sealed class SessionTotal
    {
        public bool Auxiliary;
        public long Tokens;
        public DateTimeOffset? LatestAt;
        public string? Model;
    }
}

