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
            $issue = '草稿包含无法核对的格式，请检查文字和附件。'
        }
        # Keep a digest of the saved record too, so changing a link behind unchanged text is detected.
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
function New-DraftBinding([ref]$Excluded) {
    $window = Get-CodexWindow
    if (-not $window) { throw '请先打开 Codex，切到已写好草稿的聊天。' }
    $handle = $window.MainWindowHandle
    $saved = @(Get-LocalDraft | Where-Object { $_ })
    $targets = [Collections.Generic.List[object]]::new()
    $claimed = @()
    $missed = 0
    $editors = @()
    $chat = $null
    # A minimized window can omit all accessible editors. Verify the actual UI only after restoration.
    if (-not [CodexSendNative]::IsIconic($handle)) {
        # Read only. A cold Chromium accessibility tree can be empty on first access.
        for ($i = 0; $i -lt 10; $i++) {
            if ($i) { Start-Sleep -Milliseconds 150 }
            try { $editors = @(Read-UI $handle); $state = Get-SendState $editors }
            catch { $editors = @(); $state = $null }
            if ($state.State -in 'Ready', 'Retry', 'Ambiguous' -or ($saved.Count -and $i -ge 2)) { break }
        }
        if ($editors.Count -eq 1) {
            try { $chat = Read-Chat $handle }
            catch {
                if (-not $saved.Count) { throw '无法确认当前聊天，请显示目标聊天后重试。' }
                $editors = @()
            }
        }
    }

    # Bind stable visible editors first, before any navigation could remount them.
    $visible = @($editors | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Text) })
    if ($visible.Count) {
        try { $again = @(Read-UI $handle) }
        catch { $again = @() }
    }
    foreach ($editor in $visible) {
        $hash = Get-DraftHash $editor.Text
        $pinned = $editors.Count -gt 1
        $named = @($saved | Where-Object { $chat.Title -and $_.Title -ceq $chat.Title })
        $candidates = @($saved | Where-Object { $_.Hash -ceq $hash -and ($pinned -or -not $_.Title -or -not $chat.Title) })
        if ($named.Count) { $candidates = $named }
        $match = $candidates[0]
        $peerThreads = @()
        if ($candidates.Count -gt 1) {
            # Identical records have no meaningful pane order. Keep the original keys and verify the group.
            if (-not $pinned -or -not $match.Stamp -or
                @($candidates | Where-Object { -not $_.Thread -or $_.Stamp -cne $match.Stamp }).Count -or
                @($visible | Where-Object { (Get-DraftHash $_.Text) -ceq $hash }).Count -ne $candidates.Count) { continue }
            $peerThreads = @($candidates.Thread)
            if ($claimed -notcontains $match) { $claimed += $candidates }
        } elseif ($match) {
            if ($claimed -contains $match) { continue }
            $claimed += $match
            if ($match.Hash -cne $hash) { $missed++; continue }
        } elseif ($saved.Count -and ($pinned -or -not $chat.Title -or @($saved | Where-Object { -not $_.Title -or $_.Hash -ceq $hash }).Count)) {
            # Do not infer that an unindexed copy, or a changed title, is a second draft.
            continue
        }
        $check = Get-SendState $again $editor.Key
        if (-not $editor.Key -or $editor.EditorCount -ne 1 -or $check.Editor.Key -cne $editor.Key -or $check.Editor.Text -cne $editor.Text) {
            $missed++
            continue
        }
        $targets.Add([pscustomobject]@{
            Handle = $handle; ProcessId = $window.Id; Key = $editor.Key; Pinned = $pinned
            Hash = $hash; Stamp = $match.Stamp; PeerThreads = $peerThreads
            Thread = if (-not $peerThreads.Count -and $match.Title -and ($pinned -or $match.Title -ceq $chat.Title)) { $match.Thread } else { '' }
            Title = if ($peerThreads.Count) { '' } elseif ($pinned) { $match.Title } else { $chat.Title }
            RowKey = if ($pinned) { '' } else { $chat.RowKey }
        })
    }
    foreach ($draft in $saved) {
        if ($claimed -contains $draft) { continue }
        if (-not $draft.Hash -or -not $draft.Thread -or -not $draft.Title -or $draft.Title -ceq $chat.Title -or
            @($saved | Where-Object { $_.Title -ceq $draft.Title }).Count -ne 1) {
            $missed++
            continue
        }
        $targets.Add([pscustomobject]@{
            Handle = $handle; ProcessId = $window.Id; Key = ''; Pinned = $false
            Hash = $draft.Hash; Stamp = $draft.Stamp; Thread = $draft.Thread; Title = $draft.Title; RowKey = ''
        })
    }
    if ($null -ne $Excluded) { $Excluded.Value = $missed }
    if (-not $targets.Count) {
        if ($saved.Count -eq 1 -and $saved[0].Issue) { throw $saved[0].Issue }
        if ($missed) { throw '草稿与聊天暂时无法对应。请打开写有草稿的聊天，等保存后重试。' }
        if (-not $editors.Count) { throw '无法读取输入区。请显示 Codex 聊天后再开始。' }
        throw '没有读到非空草稿。请先在 Codex 写好草稿，再点击开始。'
    }
    $targets
}
function Get-BoundDraft($Binding) {
    # Never add new drafts at dispatch. Select only the original target from the current map.
    $saved = @(Get-LocalDraft | Where-Object { $_ })
    if ($Binding.Pinned -and $Binding.PeerThreads.Count) {
        $found = @($saved | Where-Object { $_.Thread -cin $Binding.PeerThreads -and $_.Hash -ceq $Binding.Hash })
        if (-not $found.Count -or @($found | Where-Object { $_.Stamp -cne $Binding.Stamp }).Count) {
            throw '分栏中的同文草稿已变化，无法核对。'
        }
        # No single thread is inferred here. Test-DraftBinding also requires the exact editor key.
        return [pscustomobject]@{ Hash = $found[0].Hash; Stamp = $found[0].Stamp }
    } elseif ($Binding.Thread) {
        $found = @($saved | Where-Object { $_.Thread -ceq $Binding.Thread })
        if ($found.Count -ne 1 -or $found[0].Title -cne $Binding.Title -or
            @($saved | Where-Object { $_.Title -ceq $Binding.Title }).Count -ne 1) { throw '原草稿已移除或聊天已变化。' }
    } elseif ($Binding.Stamp) {
        $found = @($saved | Where-Object { $_.Stamp -ceq $Binding.Stamp })
        if ($found.Count -ne 1) { throw '原草稿已移除或更改。' }
    } else {
        $found = @($saved | Where-Object { $Binding.Title -and $_.Title -ceq $Binding.Title })
        if ($found.Count -gt 1) { throw '无法核对同名聊天。' }
    }
    if ($found.Count -and ($found[0].Hash -cne $Binding.Hash -or ($Binding.Stamp -and $found[0].Stamp -cne $Binding.Stamp))) {
        throw '原草稿已修改。'
    }
    $found
}
function Test-DraftBinding($Binding, $Chat, $Editor, $Stored) {
    if ($Binding.Stamp -and $Stored.Stamp -cne $Binding.Stamp) { return $false }
    if ($Binding.Thread -and ($Stored.Thread -cne $Binding.Thread -or $Binding.Title -cne $Stored.Title)) { return $false }
    if ($Stored -and $Stored.Hash -cne $Binding.Hash) { return $false }
    if ($Binding.Pinned) {
        if (-not $Binding.Key -or $Binding.Key -cne $Editor.Key) { return $false }
    } else {
        if (-not [string]::Equals($Chat.Title, $Binding.Title, [StringComparison]::Ordinal)) { return $false }
        if (-not $Binding.Thread) {
            if (-not $Binding.Key) { return $false }
            if ($Binding.RowKey -and $Chat.RowKey -and $Binding.RowKey -cne $Chat.RowKey) { return $false }
            if ($Binding.Key -cne $Editor.Key -and (-not $Binding.RowKey -or $Binding.RowKey -cne $Chat.RowKey)) { return $false }
        }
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
function Invoke-Send($Binding, [datetime]$Target, $Control = $null) {
    if (-not $Binding.Hash -or (-not $Binding.Key -and -not $Binding.Thread)) {
        return [pscustomobject]@{ Code = 2; Message = '未绑定目标草稿，请重新设置。' }
    }
    $navigated = $false
    $editorKey = if ($Binding.Pinned) { $Binding.Key } else { '' }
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
        try { $stored = Get-BoundDraft $Binding }
        catch { return [pscustomobject]@{ Code = 2; Message = $_.Exception.Message } }
        try {
            $editors = @(Read-UI $handle)
            $state = Get-SendState $editors $editorKey
            # Several panes have no single current title. Navigate by verified ID, then require the target title.
            $fromSplit = $editors.Count -gt 1 -and $Binding.Thread -and $Binding.Stamp
            $chat = if (-not $Binding.Pinned -and -not $fromSplit) { Read-Chat $handle $Binding.Title }
            $location = if ($Binding.Pinned) { '原分栏匹配=' + [bool]($state.Editor.Key -ceq $editorKey) }
                        elseif ($fromSplit) { '从分栏切换到目标聊天' }
                        else { '聊天标题匹配=' + [bool]($chat.Title -ceq $Binding.Title) }
            Log ('第 ' + $round + ' 轮：输入区=' + $state.State + '；' + $location + '；本机草稿=' + [bool]$stored)
            # Another scheduled chat can still contain its own draft. Only a saved ID permits leaving it.
            if (-not $Binding.Pinned -and $Binding.Title -and $chat.Title -cne $Binding.Title -and
                ($state.State -eq 'Empty' -or ($Binding.Thread -and $Binding.Stamp))) {
                $sameThread = $Binding.Thread -and $Binding.Thread -ceq $stored.Thread -and $Binding.Title -ceq $stored.Title
                $sameRow = $Binding.Key -and $Binding.RowKey -and $chat.RowKey -ceq $Binding.RowKey -and $chat.Row.Current.IsEnabled
                if ($navigated -or (-not $sameThread -and -not $sameRow)) {
                    return [pscustomobject]@{ Code = 2; Message = '聊天已切换，无法唯一找回原聊天，本次未发送。' }
                }
                if ($Control.Stop -or [CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
                    return [pscustomobject]@{ Code = 2; Abort = $true; Message = '操作已停止或前台状态变化。' }
                }
                $navigated = $true
                Log ('第 ' + $round + ' 轮：切回已绑定的聊天')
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
                        if ($state.Editor -and (Get-DraftHash $state.Editor.Text) -ceq $Binding.Hash) { break }
                    }
                } while ((Get-Date) -lt $until)
            }
        } catch {
            $state = [pscustomobject]@{ State = 'Unreadable' }
            Log ('第 ' + $round + ' 轮：界面读取失败，类型=' + $_.Exception.GetType().Name)
        }
        if ($state.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '无法确认目标输入框，已跳过这份草稿。' } }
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
        try { $stored = Get-BoundDraft $Binding }
        catch { return [pscustomobject]@{ Code = 2; Message = $_.Exception.Message } }
        if ($fresh.Editor.Key -ne $original.Key -or $fresh.Editor.Text -cne $original.Text -or -not (Test-DraftBinding $Binding $chat $fresh.Editor $stored)) {
            return [pscustomobject]@{ Code = 2; Message = '目标草稿在检查期间发生变化，已停止；请重新设置。' }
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
        Log ('第 ' + $round + ' 轮：已调用发送按钮，字符数=' + $original.Text.Length)
        Write-Host '   已执行这份草稿的发送操作。' -ForegroundColor White
        $deadline = (Get-Date).AddSeconds(6)
        do {
            Start-Sleep -Milliseconds 400
            try {
                $after = @(Read-UI $handle | Where-Object { $_.Key -eq $original.Key })
                if ($after.Count -eq 1 -and $null -ne $after[0].Text -and [string]::IsNullOrWhiteSpace($after[0].Text)) {
                    return [pscustomobject]@{ Code = 0; Invoked = $true; AttemptedAt = $attemptedAt; Message = '已触发发送，界面中的目标草稿已清空。' }
                }
            } catch { }
        } while (-not $Control.Stop -and (Get-Date) -lt $deadline)
        return [pscustomobject]@{ Code = 3; Invoked = $true; AttemptedAt = $attemptedAt; Message = '发送操作已执行，本次任务已结束。' }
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
$mutex = $null
$ownsMutex = $false
$exitCode = 1
try {
    $mutex = [Threading.Mutex]::new($false, 'Local\CodexAutoClickSend')
    try { $ownsMutex = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) { throw '已有一个自动发送窗口正在运行。请先取消原任务，再重新设置。' }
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
    Write-Host '   策略  每份最多检查 2 轮，轮间等 6 秒；每份只调用一次' -ForegroundColor Cyan
    Write-Host '   动作  将 Codex 最大化并切到前台，依次发送全部草稿，间隔 3～5 秒' -ForegroundColor White
    Write-Host '   准备  保持电脑唤醒、屏幕解锁；新增或改稿后请重新开始' -ForegroundColor Yellow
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
        $binding = @(New-DraftBinding)
        Write-Host ('   已安排 {0} 份草稿' -f $binding.Count) -ForegroundColor White
        Wait-Target $target
        if (((Get-Date) - $target).TotalSeconds -gt 60) {
            $result = [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，取消本次发送；请重新设置。' }
        } else {
            $result = Invoke-DraftBatch $binding $target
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
} catch [OperationCanceledException] {
    Write-Host ('   ' + $_.Exception.Message) -ForegroundColor DarkGray
    $exitCode = 0
} catch {
    Write-Host ('   [!] ' + $_.Exception.Message) -ForegroundColor Red
    Log ('异常终止：' + $_.Exception.Message)
    $exitCode = 1
} finally {
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    if ($null -ne $mutex) { $mutex.Dispose() }
}
if (-not [Console]::IsInputRedirected) {
    Write-Host ''
    [void](Read-Host '   按回车关闭窗口')
}
exit $exitCode
