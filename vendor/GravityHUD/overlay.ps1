#Requires -Version 5.1
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Replace any existing overlay instance so double-clicking start_overlay.vbs always reloads cleanly
$selfPath = $MyInvocation.MyCommand.Path
try {
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like "*$selfPath*" -and $_.CommandLine -notlike '*Win32_Process*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
} catch {}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$fetchScript = Join-Path $scriptDir "fetch-state.mjs"
$configPath = Join-Path $scriptDir "overlay-config.json"

# Win32 interop for window tracking, DPI scaling, and owned-window Z-order attachment
Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class OverlayNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public const int GWL_EXSTYLE = -20;
    public const int GWL_HWNDPARENT = -8;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int WS_EX_NOACTIVATE = 0x08000000;
    public const int DWMWA_EXTENDED_FRAME_BOUNDS = 9;

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern int GetWindowLong(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll")]
    public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr")]
    public static extern IntPtr SetWindowLongPtr64(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    public static void SetOwner(IntPtr childHwnd, IntPtr ownerHwnd) {
        if (IntPtr.Size == 8) {
            SetWindowLongPtr64(childHwnd, GWL_HWNDPARENT, ownerHwnd);
        } else {
            SetWindowLong(childHwnd, GWL_HWNDPARENT, ownerHwnd.ToInt32());
        }
    }

    [DllImport("dwmapi.dll")]
    public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);

    [DllImport("user32.dll")]
    public static extern uint GetDpiForWindow(IntPtr hwnd);

    public static bool TryGetFrameRect(IntPtr hWnd, out RECT rect) {
        int hr = DwmGetWindowAttribute(hWnd, DWMWA_EXTENDED_FRAME_BOUNDS, out rect, Marshal.SizeOf(typeof(RECT)));
        if (hr == 0 && (rect.Right > rect.Left) && (rect.Bottom > rect.Top)) {
            return true;
        }
        return GetWindowRect(hWnd, out rect);
    }

    public static IntPtr FindAntigravityWindow() {
        IntPtr found = IntPtr.Zero;
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            uint pid = 0;
            GetWindowThreadProcessId(hWnd, out pid);
            if (pid == 0) return true;
            try {
                var p = System.Diagnostics.Process.GetProcessById((int)pid);
                if (p.ProcessName == "Antigravity") {
                    RECT r;
                    if (TryGetFrameRect(hWnd, out r) && (r.Right - r.Left) > 400 && (r.Bottom - r.Top) > 300) {
                        found = hWnd;
                        return false;
                    }
                }
            } catch {}
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@

function Get-DefaultLang {
    try {
        $c = [System.Globalization.CultureInfo]::CurrentUICulture.Name
        if ($c -match '^zh-(TW|HK|MO|Hant)') { return "zh-TW" }
        if ($c -match '^zh') { return "zh-CN" }
        if ($c -match '^ja') { return "ja-JP" }
        if ($c -match '^ko') { return "ko-KR" }
        if ($c -match '^(de|fr|es|it|nl|fi|el|sk|sl|et|lv|lt|mt|hr)-|^pt-PT$|-AT$|-BE$|-IE$|-LU$|-CY$') { return "en-EU" }
    } catch {}
    return "en-US"
}

$script:ValidLangs = @("zh-CN", "zh-TW", "en-US", "en-EU", "ja-JP", "ko-KR")

# Load or initialize config (offsets in DIPs relative to Antigravity top-right + theme + lang)
$defaultOffsetRight = 148.0
$defaultOffsetTop = -1.0
$script:ValidWorkThemes = @("heat", "warp", "ultra", "aurora", "glass", "matrix", "solar", "ocean")
$cfg = @{
    offsetRight   = $defaultOffsetRight
    offsetTop     = $defaultOffsetTop
    theme         = "auto"
    tokenView     = "total"
    lang          = (Get-DefaultLang)
    exchangeRate  = 0.0
    notifications = $true
    workMode      = $true
    workTheme     = "ultra"
    quotaPressure = $true
    ecgMode       = "cumulative"
    proxy         = ""
    pricing       = $null
}
if (Test-Path $configPath) {
    try {
        $loaded = Get-Content $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($null -ne $loaded.offsetRight) { $cfg.offsetRight = [double]$loaded.offsetRight }
        if ($null -ne $loaded.offsetTop)   { $cfg.offsetTop   = [double]$loaded.offsetTop }
        if ($loaded.theme -in @("auto", "light", "dark")) { $cfg.theme = [string]$loaded.theme }
        if ($loaded.tokenView -in @("total", "today", "costToday", "costTotal", "session")) { $cfg.tokenView = [string]$loaded.tokenView }
        if ($loaded.lang -in $script:ValidLangs) { $cfg.lang = [string]$loaded.lang }
        if ($null -ne $loaded.exchangeRate -and [double]$loaded.exchangeRate -gt 0) { $cfg.exchangeRate = [double]$loaded.exchangeRate }
        if ($null -ne $loaded.notifications) { $cfg.notifications = [bool]$loaded.notifications }
        if ($null -ne $loaded.workMode) { $cfg.workMode = [bool]$loaded.workMode }
        if ($loaded.workTheme -in $script:ValidWorkThemes) { $cfg.workTheme = [string]$loaded.workTheme }
        if ($null -ne $loaded.quotaPressure) { $cfg.quotaPressure = [bool]$loaded.quotaPressure }
        if ($loaded.ecgMode -in @("cumulative", "pulse")) { $cfg.ecgMode = [string]$loaded.ecgMode }
        if ($null -ne $loaded.proxy) { $cfg.proxy = [string]$loaded.proxy }
        if ($null -ne $loaded.pricing) { $cfg.pricing = $loaded.pricing }
    } catch {}
}

function Save-OverlayConfig {
    try {
        $outCfg = [ordered]@{
            offsetRight   = [Math]::Round($cfg.offsetRight, 1)
            offsetTop     = [Math]::Round($cfg.offsetTop, 1)
            theme         = $cfg.theme
            tokenView     = $cfg.tokenView
            lang          = $cfg.lang
            notifications = [bool]$cfg.notifications
            workMode      = [bool]$cfg.workMode
            workTheme     = $cfg.workTheme
            quotaPressure = [bool]$cfg.quotaPressure
            ecgMode       = $cfg.ecgMode
        }
        if ($cfg.exchangeRate -gt 0) { $outCfg.exchangeRate = $cfg.exchangeRate }
        if (-not [string]::IsNullOrWhiteSpace($cfg.proxy)) { $outCfg.proxy = $cfg.proxy }
        if ($null -ne $cfg.pricing) { $outCfg.pricing = $cfg.pricing }
        $outCfg | ConvertTo-Json -Depth 5 | Set-Content -Path $configPath -Encoding UTF8
    } catch {}
}

# Multi-language & currency localization table
$script:I18N = @{
    "zh-CN" = @{
        currSym = "¥"; rate = 7.25; dec = 2; tokStyle = "cjk"
        lblTotal = "累计"; lblToday = "今日"; lblSession = "会话"; lblWeek = "周"
        tipTitle = "Antigravity 额度总览"; donutLbl = "总消耗"
        legCache = "缓存命中"; legInput = "有效输入"; legOutput = "模型输出"
        sessLbl = "最近会话"; sparkLbl = "近7日脉冲"; syncing = "刷新中"
        fmtSessions = "共 {0} 会话"; fmtEstTotal = "累计折合 {0}（按 API 均价）"; fmtSaved = "缓存省 {0}"
        fmtFooter = "5h 刷新 {0} · 周更新 {1} · 点数字切口径 · 左键拖动"; errPrefix = "提示："
        mRefresh = "立即刷新额度"; mView = "显示口径"; mViewTotal = "累计 Token"; mViewToday = "今日 Token"; mViewCostToday = "今日花费 (¥)"; mViewCostTotal = "累计花费 (¥)"; mViewSession = "当前会话"
        mLang = "语言 / Language"; mTheme = "外观主题"; mThemeAuto = "自动跟随系统"; mThemeLight = "白玉浅色"; mThemeDark = "暗黑曜石"
        mNotify = "额度提醒"; mWorkMode = "工作模式"; mStartup = "开机自动启动"
        workRunLbl = "本轮"; workDoneLbl = "结算"
        settleTitle = "本轮任务结算"; settleSteps = "{0} · {1} 步"; settleTokLbl = "本轮消耗"; settleCostLbl = "本轮花费"; settleCacheLbl = "缓存命中"; settleSpeedLbl = "平均速率"; settlePeak = "峰值 {0}"; settleFooter = "{0}s 后自动回归 · 移入减速"
        mReset = "还原默认位置"; mExit = "退出悬浮条"
        alertLowTitle = "Antigravity 5h 额度偏低"; alertLowBody = "当前剩余 {0}%（将于 {1} 后重置），建议放缓节奏或准备切换。"
        alertFullTitle = "Antigravity 5h 额度已回满"; alertFullBody = "当前 5h 额度已重置恢复至 100%，可以继续全速开发！"
    }
    "zh-TW" = @{
        currSym = "NT$"; rate = 32.5; dec = 0; tokStyle = "cjk-tw"
        lblTotal = "累計"; lblToday = "今日"; lblSession = "對話"; lblWeek = "週"
        tipTitle = "Antigravity 額度總覽"; donutLbl = "總消耗"
        legCache = "快取命中"; legInput = "有效輸入"; legOutput = "模型輸出"
        sessLbl = "最近對話"; sparkLbl = "近7日脈衝"; syncing = "同步中"
        fmtSessions = "共 {0} 對話"; fmtEstTotal = "累計折合 {0}（按 API 均價）"; fmtSaved = "快取省 {0}"
        fmtFooter = "5h 刷新 {0} · 週更新 {1} · 點數字切口徑 · 左鍵拖曳"; errPrefix = "提示："
        mRefresh = "立即刷新額度"; mView = "顯示口徑"; mViewTotal = "累計 Token"; mViewToday = "今日 Token"; mViewCostToday = "今日花費 (NT$)"; mViewCostTotal = "累計花費 (NT$)"; mViewSession = "目前對話"
        mLang = "語言 / Language"; mTheme = "外觀主題"; mThemeAuto = "自動跟隨系統"; mThemeLight = "白玉淺色"; mThemeDark = "暗黑曜石"
        mNotify = "額度提醒"; mWorkMode = "工作模式"; mStartup = "開機自動啟動"
        workRunLbl = "本輪"; workDoneLbl = "結算"
        settleTitle = "本輪任務結算"; settleSteps = "{0} · {1} 步"; settleTokLbl = "本輪消耗"; settleCostLbl = "本輪花費"; settleCacheLbl = "快取命中"; settleSpeedLbl = "平均速率"; settlePeak = "峰值 {0}"; settleFooter = "{0}s 後自動回歸 · 移入減速"
        mReset = "還原預設位置"; mExit = "結束懸浮條"
        alertLowTitle = "Antigravity 5h 額度偏低"; alertLowBody = "目前剩餘 {0}%（將於 {1} 後重置）。"
        alertFullTitle = "Antigravity 5h 額度已回滿"; alertFullBody = "目前 5h 額度已重置恢復至 100%，可以繼續開發！"
    }
    "en-US" = @{
        currSym = "$"; rate = 1.0; dec = 2; tokStyle = "intl"
        lblTotal = "Total"; lblToday = "Today"; lblSession = "Sess"; lblWeek = "Wk"
        tipTitle = "Antigravity Quota"; donutLbl = "Total"
        legCache = "Cache Hit"; legInput = "Input"; legOutput = "Output"
        sessLbl = "Latest Session"; sparkLbl = "7d Pulse"; syncing = "Syncing"
        fmtSessions = "{0} chats"; fmtEstTotal = "Est. Total {0} (API avg)"; fmtSaved = "Saved {0}"
        fmtFooter = "5h {0} · Wk {1} · Click metric to switch · Drag to move"; errPrefix = "Note: "
        mRefresh = "Refresh Quota"; mView = "Display Mode"; mViewTotal = "Total Tokens"; mViewToday = "Today Tokens"; mViewCostToday = "Today Spend ($)"; mViewCostTotal = "Total Spend ($)"; mViewSession = "Latest Session"
        mLang = "Language / 语言"; mTheme = "Theme"; mThemeAuto = "Auto (System)"; mThemeLight = "White-Jade Light"; mThemeDark = "Obsidian Dark"
        mNotify = "Quota Alerts"; mWorkMode = "Live Run Mode"; mStartup = "Start with Windows"
        workRunLbl = "Run"; workDoneLbl = "Done"
        settleTitle = "Run Settlement"; settleSteps = "{0} · {1} steps"; settleTokLbl = "Turn Tokens"; settleCostLbl = "Turn Spend"; settleCacheLbl = "Cache Hit"; settleSpeedLbl = "Avg Speed"; settlePeak = "Peak {0}"; settleFooter = "Returns in {0}s · Hover to slow"
        mReset = "Reset Position"; mExit = "Exit Overlay"
        alertLowTitle = "Antigravity 5h Quota Low"; alertLowBody = "{0}% remaining (resets in {1})."
        alertFullTitle = "Antigravity 5h Quota Refilled"; alertFullBody = "Your 5h quota is back to 100% — ready to go!"
    }
    "en-EU" = @{
        currSym = "€"; rate = 0.92; dec = 2; tokStyle = "intl"
        lblTotal = "Total"; lblToday = "Today"; lblSession = "Sess"; lblWeek = "Wk"
        tipTitle = "Antigravity Quota"; donutLbl = "Total"
        legCache = "Cache Hit"; legInput = "Input"; legOutput = "Output"
        sessLbl = "Latest Session"; sparkLbl = "7d Pulse"; syncing = "Syncing"
        fmtSessions = "{0} chats"; fmtEstTotal = "Est. Total {0} (API avg)"; fmtSaved = "Saved {0}"
        fmtFooter = "5h {0} · Wk {1} · Click metric to switch · Drag to move"; errPrefix = "Note: "
        mRefresh = "Refresh Quota"; mView = "Display Mode"; mViewTotal = "Total Tokens"; mViewToday = "Today Tokens"; mViewCostToday = "Today Spend (€)"; mViewCostTotal = "Total Spend (€)"; mViewSession = "Latest Session"
        mLang = "Language / 语言"; mTheme = "Theme"; mThemeAuto = "Auto (System)"; mThemeLight = "White-Jade Light"; mThemeDark = "Obsidian Dark"
        mNotify = "Quota Alerts"; mWorkMode = "Live Run Mode"; mStartup = "Start with Windows"
        workRunLbl = "Run"; workDoneLbl = "Done"
        settleTitle = "Run Settlement"; settleSteps = "{0} · {1} steps"; settleTokLbl = "Turn Tokens"; settleCostLbl = "Turn Spend"; settleCacheLbl = "Cache Hit"; settleSpeedLbl = "Avg Speed"; settlePeak = "Peak {0}"; settleFooter = "Returns in {0}s · Hover to slow"
        mReset = "Reset Position"; mExit = "Exit Overlay"
        alertLowTitle = "Antigravity 5h Quota Low"; alertLowBody = "{0}% remaining (resets in {1})."
        alertFullTitle = "Antigravity 5h Quota Refilled"; alertFullBody = "Your 5h quota is back to 100% — ready to go!"
    }
    "ja-JP" = @{
        currSym = "¥"; rate = 152.0; dec = 0; tokStyle = "cjk-ja"
        lblTotal = "累計"; lblToday = "今日"; lblSession = "会話"; lblWeek = "週"
        tipTitle = "Antigravity 使用枠"; donutLbl = "総消費"
        legCache = "キャッシュ"; legInput = "有効入力"; legOutput = "モデル出力"
        sessLbl = "直近セッション"; sparkLbl = "7日間パルス"; syncing = "更新中"
        fmtSessions = "全 {0} 件"; fmtEstTotal = "累計換算 {0}（API目安）"; fmtSaved = "節約 {0}"
        fmtFooter = "5h更新 {0} · 週更新 {1} · クリックで切替 · ドラッグ移動"; errPrefix = "ヒント: "
        mRefresh = "今すぐ更新"; mView = "表示モード"; mViewTotal = "累計トークン"; mViewToday = "今日トークン"; mViewCostToday = "今日の換算 (¥)"; mViewCostTotal = "累計換算 (¥)"; mViewSession = "直近セッション"
        mLang = "言語 / Language"; mTheme = "テーマ"; mThemeAuto = "システムに従う"; mThemeLight = "ライト"; mThemeDark = "ダーク"
        mNotify = "残量アラート"; mWorkMode = "ワークモード"; mStartup = "Windows 起動時に実行"
        workRunLbl = "今回"; workDoneLbl = "完了"
        settleTitle = "今回タスク精算"; settleSteps = "{0} · {1} ステップ"; settleTokLbl = "今回消費"; settleCostLbl = "今回換算"; settleCacheLbl = "キャッシュ"; settleSpeedLbl = "平均速度"; settlePeak = "ピーク {0}"; settleFooter = "{0}秒後に戻る · ホバーで減速"
        mReset = "位置をリセット"; mExit = "オーバーレイを終了"
        alertLowTitle = "Antigravity 5h 残量低下"; alertLowBody = "残り {0}%（{1} 後にリセット）。"
        alertFullTitle = "Antigravity 5h 残量が回復"; alertFullBody = "5h 使用枠が 100% にリセットされました！"
    }
    "ko-KR" = @{
        currSym = "₩"; rate = 1380.0; dec = 0; tokStyle = "intl"
        lblTotal = "누적"; lblToday = "오늘"; lblSession = "세션"; lblWeek = "주"
        tipTitle = "Antigravity 할당량"; donutLbl = "총 사용"
        legCache = "캐시 적중"; legInput = "유효 입력"; legOutput = "모델 출력"
        sessLbl = "최근 세션"; sparkLbl = "7일 펄스"; syncing = "동기화"
        fmtSessions = "총 {0}개"; fmtEstTotal = "누적 환산 {0} (API 기준)"; fmtSaved = "절감 {0}"
        fmtFooter = "5h {0} · 주간 {1} · 클릭해 전환 · 드래그 이동"; errPrefix = "알림: "
        mRefresh = "지금 새로고침"; mView = "표시 모드"; mViewTotal = "누적 토큰"; mViewToday = "오늘 토큰"; mViewCostToday = "오늘 환산 (₩)"; mViewCostTotal = "누적 환산 (₩)"; mViewSession = "최근 세션"
        mLang = "언어 / Language"; mTheme = "테마"; mThemeAuto = "시스템 설정"; mThemeLight = "라이트"; mThemeDark = "다크"
        mNotify = "할당량 알림"; mWorkMode = "워크 모드"; mStartup = "Windows 시작 시 실행"
        workRunLbl = "이번"; workDoneLbl = "완료"
        settleTitle = "이번 작업 정산"; settleSteps = "{0} · {1}단계"; settleTokLbl = "이번 토큰"; settleCostLbl = "이번 환산"; settleCacheLbl = "캐시 적중"; settleSpeedLbl = "평균 속도"; settlePeak = "피크 {0}"; settleFooter = "{0}초 후 복귀 · 호버 시 감속"
        mReset = "위치 초기화"; mExit = "오버레이 종료"
        alertLowTitle = "Antigravity 5h 할당량 부족"; alertLowBody = "잔여 {0}% ({1} 후 초기화)."
        alertFullTitle = "Antigravity 5h 할당량 복구됨"; alertFullBody = "5h 할당량이 100%로 초기화되었습니다!"
    }
}

function Get-L {
    $l = $script:I18N[$cfg.lang]
    if ($null -eq $l) { return $script:I18N["en-US"] }
    return $l
}

# Style A: Unified White-Jade Glass Pill with custom precision hover popover card
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="False"
        ShowInTaskbar="False"
        ShowActivated="False"
        SizeToContent="WidthAndHeight"
        ResizeMode="NoResize"
        SnapsToDevicePixels="True"
        UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Ideal"
        TextOptions.TextRenderingMode="ClearType">
    <Window.ContextMenu>
        <ContextMenu x:Name="CtxMenu" HasDropShadow="False" Background="Transparent" BorderThickness="0" Padding="0">
            <ContextMenu.Resources>
                <SolidColorBrush x:Key="MenuBgBrush" Color="#F7FFFFFF" />
                <SolidColorBrush x:Key="MenuBorderBrush" Color="#D8E2EE" />
                <SolidColorBrush x:Key="MenuFgBrush" Color="#0F172A" />
                <SolidColorBrush x:Key="MenuMutedBrush" Color="#94A3B8" />
                <SolidColorBrush x:Key="MenuHoverBgBrush" Color="#EEF3F8" />
                <SolidColorBrush x:Key="MenuSepBrush" Color="#EAEFF5" />
                <SolidColorBrush x:Key="MenuCheckBrush" Color="#059669" />
                <SolidColorBrush x:Key="MenuDangerFgBrush" Color="#DC2626" />
                <SolidColorBrush x:Key="MenuDangerHoverBgBrush" Color="#FEF2F2" />

                <Style TargetType="ContextMenu">
                    <Setter Property="HasDropShadow" Value="False" />
                    <Setter Property="Background" Value="Transparent" />
                    <Setter Property="BorderThickness" Value="0" />
                    <Setter Property="Padding" Value="0" />
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ContextMenu">
                                <Border CornerRadius="10"
                                        Background="{DynamicResource MenuBgBrush}"
                                        BorderBrush="{DynamicResource MenuBorderBrush}"
                                        BorderThickness="1"
                                        Padding="5"
                                        Margin="6,4,10,12"
                                        MinWidth="168">
                                    <Border.Effect>
                                        <DropShadowEffect Color="#0F172A" Opacity="0.18" BlurRadius="16" ShadowDepth="4" Direction="270" />
                                    </Border.Effect>
                                    <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle" />
                                </Border>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Style>

                <Style TargetType="Separator">
                    <Setter Property="Height" Value="1" />
                    <Setter Property="Margin" Value="8,4,8,4" />
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="Separator">
                                <Border Height="1" Background="{DynamicResource MenuSepBrush}" SnapsToDevicePixels="True" />
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Style>

                <Style TargetType="MenuItem">
                    <Setter Property="FontFamily" Value="Microsoft YaHei UI, Segoe UI" />
                    <Setter Property="FontSize" Value="12" />
                    <Setter Property="Foreground" Value="{DynamicResource MenuFgBrush}" />
                    <Setter Property="Cursor" Value="Hand" />
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="MenuItem">
                                <Grid>
                                    <Border x:Name="ItemBg" CornerRadius="6" Background="Transparent" Padding="8,5.5,10,5.5" Margin="0,0.5">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="16" />
                                                <ColumnDefinition Width="*" />
                                                <ColumnDefinition Width="Auto" />
                                            </Grid.ColumnDefinitions>
                                            <TextBlock x:Name="CheckMark" Grid.Column="0" Text="&#x2713;"
                                                       FontFamily="Segoe UI" FontSize="11.5" FontWeight="Bold"
                                                       Foreground="{DynamicResource MenuCheckBrush}"
                                                       VerticalAlignment="Center" HorizontalAlignment="Left"
                                                       Visibility="Collapsed" />
                                            <ContentPresenter Grid.Column="1" ContentSource="Header" RecognizesAccessKey="True"
                                                              VerticalAlignment="Center" Margin="2,0,12,0" />
                                            <TextBlock x:Name="SubArrow" Grid.Column="2" Text="&#x203A;"
                                                       FontFamily="Segoe UI" FontSize="14" FontWeight="SemiBold"
                                                       Foreground="{DynamicResource MenuMutedBrush}"
                                                       VerticalAlignment="Center" Margin="4,-1,0,0"
                                                       Visibility="Collapsed" />
                                        </Grid>
                                    </Border>
                                    <Popup x:Name="PART_Popup"
                                           Placement="Right"
                                           HorizontalOffset="-4"
                                           VerticalOffset="-5"
                                           IsOpen="{TemplateBinding IsSubmenuOpen}"
                                           AllowsTransparency="True"
                                           Focusable="False"
                                           PopupAnimation="Fade">
                                        <Border CornerRadius="10"
                                                Background="{DynamicResource MenuBgBrush}"
                                                BorderBrush="{DynamicResource MenuBorderBrush}"
                                                BorderThickness="1"
                                                Padding="5"
                                                Margin="4,4,10,12"
                                                MinWidth="156">
                                            <Border.Effect>
                                                <DropShadowEffect Color="#0F172A" Opacity="0.18" BlurRadius="16" ShadowDepth="4" Direction="270" />
                                            </Border.Effect>
                                            <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle" />
                                        </Border>
                                    </Popup>
                                </Grid>
                                <ControlTemplate.Triggers>
                                    <Trigger Property="IsChecked" Value="True">
                                        <Setter TargetName="CheckMark" Property="Visibility" Value="Visible" />
                                    </Trigger>
                                    <Trigger Property="Role" Value="SubmenuHeader">
                                        <Setter TargetName="SubArrow" Property="Visibility" Value="Visible" />
                                    </Trigger>
                                    <Trigger Property="IsHighlighted" Value="True">
                                        <Setter TargetName="ItemBg" Property="Background" Value="{DynamicResource MenuHoverBgBrush}" />
                                    </Trigger>
                                </ControlTemplate.Triggers>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Style>

                <Style x:Key="DangerMenuItem" TargetType="MenuItem">
                    <Setter Property="FontFamily" Value="Microsoft YaHei UI, Segoe UI" />
                    <Setter Property="FontSize" Value="12" />
                    <Setter Property="Foreground" Value="{DynamicResource MenuDangerFgBrush}" />
                    <Setter Property="Cursor" Value="Hand" />
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="MenuItem">
                                <Border x:Name="ItemBg" CornerRadius="6" Background="Transparent" Padding="8,5.5,10,5.5" Margin="0,0.5">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="16" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <ContentPresenter Grid.Column="1" ContentSource="Header" RecognizesAccessKey="True"
                                                          VerticalAlignment="Center" Margin="2,0,8,0" />
                                    </Grid>
                                </Border>
                                <ControlTemplate.Triggers>
                                    <Trigger Property="IsHighlighted" Value="True">
                                        <Setter TargetName="ItemBg" Property="Background" Value="{DynamicResource MenuDangerHoverBgBrush}" />
                                    </Trigger>
                                </ControlTemplate.Triggers>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Style>
            </ContextMenu.Resources>

            <MenuItem x:Name="MenuRefresh" Header="立即刷新额度" />
            <MenuItem x:Name="MenuTokenView" Header="显示口径">
                <MenuItem x:Name="ViewTotal" Header="累计 Token" IsCheckable="True" />
                <MenuItem x:Name="ViewToday" Header="今日 Token" IsCheckable="True" />
                <MenuItem x:Name="ViewCostToday" Header="今日花费 (¥)" IsCheckable="True" />
                <MenuItem x:Name="ViewCostTotal" Header="累计花费 (¥)" IsCheckable="True" />
                <MenuItem x:Name="ViewSession" Header="当前会话" IsCheckable="True" />
            </MenuItem>
            <MenuItem x:Name="MenuLang" Header="语言 / Language">
                <MenuItem x:Name="LangZhCN" Header="简体中文 (CNY ¥)" IsCheckable="True" />
                <MenuItem x:Name="LangZhTW" Header="繁體中文 (TWD NT$)" IsCheckable="True" />
                <MenuItem x:Name="LangEnUS" Header="English (USD $)" IsCheckable="True" />
                <MenuItem x:Name="LangEnEU" Header="English (EUR €)" IsCheckable="True" />
                <MenuItem x:Name="LangJaJP" Header="日本語 (JPY ¥)" IsCheckable="True" />
                <MenuItem x:Name="LangKoKR" Header="한국어 (KRW ₩)" IsCheckable="True" />
            </MenuItem>
            <MenuItem x:Name="MenuTheme" Header="外观主题">
                <MenuItem x:Name="ThemeAuto" Header="自动跟随系统" IsCheckable="True" />
                <MenuItem x:Name="ThemeLight" Header="白玉浅色" IsCheckable="True" />
                <MenuItem x:Name="ThemeDark" Header="暗黑曜石" IsCheckable="True" />
            </MenuItem>
            <Separator />
            <MenuItem x:Name="MenuWorkMode" Header="工作模式" IsCheckable="True" />
            <MenuItem x:Name="MenuWorkTheme" Header="工作模式外观">
                <MenuItem x:Name="WtHeat" Header="成本温度自适应" IsCheckable="True" />
                <MenuItem x:Name="WtWarp" Header="曲速引擎" IsCheckable="True" />
                <Separator />
                <MenuItem x:Name="WtUltra" Header="Ultra 紫光星尘" IsCheckable="True" />
                <MenuItem x:Name="WtAurora" Header="北极极光" IsCheckable="True" />
                <MenuItem x:Name="WtGlass" Header="极简液态玻璃" IsCheckable="True" />
                <MenuItem x:Name="WtMatrix" Header="赛博示波器" IsCheckable="True" />
                <MenuItem x:Name="WtSolar" Header="熔岩超频" IsCheckable="True" />
                <MenuItem x:Name="WtOcean" Header="深海声呐" IsCheckable="True" />
            </MenuItem>
            <MenuItem x:Name="MenuQuotaPressure" Header="默认面板 · 额度气压计" IsCheckable="True" />
            <MenuItem x:Name="MenuNotify" Header="额度提醒" IsCheckable="True" />
            <MenuItem x:Name="MenuStartup" Header="开机自动启动" IsCheckable="True" />
            <MenuItem x:Name="MenuResetPos" Header="还原默认位置" />
            <Separator />
            <MenuItem x:Name="MenuExit" Header="退出悬浮条" Style="{StaticResource DangerMenuItem}" />
        </ContextMenu>
    </Window.ContextMenu>

    <!-- Outer margin gives DropShadowEffect + top floating delta badge clean room without clipping -->
    <Grid Margin="6,7,6,8">
        <!-- Interactive Hover Popover (replaces non-interactive ToolTip so 7-day sparkline bars are hoverable) -->
        <Popup x:Name="HoverPopup"
               PlacementTarget="{Binding ElementName=MainPill}"
               Placement="Bottom"
               VerticalOffset="4"
               AllowsTransparency="True"
               StaysOpen="True"
               PopupAnimation="None">
            <Border x:Name="TipCard"
                    Width="324"
                    CornerRadius="12"
                    BorderThickness="1"
                    BorderBrush="#D8E2EE"
                    Padding="14,12"
                    Margin="6,2,8,10"
                    RenderTransformOrigin="0.5,0">
                <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                        <GradientStop Color="#F2FFFFFF" Offset="0" />
                        <GradientStop Color="#E6F4F7FB" Offset="1" />
                    </LinearGradientBrush>
                </Border.Background>
                <Border.RenderTransform>
                    <TransformGroup>
                        <ScaleTransform x:Name="TipCardScale" ScaleX="1" ScaleY="1" />
                        <TranslateTransform x:Name="TipCardTranslate" Y="0" />
                    </TransformGroup>
                </Border.RenderTransform>
                <Border.Effect>
                    <DropShadowEffect Color="#0F172A" Opacity="0.15" BlurRadius="18" ShadowDepth="4" Direction="270" />
                </Border.Effect>
                <Grid>
                    <!-- Linear/Raycast 1px top specular glass rim -->
                    <Border x:Name="TipCardTopRim" Height="1" VerticalAlignment="Top" Margin="-13,-12,-13,0" IsHitTestVisible="False">
                        <Border.Background>
                            <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                <GradientStop Color="#00FFFFFF" Offset="0" />
                                <GradientStop Color="#CCFFFFFF" Offset="0.5" />
                                <GradientStop Color="#00FFFFFF" Offset="1" />
                            </LinearGradientBrush>
                        </Border.Background>
                    </Border>
                    <StackPanel>
                            <!-- Header -->
                            <Grid Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*" />
                                    <ColumnDefinition Width="Auto" />
                                </Grid.ColumnDefinitions>
                                <TextBlock x:Name="TipTitle" Text="Antigravity 额度总览"
                                           FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#0F172A"
                                           VerticalAlignment="Center" />
                                <Border x:Name="TipModelBadge" Grid.Column="1" Background="#EFF6FF" BorderBrush="#DBEAFE" BorderThickness="1"
                                        CornerRadius="5" Padding="6,2" VerticalAlignment="Center">
                                    <TextBlock x:Name="TipModelTxt" Text="--"
                                               FontFamily="Segoe UI" FontSize="10" FontWeight="Medium" Foreground="#2563EB" />
                                </Border>
                            </Grid>

                            <Border x:Name="TipDiv1" Height="1" Background="#EEF2F6" Margin="0,0,0,9" />

                            <!-- Model Group 1: Gemini -->
                            <StackPanel Margin="0,0,0,7">
                                <TextBlock x:Name="TipG1Name" Text="Gemini Models"
                                           FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,0,3" />
                                <Border x:Name="TipG1Row1" CornerRadius="5" Background="Transparent" Padding="3,1.5" Margin="-3,0,-3,1" Cursor="Hand">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="24" />
                                            <ColumnDefinition Width="154" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipG1L1" Text="5h" FontFamily="Segoe UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                        <Grid Grid.Column="1" Width="144" Height="9" HorizontalAlignment="Left" Margin="2,0,8,0" VerticalAlignment="Center">
                                            <Border x:Name="TipG1T1" Width="144" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                                <Border x:Name="TipG1B1" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                                            </Border>
                                            <Canvas Width="144" Height="9" IsHitTestVisible="False">
                                                <Border x:Name="TipG1P1" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                                            </Canvas>
                                        </Grid>
                                        <TextBlock x:Name="TipG1V1" Grid.Column="2" Text="--" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                </Border>
                                <Border x:Name="TipG1Row2" CornerRadius="5" Background="Transparent" Padding="3,1.5" Margin="-3,0,-3,0" Cursor="Hand">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="24" />
                                            <ColumnDefinition Width="154" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipG1L2" Text="周" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                        <Grid Grid.Column="1" Width="144" Height="9" HorizontalAlignment="Left" Margin="2,0,8,0" VerticalAlignment="Center">
                                            <Border x:Name="TipG1T2" Width="144" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                                <Border x:Name="TipG1B2" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                                            </Border>
                                            <Canvas Width="144" Height="9" IsHitTestVisible="False">
                                                <Border x:Name="TipG1P2" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                                            </Canvas>
                                        </Grid>
                                        <TextBlock x:Name="TipG1V2" Grid.Column="2" Text="--" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                </Border>
                            </StackPanel>

                            <!-- Model Group 2: Claude & GPT -->
                            <StackPanel x:Name="TipG2Panel" Margin="0,0,0,8">
                                <TextBlock x:Name="TipG2Name" Text="Claude and GPT models"
                                           FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="SemiBold" Foreground="#334155" Margin="0,0,0,3" />
                                <Border x:Name="TipG2Row1" CornerRadius="5" Background="Transparent" Padding="3,1.5" Margin="-3,0,-3,1" Cursor="Hand">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="24" />
                                            <ColumnDefinition Width="154" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipG2L1" Text="5h" FontFamily="Segoe UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                        <Grid Grid.Column="1" Width="144" Height="9" HorizontalAlignment="Left" Margin="2,0,8,0" VerticalAlignment="Center">
                                            <Border x:Name="TipG2T1" Width="144" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                                <Border x:Name="TipG2B1" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                                            </Border>
                                            <Canvas Width="144" Height="9" IsHitTestVisible="False">
                                                <Border x:Name="TipG2P1" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                                            </Canvas>
                                        </Grid>
                                        <TextBlock x:Name="TipG2V1" Grid.Column="2" Text="--" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                </Border>
                                <Border x:Name="TipG2Row2" CornerRadius="5" Background="Transparent" Padding="3,1.5" Margin="-3,0,-3,0" Cursor="Hand">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="24" />
                                            <ColumnDefinition Width="154" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipG2L2" Text="周" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                        <Grid Grid.Column="1" Width="144" Height="9" HorizontalAlignment="Left" Margin="2,0,8,0" VerticalAlignment="Center">
                                            <Border x:Name="TipG2T2" Width="144" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                                <Border x:Name="TipG2B2" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                                            </Border>
                                            <Canvas Width="144" Height="9" IsHitTestVisible="False">
                                                <Border x:Name="TipG2P2" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                                            </Canvas>
                                        </Grid>
                                        <TextBlock x:Name="TipG2V2" Grid.Column="2" Text="--" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                </Border>
                            </StackPanel>

                            <Border x:Name="TipDiv2" Height="1" Background="#EEF2F6" Margin="0,0,0,10" />

                            <!-- Segmented Rounded Donut Chart + Structured Legend -->
                            <Grid Margin="0,0,0,9">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="Auto" />
                                    <ColumnDefinition Width="*" />
                                </Grid.ColumnDefinitions>

                                <!-- Left: 84x84 Interactive Vector Donut Chart with Center Total -->
                                <Grid Grid.Column="0" Width="84" Height="84" Margin="0,0,13,0" VerticalAlignment="Center">
                                    <Canvas Width="84" Height="84">
                                        <Ellipse x:Name="DonutTrack" Width="68" Height="68" Canvas.Left="8" Canvas.Top="8"
                                                 Stroke="#EEF2F6" StrokeThickness="7.5" Fill="Transparent" />
                                        <Path x:Name="DonutArcCache"  Stroke="#10B981" StrokeThickness="7.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Cursor="Hand">
                                            <Path.RenderTransform>
                                                <ScaleTransform x:Name="DonutScaleCache" CenterX="42" CenterY="42" ScaleX="1" ScaleY="1" />
                                            </Path.RenderTransform>
                                        </Path>
                                        <Path x:Name="DonutArcInput"  Stroke="#3B82F6" StrokeThickness="7.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Cursor="Hand">
                                            <Path.RenderTransform>
                                                <ScaleTransform x:Name="DonutScaleInput" CenterX="42" CenterY="42" ScaleX="1" ScaleY="1" />
                                            </Path.RenderTransform>
                                        </Path>
                                        <Path x:Name="DonutArcOutput" Stroke="#8B5CF6" StrokeThickness="7.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Cursor="Hand">
                                            <Path.RenderTransform>
                                                <ScaleTransform x:Name="DonutScaleOutput" CenterX="42" CenterY="42" ScaleX="1" ScaleY="1" />
                                            </Path.RenderTransform>
                                        </Path>
                                    </Canvas>
                                    <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
                                        <TextBlock x:Name="DonutCenterVal" Text="--" TextAlignment="Center"
                                                   FontFamily="Segoe UI Variable Display, Segoe UI, Microsoft YaHei UI"
                                                   FontSize="12" FontWeight="Bold" Foreground="#0F172A"
                                                   Typography.NumeralAlignment="Tabular" />
                                        <TextBlock x:Name="DonutCenterLbl" Text="总消耗" TextAlignment="Center"
                                                   FontFamily="Microsoft YaHei UI, Segoe UI"
                                                   FontSize="9.5" Foreground="#94A3B8" Margin="0,1,0,0" />
                                    </StackPanel>
                                </Grid>

                                <!-- Right: 3-Row Interactive Legend (hover links with Donut Chart) -->
                                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                    <!-- Row 1: Cache -->
                                    <Border x:Name="LegBgCache" CornerRadius="5" Background="Transparent" Padding="4,2" Margin="-4,0,-4,2" Cursor="Hand">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="*" />
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="38" />
                                            </Grid.ColumnDefinitions>
                                            <Ellipse Width="7" Height="7" Fill="#10B981" VerticalAlignment="Center" Margin="0,0,6,0" />
                                            <TextBlock x:Name="LegCacheLbl" Grid.Column="1" Text="缓存命中" FontFamily="Microsoft YaHei UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                            <TextBlock x:Name="LegCacheVal" Grid.Column="2" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" Margin="4,0,0,0" />
                                            <TextBlock x:Name="LegCachePct" Grid.Column="3" Text="--%" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10" Foreground="#94A3B8" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                        </Grid>
                                    </Border>
                                    <!-- Row 2: Input -->
                                    <Border x:Name="LegBgInput" CornerRadius="5" Background="Transparent" Padding="4,2" Margin="-4,0,-4,2" Cursor="Hand">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="*" />
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="38" />
                                            </Grid.ColumnDefinitions>
                                            <Ellipse Width="7" Height="7" Fill="#3B82F6" VerticalAlignment="Center" Margin="0,0,6,0" />
                                            <TextBlock x:Name="LegInputLbl" Grid.Column="1" Text="有效输入" FontFamily="Microsoft YaHei UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                            <TextBlock x:Name="LegInputVal" Grid.Column="2" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" Margin="4,0,0,0" />
                                            <TextBlock x:Name="LegInputPct" Grid.Column="3" Text="--%" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10" Foreground="#94A3B8" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                        </Grid>
                                    </Border>
                                    <!-- Row 3: Output -->
                                    <Border x:Name="LegBgOutput" CornerRadius="5" Background="Transparent" Padding="4,2" Margin="-4,0,-4,0" Cursor="Hand">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="*" />
                                                <ColumnDefinition Width="Auto" />
                                                <ColumnDefinition Width="38" />
                                            </Grid.ColumnDefinitions>
                                            <Ellipse Width="7" Height="7" Fill="#8B5CF6" VerticalAlignment="Center" Margin="0,0,6,0" />
                                            <TextBlock x:Name="LegOutputLbl" Grid.Column="1" Text="模型输出" FontFamily="Microsoft YaHei UI" FontSize="10.5" Foreground="#64748B" VerticalAlignment="Center" />
                                            <TextBlock x:Name="LegOutputVal" Grid.Column="2" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="SemiBold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" Margin="4,0,0,0" />
                                            <TextBlock x:Name="LegOutputPct" Grid.Column="3" Text="--%" TextAlignment="Right" FontFamily="Segoe UI" FontSize="10" Foreground="#94A3B8" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                        </Grid>
                                    </Border>
                                </StackPanel>
                            </Grid>

                            <!-- Compact Session Summary + 7-Day Mini Pulse Sparkline -->
                            <Border x:Name="TipSessionStrip" Background="#CCFFFFFF" BorderBrush="#E5ECF3" BorderThickness="1" CornerRadius="7" Padding="9,6" Margin="0,0,0,7">
                                <StackPanel>
                                    <Grid Margin="0,0,0,5">
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="Auto" />
                                            <ColumnDefinition Width="*" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipSessionLbl" Text="最近会话" FontFamily="Microsoft YaHei UI" FontSize="10" Foreground="#64748B" VerticalAlignment="Center" />
                                        <TextBlock x:Name="TipSessionVal" Grid.Column="1" Text="--" TextAlignment="Right" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="10.5" FontWeight="SemiBold" Foreground="#334155" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*" />
                                            <ColumnDefinition Width="Auto" />
                                        </Grid.ColumnDefinitions>
                                        <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom">
                                            <TextBlock x:Name="TipSparkLbl" Text="近7日脉冲" FontFamily="Microsoft YaHei UI" FontSize="9.5" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,6,0" />
                                            <TextBlock x:Name="TipTodayTxt" Text="今日 --" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="10" FontWeight="SemiBold" Foreground="#0F766E" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                        </StackPanel>
                                        <Grid Grid.Column="1" VerticalAlignment="Bottom">
                                            <!-- Floating Callout Bubble above 7-day sparkline (0x0 layout impact) -->
                                            <Canvas Width="63" Height="0" VerticalAlignment="Top" HorizontalAlignment="Right" IsHitTestVisible="False" ClipToBounds="False">
                                                <Border x:Name="SparkCallout" Canvas.Right="0" Canvas.Top="-24"
                                                        Background="#F50F172A" BorderBrush="#334155" BorderThickness="1"
                                                        CornerRadius="6" Padding="7,2.5" Opacity="0">
                                                    <Border.RenderTransform>
                                                        <TranslateTransform x:Name="SparkCalloutY" Y="3" />
                                                    </Border.RenderTransform>
                                                    <TextBlock x:Name="SparkCalloutTxt" Text=""
                                                               FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="9.5" FontWeight="SemiBold" Foreground="#F8FAFC"
                                                               Typography.NumeralAlignment="Tabular" />
                                                </Border>
                                            </Canvas>
                                            <StackPanel Orientation="Horizontal" VerticalAlignment="Bottom" Height="18">
                                                <Border x:Name="SparkHit0" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar0" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit1" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar1" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit2" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar2" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit3" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar3" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit4" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar4" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit5" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar5" Width="6" Height="3" CornerRadius="2" Background="#CBD5E1" VerticalAlignment="Bottom" />
                                                </Border>
                                                <Border x:Name="SparkHit6" Width="9" Height="18" Background="Transparent" Cursor="Hand" Padding="1.5,0">
                                                    <Border x:Name="SparkBar6" Width="6" Height="3" CornerRadius="2" Background="#10B981" VerticalAlignment="Bottom" />
                                                </Border>
                                            </StackPanel>
                                        </Grid>
                                    </Grid>
                                    <Border x:Name="TipCostDiv" Height="1" Background="#E9EFF5" Margin="0,5.5,0,5" />
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*" />
                                            <ColumnDefinition Width="Auto" />
                                        </Grid.ColumnDefinitions>
                                        <TextBlock x:Name="TipTotalCostTxt" Text="累计折合 --" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="10" FontWeight="SemiBold" Foreground="#334155" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                        <TextBlock x:Name="TipSavedCostTxt" Grid.Column="1" Text="缓存省 --" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="9.5" FontWeight="Medium" Foreground="#059669" Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                                    </Grid>
                                </StackPanel>
                            </Border>

                            <TextBlock x:Name="TipFooter" Text="刷新于 -- · 点击数字切口径 · 左键拖动"
                                       FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#94A3B8" TextWrapping="Wrap" />
                    </StackPanel>
                </Grid>
            </Border>
        </Popup>

        <!-- Auto-Peek Run Settlement Receipt Popup (Option B) -->
        <Popup x:Name="SettlePopup"
               PlacementTarget="{Binding ElementName=MainPill}"
               Placement="Bottom"
               VerticalOffset="4"
               AllowsTransparency="True"
               StaysOpen="True"
               PopupAnimation="None">
            <Border x:Name="SettleCard"
                    Width="316"
                    CornerRadius="12"
                    BorderThickness="1"
                    BorderBrush="#A7F3D0"
                    Padding="13,11"
                    Margin="6,2,8,10"
                    RenderTransformOrigin="0.5,0">
                <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                        <GradientStop Color="#F4FFFFFF" Offset="0" />
                        <GradientStop Color="#E8F0FDF8" Offset="1" />
                    </LinearGradientBrush>
                </Border.Background>
                <Border.RenderTransform>
                    <TransformGroup>
                        <ScaleTransform x:Name="SettleCardScale" ScaleX="1" ScaleY="1" />
                        <TranslateTransform x:Name="SettleCardY" Y="0" />
                    </TransformGroup>
                </Border.RenderTransform>
                <Border.Effect>
                    <DropShadowEffect Color="#0F172A" Opacity="0.16" BlurRadius="18" ShadowDepth="4" Direction="270" />
                </Border.Effect>
                <Grid>
                    <!-- Linear/Raycast 1px top specular glass rim -->
                    <Border x:Name="SettleCardTopRim" Height="1" VerticalAlignment="Top" Margin="-12,-11,-12,0" IsHitTestVisible="False">
                        <Border.Background>
                            <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                <GradientStop Color="#00FFFFFF" Offset="0" />
                                <GradientStop Color="#CCFFFFFF" Offset="0.5" />
                                <GradientStop Color="#00FFFFFF" Offset="1" />
                            </LinearGradientBrush>
                        </Border.Background>
                    </Border>
                    <StackPanel>
                    <!-- Receipt Header -->
                    <Grid Margin="0,0,0,8">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto" />
                            <ColumnDefinition Width="*" />
                            <ColumnDefinition Width="Auto" />
                        </Grid.ColumnDefinitions>
                        <Border Width="18" Height="18" CornerRadius="9" Background="#10B981" VerticalAlignment="Center" Margin="0,0,7,0">
                            <TextBlock Text="&#x2713;" FontFamily="Segoe UI" FontSize="11" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center" HorizontalAlignment="Center" />
                        </Border>
                        <TextBlock x:Name="SettleTitleTxt" Grid.Column="1" Text="本轮任务结算"
                                   FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#0F172A" VerticalAlignment="Center" />
                        <Border x:Name="SettleMetaBadge" Grid.Column="2" Background="#ECFDF5" BorderBrush="#A7F3D0" BorderThickness="1" CornerRadius="5" Padding="6,2" VerticalAlignment="Center">
                            <TextBlock x:Name="SettleMetaTxt" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="10" FontWeight="SemiBold" Foreground="#059669" Typography.NumeralAlignment="Tabular" />
                        </Border>
                    </Grid>

                    <!-- Enlarged Frozen Run ECG Waveform (click to toggle cumulative / pulse) -->
                    <Border x:Name="SettleEcgBox" CornerRadius="8" Background="#F0F6FC" BorderBrush="#E2EBF4" BorderThickness="1" Padding="6,4" Margin="0,0,0,9" Cursor="Hand">
                        <Grid Height="44">
                            <Canvas x:Name="SettleEcgCanvas" Width="274" Height="44" ClipToBounds="True">
                                <Line X1="0" Y1="34" X2="274" Y2="34" Stroke="#3364748B" StrokeThickness="0.8" StrokeDashArray="2 3" />
                                <Path x:Name="SettleEcgArea" StrokeThickness="0">
                                    <Path.Fill>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#443B82F6" Offset="0" />
                                            <GradientStop Color="#2810B981" Offset="0.55" />
                                            <GradientStop Color="#0010B981" Offset="1" />
                                        </LinearGradientBrush>
                                    </Path.Fill>
                                </Path>
                                <Path x:Name="SettleEcgLine" StrokeThickness="1.8" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
                                    <Path.Stroke>
                                        <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                            <GradientStop Color="#3B82F6" Offset="0" />
                                            <GradientStop Color="#10B981" Offset="0.6" />
                                            <GradientStop Color="#34D399" Offset="1" />
                                        </LinearGradientBrush>
                                    </Path.Stroke>
                                </Path>
                            </Canvas>
                            <TextBlock x:Name="SettlePeakTxt" Text="" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,0,2,0"
                                       FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="9.5" FontWeight="SemiBold" Foreground="#3B82F6" Typography.NumeralAlignment="Tabular" />
                        </Grid>
                    </Border>

                    <!-- 2x2 Settlement Metrics Grid -->
                    <Grid Margin="0,0,0,8">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*" />
                            <ColumnDefinition Width="6" />
                            <ColumnDefinition Width="*" />
                        </Grid.ColumnDefinitions>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="6" />
                            <RowDefinition Height="Auto" />
                        </Grid.RowDefinitions>
                        <Border x:Name="SettleCell1" Grid.Row="0" Grid.Column="0" CornerRadius="7" Background="#CCFFFFFF" BorderBrush="#E5ECF3" BorderThickness="1" Padding="8,5">
                            <StackPanel>
                                <TextBlock x:Name="SettleTokLbl" Text="本轮消耗" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#64748B" />
                                <TextBlock x:Name="SettleTokVal" Text="--" FontFamily="Segoe UI Variable Display, Segoe UI, Microsoft YaHei UI" FontSize="15" FontWeight="Bold" Foreground="#0F172A" Typography.NumeralAlignment="Tabular" Margin="0,1,0,0" />
                            </StackPanel>
                        </Border>
                        <Border x:Name="SettleCell2" Grid.Row="0" Grid.Column="2" CornerRadius="7" Background="#CCFFFFFF" BorderBrush="#E5ECF3" BorderThickness="1" Padding="8,5">
                            <StackPanel>
                                <TextBlock x:Name="SettleCostLbl" Text="本轮花费" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#64748B" />
                                <TextBlock x:Name="SettleCostVal" Text="--" FontFamily="Segoe UI Variable Display, Segoe UI" FontSize="15" FontWeight="Bold" Foreground="#059669" Typography.NumeralAlignment="Tabular" Margin="0,1,0,0" />
                            </StackPanel>
                        </Border>
                        <Border x:Name="SettleCell3" Grid.Row="2" Grid.Column="0" CornerRadius="7" Background="#CCFFFFFF" BorderBrush="#E5ECF3" BorderThickness="1" Padding="8,5">
                            <StackPanel>
                                <TextBlock x:Name="SettleCacheLbl" Text="缓存命中" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#64748B" />
                                <TextBlock x:Name="SettleCacheVal" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11.5" FontWeight="SemiBold" Foreground="#0F766E" Typography.NumeralAlignment="Tabular" Margin="0,1,0,0" />
                            </StackPanel>
                        </Border>
                        <Border x:Name="SettleCell4" Grid.Row="2" Grid.Column="2" CornerRadius="7" Background="#CCFFFFFF" BorderBrush="#E5ECF3" BorderThickness="1" Padding="8,5">
                            <StackPanel>
                                <TextBlock x:Name="SettleSpeedLbl" Text="平均速率" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#64748B" />
                                <TextBlock x:Name="SettleSpeedVal" Text="--" FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11.5" FontWeight="SemiBold" Foreground="#2563EB" Typography.NumeralAlignment="Tabular" Margin="0,1,0,0" />
                            </StackPanel>
                        </Border>
                    </Grid>

                    <TextBlock x:Name="SettleFooterTxt" Text="15s 后自动回归 · 移入暂停" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="9.5" Foreground="#94A3B8" TextAlignment="Center" />
                    </StackPanel>
                </Grid>
            </Border>
        </Popup>

        <Border x:Name="MainPill"
                CornerRadius="10"
                BorderThickness="1"
                BorderBrush="#D8E0E8"
                Padding="11,4,12,4"
                Cursor="Hand"
                RenderTransformOrigin="0.5,0.5">
            <Border.RenderTransform>
                <ScaleTransform x:Name="MainPillScale" ScaleX="1" ScaleY="1" />
            </Border.RenderTransform>
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#FCFFFFFF" Offset="0" />
                    <GradientStop Color="#F6F8FAFC" Offset="1" />
                </LinearGradientBrush>
            </Border.Background>
            <Border.Effect>
                <DropShadowEffect x:Name="PillShadow" Color="#0F172A" Opacity="0.08" BlurRadius="10" ShadowDepth="1.5" Direction="270" />
            </Border.Effect>

            <!-- Dual-Mode Pill Container (Ultra Violet Stardust Layer + Top Specular Rim + Default Mode + Work Mode) -->
            <Grid VerticalAlignment="Center">
                <!-- Ultra Violet Stardust Running Background (edge-to-edge inside MainPill, 0 layout impact) -->
                <Border x:Name="UltraBgLayer" Margin="-11,-4,-12,-4" CornerRadius="9" Opacity="0" IsHitTestVisible="False" ClipToBounds="True">
                    <Border.Background>
                        <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                            <GradientStop Color="#2563EB" Offset="0.0" />
                            <GradientStop Color="#5B46F6" Offset="0.42" />
                            <GradientStop Color="#8B5CF6" Offset="0.76" />
                            <GradientStop Color="#A855F7" Offset="1.0" />
                        </LinearGradientBrush>
                    </Border.Background>
                    <Grid>
                        <!-- Soft horizontal edge-fade mask so stardust enters/exits smoothly without hard clipping -->
                        <Canvas x:Name="UltraParticleCanvas" ClipToBounds="True">
                            <Canvas.OpacityMask>
                                <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                    <GradientStop Color="#00FFFFFF" Offset="0.0" />
                                    <GradientStop Color="#FFFFFFFF" Offset="0.12" />
                                    <GradientStop Color="#FFFFFFFF" Offset="0.88" />
                                    <GradientStop Color="#00FFFFFF" Offset="1.0" />
                                </LinearGradientBrush>
                            </Canvas.OpacityMask>
                        </Canvas>
                        <!-- Ultra specular top glass highlight -->
                        <Border Height="1" VerticalAlignment="Top" IsHitTestVisible="False">
                            <Border.Background>
                                <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                    <GradientStop Color="#00FFFFFF" Offset="0.0" />
                                    <GradientStop Color="#58FFFFFF" Offset="0.5" />
                                    <GradientStop Color="#00FFFFFF" Offset="1.0" />
                                </LinearGradientBrush>
                            </Border.Background>
                        </Border>
                    </Grid>
                </Border>

                <!-- MainPill 1px top specular glass rim (Linear/Raycast depth) -->
                <Border x:Name="MainPillTopRim" Height="1" VerticalAlignment="Top" Margin="-9,-4,-10,0" IsHitTestVisible="False">
                    <Border.Background>
                        <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                            <GradientStop Color="#00FFFFFF" Offset="0" />
                            <GradientStop Color="#CCFFFFFF" Offset="0.5" />
                            <GradientStop Color="#00FFFFFF" Offset="1" />
                        </LinearGradientBrush>
                    </Border.Background>
                </Border>

                <!-- 1. Default Pill Content -->
                <Grid x:Name="DefaultPillContent" VerticalAlignment="Center">
                    <Grid.RenderTransform>
                        <TranslateTransform x:Name="DefaultPillY" Y="0" />
                    </Grid.RenderTransform>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                    </Grid.ColumnDefinitions>

                <!-- Left: Living Pulse dot + Clickable Token View + Zero-layout-impact floating Delta above number -->
                <Grid Grid.Column="0" VerticalAlignment="Center">
                    <StackPanel x:Name="TokenClickArea" Orientation="Horizontal" VerticalAlignment="Center" Background="Transparent" Cursor="Hand">
                        <Grid Width="14" Height="14" VerticalAlignment="Center" Margin="-3,0.5,4,0">
                            <Ellipse x:Name="StatusHalo" Width="14" Height="14" Fill="#10B981" Opacity="0" RenderTransformOrigin="0.5,0.5">
                                <Ellipse.RenderTransform>
                                    <ScaleTransform x:Name="StatusHaloScale" ScaleX="0.5" ScaleY="0.5" />
                                </Ellipse.RenderTransform>
                            </Ellipse>
                            <Ellipse x:Name="StatusDot" Width="6.5" Height="6.5" Fill="#10B981" VerticalAlignment="Center" HorizontalAlignment="Center" />
                        </Grid>
                        <TextBlock x:Name="TotalLabelTxt" Text="累计"
                                   FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="11" FontWeight="Normal" Foreground="#64748B"
                                   VerticalAlignment="Center" Margin="0,0.5,5,0" />
                        <TextBlock x:Name="TotalNumTxt" Text="--"
                                   FontFamily="Segoe UI Variable Display, Segoe UI" FontSize="15" FontWeight="SemiBold" Foreground="#0F172A"
                                   Typography.NumeralAlignment="Tabular"
                                   VerticalAlignment="Center" />
                        <TextBlock x:Name="TotalUnitTxt" Text=""
                                   FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="11.5" FontWeight="Medium" Foreground="#64748B"
                                   VerticalAlignment="Center" Margin="1.5,1.5,0,0" />
                    </StackPanel>
                    <!-- Floating Delta overlay: takes 0x0 layout space so the pill never resizes -->
                    <Canvas Width="0" Height="0" HorizontalAlignment="Center" VerticalAlignment="Top" IsHitTestVisible="False" ClipToBounds="False">
                        <Border x:Name="DeltaBadge" Canvas.Left="-22" Canvas.Top="-7"
                                Background="#ECFDF5" BorderBrush="#A7F3D0" BorderThickness="1"
                                CornerRadius="6" Padding="5,0.5" Opacity="0" RenderTransformOrigin="0.5,0.5">
                            <Border.RenderTransform>
                                <TransformGroup>
                                    <ScaleTransform x:Name="DeltaScale" ScaleX="0.9" ScaleY="0.9" />
                                    <TranslateTransform x:Name="DeltaTranslate" Y="2" />
                                </TransformGroup>
                            </Border.RenderTransform>
                            <TextBlock x:Name="DeltaTxt" Text=""
                                       FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="9.5" FontWeight="SemiBold" Foreground="#059669"
                                       Typography.NumeralAlignment="Tabular" />
                        </Border>
                    </Canvas>
                </Grid>

                <!-- Hairline Vertical Divider -->
                <Border x:Name="PillDivider" Grid.Column="1" Width="1" Height="22" Background="#E2E8F0" Margin="11,0,11,0" VerticalAlignment="Center" />

                <!-- Right: Five Hour Limit (top) & Weekly Limit (bottom) with Time-Pacing Ticks -->
                <Grid Grid.Column="2" VerticalAlignment="Center">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto" />
                        <RowDefinition Height="Auto" />
                    </Grid.RowDefinitions>

                    <!-- Row 1: Five Hour Limit Remaining -->
                    <StackPanel Grid.Row="0" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,0,2.5">
                        <TextBlock x:Name="Pool1Label" Text="5h" Width="24"
                                   FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="11" FontWeight="Medium" Foreground="#64748B"
                                   VerticalAlignment="Center" />
                        <Grid Width="84" Height="9" VerticalAlignment="Center" Margin="2,0,7,0">
                            <Border x:Name="Pool1Track" Width="84" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                <Border x:Name="Pool1Bar" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                            </Border>
                            <Canvas Width="84" Height="9" IsHitTestVisible="False">
                                <Border x:Name="Pool1PaceTick" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                            </Canvas>
                        </Grid>
                        <TextBlock x:Name="Pool1Pct" Text="--%" Width="36" TextAlignment="Right"
                                   FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#0F172A"
                                   Typography.NumeralAlignment="Tabular"
                                   VerticalAlignment="Center" />
                        <TextBlock x:Name="Pool1Reset" Text="" Margin="6,0.5,0,0"
                                   FontFamily="Segoe UI" FontSize="10.5" FontWeight="Normal" Foreground="#94A3B8"
                                   VerticalAlignment="Center" />
                    </StackPanel>

                    <!-- Row 2: Weekly Limit Remaining -->
                    <StackPanel x:Name="Pool2Row" Grid.Row="1" Orientation="Horizontal" VerticalAlignment="Center">
                        <TextBlock x:Name="Pool2Label" Text="周" Width="24"
                                   FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="11" FontWeight="Medium" Foreground="#64748B"
                                   VerticalAlignment="Center" />
                        <Grid Width="84" Height="9" VerticalAlignment="Center" Margin="2,0,7,0">
                            <Border x:Name="Pool2Track" Width="84" Height="5" Background="#E8EDF2" CornerRadius="2.5" VerticalAlignment="Center">
                                <Border x:Name="Pool2Bar" Width="0" Height="5" CornerRadius="2.5" HorizontalAlignment="Left" />
                            </Border>
                            <Canvas Width="84" Height="9" IsHitTestVisible="False">
                                <Border x:Name="Pool2PaceTick" Width="1.5" Height="9" CornerRadius="0.75" Background="#88334155" Canvas.Left="0" Canvas.Top="0" Visibility="Collapsed" />
                            </Canvas>
                        </Grid>
                        <TextBlock x:Name="Pool2Pct" Text="--" Width="36" TextAlignment="Right"
                                   FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#0F172A"
                                   Typography.NumeralAlignment="Tabular"
                                   VerticalAlignment="Center" />
                        <TextBlock x:Name="Pool2Reset" Text="" Margin="6,0.5,0,0"
                                   FontFamily="Segoe UI, Microsoft YaHei UI" FontSize="10.5" FontWeight="Normal" Foreground="#94A3B8"
                                   VerticalAlignment="Center" />
                    </StackPanel>
                </Grid>
                </Grid>

                <!-- 2. Work Mode / Live ECG Run & Settlement Pill Content -->
                <Grid x:Name="WorkPillContent" VerticalAlignment="Center" Visibility="Collapsed" Height="30">
                    <Grid.RenderTransform>
                        <TranslateTransform x:Name="WorkPillY" Y="0" />
                    </Grid.RenderTransform>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="*" />
                        <RowDefinition Height="Auto" />
                    </Grid.RowDefinitions>

                    <Grid Grid.Row="0" VerticalAlignment="Center">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto" />
                            <ColumnDefinition Width="Auto" />
                            <ColumnDefinition Width="Auto" />
                            <ColumnDefinition Width="Auto" />
                        </Grid.ColumnDefinitions>

                        <!-- Left: Pulse Dot / Checkmark + Stopwatch -->
                        <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                            <Grid Width="15" Height="15" VerticalAlignment="Center" Margin="-2,0,5,0">
                                <Ellipse x:Name="WorkHalo" Width="15" Height="15" Fill="#3B82F6" Opacity="0" RenderTransformOrigin="0.5,0.5">
                                    <Ellipse.RenderTransform>
                                        <ScaleTransform x:Name="WorkHaloScale" ScaleX="0.5" ScaleY="0.5" />
                                    </Ellipse.RenderTransform>
                                </Ellipse>
                                <Ellipse x:Name="WorkDot" Width="6.5" Height="6.5" Fill="#3B82F6" VerticalAlignment="Center" HorizontalAlignment="Center" />
                                <TextBlock x:Name="WorkCheckTxt" Text="&#x2713;" FontFamily="Segoe UI" FontSize="12" FontWeight="Bold" Foreground="#10B981"
                                           VerticalAlignment="Center" HorizontalAlignment="Center" Visibility="Collapsed" RenderTransformOrigin="0.5,0.5">
                                    <TextBlock.RenderTransform>
                                        <ScaleTransform x:Name="WorkCheckScale" ScaleX="1" ScaleY="1" />
                                    </TextBlock.RenderTransform>
                                </TextBlock>
                            </Grid>
                            <TextBlock x:Name="WorkPhaseLbl" Text="本轮"
                                       FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="10.5" FontWeight="Medium" Foreground="#64748B"
                                       VerticalAlignment="Center" Margin="0,0.5,4,0" />
                            <TextBlock x:Name="WorkTimerTxt" Text="00:00"
                                       FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="12" FontWeight="SemiBold" Foreground="#2563EB"
                                       Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                        </StackPanel>

                        <!-- Center Hero: Clickable Live Waveform (Cumulative Climb <-> Pulse ECG) -->
                        <Border x:Name="WorkEcgFrame" Grid.Column="1" Width="112" Height="24" Margin="9,0,9,0" CornerRadius="5" Background="#103B82F6" BorderBrush="#1A3B82F6" BorderThickness="0.8" VerticalAlignment="Center" ClipToBounds="True" Cursor="Hand">
                            <Canvas x:Name="WorkEcgCanvas" Width="112" Height="24" ClipToBounds="True">
                                <Line x:Name="WorkEcgBaseLine" X1="0" Y1="18" X2="112" Y2="18" Stroke="#2864748B" StrokeThickness="0.7" StrokeDashArray="2 2" />
                                <Path x:Name="WorkEcgArea" StrokeThickness="0">
                                    <Path.Fill>
                                        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                                            <GradientStop Color="#453B82F6" Offset="0" />
                                            <GradientStop Color="#2810B981" Offset="0.6" />
                                            <GradientStop Color="#0010B981" Offset="1" />
                                        </LinearGradientBrush>
                                    </Path.Fill>
                                </Path>
                                <Path x:Name="WorkEcgLine" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
                                    <Path.Stroke>
                                        <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                            <GradientStop Color="#3B82F6" Offset="0" />
                                            <GradientStop Color="#10B981" Offset="0.65" />
                                            <GradientStop Color="#34D399" Offset="1" />
                                        </LinearGradientBrush>
                                    </Path.Stroke>
                                </Path>
                                <Ellipse x:Name="WorkEcgHeadGlow" Width="9" Height="9" Fill="#5534D399" Canvas.Left="104" Canvas.Top="13.5" Visibility="Collapsed" />
                                <Ellipse x:Name="WorkEcgHead" Width="4" Height="4" Fill="#34D399" Canvas.Left="106.5" Canvas.Top="16" Visibility="Collapsed" />
                                <!-- Brief mode-switch toast badge -->
                                <Border x:Name="WorkEcgModeToast" Canvas.Left="3" Canvas.Top="2" CornerRadius="3" Padding="3.5,0.5" Background="#B80F172A" Opacity="0" IsHitTestVisible="False">
                                    <TextBlock x:Name="WorkEcgModeToastTxt" Text="" FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="8" FontWeight="SemiBold" Foreground="#F8FAFC" />
                                </Border>
                            </Canvas>
                        </Border>

                        <!-- Live Turn Spend + Tokens -->
                        <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                            <TextBlock x:Name="WorkCostTxt" Text="¥0.00"
                                       FontFamily="Segoe UI Variable Display, Segoe UI" FontSize="14" FontWeight="SemiBold" Foreground="#059669"
                                       Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                            <TextBlock x:Name="WorkDotSep" Text=" · "
                                       FontFamily="Segoe UI" FontSize="11" Foreground="#94A3B8" VerticalAlignment="Center" />
                            <TextBlock x:Name="WorkTokensTxt" Text="0"
                                       FontFamily="Segoe UI Variable Display, Segoe UI, Microsoft YaHei UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#0F172A"
                                       Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                        </StackPanel>

                        <!-- Subtle Far-Right 5h Quota Whisper -->
                        <StackPanel Grid.Column="3" Orientation="Horizontal" VerticalAlignment="Center" Margin="8,0,0,0">
                            <Border x:Name="WorkDiv2" Width="1" Height="13" Background="#E2E8F0" Margin="0,0,6,0" VerticalAlignment="Center" Opacity="0.7" />
                            <TextBlock x:Name="WorkMiniQuotaTxt" Text="5h --%"
                                       FontFamily="Segoe UI" FontSize="9.5" FontWeight="Medium" Foreground="#94A3B8"
                                       Typography.NumeralAlignment="Tabular" VerticalAlignment="Center" />
                        </StackPanel>
                    </Grid>

                    <!-- Bottom 2px 15-Second Settlement Countdown Bar -->
                    <Border x:Name="WorkCountdownTrack" Grid.Row="1" Height="2" Margin="0,2,0,-1" CornerRadius="1" Background="#2010B981" Visibility="Collapsed">
                        <Border x:Name="WorkCountdownBar" Height="2" CornerRadius="1" HorizontalAlignment="Left" Width="280">
                            <Border.Background>
                                <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
                                    <GradientStop Color="#3B82F6" Offset="0" />
                                    <GradientStop Color="#10B981" Offset="0.6" />
                                    <GradientStop Color="#34D399" Offset="1" />
                                </LinearGradientBrush>
                            </Border.Background>
                        </Border>
                    </Border>
                </Grid>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

# Bind UI elements
$mainPill           = $window.FindName("MainPill")
$mainPillScale      = $window.FindName("MainPillScale")
$pillShadow         = $window.FindName("PillShadow")
$ultraBgLayer       = $window.FindName("UltraBgLayer")
$ultraParticleCanvas = $window.FindName("UltraParticleCanvas")
$mainPillTopRim     = $window.FindName("MainPillTopRim")
$tipCardTopRim      = $window.FindName("TipCardTopRim")
$settleCardTopRim   = $window.FindName("SettleCardTopRim")
$workEcgBaseLine    = $window.FindName("WorkEcgBaseLine")
$workEcgModeToast   = $window.FindName("WorkEcgModeToast")
$workEcgModeToastTxt = $window.FindName("WorkEcgModeToastTxt")
$defaultPillContent = $window.FindName("DefaultPillContent")
$defaultPillY       = $window.FindName("DefaultPillY")
$workPillContent    = $window.FindName("WorkPillContent")
$workPillY          = $window.FindName("WorkPillY")
$workHalo           = $window.FindName("WorkHalo")
$workHaloScale      = $window.FindName("WorkHaloScale")
$workDot            = $window.FindName("WorkDot")
$workCheckTxt       = $window.FindName("WorkCheckTxt")
$workCheckScale     = $window.FindName("WorkCheckScale")
$workPhaseLbl       = $window.FindName("WorkPhaseLbl")
$workTimerTxt       = $window.FindName("WorkTimerTxt")
$workEcgFrame       = $window.FindName("WorkEcgFrame")
$workEcgArea        = $window.FindName("WorkEcgArea")
$workEcgLine        = $window.FindName("WorkEcgLine")
$workEcgHeadGlow    = $window.FindName("WorkEcgHeadGlow")
$workEcgHead        = $window.FindName("WorkEcgHead")
$workDiv2           = $window.FindName("WorkDiv2")
$workTokensTxt      = $window.FindName("WorkTokensTxt")
$workDotSep         = $window.FindName("WorkDotSep")
$workCostTxt        = $window.FindName("WorkCostTxt")
$workMiniQuotaTxt   = $window.FindName("WorkMiniQuotaTxt")
$workCountdownTrack = $window.FindName("WorkCountdownTrack")
$workCountdownBar   = $window.FindName("WorkCountdownBar")
$settlePopup        = $window.FindName("SettlePopup")
$settleCard         = $window.FindName("SettleCard")
$settleCardScale    = $window.FindName("SettleCardScale")
$settleCardY        = $window.FindName("SettleCardY")
$settleTitleTxt     = $window.FindName("SettleTitleTxt")
$settleMetaBadge    = $window.FindName("SettleMetaBadge")
$settleMetaTxt      = $window.FindName("SettleMetaTxt")
$settleEcgBox       = $window.FindName("SettleEcgBox")
$settleEcgArea      = $window.FindName("SettleEcgArea")
$settleEcgLine      = $window.FindName("SettleEcgLine")
$settlePeakTxt      = $window.FindName("SettlePeakTxt")
$settleCell1        = $window.FindName("SettleCell1")
$settleCell2        = $window.FindName("SettleCell2")
$settleCell3        = $window.FindName("SettleCell3")
$settleCell4        = $window.FindName("SettleCell4")
$settleTokLbl       = $window.FindName("SettleTokLbl")
$settleTokVal       = $window.FindName("SettleTokVal")
$settleCostLbl      = $window.FindName("SettleCostLbl")
$settleCostVal      = $window.FindName("SettleCostVal")
$settleCacheLbl     = $window.FindName("SettleCacheLbl")
$settleCacheVal     = $window.FindName("SettleCacheVal")
$settleSpeedLbl     = $window.FindName("SettleSpeedLbl")
$settleSpeedVal     = $window.FindName("SettleSpeedVal")
$settleFooterTxt    = $window.FindName("SettleFooterTxt")
$pillDivider        = $window.FindName("PillDivider")
$tokenClickArea = $window.FindName("TokenClickArea")
$statusHalo     = $window.FindName("StatusHalo")
$statusHaloScale = $window.FindName("StatusHaloScale")
$statusDot      = $window.FindName("StatusDot")
$totalLabelTxt  = $window.FindName("TotalLabelTxt")
$totalNumTxt    = $window.FindName("TotalNumTxt")
$totalUnitTxt   = $window.FindName("TotalUnitTxt")
$deltaBadge     = $window.FindName("DeltaBadge")
$deltaScale     = $window.FindName("DeltaScale")
$deltaTxt       = $window.FindName("DeltaTxt")
$deltaTranslate = $window.FindName("DeltaTranslate")
$pool1Label     = $window.FindName("Pool1Label")
$pool1Track     = $window.FindName("Pool1Track")
$pool1Bar       = $window.FindName("Pool1Bar")
$pool1PaceTick  = $window.FindName("Pool1PaceTick")
$pool1Pct       = $window.FindName("Pool1Pct")
$pool1Reset     = $window.FindName("Pool1Reset")
$pool2Row       = $window.FindName("Pool2Row")
$pool2Label     = $window.FindName("Pool2Label")
$pool2Track     = $window.FindName("Pool2Track")
$pool2Bar       = $window.FindName("Pool2Bar")
$pool2PaceTick  = $window.FindName("Pool2PaceTick")
$pool2Pct       = $window.FindName("Pool2Pct")
$pool2Reset     = $window.FindName("Pool2Reset")
$ctxMenu        = $window.FindName("CtxMenu")
$menuRefresh    = $window.FindName("MenuRefresh")
$menuTokenView  = $window.FindName("MenuTokenView")
$viewMenuMap    = @{
    "total"     = $window.FindName("ViewTotal")
    "today"     = $window.FindName("ViewToday")
    "costToday" = $window.FindName("ViewCostToday")
    "costTotal" = $window.FindName("ViewCostTotal")
    "session"   = $window.FindName("ViewSession")
}
$menuLang       = $window.FindName("MenuLang")
$langMenuMap    = @{
    "zh-CN" = $window.FindName("LangZhCN")
    "zh-TW" = $window.FindName("LangZhTW")
    "en-US" = $window.FindName("LangEnUS")
    "en-EU" = $window.FindName("LangEnEU")
    "ja-JP" = $window.FindName("LangJaJP")
    "ko-KR" = $window.FindName("LangKoKR")
}
$menuTheme      = $window.FindName("MenuTheme")
$themeMenuMap   = @{
    "auto"  = $window.FindName("ThemeAuto")
    "light" = $window.FindName("ThemeLight")
    "dark"  = $window.FindName("ThemeDark")
}
$menuWorkMode      = $window.FindName("MenuWorkMode")
$menuWorkTheme     = $window.FindName("MenuWorkTheme")
$workThemeMenuMap  = @{
    "heat"   = $window.FindName("WtHeat")
    "warp"   = $window.FindName("WtWarp")
    "ultra"  = $window.FindName("WtUltra")
    "aurora" = $window.FindName("WtAurora")
    "glass"  = $window.FindName("WtGlass")
    "matrix" = $window.FindName("WtMatrix")
    "solar"  = $window.FindName("WtSolar")
    "ocean"  = $window.FindName("WtOcean")
}
$menuQuotaPressure = $window.FindName("MenuQuotaPressure")
$menuNotify        = $window.FindName("MenuNotify")
$menuStartup    = $window.FindName("MenuStartup")
$menuResetPos   = $window.FindName("MenuResetPos")
$menuExit       = $window.FindName("MenuExit")

# Interactive Hover Popover elements
$hoverPopup     = $window.FindName("HoverPopup")
$tipCard        = $window.FindName("TipCard")
$tipCardScale   = $window.FindName("TipCardScale")
$tipCardTranslate = $window.FindName("TipCardTranslate")
$tipTitle       = $window.FindName("TipTitle")
$tipModelBadge  = $window.FindName("TipModelBadge")
$tipModelTxt    = $window.FindName("TipModelTxt")
$tipDiv1        = $window.FindName("TipDiv1")
$tipDiv2        = $window.FindName("TipDiv2")
$tipG1Name      = $window.FindName("TipG1Name")
$tipG1Row1      = $window.FindName("TipG1Row1")
$tipG1L1        = $window.FindName("TipG1L1")
$tipG1T1        = $window.FindName("TipG1T1")
$tipG1B1        = $window.FindName("TipG1B1")
$tipG1P1        = $window.FindName("TipG1P1")
$tipG1V1        = $window.FindName("TipG1V1")
$tipG1Row2      = $window.FindName("TipG1Row2")
$tipG1L2        = $window.FindName("TipG1L2")
$tipG1T2        = $window.FindName("TipG1T2")
$tipG1B2        = $window.FindName("TipG1B2")
$tipG1P2        = $window.FindName("TipG1P2")
$tipG1V2        = $window.FindName("TipG1V2")
$tipG2Panel     = $window.FindName("TipG2Panel")
$tipG2Name      = $window.FindName("TipG2Name")
$tipG2Row1      = $window.FindName("TipG2Row1")
$tipG2L1        = $window.FindName("TipG2L1")
$tipG2T1        = $window.FindName("TipG2T1")
$tipG2B1        = $window.FindName("TipG2B1")
$tipG2P1        = $window.FindName("TipG2P1")
$tipG2V1        = $window.FindName("TipG2V1")
$tipG2Row2      = $window.FindName("TipG2Row2")
$tipG2L2        = $window.FindName("TipG2L2")
$tipG2T2        = $window.FindName("TipG2T2")
$tipG2B2        = $window.FindName("TipG2B2")
$tipG2P2        = $window.FindName("TipG2P2")
$tipG2V2        = $window.FindName("TipG2V2")
$donutTrack       = $window.FindName("DonutTrack")
$donutArcCache    = $window.FindName("DonutArcCache")
$donutArcInput    = $window.FindName("DonutArcInput")
$donutArcOutput   = $window.FindName("DonutArcOutput")
$donutScaleCache  = $window.FindName("DonutScaleCache")
$donutScaleInput  = $window.FindName("DonutScaleInput")
$donutScaleOutput = $window.FindName("DonutScaleOutput")
$donutCenterVal = $window.FindName("DonutCenterVal")
$donutCenterLbl = $window.FindName("DonutCenterLbl")
$legBgCache     = $window.FindName("LegBgCache")
$legCacheLbl    = $window.FindName("LegCacheLbl")
$legCacheVal    = $window.FindName("LegCacheVal")
$legCachePct    = $window.FindName("LegCachePct")
$legBgInput     = $window.FindName("LegBgInput")
$legInputLbl    = $window.FindName("LegInputLbl")
$legInputVal    = $window.FindName("LegInputVal")
$legInputPct    = $window.FindName("LegInputPct")
$legBgOutput    = $window.FindName("LegBgOutput")
$legOutputLbl   = $window.FindName("LegOutputLbl")
$legOutputVal   = $window.FindName("LegOutputVal")
$legOutputPct   = $window.FindName("LegOutputPct")
$tipSessionStrip = $window.FindName("TipSessionStrip")
$tipSessionLbl  = $window.FindName("TipSessionLbl")
$tipSessionVal  = $window.FindName("TipSessionVal")
$tipSparkLbl    = $window.FindName("TipSparkLbl")
$tipTodayTxt    = $window.FindName("TipTodayTxt")
$sparkCallout   = $window.FindName("SparkCallout")
$sparkCalloutY  = $window.FindName("SparkCalloutY")
$sparkCalloutTxt = $window.FindName("SparkCalloutTxt")
$tipCostDiv     = $window.FindName("TipCostDiv")
$tipTotalCostTxt = $window.FindName("TipTotalCostTxt")
$tipSavedCostTxt = $window.FindName("TipSavedCostTxt")
$sparkBars      = @(0..6 | ForEach-Object { $window.FindName("SparkBar$_") })
$sparkHits      = @(0..6 | ForEach-Object { $window.FindName("SparkHit$_") })
$tipFooter      = $window.FindName("TipFooter")

$brushConverter = New-Object System.Windows.Media.BrushConverter
function New-Brush([string]$hex) { return $brushConverter.ConvertFromString($hex) }

function New-GradientBarBrush([string]$c1, [string]$c2) {
    $lgb = New-Object System.Windows.Media.LinearGradientBrush
    $lgb.StartPoint = New-Object System.Windows.Point(0, 0.5)
    $lgb.EndPoint   = New-Object System.Windows.Point(1, 0.5)
    $lgb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($c1), 0.0)))
    $lgb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($c2), 1.0)))
    return $lgb
}

