@echo off
setlocal
:: Installs the Relogon feature.  It asks for administrator rights ONCE
:: (the scheduled task and the protected worker folder need it).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install_RelogonTask.ps1" %*
exit /b %ERRORLEVEL%
