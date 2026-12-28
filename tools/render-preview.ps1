# Windows PowerShell 5.1, STA. Render a synthetic New Year's Eve countdown without opening a window.
[CmdletBinding()]
param(
    [string]$OutputPath,
    [ValidateSet('Dark','Light')][string]$Theme = 'Dark',
    [ValidateSet('Waiting','Idle')][string]$Phase = 'Waiting',
    [ValidateRange(320, 1600)][int]$Width = 664,
    [ValidateRange(260, 1000)][int]$Height = 648,
    [ValidateRange(96, 192)][int]$Dpi = 144
)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Use Windows PowerShell with -STA.' }
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml
$root = Split-Path -Parent $PSScriptRoot
if (!$OutputPath) {
    $OutputPath = Join-Path $root $(if ($Theme -eq 'Light') { 'assets\sender-window-preview-light.png' } else { 'assets\sender-window-preview.png' })
}
# Extract only the packaged markup, logo bytes and visual renderer. Never execute the launcher or its GUI entry.
$package = [IO.File]::ReadAllText((Join-Path $root 'codex全屏自动点击发送.cmd'))
function Get-Fragment([string]$Pattern) {
    $match = [regex]::Match($package, $Pattern)
    if (!$match.Success) { throw 'Visual fragment not found in package. Rebuild with tools/build.ps1.' }
    $match.Groups['data'].Value
}
$markup = Get-Fragment '(?ms)^\s*\[xml\]\$markup = @''\r?\n(?<data><Window\b.*?</Window>)\r?\n''@'
$logo = Get-Fragment "FromBase64String\('(?<data>[A-Za-z0-9+/=]+)'\)"
$window = [Windows.Markup.XamlReader]::Parse($markup)
$icon = $window.Resources['SenderIcon'].Clone()
$stream = [IO.MemoryStream]::new([Convert]::FromBase64String($logo))
try {
    $bitmap = [Windows.Media.Imaging.BitmapFrame]::Create($stream, 'PreservePixelFormat', 'OnLoad')
} finally { $stream.Dispose() }
foreach ($drawing in $icon.Drawing.Children) {
    if ($drawing -is [Windows.Media.ImageDrawing]) { $drawing.ImageSource = $bitmap }
}
$window.FindName('AppIcon').Source = $icon
@{
    NowText = '2026-12-31  星期四     22:30'; MonthText = '2027-01 · 明天'; DayBox = '1'; TimeBox = '01:30'
    TimeHint = '5 小时额度将在 01:29 刷新，已预留 1 分钟。'; StatusTitle = '倒计时中'; Countdown = '03:00:00'
    TargetText = '目标  2027-01-01  01:30:00'; StatusDetail = '到点依次发送各聊天的最新草稿，空草稿自动跳过。'
}.GetEnumerator() | ForEach-Object { $window.FindName($_.Key).Text = $_.Value }
if ($Phase -eq 'Waiting') {
    $window.FindName('DayBox').IsEnabled = $false
    $window.FindName('TimeBox').IsEnabled = $false
    $window.FindName('StartButton').Content = '重新填写'
} else {
    $window.FindName('Countdown').Text = '00:00:00'
    $window.FindName('StatusTitle').Text = '等待设置时间'
    $window.FindName('TargetText').Text = '默认目标  2027-01-01  01:30:00'
    $window.FindName('StatusDetail').Text = '额度已在后台读取；确认时间后即可开始。'
}
if (!('CodexAutoSend.LiquidGlass' -as [type])) {
        $glass = Get-Fragment '(?ms)-TypeDefinition @''\r?\n(?<data>// Adapted from BackdropCapture.+?namespace CodexAutoSend.+?)\r?\n''@ -ErrorAction Stop'
        $refs = @('System.dll','System.Core.dll','System.Xaml.dll',[Windows.Window].Assembly.Location,
            [Windows.Media.Visual].Assembly.Location,[Windows.DependencyObject].Assembly.Location)
        Add-Type -ReferencedAssemblies $refs -TypeDefinition $glass
    }

[CodexAutoSend.SenderTheme]::Apply($window, $Theme -eq 'Dark')
$window.FindName('Theme' + $Theme).IsChecked = $true
$window.Content.Measure([Windows.Size]::new($Width,$Height))
$window.Content.Arrange([Windows.Rect]::new(0,0,$Width,$Height))
$window.Content.UpdateLayout()
if (![Windows.SystemParameters]::HighContrast) {
    $controls = [Windows.Controls.Control[]]@('Clock','Hero','DayBox','TimeBox','Policy','StartButton','CancelButton' | ForEach-Object { $window.FindName($_) })
    $lens = [CodexAutoSend.LiquidGlass]::new($window, $window.FindName('Backdrop'), $controls)
    $lens.Refresh()
} else { $window.FindName('Backdrop').Opacity = 0.35 }
# Commit deferred brush updates before sampling the off-screen visual.
$window.Content.UpdateLayout()
[void][Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{})
$frame = [Windows.Media.Imaging.RenderTargetBitmap]::new([int][Math]::Ceiling($Width*$Dpi/96), [int][Math]::Ceiling($Height*$Dpi/96),
    $Dpi, $Dpi, [Windows.Media.PixelFormats]::Pbgra32)
$frame.Render($window.Content)
$png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
$png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($frame))
$file = [IO.File]::Create($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath))
try { $png.Save($file) } finally { $file.Dispose() }
Write-Output ("Rendered {0} × {1}: {2}" -f $frame.PixelWidth, $frame.PixelHeight, $OutputPath)
