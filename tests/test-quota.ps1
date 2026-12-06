param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference = 'Stop'
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($SourcePath,[ref]$tokens,[ref]$errors)
if($errors.Count){throw($errors|Out-String)}
foreach($name in @('ConvertFrom-QuotaCountdown','Select-QuotaRows','Get-DefaultSchedule','Resolve-Target')){
    $node=$ast.Find({param($n)$n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    if(-not $node){throw ('Missing function: '+$name)}
    . ([scriptblock]::Create($node.Extent.Text))
}
$count=0
function Equal($Actual,$Expected,[string]$Label){
    if($Actual -cne $Expected){throw ($Label+': expected ['+$Expected+'], got ['+$Actual+']')}
    $script:count++
}
foreach($case in @(
    @('Resets in 3h 48m',228),@('Resets in 45m',45),@('Resets in 2d 1h 3m',2943),
    @('Resets in 59s',1),@('Resets in 1h 1s',61),@('Resets now',0),
    @('3小时48分钟后重置',228),@('将在 2 小时 5 分钟后重置',125),@('距离重置还有 17 分钟',17),
    @('1天2小时后重置',1560),@('Resets in 0m',0),@('RESET IN 1 HOUR 2 MINUTES',62)
)){Equal (ConvertFrom-QuotaCountdown $case[0]) $case[1] ('Parse '+$case[0])}
foreach($invalid in @('5-hour limit 0% left','上下文用量 60%','Resets at 14:30','Resets in unknown','draft 3h 48m','Resets in 1h garbage','Resets in 999999 days','Resets in -5m')){
    Equal (ConvertFrom-QuotaCountdown $invalid) $null ('Reject '+$invalid)
}
$short=[pscustomobject]@{Label='5 小时额度';Exhausted=$false}
$week=[pscustomobject]@{Label='周额度';Exhausted=$false}
Equal (@(Select-QuotaRows @($short,$week))[0].Label) $short.Label 'Available plan defaults to five-hour reset'
$week.Exhausted=$true
Equal (@(Select-QuotaRows @($short,$week))[0].Label) $week.Label 'Exhausted weekly window takes priority'
$short.Exhausted=$true
Equal (@(Select-QuotaRows @($short,$week)).Count) 2 'Both blocking windows are inspected'
Equal (@(Select-QuotaRows @()).Count) 0 'Missing rows do not invent quota'
$now=[datetime]'2026-12-31T23:00:37'
$quota=[pscustomobject]@{ResetAt=[datetime]'2027-01-01T02:14:20';Label='5 小时额度'}
$defaults=Get-DefaultSchedule $now $quota
Equal $defaults.DayText '31' 'Displayed day stays today'
Equal $defaults.TimeText '02:16' 'Reset plus minute rounds up rather than sending early'
Equal ($defaults.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 02:16:00' 'Default preserves future year'
Equal ((Resolve-Target '' '' $now $defaults).Target) $defaults.Target 'Empty inputs retain quota-derived future date'
$monthly=Get-DefaultSchedule ([datetime]'2028-02-29T23:59:00') ([pscustomobject]@{ResetAt=[datetime]'2028-03-01T00:08:00';Label='周额度'})
Equal ($monthly.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2028-03-01 00:09:00' 'Leap-month reset and exact-minute buffer'
$missing=Get-DefaultSchedule $now
Equal $missing.TimeText '' 'No fixed five-hour fallback'
Equal $missing.Target $null 'Missing quota cannot silently create a timer'
$threw=$false
try{Resolve-Target '' '' $now $missing | Out-Null}catch{$threw=$true}
Equal $threw $true 'Missing quota requires a manually entered time'
Equal ((Resolve-Target '31' '23:30' $now $missing).Target.ToString('yyyy-MM-dd HH:mm:ss')) '2026-12-31 23:30:00' 'Manual time remains available without quota'
$old=Get-DefaultSchedule $now ([pscustomobject]@{ResetAt=$now.AddMinutes(-10);Label='Test'})
Equal $old.Target $null 'Stale quota is not a past default'
Write-Host ('PASS: '+$count+' quota parsing, blocked-window selection and default-date checks; no UI or account access.')
