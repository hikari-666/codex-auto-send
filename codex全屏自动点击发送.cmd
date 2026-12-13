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
    return [pscustomobject]@{
        DayText = [string]$Now.Day
        TimeText = $(if ($null -ne $target) { $target.ToString('HH:mm') } else { '' })
        Target = $target
        Message = $message
    }
}
function Resolve-Target([string]$DayText, [string]$TimeText, [datetime]$Now, $Defaults = $null) {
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
    if ($null -ne $Defaults.Target -and $dayNumber -eq [int]$Defaults.DayText -and ('{0:00}:{1:00}' -f $hourNumber, $minuteNumber) -eq $Defaults.TimeText) {
        if ($Defaults.Target -le $Now) { throw '默认目标时间已过，请修改时间或重新打开窗口。' }
        return [pscustomobject]@{ Target = $Defaults.Target; NeedsTomorrow = $false }
    }
    if ($dayNumber -gt [datetime]::DaysInMonth($Now.Year, $Now.Month)) {
        throw ('{0:yyyy-MM} 没有 {1} 日，请重新输入。' -f $Now, $dayNumber)
    }
    $target = [datetime]::new($Now.Year, $Now.Month, $dayNumber, $hourNumber, $minuteNumber, 0)
    $tomorrow = $false
    if ($target -le $Now) {
        if ($dayNumber -ne $Now.Day) { throw '所选日期已经过去，请输入本月尚未到来的日期。' }
        $target = $target.AddDays(1)
        $tomorrow = $true
    }
    return [pscustomobject]@{ Target = $target; NeedsTomorrow = $tomorrow }
}
function Get-SendState([object[]]$Editors) {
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
function ConvertFrom-DraftMap($Map) {
    $draft = $null
    $source = $null
    $paired = $false
    foreach ($entry in $Map.PSObject.Properties) {
        $doc = $entry.Value.prompt.document
        if ($doc.type -ne 'doc') { throw '无法核对本机草稿格式。' }
        $lines = foreach ($block in $doc.content) {
            if ($block.type -ne 'paragraph') { throw '仅支持可核对的文字草稿。' }
            $parts = foreach ($part in $block.content) {
                if ($part.type -eq 'text' -and $part.text -is [string]) { $part.text }
                elseif ($part.type -eq 'hardBreak') { [string][char]10 }
                else { throw '草稿中包含无法核对的非文字内容。' }
            }
            $parts -join ''
        }
        $text = $lines -join [char]10
        if ([string]::IsNullOrWhiteSpace($text)) { continue }
        $id = ''
        $uuid = '[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
        if ($entry.Name -cmatch ('^local:(' + $uuid + ')$')) { $id = $Matches[1] }
        if ($draft) {
            # Codex mirrors a local draft under one provisional client key. Never merge two local chats.
            $other = if ($id) { $source } else { $entry }
            if ($paired -or (-not $id -and -not $draft.Thread) -or $other.Name -cnotmatch ('^client-new-thread:' + $uuid + '$') -or
                -not [string]::Equals(($entry.Value | ConvertTo-Json -Depth 50 -Compress), ($source.Value | ConvertTo-Json -Depth 50 -Compress), [StringComparison]::Ordinal)) {
                throw '检测到多份草稿。请只保留目标草稿后重新设置。'
            }
            $paired = $true
            if (-not $id) { continue }
        }
        $source = $entry
        $draft = [pscustomobject]@{ Thread = $id; Title = ''; Hash = Get-DraftHash $text }
    }
    return $draft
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
    $draft = ConvertFrom-DraftMap $map
    if ($draft.Thread) {
        $index = [IO.FileInfo]::new((Join-Path $root 'session_index.jsonl'))
        if ($index.Exists -and $index.Length -le 8388608 -and -not ($index.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try {
                foreach ($line in [IO.File]::ReadLines($index.FullName)) {
                    if (-not $line.Contains($draft.Thread)) { continue }
                    $item = $line | ConvertFrom-Json -ErrorAction Stop
                    if ($item.id -ceq $draft.Thread -and $item.thread_name -is [string]) { $draft.Title = $item.thread_name }
                }
            } catch { throw '无法核对原聊天标题，请稍后重试。' }
        }
    }
    return $draft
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
function New-DraftBinding {
    $window = Get-CodexWindow
    if (-not $window) { throw '请先打开 Codex，切到已写好草稿的聊天。' }
    $handle = $window.MainWindowHandle
    $stored = Get-LocalDraft
    if ($stored.Thread -and $stored.Title -and [CodexSendNative]::IsIconic($handle)) {
        # A minimized window can omit all accessible editors. Verify the actual UI only after restoration.
        return [pscustomobject]@{
            Handle = $handle; ProcessId = $window.Id; Key = ''; Thread = $stored.Thread
            Hash = $stored.Hash; Title = $stored.Title; RowKey = ''
        }
    }
    # Read only. A cold Chromium accessibility tree can be empty on first access.
    for ($i = 0; $i -lt 10; $i++) {
        if ($i) { Start-Sleep -Milliseconds 150 }
        try { $editors = @(Read-UI $handle); $state = Get-SendState $editors }
        catch { $state = [pscustomobject]@{ State = 'Unreadable' } }
        if ($state.State -notin 'Unreadable', 'Empty' -or ($stored.Title -and $state.State -eq 'Empty' -and $i -ge 2)) { break }
    }
    if ($state.State -eq 'Ambiguous') { throw '多个聊天中有草稿。请只保留目标草稿后开始。' }
    if ($state.State -eq 'Empty') {
        if ($stored.Thread -and $stored.Title -and $editors.Count -eq 1) {
            $chat = Read-Chat $handle $stored.Title
            if ($chat.Title -cne $stored.Title) {
                return [pscustomobject]@{
                    Handle = $handle; ProcessId = $window.Id; Key = ''; Thread = $stored.Thread
                    Hash = $stored.Hash; Title = $stored.Title; RowKey = $chat.RowKey
                }
            }
        }
        throw '未读到唯一可定位的草稿。请打开已写好草稿的聊天再开始。'
    }
    if (-not $state.Editor.Key) { throw '无法读取输入区。请显示 Codex 目标聊天后再开始。' }
    $chat = Read-Chat $handle
    $hash = Get-DraftHash $state.Editor.Text
    if ($stored -and ($stored.Hash -cne $hash -or ($stored.Title -and $chat.Title -and $stored.Title -cne $chat.Title))) {
        throw '当前输入与本机草稿不一致，请确认只留一份后重试。'
    }
    $again = Get-SendState @(Read-UI $handle)
    if ($again.Editor.Key -cne $state.Editor.Key -or $again.Editor.Text -cne $state.Editor.Text) {
        throw '草稿或聊天正在变化，请确认后重新开始。'
    }
    return [pscustomobject]@{
        Handle = $handle; ProcessId = $window.Id; Key = $state.Editor.Key
        Hash = $hash
        Thread = if ($editors.Count -eq 1 -and $stored.Title -and $stored.Title -ceq $chat.Title) { $stored.Thread } else { '' }
        Title = $chat.Title; RowKey = if ($editors.Count -eq 1) { $chat.RowKey } else { '' }
    }
}
function Test-DraftBinding($Binding, $Chat, $Editor, $Stored) {
    if (-not [string]::Equals($Chat.Title, $Binding.Title, [StringComparison]::Ordinal)) { return $false }
    if ($Stored -and ($Stored.Hash -cne $Binding.Hash -or ($Binding.Thread -and $Stored.Thread -cne $Binding.Thread))) { return $false }
    $sameThread = $Binding.Thread -and $Binding.Thread -ceq $Stored.Thread -and $Binding.Title -ceq $Stored.Title
    if (-not $sameThread) {
        if (-not $Binding.Key) { return $false }
        if ($Binding.RowKey -and $Chat.RowKey -and $Binding.RowKey -cne $Chat.RowKey) { return $false }
        if ($Binding.Key -cne $Editor.Key -and (-not $Binding.RowKey -or $Binding.RowKey -cne $Chat.RowKey)) { return $false }
    }
    return ((Get-DraftHash $Editor.Text) -ceq $Binding.Hash)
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
function Invoke-Send($Binding, [datetime]$Target) {
    if (-not $Binding.Hash -or (-not $Binding.Key -and -not $Binding.Thread)) {
        return [pscustomobject]@{ Code = 2; Message = '未绑定目标草稿，请重新设置。' }
    }
    $navigated = $false
    $reason = '未能确认发送条件'
    for ($round = 1; $round -le $MAX_ATTEMPTS; $round++) {
        if ($round -gt 1) {
            Write-Host ('   等待 {0} 秒后检查第 {1} 轮…' -f $RETRY_SECONDS, $round) -ForegroundColor DarkGray
            Start-Sleep -Seconds $RETRY_SECONDS
        }
        Write-Host ('   [{0:HH:mm:ss}]  第 {1} / {2} 轮' -f (Get-Date), $round, $MAX_ATTEMPTS) -ForegroundColor Cyan
        if (((Get-Date) - $Target).TotalSeconds -gt 60) { return [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，本次未发送。' } }
        if ([CodexSendNative]::Locked()) { return [pscustomobject]@{ Code = 2; Message = '桌面已锁定，已停止；解锁后请重新设置。' } }
        $window = Get-CodexWindow
        if (-not $window) {
            $reason = '未找到 Codex 窗口'
            Log ('第 ' + $round + ' 轮：' + $reason)
            continue
        }
        $handle = $window.MainWindowHandle
        if ($Binding.Handle -ne $handle -or $Binding.ProcessId -ne $window.Id) {
            return [pscustomobject]@{ Code = 2; Message = 'Codex 窗口已更换，请重新设置。' }
        }
        if (-not (Focus-Codex $handle)) {
            $reason = '未能恢复并前置 Codex'
            Log ('第 ' + $round + ' 轮：' + $reason)
            continue
        }
        try { $stored = Get-LocalDraft }
        catch { return [pscustomobject]@{ Code = 2; Message = $_.Exception.Message } }
        if ($stored -and ($stored.Hash -cne $Binding.Hash -or ($Binding.Thread -and $Binding.Thread -cne $stored.Thread))) {
            return [pscustomobject]@{ Code = 2; Message = '本机草稿已更换，本次未发送。' }
        }
        try {
            $state = Get-SendState @(Read-UI $handle)
            $chat = Read-Chat $handle $Binding.Title
            Log ('第 ' + $round + ' 轮：输入区=' + $state.State + '；聊天标题匹配=' + [bool]($chat.Title -ceq $Binding.Title) + '；本机草稿=' + [bool]$stored)
            if ($state.State -eq 'Empty' -and $Binding.Title -and $chat.Title -cne $Binding.Title) {
                $sameThread = $Binding.Thread -and $Binding.Thread -ceq $stored.Thread -and $Binding.Title -ceq $stored.Title
                $sameRow = $Binding.Key -and $Binding.RowKey -and $chat.RowKey -ceq $Binding.RowKey -and $chat.Row.Current.IsEnabled
                if ($navigated -or (-not $sameThread -and -not $sameRow)) {
                    return [pscustomobject]@{ Code = 2; Message = '聊天已切换，无法唯一找回原聊天，本次未发送。' }
                }
                if ([CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
                    return [pscustomobject]@{ Code = 2; Message = '前台或桌面状态变化，本次未发送。' }
                }
                $navigated = $true
                Log ('第 ' + $round + ' 轮：当前聊天为空，切回已绑定的聊天')
                if ($sameThread) { Open-BoundThread $Binding.Thread }
                else { $chat.Row.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
                $until = (Get-Date).AddSeconds(3)
                do {
                    Start-Sleep -Milliseconds 150
                    $chat = Read-Chat $handle $Binding.Title
                    if ($chat.Title -ceq $Binding.Title -and ($sameThread -or $chat.RowKey -ceq $Binding.RowKey)) {
                        $state = Get-SendState @(Read-UI $handle)
                        if ($state.State -notin 'Empty', 'Unreadable') { break }
                    }
                } while ((Get-Date) -lt $until)
            }
        } catch {
            $state = [pscustomobject]@{ State = 'Unreadable' }
            Log ('第 ' + $round + ' 轮：界面读取失败，类型=' + $_.Exception.GetType().Name)
        }
        if ($state.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '多个聊天中有草稿。请只保留目标草稿后重新设置。' } }
        if ($state.Editor -and -not (Test-DraftBinding $Binding $chat $state.Editor $stored)) {
            return [pscustomobject]@{ Code = 2; Message = '聊天或草稿与开始时不符，本次未发送。' }
        }
        if ($state.State -ne 'Ready') {
            $reason = switch ($state.State) {
                'Empty' { '未读到已绑定的草稿，请检查原聊天' }
                'Retry' { '原聊天正在运行或发送按钮不可用' }
                default { '未能读取聊天或输入区' }
            }
            Log ('第 ' + $round + ' 轮：' + $state.State + '，' + $reason + '，未调用发送')
            continue
        }
        $original = $state.Editor
        Start-Sleep -Milliseconds 150
        try {
            $fresh = Get-SendState @(Read-UI $handle)
            $chat = Read-Chat $handle $Binding.Title
        } catch { $fresh = [pscustomobject]@{ State = 'Unreadable' } }
        if ($fresh.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '多个聊天中有草稿，本次未发送。' } }
        if ($fresh.State -ne 'Ready') {
            $reason = '复核时输入区或发送按钮不可用'
            Log ('第 ' + $round + ' 轮：复核=' + $fresh.State + '，未调用发送')
            continue
        }
        try { $stored = Get-LocalDraft }
        catch { return [pscustomobject]@{ Code = 2; Message = $_.Exception.Message } }
        if ($fresh.Editor.Key -ne $original.Key -or $fresh.Editor.Text -cne $original.Text -or -not (Test-DraftBinding $Binding $chat $fresh.Editor $stored)) {
            return [pscustomobject]@{ Code = 2; Message = '目标草稿在检查期间发生变化，已停止；请重新设置。' }
        }
        $pattern = $null
        if (-not $fresh.Editor.Button.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
            return [pscustomobject]@{ Code = 2; Message = '发送按钮不支持安全调用，本次未发送。' }
        }
        if ([CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
            return [pscustomobject]@{ Code = 2; Message = '前台或桌面状态变化，本次未发送。' }
        }
        if (((Get-Date) - $Target).TotalSeconds -gt 60) { return [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，本次未发送。' } }
        Log ('第 ' + $round + ' 轮：调用目标草稿的发送按钮，字符数=' + $original.Text.Length)
        Write-Host '   Codex 已最大化并切到前台；正在调用目标发送按钮…' -ForegroundColor White
        # Invoke 一经尝试就不重发；异常也可能发生在应用已接收操作之后。
        try { $pattern.Invoke() }
        catch { return [pscustomobject]@{ Code = 3; Invoked = $false; Message = '发送调用遇到问题，请查看目标聊天。' } }
        $deadline = (Get-Date).AddSeconds(6)
        do {
            Start-Sleep -Milliseconds 400
            try {
                $after = @(Read-UI $handle | Where-Object { $_.Key -eq $original.Key })
                if ($after.Count -eq 1 -and $null -ne $after[0].Text -and [string]::IsNullOrWhiteSpace($after[0].Text)) {
                    return [pscustomobject]@{ Code = 0; Invoked = $true; Message = '已触发发送，界面中的目标草稿已清空。' }
                }
            } catch { }
        } while ((Get-Date) -lt $deadline)
        return [pscustomobject]@{ Code = 3; Invoked = $true; Message = '发送操作已执行，本次任务已结束。' }
    }
    return [pscustomobject]@{ Code = 2; Message = ($reason + '，本次未发送。') }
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
        Phase = 'Loading'; ExitCode = 0; Target = $null; Total = 1; Defaults = $null; UserEdited = $false
        QuotaWorker = $null; QuotaRunspace = $null; QuotaAsync = $null
        CreateDefault = (Get-Item Function:\Get-DefaultSchedule).ScriptBlock
        Binding = $null; Worker = $null; Runspace = $null; Async = $null; InformationCount = 0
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
        Title="Codex 定时发送" Width="680" Height="690" MinWidth="620" MinHeight="640"
        WindowStartupLocation="CenterScreen" Background="#10141E" Foreground="#F0F3FA"
        FontFamily="Microsoft YaHei UI, Segoe UI Emoji" FontSize="14">
  <Window.Resources>
<DrawingImage x:Key="SenderIcon" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><DrawingImage.Drawing><DrawingGroup><GeometryDrawing Brush="#111827" Geometry="M 32,5 L 96,5 Q 123,5 123,32 L 123,96 Q 123,123 96,123 L 32,123 Q 5,123 5,96 L 5,32 Q 5,5 32,5 Z"><GeometryDrawing.Pen><Pen Brush="#30394F" Thickness="1.5" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#B7A0FF" Geometry="M 28,31 Q 25,26 30,21 Q 36,16 43,22 L 47,25 L 32,36 Z M 76,25 L 80,22 Q 87,16 93,21 Q 98,26 95,31 L 91,36 Z" /><GeometryDrawing Brush="#D4C8FF" Geometry="M 57,17 L 65,17 Q 67,17 67,19 L 67,22 L 55,22 L 55,19 Q 55,17 57,17 Z" /><GeometryDrawing Geometry="M 39,97 L 34,104 M 82,97 L 86,103"><GeometryDrawing.Pen><Pen Brush="#9C8ABF" Thickness="5" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#192137"><GeometryDrawing.Geometry><EllipseGeometry Center="61,64" RadiusX="36" RadiusY="36" /></GeometryDrawing.Geometry><GeometryDrawing.Pen><Pen Brush="#343B57" Thickness="5" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Geometry="M 91,44 A 36,36 0 1 0 65,100"><GeometryDrawing.Pen><Pen Thickness="5.5" StartLineCap="Round" EndLineCap="Round"><Pen.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#D0B7FF" Offset="0" /><GradientStop Color="#8E9BFF" Offset="1" /></LinearGradientBrush></Pen.Brush></Pen></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Geometry="M 61,34 L 61,38 M 31,64 L 35,64 M 60,91 L 60,94"><GeometryDrawing.Pen><Pen Brush="#A2A9CF" Thickness="2" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#242C48" Geometry="M 41,47 L 59,47 C 59,54 56,58 52,63 C 56,68 59,73 59,80 L 41,80 C 41,73 44,68 48,63 C 44,58 41,54 41,47 Z"><GeometryDrawing.Pen><Pen Brush="#EBE5FF" Thickness="2.4" LineJoin="Round" /></GeometryDrawing.Pen></GeometryDrawing><GeometryDrawing Brush="#B8A4F7" Geometry="M 45,51 L 55,51 L 50,58 Z" /><GeometryDrawing Brush="#9DE4D7" Geometry="M 44,76 L 56,76 L 50,67 Z" /><GeometryDrawing Geometry="M 40,46 L 60,46 M 40,81 L 60,81"><GeometryDrawing.Pen><Pen Brush="#EBE5FF" Thickness="2.4" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing><ImageDrawing Rect="65,48,26,26" /><GeometryDrawing Brush="#101827" Geometry="M 76,83 L 111,67 Q 114,66 113,70 L 101,107 Q 100,111 97,108 L 89,98 L 79,95 Q 75,94 78,91 L 84,87 Z" /><GeometryDrawing Brush="#93E5D0" Geometry="M 80,84 L 109,71 L 98,105 L 90,95 L 82,92 L 91,84 L 100,78 L 93,90 L 90,95 L 89,89 Z" /><GeometryDrawing Geometry="M 80,101 L 74,106 M 75,96 L 69,101"><GeometryDrawing.Pen><Pen Brush="#93E5D0" Thickness="2.7" StartLineCap="Round" EndLineCap="Round" /></GeometryDrawing.Pen></GeometryDrawing></DrawingGroup></DrawingImage.Drawing></DrawingImage>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#EEF2FA"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Height" Value="44"/>
      <Setter Property="Padding" Value="20,0"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#EEF2FA"/>
      <Setter Property="Background" Value="#252D3E"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="9">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Opacity" Value="0.86"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Surface" Property="Opacity" Value="0.4"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Surface" Property="BorderBrush" Value="#FFFFFF"/><Setter TargetName="Surface" Property="BorderThickness" Value="2"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1B2231"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="CaretBrush" Value="#C6B6FF"/>
      <Setter Property="BorderBrush" Value="#3A465F"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="FontSize" Value="27"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
  </Window.Resources>
  <ScrollViewer Background="#10141E" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <Grid x:Name="Canvas" Background="#10141E" Margin="28,24,28,20">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <StackPanel>
          <StackPanel Orientation="Horizontal">
            <Image x:Name="AppIcon" Source="{StaticResource SenderIcon}" Width="44" Height="44" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock Text="Codex 定时发送" FontSize="26" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock Text="设好时间，让目标草稿准时出发。" Foreground="#A0ADC5" Margin="2,7,0,0"/>
        </StackPanel>
        <Border Grid.Column="1" Background="#25223C" CornerRadius="8" Padding="12,8" VerticalAlignment="Top" Margin="12,3,0,0">
          <TextBlock x:Name="MonthText" Foreground="#C6B6FF" FontSize="13"/>
        </Border>
      </Grid>
      <TextBlock Grid.Row="1" x:Name="NowText" Foreground="#8695AF" FontSize="12" Margin="2,22,0,14"/>
      <Grid Grid.Row="2">
        <Grid.ColumnDefinitions><ColumnDefinition Width="1*"/><ColumnDefinition Width="18"/><ColumnDefinition Width="1.4*"/></Grid.ColumnDefinitions>
        <StackPanel>
          <TextBlock Text="日期 · 日" Foreground="#B7C2D7" Margin="0,0,0,8"/>
          <TextBox x:Name="DayBox" Height="56" MaxLength="2" AutomationProperties.Name="日"/>
          <TextBlock Text="年月自动填写，只需输入几号" Foreground="#8695AF" FontSize="11" Margin="0,7,0,0"/>
        </StackPanel>
        <StackPanel Grid.Column="2">
          <TextBlock Text="时间 · 时:分" Foreground="#B7C2D7" Margin="0,0,0,8"/>
          <TextBox x:Name="TimeBox" Height="56" MaxLength="5" AutomationProperties.Name="时:分"/>
          <TextBlock x:Name="TimeHint" Text="读取额度刷新时间后加 1 分钟" Foreground="#8695AF" FontSize="11" Margin="0,7,0,0"/>
        </StackPanel>
      </Grid>
      <Border Grid.Row="3" Background="#1B2231" CornerRadius="10" Padding="15,12" Margin="0,20,0,0">
        <StackPanel>
          <TextBlock Text="最多 2 轮  ·  每轮之间等待 6 秒" FontWeight="SemiBold" FontSize="13"/>
          <TextBlock Text="开始时定位唯一草稿，到点切回目标聊天并复核后发送。" Foreground="#A0ADC5" FontSize="12" Margin="0,5,0,0"/>
        </StackPanel>
      </Border>
      <TextBlock Grid.Row="4" Foreground="#D4BD89" FontSize="12" Margin="2,13,0,16"
                 Text="只保留一份文字草稿，保持电脑唤醒、屏幕解锁。改稿后请重新开始。"/>
      <Border Grid.Row="5" Background="#151F29" BorderBrush="#2B4546" BorderThickness="1" CornerRadius="12" Padding="18,15">
        <StackPanel>
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="StatusTitle" Text="等待设置时间" Foreground="#96DCC1" FontWeight="SemiBold" FontSize="13"/>
            <TextBlock x:Name="Countdown" Grid.Column="1" Text="00:00:00" FontSize="24" FontWeight="SemiBold" Foreground="#D1F8E9" FontFamily="Consolas"/>
          </Grid>
          <ProgressBar x:Name="Progress" Height="4" Minimum="0" Maximum="100" Value="0" Margin="0,13,0,10" Background="#283A43" Foreground="#8BD8B8" BorderThickness="0"/>
          <TextBlock x:Name="TargetText" Text="目标时间将在开始后显示" Foreground="#A7BFC0" FontSize="12"/>
          <TextBlock x:Name="StatusDetail" Text="倒计时期间，可以随时取消或关闭窗口。" Foreground="#899FA7" FontSize="11" Margin="0,6,0,0"/>
        </StackPanel>
      </Border>
      <TextBlock Grid.Row="6" x:Name="ErrorText" Text=" " MinHeight="35" Margin="2,9,0,4" Foreground="#FF9696" FontSize="12"/>
      <Grid Grid.Row="7">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition Width="128"/></Grid.ColumnDefinitions>
        <Button x:Name="StartButton" Content="开始倒计时" Background="#B8A0FF" Foreground="#171325" IsDefault="True"/>
        <Button x:Name="CancelButton" Grid.Column="2" Content="取消"/>
        <TextBlock Grid.Row="1" Grid.ColumnSpan="3" Text="一次调用后不重复补发。状态日志：%TEMP%\codex-send.log" Foreground="#70809A" FontSize="10" Margin="2,12,0,0"/>
      </Grid>
    </Grid>
  </ScrollViewer>
</Window>
'@
        $reader = [System.Xml.XmlNodeReader]::new($markup)
        $window = [System.Windows.Markup.XamlReader]::Load($reader)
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
        $today = Get-Date
        $defaults = Get-DefaultSchedule $today
        $state.Defaults = $defaults
        $ui.MonthText.Text = $today.ToString('yyyy-MM') + ' · 自动'
        $ui.NowText.Text = '今天 ' + $today.ToString('yyyy-MM-dd  dddd') + '     现在 ' + $today.ToString('HH:mm')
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
            $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(680, 650, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($surface)
            $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $stream = [System.IO.File]::Create($PreviewPath)
            try { $encoder.Save($stream) } finally { $stream.Dispose() }
            return 0
        }

        $window.Tag = $state
        $definitions = foreach ($name in @('Log', 'Get-SendState', 'Initialize-Automation', 'Get-CodexWindow', 'Focus-Codex', 'Read-ComposerText', 'Read-Chat', 'Get-DraftHash', 'Resolve-CodexHome', 'ConvertFrom-DraftMap', 'Get-LocalDraft', 'Open-BoundThread', 'New-DraftBinding', 'Test-DraftBinding', 'Read-UI', 'Invoke-Send')) {
            'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
        }
        $workerScript = @'
param([string]$LogPath, [string]$RunIdentifier, [string]$Phase, $Binding, [datetime]$Target)
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = $LogPath
$runId = $RunIdentifier
'@ + [Environment]::NewLine + ($definitions -join [Environment]::NewLine) + [Environment]::NewLine + @'
try {
    Initialize-Automation
    if ($Phase -eq 'Binding') {
        $draft = New-DraftBinding
        return [pscustomobject]@{ Code = 0; Message = '已绑定草稿'; Binding = $draft }
    }
    if ($Phase -ne 'Running') { throw '任务状态无效。' }
    Invoke-Send $Binding $Target
} catch {
    if ($Phase -eq 'Binding') {
        $reason = if ($_.Exception -is [Management.Automation.RuntimeException]) { $_.Exception.Message } else { '无法核对草稿，请显示目标聊天后重试。' }
        Log '未能绑定目标草稿，未开始倒计时。'
        return [pscustomobject]@{ Code = 2; Message = $reason }
    }
    Log ('异常终止：' + $_.Exception.Message)
    [pscustomobject]@{ Code = 1; Message = '执行遇到问题，已停止。' + $_.Exception.Message }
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
            [void]$state.Worker.AddScript($workerScript).AddArgument($logPath).AddArgument($runIdentifier).AddArgument($state.Phase).AddArgument($state.Binding).AddArgument($state.Target)
            $state.Async = $state.Worker.BeginInvoke()
        }.GetNewClosure()
        $timer = [System.Windows.Threading.DispatcherTimer]::new()
        $timer.Interval = [timespan]::FromMilliseconds(50)
        $state.ApplyQuota = {
            param($Quota)
            $readAt = Get-Date
            $state.Defaults = & $state.CreateDefault $readAt $Quota
            $ui.MonthText.Text = $readAt.ToString('yyyy-MM') + ' · 自动'
            $ui.NowText.Text = '今天 ' + $readAt.ToString('yyyy-MM-dd  dddd') + '     现在 ' + $readAt.ToString('HH:mm')
            $state.Phase = 'Idle'
            $ui.TimeHint.Text = $state.Defaults.Message
            if (-not $state.UserEdited) {
                $ui.DayBox.Text = $state.Defaults.DayText
                $ui.TimeBox.Text = $state.Defaults.TimeText
            }
            $ui.TargetText.Text = if ($state.UserEdited) { '已保留你填写的时间，请核对后开始。' }
                                 elseif ($state.Defaults.Target) { '默认目标  ' + $state.Defaults.Target.ToString('yyyy-MM-dd  HH:mm:ss') }
                                 else { '请填写计划发送时间' }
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
                if ($state.Phase -eq 'Loading') { $state.UserEdited = $true }
            }.GetNewClosure())
        }
        $state.Finish = {
            param([int]$Code, [string]$Message, [bool]$Invoked = $false)
            $state.ExitCode = $Code
            $state.Phase = 'Done'
            $state.Binding = $null
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 100
            $ui.Countdown.Text = ''
            $complete = ($Code -eq 0 -or $Invoked)
            $ui.StatusTitle.Text = if ($complete) { '✓  本次任务已结束' } else { '本次任务已停止' }
            $ui.StatusTitle.Foreground = if ($complete) { '#96DCC1' } else { '#E2BF80' }
            $ui.StatusDetail.Text = if ($Invoked) { '发送操作已执行，本次任务已结束。' } else { $Message }
            $ui.StatusDetail.Foreground = '#D2DCE7'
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
                $state.Phase = 'Idle'
                $state.Target = $null
                $state.Binding = $null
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
                $schedule = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text (Get-Date) $state.Defaults
                if ($schedule.NeedsTomorrow) {
                    $answer = [System.Windows.MessageBox]::Show($window,
                        ('今天该时刻已过。改为明天 {0:yyyy-MM-dd HH:mm}？' -f $schedule.Target),
                        '确认日期', [System.Windows.MessageBoxButton]::YesNo,
                        [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::Yes)
                    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                }
                $state.Target = $schedule.Target
                $state.Phase = 'Binding'
                $ui.DayBox.IsEnabled = $false
                $ui.TimeBox.IsEnabled = $false
                $ui.StartButton.IsEnabled = $false
                $ui.StartButton.Content = '核对草稿中…'
                $ui.StatusTitle.Text = '正在核对目标聊天'
                $ui.StatusDetail.Text = '只读检查，不切换窗口，不发送消息。'
                $ui.Progress.IsIndeterminate = $true
                & $state.BeginWorker
            } catch {
                if ($state.Phase -eq 'Binding') {
                    & $state.Finish 2 '无法开始草稿检查，请关闭后重新设置。'
                } else { $ui.ErrorText.Text = $_.Exception.Message }
            }
        }.GetNewClosure())
        $ui.CancelButton.Add_Click({
            if ($state.Phase -ne 'Running') { $window.Close() }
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
                    $remaining = ($state.Target - (Get-Date)).TotalSeconds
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
                        $ui.CancelButton.IsEnabled = $false
                        $ui.StartButton.IsEnabled = $false
                        $ui.StartButton.Content = '正在确认…'
                        $ui.StatusTitle.Text = '时间到 · 正在检查并发送'
                        $ui.Countdown.Text = ''
                        $ui.Progress.IsIndeterminate = $true
                        $ui.StatusDetail.Text = '正在检查 Codex 前台与目标草稿，请稍候。'
                        & $state.BeginWorker
                    }
                } elseif ($state.Phase -in 'Binding', 'Running') {
                    $information = $state.Worker.Streams.Information
                    while ($state.InformationCount -lt $information.Count) {
                        $data = $information[$state.InformationCount].MessageData
                        $state.InformationCount++
                        $message = if ($data.PSObject.Properties['Message']) { [string]$data.Message } else { [string]$data }
                        if (-not [string]::IsNullOrWhiteSpace($message)) { $ui.StatusDetail.Text = $message.Trim() }
                    }
                    if ($state.Async.IsCompleted) {
                        try {
                            $result = @($state.Worker.EndInvoke($state.Async))
                            $last = @($result | Where-Object { $_.PSObject.Properties['Code'] -and $_.PSObject.Properties['Message'] })
                            if ($last.Count -eq 0) { throw '没有取得本次结果，请检查目标聊天和日志。' }
                            if ($state.Phase -eq 'Binding') {
                                if ($last[-1].Binding.Hash) {
                                    $state.Binding = $last[-1].Binding
                                    $ui.Progress.IsIndeterminate = $false
                                    $state.Total = [math]::Max(1, ($state.Target - (Get-Date)).TotalSeconds)
                                    $state.Phase = 'Waiting'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StartButton.Content = '重新填写'
                                    $ui.StatusTitle.Text = '计划已就绪 · 等待触发'
                                    $ui.TargetText.Text = '目标  ' + $state.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                                    $ui.StatusDetail.Text = if ($state.Binding.Thread) { '已定位唯一草稿。到点会切回原聊天，核对一致后发送。' } elseif ($state.Binding.RowKey) { '已绑定原聊天和草稿。请保持 Codex 打开、屏幕解锁。' } else { '已绑定当前输入框。请停留在原聊天，保持屏幕解锁。' }
                                    & $state.WriteLog ('计划开始：目标=' + $state.Target.ToString('yyyy-MM-dd HH:mm:ss'))
                                    & $state.WriteLog ('草稿已绑定；可定位原聊天=' + [bool]($state.Binding.RowKey -or $state.Binding.Thread))
                                } else {
                                    $state.Phase = 'Idle'
                                    $state.Target = $null
                                    $ui.Progress.IsIndeterminate = $false
                                    $ui.DayBox.IsEnabled = $true
                                    $ui.TimeBox.IsEnabled = $true
                                    $ui.StartButton.Content = '开始倒计时'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StatusTitle.Text = '尚未开始倒计时'
                                    $ui.StatusDetail.Text = '确认目标聊天的草稿后，再点击开始。'
                                    $ui.ErrorText.Text = $last[-1].Message
                                }
                            } else {
                                & $state.Finish ([int]$last[-1].Code) ([string]$last[-1].Message) ([bool]$last[-1].Invoked)
                            }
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
        $state.Binding = $null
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
    Write-Host ('   年月  {0:yyyy-MM}（自动填好）' -f $now) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   策略  最多 2 轮，每轮之间等 6 秒；确认已调用后不重复补发' -ForegroundColor Cyan
    Write-Host '   动作  将 Codex 最大化并切到前台，调用目标草稿的发送按钮' -ForegroundColor White
    Write-Host '   准备  保持电脑唤醒、屏幕解锁；只在目标聊天保留待发送草稿' -ForegroundColor Yellow
    Write-Host '   保护  错过目标时间超过 60 秒将取消，避免醒来后突然发送' -ForegroundColor DarkGray
    Write-Host '   取消  输入 q 取消；等待时按 Ctrl+C 或关闭此窗口' -ForegroundColor DarkGray
    while ($true) {
        Step 1 '输入【日】'
        Write-Host '   只输入数字，例如 4；直接回车 = 今天。' -ForegroundColor DarkGray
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
        Initialize-Automation
        $binding = New-DraftBinding
        Wait-Target $target
        if (((Get-Date) - $target).TotalSeconds -gt 60) {
            $result = [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，取消本次发送；请重新设置。' }
        } else {
            $result = Invoke-Send $binding $target
        }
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
