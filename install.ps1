$ErrorActionPreference = 'Stop'

function Install-CodexAutoSend([string]$PackageRoot, [string]$AppDataRoot, [string]$DesktopPath) {
    foreach ($value in @($PackageRoot, $AppDataRoot, $DesktopPath)) {
        if ([string]::IsNullOrWhiteSpace($value)) { throw '无法确定安装目录或真实桌面路径。' }
    }
    $package = [IO.Path]::GetFullPath($PackageRoot)
    $appData = [IO.Path]::GetFullPath($AppDataRoot)
    $desktop = [IO.Path]::GetFullPath($DesktopPath)
    $installDir = [IO.Path]::GetFullPath((Join-Path $appData 'CodexAutoSend'))
    if (-not $installDir.StartsWith($appData.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw '安装目录超出当前用户的应用数据目录。'
    }
    $runtimeSource = Join-Path $package 'codex全屏自动点击发送.cmd'
    $iconSource = Join-Path $package 'assets\codex-auto-send.ico'
    if (-not (Test-Path -LiteralPath $runtimeSource -PathType Leaf) -or -not (Test-Path -LiteralPath $iconSource -PathType Leaf)) {
        throw '安装文件不完整。请先完整解压 ZIP，再双击「安装.cmd」。'
    }

    $runtimeBytes = [IO.File]::ReadAllBytes($runtimeSource)
    $iconBytes = [IO.File]::ReadAllBytes($iconSource)
    $runtimeHash = (Get-FileHash -LiteralPath $runtimeSource -Algorithm SHA256).Hash
    $iconHash = (Get-FileHash -LiteralPath $iconSource -Algorithm SHA256).Hash
    $runtime = Join-Path $installDir 'codex全屏自动点击发送.cmd'
    $icon = Join-Path $installDir 'codex-auto-send.ico'
    $shortcutPath = Join-Path $desktop 'codex全屏自动点击发送.lnk'
    [void][IO.Directory]::CreateDirectory($installDir)
    [void][IO.Directory]::CreateDirectory($desktop)
    $directory = Get-Item -LiteralPath $installDir -Force
    $directory.Attributes = $directory.Attributes -bor [IO.FileAttributes]::Hidden
    [IO.File]::WriteAllBytes($runtime, $runtimeBytes)
    [IO.File]::WriteAllBytes($icon, $iconBytes)
    if ((Get-FileHash -LiteralPath $runtime -Algorithm SHA256).Hash -ne $runtimeHash -or
        (Get-FileHash -LiteralPath $icon -Algorithm SHA256).Hash -ne $iconHash) {
        throw '安装文件写入校验失败，请重试。'
    }

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $shortcut.Arguments = '/d /s /c ""' + $runtime + '""'
    $shortcut.WorkingDirectory = $installDir
    $shortcut.IconLocation = $icon + ',0'
    $shortcut.Description = 'Codex 定时发送'
    $shortcut.WindowStyle = 7
    $shortcut.Save()
    $saved = $shell.CreateShortcut($shortcutPath)
    if ($saved.TargetPath -ne $shortcut.TargetPath -or $saved.Arguments -ne $shortcut.Arguments -or
        $saved.IconLocation -ne ($icon + ',0') -or $saved.WorkingDirectory -ne $installDir) {
        throw '桌面快捷方式校验失败，请重试。'
    }

    if (-not ('CodexAutoSendInstallerNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CodexAutoSendInstallerNative {
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern void SHChangeNotify(uint change, uint flags, string item, IntPtr other);
}
'@
    }
    [CodexAutoSendInstallerNative]::SHChangeNotify(0x00002000, 0x0005, $shortcutPath, [IntPtr]::Zero)
    [CodexAutoSendInstallerNative]::SHChangeNotify(0x00001000, 0x0005, $desktop, [IntPtr]::Zero)
    return [pscustomobject]@{
        InstallDir = $installDir
        Runtime = $runtime
        Icon = $icon
        Shortcut = $shortcutPath
    }
}

try {
    $desktopPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
    $result = Install-CodexAutoSend $PSScriptRoot $env:LOCALAPPDATA $desktopPath
    Write-Host ''
    Write-Host '  安装完成。' -ForegroundColor Green
    Write-Host ('  安装目录：' + $result.InstallDir)
    Write-Host ('  桌面入口：' + $result.Shortcut)
    Write-Host ''
    Write-Host '  双击桌面「codex全屏自动点击发送」设置发送时间。'
    Write-Host '  安装没有启动倒计时，也没有发送任何消息。' -ForegroundColor DarkGray
    exit 0
} catch {
    Write-Host ('  安装失败：' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
