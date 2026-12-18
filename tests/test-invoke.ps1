param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference = 'Stop'

# Only import orchestration and pure identity helpers. All UI, time and logging dependencies below are fakes.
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
foreach ($name in 'Invoke-Send','Get-BoundDraft','Test-DraftBinding','Invoke-DraftBatch') {
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    if (-not $definition) { throw "Missing function: $name" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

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
    $script:target = $script:clock
    $script:binding = [pscustomobject]@{ Handle = [IntPtr]123; ProcessId = 33; Key = 'left'; Title = 'original'; RowKey = 'row-key' }
    $script:navigations = 0
    $script:otherChat = $false
    $script:rowKey = 'row-key'
    $script:duplicate = $false
    $script:navFails = $false
    $script:logLines = @()
    $script:catalog = $null
    $script:storedReads = 0
    $script:conflictOnRead = 0
    $script:uriCalls = 0
    [CodexSendNative]::IsLocked = $false
    [CodexSendNative]::Zoomed = $true
    [CodexSendNative]::Minimized = $false
    [CodexSendNative]::Foreground = [IntPtr]123
}
function Get-CodexWindow {
    $script:windowCalls++
    if ($script:windowAvailable) { return [pscustomobject]@{ MainWindowHandle = [IntPtr]123; Id = 33 } }
    return $null
}
function Focus-Codex($Handle) {
    $script:focusCalls++
    if ($script:focusWorks) { [CodexSendNative]::Minimized = $false }
    return $script:focusWorks
}
function Read-UI($Handle) {
    if ([CodexSendNative]::Minimized -or -not $script:focusCalls) { throw 'UI read happened before foreground check.' }
    $index = [Math]::Min($script:readCalls, $script:snapshots.Count - 1)
    $script:readCalls++
    return $script:snapshots[$index]
}
function Get-SendState([object[]]$Editors) {
    $editor = if ($Editors[0].TestState -in 'Ready', 'Retry') { $Editors[0] } else { $null }
    return [pscustomobject]@{ State = $Editors[0].TestState; Editor = $editor }
}
function Read-Chat($Handle, $Wanted) {
    if ($script:duplicate) { throw 'Ambiguous title' }
    $current = if ($script:otherChat) { 'other' } else { 'original' }
    [pscustomobject]@{ Title = $current; RowKey = $script:rowKey; Row = $script:row }
}
$script:nav = [pscustomobject]@{}
$script:nav | Add-Member ScriptMethod Invoke {
    $script:navigations++
    if (-not $script:navFails) { $script:otherChat = $false }
}
$script:row = [pscustomobject]@{ Current = [pscustomobject]@{ IsEnabled = $true } }
$script:row | Add-Member ScriptMethod GetCurrentPattern { param($Id) $script:nav }
function Get-LocalDraft {
    $script:storedReads++
    if ($script:storedReads -eq $script:conflictOnRead) { throw 'multiple' }
    return $script:catalog
}
function Open-BoundThread([guid]$Thread) {
    if ($Thread -ne $script:binding.Thread) { throw 'unbound' }
    $script:uriCalls++
    $script:otherChat = $false
}
function Invoke-TestPlan { Invoke-Send $script:binding $script:target }
function Log($Message) { $script:logLines += $Message }
function Get-Date { return $script:clock }
function Start-Sleep([int]$Seconds, [int]$Milliseconds) {
    if ($PSBoundParameters.ContainsKey('Seconds')) { $script:sleepSeconds += $Seconds }
    if ($PSBoundParameters.ContainsKey('Milliseconds')) { $script:sleepMilliseconds += $Milliseconds }
    $script:clock = $script:clock.AddSeconds($Seconds).AddMilliseconds($Milliseconds)
}

Reset-Scenario @((New-Snapshot))
$script:windowAvailable = $false
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'No window result'
Assert-Equal $script:windowCalls 2 'No window checks at most two rounds'
Assert-Equal $script:invocations 0 'No window cannot invoke'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'No window sleeps six seconds once'

Reset-Scenario @((New-Snapshot 'Unreadable'))
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Unreadable result'
Assert-Equal $script:readCalls 2 'Unreadable checks two rounds'
Assert-Equal $script:invocations 0 'Unreadable cannot invoke'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Unreadable sleeps once between rounds'

Reset-Scenario @((New-Snapshot 'Empty' ''))
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Empty is not successful after binding'
Assert-Equal $script:invocations 0 'Empty never invokes'
Assert-Equal $script:focusCalls 2 'Foreground before both draft reads'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Blank is checked twice'

Reset-Scenario @((New-Snapshot 'Ambiguous'))
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Multiple drafts result'
Assert-Equal $script:invocations 0 'Multiple drafts never invoke'
Assert-Equal $script:focusCalls 1 'Ambiguity stops after the first focused inspection'

Reset-Scenario @((New-Snapshot))
$script:focusWorks = $false
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Foreground failure result'
Assert-Equal $script:focusCalls 2 'Foreground failure checks two rounds'
Assert-Equal $script:invocations 0 'Foreground failure never invokes'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Foreground failure waits once'

Reset-Scenario @((New-Snapshot), (New-Snapshot 'Ready' 'draft' 'right'))
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Changed target result'
Assert-Equal $script:invocations 0 'Changed target never invokes'
Assert-Equal $script:sleepSeconds.Count 0 'Changed target stops immediately'

Reset-Scenario @((New-Snapshot), (New-Snapshot 'Ready' 'edited draft'), (New-Snapshot 'Empty' ''))
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Edits in the same composer are fine'
Assert-Equal $script:invocations 1 'Invoke once on the latest draft'
Assert-Equal $script:storedReads 0 'Visible draft needs no stored content check'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::Foreground = [IntPtr]999
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Lost foreground result'
Assert-Equal $script:invocations 0 'Final foreground check blocks invocation'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::IsLocked = $true
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Locked desktop result'
Assert-Equal $script:invocations 0 'Locked desktop never invokes'
Assert-Equal $script:windowCalls 0 'Locked desktop stops before window lookup'

Reset-Scenario @((New-Snapshot))
$script:invokeThrows = $true
$result = Invoke-TestPlan
Assert-Equal $result.Code 3 'Ambiguous invoke exception result'
Assert-Equal $result.Invoked $false 'Invoke exception cannot claim dispatch completed'
Assert-Equal $script:invocations 1 'Invoke exception cannot resend'
Assert-Equal $script:readCalls 2 'Invoke exception stops without second round'
Assert-Equal $script:sleepSeconds.Count 0 'Invoke exception does not retry'

Reset-Scenario @((New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Cleared draft result'
Assert-Equal $result.Invoked $true 'Cleared draft carries completed invocation'
Assert-Equal $script:invocations 1 'Cleared draft sent once'
Assert-Equal $script:readCalls 2 'Read only before invocation'
Assert-Equal $script:sleepSeconds.Count 0 'Cleared draft does not retry'

Reset-Scenario @((New-Snapshot))
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'A returned send call needs no post-click text check'
Assert-Equal $result.Invoked $true 'Returned invocation stays completed without duplicate send'
Assert-Equal $result.Message '发送操作已执行，本次任务已结束。' 'Completed invocation has neutral result text'
Assert-Equal $script:invocations 1 'Unconfirmed send cannot resend'
Assert-Equal $script:windowCalls 1 'Unconfirmed send does not start second round'
Assert-Equal $script:sleepSeconds.Count 0 'Unconfirmed send has no six-second retry'
Assert-Equal @($script:sleepMilliseconds | Where-Object { $_ -eq 400 }).Count 0 'No wait for the composer to clear'

Reset-Scenario @((New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
[CodexSendNative]::Minimized = $true
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Minimized sender restores before reading'
Assert-Equal ([CodexSendNative]::Minimized) $false 'Window restored'
Assert-Equal $script:focusCalls 1 'Restore once before reading'
Assert-Equal $script:invocations 1 'Restored window sends only once'

Reset-Scenario @((New-Snapshot))
[CodexSendNative]::Minimized = $true
$script:focusWorks = $false
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Failed restore stops after retry'
Assert-Equal $script:readCalls 0 'No UI read while minimized'
Assert-Equal $script:invocations 0 'Failed restore never sends'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'Restore retry waits six seconds once'


Reset-Scenario @((New-Snapshot 'Unreadable' ''), (New-Snapshot 'Empty' '' 'other'), (New-Snapshot 'Ready' 'draft' 'rehydrated'), (New-Snapshot 'Ready' 'draft' 'rehydrated'), (New-Snapshot 'Empty' '' 'rehydrated'))
$script:otherChat = $true
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Cold tree followed by different empty chat recovers'
Assert-Equal $script:navigations 1 'Navigate original row once'
Assert-Equal $script:invocations 1 'Recovered draft submitted once'
Assert-Equal ($script:sleepSeconds -join ',') '6' 'One six-second gap'
Assert-Equal (($script:logLines -join '|') -match 'original|draft|row-key') $false 'No title, text or row key in log'

Reset-Scenario @((New-Snapshot 'Empty' ''), (New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Transiently blank input recovers'
Assert-Equal $script:invocations 1 'Transiently blank input only sends once'
Assert-Equal $script:navigations 0 'Same chat never navigates'

foreach ($failure in 'changedRow','duplicate','noRow','otherDraft','failedNavigation','swappedEditor','wrongHandle','wrongProcess','expired','missingKey','lostForeground') {
    Reset-Scenario @((New-Snapshot 'Empty' '' 'other'), (New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
    $script:otherChat = $true
    switch ($failure) {
        'changedRow' { $script:rowKey = 'different' }
        'duplicate' { $script:duplicate = $true }
        'noRow' { $script:binding.RowKey = '' }
        'otherDraft' { $script:snapshots = @((New-Snapshot 'Ready' 'draft' 'other')) }
        'failedNavigation' { $script:navFails = $true }
        'swappedEditor' { $script:snapshots[2].Key = 'other-editor' }
        'wrongHandle' { $script:binding.Handle = [intptr]456 }
        'wrongProcess' { $script:binding.ProcessId = 34 }
        'expired' { $script:target = $script:clock.AddSeconds(-61) }
        'missingKey' { $script:otherChat = $false; $script:binding.Key = '' }
        'lostForeground' { [CodexSendNative]::Foreground = [intPtr]444 }
    }
    $result = Invoke-TestPlan
    Assert-Equal $result.Code 2 "$failure fails closed"
    Assert-Equal $script:invocations 0 "$failure cannot send"
    $expected = if ($failure -in 'failedNavigation','swappedEditor') { 1 } else { 0 }
    Assert-Equal $script:navigations $expected "$failure safe navigation count"
}
Reset-Scenario @((New-Snapshot), (New-Snapshot), (New-Snapshot 'Empty' ''))
$script:binding.RowKey = ''
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Stable editor can be used without sidebar'
Assert-Equal $script:invocations 1 'One dispatch with no sidebar'
Reset-Scenario @((New-Snapshot 'Ready' 'draft' 'other'))
$script:binding.RowKey = ''
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Editor-only identity cannot follow a remount'
Assert-Equal $script:invocations 0 'No fallback to another editor'
Reset-Scenario @((New-Snapshot))
$script:target = $script:clock.AddSeconds(-60)
$result = Invoke-TestPlan
Assert-Equal $result.Code 2 'Deadline crossed during preflight'
Assert-Equal $script:invocations 0 'No late dispatch after checking'


foreach ($mode in 'hidden','missing','swapped','edited','multiple','addedDuringCheck','sameTextOtherChat') {
    Reset-Scenario @((New-Snapshot 'Empty' '' 'other'), (New-Snapshot 'Ready' 'draft' 'remount'), (New-Snapshot 'Ready' 'draft' 'remount'), (New-Snapshot 'Empty' '' 'remount'))
    $script:otherChat = $true
    $script:binding.Key = ''
    $script:binding.RowKey = ''
    $script:binding | Add-Member NoteProperty Thread '00000000-0000-4000-8000-000000000001'
    $script:catalog=[pscustomobject]@{Thread=$script:binding.Thread;Title=$script:binding.Title;Hash='old'}
    switch ($mode) {
        'missing' { $script:catalog = $null }
        'swapped' { $script:catalog.Thread = '00000000-0000-4000-8000-000000000002' }
        'edited' { $script:catalog.Hash = 'changed'; $script:snapshots[2].Text = 'newest text' }
        'multiple' { $script:conflictOnRead = 1 }
        'addedDuringCheck' { $script:catalog = @($script:catalog, [pscustomobject]@{ Thread='different'; Title='new title' }) }
        'sameTextOtherChat' { $script:snapshots[0] = New-Snapshot 'Ready' 'draft' 'other' }
    }
    $result = Invoke-TestPlan
    $eligible = $mode -in 'hidden','edited','addedDuringCheck','sameTextOtherChat'
    Assert-Equal $result.Code $(if ($eligible){0}else{2}) "$mode result"
    Assert-Equal $script:uriCalls ([int]$eligible) "$mode thread navigation count"
    Assert-Equal $script:navigations 0 "$mode never tries random sidebar rows"
    Assert-Equal $script:invocations ([int]$eligible) "$mode uses the destination editor, not an old digest"
    Assert-Equal (($script:logLines -join '|') -match '00000000|original|draft') $false "$mode logs contain no IDs, titles or draft text"
}

Reset-Scenario @((New-Snapshot 'Ready' 'other' 'old'), (New-Snapshot 'Ready' 'other' 'old'),
    (New-Snapshot 'Ready' 'draft' 'new'), (New-Snapshot 'Ready' 'draft' 'new'), (New-Snapshot 'Empty' '' 'new'))
$script:otherChat = $true
$script:binding | Add-Member NoteProperty Thread '00000000-0000-4000-8000-000000000001'
$script:catalog = [pscustomobject]@{ Thread = $script:binding.Thread; Title = $script:binding.Title }
$result = Invoke-TestPlan
Assert-Equal $result.Code 0 'Title settles before the old editor is replaced'
Assert-Equal $script:invocations 1 'Only the final editor is invoked'
Assert-Equal $script:readCalls 4 'Stale editor ignored, new one checked twice'
Assert-Equal $script:uriCalls 1 'One navigation even with a stale first read'

[Console]::WriteLine(('PASS: {0} orchestration checks; all UI, time and sends were faked.' -f $script:checks))
