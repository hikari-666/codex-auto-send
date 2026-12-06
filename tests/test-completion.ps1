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
function Log($Message) { }
function Initialize-Automation { throw 'Forbidden real automation path reached by UI-only test.' }
function Get-CodexWindow { throw 'Forbidden window lookup reached by UI-only test.' }
function Focus-Codex { throw 'Forbidden focus reached by UI-only test.' }
function Read-UI { throw 'Forbidden UI read reached by UI-only test.' }
function Invoke-Send { throw 'Forbidden send reached by UI-only test.' }
$log = 'mock-no-file'
$runId = 'ui-completion-self-check'
$definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Show-SenderWindow' }, $true)
$show = $definition.Extent.Text
$tick = $definition.Find({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_Tick' }, $true)
if (-not $tick) { throw 'Countdown callback missing.' }
$show = $show.Replace($tick.Extent.Text, ('$state.TestTick = ' + $tick.Arguments[0].Extent.Text))
$needle = '[void]$window.ShowDialog()'
if (-not $show.Contains($needle)) { throw 'ShowDialog replacement anchor missing.' }
$assertionBlock = @'
$timer.Stop()
Assert-Equal $ui.DayBox.Text ([string]$today.Day) 'Default displayed day stays today'
Assert-Equal $ui.TimeBox.Text (Get-DefaultSchedule $today $script:quotaFixture).TimeText 'Displayed default time comes from quota reset plus buffer'
Assert-Equal $state.Defaults.Target ($defaults.Target) 'Default future target is retained in GUI state'
Assert-Equal $state.Phase 'Idle' 'No countdown or worker started'
$originalDay = $ui.DayBox.Text
$originalTime = $ui.TimeBox.Text
$click = [System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent)
$ui.StartButton.RaiseEvent($click)
Assert-Equal $state.Phase 'Waiting' 'Start creates a waiting plan'
Assert-Equal $ui.StartButton.Content '重新填写' 'Waiting exposes re-entry action'
Assert-Equal $ui.StartButton.IsEnabled $true 'Re-entry action remains enabled'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
Assert-Equal $state.Phase 'Idle' 'Re-entry revokes the original plan'
Assert-Equal $state.Target $null 'Revoked plan has no target'
Assert-Equal $ui.DayBox.IsEnabled $true 'Day can be edited again'
Assert-Equal $ui.TimeBox.IsEnabled $true 'Time can be edited again'
Assert-Equal $ui.DayBox.Text $originalDay 'Re-entry preserves day'
Assert-Equal $ui.TimeBox.Text $originalTime 'Re-entry preserves time'
$state.Target = (Get-Date).AddMinutes(-1)
& $state.TestTick
Assert-Equal $state.Worker $null 'Revoked deadline cannot start background sending'
Assert-Equal $state.Phase 'Idle' 'Revoked deadline stays idle'
$ui.StartButton.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Button]::ClickEvent))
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
& $state.Finish 0 '没有待发送草稿，本次未发送。' $false
Assert-Equal $ui.StatusTitle.Text '✓  本次任务已结束' 'Empty no-op ends normally'
Assert-Equal $ui.StatusDetail.Text '没有待发送草稿，本次未发送。' 'Empty no-op does not claim an invocation'
Assert-OneClose $ui
Assert-Equal $state.Worker $null 'No worker was created'
Assert-Equal $state.Runspace $null 'No background runspace was created'
'@
$show = $show.Replace($needle, $assertionBlock)
. ([scriptblock]::Create($show))
$exitCode = Show-SenderWindow
Assert-Equal $exitCode 0 'UI-only test returned final no-op result'
$script:quotaFixture = $null
$missingAssertions = @'
$timer.Stop()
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

Write-Host ('PASS: {0} GUI default/completion checks; no window shown, countdown, backend, logging or message send.' -f $script:checks)