function Get-BarGradient([double]$pct) {
    if ($pct -ge 50) { return New-GradientBarBrush "#059669" "#34D399" }
    if ($pct -ge 20) { return New-GradientBarBrush "#D97706" "#FBBF24" }
    return New-GradientBarBrush "#DC2626" "#F87171"
}

function Get-StatusDotBrush([double]$pct) {
    if ($pct -ge 50) { return New-Brush "#10B981" }
    if ($pct -ge 20) { return New-Brush "#F59E0B" }
    return New-Brush "#EF4444"
}

function Get-SystemTheme {
    try {
        $v = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop).AppsUseLightTheme
        if ([int]$v -eq 0) { return "dark" }
    } catch {}
    return "light"
}

function Get-ResolvedTheme {
    if ($cfg.theme -eq "auto") { return (Get-SystemTheme) }
    return $cfg.theme
}

function Get-PctTextBrush([double]$pct) {
    if ((Get-ResolvedTheme) -eq "dark") {
        if ($pct -ge 50) { return New-Brush "#F4F4F5" }
        if ($pct -ge 20) { return New-Brush "#FBBF24" }
        return New-Brush "#F87171"
    }
    if ($pct -ge 50) { return New-Brush "#0F172A" }
    if ($pct -ge 20) { return New-Brush "#B45309" }
    return New-Brush "#DC2626"
}

