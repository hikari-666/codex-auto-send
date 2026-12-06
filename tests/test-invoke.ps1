param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference = 'Stop'

# Only import the orchestration function. All UI, time and logging dependencies below are fakes.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
if ('CodexSendNative' -as [type]) { throw 'Run in a fresh PowerShell process so no real native helper can be used.' }
Add-Type -TypeDefinition @"
using System;
public static class CodexSendNative {
    public static bool IsLocked = false;
    public static bool Zoomed = true;
    public static bool Minimized = false;
    public static bool IsIconic(IntPtr handle) { return Minimized; }
    public static IntPtr Foreground = new IntPtr(123);
    public static bool Locked() { return IsLocked; }
    public static bool IsZoomed(IntPtr handle) { return Zoomed; }
    public static IntPtr GetForegroundWindow() { return Foreground; }
}
"@
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($SourcePath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Send' }, $true)
if (-not $definition) { throw 'Missing Invoke-Send function.' }
. ([scriptblock]::Create($definition.Extent.Text))

$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$script:checks = 0
function Assert-Equal($Actual, $Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw "$Name - expected [$Expected], got [$Actual]" }
    $script:checks++
}

$script:fakePattern = [pscustomobject]@{}
$script:fakePattern | Add-Member ScriptMethod Invoke {
    $script:invocations++
    if ($script:invokeThrows) { throw 'Simulated ambiguous dispatch failure.' }
}
$script:fakeButton = [pscustomobject]@{}
$script:fakeButton | Add-Member ScriptMethod TryGetCurrentPattern {
    param($PatternId, [ref]$Value)
    $Value.Value = $script:fakePattern
    return $true
}

function New-Snapshot([string]$State = 'Ready', [string]$Text = 'draft', [string]$Key = 'left') {
    [pscustomobject]@{ TestState = $State; Text = $Text; Key = $Key; Button = $script:fakeButton }
}
function Reset-Scenario([object[]]$Snapshots) {
    $script:snapshots = $Snapshots
    $script:readCalls = 0
    $script:windowCalls = 0
    $script:focusCalls = 0
    $script:invocations = 0
    $script:invokeThrows = $false
    $script:windowAvailable = $true
    $script:focusWorks = $true
    $script:sleepSeconds = @()
    $script:sleepMilliseconds = @()
    $script:clock = [datetime]'2026-12-03T04:00:00'
    [CodexSendNative]::IsLocked = $false
    [CodexSendNative]::Zoomed = $true
    [CodexSendNative]::Minimized = $false
    [CodexSendNative]::Foreground = [IntPtr]123
}
function Get-CodexWindow {
    $script:windowCalls++
    if ($script:windowAvailable) { return [pscustomobject]@{ MainWindowHandle = [IntPtr]123 } }
    return $null
}
function Focus-Codex($Handle) {
    $script:focusCalls++
    if ($script:focusWorks) { [CodexSendNative]::Minimized = $false }
    return $script:focusWorks
}
function Read-UI($Handle) {
    if ([CodexSendNative]::Minimized) { throw 'UI read happened before window restoration.' }
    $index = [Math]::Min($script:readCalls, $script:snapshots.Count - 1)
    $script:readCalls++
    return $script:snapshots[$index]
}
function Get-SendState([object[]]$Editors) {
    return [pscustomobject]@{ State = $Editors[0].TestState; Editor = $Editors[0] }
}
function Log($Message) { }
function Get-Date { return $script:clock }
function Start-Sleep([int]$Seconds, [int]$Milliseconds) {
    if ($PSBoundParameters.ContainsKey('Seconds')) { $script:sleepSeconds += $Seconds }
    if ($PSBoundParameters.ContainsKey('Milliseconds')) { $script:sleepMilliseconds += $Milliseconds }
    $script:clock = $script:clock.AddSeconds($Seconds).AddMilliseconds($Milliseconds)
}

Reset-Scenario @((New-Snapshot))
$script:windowAvailable = $false
$result = Invoke-Send
Assert-Equal $result.Code 2 'No window result'
Assert-Equal $script:windowCalls 2 'No window checks at most two rounds'
Assert-Equal $script:invocations 0 'No window cannot invoke'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'No window sleeps six seconds once'

Reset-Scenario @((New-Snapshot 'Unreadable'))
$result = Invoke-Send
Assert-Equal $result.Code 2 'Unreadable result'
Assert-Equal $script:readCalls 2 'Unreadable checks two rounds'
Assert-Equal $script:invocations 0 'Unreadable cannot invoke'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Unreadable sleeps once between rounds'

