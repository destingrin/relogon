@echo off
setlocal
:: Removes the scheduled task, shortcuts, installed files, stored credentials
:: and Relogon's autologon/EULA residues.  One UAC prompt.
:: Also copied to C:\Program Files\Relogon, so the system can be cleaned up
:: after the original project folder has been deleted.
::
:: The uninstaller runs elevated in its own window; this console exits at once.
:: %TEMP% is the working directory, so no process holds C:\Program Files\Relogon.
:: The script path is passed through an environment variable and quoted with
:: [char]34, so a folder with spaces ("C:\Program Files\...") works correctly.
cd /d "%TEMP%"
set "REL_UNINSTALL=%~dp0Install_RelogonTask.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $q = [char]34; $arg = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $env:REL_UNINSTALL + $q + ' -Uninstall'; Start-Process -FilePath 'powershell.exe' -Verb RunAs -ErrorAction Stop -ArgumentList $arg } catch { Write-Host ('ERROR: ' + $_.Exception.Message); Start-Sleep -Seconds 5; exit 1 }"
exit /b %ERRORLEVEL%