function Animate-BarWidth([System.Windows.Controls.Border]$bar, [double]$targetWidth) {
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.To = $targetWidth
    $anim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(240))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $anim.EasingFunction = $ease
    $bar.BeginAnimation([System.Windows.FrameworkElement]::WidthProperty, $anim)
}

function Set-PaceTick([System.Windows.Controls.Border]$tick, [double]$trackWidth, $item) {
    if ($null -eq $tick) { return }
    if ($null -eq $item -or $null -eq $item.timeRemainPct) {
        $tick.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }
    $tp = [double]$item.timeRemainPct
    if ($tp -le 0.5 -or $tp -ge 99.5) {
        $tick.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }
    $x = [Math]::Max(0.0, [Math]::Min($trackWidth - 1.5, ($trackWidth * $tp / 100.0) - 0.75))
    [System.Windows.Controls.Canvas]::SetLeft($tick, [Math]::Round($x, 1))
    $isAheadOfBurn = ($null -ne $item.pct -and ([double]$item.pct -lt ($tp - 2.0)))
    $isDarkNow = ((Get-ResolvedTheme) -eq "dark")
    if ($isAheadOfBurn) {
        $tick.Background = if ($isDarkNow) { New-Brush "#F59E0B" } else { New-Brush "#D97706" }
    } else {
        $tick.Background = if ($isDarkNow) { New-Brush "#A8E4E4E7" } else { New-Brush "#8C334155" }
    }
    $tick.Visibility = [System.Windows.Visibility]::Visible
}

