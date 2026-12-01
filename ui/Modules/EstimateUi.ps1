function Get-PanelLabel([string]$Key) {
    $english=@{account='Account';estimate='API equivalent estimate';composition='Account composition (estimated)';coverage='sample coverage';input='Uncached input';day='Last 7 days';localLive='local live';pending='Not reported';currency='Currency';currencyAuto='Follow language / region';unknown='No composition sample';scan='Local scan';partial='usage records excluded';summary='API est.';saved='Cache savings';costToday='Today (API est.)';costTotal='Lifetime (API est.)';modelInference='Undocumented model pricing inferred from known models';basis='Historical categories and API cost extrapolated from visible samples';fallback='Reference FX (offline)';unknownTier='Speed unknown · estimated at Standard'}
    $labels=@{
        'zh-CN'=@{account='账户累计';estimate='API 等价估算';composition='账户分项为推算';coverage='样本覆盖';input='非缓存输入';day='近7日';localLive='本机实时';pending='待上报';currency='货币';currencyAuto='跟随语言／地区';unknown='暂无分项样本';scan='本机扫描';partial='条用量记录未计入';summary='API估算';saved='缓存节省';costToday='今日花费（API估算）';costTotal='累计花费（API估算）';modelInference='未公开定价的模型按已知模型样本单价推算';basis='历史分项和累计金额按可见样本比例推算';fallback='参考汇率（离线）';unknownTier='速度未知，按 Standard 估算'}
        'zh-TW'=@{account='帳戶累計';estimate='API 等價估算';composition='帳戶分項為推算';coverage='樣本覆蓋';input='非快取輸入';day='近7日';localLive='本機即時';pending='待上報';currency='貨幣';currencyAuto='跟隨語言／地區';unknown='暫無分項樣本';scan='本機掃描';partial='筆用量記錄未計入';summary='API估算';saved='快取節省';costToday='今日花費（API估算）';costTotal='累計花費（API估算）';basis='歷史分項及累計金額按可見樣本推算';fallback='參考匯率（離線）';unknownTier='速度未知，按 Standard 估算'}
        'ja-JP'=@{account='アカウント合計';estimate='API換算推定';composition='内訳は推定';coverage='サンプル';input='非キャッシュ入力';day='過去7日';localLive='ローカル速報';pending='未報告';currency='通貨';currencyAuto='言語・地域に合わせる';unknown='内訳なし';summary='API換算';saved='キャッシュ節約';costToday='本日の推定費用';costTotal='累計推定費用';fallback='参考為替';unknownTier='速度不明・Standard換算'}
        'ko-KR'=@{account='계정 누적';estimate='API 환산 추정';composition='계정 구성 추정';coverage='표본';input='비캐시 입력';day='최근 7일';localLive='로컬 실시간';pending='미보고';currency='통화';currencyAuto='언어 / 지역 따르기';unknown='구성 정보 없음';summary='API 추정';saved='캐시 절약';costToday='오늘 추정 비용';costTotal='누적 추정 비용';fallback='참고 환율';unknownTier='속도 미확인 · Standard 추정'}
    }
    if($labels[$cfg.lang] -and $labels[$cfg.lang].ContainsKey($Key)){return $labels[$cfg.lang][$Key]}
    return $english[$Key]
}
$script:GravityApplyLanguage=${function:Apply-Language}
function Apply-Language([string]$langCode) {
    & $script:GravityApplyLanguage $langCode
    $tipTitle.Text=$tipTitle.Text.Replace('Codex','CodexHUD')
    $legInputLbl.Text=Get-PanelLabel 'input'
    $donutCenterLbl.Text=Get-PanelLabel 'account'
    $tipSparkLbl.Text=Get-PanelLabel 'day'
    $settleCostLbl.Text=Get-PanelLabel 'estimate'
    $workCostTxt.ToolTip=Get-PanelLabel 'estimate'
    $viewMenuMap['costToday'].IsEnabled=$true
    $viewMenuMap['costTotal'].IsEnabled=$true
    $viewMenuMap['costToday'].Header=Get-PanelLabel 'costToday'
    $viewMenuMap['costTotal'].Header=Get-PanelLabel 'costTotal'
    Update-CurrencyMenu
}
$script:GravityRenderTokens=${function:Render-TokenDisplay}
function Render-TokenDisplay($d,[switch]$Animate) {
    & $script:GravityRenderTokens $d -Animate:$Animate
    if($cfg.tokenView -in @('costToday','costTotal')){
        $amount=if($cfg.tokenView -eq 'costToday'){$d.todayCostUsd}else{$d.totalCostUsd}
        $totalNumTxt.Text=Format-Currency $amount
        $totalUnitTxt.Text=''
        $totalNumTxt.ToolTip=Get-PanelLabel 'estimate'
    }
}
function Format-PanelDayCallout($item) {
    if(-not $item.known){return "$($item.date) · $(Get-PanelLabel 'pending')"}
    $live=if($item.source -eq 'local-real-time'){" · $(Get-PanelLabel 'localLive')"}else{''}
    return "$($item.date) · $(Format-Tokens ([double]$item.tokens)) · $(Format-Currency $item.costUsd)$live"
}
$script:GravityUpdateSparkline=${function:Update-Sparkline}
function Update-Sparkline($days,[string]$todayText,[string]$todayCostText='') {
    if($null -eq $script:lastData.todayTokens){$todayText=Get-PanelLabel 'pending'}
    elseif($script:lastData.todaySource -eq 'local-real-time'){$todayText+=" ($(Get-PanelLabel 'localLive'))"}
    & $script:GravityUpdateSparkline $days $todayText (Format-Currency $script:lastData.todayCostUsd)
    for($index=0;$index -lt @($days).Count -and $index -lt 7;$index++){if(-not $days[$index].known){$sparkBars[$index].Opacity=0.35}}
}
$script:GravityPopulateReceipt=${function:Populate-SettleReceipt}
function Populate-SettleReceipt($ct) {
    & $script:GravityPopulateReceipt $ct
    $settleCostVal.Text=Format-Currency $ct.costUsd
    $settleCostLbl.Text=Get-PanelLabel 'estimate'
    $runTierUnknown=($null -ne $ct.unknownTierTokens -and [double]$ct.unknownTierTokens -gt 0)
    $settleCostTip=if($runTierUnknown){"$(Get-PanelLabel 'estimate') · $(Get-PanelLabel 'unknownTier')"}else{Get-PanelLabel 'estimate'}
    $settleCostVal.ToolTip=$settleCostTip
    $settleCostLbl.ToolTip=$settleCostTip
    $inputTotal=[double]$ct.inputTokens+[double]$ct.cacheTokens
    $hit=if($inputTotal -gt 0){'{0:F0}%' -f (100.0*[double]$ct.cacheTokens/$inputTotal)}else{'--'}
    $saved=if($null -ne $ct.cacheSavedUsd){" · $(Format-Currency $ct.cacheSavedUsd)"}else{''}
    $settleCacheVal.Text=$hit+$saved
    $settleCacheVal.ToolTip="Cached input / total input; $(Get-PanelLabel 'saved')"
}
$script:GravityDonutHover=${function:Set-DonutHover}
function Set-DonutHover([string]$which) {
    & $script:GravityDonutHover $which
    if(-not $script:lastData){return}
    switch($which){
        'cache'{$donutCenterVal.Text=Format-Currency $script:lastData.cacheSavedUsd;$donutCenterLbl.Text=Get-PanelLabel 'saved'}
        'input'{$donutCenterVal.Text=Format-Currency $script:lastData.inputCostUsd;$donutCenterLbl.Text=Get-PanelLabel 'input'}
        'output'{$donutCenterVal.Text=Format-Currency $script:lastData.outputCostUsd}
        default{$donutCenterLbl.Text=Get-PanelLabel 'account'}
    }
}
function Apply-CodexStateLabels($d) {
    $nl=[Environment]::NewLine
    $legInputLbl.Text=Get-PanelLabel 'input'
    $tipSparkLbl.Text=Get-PanelLabel 'day'
    $donutCenterLbl.Text=Get-PanelLabel 'account'
    $settleCostLbl.Text=Get-PanelLabel 'estimate'
    $tipTotalCostTxt.Text="$(Get-PanelLabel 'summary') $(Format-Currency $d.totalCostUsd)"
    $tipSavedCostTxt.Text="$(Get-PanelLabel 'saved') $(Format-Currency $d.cacheSavedUsd)"
    if($null -ne $d.accountTokens){
        $script:donutDefaultVal=Format-CompactCenter ([double]$d.accountTokens)
        $donutCenterVal.Text=$script:donutDefaultVal
    }
    if(-not $d.dataAvailable){
        if($null -eq $d.accountTokens){$donutCenterVal.Text='--';$script:donutDefaultVal='--'}
        foreach($label in @($legCacheVal,$legInputVal,$legOutputVal,$legCachePct,$legInputPct,$legOutputPct)){$label.Text='--'}
    }elseif($d.totalTokens -eq 0){foreach($label in @($legCachePct,$legInputPct,$legOutputPct)){$label.Text='0%'}}
    $coverage=if($null -ne $d.sampleCoverage){'{0:F1}%' -f (100*[double]$d.sampleCoverage)}else{'--'}
    $fx=if($d.exchangeRates.isFallback){Get-PanelLabel 'fallback'}elseif($d.exchangeRates.asOf){([DateTimeOffset]::Parse([string]$d.exchangeRates.asOf)).ToLocalTime().ToString('MM-dd')}else{'--'}
    $status=if($d.dataAvailable){"$(Get-PanelLabel 'composition') · $(Get-PanelLabel 'coverage') $coverage"}else{Get-PanelLabel 'unknown'}
    $tipFooter.Text="$status$($nl)API $($d.pricingAsOf) · FX $fx"
    $hasUnknownTier=($null -ne $d.unknownTierTokens -and [double]$d.unknownTierTokens -gt 0) -or ($null -ne $d.todayUnknownTierTokens -and [double]$d.todayUnknownTierTokens -gt 0)
    if($hasUnknownTier){$tipFooter.Text+="$nl$(Get-PanelLabel 'unknownTier')"}
    if($d.localPartial){$tipFooter.Text+="$nl$($d.localInvalidRecords) $(Get-PanelLabel 'partial') · $($d.localUnreadableFiles) unreadable files"}
    $detail="$(Get-PanelLabel 'basis')$nl$(Get-PanelLabel 'coverage'): $coverage · $($d.sampleThrough)$nl$($d.pricingBasis)$nl$(Get-PanelLabel 'modelInference'): $(Format-Tokens ([double]$d.inferredModelTokens))$nl$(Get-PanelCurrency): $(Get-EffectiveRate) / USD · $($d.exchangeRates.source)"
    if($hasUnknownTier){$detail+="$nl$(Get-PanelLabel 'unknownTier')"}
    $tipFooter.ToolTip=$detail
    $tipTotalCostTxt.ToolTip=$detail
    $tipSavedCostTxt.ToolTip=Get-PanelLabel 'saved'
    $tipModelBadge.ToolTip='Last consumed model of the latest user chat.'
    $tipSessionVal.ToolTip='Latest local user chat; individual usage excludes inherited duplicate history.'
    $runUnknown=($null -ne $d.currentTurn -and $null -ne $d.currentTurn.unknownTierTokens -and [double]$d.currentTurn.unknownTierTokens -gt 0)
    $workCostTxt.ToolTip=if($runUnknown){"$(Get-PanelLabel 'estimate') · $(Get-PanelLabel 'unknownTier')"}else{Get-PanelLabel 'estimate'}
    $settleSpeedVal.ToolTip='Recorded tokens divided by wall-clock duration; not output generation speed.'
    $link=New-Object System.Windows.Documents.Hyperlink
    [void]$link.Inlines.Add('Rates by ExchangeRate-API')
    $link.NavigateUri=[Uri]'https://www.exchangerate-api.com'
    $link.Add_RequestNavigate({param($sender,$e);Start-Process -FilePath $e.Uri.AbsoluteUri;$e.Handled=$true})
    [void]$tipFooter.Inlines.Add((New-Object System.Windows.Documents.LineBreak))
    [void]$tipFooter.Inlines.Add($link)
    Update-CurrencyMenu
}
