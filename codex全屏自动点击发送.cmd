@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul
set "CX_SELF=%~f0"
powershell.exe -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $raw=[IO.File]::ReadAllText($env:CX_SELF,[Text.Encoding]::UTF8); $section=[regex]::Match($raw,'(?m)^:PSSCRIPT\r?$'); if (-not $section.Success) { throw 'Script section not found.' }; & ([scriptblock]::Create($raw.Substring($section.Index + $section.Length))); exit 1 } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }"
exit /b %errorlevel%

:PSSCRIPT
# codex 自动点击发送 — 执行体（由同文件的 cmd 部分提取后运行）
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = Join-Path $env:TEMP 'codex-send.log'
$runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $PID

function Log([string]$Message) {
    try {
        Add-Content -LiteralPath $log -Encoding UTF8 -Value ('{0}  [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $runId, $Message)
    } catch {
        Write-Host '   日志暂时无法写入，本次状态仍显示在窗口中。' -ForegroundColor Yellow
    }
}
function Line { Write-Host ('   ' + ('─' * 66)) -ForegroundColor DarkGray }
function Step([int]$Number, [string]$Text) {
    Write-Host ''
    Line
    Write-Host ('   {0:00}  /  {1}' -f $Number, $Text) -ForegroundColor Cyan
    Line
}
function Read-Input([string]$Prompt) {
    if ([Console]::IsInputRedirected) {
        Write-Host ($Prompt + ': ') -NoNewline
        $answer = [Console]::ReadLine()
        if ($null -eq $answer) { throw [OperationCanceledException]::new('输入已结束，任务已取消。') }
    } else {
        $answer = Read-Host $Prompt
    }
    if ($answer.Trim() -match '^(q|quit)$') { throw [OperationCanceledException]::new('任务已取消。') }
    return $answer.Trim()
}

function Get-CodexCliPath {
    foreach ($process in @(Get-Process ChatGPT -ErrorAction SilentlyContinue)) {
        try {
            if ($process.Path -notmatch '[\\/]OpenAI\.Codex_[^\\/]+[\\/]app[\\/]ChatGPT\.exe$') { continue }
            $candidate = Join-Path (Split-Path $process.Path -Parent) 'resources\codex.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        } catch { }
    }
    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        foreach ($package in @(Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue)) {
            $candidate = Join-Path $package.InstallLocation 'app\resources\codex.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
    return $null
}
function Read-QuotaRpcResult($Reader, [int]$Id, [Diagnostics.Stopwatch]$Clock) {
    $pending = $null
    while ($Clock.ElapsedMilliseconds -lt 10000) {
        if ($null -eq $pending) { $pending = $Reader.ReadLineAsync() }
        if (-not $pending.Wait(100)) { continue }
        $line = $pending.GetAwaiter().GetResult()
        $pending = $null
        if ($null -eq $line) { throw '额度接口已关闭。' }
        try { $message = $line | ConvertFrom-Json } catch { continue }
        if ($message.id -ne $Id) { continue }
        if ($null -ne $message.error) { throw '额度接口返回错误。' }
        return $message.result
    }
    throw '后台读取额度超时。'
}
function Read-CodexRateLimits([string]$Executable) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Executable
    $info.Arguments = 'app-server --stdio'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $info.WorkingDirectory = [IO.Path]::GetTempPath()
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    $started = $false
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        # .NET Framework inherits the console's stdin encoding, including its BOM.
        # The CMD uses UTF-8; JSON-RPC must start with JSON, not a UTF-8 preamble.
        $inputEncoding = [Console]::InputEncoding
        try {
            [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
            $started = $process.Start()
        } finally { [Console]::InputEncoding = $inputEncoding }
        $errorDrain = $process.StandardError.ReadToEndAsync()
        $initialize = @{ id = 1; method = 'initialize'; params = @{ clientInfo = @{ name = 'codex_auto_send'; version = '1.0' }; capabilities = @{ experimentalApi = $false } } }
        $process.StandardInput.WriteLine(($initialize | ConvertTo-Json -Compress -Depth 5))
        [void](Read-QuotaRpcResult $process.StandardOutput 1 $clock)
        $process.StandardInput.WriteLine('{"method":"initialized"}')
        $process.StandardInput.WriteLine('{"id":2,"method":"account/rateLimits/read","params":{}}')
        return Read-QuotaRpcResult $process.StandardOutput 2 $clock
    } finally {
        if ($started) {
            try { $process.StandardInput.Close() } catch { }
            if (-not $process.WaitForExit(500)) { $process.Kill(); [void]$process.WaitForExit(2000) }
        }
        $process.Dispose()
    }
}
function Select-QuotaWindow($Result) {
    if ($null -eq $Result) { return $null }
    $bucket = $null
    if ($null -ne $Result.rateLimitsByLimitId -and $null -ne $Result.rateLimitsByLimitId.PSObject.Properties['codex']) {
        $bucket = $Result.rateLimitsByLimitId.codex
    } elseif ($null -ne $Result.rateLimits -and $Result.rateLimits.limitId -in @($null, '', 'codex')) {
        $bucket = $Result.rateLimits
    }
    if ($null -eq $bucket) { return $null }
    $windows = @($bucket.primary, $bucket.secondary) | Where-Object { $null -ne $_ -and $_.windowDurationMins -is [ValueType] -and $_.windowDurationMins -isnot [bool] }
    $fiveHour = @($windows | Where-Object { $_.windowDurationMins -eq 300 })
    $weekly = @($windows | Where-Object { $_.windowDurationMins -eq 10080 })
    if ($fiveHour.Count -gt 1 -or $weekly.Count -gt 1) { return $null }
    $selected = $null
    $label = '5 小时额度'
    if ($weekly.Count -eq 1) {
        if ($null -eq $weekly[0].usedPercent -or $weekly[0].usedPercent -isnot [ValueType] -or $weekly[0].usedPercent -is [bool]) { return $null }
        $used = [double]$weekly[0].usedPercent
        if ([double]::IsNaN($used) -or [double]::IsInfinity($used) -or $used -lt 0) { return $null }
        if ($used -ge 100) { $selected = $weekly[0]; $label = '周额度' }
    }
    if ($null -eq $selected -and $fiveHour.Count -eq 1) { $selected = $fiveHour[0] }
    if ($null -eq $selected -or $null -eq $selected.resetsAt -or $selected.resetsAt -isnot [ValueType] -or $selected.resetsAt -is [bool]) { return $null }
    try {
        $epoch = [long]$selected.resetsAt
        if ($epoch -le 0) { return $null }
        $reset = [DateTimeOffset]::FromUnixTimeSeconds($epoch).LocalDateTime
    } catch { return $null }
    return [pscustomobject]@{ ResetAt = $reset; Label = $label }
}
function Read-LocalQuotaTail([string]$Path) {
    $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $length = $stream.Length
        $offset = [math]::Max(0, $length - 131072)
        [void]$stream.Seek($offset, [IO.SeekOrigin]::Begin)
        $buffer = [byte[]]::new([int]($length - $offset))
        $count = 0
        while ($count -lt $buffer.Length) {
            $read = $stream.Read($buffer, $count, $buffer.Length - $count)
            if ($read -eq 0) { break }
            $count += $read
        }
        if ($count -eq 0) { return $null }
        $first = if ($offset -gt 0) { [Array]::IndexOf($buffer, [byte]10, 0, $count) + 1 } else { 0 }
        $last = [Array]::LastIndexOf($buffer, [byte]10, $count - 1, $count)
        if ($last -lt $first) { return $null }
        if ($last -ne $count - 1) { return [pscustomobject]@{ ObservedAt = $null; Limits = $null } }
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($buffer, $first, $last - $first + 1)
        $lines = $text.Split([char]10)
        for ($i = $lines.Length - 1; $i -ge 0; $i--) {
            if (-not $lines[$i].Contains('"rate_limits"') -or -not $lines[$i].Contains('token_count')) { continue }
            try { $record = $lines[$i] | ConvertFrom-Json } catch { return [pscustomobject]@{ ObservedAt = $null; Limits = $null } }
            if ($record.type -ne 'event_msg' -or $record.payload.type -ne 'token_count') { continue }
            $limits = $record.payload.rate_limits
            if ($null -eq $limits) { $limits = $record.payload.info.rate_limits }
            if ($null -eq $limits) { continue }
            $limitId = if ($limits.PSObject.Properties['limitId']) { $limits.limitId } else { $limits.limit_id }
            if ($limitId -notin @($null, '', 'codex')) { continue }
            $observed = [DateTimeOffset]::MinValue
            if ([string]$record.timestamp -notmatch '(?:Z|[+-][0-9]{2}:[0-9]{2})$' -or
                -not [DateTimeOffset]::TryParse([string]$record.timestamp, [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$observed)) {
                return [pscustomobject]@{ ObservedAt = $null; Limits = $null }
            }
            return [pscustomobject]@{ ObservedAt = $observed; Limits = $limits }
        }
        return $null
    } finally { $stream.Dispose() }
}
function Select-LocalQuota($Record, [DateTimeOffset]$Now, [DateTimeOffset]$NotBefore) {
    if ($null -eq $Record -or $Record.ObservedAt -isnot [DateTimeOffset]) { return $null }
    $age = ($Now - $Record.ObservedAt).TotalSeconds
    if ($age -lt 0 -or $age -gt 60 -or $Record.ObservedAt -lt $NotBefore) { return $null }
    $limits = $Record.Limits
    if ($null -eq $limits) { return $null }
    $limitId = if ($limits.PSObject.Properties['limitId']) { $limits.limitId } else { $limits.limit_id }
    if ($limitId -notin @($null, '', 'codex')) { return $null }
    $windows = @()
    foreach ($name in @('primary', 'secondary')) {
        $window = $limits.$name
        if ($null -eq $window) { return $null }
        $windows += [pscustomobject]@{
            windowDurationMins = $(if ($window.PSObject.Properties['windowDurationMins']) { $window.windowDurationMins } else { $window.window_minutes })
            usedPercent = $(if ($window.PSObject.Properties['usedPercent']) { $window.usedPercent } else { $window.used_percent })
            resetsAt = $(if ($window.PSObject.Properties['resetsAt']) { $window.resetsAt } else { $window.resets_at })
        }
    }
    if (@($windows | Where-Object windowDurationMins -eq 300).Count -ne 1 -or
        @($windows | Where-Object windowDurationMins -eq 10080).Count -ne 1) { return $null }
    try {
        foreach ($window in $windows) {
            if ($window.usedPercent -isnot [ValueType] -or $window.usedPercent -is [bool] -or
                $window.resetsAt -isnot [ValueType] -or $window.resetsAt -is [bool]) { return $null }
            $used = [double]$window.usedPercent
            if ([double]::IsNaN($used) -or [double]::IsInfinity($used) -or $used -lt 0 -or $used -gt 100) { return $null }
            $epoch = [double]$window.resetsAt
            if ([double]::IsNaN($epoch) -or [double]::IsInfinity($epoch) -or $epoch -le 0 -or $epoch -ne [math]::Floor($epoch)) { return $null }
            $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$window.resetsAt)
            if ($reset -gt $Record.ObservedAt.AddMinutes([double]$window.windowDurationMins + 1)) { return $null }
            if ($window.windowDurationMins -eq 10080 -and $reset -le $Now) { return $null }
        }
        $quota = Select-QuotaWindow ([pscustomobject]@{
            rateLimits = [pscustomobject]@{ limitId = 'codex'; primary = $windows[0]; secondary = $windows[1] }
        })
        if ($null -eq $quota -or $quota.ResetAt -le $Now.LocalDateTime) { return $null }
        $quota | Add-Member NoteProperty Source 'Local'
        $quota | Add-Member NoteProperty ObservedAt $Record.ObservedAt
        return $quota
    } catch { return $null }
}
function Resolve-CodexHome([string]$HomePath = '') {
    if (-not $HomePath) {
        $profilePath = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
        $HomePath = if ($env:CODEX_HOME) { [Environment]::ExpandEnvironmentVariables($env:CODEX_HOME.Trim().Trim('"')) } else { Join-Path $profilePath '.codex' }
        if ($HomePath -eq '~' -or $HomePath.StartsWith('~\') -or $HomePath.StartsWith('~/')) { $HomePath = $profilePath + $HomePath.Substring(1) }
    }
    $HomePath = [IO.Path]::GetFullPath($HomePath)
    if ($HomePath.StartsWith('\\')) { return $null }
    return $HomePath
}
function Get-LocalCodexQuota([string]$HomePath = '', [DateTimeOffset]$Now = [DateTimeOffset]::Now) {
    try {
        $HomePath = Resolve-CodexHome $HomePath
        if (-not $HomePath) { return $null }
        # Only credential-file metadata is read; never open or copy its contents.
        $auth = [IO.FileInfo]::new((Join-Path $HomePath 'auth.json'))
        if (-not $auth.Exists) { return $null }
        $notBefore = [DateTimeOffset]::new($auth.LastWriteTimeUtc)
        $root = [IO.DirectoryInfo]::new((Join-Path $HomePath 'sessions'))
        if (-not $root.Exists -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $null }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
        $pending.Push($root)
        $files = [Collections.Generic.List[IO.FileInfo]]::new()
        while ($pending.Count) {
            if ($clock.ElapsedMilliseconds -gt 250) { return $null }
            $directory = $pending.Pop()
            foreach ($file in $directory.EnumerateFiles('rollout-*.jsonl')) {
                if ($clock.ElapsedMilliseconds -gt 250) { return $null }
                if (-not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $file.LastWriteTimeUtc -ge $Now.UtcDateTime.AddSeconds(-60)) {
                    $files.Add($file)
                    if ($files.Count -gt 8) { return $null }
                }
            }
            foreach ($child in $directory.EnumerateDirectories()) {
                if (-not ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $pending.Push($child) }
            }
        }
        $latest = $null
        foreach ($file in $files) {
            $record = Read-LocalQuotaTail $file.FullName
            if ($null -eq $record) { continue }
            if ($null -eq $record.ObservedAt) { return $null }
            if ($null -eq $latest -or $record.ObservedAt -gt $latest.ObservedAt) { $latest = $record }
            elseif ($record.ObservedAt -eq $latest.ObservedAt) {
                $oldQuota = Select-LocalQuota $latest $Now $notBefore
                $newQuota = Select-LocalQuota $record $Now $notBefore
                if ($null -eq $oldQuota -or $null -eq $newQuota -or $oldQuota.Label -ne $newQuota.Label -or $oldQuota.ResetAt -ne $newQuota.ResetAt) { return $null }
            }
        }
        $auth.Refresh()
        if (-not $auth.Exists -or $auth.LastWriteTimeUtc -ne $notBefore.UtcDateTime) { return $null }
        return Select-LocalQuota $latest $Now $notBefore
    } catch { return $null }
}

function Get-CodexQuota {
    $local = Get-LocalCodexQuota
    if ($null -ne $local) { return $local }
    try {
        $cli = Get-CodexCliPath
        if (-not $cli) { return $null }
        return Select-QuotaWindow (Read-CodexRateLimits $cli)
    } catch { return $null }
}

function Get-DefaultSchedule([datetime]$Now, $Quota = $null) {
    $target = $null
    $message = '未读到额度倒计时，请手动填写时间。'
    if ($null -ne $Quota -and $null -ne $Quota.ResetAt) {
        $after = ([datetime]$Quota.ResetAt).AddMinutes(1)
        $rounded = [datetime]::new($after.Year, $after.Month, $after.Day, $after.Hour, $after.Minute, 0)
        if ($after -gt $rounded) { $rounded = $rounded.AddMinutes(1) }
        if ($rounded -gt $Now) { $target = $rounded; $message = $Quota.Label + '刷新后 1 分钟（按分钟向上取整）' }
    }
    $date = if ($target) { $target.Date } else { $Now.Date }
    return [pscustomobject]@{
        Date = $date
        DayText = [string]$date.Day
        TimeText = $(if ($null -ne $target) { $target.ToString('HH:mm') } else { '' })
        Target = $target
        Message = $message
    }
}
function Resolve-Target([string]$DayText, [string]$TimeText, [datetime]$Now, $Defaults = $null, $DisplayedDate = $null) {
    if ($null -eq $Defaults) { $Defaults = Get-DefaultSchedule $Now }
    $dayValue = $DayText.Trim()
    $timeValue = $TimeText.Trim().Replace('：', ':')
    if (-not $dayValue) { $dayValue = $Defaults.DayText }
    if (-not $timeValue) { $timeValue = $Defaults.TimeText }
    if (-not $timeValue) { throw '未读到额度倒计时，请手动填写时间，例如 14:30。' }
    if ($dayValue -notmatch '^[0-9]{1,2}$') { throw '日只接受 1 到 31 的整数。' }
    $dayNumber = [int]$dayValue
    if ($dayNumber -lt 1 -or $dayNumber -gt 31) { throw '日只接受 1 到 31 的整数。' }
    if ($timeValue -notmatch '^([0-9]{1,2}):([0-9]{2})$') { throw '时间请写成 04:00 或 4:00。' }
    $hourNumber = [int]$Matches[1]
    $minuteNumber = [int]$Matches[2]
    if ($hourNumber -gt 23 -or $minuteNumber -gt 59) { throw '小时范围 0–23，分钟范围 00–59。' }
    # Editing only the time must keep the year and month displayed with the day.
    $month = $Defaults.Date
    if ($DisplayedDate -and $dayNumber -eq $DisplayedDate.Day) {
        $month = $DisplayedDate
    } elseif ($dayNumber -ne $month.Day) {
        # For a new day prefer this month when it is still available, otherwise retain the suggested month.
        $inCurrentMonth = $dayNumber -ge $Now.Day -and $dayNumber -le [datetime]::DaysInMonth($Now.Year, $Now.Month)
        if ($inCurrentMonth -or $month -lt $Now.Date) { $month = $Now }
    }
    if ($dayNumber -gt [datetime]::DaysInMonth($month.Year, $month.Month)) {
        throw ('{0:yyyy-MM} 没有 {1} 日，请重新输入。' -f $month, $dayNumber)
    }
    $target = [datetime]::new($month.Year, $month.Month, $dayNumber, $hourNumber, $minuteNumber, 0)
    $tomorrow = $false
    if ($target -le $Now) {
        if ($target -eq $Defaults.Target) { throw '默认目标时间已过，请修改时间或重新打开窗口。' }
        if ($target.Date -ne $Now.Date) { throw '所选日期已经过去，请重新填写日期。' }
        $target = $target.AddDays(1)
        $tomorrow = $true
    }
    return [pscustomobject]@{ Target = $target; NeedsTomorrow = $tomorrow }
}
function Get-SendState([object[]]$Editors, [string]$EditorKey = '') {
    if ($EditorKey) { $Editors = @($Editors | Where-Object { $_.Key -ceq $EditorKey }) }
    if (-not $Editors -or @($Editors | Where-Object { $null -eq $_.Text -or $_.EditorCount -ne 1 }).Count -gt 0) {
        return [pscustomobject]@{ State = 'Unreadable'; Editor = $null }
    }
    $filled = @($Editors | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Text) })
    if ($filled.Count -eq 0) { return [pscustomobject]@{ State = 'Empty'; Editor = $null } }
    if ($filled.Count -gt 1) { return [pscustomobject]@{ State = 'Ambiguous'; Editor = $null } }
    $editor = $filled[0]
    if ($editor.ButtonCount -ne 1 -or -not $editor.Enabled -or $editor.Busy) {
        return [pscustomobject]@{ State = 'Retry'; Editor = $editor }
    }
    return [pscustomobject]@{ State = 'Ready'; Editor = $editor }
}
function Initialize-Automation {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    if ('CodexSendNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CodexSendNative {
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int command);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] private static extern bool SwitchDesktop(IntPtr desktop);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr desktop);
    // Query just the persisted composer map. SQLITE_OPEN_READONLY: never create or update a Codex database.
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_open_v2(byte[] path, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_prepare_v2(IntPtr db, string sql, int len, out IntPtr stmt, IntPtr tail);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_busy_timeout(IntPtr db, int milliseconds);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_step(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern IntPtr sqlite3_column_text16(IntPtr stmt, int col);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] private static extern int sqlite3_close(IntPtr db);
    public static string ReadDrafts(string path) {
        IntPtr db = IntPtr.Zero, stmt = IntPtr.Zero;
        try {
            const string sql = "SELECT value FROM settings WHERE scope='atom' AND key='composer-prompt-drafts-v2'";
            if (sqlite3_open_v2(System.Text.Encoding.UTF8.GetBytes(path + "\0"), out db, 1, IntPtr.Zero) != 0 ||
                sqlite3_busy_timeout(db, 250) != 0 || sqlite3_prepare_v2(db, sql, -1, out stmt, IntPtr.Zero) != 0) throw new InvalidOperationException();
            int rc = sqlite3_step(stmt);
            if (rc == 101) return "{}";
            if (rc != 100) throw new InvalidOperationException();
            return Marshal.PtrToStringUni(sqlite3_column_text16(stmt, 0));
        } finally {
            if (stmt != IntPtr.Zero) sqlite3_finalize(stmt);
            if (db != IntPtr.Zero) sqlite3_close(db);
        }
    }
    public static bool Locked() {
        IntPtr desktop = OpenInputDesktop(0, false, 0x0100);
        if (desktop == IntPtr.Zero) return true;
        try { return !SwitchDesktop(desktop); }
        finally { CloseDesktop(desktop); }
    }
}
'@
}
function Get-CodexWindow {
    $processIds = @(Get-Process ChatGPT -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -match '[\\/]OpenAI\.Codex_[^\\/]+[\\/]app[\\/]ChatGPT\.exe$'
    } | ForEach-Object { $_.Id })
    $windows = @()
    if ($processIds.Count -gt 0) {
        $ae = [System.Windows.Automation.AutomationElement]
        foreach ($element in $ae::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
            $current = $element.Current
            $handle = [IntPtr]$current.NativeWindowHandle
            if ($current.ProcessId -in $processIds -and $handle -ne [IntPtr]::Zero -and [CodexSendNative]::IsWindowVisible($handle)) {
                $windows += [pscustomobject]@{ Id = $current.ProcessId; MainWindowHandle = $handle }
            }
        }
    }
    if ($windows.Count -gt 1) { throw '发现多个 Codex 窗口。请只保留目标窗口后重新设置。' }
    if ($windows.Count -eq 1) { return $windows[0] }
    return $null
}
function Focus-Codex([IntPtr]$Handle) {
    if ([CodexSendNative]::IsIconic($Handle)) { [void][CodexSendNative]::ShowWindow($Handle, 9) }
    [void][CodexSendNative]::ShowWindow($Handle, 3)
    Start-Sleep -Milliseconds 250
    $foreground = [CodexSendNative]::GetForegroundWindow()
    [uint32]$foregroundProcess = 0
    $foregroundThread = [CodexSendNative]::GetWindowThreadProcessId($foreground, [ref]$foregroundProcess)
    $ownThread = [CodexSendNative]::GetCurrentThreadId()
    $attached = $false
    try {
        if ($foregroundThread -ne 0 -and $foregroundThread -ne $ownThread) {
            $attached = [CodexSendNative]::AttachThreadInput($ownThread, $foregroundThread, $true)
        }
        [void][CodexSendNative]::BringWindowToTop($Handle)
        [void][CodexSendNative]::SetForegroundWindow($Handle)
    } finally {
        if ($attached) { [void][CodexSendNative]::AttachThreadInput($ownThread, $foregroundThread, $false) }
    }
    Start-Sleep -Milliseconds 400
    return ([CodexSendNative]::GetForegroundWindow() -eq $Handle -and [CodexSendNative]::IsZoomed($Handle))
}
function Read-ComposerText($Composer) {
    $value = $null
    try { $value = $Composer.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { }
    if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
    # Chromium can report a blank Value while its document already contains the draft.
    try {
        $document = $Composer.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1)
        if ($null -ne $document) { return $document }
    } catch { }
    return $value
}
function Get-DraftHash([string]$Text) {
    $Text = $Text.Replace([string][char]13 + [char]10, [string][char]10).Replace([char]13, [char]10).TrimEnd([char]10)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))) }
    finally { $sha.Dispose() }
}
function Get-DraftLines($Blocks, [int]$Depth = 0) {
    if ($Depth -gt 24) { throw '草稿嵌套过深，无法安全核对。' }
    foreach ($block in $Blocks) {
        if ($block.type -in 'paragraph', 'heading', 'code_block') {
            # Chromium omits visual paragraph gaps and inline styling from the accessible value.
            if ($block.type -eq 'paragraph' -and $block.attrs.paragraphGap -eq $true -and -not $block.content) { continue }
            $parts = foreach ($part in $block.content) {
                if ($part.type -eq 'text' -and $part.text -is [string]) { $part.text }
                elseif ($part.type -in 'hardBreak', 'hard_break') { [string][char]10 }
                else { throw '草稿中包含无法核对的非文字内容。' }
            }
            $parts -join ''
        } elseif ($block.type -in 'ordered_list', 'list') {
            # UI Automation includes the rendered list markers, not the Markdown source.
            $number = 1
            if ($null -ne $block.attrs.startingNumber) { $number = [int]$block.attrs.startingNumber }
            foreach ($item in $block.content) {
                if ($item.type -ne 'regular_list_item') { throw '草稿包含无法核对的列表项。' }
                $lines = @(Get-DraftLines $item.content ($Depth + 1))
                if (-not $lines.Count -or [string]::IsNullOrWhiteSpace($lines[0])) { throw '列表中有空项目，请确认草稿后再开始。' }
                $prefix = if ($block.type -eq 'ordered_list') { [string]$number + '. ' } else { '• ' }
                $lines[0] = $prefix + $lines[0]
                $lines
                $number++
            }
        } elseif ($block.type -eq 'blockquote') {
            Get-DraftLines $block.content ($Depth + 1)
        } else { throw '草稿中有无法核对的格式，请检查后重试。' }
    }
}
function ConvertFrom-DraftMap($Map) {
    $uuid = '[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
    $local = [Collections.Generic.List[object]]::new()
    $other = [Collections.Generic.List[object]]::new()
    $mirrors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Map.PSObject.Properties) {
        $id = ''
        if ($entry.Name -cmatch ('^local:(' + $uuid + ')\z')) { $id = $Matches[1] }
        $doc = $entry.Value.prompt.document
        $hash = ''
        $issue = ''
        try {
            if ($doc.type -ne 'doc') { throw '无法核对本机草稿格式。' }
            $text = @(Get-DraftLines $doc.content) -join [char]10
            if ([string]::IsNullOrWhiteSpace($text)) { continue }
            $hash = Get-DraftHash $text
        } catch {
            # An unsupported document must not hide the other chats' drafts.
            $issue = '无法从本机记录读取草稿，请检查输入框内容。'
        }
        # This digest only collapses a provisional mirror in the same read.
        $stamp = Get-DraftHash (ConvertTo-Json -InputObject $entry.Value -Depth 100 -Compress)
        $draft = [pscustomobject]@{ Thread = $id; Title = ''; Hash = $hash; Stamp = $stamp; Issue = $issue }
        if ($id) {
            $local.Add($draft)
            [void]$mirrors.Add($stamp)
        } else {
            $other.Add([pscustomobject]@{ Draft = $draft; Provisional = $entry.Name -cmatch ('^client-new-thread:' + $uuid + '\z') })
        }
    }
    # Codex can mirror a local draft under a provisional client key. Never merge two local chats.
    foreach ($draft in $local) { $draft }
    foreach ($item in $other) {
        if ($item.Provisional -and $mirrors.Contains($item.Draft.Stamp)) { continue }
        $item.Draft
    }
}
function Get-LocalDraft {
    $root = Resolve-CodexHome
    if (-not $root) { return $null }
    $db = [IO.FileInfo]::new((Join-Path $root '.codex-global-state.sqlite'))
    if (-not $db.Exists) { return $null }
    if ($db.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '无法安全核对本机草稿。' }
    try {
        $json = [CodexSendNative]::ReadDrafts($db.FullName)
        if (-not $json -or $json.Length -gt 4194304 -or -not $json.TrimStart().StartsWith('{')) { throw 'Invalid map' }
        $map = $json | ConvertFrom-Json -ErrorAction Stop
    } catch { throw '本机草稿暂时不可读，请稍后重试。' }
    $drafts = @(ConvertFrom-DraftMap $map)
    $byId = @{}
    foreach ($draft in $drafts) {
        if ($draft.Thread) { $byId[$draft.Thread] = $draft }
    }
    if ($byId.Count) {
        $index = [IO.FileInfo]::new((Join-Path $root 'session_index.jsonl'))
        if ($index.Exists -and $index.Length -le 8388608 -and -not ($index.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try {
                foreach ($line in [IO.File]::ReadLines($index.FullName)) {
                    if ($line -cnotmatch '"id"\s*:\s*"([0-9a-f-]+)"' -or -not $byId.ContainsKey($Matches[1])) { continue }
                    $item = $line | ConvertFrom-Json -ErrorAction Stop
                    if ($byId.ContainsKey($item.id) -and $item.thread_name -is [string]) { $byId[$item.id].Title = $item.thread_name }
                }
            } catch { throw '无法核对原聊天标题，请稍后重试。' }
        }
    }
    $drafts
}
function Open-BoundThread([guid]$Thread) {
    # Only a validated local thread ID, never a URL or command from draft text.
    $options = [Windows.System.LauncherOptions,Windows.System,ContentType=WindowsRuntime]::new()
    $options.TargetApplicationPackageFamilyName = 'OpenAI.Codex_2p2nqsd0c76g0'
    [void][Windows.System.Launcher,Windows.System,ContentType=WindowsRuntime]::LaunchUriAsync([uri]('codex://threads/' + $Thread.ToString('D')), $options)
}
function Read-Chat([IntPtr]$Handle, [string]$Wanted = '') {
    $ae = [System.Windows.Automation.AutomationElement]
    $scope = [System.Windows.Automation.TreeScope]::Descendants
    $window = $ae::FromHandle($Handle)
    $buttons = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $cache = [System.Windows.Automation.CacheRequest]::new()
    $cache.Add($ae::ClassNameProperty)
    $cache.Push()
    try { $all = $window.FindAll($scope, $buttons) } finally { $cache.Pop() }
    $titles = @($all | Where-Object { $_.Cached.ClassName -match '(^|\s)text-conversation-title(\s|$)' -and -not $_.Current.IsOffscreen })
    if ($titles.Count -gt 1) { throw '无法唯一确认当前聊天。' }
    $title = if ($titles.Count -eq 1) { $titles[0].Current.Name } else { '' }
    if (-not $Wanted) { $Wanted = $title }
    $row = $null
    $rowKey = ''
    if ($Wanted) {
        $name = [System.Windows.Automation.PropertyCondition]::new($ae::NameProperty, $Wanted)
        $group = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Group)
        $condition = [System.Windows.Automation.AndCondition]::new($group, $name)
        # shortcut: only the observed Codex thread-row container is navigable; recheck after a layout change.
        $rows = @($window.FindAll($scope, $condition) | Where-Object {
            $_.Current.ClassName -match '(^|\s)sidebar-item(\s|$)' -and
            $_.Current.ClassName.Contains('data-[app-action-sidebar-thread-selected=true]') -and
            [string]::Equals($_.Current.Name, $Wanted, [StringComparison]::Ordinal)
        })
        if ($rows.Count -gt 1) { throw '侧栏中存在同名聊天，无法唯一定位。' }
        if ($rows.Count -eq 1) {
            $row = $rows[0]
            $rowKey = $row.GetRuntimeId() -join '.'
        }
    }
    return [pscustomobject]@{ Title = $title; Row = $row; RowKey = $rowKey }
}
function New-DraftBinding([ref]$Excluded, $Control = $null) {
    $window = Get-CodexWindow
    if (-not $window) { throw '未找到 Codex 窗口，本次未发送。' }
    $handle = $window.MainWindowHandle
    if ([CodexSendNative]::IsIconic($handle) -and -not (Focus-Codex $handle)) {
        throw '未能恢复并前置 Codex，本次未发送。'
    }
    try { $saved = @(Get-LocalDraft | Where-Object { $_ }) }
    catch {
        # The live composer is still usable while the local draft index is busy.
        $saved = @()
        if ($Control) { $Control.IndexUnavailable = $true }
        Log '未能读取后台草稿，仅处理可见输入框。'
    }
    $targets = [Collections.Generic.List[object]]::new()
    $claimed = @()
    $missed = 0
    $chat = $null
    # A cold Chromium accessibility tree can be empty on first access.
    for ($i = 0; $i -lt 10; $i++) {
        if ($i) { Start-Sleep -Milliseconds 150 }
        try { $editors = @(Read-UI $handle); $state = Get-SendState $editors }
        catch { $editors = @(); $state = $null }
        if ($state.State -in 'Ready', 'Retry', 'Ambiguous' -or ($saved.Count -and $i -ge 2)) { break }
    }
    if ($editors.Count -eq 1) {
        try { $chat = Read-Chat $handle } catch { $chat = $null }
    }

    # Process visible composers first. A newly edited composer can be ahead of the local index.
    $visible = @($editors | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Text) })
    $pinned = $editors.Count -gt 1 -or -not $chat.Title
    foreach ($editor in $visible) {
        if (-not $editor.Key -or $editor.EditorCount -ne 1 -or
            @($editors | Where-Object { $_.Key -ceq $editor.Key }).Count -ne 1) {
            $missed++
            continue
        }
        $match = $null
        if ($pinned) {
            # Untitled panes have only editor keys. Count simultaneous copies once across UI and storage.
            $hash = Get-DraftHash $editor.Text
            $copies = @($saved | Where-Object { $_.Hash -ceq $hash })
            if ($copies.Count -gt @($visible | Where-Object { (Get-DraftHash $_.Text) -ceq $hash }).Count) {
                # More indexed chats than panes. Use distinct thread IDs instead of guessing pane order.
                continue
            }
            $claimed += $copies
        } else {
            $named = @($saved | Where-Object { $_.Title -ceq $chat.Title })
            if ($named.Count -eq 1) { $match = $named[0]; $claimed += $match }
            $claimed += @($saved | Where-Object { -not $_.Title -and $_.Hash -ceq (Get-DraftHash $editor.Text) })
        }
        $targets.Add([pscustomobject]@{
            Handle = $handle; ProcessId = $window.Id; Key = $editor.Key; Pinned = $pinned
            Thread = [string]$match.Thread; Title = [string]$chat.Title; RowKey = [string]$chat.RowKey
        })
    }
    foreach ($draft in $saved) {
        if ($claimed -contains $draft) { continue }
        # An unfamiliar stored format can still expose usable text in the actual composer.
        if (-not $draft.Thread -or -not $draft.Title -or $draft.Title -ceq $chat.Title -or
            @($saved | Where-Object { $_.Title -ceq $draft.Title }).Count -ne 1) {
            $missed++
            continue
        }
        $targets.Add([pscustomobject]@{
            Handle = $handle; ProcessId = $window.Id; Key = ''; Pinned = $false
            Thread = $draft.Thread; Title = $draft.Title; RowKey = ''
        })
    }
    if ($null -ne $Excluded) { $Excluded.Value = $missed }
    if (-not $targets.Count) {
        if ($Control.IndexUnavailable) { throw '后台草稿暂时不可读，当前也没有可发送的草稿。' }
        if ($saved.Count -eq 1 -and $saved[0].Issue) { throw $saved[0].Issue }
        if ($missed) { throw '无法定位草稿所在的聊天，本次未发送。' }
        if (-not $editors.Count) { throw '无法读取 Codex 输入区，本次未发送。' }
        throw '到点没有可发送的草稿，本次未发送。'
    }
    $targets
}
function Get-BoundDraft($Binding) {
    if (-not $Binding.Thread) { return }
    # A background thread must still exist under one unambiguous title before navigation.
    $found = @(Get-LocalDraft | Where-Object { $_.Title -ceq $Binding.Title })
    if ($found.Count -ne 1 -or $found[0].Thread -cne $Binding.Thread) {
        throw '草稿已清空或聊天无法定位，已跳过。'
    }
    $found[0]
}
function Test-DraftBinding($Binding, $Chat, $Editor) {
    if ([string]::IsNullOrWhiteSpace($Editor.Text)) { return $false }
    if ($Binding.Pinned) { return ($Binding.Key -and $Binding.Key -ceq $Editor.Key) }
    if (-not [string]::Equals($Chat.Title, $Binding.Title, [StringComparison]::Ordinal)) { return $false }
    if ($Binding.RowKey -and $Chat.RowKey -and $Binding.RowKey -cne $Chat.RowKey) { return $false }
    return ($Binding.Thread -or ($Binding.Key -and ($Binding.Key -ceq $Editor.Key -or
        ($Binding.RowKey -and $Binding.RowKey -ceq $Chat.RowKey))))
}
function Read-UI([IntPtr]$Handle) {
    $ae = [System.Windows.Automation.AutomationElement]
    $scope = [System.Windows.Automation.TreeScope]::Descendants
    $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    $window = $ae::FromHandle($Handle)
    $editCondition = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    $buttonCondition = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $allEditors = $window.FindAll($scope, $editCondition)
    $results = @()
    foreach ($composer in $allEditors) {
        $current = $composer.Current
        if ($current.IsOffscreen -or $current.ClassName -notmatch '(^|\s)ProseMirror(\s|$)') { continue }
        if ($current.BoundingRectangle.Width -le 0 -or $current.BoundingRectangle.Height -le 0) { continue }
        $container = $walker.GetParent($composer)
        # shortcut: 当前版本使用 ComposerLayoutBody 容器；布局改名时停止发送并更新此选择器。
        for ($depth = 0; $depth -lt 8 -and $null -ne $container; $depth++) {
            if ($container.Current.ClassName -match '(^|\s)ComposerLayoutBody-') { break }
            $container = $walker.GetParent($container)
        }
        if ($null -eq $container -or $depth -ge 8) {
            $results += [pscustomobject]@{ Text = $null; Key = ''; EditorCount = 0; ButtonCount = 0; Enabled = $false; Busy = $false }
            continue
        }
        $text = Read-ComposerText $composer
        $buttons = @()
        $busy = $false
        foreach ($element in $container.FindAll($scope, $buttonCondition)) {
            $buttonState = $element.Current
            if ($buttonState.IsOffscreen) { continue }
            if ($buttonState.Name -in @('发送', 'Send', '发送消息', 'Send message')) { $buttons += $element }
            if ($buttonState.Name -in @('停止', '停止生成', 'Stop', 'Stop generating', '中断', 'Interrupt')) { $busy = $true }
        }
        $button = if ($buttons.Count -eq 1) { $buttons[0] } else { $null }
        if ($button -and $button.Current.IsEnabled -and [string]::IsNullOrWhiteSpace($text)) { $text = $null }
        $results += [pscustomobject]@{
            Text = $text
            Key = $container.GetRuntimeId() -join '.'
            EditorCount = 1
            Composer = $composer
            Button = $button
            ButtonCount = $buttons.Count
            Enabled = ($null -ne $button -and $button.Current.IsEnabled)
            Busy = $busy
        }
    }
    foreach ($result in $results) {
        if ($result.Key) { $result.EditorCount = @($results | Where-Object { $_.Key -eq $result.Key }).Count }
        $result
    }
}
function Invoke-Send($Binding, [datetime]$Target, $Control = $null) {
    if (-not $Binding.Key -and -not $Binding.Thread) {
        return [pscustomobject]@{ Code = 2; Message = '无法定位聊天或输入框，已跳过。' }
    }
    $navigated = $false
    $editorKey = if ($Binding.Pinned) { $Binding.Key } else { '' }
    $previousKeys = @()
    $reason = '未能确认发送条件'
    for ($round = 1; $round -le $MAX_ATTEMPTS; $round++) {
        if ($round -gt 1) {
            Write-Host ('   等待 {0} 秒后检查第 {1} 轮…' -f $RETRY_SECONDS, $round) -ForegroundColor DarkGray
            Start-Sleep -Seconds $RETRY_SECONDS
        }
        Write-Host ('   [{0:HH:mm:ss}]  第 {1} / {2} 轮' -f (Get-Date), $round, $MAX_ATTEMPTS) -ForegroundColor Cyan
        if ($Control.Stop) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '已停止后续发送。' } }
        if (((Get-Date) - $Target).TotalSeconds -gt 60) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '已错过发送时间超过 60 秒，已停止。' } }
        if ([CodexSendNative]::Locked()) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '桌面已锁定，已停止；解锁后请重新设置。' } }
        $window = Get-CodexWindow
        if (-not $window) {
            $reason = '未找到 Codex 窗口'
            Log ('第 ' + $round + ' 轮：' + $reason)
            if ($round -eq $MAX_ATTEMPTS) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '未找到 Codex 窗口，已停止。' } }
            continue
        }
        $handle = $window.MainWindowHandle
        if ($Binding.Handle -ne $handle -or $Binding.ProcessId -ne $window.Id) {
            return [pscustomobject]@{ Code = 2; Abort = $true; Message = 'Codex 窗口已更换，请重新设置。' }
        }
        if (-not (Focus-Codex $handle)) {
            $reason = '未能恢复并前置 Codex'
            Log ('第 ' + $round + ' 轮：' + $reason)
            if ($round -eq $MAX_ATTEMPTS) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '未能恢复并前置 Codex，已停止。' } }
            continue
        }
        try {
            $editors = @(Read-UI $handle)
            $state = Get-SendState $editors $editorKey
            # Several panes have no single current title. Navigate by verified ID, then require the target title.
            $fromSplit = $editors.Count -gt 1 -and $Binding.Thread
            $chat = if (-not $Binding.Pinned -and -not $fromSplit) { Read-Chat $handle $Binding.Title }
            $location = if ($Binding.Pinned) { '原分栏匹配=' + [bool]($state.Editor.Key -ceq $editorKey) }
                        elseif ($fromSplit) { '从分栏切换到目标聊天' }
                        else { '聊天标题匹配=' + [bool]($chat.Title -ceq $Binding.Title) }
            Log ('第 ' + $round + ' 轮：输入区=' + $state.State + '；' + $location)
            # Another scheduled chat can still contain its own draft. Only a saved ID permits leaving it.
            if (-not $Binding.Pinned -and $Binding.Title -and $chat.Title -cne $Binding.Title -and
                ($state.State -eq 'Empty' -or $Binding.Thread)) {
                try { $sameThread = [bool](Get-BoundDraft $Binding) }
                catch { return [pscustomobject]@{ Code = 2; Message = '草稿已清空或聊天无法定位，已跳过。' } }
                $sameRow = $Binding.Key -and $Binding.RowKey -and $chat.RowKey -ceq $Binding.RowKey -and $chat.Row.Current.IsEnabled
                if ($navigated -or (-not $sameThread -and -not $sameRow)) {
                    return [pscustomobject]@{ Code = 2; Message = '聊天已切换，无法唯一找回原聊天，本次未发送。' }
                }
                if ($Control.Stop -or [CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
                    return [pscustomobject]@{ Code = 2; Abort = $true; Message = '操作已停止或前台状态变化。' }
                }
                $navigated = $true
                $previousKeys = @($editors | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Text) } | ForEach-Object { $_.Key })
                Log ('第 ' + $round + ' 轮：切换到目标聊天')
                if ($sameThread) { Open-BoundThread $Binding.Thread }
                else { $chat.Row.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
                # The new title can appear before the editor changes. Discard the previous chat's snapshot.
                $state = [pscustomobject]@{ State = 'Unreadable' }
                $until = (Get-Date).AddSeconds(3)
                do {
                    Start-Sleep -Milliseconds 150
                    if ($Control.Stop) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '已停止后续发送。' } }
                    $chat = Read-Chat $handle $Binding.Title
                    if ($chat.Title -ceq $Binding.Title -and ($sameThread -or $chat.RowKey -ceq $Binding.RowKey)) {
                        $state = Get-SendState @(Read-UI $handle)
                        if ($state.Editor -and $state.Editor.Key -cnotin $previousKeys) { break }
                    }
                } while ((Get-Date) -lt $until)
            }
        } catch {
            $state = [pscustomobject]@{ State = 'Unreadable' }
            Log ('第 ' + $round + ' 轮：界面读取失败，类型=' + $_.Exception.GetType().Name)
        }
        if ($state.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '无法确认目标输入框，已跳过这份草稿。' } }
        if ($state.Editor -and ($state.Editor.Key -cin $previousKeys -or -not (Test-DraftBinding $Binding $chat $state.Editor))) {
            return [pscustomobject]@{ Code = 2; Message = '聊天或输入框已切换，已跳过。' }
        }
        if ($state.State -ne 'Ready') {
            $reason = switch ($state.State) {
                'Empty' { '当前聊天没有非空草稿' }
                'Retry' { '原聊天正在运行或发送按钮不可用' }
                default { '未能读取聊天或输入区' }
            }
            Log ('第 ' + $round + ' 轮：' + $state.State + '，' + $reason + '，未调用发送')
            continue
        }
        $originalKey = $state.Editor.Key
        # Navigation and the initial checks can overlap the interval. Recheck everything after waiting.
        $remaining = ($Target - (Get-Date)).TotalMilliseconds
        if ($remaining -gt 5000) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '系统时间变化，已停止发送。' } }
        Start-Sleep -Milliseconds ([math]::Max(150.0, [math]::Ceiling($remaining)))
        try {
            $fresh = Get-SendState @(Read-UI $handle) $editorKey
            $chat = if (-not $Binding.Pinned) { Read-Chat $handle $Binding.Title }
        } catch { $fresh = [pscustomobject]@{ State = 'Unreadable' } }
        if ($fresh.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '复核时无法确认目标输入框，已跳过。' } }
        if ($fresh.State -ne 'Ready') {
            $reason = '复核时输入区或发送按钮不可用'
            Log ('第 ' + $round + ' 轮：复核=' + $fresh.State + '，未调用发送')
            continue
        }
        if ($fresh.Editor.Key -cne $originalKey -or -not (Test-DraftBinding $Binding $chat $fresh.Editor)) {
            return [pscustomobject]@{ Code = 2; Message = '聊天或输入框已切换，已跳过。' }
        }
        $pattern = $null
        if (-not $fresh.Editor.Button.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
            return [pscustomobject]@{ Code = 2; Message = '发送按钮不支持安全调用，本次未发送。' }
        }
        if ([CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
            return [pscustomobject]@{ Code = 2; Abort = $true; Message = '前台或桌面状态变化，已停止。' }
        }
        # Invoke 一经尝试就不重发；异常也可能发生在应用已接收操作之后。
        $attemptedAt = Get-Date
        if (($attemptedAt - $Target).TotalSeconds -gt 60) { return [pscustomobject]@{ Code = 2; Abort = $true; Message = '已错过发送时间超过 60 秒，已停止。' } }
        if ($Control.Stop -or $attemptedAt -lt $Target) {
            return [pscustomobject]@{ Code = 2; Abort = $true; Message = '任务已停止或超出发送时间。' }
        }
        try { $pattern.Invoke() }
        catch { return [pscustomobject]@{ Code = 3; Invoked = $false; AttemptedAt = $attemptedAt; Message = '发送调用遇到问题，请查看目标聊天。' } }
        Log ('第 ' + $round + ' 轮：已调用发送按钮，字符数=' + $fresh.Editor.Text.Length)
        Write-Host '   已执行这份草稿的发送操作。' -ForegroundColor White
        return [pscustomobject]@{ Code = 0; Invoked = $true; AttemptedAt = $attemptedAt; Message = '发送操作已执行，本次任务已结束。' }
    }
    return [pscustomobject]@{ Code = 2; Message = ($reason + '，本次未发送。') }
}
function Invoke-DraftBatch([object[]]$Bindings, [datetime]$Target, $Control = $null) {
    if ($Bindings.Count -eq 1) { return Invoke-Send $Bindings[0] $Target $Control }
    if (-not $Bindings.Count) { return [pscustomobject]@{ Code = 2; Message = '没有可发送的草稿。' } }
    $executed = 0
    $uncertain = 0
    $reason = ''
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($i = 0; $i -lt $Bindings.Count; $i++) {
        if ($Control.Stop) { $reason = '已停止后续发送。'; break }
        $item = $Bindings[$i]
        $identity = if ($item.Thread) { 'thread:' + $item.Thread } else { 'editor:' + $item.Key }
        if (-not $seen.Add($identity)) { continue }
        $progress = '第 {0} / {1} 份草稿' -f ($i + 1), $Bindings.Count
        Write-Host $progress
        Log $progress
        try { $result = Invoke-Send $item $Target $Control }
        catch {
            Log ('批量发送停止，异常类型=' + $_.Exception.GetType().Name)
            $reason = '无法继续核对 Codex 窗口。'
            break
        }
        if ($result.Invoked) { $executed++ }
        elseif ($result.AttemptedAt) { $uncertain++ }
        Log ('本份结果：Code=' + $result.Code + '；调用完成=' + [bool]$result.Invoked)
        if ($result.Abort) { $reason = if ($Control.Stop) { '已停止后续发送。' } else { $result.Message }; break }
        if ($result.AttemptedAt -and $i + 1 -lt $Bindings.Count) {
            # Only an attempted click advances the deadline. A stalled or sleeping desktop cannot reset it.
            $Target = $result.AttemptedAt.AddMilliseconds((Get-Random -Minimum 3000 -Maximum 5001))
        }
    }
    $skipped = $Bindings.Count - $executed - $uncertain
    $message = '共 {0} 份，已执行 {1} 份，跳过 {2} 份。' -f $Bindings.Count, $executed, $skipped
    if ($uncertain) { $message += '调用异常 {0} 份，请查看聊天。' -f $uncertain }
    if ($reason) { $message += $reason }
    [pscustomobject]@{
        Code = if ($uncertain) { 3 } elseif ($skipped) { 2 } else { 0 }
        Invoked = $executed -eq $Bindings.Count; Executed = $executed; Skipped = $skipped
        Uncertain = $uncertain; Message = $message
    }
}
function Invoke-ScheduledDrafts([datetime]$Target, $Control = @{ Stop = $false }) {
    $late = ((Get-Date) - $Target).TotalSeconds
    if ($Control.Stop -or $late -lt 0) { return [pscustomobject]@{ Code = 2; Message = '计划已取消或尚未到点，本次未发送。' } }
    if ($late -gt 60) { return [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，取消本次发送。' } }
    if ([CodexSendNative]::Locked()) { return [pscustomobject]@{ Code = 2; Message = '桌面已锁定，本次未发送。' } }
    $excluded = 0
    try { $drafts = @(New-DraftBinding ([ref]$excluded) $Control) }
    catch {
        $reason = if ($_.Exception -is [Management.Automation.RuntimeException]) { $_.Exception.Message } else { '无法读取 Codex 草稿，本次未发送。' }
        return [pscustomobject]@{ Code = 2; Message = $reason }
    }
    $Control.DraftCount = $drafts.Count
    $Control.Excluded = $excluded
    Log ('到点找到草稿份数=' + $drafts.Count + '；无法定位份数=' + $excluded)
    Invoke-DraftBatch $drafts $Target $Control
}
function Wait-Target([datetime]$Target) {
    $total = [math]::Max(1, ($Target - (Get-Date)).TotalSeconds)
    $lastSeconds = -1
    Write-Host ''
    Line
    Write-Host '   等待中  /  按 Ctrl+C 或关闭此窗口即可取消' -ForegroundColor Cyan
    Write-Host ''
    while ((Get-Date) -lt $Target) {
        $seconds = [int][math]::Max(0, [math]::Ceiling(($Target - (Get-Date)).TotalSeconds))
        if ($seconds -ne $lastSeconds) {
            $hours = [math]::Floor($seconds / 3600)
            $minutes = [math]::Floor(($seconds % 3600) / 60)
            $remainder = $seconds % 60
            $filled = [int][math]::Min(20, [math]::Max(0, [math]::Floor(20 * (1 - $seconds / $total))))
            $bar = ('#' * $filled) + ('-' * (20 - $filled))
            Write-Host (([char]13) + ('   [{0}]   剩余 {1:00}:{2:00}:{3:00}   ' -f $bar, $hours, $minutes, $remainder)) -NoNewline -ForegroundColor Yellow
            $lastSeconds = $seconds
        }
        $sleep = [int][math]::Max(1, [math]::Min(200, ($Target - (Get-Date)).TotalMilliseconds))
        Start-Sleep -Milliseconds $sleep
    }
    Write-Host (([char]13) + ('   到达 {0:HH:mm:ss}，开始检查发送条件。' -f (Get-Date)).PadRight(72)) -ForegroundColor Green
}
function Show-SenderWindow([string]$PreviewPath = '') {
    $logPath = $log
    $runIdentifier = $runId
    $log = $logPath
    $runId = $runIdentifier
    $state = @{
        Phase = 'Loading'; ExitCode = 0; Target = $null; Total = 1; Defaults = $null; Edited = @{}
        QuotaWorker = $null; QuotaRunspace = $null; QuotaAsync = $null
        CreateDefault = (Get-Item Function:\Get-DefaultSchedule).ScriptBlock
        Worker = $null; Runspace = $null; Async = $null; InformationCount = 0
        Control = [hashtable]::Synchronized(@{ Stop = $false; DraftCount = 0; Excluded = 0 })
        ResolveTarget = (Get-Item Function:\Resolve-Target).ScriptBlock
        WriteLog = (Get-Item Function:\Log).ScriptBlock.GetNewClosure()
    }
    $timer = $null
    try {
        if (-not $PreviewPath) {
            # Query while WPF loads, rather than adding network latency after first render.
            $quotaDefinitions = foreach ($name in @('Get-CodexCliPath', 'Read-QuotaRpcResult', 'Read-CodexRateLimits', 'Select-QuotaWindow', 'Read-LocalQuotaTail', 'Select-LocalQuota', 'Resolve-CodexHome', 'Get-LocalCodexQuota', 'Get-CodexQuota')) {
                'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
            }
            $quotaScript = '$ErrorActionPreference = ''Stop''' + [Environment]::NewLine + ($quotaDefinitions -join [Environment]::NewLine) + [Environment]::NewLine + 'Get-CodexQuota'
            try {
                $state.QuotaRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
                $state.QuotaRunspace.ApartmentState = [Threading.ApartmentState]::MTA
                $state.QuotaRunspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
                $state.QuotaRunspace.Open()
                $state.QuotaWorker = [PowerShell]::Create()
                $state.QuotaWorker.Runspace = $state.QuotaRunspace
                [void]$state.QuotaWorker.AddScript($quotaScript)
                $state.QuotaAsync = $state.QuotaWorker.BeginInvoke()
            } catch {
                if ($state.QuotaWorker) { $state.QuotaWorker.Dispose(); $state.QuotaWorker = $null }
                if ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose(); $state.QuotaRunspace = $null }
            }
        }
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        [xml]$markup = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Codex 定时发送" Width="680" Height="690" MinWidth="540" MinHeight="420"
        WindowStartupLocation="CenterScreen" Background="{DynamicResource Brush_192D58}" Foreground="{DynamicResource Brush_F4F8FF}"
        FontFamily="Microsoft YaHei UI, Segoe UI Emoji" FontSize="14"
        UseLayoutRounding="True" SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="Brush_192D58" Color="#192D58"/>
    <SolidColorBrush x:Key="Brush_F4F8FF" Color="#F4F8FF"/>
    <Color x:Key="Color_DAE6FF">#DAE6FF</Color>
    <Color x:Key="Color_D2E5FF">#D2E5FF</Color>
    <Color x:Key="Color_A0FFE5">#A0FFE5</Color>
    <Color x:Key="Color_D4E0F8FF">#D4E0F8FF</Color>
    <Color x:Key="Color_6DAAC8FF">#6DAAC8FF</Color>
    <Color x:Key="Color_389AB9E5">#389AB9E5</Color>
    <Color x:Key="Color_6489E7F5">#6489E7F5</Color>
    <Color x:Key="Color_BCB8FCF9">#BCB8FCF9</Color>
    <Color x:Key="Color_31E0F8FF">#31E0F8FF</Color>
    <Color x:Key="Color_10D2E8FF">#10D2E8FF</Color>
    <Color x:Key="Color_A5FFFFFF">#A5FFFFFF</Color>
    <Color x:Key="Color_35FFFFFF">#35FFFFFF</Color>
    <Color x:Key="Color_006FD8FF">#006FD8FF</Color>
    <Color x:Key="Color_64ACF6F4">#64ACF6F4</Color>
    <Color x:Key="Color_92EEFFFD">#92EEFFFD</Color>
    <Color x:Key="Color_96DCC1">#96DCC1</Color>
    <Color x:Key="Color_E2BF80">#E2BF80</Color>
    <Color x:Key="Color_D2DCE7">#D2DCE7</Color>
    <SolidColorBrush x:Key="Brush_DAE6FF" Color="#DAE6FF"/>
    <SolidColorBrush x:Key="Brush_21FFFFFF" Color="#21FFFFFF"/>
    <SolidColorBrush x:Key="Brush_E5B6DCFC" Color="#E5B6DCFC"/>
    <SolidColorBrush x:Key="Brush_102634" Color="#102634"/>
    <SolidColorBrush x:Key="Brush_F0ECFF" Color="#F0ECFF"/>
    <SolidColorBrush x:Key="Brush_A8243A67" Color="#A8243A67"/>
    <SolidColorBrush x:Key="Brush_F8FAFF" Color="#F8FAFF"/>
    <SolidColorBrush x:Key="Brush_B82B4B82" Color="#B82B4B82"/>
    <SolidColorBrush x:Key="Brush_90235076" Color="#90235076"/>
    <SolidColorBrush x:Key="Brush_191729" Color="#191729"/>
    <SolidColorBrush x:Key="Brush_270B142F" Color="#270B142F"/>
    <SolidColorBrush x:Key="Brush_B9213670" Color="#B9213670"/>
    <SolidColorBrush x:Key="Brush_FAFCFF" Color="#FAFCFF"/>
    <SolidColorBrush x:Key="Brush_788FDC" Color="#788FDC"/>
    <SolidColorBrush x:Key="Brush_86B5CEF7" Color="#86B5CEF7"/>
    <SolidColorBrush x:Key="Brush_C5D8FF" Color="#C5D8FF"/>
    <SolidColorBrush x:Key="Brush_BCF0FAFF" Color="#BCF0FAFF"/>
    <SolidColorBrush x:Key="Brush_D629477D" Color="#D629477D"/>
    <SolidColorBrush x:Key="Brush_AD233967" Color="#AD233967"/>
    <SolidColorBrush x:Key="Brush_5DADCEF4" Color="#5DADCEF4"/>
    <SolidColorBrush x:Key="Brush_E1E9FC" Color="#E1E9FC"/>
    <SolidColorBrush x:Key="Brush_1B2F60" Color="#1B2F60"/>
    <Color x:Key="Color_19366E">#19366E</Color>
    <Color x:Key="Color_153D73">#153D73</Color>
    <Color x:Key="Color_252D68">#252D68</Color>
    <Color x:Key="Color_DF4CDBD8">#DF4CDBD8</Color>
    <Color x:Key="Color_963A93E9">#963A93E9</Color>
    <Color x:Key="Color_AA8266F5">#AA8266F5</Color>
    <Color x:Key="Color_583F73E6">#583F73E6</Color>
    <Color x:Key="Color_6C95A3FF">#6C95A3FF</Color>
    <Color x:Key="Color_A36DD9FF">#A36DD9FF</Color>
    <Color x:Key="Color_BE9AFBE0">#BE9AFBE0</Color>
    <Color x:Key="Color_D5EDFDFC">#D5EDFDFC</Color>
    <Color x:Key="Color_53CAEAFF">#53CAEAFF</Color>
    <Color x:Key="Color_98F0FFFC">#98F0FFFC</Color>
    <Color x:Key="Color_986B71E8">#986B71E8</Color>
    <Color x:Key="Color_464A5DE5">#464A5DE5</Color>
    <Color x:Key="Color_5D54D5D5">#5D54D5D5</Color>
    <Color x:Key="Color_4C4898FA">#4C4898FA</Color>
    <Color x:Key="Color_3C8BA8FE">#3C8BA8FE</Color>
    <Color x:Key="Color_597DAFFF">#597DAFFF</Color>
    <Color x:Key="Color_27A4F1DC">#27A4F1DC</Color>
    <SolidColorBrush x:Key="Brush_94B7F2" Color="#94B7F2"/>
    <SolidColorBrush x:Key="Brush_D5EAEE" Color="#D5EAEE"/>
    <SolidColorBrush x:Key="Brush_1B315B" Color="#1B315B"/>
    <SolidColorBrush x:Key="Brush_739BC9" Color="#739BC9"/>
    <SolidColorBrush x:Key="Brush_9BCFF8" Color="#9BCFF8"/>
    <SolidColorBrush x:Key="Brush_B9FCEC" Color="#B9FCEC"/>
    <SolidColorBrush x:Key="Brush_67C4E3FF" Color="#67C4E3FF"/>
    <SolidColorBrush x:Key="Brush_D41B3B74" Color="#D41B3B74"/>
    <SolidColorBrush x:Key="Brush_BFE3FF" Color="#BFE3FF"/>
    <SolidColorBrush x:Key="Brush_F0F5FF" Color="#F0F5FF"/>
    <SolidColorBrush x:Key="Brush_781B3B74" Color="#781B3B74"/>
    <SolidColorBrush x:Key="Brush_498CAEF0" Color="#498CAEF0"/>
    <Color x:Key="Color_C5253978">#C5253978</Color>
    <Color x:Key="Color_AE2B487C">#AE2B487C</Color>
    <Color x:Key="Color_752C639B">#752C639B</Color>
    <Color x:Key="Color_433A7E9B">#433A7E9B</Color>
    <SolidColorBrush x:Key="Brush_F6FFFD" Color="#F6FFFD"/>
    <SolidColorBrush x:Key="Brush_EAF1FF" Color="#EAF1FF"/>
    <SolidColorBrush x:Key="Brush_E3F0FF" Color="#E3F0FF"/>
    <SolidColorBrush x:Key="Brush_88172652" Color="#88172652"/>
    <SolidColorBrush x:Key="Brush_477CADDF" Color="#477CADDF"/>
    <SolidColorBrush x:Key="Brush_EBF5FF" Color="#EBF5FF"/>
    <SolidColorBrush x:Key="Brush_B1263567" Color="#B1263567"/>
    <SolidColorBrush x:Key="Brush_66A2BCED" Color="#66A2BCED"/>
    <SolidColorBrush x:Key="Brush_EABF80" Color="#EABF80"/>
    <SolidColorBrush x:Key="Brush_FFE0A9" Color="#FFE0A9"/>
    <SolidColorBrush x:Key="Brush_FFADA9" Color="#FFADA9"/>
    <SolidColorBrush x:Key="Brush_A9D7F8FF" Color="#A9D7F8FF"/>
    <Color x:Key="Color_CAF4FAFF">#CAF4FAFF</Color>
    <Color x:Key="Color_C8C1D5FF">#C8C1D5FF</Color>
    <Color x:Key="Color_CEA4DEFF">#CEA4DEFF</Color>
    <Color x:Key="Color_CBA6F9DE">#CBA6F9DE</Color>
    <SolidColorBrush x:Key="Brush_F7FAFF" Color="#F7FAFF"/>
<DrawingImage x:Key="SenderIcon" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><DrawingImage.Drawing><DrawingGroup><!-- Transparent bounds preserve the 128-point canvas without an opaque square backing. --><GeometryDrawing Brush="#00FFFFFF" Geometry="M 0,0 L 128,0 128,128 0,128 Z" /><GeometryDrawing Brush="#B7A0FF" Geometry="M 28,31 Q 25,26 30,21 Q 36,16 43,22 L 47,25 L 32,36 Z M 76,25 L 80,22 Q 87,16 93,21 Q 98,26 95,31 L 91,36 Z" /><GeometryDrawing Brush="#D4C8FF" Geometry="M 57,17 L 65,17 Q 67,17 67,19 L 67,22 L 55,22 L 55,19 Q 55,17 57,17 Z" /><GeometryDrawing Geometry="M 39,97 L 34,104 M 82,97 L 86,103"><GeometryDrawing.Pen><Pen Brush="#9C8ABF" Thickness="5" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#192137"><GeometryDrawing.Geometry><EllipseGeometry Center="61,64" RadiusX="36" RadiusY="36" /></GeometryDrawing.Geometry><GeometryDrawing.Pen><Pen Brush="#343B57" Thickness="5" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Geometry="M 91,44 A 36,36 0 1 0 65,100"><GeometryDrawing.Pen><Pen Thickness="5.5" StartLineCap="Round" EndLineCap="Round"><Pen.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#D0B7FF" Offset="0" /><GradientStop Color="#8E9BFF" Offset="1" /></LinearGradientBrush></Pen.Brush></Pen></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Geometry="M 61,34 L 61,38 M 31,64 L 35,64 M 60,91 L 60,94"><GeometryDrawing.Pen><Pen Brush="#A2A9CF" Thickness="2" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#242C48" Geometry="M 41,47 L 59,47 C 59,54 56,58 52,63 C 56,68 59,73 59,80 L 41,80 C 41,73 44,68 48,63 C 44,58 41,54 41,47 Z"><GeometryDrawing.Pen><Pen Brush="#EBE5FF" Thickness="2.4" LineJoin="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#B8A4F7" Geometry="M 45,51 L 55,51 L 50,58 Z" /><GeometryDrawing Brush="#9DE4D7" Geometry="M 44,76 L 56,76 L 50,67 Z" /><GeometryDrawing Geometry="M 40,46 L 60,46 M 40,81 L 60,81"><GeometryDrawing.Pen><Pen Brush="#EBE5FF" Thickness="2.4" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><ImageDrawing Rect="65,48,26,26" /><!-- Break the lower-right edge of the Codex mark for the terminal glyph. --><GeometryDrawing Brush="#192137" Geometry="M 64.5,71.2 L 91.5,60.2 91.5,74.7 64.5,74.7 Z" /><GeometryDrawing Geometry="M 75,68.8 L 79.7,72.3 75,75.8 M 83.1,75.4 L 89.5,75.4"><GeometryDrawing.Pen><Pen Brush="#AEF3DD" Thickness="2.2" StartLineCap="Round" EndLineCap="Round" LineJoin="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#101827" Geometry="M 76,83 L 111,67 Q 114,66 113,70 L 101,107 Q 100,111 97,108 L 89,98 L 79,95 Q 75,94 78,91 L 84,87 Z" /><GeometryDrawing Brush="#93E5D0" Geometry="M 80,84 L 109,71 L 98,105 L 90,95 L 82,92 L 91,84 L 100,78 L 93,90 L 90,95 L 89,89 Z" /><GeometryDrawing Geometry="M 80,101 L 74,106 M 75,96 L 69,101"><GeometryDrawing.Pen><Pen Brush="#93E5D0" Thickness="2.7" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing></DrawingGroup></DrawingImage.Drawing></DrawingImage>
    <SolidColorBrush x:Key="Secondary" Color="{DynamicResource Color_DAE6FF}"/>
    <SolidColorBrush x:Key="Lilac" Color="{DynamicResource Color_D2E5FF}"/>
    <SolidColorBrush x:Key="Mint" Color="{DynamicResource Color_A0FFE5}"/>
    <!-- One broken-light rim; the centre stays clear for type. -->
    <LinearGradientBrush x:Key="Rim" StartPoint="0,0" EndPoint="0.94,1">
      <GradientStop Offset="0" Color="{DynamicResource Color_D4E0F8FF}"/>
      <GradientStop Offset="0.24" Color="{DynamicResource Color_6DAAC8FF}"/>
      <GradientStop Offset="0.58" Color="{DynamicResource Color_389AB9E5}"/>
      <GradientStop Offset="0.85" Color="{DynamicResource Color_6489E7F5}"/>
      <GradientStop Offset="1" Color="{DynamicResource Color_BCB8FCF9}"/>
    </LinearGradientBrush>
    <LinearGradientBrush x:Key="Specular" StartPoint="0,0" EndPoint="0.16,1">
      <GradientStop Offset="0" Color="{DynamicResource Color_31E0F8FF}"/>
      <GradientStop Offset="0.12" Color="#0DE0F8FF"/>
      <GradientStop Offset="0.66" Color="#00E0F8FF"/>
      <GradientStop Offset="1" Color="{DynamicResource Color_10D2E8FF}"/>
    </LinearGradientBrush>
    <!-- A liquid rim at the buttons, with independent interior reflections. -->
    <LinearGradientBrush x:Key="ButtonInnerRim" StartPoint="0,0" EndPoint="0,1">
      <GradientStop Offset="0" Color="{DynamicResource Color_A5FFFFFF}"/>
      <GradientStop Offset="0.22" Color="{DynamicResource Color_35FFFFFF}"/>
      <GradientStop Offset="0.56" Color="{DynamicResource Color_006FD8FF}"/>
      <GradientStop Offset="0.82" Color="{DynamicResource Color_64ACF6F4}"/>
      <GradientStop Offset="1" Color="{DynamicResource Color_92EEFFFD}"/>
    </LinearGradientBrush>
    <SolidColorBrush x:Key="StatusComplete" Color="{DynamicResource Color_96DCC1}"/>
    <SolidColorBrush x:Key="StatusStopped" Color="{DynamicResource Color_E2BF80}"/>
    <SolidColorBrush x:Key="StatusFinishDetail" Color="{DynamicResource Color_D2DCE7}"/>
    <Style x:Key="ThemeChoice" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Brush_DAE6FF}"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Padding" Value="9,3"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="Choice" Background="Transparent" CornerRadius="9" BorderThickness="1" BorderBrush="Transparent"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Choice" Property="Background" Value="{DynamicResource Brush_21FFFFFF}"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Choice" Property="Background" Value="{DynamicResource Brush_E5B6DCFC}"/>
                <Setter Property="Foreground" Value="{DynamicResource Brush_102634}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Choice" Property="BorderBrush" Value="{DynamicResource Brush_F0ECFF}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <!-- GlassSurface layers adapted from LiquidGlass.WPF. See src/liquid-glass.cs for the MIT notice. -->
    <Style x:Key="GlassSurface" TargetType="ContentControl">
      <Setter Property="IsHitTestVisible" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Tag" Value="16"/>
      <Setter Property="Background" Value="{DynamicResource Brush_A8243A67}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Rim}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ContentControl">
            <Grid SnapsToDevicePixels="False">
              <Border x:Name="PART_Lens" CornerRadius="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}"/>
              <Border x:Name="PART_Tint" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" Background="{TemplateBinding Background}"/>
              <Border x:Name="PART_Spec" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" Background="{StaticResource Specular}"/>
              <Border x:Name="PART_Rim" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}"
                      BorderThickness="{TemplateBinding BorderThickness}" BorderBrush="{TemplateBinding BorderBrush}"/>
              <Border x:Name="PART_ButtonBevel" Margin="4,1.5" CornerRadius="20" BorderThickness="0,1,0,0.8" BorderBrush="{StaticResource ButtonInnerRim}" Visibility="Collapsed" IsHitTestVisible="False"/>
              <Border x:Name="PART_Glint" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" BorderThickness="1" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Tag" Value="24">
                <Setter TargetName="PART_ButtonBevel" Property="Visibility" Value="Visible"/>
                <Setter TargetName="PART_Glint" Property="BorderThickness" Value="1.8"/>
                <Setter TargetName="PART_Tint" Property="OpacityMask"><Setter.Value>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Offset="0" Color="#50FFFFFF"/>
                    <GradientStop Offset="0.15" Color="#FFFFFFFF"/>
                    <GradientStop Offset="0.85" Color="#FFFFFFFF"/>
                    <GradientStop Offset="1" Color="#50FFFFFF"/>
                  </LinearGradientBrush>
                </Setter.Value></Setter>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="{DynamicResource Brush_F4F8FF}"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="Hint" TargetType="TextBlock" BasedOn="{StaticResource {x:Type TextBlock}}">
      <Setter Property="Foreground" Value="{DynamicResource Secondary}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Margin" Value="1,7,0,0"/>
    </Style>
    <Style x:Key="LineIcon" TargetType="Path">
      <Setter Property="Stroke" Value="{DynamicResource Lilac}"/>
      <Setter Property="StrokeThickness" Value="1.6"/>
      <Setter Property="StrokeLineJoin" Value="Round"/>
      <Setter Property="StrokeStartLineCap" Value="Round"/>
      <Setter Property="StrokeEndLineCap" Value="Round"/>
      <Setter Property="IsHitTestVisible" Value="False"/>
      <Setter Property="SnapsToDevicePixels" Value="False"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Height" Value="52"/>
      <Setter Property="Padding" Value="14,0"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{DynamicResource Brush_F8FAFF}"/>
      <Setter Property="Background" Value="{DynamicResource Brush_B82B4B82}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Rim}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="Press" Background="Transparent" RenderTransformOrigin="0.5,0.5">
              <Grid.RenderTransform><ScaleTransform/></Grid.RenderTransform>
              <ContentControl x:Name="Glass" Style="{StaticResource GlassSurface}" Tag="24" Background="{TemplateBinding Background}"
                              BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <Border x:Name="Tint" CornerRadius="24" Margin="1"/>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}">
                <Path x:Name="Glyph" Visibility="Collapsed" Margin="0,0,9,0" VerticalAlignment="Center"
                      SnapsToDevicePixels="False" Stroke="{TemplateBinding Foreground}" StrokeThickness="1.7"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </StackPanel>
              <Border x:Name="Focus" CornerRadius="21" Margin="3" BorderThickness="1" Visibility="Hidden" BorderBrush="{DynamicResource Brush_F0ECFF}" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Content" Value="开始倒计时">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Fill" Value="{DynamicResource Brush_191729}"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,1 L 11,7 1,13 Z"/>
              </Trigger>
              <Trigger Property="Content" Value="重新填写">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,14 L 2,10 11,1 14,4 5,13 Z M 9,3 L 12,6"/>
              </Trigger>
              <Trigger Property="Content" Value="关闭窗口">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,8 L 6,13 15,2"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Tint" Property="Background" Value="{DynamicResource Brush_21FFFFFF}"/></Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Tint" Property="Background" Value="{DynamicResource Brush_270B142F}"/>
                <Setter TargetName="Press" Property="RenderTransform">
                  <Setter.Value><ScaleTransform ScaleX="0.982" ScaleY="0.95"/></Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Focus" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsDefault" Value="True"><Setter TargetName="Focus" Property="BorderBrush" Value="{DynamicResource Brush_90235076}"/></Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Glass" Property="Opacity" Value="0.76"/>
                <Setter TargetName="Tint" Property="Background" Value="Transparent"/>
                <Setter Property="Cursor" Value="Arrow"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Height" Value="58"/>
      <Setter Property="Background" Value="{DynamicResource Brush_B9213670}"/>
      <Setter Property="Foreground" Value="{DynamicResource Brush_FAFCFF}"/>
      <Setter Property="CaretBrush" Value="{DynamicResource Lilac}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource Brush_788FDC}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Brush_86B5CEF7}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="19,0,48,0"/>
      <Setter Property="FontSize" Value="29"/>
      <Setter Property="FontFamily" Value="Segoe UI Semibold, Microsoft YaHei UI"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Grid Background="Transparent">
              <ContentControl x:Name="Glass" Style="{StaticResource GlassSurface}" Tag="13" Background="{TemplateBinding Background}"
                              BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <TextBlock x:Name="Watermark" Text="{TemplateBinding Tag}" Foreground="{DynamicResource Brush_C5D8FF}" FontSize="23"
                         Margin="{TemplateBinding Padding}" VerticalAlignment="Center" IsHitTestVisible="False" Visibility="Collapsed"/>
              <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="0,0,0,1"
                            HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value=""><Setter TargetName="Watermark" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Glass" Property="BorderBrush" Value="{DynamicResource Brush_BCF0FAFF}"/></Trigger>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="Glass" Property="BorderBrush" Value="{DynamicResource Lilac}"/>
                <Setter TargetName="Glass" Property="BorderThickness" Value="2"/>
                <Setter TargetName="Glass" Property="Background" Value="{DynamicResource Brush_D629477D}"/>
                <Setter TargetName="Watermark" Property="Visibility" Value="Collapsed"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Glass" Property="Background" Value="{DynamicResource Brush_AD233967}"/>
                <Setter TargetName="Glass" Property="BorderBrush" Value="{DynamicResource Brush_5DADCEF4}"/>
                <Setter Property="Foreground" Value="{DynamicResource Brush_E1E9FC}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid Background="{DynamicResource Brush_1B2F60}" ClipToBounds="True">
    <!-- Icy sky gradients and two translucent caustics, sampled only by the decorative lenses. -->
    <Grid x:Name="Backdrop" IsHitTestVisible="False" ClipToBounds="True">
      <Grid.Background>
        <LinearGradientBrush StartPoint="0.14,0" EndPoint="0.81,1">
          <GradientStop Color="{DynamicResource Color_19366E}" Offset="0"/>
          <GradientStop Color="{DynamicResource Color_153D73}" Offset="0.44"/>
          <GradientStop Color="{DynamicResource Color_252D68}" Offset="1"/>
        </LinearGradientBrush>
      </Grid.Background>
      <Viewbox Stretch="Fill" SnapsToDevicePixels="False" UseLayoutRounding="False">
        <Canvas Width="664" Height="648" ClipToBounds="True">
          <Ellipse Width="790" Height="690" Canvas.Left="240" Canvas.Top="-300">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="{DynamicResource Color_DF4CDBD8}" Offset="0"/>
                <GradientStop Color="{DynamicResource Color_963A93E9}" Offset="0.51"/>
                <GradientStop Color="#003682D9" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="750" Height="680" Canvas.Left="-458" Canvas.Top="-70">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="{DynamicResource Color_AA8266F5}" Offset="0"/>
                <GradientStop Color="{DynamicResource Color_583F73E6}" Offset="0.60"/>
                <GradientStop Color="#003F73E6" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Path Data="M 225,307 C 516,314 476,61 672,-16 L 726,117 C 580,61 550,211 454,250 C 392,276 319,284 225,307 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.04,0.85" EndPoint="0.92,0.14">
                <GradientStop Offset="0" Color="#007CCFFF"/>
                <GradientStop Offset="0.38" Color="{DynamicResource Color_6C95A3FF}"/>
                <GradientStop Offset="0.68" Color="{DynamicResource Color_A36DD9FF}"/>
                <GradientStop Offset="0.9" Color="{DynamicResource Color_BE9AFBE0}"/>
                <GradientStop Offset="1" Color="{DynamicResource Color_D5EDFDFC}"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M 225,307 C 505,309 475,67 675,-14 L 679,-10 C 482,67 518,317 225,307 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.05,0.9" EndPoint="0.91,0.02">
                <GradientStop Offset="0" Color="#00DDF8FF"/>
                <GradientStop Offset="0.58" Color="{DynamicResource Color_53CAEAFF}"/>
                <GradientStop Offset="1" Color="{DynamicResource Color_98F0FFFC}"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Ellipse Width="780" Height="540" Canvas.Left="190" Canvas.Top="345">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="{DynamicResource Color_986B71E8}" Offset="0"/>
                <GradientStop Color="{DynamicResource Color_464A5DE5}" Offset="0.62"/>
                <GradientStop Color="#004A5DE5" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Path Data="M -34,692 C 147,485 429,769 715,461 L 701,564 C 449,779 249,509 31,710 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.04,0.92" EndPoint="1,0.23">
                <GradientStop Offset="0" Color="{DynamicResource Color_5D54D5D5}"/>
                <GradientStop Offset="0.34" Color="{DynamicResource Color_4C4898FA}"/>
                <GradientStop Offset="0.61" Color="{DynamicResource Color_3C8BA8FE}"/>
                <GradientStop Offset="0.91" Color="{DynamicResource Color_597DAFFF}"/>
                <GradientStop Offset="1" Color="{DynamicResource Color_27A4F1DC}"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
        </Canvas>
      </Viewbox>
    </Grid>
    <ScrollViewer x:Name="Viewport" Background="Transparent" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
      <!-- Keep the usable track and native scroll commands; tint only the normal vertical scrollbar. -->
      <ScrollViewer.Resources>
        <Style x:Key="ViewportStep" TargetType="RepeatButton">
          <Setter Property="Focusable" Value="False"/>
          <Setter Property="IsTabStop" Value="False"/>
          <Setter Property="Template"><Setter.Value>
            <ControlTemplate TargetType="RepeatButton">
              <Border Background="Transparent"><Path x:Name="Arrow" Data="{TemplateBinding Tag}" Stroke="{DynamicResource Brush_94B7F2}"
                StrokeThickness="1.2" HorizontalAlignment="Center" VerticalAlignment="Center" StrokeLineJoin="Round"/></Border>
              <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Arrow" Property="Stroke" Value="{DynamicResource Brush_D5EAEE}"/></Trigger></ControlTemplate.Triggers>
            </ControlTemplate>
          </Setter.Value></Setter>
        </Style>
        <ControlTemplate x:Key="ViewportRail" TargetType="ScrollBar">
          <Grid Background="{DynamicResource Brush_1B315B}">
            <Grid.RowDefinitions><RowDefinition Height="16"/><RowDefinition Height="*"/><RowDefinition Height="16"/></Grid.RowDefinitions>
            <RepeatButton Style="{StaticResource ViewportStep}" Command="{x:Static ScrollBar.LineUpCommand}" AutomationProperties.Name="向上滚动">
              <RepeatButton.Tag><PathGeometry Figures="M1,4 L4,1 7,4"/></RepeatButton.Tag>
            </RepeatButton>
            <Track Grid.Row="1" x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True">
              <Track.DecreaseRepeatButton><RepeatButton Command="{x:Static ScrollBar.PageUpCommand}" Style="{StaticResource ViewportStep}"/></Track.DecreaseRepeatButton>
              <Track.Thumb><Thumb MinHeight="24"><Thumb.Template>
                <ControlTemplate TargetType="Thumb">
                  <Grid Background="Transparent"><Border x:Name="Grip" Margin="4,1" CornerRadius="4" Background="{DynamicResource Brush_739BC9}"/></Grid>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Grip" Property="Background" Value="{DynamicResource Brush_9BCFF8}"/></Trigger>
                    <Trigger Property="IsDragging" Value="True"><Setter TargetName="Grip" Property="Background" Value="{DynamicResource Brush_B9FCEC}"/></Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </Thumb.Template></Thumb></Track.Thumb>
              <Track.IncreaseRepeatButton><RepeatButton Command="{x:Static ScrollBar.PageDownCommand}" Style="{StaticResource ViewportStep}"/></Track.IncreaseRepeatButton>
            </Track>
            <RepeatButton Grid.Row="2" Style="{StaticResource ViewportStep}" Command="{x:Static ScrollBar.LineDownCommand}" AutomationProperties.Name="向下滚动">
              <RepeatButton.Tag><PathGeometry Figures="M1,1 L4,4 7,1"/></RepeatButton.Tag>
            </RepeatButton>
          </Grid>
        </ControlTemplate>
        <Style TargetType="ScrollBar">
          <Style.Triggers><MultiDataTrigger><MultiDataTrigger.Conditions>
            <Condition Binding="{Binding Source={x:Static SystemParameters.HighContrast}}" Value="False"/>
            <Condition Binding="{Binding Orientation, RelativeSource={RelativeSource Self}}" Value="Vertical"/>
          </MultiDataTrigger.Conditions>
            <Setter Property="Width" Value="17"/>
            <Setter Property="Template" Value="{StaticResource ViewportRail}"/>
          </MultiDataTrigger></Style.Triggers>
        </Style>
      </ScrollViewer.Resources>
    <Grid x:Name="Canvas" Margin="26,6,26,5" MaxWidth="760" VerticalAlignment="Center">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid Margin="0,0,0,8">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition/>
        </Grid.ColumnDefinitions>
        <Image x:Name="AppIcon" Source="{StaticResource SenderIcon}" Width="54" Height="54" Margin="0,0,4,0"
               RenderOptions.BitmapScalingMode="HighQuality"/>
        <StackPanel Grid.Column="1" VerticalAlignment="Center">
          <TextBlock Text="Codex 定时发送" FontSize="22" FontWeight="SemiBold"/>
          <TextBlock Text="到点依次发送各聊天的最新草稿。" FontSize="12" Foreground="{DynamicResource Secondary}" Margin="0,4,0,0"/>
        </StackPanel>
        <StackPanel Grid.Column="2" VerticalAlignment="Center" HorizontalAlignment="Right" Margin="9,0,0,0">
          <Grid>
            <ContentControl x:Name="Clock" Style="{StaticResource GlassSurface}" Tag="14" BorderBrush="{DynamicResource Brush_67C4E3FF}" Background="{DynamicResource Brush_D41B3B74}"/>
            <StackPanel Orientation="Horizontal" Margin="8,8">
              <Path Style="{StaticResource LineIcon}" Stroke="{DynamicResource Brush_BFE3FF}" StrokeThickness="1.25" VerticalAlignment="Center" Margin="0,0,8,0"
                    Data="M 8,1 A 7,7 0 1 1 7.99,1 M 8,4 L 8,8 11,10"/>
              <TextBlock x:Name="NowText" VerticalAlignment="Center" FontSize="12" Foreground="{DynamicResource Brush_F0F5FF}"/>
            </StackPanel>
          </Grid>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,5,0,0">
            <Border Background="{DynamicResource Brush_D41B3B74}" BorderBrush="{DynamicResource Brush_498CAEF0}" BorderThickness="1" CornerRadius="11" Padding="1">
              <StackPanel Orientation="Horizontal">
                <TextBlock Text="主题" FontSize="11" Foreground="{DynamicResource Secondary}" Margin="6,0,3,0" VerticalAlignment="Center"/>
                <RadioButton x:Name="ThemeSystem" Content="系统" GroupName="Appearance" IsChecked="True" Style="{StaticResource ThemeChoice}"
                             ToolTip="跟随 Windows 应用主题" AutomationProperties.Name="跟随系统主题"/>
                <RadioButton x:Name="ThemeLight" Content="浅色" GroupName="Appearance" Style="{StaticResource ThemeChoice}"
                             AutomationProperties.Name="浅色主题"/>
                <RadioButton x:Name="ThemeDark" Content="深色" GroupName="Appearance" Style="{StaticResource ThemeChoice}"
                             AutomationProperties.Name="深色主题"/>
              </StackPanel>
            </Border>
          </StackPanel>
        </StackPanel>
      </Grid>

      <!-- A single status surface anchors the countdown, target and progress. -->
      <Grid Grid.Row="1">
        <ContentControl x:Name="Hero" Tag="22" Style="{StaticResource GlassSurface}" BorderThickness="1">
          <ContentControl.Background>
            <LinearGradientBrush StartPoint="0.02,0.5" EndPoint="1,0.4">
              <GradientStop Color="{DynamicResource Color_C5253978}" Offset="0"/>
              <GradientStop Color="{DynamicResource Color_AE2B487C}" Offset="0.44"/>
              <GradientStop Color="{DynamicResource Color_752C639B}" Offset="0.72"/>
              <GradientStop Color="{DynamicResource Color_433A7E9B}" Offset="1"/>
            </LinearGradientBrush>
          </ContentControl.Background>
        </ContentControl>
        <Grid>
          <!-- Folded paper plane; purely decorative, never intercepts controls. -->
          <!-- Preserve the complete plane artwork; the right column scales the whole scene uniformly on narrow screens. -->
          <Grid IsHitTestVisible="False">
            <Grid.ColumnDefinitions><ColumnDefinition Width="0.61*"/><ColumnDefinition Width="0.39*"/></Grid.ColumnDefinitions>
            <Viewbox Grid.Column="1" MaxWidth="239" MaxHeight="120" Stretch="Uniform" StretchDirection="DownOnly"
                     HorizontalAlignment="Right" VerticalAlignment="Top" IsHitTestVisible="False">
          <Canvas Width="225" Height="114" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,6,14,0"
                  IsHitTestVisible="False" ClipToBounds="True" SnapsToDevicePixels="False">
            <Canvas.RenderTransform><ScaleTransform ScaleX="1.12" ScaleY="1.12" CenterX="174" CenterY="30"/></Canvas.RenderTransform>
            <Ellipse Canvas.Left="39" Canvas.Top="0" Width="183" Height="114">
              <Ellipse.Fill>
                <RadialGradientBrush>
                  <GradientStop Color="#4663CFCB" Offset="0"/>
                  <GradientStop Color="#007DADFC" Offset="1"/>
                </RadialGradientBrush>
              </Ellipse.Fill>
            </Ellipse>
            <Path Stroke="#4E9FAFE5" StrokeThickness="1" Data="M 73,99 L 111,87 M 94,102 L 121,93 M 192,75 L 208,70 M 184,83 L 202,77"/>
            <Path Stroke="#B7C3F7" StrokeThickness="1.6" StrokeDashArray="2,3.1" StrokeDashCap="Round"
                  Data="M 6,90 C 37,91 70,53 48,47 C 29,42 31,87 79,80 C 101,77 110,64 122,60"/>
            <Path Stroke="#DDEAFF" StrokeThickness="1.2" StrokeLineJoin="Round" Data="M 104,48 L 192,17 142,92 136,70 113,79 120,61 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.16,0.82" EndPoint="0.77,0">
                  <GradientStop Color="#8668FB" Offset="0"/><GradientStop Color="#BE86C6FF" Offset="0.46"/><GradientStop Color="#F4FFFFFF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Fill="#464397" Data="M 113,79 L 137,70 192,17 Z"/>
            <Path Fill="#AAA7FE" Data="M 113,79 L 120,61 192,17 130,66 Z"/>
            <Path Stroke="#EDFAFF" StrokeThickness="1" StrokeLineJoin="Round" Data="M 99,48 L 192,17 120,61 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.15,0.2" EndPoint="0.65,0.75">
                  <GradientStop Color="#FFFFFF" Offset="0"/><GradientStop Color="#EEE4FDFF" Offset="0.42"/>
                  <GradientStop Color="#AD89BCFF" Offset="0.96"/><GradientStop Color="#BEDEF3FF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Data="M 130,66 L 192,17 142,93 Z" Stroke="#B4F8FF" StrokeThickness="1.1" StrokeLineJoin="Round">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.27,0.12" EndPoint="0.69,0.88">
                  <GradientStop Color="#F1F7FFFF" Offset="0"/><GradientStop Color="#E8AFFFF6" Offset="0.42"/>
                  <GradientStop Color="#CE62DFDF" Offset="0.77"/><GradientStop Color="#C197AAFF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Fill="#65FFFFFF" Data="M 130,66 L 192,17 151,61 136,78 Z"/>
            <Path Stroke="#FAFFFFFF" StrokeThickness="1.25" Data="M 100,48 L 192,17 130,66"/>
            <Path Fill="#EFEDFF" Data="M 80,22 Q 81,29 87,29 Q 81,30 80,36 Q 79,30 73,29 Q 79,28 80,22 Z M 191,46 Q 192,51 197,52 Q 192,53 191,58 Q 190,53 185,52 Q 190,51 191,46 Z"/>
            <Ellipse Canvas.Left="54" Canvas.Top="20" Width="3" Height="3" Fill="#B6ABF4"/>
            <Ellipse Canvas.Left="207" Canvas.Top="32" Width="3" Height="3" Fill="#AEDCF4"/>
            <Ellipse Canvas.Left="169" Canvas.Top="91" Width="4" Height="4" Fill="#A0EBE0"/>
          </Canvas>
            </Viewbox>
          </Grid>
          <StackPanel Margin="23,16,23,16">
            <Grid MinHeight="99" Margin="0,0,126,0">
              <StackPanel VerticalAlignment="Center">
                <DockPanel>
                  <Ellipse Width="8" Height="8" Fill="{Binding Foreground, ElementName=StatusTitle}" Margin="0,1,8,0" Visibility="{Binding Visibility, ElementName=Countdown}"/>
                  <TextBlock x:Name="StatusTitle" Text="等待设置时间" FontWeight="SemiBold" Foreground="{DynamicResource Mint}">
                    <TextBlock.Style>
                      <Style TargetType="TextBlock" BasedOn="{StaticResource {x:Type TextBlock}}">
                        <Style.Triggers>
                          <DataTrigger Binding="{Binding ElementName=Countdown, Path=Text}" Value="">
                            <Setter Property="FontSize" Value="19"/>
                          </DataTrigger>
                        </Style.Triggers>
                      </Style>
                    </TextBlock.Style>
                  </TextBlock>
                </DockPanel>
                <TextBlock x:Name="Countdown" Text="00:00:00" FontSize="46" FontFamily="Segoe UI Semibold, Microsoft YaHei UI"
                           Typography.NumeralAlignment="Tabular" Margin="-2,-4,0,0"
                           TextOptions.TextFormattingMode="Ideal" AutomationProperties.Name="倒计时">
                  <TextBlock.Style>
                    <Style TargetType="TextBlock">
                      <Setter Property="Foreground" Value="{DynamicResource Brush_F6FFFD}"/>
                      <Style.Triggers>
                        <Trigger Property="Text" Value="00:00:00"><Setter Property="Foreground" Value="{DynamicResource Brush_EAF1FF}"/></Trigger>
                        <Trigger Property="Text" Value=""><Setter Property="Visibility" Value="Collapsed"/></Trigger>
                      </Style.Triggers>
                    </Style>
                  </TextBlock.Style>
                </TextBlock>
                <TextBlock x:Name="TargetText" Text="目标时间将在开始后显示" FontSize="13" Foreground="{DynamicResource Brush_E3F0FF}" Margin="0,2,0,0"/>
              </StackPanel>
            </Grid>
            <ProgressBar x:Name="Progress" Height="5" Minimum="0" Maximum="100" Value="0" BorderThickness="0" Margin="0,11,0,10"
                         Background="{DynamicResource Brush_88172652}" Foreground="{Binding ElementName=StatusTitle, Path=Foreground}">
              <ProgressBar.Template>
                <ControlTemplate TargetType="ProgressBar">
                  <Grid>
                    <Border x:Name="PART_Track" Background="{TemplateBinding Background}" CornerRadius="3" BorderBrush="{DynamicResource Brush_477CADDF}" BorderThickness="0,0,0,1"/>
                    <Border x:Name="PART_Indicator" HorizontalAlignment="Left" CornerRadius="3" Background="{TemplateBinding Foreground}">
                      <Border.OpacityMask>
                        <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                          <GradientStop Offset="0" Color="#C0FFFFFF"/><GradientStop Offset="1" Color="White"/>
                        </LinearGradientBrush>
                      </Border.OpacityMask>
                    </Border>
                  </Grid>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsIndeterminate" Value="True">
                      <Setter TargetName="PART_Indicator" Property="Opacity" Value="0.45"/>
                    </Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </ProgressBar.Template>
            </ProgressBar>
            <TextBlock x:Name="StatusDetail" Text="倒计时期间，可以随时取消或关闭窗口。" Foreground="{DynamicResource Brush_EBF5FF}" FontSize="12"/>
          </StackPanel>
        </Grid>
      </Grid>

      <Grid Grid.Row="2" Margin="0,17,0,15">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="0.82*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="1.18*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <TextBlock Text="发送日期" FontWeight="SemiBold" VerticalAlignment="Center" Margin="1,0,0,8"/>
        <TextBlock x:Name="MonthText" Foreground="{DynamicResource Lilac}" FontSize="12" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="76,0,0,8"/>
        <TextBlock Text="发送时间 · 时:分" Grid.Column="2" FontWeight="SemiBold" Margin="1,0,0,8"/>
        <TextBox Grid.Row="1" x:Name="DayBox" Tag="DD" MaxLength="2" AutomationProperties.Name="日"/>
        <Path Grid.Row="1" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 4,4 L 18,4 Q 20,4 20,6 L 20,18 Q 20,20 18,20 L 4,20 Q 2,20 2,18 L 2,6 Q 2,4 4,4 Z M 6,1 L 6,6 M 16,1 L 16,6 M 2,9 L 20,9 M 7,14 L 9,14 M 13,14 L 15,14"/>
        <TextBox Grid.Row="1" Grid.Column="2" x:Name="TimeBox" Tag="HH:mm" MaxLength="5" AutomationProperties.Name="时:分"/>
        <Path Grid.Row="1" Grid.Column="2" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 11,2 A 9,9 0 1 1 10.99,2 M 11,6 L 11,11 15,13"/>
        <TextBlock Grid.Row="2" Style="{StaticResource Hint}" Text="年月自动填写，只需输入几号"/>
        <TextBlock Grid.Row="2" Grid.Column="2" x:Name="TimeHint" Style="{StaticResource Hint}" Text="读取额度刷新时间后加 1 分钟"/>
      </Grid>

      <Grid Grid.Row="3">
        <ContentControl x:Name="Policy" Style="{StaticResource GlassSurface}" Background="{DynamicResource Brush_B1263567}" BorderBrush="{DynamicResource Brush_66A2BCED}"/>
        <Grid Margin="18,14">
          <Grid.ColumnDefinitions><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Path Style="{StaticResource LineIcon}" HorizontalAlignment="Left" VerticalAlignment="Center"
                Data="M 1,6 L 10,1 19,6 10,11 Z M 1,10 L 10,15 19,10 M 1,14 L 10,19 19,14"/>
          <TextBlock Grid.Column="1" Text="全部草稿  ·  发送间隔 3～5 秒" FontWeight="SemiBold" VerticalAlignment="Center"/>
          <TextBlock Grid.Row="1" Grid.Column="1" Text="倒计时期间可以新增、修改或清空草稿，无需重新开始。"
                     Foreground="{DynamicResource Secondary}" FontSize="12" Margin="0,5,0,0"/>
          <Path Grid.Row="2" Style="{StaticResource LineIcon}" Stroke="{DynamicResource Brush_EABF80}" VerticalAlignment="Top" HorizontalAlignment="Left" Margin="1,9,0,0"
                Data="M 9,1 A 8,8 0 1 1 8.99,1 M 9,5 L 9,10 M 9,13 L 9,13.15"/>
          <TextBlock Grid.Row="2" Grid.Column="1" Foreground="{DynamicResource Brush_FFE0A9}" FontSize="12" Margin="0,9,0,0"
                     Text="请保持 Codex 打开、电脑唤醒、屏幕解锁。不想发送的草稿请提前清空。"/>
        </Grid>
      </Grid>
      <TextBlock Grid.Row="4" x:Name="ErrorText" Text=" " MinHeight="17" Margin="2,5,0,5"
                 VerticalAlignment="Center" Foreground="{DynamicResource Brush_FFADA9}" FontSize="13"/>
      <Grid Grid.Row="5">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition Width="134"/></Grid.ColumnDefinitions>
        <Button x:Name="StartButton" Content="开始倒计时" Foreground="{DynamicResource Brush_102634}" BorderThickness="1" BorderBrush="{DynamicResource Brush_A9D7F8FF}" IsDefault="True">
          <Button.Background>
            <LinearGradientBrush StartPoint="0.04,0" EndPoint="0.97,1">
              <GradientStop Color="{DynamicResource Color_CAF4FAFF}" Offset="0"/><GradientStop Color="{DynamicResource Color_C8C1D5FF}" Offset="0.32"/>
              <GradientStop Color="{DynamicResource Color_CEA4DEFF}" Offset="0.74"/><GradientStop Color="{DynamicResource Color_CBA6F9DE}" Offset="1"/>
            </LinearGradientBrush>
          </Button.Background>
        </Button>
        <Button x:Name="CancelButton" Grid.Column="2" Content="取消"/>
        <TextBlock Grid.Row="1" Grid.ColumnSpan="3" Text="每份草稿只调用一次，不重复补发。状态日志：%TEMP%\codex-send.log"
                   Foreground="{DynamicResource Brush_F7FAFF}" FontSize="11" Margin="0,10,0,0" HorizontalAlignment="Center"/>
      </Grid>
    </Grid>
    </ScrollViewer>
  </Grid>