$script:pulseState = ""
function Set-PulseMode([string]$mode, [string]$colorHex) {
    $dotBrush = New-Brush $colorHex
    $statusDot.Fill = $dotBrush
    $statusHalo.Fill = $dotBrush

    $key = "$mode|$colorHex"
    if ($script:pulseState -eq $key) { return }
    $script:pulseState = $key

    if ($mode -eq "idle") {
        $statusHalo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $statusHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
        $statusHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
        $statusHalo.Opacity = 0
        $statusHaloScale.ScaleX = 0.5
        $statusHaloScale.ScaleY = 0.5
        return
    }

    $durMs = if ($mode -eq "fetching") { 1050 } elseif ($mode -eq "active") { 1450 } else { 2100 }
    $startOp = if ($mode -eq "low") { 0.45 } else { 0.58 }
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

    $sx = New-Object System.Windows.Media.Animation.DoubleAnimation(0.5, 1.55, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($durMs)))
    $sx.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $sx.EasingFunction = $ease
    $sy = $sx.Clone()

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation($startOp, 0.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($durMs)))
    $op.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $op.EasingFunction = $ease

    $statusHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sx)
    $statusHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sy)
    $statusHalo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
}

function Format-Tokens([double]$n) {
    if ($n -le 0) { return "0" }
    $style = (Get-L).tokStyle
    if ($style -eq "cjk") {
        if ($n -ge 1e8) { return "{0:F2}亿" -f ($n / 1e8) }
        if ($n -ge 1e4) { return "{0:F2}万" -f ($n / 1e4) }
        return "$([Math]::Round($n, 0))"
    } elseif ($style -eq "cjk-tw") {
        if ($n -ge 1e8) { return "{0:F2}億" -f ($n / 1e8) }
        if ($n -ge 1e4) { return "{0:F2}萬" -f ($n / 1e4) }
        return "$([Math]::Round($n, 0))"
    } elseif ($style -eq "cjk-ja") {
        if ($n -ge 1e8) { return "{0:F2}億" -f ($n / 1e8) }
        if ($n -ge 1e4) { return "{0:F2}万" -f ($n / 1e4) }
        return "$([Math]::Round($n, 0))"
    } else {
        if ($n -ge 1e9) { return "{0:F2}B" -f ($n / 1e9) }
        if ($n -ge 1e6) { return "{0:F2}M" -f ($n / 1e6) }
        if ($n -ge 1e3) { return "{0:F1}K" -f ($n / 1e3) }
        return "$([Math]::Round($n, 0))"
    }
}

function Get-EffectiveRate {
    if ($cfg.exchangeRate -gt 0) { return [double]$cfg.exchangeRate }
    return [double](Get-L).rate
}

function Format-Currency([double]$usd) {
    $l = Get-L
    $val = $usd * (Get-EffectiveRate)
    if ($val -le 0) {
        return if ($l.dec -eq 0) { "$($l.currSym)0" } else { "$($l.currSym)0.00" }
    }
    if ($l.dec -eq 0) {
        return "$($l.currSym){0:N0}" -f [Math]::Round($val, 0)
    }
    if ($val -ge 1000) { return "$($l.currSym){0:N0}" -f [Math]::Round($val, 0) }
    if ($val -ge 100)  { return "$($l.currSym){0:F1}" -f $val }
    return "$($l.currSym){0:F2}" -f $val
}

$script:prevTotalTokens  = $null
$script:prevTotalCostUsd = $null
function Show-TokenDelta([double]$deltaTokens, [double]$deltaCostUsd = 0.0) {
    $text = ""
    if ($cfg.tokenView -in @("costToday", "costTotal")) {
        $l = Get-L
        $localDelta = $deltaCostUsd * (Get-EffectiveRate)
        if ($l.dec -eq 0) {
            $r = [Math]::Round($localDelta, 0)
            if ($r -ge 1) { $text = "+$($l.currSym){0:N0}" -f $r }
        } else {
            $r = [Math]::Round($localDelta, 2)
            if ($r -ge 0.01) { $text = "+$($l.currSym){0:F2}" -f $r }
        }
    } else {
        if ($deltaTokens -ge 500) { $text = "+$(Format-Tokens $deltaTokens)" }
    }
    if (-not $text) { return }
    $deltaTxt.Text = $text

    $opAnim = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $opAnim.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.0, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(0)))))
    $opAnim.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.96, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(160)))))
    $opAnim.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.96, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(1350)))))
    $opAnim.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.0, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(1950)))))

    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $yAnim = New-Object System.Windows.Media.Animation.DoubleAnimation(2.0, -7.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(1950)))
    $yAnim.EasingFunction = $ease
    $scAnim = New-Object System.Windows.Media.Animation.DoubleAnimation(0.9, 1.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(180)))
    $scAnim.EasingFunction = $ease

    $deltaBadge.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $opAnim)
    $deltaTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $yAnim)
    $deltaScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $scAnim)
    $deltaScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $scAnim.Clone())
}

function Render-TokenDisplay($d, [switch]$Animate) {
    if ($null -eq $d) { return }
    $l = Get-L
    $lbl = $l.lblTotal
    $raw = "--"
    if ($cfg.tokenView -eq "today") {
        $lbl = $l.lblToday
        $v = if ($null -ne $d.todayTokens) { [double]$d.todayTokens } else { 0.0 }
        $raw = Format-Tokens $v
    } elseif ($cfg.tokenView -eq "costToday") {
        $lbl = $l.lblToday
        $u = if ($null -ne $d.todayCostUsd) { [double]$d.todayCostUsd } elseif ($null -ne $d.todayCostCny) { [double]$d.todayCostCny / 7.25 } else { 0.0 }
        $raw = Format-Currency $u
    } elseif ($cfg.tokenView -eq "costTotal") {
        $lbl = $l.lblTotal
        $u = if ($null -ne $d.totalCostUsd) { [double]$d.totalCostUsd } elseif ($null -ne $d.totalCostCny) { [double]$d.totalCostCny / 7.25 } else { 0.0 }
        $raw = Format-Currency $u
    } elseif ($cfg.tokenView -eq "session") {
        $lbl = $l.lblSession
        $v = if ($null -ne $d.sessionTokens) { [double]$d.sessionTokens } else { 0.0 }
        $raw = Format-Tokens $v
    } else {
        $lbl = $l.lblTotal
        $v = if ($null -ne $d.totalTokens) { [double]$d.totalTokens } else { 0.0 }
        $raw = if ($v -gt 0) { Format-Tokens $v } else { "--" }
    }
    $totalLabelTxt.Text = $lbl
    if ($raw -match '^((?:NT\$|[¥￥$€₩])?[0-9.,]+)(.*)$') {
        $totalNumTxt.Text  = $Matches[1]
        $totalUnitTxt.Text = $Matches[2]
    } else {
        $totalNumTxt.Text  = $raw
        $totalUnitTxt.Text = ""
    }
    if ($Animate) {
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.35, 1.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(140)))
        $totalNumTxt.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        $totalLabelTxt.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
    }
}

$script:sparkDaysData = @()
$script:defaultTodayDisplay = ""
function Update-Sparkline($days, [string]$todayText, [string]$todayCostText = "") {
    $l = Get-L
    $isDark = ((Get-ResolvedTheme) -eq "dark")
    $costPart = if ($todayCostText) { " · $todayCostText" } else { "" }
    $script:defaultTodayDisplay = if ($todayText) { "$($l.lblToday) $todayText$costPart" } else { "$($l.lblToday) 0$costPart" }
    $tipTodayTxt.Text = $script:defaultTodayDisplay
    $arr = @($days)
    $script:sparkDaysData = $arr
    if ($arr.Count -eq 0) {
        foreach ($b in $sparkBars) {
            $b.Height = 3
            $b.Background = if ($isDark) { New-Brush "#3F3F46" } else { New-Brush "#CBD5E1" }
        }
        return
    }
    $maxVal = 0.0
    foreach ($it in $arr) {
        $v = if ($null -ne $it.tokens) { [double]$it.tokens } else { 0.0 }
        if ($v -gt $maxVal) { $maxVal = $v }
    }
    for ($i = 0; $i -lt 7; $i++) {
        $bar = $sparkBars[$i]
        $it = if ($i -lt $arr.Count) { $arr[$i] } else { $null }
        $v = if ($null -ne $it -and $null -ne $it.tokens) { [double]$it.tokens } else { 0.0 }
        $h = if ($maxVal -gt 0 -and $v -gt 0) { [Math]::Max(3.5, [Math]::Round(16.0 * ($v / $maxVal), 1)) } else { 2.5 }
        $bar.Height = $h
        $isToday = ($null -ne $it -and $it.isToday)
        if ($isToday) {
            $bar.Background = if ($v -gt 0) { New-Brush "#10B981" } elseif ($isDark) { New-Brush "#3F3F46" } else { New-Brush "#CBD5E1" }
            $bar.Opacity = 1.0
        } elseif ($v -gt 0) {
            $bar.Background = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#6EE7B7" }
            $bar.Opacity = 0.72
        } else {
            $bar.Background = if ($isDark) { New-Brush "#2E2E36" } else { New-Brush "#E2E8F0" }
            $bar.Opacity = 1.0
        }
    }
}

# Per-bar floating callout bubble + lift on 7-day sparkline
for ($si = 0; $si -lt 7; $si++) {
    $hit = $sparkHits[$si]
    $hit.Tag = $si
    $hit.Add_MouseEnter({
        param($sender, $e)
        $idx = [int]$sender.Tag
        if ($idx -lt $script:sparkDaysData.Count) {
            $item = $script:sparkDaysData[$idx]
            $v = if ($null -ne $item.tokens) { [double]$item.tokens } else { 0.0 }
            $u = if ($null -ne $item.costUsd) { [double]$item.costUsd } elseif ($null -ne $item.costCny) { [double]$item.costCny / 7.25 } else { 0.0 }
            $sparkCalloutTxt.Text = if ($v -gt 0) { "$($item.date) · $(Format-Tokens $v) · $(Format-Currency $u)" } else { "$($item.date) · 0" }
            $sparkBars[$idx].Opacity = 1.0
            $sparkBars[$idx].Background = New-Brush "#3B82F6"
            $sparkBars[$idx].Height = [Math]::Min(18.0, $sparkBars[$idx].Height + 2.0)

            $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(110))
            $ease = New-Object System.Windows.Media.Animation.CubicEase
            $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
            $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.98, $dur)
            $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $dur)
            $ty.EasingFunction = $ease
            $sparkCallout.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
            $sparkCalloutY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
        }
    })
    $hit.Add_MouseLeave({
        param($sender, $e)
        $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(120))
        $sparkCallout.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $dur)))
        $sparkCalloutY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(3.0, $dur)))
        if ($null -ne $script:lastData) {
            $todayVal = if ($null -ne $script:lastData.todayTokens) { [double]$script:lastData.todayTokens } else { 0.0 }
            $todayUsd = if ($null -ne $script:lastData.todayCostUsd) { [double]$script:lastData.todayCostUsd } elseif ($null -ne $script:lastData.todayCostCny) { [double]$script:lastData.todayCostCny / 7.25 } else { 0.0 }
            Update-Sparkline $script:lastData.dailySparkline (Format-Tokens $todayVal) (Format-Currency $todayUsd)
        }
    })
}

# Bidirectional Donut <-> Legend hover linking with silky radial scale + thickness + opacity animations
$script:donutDefaultVal = "--"
function Animate-DonutArc($arc, $scaleTf, [double]$toThick, [double]$toScale, [double]$toOpacity, [int]$ms = 180) {
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($ms))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

    $aThick = New-Object System.Windows.Media.Animation.DoubleAnimation($toThick, $dur)
    $aThick.EasingFunction = $ease
    $aOp = New-Object System.Windows.Media.Animation.DoubleAnimation($toOpacity, $dur)
    $aOp.EasingFunction = $ease
    $aSc = New-Object System.Windows.Media.Animation.DoubleAnimation($toScale, $dur)
    $aSc.EasingFunction = $ease

    $arc.BeginAnimation([System.Windows.Shapes.Shape]::StrokeThicknessProperty, $aThick)
    $arc.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $aOp)
    $scaleTf.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $aSc)
    $scaleTf.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $aSc.Clone())
}

function Set-DonutHover([string]$which) {
    $l = Get-L
    $isDark = ((Get-ResolvedTheme) -eq "dark")
    $rowHover = if ($isDark) { New-Brush "#26262E" } else { New-Brush "#EFF3F8" }
    $transparent = [System.Windows.Media.Brushes]::Transparent
    $defaultValFg = if ($isDark) { New-Brush "#F4F4F5" } else { New-Brush "#0F172A" }
    $defaultLblFg = New-Brush "#94A3B8"

    $legBgCache.Background  = $transparent
    $legBgInput.Background  = $transparent
    $legBgOutput.Background = $transparent

    if (-not $which -or $null -eq $script:lastData) {
        Animate-DonutArc $donutArcCache  $donutScaleCache  7.5 1.0 1.0 200
        Animate-DonutArc $donutArcInput  $donutScaleInput  7.5 1.0 1.0 200
        Animate-DonutArc $donutArcOutput $donutScaleOutput 7.5 1.0 1.0 200
        $donutCenterVal.Text = $script:donutDefaultVal
        $donutCenterVal.Foreground = $defaultValFg
        $donutCenterLbl.Text = $l.donutLbl
        $donutCenterLbl.Foreground = $defaultLblFg
        return
    }

    $d = $script:lastData
    if ($which -eq "cache") {
        Animate-DonutArc $donutArcCache  $donutScaleCache  9.5 1.07 1.00 180
        Animate-DonutArc $donutArcInput  $donutScaleInput  6.5 0.96 0.28 180
        Animate-DonutArc $donutArcOutput $donutScaleOutput 6.5 0.96 0.28 180
        $legBgCache.Background = $rowHover
        $savedU = if ($null -ne $d.cacheSavedUsd) { [double]$d.cacheSavedUsd } elseif ($null -ne $d.cacheSavedCny) { [double]$d.cacheSavedCny / 7.25 } else { 0.0 }
        $donutCenterVal.Text = Format-Currency $savedU
        $donutCenterVal.Foreground = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#059669" }
        $donutCenterLbl.Text = ($l.fmtSaved -replace '\s*\{0\}', '').Trim()
        $donutCenterLbl.Foreground = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#059669" }
    } elseif ($which -eq "input") {
        Animate-DonutArc $donutArcCache  $donutScaleCache  6.5 0.96 0.28 180
        Animate-DonutArc $donutArcInput  $donutScaleInput  9.5 1.07 1.00 180
        Animate-DonutArc $donutArcOutput $donutScaleOutput 6.5 0.96 0.28 180
        $legBgInput.Background = $rowHover
        $inpU = if ($null -ne $d.inputCostUsd) { [double]$d.inputCostUsd } else { 0.0 }
        $donutCenterVal.Text = Format-Currency $inpU
        $donutCenterVal.Foreground = if ($isDark) { New-Brush "#60A5FA" } else { New-Brush "#2563EB" }
        $donutCenterLbl.Text = $l.legInput
        $donutCenterLbl.Foreground = if ($isDark) { New-Brush "#60A5FA" } else { New-Brush "#2563EB" }
    } elseif ($which -eq "output") {
        Animate-DonutArc $donutArcCache  $donutScaleCache  6.5 0.96 0.28 180
        Animate-DonutArc $donutArcInput  $donutScaleInput  6.5 0.96 0.28 180
        Animate-DonutArc $donutArcOutput $donutScaleOutput 9.5 1.07 1.00 180
        $legBgOutput.Background = $rowHover
        $outU = if ($null -ne $d.outputCostUsd) { [double]$d.outputCostUsd } else { 0.0 }
        $donutCenterVal.Text = Format-Currency $outU
        $donutCenterVal.Foreground = if ($isDark) { New-Brush "#A78BFA" } else { New-Brush "#7C3AED" }
        $donutCenterLbl.Text = $l.legOutput
        $donutCenterLbl.Foreground = if ($isDark) { New-Brush "#A78BFA" } else { New-Brush "#7C3AED" }
    }
    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.45, 1.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(140)))
    $donutCenterVal.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
}

foreach ($pair in @(
    @{ el = $legBgCache;     k = "cache"  },
    @{ el = $donutArcCache;  k = "cache"  },
    @{ el = $legBgInput;     k = "input"  },
    @{ el = $donutArcInput;  k = "input"  },
    @{ el = $legBgOutput;    k = "output" },
    @{ el = $donutArcOutput; k = "output" }
)) {
    $pair.el.Tag = $pair.k
    $pair.el.Add_MouseEnter({ param($s, $e); Set-DonutHover ([string]$s.Tag) })
    $pair.el.Add_MouseLeave({ param($s, $e); Set-DonutHover "" })
}

# Quota bar row hover -> exact local reset clock + pace delta
$script:tipBarMeta = @{}
$tipRowEntries = @(
    @{ key = "g1_5h"; row = $tipG1Row1; val = $tipG1V1; isWk = $false },
    @{ key = "g1_wk"; row = $tipG1Row2; val = $tipG1V2; isWk = $true  },
    @{ key = "g2_5h"; row = $tipG2Row1; val = $tipG2V1; isWk = $false },
    @{ key = "g2_wk"; row = $tipG2Row2; val = $tipG2V2; isWk = $true  }
)
foreach ($entry in $tipRowEntries) {
    $entry.row.Tag = $entry.key
    $entry.row.Add_MouseEnter({
        param($s, $e)
        $k = [string]$s.Tag
        $meta = $script:tipBarMeta[$k]
        if ($null -eq $meta -or $null -eq $meta.item) { return }
        $isDark = ((Get-ResolvedTheme) -eq "dark")
        $s.Background = if ($isDark) { New-Brush "#26262E" } else { New-Brush "#EFF3F8" }
        $it = $meta.item
        $clockStr = ""
        if ($it.resetTime) {
            try {
                $dt = [DateTime]::Parse([string]$it.resetTime).ToLocalTime()
                if ($dt.Year -gt 2000) {
                    $clockStr = if ($meta.isWk) { $dt.ToString("MM-dd HH:mm") } else { $dt.ToString("HH:mm") }
                }
            } catch {}
        }
        $paceStr = ""
        $isBehind = $false
        if ($null -ne $it.pct -and $null -ne $it.timeRemainPct) {
            $tp = [double]$it.timeRemainPct
            if ($tp -gt 0.5 -and $tp -lt 99.5) {
                $diff = [int][Math]::Round([double]$it.pct - $tp)
                $paceStr = if ($diff -ge 0) { "+$diff%" } else { "$diff%" }
                $isBehind = ($diff -lt -2)
            }
        }
        if ($clockStr -and $paceStr) {
            $meta.val.Text = "$clockStr · $paceStr"
        } elseif ($clockStr) {
            $meta.val.Text = $clockStr
        } elseif ($paceStr) {
            $meta.val.Text = $paceStr
        }
        if ($isBehind) {
            $meta.val.Foreground = if ($isDark) { New-Brush "#FBBF24" } else { New-Brush "#D97706" }
        } elseif ($paceStr) {
            $meta.val.Foreground = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#059669" }
        }
    })
    $entry.row.Add_MouseLeave({
        param($s, $e)
        $k = [string]$s.Tag
        $s.Background = [System.Windows.Media.Brushes]::Transparent
        $meta = $script:tipBarMeta[$k]
        if ($null -ne $meta) {
            $meta.val.Text = $meta.defaultText
            $meta.val.Foreground = if ((Get-ResolvedTheme) -eq "dark") { New-Brush "#F4F4F5" } else { New-Brush "#0F172A" }
        }
    })
}

# Interactive HoverPopup open/close timers + BackEase spring overshoot & anticipation pull-back
$script:hoverClosing = $false

function Close-HoverPopupAnimated {
    if (-not $hoverPopup.IsOpen -or $script:hoverClosing) { return }
    $script:hoverClosing = $true
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(175))
    $backIn = New-Object System.Windows.Media.Animation.BackEase
    $backIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $backIn.Amplitude = 0.38
    $cubicIn = New-Object System.Windows.Media.Animation.CubicEase
    $cubicIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(165)))
    $op.EasingFunction = $cubicIn
    $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-7.0, $dur)
    $ty.EasingFunction = $backIn
    $sc = New-Object System.Windows.Media.Animation.DoubleAnimation(0.94, $dur)
    $sc.EasingFunction = $backIn

    $op.Add_Completed({
        if ($script:hoverClosing) {
            $hoverPopup.IsOpen = $false
            $script:hoverClosing = $false
        }
    })
    $tipCard.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
    $tipCardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    $tipCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sc)
    $tipCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sc.Clone())
}

function Play-HoverOpenBounce {
    $script:hoverClosing = $false
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(220))
    $backOut = New-Object System.Windows.Media.Animation.BackEase
    $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut.Amplitude = 0.32
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(150)))
    $op.EasingFunction = $cubicOut
    $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-8.0, 0.0, $dur)
    $ty.EasingFunction = $backOut
    $sc = New-Object System.Windows.Media.Animation.DoubleAnimation(0.94, 1.0, $dur)
    $sc.EasingFunction = $backOut

    $tipCard.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
    $tipCardTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    $tipCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sc)
    $tipCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sc.Clone())
}

$script:popupOpenTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:popupOpenTimer.Interval = [TimeSpan]::FromMilliseconds(150)
$script:popupOpenTimer.Add_Tick({
    $script:popupOpenTimer.Stop()
    if ($mainPill.IsMouseOver -and -not $script:isDragging -and -not $script:menuOpen -and -not $settlePopup.IsOpen -and $window.Opacity -gt 0) {
        $script:hoverClosing = $false
        if ($hoverPopup.IsOpen) { Play-HoverOpenBounce } else { $hoverPopup.IsOpen = $true }
    }
})

$script:popupCloseTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:popupCloseTimer.Interval = [TimeSpan]::FromMilliseconds(190)
$script:popupCloseTimer.Add_Tick({
    $script:popupCloseTimer.Stop()
    if (-not $mainPill.IsMouseOver -and -not $tipCard.IsMouseOver) {
        Close-HoverPopupAnimated
    }
})

$hoverPopup.Add_Opened({ Play-HoverOpenBounce })

$tipCard.Add_MouseEnter({
    $script:popupCloseTimer.Stop()
    if ($script:hoverClosing) { Play-HoverOpenBounce }
})
$tipCard.Add_MouseLeave({ $script:popupCloseTimer.Start() })

# Start with Windows (Startup folder .lnk, zero admin rights needed)
function Get-StartupShortcutPath {
    $startupDir = [Environment]::GetFolderPath('Startup')
    return (Join-Path $startupDir "GravityHUD.lnk")
}

function Test-StartupEnabled {
    return (Test-Path (Get-StartupShortcutPath))
}

