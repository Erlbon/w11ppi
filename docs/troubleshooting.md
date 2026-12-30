# Troubleshooting and known gaps

Back to the [README](../README.md).

## Troubleshooting

- **Wizard is behind other windows or off-screen:** click its taskbar icon; or close it and start it again (see the timeline in [how-it-runs.md](how-it-runs.md)).
- **"Run as administrator":** you started it from a normal window; accept the UAC prompt, or use an elevated PowerShell.
- **A package is on the failure list:** read `failures.txt`, and what the installer itself printed in
  `work\packages\<manager>-<id>.log` (the failure line names the file; a Chocolatey backup attempt has its own log, an
  after-install command `.post.log`); "did not finish within N minutes" is the 5-minute rule. VLC's
  download server (get.videolan.org, a Let's Encrypt certificate) was seen stalling from the VM; the other packages were fine.
- **The deploy does not restart:** that is the "Never restart by itself" setting; the log ends with `RESTART NEEDED`.
- **Locked out of remote access:** the guard only repairs when you set `"repair"`; in report mode it can only tell you. If you are
  locked out, a screen and keyboard at the machine are the fallback, and `C:\ProgramData\W11PPI\access-guard.log` says what it tried.

## Known gaps

- Two of the four complete VM runs were clean, and three real installs were done (see "Status" in the [README](../README.md)).
  The VM runs did not use the official Windows image that the README asks for. The real installs used the wizard and Wi-Fi, and installed all software with Chocolatey. The driver stage did not run on them.
  The lock-down of `deploy-tmp` was applied and the account removed in run 4, but nobody tried a network or Remote Desktop
  logon as `deploy-tmp` to see it refused.
- Package IDs were written from memory; the ID check reports which are wrong.
- Docker Desktop needs WSL2 and a restart; its first-run setup is not automated.
- `scoop` is implemented (machine-wide install of the package manager, then the packages) but has never been run.
- Roda has no all-users installer release yet (a `roda-*` pre-release with `RodaSetup_x64.exe`, `/S /ALLUSERS`): until then it is
  greyed out in the wizard.
- The network test's failure paths (no adapter, no address, no DNS) are written but only the "works" path has been exercised.
- W11DI (driver installer) has no download yet. To use its tick on the Drivers page, build it from [its repository](https://github.com/Erlbon/W11DI) first.
- The SDI folder is not in the repo (size, third-party files). The start step is untested, and `extra_args` (empty by default)
  would rely on SDI's own command-line options, which are unverified. Where it is looked for, by the wizard and the engine alike:
  the program picked with "Browse for SDI...", the configured folder (`C:\Deploy\SDI`), then `\Deploy\SDI`, `\SDI*`, `\install\SDI*`
  and `\Tools\SDI*` on every local W11PPI drive (so an SDI folder on the install stick is found by itself; no search of the whole disk).
  A W11PPI drive has `w11ppi-manifest.txt`, `w11ppi\stick.id`, `Deploy\Start-Wizard.ps1` or `sources\$OEM$\$1\Deploy\Start-Wizard.ps1`;
  other drives are never searched, and on the system drive (C:) only `\Deploy\SDI` counts, because every user can make a folder at the top of C: and the engine runs the program it finds as administrator. An SDI on another stick needs "Browse for SDI...".
  If several are found, a copy with driver packs wins, then the newest release. It is used where it was found: the theme and
  language are written into that copy's `sdi.cfg`.
- Wallpaper pictures: run `Tools\Download-Wallpapers.ps1` once on a PC with internet; it fills `Deploy\Wallpapers\Chromecast`
  (resumable, skips dead links, writes `credits.csv`). The photos belong to their photographers, so keep the folder to your own machines; note that the wallpaper rotator fetches
  from the same list on every machine it is installed on, at run time.
- The hardening items, access guard, info panel and health tasks have only been dry-run or run on this laptop's read paths,
  not applied on a real target.
- `New-UsbStick.ps1` shows no progress while it copies: it prints "Unpacking ..." and then nothing for many minutes
  (robocopy runs with `/NP`). A USB stick may write at about 8 MB/s, so a 6 GB ISO takes over 10 minutes and looks stuck.
  Wanted: a progress bar for the unpacking (bytes copied of the total, speed, time left), and the same for the other long copies.
