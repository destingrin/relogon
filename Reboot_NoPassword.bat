@echo off
setlocal EnableExtensions

:: ============================================================================
::  Reboot_NoPassword.bat
::
::  One-time auto-logon helper:
::
::    1. Loads the stored credentials (username / domain / password) from
::       "session.cred" next to this script, so the password only has to be
::       entered once.
::    2. Checks that the stored password still works and asks for it again
::       if it does not.
::    3. Enables autologon for the next boot with Sysinternals' Autologon.
::    4. Limits the autologon to one sign-in with AutoLogonCount=1 and also
::       schedules a one-time "disable autologon" through HKLM RunOnce, so the
::       machine asks for a password again on every following boot.
::    5. Reboots.
::
::  The credentials in session.cred are encrypted with DPAPI (Windows Data
::  Protection API).  The old base64 encoded format is still read correctly
::  and is upgraded to the encrypted format the next time it is written.
::
::  Usage:  Reboot_NoPassword.bat [/noreboot] [/verbose]
::
::  It runs SILENTLY by default: the elevated copy works in a hidden
::  window and everything it prints goes to %TEMP%\Relogon.log.
::
::    /noreboot  do everything except the final reboot (for testing)
::    /verbose   show the output in a window instead of the log file
::
::  The script always runs with administrator rights: it hands the work over to
::  an elevated copy of itself (marked with /elevated) and waits for it to finish.
:: ============================================================================

set "SCRIPT_DIR=%~dp0"
set "SELF=%~f0"
set "CRED_FILE=%SCRIPT_DIR%session.cred"
set "DISABLE_BAT=%SCRIPT_DIR%RelogonReset.bat"
set "TMP_PLAIN=%TEMP%\RbPlain_%RANDOM%%RANDOM%.tmp"
set "TMP_OUT=%TEMP%\RbOut_%RANDOM%%RANDOM%.tmp"
set "TMP_DEC=%TEMP%\RbDec_%RANDOM%%RANDOM%.tmp"

:: ============================================================================
::  Arguments
::    /elevated   internal marker: this instance already is the elevated one
::    /noreboot   do everything except the final reboot (for testing)
::    /silent     run hidden, output goes to the log file (the default)
::    /verbose    show the output in a window instead
:: ============================================================================
set "NOREBOOT="
set "ELEVATED="
set "SILENT=1"
set "VERBOSE="
set "PASSARGS="

:PARSE_ARGUMENTS
if "%~1"=="" goto :ARGUMENTS_PARSED
if /i "%~1"=="/elevated" goto :ARGUMENT_IS_ELEVATED
if /i "%~1"=="/noreboot" goto :ARGUMENT_IS_NOREBOOT
if /i "%~1"=="/silent" goto :ARGUMENT_IS_SILENT
if /i "%~1"=="/verbose" goto :ARGUMENT_IS_VERBOSE
shift
goto :PARSE_ARGUMENTS

:ARGUMENT_IS_ELEVATED
set "ELEVATED=1"
shift
goto :PARSE_ARGUMENTS

:ARGUMENT_IS_NOREBOOT
set "NOREBOOT=1"
shift
goto :PARSE_ARGUMENTS

:ARGUMENT_IS_SILENT
set "SILENT=1"
shift
goto :PARSE_ARGUMENTS

:ARGUMENT_IS_VERBOSE
set "VERBOSE=1"
set "SILENT="
shift
goto :PARSE_ARGUMENTS
:ARGUMENTS_PARSED
if defined NOREBOOT set "PASSARGS=%PASSARGS% /noreboot"
if defined SILENT set "PASSARGS=%PASSARGS% /silent"
if defined VERBOSE set "PASSARGS=%PASSARGS% /verbose"

:: --- Pick the Autologon binary that matches this machine's architecture ------
set "ARCH=%PROCESSOR_ARCHITECTURE%"
if defined PROCESSOR_ARCHITEW6432 set "ARCH=%PROCESSOR_ARCHITEW6432%"
set "AUTOLOGON=%SCRIPT_DIR%Autologon.exe"
if /i "%ARCH%"=="AMD64" set "AUTOLOGON=%SCRIPT_DIR%Autologon64.exe"
if /i "%ARCH%"=="ARM64" set "AUTOLOGON=%SCRIPT_DIR%Autologon64a.exe"

