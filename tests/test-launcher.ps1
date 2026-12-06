param([string]$LauncherPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'codex全屏自动点击发送.cmd'))
$ErrorActionPreference = 'Stop'
$script:checks = 0
$testTempRoot = Join-Path (Join-Path $PSScriptRoot '.tmp') ('launcher-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testTempRoot)
function Assert-True([bool]$Value, [string]$Name) {
    if (-not $Value) { throw $Name }
    $script:checks++
}
function Start-Launcher([string]$Path) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $info.Arguments = '/d /s /c ""{0}""' -f $Path
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $info.EnvironmentVariables['CX_DRYRUN'] = '1'
    $info.EnvironmentVariables['TEMP'] = $testTempRoot
    $info.EnvironmentVariables['TMP'] = $testTempRoot
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $info
    [void]$process.Start()
    [pscustomobject]@{
        Process = $process
        OutTask = $process.StandardOutput.ReadToEndAsync()
        ErrorTask = $process.StandardError.ReadToEndAsync()
    }
}
function Complete-Launcher($Run, [string]$InputText) {
    try {
        try {
            $Run.Process.StandardInput.Write($InputText)
            $Run.Process.StandardInput.Close()
        } catch {
            if (-not $Run.Process.HasExited) { throw }
        }
        if (-not $Run.Process.WaitForExit(10000)) {
            & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $Run.Process.Id /T /F | Out-Null
            throw ('Owned test process timed out: PID ' + $Run.Process.Id)
        }
        $out = $Run.OutTask.GetAwaiter().GetResult()
        $err = $Run.ErrorTask.GetAwaiter().GetResult()
        [pscustomobject]@{ Code = $Run.Process.ExitCode; Output = $out; Error = $err }
    } finally { $Run.Process.Dispose() }
}
function Check-Preview($Result, [string]$Name) {
    Assert-True ($Result.Code -eq 0) ($Name + ' exit code: ' + $Result.Code + ' ' + $Result.Error)
    Assert-True ($Result.Output.Contains('[DRYRUN]')) ($Name + ' no dry-run completion: ' + $Result.Output)
    Assert-True ($Result.Output.Contains('目标时间')) ($Name + ' Chinese output or schedule missing')
}

$now = Get-Date
$validDay = [Math]::Min($now.Day + 1, [datetime]::DaysInMonth($now.Year, $now.Month))
$valid = "$validDay" + [Environment]::NewLine + '04:00' + [Environment]::NewLine + [Environment]::NewLine

$result = Complete-Launcher (Start-Launcher $LauncherPath) $valid
Check-Preview $result 'Numeric date'

$result = Complete-Launcher (Start-Launcher $LauncherPath) ([Environment]::NewLine * 3)
Assert-True ($result.Code -eq 0 -and $result.Output.Contains('未读到额度倒计时') -and -not $result.Output.Contains('[DRYRUN]')) 'Missing quota does not invent a default or arm a timer'

$invalidDay = '99' + [Environment]::NewLine + '04:00' + [Environment]::NewLine + $valid
$result = Complete-Launcher (Start-Launcher $LauncherPath) $invalidDay
Check-Preview $result 'Invalid day then retry'
Assert-True (($result.Output | Select-String -Pattern '输入【日】' -AllMatches).Matches.Count -eq 2) 'Invalid day did not reprompt'

$invalidTime = "$validDay" + [Environment]::NewLine + '25:00' + [Environment]::NewLine + $valid
$result = Complete-Launcher (Start-Launcher $LauncherPath) $invalidTime
Check-Preview $result 'Invalid time then retry'
Assert-True (($result.Output | Select-String -Pattern '输入【日】' -AllMatches).Matches.Count -eq 2) 'Invalid time did not reprompt'

$result = Complete-Launcher (Start-Launcher $LauncherPath) ('q' + [Environment]::NewLine)
Assert-True ($result.Code -eq 0 -and $result.Output.Contains('取消') -and -not $result.Output.Contains('[DRYRUN]')) 'q did not cancel before scheduling'

$result = Complete-Launcher (Start-Launcher $LauncherPath) ''
Assert-True ($result.Code -eq 0 -and $result.Output.Contains('输入已结束') -and -not $result.Output.Contains('[DRYRUN]')) 'EOF armed a schedule'

$specialDirectory = Join-Path $testTempRoot "中文 path ' & !"
[void][IO.Directory]::CreateDirectory($specialDirectory)
$specialLauncher = Join-Path $specialDirectory "click ' & !.cmd"
Copy-Item -LiteralPath $LauncherPath -Destination $specialLauncher -Force
$result = Complete-Launcher (Start-Launcher $specialLauncher) $valid
Check-Preview $result 'Special path'

$brokenLauncher = Join-Path $specialDirectory 'broken.cmd'
$raw = [IO.File]::ReadAllText($LauncherPath, [Text.Encoding]::UTF8)
$raw = [regex]::Replace($raw, '(?m)^:PSSCRIPT\r?$', ':BROKEN')
[IO.File]::WriteAllText($brokenLauncher, $raw, [Text.UTF8Encoding]::new($false))
$result = Complete-Launcher (Start-Launcher $brokenLauncher) ''
Assert-True ($result.Code -ne 0 -and $result.Output.Contains('Script section not found.')) 'Broken marker failure did not propagate'

$first = Start-Launcher $LauncherPath
$firstCompleted = $false
try {
    $probe = [Threading.Mutex]::new($false, 'Local\CodexAutoClickSend')
    try {
        $held = $false
        $deadline = (Get-Date).AddSeconds(5)
        do {
            $acquired = $probe.WaitOne(0)
            if ($acquired) { $probe.ReleaseMutex(); Start-Sleep -Milliseconds 100 }
            else { $held = $true; break }
        } while ((Get-Date) -lt $deadline)
        Assert-True $held 'First launcher did not acquire its singleton mutex'
    } finally { $probe.Dispose() }
    $second = Complete-Launcher (Start-Launcher $LauncherPath) ('q' + [Environment]::NewLine)
    Assert-True ($second.Code -ne 0 -and $second.Output.Contains('已有一个自动发送窗口')) 'Duplicate launcher was not rejected'
    $firstResult = Complete-Launcher $first ('q' + [Environment]::NewLine)
    $firstCompleted = $true
    Assert-True ($firstResult.Code -eq 0 -and $firstResult.Output.Contains('取消')) 'Original launcher could not cancel'
} finally {
    if (-not $firstCompleted -and -not $first.Process.HasExited) {
        & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $first.Process.Id /T /F | Out-Null
        $first.Process.Dispose()
    }
}
[Console]::WriteLine(('PASS: {0} real CMD entry checks; all child processes forced CX_DRYRUN=1.' -f $script:checks))
