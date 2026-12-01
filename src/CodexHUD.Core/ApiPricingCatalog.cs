using System.Reflection;
using System.Text.Json;

namespace CodexHUD.Core;

public sealed record ApiRates(decimal Input, decimal Cache, decimal Output)
{
    public decimal Cost(TokenBreakdown usage) =>
        (usage.UncachedInputTokens * Input + usage.CachedInputTokens * Cache + usage.OutputTokens * Output) / 1_000_000m;
    public decimal Saved(TokenBreakdown usage) => usage.CachedInputTokens * Math.Max(0, Input - Cache) / 1_000_000m;
}

public static class ApiPricingCatalog
{
    private static readonly JsonDocument Data = Load();
    public static string AsOf => Data.RootElement.GetProperty("asOf").GetString()!;
    public static string Source => Data.RootElement.GetProperty("source").GetString()!;
    private static JsonDocument Load()
    {
        var assembly = typeof(ApiPricingCatalog).Assembly;
        var name = assembly.GetManifestResourceNames().Single(n => n.EndsWith("openai-api-prices.json", StringComparison.Ordinal));
        using var stream = assembly.GetManifestResourceStream(name)!;
        return JsonDocument.Parse(stream);
    }
    public static bool IsExplicitServiceTier(string? serviceTier) =>
        serviceTier?.ToLowerInvariant() is "standard" or "default" or "fast" or "priority" or "ultrafast" or "flex" or "batch";

    public static ApiRates? For(ObservedUsage usage)
    {
        var model = usage.Model?.ToLowerInvariant() ?? "";
        var models = Data.RootElement.GetProperty("models");
        if (!models.TryGetProperty(model, out var item))
        {
            // Only documented date suffixes are normalized; internal model names are not guessed.
            var match = models.EnumerateObject().FirstOrDefault(p => model.StartsWith(p.Name + "-", StringComparison.Ordinal)
                && DateOnly.TryParseExact(model[(p.Name.Length + 1)..], "yyyy-MM-dd", out _));
            if (match.Value.ValueKind == JsonValueKind.Undefined) return null;
            item = match.Value;
        }
        var tier = usage.ServiceTier?.ToLowerInvariant() switch
        { "fast" or "priority" => "fast", "ultrafast" => "ultrafast", "flex" => "flex", "batch" => "batch", _ => "standard" };
        if (!item.TryGetProperty(tier, out var row))
        {
            return null;
        }
        var values = row.EnumerateArray().Select(x => x.GetDecimal()).ToArray();
        if((usage.RequestInputTokens ?? usage.Tokens.InputTokens)>272000 && values.Length<6
            && item.GetProperty("standard").GetArrayLength()>=6)return null;
        var offset = (usage.RequestInputTokens ?? usage.Tokens.InputTokens) > 272000 && values.Length >= 6 ? 3 : 0;
        var multiplier = 1m;
        return new(values[offset] * multiplier, values[offset + 1] * multiplier, values[offset + 2] * multiplier);
    }
}
