# Tweaks, patch window, info panel, PATH safety net

Back to the [README](../README.md).

## Patch window

Updates install in one fixed window, and the restart (if any) happens inside it, never at a time Windows picks.
Wizard, Settings page: week of the month (first to last, or every week), weekday and time; default the **third** Sunday at 03:00 (always after
Patch Tuesday, the second Tuesday; the first Sunday was always before it) (`settings.patch_window`). The scheduled task `W11PPI-PatchWindow` (SYSTEM, made with `schtasks` because only it can say "first
Sunday of the month") runs `Patch-Window.ps1`: it searches the Windows Update agent for software updates (no drivers),
downloads and installs them, and writes `patch-window.log` and `patch-status.json` in `%ProgramData%\W11PPI`. If updates
need a restart it announces one with a two-minute delay (`shutdown /a` cancels), unless "Never restart by itself" is ticked:
then it only installs, and the wallpaper panel shows "Restart pending" and the patch window row (next window, last result,
red on failure). A window missed because the machine was off runs at the next start, but then it only installs: the restart waits
for the next window, or for you. `Patch-Window.ps1 -Check` lists what is
waiting and installs nothing. Together with the Hardening items (updates install by themselves, nothing restarts the machine
outside the window) this replaces both "never patched" and "restarted whenever Windows wants".

## Tweaks (the Hardening page)

"Hardening" was the first name of this page and it is still the name of the files (`Deploy\Hardening\*.json`, `Hardening.ps1`).
The page starts with the security lists: protections that are switched on, rules that only log what they would block, a few that
may break something (unticked), and states that `Hardening.ps1 -Check` reports but nothing changes. The ones it changes were applied,
checked after a restart and undone in a Windows 11 LTSC VM (19 Dec 2026); what they block in daily use has not been measured.
The rest are comfort or reliability tweaks for an always-on machine, and **some lower
security**. All of them are on by default except the ones marked `"default": false`.
`Hardening.ps1 -Goal security` (or `declutter`) applies only the items with that goal: use it on a PC that is not an always-on
machine, because the full list turns off sleep and the search indexer.
The ones that lower security: no password when the screen wakes (`no-password-on-wake`), the Remote Desktop clipboard and drive
sharing (`rdp-clipboard`, `rdp-drives`), and, unticked unless you want them, SmartScreen off (`smartscreen-off`) and Defender not
scanning Docker's data folders (`defender-skip-docker`),
Windows Update never restarts a machine anyone is signed in to and has no restart time of its own (`wu-no-restart-while-signed-in`,
`wu-no-scheduled-restart`, the `task-update-reboot*` items: patches then wait for the patch window or a restart you do),
and no driver swaps by Windows Update (`wu-no-driver-swaps`). `wu-install-on-request` (no updates installed at all) is off by default.
The Settings page also turns off the screen saver and the inactivity lock when "never sleep" is ticked.

`Deploy\Hardening\*.json`, shown as tick boxes on the Tweaks page, applied after the driver step, backed up first to
`%ProgramData%\W11PPI\hardening-backup-<time>.json`. Groups: crash resistance (NIC power saving, sleep, disk spin-down,
PCIe ASPM, USB suspend, Fast Startup), no surprise restarts, no prompts after a restart, Windows Update, time sync,
disk space and background load, health watch and service recovery, telemetry and extras off, comfort.
`Deploy\Hardening.ps1 -Check` lists current and wanted values without changing anything; `-Undo` puts back what the machine had before the first apply: every apply writes a backup, and a later one holds the
already hardened values, so each item is restored from the EARLIEST backup in which it existed. The exit code of `-Undo` is 1 when an item could not be put back.
The second pass after the software stage applies the items that were "not on this machine" the first time, because the software
they belong to (the services of Tailscale, Docker and SSH, for the recovery items) was not installed yet; items already right are left alone.
An item with `"default": false` starts unticked: "updates are downloaded but never installed" is one, so by default Windows
still installs security updates, only without restarting by itself (the info panel shows "Restart pending").
A change to the network card briefly drops the network; the deploy waits for the link and the gateway to answer again
and puts the old value back if they do not. Over Remote Desktop, `Hardening.ps1` hands those items to a one-time SYSTEM
task so your session does not matter. A profile can say which items start unticked (`hardening_off` in `Deploy\Profiles`):
Workstation unticks the search indexer, no-password-on-wake and SmartScreen; Media / NAS ticks everything that is on by default.
The item format is in `Deploy\Hardening\README.md`.

## Info panel on the wallpaper (like BGInfo)

`Show-Info.ps1` draws computer name, user, Windows build, uptime, IP addresses, Tailscale address, Remote Desktop state,
access guard status, unexpected restarts, drive health, pending restart, memory, CPU, graphics and disk space on the
wallpaper, in red or amber when something is wrong. A task for every user runs it at sign-in and every 10 minutes
(wizard checkbox on the Desktop page, `desktop.info_overlay`). It draws on `%LOCALAPPDATA%\W11PPI\base.jpg`, which the
wallpaper rotator replaces, so both work together. `Show-Info.ps1 -Out x.png` renders to a file; `-Off` restores the plain picture.
`Maintenance.ps1` (SYSTEM tasks installed by the Hardening items) feeds it the restart and drive health data.

**On any other Windows 10/11 machine** (no deploy needed), as administrator:

```powershell
.\Tools\Install-InfoPanel.ps1                                   # install or update; keeps the settings already there
.\Tools\Install-InfoPanel.ps1 -Corner topright -RefreshMinutes 5
.\Tools\Install-InfoPanel.ps1 -Remove                           # task and files gone, your own wallpaper back
.\Tools\Install-InfoPanel.ps1 -Package D:\InfoPanel             # copy the tool and its settings window to carry elsewhere
```

Or double-click `Tools\Install-InfoPanel.cmd`; both ask for administrator rights. It copies `Show-Info.ps1`, `Wallpaper-Lib.ps1`
and `InfoPanel-Lib.ps1` to `%ProgramData%\W11PPI` and registers the same `W11PPI-InfoOverlay` task as the deploy (the deploy's
`Install-InfoOverlay` and this tool share `Deploy\InfoPanel-Lib.ps1`). `-Package` copies the few files the tool and the
settings window need, in the repo's own layout; on the other machine, double-click `Tools\Install-InfoPanel.cmd` in that copy.
The rows about the access guard, patch window and health data only appear where W11PPI wrote those files. After `-Remove`,
other accounts keep the last panel picture until their wallpaper changes.

**Look and rows:** double-click `Tools\InfoPanel-Settings.cmd` (asks for administrator rights). A small window, in the wizard's
style, for the theme, corner, fonts, size, opacity, the seven colours (picker or `#RRGGBB`), which rows to show and the refresh
interval. **Apply** saves and redraws the panel for your account at once (other accounts at their next refresh); a changed
refresh interval re-registers the task. The window only saves what differs from the theme, so the file stays short.

Settings, in `%ProgramData%\W11PPI\overlay.json` (missing keys use the default; the window writes the same file):

| Key | Default | Meaning |
| --- | --- | --- |
| `enabled` | `true` | the wallpaper rotator draws the panel on each new picture |
| `theme` | `classic` | `classic` (the first look), `northern` (navy, mint, Calibri), `light` (for bright wallpapers) |
| `corner` | `bottomright` | `bottomright`, `bottomleft`, `topright`, `topleft` |
| `size` | `12` | text size at 1080 lines (scales with the screen) |
| `refresh_minutes` | `10` | how often the task redraws (the window or the next install applies it to the task) |
| `hide_rows` | `[]` | row labels to leave out, for example `["CPU", "Graphics"]`; a hidden row takes its extra lines (more networks, more disks) with it |
| `font`, `value_font` | from the theme | labels; values and title (classic: `Segoe UI`, `Segoe UI Semibold`) |
| `title`, `accent`, `label`, `text`, `warn`, `bad`, `background` | from the theme | `#RRGGBB`: computer name, the bar on the left, labels, values, amber rows, red rows, panel |
| `opacity` | from the theme | panel background in percent (classic 73) |

A style key set in the file wins over the theme. A colour that is not `#RRGGBB` and an unknown theme fall back to classic.
The row labels are listed in `Get-InfoPanelRowNames` (`Deploy\InfoPanel-Lib.ps1`).

## PATH safety net

`ensure_on_path` in `config.json` lists commands that must be on PATH after the software stage (python for now,
because its Chocolatey install has missed PATH before). If the command is not found, the app searches the listed
folders, adds the folder (and `Scripts`) to the machine PATH, and reports a failure if it still cannot find it.