:: --- Clean up the files used by older versions of this script ---------------
if exist "%SCRIPT_DIR%user.txt" del /f /q "%SCRIPT_DIR%user.txt" >nul 2>&1
if exist "%SCRIPT_DIR%domain.txt" del /f /q "%SCRIPT_DIR%domain.txt" >nul 2>&1
if exist "%SCRIPT_DIR%pass.b64" del /f /q "%SCRIPT_DIR%pass.b64" >nul 2>&1

:: ============================================================================
::  Always run elevated
::
::  No matter how the script was started - from the Start menu, from the
::  desktop context menu, from a console or from another script - the work is
::  always handed over to an elevated copy of this script (marked with
::  /elevated).  The elevated copy is waited for, so the window that started
::  the script stays open until the work is done.
::
::  With /silent the elevated copy runs in a hidden window and everything it
::  prints goes to %TEMP%\Relogon.log instead of the screen.
:: ============================================================================
if defined ELEVATED goto :RUN_ELEVATED

if defined SILENT goto :ELEVATE_SILENTLY

echo Requesting administrator privileges...
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:SELF -ArgumentList '/elevated %PASSARGS%' -Verb RunAs -Wait } catch { exit 1 }"
goto :ELEVATION_FINISHED

:ELEVATE_SILENTLY
:: A tiny wrapper does the redirection, so that the elevated copy runs in a
:: hidden window and everything it prints ends up in the log file.
set "LOGFILE=%TEMP%\Relogon.log"
set "WRAPPER=%TEMP%\Relogon_%RANDOM%%RANDOM%.cmd"
> "%WRAPPER%" echo @echo off
>> "%WRAPPER%" echo call "%SELF%" /elevated %PASSARGS% ^> "%LOGFILE%" 2^>^&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:WRAPPER -Verb RunAs -WindowStyle Hidden -Wait } catch { exit 1 }"
del /f /q "%WRAPPER%" >nul 2>&1

:ELEVATION_FINISHED
if errorlevel 1 (
    if defined SILENT exit /b 1
    echo.
    echo ERROR: administrator privileges were not granted - aborting.
    if not defined SILENT pause
    exit /b 1
)
exit /b 0

:RUN_ELEVATED

:: safety net: this instance has to really run as administrator
fltmc >nul 2>&1
if errorlevel 1 (
    echo ERROR: the elevated instance is not running as administrator.
    if not defined SILENT pause
    exit /b 1
)

if not exist "%AUTOLOGON%" (
    echo ERROR: "%AUTOLOGON%" was not found next to this script.
    echo Sysinternals Autologon is not bundled. Download it from Microsoft:
    echo https://learn.microsoft.com/sysinternals/downloads/autologon
    echo Direct archive: https://download.sysinternals.com/files/AutoLogon.zip
    echo Extract the binary for your architecture next to this script.
    if not defined SILENT pause
    exit /b 1
)

:: --- Defaults ---------------------------------------------------------------
set "USERNAME=%USERNAME%"
set "DOMAIN=%USERDOMAIN%"
if "%DOMAIN%"=="" set "DOMAIN=%COMPUTERNAME%"
set "PASSWORD="
set "CREDSOURCE="

:: ============================================================================
::  1. Load the stored credentials
:: ============================================================================
if not exist "%CRED_FILE%" goto :NO_CRED_FILE

del /f /q "%TMP_DEC%" >nul 2>&1

:: Old format = PEM/base64 blob, new format = DPAPI blob.
findstr /b /c:"-----BEGIN" "%CRED_FILE%" >nul 2>&1
if errorlevel 1 goto :LOAD_ENCRYPTED

certutil -decode "%CRED_FILE%" "%TMP_DEC%" >nul 2>&1
if exist "%TMP_DEC%" goto :CRED_DECODED

:LOAD_ENCRYPTED
del /f /q "%TMP_DEC%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $b=[IO.File]::ReadAllText('%CRED_FILE%').Trim(); $s=$b|ConvertTo-SecureString -ErrorAction Stop; $p=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($s); $t=[Runtime.InteropServices.Marshal]::PtrToStringBSTR($p); [IO.File]::WriteAllText('%TMP_DEC%',$t) } catch { exit 1 }"
if not exist "%TMP_DEC%" goto :CRED_BROKEN
set "CREDSOURCE=encrypted"

:: %TMP_DEC% now holds "username:domain:password"
:CRED_DECODED
for /f "usebackq tokens=1,2,* delims=:" %%a in ("%TMP_DEC%") do (
    set "USERNAME=%%a"
    set "DOMAIN=%%b"
    set "PASSWORD=%%c"
)
del /f /q "%TMP_DEC%" >nul 2>&1
if not defined PASSWORD goto :CRED_BROKEN
if not defined USERNAME goto :CRED_BROKEN
if not defined CREDSOURCE set "CREDSOURCE=legacy"
goto :CRED_OK

