param([string]$SourcePath=(Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference='Stop'
$t=$null;$e=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($SourcePath,[ref]$t,[ref]$e)
if($e.Count){throw 'Source parse failed'}
foreach($name in @('Select-QuotaWindow','Read-LocalQuotaTail','Select-LocalQuota','Resolve-CodexHome','Get-LocalCodexQuota','Get-CodexQuota')){
    $node=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    if(-not $node){throw ('Missing function: '+$name)}
    . ([scriptblock]::Create($node.Extent.Text))
}
$script:checks=0
function Equal($Actual,$Expected,[string]$Label){
    if($Actual -cne $Expected){throw ($Label+': expected ['+$Expected+'], got ['+$Actual+']')}
    $script:checks++
}
$script:now=[DateTimeOffset]::Parse('2026-12-07T12:00:00Z')
$login=$script:now.AddHours(-1)
function Sample([int]$Age=10,$Week=77){
    [pscustomobject]@{ObservedAt=$script:now.AddSeconds(-$Age);Limits=[pscustomobject]@{
        limit_id='codex'
        primary=[pscustomobject]@{window_minutes=300;used_percent=22;resets_at=$script:now.AddHours(1).ToUnixTimeSeconds()}
        secondary=[pscustomobject]@{window_minutes=10080;used_percent=$Week;resets_at=$script:now.AddDays(3).ToUnixTimeSeconds()}
    }}
}
function Choose($Record){Select-LocalQuota $Record $script:now $login}
Equal (Choose (Sample)).Label '5 小时额度' 'Recent weekly remainder uses five-hour reset'
Equal (Choose (Sample)).Source 'Local' 'Local provenance is explicit'
Equal (Choose (Sample 10 100)).Label '周额度' 'Zero weekly remainder selects weekly'
$r=Sample 10 100;$r.Limits.primary.used_percent=100;$r.Limits.secondary.resets_at=$script:now.AddMinutes(5).ToUnixTimeSeconds()
Equal (Choose $r).ResetAt ($script:now.AddMinutes(5).LocalDateTime) 'Both exhausted still uses earlier weekly reset'
$r=Sample;$swap=$r.Limits.primary;$r.Limits.primary=$r.Limits.secondary;$r.Limits.secondary=$swap
Equal (Choose $r).Label '5 小时额度' 'Duration, not primary position, identifies windows'
Equal (Choose (Sample 60)).Label '5 小时额度' 'One-minute freshness boundary accepted'
Equal (Choose (Sample 61)) $null 'Older observations require official lookup'
Equal (Choose (Sample -1)) $null 'Future observations rejected'
$r=Sample
Equal (Select-LocalQuota $r $script:now $script:now.AddSeconds(-5)) $null 'Observation predating login metadata rejected'
Equal (Select-LocalQuota $r $script:now $r.ObservedAt).Label '5 小时额度' 'Login boundary accepted'
$r=Sample;$r.Limits.secondary=$null
Equal (Choose $r) $null 'Missing weekly window cannot be guessed'
$r=Sample;$r.Limits.limit_id='codex_review'
Equal (Choose $r) $null 'Another budget is not a chat quota'
foreach($bad in @($null,$true,'100',-1,101,[double]::NaN,[double]::PositiveInfinity)){
    $r=Sample;$r.Limits.secondary.used_percent=$bad
    Equal (Choose $r) $null 'Malformed usage rejected'
}
$r=Sample;$r.Limits.primary.window_minutes=15
Equal (Choose $r) $null 'Fifteen-minute window rejected'
$r=Sample;$r.Limits.secondary.window_minutes=300
Equal (Choose $r) $null 'Duplicate window rejected'
$r=Sample;$r.Limits.secondary.resets_at=$script:now.AddSeconds(-1).ToUnixTimeSeconds()
Equal (Choose $r) $null 'Expired weekly cycle rejected'
$r=Sample;$r.Limits.primary.resets_at=$script:now.AddSeconds(-1).ToUnixTimeSeconds()
Equal (Choose $r) $null 'Expired selected reset rejected'
$r=Sample;$r.Limits.primary.resets_at=$script:now.AddDays(1).ToUnixTimeSeconds()
Equal (Choose $r) $null 'Impossible five-hour horizon rejected'
$r=Sample;$r.Limits.secondary.resets_at=[long]::MaxValue
Equal (Choose $r) $null 'Overflow reset rejected'
$r=Sample;$r.Limits.primary.used_percent=$null
Equal (Choose $r) $null 'Incomplete primary usage rejected'
$r=Sample;$r.ObservedAt='not-a-date'
Equal (Choose $r) $null 'Untyped observation rejected'

foreach($bad in @($null,$true,'123',-1,1.4,[double]::NaN,[double]::PositiveInfinity,[long]::MaxValue)){
    $r=Sample 10 100;$r.Limits.primary.resets_at=$bad
    Equal (Choose $r) $null 'Incomplete or malformed unselected window also requires official lookup'
}
$root=Join-Path $PSScriptRoot ('.tmp\local-quota-'+[guid]::NewGuid().ToString('N'))
$homePath=Join-Path $root '中文 空格'
$dir=Join-Path $homePath 'sessions\2026\11\01'
[void][IO.Directory]::CreateDirectory($dir)
$auth=Join-Path $homePath 'auth.json'
[IO.File]::WriteAllText($auth,'fixture only - not a credential')
[IO.File]::SetLastWriteTimeUtc($auth,$login.UtcDateTime)
$path=Join-Path $dir 'rollout-current.jsonl'
function EventJson($Record,[switch]$Nested){
    $payload=@{type='token_count'}
    if($Nested){$payload.info=@{rate_limits=$Record.Limits}}else{$payload.rate_limits=$Record.Limits}
    @{timestamp=$Record.ObservedAt.ToString('o');type='event_msg';payload=$payload}|ConvertTo-Json -Compress -Depth 8
}
function WriteFixture([string]$Path,$Record,[string]$Prefix='', [string]$Suffix=''){
    [IO.File]::WriteAllText($Path,($Prefix+(EventJson $Record)+[char]10+$Suffix),[Text.UTF8Encoding]::new($false))
    [IO.File]::SetLastWriteTimeUtc($Path,$script:now.UtcDateTime)
}
WriteFixture $path (Sample)
$before=(Get-FileHash -LiteralPath $path).Hash
Equal (Read-LocalQuotaTail $path).ObservedAt (Sample).ObservedAt 'Tail reads only complete quota metadata'
Equal (Get-LocalCodexQuota $homePath $script:now).Label '5 小时额度' 'Old session folder with fresh events is discovered'
Equal (Get-FileHash -LiteralPath $path).Hash $before 'Reading never changes the session file'
$lock=[IO.FileStream]::new($auth,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
try{Equal (Get-LocalCodexQuota $homePath $script:now).Source 'Local' 'Credential content remains unopened even under an exclusive lock'}finally{$lock.Dispose()}
[IO.File]::SetLastWriteTimeUtc($auth,$script:now.UtcDateTime)
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Changed login metadata invalidates previous events'
[IO.File]::SetLastWriteTimeUtc($auth,$login.UtcDateTime)
WriteFixture $path (Sample 61)
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Fresh file timestamp cannot disguise stale event time'
WriteFixture $path (Sample) (('中'*50000)+[char]10)
Equal (Get-LocalCodexQuota $homePath $script:now).Source 'Local' 'Bounded tail handles a split UTF-8 prefix'
WriteFixture $path (Sample) '' '{"type":"event_msg","payload":{"type":"token_count","rate_limits":'
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Partial newest record never reuses older quota'
WriteFixture $path (Sample) '' ('{bad "rate_limits" "token_count"}'+[char]10)
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Malformed newest quota never falls back to an older one'
[IO.File]::WriteAllText($path,((EventJson (Sample) -Nested)+[char]10),[Text.UTF8Encoding]::new($false))
[IO.File]::SetLastWriteTimeUtc($path,$script:now.UtcDateTime)
Equal (Get-LocalCodexQuota $homePath $script:now).Source 'Local' 'Nested rate_limits spelling supported'
$other=Join-Path $dir 'rollout-other.jsonl'
WriteFixture $other (Sample 3 100)
Equal (Get-LocalCodexQuota $homePath $script:now).Label '周额度' 'Newest observation wins across files'
WriteFixture $path (Sample 3 77)
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Conflicting simultaneous observations require official lookup'
WriteFixture $path (Sample 10 77)
$r=Sample 2;$r.Limits.secondary=$null
WriteFixture $other $r
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Newer incomplete quota does not expose an older valid result'
for($i=1;$i -le 8;$i++){WriteFixture (Join-Path $dir ('rollout-capacity-'+$i+'.jsonl')) (Sample)}
Equal (Get-LocalCodexQuota $homePath $script:now) $null 'Excess active candidates use bounded fallback'
Equal (Get-LocalCodexQuota (Join-Path $root 'missing') $script:now) $null 'Missing local metadata safely falls back'

# Both paths below are mocked; never launch the real CLI or touch the real home.
$script:cliLookups=0;$script:networkCalls=0
$script:localFixture=Choose (Sample)
function Get-LocalCodexQuota{return $script:localFixture}
function Get-CodexCliPath{$script:cliLookups++;return 'synthetic-cli'}
function Read-CodexRateLimits{
    $script:networkCalls++
    [pscustomobject]@{rateLimits=[pscustomobject]@{limitId='codex'
        primary=[pscustomobject]@{windowDurationMins=300;usedPercent=22;resetsAt=$script:now.AddHours(1).ToUnixTimeSeconds()}
        secondary=[pscustomobject]@{windowDurationMins=10080;usedPercent=100;resetsAt=$script:now.AddDays(3).ToUnixTimeSeconds()}}}
}
Equal (Get-CodexQuota).Source 'Local' 'Fast path returns before CLI discovery'
Equal $script:cliLookups 0 'Fast path does not discover or start a CLI'
Equal $script:networkCalls 0 'Fast path makes no network call'
$script:localFixture=$null
Equal (Get-CodexQuota).Label '周额度' 'Official fallback retains weekly-zero rule'
Equal $script:networkCalls 1 'Missing local data causes exactly one official lookup'
Write-Host ('PASS: '+$script:checks+' local quota freshness, privacy, framing and fallback checks; synthetic files only, no real account or send.')