function Set-StartupEnabled([bool]$enable) {
    $lnkPath = Get-StartupShortcutPath
    try {
        if ($enable) {
            $vbsPath = Join-Path $scriptDir "start_overlay.vbs"
            $ws = New-Object -ComObject WScript.Shell
            $sc = $ws.CreateShortcut($lnkPath)
            $sc.TargetPath = "$env:SystemRoot\System32\wscript.exe"
            $sc.Arguments = "//B //NoLogo `"$vbsPath`""
            $sc.WorkingDirectory = $scriptDir
            $sc.Description = "GravityHUD Overlay for Google Antigravity"
            $sc.Save()
        } else {
            if (Test-Path $lnkPath) { Remove-Item -Path $lnkPath -Force -ErrorAction SilentlyContinue }
        }
    } catch {}
    $menuStartup.IsChecked = (Test-StartupEnabled)
}

# Lightweight Windows balloon notification for 5h quota low (<15%) or refilled (100%)
$script:lastFiveHourPct   = $null
$script:notifiedLowCycle  = ""
$script:notifiedFullCycle = ""
$script:notifyIcon        = $null
$script:notifyCleanupTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:notifyCleanupTimer.Interval = [TimeSpan]::FromSeconds(6)
$script:notifyCleanupTimer.Add_Tick({
    $script:notifyCleanupTimer.Stop()
    if ($null -ne $script:notifyIcon) {
        try { $script:notifyIcon.Visible = $false; $script:notifyIcon.Dispose() } catch {}
        $script:notifyIcon = $null
    }
})

function Show-QuotaNotification([string]$title, [string]$body, [string]$iconKind = "Info") {
    if (-not $cfg.notifications) { return }
    try {
        if ($null -ne $script:notifyIcon) {
            try { $script:notifyIcon.Visible = $false; $script:notifyIcon.Dispose() } catch {}
        }
        $ni = New-Object System.Windows.Forms.NotifyIcon
        $ni.Icon = [System.Drawing.SystemIcons]::Information
        $ni.BalloonTipTitle = $title
        $ni.BalloonTipText  = $body
        $ni.BalloonTipIcon  = if ($iconKind -eq "Warning") { [System.Windows.Forms.ToolTipIcon]::Warning } else { [System.Windows.Forms.ToolTipIcon]::Info }
        $ni.Visible = $true
        $ni.ShowBalloonTip(5000)
        $script:notifyIcon = $ni
        $script:notifyCleanupTimer.Stop()
        $script:notifyCleanupTimer.Start()
    } catch {}
}

function Check-QuotaAlerts($fh) {
    if ($null -eq $fh -or $null -eq $fh.pct) { return }
    $pct = [double]$fh.pct
    $cycleKey = if ($fh.resetTime) { [string]$fh.resetTime } else { "default" }
    $l = Get-L

    if ($pct -lt 15 -and $script:notifiedLowCycle -ne $cycleKey) {
        $script:notifiedLowCycle = $cycleKey
        $r = if ($fh.reset) { [string]$fh.reset } else { "--" }
        Show-QuotaNotification $l.alertLowTitle ([string]::Format($l.alertLowBody, [int]$pct, $r)) "Warning"
    } elseif ($null -ne $script:lastFiveHourPct -and $script:lastFiveHourPct -lt 95 -and $pct -ge 100 -and $script:notifiedFullCycle -ne $cycleKey) {
        $script:notifiedFullCycle = $cycleKey
        Show-QuotaNotification $l.alertFullTitle $l.alertFullBody "Info"
    }
    $script:lastFiveHourPct = $pct
    if ($script:workPhase -eq "idle") { Apply-QuotaPressure }
}

function Sync-ViewMenuChecks {
    foreach ($vk in $viewMenuMap.Keys) {
        $viewMenuMap[$vk].IsChecked = ($vk -eq $cfg.tokenView)
    }
}

function Apply-Language([string]$langCode) {
    if ($langCode -in $script:ValidLangs) { $cfg.lang = $langCode }
    $l = Get-L

    $menuRefresh.Header   = $l.mRefresh
    $menuTokenView.Header = $l.mView
    $viewMenuMap["total"].Header     = $l.mViewTotal
    $viewMenuMap["today"].Header     = $l.mViewToday
    $viewMenuMap["costToday"].Header = $l.mViewCostToday
    $viewMenuMap["costTotal"].Header = $l.mViewCostTotal
    $viewMenuMap["session"].Header   = $l.mViewSession
    Sync-ViewMenuChecks
    $menuLang.Header      = $l.mLang
    $menuTheme.Header     = $l.mTheme
    $themeMenuMap["auto"].Header  = $l.mThemeAuto
    $themeMenuMap["light"].Header = $l.mThemeLight
    $themeMenuMap["dark"].Header  = $l.mThemeDark
    $menuWorkMode.Header  = $l.mWorkMode
    $wtLabels = @{
        "zh-CN" = @{ m="工作模式外观"; heat="成本温度自适应"; warp="曲速引擎"; ultra="Ultra 紫光星尘"; aurora="北极极光"; glass="极简液态玻璃"; matrix="赛博示波器"; solar="熔岩超频"; ocean="深海声呐"; qp="默认面板 · 额度气压计" }
        "zh-TW" = @{ m="工作模式外觀"; heat="成本溫度自適應"; warp="曲速引擎"; ultra="Ultra 紫光星塵"; aurora="北極極光"; glass="極簡液態玻璃"; matrix="賽博示波器"; solar="熔岩超頻"; ocean="深海聲吶"; qp="預設面板 · 額度氣壓計" }
        "en-US" = @{ m="Run Mode Skin"; heat="Adaptive Heat (Auto)"; warp="Warp Velocity (Auto)"; ultra="Ultra Stardust"; aurora="Aurora Borealis"; glass="Liquid Glass"; matrix="Cyber Oscilloscope"; solar="Solar Flare"; ocean="Deep Ocean Pulse"; qp="Quota Pressure Glow" }
        "en-EU" = @{ m="Run Mode Skin"; heat="Adaptive Heat (Auto)"; warp="Warp Velocity (Auto)"; ultra="Ultra Stardust"; aurora="Aurora Borealis"; glass="Liquid Glass"; matrix="Cyber Oscilloscope"; solar="Solar Flare"; ocean="Deep Ocean Pulse"; qp="Quota Pressure Glow" }
        "ja-JP" = @{ m="実行モード外観"; heat="コスト温度連動"; warp="ワープ速度連動"; ultra="Ultra 紫光星塵"; aurora="オーロラ"; glass="リキッドグラス"; matrix="サイバーオシロ"; solar="ソーラーフレア"; ocean="深海ソナー"; qp="残量プレッシャー表示" }
        "ko-KR" = @{ m="실행 모드 스킨"; heat="비용 온도 연동"; warp="워프 속도 연동"; ultra="Ultra 바이올렛"; aurora="오로라"; glass="리퀴드 글래스"; matrix="사이버 오실로"; solar="솔라 플레어"; ocean="심해 소나"; qp="할당량 압력 글로우" }
    }
    $wt = if ($wtLabels.ContainsKey($cfg.lang)) { $wtLabels[$cfg.lang] } else { $wtLabels["en-US"] }
    $menuWorkTheme.Header = $wt.m
    foreach ($wk in @($workThemeMenuMap.Keys)) {
        $workThemeMenuMap[$wk].Header = $wt[$wk]
        $workThemeMenuMap[$wk].IsChecked = ($wk -eq $cfg.workTheme)
    }
    $menuQuotaPressure.Header = $wt.qp
    $menuQuotaPressure.IsChecked = [bool]$cfg.quotaPressure
    $menuNotify.Header    = $l.mNotify
    $menuStartup.Header   = $l.mStartup
    $menuResetPos.Header  = $l.mReset
    $menuExit.Header      = $l.mExit

    foreach ($k in $langMenuMap.Keys) {
        $langMenuMap[$k].IsChecked = ($k -eq $cfg.lang)
    }
    $menuWorkMode.IsChecked = [bool]$cfg.workMode
    $menuNotify.IsChecked   = [bool]$cfg.notifications
    $menuStartup.IsChecked = (Test-StartupEnabled)

    $tipTitle.Text       = $l.tipTitle
    $tipG1L2.Text        = $l.lblWeek
    $tipG2L2.Text        = $l.lblWeek
    $pool2Label.Text     = $l.lblWeek
    $donutCenterLbl.Text = $l.donutLbl
    $legCacheLbl.Text    = $l.legCache
    $legInputLbl.Text    = $l.legInput
    $legOutputLbl.Text   = $l.legOutput
    $tipSessionLbl.Text  = $l.sessLbl
    $tipSparkLbl.Text    = $l.sparkLbl
    $settleTitleTxt.Text = $l.settleTitle
    $settleTokLbl.Text   = $l.settleTokLbl
    $settleCostLbl.Text  = $l.settleCostLbl
    $settleCacheLbl.Text = $l.settleCacheLbl
    $settleSpeedLbl.Text = $l.settleSpeedLbl
}

$script:lastAppliedResolvedTheme = ""
function Apply-Theme([string]$themeName) {
    if ($themeName -in @("auto", "light", "dark")) { $cfg.theme = $themeName }
    foreach ($k in $themeMenuMap.Keys) {
        $themeMenuMap[$k].IsChecked = ($k -eq $cfg.theme)
    }
    $resolved = Get-ResolvedTheme
    $script:lastAppliedResolvedTheme = $resolved
    $isDark = ($resolved -eq "dark")
    if ($isDark) {
        $bg = New-Object System.Windows.Media.LinearGradientBrush
        $bg.StartPoint = New-Object System.Windows.Point(0, 0)
        $bg.EndPoint   = New-Object System.Windows.Point(0, 1)
        $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2202025"), 0)))
        $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2141418"), 1)))
        $mainPill.Background = $bg
        $mainPill.BorderBrush = New-Brush "#3F3F46"
        $pillShadow.Opacity = 0.28
        $pillDivider.Background = New-Brush "#32323A"
        $totalLabelTxt.Foreground = New-Brush "#A1A1AA"
        $totalNumTxt.Foreground   = New-Brush "#FAFAFA"
        $totalUnitTxt.Foreground  = New-Brush "#A1A1AA"
        $pool1Label.Foreground = New-Brush "#A1A1AA"
        $pool2Label.Foreground = New-Brush "#A1A1AA"
        $pool1Track.Background = New-Brush "#2E2E35"
        $pool2Track.Background = New-Brush "#2E2E35"
        $pool1Reset.Foreground = New-Brush "#71717A"
        $pool2Reset.Foreground = New-Brush "#71717A"
        $workPhaseLbl.Foreground = New-Brush "#A1A1AA"
        $workEcgFrame.Background = New-Brush "#183B82F6"
        $workDiv2.Background = New-Brush "#32323A"
        $workTokensTxt.Foreground = New-Brush "#FAFAFA"
        $workCostTxt.Foreground = New-Brush "#34D399"
        $workMiniQuotaTxt.Foreground = New-Brush "#71717A"
        $sBg = New-Object System.Windows.Media.LinearGradientBrush
        $sBg.StartPoint = New-Object System.Windows.Point(0, 0); $sBg.EndPoint = New-Object System.Windows.Point(0, 1)
        $sBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F01C2220"), 0)))
        $sBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E8131618"), 1)))
        $settleCard.Background = $sBg
        $settleCard.BorderBrush = New-Brush "#065F46"
        $settleTitleTxt.Foreground = New-Brush "#FAFAFA"
        $settleMetaBadge.Background = New-Brush "#064E3B"
        $settleMetaBadge.BorderBrush = New-Brush "#047857"
        $settleMetaTxt.Foreground = New-Brush "#6EE7B7"
        $settleEcgBox.Background = New-Brush "#181C24"
        $settleEcgBox.BorderBrush = New-Brush "#2A3242"
        foreach ($c in @($settleCell1, $settleCell2, $settleCell3, $settleCell4)) { $c.Background = New-Brush "#C8202228"; $c.BorderBrush = New-Brush "#2E323C" }
        $settleTokVal.Foreground = New-Brush "#F4F4F5"
        $settleCostVal.Foreground = New-Brush "#34D399"
        $settleCacheVal.Foreground = New-Brush "#34D399"
        $settleSpeedVal.Foreground = New-Brush "#60A5FA"

        $tipBg = New-Object System.Windows.Media.LinearGradientBrush
        $tipBg.StartPoint = New-Object System.Windows.Point(0, 0)
        $tipBg.EndPoint   = New-Object System.Windows.Point(0, 1)
        $tipBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#EE1E1E24"), 0)))
        $tipBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E4121216"), 1)))
        $tipCard.Background = $tipBg
        $tipCard.BorderBrush = New-Brush "#44444D"
        $tipTitle.Foreground = New-Brush "#FAFAFA"
        $tipModelBadge.Background = New-Brush "#1E293B"
        $tipModelBadge.BorderBrush = New-Brush "#334155"
        $tipModelTxt.Foreground = New-Brush "#60A5FA"
        $tipDiv1.Background = New-Brush "#27272A"
        $tipDiv2.Background = New-Brush "#27272A"
        $tipG1Name.Foreground = New-Brush "#E4E4E7"
        $tipG2Name.Foreground = New-Brush "#E4E4E7"
        foreach ($tb in @($tipG1V1, $tipG1V2, $tipG2V1, $tipG2V2, $donutCenterVal, $legCacheVal, $legInputVal, $legOutputVal)) { $tb.Foreground = New-Brush "#F4F4F5" }
        foreach ($tr in @($tipG1T1, $tipG1T2, $tipG2T1, $tipG2T2)) { $tr.Background = New-Brush "#27272A" }
        $donutTrack.Stroke = New-Brush "#27272A"
        $tipSessionStrip.Background = New-Brush "#C8202026"
        $tipSessionStrip.BorderBrush = New-Brush "#2E2E36"
        $tipSessionVal.Foreground = New-Brush "#E4E4E7"
        $tipTodayTxt.Foreground = New-Brush "#34D399"
        $tipCostDiv.Background = New-Brush "#2E2E36"
        $tipTotalCostTxt.Foreground = New-Brush "#E4E4E7"
        $tipSavedCostTxt.Foreground = New-Brush "#34D399"
        $sparkCallout.Background = New-Brush "#F527272A"
        $sparkCallout.BorderBrush = New-Brush "#52525B"
        $sparkCalloutTxt.Foreground = New-Brush "#FAFAFA"
        $deltaBadge.Background = New-Brush "#E6064E3B"
        $deltaBadge.BorderBrush = New-Brush "#10B981"
        $deltaTxt.Foreground = New-Brush "#6EE7B7"
        $ctxMenu.Resources["MenuBgBrush"]            = New-Brush "#F51C1C22"
        $ctxMenu.Resources["MenuBorderBrush"]        = New-Brush "#3F3F46"
        $ctxMenu.Resources["MenuFgBrush"]            = New-Brush "#F4F4F5"
        $ctxMenu.Resources["MenuMutedBrush"]         = New-Brush "#71717A"
        $ctxMenu.Resources["MenuHoverBgBrush"]       = New-Brush "#2E2E36"
        $ctxMenu.Resources["MenuSepBrush"]           = New-Brush "#2E2E36"
        $ctxMenu.Resources["MenuCheckBrush"]         = New-Brush "#34D399"
        $ctxMenu.Resources["MenuDangerFgBrush"]      = New-Brush "#F87171"
        $ctxMenu.Resources["MenuDangerHoverBgBrush"] = New-Brush "#3B181C"
    } else {
        $bg = New-Object System.Windows.Media.LinearGradientBrush
        $bg.StartPoint = New-Object System.Windows.Point(0, 0)
        $bg.EndPoint   = New-Object System.Windows.Point(0, 1)
        $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FCFFFFFF"), 0)))
        $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F6F8FAFC"), 1)))
        $mainPill.Background = $bg
        $mainPill.BorderBrush = New-Brush "#D8E0E8"
        $pillShadow.Opacity = 0.08
        $pillDivider.Background = New-Brush "#E2E8F0"
        $totalLabelTxt.Foreground = New-Brush "#64748B"
        $totalNumTxt.Foreground   = New-Brush "#0F172A"
        $totalUnitTxt.Foreground  = New-Brush "#64748B"
        $pool1Label.Foreground = New-Brush "#64748B"
        $pool2Label.Foreground = New-Brush "#64748B"
        $pool1Track.Background = New-Brush "#E8EDF2"
        $pool2Track.Background = New-Brush "#E8EDF2"
        $pool1Reset.Foreground = New-Brush "#94A3B8"
        $pool2Reset.Foreground = New-Brush "#94A3B8"
        $workPhaseLbl.Foreground = New-Brush "#64748B"
        $workEcgFrame.Background = New-Brush "#103B82F6"
        $workDiv2.Background = New-Brush "#E2E8F0"
        $workTokensTxt.Foreground = New-Brush "#0F172A"
        $workCostTxt.Foreground = New-Brush "#059669"
        $workMiniQuotaTxt.Foreground = New-Brush "#94A3B8"
        $sBg = New-Object System.Windows.Media.LinearGradientBrush
        $sBg.StartPoint = New-Object System.Windows.Point(0, 0); $sBg.EndPoint = New-Object System.Windows.Point(0, 1)
        $sBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F4FFFFFF"), 0)))
        $sBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E8F0FDF8"), 1)))
        $settleCard.Background = $sBg
        $settleCard.BorderBrush = New-Brush "#A7F3D0"
        $settleTitleTxt.Foreground = New-Brush "#0F172A"
        $settleMetaBadge.Background = New-Brush "#ECFDF5"
        $settleMetaBadge.BorderBrush = New-Brush "#A7F3D0"
        $settleMetaTxt.Foreground = New-Brush "#059669"
        $settleEcgBox.Background = New-Brush "#F0F6FC"
        $settleEcgBox.BorderBrush = New-Brush "#E2EBF4"
        foreach ($c in @($settleCell1, $settleCell2, $settleCell3, $settleCell4)) { $c.Background = New-Brush "#CCFFFFFF"; $c.BorderBrush = New-Brush "#E5ECF3" }
        $settleTokVal.Foreground = New-Brush "#0F172A"
        $settleCostVal.Foreground = New-Brush "#059669"
        $settleCacheVal.Foreground = New-Brush "#0F766E"
        $settleSpeedVal.Foreground = New-Brush "#2563EB"

        $tipBg = New-Object System.Windows.Media.LinearGradientBrush
        $tipBg.StartPoint = New-Object System.Windows.Point(0, 0)
        $tipBg.EndPoint   = New-Object System.Windows.Point(0, 1)
        $tipBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2FFFFFF"), 0)))
        $tipBg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E6F4F7FB"), 1)))
        $tipCard.Background = $tipBg
        $tipCard.BorderBrush = New-Brush "#D8E2EE"
        $tipTitle.Foreground = New-Brush "#0F172A"
        $tipModelBadge.Background = New-Brush "#EFF6FF"
        $tipModelBadge.BorderBrush = New-Brush "#DBEAFE"
        $tipModelTxt.Foreground = New-Brush "#2563EB"
        $tipDiv1.Background = New-Brush "#EEF2F6"
        $tipDiv2.Background = New-Brush "#EEF2F6"
        $tipG1Name.Foreground = New-Brush "#334155"
        $tipG2Name.Foreground = New-Brush "#334155"
        foreach ($tb in @($tipG1V1, $tipG1V2, $tipG2V1, $tipG2V2, $donutCenterVal, $legCacheVal, $legInputVal, $legOutputVal)) { $tb.Foreground = New-Brush "#0F172A" }
        foreach ($tr in @($tipG1T1, $tipG1T2, $tipG2T1, $tipG2T2)) { $tr.Background = New-Brush "#E8EDF2" }
        $donutTrack.Stroke = New-Brush "#EEF2F6"
        $tipSessionStrip.Background = New-Brush "#CCFFFFFF"
        $tipSessionStrip.BorderBrush = New-Brush "#E5ECF3"
        $tipSessionVal.Foreground = New-Brush "#334155"
        $tipTodayTxt.Foreground = New-Brush "#0F766E"
        $tipCostDiv.Background = New-Brush "#E9EFF5"
        $tipTotalCostTxt.Foreground = New-Brush "#334155"
        $tipSavedCostTxt.Foreground = New-Brush "#059669"
        $sparkCallout.Background = New-Brush "#F50F172A"
        $sparkCallout.BorderBrush = New-Brush "#334155"
        $sparkCalloutTxt.Foreground = New-Brush "#F8FAFC"
        $deltaBadge.Background = New-Brush "#F0ECFDF5"
        $deltaBadge.BorderBrush = New-Brush "#A7F3D0"
        $deltaTxt.Foreground = New-Brush "#059669"
        $ctxMenu.Resources["MenuBgBrush"]            = New-Brush "#F7FFFFFF"
        $ctxMenu.Resources["MenuBorderBrush"]        = New-Brush "#D8E2EE"
        $ctxMenu.Resources["MenuFgBrush"]            = New-Brush "#0F172A"
        $ctxMenu.Resources["MenuMutedBrush"]         = New-Brush "#94A3B8"
        $ctxMenu.Resources["MenuHoverBgBrush"]       = New-Brush "#EEF3F8"
        $ctxMenu.Resources["MenuSepBrush"]           = New-Brush "#EAEFF5"
        $ctxMenu.Resources["MenuCheckBrush"]         = New-Brush "#059669"
        $ctxMenu.Resources["MenuDangerFgBrush"]      = New-Brush "#DC2626"
        $ctxMenu.Resources["MenuDangerHoverBgBrush"] = New-Brush "#FEF2F2"
    }

    # Update 1px top specular glass rims per theme (Linear/Raycast depth)
    $rimCenter = if ($isDark) { "#2AFFFFFF" } else { "#D8FFFFFF" }
    foreach ($rim in @($mainPillTopRim, $tipCardTopRim, $settleCardTopRim)) {
        if ($null -ne $rim) {
            $rg = New-Object System.Windows.Media.LinearGradientBrush
            $rg.StartPoint = New-Object System.Windows.Point(0, 0.5); $rg.EndPoint = New-Object System.Windows.Point(1, 0.5)
            $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#00FFFFFF"), 0.0)))
            $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($rimCenter), 0.5)))
            $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#00FFFFFF"), 1.0)))
            $rim.Background = $rg
        }
    }

    # Re-assert active Work Mode visual state or Default Panel Quota Pressure
    if ($script:workPhase -eq "running") {
        Apply-WorkVisualStyle $true
    } elseif ($script:workPhase -eq "settled") {
        Apply-WorkVisualStyle $false
        $mainPill.BorderBrush = if ($isDark) { New-Brush "#059669" } else { New-Brush "#6EE7B7" }
        $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#10B981")
        $pillShadow.Opacity = if ($isDark) { 0.32 } else { 0.16 }
    } else {
        Apply-QuotaPressure
    }
}

function Apply-QuotaPressure {
    if ($script:workPhase -ne "idle") { return }
    $isDark = ((Get-ResolvedTheme) -eq "dark")
    $pct = $script:lastFiveHourPct
    $bg = New-Object System.Windows.Media.LinearGradientBrush
    $bg.StartPoint = New-Object System.Windows.Point(0, 0); $bg.EndPoint = New-Object System.Windows.Point(0, 1)

    if (-not $cfg.quotaPressure -or $null -eq $pct -or [double]$pct -gt 50.0) {
        if ($isDark) {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2202025"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2141418"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#52525B" } else { New-Brush "#3F3F46" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#0F172A")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.38 } else { 0.28 }
        } else {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FCFFFFFF"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F6F8FAFC"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#B8C4D4" } else { New-Brush "#D8E0E8" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#0F172A")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.14 } else { 0.08 }
        }
    } elseif ([double]$pct -gt 20.0) {
        # Caution tier (20% - 50%): subtle warm amber atmospheric glow
        if ($isDark) {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2272017"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F2191511"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#F59E0B" } else { New-Brush "#B45309" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#D97706")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.38 } else { 0.26 }
        } else {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FCFFFDF7"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F6FEF6E4"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#D97706" } else { New-Brush "#F59E0B" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#D97706")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.20 } else { 0.13 }
        }
    } else {
        # Critical tier (<= 20%): refined crimson pressure alert
        if ($isDark) {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F22B171B"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F21C1014"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#FCA5A5" } else { New-Brush "#EF4444" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#EF4444")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.46 } else { 0.34 }
        } else {
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FCFFF8F8"), 0)))
            $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F6FEECEB"), 1)))
            $mainPill.Background = $bg
            $mainPill.BorderBrush = if ($mainPill.IsMouseOver) { New-Brush "#EF4444" } else { New-Brush "#F87171" }
            $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#EF4444")
            $pillShadow.Opacity = if ($mainPill.IsMouseOver) { 0.24 } else { 0.16 }
        }
    }
}

# Subtle hover elevation micro-interaction + interactive HoverPopup / SettlePopup trigger
$mainPill.Add_MouseEnter({
    $script:popupCloseTimer.Stop()
    if ($script:workPhase -eq "settled") {
        $script:settleLeaveTimer.Stop()
        if (-not $settlePopup.IsOpen -and -not $script:isDragging -and -not $script:menuOpen) {
            Open-SettlePopup 0.99
        } elseif ($settlePopup.IsOpen) {
            Set-SettleOpacity 0.99
        }
    } elseif ($hoverPopup.IsOpen -and $script:hoverClosing) {
        Play-HoverOpenBounce
    } elseif (-not $hoverPopup.IsOpen) {
        $script:popupOpenTimer.Start()
    }
    if ($script:workPhase -eq "running") {
        Apply-WorkVisualStyle $true
    } elseif ($script:workPhase -eq "idle") {
        Apply-QuotaPressure
    }
})
$mainPill.Add_MouseLeave({
    $script:popupOpenTimer.Stop()
    $script:popupCloseTimer.Start()
    if ($script:workPhase -eq "settled") {
        $script:settleLeaveTimer.Stop()
        $script:settleLeaveTimer.Start()
        $mainPill.BorderBrush = if ((Get-ResolvedTheme) -eq "dark") { New-Brush "#059669" } else { New-Brush "#6EE7B7" }
        $pillShadow.Opacity = if ((Get-ResolvedTheme) -eq "dark") { 0.32 } else { 0.16 }
    } elseif ($script:workPhase -eq "running") {
        Apply-WorkVisualStyle $true
    } else {
        Apply-QuotaPressure
    }
})

# Apply WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE after handle is created
$script:overlayHwnd = [IntPtr]::Zero
$window.Add_SourceInitialized({
    $helper = New-Object System.Windows.Interop.WindowInteropHelper($window)
    $script:overlayHwnd = $helper.Handle
    $exStyle = [OverlayNative]::GetWindowLong($script:overlayHwnd, [OverlayNative]::GWL_EXSTYLE)
    [void][OverlayNative]::SetWindowLong($script:overlayHwnd, [OverlayNative]::GWL_EXSTYLE, ($exStyle -bor [OverlayNative]::WS_EX_TOOLWINDOW -bor [OverlayNative]::WS_EX_NOACTIVATE))
})

function Switch-TokenView {
    $order = @("total", "today", "costToday", "costTotal", "session")
    $idx = [Array]::IndexOf($order, $cfg.tokenView)
    $cfg.tokenView = $order[($idx + 1) % $order.Count]
    Sync-ViewMenuChecks
    Save-OverlayConfig
    if ($null -ne $script:lastData) {
        Render-TokenDisplay $script:lastData -Animate
    }
}

# Drag support + click on left token area cycles 累计 -> 今日 -> 会话
$script:lastTargetRightDip = $null
$script:lastTargetTopDip = $null
$script:isDragging = $false
$window.Add_MouseLeftButtonDown({
    param($s, $e)
    if ($e.LeftButton -eq [System.Windows.Input.MouseButtonState]::Pressed) {
        $startLeft = $window.Left
        $startTop  = $window.Top
        $ptInToken = $e.GetPosition($tokenClickArea)
        $clickedTokenArea = ($ptInToken.X -ge 0 -and $ptInToken.Y -ge 0 -and $ptInToken.X -le $tokenClickArea.ActualWidth -and $ptInToken.Y -le $tokenClickArea.ActualHeight)
        $ptInEcg = $e.GetPosition($workEcgFrame)
        $clickedEcgArea = ($script:workPhase -ne "idle" -and $ptInEcg.X -ge 0 -and $ptInEcg.Y -ge 0 -and $ptInEcg.X -le $workEcgFrame.ActualWidth -and $ptInEcg.Y -le $workEcgFrame.ActualHeight)
        $script:popupOpenTimer.Stop()
        $hoverPopup.IsOpen = $false
        $script:isDragging = $true
        try { $window.DragMove() } catch {}
        $script:isDragging = $false
        $moved = [Math]::Abs($window.Left - $startLeft) + [Math]::Abs($window.Top - $startTop)
        if ($moved -lt 2.0 -and $clickedEcgArea) {
            Toggle-EcgMode
            return
        }
        if ($moved -lt 2.0 -and $clickedTokenArea -and $script:workPhase -eq "idle") {
            Switch-TokenView
            return
        }
        if ($moved -ge 2.0) { $settlePopup.IsOpen = $false }
        if ($moved -ge 2.0 -and $null -ne $script:lastTargetRightDip -and $null -ne $script:lastTargetTopDip) {
            $cfg.offsetRight = [Math]::Max(0, $script:lastTargetRightDip - ($window.Left + $window.ActualWidth))
            $cfg.offsetTop   = $window.Top - $script:lastTargetTopDip
            Save-OverlayConfig
        }
    }
})

# Async data fetch (non-blocking UI, on-demand + 8-minute idle refresh)
$script:fetchProc = $null
$script:brainDir = Join-Path $env:USERPROFILE ".gemini\antigravity\brain"
$script:lastTranscriptSig = ""
$script:lastFetchUtc = [DateTime]::MinValue
$script:idleRefreshSeconds = 480
$script:lastData = $null

function Get-TranscriptSignature {
    try {
        if (-not [System.IO.Directory]::Exists($script:brainDir)) { return "" }
        $sb = New-Object System.Text.StringBuilder
        foreach ($dir in [System.IO.Directory]::GetDirectories($script:brainDir)) {
            $tPath = [System.IO.Path]::Combine($dir, ".system_generated", "logs", "transcript.jsonl")
            if ([System.IO.File]::Exists($tPath)) {
                $fi = New-Object System.IO.FileInfo($tPath)
                [void]$sb.Append($fi.Length).Append(':').Append($fi.LastWriteTimeUtc.Ticks).Append(';')
            }
        }
        return $sb.ToString()
    } catch {
        return ""
    }
}

function Start-DataFetch {
    param([switch]$Force)
    if ($null -ne $script:fetchProc -and -not $script:fetchProc.HasExited) { return }
    try {
        Set-PulseMode "fetching" "#3B82F6"
        $script:lastTranscriptSig = Get-TranscriptSignature
        $script:lastFetchUtc = [DateTime]::UtcNow
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "node"
        $psi.Arguments = if ($Force) { "`"$fetchScript`" --force" } else { "`"$fetchScript`"" }
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $p = New-Object System.Diagnostics.Process
        $p.StartInfo = $psi
        [void]$p.Start()
        $script:fetchProc = $p
    } catch {}
}

