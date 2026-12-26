param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference = 'Stop'

# Import logic only; UI providers below are fakes. Never execute the sender's main flow or UI actions.
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($SourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($name in @('Get-DefaultSchedule', 'Resolve-Target', 'Get-SendState', 'Read-ComposerText', 'Get-DraftHash', 'Get-DraftLines', 'ConvertFrom-DraftMap', 'New-DraftBinding', 'Get-BoundDraft', 'Test-DraftBinding')) {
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
Assert-Equal $defaults.DayText '1' 'Displayed day follows the actual target across years'
Assert-Equal $defaults.Date ([datetime]'2027-01-01') 'Input date includes new year and month'
Assert-Equal $defaults.TimeText '04:05' 'Time is quota reset plus one minute'
Assert-Equal ($defaults.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Default target includes future year'
$afterMidnight = Resolve-Target '1' '04:05' ([datetime]'2027-01-01T00:01:00') $defaults
Assert-Equal ($afterMidnight.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Open window crosses midnight without moving the plan'
Assert-Equal $afterMidnight.NeedsTomorrow $false 'Default cross-day plan needs no misleading past-time prompt'
$canonical = Resolve-Target '01' '4:05' ([datetime]'2026-12-31T23:01:00') $defaults
Assert-Equal ($canonical.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 04:05:00' 'Canonical single-hour default stays bound'
$changedDay = Resolve-Target '2' '04:05' ([datetime]'2027-01-01T00:01:00') $defaults
Assert-Equal ($changedDay.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-02 04:05:00' 'Manual day overrides default target'
Assert-Equal $changedDay.NeedsTomorrow $false 'Manual future day needs no confirmation'
$changedTime = Resolve-Target '31' '05:00' ([datetime]'2026-12-31T23:01:00') $defaults
Assert-Equal ($changedTime.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 05:00:00' 'Manual past same-day time rolls to tomorrow'
Assert-Equal $changedTime.NeedsTomorrow $true 'Manual past time still requires confirmation'
Assert-Throws { Resolve-Target '1' '04:05' ([datetime]'2027-01-01T04:06:00') $defaults } 'Stale displayed default must not silently move another day'
Assert-Target '3' '' ([datetime]'2026-12-03T23:00:00') '2026-12-04 04:05:00' $true 'Explicit today still requires confirmation for an elapsed default time'
$yearEnd = [datetime]'2026-12-31T23:01:00'
Assert-Equal (Resolve-Target '1' '23:59' $yearEnd $defaults).Target ([datetime]'2027-01-01T23:59:00') 'Only changing the time retains the displayed month'
Assert-Equal (Resolve-Target '2' '05:30' $yearEnd $defaults).Target ([datetime]'2027-01-02T05:30:00') 'Choose another day in the displayed future month'
Assert-Equal (Resolve-Target '31' '23:45' $yearEnd $defaults).Target ([datetime]'2026-12-31T23:45:00') 'Can still choose today before the year ends'
$evening = [datetime]'2026-12-26T21:56:00'
$tomorrow = Get-DefaultSchedule $evening ([pscustomobject]@{ResetAt=[datetime]'2026-12-27T02:11:30';Label='5h'})
Assert-Equal $tomorrow.DayText '27' 'Next-day reset displays tomorrow'
Assert-Equal (Resolve-Target $tomorrow.DayText '22:00' $evening $tomorrow).Target ([datetime]'2026-12-27T22:00:00') 'Even a later clock time stays on the displayed day'
Assert-Equal (Resolve-Target '' '02:20' $evening $tomorrow).NeedsTomorrow $false 'Blank day uses the displayed future date'
Assert-Equal (Resolve-Target '26' '02:13' $evening $tomorrow).NeedsTomorrow $true 'Explicit day change back to today is respected'
Assert-Throws { Resolve-Target '27' '18:00' ([datetime]'2027-01-01T12:00:00') $tomorrow } 'A stale day cannot silently change months'
Assert-Throws { Resolve-Target '1' '04:05' ([datetime]'2027-02-01T02:00:00') $defaults } 'A stale default cannot move forward a month'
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

# Synthetic accessibility providers and editor snapshots, never the real desktop.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$composer = [pscustomobject]@{ Raw = ' '; Document = 'x' }
$composer | Add-Member ScriptMethod GetCurrentPattern {
    param($Kind)
    if ($Kind -eq [Windows.Automation.ValuePattern]::Pattern) {
        if ($null -eq $this.Raw) { throw 'No value pattern' }
        return [pscustomobject]@{ Current = [pscustomobject]@{ Value = $this.Raw } }
    }
    if ($null -eq $this.Document) { throw 'No document pattern' }
    $range = [pscustomobject]@{ Text = $this.Document }
    $range | Add-Member ScriptMethod GetText { param($count) $this.Text }
    return [pscustomobject]@{ DocumentRange = $range }
}
Assert-Equal (Read-ComposerText $composer) 'x' 'Whitespace Value falls back to the document'
$composer.Raw = $null
Assert-Equal (Read-ComposerText $composer) 'x' 'Unavailable Value falls back to the document'
$composer.Document = $null
Assert-Equal (Read-ComposerText $composer) $null 'Two unavailable providers do not mean blank'
$composer.Raw = '短'
Assert-Equal (Read-ComposerText $composer) '短' 'Single character Value is authoritative'

if ('CodexSendNative' -as [type]) { throw 'A fresh test process is required.' }
Add-Type 'public static class CodexSendNative { public static bool Minimized; public static bool IsIconic(System.IntPtr h) { return Minimized; } }'
function Get-CodexWindow { [pscustomobject]@{ Id = 33; MainWindowHandle = [intptr]123 } }
function Focus-Codex { [CodexSendNative]::Minimized = $false; $true }
function Get-LocalDraft { $script:savedDraft }
function Read-Chat { [pscustomobject]@{ Title = 'synthetic'; RowKey = 'row-key' } }
function Read-UI {
    $script:reads++
    if ($script:reads -eq 1) { return }
    if ($script:reads -eq 2) { return (New-Editor '') }
    return $script:active
}
function Start-Sleep { }
$script:reads = 0
$script:active = @((New-Editor '短'))
$binding = New-DraftBinding
Assert-Equal $script:reads 3 'Cold tree settles at dispatch without a second full-text comparison'
Assert-Equal $binding.RowKey 'row-key' 'Remember unique sidebar identity'
Assert-Equal ($binding.PSObject.Properties.Name -contains 'Hash') $false 'Destination does not freeze content'
Assert-Equal ($binding.PSObject.Properties.Name -contains 'Text') $false 'No draft body retained'
Assert-Equal (Test-DraftBinding $binding (Read-Chat) (New-Editor '短' 'remounted')) $true 'Unique row can restore an editor'
Assert-Equal (Test-DraftBinding $binding (Read-Chat) (New-Editor '长')) $true 'Edited draft is eligible'
Assert-Equal (Test-DraftBinding $binding (Read-Chat) (New-Editor ' ')) $false 'Empty input is skipped'
$script:active = @((New-Editor 'x'), (New-Editor '' 'right' 0))
Assert-Equal (New-DraftBinding).RowKey '' 'No automatic navigation with multiple visible editors'
$script:active = @((New-Editor 'x'), (New-Editor 'y' 'right'))
$split = @(New-DraftBinding)
Assert-Equal $split.Count 2 'Bind both visible drafts'
Assert-Equal ($split.Key -join '|') 'left|right' 'Distinct editor keys in order'
Assert-Equal ($split[0].Pinned -and $split[1].Pinned) $true 'Split panes stay bound to original editors'
Assert-Equal (Get-SendState $script:active 'right').Editor.Text 'y' 'Choose by key even if another composer is not empty'
Assert-Equal (Get-SendState $script:active 'gone').State 'Unreadable' 'Missing key cannot select another composer'
Assert-Equal (Test-DraftBinding $split[0] $null (New-Editor 'x' 'right')) $false 'A matching text in a different pane is not enough'
Assert-Equal (Test-DraftBinding $split[0] $null (New-Editor 'x' 'left')) $true 'Pinned editor matches its original key'
$script:active = @((New-Editor 'x'), (New-Editor 'x' 'right'))
Assert-Equal @(New-DraftBinding).Count 2 'Equal visible texts in separate panes remain separate'
$script:active = @((New-Editor 'x'), (New-Editor 'x'))
Assert-Throws { New-DraftBinding } 'Duplicate composer keys cannot be guessed'
$script:active = @((New-Editor ''))
Assert-Throws { New-DraftBinding } 'Empty draft at deadline'
$script:active = @()
Assert-Throws { New-DraftBinding } 'Unreadable chat at deadline'


function Make-Doc([string]$Text) {
    @{prompt=@{document=@{type='doc';content=@(@{type='paragraph';content=@(@{type='text';text=$Text})})}}}
}
$first='00000000-0000-4000-8000-000000000001'
$second='00000000-0000-4000-8000-000000000002'
$map = [pscustomobject]@{ "local:$first"=(Make-Doc '短'); "local:$second"=(Make-Doc '  ') }
$oneDraft = ConvertFrom-DraftMap $map
Assert-Equal $oneDraft.Thread $first 'Only nonblank local thread selected'
Assert-Equal $oneDraft.Hash (Get-DraftHash '短') 'Stored draft uses same fingerprint'
Assert-Equal ($oneDraft.PSObject.Properties.Name -contains 'Text') $false 'No local draft body in result'
Assert-Equal (ConvertFrom-DraftMap ([pscustomobject]@{})) $null 'No saved drafts'
$map."local:$second" = Make-Doc '短'
$both = @(ConvertFrom-DraftMap $map)
Assert-Equal $both.Count 2 'Same text in distinct chats is kept twice'
Assert-Equal (@($both.Thread | Sort-Object) -join ',') "$first,$second" 'Both thread identifiers are retained'
$mirror = [pscustomobject]@{ "client-new-thread:$second"=(Make-Doc '测试'); "local:$first"=(Make-Doc '测试') }
Assert-Equal (ConvertFrom-DraftMap $mirror).Thread $first 'Single provisional mirror does not hide a local draft'
$reverse = [pscustomobject]@{ "local:$first"=(Make-Doc '测试'); "client-new-thread:$second"=(Make-Doc '测试') }
Assert-Equal (ConvertFrom-DraftMap $reverse).Thread $first 'Mirrored key order does not matter'
$mirror."client-new-thread:$second".prompt.plainTextMode = $true
Assert-Equal @(ConvertFrom-DraftMap $mirror).Count 2 'Same text but different document metadata is not a mirror'
$reverse."client-new-thread:$second" = Make-Doc 'another'
Assert-Equal @(ConvertFrom-DraftMap $reverse).Count 2 'Standalone provisional draft is preserved for visible editor matching'
$invalid = ConvertFrom-DraftMap ([pscustomobject]@{ 'local:not-a-guid'=(Make-Doc 'draft') })
Assert-Equal $invalid.Thread '' 'Invalid local ID cannot be used as a link'
$doc=Make-Doc 'a'
$doc.prompt.document.content[0].content+=@(@{type='hardBreak'},@{type='text';text='b'})
$doc.prompt.document.content+=@(@{type='paragraph';content=@(@{type='text';text='c'})})
$multi=ConvertFrom-DraftMap ([pscustomobject]@{"local:$first"=$doc})
Assert-Equal $multi.Hash (Get-DraftHash ('a'+[char]13+[char]10+'b'+[char]10+'c'+[char]10)) 'Multiline text comparable across UI and database'
$doc.prompt.document.content[0].type='unknown'
$unknown = ConvertFrom-DraftMap ([pscustomobject]@{"local:$first"=$doc})
Assert-Equal ([bool]$unknown.Issue) $true 'Unknown document is flagged instead of treated as a blank draft'
Assert-Equal ([bool]$unknown.Hash) $false 'Unknown document has no storage digest for pane matching'
# Windows exposes the rendered text of structured drafts, including list markers.
function Test-Paragraph([string]$Text) {
    @{type='paragraph';content=@(@{type='text';text=$Text})}
}
function Test-ListItem([string]$Text) {
    @{type='regular_list_item';content=@((Test-Paragraph $Text))}
}
$styled = Test-Paragraph 'normal '
$styled.content += @(@{type='text';text='bold';marks=@(@{type='strong'})},@{type='text';text='!';marks=@(@{type='code'})})
$items = @((Test-ListItem 'first'),(Test-ListItem 'second'))
$bullets = @{type='list';content=@((Test-ListItem '短'),(Test-ListItem 'end'))}
$rich = Make-Doc 'unused'
$rich.prompt.document.content = @(
    $styled
    @{type='paragraph';attrs=@{paragraphGap=$true};content=@()}
    @{type='heading';attrs=@{level=2};content=@(@{type='text';text='Title'})}
    @{type='ordered_list';attrs=@{startingNumber=1;delimiter='.'};content=$items}
    $bullets
)
$richText = @('normal bold!','Title','1. first','2. second','• 短','• end') -join [char]10
$indexed = ConvertFrom-DraftMap ([pscustomobject]@{"local:$first"=$rich})
Assert-Equal $indexed.Hash (Get-DraftHash $richText) 'Rendered headings, list markers, spacing and inline marks match UIA'
$indexed.Title = 'synthetic'
$script:savedDraft = $indexed
$script:active = @((New-Editor $richText))
$plan = New-DraftBinding
Assert-Equal $plan.Thread $first 'Structured draft can identify its chat'
Assert-Equal (Test-DraftBinding $plan (Read-Chat) $script:active[0]) $true 'Structured draft passes dispatch recheck'
Assert-Equal (Test-DraftBinding $plan (Read-Chat) (New-Editor ($richText.Replace('短','改')))) $true 'Edited list is eligible'
Assert-Equal (Test-DraftBinding $plan (Read-Chat) (New-Editor ($richText.Replace('2.','3.')))) $true 'Renumbered list is eligible'
Assert-Equal @(ConvertFrom-DraftMap ([pscustomobject]@{"local:$first"=$rich;"local:$second"=$rich})).Count 2 'Two formatted drafts with identical text are separate'
$items[0].content += @($bullets)
$nested = @{type='ordered_list';attrs=@{startingNumber=9};content=$items}
Assert-Equal (@(Get-DraftLines @($nested)) -join '|') '9. first|• 短|• end|10. second' 'Nested lists keep order and numbering'
$items[1].content += @(@{type='image'})
Assert-Throws { Get-DraftLines @($nested) } 'Unknown nested content cannot be silently skipped'
Assert-Throws { Get-DraftLines @(@{type='list';content=@(@{type='unknown'})}) } 'Unknown list item is not silently skipped'
Assert-Throws { Get-DraftLines @(@{type='list';content=@((Test-ListItem ' '))}) } 'Empty bullets alone are not a draft'
Assert-Equal (@(Get-DraftLines @(@{type='blockquote';content=@(@{type='code_block';content=@(@{type='text';text='x'})})})) -join '') 'x' 'Text in a quoted code block is retained'
$script:savedDraft = $oneDraft
$script:savedDraft.Title = 'another chat'
$script:active = @((New-Editor '' 'unrelated' 0))
[CodexSendNative]::Minimized = $true
$priorReads = $script:reads
Assert-Equal (New-DraftBinding).Thread $first 'Minimized window still includes the background chat'
Assert-Equal ($script:reads -gt $priorReads) $true 'Visible drafts inspected on restoration'
Assert-Equal ([CodexSendNative]::Minimized) $false 'Restore at deadline'
[CodexSendNative]::Minimized = $false
$hidden = New-DraftBinding
Assert-Equal $hidden.Thread $first 'A pre-existing background draft is located without switching'
Assert-Equal $hidden.Key '' 'Other empty editor is not bound'
Assert-Equal $hidden.Title 'another chat' 'Bound to the indexed title'
$script:active = @((New-Editor 'different'))
$mixed = @(New-DraftBinding)
Assert-Equal $mixed.Count 2 'Current draft and indexed draft in another chat both arm'
Assert-Equal $mixed[0].Key 'left' 'Current draft comes before navigation'
Assert-Equal $mixed[1].Thread $first 'Indexed background draft follows'
$script:active = @((New-Editor '短'))
Assert-Equal @(New-DraftBinding).Count 2 'Identical text in distinct chats is not collapsed'
$script:savedDraft.Title = 'synthetic'
Assert-Equal (New-DraftBinding).Thread $first 'Matching editor and indexed draft bound to one chat'
$script:active = @((New-Editor '刚刚修改'))
$latest = @(New-DraftBinding)
Assert-Equal $latest.Count 1 'Stale stored text cannot duplicate or hide live changes'
Assert-Equal $latest[0].Key 'left' 'Live composer wins over an old saved version'

Write-Host ("PASS: {0} checks; no UI actions or message sends." -f $script:checks)
