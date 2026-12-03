param([string]$ScratchRoot = (Join-Path $env:TEMP ('codex-auto-send-install-test-' + [guid]::NewGuid().ToString('N'))))
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$ScratchRoot = Join-Path ([IO.Path]::GetFullPath($ScratchRoot)) ([guid]::NewGuid().ToString('N'))
$script:checks = 0
function Assert-Equal($Actual, $Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw ($Name + ': expected [' + $Expected + '], got [' + $Actual + ']') }
    $script:checks++
}
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'install.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Install-CodexAutoSend' }, $true)
if (-not $definition) { throw 'Installer function missing.' }
. ([scriptblock]::Create($definition.Extent.Text))

# Every installation target below is a disposable test directory, never the real desktop or app data.
$package = Join-Path $ScratchRoot "解压 目录 ' & !"
$appData = Join-Path $ScratchRoot "应用 数据 ' & !"
$desktop = Join-Path $ScratchRoot "重定向 桌面 ' & !"
[void][IO.Directory]::CreateDirectory((Join-Path $package 'assets'))
[void][IO.Directory]::CreateDirectory($desktop)
$missingRejected = $false
try { Install-CodexAutoSend $package $appData $desktop | Out-Null } catch { $missingRejected = $_.Exception.Message.Contains('解压 ZIP') }
Assert-Equal $missingRejected $true 'Missing ZIP contents rejected clearly'
Assert-Equal (Test-Path -LiteralPath (Join-Path $appData 'CodexAutoSend')) $false 'Incomplete package cannot create an installation'

$payloadName = 'codex全屏自动点击发送.cmd'
$source = Join-Path $package $payloadName
$iconSource = Join-Path $package 'assets\codex-auto-send.ico'
$fixture = "@echo off" + [Environment]::NewLine + 'echo unexpectedly-started>"%~dp0unexpectedly-started.txt"' + [Environment]::NewLine
[IO.File]::WriteAllText($source, $fixture, [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllBytes($iconSource, [IO.File]::ReadAllBytes((Join-Path $repo 'assets\codex-auto-send.ico')))
$sourceHash = (Get-FileHash -LiteralPath $source).Hash
$iconHash = (Get-FileHash -LiteralPath $iconSource).Hash
$foreignDesktop = Join-Path $desktop '其他项目.txt'
[IO.File]::WriteAllText($foreignDesktop, 'keep', [Text.UTF8Encoding]::new($false))
$result = Install-CodexAutoSend $package $appData $desktop
Assert-Equal (Get-FileHash -LiteralPath $result.Runtime).Hash $sourceHash 'First install preserves runtime bytes'
Assert-Equal (Get-FileHash -LiteralPath $result.Icon).Hash $iconHash 'First install preserves ICO bytes'
Assert-Equal (Test-Path -LiteralPath $result.Shortcut) $true 'Shortcut created on supplied redirected desktop'
Assert-Equal (Test-Path -LiteralPath (Join-Path $result.InstallDir 'unexpectedly-started.txt')) $false 'Installation cannot start runtime'
Assert-Equal (Test-Path -LiteralPath (Join-Path $package 'unexpectedly-started.txt')) $false 'Installation cannot start source runtime'
Assert-Equal ([bool]((Get-Item -LiteralPath $result.InstallDir -Force).Attributes -band [IO.FileAttributes]::Hidden)) $true 'Support folder hidden'
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($result.Shortcut)
Assert-Equal $link.TargetPath (Join-Path $env:SystemRoot 'System32\cmd.exe') 'Shortcut targets built-in cmd'
Assert-Equal $link.Arguments ('/d /s /c ""' + $result.Runtime + '""') 'Shortcut quotes Chinese and shell-special path'
Assert-Equal $link.WorkingDirectory $result.InstallDir 'Shortcut working directory'
Assert-Equal $link.IconLocation ($result.Icon + ',0') 'Shortcut uses installed custom icon'
Assert-Equal $link.WindowStyle 7 'Shortcut minimizes console'

$foreignSupport = Join-Path $result.InstallDir 'keep.txt'
[IO.File]::WriteAllText($foreignSupport, 'keep', [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($result.Runtime, 'old runtime', [Text.UTF8Encoding]::new($false))
$again = Install-CodexAutoSend $package $appData $desktop
Assert-Equal $again.Shortcut $result.Shortcut 'Repeated installation reuses shortcut name'
Assert-Equal @(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk' -File).Count 1 'Repeated installation creates no duplicate shortcut'
Assert-Equal (Get-FileHash -LiteralPath $again.Runtime).Hash $sourceHash 'Repeated installation replaces runtime'
Assert-Equal (Get-FileHash -LiteralPath $again.Icon).Hash $iconHash 'Repeated installation preserves icon'
Assert-Equal ([IO.File]::ReadAllText($foreignSupport)) 'keep' 'Repeated installation preserves unrelated support files'
Assert-Equal ([IO.File]::ReadAllText($foreignDesktop)) 'keep' 'Repeated installation preserves unrelated desktop files'
Assert-Equal (Get-FileHash -LiteralPath $source).Hash $sourceHash 'Source package remains unchanged'
Assert-Equal @(Get-ChildItem -LiteralPath $again.InstallDir -Filter '*.bak' -File -Force).Count 0 'No backups created'
Assert-Equal (Test-Path -LiteralPath (Join-Path $again.InstallDir 'unexpectedly-started.txt')) $false 'Repeated installation cannot start runtime'
$incomplete = Join-Path $ScratchRoot "未解压 安装 ' & !"
[void][IO.Directory]::CreateDirectory($incomplete)
foreach ($name in @('安装.cmd', 'install.ps1')) {
    [IO.File]::WriteAllBytes((Join-Path $incomplete $name), [IO.File]::ReadAllBytes((Join-Path $repo $name)))
}
$info = [Diagnostics.ProcessStartInfo]::new()
$info.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
$info.Arguments = '/d /s /c ""' + (Join-Path $incomplete '安装.cmd') + '""'
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
$info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
$info.EnvironmentVariables['LOCALAPPDATA'] = Join-Path $ScratchRoot 'wrapper appdata'
$process = [Diagnostics.Process]::new()
$process.StartInfo = $info
try {
    [void]$process.Start()
    $outputTask = $process.StandardOutput.ReadToEndAsync()
    $errorTask = $process.StandardError.ReadToEndAsync()
    $process.StandardInput.WriteLine()
    $process.StandardInput.Close()
    if (-not $process.WaitForExit(10000)) { $process.Kill(); throw 'Incomplete-package CMD test timed out.' }
    $output = $outputTask.GetAwaiter().GetResult()
    Assert-Equal $process.ExitCode 1 'Real CMD entry preserves installation failure code'
    Assert-Equal ($output.Contains('请先完整解压 ZIP')) $true 'Real CMD entry keeps Chinese diagnostic readable'
    Assert-Equal (Test-Path -LiteralPath (Join-Path $info.EnvironmentVariables['LOCALAPPDATA'] 'CodexAutoSend')) $false 'Incomplete CMD installation writes no runtime'
} finally { $process.Dispose() }
Write-Host ('PASS: {0} isolated installation checks; no real desktop/app-data changes or runtime launch.' -f $script:checks)