function New-ArcGeometry([double]$cx, [double]$cy, [double]$r, [double]$startDeg, [double]$sweepDeg) {
    if ($sweepDeg -le 0.1) { return $null }
    $clamped = [Math]::Min(359.5, $sweepDeg)
    $startRad = ($startDeg - 90.0) * [Math]::PI / 180.0
    $endRad   = ($startDeg + $clamped - 90.0) * [Math]::PI / 180.0
    $x1 = $cx + $r * [Math]::Cos($startRad)
    $y1 = $cy + $r * [Math]::Sin($startRad)
    $x2 = $cx + $r * [Math]::Cos($endRad)
    $y2 = $cy + $r * [Math]::Sin($endRad)

    $fig = New-Object System.Windows.Media.PathFigure
    $fig.StartPoint = New-Object System.Windows.Point($x1, $y1)
    $fig.IsClosed = $false
    $seg = New-Object System.Windows.Media.ArcSegment
    $seg.Point = New-Object System.Windows.Point($x2, $y2)
    $seg.Size = New-Object System.Windows.Size($r, $r)
    $seg.IsLargeArc = ($clamped -gt 180.0)
    $seg.SweepDirection = [System.Windows.Media.SweepDirection]::Clockwise
    $fig.Segments.Add($seg)

    $geo = New-Object System.Windows.Media.PathGeometry
    $geo.Figures.Add($fig)
    return $geo
}

function Update-DonutChart([double]$cacheVal, [double]$inputVal, [double]$outputVal) {
    $total = $cacheVal + $inputVal + $outputVal
    if ($total -le 0) {
        $donutArcCache.Data  = $null
        $donutArcInput.Data  = $null
        $donutArcOutput.Data = $null
        return
    }
    $items = @(
        @{ path = $donutArcCache;  val = $cacheVal },
        @{ path = $donutArcInput;  val = $inputVal },
        @{ path = $donutArcOutput; val = $outputVal }
    )
    $active = @($items | Where-Object { $_.val -gt 0 })
    foreach ($it in $items) {
        if ($it.val -le 0) { $it.path.Data = $null }
    }
    if ($active.Count -eq 1) {
        $active[0].path.Data = New-ArcGeometry 42.0 42.0 34.0 0.0 359.5
        return
    }
    $gapDeg = 14.0
    $minSweep = 4.0
    $avail = 360.0 - ($gapDeg * $active.Count)
    $sweeps = @()
    foreach ($it in $active) {
        $s = $avail * ($it.val / $total)
        if ($s -lt $minSweep) { $s = $minSweep }
        $sweeps += $s
    }
    $sumS = ($sweeps | Measure-Object -Sum).Sum
    if ([Math]::Abs($sumS - $avail) -gt 0.01) {
        $maxIdx = 0
        for ($i = 1; $i -lt $sweeps.Count; $i++) {
            if ($sweeps[$i] -gt $sweeps[$maxIdx]) { $maxIdx = $i }
        }
        $sweeps[$maxIdx] = [Math]::Max($minSweep, $sweeps[$maxIdx] - ($sumS - $avail))
    }
    $curDeg = $gapDeg / 2.0
    for ($i = 0; $i -lt $active.Count; $i++) {
        $active[$i].path.Data = New-ArcGeometry 42.0 42.0 34.0 $curDeg $sweeps[$i]
        $curDeg += $sweeps[$i] + $gapDeg
    }
}

function Format-CompactCenter([double]$n) {
    $style = (Get-L).tokStyle
    if ($style -eq "cjk") {
        if ($n -ge 1e8) { return "$([Math]::Round($n / 1e8, 2))亿" }
        if ($n -ge 1e4) { return "$([Math]::Round($n / 1e4, 0))万" }
        return "$([Math]::Round($n, 0))"
    } elseif ($style -eq "cjk-tw") {
        if ($n -ge 1e8) { return "$([Math]::Round($n / 1e8, 2))億" }
        if ($n -ge 1e4) { return "$([Math]::Round($n / 1e4, 0))萬" }
        return "$([Math]::Round($n, 0))"
    } elseif ($style -eq "cjk-ja") {
        if ($n -ge 1e8) { return "$([Math]::Round($n / 1e8, 2))億" }
        if ($n -ge 1e4) { return "$([Math]::Round($n / 1e4, 0))万" }
        return "$([Math]::Round($n, 0))"
    } else {
        if ($n -ge 1e9) { return "{0:F1}B" -f ($n / 1e9) }
        if ($n -ge 1e6) { return "{0:F1}M" -f ($n / 1e6) }
        if ($n -ge 1e3) { return "{0:F0}K" -f ($n / 1e3) }
        return "$([Math]::Round($n, 0))"
    }
}

function Set-TipBar([System.Windows.Controls.Border]$bar, [System.Windows.Controls.TextBlock]$valTb, $item, [System.Windows.Controls.Border]$paceTick = $null, [string]$metaKey = "", [bool]$isWk = $false) {
    $txt = "--"
    if ($null -ne $item -and $null -ne $item.pct) {
        $pct = [Math]::Max(0, [Math]::Min(100, [double]$item.pct))
        $bar.Width = [Math]::Round(144.0 * $pct / 100.0, 1)
        $bar.Background = Get-BarGradient $pct
        $r = if ($item.reset) { " · $($item.reset)" } else { "" }
        $txt = "$([int]$pct)%$r"
        $valTb.Text = $txt
        Set-PaceTick $paceTick 144.0 $item
    } else {
        $bar.Width = 0
        $bar.Background = New-Brush "#94A3B8"
        $valTb.Text = $txt
        Set-PaceTick $paceTick 144.0 $null
    }
    if ($metaKey) {
        $script:tipBarMeta[$metaKey] = @{ item = $item; val = $valTb; isWk = $isWk; defaultText = $txt }
    }
}

function Apply-StateJson([string]$jsonText) {
    if ([string]::IsNullOrWhiteSpace($jsonText)) { return }
    try {
        $d = $jsonText | ConvertFrom-Json
    } catch {
        return
    }
    $script:lastData = $d

    $l = Get-L

    # Detect token & USD cost increment for zero-layout-impact floating delta badge
    if ($null -ne $d.totalTokens) {
        $curTot = [double]$d.totalTokens
        $curCostUsd = if ($null -ne $d.totalCostUsd) { [double]$d.totalCostUsd } elseif ($null -ne $d.totalCostCny) { [double]$d.totalCostCny / 7.25 } else { 0.0 }
        if ($null -ne $script:prevTotalTokens -and $curTot -gt $script:prevTotalTokens) {
            $dCostUsd = if ($null -ne $script:prevTotalCostUsd -and $curCostUsd -gt $script:prevTotalCostUsd) { $curCostUsd - $script:prevTotalCostUsd } else { 0.0 }
            Show-TokenDelta ($curTot - $script:prevTotalTokens) $dCostUsd
        }
        $script:prevTotalTokens  = $curTot
        $script:prevTotalCostUsd = $curCostUsd
    }

    # Render active token view (localized label + unit / currency)
    Render-TokenDisplay $d

    # Row 1: Five Hour Limit Remaining (5h) + Time-Pacing Marker
    $fh = $d.fiveHour
    $pool1Label.Text = "5h"
    $healthPct = 100.0
    if ($null -ne $fh -and $null -ne $fh.pct) {
        $pct1 = [Math]::Max(0, [Math]::Min(100, [double]$fh.pct))
        $healthPct = [Math]::Min($healthPct, $pct1)
        Animate-BarWidth $pool1Bar ([Math]::Round(84.0 * $pct1 / 100.0, 1))
        $pool1Bar.Background = Get-BarGradient $pct1
        $pool1Pct.Text = "$([int]$pct1)%"
        $pool1Pct.Foreground = Get-PctTextBrush $pct1
        $pool1Reset.Text = if ($fh.reset) { $fh.reset } else { "" }
        Set-PaceTick $pool1PaceTick 84.0 $fh
    } else {
        Animate-BarWidth $pool1Bar 0
        $pool1Pct.Text = "--"
        $pool1Reset.Text = ""
        Set-PaceTick $pool1PaceTick 84.0 $null
    }

    # Row 2: Weekly Limit Remaining + Time-Pacing Marker
    $wk = $d.weekly
    $pool2Row.Visibility = [System.Windows.Visibility]::Visible
    $pool2Label.Text = $l.lblWeek
    if ($null -ne $wk -and $null -ne $wk.pct) {
        $pct2 = [Math]::Max(0, [Math]::Min(100, [double]$wk.pct))
        $healthPct = [Math]::Min($healthPct, $pct2)
        Animate-BarWidth $pool2Bar ([Math]::Round(84.0 * $pct2 / 100.0, 1))
        $pool2Bar.Background = Get-BarGradient $pct2
        $pool2Pct.Text = "$([int]$pct2)%"
        $pool2Pct.Foreground = Get-PctTextBrush $pct2
        $pool2Reset.Text = if ($wk.reset) { $wk.reset } else { "" }
        Set-PaceTick $pool2PaceTick 84.0 $wk
    } else {
        Animate-BarWidth $pool2Bar 0
        $pool2Bar.Background = New-Brush "#94A3B8"
        $pool2Pct.Text = "--"
        $pool2Pct.Foreground = New-Brush "#94A3B8"
        $pool2Reset.Text = $l.syncing
        Set-PaceTick $pool2PaceTick 84.0 $null
    }

    # Check 5h quota alerts (<15% / refilled to 100%, once per reset cycle)
    Check-QuotaAlerts $fh

    # Update Living Pulse Dot based on health & recent activity
    $dotHex = if ($healthPct -ge 50) { "#10B981" } elseif ($healthPct -ge 20) { "#F59E0B" } else { "#EF4444" }
    if ($d.error) {
        Set-PulseMode "low" "#F59E0B"
    } elseif ($healthPct -lt 20) {
        Set-PulseMode "low" $dotHex
    } elseif ($d.isActive) {
        Set-PulseMode "active" $dotHex
    } else {
        Set-PulseMode "idle" $dotHex
    }

    # Populate custom interactive popover card
    $tipModelTxt.Text = if ($d.currentModel) { $d.currentModel } else { "--" }
    $groups = @($d.usageGroups)
    if ($groups.Count -ge 1) {
        $tipG1Name.Text = $groups[0].name
        Set-TipBar $tipG1B1 $tipG1V1 $groups[0].fiveHour $tipG1P1 "g1_5h" $false
        Set-TipBar $tipG1B2 $tipG1V2 $groups[0].weekly   $tipG1P2 "g1_wk" $true
    }
    if ($groups.Count -ge 2) {
        $tipG2Panel.Visibility = [System.Windows.Visibility]::Visible
        $tipG2Name.Text = $groups[1].name
        Set-TipBar $tipG2B1 $tipG2V1 $groups[1].fiveHour $tipG2P1 "g2_5h" $false
        Set-TipBar $tipG2B2 $tipG2V2 $groups[1].weekly   $tipG2P2 "g2_wk" $true
    } else {
        $tipG2Panel.Visibility = [System.Windows.Visibility]::Collapsed
    }

    # Populate Segmented Donut Chart + 3-Row Legend + Session Strip + 7-Day Sparkline
    $tAll = if ($null -ne $d.totalTokens) { [double]$d.totalTokens } else { 0.0 }
    $tCache = if ($null -ne $d.totalCache) { [double]$d.totalCache } else { 0.0 }
    $tIn = if ($null -ne $d.totalInput) { [double]$d.totalInput } else { 0.0 }
    $tOut = if ($null -ne $d.totalOutput) { [double]$d.totalOutput } else { 0.0 }
    $sumParts = $tCache + $tIn + $tOut
    if ($sumParts -le 0 -and $tAll -gt 0) { $tCache = $tAll; $sumParts = $tAll }

    $script:donutDefaultVal = if ($tAll -gt 0) { Format-CompactCenter $tAll } else { "--" }
    $donutCenterVal.Text = $script:donutDefaultVal
    Update-DonutChart $tCache $tIn $tOut

    $legCacheVal.Text  = if ($tCache -gt 0) { Format-Tokens $tCache } else { "0" }
    $legInputVal.Text  = if ($tIn -gt 0)    { Format-Tokens $tIn }    else { "0" }
    $legOutputVal.Text = if ($tOut -gt 0)   { Format-Tokens $tOut }   else { "0" }
    if ($sumParts -gt 0) {
        $legCachePct.Text  = "{0:F1}%" -f (100.0 * $tCache / $sumParts)
        $legInputPct.Text  = "{0:F1}%" -f (100.0 * $tIn    / $sumParts)
        $legOutputPct.Text = "{0:F1}%" -f (100.0 * $tOut   / $sumParts)
    } else {
        $legCachePct.Text = "--%"
        $legInputPct.Text = "--%"
        $legOutputPct.Text = "--%"
    }

    $sessTokensVal = if ($null -ne $d.sessionTokens) { [double]$d.sessionTokens } else { 0.0 }
    $sessUsd  = if ($null -ne $d.sessionCostUsd) { [double]$d.sessionCostUsd } elseif ($null -ne $d.sessionCostCny) { [double]$d.sessionCostCny / 7.25 } else { 0.0 }
    $todayVal = if ($null -ne $d.todayTokens)    { [double]$d.todayTokens }    else { 0.0 }
    $todayUsd = if ($null -ne $d.todayCostUsd)   { [double]$d.todayCostUsd }   elseif ($null -ne $d.todayCostCny)   { [double]$d.todayCostCny / 7.25 }   else { 0.0 }
    $totalUsd = if ($null -ne $d.totalCostUsd)   { [double]$d.totalCostUsd }   elseif ($null -ne $d.totalCostCny)   { [double]$d.totalCostCny / 7.25 }   else { 0.0 }
    $savedUsd = if ($null -ne $d.cacheSavedUsd)  { [double]$d.cacheSavedUsd }  elseif ($null -ne $d.cacheSavedCny)  { [double]$d.cacheSavedCny / 7.25 }  else { 0.0 }

    $sessFmt = if ($sessTokensVal -gt 0) { Format-Tokens $sessTokensVal } else { "--" }
    $sessCostFmt = if ($sessUsd -gt 0) { " · $(Format-Currency $sessUsd)" } else { "" }
    $convFmt = [string]::Format($l.fmtSessions, $d.conversations)
    $tipSessionVal.Text = "$sessFmt$sessCostFmt · $convFmt"

    Update-Sparkline $d.dailySparkline (Format-Tokens $todayVal) (Format-Currency $todayUsd)
    $tipTotalCostTxt.Text = [string]::Format($l.fmtEstTotal, (Format-Currency $totalUsd))
    $tipSavedCostTxt.Text = if ($savedUsd -gt 0) { [string]::Format($l.fmtSaved, (Format-Currency $savedUsd)) } else { "" }

    $footer = [string]::Format($l.fmtFooter, $d.updatedAt, $d.weeklyUpdatedAt)
    if ($d.error) { $footer = "$footer`n$($l.errPrefix)$($d.error)" }
    $tipFooter.Text = $footer

    # Update Work Mode (Dynamic Island) state machine
    Update-WorkModeFromState $d
}

# ============================================================================
# Work Mode v1.2.1: Dual Waveform (Cumulative Climb <-> Pulse ECG) + Count-Up Tween
# + 5s Translucent Auto-Peek Receipt & 15s Hover-Pause Countdown
# ============================================================================
$script:workPhase           = "idle"   # idle | running | settled
$script:activeTurnKey       = ""
$script:seenInitialTurnKey  = $false
$script:turnStartUtc        = [DateTime]::MinValue
$script:settleElapsedSec    = 0.0
$script:settlePeekRemaining = 0.0
$script:finalElapsedSec     = 0
$script:workSettleReturnSec = 15.0
$script:workPeekSec         = 5.0
$script:lastTurnTokens      = 0.0
$script:targetTurnTokens    = 0.0
$script:dispTurnTokens      = 0.0
$script:targetTurnCostUsd   = 0.0
$script:dispTurnCostUsd     = 0.0
$script:lastTurnObj         = $null

# ECG FIFO buffer (56 samples) + dual full-run histories (pulse + cumulative tokens)
$script:ecgCapacity   = 56
$script:ecgSamples    = [double[]]::new(56)
for ($ei = 0; $ei -lt 56; $ei++) { $script:ecgSamples[$ei] = 0.16 }
$script:ecgHistory    = New-Object System.Collections.Generic.List[double]
$script:ecgCumHistory = New-Object System.Collections.Generic.List[double]
$script:ecgPulseQueue = New-Object System.Collections.Generic.Queue[double]
$script:ecgFrameCount = 0

function Reset-EcgBuffer {
    for ($ei = 0; $ei -lt $script:ecgCapacity; $ei++) { $script:ecgSamples[$ei] = 0.16 }
    $script:ecgHistory.Clear()
    $script:ecgCumHistory.Clear()
    $script:ecgPulseQueue.Clear()
    $script:ecgFrameCount = 0
    $script:dispTurnTokens = 0.0
    $script:targetTurnTokens = 0.0
    $script:dispTurnCostUsd = 0.0
    $script:targetTurnCostUsd = 0.0
}

function Inject-EcgSpike([double]$deltaTokens) {
    $script:warpBoost = [Math]::Min(1.0, $script:warpBoost + 0.85)
    $amp = [Math]::Min(0.94, 0.30 + [Math]::Log10([Math]::Max(1000.0, $deltaTokens) / 1000.0) * 0.24)
    $script:ecgPulseQueue.Enqueue(0.08)
    $script:ecgPulseQueue.Enqueue([Math]::Min(0.96, 0.16 + $amp))
    $script:ecgPulseQueue.Enqueue(0.04)
    $script:ecgPulseQueue.Enqueue([Math]::Min(0.65, 0.16 + $amp * 0.35))
    $script:ecgPulseQueue.Enqueue(0.16)
}

function Render-EcgToPaths([double[]]$samples, $linePath, $areaPath, [double]$w, [double]$h, [bool]$updateHead = $false) {
    $n = $samples.Length
    if ($n -lt 2) { return }
    $baseY = $h - 3.0
    $usableH = $h - 6.0
    $dx = $w / ($n - 1)

    $lineGeo = New-Object System.Windows.Media.StreamGeometry
    $lctx = $lineGeo.Open()
    $areaGeo = New-Object System.Windows.Media.StreamGeometry
    $actx = $areaGeo.Open()

    $y0 = $baseY - ([Math]::Max(0.0, [Math]::Min(1.0, $samples[0])) * $usableH)
    $lctx.BeginFigure((New-Object System.Windows.Point(0.0, $y0)), $false, $false)
    $actx.BeginFigure((New-Object System.Windows.Point(0.0, $h)), $true, $true)
    $actx.LineTo((New-Object System.Windows.Point(0.0, $y0)), $false, $false)

    $lastX = 0.0; $lastY = $y0
    for ($i = 1; $i -lt $n; $i++) {
        $px = $i * $dx
        $py = $baseY - ([Math]::Max(0.0, [Math]::Min(1.0, $samples[$i])) * $usableH)
        $pt = New-Object System.Windows.Point($px, $py)
        $lctx.LineTo($pt, $true, $true)
        $actx.LineTo($pt, $false, $false)
        $lastX = $px; $lastY = $py
    }
    $actx.LineTo((New-Object System.Windows.Point($w, $h)), $false, $false)
    $lctx.Close(); $lineGeo.Freeze()
    $actx.Close(); $areaGeo.Freeze()

    $linePath.Data = $lineGeo
    $areaPath.Data = $areaGeo

    if ($updateHead) {
        [System.Windows.Controls.Canvas]::SetLeft($workEcgHead, $lastX - 2.0)
        [System.Windows.Controls.Canvas]::SetTop($workEcgHead, $lastY - 2.0)
        [System.Windows.Controls.Canvas]::SetLeft($workEcgHeadGlow, $lastX - 4.5)
        [System.Windows.Controls.Canvas]::SetTop($workEcgHeadGlow, $lastY - 4.5)
    }
}

function Build-NormalizedCumulativeCurve([int]$targetLen) {
    $out = [double[]]::new($targetLen)
    $cnt = $script:ecgCumHistory.Count
    if ($cnt -lt 2) {
        for ($i = 0; $i -lt $targetLen; $i++) { $out[$i] = 0.08 }
        return $out
    }
    $maxV = 1.0
    for ($i = 0; $i -lt $cnt; $i++) {
        if ($script:ecgCumHistory[$i] -gt $maxV) { $maxV = $script:ecgCumHistory[$i] }
    }
    for ($i = 0; $i -lt $targetLen; $i++) {
        $srcIdx = [Math]::Min($cnt - 1, [int][Math]::Round($i * ($cnt - 1) / ($targetLen - 1)))
        $ratio = $script:ecgCumHistory[$srcIdx] / $maxV
        $out[$i] = 0.08 + (0.84 * $ratio)
    }
    return $out
}

function Resample-ActiveHistory([int]$targetLen) {
    if ($cfg.ecgMode -eq "cumulative") {
        return (Build-NormalizedCumulativeCurve $targetLen)
    }
    $out = [double[]]::new($targetLen)
    $cnt = $script:ecgHistory.Count
    if ($cnt -lt 2) {
        for ($i = 0; $i -lt $targetLen; $i++) { $out[$i] = $script:ecgSamples[[Math]::Min($script:ecgCapacity - 1, [int]($i * $script:ecgCapacity / $targetLen))] }
        return $out
    }
    for ($i = 0; $i -lt $targetLen; $i++) {
        $srcIdx = [Math]::Min($cnt - 1, [int][Math]::Round($i * ($cnt - 1) / ($targetLen - 1)))
        $out[$i] = $script:ecgHistory[$srcIdx]
    }
    return $out
}

function Show-EcgModeToast {
    $isZh = ($cfg.language -like "zh-*")
    $label = if ($cfg.ecgMode -eq "cumulative") {
        if ($isZh) { "累计" } else { "Climb" }
    } else {
        if ($isZh) { "脉冲" } else { "ECG" }
    }
    $workEcgModeToastTxt.Text = $label
    $kf = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.95, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(0)))))
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.95, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(850)))))
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(0.0,  [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(1250)))))
    $workEcgModeToast.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $kf)
}

function Toggle-EcgMode {
    $cfg.ecgMode = if ($cfg.ecgMode -eq "cumulative") { "pulse" } else { "cumulative" }
    Save-OverlayConfig
    Show-EcgModeToast
    if ($script:workPhase -eq "running") {
        $samples = if ($cfg.ecgMode -eq "cumulative") { Build-NormalizedCumulativeCurve 56 } else { $script:ecgSamples }
        Render-EcgToPaths $samples $workEcgLine $workEcgArea 112.0 24.0 $true
    } elseif ($script:workPhase -eq "settled") {
        Render-EcgToPaths (Resample-ActiveHistory 56) $workEcgLine $workEcgArea 112.0 24.0 $false
        Render-EcgToPaths (Resample-ActiveHistory 80) $settleEcgLine $settleEcgArea 274.0 44.0 $false
    }
}

$workEcgFrame.Add_MouseEnter({
    if ($script:workPhase -eq "running") {
        $workEcgFrame.Background = New-Brush "#38000000"
        $workEcgFrame.BorderBrush = New-Brush "#55FFFFFF"
    } else {
        $isDark = ((Get-ResolvedTheme) -eq "dark")
        $workEcgFrame.Background = if ($isDark) { New-Brush "#263B82F6" } else { New-Brush "#1C3B82F6" }
        $workEcgFrame.BorderBrush = if ($isDark) { New-Brush "#4460A5FA" } else { New-Brush "#403B82F6" }
    }
})
$workEcgFrame.Add_MouseLeave({
    if ($script:workPhase -eq "running") {
        $workEcgFrame.Background = New-Brush "#26000000"
        $workEcgFrame.BorderBrush = New-Brush "#30FFFFFF"
    } else {
        $isDark = ((Get-ResolvedTheme) -eq "dark")
        $workEcgFrame.Background = if ($isDark) { New-Brush "#183B82F6" } else { New-Brush "#103B82F6" }
        $workEcgFrame.BorderBrush = if ($isDark) { New-Brush "#243B82F6" } else { New-Brush "#1A3B82F6" }
    }
})

$settleEcgBox.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
    Toggle-EcgMode
})

# Multi-Skin Work Mode Ambient Engine (Ultra / Aurora / Glass / Matrix / Solar / Ocean + Reactive Heat / Warp)
$script:activeEffWorkTheme = "ultra"
$script:warpBoost = 0.0
$script:ambientPhase = 0.0
$script:ultraRng = New-Object System.Random

# 1. Particle pool (shared by Ultra stardust, Solar embers, Warp velocity streaks)
$script:ultraParticles = @()
for ($pi = 0; $pi -lt 18; $pi++) {
    $sz = 1.4 + ($script:ultraRng.NextDouble() * 1.6)
    $el = New-Object System.Windows.Shapes.Ellipse
    $baseW = if ($sz -ge 2.2) { [Math]::Round($sz * 1.65, 2) } else { [Math]::Round($sz, 2) }
    $baseH = if ($sz -ge 2.2) { [Math]::Round($sz * 0.90, 2) } else { [Math]::Round($sz, 2) }
    $el.Width = $baseW; $el.Height = $baseH
    $el.Fill = New-Brush "#FFFFFF"
    $baseOp = 0.28 + ($script:ultraRng.NextDouble() * 0.62)
    $el.Opacity = $baseOp
    $px = $script:ultraRng.NextDouble() * 340.0
    $py = 3.0 + ($script:ultraRng.NextDouble() * 32.0)
    [System.Windows.Controls.Canvas]::SetLeft($el, $px)
    [System.Windows.Controls.Canvas]::SetTop($el, $py)
    [void]$ultraParticleCanvas.Children.Add($el)
    $script:ultraParticles += [PSCustomObject]@{
        El = $el; X = $px; BaseY = $py; BaseW = $baseW; BaseH = $baseH
        Speed = 0.55 + ($script:ultraRng.NextDouble() * 1.25)
        Phase = $script:ultraRng.NextDouble() * 6.283; BaseOp = $baseOp
    }
}

# 2. Aurora Borealis ribbons (3 large soft radial blobs)
$script:auroraRibbons = @()
$auroraSpecs = @(
    @{ c1="#6810B981"; c2="#0010B981"; w=190; h=44; x=20.0;  y=-6.0; spd=0.045; ph=0.0 },
    @{ c1="#5C06B6D4"; c2="#0006B6D4"; w=175; h=42; x=140.0; y=-4.0; spd=0.036; ph=2.1 },
    @{ c1="#528B5CF6"; c2="#008B5CF6"; w=165; h=40; x=220.0; y=-5.0; spd=0.052; ph=4.2 }
)
foreach ($sp in $auroraSpecs) {
    $el = New-Object System.Windows.Shapes.Ellipse
    $el.Width = $sp.w; $el.Height = $sp.h; $el.Visibility = [System.Windows.Visibility]::Collapsed
    $rb = New-Object System.Windows.Media.RadialGradientBrush
    $rb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($sp.c1), 0.0)))
    $rb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString($sp.c2), 1.0)))
    $el.Fill = $rb
    [System.Windows.Controls.Canvas]::SetLeft($el, $sp.x)
    [System.Windows.Controls.Canvas]::SetTop($el, $sp.y)
    [void]$ultraParticleCanvas.Children.Add($el)
    $script:auroraRibbons += [PSCustomObject]@{ El=$el; BaseX=$sp.x; BaseY=$sp.y; Spd=$sp.spd; Phase=$sp.ph }
}

