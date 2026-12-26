
$ErrorActionPreference = 'Stop'
$base = Split-Path $PSScriptRoot -Parent
$body = [IO.File]::ReadAllText((Join-Path $base 'src\codex-send.ps1'), [Text.Encoding]::UTF8)
$gui = [IO.File]::ReadAllText((Join-Path $base 'src\gui-front.ps1'), [Text.Encoding]::UTF8)
$glass = [IO.File]::ReadAllText((Join-Path $base 'src\liquid-glass.cs'), [Text.Encoding]::UTF8)
if (-not $gui.Contains('/* LIQUID_GLASS_SOURCE */') -or -not $glass.Contains('class LiquidGlass')) { throw 'Missing glass renderer.' }
$gui = $gui.Replace('/* LIQUID_GLASS_SOURCE */', $glass.TrimEnd())
[xml]$iconMarkup = [IO.File]::ReadAllText((Join-Path $base 'assets\sender-icon.xaml'), [Text.Encoding]::UTF8)
$gui = $gui.Replace('    <!-- SenderIcon resource inserted by build-sender.ps1. -->', $iconMarkup.DocumentElement.InnerXml)
$gui = $gui.Replace('CODEX_MARK_BASE64', [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $base 'assets\codex-mark.png'))))
$marker = '$mutex = $null'
if (-not $body.Contains($marker)) { throw 'Missing main entry marker.' }
$body = $body.Replace($marker, $gui + [Environment]::NewLine + '$consolePreview = ($env:CX_DRYRUN -eq ''1'')' + [Environment]::NewLine + $marker)
$start = "    try { " + '$Host.UI.RawUI.WindowTitle'
$startIndex = $body.IndexOf($start)
if ($startIndex -lt 0) { throw 'Missing console branch marker.' }
$body = $body.Insert($startIndex, "    if (-not " + '$consolePreview' + ") { " + '$exitCode = Show-SenderWindow' + " } else {" + [Environment]::NewLine)
$end = '} catch [OperationCanceledException] {'
$endIndex = $body.IndexOf($end)
if ($endIndex -lt 0) { throw 'Missing console branch end.' }
$body = $body.Insert($endIndex, '    }' + [Environment]::NewLine)
$body = $body.Replace('if (-not [Console]::IsInputRedirected) {', 'if ($consolePreview -and -not [Console]::IsInputRedirected) {')
$catchLine = "    Write-Host ('   [!] ' + " + '$_.Exception.Message' + ') -ForegroundColor Red'
$guiError = @'
    if ($consolePreview) {
        Write-Host ('   [!] ' + $_.Exception.Message) -ForegroundColor Red
    } else {
        Add-Type -AssemblyName PresentationFramework
        [void][System.Windows.MessageBox]::Show($_.Exception.Message, 'Codex 定时发送', 'OK', 'Error')
    }
'@
if (-not $body.Contains($catchLine)) { throw 'Missing main error handler.' }
$body = $body.Replace($catchLine, $guiError)
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($body, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$header = @'
@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul
set "CX_SELF=%~f0"
powershell.exe -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $raw=[IO.File]::ReadAllText($env:CX_SELF,[Text.Encoding]::UTF8); $section=[regex]::Match($raw,'(?m)^:PSSCRIPT\r?$'); if (-not $section.Success) { throw 'Script section not found.' }; & ([scriptblock]::Create($raw.Substring($section.Index + $section.Length))); exit 1 } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }"
exit /b %errorlevel%

:PSSCRIPT
'@
$full = ($header + [Environment]::NewLine + $body) -replace '\r?\n', [Environment]::NewLine
if ([regex]::Matches($full, "(?<!\r)\n").Count -ne 0) { throw 'Bare LF in launcher.' }
$output = Join-Path $base 'codex全屏自动点击发送.cmd'
[IO.File]::WriteAllText($output, $full, [Text.UTF8Encoding]::new($false))
[pscustomobject]@{ Output = $output; Bytes = (Get-Item -LiteralPath $output).Length }