:NO_CRED_FILE
echo No stored credentials found - the password has to be entered once.
goto :NEED_PASSWORD

:CRED_BROKEN
echo WARNING: "%CRED_FILE%" could not be read - the password has to be entered again.
del /f /q "%TMP_DEC%" >nul 2>&1
goto :NEED_PASSWORD

:CRED_OK
echo Loaded credentials from "%CRED_FILE%" (%CREDSOURCE% format).

:: --- The computer may have been renamed - keep the domain in sync ------------
set "CURDOMAIN=%USERDOMAIN%"
if "%CURDOMAIN%"=="" set "CURDOMAIN=%COMPUTERNAME%"
if /i "%DOMAIN%"=="%CURDOMAIN%" goto :DOMAIN_OK
if /i "%DOMAIN%"=="%COMPUTERNAME%" goto :DOMAIN_OK
if /i "%DOMAIN%"=="." goto :DOMAIN_OK
echo The stored domain "%DOMAIN%" does not match this machine - using "%CURDOMAIN%".
set "DOMAIN=%CURDOMAIN%"
:DOMAIN_OK

:: ============================================================================
::  2. Make sure the stored password is still valid
:: ============================================================================
set "PWSTATE=UNKNOWN"
> "%TMP_PLAIN%" <nul set /p "=%USERNAME%:%DOMAIN%:%PASSWORD%"
del /f /q "%TMP_OUT%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Add-Type -AssemblyName System.DirectoryServices.AccountManagement -ErrorAction Stop; $c=[IO.File]::ReadAllText('%TMP_PLAIN%'); $s=$c.Split(':',3); $ctx=New-Object System.DirectoryServices.AccountManagement.PrincipalContext('Machine',$env:COMPUTERNAME); $r='INVALID'; if($ctx.ValidateCredentials($s[0],$s[2])){$r='VALID'}; [IO.File]::WriteAllText('%TMP_OUT%',$r) } catch { [IO.File]::WriteAllText('%TMP_OUT%','UNKNOWN') }"
if exist "%TMP_OUT%" set /p "PWSTATE="<"%TMP_OUT%"
del /f /q "%TMP_OUT%" >nul 2>&1
del /f /q "%TMP_PLAIN%" >nul 2>&1

if "%PWSTATE%"=="VALID" goto :PASSWORD_OK
if "%PWSTATE%"=="INVALID" goto :PASSWORD_STALE
echo Note: the stored password could not be verified automatically - using it as is.
goto :PASSWORD_OK

:PASSWORD_STALE
echo.
echo WARNING: the password stored in "%CRED_FILE%" is no longer valid for this account.

:: ============================================================================
::  3. Ask for the password (only when there is no usable stored one)
:: ============================================================================
:NEED_PASSWORD
:: In silent mode there is nobody who could type the password: stop with a
:: distinct exit code (2) so the launcher can show a message instead of hanging.
if defined SILENT (
    echo ERROR: no usable stored password - run Relogon.exe /verbose to enter it.
    exit /b 2
)
echo.
set "PASSWORD="
del /f /q "%TMP_PLAIN%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { if([Console]::IsInputRedirected){ $t=[Console]::ReadLine() } else { $sb=New-Object System.Text.StringBuilder; Write-Host -NoNewline 'Password for %DOMAIN%\%USERNAME%: '; while($true){ $k=[Console]::ReadKey($true); if($k.Key -eq [ConsoleKey]::Enter){break}; if($k.Key -eq [ConsoleKey]::Backspace){ if($sb.Length -gt 0){[void]$sb.Remove($sb.Length-1,1)}; continue }; [void]$sb.Append($k.KeyChar) }; Write-Host ''; $t=$sb.ToString() } } catch { $t=[Console]::ReadLine() }; [IO.File]::WriteAllText('%TMP_PLAIN%',[string]$t)"
if exist "%TMP_PLAIN%" set /p "PASSWORD="<"%TMP_PLAIN%"
del /f /q "%TMP_PLAIN%" >nul 2>&1
if not defined PASSWORD goto :ASK_PLAIN
goto :PASSWORD_OK

