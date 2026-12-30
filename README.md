<img src="assets/w11ppi-logo-512.png" alt="" width="64" height="64">

# W11PPI

W11PPI is the Windows 11 pre/post-installer, in two parts:

- **1 - W11 Pre-installer** builds the install stick (answer file, Deploy folder, drivers; Rufus or Ventoy):
  `Tools\Build-Usb.ps1`, or `Tools\Build-Usb-Gui.ps1` in a window.
- **2 - W11 Post-installer** is the wizard and engine that run on the new machine once Windows is installed:
  `Deploy\Start-Wizard.ps1` and `Deploy\Start-Deploy.ps1`.

<picture><source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/wizard-dark.png"><img src="assets/screenshots/wizard-light.png" alt="The W11PPI wizard, Software page" width="720"></picture>

**One author, started 2026-10-20. Read "What it does to your PC" below before you run it.**
The current version has not been through a complete install yet; earlier versions have (see Status). Read the Status section before you use it on a machine you care about.
W11PPI is not affiliated with, endorsed by or sponsored by Microsoft, Rufus, Ventoy, Chocolatey, winget, Snappy Driver
Installer or Tailscale; the names are only used to say what it works with. There is no warranty (GPL-3.0, see Licence).

Inspired by Rufus (a stick you can boot an installer from), Ventoy (several ISOs on one stick, an answer file per ISO) and the
Windows Post-Install Wizard, WPIW (a wizard that installs a chosen set of programs with their dependencies and silent
switches after Windows is installed). It is an ad-hoc tool for two home machines, not a framework.

Unattended first-boot setup for Windows 11 Enterprise LTSC 2024 (24H2, build 26100) from a USB stick, for a home server (media/NAS or
AI desktop) that is mostly reached remotely. Disk selection stays manual. Everything after the disk page is automatic,
except the wizard in the middle where you choose users, settings and software.

## What it does to your PC

> [!WARNING]
> Use W11PPI only on a PC that you can install again. W11PPI has no uninstall. `Hardening.ps1 -Undo` puts back the
> tweaks, but only a new install of Windows removes the rest.

Everything the wizard shows on its last page is applied; the list below is the whole of it. `tests\check.ps1` and every
`-DryRun` switch change nothing.

- **Accounts.** A temporary administrator `deploy-tmp` with no password (a password in `autounattend.xml` would be public
  anyway: anyone with the stick, or this repository, could read it). It can sign in only at the machine's own screen
  (Windows allows a blank-password account no network or Remote Desktop logon, the deploy denies it those logons as well,
  and lets it expire after 3 days) and is deleted at the end, but only
  when another administrator is ready. The users you choose are created (administrator or standard) with the passwords you type.
- **Network exposure.** Remote Desktop is off unless you switch it on; then it is opened to the addresses you list. The deploy
  can install a SYSTEM task, the access guard (every 15 minutes), that reports, or, only if you ask, repairs access settings.
- **Windows policies and settings.** Account lockout, time zone, computer name, power plan (never sleep, no inactivity lock),
  Windows Update and restart policy, a patch window (SYSTEM task; the third Sunday of the month at 03:00 unless you choose otherwise), telemetry and Copilot/Recall policies, Defender protections and attack surface rules, Edge and
  Start-menu defaults, and the tweaks listed in [docs/tweaks.md](docs/tweaks.md) ("Tweaks"). Settings then says "Some settings are managed by your
  organization" for the policy-controlled ones. `Hardening.ps1 -Undo` restores the tweaks; nothing restores the rest.
- **Software.** Chosen programs are installed from the internet at install time with pinget (Devolutions' portable winget
  client, pinned and checked, see "pinget" below), Chocolatey as its backup (its official install script is downloaded and run,
  only when a package needs it) or scoop, unpinned; or from installers you put on the stick.
  The package ids are written from memory and unverified. Run code from the internet only if you accept that. In detail:
  Chocolatey's install script is downloaded from community.chocolatey.org and run with `Invoke-Expression`, scoop's installer is
  downloaded from get.scoop.sh and run, packages are not pinned to a version and nothing is checked against a hash, so what you get
  is whatever those sources serve that day. The network test passes when community.chocolatey.org **or** github.com answers; with
  only the Chocolatey site down the Chocolatey packages fail (and are listed) but the pinget, scoop and local ones still run.
  The Media / NAS profile ticks FileZilla Server (an FTP server: it opens a network service) and Docker Desktop (a paid licence
  for larger companies); the wizard's Software page says so next to each, and nothing is ticked that you do not see.
