$cfg.currencyCode='auto'
$cfg.rateOverrides=@{}
try {
    if(Test-Path -LiteralPath $configPath){
        $saved=Get-Content -LiteralPath $configPath -Raw -Encoding UTF8|ConvertFrom-Json
        if($saved.currencyCode -in @('auto','USD','CNY','TWD','EUR','JPY','KRW')){$cfg.currencyCode=[string]$saved.currencyCode}
        if($saved.rateOverrides){foreach($property in $saved.rateOverrides.PSObject.Properties){
            if($property.Name -in @('USD','CNY','TWD','EUR','JPY','KRW') -and [decimal]$property.Value -gt 0){$cfg.rateOverrides[$property.Name]=[decimal]$property.Value}
        }}
    }
}catch{}
# Migrate the legacy scalar once into the currency it originally belonged to.
function Convert-LegacyRate {
if($cfg.exchangeRate -gt 0){
    $original=@{'zh-CN'='CNY';'zh-TW'='TWD';'en-US'='USD';'en-EU'='EUR';'ja-JP'='JPY';'ko-KR'='KRW'}[$cfg.lang]
    if($original -and $original -ne 'USD' -and -not $cfg.rateOverrides.ContainsKey($original)){$cfg.rateOverrides[$original]=[decimal]$cfg.exchangeRate}
    $cfg.exchangeRate=0
}
}
Convert-LegacyRate
$script:GravitySaveConfig=${function:Save-OverlayConfig}
function Save-OverlayConfig {
    & $script:GravitySaveConfig
    try{
        $saved=Get-Content -LiteralPath $configPath -Raw -Encoding UTF8|ConvertFrom-Json
        $saved|Add-Member NoteProperty currencyCode $cfg.currencyCode -Force
        $saved|Add-Member NoteProperty rateOverrides $cfg.rateOverrides -Force
        $saved|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $configPath -Encoding UTF8
    }catch{}
}
function Get-PanelCurrency {
    if($cfg.currencyCode -and $cfg.currencyCode -ne 'auto'){return [string]$cfg.currencyCode}
    switch($cfg.lang){'zh-CN'{return 'CNY'} 'zh-TW'{return 'TWD'} 'en-EU'{return 'EUR'} 'ja-JP'{return 'JPY'} 'ko-KR'{return 'KRW'} default{return 'USD'}}
}
function Get-EffectiveRate {
    $currency=Get-PanelCurrency
    if($currency -eq 'USD'){return [decimal]1}
    if($cfg.rateOverrides.ContainsKey($currency)){return [decimal]$cfg.rateOverrides[$currency]}
    $property=$null
    if($script:lastData -and $script:lastData.exchangeRates){$property=$script:lastData.exchangeRates.rates.PSObject.Properties[$currency]}
    if($property -and [decimal]$property.Value -gt 0){return [decimal]$property.Value}
    return [decimal]@{CNY=7.25;TWD=32.5;EUR=0.92;JPY=152;KRW=1380}[$currency]
}
function Format-Currency($usd) {
    if($null -eq $usd){return '--'}
    $currency=Get-PanelCurrency
    $symbol=@{USD='$';CNY='¥';TWD='NT$';EUR='€';JPY='¥';KRW='₩'}[$currency]
    $places=if($currency -in @('JPY','KRW','TWD')){0}else{2}
    $cultureName=if($cfg.lang -eq 'en-EU'){'en-IE'}else{$cfg.lang}
    $culture=[Globalization.CultureInfo]::GetCultureInfo($cultureName)
    $value=[decimal]$usd*(Get-EffectiveRate)
    $minimum=if($places -eq 0){[decimal]1}else{[decimal]0.01}
    if($value -gt 0 -and $value -lt $minimum){return '<'+$symbol+$minimum.ToString(('F'+$places),$culture)}
    return $symbol+$value.ToString(('N'+$places),$culture)
}

$script:currencyMenu=New-Object System.Windows.Controls.MenuItem
$script:currencyMenuItems=@{}
foreach($currency in @('auto','CNY','USD','EUR','JPY','TWD','KRW')){
    $item=New-Object System.Windows.Controls.MenuItem
    $item.Tag=$currency;$item.Header=$currency;$item.IsCheckable=$true
    $item.Add_Click({
        param($sender,$eventArgs)
        $cfg.currencyCode=[string]$sender.Tag
        Save-OverlayConfig
        Update-CurrencyMenu
        if($script:lastData){Apply-StateJson ($script:lastData|ConvertTo-Json -Depth 12)}
    })
    [void]$script:currencyMenu.Items.Add($item)
    $script:currencyMenuItems[$currency]=$item
}
$window.ContextMenu.Items.Insert(2,$script:currencyMenu)
function Update-CurrencyMenu {
    $script:currencyMenu.Header="$(Get-PanelLabel 'currency') · $(Get-PanelCurrency)"
    foreach($currency in $script:currencyMenuItems.Keys){
        $script:currencyMenuItems[$currency].IsChecked=($currency -eq $cfg.currencyCode)
        if($currency -eq 'auto'){$script:currencyMenuItems[$currency].Header=Get-PanelLabel 'currencyAuto'}
    }
}
