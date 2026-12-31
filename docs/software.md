# Software: pinget, first sign-in programs, App Transfer profiles, saved installers, the catalog, SDI themes

Back to the [README](../README.md).

## pinget: programs from winget's catalogue on LTSC

LTSC has no Microsoft Store and so no winget. The programs come from winget's catalogue through **pinget** (github.com/Devolutions/
pinget, MIT licence), a portable winget client: one signed exe, no Store, no runtime libraries. Settled 6 Dec 2026: pinget first,
Chocolatey as backup; the winget files and `Tools\Download-Winget.ps1` are gone.

- **The pin.** Version 0.16.0, its address and the zip's SHA-256 are written in `Deploy\Common.ps1` (`$PingetPin`, the same pin
  as Ianitor's builder). `Tools\Download-Pinget.ps1` fetches it into `Deploy\Pinget`; without it the engine downloads the same
  file. Either way the zip must have that SHA-256 and `pinget.exe` a valid signature from Devolutions, or it is not used.
- **Where it stays.** `C:\Program Files\pinget`, on the PATH of every account, so users can install with it later.
- **How it installs.** `pinget install --id <id> --exact --source winget --scope machine --silent`: every program for every
  account (the deploy account is deleted at the end). A program whose only installer is per-user is refused with that reason. An
  MSIX package (NanaZip, WinDbg) has no machine-wide installer: pinget downloads it and the engine provisions it for every account
  (`Add-AppxProvisionedPackage`). pinget checks each installer against the SHA-256 in winget's manifest.
- **The backup.** When pinget fails or runs over the time limit and the package has a Chocolatey id (`"sources": { "choco": "..." }`),
  it is tried once with Chocolatey, which is installed only then (checkbox on the Settings page, `settings.choco_backup`, on by
  default). **Python never comes from Chocolatey** (6 Dec 2026): its packages have no `choco` id, and the backup skips every
  package whose key starts with `python`.

## Programs installed at the first user's first sign-in

Some programs belong in one person's own account: Dossier (its updater keeps it current there), Claude desktop and the
`claude` command. A package with `"first_logon": true` is not installed by the deploy. The engine copies what it needs to
`C:\ProgramData\W11PPI\FirstLogon` (local installers with their SHA-256) and writes `first-logon.json`, and registers the task
`W11PPI-FirstLogon` for the user named in `settings.first_logon_user`. At that user's sign-in `Deploy\FirstLogon.ps1` opens a window
that says what it installs, from where, installs each program for that user only (pinget `--scope user`, a local installer, or a
PowerShell line for `command`), and marks each step done under `HKCU\Software\W11PPI\FirstLogon` so it never runs twice. Its log:
`%LOCALAPPDATA%\W11PPI\first-logon.log`.

## A profile from an App Transfer list (what a PC had)

A profile file in `Deploy\Profiles` can point at an App Transfer list (format 1, `docs\app-transfer-handoff.md`):
`"record": "Records\\EXAMPLE-PC-2026-12-06.json"`. It is read by App Transfer's own reader (the same code that reads hand-offs on
the stick), and the wizard lists the profile like any other:

- a program the list ticks and the catalog has (by its manager and id, or by the catalog's `sources.pinget` / `sources.choco`)
  ticks that catalog program;
- a program with a winget/pinget id but no catalog entry joins the catalog under "From the record (not in the catalog)", ticked
  (`settings.record_tick_extras`);
- a program the list leaves unticked is a guess: listed, but unticked (`settings.record_tick_guesses`);
- the list's `not_matched` rows are listed "by hand" in the end report;
- `"skip": { "<key or id>": "why" }` drops a row (WSL is a settings item, for example); `"add": [keys]` ticks more.

`Records\EXAMPLE-PC-2026-12-06.json` is an example list (the example machine preset and the tests use it). Your own records stay
out of git, as your machine presets do (`.gitignore`).

A machine preset's `"default_profile"` (example: "Example PC") is picked when the wizard opens, and decides what is installed
when no wizard ran.

## Saved installers (install without downloading)

`Tools\Save-Installers.ps1`, run on a PC with internet before you build the stick, saves the installers of the programs into
`Deploy\Installers` with `winget download` (Chocolatey's own download command is a paid feature, so only programs with a winget id
can be saved). By default it saves **every open-source program** of the catalog (the `license` field of the packs); the rest of the
options:

| option | meaning |
| --- | --- |
| `-Chosen <config.chosen.json>` | the programs ticked in a wizard-made config, any licence |
| `-Id a,b` | just these pack ids |
| `-All` | every program, closed ones too |
| `-Plan` | show what would happen; downloads and changes nothing |
| `-NoUpdate` | leave what is already saved as it is; new programs are still saved |
| `-Force` | download again whatever is there |

A program's `depends_on` come along. Each program gets `Installers\<id>\<installer>` and an entry in `Installers\manifest.json`
(version, SHA256, size, licence, installer type and the silent switches, taken from winget's manifest, with the usual switches for
NSIS, Inno and Burn installers when it names none). Running the script again **updates**: a newer version in winget is downloaded
and checked, then replaces the old file; a current one is left alone; a missing or changed file is fetched again. A program that is
only a zip or a portable exe has no installer to run silently, and one without a winget id has nothing to download: both stay on
their online method and are listed at the end.

What the deploy does with them: the wizard starts a saved program on the **local** install method (the tooltip says "saved installer:
version ...") and writes it that way into the chosen config; a run without the wizard (the Export script, the default config) converts
it the same way. Before installing, the engine checks the file against the SHA256 in the manifest. A file that has changed is not
installed: a program on its online method stays online (with a warning), one the wizard pointed at the file is listed as a failure.
A saved installer that fails is tried once more online, through pinget. The tool saves the installer for every account of the PC. A program
that has only a per-user installer stays on its online method.

`settings.prefer_saved_installers: false` turns all of this off. The files are not in git (only `Deploy\Installers\README.txt` is).

## The catalog is modular

The programs are not in `config.json` any more. Each category is a small file in `Deploy\Packs\` and each profile
one in `Deploy\Profiles\`; adding a program, a category or a profile is a new line or a new file, with no script
changes. Packages can say what they depend on (`depends_on`, installed first and ticked together), give choco
parameters (`params`), silent switches for local installers (`args`), an after-install command (`post`) and a longer
time limit (`timeout_minutes`). `Deploy\Packs\README.md` has the whole format and `Deploy\Packs\_example.json` a working example.
`config.json` keeps only the machine settings (users, RDP, desktop, drivers).

## SDI themes (your own)

The driver installer keeps its settings as lines like `"-theme:Coax"` in `sdi.cfg` next to the exe; the Drivers page has an "SDI theme"
and an "SDI language" field (`drivers.snappy_driver_installer.theme` and `.language`; empty keeps SDI's own setting) and the deploy
writes them into the deploy copy's `sdi.cfg`. To use a theme of your own, put `Deploy\SDI-themes\<name>.txt` (and a folder `<name>\` with
its images, if it has any) next to the other files: the driver step copies it into SDI's `tools\SDI\themes` before it sets the theme.
`Deploy\SDI-themes\` is git-ignored, so your themes stay on your PC and go on your stick. The generator the author used for his
theme is not part of this repository.
