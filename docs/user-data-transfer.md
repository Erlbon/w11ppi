# User data transfer: decisions and build plan (7 Dec 2026)

Moving a person's data and settings from the old PC to the new one. The programs are not part of this: they move
through App Transfer (`docs/app-transfer-handoff.md`). The plan and its status are in `docs/roadmap.md`, section "User
transfer". Slice 1 is built, and has not been tested in a VM or on a real PC yet (30 Dec 2026).

Words: the **old PC** and the **new PC**; the **copy** is the folder of a person's data and settings that travels
between them; the **reader** makes it on the old PC; the **putter-back** puts it in place on the new PC.

## Where the parts belong

- Windows PE reading is Ianitor's. W11PPI reads the running Windows (7 Dec). This also holds for data: W11PPI
  copies from a running Windows, Ianitor from Windows PE, both write the same copy, and W11PPI puts it back.
- Store apps are not moved. Chromium passwords and cookies do not survive; browsers come first among the programs'
  settings. Accounts on the new PC are local, with the password asked.

## The decisions

| Subject | Decision |
|---|---|
| How the copy travels | The copy travels three ways: the stick or a USB disk, the old disk in a dock (read straight from it), and the network. An image of the whole old disk was not chosen. |
| The tool | One tool. "Read this PC" gets a window with one page: the data, its sizes, ticks and the space check. Programs and users are still read with no choices. Then it copies. |
| The size view | Our own size view (one line per user and folder, a size bar, a tick, total and free space) plus a "Look closer" button that opens WinDirStat (GPL-3.0, portable, on the stick). |
| The user's own folders | Desktop, Documents, Pictures, Music, Videos, Downloads and Favorites are ticked for every user. OneDrive folders are shown with a cloud and not copied. |
| Known places and found folders | The known places are ticked: Outlook `.pst`, signatures, Office templates and Normal.dotm, Office dictionary, user fonts, Sticky Notes (also saved as text), Quick Access. Folders found at the top of each internal disk and in Public are shown with their size, unticked. `.ost` files are never moved. |
| The engine | Our own engine: plain folders anyone can open, and our own recipe for each setting. No USMT. See "The copy engine" below. |
| Where the copy sits | The copy sits in the same hand-off folder as the programs: a second list `<PC>-<date>.data.json` and a `data\<user>\` folder. The programs' list (format 1) does not change. |
| Secrets | The secrets (Wi-Fi passwords, keys, certificates, SSH and GPG keys, BitLocker keys) go into one encrypted file, AES-256, with a password typed on the old PC and asked again on the new one. The rest is plain folders. The putter-back offers to wipe the copy once the owner has checked the new PC. |
| Putting the files back | During the install, the files go to a waiting folder on the new PC's disk (only that user and administrators can open it), so the stick can be removed. At the user's first sign-in, a small window moves them into place (the same disk, so it takes seconds) and puts the settings back. |
| Windows settings | The old PC's values fill in the wizard's pages, marked "from <PC>"; the technician can change them. Each user's own settings (wallpaper, keyboard layouts, pins, mapped drives) go back to that user only. |
| Browsers | The browser recipe is part of this. Each user's browser profiles go in the copy, all of it except passwords, cookies and caches. |
| Developer things | A "Developer" group is shown only when something is found, unticked. Keys go in the protected part. WSL only from a running Windows, with its size shown. |
| The runner | One runner for both. "Install these programs" becomes "Move in from <PC>": programs first, then data and settings. It asks which user on this PC gets which old user's data. |
| The checklist | A page per user, "From <PC>: what to do now", with tick boxes for the owner. The technician gets a copy in W11PPI's report and on the stick. The wipe offer comes only after "All checked". The page opens at the new user's own first sign-in, when the files are moved into place, never in `deploy-tmp`'s session. |
| Program data | Saved Games is ticked. Each program's folder in AppData (Roaming) is shown by name and size, unticked. Caches are left out, and so are the parts that the browser recipe and the known places (Outlook files, signatures) handle. |
| Order of the work | Slices, each tested in the VM. Slice 1: files only, from a running Windows, onto the stick, with the size view; the W11PPI install and the runner put them back; the checklist. Slice 2: Windows and network settings, Wi-Fi, browsers, the protected part. Slice 3: developer things, certificates, the old disk in a dock. Ianitor's Windows PE reader after slice 1, in Ianitor's repository. |

## The copy engine

The reader and the putter-back copy with
robocopy, run from our own script. Robocopy is part of Windows and of Windows PE, so it needs no file on the stick.
Dossier (file manager) is not on the W11PPI stick. It is IanitorPE's file manager, so it is there on the Ianitor stick when
someone has to look at or fix files by hand.

Robocopy always copies, and the check after the copy uses Dossier when a `dossier.exe` is found: on the Ianitor stick
(IanitorPE's `Dossier` folder, or the stick's copy of it) or installed on the PC. The check is
`dossier compare <source> <copy> --by content --json`, which reads both sides and lists every file that is missing or
different; its exit code and JSON go in the `.data.json`. Without Dossier, our script checks the file count and the
size of every folder.

## Build plan

Files in W11PPI unless the text names Ianitor. Every slice ends with `tests\check.ps1` passing and a VM run.

### Slice 1: files

1. **Spec.** A new section in `docs/app-transfer-handoff.md`: the `.data.json` list (its own `format`, the users, each
   folder with its source path, size, file count, ticked or not and why, and what was left out and why) and the
   `data\<user>\` layout. The same text goes in Ianitor's `dev/app-transfer.md`.
2. **Reader library**, `Deploy\DataTransfer-Lib.ps1`:
   - Where each user's folders are, from `User Shell Folders` in their NTUSER.DAT. Use `Invoke-WithUserHive` from
     `ThisPc-Lib.ps1`.
   - The OneDrive folders and accounts (HKCU `OneDrive\Accounts`), shown and not copied.
   - The known places, the found folders (top of each internal disk, Public), and Saved Games and AppData
     (Roaming) per program. These are all files, so they come in slice 1.
   - Sizes and file counts.
3. **Reader window**: `Read-ThisPc.ps1` gets one WPF page: the size view with ticks, totals and the stick's free
   space, and a "Look closer" button. WinDirStat portable is fetched to the stick by a download step that
   checks its hash (`Tools\Download-WinDirStat.ps1`), the same way `Tools\Download-Pinget.ps1` fetches Pinget. Its
   GPL-3.0 notice and source link go with it.
   `Tools\Copy-Runner.ps1` puts it in the runner folder.
4. **Copying** with robocopy, from our own script:
   - Backup mode (`/B`), so every user's files can be read. A copy that stopped goes on from where it was (`/Z`).
     Retries are limited (`/R`, `/W`), and every file is logged.
   - Files in use are read from a Windows shadow copy (the reader already asks for administrator rights).
   - Robocopy does not read files back, so the copy is checked afterwards. With Dossier found, the check is
     `dossier compare --by content` (every byte). Without it, the file count and the size of every folder must
     match. The result goes in the `.data.json`. The finder for `dossier.exe` and both checks are tested with a fake
     `dossier.exe` in `tests\check.ps1`, the way the tests fake Pinget.
   - The same script runs in the putter-back and, later, in Ianitor's Windows PE reader.
5. **Put back in a W11PPI install**:
   - The wizard shows which old user's data goes to which new user. It uses the `users` mapping that already fills the
     Users page.
   - A new engine stage after software copies the data to a waiting folder on C: (the access list allows only that user
     and administrators). Then the stick can go.
   - At each user's first sign-in, a one-time step runs in that user's own session (not `deploy-tmp`'s). It moves the
     folders into the profile (a rename on the same disk), merges into folders that already exist (a name that is taken
     gets " (from <PC>)"), and opens the checklist page.
6. **Runner**: `Deploy\Install-Programs.ps1` becomes "Move in from <PC>": programs, then data.
   - A dropdown maps each old user to a user on this PC.
   - For the user who is signed in now, the files go straight into place.
   - For the other users, the files go to the waiting folder and are moved at their next sign-in.
   - The .cmd text and its tests change with it (`Get-RunnerCmdText`, `Get-IatRunnerCmdText` on Ianitor's side).
7. **Checklist**: an HTML page per user, `From <PC> - what to do now.html` on the desktop. It lists what was
   moved, what was left out, what cannot move, the line "change nothing on the old PC until you have checked", and,
   after that, the licences to release on the old PC (from the program list). A copy goes in the deploy report and on
   the stick. The wipe offer comes after "All checked".
   Mail: the `.pst` files and the signatures are known places, so they come in slice 1. The mail accounts
   themselves (Outlook profiles, other mail programs' accounts) cannot move: their passwords stay behind, and the
   account is set up again. The checklist names each account the reader found.
8. **Tests**: a "USER DATA" section in `tests\check.ps1`, with fake profiles in its temp folder (never the PC's own
   drives). It covers the folder finder, the size view's numbers, the copy and its check, the waiting folder's access
   list, the first-sign-in move with a name clash, and the checklist text. Then one VM run with a real second user.

### Ianitor, after slice 1

A Windows PE reader in Ianitor's App Transfer that writes the same copy. It uses `IanitorHive.ps1` to find the folders
in each NTUSER.DAT without loading it. The users reader that the roadmap lists (section 1) belongs to it.

### Slice 2: settings

Windows settings, filling in the wizard: wallpaper, light or dark, taskbar and Start pins (VERIFY in the VM),
keyboard layouts, region, time zone, mouse, and default apps through the default-associations file. Then network: Wi-Fi
(`netsh wlan export key=clear`, added early in the install so the software stage has a network), mapped drives, network
printers, Windows' own VPN connections. Also browsers and the protected part (AES-256, the password key
made from the typed password with PBKDF2, in .NET as PowerShell 5.1 has it).

### Slice 3: the rest

Developer things, personal certificates (exportable ones, the signed-in user only), the old disk in a dock
(it needs the old disk's BitLocker key when the disk is locked).

### Slice 4: the network route

The old PC shares the copy and the new PC fetches it. Last, after slice 3.