- **Background tasks.** SYSTEM tasks: patch window, access guard, health checks (event watch, disk health, weekly cleanup);
  per user: the info panel on the wallpaper and, only if you tick it on the Desktop page (it is off by default), the wallpaper
  rotator, which downloads pictures every few hours from public sources (a GitHub list of Chromecast pictures, the Art Institute
  of Chicago, optionally Bing).
- **Not done:** no Wi-Fi network is joined. On a machine with Wi-Fi only the software stage fails with "no network" unless you
  connect Wi-Fi in the first minute (the network test names a missing network driver, but nothing joins a network).

The names of the scheduled tasks and folders it creates are listed in [docs/rules.md](docs/rules.md) ("Names on your PC").

## Status (started 2026-10-20, updated 2026-12-30)

**Pre-release.** The latest changes have passed the checks in `tests`, but nobody has done a complete install with them:

- the move of a user's files from the old PC (8 Dec);
- the fixes of 30 Dec: how files are moved, what happens after a power cut, who can sign in when there is no administrator, the
  Remote Desktop firewall rule and the stick builder.

**Complete runs in a Hyper-V VM, October 2026.** There were four, from the install image to the end state:

- Run 1 had four problems, which were then fixed. The engine also stopped once without a message, and the cause was never found.
- Run 2 was clean, with the whole catalog.
- Run 3 used the owner's preset. It worked, with two listed problems.
- Run 4 was clean, with the deploy account's lock-down switched on (the real configuration) and the core programs.

The runs covered Setup, the answer file, the restart in the middle, all the stages, the last restart and the removal of the deploy account.
Chocolatey installed the programs. These runs used a Windows image of build 26200, not the official build 26100 image that this README asks
for. A run with the official image is still to do.

**Programs, 19 Dec 2026.** This test was in a Windows 11 LTSC VM, with the protections of the Tweaks page switched on. The software stage ran
67 of the 74 programs in the catalog, and 63 were installed. The other four:

- WhatsApp had no package. It is out of the catalog now.
- The download of AIMP was gone.
- Docker Desktop and LLVM did not finish, because the disk was full.

Real hardware: three installs, through the wizard itself and on Wi-Fi, with all software installed by Chocolatey (before the
pinget switch of 6 Dec 2026). The driver stage did not run on them (no SDI driver packs were found at the time).

