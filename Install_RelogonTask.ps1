# ============================================================================
#  Install_RelogonTask.ps1
#
#  Installs the "Relogon" feature:
#
#    * the runtime files are copied to
#        %ProgramFiles%\Relogon
#      and that folder is ACL-protected (only Administrators/SYSTEM can
#      modify it), so the worker that the scheduled task runs cannot be
#      replaced by a normal user process;
#
#    * a scheduled task "Relogon" is registered.  It runs
#        Relogon.exe /task
#      as the current user with RunLevel Highest, i.e. with administrator
#      rights and WITHOUT a UAC prompt;
#
#    * a "Relogon" shortcut is added to the Start menu and the Desktop.  It
#      starts Relogon.exe, which only triggers the task - the visible process
#      has no privileges.
#
#  Usage (Install.cmd / Uninstall.cmd do this for you):
#     powershell -ExecutionPolicy Bypass -File Install_RelogonTask.ps1
#     powershell -ExecutionPolicy Bypass -File Install_RelogonTask.ps1 -Uninstall
#
#  Optional:
#     -Noreboot   register the task with /noreboot (safe testing)
# ============================================================================
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$Noreboot
)

$ErrorActionPreference = 'Stop'

$ProjectDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProgramFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$InstallDir  = Join-Path $ProgramFiles 'Relogon'
$BuildExe    = Join-Path $ProjectDir 'Relogon.exe'
$InstalledExe = Join-Path $InstallDir 'Relogon.exe'
$InstalledCred = Join-Path $InstallDir 'session.cred'
$LogFile     = Join-Path $env:TEMP 'Relogon.log'

$TaskName    = 'Relogon'
$StartMenuPrograms = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$StartMenuLnk = Join-Path $StartMenuPrograms 'Relogon.lnk'
$DesktopDir  = [Environment]::GetFolderPath('Desktop')
$DesktopLnk  = Join-Path $DesktopDir 'Relogon.lnk'

$RuntimeFiles = @(
    'Relogon.exe',
    'Reboot_NoPassword.bat',
    'Install_RelogonTask.ps1',
    'Uninstall.cmd'
)
# Sysinternals Autologon is not bundled (third-party license).  The binary for
# this architecture must be downloaded from Microsoft and placed next to this
# script; whichever Autologon binaries are present are copied on install.
$AutologonFiles = @(
    'Autologon64.exe',
    'Autologon.exe',
    'Autologon64a.exe'
)
$AutologonUrl = 'https://learn.microsoft.com/sysinternals/downloads/autologon'
$AutologonZipUrl = 'https://download.sysinternals.com/files/AutoLogon.zip'

$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
if ($arch -ieq 'AMD64') {
    $neededAutologon = 'Autologon64.exe'
} elseif ($arch -ieq 'ARM64') {
    $neededAutologon = 'Autologon64a.exe'
} else {
    $neededAutologon = 'Autologon.exe'
}

# ---------------------------------------------------------------------------
#  Helpers
# ---------------------------------------------------------------------------
function Test-Admin {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Request-Admin([string]$ExtraArguments) {
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    if ($ExtraArguments) { $arguments += ' ' + $ExtraArguments }
    $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs -Wait -PassThru
    return $process.ExitCode
}

function Stop-InstallWithMessage([string[]]$Errors, [string[]]$Hints) {
    Write-Host ''
    foreach ($line in $Errors) { Write-Host $line -ForegroundColor Red }
    foreach ($line in $Hints)  { Write-Host $line -ForegroundColor Yellow }
    Write-Host ''
    try { Read-Host '  Press Enter to close' | Out-Null } catch { }
    exit 1
}

function Assert-InstallPrerequisites {
    if (-not (Test-Path -LiteralPath $BuildExe)) {
        Stop-InstallWithMessage @(
            '  ERROR: Relogon.exe was not found next to this script - run _Build.cmd first.'
        ) @()
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ProjectDir $neededAutologon))) {
        Stop-InstallWithMessage @(
            ("  ERROR: {0} was not found next to Install.cmd." -f $neededAutologon),
            '  Sysinternals Autologon is not included in the release (Microsoft/Sysinternals license).'
        ) @(
            ("  Download page  : {0}" -f $AutologonUrl),
            ("  Direct archive : {0}" -f $AutologonZipUrl),
            ("  Extract {0} into: {1}" -f $neededAutologon, $ProjectDir)
        )
    }
}

# ---------------------------------------------------------------------------
#  Shortcuts (Start menu and Desktop)
# ---------------------------------------------------------------------------
function Set-Shortcut([string]$LnkPath, [string]$Target, [string]$CmdArgs, [string]$Icon) {
    $dir = Split-Path -Parent $LnkPath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($LnkPath)
    $s.TargetPath       = $Target
    $s.Arguments        = $CmdArgs
    $s.WorkingDirectory = $InstallDir
    $s.IconLocation     = $Icon
    $s.WindowStyle      = 1
    $s.Description      = 'Restart the computer without asking for a password'
    $s.Save()
}

