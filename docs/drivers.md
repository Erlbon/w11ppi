# Drivers

Back to the [README](../README.md).

## Drivers collected from a working computer

For a machine you will install again (the media server, the AI desktop), collect its drivers once while the old Windows still
runs, and the next install brings the network card up by itself, with no driver installer and no download.

- **Which drivers matter:** the ones the deploy cannot do without, in this order. (1) **Network**: Ethernet and Wi-Fi (class
  `Net`). Windows 11 has most Intel and many Realtek ones built in; a newer Realtek 2.5 Gb chip, or a MediaTek or Realtek Wi-Fi
  card, is the usual gap, and without it nothing else downloads. (2) **Storage controllers** (`SCSIAdapter`, `HDC`: Intel RST/VMD,
  RAID, some NVMe): the exported copy is for after the install; if Setup itself cannot see the disk, put the same driver folder in
  `<USB>\$WinPEDriver$` instead and Setup loads it by itself before the "Where do you want to install Windows?" page. Everything
  else (graphics, audio, chipset, Bluetooth) is optional; graphics drivers are large and better left to the package manager.
  Windows' own inbox drivers are never exported, because every fresh install has them.
- **How to collect:** on the working computer, in an elevated PowerShell,
  `Tools\Export-Drivers.ps1 -List` shows what would be exported (only drivers a vendor added), and `Tools\Export-Drivers.ps1`
  exports network and storage drivers into `Deploy\Drivers\<board or model name>\`, one folder per driver package, plus
  `machine.json` (maker, model, motherboard) and `drivers.txt`. Add `-Class Net,SCSIAdapter,HDC,Bluetooth,Media` for more,
  `-AllClasses` for everything. Run it once per computer; the folders sit side by side in `Deploy\Drivers`.
  **No working old Windows (a new or blank machine)?** Three routes, best first. (1) Let the deploy tell you: when the network
  test fails it names every network chip that has no driver, with its PCI or USB id (for example `VEN_10EC&DEV_8125`, a Realtek
  2.5 Gb chip) and a lookup link, in the log and in `work\missing-network-drivers.txt`. Open the link on another computer, download
  that chip's driver (the board maker's support page for the exact board model is the safest source; the chip maker's site
  works too), unzip it into a folder holding the `.inf` files, put it in `Deploy\Drivers` (a folder without `machine.json` is
  used on every computer) and run the deploy again. (2) Branded PCs and laptops (Dell, HP, Lenovo): the maker's "driver pack"
  for the exact model has the network drivers in one download. (3) Know the board before you buy or install: the board maker's
  page lists the LAN and Wi-Fi chips, so you can fetch them before the first install.
  **Is a chip supported out of the box?** There is no official list, but the answer is in Windows itself: every inbox driver is
  an `.inf` naming the exact ids it supports. `Tools\Find-InboxNic.ps1 -Id VEN_10EC&DEV_8125` (or `-Name I226`) reads them from
  `C:\Windows\INF` (ignoring `oem*.inf`, which a maker or Windows Update added later) and says INBOX or NOT INBOX; `-InfDir` points
  it at a mounted `install.wim` of the real ISO instead. The full list for Windows 11 build 26200 (1,428 chip ids with names) is
  `Tools\inbox-net-ids-win11-26200.csv`; open it in a spreadsheet and search the chip name. On that build, for example, the Realtek
  RTL8125 2.5 Gb, RTL8168, Intel I225-V, Intel AX200/AX210 Wi-Fi and Realtek USB GbE are inbox, while the Intel I226-V, MediaTek
  MT7921 and Realtek RTL8852AE Wi-Fi and Aquantia AQC107 are not. Windows Update could still deliver a driver for a chip that
  is not inbox, but only when online (and the deploy blocks driver updates on purpose), so for the "not inbox" ones plan to
  bring the driver. The list comes from the Windows that read it, so a newer or older build can differ a little. Keep the folder you end up with: it is
  the same kind of folder `Export-Drivers.ps1` makes, and the next install of that machine needs nothing.
- **How it is used:** the first deploy stage runs `pnputil /add-driver ...\*.inf /subdirs /install` for every folder that fits.
  A folder with `machine.json` is used only when the motherboard name (or, for branded PCs, maker plus model) matches; a
  home-built PC's placeholder text such as "System Product Name" never counts as a match. Then the network test runs (waiting up
  to 45 seconds for the adapter to get an address); only if it still fails does the driver installer come into play. Wizard:
  checkbox and a list of the folders found, on the Drivers page (`drivers.local_drivers`). The folders are vendor files, so
  they are not in git.

### Drivers from other sources: a vendor pack (Dell example), SDIO

SDI is one source, not the only one. Anything that unpacks to `.inf` files works as a folder in `Deploy\Drivers`, and the deploy installs
it with `pnputil` before the network test. Example, a Dell OptiPlex 7090 (the same steps fit other Dell models, and HP and Lenovo
driver packs):

1. Get the pack for the exact model from Dell: on Dell's support page for the model, Windows 11, category *Systems Management*,
   "Dell Command | Deploy Driver Pack" (see Dell's articles
   [000124139](https://www.dell.com/support/kbdoc/en-us/000124139/dell-command-deploy-driver-packs-for-enterprise-client-os-deployment) and
   [000131045](https://www.dell.com/support/kbdoc/en-my/000131045/obtaining-the-driver-pack-file-for-operating-system-deployment-to-latitude-optiplex-and-precision-workstation-systems)).
   Older packs are a `.cab`; newer ones are a self-extracting `.exe`.
2. Unpack it into `Deploy\Drivers\Dell-OptiPlex-7090\`. A `.cab`: `expand.exe -F:* "<pack>.cab" "Deploy\Drivers\Dell-OptiPlex-7090"`. A self-extracting
   `.exe`: run it and use the extract-to-folder option Dell's article describes for that pack (this project has not tried it).
3. Put a `machine.json` in that folder so it is used only on that model. On the Dell, in PowerShell:
   `Get-CimInstance Win32_ComputerSystem | Select-Object Manufacturer, Model`, then write
   `{ "manufacturer": "Dell Inc.", "model": "OptiPlex 7090", "board": "" }` (a branded PC is matched by maker plus model; leave the
   board empty). The wizard's Drivers page lists the folder and says whether it is used on the computer it runs on.
4. A pack holds the drivers of every device of the model (hundreds of MB). Delete the categories you do not want (audio, video, ...) to keep the
   stick small; the network, storage and chipset ones are the ones that matter for a deploy.
5. If Setup itself cannot see the disk, or the deploy needs the network card before anything else, also copy that driver's folder as
   `Dell-OptiPlex-7090\Net-<name>` (or `SCSIAdapter-<name>`, `HDC-<name>`): folders named like that are also copied to
   `$WinPEDriver$` on the stick, where Setup loads them (the class prefix is what `Build-Usb.ps1` looks for). The same files are installed
   by the deploy as well.

An `.exe` that installs a driver (Intel Driver & Support Assistant, an AMD chipset installer) is not a driver pack: add it as a `local`
package with its silent switches, or a `pinget` or `choco` id if it has one (see "The catalog is modular" in [software.md](software.md)).

SDIO (Snappy Driver Installer Origin) is used the same way as SDI: put its portable folder in `Deploy\SDI` and tick the option; the
program is found by name (`SDIO_x64_R####.exe` before `SDIO_R####.exe`, the 64-bit build first, the same as SDI). Both are third-party tools and
are not in this repository. Command-line switches for them go in `extra_args`, which this project does not set and has not verified
(the SDIO manual and its forum list switches such as `-autoinstall` and `-autoclose`; test them on a spare machine first).
The SDI theme and language fields write `-theme:` and `-lang:` lines into `sdi.cfg`, which SDI uses; whether SDIO reads them the
same way has not been checked.

