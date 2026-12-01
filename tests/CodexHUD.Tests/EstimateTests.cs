using System.Text.Json;
using System.Text.Json.Nodes;
using CodexHUD.Core;

internal static class EstimateTests
{
    private static readonly DateTimeOffset Now = new(2026,12,1,12,0,0,TimeSpan.FromHours(8));
    private static object Slice(string day, string model, long input, long cache, long output,
        string tier="default", long? requestInput=null, string turn="r") => new
        { SessionId="s", TurnId=turn, At=DateTimeOffset.Parse(day), Model=model, ServiceTier=tier,
          RequestInputTokens=requestInput ?? input, Tokens=new TokenBreakdown(input,cache,output) };
    private static LocalTokenSnapshot Local(params object[] usage)
    {
        var local = new LocalTokenSnapshot(new TokenBreakdown(100000,80000,10000),1,0,110000,"gpt-6.2-sol",Now,Now)
        { CurrentRun=new LocalRunSnapshot("s","r",Now.AddHours(-2),null,true,new TokenBreakdown(100000,80000,10000),1,110000) };
        var json=JsonSerializer.SerializeToNode(local)!;
        json["Usage"]=JsonSerializer.SerializeToNode(usage);
        return json.Deserialize<LocalTokenSnapshot>()!;
    }
    private static AccountActivitySnapshot Account(long total=220000,long? today=null) => new(total,
        today.HasValue ? [new(new DateOnly(2026,11,30),110000),new(new DateOnly(2026,12,1),today.Value)]
        : [new(new DateOnly(2026,11,30),110000)],Now);
    private static void Equal(decimal expected,JsonNode? actual,string reason)
    { if(actual is null || decimal.Parse(actual.ToJsonString(),System.Globalization.CultureInfo.InvariantCulture) != expected)throw new Exception(reason+": expected "+expected+", got "+actual); }
    public static void Run()
    {
        var sample=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,80000,10000));
        var state=PanelStateAdapter.Build(null,Account(),sample,Now);
        Equal(7.25m,state["exchangeRates"]?["rates"]?["CNY"],"Offline FX fallback must be explicit and usable");
        Equal(220000,state["totalTokens"],"Donut must use official account total");
        Equal(40000,state["totalInput"],"Scaled uncached input");
        Equal(160000,state["totalCache"],"Scaled cache");
        Equal(20000,state["totalOutput"],"Scaled output");
        Equal(.296m,state["totalCostUsd"],"Cache must not be billed at uncached rate or twice");
        if((bool?)state["accountCompositionEstimated"]!=true)throw new Exception("Extrapolation must be identified");
        var mixed=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,80000,10000),
            Slice("2026-11-30T10:01:00+08:00","gpt-6.2-astra",100000,80000,10000));
        Equal(.74m,PanelStateAdapter.Build(null,Account(),mixed,Now)["totalCostUsd"],"Mixed-model rates");
        var fast=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,80000,10000,"priority"));
        Equal(.592m,PanelStateAdapter.Build(null,Account(),fast,Now)["totalCostUsd"],"Explicit Fast rate");
        var longRequest=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",300000,240000,10000));
        Equal(.438m,PanelStateAdapter.Build(null,Account(310000),longRequest,Now)["totalCostUsd"],"Long-context input threshold");
        var unknown=Local(Slice("2026-11-30T10:00:00+08:00","internal-unknown",100000,80000,10000));
        if(PanelStateAdapter.Build(null,Account(),unknown,Now)["totalCostUsd"] is not null)throw new Exception("No public prices must stay unknown");
        var partial=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,80000,10000),
            Slice("2026-11-30T10:01:00+08:00","internal-unknown",100000,80000,10000));
        Equal(.296m,PanelStateAdapter.Build(null,Account(),partial,Now)["totalCostUsd"],"Undocumented-model sample inference");
        var profile=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,90000,0),
            Slice("2026-11-30T10:01:00+08:00","gpt-6.2-astra",1000,0,100000),
            Slice("2026-11-30T10:02:00+08:00","internal-unknown",100000,80000,10000));
        var profileCost=(decimal)PanelStateAdapter.Build(null,Account(311000),profile,Now)["totalCostUsd"]!;
        var profileExpected=.029m+4.008m+.028m/11000m*20000m+.008m+.4m;
        if(Math.Abs(profileCost-profileExpected)>.000000000000000001m)throw new Exception("Unknown models must use category-specific sample weights");
        var numericOnly=new LocalTokenSnapshot(new(1000,800,100),1,0,1100,"gpt-6.2-sol",Now,Now);
        if(PanelStateAdapter.Build(null,Account(),numericOnly,Now)["sessionCostUsd"] is not null)
            throw new Exception("Missing session price must not become free usage");
        var withToday=Local(Slice("2026-11-30T10:00:00+08:00","gpt-6.2-sol",100000,80000,10000),
            Slice("2026-12-01T11:00:00+08:00","gpt-6.2-sol",0,0,1000));
        var todayState=PanelStateAdapter.Build(null,Account(),withToday,Now);
        Equal(.296m,todayState["totalCostUsd"],"Account sample excludes newer unreported day");
        Equal(1000,todayState["todayTokens"],"Missing official today uses local live tokens");
        Equal(.01m,todayState["todayCostUsd"],"Today's observed output price");
        Equal(.01m,todayState["currentTurn"]?["costUsd"],"Run money is not an input-token count");
        Equal(0,PanelStateAdapter.Build(null,Account(today:0),withToday,Now)["todayCostUsd"],"Official zero must stay zero");
        if(PanelStateAdapter.Build(null,null,sample,Now)["totalTokens"] is not null)throw new Exception("Local total must not silently replace missing account total");
        var zero=PanelStateAdapter.Build(null,Account(0),sample,Now);
        Equal(0,zero["totalCostUsd"],"Known account zero cost");
        Equal(0,zero["inputCostUsd"],"Known zero category cost");
        var odd=PanelStateAdapter.Build(null,Account(220001),sample,Now);
        Equal(220001,(long)odd["totalInput"]!+(long)odd["totalCache"]!+(long)odd["totalOutput"]!,"Rounded components conserve total");
        var fxJson="""{"result":"success","base_code":"USD","time_last_update_unix":1796000000,"time_next_update_unix":1796086400,"rates":{"USD":1,"CNY":7.1,"TWD":31,"EUR":0.9,"JPY":150,"KRW":1300}}""";
        var fx=ExchangeRatesClient.Parse(fxJson);
        if(fx.Rates["CNY"]!=7.1m||fx.IsFallback)throw new Exception("FX parsing failed");
        try{ExchangeRatesClient.Parse(fxJson.Replace("\"CNY\":7.1","\"CNY\":-1"));throw new Exception("Negative FX was accepted");}
        catch(System.IO.InvalidDataException){}
        var currencyState=PanelStateAdapter.Build(null,Account(),sample,Now,exchange:fx);
        Equal(7.1m,currencyState["exchangeRates"]?["rates"]?["CNY"],"Live FX state contract");
        Equal(0,currencyState["unknownTierTokens"],"Explicit default tier must not be flagged unknown");
        var missingTier=Local(Slice("2026-12-01T11:00:00+08:00","gpt-6.2-sol",100000,80000,10000,tier:null!));
        var missingTierState=PanelStateAdapter.Build(null,Account(),missingTier,Now);
        Equal(110000,missingTierState["todayUnknownTierTokens"],"Missing service_tier must be surfaced in todayUnknownTierTokens");
        Equal(110000,missingTierState["currentTurn"]?["unknownTierTokens"],"Missing service_tier must be surfaced in currentTurn.unknownTierTokens");
        // Ultrafast 3x promo before 2027-03-01 PST vs 6x post-promo
        var promoBeforeCost=UsageEstimates.Price([new ObservedUsage("s","r",DateTimeOffset.Parse("2027-02-28T23:59:59-08:00"),new TokenBreakdown(100000,80000,10000),"gpt-6.2-sol","ultrafast",100000)]);
        if(promoBeforeCost.Usd!=.444m)throw new Exception("Ultrafast 3x promo before 2027-03-01 PST: expected 0.444, got "+promoBeforeCost.Usd);
        var promoAfterCost=UsageEstimates.Price([new ObservedUsage("s","r",DateTimeOffset.Parse("2027-03-01T00:00:00-08:00"),new TokenBreakdown(100000,80000,10000),"gpt-6.2-sol","ultrafast",100000)]);
        if(promoAfterCost.Usd!=.888m)throw new Exception("Ultrafast 6x rate starting 2027-03-01 PST: expected 0.888, got "+promoAfterCost.Usd);
        Console.WriteLine("PASS: official totals, mixed/unknown model pricing, cached input, Fast/long context, run/today scope and explicit zero.");
    }
}
