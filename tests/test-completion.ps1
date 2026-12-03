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
$needle = '[void]$window.ShowDialog()'
if (-not $show.Contains($needle)) { throw 'ShowDialog replacement anchor missing.' }
$assertionBlock = @'
$timer.Stop()
Assert-Equal $ui.DayBox.Text ([string]$today.Day) 'Default displayed day stays today'
Assert-Equal $ui.TimeBox.Text ($today.AddHours(5).AddMinutes(5).ToString('HH:mm')) 'Displayed default time is five hours five minutes later'
Assert-Equal $state.Defaults.Target ($defaults.Target) 'Default future target is retained in GUI state'
Assert-Equal $state.Phase 'Idle' 'No countdown or worker started'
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
Write-Host ('PASS: {0} GUI default/completion checks; no window shown, countdown, backend, logging or message send.' -f $script:checks)