### W11DI: the careful driver installer (not public yet)

> [!NOTE]
> You cannot get W11DI yet: its repository is not public. Use SDI, or drivers collected from a working computer. The rest of
> this section is for when W11DI is out. It has not been run on a real install yet.

W11DI (driver installer, a separate program) reads the same SDI/SDIO driver packs with its own rules and installs headless, with no
window. It came out of a laptop where SDI put a Windows 7-era vendor driver on the USB3 controller and the port stopped working.
It installs a missing driver only when the match is exact and the driver is made for Windows 10/11; upgrades go only to devices that
are not core devices (mode `Default`; `Missing` = missing drivers only); working USB, storage, chipset and other core drivers are
never replaced. It backs up the drivers it replaces, and `C:\Deploy\W11DI\W11DI.exe -Undo` in an administrator prompt takes the last
run back out.

- **Where it runs:** in `drivers_before`, after the collected drivers and before the network test, so a missing Wi-Fi driver is in
  before anything downloads. SDI, when ticked as well, still runs after it on its own terms.
- **The program:** run `Tools\Publish.ps1 -Target <your W11PPI folder>\Deploy\W11DI` in the W11DI repository (W11DI.exe with 7z.exe and
  7z.dll beside it: the new machine has no 7-Zip that early). `Deploy\W11DI` goes onto the stick with the rest of `Deploy`.
  Also found in `\W11DI*`, `\install\W11DI*` or `\Tools\W11DI*` on a W11PPI drive
  (not on C:, where every user can make such a folder). Not in git.
- **The packs:** the `drivers` folder of the SDI copy that is found (or `drivers.w11di.packs`). Build the index on the computer that
  makes the stick, so the new machine does not spend 12 minutes on it: `W11DI.exe -Packs <SDI folder>\drivers -Index`. The index is
  the `W11DI-index` folder next to the packs; copy it along with them.
- **Settings:** `drivers.w11di` in `config.json` (`enabled`, off by default; `mode`; `folder`; `packs`; `wait_minutes`, 30). The
  example machine preset turns it on. The wizard's Drivers page has a tick, the mode and a line that says whether the program and the packs
  were found.
- **Time limit:** after `wait_minutes` (counted from its start, indexing included) W11DI starts no other driver package, and the
  deploy reports that not every driver is in. If W11DI hangs, the deploy stops it by force 15 minutes later. That can cut a driver
  install in half.
- **Version:** this needs a W11DI from 2026-12-30 or later. An older one refuses the switch `-StopAfter` and installs nothing. So
  publish W11DI again (see **The program**) when you update W11PPI, and make the stick again.
- **What it did:** `C:\Deploy\work\w11di.log` and `w11di-report.json` (every device, the verdict and the reason), and
  `C:\ProgramData\W11DI\runs\<time>\run.json` with the backup.