# ---------------------------------------------------------------------------
#  First install: ask for the password once and store it (DPAPI).
#  The worker runs silently, so without a stored credential it can never ask.
# ---------------------------------------------------------------------------
function Save-Credential([string]$Path) {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $user     = $identity.Split('\')[-1]
    $domain   = if ($env:USERDOMAIN) { $env:USERDOMAIN } else { $env:COMPUTERNAME }

    Write-Host ''
    Write-Host '  no stored password yet - it is saved once so "Relogon" runs without prompts' -ForegroundColor Yellow

    Add-Type -AssemblyName System.DirectoryServices.AccountManagement
    $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext('Machine', $env:COMPUTERNAME)

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $secure = Read-Host -AsSecureString ("  Windows password for {0}\{1}" -f $domain, $user)
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try     { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

        if ([string]::IsNullOrEmpty($plain)) {
            Write-Host '  the password must not be empty' -ForegroundColor Red
            continue
        }
        if (-not $ctx.ValidateCredentials($user, $plain)) {
            Write-Host '  the password is not valid for this account' -ForegroundColor Red
            continue
        }

        # same format the engine expects: "username:domain:password", DPAPI-encrypted
        $s = ConvertTo-SecureString ("{0}:{1}:{2}" -f $user, $domain, $plain) -AsPlainText -Force
        [IO.File]::WriteAllText($Path, (ConvertFrom-SecureString $s))
        Write-Host '  password verified and stored (DPAPI, this user + machine only)' -ForegroundColor Green
        return
    }
    throw 'no valid password was entered - Relogon would not be able to run unattended.'
}

# ---------------------------------------------------------------------------
#  ACL: only Administrators and SYSTEM may modify the worker files
# ---------------------------------------------------------------------------
function Set-ProtectedAcl([string]$Path) {
    $adminSid  = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-544'
    $systemSid = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-18'
    $usersSid  = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-545'
    $allow     = [System.Security.AccessControl.AccessControlType]::Allow
    $noProp    = [System.Security.AccessControl.PropagationFlags]::None

    $items = @(Get-Item -LiteralPath $Path -Force) + @(Get-ChildItem -LiteralPath $Path -Recurse -Force)

    foreach ($item in $items) {
        $isDir = [bool]$item.PSIsContainer
        $inherit = if ($isDir) {
            [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
        } else {
            [System.Security.AccessControl.InheritanceFlags]::None
        }

        $acl = Get-Acl -LiteralPath $item.FullName
        $acl.SetAccessRuleProtection($true, $false)      # drop inherited rules

        foreach ($rule in @($acl.Access)) {
            [void]$acl.RemoveAccessRule($rule)
        }

        [void]$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($adminSid,  'FullControl',    $inherit, $noProp, $allow)))
        [void]$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($systemSid, 'FullControl',    $inherit, $noProp, $allow)))
        [void]$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($usersSid,  'ReadAndExecute', $inherit, $noProp, $allow)))

        $acl.SetOwner($adminSid)
        Set-Acl -LiteralPath $item.FullName -AclObject $acl
    }
}

# ===========================================================================
#  Main
# ===========================================================================
Write-Host ''
Write-Host '  Relogon installer' -ForegroundColor Cyan
Write-Host '  ----------------'

if ($Uninstall) {
    # Never keep a process inside the folder that is about to be removed:
    # Windows cannot delete a directory that is another process's current dir.
    try { Set-Location -LiteralPath $env:TEMP } catch { }
}

if (-not (Test-Admin)) {
    if (-not $Uninstall) { Assert-InstallPrerequisites }
    Write-Host '  requesting administrator rights (UAC, once)...' -ForegroundColor Yellow
    $extra = @()
    if ($Uninstall) { $extra += '-Uninstall' }
    if ($Noreboot)  { $extra += '-Noreboot' }
    exit (Request-Admin ($extra -join ' '))
}

Write-Host ("  project : {0}" -f $ProjectDir)
Write-Host ("  install : {0}" -f $InstallDir)

if (-not $Uninstall) { Assert-InstallPrerequisites }

