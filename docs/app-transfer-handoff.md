# App Transfer hand-off spec, format 1 (4 Dec 2026)

The one place IanitorPE's App Transfer (writer) and W11PPI (reader, installer) must agree.
W11PPI's side was built and checked on 4 Dec 2026. The same text belongs in Ianitor's docs.
Changes since the draft are marked CHANGED; points still open are marked VERIFY.

## 1. Where it lives

One folder per hand-off, on the stick's data partition:

```
\w11ppi\app-transfer\<PC>-<yyyy-MM-dd>[-<n>]\
    <PC>-<yyyy-MM-dd>.json           the list (this spec, section 2)
    <PC>-<yyyy-MM-dd>.winget.json    the same programs in winget's import format (section 4)
    installers\<file>                installer files picked by hand (section 2, `local`)
    Install these programs.cmd       starts the runner (section 5)
    <PC>-<yyyy-MM-dd>.data.json      the copied files' list, when files were copied (section 9)
    data\<user>\<key>\               the copied files (section 9)
    Move in from <PC>.cmd            starts the runner instead of "Install these programs.cmd" (section 9)
\w11ppi\runner\                      the runner (section 5)
```

CHANGED: the drive counts when it holds `\w11ppi\stick.id` (a W11PPI stick, `Test-W11ppiDrive`) or
`\ianitorpe\stick.id` (an Ianitor stick). Hand-offs on any other drive are not read.

`<PC>` = the old PC's computer name, characters outside `[A-Za-z0-9_-]` replaced by `_`. `-<n>` only when the folder
already exists (a second read of the same PC on the same day). All text files UTF-8 without BOM; the .cmd is ASCII.
Readers look at every `*.json` in the folder except `*.winget.json` and `*.data.json` (CHANGED 8 Dec 2026, section 9).

## 2. The list (`<PC>-<date>.json`)

```json
{
  "format": 1,
  "from_pc": "OLDPC",
  "read_on": "2026-12-04T14:10:00",
  "windows": "Windows 10 Pro 22H2",
  "managed_by": null,
  "written_by": "IanitorPE App Transfer <build date>",
  "packages": [
    { "manager": "choco",  "id": "googlechrome", "name": "Google Chrome", "was": "131.0", "user": null,
      "match": "sure",   "ticked": true,  "sources": { "winget": "Google.Chrome" } },
    { "manager": "winget", "id": "Zoom.Zoom", "name": "Zoom Workplace", "was": "6.2", "user": "Kari",
      "match": "likely", "ticked": false, "sources": {} },
    { "manager": "local",  "id": "installers\\LabelSetup.exe", "name": "Label printer tool", "was": "5.1", "user": null,
      "match": "picked", "ticked": true, "args": "/S", "interactive": false }
  ],
  "organisation": [ { "name": "Company VPN client", "publisher": "Example AS", "was": "4.0" } ],
  "not_matched":  [ { "name": "Accounting program 2024", "publisher": "Example AS", "was": "2024.3", "user": null } ],
  "not_moved":    [ { "name": "Microsoft Visual C++ 2015-2022 Redistributable (x64)", "why": "runtime" } ],
  "used_on": []
}
```

Field rules:
- `manager`: `choco`, `winget`, `pinget`, `scoop` or `local`, the same words and meaning as a W11PPI pack entry
  (`Deploy\Packs\README.md`). CHANGED 6 Dec 2026 (pinget switch): `winget` and `pinget` are the same ids, and W11PPI
  installs both through pinget; winget itself is not used any more. The catalogue's packs are `manager: "pinget"` with the
  id in `sources.pinget` and the Chocolatey id in `sources.choco`; a hand-off's `winget` (or `pinget`) id and its `choco` id
  find the catalogue entry through those sources.
  If the id is in W11PPI's catalogue, App Transfer writes the catalogue's own `manager` and `id`, so W11PPI ticks the
  catalogue box instead of adding a row. CHANGED: W11PPI also ticks the catalogue box when the id matches one
  of the catalogue entry's `sources` (a `choco` id for a catalogue `winget` entry, or the other way round).
