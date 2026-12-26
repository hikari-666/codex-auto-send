param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'codex全屏自动点击发送.cmd'))
$ErrorActionPreference = 'Stop'
$script:checks = 0
function Assert-Equal($Actual, $Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw ($Name + ': expected [' + $Expected + '], got [' + $Actual + ']') }
    $script:checks++
}
function Assert-OneClose($Ui) {
    Assert-Equal $Ui.CancelButton.Visibility ([System.Windows.Visibility]::Collapsed) 'Cancel action is absent after completion'
    Assert-Equal $Ui.StartButton.Content '关闭窗口' 'Only remaining action closes window'
    Assert-Equal $Ui.StartButton.Visibility ([System.Windows.Visibility]::Visible) 'Close action remains visible'
    Assert-Equal $Ui.StartButton.IsEnabled $true 'Close action remains enabled'
    Assert-Equal ([System.Windows.Controls.Grid]::GetColumnSpan($Ui.StartButton)) 3 'Close action spans the button row'
}
$tokens = $null
$errors = $null
$raw = [IO.File]::ReadAllText($SourcePath, [Text.Encoding]::UTF8)
$section = [regex]::Match($raw, '(?m)^:PSSCRIPT\r?$')
if (-not $section.Success) { throw 'Runtime script section missing.' }
$ast = [System.Management.Automation.Language.Parser]::ParseInput($raw.Substring($section.Index + $section.Length), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($definition in $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($definition.Name -ne 'Show-SenderWindow') { . ([scriptblock]::Create($definition.Extent.Text)) }
}
$script:quotaFixture = [pscustomobject]@{ ResetAt = (Get-Date).AddHours(2); Label = 'Test quota' }
function Get-CodexQuota { return $script:quotaFixture }
function Get-CodexCliPath { throw 'Forbidden CLI lookup in UI-only test.' }
function Read-CodexRateLimits { throw 'Forbidden account access in UI-only test.' }
function Log($Message) { }
function Initialize-Automation { }
if ('CodexSendNative' -as [type]) { throw 'Run in a fresh PowerShell process.' }
Add-Type 'public static class CodexSendNative { public static bool Locked() { return false; } }'
function New-DraftBinding { throw 'Drafts must not be read before the deadline' }
function Get-CodexWindow { throw 'Forbidden window lookup reached by UI-only test.' }
function Focus-Codex { throw 'Forbidden focus reached by UI-only test.' }
function Read-UI { throw 'Forbidden UI read reached by UI-only test.' }
function Invoke-Send { throw 'Forbidden send reached by UI-only test.' }
$log = 'mock-no-file'
$runId = 'ui-completion-self-check'
$definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Show-SenderWindow' }, $true)
$begin = $definition.Find({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'BeginInvoke' }, $true)
$wpf = $definition.Find({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Add-Type' }, $true)
Assert-Equal ($begin.Extent.StartOffset -lt $wpf.Extent.StartOffset) $true 'Fresh quota query begins before WPF initialization'
$show = $definition.Extent.Text
$tick = $definition.Find({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_Tick' }, $true)
if (-not $tick) { throw 'Countdown callback missing.' }
$show = $show.Replace($tick.Extent.Text, ('$state.TestTick = ' + $tick.Arguments[0].Extent.Text))
$needle = '[void]$window.ShowDialog()'
if (-not $show.Contains($needle)) { throw 'ShowDialog replacement anchor missing.' }
$assertionBlock = @'
$timer.Stop()
Assert-Equal $timer.Interval.TotalMilliseconds 50 'Loading polls ready results without the normal countdown delay'
Assert-Equal $state.Phase 'Loading' 'Window can appear before quota finishes'
Assert-Equal $ui.StartButton.IsEnabled $false 'No countdown starts while quota is loading'
Assert-Equal ($null -ne $state.QuotaWorker) $true 'Fresh quota read starts while the window is being built'
& $state.ApplyQuota $script:quotaFixture
$defaults = $state.Defaults
Assert-Equal $timer.Interval.TotalMilliseconds 150 'After quota loading the normal timer interval is restored'
$state.Phase = 'Loading'
$state.Edited.Clear()
$ui.TimeBox.Text = '17:42'
Assert-Equal $state.Edited.TimeBox $true 'Typing during quota loading is detected'
& $state.ApplyQuota $script:quotaFixture
Assert-Equal $ui.TimeBox.Text '17:42' 'Background result never overwrites manual typing'
$ui.DayBox.Text = $defaults.DayText
$ui.TimeBox.Text = $defaults.TimeText
$state.Edited.Clear()

Assert-Equal $ui.DayBox.Text ([string]$state.Defaults.Target.Day) 'Displayed day matches quota target'
Assert-Equal $ui.TimeBox.Text (Get-DefaultSchedule $today $script:quotaFixture).TimeText 'Displayed default time comes from quota reset plus buffer'
Assert-Equal $state.Defaults.Target ($defaults.Target) 'Default future target is retained in GUI state'
Assert-Equal $state.Phase 'Idle' 'No countdown or worker started'
$originalDay = $ui.DayBox.Text
$originalTime = $ui.TimeBox.Text
$click = [System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent)
$ui.StartButton.RaiseEvent($click)
Assert-Equal $state.Phase 'Waiting' 'Start goes straight to the countdown'
Assert-Equal $state.Worker $null 'Starting does not query drafts'
Assert-Equal $state.Control.DraftCount 0 'No start-time draft count'
Assert-Equal $ui.StatusDetail.Text.Contains('最新草稿') $true 'Waiting explains live draft selection'
Assert-Equal $ui.StatusTitle.Text.Contains('份') $false 'Waiting never claims a fixed list'
Assert-Equal $ui.StartButton.Content '重新填写' 'Waiting exposes re-entry action'
Assert-Equal $ui.StartButton.IsEnabled $true 'Re-entry action remains enabled'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Idle' 'Re-entry revokes the original plan'
Assert-Equal $state.Target $null 'Revoked plan has no target'
Assert-Equal $state.Worker $null 'Re-entry needs no draft worker'
Assert-Equal $ui.DayBox.IsEnabled $true 'Day can be edited again'
Assert-Equal $ui.TimeBox.IsEnabled $true 'Time can be edited again'
Assert-Equal $ui.DayBox.Text $originalDay 'Re-entry preserves day'
Assert-Equal $ui.TimeBox.Text $originalTime 'Re-entry preserves time'
$state.Target = (Get-Date).AddMinutes(-1)
& $state.TestTick
Assert-Equal $state.Worker $null 'Revoked deadline cannot start background sending'
Assert-Equal $state.Phase 'Idle' 'Revoked deadline stays idle'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Worker $null 'Rescheduling still reads no drafts'
Assert-Equal $state.Phase 'Waiting' 'Filled form can schedule again'
Assert-Equal $state.Target $defaults.Target 'Rescheduled plan uses displayed target'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
$ui.DayBox.IsEnabled = $false
$ui.TimeBox.IsEnabled = $false
& $state.Finish 3 '旧消息尚未确认草稿清空' $true
Assert-Equal $ui.StatusTitle.Text '✓  本次任务已结束' 'Dispatched action has an ended title'
Assert-Equal $ui.StatusTitle.Foreground.Color.ToString() '#FF96DCC1' 'Dispatched action has green status'
Assert-Equal $ui.StatusDetail.Text '发送操作已执行，本次任务已结束。' 'Dispatched action does not expose stale uncertainty text'
Assert-OneClose $ui
& $state.Finish 3 '发送尚未调用。' $false
Assert-Equal $ui.StatusTitle.Text '本次任务已停止' 'Uninvoked uncertain result is not claimed as sent'
Assert-Equal $ui.StatusDetail.Text '发送尚未调用。' 'Uninvoked result retains its real reason'
Assert-OneClose $ui
& $state.Finish 2 '准备失败，本次未发送。' $false
Assert-Equal $ui.StatusTitle.Text '本次任务已停止' 'Preparation failure remains stopped'
Assert-Equal $ui.StatusDetail.Text '准备失败，本次未发送。' 'Preparation failure remains clear'
Assert-OneClose $ui
& $state.Finish 2 '到点没有可发送的草稿，本次未发送。' $false
Assert-Equal $ui.StatusTitle.Text '本次任务已停止' 'Missing draft never looks like success'
Assert-Equal $ui.StatusDetail.Text.Contains('本次未发送') $true 'Missing draft message remains clear'
Assert-OneClose $ui
Assert-Equal $state.Worker $null 'No worker remains'
Assert-Equal $state.Runspace $null 'No background runspace remains'
'@
$show = $show.Replace($needle, $assertionBlock)
. ([scriptblock]::Create($show))
$exitCode = Show-SenderWindow
Assert-Equal $exitCode 2 'Missing draft is not a successful send'
function New-DraftBinding { throw 'Synthetic missing draft' }
$rejected = @'
$timer.Stop()
& $state.ApplyQuota $script:quotaFixture
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Waiting' 'Scheduling without a draft is allowed'
Assert-Equal $state.Worker $null 'No draft worker until due'
$state.Target = (Get-Date).AddSeconds(-1)
& $state.TestTick
$until = (Get-Date).AddSeconds(5)
while ($state.Phase -eq 'Running' -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 25; & $state.TestTick }
Assert-Equal $state.Phase 'Done' 'Empty deadline finishes without sending'
Assert-Equal $state.ExitCode 2 'No-draft outcome'
Assert-Equal $ui.StatusDetail.Text 'Synthetic missing draft' 'Reason shown only when due'
Assert-OneClose $ui
'@
$testWindow = $definition.Extent.Text.Replace($tick.Extent.Text, ('$state.TestTick = ' + $tick.Arguments[0].Extent.Text))
. ([scriptblock]::Create($testWindow.Replace($needle, $rejected)))
[void](Show-SenderWindow)

# Exercise the bundled input fields and actual click handlers with a fixed local clock.
$dateChecks = @'
$timer.Stop()
& $state.ApplyQuota ([pscustomobject]@{ResetAt=[datetime]'2026-12-27T02:11:30';Label='5h'})
Assert-Equal $ui.NowText.Text.StartsWith('2026-12-26') $true 'Header uses local time, not target date'
Assert-Equal $ui.DayBox.Text '27' 'Input matches tomorrow in the preview'
Assert-Equal $ui.MonthText.Text '2026-12 · 明天' 'Date is clearly marked as tomorrow'
Assert-Equal $ui.TimeBox.Text '02:13' 'Rounded quota time'
Assert-Equal $ui.TargetText.Text '默认目标  2026-12-27  02:13:00' 'Preview names the exact date'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Target ([datetime]'2026-12-27T02:13:00') 'Start schedules the date shown'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
$ui.TimeBox.Text = '22:00'
Assert-Equal $ui.TargetText.Text '计划目标  2026-12-27  22:00:00' 'Editing just the time refreshes preview'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Target ([datetime]'2026-12-27T22:00:00') 'Changed time does not jump back to today'
$state.TestNow = [datetime]'2026-12-27T00:01:00'
& $state.TestTick
Assert-Equal $ui.NowText.Text.StartsWith('2026-12-27') $true 'Header moves to the new day at midnight'
Assert-Equal $ui.NowText.Text.EndsWith('00:01') $true 'Current time keeps ticking'
Assert-Equal $ui.DayBox.Text '27' 'Clock updates never move the target'
Assert-Equal $ui.MonthText.Text '2026-12 · 今天' 'Tomorrow becomes today without changing the target'
Assert-Equal $ui.Countdown.Text '21:59:00' 'Countdown uses the selected local date'
Assert-Equal $state.Worker $null 'No draft queries during date changes'
'@
$calendarWindow = $testWindow.Replace('Get-Date', '$state.TestNow').Replace('$today = $state.TestNow', '$state.TestNow = [datetime]''2026-12-26T21:56:00''; $today = $state.TestNow')
. ([scriptblock]::Create($calendarWindow.Replace($needle, $dateChecks)))
[void](Show-SenderWindow)

$yearChecks = @'
$timer.Stop()
$state.TestNow = [datetime]'2026-12-31T23:00:00'
& $state.ApplyQuota ([pscustomobject]@{ResetAt=[datetime]'2026-12-31T23:58:01';Label='5h'})
Assert-Equal $ui.MonthText.Text '2027-01 · 明天' 'Year and month follow rounded midnight'
Assert-Equal $ui.DayBox.Text '1' 'January 1 displayed'
Assert-Equal $ui.TimeBox.Text '00:00' 'Midnight displayed'
$ui.TimeBox.Text = '00:15'
Assert-Equal $ui.TargetText.Text '计划目标  2027-01-01  00:15:00' 'New year survives editing minutes'
$ui.DayBox.Text = '31'
Assert-Equal $ui.MonthText.Text '2026-12 · 今天' 'Manual today changes the month label too'
Assert-Equal $ui.TargetText.Text.Contains('明天') $true 'Past time explains confirmation'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Target ([datetime]'2027-01-01T00:15:00') 'Confirmed rollover scheduled'
Assert-Equal $ui.DayBox.Text '1' 'Accepted tomorrow is written into the field'
Assert-Equal $ui.MonthText.Text '2027-01 · 明天' 'Confirmed month written back'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
$ui.TimeBox.Text = '00:20'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Target ([datetime]'2027-01-01T00:20:00') 'Re-entry keeps the confirmed year'
Assert-Equal $state.Worker $null 'No real worker started'
'@
$confirm = $definition.Find({param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Value -eq 'Show' -and $n.Extent.Text.Contains('确认日期')}, $true)
if (-not $confirm) { throw 'Confirmation hook missing' }
$calendarWindow = $calendarWindow.Replace($confirm.Extent.Text, '[System.Windows.MessageBoxResult]::Yes')
. ([scriptblock]::Create($calendarWindow.Replace($needle, $yearChecks)))
[void](Show-SenderWindow)

$editChecks = @'
$timer.Stop()
$state.TestNow = [datetime]'2026-12-31T21:00:00'
$ui.TimeBox.Text = '22:00'
& $state.ApplyQuota ([pscustomobject]@{ResetAt=[datetime]'2027-01-02T12:09:00';Label='Weekly'})
Assert-Equal $ui.TimeBox.Text '22:00' 'Background result preserves the typed time'
Assert-Equal $ui.DayBox.Text '2' 'Untouched day gets the weekly reset date'
Assert-Equal $ui.MonthText.Text '2027-01 · 后天' 'Relative date spans New Year'
$ui.DayBox.Text = '31'
Assert-Equal $ui.TargetText.Text '计划目标  2026-12-31  22:00:00' 'Earlier date in current month is selectable'
$state.TestNow = [datetime]'2027-01-01T00:01:00'
& $state.TestTick
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Idle' 'Stale December 31 must not silently turn into January 31'
Assert-Equal $state.Target $null 'A stale preview cannot start a plan'
Assert-Equal $ui.ErrorText.Text.Contains('已经过去') $true 'Expired date is explained'
$ui.DayBox.Text = '2'
Assert-Equal $ui.TargetText.Text '计划目标  2027-01-02  22:00:00' 'Correcting the date restores preview'
Assert-Equal $ui.ErrorText.Text.Trim() '' 'Old error clears on edit'
'@
. ([scriptblock]::Create($calendarWindow.Replace($needle, $editChecks)))
[void](Show-SenderWindow)

function New-DraftBinding { [pscustomobject]@{ Key = 'live-editor'; RowKey = '' } }
function Invoke-Send($Binding, $Target) {
    if ($Binding.Key -ne 'live-editor' -or $Target -isnot [datetime]) { throw 'Worker lost binding or target' }
    [pscustomobject]@{ Code = 0; Invoked = $true; Message = 'Synthetic invocation' }
}
$dispatch = @'
$timer.Stop()
& $state.ApplyQuota $script:quotaFixture
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Waiting' 'Immediately waiting'
Assert-Equal $state.Worker $null 'No synthetic editor read at start'
$state.Target = (Get-Date).AddSeconds(-1)
& $state.TestTick
$until = (Get-Date).AddSeconds(5)
while ($state.Phase -eq 'Running' -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 25; & $state.TestTick }
Assert-Equal $state.Phase 'Done' 'Mock worker completed'
Assert-Equal $state.Control.DraftCount 1 'One live draft discovered at the deadline'
Assert-Equal $ui.StatusDetail.Text '发送操作已执行，本次任务已结束。' 'Worker received a live editor'
Assert-OneClose $ui
'@
. ([scriptblock]::Create($testWindow.Replace($needle, $dispatch)))
[void](Show-SenderWindow)

function New-DraftBinding([ref]$Excluded) {
    $Excluded.Value = 1
    foreach ($key in 'a','b','c') { [pscustomobject]@{ Key = $key; Title = 'private title' } }
}
function Invoke-Send($Binding, $Target, $Control) {
    if (-not $Binding.Key -or -not $Control) { throw 'Missing batch state' }
    [pscustomobject]@{ Code = 0; Invoked = $true; AttemptedAt = Get-Date; Message = 'Mock call' }
}
$batch = @'
$timer.Stop()
& $state.ApplyQuota $script:quotaFixture
foreach ($attempt in 1,2) {
    $ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
    Assert-Equal $state.Phase 'Waiting' 'One click starts without review'
    Assert-Equal $state.Worker $null 'No draft inspection while waiting'
    Assert-Equal $state.Control.DraftCount 0 'Nothing counted before deadline'
    Assert-Equal $ui.StatusDetail.Text.Contains('private title') $false 'No chat list'
    Assert-Equal $ui.ErrorText.Text.Trim() '' 'No early exclusion notice'
    if ($attempt -eq 1) {
        $ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
        Assert-Equal $state.Target $null 'Re-entry cancels the schedule'
        Assert-Equal $ui.ErrorText.Text.Trim() '' 'Re-enter clears exclusion count'
    }
}
$state.Target = (Get-Date).AddSeconds(-1)
& $state.TestTick
Assert-Equal $state.Phase 'Running' 'All targets reach a single dispatch worker'
Assert-Equal $ui.CancelButton.IsEnabled $true 'Can stop later sends'
Assert-Equal $ui.CancelButton.Content '停止后续' 'Batch cancellation label'
$until = (Get-Date).AddSeconds(5)
while ($state.Phase -eq 'Running' -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 25; & $state.TestTick }
Assert-Equal $state.Phase 'Done' 'Mock batch finished'
Assert-Equal $state.Worker $null 'Batch worker released'
'@
$batchDone = @'

Assert-Equal $state.Control.DraftCount 3 'All live targets found at dispatch'
Assert-Equal $ui.ErrorText.Text.Contains('1 份') $true 'Exclusions counted after discovery'
Assert-Equal $ui.StatusTitle.Text.Contains('3 份') $true 'Executed count in title'
Assert-Equal $ui.StatusDetail.Text '发送操作已执行，本次任务已结束。' 'Batch success message'
Assert-OneClose $ui
'@
. ([scriptblock]::Create($testWindow.Replace($needle, ($batch + $batchDone))))
Assert-Equal (Show-SenderWindow) 0 'Batch exits cleanly'

function Invoke-Send($Binding, $Target, $Control) {
    $deadline = (Get-Date).AddSeconds(2)
    while (-not $Control.Stop -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 20 }
    if (-not $Control.Stop) { throw 'Stop did not reach worker' }
    [pscustomobject]@{ Code = 2; Abort = $true; Message = 'Mock stop' }
}
$stopClick = @'
while ($state.Control.DraftCount -eq 0 -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 10 }
$ui.CancelButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Control.Stop $true 'Stop request shared with batch'
Assert-Equal $ui.CancelButton.IsEnabled $false 'No duplicate stop request'
'@
$stopDone = @'

Assert-Equal $ui.StatusDetail.Text.Contains('已停止后续发送') $true 'Stopped batch message'
Assert-Equal $ui.StatusDetail.Text.Contains('跳过 3 份') $true 'Remaining count visible'
Assert-OneClose $ui
'@
$pollWorker = 'while ($state.Phase -eq ''Running'''
$stopBatch = $batch.Replace($pollWorker, $stopClick + [Environment]::NewLine + $pollWorker)
. ([scriptblock]::Create($testWindow.Replace($needle, ($stopBatch + $stopDone))))
Assert-Equal (Show-SenderWindow) 2 'Stop exits without full success'
$script:quotaFixture = $null
$missingAssertions = @'
$timer.Stop()
& $state.ApplyQuota $null
Assert-Equal $ui.TimeBox.Text '' 'Missing quota leaves time blank'
Assert-Equal ($ui.TimeHint.Text.Contains('手动填写')) $true 'Missing quota has a visible explanation'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Idle' 'Empty manual time cannot arm a countdown'
Assert-Equal $state.Target $null 'Missing quota produces no target'
Assert-Equal ($ui.ErrorText.Text.Contains('手动填写')) $true 'Start asks for manual time'
Assert-Equal $ui.TimeBox.IsEnabled $true 'Manual time remains editable'
Assert-Equal $state.Worker $null 'No automatic send starts without a time'
'@
$missingShow = $definition.Extent.Text.Replace($needle, $missingAssertions)
. ([scriptblock]::Create($missingShow))
[void](Show-SenderWindow)

$asyncAssertions = @'
$timer.Stop()
Assert-Equal $state.Phase 'Loading' 'Early quota work never arms a countdown'
Assert-Equal ($null -ne $state.QuotaWorker) $true 'Background runspace already created before rendering'
$limit=(Get-Date).AddSeconds(4)
while($state.Phase -eq 'Loading' -and (Get-Date) -lt $limit){
    Start-Sleep -Milliseconds 20
    & $state.TestTick
}
Assert-Equal $state.Phase 'Idle' 'Asynchronous completion returns to editable form'
Assert-Equal $state.Defaults.Message.Contains('Test quota') $true 'Only synthetic quota result applied'
Assert-Equal $ui.TimeBox.Text $state.Defaults.TimeText 'Asynchronous result fills the default time'
Assert-Equal $ui.StartButton.IsEnabled $true 'Start enabled after background completion'
Assert-Equal $state.QuotaWorker $null 'Quota PowerShell disposed'
Assert-Equal $state.QuotaRunspace $null 'Quota runspace disposed'
Assert-Equal $state.QuotaAsync $null 'Quota job handle cleared'

'@
function Get-CodexQuota { [pscustomobject]@{ ResetAt = (Get-Date).AddHours(2); Label = 'Test quota' } }
$asyncShow = $definition.Extent.Text.Replace($tick.Extent.Text, ('$state.TestTick = ' + $tick.Arguments[0].Extent.Text))
$asyncShow = $asyncShow.Replace($needle, $asyncAssertions)
. ([scriptblock]::Create($asyncShow))
[void](Show-SenderWindow)


$cancelAssertions = @'
$timer.Stop()
Assert-Equal ($null -ne $state.QuotaWorker) $true 'Closing test owns a background quota worker'
$script:cancelWorker = $state.QuotaWorker
$script:cancelRunspace = $state.QuotaRunspace
'@
function Get-CodexQuota { Start-Sleep -Seconds 20; return $null }
$cancelShow = $definition.Extent.Text.Replace($needle, $cancelAssertions)
. ([scriptblock]::Create($cancelShow))
$cancelClock = [Diagnostics.Stopwatch]::StartNew()
[void](Show-SenderWindow)
Assert-Equal ($cancelClock.ElapsedMilliseconds -lt 5000) $true 'Closing never waits for the slow quota result'
Assert-Equal $script:cancelWorker.InvocationStateInfo.State ([System.Management.Automation.PSInvocationState]::Stopped) 'Closing stops the owned quota pipeline'
Assert-Equal $script:cancelRunspace.RunspaceStateInfo.State ([System.Management.Automation.Runspaces.RunspaceState]::Closed) 'Closing disposes the owned quota runspace'


# A WPF load failure must still stop the already-running quota job.
$failureHook = @'
$script:failedWorker = $state.QuotaWorker
$script:failedRunspace = $state.QuotaRunspace
throw 'Synthetic WPF load failure'
'@
$failedShow = $definition.Extent.Text.Replace('Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase', $failureHook)
. ([scriptblock]::Create($failedShow))
$failedAsExpected = $false
try { [void](Show-SenderWindow) } catch { $failedAsExpected = ($_.Exception.Message -eq 'Synthetic WPF load failure') }
Assert-Equal $failedAsExpected $true 'Synthetic WPF failure reached the lifecycle finally'
Assert-Equal $script:failedWorker.InvocationStateInfo.State ([System.Management.Automation.PSInvocationState]::Stopped) 'WPF failure stops its early quota pipeline'
Assert-Equal $script:failedRunspace.RunspaceStateInfo.State ([System.Management.Automation.Runspaces.RunspaceState]::Closed) 'WPF failure disposes its early quota runspace'

# Inspect the bundled WPF surface without opening the desktop or starting a countdown.
$layoutChecks = @'
$timer.Stop()
& $state.ApplyQuota $script:quotaFixture
$view = $window.FindName('Viewport')
$panel = $window.FindName('Hero')
Assert-Equal $window.FindName('Backdrop').IsHitTestVisible $false 'Artwork never intercepts input'
Assert-Equal $ui.StartButton.IsDefault $true 'Enter still activates the primary action'
foreach ($size in @([Windows.Size]::new(604,598), [Windows.Size]::new(664,648), [Windows.Size]::new(1440,900))) {
    $window.Content.Measure($size)
    $window.Content.Arrange([Windows.Rect]::new($size))
    $window.Content.UpdateLayout()
    Assert-Equal $view.ScrollableWidth 0 'No horizontal clipping'
    Assert-Equal $view.ScrollableHeight 0 'All actions visible at supported sizes'
    Assert-Equal ($ui.StartButton.ActualHeight -ge 44) $true 'Primary action remains usable'
    Assert-Equal ($ui.DayBox.ActualWidth -gt 150) $true 'Day field readable'
    Assert-Equal ($ui.TimeBox.ActualWidth -gt 200) $true 'Time field readable'
    if ($expectGlass) {
        Assert-Equal ($null -ne $glass) $true 'Embedded renderer loaded'
        $glass.Refresh()
        foreach ($name in 'Clock','Hero','Policy','DayBox','TimeBox','StartButton','CancelButton') {
            $node = $window.FindName($name)
            $material = if ($node -is [Windows.Controls.TextBox] -or $node -is [Windows.Controls.Button]) {
                $node.Template.FindName('Glass', $node)
            } else { $node }
            $lens = $material.Template.FindName('PART_Lens', $material)
            Assert-Equal $material.IsHitTestVisible $false "$name material ignores clicks"
            Assert-Equal ($lens.Background -is [Windows.Media.ImageBrush]) $true "$name has sampled artwork"
            Assert-Equal $lens.Background.IsFrozen $true "$name reuses a frozen lens"
            Assert-Equal $lens.Background.ImageSource.PixelWidth ([int][math]::Ceiling($lens.ActualWidth)) "$name resized with its host"
        }
    } else {
        Assert-Equal $glass $null 'Static mode works without the renderer'
        Assert-Equal ($window.FindName('Backdrop').Opacity -lt 1) $true 'Static backdrop is subdued'
    }
}
Assert-Equal $state.Phase 'Idle' 'Changing the layout never starts a plan'
Assert-Equal $state.Worker $null 'No draft worker created'
'@
$expectGlass = -not [System.Windows.SystemParameters]::HighContrast
$withLayout = $testWindow.Replace($needle, $layoutChecks)
. ([scriptblock]::Create($withLayout))
[void](Show-SenderWindow)
$expectGlass = $false
$noGlass = $withLayout.Replace('if (-not [System.Windows.SystemParameters]::HighContrast)', 'if ($false)')
. ([scriptblock]::Create($noGlass))
[void](Show-SenderWindow)

# Rendering a preview is intentionally local-only, with no early quota query.
$previewHook = @'
Assert-Equal $state.QuotaWorker $null 'Preview rendering never creates a quota worker'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
'@
$previewShow = $definition.Extent.Text.Replace('Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase', $previewHook)
. ([scriptblock]::Create($previewShow))
$previewPath = Join-Path $PSScriptRoot ('.tmp\preview-' + [guid]::NewGuid().ToString('N') + '.png')
[void][IO.Directory]::CreateDirectory((Split-Path $previewPath -Parent))
Assert-Equal (Show-SenderWindow -PreviewPath $previewPath) 0 'Preview still returns without account access'
Assert-Equal ((Get-Item -LiteralPath $previewPath).Length -gt 1000) $true 'Preview contains rendered artwork'

Write-Host ('PASS: {0} GUI default/completion checks; no visible UI, real account, system automation, log or message send.' -f $script:checks)
