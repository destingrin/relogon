@echo off
setlocal
:: Rebuilds Relogon.exe from _RelogonLauncher.cs and embeds _Relogon.ico.
:: Needs only csc.exe from .NET Framework 4.x (part of Windows).
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
    echo ERROR: csc.exe from .NET Framework 4.x was not found.
    exit /b 1
)
"%CSC%" /nologo /target:winexe /optimize+ /win32icon:"%~dp0_Relogon.ico" /out:"%~dp0Relogon.exe" "%~dp0_RelogonLauncher.cs" /r:System.Windows.Forms.dll
if errorlevel 1 (
    echo ERROR: build failed.
    exit /b 1
)
echo Built "%~dp0Relogon.exe".
exit /b 0
