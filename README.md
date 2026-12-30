<p align="center">
  <img align="center" height="119" width="119" hspace="16" style="margin-right: 16px;" src="_Relogon.png" alt="Relogon icon" />
</p>

<h1 align="center">Relogon</h1>

<p align="center"><strong>English</strong> | <a href="README.ru.md">Русский</a></p>

one-click Windows restart from **.exe** without **re-entering a password** and **UAC prompt**, unless you do a **manual** restart, in which case you enter the password **as usual**
<br clear="left" />

---

## How to use

1. **Run `Install.cmd`** — the installer validates dependencies, registers the
   `Relogon` scheduled task, adds Desktop and Start menu shortcuts, and stores
   the Windows password encrypted with DPAPI.
2. **Restart with `Relogon.exe`** — the PC restarts without a
   password prompt, and the next sign-in happens automatically.

### How it works

- Clicking "Relogon" starts `Relogon.exe` — a normal process **without**
  administrator rights.
- It starts the pre-created scheduled task `Relogon` with the **Highest**
  run level. The task launches the same `Relogon.exe /task`, now with an
  administrative token — **no UAC prompt appears**.
- The worker copy runs `Reboot_NoPassword.bat /elevated /silent` hidden:
  - reads the stored credentials from `session.cred` (DPAPI);
  - verifies the password;
  - enables autologon for the next sign-in via Sysinternals Autologon
    (the binary matching the system architecture; `-accepteula` is passed);
  - limits autologon to one sign-in (`AutoLogonCount`) and schedules a
    one-time `RunOnce` reset of `AutoAdminLogon` as a fallback;
  - restarts the computer.

> After manual restart without an app the password is required again as usual.
> The password is also still required mid-session for sign-in after hibernation, or in other cases.

---

## Folder contents

| File | Purpose |
|---|---|
| `Relogon.exe` | Entry point and worker (GUI subsystem, no window) |
| `_RelogonLauncher.cs` | Source of `Relogon.exe` (not included in the release) |
| `_Build.cmd` | Rebuilds `Relogon.exe` (not included in the release; only .NET Framework 4.x is required) |
| `_REBUILD.md` | Rebuilding guide (requirements, build command, icon replacement; not included in the release) |
| `Reboot_NoPassword.bat` | Engine: credentials, autologon, one-time reset, reboot |
| `session.cred` | Stored credentials (DPAPI, bound to the user and machine), created in `C:\Program Files\Relogon` during installation |
| `_Relogon.ico`, `_Relogon.png` | Icon (6 sizes: 16–256), embedded into `Relogon.exe` at build time; `_Relogon.png` is its 256×256 PNG preview for the README (neither is included in the release) |
| `Autologon64.exe` (x64), `Autologon.exe` (x86), `Autologon64a.exe` (ARM64) | Sysinternals Autologon — **not included in the repository or release** (Microsoft/Sysinternals license); download the binary for your architecture from Microsoft and place it next to `Install.cmd` (see "Install") |
| `Install_RelogonTask.ps1` | Installs/removes the task, the Start menu and Desktop shortcuts, and the protected folder |
| `Install.cmd` | Installation (one UAC prompt) |
| `Uninstall.cmd` | Removal (one UAC prompt) |
| `README.md`, `README.ru.md` | Documentation (English / Russian) |

> Files prefixed with `_` (`_RelogonLauncher.cs`, `_Build.cmd`, `_REBUILD.md`, `_Relogon.ico`, `_Relogon.png`)
> are only needed for development/rebuilding and are not included in the release.
> `session.cred` is created during installation in `C:\Program Files\Relogon`.

---

## Install

> **Sysinternals Autologon** is **not included** *(Microsoft/Sysinternals license)*.
> Download the Autologon archive from Microsoft and extract the binary matching
> your Windows architecture into the project folder next to `Install.cmd`.
> Without it, `Install.cmd` will stop with an error and print the download link.
>
> - download page: <https://learn.microsoft.com/sysinternals/downloads/autologon>
> - direct archive link: <https://download.sysinternals.com/files/AutoLogon.zip>
>
> Required file: `Autologon64.exe` for x64, `Autologon.exe` for x86,
> `Autologon64a.exe` for ARM64.