# 3. Cyber Oscilloscope (Matrix) phosphor grid + sweeping scan beam
$script:matrixElements = @()
foreach ($gy in @(10, 20, 30)) {
    $ln = New-Object System.Windows.Shapes.Line
    $ln.X1 = 0; $ln.Y1 = $gy; $ln.X2 = 460; $ln.Y2 = $gy
    $ln.Stroke = New-Brush "#1C10B981"; $ln.StrokeThickness = 0.6
    $ln.Visibility = [System.Windows.Visibility]::Collapsed
    [void]$ultraParticleCanvas.Children.Add($ln)
    $script:matrixElements += $ln
}
for ($gx = 24; $gx -le 440; $gx += 28) {
    $ln = New-Object System.Windows.Shapes.Line
    $ln.X1 = $gx; $ln.Y1 = 0; $ln.X2 = $gx; $ln.Y2 = 44
    $ln.Stroke = New-Brush "#1410B981"; $ln.StrokeThickness = 0.6
    $ln.Visibility = [System.Windows.Visibility]::Collapsed
    [void]$ultraParticleCanvas.Children.Add($ln)
    $script:matrixElements += $ln
}
$script:matrixScanBeam = New-Object System.Windows.Shapes.Rectangle
$script:matrixScanBeam.Width = 54; $script:matrixScanBeam.Height = 46
$sb = New-Object System.Windows.Media.LinearGradientBrush
$sb.StartPoint = New-Object System.Windows.Point(0, 0.5); $sb.EndPoint = New-Object System.Windows.Point(1, 0.5)
$sb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0010B981"), 0.0)))
$sb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#4810B981"), 0.85)))
$sb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#8834D399"), 1.0)))
$script:matrixScanBeam.Fill = $sb
$script:matrixScanBeam.Visibility = [System.Windows.Visibility]::Collapsed
[void]$ultraParticleCanvas.Children.Add($script:matrixScanBeam)
$script:matrixScanX = -54.0

# 4. Deep Ocean Sonar concentric ripples (3 rings expanding from left pulse dot)
$script:oceanRipples = @()
for ($ri = 0; $ri -lt 3; $ri++) {
    $el = New-Object System.Windows.Shapes.Ellipse
    $el.Width = 10; $el.Height = 10; $el.StrokeThickness = 1.1
    $el.Stroke = New-Brush "#8838BDF8"; $el.Fill = [System.Windows.Media.Brushes]::Transparent
    $el.Visibility = [System.Windows.Visibility]::Collapsed
    [void]$ultraParticleCanvas.Children.Add($el)
    $script:oceanRipples += [PSCustomObject]@{ El=$el; Prog=($ri / 3.0) }
}

# 5. Liquid Glass edge shimmer sweep
$script:glassShimmer = New-Object System.Windows.Shapes.Rectangle
$script:glassShimmer.Width = 90; $script:glassShimmer.Height = 46
$gs = New-Object System.Windows.Media.LinearGradientBrush
$gs.StartPoint = New-Object System.Windows.Point(0, 0.5); $gs.EndPoint = New-Object System.Windows.Point(1, 0.5)
$gs.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0038BDF8"), 0.0)))
$gs.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#3838BDF8"), 0.5)))
$gs.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#008B5CF6"), 1.0)))
$script:glassShimmer.Fill = $gs
$script:glassShimmer.Visibility = [System.Windows.Visibility]::Collapsed
[void]$ultraParticleCanvas.Children.Add($script:glassShimmer)
$script:glassShimmerX = -90.0

function Resolve-EffectiveWorkTheme {
    if ($cfg.workTheme -eq "heat") {
        $usd = [double]$script:targetTurnCostUsd
        if ($usd -lt 0.15) { return "aurora" }
        if ($usd -lt 0.70) { return "ultra" }
        return "solar"
    }
    return $cfg.workTheme
}

function Step-UltraParticles {
    $cw = if ($ultraBgLayer.ActualWidth -gt 40) { $ultraBgLayer.ActualWidth } else { 360.0 }
    $ch = if ($ultraBgLayer.ActualHeight -gt 12) { $ultraBgLayer.ActualHeight } else { 38.0 }
    $eff = $script:activeEffWorkTheme
    $script:ambientPhase += 0.06
    $script:warpBoost = $script:warpBoost * 0.93
    if ($script:warpBoost -lt 0.01) { $script:warpBoost = 0.0 }

    if ($eff -in @("ultra", "solar", "warp")) {
        $spdMul = if ($eff -eq "warp") { 0.75 + ($script:warpBoost * 3.2) } elseif ($eff -eq "solar") { 0.9 } else { 1.0 }
        foreach ($pt in $script:ultraParticles) {
            $pt.X -= ($pt.Speed * $spdMul)
            $pt.Phase += 0.14
            if ($eff -eq "solar") {
                $pt.BaseY -= (0.28 + ($pt.Speed * 0.12))
                if ($pt.BaseY -lt -3.0) { $pt.BaseY = $ch + 2.0 }
            }
            if ($pt.X -lt -20.0) {
                $pt.X = $cw + ($script:ultraRng.NextDouble() * 18.0)
                $pt.BaseY = if ($eff -eq "solar") { $ch - ($script:ultraRng.NextDouble() * 12.0) } else { 3.0 + ($script:ultraRng.NextDouble() * ($ch - 7.0)) }
            }
            if ($eff -eq "warp") {
                $pt.El.Width = [Math]::Round($pt.BaseW + ($script:warpBoost * 15.0 * $pt.Speed), 1)
                $pt.El.Height = [Math]::Max(1.0, [Math]::Round($pt.BaseH * (1.0 - ($script:warpBoost * 0.25)), 2))
            } else {
                $pt.El.Width = $pt.BaseW; $pt.El.Height = $pt.BaseH
            }
            $ny = $pt.BaseY + ([Math]::Sin($pt.Phase) * 1.1)
            $op = [Math]::Max(0.15, [Math]::Min(0.95, $pt.BaseOp + ([Math]::Sin($pt.Phase * 1.3) * 0.22)))
            [System.Windows.Controls.Canvas]::SetLeft($pt.El, $pt.X)
            [System.Windows.Controls.Canvas]::SetTop($pt.El, $ny)
            $pt.El.Opacity = $op
        }
    } elseif ($eff -eq "aurora") {
        foreach ($rb in $script:auroraRibbons) {
            $rb.Phase += $rb.Spd
            $nx = $rb.BaseX + ([Math]::Sin($rb.Phase) * 46.0)
            $ny = $rb.BaseY + ([Math]::Cos($rb.Phase * 0.8) * 3.5)
            [System.Windows.Controls.Canvas]::SetLeft($rb.El, $nx)
            [System.Windows.Controls.Canvas]::SetTop($rb.El, $ny)
            $rb.El.Opacity = 0.55 + ([Math]::Sin($rb.Phase * 1.2) * 0.28)
        }
    } elseif ($eff -eq "matrix") {
        $script:matrixScanX += 3.8
        if ($script:matrixScanX -gt ($cw + 20.0)) { $script:matrixScanX = -56.0 }
        [System.Windows.Controls.Canvas]::SetLeft($script:matrixScanBeam, $script:matrixScanX)
        [System.Windows.Controls.Canvas]::SetTop($script:matrixScanBeam, 0)
    } elseif ($eff -eq "ocean") {
        foreach ($rp in $script:oceanRipples) {
            $rp.Prog += 0.015
            if ($rp.Prog -ge 1.0) { $rp.Prog = 0.0 }
            $d = 8.0 + ($rp.Prog * 115.0)
            $rp.El.Width = $d; $rp.El.Height = $d
            $rp.El.Opacity = [Math]::Max(0.0, (1.0 - $rp.Prog) * 0.72)
            [System.Windows.Controls.Canvas]::SetLeft($rp.El, 18.0 - ($d / 2.0))
            [System.Windows.Controls.Canvas]::SetTop($rp.El, ($ch / 2.0) - ($d / 2.0))
        }
    } elseif ($eff -eq "glass") {
        $script:glassShimmerX += 2.6
        if ($script:glassShimmerX -gt ($cw + 60.0)) { $script:glassShimmerX = -100.0 }
        [System.Windows.Controls.Canvas]::SetLeft($script:glassShimmer, $script:glassShimmerX)
        [System.Windows.Controls.Canvas]::SetTop($script:glassShimmer, 0)
    }
}

function Apply-WorkVisualStyle([bool]$isRunning) {
    $isDark = ((Get-ResolvedTheme) -eq "dark")
    if ($isRunning) {
        $eff = Resolve-EffectiveWorkTheme
        $script:activeEffWorkTheme = $eff

        # Toggle ambient layer visibility cleanly
        $visPart   = if ($eff -in @("ultra", "solar", "warp")) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $visAurora = if ($eff -eq "aurora") { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $visMatrix = if ($eff -eq "matrix") { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $visOcean  = if ($eff -eq "ocean")  { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        $visGlass  = if ($eff -eq "glass")  { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
        foreach ($pt in $script:ultraParticles) { $pt.El.Visibility = $visPart }
        foreach ($rb in $script:auroraRibbons)  { $rb.El.Visibility = $visAurora }
        foreach ($me in $script:matrixElements) { $me.Visibility = $visMatrix }
        $script:matrixScanBeam.Visibility = $visMatrix
        foreach ($rp in $script:oceanRipples)   { $rp.El.Visibility = $visOcean }
        $script:glassShimmer.Visibility = $visGlass

        $bg = New-Object System.Windows.Media.LinearGradientBrush
        $bg.StartPoint = New-Object System.Windows.Point(0, 0.5); $bg.EndPoint = New-Object System.Windows.Point(1, 0.5)
        $lg = New-Object System.Windows.Media.LinearGradientBrush
        $lg.StartPoint = New-Object System.Windows.Point(0, 0.5); $lg.EndPoint = New-Object System.Windows.Point(1, 0.5)
        $ag = New-Object System.Windows.Media.LinearGradientBrush
        $ag.StartPoint = New-Object System.Windows.Point(0, 0); $ag.EndPoint = New-Object System.Windows.Point(0, 1)

        $hov = $mainPill.IsMouseOver
        $ecgHov = $workEcgFrame.IsMouseOver

        switch ($eff) {
            "aurora" {
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#081424"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0D2A3A"), 0.48)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#15354A"), 0.78)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#1B2444"), 1.0)))
                $mainPill.BorderBrush = if ($hov) { New-Brush "#5EEAD4" } else { New-Brush "#2DD4BF" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#0D9488")
                $pillShadow.Opacity = if ($hov) { 0.44 } else { 0.28 }
                $workDot.Fill = New-Brush "#5EEAD4"; $workHalo.Fill = New-Brush "#5EEAD4"
                $workPhaseLbl.Foreground = New-Brush "#A5F3FC"; $workTimerTxt.Foreground = New-Brush "#FFFFFF"
                $workCostTxt.Foreground = New-Brush "#6EE7B7"; $workTokensTxt.Foreground = New-Brush "#F8FAFC"
                $workDotSep.Foreground = New-Brush "#67E8F9"; $workDiv2.Background = New-Brush "#44FFFFFF"; $workMiniQuotaTxt.Foreground = New-Brush "#CFFAFE"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#38000000" } else { New-Brush "#24000000" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#665EEAD4" } else { New-Brush "#335EEAD4" }
                $workEcgBaseLine.Stroke = New-Brush "#30FFFFFF"
                $workEcgHead.Fill = New-Brush "#5EEAD4"; $workEcgHeadGlow.Fill = New-Brush "#665EEAD4"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#6EE7B7"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#67E8F9"), 0.55)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#C4B5FD"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#485EEAD4"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#005EEAD4"), 1.0)))
            }
            "glass" {
                if ($isDark) {
                    $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#EE1E222B"), 0.0)))
                    $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E8161922"), 1.0)))
                    $mainPill.BorderBrush = if ($hov) { New-Brush "#60A5FA" } else { New-Brush "#3B4254" }
                    $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#3B82F6")
                    $pillShadow.Opacity = if ($hov) { 0.36 } else { 0.24 }
                    $workDot.Fill = New-Brush "#38BDF8"; $workHalo.Fill = New-Brush "#38BDF8"
                    $workPhaseLbl.Foreground = New-Brush "#94A3B8"; $workTimerTxt.Foreground = New-Brush "#F8FAFC"
                    $workCostTxt.Foreground = New-Brush "#34D399"; $workTokensTxt.Foreground = New-Brush "#FAFAFA"
                    $workDotSep.Foreground = New-Brush "#64748B"; $workDiv2.Background = New-Brush "#334155"; $workMiniQuotaTxt.Foreground = New-Brush "#94A3B8"
                    $workEcgFrame.Background = if ($ecgHov) { New-Brush "#2838BDF8" } else { New-Brush "#1838BDF8" }
                    $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#5538BDF8" } else { New-Brush "#2638BDF8" }
                    $workEcgBaseLine.Stroke = New-Brush "#28FFFFFF"
                } else {
                    $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F6FFFFFF"), 0.0)))
                    $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#ECF0F7FF"), 1.0)))
                    $mainPill.BorderBrush = if ($hov) { New-Brush "#60A5FA" } else { New-Brush "#BFDBFE" }
                    $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#3B82F6")
                    $pillShadow.Opacity = if ($hov) { 0.22 } else { 0.14 }
                    $workDot.Fill = New-Brush "#2563EB"; $workHalo.Fill = New-Brush "#3B82F6"
                    $workPhaseLbl.Foreground = New-Brush "#64748B"; $workTimerTxt.Foreground = New-Brush "#1D4ED8"
                    $workCostTxt.Foreground = New-Brush "#059669"; $workTokensTxt.Foreground = New-Brush "#0F172A"
                    $workDotSep.Foreground = New-Brush "#94A3B8"; $workDiv2.Background = New-Brush "#CBD5E1"; $workMiniQuotaTxt.Foreground = New-Brush "#64748B"
                    $workEcgFrame.Background = if ($ecgHov) { New-Brush "#1E3B82F6" } else { New-Brush "#123B82F6" }
                    $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#443B82F6" } else { New-Brush "#223B82F6" }
                    $workEcgBaseLine.Stroke = New-Brush "#2864748B"
                }
                $workEcgHead.Fill = New-Brush "#38BDF8"; $workEcgHeadGlow.Fill = New-Brush "#5538BDF8"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#3B82F6"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#10B981"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#383B82F6"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0010B981"), 1.0)))
            }
            "matrix" {
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#050E09"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#091C11"), 0.55)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#06120B"), 1.0)))
                $mainPill.BorderBrush = if ($hov) { New-Brush "#34D399" } else { New-Brush "#10B981" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#10B981")
                $pillShadow.Opacity = if ($hov) { 0.48 } else { 0.32 }
                $workDot.Fill = New-Brush "#34D399"; $workHalo.Fill = New-Brush "#10B981"
                $workPhaseLbl.Foreground = New-Brush "#6EE7B7"; $workTimerTxt.Foreground = New-Brush "#A7F3D0"
                $workCostTxt.Foreground = New-Brush "#34D399"; $workTokensTxt.Foreground = New-Brush "#ECFDF5"
                $workDotSep.Foreground = New-Brush "#059669"; $workDiv2.Background = New-Brush "#4410B981"; $workMiniQuotaTxt.Foreground = New-Brush "#6EE7B7"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#2610B981" } else { New-Brush "#1610B981" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#6634D399" } else { New-Brush "#3810B981" }
                $workEcgBaseLine.Stroke = New-Brush "#3810B981"
                $workEcgHead.Fill = New-Brush "#A7F3D0"; $workEcgHeadGlow.Fill = New-Brush "#7734D399"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#10B981"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#34D399"), 0.6)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#D1FAE5"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#4810B981"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0010B981"), 1.0)))
            }
            "solar" {
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#7C1D12"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#C2410C"), 0.45)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#EA580C"), 0.78)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F59E0B"), 1.0)))
                foreach ($pt in $script:ultraParticles) { $pt.El.Fill = New-Brush "#FEF08A" }
                $mainPill.BorderBrush = if ($hov) { New-Brush "#FDE68A" } else { New-Brush "#FBBF24" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#EA580C")
                $pillShadow.Opacity = if ($hov) { 0.50 } else { 0.34 }
                $workDot.Fill = New-Brush "#FEF08A"; $workHalo.Fill = New-Brush "#FDE68A"
                $workPhaseLbl.Foreground = New-Brush "#FFEDD5"; $workTimerTxt.Foreground = New-Brush "#FFFFFF"
                $workCostTxt.Foreground = New-Brush "#FEF08A"; $workTokensTxt.Foreground = New-Brush "#FFFFFF"
                $workDotSep.Foreground = New-Brush "#FDBA74"; $workDiv2.Background = New-Brush "#55FFFFFF"; $workMiniQuotaTxt.Foreground = New-Brush "#FFEDD5"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#38000000" } else { New-Brush "#26000000" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#66FEF08A" } else { New-Brush "#33FEF08A" }
                $workEcgBaseLine.Stroke = New-Brush "#38FFFFFF"
                $workEcgHead.Fill = New-Brush "#FFFFFF"; $workEcgHeadGlow.Fill = New-Brush "#77FEF08A"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FFFFFF"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FEF08A"), 0.55)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FDBA74"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#50FEF08A"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#00F59E0B"), 1.0)))
            }
            "ocean" {
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#061326"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0B2545"), 0.5)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0E3B5E"), 1.0)))
                $mainPill.BorderBrush = if ($hov) { New-Brush "#7DD3FC" } else { New-Brush "#38BDF8" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#0284C7")
                $pillShadow.Opacity = if ($hov) { 0.45 } else { 0.30 }
                $workDot.Fill = New-Brush "#38BDF8"; $workHalo.Fill = New-Brush "#38BDF8"
                $workPhaseLbl.Foreground = New-Brush "#BAE6FD"; $workTimerTxt.Foreground = New-Brush "#F0F9FF"
                $workCostTxt.Foreground = New-Brush "#7DD3FC"; $workTokensTxt.Foreground = New-Brush "#FFFFFF"
                $workDotSep.Foreground = New-Brush "#38BDF8"; $workDiv2.Background = New-Brush "#447DD3FC"; $workMiniQuotaTxt.Foreground = New-Brush "#BAE6FD"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#34000000" } else { New-Brush "#22000000" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#667DD3FC" } else { New-Brush "#3338BDF8" }
                $workEcgBaseLine.Stroke = New-Brush "#307DD3FC"
                $workEcgHead.Fill = New-Brush "#E0F2FE"; $workEcgHeadGlow.Fill = New-Brush "#6638BDF8"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#E0F2FE"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#38BDF8"), 0.55)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#34D399"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#4838BDF8"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0038BDF8"), 1.0)))
            }
            "warp" {
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0B1026"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#1E1B4B"), 0.42)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#312E81"), 0.74)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#2563EB"), 1.0)))
                foreach ($pt in $script:ultraParticles) { $pt.El.Fill = New-Brush "#E0F2FE" }
                $mainPill.BorderBrush = if ($hov) { New-Brush "#93C5FD" } else { New-Brush "#60A5FA" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#2563EB")
                $pillShadow.Opacity = if ($hov) { 0.48 } else { 0.32 }
                $workDot.Fill = New-Brush "#67E8F9"; $workHalo.Fill = New-Brush "#60A5FA"
                $workPhaseLbl.Foreground = New-Brush "#BFDBFE"; $workTimerTxt.Foreground = New-Brush "#FFFFFF"
                $workCostTxt.Foreground = New-Brush "#67E8F9"; $workTokensTxt.Foreground = New-Brush "#FFFFFF"
                $workDotSep.Foreground = New-Brush "#93C5FD"; $workDiv2.Background = New-Brush "#48FFFFFF"; $workMiniQuotaTxt.Foreground = New-Brush "#DBEAFE"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#38000000" } else { New-Brush "#26000000" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#6667E8F9" } else { New-Brush "#3360A5FA" }
                $workEcgBaseLine.Stroke = New-Brush "#38FFFFFF"
                $workEcgHead.Fill = New-Brush "#FFFFFF"; $workEcgHeadGlow.Fill = New-Brush "#7767E8F9"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FFFFFF"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#67E8F9"), 0.55)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#60A5FA"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#4867E8F9"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0060A5FA"), 1.0)))
            }
            default {
                # Ultra Violet Stardust
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#2563EB"), 0.0)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#5B46F6"), 0.42)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#8B5CF6"), 0.76)))
                $bg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#A855F7"), 1.0)))
                foreach ($pt in $script:ultraParticles) { $pt.El.Fill = New-Brush "#FFFFFF" }
                $mainPill.BorderBrush = if ($hov) { New-Brush "#C4B5FD" } else { New-Brush "#A78BFA" }
                $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#7C3AED")
                $pillShadow.Opacity = if ($hov) { if ($isDark) { 0.50 } else { 0.30 } } else { if ($isDark) { 0.42 } else { 0.24 } }
                $workDot.Fill = New-Brush "#FFFFFF"; $workHalo.Fill = New-Brush "#FFFFFF"
                $workPhaseLbl.Foreground = New-Brush "#E9D5FF"; $workTimerTxt.Foreground = New-Brush "#FFFFFF"
                $workCostTxt.Foreground = New-Brush "#A7F3D0"; $workTokensTxt.Foreground = New-Brush "#FFFFFF"
                $workDotSep.Foreground = New-Brush "#C4B5FD"; $workDiv2.Background = New-Brush "#55FFFFFF"; $workMiniQuotaTxt.Foreground = New-Brush "#E9D5FF"
                $workEcgFrame.Background = if ($ecgHov) { New-Brush "#38000000" } else { New-Brush "#26000000" }
                $workEcgFrame.BorderBrush = if ($ecgHov) { New-Brush "#55FFFFFF" } else { New-Brush "#30FFFFFF" }
                $workEcgBaseLine.Stroke = New-Brush "#38FFFFFF"
                $workEcgHead.Fill = New-Brush "#FFFFFF"; $workEcgHeadGlow.Fill = New-Brush "#66A7F3D0"
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FFFFFF"), 0.0)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#67E8F9"), 0.55)))
                $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#6EE7B7"), 1.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#55FFFFFF"), 0.0)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#286EE7B7"), 0.6)))
                $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#006EE7B7"), 1.0)))
            }
        }
        $ultraBgLayer.Background = $bg
        $workEcgLine.Stroke = $lg
        $workEcgArea.Fill = $ag
    } else {
        $workDot.Fill = New-Brush "#3B82F6"
        $workHalo.Fill = New-Brush "#3B82F6"
        $workPhaseLbl.Foreground = if ($isDark) { New-Brush "#A1A1AA" } else { New-Brush "#64748B" }
        $workTimerTxt.Foreground = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#059669" }
        $workCostTxt.Foreground  = if ($isDark) { New-Brush "#34D399" } else { New-Brush "#059669" }
        $workTokensTxt.Foreground = if ($isDark) { New-Brush "#FAFAFA" } else { New-Brush "#0F172A" }
        $workDotSep.Foreground = New-Brush "#94A3B8"
        $workDiv2.Background = if ($isDark) { New-Brush "#32323A" } else { New-Brush "#E2E8F0" }
        $workMiniQuotaTxt.Foreground = if ($isDark) { New-Brush "#71717A" } else { New-Brush "#94A3B8" }
        $workEcgFrame.Background = if ($isDark) { New-Brush "#183B82F6" } else { New-Brush "#103B82F6" }
        $workEcgFrame.BorderBrush = if ($isDark) { New-Brush "#243B82F6" } else { New-Brush "#1A3B82F6" }
        $workEcgBaseLine.Stroke = New-Brush "#2864748B"
        $workEcgHead.Fill = New-Brush "#34D399"
        $workEcgHeadGlow.Fill = New-Brush "#5534D399"
        $lg = New-Object System.Windows.Media.LinearGradientBrush
        $lg.StartPoint = New-Object System.Windows.Point(0, 0.5); $lg.EndPoint = New-Object System.Windows.Point(1, 0.5)
        $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#3B82F6"), 0.0)))
        $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#10B981"), 0.65)))
        $lg.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#34D399"), 1.0)))
        $workEcgLine.Stroke = $lg
        $ag = New-Object System.Windows.Media.LinearGradientBrush
        $ag.StartPoint = New-Object System.Windows.Point(0, 0); $ag.EndPoint = New-Object System.Windows.Point(0, 1)
        $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#453B82F6"), 0.0)))
        $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#2810B981"), 0.6)))
        $ag.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#0010B981"), 1.0)))
        $workEcgArea.Fill = $ag
    }
}

# 20fps (50ms) Live Waveform + Smooth Count-Up Tween + Multi-Skin Ambient Timer
$script:ecgTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ecgTimer.Interval = [TimeSpan]::FromMilliseconds(50)
$script:ecgTimer.Add_Tick({
    if ($script:workPhase -ne "running") { $script:ecgTimer.Stop(); return }
    $script:ecgFrameCount++
    if ($cfg.workTheme -eq "heat" -and (Resolve-EffectiveWorkTheme) -ne $script:activeEffWorkTheme) {
        Apply-WorkVisualStyle $true
    }
    Step-UltraParticles

    # Smooth count-up tween toward latest token & USD targets
    if ([Math]::Abs($script:targetTurnTokens - $script:dispTurnTokens) -gt 10.0) {
        $script:dispTurnTokens += ($script:targetTurnTokens - $script:dispTurnTokens) * 0.24
    } else {
        $script:dispTurnTokens = $script:targetTurnTokens
    }
    if ([Math]::Abs($script:targetTurnCostUsd - $script:dispTurnCostUsd) -gt 0.0002) {
        $script:dispTurnCostUsd += ($script:targetTurnCostUsd - $script:dispTurnCostUsd) * 0.24
    } else {
        $script:dispTurnCostUsd = $script:targetTurnCostUsd
    }
    $workTokensTxt.Text = Format-Tokens $script:dispTurnTokens
    $workCostTxt.Text   = Format-Currency $script:dispTurnCostUsd

    # Advance pulse FIFO buffer
    for ($i = 0; $i -lt ($script:ecgCapacity - 1); $i++) {
        $script:ecgSamples[$i] = $script:ecgSamples[$i + 1]
    }
    if ($script:ecgPulseQueue.Count -gt 0) {
        $nextVal = $script:ecgPulseQueue.Dequeue()
    } else {
        $mod = $script:ecgFrameCount % 24
        if ($mod -eq 0)     { $nextVal = 0.28 }
        elseif ($mod -eq 1) { $nextVal = 0.11 }
        elseif ($mod -eq 2) { $nextVal = 0.20 }
        else                { $nextVal = 0.16 }
    }
    $script:ecgSamples[$script:ecgCapacity - 1] = $nextVal
    if ($script:ecgHistory.Count -lt 2400) {
        [void]$script:ecgHistory.Add($nextVal)
        [void]$script:ecgCumHistory.Add($script:dispTurnTokens)
    }

    if ($cfg.ecgMode -eq "cumulative") {
        $cumCurve = Build-NormalizedCumulativeCurve 56
        Render-EcgToPaths $cumCurve $workEcgLine $workEcgArea 112.0 24.0 $true
    } else {
        Render-EcgToPaths $script:ecgSamples $workEcgLine $workEcgArea 112.0 24.0 $true
    }
})

