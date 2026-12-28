# Pure/off-screen appearance regression. No launcher, account, real HWND or SourceInitialized.
[CmdletBinding()]
param([string]$SourcePath)
$ErrorActionPreference = 'Stop'
if (!$SourcePath) { $SourcePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'codex全屏自动点击发送.cmd' }
$script:Checks = 0
function Assert-True($Value,[string]$What) {
    if (!$Value) { throw $What }
    $script:Checks++
}
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml
$raw = [IO.File]::ReadAllText($SourcePath)
$markup = [regex]::Match($raw,'(?ms)^\s*\[xml\]\$markup = @''\r?\n(?<data><Window\b.*?</Window>)\r?\n''@')
$renderer = [regex]::Match($raw,'(?ms)-TypeDefinition @''\r?\n(?<data>// Adapted from BackdropCapture.+?namespace CodexAutoSend.+?)\r?\n''@ -ErrorAction Stop')
Assert-True ($markup.Success -and $renderer.Success) 'Bundled visual fragments missing'
$refs = @('System.dll','System.Core.dll','System.Xaml.dll',[Windows.Window].Assembly.Location,
    [Windows.Media.Visual].Assembly.Location,[Windows.DependencyObject].Assembly.Location)
Add-Type -ReferencedAssemblies $refs -TypeDefinition $renderer.Groups['data'].Value
$window = [Windows.Markup.XamlReader]::Parse($markup.Groups['data'].Value)
$day = $window.FindName('DayBox'); $time = $window.FindName('TimeBox'); $countdown = $window.FindName('Countdown')
$start = $window.FindName('StartButton'); $status = $window.FindName('StatusTitle'); $cancel = $window.FindName('CancelButton')
Assert-True ($window.FindName('ThemeSystem').IsChecked) 'Default theme is not System'
foreach($systemDark in @($false,$true)) {
    Assert-True ([CodexAutoSend.SenderTheme]::ResolveDark('System',$systemDark) -eq $systemDark) 'System choice must follow OS'
    Assert-True ([CodexAutoSend.SenderTheme]::ResolveDark('Invalid',$systemDark) -eq $systemDark) 'Invalid preference must fall back to System'
    Assert-True ([CodexAutoSend.SenderTheme]::ResolveDark('Dark',$systemDark)) 'Dark override'
    Assert-True (![CodexAutoSend.SenderTheme]::ResolveDark('Light',$systemDark)) 'Light override'
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ('sender-theme-test-' + [guid]::NewGuid().ToString('N'))
$p = Join-Path $dir 'ui-theme.txt'
try {
    Assert-True (([CodexAutoSend.SenderTheme]::LoadPreference($p)) -eq 'System') 'Missing file fallback'
    foreach ($choice in 'Light','Dark','System','Invalid') {
        [CodexAutoSend.SenderTheme]::SavePreference($p,$choice)
        Assert-True (([CodexAutoSend.SenderTheme]::LoadPreference($p)) -eq [CodexAutoSend.SenderTheme]::NormalizePreference($choice)) 'Preference round trip'
    }
    [IO.File]::WriteAllText($p,'not-a-theme')
    Assert-True (([CodexAutoSend.SenderTheme]::LoadPreference($p)) -eq 'System') 'Invalid file fallback'
} finally {
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p }
    if (Test-Path -LiteralPath $dir) { [IO.Directory]::Delete($dir) }
}
$day.Text='19'; $time.Text='09:37'; $day.IsEnabled=$false; $time.IsEnabled=$false
$countdown.Text='03:12:07'; $start.Content='重新填写'; $status.Text='倒计时中'
$controls = [Windows.Controls.Control[]]@('Clock','Hero','DayBox','TimeBox','Policy','StartButton','CancelButton' | ForEach-Object { $window.FindName($_) })
$glass = [CodexAutoSend.LiquidGlass]::new($window,$window.FindName('Backdrop'),$controls)
function Layout {
    $window.Content.Measure([Windows.Size]::new(664,648))
    $window.Content.Arrange([Windows.Rect]::new(0,0,664,648))
    $window.Content.UpdateLayout()
    [void][Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{})
}
$priorColor = $null
foreach ($dark in @($true,$false,$true)) {
    [CodexAutoSend.SenderTheme]::Apply($window,$dark)
    Layout
    Assert-True ($day.Text -eq '19' -and $time.Text -eq '09:37' -and !$day.IsEnabled -and !$time.IsEnabled) 'Theme reset the input state'
    Assert-True ($countdown.Text -eq '03:12:07' -and $start.Content -eq '重新填写' -and $start.IsDefault) 'Theme changed countdown or action'
    $color = $window.Background.Color
    if ($null -ne $priorColor) { Assert-True ($color -ne $priorColor) 'Theme palette did not change' }
    $priorColor = $color
    if (![Windows.SystemParameters]::HighContrast) {
        $glass.Refresh(); Layout
        $material = $start.Template.FindName('Glass',$start)
        $lens = $material.Template.FindName('PART_Lens',$material)
        $glint = $material.Template.FindName('PART_Glint',$material)
        $bevel = $material.Template.FindName('PART_ButtonBevel',$material)
        Assert-True ($lens.Background -is [Windows.Media.ImageBrush] -and $lens.Background.IsFrozen) 'Button lens must sample artwork'
        Assert-True ($glint.BorderBrush -is [Windows.Media.RadialGradientBrush]) 'Button pointer glint missing'
        Assert-True ($bevel.Visibility -eq [Windows.Visibility]::Visible) 'Button bevel missing'
    }
}
# Completion role is dynamic too; it need not touch the schedule to change themes.
$status.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,'StatusComplete')
[CodexAutoSend.SenderTheme]::Apply($window,$true); Layout
Assert-True ($status.Foreground.Color.ToString() -eq '#FF96DCC1') 'Dark completed status'
[CodexAutoSend.SenderTheme]::Apply($window,$false); Layout
Assert-True ($status.Foreground.Color.ToString() -eq '#FF17694F') 'Light completed status'
Write-Host "$script:Checks appearance checks passed"