:ASK_PLAIN
set /p "PASSWORD=Password: "
if not defined PASSWORD (
    echo ERROR: The password must not be empty.
    if not defined SILENT pause
    exit /b 1
)

:PASSWORD_OK

:: ============================================================================
::  4. Store the credentials for the next run
:: ============================================================================
:SAVE_CRED
> "%TMP_PLAIN%" <nul set /p "=%USERNAME%:%DOMAIN%:%PASSWORD%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $c=[IO.File]::ReadAllText('%TMP_PLAIN%'); $s=ConvertTo-SecureString $c -AsPlainText -Force; $b=ConvertFrom-SecureString $s -ErrorAction Stop; [IO.File]::WriteAllText('%CRED_FILE%',$b) } catch { exit 1 }"
if errorlevel 1 goto :SAVE_LEGACY
del /f /q "%TMP_PLAIN%" >nul 2>&1
echo Credentials stored in "%CRED_FILE%" (encrypted).
goto :ENABLE_AUTOLOGON

:SAVE_LEGACY
del /f /q "%CRED_FILE%" >nul 2>&1
certutil -encode "%TMP_PLAIN%" "%CRED_FILE%" >nul 2>&1
del /f /q "%TMP_PLAIN%" >nul 2>&1
if not exist "%CRED_FILE%" (
    echo WARNING: the credentials could not be saved to "%CRED_FILE%".
    goto :ENABLE_AUTOLOGON
)
echo Credentials stored in "%CRED_FILE%".

:: ============================================================================
::  5. Enable autologon for the next boot
:: ============================================================================
:ENABLE_AUTOLOGON
echo.
echo User: %DOMAIN%\%USERNAME%
echo Enabling automatic logon for the next boot...
:: -accepteula is required on a machine where this Sysinternals tool has never
:: run: without it Autologon prints the EULA and exits without configuring.
"%AUTOLOGON%" -accepteula "%USERNAME%" "%DOMAIN%" "%PASSWORD%"

:: --- Verify that autologon really is on before rebooting -------------------
set "AAL="
for /f "tokens=2,*" %%a in ('reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoAdminLogon 2^>nul ^| findstr /i /c:"AutoAdminLogon"') do set "AAL=%%b"
if /i "%AAL%"=="1" goto :AUTOLOGON_OK
echo ERROR: automatic logon could not be enabled (AutoAdminLogon=%AAL%).
if not defined SILENT pause
exit /b 1

:AUTOLOGON_OK
echo Automatic logon is enabled.

:: --- Native one-time limit -------------------------------------------------
:: AutoLogonCount makes Winlogon itself switch AutoAdminLogon off after the
:: next automatic logon.  This does not depend on RunOnce or on the token a
:: RunOnce command happens to get, so it is the primary reset mechanism.
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoLogonCount /t REG_DWORD /d 1 /f >nul 2>&1
if errorlevel 1 (
    echo WARNING: AutoLogonCount could not be set to 1.
) else (
    echo Autologon limited to one sign-in: AutoLogonCount=1.
)

:: ============================================================================
::  6. Disable autologon again after the next logon (secondary mechanism)
:: ============================================================================
> "%DISABLE_BAT%" echo @echo off
>> "%DISABLE_BAT%" echo reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoAdminLogon /t REG_SZ /d 0 /f ^>nul 2^>^&1
>> "%DISABLE_BAT%" echo reg delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoLogonCount /f ^>nul 2^>^&1
>> "%DISABLE_BAT%" echo del "%%~f0"

:: The value must be stored as a quoted path: a bare path with spaces would be
:: split by the RunOnce parser.  Backslash-escaped quotes are required here;
:: doubled quotes ("") make reg.exe fail with a syntax error.
reg add "HKLM\Software\Microsoft\Windows\CurrentVersion\RunOnce" /v DisableAutoLogon /t REG_SZ /d "\"%DISABLE_BAT%\"" /f >nul 2>&1
if errorlevel 1 (
    echo WARNING: the one-time autologon reset could not be scheduled.
) else (
    echo One-time autologon reset scheduled.
)

:: ============================================================================
::  7. Reboot
:: ============================================================================
echo.
if defined NOREBOOT (
    echo Reboot skipped because /noreboot was given.
    goto :CLEANUP
)
echo Rebooting now...
shutdown /r /t 0

:CLEANUP
del /f /q "%TMP_PLAIN%" >nul 2>&1
del /f /q "%TMP_OUT%" >nul 2>&1
del /f /q "%TMP_DEC%" >nul 2>&1
endlocal
exit /b 0