Not verified: driver installation with SDI packs or with W11DI ([driver installer](https://github.com/Erlbon/W11DI)), scoop, local installers, and a
complete install with pinget.

The list of known gaps is in [docs/troubleshooting.md](docs/troubleshooting.md).

## What you need

- Official Microsoft media: Windows 11 Enterprise LTSC 2024, 24H2, build 26100. This project does not name, link or support any
  other image. LTSC needs a volume or OEM licence: the product key in the answer file only picks the edition and does not
  activate Windows.
- A USB stick, formatted NTFS if you add Snappy Driver Installer packs (they can be several GB).
- Rufus (one portable exe: rufus.ie, or `winget install Rufus.Rufus`), unless you use W11PPI's own stick builder.
- A Windows PC with internet to build the stick on, and administrator rights on the new machine.
- Optional: a Hyper-V host to try it first ([docs/hyper-v.md](docs/hyper-v.md)).

## Build the stick

Two steps. The second is one command, or a window (`Tools\Build-Usb-Gui.cmd`, double-click).

> [!WARNING]
> Make sure that you choose the correct stick in Rufus. Rufus erases all the data on it, and you cannot get it back.

1. **Rufus writes the Windows ISO to the stick** (GPT, UEFI). Rufus is a manual step.
2. **`Tools\Build-Usb.ps1 -Usb E:`** puts everything else on it (`-Plan` shows what it would do, `-Out <folder>` builds into a
   folder instead).

W11PPI can also make its own stick, without Rufus or Ventoy (`Tools\New-UsbStick.ps1`): tried in a Hyper-V VM, not yet on a PC.
It erases the whole USB disk that you give it: read the warning in [docs/build-the-stick.md](docs/build-the-stick.md) first.
Every stick also gets App Transfer's `\w11ppi\Read this PC.cmd`, which reads the users and programs of a running Windows
onto the stick for the wizard on the new PC.
All the details, the extras (offline drivers, pinget, installers from GitHub releases), "Read this PC" and doing it by hand are
in [docs/build-the-stick.md](docs/build-the-stick.md).

## Run it

> [!WARNING]
> Make sure that you choose the correct disk in Windows Setup. A partition that you delete or format there loses all
> its data, and you cannot get it back.

1. Boot from the stick, pick edition and disk yourself, click Next. The answer file does the rest of Setup and logs in as `deploy-tmp`.
2. The wizard opens (seven pages): users, settings, tweaks, desktop, software and drivers, then Review > Start.
3. The engine runs the stages one after the other (accounts, settings, drivers, hardening, desktop, software, finalize), with a
   progress window. A restart in the middle resumes by itself.
4. At the end the deploy account is deleted and the computer restarts, unless "Never restart by itself" is ticked.

Logs are in `C:\Deploy\work\deploy-*.log`; problems are listed in `C:\Deploy\work\failures.txt`. If the wizard does not come up,
start it by hand in an administrator PowerShell:
`powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C:\Deploy\Start-Wizard.ps1`.
The whole timeline is in [docs/how-it-runs.md](docs/how-it-runs.md).

Try the wizard safely, with nothing changed: `powershell -STA -File Deploy\Start-Wizard.ps1 -DryRun`.

## More

- [docs/build-the-stick.md](docs/build-the-stick.md): Rufus, `Build-Usb.ps1`, our own stick, extras, by hand.
- [docs/how-it-runs.md](docs/how-it-runs.md): the timeline, and running again without questions (Export script, default folder).
- [docs/rules.md](docs/rules.md): the rules the deploy follows, and the names it uses on your PC.
- [docs/drivers.md](docs/drivers.md): collecting drivers, vendor packs, SDIO, W11DI.
- [docs/tweaks.md](docs/tweaks.md): the Tweaks page, the patch window, the info panel, the PATH safety net.
- [docs/software.md](docs/software.md): pinget on LTSC, programs at the first sign-in, profiles from App Transfer lists, saved
  installers, the modular catalog, SDI themes.
- [docs/code-layout.md](docs/code-layout.md): wizard and engine code, the wizard pages, the checks.
- [docs/troubleshooting.md](docs/troubleshooting.md): troubleshooting and known gaps.
- [docs/hyper-v.md](docs/hyper-v.md): try it in a Hyper-V VM.
- [docs/app-transfer-handoff.md](docs/app-transfer-handoff.md): the App Transfer hand-off list.
- [docs/roadmap.md](docs/roadmap.md): what is planned, and where each part stands.

## Licence

GPL-3.0-or-later; see `LICENSE`. W11PPI is free and open source; I will not sell it. It does not contain or download Windows: you bring your own ISO and your own licence. LTSC needs a volume or OEM licence, and the key below does not activate it. The product key in `autounattend.xml` is Microsoft's published generic setup key, which only picks the edition and does not activate Windows, and the temporary account that runs the deploy, `deploy-tmp`, has no password at all; both are meant to be public.

## Contact

<!-- erlbon-contact:start block -->
**Questions, ideas and bug reports**

Write to [erlbon@proton.me](mailto:erlbon@proton.me). Say which version you have (Help > About) and what you did; a debug log helps, where the app has one.

**Security problems**

Please do not post them in public. Write to [erlbon@proton.me](mailto:erlbon@proton.me).

**Who answers**

Erlbon software is made by one person in spare time. Expect an answer in days, not hours.
<!-- erlbon-contact:end -->

Contact page: [erlbon.github.io/contact](https://erlbon.github.io/contact/)

---

<a href="https://erlbon.github.io"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/erlbon/erlbon-solid-white.svg"><img src="assets/erlbon/erlbon-solid-black.svg" alt="erlbon" width="32" height="32"></picture></a>
[Made by erlbon](https://erlbon.github.io)