- `local`: `id` is relative to the hand-off folder (not to `Deploy`, as in a pack). `args` = silent switches, may be
  empty. `interactive: true` = no known silent switch: it is run last, and the run says "needs you".
  CHANGED: a rooted path, or one that leaves the hand-off folder (`..`), is refused and shown greyed out with the
  reason. An interactive installer gets a 30-minute time limit (someone has to click through it); a silent one gets
  the engine's normal limit.
- `match`: `sure` (installer code, or exact name + publisher), `likely` (close name), `picked` (file chosen by hand).
- `ticked`: the technician's choice in the PE. Sure starts ticked and likely starts unticked; the file keeps
  whatever the technician left.
- `user`: null = machine-wide; otherwise the profile whose own list (NTUSER.DAT) held it. W11PPI shows it as
  "(Kari's)" after the name.
- `managed_by`: null, or the domain / Intune organisation name if the PC was managed. `organisation` lists
  programs known to be put there by the organisation: shown, never ticked.
- `not_matched`: W11PPI searches online for these names (exact name match after normalising, never a close guess) and
  offers what it finds unticked; what is left is listed "install by hand".
- `not_moved`: runtimes, drivers and maker's tools, folded away; `why` is `runtime`, `driver`, `maker` or `update`.
- `used_on`: list of `{ "pc": "<new PC name>", "date": "<ISO time>", "by": "w11ppi" | "runner" }`, appended after a
  software run. An empty list = unused. CHANGED: `pc` is the name the deploy gives the PC
  (`computer_name` in the config) when there is one, else the current computer name. W11PPI rewrites the file
  UTF-8 without BOM and keeps every field it does not know.

Readers ignore fields they do not know. A reader that meets `format` > 1 says so and uses nothing.

Added 7 Dec 2026 (still format 1, so older readers ignore them):
- `users`: the old PC's accounts, written by W11PPI's "Read this PC" (section 8). Each:
  `{ "name", "full_name", "account", "kind", "email", "admin", "last_signed_in", "main", "last_used", "profile", "picture" }`.
  `picture` = the account picture, copied beside the list (`users\<name>.jpg`, relative to the hand-off folder; empty when
  the user has none). A path outside the folder is refused, as for installers.
  `name` = the account name the new PC would get (the local account's own name, else the profile folder's name without a
  `.DOMAIN` ending, at most 20 characters). `kind` = `local`, `microsoft` (a local account signed in with a Microsoft
  account; `email` is that account), `work` (Entra ID; `email` is the work address) or `domain`. `main` = the main user
  (the last one who signed in, unless that account is named like a support account; then the other user whose
  profile was used most recently). W11PPI's wizard fills in the Users page from it (section 3).
- `notes`: plain-English lines about what could not be read (for example a user's own programs without administrator rights).
- `not_moved[].why` may also be `other` (Ianitor's word, and Read this PC's for Store apps and parts of Windows), with
  `detail` saying more.

## 3. What W11PPI does with it

- Wizard start: look for `\w11ppi\app-transfer\*\*.json` on the drives of section 1.
  - Exactly one with an empty `used_on`: apply it (its programs; its users wait, see the Users page below). Two or more
    unused: offered in the Users page's "From the old PC" card, with "None of them"; nothing is applied until one is
    picked, and Next waits for the pick (this replaced the "which one?" window). Used ones are applied only when
    the technician opens one on purpose ("Open a hand-off..." on the Software page, "Open a list..." on the Users page). A used one shows "used before (on NEWPC1)".
  - Stick gone: say so on the Software page; nothing applied.
- Apply = tick on top of the chosen profile: catalogue ids tick their own box; other packages appear on a card
  "From <PC>" (first on the page) with name and old version, ticked as `ticked` says. Line at the top of the Software
  page: "14 programs from OLDPC are ticked". Changing the profile keeps the hand-off's ticks on top.
- `Presets\default` runs (no wizard) apply an unused single hand-off the same way; two or more are not guessed
  between (the run says so and applies none).
- Online search for `not_matched` : when the Software page opens, and again by "Search online
  again". No network: says so. What is still unmatched is listed "install by hand" on the From card (and repeated on
  Review), each with "Pick or download installer..." and "Search the web".