- After installation, all required files are placed in `C:\Program Files\Relogon\`:
  `Relogon.exe`, `Reboot_NoPassword.bat`, the downloaded Autologon binary
  (`Autologon64.exe`, `Autologon.exe` or `Autologon64a.exe`),
  `Install_RelogonTask.ps1`, `Uninstall.cmd` and the created `session.cred`.
  Nothing is written to the project folder.
- After the initial installation, the extracted project folder can be deleted:
  the installation is self-contained from then on (`C:\Program Files\Relogon`
  has everything needed to run and uninstall Relogon).
- If `C:\Program Files\Relogon\session.cred` does not exist yet, the installer
  asks for the Windows password once: it is verified and stored encrypted
  (DPAPI) in that folder so that "Relogon" can run without prompts. Running
  `Install.cmd` again does not ask for the password.
- An ACL is applied to the folder: only `Administrators` and `SYSTEM` can
  modify the files; a regular user process can only read and execute them.
- The `Relogon` scheduled task is registered for the current user
  (`Run only when user is logged on`, `Run with highest privileges`).
- A "Relogon" shortcut is added to the Start menu and the Desktop.

> Installation requires an account in the "Administrators" group.

---

## Diagnostics

- **Log**: `%TEMP%\Relogon.log` (recreated on every run).
- **Diagnostics**: `Relogon.exe /selftest` → `%TEMP%\RelogonSelfTest.log`
  (file hashes, task presence, permissions, installed copy). Makes no changes.
- **Windowed fallback / password entry**: `Relogon.exe /verbose`
  (asks for UAC, shows the output and prompts for the password).
- **No reboot**: `Relogon.exe /task /noreboot` from an elevated console,
  or `Install.cmd -Noreboot` (the task will use `/noreboot` until you reinstall).

---

## How silence is achieved

| Source of window/UAC | Solution |
|---|---|
| UAC from `.bat` self-elevation | The work is performed by the scheduled task with `Highest` |
| `schtasks.exe` console on click | `Relogon.exe` is a GUI app; the child `schtasks` is started with `CreateNoWindow` |
| `cmd.exe` window in the task | `Relogon.exe /task` starts the engine with `CreateNoWindow`, `WindowStyle=Hidden`, and redirects the output to the log |
| Invisible password prompt | In silent mode the engine exits with code `2`, and `Relogon.exe` shows a clear window asking to run `Relogon.exe /verbose` |

---

## Tamper protection

The worker copy lives in `C:\Program Files\Relogon` with this ACL:

| Principal | Permissions |
|---|---|
| `Administrators` | Full control |
| `SYSTEM` | Full control |
| `Users` | Read + execute |

The folder owner is `Administrators`. A regular (non-administrator) process
cannot modify `Relogon.exe`, the `.bat` file or the Autologon binaries, so
the task cannot launch a replaced file. Updating is done by running
`Install.cmd` again (with UAC), which overwrites the files and restores the ACL.

---

## Uninstall

```bat
Uninstall.cmd
```

Removes the scheduled task, the Start menu and Desktop shortcuts, and the installed
files in `C:\Program Files\Relogon`. It also deletes the stored credentials
(`C:\Program Files\Relogon\session.cred`), resets `AutoAdminLogon` to `0`, deletes
`AutoLogonCount`, removes the pending `RunOnce\DisableAutoLogon` entry and
deletes the Sysinternals Autologon EULA acceptance
(`HKCU\Software\Sysinternals\AutoLogon`). One UAC prompt.

If the project folder has already been deleted, run the installed copy —
`C:\Program Files\Relogon\Uninstall.cmd` — it performs the same cleanup.
It starts the elevated uninstaller in its own window and closes the launcher
window immediately; the installed folder itself is removed right after the
uninstaller exits.

The autologon password stored by Sysinternals Autologon in the LSA secret is not
cleared by `Uninstall.cmd`; use the **Disable** button in the Autologon GUI
(run `Autologon64.exe` without arguments as an administrator) if it must be removed.

---

## Known limitations

1. **UAC once during installation** — this is unavoidable: a task with `Highest`
   requires administrator rights when it is created.
2. **The task is a permanent UAC bypass for this account.** Administrator
   rights are needed only during installation, but the created `Relogon` task
   runs with the highest privileges and can be started by any process running
   as this user without a UAC prompt (its action is fixed to
   `Relogon.exe /task`). Remove it via `Uninstall.cmd` if you no longer use
   Relogon.
3. **Moving the `C:\Program Files\Relogon` folder** breaks the task;
   reinstall is required.
4. **Outdated password**: if the account password has changed, `session.cred`
   will not work. Run `Relogon.exe /verbose`, enter the new password, and it
   will be saved.
5. **Reboot without prompts** — unsaved documents will be lost.
6. `Relogon.exe` is not signed; when distributed over the Internet, SmartScreen
   may warn. A local build works without this.
