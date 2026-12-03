@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
set "CODEX_INSTALL_EXIT=%ERRORLEVEL%"
echo.
pause
exit /b %CODEX_INSTALL_EXIT%