- Installers of `local` packages are copied to `C:\Deploy\work\app-transfer` before the install, so the
  stick can be pulled; the folder is removed when the deploy finishes.
- Before installing: each id is confirmed online (`Test-PackageId`, Pinget `show` first).
- Install order: silent ones first, `interactive` ones (and anything that depends on one) last, each logged as
  "needs you". The final report lists "needs you", "install by hand" and the organisation's programs.
- After the software stage: append to `used_on` in the file on the stick (if the stick is there; a missing stick is
  a warning, not a failure).
- Users page (7 Dec 2026): when the applied list has `users`, the main user takes the place of the profile's first
  account (ticked, keeping that account's admin setting); the other old users are added unticked with their old admin
  setting. Each name's tooltip says where it came from. Accounts are always made as local accounts, with the password
  asked as before.
- The Users page starts it, so that you see there that you can import the old users (7 Dec 2026):
  - A "From the old PC" card at the top of the Users page names the list (old PC, when it was read, its users and
    its number of programs) and holds the list box for several lists, "Look again" and "Open a list...". The Software
    page keeps its "From <PC>" card for the same list's programs. Picking another list (or None of them) takes the
    first one's programs and users off again; the profile's ticks come back.
  - "Import the old users" / "Start without them", neither picked; Next says "Choose whether to import the users
    from OLDPC" until one is. Import fills the page as described above; Start without them (or another list) puts the page
    back as it was. A list without users (an older list, or Ianitor's) shows no choice.
  - Without a list the card stays and says how to make one: run `\w11ppi\Read this PC.cmd` on the old PC, then
    "Look again".
  - If importing leaves nobody ticked, the first old user is ticked; if no ticked user is an administrator, the
    ticked main user (or the first ticked old user) gets the administrator tick. The card says what was done.

## 4. The winget import file (`<PC>-<date>.winget.json`)

CHANGED: written by Ianitor only. W11PPI never reads it (it reads the list), so W11PPI has no writer for it.

The ticked `winget` packages (and the `sources.winget` of ticked choco packages) in the format `winget export` writes,
so an organisation's IT can run `winget import` / `pinget import` or feed its own tools. Schema 2.0, checked on 4 Dec
against the schema file (`https://aka.ms/winget-packages.schema.2.0.json`):
- top level: `Sources` required; `$schema`, `CreationDate` and `WinGetVersion` optional;
- each source: `SourceDetails` (all four required: `Name`, `Identifier`, `Argument`, `Type`) and `Packages`;
- each package: `PackageIdentifier` required; `Version`, `Channel`, `Scope` (`user` / `machine`) optional. Leave
  `Version` out so the newest is installed.

```json
{ "$schema": "https://aka.ms/winget-packages.schema.2.0.json", "CreationDate": "2026-12-04T14:10:00.000-00:00",
  "Sources": [ { "SourceDetails": { "Name": "winget", "Identifier": "Microsoft.Winget.Source_8wekyb3d8bbwe",
                 "Argument": "https://cdn.winget.microsoft.com/cache", "Type": "Microsoft.PreIndexed.Package" },
                 "Packages": [ { "PackageIdentifier": "Zoom.Zoom" } ] } ] }
```

VERIFY: the four `SourceDetails` values come from Pinget's own test fixture, not from Microsoft's docs; compare with
a real `winget export` once.

## 5. The runner

- W11PPI's software stage cut loose as a tool of its own: `Deploy\Install-Programs.ps1` in the W11PPI repo. Same code
  (`Engine\Software.ps1`), same time limits, same log per package, same report. W11PPI's own deploy calls the same code.
- On the stick: `\w11ppi\runner\` holds `Install-Programs.ps1`, the libraries it needs, `pinget.exe` and
  `runner-version.txt`. CHANGED: the copy step is `Tools\Copy-Runner.ps1 -Destination <data drive>\w11ppi\runner`
  (W11PPI's `New-UsbStick.ps1` calls it; the Ianitor builder should call the same script from a W11PPI checkout, or
  copy the same file list). It exits 1 when a file is missing.
- `Install these programs.cmd` (written by App Transfer, ASCII, CRLF). CHANGED: exactly this text (W11PPI's
  `Get-RunnerCmdText` writes it, and its tests run it):

```
@echo off
rem W11PPI runner: installs the programs App Transfer listed in this folder. Written by App Transfer.
set "RUNNER=%~dp0..\..\runner\Install-Programs.ps1"
if not exist "%RUNNER%" (
  echo The W11PPI runner is not on this stick: \w11ppi\runner\Install-Programs.ps1 is missing.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%RUNNER%" -Handoff "%~dp0."
if errorlevel 1 pause
```

  (`"%~dp0."`, not `"%~dp0"`: a path ending in a backslash would escape the closing quote.)
- CHANGED 8 Dec 2026: a hand-off with copied files has `Move in from <PC>.cmd` instead (section 9). Its text is the same
  except the `rem` line: `rem W11PPI runner: moves in the programs and files from <PC> that Read this PC put in this folder.`
  (`Get-RunnerCmdText -Pc <PC>`).
- The runner asks for administrator itself, shows the list with ticks (the same card as the wizard), installs, and
  shows the result. Its work folder and log are in `%TEMP%\W11PPI-runner-<time>`; the Pinget cache in it is removed
  at the end, the log stays. It appends `used_on` with `by: "runner"`.
- CHANGED: the runner never installs Chocolatey. A `choco` package goes through its pinget id
  (`sources.pinget` / `sources.winget`) when Chocolatey is missing, else it is listed "install by hand".
- Engine order for a `winget` / `pinget` id: CHANGED 6 Dec 2026: pinget, then Chocolatey as backup when the program has a
  Chocolatey id and `settings.choco_backup` is on (never for Python, never in the runner). `settings.winget_engine` is gone.
  `scoop` ids through scoop; `local` from the hand-off folder.
- Pinget facts (checked in Pinget 0.14.1's source, 4 Dec):
  - install: `pinget install --id <id> --exact --source winget --silent --accept-package-agreements
    --disable-interactivity`. `--accept-source-agreements` is accepted but does nothing, so it is left out.
  - `PINGET_APPROOT` sets the cache folder (W11PPI points it into its work folder).
  - `-o json` gives JSON output; `search` takes `--name` and `--count`.
  - release asset: `pinget-windows-x64.zip` (Devolutions/pinget); `Tools\Download-Pinget.ps1` fetches it into `Deploy\Pinget`
    and checks the pinned SHA-256 and Devolutions' signature (`$PingetPin` in `Deploy\Common.ps1`).
- VERIFY: Pinget exit codes. In the source, any Pinget error exits 1, and the installer's own code is said to be passed
  through; W11PPI treats 0 as done, 3010 as done-needs-reboot, anything else as failed (then Chocolatey is tried).
  Needs one real run in the VM.

## 6. The Ianitor side (after W11PPI's side works)

- Tile on the Windows tab beside Install Windows; the window shows the three short lines with icons.
- Program reader moves from `ianitor-keyfinder.ps1` (`Get-InstalledPrograms`) to the shared module; it keeps the key
  name (MSI product code) and reads each user's NTUSER.DAT read-only. Store apps are left out, and the window
  says so.
- Matching list on the stick, built by the Ianitor builder from winget's source index (names, publishers, installer
  codes) plus W11PPI's catalogue ids. VERIFY the index tables and licence; check whether Pinget's cache can supply it.
- Managed PC detection from the offline hive (domain join, Intune enrolment, Intune's own install records, Group
  Policy's managed installs). VERIFY which can be read offline.
- Writes the list, the winget import file (section 4) and `Install these programs.cmd` (section 5) per hand-off, and
  puts the runner on the stick (section 5).

## 7. Test hooks (W11PPI)

- `W11PPI_HANDOFF_ROOTS`: a `;`-separated list of folders searched instead of the PC's drives (the stick mark is still
  required). `tests\check.ps1` sets it to an empty temp folder, so no check reads the PC's own drives.
- `W11PPI_PINGET`: path of a stand-in `pinget.exe` (used by the tests).
- `W11PPI_REG`: path of a stand-in `reg.exe` for "Read this PC" (the tests check that every hive load is followed by an unload).
- `W11PPI_READPC_TEST`: `Build-Usb.ps1 -ReadThisPc` runs the reader with `-NoElevate -NoPinget` (no administrator prompt in
  the tests).
- User data transfer (section 9): `W11PPI_DOSSIER` (path of a stand-in `dossier.exe`, or `none` for "no Dossier"),
  `W11PPI_ROBOCOPY` (a stand-in `robocopy.exe`), `W11PPI_DT_WAITING` (the waiting folder's root instead of
  `%ProgramData%\W11PPI\Moving`), `W11PPI_RUNNER_USERS` (a `;`-separated list of this PC's users, for the runner's dropdowns)
  and `W11PPI_RUNNER_SIGNEDIN` (the user the runner takes as signed in).

## 8. Read this PC: W11PPI's own reader, for a RUNNING Windows (7 Dec 2026)

A Windows that is not running (WinPE) is read by Ianitor's App Transfer; W11PPI reads the running one.

- On the stick: `\w11ppi\Read this PC.cmd` starts `\w11ppi\runner\Read-ThisPc.ps1 -Out <this stick>`.
  `Tools\Copy-Runner.ps1` puts the reader, its library (`ThisPc-Lib.ps1`) and W11PPI's catalogue (`Packs\*.json`) in the
  runner folder and writes the .cmd one folder up. It asks for administrator rights, reads, saves a hand-off folder as in
  section 1 and prints a short result. The programs' ticks are changed in the wizard. CHANGED 8 Dec 2026: before it
  saves, one window shows the files to copy (section 9); `-NoData` (and `-Wait`, `-Log`) leaves the window and the copy out.
- What it reads: the machine's Uninstall keys (64- and 32-bit), every profile's own Uninstall keys (a signed-in user from
  HKEY_USERS; a signed-out user's NTUSER.DAT loaded under `HKLM\W11PPI_READ_<random>` and always unloaded again, also on
  an error; this needs administrator rights, and without them the list's `notes` say whose lists were not read), the
  Store apps (`AppxAllUserStore`, into `not_moved`), the profiles (`ProfileList`), the last one signed in
  (`Authentication\LogonUI`), local accounts' full names, the Administrators group, work and Microsoft account
  e-mails, and `managed_by` (domain, Entra ID organisation, or a device-management enrolment).
- Matching: a program whose name (ConvertTo-MatchName) is a catalogue program's name becomes that catalogue entry,
  `sure`, ticked. Else Pinget's own match (`pinget list`, by uninstall key and installer code; needs Pinget in
  `runner\Winget\` and a network) becomes a `winget` package, `likely`, unticked. Else `not_matched`, searched online on
  the new PC. Runtimes, drivers, maker's tools, updates and parts of Windows go to `not_moved`.
- The winget import file (section 4) is not written by this reader.
- Every stick that W11PPI 1 builds has it: `Tools\Build-Usb.ps1` (Rufus, Ventoy or a folder) runs
  `Copy-Runner.ps1` into `<stick>\w11ppi\runner`. `New-UsbStick.ps1` calls Build-Usb with `-NoRunner` for each installer
  folder and copies the runner once for its whole stick.

### 8.1 From W11PPI 1, while the stick is built (7 Dec 2026)

W11PPI 1 (the stick builder) runs on a PC that already has Windows, often the PC that is reinstalled or replaced.

- The Contents page has a tick, "This PC's users and programs (App Transfer), read when the stick is built". It
  becomes `Build-Usb.ps1 -ReadThisPc`: after the build, the stick's own copy of the reader runs with `-Wait`, so its
  administrator copy has no window of its own and its result is printed in the build's log. A failed read stops the build
  with an error that says the stick is built and that "Read this PC.cmd" can try again.
- The tick is on when the computer name on the Settings page is this PC's own name (this PC is reinstalled), and off
  otherwise. The line under it names both PCs, so a replacement is easy to spot. A tick you set or took off yourself stays.
- Elsewhere the reader is unchanged: "Read this PC.cmd" on the stick reads any other running Windows.

## 9. User data: the copied files (slice 1, 8 Dec 2026)

The users' files travel in the same hand-off folder as the programs. The decisions are
in `docs/user-data-transfer.md`. W11PPI's code: `Deploy\DataTransfer-Lib.ps1`. Slice 1 is files only; settings,
browsers and the protected part (secrets) come in slice 2. The same text belongs in Ianitor's `dev/app-transfer.md`: its
Windows PE reader writes the same copy.

### 9.1 The layout

```
\w11ppi\app-transfer\<PC>-<yyyy-MM-dd>[-<n>]\
    <PC>-<yyyy-MM-dd>.json         the program list, format 1, unchanged (section 2)
    <PC>-<yyyy-MM-dd>.data.json    the file list (9.2)
    data\<user>\<key>\             one folder per copied item of an old user
    data\@pc\<key>\                one folder per copied item of the PC itself (found folders, Public)
    data\robocopy.log              every file robocopy copied or skipped
    checklists\                    the checklist pages, written by the W11PPI install (9.6)
    Move in from <PC>.cmd          starts the runner (9.5)
```

`<user>` is the old user's name made safe for a folder name, the same way as `<PC>` (section 1); when two profiles get the same name,
the second one's folder has a number after it, so always read it from `folder` in the list. No user can be named
`@pc`. `<key>` is the item's key (9.2). The copy is plain folders anyone can open.

### 9.2 The file list (`<PC>-<date>.data.json`)

UTF-8 without BOM. Its format field is `data_format` (now `1`), not `format`, so a reader of program lists does not take it
for one; readers of program lists skip `*.data.json` (section 1). A reader refuses a higher `data_format`.

```
{
  "data_format": 1,
  "from_pc": "OLDPC",
  "read_on": "2026-12-08T10:00:00",
  "written_by": "W11PPI Read this PC",
  "programs": "OLDPC-2026-12-08.json",     the program list beside it ('' when there is none)
  "copied_with": "robocopy",
  "shadow_copy": true,                      files in use were read from a shadow copy
  "check": "dossier",                       "dossier" or "count-and-size" (9.3)
  "dossier": "X:\\Program Files\\Dossier\\dossier.exe",   the dossier.exe used, or ''
  "users": [ {
      "name": "kari", "profile": "C:\\Users\\kari", "folder": "data\\kari", "main": true,
      "onedrive": [ { "account": "kari@example.com", "folder": "C:\\Users\\kari\\OneDrive", "kind": "personal" } ],
      "mail_accounts": [ "kari@example.com" ],          Outlook's accounts: set up again on the new PC
      "items": [ <item>, ... ] } ],
  "pc": { "folder": "data\\@pc", "items": [ <item>, ... ] },
  "left_out": [ { "what": "Outlook .ost files: ...", "why": "not moved by this version" } ],
  "notes": [ "..." ]
}
```

An item:

| Field | Meaning |
|---|---|
| `key` | folder name under `data\<user>\`; unique per user |
| `kind` | `folder` (a user's own folder), `known` (a known place), `appdata` (a program's AppData (Roaming) folder), `onedrive` (in OneDrive: never copied), `profile` (another folder of the profile, or the files directly in it), `found` (a folder at the top of a disk, or the files there), `public` (a Public folder) |
| `label` | what the window and the checklist call it |
| `source` | the folder on the old PC |
| `target` | where it goes on the new PC, as a token path (below) |
| `ticked` | copied (true) or only listed (false) |
| `why` | why it is not ticked, or why it cannot be (OneDrive) |
| `bytes`, `files` | its size and file count when read (after `only` and `skip_dirs`) |
| `replace` | true: a file of the same name on the new PC is replaced, not kept beside it (Quick Access) |
| `only` | optional: only these file patterns are copied (`*.pst`; Quick Access's one file) |
| `skip_dirs` | optional: folders left out at any depth (the caches in AppData) |
| `skip_files` | optional: file patterns left out (`ntuser.*`) |
| `unreadable` | optional: how many files or folders could not be read when measured |
| `copied` | after the copy: `robocopy` (its exit code), `check` (`dossier` or `count-and-size`), `ok`, `files`, `bytes`, `detail` |

Tokens in `target`: `{Desktop}`, `{Documents}`, `{Pictures}`, `{Music}`, `{Videos}`, `{Downloads}`, `{Favorites}`,
`{SavedGames}`, `{AppData}`, `{LocalAppData}` (the new user's own folders, from their User Shell Folders), `{Profile}` (the new user's profile folder), `{Public}`,
`{SystemDrive}`, and `{Drive:X}` (drive X: when the new PC has it, else the system drive).

What is listed:
- Ticked: Desktop, Documents, Pictures, Music, Videos, Downloads, Favorites, Saved Games (where User Shell Folders points;
  one that lies inside a OneDrive folder is kind `onedrive`). The known places: Outlook `.pst` files (from
  `LocalAppData\Microsoft\Outlook` and `Documents\Outlook Files`, to `{Documents}\Outlook Files`), mail signatures, Office
  templates and Normal.dotm, the Office dictionary, the user's own fonts (registered for the user at the move), Sticky Notes
  (to `{Documents}\From <PC>\Sticky Notes`), Quick Access's pinned folders.
- Unticked: each AppData (Roaming) folder by program, except Microsoft's and the browsers' (slice 2); folders at the top of
  each fixed disk that are not Windows', programs' or the maker's; Public's own folders that hold files.
- Unticked too: every other folder of the profile (key `profile-<name>`; `.ssh` and the like are named as private), the files directly in it
  (`profile-files`) and the files at the top of a disk (`found-<letter>-files`). Shown but not copied: `AppData\Local` (`appdata-local`).
- Never: `.ost`, `desktop.ini`, `thumbs.db`, Office's `~$` lock files, the AppData caches (`Cache`, `GPUCache` and the like).
- VERIFY: Sticky Notes "also saved as text" is not done: its notes are in a SQLite file, and reading it needs a
  SQLite reader. The folder itself is copied.

### 9.3 The copy and its check (8 Dec 2026)

- `Read-ThisPc.ps1` shows one window before it saves: one line per user and item with a tick, a size bar,
  the size and file count, a cloud for OneDrive; the total and the free space where the copy goes, and a warning when it
  does not fit. "Look closer..." opens `runner\WinDirStat\WinDirStat.exe` on the profiles folder (shown only when it is
  there; `Tools\Download-WinDirStat.ps1` fetches it from the pin `$WinDirStatPin` in `Deploy\Common.ps1`, with its GPL-3.0
  notice). Buttons: Copy, and Programs only (no files; closing the window is the same).
- Robocopy copies each ticked item into `data\<user>\<key>\`: `/E` (or `/S` with the `only` patterns), `/COPY:DAT /DCOPY:DAT`,
  `/ZB` with administrator rights (backup mode: every user's files can be read) else `/Z`, `/R:2 /W:2 /XJ /NP /NDL /FP /BYTES`,
  `/UNILOG+:data\robocopy.log`, `/XF` for the never-copied files, `/XD` for `skip_dirs`. Exit codes 8 and up are failures.
- Files in use: with administrator rights, a shadow copy of each source drive is made (`Win32_ShadowCopy.Create`, linked
  with `mklink /d`) and read instead of the live drive, then removed. VERIFY in the VM.
- The check after each item: with a `dossier.exe` found, `dossier compare <source> <copy> --by content --json --output <file>`
  (every byte); its exit code (0 same, 1 differences, 2 a bad path) and the files listed as missing or different go in
  `copied`. Without Dossier, and for items with `only` or `skip_dirs`, the file count and total size of source and copy must
  match. Where `dossier.exe` is looked for: `W11PPI_DOSSIER`, `X:\Program Files\Dossier\dossier.exe` (IanitorPE),
  `<drive>\ianitorpe\Dossier\dossier.exe` (an Ianitor stick; VERIFY the path), the installed copies in Program Files, the PATH.
- A failed item is reported at the end, and the reader exits 2. The rest of the copy is still used.

### 9.4 The W11PPI install

- The wizard: "Import the old users" (Users page) marks each account with the old user it came from; the Software page's
  App Transfer summary names the files and who receives them. The config gets
  `user_data: { list, folder, file, handoff, from_pc, map: [ { from, to } ] }`.
- The engine stage `user_data` (after `software`), for each mapped user: the copy goes into the waiting folder
  `%ProgramData%\W11PPI\Moving\<SID of the new user>\` (its access list: inheritance cut, full control for SYSTEM, Administrators and
  that user, owned by Administrators), checked by count and size, with `move-in.json` (what goes where, what was left out,
  OneDrive, mail accounts, the licences to release, and in `problems` what did not come over whole). Then the stick can be pulled. The PC's
  own items (`data\@pc\`) go first, straight to their places, and take the access rights of the place they are put in. To another disk each
  file is copied, compared (SHA256) and only then deleted from the work folder; what cannot be moved stays in
  `C:\Deploy\work\user-data-pc\pc-<key>\` and is listed as a problem. The checklist pages are written to `C:\Deploy\work\checklists\` and to the hand-off folder's
  `checklists\`. A missing stick is an error with the command to run the stage again.
- The one-time step at sign-in: the task `W11PPI-MoveIn` (at logon, for the Users group, in the user's own session, never
  `deploy-tmp`'s) runs `%ProgramData%\W11PPI\MoveIn\Move-In.ps1` (with `DataTransfer-Lib.ps1` and `Common.ps1` beside it). It refuses a
  waiting folder that does not belong to an administrator. It ends at once for a user with nothing waiting. Else it
  opens a console window that says what it does, moves each item into place (a move on the same disk), merges into folders that exist (a name that is
  taken becomes `name (from <PC>).ext`, then `(from <PC> 2)`), registers the user's fonts, writes the checklist to the
  desktop and opens it, and removes the waiting folder when it is empty. Its log: `%LOCALAPPDATA%\W11PPI\move-in.log`.
  VERIFY in the VM: the move under a standard user, and the moved files' access lists.

### 9.5 The runner: "Move in from <PC>"

- `Read-ThisPc.ps1` writes `Move in from <PC>.cmd` (section 5) instead of `Install these programs.cmd` when it copied files.
- `Install-Programs.ps1` reads the `.data.json` beside the list. Its window is titled "Move in from <PC>" and has a
  "Files from <PC>" part: one dropdown per old user with this PC's local users and "(not moved)". Each starts at the account of
  the same name, else (the old main user) at the signed-in user, else at "(not moved)". "Move in" installs the programs first, then the files: the signed-in
  user's go straight into place and the checklist opens; another user's go to the waiting folder and move at their next
  sign-in (9.4). The PC's own items go to their places.

### 9.6 The checklist page

`From <PC> - what to do now.html`, one per user, on that user's desktop; a copy in the deploy's report and on the stick.
One self-contained page, light and dark, with tick boxes the owner ticks (kept in the browser under
`w11ppi-checklist-<PC>-<user>-<time>`). When something did not come over whole, that is at the top in red, and the page says to keep the
copy instead of offering to wipe it. It lists: what was moved and where (with how many files were renamed), the line "change
nothing on the old PC until you have checked", what was left out and why, OneDrive (sign in again), each mail account to
set up again, what cannot move in this version, and the licences to release on the old PC (programs from the list with a
licence key or account). The offer to wipe the copy on the stick comes only after "All checked".
