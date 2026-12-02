using System.Text.Json;

using CodexHUD.Core;
using System.Reflection;

internal static class TokenDashboardTests
{
    public static async Task RunAsync()
    {
        var tempBase = Path.GetFullPath(Path.GetTempPath());
        var root = Path.GetFullPath(Path.Combine(tempBase, "CodexHUD-tests-" + Guid.NewGuid()));
        Directory.CreateDirectory(root);
        try
        {
            var sessions = Path.Combine(root, "sessions");
            var archives = Path.Combine(root, "archives");
            Directory.CreateDirectory(sessions);
            Directory.CreateDirectory(archives);
            var path = Path.Combine(sessions, "a.jsonl");
            var content = Meta("a") + Event(1, 100, 80, 10, 100, 80, 10)
                + Event(2, 100, 80, 10, 100, 80, 10) + Event(3, 140, 110, 20, 40, 30, 10);
            await File.WriteAllTextAsync(path, content);
            var readerType = typeof(LocalTokenUsageReader).Assembly.GetType("CodexHUD.Core.LocalTokenUsageReader");
            object? reader = readerType is null ? null : Activator.CreateInstance(readerType,
                new object[] { new[] { sessions, archives }, Path.Combine(root, "ledger.json") });
            var snapshot = await Read(reader);
            Equal(160L, Number(snapshot, "TotalTokens"), "cached input is a subset, repeated cumulative counters are ignored");
            Equal(110L, Number(snapshot, "CachedInputTokens"), "cached input is counted once");
            var extra = Event(4, 180, 140, 25, 40, 30, 5);
            await File.AppendAllTextAsync(path, extra[..(extra.Length / 2)]);
            Equal(160, Number(await Read(reader), "TotalTokens"), "partial final JSONL does not commit a false counter");
            await File.AppendAllTextAsync(path, extra[(extra.Length / 2)..]);
            Equal(205, Number(await Read(reader), "TotalTokens"), "completed appended line contributes only its delta");
            content += extra;
            await File.WriteAllTextAsync(Path.Combine(archives, "copy.jsonl"), content);
            Equal(205, Number(await Read(reader), "TotalTokens"), "archived duplicate with the same session is not counted twice");
            var fork = Meta("fork") + content[(content.IndexOf('\n') + 1)..]
                + Event(5, 200, 160, 30, 20, 20, 5);
            await File.WriteAllTextAsync(Path.Combine(sessions, "fork.jsonl"), fork);
            Equal(230, Number(await Read(reader), "TotalTokens"), "copied fork history contributes only its new 25 tokens");
            await File.WriteAllTextAsync(Path.Combine(sessions, "child.jsonl"), Meta("child", "a")
                + Event(6, 1000, 900, 100, 10, 8, 2));
            snapshot = await Read(reader);
            Equal(242, Number(snapshot, "TotalTokens"), "inherited first counters contribute last usage instead of parent history");
            Equal(2, Number(snapshot, "Sessions"), "user sessions and auxiliary sessions are distinct");
            Equal(1, Number(snapshot, "AuxiliarySessions"), "auxiliary usage is included with a separate count");
            await File.AppendAllTextAsync(path, Event(7, 10, 5, 2, 10, 5, 2));
            Equal(254, Number(await Read(reader), "TotalTokens"), "a reset begins a new local counter segment");
            await File.AppendAllTextAsync(path, "{\"type\":\"token_count\",BROKEN}\n");
            snapshot = await Read(reader);
            Equal(254, Number(snapshot, "TotalTokens"), "malformed event does not fabricate usage");
            if (Number(snapshot, "InvalidRecords") == 0) throw new Exception("Malformed records must be reported");
            var restored = new LocalTokenUsageReader([sessions, archives], Path.Combine(root, "ledger.json"));
            Equal(254, (await restored.RefreshAsync(CancellationToken.None)).TotalTokens, "persisted offsets and events survive restart");
            await File.WriteAllTextAsync(path, Meta("a") + Event(9, 5, 2, 1, 5, 2, 1));
            Equal(248, (await restored.RefreshAsync(CancellationToken.None)).TotalTokens, "truncation is rescanned while archive history is retained once");

            using var json = JsonDocument.Parse("""{"summary":{"lifetimeTokens":500},"dailyUsageBuckets":[{"startDate":"2026-11-30","tokens":0},{"startDate":"2026-11-29","tokens":8},{"startDate":"2026-11-29","tokens":9},{"startDate":"bad","tokens":5},{"startDate":"2026-11-28","tokens":-1}]}""");
            var parsed = CodexRpcClient.ParseActivity(json.RootElement);
            Equal(2, parsed.DailyUsage!.Count, "daily dates are validated and deduplicated without summing duplicates");
            Equal(9, parsed.DailyUsage[0].Tokens, "duplicate daily bucket is replaced, not added");
            Equal(0, parsed.DailyUsage[1].Tokens, "an explicit zero day remains known zero");

            var overlap = Path.Combine(root, "overlap");
            var overlapArchive = Path.Combine(root, "overlap-archive");
            Directory.CreateDirectory(overlap); Directory.CreateDirectory(overlapArchive);
            var e1 = Event(11, 90, 70, 10, 90, 70, 10);
            var e2 = Event(12, 180, 140, 20, 45, 35, 5);
            await File.WriteAllTextAsync(Path.Combine(overlap, "tail.jsonl"), Meta("same") + e2);
            await File.WriteAllTextAsync(Path.Combine(overlapArchive, "full.jsonl"), Meta("same") + e1 + e2);
            var overlapReader = new LocalTokenUsageReader([overlap, overlapArchive], Path.Combine(root, "overlap-cache.json"));
            Equal(200, (await overlapReader.RefreshAsync(CancellationToken.None)).TotalTokens,
                "overlapping archive fills gaps before deltas are reconstructed");
            var replacement = Path.Combine(overlap, "tail.jsonl");
            var oldLength = new FileInfo(replacement).Length;
            await File.WriteAllTextAsync(replacement, Meta("new") + Event(13, 5, 2, 1, 5, 2, 1)
                + JsonSerializer.Serialize(new { type = "ignored", padding = new string('x', (int)oldLength + 100) }) + "\n");
            Equal(206, (await overlapReader.RefreshAsync(CancellationToken.None)).TotalTokens,
                "replacement that grows past old length discards stale identity and events");
            var off = overlap + "-offline";
            if (!Path.GetFullPath(off).StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                throw new Exception("Test move leaves fixture directory");
            Directory.Move(overlap, off);
            var offline = await overlapReader.RefreshAsync(CancellationToken.None);
            Equal(206, offline.TotalTokens, "temporarily unavailable source retains cached totals");
            if (!offline.IsPartial) throw new Exception("Unavailable source must be marked partial");

            var runs = Path.Combine(root, "runs");
            Directory.CreateDirectory(runs);
            var runPath = Path.Combine(runs, "run.jsonl");
            string Life(string kind, int second) => JsonSerializer.Serialize(new
            { timestamp = $"2026-12-01T00:00:{second:00}Z", type = "event_msg", payload = new { type = kind, turn_id = "turn" } }) + "\n";
            await File.WriteAllTextAsync(runPath, Meta("run") + Life("task_started", 30) + Event(31, 100, 80, 10, 100, 80, 10));
            var runReader = new LocalTokenUsageReader([runs], Path.Combine(root, "run-cache.json"));
            var running = await runReader.RefreshAsync(CancellationToken.None);
            if (running.CurrentRun?.IsRunning != true || running.CurrentRun.Tokens.TotalTokens != 110)
                throw new Exception("Lifecycle start must create measured running state");
            await File.WriteAllTextAsync(Path.Combine(runs, "child.jsonl"), Meta("child", "run") + Event(32, 10, 8, 2, 10, 8, 2));
            var withChild = await runReader.RefreshAsync(CancellationToken.None);
            Equal(122, withChild.CurrentRun!.Tokens.TotalTokens, "run totals include child sessions in the same time window");
            await File.AppendAllTextAsync(runPath, Life("task_complete", 33));
            var finished = await runReader.RefreshAsync(CancellationToken.None);
            if (finished.CurrentRun?.IsRunning != false || finished.CurrentRun.CompletedAt is null)
                throw new Exception("Lifecycle completion must end running state");
            if(finished.Usage.Count!=2 || !finished.CurrentRun.IncludedSessionIds.Contains("child"))
                throw new Exception("Deduplicated slices and child scope must be available for pricing");
            var huge=Path.Combine(root,"huge");
            Directory.CreateDirectory(huge);
            await File.WriteAllTextAsync(Path.Combine(huge,"large.jsonl"),Meta("large")
                + "{\"type\":\"compacted\",\"payload\":{\"padding\":\"" + new string('x',17*1024*1024) + "\"}}\n"
                + "{\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-6.2-sol\",\"service_tier\":\"priority\"}}\n"
                + Event(40,100,80,10,100,80,10));
            var hugeSnapshot=await new LocalTokenUsageReader([huge],Path.Combine(root,"huge-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(0,hugeSnapshot.InvalidRecords,"unrelated oversized compacted records are not invalid usage");
            if(hugeSnapshot.Usage.Single().ServiceTier!="priority")throw new Exception("Observed service tier was lost");

            // Regression: interleaved logs for the same SessionId with independent cumulative baselines must not cross-subtract
            var interleaved = Path.Combine(root, "interleaved");
            Directory.CreateDirectory(interleaved);
            string TurnCtx(string turnId, string? tier = null) => JsonSerializer.Serialize(new
            { type = "turn_context", payload = new { model = "gpt-6.2-sol", turn_id = turnId, service_tier = tier } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(interleaved, "stream-a.jsonl"), Meta("shared")
                + TurnCtx("turn-a", "ultrafast") + TurnCtx("turn-a", null)
                + Life("task_started", 10).Replace("\"turn\"", "\"turn-a\"")
                + Event(12, 72_200_000, 70_000_000, 200_000, 200_000, 180_000, 10_000)
                + Event(14, 72_480_000, 70_250_000, 210_000, 280_000, 250_000, 10_000));
            await File.WriteAllTextAsync(Path.Combine(interleaved, "stream-b.jsonl"), Meta("shared")
                + TurnCtx("turn-b", null)
                + Life("task_started", 11).Replace("\"turn\"", "\"turn-b\"")
                + Event(13, 280_000, 250_000, 8_819, 280_000, 250_000, 8_819)
                + Event(15, 570_000, 500_000, 18_819, 290_000, 250_000, 10_000));
            var interSnap = await new LocalTokenUsageReader([interleaved], Path.Combine(root, "inter-cache.json")).RefreshAsync(CancellationToken.None);
            // Expected total: stream-a (210_000 + 290_000 = 500_000) + stream-b (288_819 + 300_000 = 588_819) = 1_088_819
            Equal(1_088_819, interSnap.TotalTokens, "interleaved streams with different baselines must compute deltas per stream");
            // CurrentRun is latest task_started (turn-b at :11) and must exclude turn-a tokens so run tokens match run cost
            Equal(588_819, interSnap.CurrentRun!.Tokens.TotalTokens, "run tokens must filter by TurnId identically to run cost");
            if (interSnap.Usage.Count(u => u.TurnId == "turn-a" && u.ServiceTier == "ultrafast") != 2)
                throw new Exception("Subsequent turn_context without service_tier must not wipe prior ServiceTier");

            // Regression 1: thread_settings_applied switches service_tier to ultrafast and back to default (standard)
            var tierDir = Path.Combine(root, "tier-switch");
            Directory.CreateDirectory(tierDir);
            string SettingsEvent(string model, string tier) => JsonSerializer.Serialize(new
            { type = "event_msg", payload = new { type = "thread_settings_applied", thread_settings = new { model, service_tier = tier } } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(tierDir, "tier.jsonl"), Meta("tier-s")
                + SettingsEvent("gpt-6.2-sol", "ultrafast")
                + Event(10, 100_000, 80_000, 10_000, 100_000, 80_000, 10_000)
                + SettingsEvent("gpt-6.2-sol", "default")
                + Event(11, 200_000, 160_000, 20_000, 100_000, 80_000, 10_000));
            var tierSnap = await new LocalTokenUsageReader([tierDir], Path.Combine(root, "tier-cache.json")).RefreshAsync(CancellationToken.None);
            var tierEvents = tierSnap.Usage.OrderBy(u => u.At).ToArray();
            if (tierEvents.Length != 2 || tierEvents[0].ServiceTier != "ultrafast" || tierEvents[1].ServiceTier != "default")
                throw new Exception("thread_settings_applied must update service_tier to ultrafast and back to default");
            var tierCost = UsageEstimates.Price(tierEvents);
            // 1st slice: ultrafast 3x ($0.444), 2nd slice: standard 1x ($0.148) -> total $0.592
            if (tierCost.Usd != 0.592m || tierCost.UnknownTierTokens != 0)
                throw new Exception($"Expected $0.592 (ultrafast $0.444 + standard $0.148), got {tierCost.Usd} (unknownTier={tierCost.UnknownTierTokens})");

            // Regression 2: complementary archives sharing a common event must reconcile to 400 (not 500)
            var compDir = Path.Combine(root, "complementary");
            Directory.CreateDirectory(compDir);
            var c1 = Event(20, 90, 70, 10, 90, 70, 10);
            var c2 = Event(21, 180, 140, 20, 90, 70, 10);
            var c3 = Event(22, 270, 210, 30, 90, 70, 10);
            var c4 = Event(23, 360, 280, 40, 90, 70, 10);
            await File.WriteAllTextAsync(Path.Combine(compDir, "copy-a.jsonl"), Meta("comp") + c1 + c3);
            await File.WriteAllTextAsync(Path.Combine(compDir, "copy-b.jsonl"), Meta("comp") + c1 + c2 + c4);
            var compSnap = await new LocalTokenUsageReader([compDir], Path.Combine(root, "comp-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(400, compSnap.TotalTokens, "complementary archives on the same baseline must not double-count");

            // Regression 3: late child subagent event from previous root_turn_id must not leak into current run
            var childRootDir = Path.Combine(root, "child-root");
            Directory.CreateDirectory(childRootDir);
            string LifeRoot(string kind, int sec, string turnId, string rootId) => JsonSerializer.Serialize(new
            { timestamp = $"2026-12-01T00:00:{sec:00}Z", type = "event_msg", payload = new { type = kind, turn_id = turnId, root_turn_id = rootId } }) + "\n";
            string CtxRoot(string turnId, string rootId) => JsonSerializer.Serialize(new
            { type = "turn_context", payload = new { model = "gpt-6.2-sol", turn_id = turnId, root_turn_id = rootId, service_tier = "default" } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(childRootDir, "main.jsonl"), Meta("parent-s")
                + LifeRoot("task_started", 30, "turn-1", "turn-1") + LifeRoot("task_complete", 31, "turn-1", "turn-1")
                + LifeRoot("task_started", 32, "turn-2", "turn-2") + CtxRoot("turn-2", "turn-2")
                + Event(33, 90, 70, 10, 90, 70, 10));
            await File.WriteAllTextAsync(Path.Combine(childRootDir, "late-child.jsonl"), Meta("child-s", "parent-s")
                + CtxRoot("sub-1", "turn-1")
                + Event(34, 90, 70, 10, 90, 70, 10));
            var childRootSnap = await new LocalTokenUsageReader([childRootDir], Path.Combine(root, "child-root-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(100, childRootSnap.CurrentRun!.Tokens.TotalTokens, "late child usage from prior root_turn_id must be excluded from new run");

            // Regression 4: mid-turn thread_settings_applied defers until next turn, and foreign thread_id is ignored
            var midTurnDir = Path.Combine(root, "mid-turn-tier");
            Directory.CreateDirectory(midTurnDir);
            string SettingsFor(string? threadId, string model, string tier) => JsonSerializer.Serialize(new
            { type = "event_msg", payload = new { type = "thread_settings_applied", thread_id = threadId, thread_settings = new { model, service_tier = tier } } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(midTurnDir, "mid.jsonl"), Meta("sess-1")
                + SettingsFor("sess-1", "gpt-6.2-sol", "ultrafast")
                + LifeRoot("task_started", 10, "t1", "t1")
                + Event(11, 100_000, 80_000, 10_000, 100_000, 80_000, 10_000)
                + SettingsFor("sess-1", "gpt-6.2-sol", "default")
                + Event(12, 200_000, 160_000, 20_000, 100_000, 80_000, 10_000)
                + LifeRoot("task_complete", 13, "t1", "t1")
                + SettingsFor("other-sess", "gpt-6.2-sol", "ultrafast")
                + LifeRoot("task_started", 14, "t2", "t2")
                + Event(15, 300_000, 240_000, 30_000, 100_000, 80_000, 10_000));
            var midSnap = await new LocalTokenUsageReader([midTurnDir], Path.Combine(root, "mid-cache.json")).RefreshAsync(CancellationToken.None);
            var midEvs = midSnap.Usage.OrderBy(u => u.At).ToArray();
            if (midEvs.Length != 3 || midEvs[0].ServiceTier != "ultrafast" || midEvs[1].ServiceTier != "ultrafast" || midEvs[2].ServiceTier != "default")
                throw new Exception($"Expected [ultrafast, ultrafast, default], got [{string.Join(", ", midEvs.Select(e => e.ServiceTier))}]");

            // Regression 5: forked logs sharing history must NOT be merged (600, not 400)
            var forkDir = Path.Combine(root, "fork-branch");
            Directory.CreateDirectory(forkDir);
            var f1 = Event(10, 90, 70, 10, 90, 70, 10);
            var f2 = Event(11, 180, 140, 20, 90, 70, 10);
            var fa3 = Event(12, 270, 210, 30, 90, 70, 10);
            var fb3 = Event(13, 270, 210, 30, 90, 70, 10);
            var fa4 = Event(14, 360, 280, 40, 90, 70, 10);
            var fb4 = Event(15, 360, 280, 40, 90, 70, 10);
            await File.WriteAllTextAsync(Path.Combine(forkDir, "branch-a.jsonl"), Meta("forked") + f1 + f2 + fa3 + fa4);
            await File.WriteAllTextAsync(Path.Combine(forkDir, "branch-b.jsonl"), Meta("forked") + f1 + f2 + fb3 + fb4);
            var forkSnap = await new LocalTokenUsageReader([forkDir], Path.Combine(root, "fork-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(600, forkSnap.TotalTokens, "forked branches sharing history must not drop parallel branch usage");

            // Regression 6: complementary archives containing a counter reset must reconcile to 320 (not 420)
            var resetDir = Path.Combine(root, "reset-comp");
            Directory.CreateDirectory(resetDir);
            var r1 = Event(20, 90, 70, 10, 90, 70, 10);     // total 100
            var r2 = Event(21, 180, 140, 20, 90, 70, 10);   // total 200
            var r3 = Event(22, 45, 35, 5, 45, 35, 5);       // reset -> total 50
            var r4 = Event(23, 108, 84, 12, 63, 49, 7);     // total 120 (delta 70)
            await File.WriteAllTextAsync(Path.Combine(resetDir, "reset-a.jsonl"), Meta("reset-s") + r1 + r3 + r4);
            await File.WriteAllTextAsync(Path.Combine(resetDir, "reset-b.jsonl"), Meta("reset-s") + r1 + r2 + r4);
            var resetSnap = await new LocalTokenUsageReader([resetDir], Path.Combine(root, "reset-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(320, resetSnap.TotalTokens, "complementary archives across a counter reset must reconcile each monotonic epoch");

            // Regression 7: new turn missing root_turn_id must not inherit stale prior root_turn_id (400, not 200)
            var noRootDir = Path.Combine(root, "no-root-turn");
            Directory.CreateDirectory(noRootDir);
            string LifeNoRoot(string kind, int sec, string turnId) => JsonSerializer.Serialize(new
            { timestamp = $"2026-12-01T00:00:{sec:00}Z", type = "event_msg", payload = new { type = kind, turn_id = turnId } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(noRootDir, "main.jsonl"), Meta("p-nr")
                + LifeRoot("task_started", 30, "turn-1", "turn-1") + LifeRoot("task_complete", 31, "turn-1", "turn-1")
                + LifeNoRoot("task_started", 32, "turn-2")
                + Event(33, 180, 140, 20, 180, 140, 20));
            await File.WriteAllTextAsync(Path.Combine(noRootDir, "child.jsonl"), Meta("c-nr", "p-nr")
                + CtxRoot("sub-2", "turn-2")
                + Event(34, 180, 140, 20, 180, 140, 20));
            var noRootSnap = await new LocalTokenUsageReader([noRootDir], Path.Combine(root, "no-root-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(400, noRootSnap.CurrentRun!.Tokens.TotalTokens, "new turn without root_turn_id must use its own turn_id so matching child usage is included");

            // Regression 8: full thread_settings snapshot omitting service_tier clears prior ultrafast to null (unknown/Standard $0.148)
            var omitTierDir = Path.Combine(root, "omit-tier");
            Directory.CreateDirectory(omitTierDir);
            string SettingsNoTier(string threadId, string model) => JsonSerializer.Serialize(new
            { type = "event_msg", payload = new { type = "thread_settings_applied", thread_id = threadId, thread_settings = new { model } } }) + "\n";
            await File.WriteAllTextAsync(Path.Combine(omitTierDir, "omit.jsonl"), Meta("omit-s")
                + SettingsFor("omit-s", "gpt-6.2-sol", "ultrafast")
                + LifeRoot("task_started", 10, "o1", "o1")
                + Event(11, 100_000, 80_000, 10_000, 100_000, 80_000, 10_000)
                + LifeRoot("task_complete", 12, "o1", "o1")
                + SettingsNoTier("omit-s", "gpt-6.2-sol")
                + LifeRoot("task_started", 13, "o2", "o2")
                + Event(14, 200_000, 160_000, 20_000, 100_000, 80_000, 10_000));
            var omitSnap = await new LocalTokenUsageReader([omitTierDir], Path.Combine(root, "omit-cache.json")).RefreshAsync(CancellationToken.None);
            var omitEvs = omitSnap.Usage.OrderBy(u => u.At).ToArray();
            if (omitEvs.Length != 2 || omitEvs[0].ServiceTier != "ultrafast" || omitEvs[1].ServiceTier is not null)
                throw new Exception($"Expected [ultrafast, null], got [{omitEvs[0].ServiceTier}, {omitEvs[1].ServiceTier}]");
            var omitCost = UsageEstimates.Price([omitEvs[1]]);
            if (omitCost.Usd != 0.148m || omitCost.UnknownTierTokens != 110_000)
                throw new Exception($"Omitted tier must fall back to Standard ($0.148) and flag unknownTierTokens, got {omitCost.Usd}");

            // Regression 9: full log + truncated copy overlapping at unchanged Total must stay 200 (not 300)
            var zeroOverlapDir = Path.Combine(root, "zero-overlap");
            Directory.CreateDirectory(zeroOverlapDir);
            var z1 = Event(10, 90, 70, 10, 90, 70, 10);
            var z2 = Event(11, 180, 140, 20, 90, 70, 10);
            var z2Repeat = Event(12, 180, 140, 20, 90, 70, 10);
            await File.WriteAllTextAsync(Path.Combine(zeroOverlapDir, "full.jsonl"), Meta("z-s") + z1 + z2 + z2Repeat);
            await File.WriteAllTextAsync(Path.Combine(zeroOverlapDir, "trunc.jsonl"), Meta("z-s") + z2Repeat);
            var zeroOverlapSnap = await new LocalTokenUsageReader([zeroOverlapDir], Path.Combine(root, "zero-overlap-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(200, zeroOverlapSnap.TotalTokens, "truncated copy starting at unchanged Total must not double-count");

            // Regression 10: complementary archive where one copy misses the counter-reset event must stay 220 (not 170)
            var missResetDir = Path.Combine(root, "miss-reset");
            Directory.CreateDirectory(missResetDir);
            var m1 = Event(20, 90, 70, 10, 90, 70, 10);     // total 100
            var m2 = Event(21, 45, 35, 5, 45, 35, 5);       // reset -> total 50
            var m3 = Event(22, 108, 84, 12, 63, 49, 7);     // total 120 (last 70; 120-100=20 < 70 proves hidden reset)
            await File.WriteAllTextAsync(Path.Combine(missResetDir, "with-reset.jsonl"), Meta("mr-s") + m1 + m2 + m3);
            await File.WriteAllTextAsync(Path.Combine(missResetDir, "no-reset.jsonl"), Meta("mr-s") + m1 + m3);
            var missResetSnap = await new LocalTokenUsageReader([missResetDir], Path.Combine(root, "miss-reset-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(220, missResetSnap.TotalTokens, "copy missing counter-reset record must split when delta < last and reconcile to 220");

            // Regression 11: late turn_context introducing root_turn_id backfills saved RunEvent (400, not 100)
            var lateRootDir = Path.Combine(root, "late-root");
            Directory.CreateDirectory(lateRootDir);
            await File.WriteAllTextAsync(Path.Combine(lateRootDir, "main.jsonl"), Meta("lr-p")
                + LifeNoRoot("task_started", 30, "t-late")
                + CtxRoot("t-late", "root-late")
                + Event(31, 90, 70, 10, 90, 70, 10));
            await File.WriteAllTextAsync(Path.Combine(lateRootDir, "child.jsonl"), Meta("lr-c", "lr-p")
                + CtxRoot("sub-late", "root-late")
                + Event(32, 270, 210, 30, 270, 210, 30));
            var lateRootSnap = await new LocalTokenUsageReader([lateRootDir], Path.Combine(root, "late-root-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(400, lateRootSnap.CurrentRun!.Tokens.TotalTokens, "late turn_context root_turn_id must backfill saved run so child usage matches");

            // Regression 12: duplicate child event where only one copy has old root_turn_id must preserve RootTurnId (100, not 200)
            var dupMetaDir = Path.Combine(root, "dup-meta");
            Directory.CreateDirectory(dupMetaDir);
            var lateOldChildEv = Event(35, 90, 70, 10, 90, 70, 10);
            await File.WriteAllTextAsync(Path.Combine(dupMetaDir, "main.jsonl"), Meta("dm-p")
                + LifeRoot("task_started", 30, "dm-1", "dm-1") + LifeRoot("task_complete", 31, "dm-1", "dm-1")
                + LifeRoot("task_started", 32, "dm-2", "dm-2") + CtxRoot("dm-2", "dm-2")
                + Event(33, 90, 70, 10, 90, 70, 10));
            await File.WriteAllTextAsync(Path.Combine(dupMetaDir, "child-no-ctx.jsonl"), Meta("dm-c", "dm-p") + lateOldChildEv);
            await File.WriteAllTextAsync(Path.Combine(dupMetaDir, "child-with-ctx.jsonl"), Meta("dm-c", "dm-p") + CtxRoot("dm-sub", "dm-1") + lateOldChildEv);
            var dupMetaSnap = await new LocalTokenUsageReader([dupMetaDir], Path.Combine(root, "dup-meta-cache.json")).RefreshAsync(CancellationToken.None);
            Equal(100, dupMetaSnap.CurrentRun!.Tokens.TotalTokens, "deduplication must preserve RootTurnId from whichever copy carries it");

            // Regression 13: active long-running turn must NOT be preempted by a shorter side session that started later and completed
            var concDir = Path.Combine(root, "concurrent-active");
            Directory.CreateDirectory(concDir);
            await File.WriteAllTextAsync(Path.Combine(concDir, "main.jsonl"), Meta("main-active")
                + LifeNoRoot("task_started", 10, "t-main")
                + Event(12, 180, 140, 20, 180, 140, 20));
            await File.WriteAllTextAsync(Path.Combine(concDir, "side.jsonl"), Meta("side-short")
                + LifeNoRoot("task_started", 20, "t-side")
                + Event(22, 90, 70, 10, 90, 70, 10)
                + LifeNoRoot("task_complete", 25, "t-side"));
            var concSnap = await new LocalTokenUsageReader([concDir], Path.Combine(root, "conc-cache.json")).RefreshAsync(CancellationToken.None);
            if (concSnap.CurrentRun is null || !concSnap.CurrentRun.IsRunning || concSnap.CurrentRun.Id != "t-main")
                throw new InvalidOperationException($"Active turn must stay selected over completed side turn; got {concSnap.CurrentRun?.Id} running={concSnap.CurrentRun?.IsRunning}");

            // Regression 14: stale unclosed turn (>30m older than latest activity) must NOT hijack a freshly completed turn
            var staleDir = Path.Combine(root, "stale-active");
            Directory.CreateDirectory(staleDir);
            await File.WriteAllTextAsync(Path.Combine(staleDir, "old.jsonl"), Meta("old-crash")
                + "{\"timestamp\":\"2026-12-01T00:00:05Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"t-old\"}}\n");
            await File.WriteAllTextAsync(Path.Combine(staleDir, "fresh.jsonl"), Meta("fresh-done")
                + "{\"timestamp\":\"2026-12-01T02:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"t-fresh\"}}\n"
                + "{\"timestamp\":\"2026-12-01T02:00:09Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"t-fresh\"}}\n");
            var staleSnap = await new LocalTokenUsageReader([staleDir], Path.Combine(root, "stale-cache.json")).RefreshAsync(CancellationToken.None);
            if (staleSnap.CurrentRun is null || staleSnap.CurrentRun.IsRunning || staleSnap.CurrentRun.Id != "t-fresh")
                throw new InvalidOperationException($"Stale crashed turn must not hijack fresh completed turn; got {staleSnap.CurrentRun?.Id} running={staleSnap.CurrentRun?.IsRunning}");
        }
        finally
        {
            if (root.StartsWith(tempBase, StringComparison.OrdinalIgnoreCase)
                && Path.GetFileName(root).StartsWith("CodexHUD-tests-", StringComparison.Ordinal))
                Directory.Delete(root, recursive: true);
        }
    }

    public static async Task RunLiveAsync(string output)
    {
        Directory.CreateDirectory(output);
        var timer = System.Diagnostics.Stopwatch.StartNew();
        var reader = new LocalTokenUsageReader(null, Path.Combine(output, "live-ledger.json"));
        var snapshot = await reader.RefreshAsync(CancellationToken.None);
        var initial = timer.ElapsedMilliseconds;
        timer.Restart();
        var resumed = new LocalTokenUsageReader(null, Path.Combine(output, "live-ledger.json"));
        snapshot = await resumed.RefreshAsync(CancellationToken.None);
        var cached = timer.ElapsedMilliseconds;
        await File.WriteAllTextAsync(Path.Combine(output, "local-snapshot.json"), JsonSerializer.Serialize(snapshot));
        Console.WriteLine(JsonSerializer.Serialize(new { InitialScanMs = initial, CachedScanMs = cached, Snapshot = snapshot }));
        await using var client = new CodexRpcClient();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var quota = await client.ReadQuotaAsync(timeout.Token);
        var account = await client.ReadActivityAsync(timeout.Token);
        if (account is null) throw new InvalidOperationException("Live account activity query failed");
        await File.WriteAllTextAsync(Path.Combine(output, "account-snapshot.json"), JsonSerializer.Serialize(account));
        Console.WriteLine($"Official daily buckets: {account.DailyUsage?.Count}; latest: {account.DailyUsage?.LastOrDefault()?.Date}");
    }

    private static async Task<object?> Read(object? reader)
    {
        if (reader is null) return null;
        var task = (Task)reader.GetType().GetMethod("RefreshAsync")!.Invoke(reader, [CancellationToken.None])!;
        await task;
        return task.GetType().GetProperty("Result")!.GetValue(task);
    }
    private static long Number(object? snapshot, string property) => snapshot is null ? 0
        : Convert.ToInt64(snapshot.GetType().GetProperty(property)!.GetValue(snapshot));
    private static string Meta(string id, string? parent = null) => JsonSerializer.Serialize(new
    { type = "session_meta", payload = new { id, parent_thread_id = parent, timestamp = "2026-11-01T00:00:00Z" } }) + "\n";
    private static string Event(int second, long input, long cached, long output, long lastInput, long lastCache, long lastOutput) =>
        JsonSerializer.Serialize(new
        {
            timestamp = $"2026-12-01T00:00:{second:00}Z", type = "event_msg",
            payload = new { type = "token_count", info = new
            {
                total_token_usage = new { input_tokens = input, cached_input_tokens = cached, output_tokens = output, total_tokens = input + output },
                last_token_usage = new { input_tokens = lastInput, cached_input_tokens = lastCache, output_tokens = lastOutput, total_tokens = lastInput + lastOutput },
            } },
        }) + "\n";
    private static void Equal(long expected, long actual, string name)
    {
        if (expected != actual) throw new InvalidOperationException($"{name}: expected {expected}, got {actual}");
    }
}

