function Save-PanelVisual($Visual, [string]$Path) {
    $Visual.Visibility=[System.Windows.Visibility]::Visible
    $Visual.Opacity=1.0
    $Visual.Measure([System.Windows.Size]::new([double]::PositiveInfinity,[double]::PositiveInfinity))
    $Visual.Arrange([System.Windows.Rect]::new(0,0,$Visual.DesiredSize.Width,$Visual.DesiredSize.Height))
    $Visual.UpdateLayout()
    $width=[int][Math]::Ceiling($Visual.ActualWidth+24)
    $height=[int][Math]::Ceiling($Visual.ActualHeight+24)
    if($width -lt 25 -or $height -lt 25){throw 'Empty WPF visual'}
    $drawing=New-Object System.Windows.Media.DrawingVisual
    $context=$drawing.RenderOpen()
    $brush=New-Object System.Windows.Media.VisualBrush($Visual)
    $brush.ViewboxUnits=[System.Windows.Media.BrushMappingMode]::Absolute
    $brush.Viewbox=[System.Windows.Rect]::new(0,0,$Visual.ActualWidth,$Visual.ActualHeight)
    $context.DrawRectangle($brush,$null,[System.Windows.Rect]::new(12,12,$Visual.ActualWidth,$Visual.ActualHeight))
    $context.Close()
    $bitmap=[System.Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[System.Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($drawing)
    $encoder=New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[System.IO.File]::Create($Path)
    try{$encoder.Save($stream)}finally{$stream.Dispose()}
}

function Invoke-PanelPreview([string]$Output,[string]$StateFile) {
    if((Format-WorkElapsed 10 $false) -ne '00:10' -or (Format-WorkElapsed 125 $false) -ne '02:05'){throw 'Elapsed timer formatting failed'}
    $ownerFixture=New-Object System.Windows.Window
    $childFixture=New-Object System.Windows.Window
    try {
        $ownerHandle=([System.Windows.Interop.WindowInteropHelper]::new($ownerFixture)).EnsureHandle()
        $childHandle=([System.Windows.Interop.WindowInteropHelper]::new($childFixture)).EnsureHandle()
        if(-not [OverlayNative]::TrySetOwner($childHandle,$ownerHandle)){throw 'Window owner attachment failed'}
    } finally {$childFixture.Close();$ownerFixture.Close()}
    [void][System.IO.Directory]::CreateDirectory($Output)
    $cfg.notifications=$false
    $cfg.workMode=$false
    $cfg.currencyCode='auto'
    $cfg.lang='zh-CN'
    $cfg.exchangeRate=7.25
    Convert-LegacyRate
    $cfg.lang='en-EU'
    if((Get-EffectiveRate) -eq 7.25){throw 'Legacy CNY rate contaminated EUR'}
    $cfg.lang='ja-JP'
    if((Get-EffectiveRate) -eq 7.25){throw 'Legacy CNY rate contaminated JPY'}
    $cfg.lang='zh-CN'
    if((Get-EffectiveRate) -ne 7.25){throw 'Legacy CNY rate migration lost override'}
    $cfg.rateOverrides.Remove('CNY')
    $cfg.tokenView='total'
    $json=Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8
    foreach($lang in @('zh-CN','zh-TW','en-US','en-EU','ja-JP','ko-KR')) {
        foreach($theme in @('light','dark')) {
            Apply-Language $lang
            if(-not $viewMenuMap['costToday'].IsEnabled -or -not $viewMenuMap['costTotal'].IsEnabled){throw 'Monetary modes are still disabled'}
            $expectedCurrency=@{'zh-CN'='CNY';'zh-TW'='TWD';'en-US'='USD';'en-EU'='EUR';'ja-JP'='JPY';'ko-KR'='KRW'}[$lang]
            if((Get-PanelCurrency) -ne $expectedCurrency){throw 'Locale currency mapping failed'}
            if((Format-Currency 1) -notmatch '^(¥|NT\$|\$|€|₩)'){throw 'Currency symbol missing'}
            Apply-Theme $theme
            Apply-StateJson $json
            $mainPill.RenderTransform=[System.Windows.Media.Transform]::Identity
            $tipCard.RenderTransform=[System.Windows.Media.Transform]::Identity
            $mainPill.Opacity=1
            $tipCard.Opacity=1
            Save-PanelVisual $mainPill (Join-Path $Output ("pill-$lang-$theme.png"))
            Save-PanelVisual $tipCard (Join-Path $Output ("card-$lang-$theme.png"))
        }
    }
    Apply-Language 'zh-CN'
    Apply-Theme 'light'
    $cfg.rateOverrides['CNY']=10
    if((Format-Currency 1) -ne '¥10.00'){throw 'Manual FX override failed'}
    $cfg.rateOverrides.Remove('CNY')
    $cfg.currencyCode='USD'
    if((Format-Currency 1) -ne '$1.00'){throw 'Independent currency override failed'}
    $cfg.currencyCode='auto'
    $zero=$json|ConvertFrom-Json
    $zero.accountTokens=0;$zero.totalTokens=0;$zero.totalInput=0;$zero.totalCache=0;$zero.totalOutput=0;$zero.dataAvailable=$true
    Apply-StateJson ($zero|ConvertTo-Json -Depth 12)
    if($totalNumTxt.Text -ne '0' -or $donutCenterVal.Text -ne '0'){throw 'Zero and unknown values were confused'}
    Save-PanelVisual $tipCard (Join-Path $Output 'card-zero.png')
    $zero.accountTokens=$null;$zero.dataAvailable=$false
    Apply-StateJson ($zero|ConvertTo-Json -Depth 12)
    if($totalNumTxt.Text -ne '--' -or $donutCenterVal.Text -ne '--'){throw 'Missing values became zero'}
    Save-PanelVisual $tipCard (Join-Path $Output 'card-unknown.png')
    $zero|Add-Member NoteProperty totalCostUsd $null -Force
    $cfg.tokenView='costTotal'
    Apply-StateJson ($zero|ConvertTo-Json -Depth 12)
    if($totalNumTxt.Text -ne '--'){throw 'Unknown cost became a zero price'}
    $zero.totalCostUsd=0
    Apply-StateJson ($zero|ConvertTo-Json -Depth 12)
    if($totalNumTxt.Text -ne (Format-Currency 0)){throw 'Known zero cost lost'}
    $cfg.tokenView='total'
    # Exercise the actual DispatcherTimer choreography, not just static styles.
    $cfg.workMode=$true
    $script:workPhase='idle'; $script:seenInitialTurnKey=$false
    $live=$json|ConvertFrom-Json
    $live.currentTurn=[pscustomobject]@{convId='visual-fixture';id='turn-1';startMs=[DateTimeOffset]::UtcNow.AddSeconds(-10).ToUnixTimeMilliseconds();isRunning=$true;tokens=12000;inputTokens=2000;cacheTokens=9500;outputTokens=500;steps=2;peakTokens=7000;elapsedSeconds=10;costUsd=0.12;cacheSavedUsd=0.3}
    Update-WorkModeFromState $live
    Wait-PanelDispatcher 450
    if($script:workPhase -ne 'running' -or $workPillContent.Visibility -ne 'Visible' -or -not $script:ecgTimer.IsEnabled){throw 'Running transition failed'}
    $live.currentTurn.isRunning=$false
    Update-WorkModeFromState $live
    Wait-PanelDispatcher 450
    if($script:workPhase -ne 'settled' -or $script:ecgTimer.IsEnabled -or $settleCostVal.Text -ne (Format-Currency 0.12) -or $settleCacheVal.Text -notlike '83%*'){throw 'Settlement transition/accounting failed'}
    Set-WorkPhase 'idle'
    Wait-PanelDispatcher 450
    if($defaultPillContent.Visibility -ne 'Visible' -or $workPillContent.Visibility -ne 'Collapsed'){throw 'Idle transition failed'}
    $cfg.workMode=$false
    $script:lastTurnObj=[pscustomobject]@{tokens=42000; inputTokens=3200; cacheTokens=38000;outputTokens=800;steps=4;peakTokens=15000;isRunning=$true;costUsd=0.019;cacheSavedUsd=0.0722}
    $script:finalElapsedSec=15
    $script:ecgHistory.Clear();$script:ecgCumHistory.Clear()
    foreach($value in @(0,4000,4000,7000,7000,13000,13000,16000,24000,24000,32000,42000)) {
        [void]$script:ecgCumHistory.Add([double]$value); [void]$script:ecgHistory.Add([double]($value/42000.0))
    }
    $defaultPillContent.Visibility='Collapsed'
    $workPillContent.Visibility='Visible'
    $script:targetTurnTokens=42000;$script:dispTurnTokens=42000
    $script:targetTurnCostUsd=0.019;$script:dispTurnCostUsd=0.019
    $script:workPhase='idle'
    Set-WorkPhase 'running'
    Wait-PanelDispatcher 450
    $workPhaseLbl.Text=(Get-L).workRunLbl
    $workTimerTxt.Text='00:15'
    $workTokensTxt.Text=Format-Tokens 42000
    $workCostTxt.Text=Format-Currency 0.019
    $workMiniQuotaTxt.Text='5h 75%'
    Apply-WorkVisualStyle $true
    $ultraBgLayer.BeginAnimation([System.Windows.UIElement]::OpacityProperty,$null)
    $workPillContent.BeginAnimation([System.Windows.UIElement]::OpacityProperty,$null)
    $workPillY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty,$null)
    $ultraBgLayer.Opacity=1.0
    $workPillContent.Opacity=1.0
    $workPillY.Y=0
    Render-EcgToPaths (Build-NormalizedCumulativeCurve 56) $workEcgLine $workEcgArea 112.0 24.0 $true
    Save-PanelVisual $mainPill (Join-Path $Output 'work-climb.png')
    Render-EcgToPaths (Resample-ActiveHistory 56) $workEcgLine $workEcgArea 112.0 24.0 $true
    Save-PanelVisual $mainPill (Join-Path $Output 'work-ecg.png')
    Populate-SettleReceipt $script:lastTurnObj
    $settleCard.RenderTransform=[System.Windows.Media.Transform]::Identity
    Save-PanelVisual $settleCard (Join-Path $Output 'settlement.png')
    foreach($timer in @($trackTimer,$script:ecgTimer,$script:morphSwapTimer,$script:settleLeaveTimer,$script:popupOpenTimer,$script:popupCloseTimer,$script:notifyCleanupTimer)) {
        if($timer){$timer.Stop()}
    }
    Write-Output 'PASS: six locale currencies, currency/FX overrides, unknown/zero money, WPF themes, waveforms and monetary settlement.'
}

function Wait-PanelDispatcher([int]$Milliseconds) {
    $frame=New-Object System.Windows.Threading.DispatcherFrame
    $timer=New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval=[TimeSpan]::FromMilliseconds($Milliseconds)
    $timer.Add_Tick({$timer.Stop();$frame.Continue=$false}.GetNewClosure())
    $timer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
}
