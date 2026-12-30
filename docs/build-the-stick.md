# Build the stick

Back to the [README](../README.md).

## Build the stick

Two steps, the second is one command, or a window (`Tools\Build-Usb-Gui.cmd`, double-click): four steps, Stick (lists the
removable drives and which of them already hold a Windows installer; opens Rufus; or a folder instead), Settings (language,
formats, keyboard, time zone, product key, computer name, with "save as my defaults"), Contents (what goes on it and whether it
fits), Build (the plan, then a live log). It uses the deploy wizard's shell and theme, and it only collects choices: the work is
done by `Build-Usb.ps1` in a hidden process, so the window and the command line cannot disagree.

Every stick also gets App Transfer's `\w11ppi\Read this PC.cmd`, which reads the users and programs of a running Windows
onto the stick for the wizard on the new PC. The Contents page can do that for the PC the stick is built on
(`Build-Usb.ps1 -ReadThisPc`); it is ticked when the new install gets this PC's own name.

> [!WARNING]
> That tick saves a list of users and programs, not files. A new install of Windows deletes the files on the disk. Copy them first:
> run `\w11ppi\Read this PC.cmd` from the stick, or make your own backup.

See
[app-transfer-handoff.md](app-transfer-handoff.md), section 8.

> [!WARNING]
> Make sure that you choose the correct stick in Rufus. Rufus erases all the data on it, and you cannot get it back.

1. **Rufus writes the Windows ISO to the stick** (GPT, UEFI). Rufus is a manual step: it is one portable exe
   (rufus.ie, or `winget install Rufus.Rufus`) and has no command line to drive from a script. Its "Windows User
   Experience" ticks are optional; the next step replaces the `autounattend.xml` Rufus would write.
2. **`Tools\Build-Usb.ps1 -Usb E:`** puts everything else on it (`-Plan` shows what it would do, `-Out <folder>` builds into a
   folder instead). It checks that the stick holds a Windows installer and has room, downloads pinget if it is
   missing, writes `autounattend.xml` from the repo's hand-written one with the values of `Tools\usb-settings.json` filled in
   (language, regional formats, keyboard, time zone, product key, computer name; bad values are refused before anything is
   copied), copies `Deploy` to `sources\$OEM$\$1\Deploy` without `work\`, logs and your own machine presets and records in
   `Deploy\Profiles` (`-Machine <name>` takes that preset and the record it uses; the output says how many files were left out) (and gives the copy's `config.json` the same
   time zone and computer name), copies the collected network and storage drivers to `$WinPEDriver$`, checks the result and writes
   `w11ppi-manifest.txt` (commit, settings, sizes, driver folders). Without a Windows installer on the target it stops and
   tells you to run Rufus first.

### Our own stick, without Rufus or Ventoy (new: tried in a Hyper-V VM, not yet on a PC)

> [!WARNING]
> Make sure that you give the correct disk number. `New-UsbStick.ps1` erases all the data on that USB disk, and you
> cannot get it back. Run it with `-ListDisks` first, and type the number again only when the name and size are correct.

`Tools\New-UsbStick.ps1 -Disk <number> -Iso <file>[,<file>...]`, in an administrator PowerShell (`-ListDisks` shows the
USB disks and what is on them, `-Plan` shows what it would do). It wipes the USB disk (only a USB disk that does not hold the running Windows is
accepted, and you type its number again to confirm; when there is something on it, or Windows calls it a fixed disk, as with most USB
backup disks, you also type ERASE. `-Yes` skips both questions). A disk that holds an ISO you gave, the `-RescuePe` file or W11PPI
itself is refused. Then it makes a FAT32 boot partition (1 GB, whatever the number of ISOs) and an
NTFS data partition, and unpacks each Windows ISO into `win\<name>\`. The boot partition gets Windows' own boot manager with
one menu line, "W11PPI - install Windows" (no timeout, so nothing starts by itself), and ONE shared WinPE: the newest ISO's,
with a start script added. In WinPE the script lists the installers on the stick by number (with one, it starts it without
asking) and runs that folder's Setup with its answer file. Then `Build-Usb.ps1` fills each folder (answer file, `Deploy` in
`sources\$OEM$\$1\Deploy`, Setup drivers once in the stick's `$WinPEDriver$`). Setup runs from the stick, so Deploy reaches
`C:\Deploy` as on a Rufus stick. Works with Secure Boot on. Why one shared WinPE: Windows' boot manager only boots a WIM
from the partition it started from (the FAT one), so one menu line per ISO would mean one WIM per ISO there.
`-RescuePe <boot.wim>` puts a ready rescue Windows PE (Ianitor's) on the stick in place of the shared one, as it is (no
start script: Ianitor finds the installers on the stick itself). The menu line then reads "IANITOR - WindowsPE Rescue disk
and Pre-Installer", and the boot partition must be big enough for it (`-BootSizeGB`; `-Plan` says how big). Linux images
are planned as further menu lines (Linux will need Secure Boot off); the window (`Build-Usb-Gui`) does not offer this
stick yet.

By hand instead (what the script does): copy `autounattend.xml` to the USB root and `Deploy` to `<USB>\sources\$OEM$\$1\Deploy`
(Setup copies it to `C:\Deploy`); or put `Deploy` at the USB root, and the first logon command copies it.

Optional extras, kept in `Deploy`:

4. Offline drivers: put the portable Snappy Driver Installer folder (SDI from sdi-tool.org: SDI_R####.exe or SDI_x64_R####.exe; or
   SDIO, Snappy Driver Installer Origin, from snappy-driver-installer.org: SDIO_R####.exe or SDIO_x64_R####.exe; with driver packs,
   indexes) in `Deploy\SDI`, so it lands in `C:\Deploy\SDI`. It can be several GB, so format the USB as NTFS.
   It is off by default; with `"enabled": true` (under `drivers.snappy_driver_installer` in `config.json`, or the Drivers page) the engine starts it and waits until you close it, at most 60 minutes
   (`wait_minutes` under `snappy_driver_installer`, 1 to 720): after that it closes it and goes on, so a machine nobody sits at
   still finishes. Nothing is downloaded.

5. pinget (see [software.md](software.md), "pinget: programs from winget's catalogue on LTSC"): `Tools\Download-Pinget.ps1` puts
   it in `Deploy\Pinget` (the stick builder runs it for you). Without it the deploy downloads the same pinned file itself.

6. Installers from GitHub releases: `Tools\Save-Releases.ps1` saves Dossier's `dossier-setup.exe` (newest Erlbon/dossier release)
   and Roda's `RodaSetup_x64.exe` (newest `roda-*` pre-release of Erlbon/roda, once there is one) into `Deploy\Installers`, each
   checked against the SHA-256 GitHub publishes and recorded in `Installers\releases.json`. The engine checks it again before it
   runs the file. Without the file the program is greyed out in the wizard, with the reason.

Use official Microsoft media (Windows 11 Enterprise LTSC 2024, 24H2, build 26100); this project does not name, link or
support any other image. LTSC needs a volume or OEM licence: the product key in the answer file only picks the edition and does not
activate Windows. (`Tools\inbox-net-ids-win11-26200.csv` was read from a build 26200 Windows; see [drivers.md](drivers.md).)
