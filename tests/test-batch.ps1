param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'codex全屏自动点击发送.cmd'))
$ErrorActionPreference = 'Stop'
# Exercise the actual bundled reader, binder and dispatcher with a synthetic clock, SQLite response and UI.
$errors = $null
$raw = [IO.File]::ReadAllText($SourcePath)
$ast = [Management.Automation.Language.Parser]::ParseInput(($raw -split '(?m)^:PSSCRIPT\r?$', 2)[1], [ref]$null, [ref]$errors)
if ($errors) { throw 'Invalid launcher' }
foreach ($name in 'Get-DraftHash','Get-DraftLines','ConvertFrom-DraftMap','Get-LocalDraft','New-DraftBinding',
                 'Get-BoundDraft','Test-DraftBinding','Get-SendState','Invoke-Send','Invoke-DraftBatch','Invoke-ScheduledDrafts') {
    $node = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name}, $true)
    if (-not $node) { throw "Missing bundled function $name" }
    . ([scriptblock]::Create($node.Extent.Text))
}
if ('CodexSendNative' -as [type]) { throw 'Run in a fresh PowerShell process.' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
public static class CodexSendNative {
    public static bool Minimized, IsLocked;
    public static bool IsIconic(IntPtr h) { return Minimized; }
    public static bool IsZoomed(IntPtr h) { return !Minimized; }
    public static IntPtr GetForegroundWindow() { return new IntPtr(42); }
    public static bool Locked() { return IsLocked; }
    public static string Map;
    public static string ReadDrafts(string path) { return Map; }
}
'@
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$script:checks = 0
function Assert-Equal($Actual, $Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw "$Name expected [$Expected] got [$Actual]" }
    $script:checks++
}
function Resolve-CodexHome { $script:root }
function Get-CodexWindow { [pscustomobject]@{ MainWindowHandle = [intptr]42; Id = $script:processId } }
function Focus-Codex { [CodexSendNative]::Minimized = $false; $true }
function Log($Message) { $script:logLines += $Message }
function Get-Date { $script:clock }
function Get-Random([int]$Minimum, [int]$Maximum) {
    if ($Minimum -ne 3000 -or $Maximum -ne 5001) { throw 'Invalid delay range' }
    if ($script:clicks.Count % 2) { $Minimum } else { $Maximum - 1 }
}
function Start-Sleep([int]$Seconds, [int]$Milliseconds) {
    $script:clock = $script:clock.AddSeconds($Seconds).AddMilliseconds($Milliseconds)
    if ($Milliseconds -gt 1000 -and $script:duringWait) {
        & $script:duringWait
        $script:duringWait = $null
    }
}
function New-Record([string]$Text) {
    @{ prompt = @{ document = @{ type = 'doc'; content = @(@{ type = 'paragraph'; content = @(@{type='text';text=$Text}) }) } } }
}
function Publish-Fixture { [CodexSendNative]::Map = ConvertTo-Json -InputObject $script:records -Depth 16 -Compress }
function Reset-Fixture([int]$Count = 3) {
    $script:processId = 12
    $script:clock = [datetime]'2026-12-16T12:00:00'
    $script:clockStart = $script:clock
    $script:records = [ordered]@{}
    for ($i = 0; $i -lt $Count; $i++) { $script:records["local:$($ids[$i])"] = New-Record ('body_' + $ids[$i]) }
    $script:sentText = @()
    $script:clicks = @()
    $script:times = @()
    $script:opened = @()
    $script:logLines = @()
    $script:active = $ids[0]
    $script:panes = @()
    $script:busy = $script:throwFor = $script:stayFilled = $script:cannotOpen = ''
    $script:duringWait = $null
    $script:control = @{ Stop = $false }
    [CodexSendNative]::Minimized = $false
    [CodexSendNative]::IsLocked = $false
    Publish-Fixture
}
function Read-Chat {
    if ($script:panes.Count -gt 1) { throw 'No unique title across panes' }
    [pscustomobject]@{ Title = 'title_' + $script:active; RowKey = '' }
}
function Open-BoundThread([guid]$Thread) {
    $script:opened += $Thread.ToString()
    if ($Thread.ToString() -ne $script:cannotOpen) { $script:active = $Thread.ToString(); $script:panes = @() }
}
function Invoke-SyntheticButton($Id) {
    if ($Id -ne $script:active -and $Id -notin $script:panes) { throw 'Stale button' }
    $script:clicks += $Id
    $script:times += $script:clock
    $script:sentText += $script:records["local:$Id"].prompt.document.content[0].content[0].text
    if ($Id -eq $script:throwFor) { throw 'Ambiguous mock dispatch' }
    if ($Id -ne $script:stayFilled) {
        $script:records.Remove("local:$Id")
        Publish-Fixture
    }
}
function Read-UI {
    if ([CodexSendNative]::Minimized) { throw 'Reading a minimized window' }
    $present = if ($script:panes.Count) { $script:panes } else { $script:active }
    foreach ($id in $present) {
        $record = $script:records["local:$id"]
        $text = if ($record) { [string]$record.prompt.document.content[0].content[0].text } else { '' }
        $button = [pscustomobject]@{ Id = $id }
        $button | Add-Member ScriptMethod TryGetCurrentPattern {
            param($pattern, [ref]$value)
            $value.Value = $this
            return $true
        }
        $button | Add-Member ScriptMethod Invoke { Invoke-SyntheticButton $this.Id }
        [pscustomobject]@{ Text = $text; Key = 'key_' + $id; EditorCount = 1; Button = $button
            ButtonCount = 1; Enabled = $true; Busy = $id -eq $script:busy }
    }
}
function Invoke-Fixture { Invoke-DraftBatch $script:plan $script:clockStart $script:control 6>$null }
function Invoke-Due { Invoke-ScheduledDrafts $script:clockStart $script:control 6>$null }
$ids = @(1..21 | ForEach-Object { '00000000-0000-4000-8000-{0:d12}' -f $_ })
$root = Join-Path $PSScriptRoot ('.tmp\batch-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$index = Join-Path $root 'session_index.jsonl'
$db = Join-Path $root '.codex-global-state.sqlite'
try {
    [IO.File]::WriteAllText($db, '')
    $lines = @($ids | ForEach-Object { @{ id = $_; thread_name = 'title_' + $_ } | ConvertTo-Json -Compress })
    [IO.File]::WriteAllLines($index, [string[]]$lines)
    Reset-Fixture
    $script:records["local:$($ids[1])"] = $script:records["local:$($ids[0])"]
    $script:records["client-new-thread:$($ids[8])"] = $script:records["local:$($ids[0])"]
    $script:records["local:$($ids[3])"] = New-Record '  '
    Publish-Fixture
    $script:active = $ids[1]
    $excluded = -1
    $script:plan = @(New-DraftBinding ([ref]$excluded))
    Assert-Equal $plan.Count 3 'Three chats plus a mirror and a blank'
    Assert-Equal $excluded 0 'No false exclusions'
    Assert-Equal $plan[0].Thread $ids[1] 'Starts with the currently visible draft'
    Assert-Equal ($plan[0].PSObject.Properties.Name -contains 'Hash') $false 'Destinations store no old text digest'
    Assert-Equal ($plan[0].Thread -cne $plan[1].Thread) $true 'Equal text still has distinct identifiers'
    Assert-Equal $opened.Count 0 'No navigation during preflight'
    Assert-Equal $clicks.Count 0 'Preflight invokes nothing'
    Assert-Equal ((ConvertTo-Json -InputObject $plan -Depth 8 -Compress) -match 'body_') $false 'No draft body retained'
    $result = Invoke-Due
    Assert-Equal $result.Executed 3 'All live drafts invoked'
    Assert-Equal $result.Code 0 'Entire batch complete'
    Assert-Equal ($clicks -join ',') ($plan.Thread -join ',') 'Visible then background threads in order'
    Assert-Equal ($times[1] - $times[0]).TotalMilliseconds 3000 'Minimum interval'
    Assert-Equal ($times[2] - $times[1]).TotalMilliseconds 5000 'Maximum interval'
    Assert-Equal (($logLines -join '|') -match '00000000|title_|body_|key_|new draft') $false 'No catalog details in log'

    Reset-Fixture 0
    $result = Invoke-Due
    Assert-Equal $result.Code 2 'Nothing to send at deadline'
    Assert-Equal $result.Message.Contains('到点没有') $true 'Empty deadline explained'
    Assert-Equal $clicks.Count 0 'No click on empty input'

    Reset-Fixture 0
    $script:records["local:$($ids[0])"] = New-Record '写'
    Publish-Fixture
    $result = Invoke-Due
    Assert-Equal $result.Invoked $true 'Can write first draft after scheduling'
    Assert-Equal $sentText[0] '写' 'Single character sent'

    Reset-Fixture 5
    [CodexSendNative]::Minimized = $true
    $script:records["local:$($ids[0])"] = New-Record 'changed while waiting'
    $script:records.Remove("local:$($ids[1])")
    $script:records["local:$($ids[2])"].prompt.document.content[0].content[0].marks = @(@{ type='link'; attrs=@{ href='https://example.org/' } })
    $script:records["local:$($ids[3])"] = New-Record '   '
    $script:records["local:$($ids[5])"] = New-Record 'new draft after arming'
    Publish-Fixture
    $result = Invoke-Due
    Assert-Equal $result.Executed 4 'Edited, linked, unchanged and new drafts sent'
    Assert-Equal $result.Skipped 0 'Removed and cleared drafts are absent'
    Assert-Equal ($clicks -join ',') ($ids[0,2,4,5] -join ',') 'Includes new thread, omits deleted and blank'
    Assert-Equal $sentText[0] 'changed while waiting' 'Latest visible text used'
    Assert-Equal $sentText[3] 'new draft after arming' 'New background draft included'
    Assert-Equal ([CodexSendNative]::Minimized) $false 'Restored when due'
    Assert-Equal (($logLines -join '|') -match '00000000|title_|body_|changed while waiting|new draft') $false 'Countdown content stays private'

    foreach ($case in 'early','late','stop','locked') {
        Reset-Fixture
        [CodexSendNative]::Minimized = $true
        switch ($case) {
            'early' { $script:clock = $clockStart.AddSeconds(-1) }
            'late' { $script:clock = $clockStart.AddSeconds(61) }
            'stop' { $script:control.Stop = $true }
            'locked' { [CodexSendNative]::IsLocked = $true }
        }
        $result = Invoke-Due
        Assert-Equal $result.Code 2 "$case never begins"
        Assert-Equal ([CodexSendNative]::Minimized) $true "$case no foreground change"
        Assert-Equal $clicks.Count 0 "$case no click"
    }

    Reset-Fixture
    $script:panes = $ids[0..2]
    $script:plan = @(New-DraftBinding)
    Assert-Equal $plan.Count 3 'Three independently visible composers'
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 3 'Dispatch to all original panes'
    Assert-Equal $opened.Count 0 'No pane navigation'
    Assert-Equal ($clicks -join ',') ($ids[0..2] -join ',') 'Each pane uses its own button'

    Reset-Fixture
    $script:panes = $ids[0..2]
    $script:records["local:$($ids[1])"] = $script:records["local:$($ids[0])"]
    Publish-Fixture
    $script:plan = @(New-DraftBinding)
    Assert-Equal $plan.Count 3 'Identical saved drafts in two panes and a third draft'
    Assert-Equal @($plan | Where-Object Pinned).Count 3 'All three visible editors stay pinned'
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 3 'Matching panes each get one call'
    Assert-Equal ($clicks -join ',') ($ids[0..2] -join ',') 'Equal drafts never cross editor keys'
    Assert-Equal $opened.Count 0 'No guessed thread links for identical visible drafts'

    Reset-Fixture 2
    $script:panes = $ids[0..1]
    $script:records["local:$($ids[1])"] = $script:records["local:$($ids[0])"]
    Publish-Fixture
    $script:plan = @(New-DraftBinding)
    $script:records.Remove("local:$($ids[0])")
    $script:records["local:$($ids[2])"] = $script:records["local:$($ids[1])"]
    $script:panes = $ids[1,2]
    Publish-Fixture
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 1 'One replaced pane leaves the other eligible'
    Assert-Equal ($clicks -join ',') $ids[1] 'New identical pane not included'
    Assert-Equal $opened.Count 0 'Missing original key cannot redirect to a new chat'

    Reset-Fixture 2
    $script:panes = $ids[0..1]
    $script:records["local:$($ids[1])"] = New-Record ('body_' + $ids[0])
    Publish-Fixture
    $script:plan = @(New-DraftBinding)
    $script:records["local:$($ids[1])"].prompt.document.content[0].content[0].marks = @(@{type='link';attrs=@{href='https://example.org/changed'}})
    Publish-Fixture
    $result = Invoke-Fixture
    Assert-Equal ($clicks -join ',') ($ids[0..1] -join ',') 'Link changes do not block identical text in two distinct panes'

    Reset-Fixture
    $script:panes = $ids[0..1]
    $script:plan = @(New-DraftBinding)
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 3 'Background draft can follow multiple visible panes'
    Assert-Equal ($opened -join ',') $ids[2] 'Only open the saved thread after the pinned panes'
    Assert-Equal ($clicks -join ',') ($ids[0..2] -join ',') 'Background editor verified after the pane layout changes'

    Reset-Fixture
    $script:plan = @(New-DraftBinding)
    $script:throwFor = $ids[0]
    $script:stayFilled = $ids[1]
    $result = Invoke-Fixture
    Assert-Equal $result.Uncertain 1 'Ambiguous call counted separately'
    Assert-Equal $result.Executed 2 'Other invocations still run'
    Assert-Equal $result.Code 3 'Ambiguous call is not full success'
    Assert-Equal ($clicks -join ',') ($ids[0..2] -join ',') 'Neither uncertain nor uncleared drafts are resent'
    Assert-Equal ($times[1] - $times[0]).TotalSeconds 3 'Spacing even after a thrown call'
    Assert-Equal ($times[2] - $times[1]).TotalSeconds 5 'An uncleared composer adds no extra waiting'

    Reset-Fixture
    $script:active = $ids[8]
    $script:plan = @(New-DraftBinding)
    $script:cannotOpen = $ids[0]
    $script:busy = $ids[1]
    $result = Invoke-Fixture
    Assert-Equal $result.Skipped 2 'Failed navigation and busy draft do not suppress a valid third draft'
    Assert-Equal ($clicks -join ',') $ids[2] 'Never substitute the current chat'
    Assert-Equal (($times[0] - $clockStart).TotalSeconds -ge 6) $true 'Busy chat waits before retry'

    Reset-Fixture
    $script:plan = @(New-DraftBinding)
    $script:duringWait = { $script:records["local:$($ids[1])"] = New-Record 'edited in interval'; Publish-Fixture }
    $result = Invoke-Fixture
    Assert-Equal ($clicks -join ',') ($ids[0..2] -join ',') 'Changing a pending draft does not cancel it'
    Assert-Equal $sentText[1] 'edited in interval' 'Use newest text at invocation'
    Assert-Equal (($times[1] - $times[0]).TotalSeconds -ge 3) $true 'Editing preserves spacing'

    Reset-Fixture
    $script:duringWait = { $script:records.Remove("local:$($ids[1])"); Publish-Fixture }
    $result = Invoke-Due
    Assert-Equal ($clicks -join ',') ($ids[0,2] -join ',') 'Clearing during the interval skips that chat'
    Assert-Equal $result.Skipped 1 'One cleared after discovery'

    foreach ($scenario in 'cancel','lock','sleep') {
        Reset-Fixture
        $script:plan = @(New-DraftBinding)
        $script:duringWait = switch ($scenario) {
            'cancel' { { $script:control.Stop = $true } }
            'lock' { { [CodexSendNative]::IsLocked = $true } }
            'sleep' { { $script:clock = $script:clock.AddSeconds(61) } }
        }
        $result = Invoke-Fixture
        Assert-Equal ($clicks -join ',') $ids[0] "$scenario blocks all later clicks"
        Assert-Equal $result.Skipped 2 "$scenario counts remaining items"
    }
    Reset-Fixture
    $script:plan = @(New-DraftBinding)
    $script:processId++
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 0 'Process change cancels entire batch'
    Assert-Equal $clicks.Count 0 'No clicks in another host process'
    Reset-Fixture
    $script:plan = @(New-DraftBinding)
    $script:clock = $script:clock.AddSeconds(61)
    $result = Invoke-Fixture
    Assert-Equal $clicks.Count 0 'An overdue batch never starts'
    Assert-Equal $result.Skipped 3 'All overdue targets counted'
    Reset-Fixture 18
    $script:plan = @(New-DraftBinding)
    $result = Invoke-Fixture
    Assert-Equal $result.Executed 18 'Intended spacing is not counted as late wake-up'
    Assert-Equal (($times[-1] - $clockStart).TotalSeconds -gt 60) $true 'Large batch crosses a minute'
    Assert-Equal @($clicks | Sort-Object -Unique).Count 18 'No repeated targets across the minute'
    Reset-Fixture
    $script:records["local:$($ids[1])"].prompt.document.content[0].content = @(@{type='image'})
    Publish-Fixture
    $excluded = -1
    $script:plan = @(New-DraftBinding ([ref]$excluded))
    Assert-Equal $excluded 0 'Unrecognized format gets a live editor check'
    Assert-Equal $plan.Count 3 'Unrecognized record cannot hide other drafts'
    $result = Invoke-Fixture
    Assert-Equal ($clicks -join ',') ($ids[0,2] -join ',') 'Image without visible text is never clicked'
    Assert-Equal $result.Skipped 1 'No readable text in the actual composer'

    Reset-Fixture 2
    $script:records["local:$($ids[1])"].prompt.document.content[0].type = 'new_rich_block'
    Publish-Fixture
    $result = Invoke-Due
    Assert-Equal $result.Executed 2 'A new stored format does not block actual composer text'
    Assert-Equal $sentText[1] ('body_' + $ids[1]) 'Use the text shown by the editor'

    Reset-Fixture
    [CodexSendNative]::Map = 'unreadable fixture'
    $result = Invoke-Due
    Assert-Equal $control.IndexUnavailable $true 'Report missing index instead of claiming all chats'
    Assert-Equal ($clicks -join ',') $ids[0] 'A live composer does not require a readable local database'
} finally {
    foreach ($file in $index, $db) { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force } }
    [IO.Directory]::Delete($root)
}
Write-Host ('PASS: {0} bundled multi-draft checks with fake windows, time, drafts and clicks.' -f $script:checks)
