param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference = 'Stop'

# Load only pure functions. Never execute the sender's main flow or UI actions.
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($SourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($name in @('Get-DefaultSchedule', 'Resolve-Target', 'Get-SendState')) {
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    if (-not $definition) { throw "Missing function: $name" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

$script:checks = 0
function Assert-Equal($Actual, $Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw "$Name - expected [$Expected], got [$Actual]" }
    $script:checks++
}
function Assert-Throws([scriptblock]$Action, [string]$Name) {
    $threw = $false
    try { & $Action | Out-Null } catch { $threw = $true }
    Assert-Equal $threw $true $Name
}
function Assert-Target([string]$Day, [string]$Time, [datetime]$Now, [string]$Expected, [bool]$NeedsTomorrow, [string]$Name) {
    $quota = [pscustomobject]@{ ResetAt = $Now.AddMinutes(304); Label = 'Test quota' }
    $defaults = Get-DefaultSchedule $Now $quota
    $result = Resolve-Target -DayText $Day -TimeText $Time -Now $Now -Defaults $defaults
    Assert-Equal ($result.Target.ToString('yyyy-MM-dd HH:mm:ss')) $Expected ($Name + ' date')
    Assert-Equal $result.NeedsTomorrow $NeedsTomorrow ($Name + ' confirmation')
}

$now = [datetime]'2026-12-03T08:05:00'
Assert-Target '4' '04:00' $now '2026-12-04 04:00:00' $false 'Tomorrow explicit'
Assert-Target '04' '4:00' $now '2026-12-04 04:00:00' $false 'Single digit hour'
Assert-Target ' 4 ' ' 04:00 ' $now '2026-12-04 04:00:00' $false 'Trim whitespace'
Assert-Target '4' ('04' + [char]0xff1a + '00') $now '2026-12-04 04:00:00' $false 'Fullwidth colon'
Assert-Target '' '' $now '2026-12-03 13:10:00' $false 'Defaults use quota reset plus buffer'
Assert-Target '3' '23:59' $now '2026-12-03 23:59:00' $false 'Today future'
Assert-Target '3' '04:00' $now '2026-12-04 04:00:00' $true 'Today past'
Assert-Target '' '' ([datetime]'2026-12-03T02:00:00') '2026-12-03 07:05:00' $false 'Defaults before four'
Assert-Target '' '' ([datetime]'2026-12-31T22:00:00') '2027-01-01 03:05:00' $false 'Year rollover'
Assert-Target '' '' ([datetime]'2026-11-30T23:58:00') '2026-12-01 05:03:00' $false 'Month rollover'
Assert-Target '29' '04:00' ([datetime]'2028-02-28T12:00:00') '2028-02-29 04:00:00' $false 'Leap day'
Assert-Target '31' '23:59' $now '2026-12-31 23:59:00' $false 'Month end'
Assert-Throws { Resolve-Target '1' '04:00' $now } 'Past earlier day cannot trigger now'
foreach ($day in @('0', '99', '-1', '1.5', '4e0', 'abc', '4&whoami')) {
    Assert-Throws { Resolve-Target $day '04:00' $now } ("Reject day $day")
}
Assert-Throws { Resolve-Target '29' '04:00' ([datetime]'2027-02-28T12:00:00') } 'Non-leap February'
Assert-Throws { Resolve-Target '31' '04:00' ([datetime]'2026-11-03T08:05:00') } 'Thirty-day month'
foreach ($time in @('24:00', '04:60', '-1:00', '04:0', '0400', '04:00:01', 'morning', '4:00&whoami')) {
    Assert-Throws { Resolve-Target '4' $time $now } ("Reject time $time")
}

$defaults = Get-DefaultSchedule ([datetime]'2026-12-31T23:00:37') ([pscustomobject]@{ ResetAt = [datetime]'2027-01-01T04:04:00'; Label = 'Test quota' })
Assert-Equal $defaults.DayText '31' 'Displayed day remains today across year boundary'
Assert-Equal $defaults.TimeText '04:05' 'Time is quota reset plus one minute'
Assert-Equal ($defaults.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Default target includes future year'
$afterMidnight = Resolve-Target '31' '04:05' ([datetime]'2027-01-01T00:01:00') $defaults
Assert-Equal ($afterMidnight.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Open window crosses midnight without moving the plan'
Assert-Equal $afterMidnight.NeedsTomorrow $false 'Default cross-day plan needs no misleading past-time prompt'
$canonical = Resolve-Target '31' '4:05' ([datetime]'2026-12-31T23:01:00') $defaults
Assert-Equal ($canonical.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Canonical single-hour default stays bound'
$changedDay = Resolve-Target '2' '04:05' ([datetime]'2027-01-01T00:01:00') $defaults
Assert-Equal ($changedDay.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-02 04:05:00' 'Manual day overrides default target'
Assert-Equal $changedDay.NeedsTomorrow $false 'Manual future day needs no confirmation'
$changedTime = Resolve-Target '31' '05:00' ([datetime]'2026-12-31T23:01:00') $defaults
Assert-Equal ($changedTime.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 05:00:00' 'Manual past same-day time rolls to tomorrow'
Assert-Equal $changedTime.NeedsTomorrow $true 'Manual past time still requires confirmation'
Assert-Throws { Resolve-Target '31' '04:05' ([datetime]'2027-01-01T04:06:00') $defaults } 'Stale displayed default must not silently move another day'
Assert-Target '3' '' ([datetime]'2026-12-03T23:00:00') '2026-12-04 04:05:00' $false 'Blank time on displayed current day crosses midnight'
Assert-Target '' '' ([datetime]'2028-02-28T23:30:00') '2028-02-29 04:35:00' $false 'Leap-year default crosses midnight'
Assert-Target '' '' ([datetime]'2027-02-28T23:30:00') '2027-03-01 04:35:00' $false 'Non-leap default crosses month'
Assert-Target '4' '' ([datetime]'2026-12-03T08:05:00') '2026-12-04 13:10:00' $false 'Manual day with blank time uses offset clock time'
function New-Editor($Text, [string]$Key = 'left', [int]$ButtonCount = 1, [bool]$Enabled = $true, [bool]$Busy = $false, [int]$EditorCount = 1) {
    [pscustomobject]@{
        Text = $Text; Key = $Key; ButtonCount = $ButtonCount
        Enabled = $Enabled; Busy = $Busy; EditorCount = $EditorCount
        Composer = $null; Button = $null
    }
}
function Assert-State([object[]]$Editors, [string]$Expected, [string]$Name) {
    $state = Get-SendState -Editors $Editors
    Assert-Equal $state.State $Expected $Name
    return $state
}

$one = New-Editor 'x'
$ready = Assert-State @($one) 'Ready' 'One character is sendable'
Assert-Equal $ready.Editor.Key 'left' 'Selected editor identity'
Assert-State @((New-Editor ('x' * 20))) 'Ready' 'Twenty characters are sendable' | Out-Null
Assert-State @((New-Editor 'x'), (New-Editor " " 'right' 0)) 'Ready' 'Empty side chat does not block target' | Out-Null
Assert-State @((New-Editor ''), (New-Editor " " 'right' 0)) 'Empty' 'All editors blank' | Out-Null
Assert-State @((New-Editor '')) 'Empty' 'Empty draft' | Out-Null
Assert-State @((New-Editor ([string][char]9 + [char]13 + [char]10))) 'Empty' 'Whitespace is empty' | Out-Null
Assert-State @() 'Unreadable' 'No identified composer is not success' | Out-Null
Assert-State @((New-Editor $null)) 'Unreadable' 'Unknown text is not empty' | Out-Null
Assert-State @((New-Editor 'x'), (New-Editor $null 'right')) 'Unreadable' 'Unreadable side chat cannot be guessed' | Out-Null
Assert-State @((New-Editor 'x' 'left' 1 $true $false 2)) 'Unreadable' 'Multiple editors in one container' | Out-Null
Assert-State @((New-Editor 'x' 'left' 1 $true $false 0)) 'Unreadable' 'Unbound editor container' | Out-Null
Assert-State @((New-Editor 'x'), (New-Editor 'y' 'right')) 'Ambiguous' 'Two nonempty drafts cannot be guessed' | Out-Null
Assert-State @((New-Editor 'x'), (New-Editor 'y' 'right' 0)) 'Ambiguous' 'Disabled second draft still ambiguous' | Out-Null
Assert-State @((New-Editor 'x' 'left' 0)) 'Retry' 'Missing button is not success' | Out-Null
Assert-State @((New-Editor 'x' 'left' 2)) 'Retry' 'Multiple send buttons cannot be guessed' | Out-Null
Assert-State @((New-Editor 'x' 'left' 1 $false)) 'Retry' 'Disabled button is not success' | Out-Null
Assert-State @((New-Editor 'x' 'left' 1 $true $true)) 'Retry' 'Busy conversation cannot be submitted' | Out-Null

Write-Host ("PASS: {0} checks; no UI actions or message sends." -f $script:checks)
