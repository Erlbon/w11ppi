# Code layout, wizard pages and checks

Back to the [README](../README.md).

## Code layout (wizard)

`Deploy\Start-Wizard.ps1` only wires things together. The look is in `Deploy\Wizard\*.xaml` (a shell with the top step
bar, plus one file per page). The behaviour is in `Deploy\Wizard\*.ps1`, one file per page, each offering
`Initialize-*Page`, `Test-*Page`, `Get-*Summary` and `Set-*Config` (`Ui.ps1` holds the shared WPF helpers). Page modules are
dot-sourced, so they use `$DeployRoot` (set in `Start-Wizard.ps1`), never `$PSScriptRoot`, to find the Deploy folder.
To see the layout without opening a window: `powershell -STA -File Deploy\Start-Wizard.ps1 -DryRun -SnapshotDir <folder>`
renders every page to a PNG.

## Code layout (engine)

`Deploy\Start-Deploy.ps1` is the entry script: its parameters, the setup of the run, the stage list and the loop that runs the
stages (and the restart in the middle). The code of each stage is in `Deploy\Engine\*.ps1`, one file per concern: `Core` (log, one
logged step, stage state, running a program with a time limit), `Accounts`, `Settings` (computer, power, lockout, Remote
Desktop, access guard, patch window), `Desktop`, `Software` (pinget, Chocolatey, scoop, local installers, first-logon programs), `Drivers`, `Finalize`
(resume task, removal of the deploy account). Shared with the wizard: `Common.ps1`, `Hardening-Lib.ps1`, `Firewall-Lib.ps1`. The
libraries are dot-sourced and contain only function definitions; they use the entry script's variables (`$Config`, `$DryRun`,
`$WorkDir`, `$Failures`) and `$DeployRoot`, never `$PSScriptRoot` (which in a dot-sourced file is the library's own folder).
`tests\check.ps1` loads the same libraries the same way and calls their functions; it no longer cuts functions out of the source.

Theme: `Wizard\Theme.xaml` holds the control styles and the light palette; `Wizard\Theme.ps1` holds the light and dark palettes.
The window follows the Windows app theme and has a "Switch to dark/light" button. `-Theme dark|light|auto` forces one,
which also works together with `-SnapshotDir`.

## The wizard pages

Users (with the profile dropdown), Settings, Tweaks, Desktop, Software, Drivers, Review (the page's files are still named
`Hardening`). The header band above the step bar carries
the 1/2 logo and says "Step 1 of 2"; the install itself, step 2, has its own progress window with the 2/2 logo.
Try it safely: `powershell -STA -File Deploy\Start-Wizard.ps1 -DryRun`. A dry run changes nothing, so the Users page takes empty
passwords there and you can click through every page; a real run asks for a password that is not empty (at least `min_password_length` characters, 1 by default). Packages can be left out of the default selection
with `"enabled": false` in the pack file.

- **Software:** every program has a short description and an install-method dropdown (pinget, choco, scoop, local, command).
  A package's default is `manager` + `id` in its pack; ids for the other methods go under `sources`
  (`"sources": { "pinget": "M2Team.NanaZip", "choco": "nanazip" }`). Choosing a method with no id is refused with a message.
  `local` runs an installer file from the media (`"sources": { "local": { "path": "Installers\\x.exe", "args": "/S" } }`;
  .msi and .msix are handled too). `scoop` installs machine-wide and is untested.
- **Desktop:** dark mode, file extensions, hidden files, taskbar left, classic right-click menu, hide Widgets and
  Task View, the info panel, and a wallpaper (copy the image to `Deploy\Wallpapers` or give a full path). Written to the Default
  profile with `reg.exe`, so users created by the wizard get it at first sign-in. Only options set to on are written.
- **Wallpaper rotator:** a scheduled task for every user (at sign-in and every N hours) that runs
  `Rotate-Wallpaper.ps1`. Sources: Chromecast archive, public-domain art (Art Institute of Chicago), Bing daily image,
  and your own folder (default `Deploy\Wallpapers`, which Setup copies to `C:\Deploy` with everything else).
  Sources are tried in random order; a dead link or no internet falls through, the folder last. Credit for the current
  picture is in `%LOCALAPPDATA%\W11PPI\current.credit.txt`. The folder source is tested; the online sources were
  checked against the live feeds but not run end to end.
- **Drivers:** SDI (Snappy Driver Installer) runs at `run_when: auto` by default (`Deploy\config.json`,
  `Deploy\Engine\Drivers.ps1`). The engine tests the network first: when the test fails, SDI runs before the software, so a
  missing Wi-Fi or network driver comes in first; when it passes, SDI runs after the software. Set `before_software` or
  `after_software` to fix the slot.

## Checks

```powershell
powershell -File tests\check.ps1
```

Parses all scripts, validates the XML and JSON, dry-runs the engine and the wizard, renders the info panel, runs the health
jobs, and checks every pack, profile and hardening item. It changes nothing on the machine: it reads some state (local groups,
firewall rules, the network test makes a few web requests), and everything it writes goes into one temporary folder that is removed
at the end. An unexpected error in one check counts as a problem and the run goes on; the exit code is 1 when anything failed.
Run it before every change goes into a VM or onto the USB. (Windows PowerShell 5.1 traps it has already caught: `$label:` needs
`${label}`, files must stay ASCII, `$PSScriptRoot` is empty in parameter defaults and wrong in dot-sourced files, and `-and` and `-or`
have equal precedence.)

There is no CI service: the checks run only on your own machine. To run them before every commit and push on your own clone, switch the repository's hooks on once:
`git config core.hooksPath .githooks` (pre-commit: staged scripts must parse and stay ASCII; pre-push: the checks must pass).
