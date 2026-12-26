param([string]$ScratchRoot = (Join-Path $PSScriptRoot ('.tmp\package-' + [guid]::NewGuid().ToString('N'))))
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
$tokens=$null
$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'install.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw($errors|Out-String)}
$definition=$ast.Find({param($n)$n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Install-CodexAutoSend'},$true)
. ([scriptblock]::Create($definition.Extent.Text))
$appData=Join-Path $ScratchRoot "应用 数据 ' & !"
$desktop=Join-Path $ScratchRoot "重定向 桌面 ' & !"
$installation=Install-CodexAutoSend $repo $appData $desktop
if((Get-FileHash -LiteralPath $installation.Runtime).Hash -ne (Get-FileHash -LiteralPath (Join-Path $repo 'codex全屏自动点击发送.cmd')).Hash){throw 'Installed package runtime differs'}
$ErrorActionPreference='Stop'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing
$link=$installation.Shortcut
$info=[Diagnostics.ProcessStartInfo]::new()
$info.FileName=$link
$info.UseShellExecute=$true
$process=[Diagnostics.Process]::Start($info)
if($null -eq $process){throw 'Shortcut did not return a launch process'}
$child=$null
$window=$null
try {
    $limit=(Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 200
        foreach($item in @(Get-CimInstance Win32_Process -OperationTimeoutSec 3 -Property Name,ProcessId -Filter ('ParentProcessId='+$process.Id) | Where-Object Name -eq 'powershell.exe')){
            $candidate=Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue
            if($candidate -and $candidate.MainWindowHandle -ne 0 -and $candidate.MainWindowTitle -eq 'Codex 定时发送'){$child=$candidate; break}
        }
    }while(-not $child -and (Get-Date) -lt $limit -and -not $process.HasExited)
    if(-not $child){throw 'Desktop shortcut did not open the sender window'}
    $ae=[System.Windows.Automation.AutomationElement]
    $window=$ae::FromHandle($child.MainWindowHandle)
    $controls=$window.FindAll([System.Windows.Automation.TreeScope]::Descendants,[System.Windows.Automation.Condition]::TrueCondition)
    $names=@($controls | Where-Object { -not $_.Current.IsOffscreen } | ForEach-Object {$_.Current.Name})
    if ((('等待设置时间' -notin $names) -and ('后台读取额度中' -notin $names)) -or '取消' -notin $names){throw 'Unexpected GUI state'}
    if ('到点依次发送各聊天的最新草稿。' -notin $names -or '重新填写' -in $names){throw 'Wrong sender version or unexpected active countdown'}
    $pattern=$window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern)
    if($pattern.Current.WindowVisualState -ne [System.Windows.Automation.WindowVisualState]::Normal){throw 'Shortcut opened a minimized or maximized GUI unexpectedly'}
    $pattern.Close()
    $window=$null
    if(-not $process.WaitForExit(5000)){throw 'Owned shortcut test did not close cleanly'}
    if($process.ExitCode -ne 0){throw 'Shortcut launch returned failure'}
    $ownedCli = @(Get-CimInstance Win32_Process -OperationTimeoutSec 3 -Property Name,CommandLine -Filter ('ParentProcessId=' + $child.Id) |
        Where-Object { $_.Name -eq 'codex.exe' -and $_.CommandLine -like '*app-server --stdio*' })
    if ($ownedCli.Count) { throw 'Closing during quota loading leaked an owned CLI process' }
    'PASS: actual desktop shortcut opened normal-sized GUI in Loading/Idle and closed cleanly with no owned CLI left; no countdown or send.'
} finally {
    if($window){try{$window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()}catch{}}
    if(-not $process.HasExited){
        if($child -and -not $child.HasExited){Stop-Process -Id $child.Id -ErrorAction SilentlyContinue}
        if(-not $process.WaitForExit(1500)){$process.Kill()}
    }
    $process.Dispose()
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DesktopSenderIcon {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct FILEINFO {
        public IntPtr Icon;
        public int Index;
        public uint Attributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=260)] public string DisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=80)] public string TypeName;
    }
    [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr SHGetFileInfo(string path, uint attributes, out FILEINFO info, uint size, uint flags);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
}
'@
$fileInfo=[DesktopSenderIcon+FILEINFO]::new()
$result=[DesktopSenderIcon]::SHGetFileInfo($link,0,[ref]$fileInfo,[Runtime.InteropServices.Marshal]::SizeOf($fileInfo),0x100)
if($result -eq [IntPtr]::Zero -or $fileInfo.Icon -eq [IntPtr]::Zero){throw 'Windows shell could not resolve desktop icon'}
try{
    $icon=[Drawing.Icon]::FromHandle($fileInfo.Icon)
    $bitmap=$icon.ToBitmap()
    try{
        $purple=0
        $mint=0
        for($y=0;$y -lt $bitmap.Height;$y++){
            for($x=0;$x -lt $bitmap.Width;$x++){
                $pixel=$bitmap.GetPixel($x,$y)
                if($pixel.A -gt 128 -and $pixel.R -gt 90 -and $pixel.B -gt ($pixel.R+20) -and $pixel.B -gt ($pixel.G+20)){$purple++}
                if($pixel.A -gt 128 -and $pixel.G -gt 120 -and $pixel.G -gt ($pixel.R+25) -and $pixel.B -gt ($pixel.R+15)){$mint++}
            }
        }
        if($purple -lt 5 -or $mint -lt 2){throw 'Windows returned a generic icon instead of the custom artwork'}
        [pscustomobject]@{ShellIconWidth=$bitmap.Width;ShellIconHeight=$bitmap.Height;PurplePixels=$purple;MintPixels=$mint}
    }finally{$bitmap.Dispose()}
}finally{[void][DesktopSenderIcon]::DestroyIcon($fileInfo.Icon)}
