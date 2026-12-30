# DeskSwitch

DeskSwitch creates Windows desktop shortcuts for shutting down your PC or rebooting straight into BIOS/UEFI. It opens a small PowerShell/WPF window where you pick which shortcuts you want and choose an icon style.

![DeskSwitch](assets/preview/gui-preview.png)

## Install

Press `Win + R` and run:

```powershell
powershell -Command "iwr -UseBasicParsing https://raw.githubusercontent.com/Zeyrox77/DeskSwitch/main/install.ps1 | iex"
```

Or run directly in PowerShell / Windows Terminal:

```powershell
iwr -UseBasicParsing https://raw.githubusercontent.com/Zeyrox77/DeskSwitch/main/install.ps1 | iex
```

Select the shortcuts and icon style you want, then click **Install DeskSwitch**. Re-run the same command later to change styles, update shortcuts, or uninstall.

## Shortcuts

- **Shutdown** (`shutdown.exe /s /t 0`) — Shuts down immediately without a UAC prompt.
- **BIOS-UEFI Restart** (`shutdown.exe /r /fw /t 0`) — Reboots into UEFI firmware setup. Requires a UEFI system and administrator elevation (UAC). On Legacy BIOS systems it is left unchecked by default, though you can still enable it manually.

## Icon Styles

![DeskSwitch Icon Styles](assets/preview/deskswitch-preview.png)

Four icon themes are included: `obsidian` (default), `vivid`, `frost`, and `neon`. Each `.ico` contains sizes from 16×16 through 256×256.

## CLI & Uninstall

When running `install.ps1` locally or with flags, it switches to CLI mode automatically (and works offline):

```powershell
# Install with a specific icon style
.\install.ps1 -Cli -Theme neon

# Install only Shutdown
.\install.ps1 -SkipBios -Theme vivid

# Install only BIOS-UEFI Restart
.\install.ps1 -SkipShutdown -Theme frost

# Install for all users (run as Administrator)
.\install.ps1 -AllUsers
```

Available flags: `-Theme <obsidian|vivid|frost|neon>`, `-Gui`, `-Cli`, `-SkipShutdown`, `-SkipBios`, `-ForceBios`, `-AllUsers`, `-NoPause`, `-DesktopPath <path>`, `-InstallDir <path>`, `-Branch <name>`.

To uninstall, click **Uninstall** in the DeskSwitch window, or run via `Win + R`:

```powershell
powershell -Command "iwr -UseBasicParsing https://raw.githubusercontent.com/Zeyrox77/DeskSwitch/main/uninstall.ps1 | iex"
```

Only DeskSwitch shortcuts and files are removed; other desktop shortcuts are untouched.

## Development

Rebuild icons and preview images:

```powershell
.\tools\Build-Icons.ps1
```

Run the test suite (uses isolated temp folders and never runs `shutdown.exe`):

```powershell
.\tests\Test-DeskSwitch.ps1
```

## License

[MIT](LICENSE)