function Format-WorkElapsed([int]$secs, [bool]$settled = $false) {
    if ($secs -lt 0) { $secs = 0 }
    $m = [int][Math]::Floor($secs / 60)
    $s = [int]($secs % 60)
    if ($settled) {
        if ($m -gt 0) { return "${m}m${s}s" }
        return "${s}s"
    }
    return "{0:D2}:{1:D2}" -f $m, $s
}

function Set-WorkPulse([bool]$active) {
    if (-not $active) {
        $workHalo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $workHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
        $workHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
        $workHalo.Opacity = 0
        return
    }
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(1150))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $sx = New-Object System.Windows.Media.Animation.DoubleAnimation(0.5, 1.6, $dur)
    $sx.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $sx.EasingFunction = $ease
    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.6, 0.0, $dur)
    $op.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $op.EasingFunction = $ease
    $workHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sx)
    $workHaloScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sx.Clone())
    $workHalo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
}

function Invoke-PillBounce {
    $kf = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame(1.0,  [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(0)))))
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame(1.028, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(110)))))
    $kf.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame(1.0,  [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(260)))))
    $mainPillScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $kf)
    $mainPillScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $kf.Clone())
}

# Settlement Popup animated open (translucent 0.78 peek or solid 0.99 focus) & animated close
$script:settleTargetOpacity = 0.78
$script:settleClosing = $false
function Set-SettleOpacity([double]$targetOp) {
    $script:settleTargetOpacity = $targetOp
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(150))
    $settleCard.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation($targetOp, $dur)))
}

function Open-SettlePopup([double]$targetOp = 0.78) {
    $script:settleClosing = $false
    $script:settleTargetOpacity = $targetOp
    $hoverPopup.IsOpen = $false
    $settlePopup.IsOpen = $true
}

function Close-SettlePopupAnimated {
    if (-not $settlePopup.IsOpen -or $script:settleClosing) { return }
    $script:settleClosing = $true
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(175))
    $backIn = New-Object System.Windows.Media.Animation.BackEase
    $backIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $backIn.Amplitude = 0.38
    $cubicIn = New-Object System.Windows.Media.Animation.CubicEase
    $cubicIn.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(165)))
    $op.EasingFunction = $cubicIn
    $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-7.0, $dur)
    $ty.EasingFunction = $backIn
    $sc = New-Object System.Windows.Media.Animation.DoubleAnimation(0.94, $dur)
    $sc.EasingFunction = $backIn
    $op.Add_Completed({
        if ($script:settleClosing) {
            $settlePopup.IsOpen = $false
            $script:settleClosing = $false
        }
    })
    $settleCard.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
    $settleCardY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    $settleCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sc)
    $settleCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sc.Clone())
}

$settlePopup.Add_Opened({
    $dur = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(220))
    $backOut = New-Object System.Windows.Media.Animation.BackEase
    $backOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $backOut.Amplitude = 0.32
    $cubicOut = New-Object System.Windows.Media.Animation.CubicEase
    $cubicOut.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $script:settleTargetOpacity, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(150)))
    $op.EasingFunction = $cubicOut
    $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-8.0, 0.0, $dur)
    $ty.EasingFunction = $backOut
    $sc = New-Object System.Windows.Media.Animation.DoubleAnimation(0.94, 1.0, $dur)
    $sc.EasingFunction = $backOut
    $settleCard.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
    $settleCardY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    $settleCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sc)
    $settleCardScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sc.Clone())
})

$script:settleLeaveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:settleLeaveTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$script:settleLeaveTimer.Add_Tick({
    $script:settleLeaveTimer.Stop()
    if ($script:workPhase -ne "settled") { return }
    if ($mainPill.IsMouseOver -or $settleCard.IsMouseOver) { return }
    if ($script:settlePeekRemaining -le 0.0) {
        Close-SettlePopupAnimated
    } else {
        Set-SettleOpacity 0.78
    }
})

$settleCard.Add_MouseEnter({
    $script:settleLeaveTimer.Stop()
    if ($settlePopup.IsOpen) { Set-SettleOpacity 0.99 }
})
$settleCard.Add_MouseLeave({
    $script:settleLeaveTimer.Stop()
    $script:settleLeaveTimer.Start()
})

function Populate-SettleReceipt($ct) {
    $l = Get-L
    $durTxt = Format-WorkElapsed $script:finalElapsedSec $true
    $steps = if ($null -ne $ct -and $ct.steps -gt 0) { [int]$ct.steps } else { 1 }
    $settleMetaTxt.Text = [string]::Format($l.settleSteps, $durTxt, $steps)

    $tok  = if ($null -ne $ct -and $null -ne $ct.tokens) { [double]$ct.tokens } else { 0.0 }
    $usd  = if ($null -ne $ct -and $null -ne $ct.costUsd) { [double]$ct.costUsd } else { 0.0 }
    $cac  = if ($null -ne $ct -and $null -ne $ct.cacheTokens) { [double]$ct.cacheTokens } else { 0.0 }
    $savU = if ($null -ne $ct -and $null -ne $ct.cacheSavedUsd) { [double]$ct.cacheSavedUsd } else { 0.0 }
    $peak = if ($null -ne $ct -and $null -ne $ct.peakTokens) { [double]$ct.peakTokens } else { 0.0 }

    $settleTokVal.Text  = Format-Tokens $tok
    $settleCostVal.Text = Format-Currency $usd
    $hitPct = if ($tok -gt 0) { "{0:F0}%" -f (100.0 * $cac / $tok) } else { "0%" }
    $savPart = if ($savU -gt 0) { " · $([string]::Format($l.fmtSaved, (Format-Currency $savU)))" } else { "" }
    $settleCacheVal.Text = "$hitPct$savPart"
    $spd = if ($script:finalElapsedSec -gt 0) { $tok / $script:finalElapsedSec } else { $tok }
    $settleSpeedVal.Text = "$(Format-Tokens $spd)/s"
    $settlePeakTxt.Text  = if ($peak -gt 0) { [string]::Format($l.settlePeak, (Format-Tokens $peak)) } else { "" }
    $settleFooterTxt.Text = [string]::Format($l.settleFooter, [int]$script:workSettleReturnSec)

    Render-EcgToPaths (Resample-ActiveHistory 56) $workEcgLine $workEcgArea 112.0 24.0 $false
    Render-EcgToPaths (Resample-ActiveHistory 80) $settleEcgLine $settleEcgArea 274.0 44.0 $false
}

# Two-phase choreographed morph timer (fade out old -> elastic bounce -> slide in new)
$script:pendingWorkPhase = ""
$script:morphSwapTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:morphSwapTimer.Interval = [TimeSpan]::FromMilliseconds(110)
$script:morphSwapTimer.Add_Tick({
    $script:morphSwapTimer.Stop()
    $target = $script:pendingWorkPhase
    $l = Get-L
    $isDark = ((Get-ResolvedTheme) -eq "dark")
    $durIn = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(180))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut

    if ($target -eq "idle") {
        $settlePopup.IsOpen = $false
        $script:ecgTimer.Stop()
        Set-WorkPulse $false
        $ultraBgLayer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(220)))))
        Apply-WorkVisualStyle $false
        $workPillContent.Visibility = [System.Windows.Visibility]::Collapsed
        $defaultPillContent.Visibility = [System.Windows.Visibility]::Visible
        Apply-QuotaPressure

        $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, $durIn); $op.EasingFunction = $ease
        $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-4.0, 0.0, $durIn); $ty.EasingFunction = $ease
        $defaultPillContent.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
        $defaultPillY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
        Invoke-PillBounce
        return
    }

    $defaultPillContent.Visibility = [System.Windows.Visibility]::Collapsed
    $workPillContent.Visibility = [System.Windows.Visibility]::Visible

    if ($target -eq "running") {
        $settlePopup.IsOpen = $false
        $workDot.Visibility = [System.Windows.Visibility]::Visible
        $workCheckTxt.Visibility = [System.Windows.Visibility]::Collapsed
        $workCountdownTrack.Visibility = [System.Windows.Visibility]::Collapsed
        $workEcgHead.Visibility = [System.Windows.Visibility]::Visible
        $workEcgHeadGlow.Visibility = [System.Windows.Visibility]::Visible
        $workPhaseLbl.Text = $l.workRunLbl
        $initSec = if ($script:turnStartUtc -gt [DateTime]::MinValue) { [int][Math]::Max(0, [Math]::Floor(([DateTime]::UtcNow - $script:turnStartUtc).TotalSeconds)) } else { 0 }
        $workTimerTxt.Text = Format-WorkElapsed $initSec $false
        Apply-WorkVisualStyle $true
        $ultraBgLayer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(0.96, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(240)))))
        Set-WorkPulse $true
        $script:ecgTimer.Start()
    } elseif ($target -eq "settled") {
        $script:ecgTimer.Stop()
        Set-WorkPulse $false
        $ultraBgLayer.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(240)))))
        Apply-WorkVisualStyle $false
        $workDot.Visibility = [System.Windows.Visibility]::Collapsed
        $workCheckTxt.Visibility = [System.Windows.Visibility]::Visible
        $workEcgHead.Visibility = [System.Windows.Visibility]::Collapsed
        $workEcgHeadGlow.Visibility = [System.Windows.Visibility]::Collapsed
        $workCountdownTrack.Visibility = [System.Windows.Visibility]::Visible
        $workPhaseLbl.Text = $l.workDoneLbl
        $workTimerTxt.Text = Format-WorkElapsed $script:finalElapsedSec $true
        $workTokensTxt.Text = Format-Tokens $script:targetTurnTokens
        $workCostTxt.Text   = Format-Currency $script:targetTurnCostUsd
        $mainPill.BorderBrush = if ($isDark) { New-Brush "#059669" } else { New-Brush "#6EE7B7" }
        $pillShadow.Color = [System.Windows.Media.ColorConverter]::ConvertFromString("#10B981")
        $pillShadow.Opacity = if ($isDark) { 0.32 } else { 0.16 }
        Populate-SettleReceipt $script:lastTurnObj
        $sc = New-Object System.Windows.Media.Animation.DoubleAnimation(0.5, 1.0, $durIn); $sc.EasingFunction = $ease
        $workCheckScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $sc)
        $workCheckScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $sc.Clone())
        $turnSteps = if ($null -ne $script:lastTurnObj -and $null -ne $script:lastTurnObj.steps) { [int]$script:lastTurnObj.steps } else { 0 }
        if ($turnSteps -ge 2 -and $window.Opacity -gt 0 -and -not $script:menuOpen -and -not $script:isDragging) {
            $initOp = if ($mainPill.IsMouseOver) { 0.99 } else { 0.78 }
            Open-SettlePopup $initOp
        } else {
            $script:settlePeekRemaining = 0.0
        }
    }

    $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, $durIn); $op.EasingFunction = $ease
    $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(5.0, 0.0, $durIn); $ty.EasingFunction = $ease
    $workPillContent.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
    $workPillY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    Invoke-PillBounce
})

function Set-WorkPhase([string]$phase) {
    $prev = $script:workPhase
    if ($prev -eq $phase) { return }
    $script:workPhase = $phase
    $script:pendingWorkPhase = $phase
    $script:morphSwapTimer.Stop()

    $durOut = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(105))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn

    if ($prev -eq "idle") {
        $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $durOut); $op.EasingFunction = $ease
        $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(-4.0, $durOut); $ty.EasingFunction = $ease
        $defaultPillContent.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
        $defaultPillY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    } else {
        if ($phase -eq "idle") { Close-SettlePopupAnimated }
        $op = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $durOut); $op.EasingFunction = $ease
        $ty = New-Object System.Windows.Media.Animation.DoubleAnimation(4.0, $durOut); $ty.EasingFunction = $ease
        $workPillContent.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $op)
        $workPillY.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $ty)
    }
    $script:morphSwapTimer.Start()
}

function Update-WorkModeFromState($d) {
    if (-not $cfg.workMode) {
        if ($script:workPhase -ne "idle") { Set-WorkPhase "idle" }
        return
    }
    $ct = $d.currentTurn
    if ($null -eq $ct -or -not $ct.id) { return }
    $script:lastTurnObj = $ct

    $fhPctTxt = if ($null -ne $d.fiveHour -and $null -ne $d.fiveHour.pct) { "5h $([int]$d.fiveHour.pct)%" } else { "5h --%" }
    $workMiniQuotaTxt.Text = $fhPctTxt

    $turnKey = "$($ct.convId)|$($ct.id)"
    $isRun = [bool]$ct.isRunning

    if (-not $script:seenInitialTurnKey) {
        $script:seenInitialTurnKey = $true
        $script:activeTurnKey = $turnKey
        $script:lastTurnTokens = if ($null -ne $ct.tokens) { [double]$ct.tokens } else { 0.0 }
        if (-not $isRun) { return }
    }

    $isNewPrompt = ($turnKey -ne $script:activeTurnKey)
    if ($isNewPrompt) {
        $script:activeTurnKey = $turnKey
        $script:lastTurnTokens = 0.0
        $script:settleElapsedSec = 0.0
        $script:settlePeekRemaining = 0.0
        Reset-EcgBuffer
        $script:turnStartUtc = if ($ct.startMs -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$ct.startMs).UtcDateTime } else { [DateTime]::UtcNow }
        Set-WorkPhase "running"
    } elseif ($isRun -and $script:workPhase -ne "running") {
        $script:settleElapsedSec = 0.0
        $script:settlePeekRemaining = 0.0
        Reset-EcgBuffer
        $script:turnStartUtc = if ($ct.startMs -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$ct.startMs).UtcDateTime } else { [DateTime]::UtcNow }
        Set-WorkPhase "running"
    }

    if ($script:workPhase -in @("running", "settled")) {
        $tTok = if ($null -ne $ct.tokens) { [double]$ct.tokens } else { 0.0 }
        $tUsd = if ($null -ne $ct.costUsd) { [double]$ct.costUsd } else { 0.0 }
        if ($script:workPhase -eq "running" -and $tTok -gt $script:lastTurnTokens) {
            Inject-EcgSpike ($tTok - $script:lastTurnTokens)
        }
        $script:lastTurnTokens = $tTok
        $script:targetTurnTokens = $tTok
        $script:targetTurnCostUsd = $tUsd
        if ($script:workPhase -eq "settled") {
            $script:dispTurnTokens = $tTok
            $script:dispTurnCostUsd = $tUsd
            $workTokensTxt.Text = Format-Tokens $tTok
            $workCostTxt.Text   = Format-Currency $tUsd
        }
    }

    if ($script:workPhase -eq "running" -and -not $isRun) {
        $elapsed = [int][Math]::Max(1, [Math]::Round(([DateTime]::UtcNow - $script:turnStartUtc).TotalSeconds))
        if (-not $isNewPrompt -or $elapsed -ge 3) {
            $script:finalElapsedSec = $elapsed
            $script:settleElapsedSec = 0.0
            $script:settlePeekRemaining = $script:workPeekSec
            Set-WorkPhase "settled"
        }
    }
}

# Context menu actions
$menuRefresh.Add_Click({ Start-DataFetch -Force })
foreach ($vKey in @($viewMenuMap.Keys)) {
    $vmi = $viewMenuMap[$vKey]
    $vmi.Tag = $vKey
    $vmi.Add_Click({
        param($sender, $e)
        $cfg.tokenView = [string]$sender.Tag
        Sync-ViewMenuChecks
        Save-OverlayConfig
        if ($null -ne $script:lastData) {
            Render-TokenDisplay $script:lastData -Animate
        }
    })
}
foreach ($langKey in @($langMenuMap.Keys)) {
    $mi = $langMenuMap[$langKey]
    $mi.Tag = $langKey
    $mi.Add_Click({
        param($sender, $e)
        $chosen = [string]$sender.Tag
        Apply-Language $chosen
        Save-OverlayConfig
        if ($null -ne $script:lastData) {
            Apply-StateJson ($script:lastData | ConvertTo-Json -Depth 6)
        }
    })
}
foreach ($tKey in @($themeMenuMap.Keys)) {
    $tmi = $themeMenuMap[$tKey]
    $tmi.Tag = $tKey
    $tmi.Add_Click({
        param($sender, $e)
        Apply-Theme ([string]$sender.Tag)
        Save-OverlayConfig
        if ($null -ne $script:lastData) {
            Apply-StateJson ($script:lastData | ConvertTo-Json -Depth 6)
        }
    })
}
$menuWorkMode.Add_Click({
    $cfg.workMode = [bool]$menuWorkMode.IsChecked
    Save-OverlayConfig
    if (-not $cfg.workMode -and $script:workPhase -ne "idle") {
        Set-WorkPhase "idle"
    }
})
foreach ($wtKey in @($workThemeMenuMap.Keys)) {
    $wtmi = $workThemeMenuMap[$wtKey]
    $wtmi.Tag = $wtKey
    $wtmi.Add_Click({
        param($sender, $e)
        $chosen = [string]$sender.Tag
        if ($chosen -in $script:ValidWorkThemes) {
            $cfg.workTheme = $chosen
            foreach ($k in @($workThemeMenuMap.Keys)) { $workThemeMenuMap[$k].IsChecked = ($k -eq $cfg.workTheme) }
            Save-OverlayConfig
            if ($script:workPhase -eq "running") {
                Apply-WorkVisualStyle $true
            }
        }
    })
}
$menuQuotaPressure.Add_Click({
    $cfg.quotaPressure = [bool]$menuQuotaPressure.IsChecked
    Save-OverlayConfig
    if ($script:workPhase -eq "idle") {
        Apply-QuotaPressure
    }
})
$menuNotify.Add_Click({
    $cfg.notifications = [bool]$menuNotify.IsChecked
    Save-OverlayConfig
})
$menuStartup.Add_Click({
    Set-StartupEnabled ([bool]$menuStartup.IsChecked)
})
$menuResetPos.Add_Click({
    $cfg.offsetRight = $defaultOffsetRight
    $cfg.offsetTop   = $defaultOffsetTop
    Save-OverlayConfig
})
$menuExit.Add_Click({
    $window.Close()
})

# Track Antigravity window & poll async node output
$script:tickCount = 0
$script:menuOpen = $false
$window.ContextMenu.Add_Opened({
    $script:menuOpen = $true
    $script:popupOpenTimer.Stop()
    $hoverPopup.IsOpen = $false
    $settlePopup.IsOpen = $false
})
$window.ContextMenu.Add_Closed({ $script:menuOpen = $false })

$script:targetHwnd = [IntPtr]::Zero
$script:ownedHwnd  = [IntPtr]::Zero
$trackTimer = New-Object System.Windows.Threading.DispatcherTimer
$trackTimer.Interval = [TimeSpan]::FromMilliseconds(150)
$trackTimer.Add_Tick({
    # Harvest async fetch result if ready
    if ($null -ne $script:fetchProc -and $script:fetchProc.HasExited) {
        try {
            $out = $script:fetchProc.StandardOutput.ReadToEnd()
            Apply-StateJson $out
        } catch {}
        try { $script:fetchProc.Dispose() } catch {}
        $script:fetchProc = $null
    }

    # Live 1s stopwatch + decoupled 5s auto-peek & 15s hover-pause countdown in Work Mode
    if ($script:workPhase -eq "running" -and $script:turnStartUtc -gt [DateTime]::MinValue) {
        $secNow = [int][Math]::Max(0, [Math]::Floor(([DateTime]::UtcNow - $script:turnStartUtc).TotalSeconds))
        $fmtNow = Format-WorkElapsed $secNow $false
        if ($workTimerTxt.Text -ne $fmtNow) { $workTimerTxt.Text = $fmtNow }
    } elseif ($script:workPhase -eq "settled") {
        $isHovered = ($mainPill.IsMouseOver -or $settleCard.IsMouseOver)
        # Hovering slows the countdown bar to a graceful 0.2x pace instead of freezing it completely
        $dt = if ($isHovered) { 0.03 } else { 0.15 }
        # Visual feedback when countdown bar slows down to 0.2x on hover (luminous amber-gold shimmer)
        if ($script:settleBarSlowVisual -ne $isHovered) {
            $script:settleBarSlowVisual = $isHovered
            $cb = New-Object System.Windows.Media.LinearGradientBrush
            $cb.StartPoint = New-Object System.Windows.Point(0, 0.5); $cb.EndPoint = New-Object System.Windows.Point(1, 0.5)
            if ($isHovered) {
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#F59E0B"), 0.0)))
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FCD34D"), 0.55)))
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#FEF08A"), 1.0)))
                $workCountdownTrack.Background = New-Brush "#30F59E0B"
            } else {
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#3B82F6"), 0.0)))
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#10B981"), 0.6)))
                $cb.GradientStops.Add((New-Object System.Windows.Media.GradientStop([System.Windows.Media.ColorConverter]::ConvertFromString("#34D399"), 1.0)))
                $workCountdownTrack.Background = New-Brush "#2010B981"
            }
            $workCountdownBar.Background = $cb
        }
        $script:settleElapsedSec += $dt
        if (-not $isHovered -and $script:settlePeekRemaining -gt 0.0) {
            $script:settlePeekRemaining = [Math]::Max(0.0, $script:settlePeekRemaining - 0.15)
            if ($script:settlePeekRemaining -le 0.0 -and $settlePopup.IsOpen) {
                Close-SettlePopupAnimated
            }
        }
        $remainSec = [Math]::Max(0.0, $script:workSettleReturnSec - $script:settleElapsedSec)
        $trackW = if ($workCountdownTrack.ActualWidth -gt 10) { $workCountdownTrack.ActualWidth } else { 280.0 }
        $workCountdownBar.Width = [Math]::Max(0.0, [Math]::Round($trackW * ($remainSec / $script:workSettleReturnSec), 1))
        $remInt = [int][Math]::Ceiling($remainSec)
        $settleFooterTxt.Text = [string]::Format((Get-L).settleFooter, $remInt)
        if ($remainSec -le 0.0) {
            Set-WorkPhase "idle"
        }
    }

    # Check every ~0.75s while running (5 * 150ms) or ~3s while idle (20 * 150ms)
    $script:tickCount++
    $pollThreshold = if ($script:workPhase -eq "running") { 5 } else { 20 }
    if ($script:tickCount -ge $pollThreshold) {
        $script:tickCount = 0
        if ($cfg.theme -eq "auto") {
            $curSysTheme = Get-SystemTheme
            if ($curSysTheme -ne $script:lastAppliedResolvedTheme) {
                Apply-Theme "auto"
                if ($null -ne $script:lastData) {
                    Apply-StateJson ($script:lastData | ConvertTo-Json -Depth 6)
                }
            }
        }
        $sig = Get-TranscriptSignature
        $idleSec = ([DateTime]::UtcNow - $script:lastFetchUtc).TotalSeconds
        if (($script:workPhase -eq "running") -or ($sig -ne $script:lastTranscriptSig) -or ($idleSec -ge $script:idleRefreshSeconds)) {
            Start-DataFetch
        }
    }

    if ($script:isDragging -or $script:menuOpen) { return }

    # Prefer foreground Antigravity window; otherwise keep tracking last visible Antigravity window
    $fg = [OverlayNative]::GetForegroundWindow()
    if ($fg -ne [IntPtr]::Zero -and $fg -ne $script:overlayHwnd) {
        [uint32]$fgPid = 0
        [void][OverlayNative]::GetWindowThreadProcessId($fg, [ref]$fgPid)
        if ($fgPid -gt 0) {
            try {
                $proc = [System.Diagnostics.Process]::GetProcessById([int]$fgPid)
                if ($proc.ProcessName -eq "Antigravity") {
                    $script:targetHwnd = $fg
                }
            } catch {}
        }
    }

    if ($script:targetHwnd -eq [IntPtr]::Zero -or -not [OverlayNative]::IsWindow($script:targetHwnd) -or -not [OverlayNative]::IsWindowVisible($script:targetHwnd)) {
        $script:targetHwnd = [OverlayNative]::FindAntigravityWindow()
    }

    if ($script:targetHwnd -eq [IntPtr]::Zero -or [OverlayNative]::IsIconic($script:targetHwnd) -or -not [OverlayNative]::IsWindowVisible($script:targetHwnd)) {
        if ($hoverPopup.IsOpen) { $hoverPopup.IsOpen = $false }
        if ($settlePopup.IsOpen) { $settlePopup.IsOpen = $false }
        if ($window.Opacity -gt 0) {
            $window.Opacity = 0
            $window.IsHitTestVisible = $false
            $window.Left = -10000
            $window.Top = -10000
        }
        return
    }

    if ($script:overlayHwnd -ne [IntPtr]::Zero -and $script:ownedHwnd -ne $script:targetHwnd) {
        try {
            [OverlayNative]::SetOwner($script:overlayHwnd, $script:targetHwnd)
            $script:ownedHwnd = $script:targetHwnd
        } catch {}
    }

    $rect = New-Object OverlayNative+RECT
    if (-not [OverlayNative]::TryGetFrameRect($script:targetHwnd, [ref]$rect)) { return }

    $scaleX = 1.0
    $scaleY = 1.0
    try {
        $src = [System.Windows.PresentationSource]::FromVisual($window)
        if ($null -ne $src -and $null -ne $src.CompositionTarget) {
            $m = $src.CompositionTarget.TransformToDevice
            if ($m.M11 -gt 0) { $scaleX = $m.M11 }
            if ($m.M22 -gt 0) { $scaleY = $m.M22 }
        } else {
            $d = [OverlayNative]::GetDpiForWindow($script:targetHwnd)
            if ($d -gt 0) { $scaleX = $d / 96.0; $scaleY = $d / 96.0 }
        }
    } catch {}

    $targetRightDip = $rect.Right / $scaleX
    $targetTopDip   = $rect.Top / $scaleY
    $script:lastTargetRightDip = $targetRightDip
    $script:lastTargetTopDip   = $targetTopDip

    $w = if ($window.ActualWidth -gt 0) { $window.ActualWidth } else { 320.0 }
    $newLeft = $targetRightDip - $cfg.offsetRight - $w
    $newTop  = $targetTopDip + $cfg.offsetTop

    if ([Math]::Abs($window.Left - $newLeft) -gt 0.5) { $window.Left = $newLeft }
    if ([Math]::Abs($window.Top - $newTop) -gt 0.5)   { $window.Top  = $newTop }

    if ($window.Opacity -lt 1) {
        $window.Opacity = 1
        $window.IsHitTestVisible = $true
    }
})

$window.Add_Closed({
    $trackTimer.Stop()
    $script:ecgTimer.Stop()
    $script:morphSwapTimer.Stop()
    $script:settleLeaveTimer.Stop()
    $script:popupOpenTimer.Stop()
    $script:popupCloseTimer.Stop()
    $script:notifyCleanupTimer.Stop()
    if ($null -ne $script:notifyIcon) {
        try { $script:notifyIcon.Visible = $false; $script:notifyIcon.Dispose() } catch {}
    }
    if ($null -ne $script:fetchProc -and -not $script:fetchProc.HasExited) {
        try { $script:fetchProc.Kill() } catch {}
    }
})

# Apply language, theme & preload cached state immediately before ShowDialog
Apply-Language $cfg.lang
Apply-Theme $cfg.theme
$window.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
$window.Left = -10000
$window.Top = -10000
$window.Opacity = 0
$window.IsHitTestVisible = $false
$lastStatePath = Join-Path $scriptDir "last-state.json"
if (Test-Path $lastStatePath) {
    try { Apply-StateJson (Get-Content $lastStatePath -Raw -Encoding UTF8) } catch {}
}
Start-DataFetch
$trackTimer.Start()
[void]$window.ShowDialog()
