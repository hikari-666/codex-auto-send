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
function ConvertFrom-QuotaCountdown([string]$Text) {
    $value = $Text.Trim()
    if ($value -notmatch '(?i)^(?:resets?\s+(?:in|now)\b|.*重置)') { return $null }
    if ($value -match '(?i)^resets?\s+now$|^(?:现在|立即)重置$') { return 0 }
    $tokens = [regex]::Matches($value, '(?i)(?<n>[0-9]+)\s*(?<u>days?|d|天|hours?|hrs?|h|小时|minutes?|mins?|m|分钟|分|seconds?|secs?|s|秒)(?![a-z])')
    if ($tokens.Count -eq 0) { return $null }
    $seconds = 0.0
    foreach ($token in $tokens) {
        $number = [double]$token.Groups['n'].Value
        $unit = $token.Groups['u'].Value
        if ($unit -match '(?i)^(d|天)') { $seconds += $number * 86400 }
        elseif ($unit -match '(?i)^(h|小时)') { $seconds += $number * 3600 }
        elseif ($unit -match '(?i)^(m|分)') { $seconds += $number * 60 }
        else { $seconds += $number }
    }
    $rest = [regex]::Replace($value, '(?i)([0-9]+)\s*(days?|d|天|hours?|hrs?|h|小时|minutes?|mins?|m|分钟|分|seconds?|secs?|s|秒)(?![a-z])', '')
    $rest = $rest -replace '(?i)^resets?\s+in\s*|将在|距离|还有|剩余|还需|重置|之后|以后|后|[，、,\s]',''
    if ($rest -or $seconds -gt 366 * 86400) { return $null }
    return [int][math]::Ceiling($seconds / 60)
}
function Select-QuotaRows([object[]]$Rows) {
    $blocked = @($Rows | Where-Object Exhausted)
    if ($blocked.Count -gt 0) { return $blocked }
    return $Rows | Where-Object Label -eq '5 小时额度'
}
function Get-CodexQuota {
    $opened = $false
    $cursorSaved = $false
    $windowElement = $null
    try {
        Initialize-Automation
        if ([CodexSendNative]::Locked()) { return $null }
        $window = Get-CodexWindow
        if (-not $window -or -not (Focus-Codex $window.MainWindowHandle)) { return $null }
        $ae = [System.Windows.Automation.AutomationElement]
        $scope = [System.Windows.Automation.TreeScope]::Descendants
        $windowElement = $ae::FromHandle($window.MainWindowHandle)
        $buttonType = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
        $button = @($windowElement.FindAll($scope, $buttonType) | Where-Object { $_.Current.Name -in @('用量', 'Usage') -and -not $_.Current.IsOffscreen }) | Select-Object -First 1
        if (-not $button) { return $null }
        $menuType = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Menu)
        $findMenu = {
            @($windowElement.FindAll($scope, $menuType) | Where-Object { $_.Current.Name -in @('用量', 'Usage') -and -not $_.Current.IsOffscreen }) | Select-Object -First 1
        }
        $menu = & $findMenu
        if (-not $menu) {
            $button.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
            $opened = $true
            for ($wait = 0; $wait -lt 15; $wait++) {
                Start-Sleep -Milliseconds 100
                $menu = & $findMenu
                if ($menu) { break }
            }
        }
        if (-not $menu) { return $null }
        $rows = @()
        foreach ($element in $menu.FindAll($scope, [System.Windows.Automation.Condition]::TrueCondition)) {
            $name = $element.Current.Name
            if ($element.Current.ControlType -ne [System.Windows.Automation.ControlType]::MenuItem) { continue }
            $label = if ($name -match '(?i)^5[- ]hour limit|^5\s*小时|^五小时') { '5 小时额度' }
                     elseif ($name -match '(?i)^weekly limit|^每周|^周额度|^周限额') { '周额度' }
                     else { continue }
            if ($name -notmatch '([0-9]+(?:\.[0-9]+)?)\s*%') { continue }
            $percent = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
            if ($percent -lt 0 -or $percent -gt 100) { continue }
            if ($name -match '(?i)left|remaining|剩余|可用') { $exhausted = ($percent -eq 0) }
            elseif ($name -match '(?i)used|已用|已使用') { $exhausted = ($percent -eq 100) }
            else { continue }
            $rows += [pscustomobject]@{ Element = $element; Label = $label; Exhausted = $exhausted }
        }
        $selected = @(Select-QuotaRows $rows)
        if ($selected.Count -eq 0) { return $null }
        $cursor = [CodexSendNative+Point]::new()
        $cursorSaved = [CodexSendNative]::GetPhysicalCursorPos([ref]$cursor)
        if (-not $cursorSaved) { return $null }
        $resets = @()
        $tipCondition = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::ToolTip)
        foreach ($row in $selected) {
            if ([CodexSendNative]::GetForegroundWindow() -ne $window.MainWindowHandle) { return $null }
            $rectangle = $row.Element.Current.BoundingRectangle
            if ($rectangle.Width -le 0 -or $rectangle.Height -le 0) { return $null }
            [void][CodexSendNative]::SetPhysicalCursorPos([int]($rectangle.X + $rectangle.Width / 2), [int]($rectangle.Y + $rectangle.Height / 2))
            Start-Sleep -Milliseconds 650
            $minutes = $null
            for ($wait = 0; $wait -lt 8; $wait++) {
                $tips = @($windowElement.FindAll($scope, $tipCondition) | Where-Object { -not $_.Current.IsOffscreen })
                if ($tips.Count -eq 1) { $minutes = ConvertFrom-QuotaCountdown $tips[0].Current.Name }
                if ($null -ne $minutes) { break }
                Start-Sleep -Milliseconds 100
            }
            if ($null -eq $minutes) { return $null }
            $resets += [pscustomobject]@{ ResetAt = (Get-Date).AddMinutes($minutes); Label = $row.Label }
        }
        return $resets | Sort-Object ResetAt -Descending | Select-Object -First 1
    } catch { return $null }
    finally {
        if ($cursorSaved) { [void][CodexSendNative]::SetPhysicalCursorPos($cursor.X, $cursor.Y) }
        if ($opened -and $windowElement) {
            try {
                $freshButton = @($windowElement.FindAll($scope, $buttonType) | Where-Object { $_.Current.Name -in @('用量', 'Usage') }) | Select-Object -First 1
                $freshButton.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
            } catch { }
        }
    }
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
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern bool GetPhysicalCursorPos(out Point point);
    [DllImport("user32.dll")] public static extern bool SetPhysicalCursorPos(int x, int y);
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
        $text = $null
        try { $text = $composer.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value }
        catch {
            try { $text = $composer.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1) }
            catch { }
        }
        $buttons = @()
        $busy = $false
        foreach ($element in $container.FindAll($scope, $buttonCondition)) {
            $buttonState = $element.Current
            if ($buttonState.IsOffscreen) { continue }
            if ($buttonState.Name -in @('发送', 'Send', '发送消息', 'Send message')) { $buttons += $element }
            if ($buttonState.Name -in @('停止', '停止生成', 'Stop', 'Stop generating', '中断', 'Interrupt')) { $busy = $true }
        }
        $button = if ($buttons.Count -eq 1) { $buttons[0] } else { $null }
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
function Invoke-Send {
    for ($round = 1; $round -le $MAX_ATTEMPTS; $round++) {
        if ($round -gt 1) {
            Write-Host ('   等待 {0} 秒后检查第 {1} 轮…' -f $RETRY_SECONDS, $round) -ForegroundColor DarkGray
            Start-Sleep -Seconds $RETRY_SECONDS
        }
        Write-Host ('   [{0:HH:mm:ss}]  第 {1} / {2} 轮' -f (Get-Date), $round, $MAX_ATTEMPTS) -ForegroundColor Cyan
        if ([CodexSendNative]::Locked()) { return [pscustomobject]@{ Code = 2; Message = '桌面已锁定，已停止；解锁后请重新设置。' } }
        $window = Get-CodexWindow
        if (-not $window) {
            Write-Host '   未找到 Codex 窗口。' -ForegroundColor Yellow
            Log ('第 ' + $round + ' 轮：未找到 Codex 窗口')
            continue
        }
        $handle = $window.MainWindowHandle
        if ([CodexSendNative]::IsIconic($handle)) {
            if (-not (Focus-Codex $handle)) {
                Write-Host '   未能恢复并前置最小化的 Codex，本轮未发送。' -ForegroundColor Yellow
                Log ('第 ' + $round + ' 轮：最小化恢复失败')
                continue
            }
        }
        try { $state = Get-SendState @(Read-UI $handle) }
        catch { $state = [pscustomobject]@{ State = 'Unreadable' } }
        if ($state.State -eq 'Empty') { return [pscustomobject]@{ Code = 0; Message = '没有待发送草稿，本次未发送。' } }
        if ($state.State -eq 'Ambiguous') { return [pscustomobject]@{ Code = 2; Message = '多个聊天中有草稿。请只保留目标草稿后重新设置。' } }
        if ($state.State -ne 'Ready') {
            Write-Host '   输入区暂时不可读、按钮不可用或正在运行；本轮未发送。' -ForegroundColor Yellow
            Log ('第 ' + $round + ' 轮：' + $state.State + '，未调用发送')
            continue
        }
        $original = $state.Editor
        if (-not (Focus-Codex $handle)) {
            Write-Host '   未能确认 Codex 已最大化并处于前台，本轮未发送。' -ForegroundColor Yellow
            Log ('第 ' + $round + ' 轮：前台核验失败')
            continue
        }
        try { $fresh = Get-SendState @(Read-UI $handle) }
        catch { $fresh = [pscustomobject]@{ State = 'Unreadable' } }
        if ($fresh.State -ne 'Ready') {
            Write-Host '   界面状态发生变化，本轮未发送。' -ForegroundColor Yellow
            continue
        }
        if ($fresh.Editor.Key -ne $original.Key -or $fresh.Editor.Text -cne $original.Text) {
            return [pscustomobject]@{ Code = 2; Message = '目标草稿在检查期间发生变化，已停止；请重新设置。' }
        }
        $pattern = $null
        if (-not $fresh.Editor.Button.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
            return [pscustomobject]@{ Code = 2; Message = '发送按钮不支持安全调用，本次未发送。' }
        }
        if ([CodexSendNative]::Locked() -or [CodexSendNative]::GetForegroundWindow() -ne $handle -or -not [CodexSendNative]::IsZoomed($handle)) {
            return [pscustomobject]@{ Code = 2; Message = '前台或桌面状态变化，本次未发送。' }
        }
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
    return [pscustomobject]@{ Code = 2; Message = '两轮检查均未满足发送条件，本次未发送。' }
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
        Wait-Target $target
        if (((Get-Date) - $target).TotalSeconds -gt 60) {
            $result = [pscustomobject]@{ Code = 2; Message = '已错过目标时间超过 60 秒，取消本次发送；请重新设置。' }
        } else {
            Initialize-Automation
            $result = Invoke-Send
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
