# W11PPI roadmap

Started 7 Dec 2026, updated 30 Dec 2026. What is planned, and where each part stands. Known faults and untested paths are
listed separately in [troubleshooting.md](troubleshooting.md), "Known gaps".

## User transfer: moving a person to a new PC

A complete move covers the person, their data and their programs. App Transfer (the programs) is built.
The data, settings and keys were decided on 7 Dec. The decisions and the build plan are in
[user-data-transfer.md](user-data-transfer.md). They are built in four slices,
each to be tested in a VM:

- **Slice 1, files:** profile folders, known places, found folders, Saved Games and AppData. They are copied from a running
  Windows to the stick, with a size view (our own, plus WinDirStat). The W11PPI install and the runner put them back, and
  each user gets a checklist. Built; it has not been tested in a VM or on a real PC yet.
- **Slice 2, settings:** Windows and network settings, Wi-Fi, browsers, and the encrypted secrets file.
- **Slice 3, the rest:** developer things, certificates, and the old disk in a dock.
- **Slice 4, the network route:** the copy over the network, last, after slice 3.

The copy engine was decided 8 Dec: the reader and the putter-back always copy with robocopy, run
from our own script. When a dossier.exe is found (on the Ianitor stick or installed on the PC), the copy is checked with
`dossier compare --by content`; without one, our own script checks the file count and size of every folder. Dossier is
not carried on the W11PPI stick for the copy; it stays IanitorPE's file manager for work by hand.

Status words: **built** (in W11PPI or Ianitor; "VM run open" = not tested in a VM yet), **read only** (read on the old PC, not yet carried to the new one),
**decided** (answered, with its slice, not built yet), **planned**, **cannot move** (goes on the checklist instead).

### 1. The person (the account)

| Item | Status |
|---|---|
| Account name, full name, administrator or not | built: "Read this PC" (running Windows), Users page filled in |
| Main user, last signed in | built |
| Account picture | built: copied beside the list, shown on the Users page, set by the accounts stage |
| Account type (local, Microsoft, work) and its e-mail | read only: shown as a tooltip; a Microsoft or work account is signed in to again |
| Password | cannot move: asked on the new PC, as today |
| The same from a Windows that is not running (WinPE) | partly: Ianitor's Account unlock (samreset.ps1 `Get-Accounts`) reads account names, flags and the Microsoft e-mail from the offline SAM; full name, administrator, last user and picture are not read offline yet (planned: Ianitor's Windows PE reader, after slice 1) |

### 2. Data

| Item | Status |
|---|---|
| Profile folders: Desktop, Documents, Pictures, Music, Videos, Downloads, Favorites | built 8 Dec, slice 1, VM run open: ticked for every user |
| Data outside the profile: other folders and drives, Outlook PST, Sticky Notes, user fonts, Office templates | built 8 Dec, slice 1, VM run open: the known places ticked; folders at the top of each internal disk and in Public shown with their size, unticked; `.ost` never moved. Sticky Notes: the folder is copied; the text copy is not built yet, because it needs a SQLite reader |
| OneDrive: sign in again instead of copying (online-only files) | built 8 Dec, slice 1, VM run open: shown with a cloud, not copied |
| Size overview before copying, graphical (WinDirStat or similar) | built 8 Dec, slice 1, VM run open: one page in "Read this PC" with our own size view, and "Look closer" opens WinDirStat. WinDirStat 2.9.3 (GPL-3.0, not v2) is fetched from a pin by `Tools\Download-WinDirStat.ps1` |
| Free space on the stick or the new PC, checked before copying | built 8 Dec, slice 1, VM run open: on the same page |
| The whole old disk as an image, to copy from later | not chosen: the copy travels on the stick or a USB disk (slice 1), from the old disk in a dock (slice 3), or over the network (slice 4, the last) |

### 3. Programs

| Item | Status |
|---|---|
| Installed programs, machine-wide and per user, matched to install ids | built: App Transfer (Ianitor writes, W11PPI installs; "Read this PC" on a running Windows) |
| Store apps | read only: listed as not moved |
| Programs with no package: online search, then "install by hand" | built |
| One runner for programs and data: "Install these programs" becomes "Move in from <PC>", programs first, then data and settings, each old user mapped to a user on this PC | built 8 Dec, slice 1, VM run open |

### 4. Settings

| Item | Status |
|---|---|
| Windows: wallpaper, light or dark, taskbar and Start pins, keyboard layouts and language, region and time zone, default apps, mouse, display scaling | decided 7 Dec, slice 2: the old PC's values fill in the wizard's pages, marked "from <PC>"; each user's own settings go back to that user only |
| Network: Wi-Fi networks with passwords, VPN connections, mapped drives, printers and scanners | Wi-Fi read only, from a running Windows only (Ianitor's Licence mover, `Get-WifiProfiles`; in WinPE the passwords are encrypted for the old Windows, so names only); decided 7 Dec, slice 2: Wi-Fi, mapped drives, network printers, Windows' own VPN connections |
| Program settings, browsers first: bookmarks, history, extensions (saved passwords do not survive) | decided 7 Dec, slice 2: each user's browser profiles except passwords, cookies and caches. Ianitor's browser recipe plan of 6 Dec moves into the data transfer |
| Mail profiles and signatures, app and game saves in AppData | mail: `.pst` files and signatures, built 8 Dec, slice 1, VM run open; mail accounts (Outlook profiles, other mail programs) cannot move, as their passwords stay behind, and are named on the checklist, slice 1. Saved Games and the programs' folders in AppData (Roaming): built 8 Dec, slice 1, VM run open |
| Developer things: SSH and GPG keys, git config, environment variables, WSL | decided 7 Dec, slice 3: a "Developer" group shown only when something is found, unticked; keys in the secrets file; WSL only from a running Windows |

### 5. Keys and licences

| Item | Status |
|---|---|
| Windows and Office keys, other licence keys | read only: Ianitor's Licence mover; decided 7 Dec, slice 2: carried in the encrypted secrets file |
| Personal certificates, saved Windows logins (Credential Manager) | certificates: decided 7 Dec, slice 3, the exportable ones of the signed-in user; saved logins: planned (mostly cannot move) |
| Reminder to release licences tied to the old PC (Adobe and the like) | built 8 Dec, slice 1, VM run open: on the checklist page, from the program list |
| BitLocker recovery key of the old PC noted | read only: Ianitor's Licence mover, `Get-BitLockerKeys`, only with `-IncludeBitLocker`; decided 7 Dec, slice 2: in the secrets file |
| BitLocker recovery key of the new PC noted | planned (W11PPI has no BitLocker code) |

### 6. The checklist at the end

The checklist is a page per user, "From <PC>: what to do now", with tick boxes for the owner (slice 1). It opens at
that user's own first sign-in, never in `deploy-tmp`'s session. The technician gets a copy in
W11PPI's report and on the stick.

| Item | Status |
|---|---|
| What was moved, what must be done by hand | partly built: the software report lists "install by hand" and "needs you"; built 8 Dec, slice 1, VM run open: on each user's page |
| What cannot move: sign-ins (Microsoft, Google, Steam, banks), Bluetooth pairings, authenticator apps, drivers | built 8 Dec, slice 1, VM run open: on each user's page |
| "Leave the old PC untouched until the owner has checked the new one" | built 8 Dec, slice 1, VM run open: on each user's page; the offer to wipe the copy comes only after "All checked" |
