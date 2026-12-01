using System.Text.Json;

namespace CodexHUD.Core;

public sealed record ExchangeRateSnapshot(Dictionary<string,decimal> Rates, DateTimeOffset? AsOf,
    DateTimeOffset? NextUpdate, string Source, bool IsFallback = false);

public sealed class ExchangeRatesClient(string cachePath, HttpClient? client = null)
{
    public const string Provider = "https://www.exchangerate-api.com";
    public static readonly string[] Supported = ["USD","CNY","TWD","EUR","JPY","KRW"];
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(12) };
    private ExchangeRateSnapshot? _saved;
    private readonly HttpClient _http=client ?? Http;
    public static ExchangeRateSnapshot Reference => new(new() { ["USD"]=1,["CNY"]=7.25m,["TWD"]=32.5m,
        ["EUR"]=.92m,["JPY"]=152,["KRW"]=1380 },null,null,"GravityHUD reference (offline)",true);
    public static ExchangeRateSnapshot Parse(string json)
    {
        using var doc=JsonDocument.Parse(json);
        var root=doc.RootElement;
        if(root.GetProperty("result").GetString()!="success" || root.GetProperty("base_code").GetString()!="USD")
            throw new InvalidDataException("FX response must be successful and USD based");
        var rates=new Dictionary<string,decimal>();
        foreach(var code in Supported)
        {
            if(!root.GetProperty("rates").TryGetProperty(code,out var value) || !value.TryGetDecimal(out var rate) || rate<=0 || rate>1000000)
                throw new InvalidDataException("Invalid FX rate for "+code);
            rates[code]=rate;
        }
        if(rates["USD"]!=1)throw new InvalidDataException("Invalid USD base rate");
        var at=DateTimeOffset.FromUnixTimeSeconds(root.GetProperty("time_last_update_unix").GetInt64());
        var next=DateTimeOffset.FromUnixTimeSeconds(root.GetProperty("time_next_update_unix").GetInt64());
        if(next<=at)throw new InvalidDataException("Invalid FX validity window");
        return new(rates,at,next,Provider);
    }
    public async Task<ExchangeRateSnapshot> RefreshAsync(CancellationToken token)
    {
        if(_saved is null)
        {
            try
            {
                if(File.Exists(cachePath))
                {
                    var cached=JsonSerializer.Deserialize<ExchangeRateSnapshot>(await File.ReadAllTextAsync(cachePath,token));
                    if(cached is { IsFallback:false } && cached.Rates is not null
                        && Supported.All(code=>cached.Rates.TryGetValue(code,out var value)&&value>0&&value<=1000000)
                        && cached.Rates["USD"]==1) _saved=cached;
                }
            }
            catch(Exception e) when(e is IOException or JsonException or UnauthorizedAccessException) { }
        }
        if(_saved?.NextUpdate>DateTimeOffset.UtcNow)return _saved;
        try
        {
            var json=await _http.GetStringAsync("https://open.er-api.com/v6/latest/USD",token);
            var fresh=Parse(json);
            _saved=fresh;
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(cachePath))!);
            await File.WriteAllTextAsync(cachePath+".tmp",JsonSerializer.Serialize(fresh),token);
            File.Move(cachePath+".tmp",cachePath,true);
        }
        catch(OperationCanceledException) when(token.IsCancellationRequested){throw;}
        catch(Exception e) when(e is HttpRequestException or OperationCanceledException or IOException or InvalidDataException or JsonException
            or InvalidOperationException or KeyNotFoundException or ArgumentOutOfRangeException or UnauthorizedAccessException) { }
        return _saved ?? Reference;
    }
}
