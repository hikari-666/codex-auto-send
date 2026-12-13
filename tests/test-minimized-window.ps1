param([switch]$Live)
$ErrorActionPreference='Stop'
if(-not $Live){Write-Host 'SKIP: minimized-window desktop check requires -Live; no window changed.';return}
$source=Join-Path (Split-Path $PSScriptRoot -Parent) 'src\codex-send.ps1'
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw($errors|Out-String)}
foreach($node in $ast.FindAll({param($n)$n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$true)){. ([scriptblock]::Create($node.Extent.Text))}
Initialize-Automation
$window=Get-CodexWindow
if(-not $window){throw 'Open the Codex desktop app before this live window-only check.'}
$handle=$window.MainWindowHandle
$wasMinimized=[CodexSendNative]::IsIconic($handle)
$wasMaximized=[CodexSendNative]::IsZoomed($handle)
$script:reads=0
# The real draft reader is replaced; this live test can only return an empty synthetic editor.
function Read-UI([IntPtr]$Handle){
    if([CodexSendNative]::IsIconic($Handle) -or -not [CodexSendNative]::IsZoomed($Handle) -or [CodexSendNative]::GetForegroundWindow() -ne $Handle){throw 'Draft inspection started before restore/maximize/foreground completed.'}
    $script:reads++
    [pscustomobject]@{Text='';EditorCount=1;Key='test';ButtonCount=0;Enabled=$false;Busy=$false}
}
function Get-LocalDraft { return $null }
function Open-BoundThread { throw 'No navigation in a window-only test' }
function Read-Chat { [pscustomobject]@{Title='mock';RowKey=''} }
function Log($Message){}
$MAX_ATTEMPTS=1
$RETRY_SECONDS=6
try{
    [void][CodexSendNative]::ShowWindow($handle,6)
    Start-Sleep -Milliseconds 150
    if(-not [CodexSendNative]::IsIconic($handle)){throw 'Original minimized condition not reached.'}
    $binding=[pscustomobject]@{Handle=$handle;ProcessId=$window.Id;Key='test';Hash='unmatchable';Title='mock';RowKey=''}
    $result=Invoke-Send $binding (Get-Date)
    if($result.Code -ne 2 -or $result.Invoked -or $result.Message -notmatch '未读到已绑定的草稿' -or $script:reads -ne 1 -or [CodexSendNative]::IsIconic($handle) -or -not [CodexSendNative]::IsZoomed($handle) -or [CodexSendNative]::GetForegroundWindow() -ne $handle){throw 'Live minimized-window regression failed.'}
    Write-Host 'PASS: real Codex minimized, then restored/maximized/foreground before synthetic empty editor inspection; real drafts were not read or sent.'
}finally{
    if($wasMinimized){[void][CodexSendNative]::ShowWindow($handle,6)}
    elseif($wasMaximized){[void][CodexSendNative]::ShowWindow($handle,3)}
    else{[void][CodexSendNative]::ShowWindow($handle,9)}
}
