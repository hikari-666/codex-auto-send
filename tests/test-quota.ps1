param([string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'))
$ErrorActionPreference='Stop'
$t=$null;$e=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($SourcePath,[ref]$t,[ref]$e)
if($e.Count){throw($e|Out-String)}
foreach($name in @('Select-QuotaWindow','Read-QuotaRpcResult','Read-CodexRateLimits','Get-DefaultSchedule','Resolve-Target')){
    $node=$ast.Find({param($n)$n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    if(-not $node){throw ('Missing function: '+$name)}
    . ([scriptblock]::Create($node.Extent.Text))
}
$script:checks=0
function Equal($Actual,$Expected,[string]$Label){
    if($Actual -cne $Expected){throw ($Label+': expected ['+$Expected+'], got ['+$Actual+']')}
    $script:checks++
}
function Throws([scriptblock]$Action,[string]$Label){
    $threw=$false;try{& $Action|Out-Null}catch{$threw=$true};Equal $threw $true $Label
}
function Window([int]$Minutes,$Used,[datetime]$Reset=[datetime]'2027-01-01T02:14:20'){
    [pscustomobject]@{windowDurationMins=$Minutes;usedPercent=$Used;resetsAt=([DateTimeOffset]::new($Reset)).ToUnixTimeSeconds()}
}
function Result($Primary,$Secondary){
    [pscustomobject]@{rateLimits=[pscustomobject]@{limitId='codex';primary=$Primary;secondary=$Secondary}}
}
$five=Window 300 25
$week=Window 10080 77 ([datetime]'2027-01-05T10:00:00')
$q=Select-QuotaWindow (Result $five $week)
Equal $q.Label '5 小时额度' 'Weekly remaining above zero always uses five-hour reset'
Equal $q.ResetAt ([datetime]'2027-01-01T02:14:20') 'Selected reset comes from correct window'
$five.usedPercent=100
Equal (Select-QuotaWindow (Result $five $week)).Label '5 小时额度' 'Exhausted five-hour quota does not switch to weekly'
$week.usedPercent=100
Equal (Select-QuotaWindow (Result $five $week)).Label '周额度' 'Zero weekly remaining switches to weekly'
Equal (Select-QuotaWindow (Result $five $week)).ResetAt ([datetime]'2027-01-05T10:00:00') 'Weekly reset selected'
$five.resetsAt=([DateTimeOffset]::new([datetime]'2027-01-10T12:00:00')).ToUnixTimeSeconds()
Equal (Select-QuotaWindow (Result $five $week)).ResetAt ([datetime]'2027-01-05T10:00:00') 'Both exhausted still selects weekly, never latest-of-two'
$week.usedPercent=99.9
Equal (Select-QuotaWindow (Result $five $week)).Label '5 小时额度' 'Positive fractional weekly remainder does not switch'
$week.usedPercent=101
Equal (Select-QuotaWindow (Result $five $week)).Label '周额度' 'Overused weekly quota has zero remaining'
$week.usedPercent=20
Equal (Select-QuotaWindow (Result $week $five)).Label '5 小时额度' 'Window duration wins over primary/secondary position'
Equal (Select-QuotaWindow (Result $five $null)).Label '5 小时额度' 'Missing weekly entry is not treated as zero'
Equal (Select-QuotaWindow (Result (Window 15 30) $week)) $null 'Fifteen-minute bucket is never mistaken for five hours'
Equal (Select-QuotaWindow (Result (Window 10080 100) $null)).Label '周额度' 'Zero weekly remaining can be read without a five-hour entry'
Equal (Select-QuotaWindow (Result $five (Window 10080 $null))) $null 'Unknown weekly usage is not guessed'
Equal (Select-QuotaWindow (Result $five (Window 10080 $true))) $null 'Boolean usage is not a percentage'
Equal (Select-QuotaWindow (Result $five (Window 10080 -1))) $null 'Negative usage is invalid'
Equal (Select-QuotaWindow (Result $five (Window 10080 '100'))) $null 'Malformed string usage is rejected'
Equal (Select-QuotaWindow (Result $five (Window 300 0))) $null 'Duplicate five-hour windows are ambiguous'
$bad=Window 10080 100;$bad.resetsAt=$null
Equal (Select-QuotaWindow (Result $five $bad)) $null 'Missing weekly reset cannot fall back to wrong window'
$bad.resetsAt=$true
Equal (Select-QuotaWindow (Result $five $bad)) $null 'Boolean reset is rejected'
$bad.resetsAt=-1
Equal (Select-QuotaWindow (Result $five $bad)) $null 'Negative reset is rejected'
$bad.resetsAt=[long]::MaxValue
Equal (Select-QuotaWindow (Result $five $bad)) $null 'Overflowing reset is rejected'
$map=Result (Window 300 0) (Window 10080 100)
$map.rateLimits.limitId='codex_other'
$map|Add-Member NoteProperty rateLimitsByLimitId ([pscustomobject]@{codex=(Result (Window 300 25) (Window 10080 30)).rateLimits;codex_other=$map.rateLimits})
Equal (Select-QuotaWindow $map).Label '5 小时额度' 'Explicit codex bucket takes precedence over another metered bucket'
$other=Result $five $week;$other.rateLimits.limitId='codex_review'
Equal (Select-QuotaWindow $other) $null 'Review quota is never used as Codex chat quota'
Equal (Select-QuotaWindow $null) $null 'Missing response has no invented quota'


# A local fake CLI checks raw UTF-8 framing, including Windows PowerShell 5.1's
# inherited console BOM. It never opens Codex, reads credentials, or uses a network.
$stubRoot=Join-Path $PSScriptRoot ('.tmp\quota-protocol-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stubRoot)
$stubPath=Join-Path $stubRoot 'quota-protocol.exe'
$stubCode=@'
using System;
using System.IO;
using System.Text;
public static class QuotaProtocolStub {
    public static int Main(string[] args) {
        using (var reader = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false, true), false)) {
            string line = reader.ReadLine();
            if (line == null || line.StartsWith("\uFEFF", StringComparison.Ordinal) || !line.Contains("\"initialize\"")) return 5;
            Console.WriteLine("{\"id\":1,\"result\":{}}");
            line = reader.ReadLine();
            if (line == null || !line.Contains("\"initialized\"")) return 6;
            line = reader.ReadLine();
            if (line == null || !line.Contains("\"account/rateLimits/read\"")) return 7;
            Console.WriteLine("{\"id\":2,\"result\":{\"rateLimits\":{\"limitId\":\"codex\",\"primary\":{\"windowDurationMins\":300,\"usedPercent\":22,\"resetsAt\":1798800000},\"secondary\":{\"windowDurationMins\":10080,\"usedPercent\":77,\"resetsAt\":1799200000}}}}");
            return 0;
        }
    }
}
'@
Add-Type -TypeDefinition $stubCode -OutputAssembly $stubPath -OutputType ConsoleApplication
$originalEncoding=[Console]::InputEncoding
try {
    [Console]::InputEncoding=[Text.UTF8Encoding]::new($true)
    $reply=Read-CodexRateLimits $stubPath
    Equal (Select-QuotaWindow $reply).Label '5 小时额度' 'Real pipe protocol works from UTF-8 console without emitting a BOM'
    Equal ([Console]::InputEncoding.GetPreamble().Length) 3 'Parent console encoding is restored after child startup'
} finally { [Console]::InputEncoding=$originalEncoding }

# Feed only synthetic JSON to the protocol reader; no CLI or account access occurs.
$frames=@('{"method":"notice","params":{}}','not-json','{"id":1,"result":{}}','{"id":2,"result":{"ok":true}}')-join[Environment]::NewLine
$reader=[IO.StringReader]::new($frames)
try{Equal (Read-QuotaRpcResult $reader 2 ([Diagnostics.Stopwatch]::StartNew())).ok $true 'Protocol skips initialization, notifications and non-JSON output'}finally{$reader.Dispose()}
$reader=[IO.StringReader]::new('{"id":2,"error":{"code":-32000}}')
try{Throws {Read-QuotaRpcResult $reader 2 ([Diagnostics.Stopwatch]::StartNew())} 'Protocol errors are not quota data'}finally{$reader.Dispose()}
$reader=[IO.StringReader]::new('')
try{Throws {Read-QuotaRpcResult $reader 2 ([Diagnostics.Stopwatch]::StartNew())} 'Closed process cannot invent a response'}finally{$reader.Dispose()}

$now=[datetime]'2026-12-31T23:00:37'
$defaults=Get-DefaultSchedule $now ([pscustomobject]@{ResetAt=[datetime]'2027-01-01T02:14:20';Label='5 小时额度'})
Equal $defaults.DayText '1' 'Displayed day follows the new year'
Equal $defaults.TimeText '02:16' 'Reset plus one minute rounds up'
Equal ($defaults.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2027-01-01 02:16:00' 'Future year retained'
Equal ((Resolve-Target '' '' $now $defaults).Target) $defaults.Target 'Blank inputs retain selected reset date'
$monthly=Get-DefaultSchedule ([datetime]'2028-02-29T23:59:00') ([pscustomobject]@{ResetAt=[datetime]'2028-03-01T00:08:00';Label='周额度'})
Equal ($monthly.Target.ToString('yyyy-MM-dd HH:mm:ss')) '2028-03-01 00:09:00' 'Leap-month boundary preserved'
Equal $monthly.DayText '1' 'Leap-month rollover displays first day'
Equal (Resolve-Target '1' '00:10' ([datetime]'2028-02-29T23:59:00') $monthly).Target ([datetime]'2028-03-01T00:10:00') 'Editing minutes keeps March'
$rounding=Get-DefaultSchedule $now ([pscustomobject]@{ResetAt=[datetime]'2026-12-31T23:58:01';Label='5h'})
Equal $rounding.Date ([datetime]'2027-01-01') 'Rounding alone can advance the year'
Equal $rounding.TimeText '00:00' 'Rounded midnight shown on the correct date'
$week=Get-DefaultSchedule ([datetime]'2026-12-28T08:00:00') ([pscustomobject]@{ResetAt=[datetime]'2027-01-03T11:04:00';Label='Weekly'})
Equal $week.DayText '3' 'Weekly reset may be several days ahead'
Equal (Resolve-Target '3' '09:00' ([datetime]'2026-12-28T08:00:00') $week).Target ([datetime]'2027-01-03T09:00:00') 'Weekly reset date survives a time edit'
Equal (Resolve-Target '29' '09:00' ([datetime]'2026-12-28T08:00:00') $week).Target ([datetime]'2026-12-29T09:00:00') 'Explicit future day in the current month is available'
$missing=Get-DefaultSchedule $now
Equal $missing.DayText '31' 'Missing quota defaults to today'
Equal $missing.TimeText '' 'No fixed delay fallback'
Equal $missing.Target $null 'Unavailable quota cannot arm a timer'
Throws {Resolve-Target '' '' $now $missing} 'Manual time required if quota is unavailable'
Equal ((Resolve-Target '31' '23:30' $now $missing).Target.ToString('yyyy-MM-dd HH:mm:ss')) '2026-12-31 23:30:00' 'Manual input still works'
Write-Host ('PASS: '+$script:checks+' quota-window, background-protocol and date checks; no UI, Codex CLI or account access.')
