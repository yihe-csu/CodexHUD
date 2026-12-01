using System.Net;
using System.Text.Json;
using CodexHUD.Core;

internal static class ExchangeTests
{
    public static async Task RunAsync()
    {
        var root=Path.Combine(Path.GetTempPath(),"CodexHUD-fx-"+Guid.NewGuid());
        Directory.CreateDirectory(root);
        try
        {
            using var handler=new InvalidFxHandler();
            using var http=new HttpClient(handler);
            var old=new ExchangeRateSnapshot(new() {["USD"]=1,["CNY"]=7,["TWD"]=31,["EUR"]=.9m,["JPY"]=150,["KRW"]=1300},
                DateTimeOffset.UtcNow.AddDays(-2),DateTimeOffset.UtcNow.AddDays(-1),ExchangeRatesClient.Provider);
            var path=Path.Combine(root,"fx.json");
            await File.WriteAllTextAsync(path,JsonSerializer.Serialize(old));
            var source=new ExchangeRatesClient(path,http);
            var first=await source.RefreshAsync(CancellationToken.None);
            if(first.Rates["CNY"]!=7||first.AsOf!=old.AsOf)throw new Exception("Malformed FX must preserve dated cache");
            await source.RefreshAsync(CancellationToken.None);
            if(handler.Calls!=2)throw new Exception("Malformed FX must allow future refresh");
            var empty=new ExchangeRatesClient(Path.Combine(root,"empty.json"),http);
            if(!(await empty.RefreshAsync(CancellationToken.None)).IsFallback)throw new Exception("Invalid FX without cache needs labeled fallback");
            Console.WriteLine("PASS: malformed FX preserves cached rates, remains retryable, and uses labeled reference fallback.");
        }
        finally{Directory.Delete(root,true);}
    }
    private sealed class InvalidFxHandler:HttpMessageHandler
    {
        public int Calls;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken token)
        {
            Calls++;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            { Content=new StringContent("""{"result":"success","base_code":"CNY"}""") });
        }
    }
}
