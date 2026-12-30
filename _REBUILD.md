# Relogon — rebuilding `Relogon.exe`

This document is for building `Relogon.exe` from source. It is published on
GitHub together with the development files and is **not included in the
release package** (`release/` contains only the ready-to-use files).

## Files used for rebuilding

| File | Purpose |
|---|---|
| `_Build.cmd` | Build script: compiles the source and embeds the icon |
| `_RelogonLauncher.cs` | C# source of `Relogon.exe` |
| `_Relogon.ico` | Application icon, embedded into `Relogon.exe` at build time |
| `_Relogon.png` | 256×256 PNG preview of the icon for README files (not used by the build) |
| `Relogon.exe` | Build output (already present in the release) |

All files prefixed with `_` are development files. They are not part of the
release folder.

## Requirements

- Windows with **.NET Framework 4.x** (`csc.exe` is part of Windows; no Visual
  Studio or .NET SDK is needed).
- The project files in one folder, in particular `_Build.cmd`,
  `_RelogonLauncher.cs` and `_Relogon.ico`.
- Write access to the project folder (administrator rights are not required
  for the build itself).

`_Build.cmd` looks for `csc.exe` in:

```text
%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
```

## Build

1. Open the project folder (the folder containing `_Build.cmd`).
2. Run:

   ```bat
   _Build.cmd
   ```

   The script compiles `_RelogonLauncher.cs` with `/target:winexe` (no console
   window), embeds `_Relogon.ico` as the Win32 icon and writes `Relogon.exe`
   next to the source:

   ```bat
   csc.exe /nologo /target:winexe /optimize+ /win32icon:_Relogon.ico /out:Relogon.exe _RelogonLauncher.cs /r:System.Windows.Forms.dll
   ```

3. Make sure the build finished with `Built "...\Relogon.exe".` and no errors.

## Install the rebuilt copy

`_Build.cmd` only updates `Relogon.exe` in the project folder. To update the
installed copy:

```bat
Install.cmd
```

This requests administrator rights once (UAC), copies the new files to
`C:\Program Files\Relogon`, restores the folder ACL and re-registers the
`Relogon` scheduled task. An existing `session.cred` (saved password) is kept,
so the installer does not ask for the password again.

For a test installation without reboot:

```bat
Install.cmd -Noreboot
```

## Changing the icon

- Replace `_Relogon.ico` with a new ICO file: 6 PNG-compressed frames
  (16/24/32/48/64/256 px, 32 bpp).
- Run `_Build.cmd`.
- Optional: replace `_Relogon.png` with a 256×256 PNG preview for the README.
- Run `Install.cmd` so shortcuts use the icon from the updated `Relogon.exe`.

The Start menu and Desktop shortcuts use the icon embedded in `Relogon.exe`
(resource 0); no separate `.ico` file is copied to `C:\Program Files\Relogon`.

## Notes

- `_REBUILD.md`, `_Build.cmd`, `_RelogonLauncher.cs`, `_Relogon.ico` and
  `_Relogon.png` are not copied to `release/` and are not installed by
  `Install.cmd` (all development files carry the `_` prefix).
- `Relogon.exe` is not signed; a local build works without signing, but
  SmartScreen may warn if the file is distributed over the Internet.