</Window>
'@
        $reader = [System.Xml.XmlNodeReader]::new($markup)
        $window = [System.Windows.Markup.XamlReader]::Load($reader)
        # Keep the initial frame on short/scaled desktops. The window stays freely resizable.
        $initialArea = [System.Windows.SystemParameters]::WorkArea
        if ($initialArea.Height -gt 0 -and $initialArea.Width -gt 0) {
            $window.Height = [Math]::Max($window.MinHeight, [Math]::Min($window.Height, $initialArea.Height))
            $window.Width = [Math]::Max($window.MinWidth, [Math]::Min($window.Width, $initialArea.Width))
        }
        $reader.Close()
        $markStream = [IO.MemoryStream]::new([Convert]::FromBase64String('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'))
        try {
            $markImage = [System.Windows.Media.Imaging.BitmapFrame]::Create($markStream,
                [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        } finally { $markStream.Dispose() }
        $senderIcon = $window.Resources['SenderIcon'].Clone()
        foreach ($drawing in $senderIcon.Drawing.Children) {
            if ($drawing -is [System.Windows.Media.ImageDrawing]) { $drawing.ImageSource = $markImage }
        }
        $window.Resources['SenderIcon'] = $senderIcon
        $window.FindName('AppIcon').Source = $senderIcon
        $window.Icon = $senderIcon
        $ui = @{}
        foreach ($name in @('MonthText', 'NowText', 'DayBox', 'TimeBox', 'TimeHint', 'StatusTitle', 'Countdown', 'Progress', 'TargetText', 'StatusDetail', 'ErrorText', 'StartButton', 'CancelButton')) {
            $ui[$name] = $window.FindName($name)
        }
        $glass = $null
            try {
                if (-not ('CodexAutoSend.LiquidGlass' -as [type])) {
                    $references = @('System.dll', 'System.Core.dll', 'System.Xaml.dll',
                        [System.Windows.Window].Assembly.Location, [System.Windows.Media.Visual].Assembly.Location,
                        [System.Windows.DependencyObject].Assembly.Location)
                    Add-Type -ReferencedAssemblies $references -TypeDefinition @'
// Adapted from BackdropCapture, GlassSurface, LensRefraction and DwmInterop in
// https://github.com/OutoriNemuri/LiquidGlass.WPF/tree/e85082fccd38e9732230ec06054328fdad0e8fc4
// This notice also covers the adapted GlassSurface template in gui-front.ps1.
/*
MIT License

Copyright (c) 2026 Outori Nemuri

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace CodexAutoSend
{
    public sealed class LiquidGlass
    {
        private readonly FrameworkElement scene;
        private readonly Control[] surfaces;
        private readonly DispatcherTimer resize;
        private readonly Dictionary<Border, RadialGradientBrush> glints = new Dictionary<Border, RadialGradientBrush>();

        public LiquidGlass(Window window, FrameworkElement scene, Control[] surfaces)
        {
            this.scene = scene;
            this.surfaces = surfaces;
            resize = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
            resize.Tick += delegate { resize.Stop(); Refresh(); };
            window.Closed += delegate { resize.Stop(); };
            // The artwork is static. Never sample the desktop or render continuously during a countdown.
            window.Loaded += delegate {
                Refresh();
                scene.SizeChanged += QueueRefresh;
                foreach (Control surface in surfaces) surface.SizeChanged += QueueRefresh;
                ((ScrollViewer)window.FindName("Viewport")).ScrollChanged += QueueRefresh;
                if (SystemParameters.ClientAreaAnimation && !SystemParameters.HighContrast) {
                    window.MouseMove += delegate(object sender, System.Windows.Input.MouseEventArgs e) {
                        foreach (var pair in glints) {
                            Point p = e.GetPosition(pair.Key);
                            pair.Value.Center = pair.Value.GradientOrigin = p;
                        }
                    };
                    window.MouseLeave += delegate {
                        foreach (var b in glints.Values) b.Center = b.GradientOrigin = new Point(-300, -300);
                    };
                }
            };
        }

        public void RefreshAppearance()
        {
            if (!scene.IsLoaded) return; // Loaded takes the initial snapshot itself.
            // A changed theme must not keep the previous backdrop on any surface during the next frame.
            foreach (Control surface in surfaces) {
                var host = surface;
                if ((host is TextBox || host is Button) && surface.Template != null)
                    host = surface.Template.FindName("Glass", surface) as Control;
                if (host == null || host.Template == null) continue;
                var lens = host.Template.FindName("PART_Lens", host) as Border;
                if (lens != null) lens.Background = null;
            }
            if (scene.IsLoaded) QueueRefresh(null, null);
        }

        private void QueueRefresh(object sender, RoutedEventArgs args)
        {
            resize.Stop();
            resize.Start();
        }

        public void Refresh()
        {
            resize.Stop();
            if (SystemParameters.HighContrast || scene.ActualWidth < 2 || scene.ActualHeight < 2) return;
            try {
                // Capture only the artwork, once for all lenses. Bound memory on large displays.
                double scale = Math.Min(1, 1400 / Math.Max(scene.ActualWidth, scene.ActualHeight));
                int w = (int)Math.Ceiling(scene.ActualWidth * scale);
                int h = (int)Math.Ceiling(scene.ActualHeight * scale);
                var snapshot = new RenderTargetBitmap(w, h, 96 * scale, 96 * scale, PixelFormats.Pbgra32);
                var frost = new DrawingVisual();
                using (var dc = frost.RenderOpen()) {
                    dc.DrawRectangle(new VisualBrush(scene), null, new Rect(scene.RenderSize));
                }
                frost.Effect = new BlurEffect { Radius = 9, RenderingBias = RenderingBias.Performance };
                snapshot.Render(frost);
                var pixels = new byte[w * h * 4];
                snapshot.CopyPixels(pixels, w * 4, 0);
                if (pixels[4 * (w * h / 2) + 3] == 0) return;
                foreach (Control surface in surfaces) {
                    if (surface.Visibility != Visibility.Visible || surface.ActualHeight < 2 || surface.ActualWidth < 2) continue;
                    var host = surface;
                    if (host is TextBox || host is Button)
                        host = surface.Template.FindName("Glass", surface) as Control;
                    if (host == null || host.Template == null) continue;
                    var lens = host.Template.FindName("PART_Lens", host) as Border;
                    var light = host.Template.FindName("PART_Glint", host) as Border;
                    if (lens == null || light == null || lens.ActualWidth < 2 || lens.ActualHeight < 2) continue;
                    if (!glints.ContainsKey(light)) {
                        var spot = new RadialGradientBrush(Color.FromArgb(215, 237, 253, 250), Color.FromArgb(0, 187, 218, 255)) {
                            MappingMode = BrushMappingMode.Absolute, RadiusX = 122, RadiusY = 82,
                            Center = new Point(-300, -300), GradientOrigin = new Point(-300, -300)
                        };
                        spot.GradientStops.Insert(1, new GradientStop(Color.FromArgb(102, 117, 205, 248), 0.52));
                        glints.Add(light, spot);
                        // A grazing edge reflection, not a white spotlight over the content.
                        light.BorderBrush = spot;
                    }
                    var origin = lens.TranslatePoint(new Point(), scene);
                    lens.Background = Refract(pixels, w, h, scale, origin, lens);
                }
            } catch (InvalidOperationException) { } catch (ArgumentException) { } catch (COMException) { }
            // A missing rendering surface leaves the XAML tint and rim in place.
        }

        private static ImageBrush Refract(byte[] source, int w, int h, double scale, Point origin, Border lens)
        {
            int width = (int)Math.Ceiling(lens.ActualWidth), height = (int)Math.Ceiling(lens.ActualHeight);
            double radius = Math.Min(lens.CornerRadius.TopLeft, Math.Min(width, height) / 2.0);
            double band = Math.Max(1, Math.Min(16, radius * 0.68));
            var output = new byte[width * height * 4];
            for (int y = 0; y < height; y++) {
                double v = y + 0.5;
                double dy = v - Math.Max(radius, Math.Min(height - radius, v));
                for (int x = 0; x < width; x++) {
                    // Normal of the rounded rim. Bend the three colour channels by slightly different amounts.
                    double u = x + 0.5;
                    double dx = u - Math.Max(radius, Math.Min(width - radius, u));
                    double len = Math.Sqrt(dx * dx + dy * dy);
                    double edge = Math.Max(0, 1 - (radius - len) / band);
                    double bend = edge * edge * band * 1.35 / Math.Max(1, len);
                    double sx = origin.X + u;
                    double sy = origin.Y + v;
                    int offset = (y * width + x) * 4;
                    double specular = Math.Pow(edge, 5) * (0.36 + 0.64 * Math.Abs((dx + dy) / Math.Max(1, len)));
                    double shine = (radius >= 23 ? 52 : 37) * specular;
                    for (int channel = 0; channel < 3; channel++) {
                        double shift = bend * (0.91 + channel * 0.09);
                        int px = Math.Max(0, Math.Min(w - 1, (int)((sx - dx * shift) * scale)));
                        int py = Math.Max(0, Math.Min(h - 1, (int)((sy - dy * shift) * scale)));
                        output[offset + channel] = (byte)Math.Min(255, source[(py * w + px) * 4 + channel] + shine);
                    }
                    output[offset + 3] = 255;
                }
            }
            var image = BitmapSource.Create(width, height, 96, 96, PixelFormats.Pbgra32, null, output, width * 4);
            var brush = new ImageBrush(image) { Stretch = Stretch.Fill };
            brush.Freeze();
            return brush;
        }
    }

    // Appearance only. Apply() is also the deterministic, offline preview entry point.
    // Attach delays system/preference I/O to a real HWND and never touches the scheduler.
    public sealed class SenderTheme
    {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private static readonly Dictionary<string, string> LightPalette = new Dictionary<string, string> {
            { "102634", "102F4D" },
            { "191729", "102F4D" },
            { "88172652", "958FB8D4" },
            { "90235076", "95305276" },
            { "10D2E8FF", "1769B6FF" },
            { "153D73", "DFEFFA" },
            { "192D58", "E7F4FD" },
            { "19366E", "EBF8FF" },
            { "1B2F60", "E5F4FF" },
            { "1B315B", "DDECF8" },
            { "21FFFFFF", "29477BBB" },
            { "252D68", "E5DFFA" },
            { "270B142F", "2454789D" },
            { "27A4F1DC", "269EE9E0" },
            { "31E0F8FF", "AAFFFFFF" },
            { "389AB9E5", "4483ADDD" },
            { "3C8BA8FE", "4A6DA6EE" },
            { "433A7E9B", "72B4D9F5" },
            { "464A5DE5", "436F88E5" },
            { "477CADDF", "6B9AC5E9" },
            { "4C4898FA", "487DA6F3" },
            { "53CAEAFF", "87FFFFFF" },
            { "583F73E6", "6A9EBEFF" },
            { "597DAFFF", "6090B9F8" },
            { "5D54D5D5", "5F78D6D8" },
            { "5DADCEF4", "9487A8C4" },
            { "6489E7F5", "6490C9DE" },
            { "66A2BCED", "8AA9C9E2" },
            { "67C4E3FF", "B097C4E4" },
            { "6C95A3FF", "7BA5B4F1" },
            { "6DAAC8FF", "84B1D7F3" },
            { "739BC9", "7D9DC2" },
            { "752C639B", "92D0E9FF" },
            { "788FDC", "89B5F1" },
            { "86B5CEF7", "8C81A8CF" },
            { "94B7F2", "305F90" },
            { "963A93E9", "A98EBFFF" },
            { "986B71E8", "8FC2B1F9" },
            { "98F0FFFC", "A4F8FFFC" },
            { "9BCFF8", "375F9A" },
            { "A0FFE5", "176C5C" },
            { "A36DD9FF", "B8B1EFF8" },
            { "A8243A67", "C2F3FAFF" },
            { "AA8266F5", "A4CEB9F2" },
            { "AD233967", "B5DEEBF4" },
            { "AE2B487C", "9FE0F1FF" },
            { "B1263567", "B9F0F7FF" },
            { "B82B4B82", "BAE7F2FB" },
            { "B9213670", "C4F1F7FF" },
            { "B9FCEC", "376F87" },
            { "BCB8FCF9", "CEDBF8F7" },
            { "BCF0FAFF", "B56F9ACC" },
            { "BE9AFBE0", "B19BF2DC" },
            { "BFE3FF", "355F8D" },
            { "C5253978", "C9F7FBFF" },
            { "C5D8FF", "49668A" },
            { "D2E5FF", "315E89" },
            { "D41B3B74", "D2F0F8FF" },
            { "D4E0F8FF", "F0FFFFFF" },
            { "D5EAEE", "153E70" },
            { "D5EDFDFC", "CAFBFFFC" },
            { "D629477D", "E1F5FBFF" },
            { "DAE6FF", "294766" },
            { "DF4CDBD8", "CE7DDFDF" },
            { "A9D7F8FF", "92FFFFFF" },
            { "E1E9FC", "4D6986" },
            { "E3F0FF", "294B72" },
            { "EABF80", "90610A" },
            { "EAF1FF", "213F63" },
            { "EBF5FF", "2C4B70" },
            { "F0ECFF", "526EAB" },
            { "F0F5FF", "204768" },
            { "F4F8FF", "17365B" },
            { "F6FFFD", "173E67" },
            { "F7FAFF", "25456C" },
            { "F8FAFF", "183B64" },
            { "FAFCFF", "173C68" },
            { "FFADA9", "A31E33" },
            { "FFE0A9", "895607" },
            { "E5B6DCFC", "E5B1DCF0" },
            { "781B3B74", "88EDF8FF" },
            { "498CAEF0", "8D85ADC7" },
            { "96DCC1", "17694F" },
            { "E2BF80", "8B5817" },
            { "D2DCE7", "2C506D" },
            { "A5FFFFFF", "BFFFFFFF" },
            { "35FFFFFF", "90FFFFFF" },
            { "006FD8FF", "006FD8FF" },
            { "64ACF6F4", "7984C9E5" },
            { "92EEFFFD", "96FFFFFF" },
            { "CAF4FAFF", "CCFFFFFF" },
            { "C8C1D5FF", "C9D6E8FF" },
            { "CEA4DEFF", "CBADE2FB" },
            { "CBA6F9DE", "D0B7FAE7" },
        };

        private readonly Window window;
        private readonly LiquidGlass glass;
        private HwndSource source;
        private string mode = "System";
        private string preferencePath;
        private bool updating, closed;
        private bool? currentDark;

        private SenderTheme(Window window, LiquidGlass glass)
        {
            this.window = window;
            this.glass = glass;
            window.SourceInitialized += OnSourceInitialized;
            window.Closed += OnClosed;
        }

        public static void Attach(Window window, LiquidGlass glass) { new SenderTheme(window, glass); }

        public static string NormalizePreference(string value)
        {
            return value == "Light" || value == "Dark" ? value : "System";
        }

        public static bool ResolveDark(string choice, bool systemDark)
        {
            choice = NormalizePreference(choice);
            return choice == "Dark" || (choice == "System" && systemDark);
        }

        public static string LoadPreference(string path)
        {
            try { return NormalizePreference(System.IO.File.ReadAllText(path).Trim()); }
            catch (System.IO.IOException) { }
            catch (UnauthorizedAccessException) { }
            catch (ArgumentException) { }
            return "System";
        }

        public static void SavePreference(string path, string choice)
        {
            try {
                System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path));
                System.IO.File.WriteAllText(path, NormalizePreference(choice));
            } catch (System.IO.IOException) { }
              catch (UnauthorizedAccessException) { }
              catch (ArgumentException) { }
        }

        private static bool GetSystemDark()
        {
            try {
                using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")) {
                    return key != null && Object.Equals(key.GetValue("AppsUseLightTheme", 1), 0);
                }
            } catch (System.Security.SecurityException) { }
              catch (UnauthorizedAccessException) { }
              catch (System.IO.IOException) { }
            return false;
        }

        private static Color ColorValue(string hex) { return (Color)ColorConverter.ConvertFromString("#" + hex); }

        private static void UseBrush(ResourceDictionary resources, string key, string darkHex, bool dark)
        {
            string value = dark ? darkHex : LightPalette[darkHex];
            var brush = new SolidColorBrush(ColorValue(value));
            brush.Freeze();
            resources[key] = brush;
        }

        public static void Apply(Window window, bool dark)
        {
            var resources = window.Resources;
            foreach (var entry in LightPalette) {
                string value = dark ? entry.Key : entry.Value;
                string color = "Color_" + entry.Key;
                string brush = "Brush_" + entry.Key;
                if (resources.Contains(color)) resources[color] = ColorValue(value);
                if (resources.Contains(brush)) UseBrush(resources, brush, entry.Key, dark);
            }
            UseBrush(resources, "Secondary", "DAE6FF", dark);
            UseBrush(resources, "Lilac", "D2E5FF", dark);
            UseBrush(resources, "Mint", "A0FFE5", dark);
            UseBrush(resources, "StatusComplete", "96DCC1", dark);
            UseBrush(resources, "StatusStopped", "E2BF80", dark);
            UseBrush(resources, "StatusFinishDetail", "D2DCE7", dark);
        }

        private RadioButton Choice(string name) { return (RadioButton)window.FindName("Theme" + name); }

        private void OnSourceInitialized(object sender, EventArgs e)
        {
            preferencePath = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "CodexAutoSend", "ui-theme.txt");
            mode = LoadPreference(preferencePath);
            source = PresentationSource.FromVisual(window) as HwndSource;
            if (source != null) source.AddHook(ThemeMessage);
            updating = true;
            Choice(mode).IsChecked = true;
            updating = false;
            Choice("System").Checked += OnChoice;
            Choice("Light").Checked += OnChoice;
            Choice("Dark").Checked += OnChoice;
            RefreshChoice();
        }

        private void OnChoice(object sender, RoutedEventArgs e)
        {
            if (updating || closed) return;
            mode = NormalizePreference(((RadioButton)sender).Name.Substring(5));
            // Only an explicit local theme choice writes the dedicated preference.
            SavePreference(preferencePath, mode);
            RefreshChoice();
        }

        private IntPtr ThemeMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (mode == "System" && (message == 0x001A || message == 0x031A)) {
                window.Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(RefreshChoice));
            }
            return IntPtr.Zero;
        }

        private void RefreshChoice()
        {
            if (closed) return;
            bool dark = ResolveDark(mode, GetSystemDark());
            if (currentDark.HasValue && currentDark.Value == dark) return;
            currentDark = dark;
            Apply(window, dark);
            if (glass != null) glass.RefreshAppearance();
            if (source != null && !SystemParameters.HighContrast) {
                try {
                    int immersive = dark ? 1 : 0, caption = dark ? 0x63351B : 0xFDF4E7;
                    DwmSetWindowAttribute(source.Handle, 20, ref immersive, 4);
                    DwmSetWindowAttribute(source.Handle, 35, ref caption, 4);
                } catch (DllNotFoundException) { } catch (EntryPointNotFoundException) { }
            }
        }

        private void OnClosed(object sender, EventArgs e)
        {
            closed = true;
            if (source != null && !source.IsDisposed) source.RemoveHook(ThemeMessage);
            Choice("System").Checked -= OnChoice;
            Choice("Light").Checked -= OnChoice;
            Choice("Dark").Checked -= OnChoice;
            window.SourceInitialized -= OnSourceInitialized;
            window.Closed -= OnClosed;
            source = null;
        }
    }

}
'@ -ErrorAction Stop
                }
                if (-not [System.Windows.SystemParameters]::HighContrast) {
                    $glass = [CodexAutoSend.LiquidGlass]::new($window, $window.FindName('Backdrop'),
                    [System.Windows.Controls.Control[]]@($window.FindName('Clock'), $window.FindName('Hero'), $ui.DayBox, $ui.TimeBox,
                        $window.FindName('Policy'), $ui.StartButton, $ui.CancelButton))
                }
            } catch {
                Log ('玻璃效果不可用，已使用静态界面。类型=' + $_.Exception.GetType().Name)
            }
        if (-not $glass) { $window.FindName('Backdrop').Opacity = 0.35 }
        if ('CodexAutoSend.SenderTheme' -as [type]) {
            [CodexAutoSend.SenderTheme]::Attach($window, $glass)
        } else {
            # Static fallback: no fake, unusable theme controls when visual support is unavailable.
            foreach ($choice in 'ThemeSystem','ThemeLight','ThemeDark') { $window.FindName($choice).IsEnabled = $false }
        }
        $today = Get-Date
        $defaults = Get-DefaultSchedule $today
        $state.Defaults = $defaults
        $state.ShowDate = {
            param([datetime]$Date, [datetime]$Now)
            $when = switch (($Date.Date - $Now.Date).Days) {
                0 { '今天' }
                1 { '明天' }
                2 { '后天' }
                default { $Date.ToString('dddd', [cultureinfo]'zh-CN') }
            }
            $state.DisplayedDate = $Date.Date
            $ui.MonthText.Text = $Date.ToString('yyyy-MM') + ' · ' + $when
        }.GetNewClosure()
        & $state.ShowDate $defaults.Date $today
        $ui.NowText.Text = $today.ToString('yyyy-MM-dd  dddd     HH:mm')
        $ui.DayBox.Text = $defaults.DayText
        $ui.TimeBox.Text = $defaults.TimeText
        $ui.TimeHint.Text = '后台读取五小时 / 周额度中…'
        $ui.TargetText.Text = if ($defaults.Target) { '默认目标  ' + $defaults.Target.ToString('yyyy-MM-dd  HH:mm:ss') } else { '请填写计划发送时间' }

        $ui.StartButton.Content = '读取额度中…'
        $ui.StartButton.IsEnabled = $false
        $ui.StatusTitle.Text = '后台读取额度中'
        $ui.StatusDetail.Text = '不切换 Codex 窗口；你可以先填写，读取结果不会覆盖手动输入。'
        $ui.Progress.IsIndeterminate = $true

        if ($PreviewPath) {
            $surface = $window.Content
            $surface.Measure([System.Windows.Size]::new(680, 650))
            $surface.Arrange([System.Windows.Rect]::new(0, 0, 680, 650))
            $surface.UpdateLayout()
            if ($glass) { $glass.Refresh() }
            $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(680, 650, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($surface)
            $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $stream = [System.IO.File]::Create($PreviewPath)
            try { $encoder.Save($stream) } finally { $stream.Dispose() }
            return 0
        }

        $window.Tag = $state
        $definitions = foreach ($name in @('Log', 'Get-SendState', 'Initialize-Automation', 'Get-CodexWindow', 'Focus-Codex', 'Read-ComposerText', 'Read-Chat', 'Get-DraftHash', 'Resolve-CodexHome', 'Get-DraftLines', 'ConvertFrom-DraftMap', 'Get-LocalDraft', 'Open-BoundThread', 'New-DraftBinding', 'Get-BoundDraft', 'Test-DraftBinding', 'Read-UI', 'Invoke-Send', 'Invoke-DraftBatch', 'Invoke-ScheduledDrafts')) {
            'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
        }
        $workerScript = @'
param([string]$LogPath, [string]$RunIdentifier, [datetime]$Target, $Control)
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = $LogPath
$runId = $RunIdentifier
'@ + [Environment]::NewLine + ($definitions -join [Environment]::NewLine) + [Environment]::NewLine + @'
try {
    Initialize-Automation
    Invoke-ScheduledDrafts $Target $Control
} catch {
    Log ('执行异常，类型=' + $_.Exception.GetType().Name)
    [pscustomobject]@{ Code = 1; Message = '执行遇到问题，已停止。' }
}
'@
        $state.BeginWorker = {
            $state.InformationCount = 0
            $state.Runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $state.Runspace.ApartmentState = [Threading.ApartmentState]::STA
            $state.Runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
            $state.Runspace.Open()
            $state.Worker = [PowerShell]::Create()
            $state.Worker.Runspace = $state.Runspace
            [void]$state.Worker.AddScript($workerScript).AddArgument($logPath).AddArgument($runIdentifier).AddArgument($state.Target).AddArgument($state.Control)
            $state.Async = $state.Worker.BeginInvoke()
        }.GetNewClosure()
        $timer = [System.Windows.Threading.DispatcherTimer]::new()
        $timer.Interval = [timespan]::FromMilliseconds(50)
        $state.PreviewTime = {
            param([datetime]$Now)
            try {
                $plan = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text $Now $state.Defaults $state.DisplayedDate
                if ($plan.NeedsTomorrow) {
                    & $state.ShowDate $Now $Now
                    $ui.TargetText.Text = '今天该时刻已过，开始时可改为明天。'
                } else {
                    & $state.ShowDate $plan.Target $Now
                    $label = if ($plan.Target -eq $state.Defaults.Target) { '默认目标  ' } else { '计划目标  ' }
                    $ui.TargetText.Text = $label + $plan.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                }
            } catch {
                $ui.MonthText.Text = $state.DisplayedDate.ToString('yyyy-MM')
                $ui.TargetText.Text = '请填写有效的日期和时间'
            }
        }.GetNewClosure()
        $state.ApplyQuota = {
            param($Quota)
            $readAt = Get-Date
            $state.Defaults = & $state.CreateDefault $readAt $Quota
            $ui.NowText.Text = $readAt.ToString('yyyy-MM-dd  dddd     HH:mm')
            $ui.TimeHint.Text = $state.Defaults.Message
            $state.Phase = 'Filling'
            if (-not $state.Edited.DayBox) { $ui.DayBox.Text = $state.Defaults.DayText }
            if (-not $state.Edited.TimeBox) { $ui.TimeBox.Text = $state.Defaults.TimeText }
            $state.Phase = 'Idle'
            if ($state.Edited.Count -or $state.Defaults.Target) { & $state.PreviewTime $readAt }
            else {
                & $state.ShowDate $readAt $readAt
                $ui.TargetText.Text = '请填写计划发送时间'
            }
            $ui.StatusTitle.Text = '等待设置时间'
            $ui.StatusDetail.Text = if ($Quota.Source -eq 'Local') { '已从本机近期额度事件读取；确认时间后即可开始。' } elseif ($Quota) { '额度已在后台读取；确认时间后即可开始。' } else { '未能读取额度，可手动填写时间后开始。' }
            $timer.Interval = [timespan]::FromMilliseconds(150)
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 0
            $ui.StartButton.Content = '开始倒计时'
            $ui.StartButton.IsEnabled = $true
        }.GetNewClosure()
        foreach ($box in @($ui.DayBox, $ui.TimeBox)) {
            $box.Add_TextChanged({
                param($sender, $eventArgs)
                if ($state.Phase -in 'Loading', 'Idle') { $state.Edited[$sender.Name] = $true }
                if ($state.Phase -eq 'Idle') {
                    $ui.ErrorText.Text = ' '
                    & $state.PreviewTime (Get-Date)
                }
            }.GetNewClosure())
        }
        $state.Finish = {
            param([int]$Code, [string]$Message, [bool]$Invoked = $false)
            $count = $state.Control.DraftCount
            $state.ExitCode = $Code
            $state.Phase = 'Done'
            if ($state.Control.IndexUnavailable) {
                $ui.ErrorText.Text = '后台草稿暂时不可读，本次仅处理可见输入框。'
            } elseif ($state.Control.Excluded) {
                $ui.ErrorText.Text = '另有 {0} 份无法定位到聊天，已跳过。' -f $state.Control.Excluded
            }
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 100
            $ui.Countdown.Text = ''
            $complete = ($Code -eq 0 -or $Invoked)
            $ui.StatusTitle.Text = if ($complete) { '✓  本次任务已结束' } else { '本次任务已停止' }
            if ($count -gt 1) {
                $ui.StatusTitle.Text = if ($complete) { '✓  已执行 {0} 份草稿的发送操作' -f $count } else { '本次批量发送已结束' }
            }
            $ui.StatusTitle.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($complete) { 'StatusComplete' } else { 'StatusStopped' }))
            $ui.StatusDetail.Text = if ($Invoked) { '发送操作已执行，本次任务已结束。' } else { $Message }
            $ui.StatusDetail.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'StatusFinishDetail')
            $ui.StartButton.Content = '关闭窗口'
            $ui.StartButton.IsEnabled = $true
            $ui.CancelButton.Visibility = [System.Windows.Visibility]::Collapsed
            [System.Windows.Controls.Grid]::SetColumnSpan($ui.StartButton, 3)
            & $state.WriteLog ('结束：Code=' + $Code + '；' + $Message)
            $timer.Stop()
        }.GetNewClosure()

        $ui.StartButton.Add_Click({
            if ($state.Phase -eq 'Done') { $window.Close(); return }
            if ($state.Phase -eq 'Waiting') {
                # Keep the accepted date, including an explicit move to tomorrow, on re-entry.
                $state.Defaults.Date = $state.Target.Date
                $state.Defaults.DayText = $ui.DayBox.Text
                $state.Defaults.TimeText = $ui.TimeBox.Text
                $state.Defaults.Target = $state.Target
                $state.Phase = 'Idle'
                $state.Target = $null
                $ui.DayBox.IsEnabled = $true
                $ui.TimeBox.IsEnabled = $true
                $ui.StartButton.Content = '开始倒计时'
                $ui.Progress.Value = 0
                $ui.Countdown.Text = '00:00:00'
                $ui.StatusTitle.Text = '重新填写时间'
                $ui.TargetText.Text = '原计划已撤销，请修改后重新开始。'
                $ui.StatusDetail.Text = '输入值已保留；未重新开始前不会发送。'
                $ui.ErrorText.Text = ' '
                & $state.WriteLog '原倒计时已撤销，返回填写。'
                $ui.TimeBox.Focus() | Out-Null
                return
            }
            if ($state.Phase -ne 'Idle') { return }
            $ui.ErrorText.Text = ' '
            try {
                $schedule = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text (Get-Date) $state.Defaults $state.DisplayedDate
                if ($schedule.NeedsTomorrow) {
                    $answer = [System.Windows.MessageBox]::Show($window,
                        ('今天该时刻已过。改为明天 {0:yyyy-MM-dd HH:mm}？' -f $schedule.Target),
                        '确认日期', [System.Windows.MessageBoxButton]::YesNo,
                        [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::Yes)
                    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                }
                $state.Target = $schedule.Target
                $now = Get-Date
                $state.Total = [math]::Max(1, ($state.Target - $now).TotalSeconds)
                $state.Phase = 'Waiting'
                & $state.ShowDate $state.Target $now
                $ui.DayBox.Text = [string]$state.Target.Day
                $ui.TimeBox.Text = $state.Target.ToString('HH:mm')
                $ui.DayBox.IsEnabled = $false
                $ui.TimeBox.IsEnabled = $false
                $ui.StartButton.Content = '重新填写'
                $ui.StatusTitle.Text = '倒计时中'
                $ui.TargetText.Text = '目标  ' + $state.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                $ui.StatusDetail.Text = '到点依次发送各聊天的最新草稿，空草稿自动跳过。'
                & $state.WriteLog ('计划开始：目标=' + $state.Target.ToString('yyyy-MM-dd HH:mm:ss'))
            } catch {
                $ui.ErrorText.Text = $_.Exception.Message
            }
        }.GetNewClosure())
        $ui.CancelButton.Add_Click({
            if ($state.Phase -ne 'Running') { $window.Close(); return }
            $state.Control.Stop = $true
            $ui.CancelButton.IsEnabled = $false
            $ui.CancelButton.Content = '正在停止'
            $ui.StatusDetail.Text = '已请求停止，已执行的发送无法撤回。'
        }.GetNewClosure())
        $window.Add_Closing({
            param($sender, $eventArgs)
            if ($state.Phase -eq 'Running') {
                $eventArgs.Cancel = $true
                $ui.StatusDetail.Text = '正在确认发送结果，请稍候；完成后即可关闭。'
                return
            }
            if ($state.Phase -eq 'Waiting') { & $state.WriteLog '计划已取消，本次未发送。' }
            $timer.Stop()
        }.GetNewClosure())
        $timer.Add_Tick({
            try {
                $now = Get-Date
                $clock = $now.ToString('yyyy-MM-dd  dddd     HH:mm')
                if ($ui.NowText.Text -ne $clock) {
                    $ui.NowText.Text = $clock
                    if ($state.Phase -eq 'Waiting') { & $state.ShowDate $state.Target $now }
                    elseif ($state.Phase -eq 'Idle') {
                        if ($ui.TimeBox.Text) { & $state.PreviewTime $now }
                        elseif (-not $state.Edited.Count -and $state.Defaults.Date -ne $now.Date) { & $state.ApplyQuota $null }
                    }
                }
                if ($state.Phase -eq 'Loading' -and $state.QuotaAsync -and $state.QuotaAsync.IsCompleted) {
                    try {
                        $results = @($state.QuotaWorker.EndInvoke($state.QuotaAsync))
                        $quotaResult = @($results | Where-Object { $null -ne $_.ResetAt }) | Select-Object -First 1
                        & $state.ApplyQuota $quotaResult
                    } catch {
                        & $state.ApplyQuota $null
                    } finally {
                        $state.QuotaWorker.Dispose()
                        $state.QuotaRunspace.Dispose()
                        $state.QuotaWorker = $null
                        $state.QuotaRunspace = $null
                        $state.QuotaAsync = $null
                    }
                } elseif ($state.Phase -eq 'Waiting') {
                    $remaining = ($state.Target - $now).TotalSeconds
                    if ($remaining -gt 0) {
                        $wholeSeconds = [int][math]::Ceiling($remaining)
                        $ui.Countdown.Text = '{0:00}:{1:00}:{2:00}' -f [math]::Floor($wholeSeconds / 3600), [math]::Floor(($wholeSeconds % 3600) / 60), ($wholeSeconds % 60)
                        $ui.Progress.Value = [math]::Min(100, [math]::Max(0, 100 * (1 - $remaining / $state.Total)))
                    } else {
                        if ((-$remaining) -gt 60) {
                            & $state.Finish 2 '已错过目标时间超过 60 秒，取消本次发送；请重新设置。'
                            return
                        }
                        $state.Phase = 'Running'
                        $ui.CancelButton.Content = '停止后续'
                        $ui.StartButton.IsEnabled = $false
                        $ui.StartButton.Content = '正在处理…'
                        $ui.StatusTitle.Text = '时间到 · 正在读取草稿'
                        $ui.Countdown.Text = ''
                        $ui.Progress.IsIndeterminate = $true
                        $ui.StatusDetail.Text = '正在查找各聊天里的非空草稿。'
                        & $state.BeginWorker
                    }
                } elseif ($state.Phase -eq 'Running') {
                    $information = $state.Worker.Streams.Information
                    while ($state.InformationCount -lt $information.Count) {
                        $data = $information[$state.InformationCount].MessageData
                        $state.InformationCount++
                        $message = if ($data.PSObject.Properties['Message']) { [string]$data.Message } else { [string]$data }
                        if ($message -match '^第 \d+ / \d+ 份草稿$') { $ui.StatusTitle.Text = '正在处理 · ' + $message }
                        elseif (-not $state.Control.Stop -and -not [string]::IsNullOrWhiteSpace($message)) { $ui.StatusDetail.Text = $message.Trim() }
                    }
                    if ($state.Async.IsCompleted) {
                        try {
                            $result = @($state.Worker.EndInvoke($state.Async))
                            $last = @($result | Where-Object { $_.PSObject.Properties['Code'] -and $_.PSObject.Properties['Message'] })
                            if ($last.Count -eq 0) { throw '没有取得本次结果，请检查目标聊天和日志。' }
                            & $state.Finish ([int]$last[-1].Code) ([string]$last[-1].Message) ([bool]$last[-1].Invoked)
                        } finally {
                            $state.Worker.Dispose()
                            $state.Runspace.Dispose()
                            $state.Worker = $null
                            $state.Runspace = $null
                            $state.Async = $null
                        }
                    }
                }
            } catch {
                if ($null -ne $state.Worker) { $state.Worker.Dispose(); $state.Worker = $null }
                if ($null -ne $state.Runspace) { $state.Runspace.Dispose(); $state.Runspace = $null }
                & $state.Finish 1 ('任务已停止，请检查目标聊天和日志。' + $_.Exception.Message)
            }
        }.GetNewClosure())
        if (-not $state.QuotaAsync) { & $state.ApplyQuota $null }
        $timer.Start()
        [void]$window.ShowDialog()
        return [int]$state.ExitCode
    } finally {
        if ($timer) { $timer.Stop() }
        if ($state.Worker) { $state.Worker.Dispose() }
        if ($state.Runspace) { $state.Runspace.Dispose() }
        if ($state.QuotaWorker) {
            try {
                if ($state.QuotaAsync -and -not $state.QuotaAsync.IsCompleted) { $state.QuotaWorker.Stop() }
            } finally {
                $state.QuotaWorker.Dispose()
                if ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose() }
            }
        } elseif ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose() }
    }
}

$consolePreview = ($env:CX_DRYRUN -eq '1')
$mutex = $null
$ownsMutex = $false
$exitCode = 1
try {
    $mutex = [Threading.Mutex]::new($false, 'Local\CodexAutoClickSend')
    try { $ownsMutex = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) { throw '已有一个自动发送窗口正在运行。请先取消原任务，再重新设置。' }
    if (-not $consolePreview) { $exitCode = Show-SenderWindow } else {
    try { $Host.UI.RawUI.WindowTitle = 'Codex 自动发送 · 设置时间' } catch { }
    $quota = if ($env:CX_DRYRUN -ne '1') { Get-CodexQuota } else { $null }
    $now = Get-Date
    $defaults = Get-DefaultSchedule $now $quota
    $week = @('星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六')[[int]$now.DayOfWeek]
    Write-Host ''
    Write-Host ('   ' + ('═' * 66)) -ForegroundColor Cyan
    Write-Host ''
    Write-Host '                        C O D E X   /   定 时 发 送' -ForegroundColor White
    Write-Host '                  输入日期与时间，按计划发送目标草稿' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host ('   ' + ('═' * 66)) -ForegroundColor Cyan
    Write-Host ('   今天  {0:yyyy-MM-dd}  {1}       现在  {0:HH:mm}' -f $now, $week) -ForegroundColor White
    Write-Host ('   年月  {0:yyyy-MM}（自动填好）' -f $defaults.Date) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   策略  每份最多检查 2 轮，轮间等 6 秒；每份只调用一次' -ForegroundColor Cyan
    Write-Host '   动作  将 Codex 最大化并切到前台，依次发送全部草稿，间隔 3～5 秒' -ForegroundColor White
    Write-Host '   准备  保持 Codex 打开、电脑唤醒、屏幕解锁。到点发送各聊天的最新草稿' -ForegroundColor Yellow
    Write-Host '   保护  错过目标时间超过 60 秒将取消，避免醒来后突然发送' -ForegroundColor DarkGray
    Write-Host '   取消  输入 q 取消；等待时按 Ctrl+C 或关闭此窗口' -ForegroundColor DarkGray
    while ($true) {
        Step 1 '输入【日】'
        Write-Host ('   只输入数字，例如 4；直接回车 = {0:yyyy-MM-dd}。' -f $defaults.Date) -ForegroundColor DarkGray
        $dayText = Read-Input '   >> 日'
        Step 2 '输入【时:分】'
        Write-Host ('   例如 14:30；' + $defaults.Message) -ForegroundColor DarkGray
        $timeText = Read-Input '   >> 时:分'
        try { $schedule = Resolve-Target $dayText $timeText (Get-Date) $defaults }
        catch { Write-Host ('   [!] ' + $_.Exception.Message) -ForegroundColor Yellow; continue }
        if ($schedule.NeedsTomorrow) {
            Write-Host ('   今天该时刻已过。改为明天 {0:yyyy-MM-dd HH:mm}？' -f $schedule.Target) -ForegroundColor Yellow
            $answer = Read-Input '   >> 回车 / Y = 确认，N = 重新输入，q = 取消'
            if ($answer -notmatch '^(|y|yes)$') { continue }
        }
        $target = $schedule.Target
        break
    }
    Step 3 '计划已就绪'
    Write-Host ('   目标时间    {0:yyyy-MM-dd HH:mm:ss}' -f $target) -ForegroundColor Green
    Write-Host '   尝试策略    最多 2 轮，轮间等待 6 秒' -ForegroundColor White
    Write-Host '   前台要求    执行时必须确认 Codex 已最大化、位于前台且未锁屏' -ForegroundColor White
    Write-Host ('   状态日志    ' + $log) -ForegroundColor DarkGray
    if ($env:CX_DRYRUN -eq '1') {
        Write-Host '   [DRYRUN] 时间与界面预览完成，没有执行发送。' -ForegroundColor Magenta
        $exitCode = 0
    } else {
        Log ('计划开始：目标=' + $target.ToString('yyyy-MM-dd HH:mm:ss'))
        try { $Host.UI.RawUI.WindowTitle = 'Codex 自动发送 · 等待 ' + $target.ToString('MM-dd HH:mm') } catch { }
        Wait-Target $target
        Initialize-Automation
        $result = Invoke-ScheduledDrafts $target
        Write-Host ''
        Line
        $resultColor = if ($result.Code -eq 0) { 'Green' } else { 'Yellow' }
        Write-Host ('   ' + $result.Message) -ForegroundColor $resultColor
        Line
        Write-Host ('   日志  ' + $log) -ForegroundColor DarkGray
        Log ('结束：Code=' + $result.Code + '；' + $result.Message)
        $exitCode = $result.Code
    }
    }
} catch [OperationCanceledException] {
    Write-Host ('   ' + $_.Exception.Message) -ForegroundColor DarkGray
    $exitCode = 0
} catch {
    if ($consolePreview) {
        Write-Host ('   [!] ' + $_.Exception.Message) -ForegroundColor Red
    } else {
        Add-Type -AssemblyName PresentationFramework
        [void][System.Windows.MessageBox]::Show($_.Exception.Message, 'Codex 定时发送', 'OK', 'Error')
    }
    Log ('异常终止：' + $_.Exception.Message)
    $exitCode = 1
} finally {
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    if ($null -ne $mutex) { $mutex.Dispose() }
}
if ($consolePreview -and -not [Console]::IsInputRedirected) {
    Write-Host ''
    [void](Read-Host '   按回车关闭窗口')
}
exit $exitCode