Reset-Scenario @((New-Snapshot 'Empty' ''))
$result = Invoke-Send
Assert-Equal $result.Code 0 'Empty result'
Assert-Equal $script:invocations 0 'Empty never invokes'
Assert-Equal $script:focusCalls 0 'Empty does not steal focus'
Assert-Equal $script:sleepSeconds.Count 0 'Empty does not retry'

Reset-Scenario @((New-Snapshot 'Ambiguous'))
$result = Invoke-Send
Assert-Equal $result.Code 2 'Multiple drafts result'
Assert-Equal $script:invocations 0 'Multiple drafts never invoke'
Assert-Equal $script:focusCalls 0 'Multiple drafts do not steal focus'

Reset-Scenario @((New-Snapshot))
$script:focusWorks = $false
$result = Invoke-Send
Assert-Equal $result.Code 2 'Foreground failure result'
Assert-Equal $script:focusCalls 2 'Foreground failure checks two rounds'
Assert-Equal $script:invocations 0 'Foreground failure never invokes'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Foreground failure waits once'

Reset-Scenario @((New-Snapshot), (New-Snapshot 'Ready' 'draft' 'right'))
$result = Invoke-Send
Assert-Equal $result.Code 2 'Changed target result'
Assert-Equal $script:invocations 0 'Changed target never invokes'
Assert-Equal $script:sleepSeconds.Count 0 'Changed target stops immediately'

Reset-Scenario @((New-Snapshot), (New-Snapshot 'Ready' 'edited draft'))
$result = Invoke-Send
Assert-Equal $result.Code 2 'Changed text result'
Assert-Equal $script:invocations 0 'Changed text never invokes'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::Foreground = [IntPtr]999
$result = Invoke-Send
Assert-Equal $result.Code 2 'Lost foreground result'
Assert-Equal $script:invocations 0 'Final foreground check blocks invocation'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::IsLocked = $true
$result = Invoke-Send
Assert-Equal $result.Code 2 'Locked desktop result'
Assert-Equal $script:invocations 0 'Locked desktop never invokes'
Assert-Equal $script:windowCalls 0 'Locked desktop stops before window lookup'

Reset-Scenario @((New-Snapshot))
$script:invokeThrows = $true
$result = Invoke-Send
Assert-Equal $result.Code 3 'Ambiguous invoke exception result'
Assert-Equal $result.Invoked $false 'Invoke exception cannot claim dispatch completed'
Assert-Equal $script:invocations 1 'Invoke exception cannot resend'
Assert-Equal $script:readCalls 2 'Invoke exception stops without second round'
Assert-Equal $script:sleepSeconds.Count 0 'Invoke exception does not retry'

Reset-Scenario @((New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
$result = Invoke-Send
Assert-Equal $result.Code 0 'Cleared draft result'
Assert-Equal $result.Invoked $true 'Cleared draft carries completed invocation'
Assert-Equal $script:invocations 1 'Cleared draft sent once'
Assert-Equal $script:readCalls 3 'Cleared draft verified'
Assert-Equal $script:sleepSeconds.Count 0 'Cleared draft does not retry'

Reset-Scenario @((New-Snapshot))
$result = Invoke-Send
Assert-Equal $result.Code 3 'Unconfirmed send result'
Assert-Equal $result.Invoked $true 'Returned invocation stays completed without duplicate send'
Assert-Equal $result.Message '发送操作已执行，本次任务已结束。' 'Completed invocation has neutral result text'
Assert-Equal $script:invocations 1 'Unconfirmed send cannot resend'
Assert-Equal $script:windowCalls 1 'Unconfirmed send does not start second round'
Assert-Equal $script:sleepSeconds.Count 0 'Unconfirmed send has no six-second retry'
Assert-Equal $script:sleepMilliseconds.Count 15 'Unconfirmed send observes state for six seconds'

Reset-Scenario @((New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
[CodexSendNative]::Minimized = $true
$result = Invoke-Send
Assert-Equal $result.Code 0 'Minimized sender restores before reading'
Assert-Equal ([CodexSendNative]::Minimized) $false 'Window restored'
Assert-Equal $script:focusCalls 2 'Restore and final foreground checks run'
Assert-Equal $script:invocations 1 'Restored window sends only once'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::Minimized = $true
$script:focusWorks = $false
$result = Invoke-Send
Assert-Equal $result.Code 2 'Failed restore stops after retry'
Assert-Equal $script:readCalls 0 'No UI read while minimized'
Assert-Equal $script:invocations 0 'Failed restore never sends'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Restore retry waits six seconds once'

[Console]::WriteLine(('PASS: {0} orchestration checks; all UI, time and sends were faked.' -f $script:checks))