# ---------------------------------------------------------------------------
if ($Uninstall) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host ("  removed the scheduled task '{0}'" -f $TaskName) -ForegroundColor Yellow

    if (Test-Path -LiteralPath $StartMenuLnk) { Remove-Item -LiteralPath $StartMenuLnk -Force }
    if (Test-Path -LiteralPath $DesktopLnk) { Remove-Item -LiteralPath $DesktopLnk -Force }
    Write-Host '  removed the Start menu and desktop shortcuts' -ForegroundColor Yellow

    # --- autologon state -----------------------------------------------------
    # Remove the one-time reset entry and make sure a pending Relogon reboot
    # cannot leave the machine logging on automatically after uninstallation.
    $RunOnceKey = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
    Remove-ItemProperty -Path $RunOnceKey -Name 'DisableAutoLogon' -ErrorAction SilentlyContinue

    $WinlogonKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    New-ItemProperty -Path $WinlogonKey -Name 'AutoAdminLogon' -Value '0' -PropertyType String -Force | Out-Null
    Remove-ItemProperty -Path $WinlogonKey -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
    Write-Host '  cleared the Relogon autologon state (AutoAdminLogon=0, RunOnce reset entry removed)' -ForegroundColor Yellow

    # Sysinternals Autologon stores its EULA acceptance per user. The engine
    # passes -accepteula on every run, so removing it does not affect reinstall.
    $AutologonEulaKey = 'HKCU:\Software\Sysinternals\AutoLogon'
    if (Test-Path -LiteralPath $AutologonEulaKey) {
        Remove-Item -LiteralPath $AutologonEulaKey -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host '  removed the Sysinternals Autologon EULA acceptance' -ForegroundColor Yellow
    }

    # --- stored credentials --------------------------------------------------
    if (Test-Path -LiteralPath $InstalledCred) {
        Remove-Item -LiteralPath $InstalledCred -Force -ErrorAction SilentlyContinue
        Write-Host '  removed the stored credentials (session.cred)' -ForegroundColor Yellow
    }

    if (Test-Path -LiteralPath $InstallDir) {
        $removed = $false
        try {
            Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction Stop
            $removed = -not (Test-Path -LiteralPath $InstallDir)
        } catch {
            $removed = $false
        }
        if ($removed) {
            Write-Host '  removed the installed files' -ForegroundColor Yellow
        } else {
            # Something is still holding files in the installed folder (for
            # example the uninstaller is being run from it, or Explorer/a
            # terminal is using it).  Delete what is possible now and let a
            # hidden helper remove the rest once this process has exited.
            Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
            $q = $InstallDir.Replace("'", "''")
            $cleanup = "Start-Sleep -Seconds 2; for (`$n = 0; `$n -lt 30; `$n++) { if (-not (Test-Path -LiteralPath '$q')) { break }; Remove-Item -LiteralPath '$q' -Recurse -Force -ErrorAction SilentlyContinue; if (Test-Path -LiteralPath '$q') { Start-Sleep -Seconds 1 } }"
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cleanup))
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', $encoded) -WorkingDirectory $env:TEMP -WindowStyle Hidden
            Write-Host '  the remaining installed files will be removed in a moment' -ForegroundColor Yellow
        }
    }
    Write-Host ''
    exit 0
}

# ---------------------------------------------------------------------------
#  Install
# ---------------------------------------------------------------------------
Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

foreach ($file in $RuntimeFiles) {
    $source = Join-Path $ProjectDir $file
    if (-not (Test-Path -LiteralPath $source)) {
        Stop-InstallWithMessage @(("  ERROR: missing file: {0}" -f $source)) @()
    }
    Copy-Item -LiteralPath $source -Destination (Join-Path $InstallDir $file) -Force
}

# copy whichever Autologon binaries are present (at least the needed one is)
foreach ($file in $AutologonFiles) {
    $source = Join-Path $ProjectDir $file
    if (Test-Path -LiteralPath $source) {
        Copy-Item -LiteralPath $source -Destination (Join-Path $InstallDir $file) -Force
    }
}

# first install: collect the password once, so every later Relogon is silent.
# The credential lives only in the installed folder, never in the project folder.
if (-not (Test-Path -LiteralPath $InstalledCred)) {
    Save-Credential $InstalledCred
}

Set-ProtectedAcl $InstallDir
Write-Host '  worker files protected (Administrators/SYSTEM only)' -ForegroundColor Green

# --- scheduled task -------------------------------------------------------
$actionArgs = '/task'
if ($Noreboot) { $actionArgs += ' /noreboot' }

$userId = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute $InstalledExe -Argument $actionArgs -WorkingDirectory $InstallDir
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal `
    -Settings $settings -Description 'Runs Relogon with the highest privileges (no UAC prompt)' -Force | Out-Null

Write-Host ("  scheduled task '{0}' registered for {1} (highest privileges)" -f $TaskName, $userId) -ForegroundColor Green

# --- Start menu and desktop shortcuts -------------------------------------
$shortcutIcon = $InstalledExe + ',0'
Set-Shortcut $StartMenuLnk $InstalledExe '' $shortcutIcon
Set-Shortcut $DesktopLnk $InstalledExe '' $shortcutIcon
Write-Host '  added "Relogon" to the Start menu and the Desktop' -ForegroundColor Green
Write-Host ''
Write-Host '  Double-click "Relogon": no UAC prompt, no window.' -ForegroundColor DarkGray
Write-Host '  The log is written to:' -ForegroundColor DarkGray
Write-Host ("  {0}" -f $LogFile) -ForegroundColor DarkGray
Write-Host ''
exit 0
