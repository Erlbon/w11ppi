# Packs: the software catalog

Each `.json` file in this folder is one **pack**: a category of programs shown on the wizard's Software page.
Add a program by adding a line to a pack; add a whole category by adding a file. You do not have to touch the
scripts or `config.json`. Files are read in name order (so `10-`, `20-` prefixes set the category order). A file
whose name starts with `_` is ignored, which is handy for drafts. `_example.json` shows everything below at once.

```json
{
  "category": "development",
  "title": "Development",
  "packages": [
    { "manager": "pinget", "id": "git", "name": "Git", "desc": "Version control", "genre": "Developer tools", "tier": "core", "license": "GPL-2.0",
      "sources": { "pinget": "Git.Git", "choco": "git", "scoop": "git" } }
  ]
}
```

## A package

| field | meaning |
| --- | --- |
| `manager` | the default install method: `pinget` (winget's catalogue, see the README), `choco`, `scoop`, `local` or `command` (a PowerShell line, for a first-logon program only) |
| `id` | the catalog key (the wizard, profiles and records use it); the id for the manager is in `sources`, and without one the `id` itself is used |
| `name`, `desc` | what the wizard shows: a short name and one line about what it is for |
| `sources` | the id for each method: `{ "pinget": "Git.Git", "choco": "git" }`. The dropdown on the Software page switches between them, and the engine's Chocolatey backup uses `choco` when pinget fails. Python has no `choco` on purpose: it never comes from Chocolatey. `winget` is read as `pinget` (the same ids) |
| `first_logon` | `true` = not installed by the deploy but at the first sign-in of `settings.first_logon_user`, for that user only (see the README, "Programs installed at the first user's first sign-in"). Methods: `pinget` (user scope), `local`, `command` |
| `missing_reason` | for a local-only program: what the wizard says when its installer file is not there (which tool fetches it) |
| `genre` | what kind of program it is, for example `Browsers`, `Files and archives`, `Network and remote`, `Audio and video`, `Reading and documents`, `Images`, `Developer tools`, `System and diagnostics`, `Cloud and messaging`. The Software page can group its cards by genre (the default), by pack or by tier ("Group by"); a genre is free text, a new one gets its own card, and a program without one lands on an "Other" card. `tests\check.ps1` wants a genre on every program of the shipped packs |
| `license` | **required.** One token: an SPDX id for an open-source licence (`MIT`, `GPL-3.0`, `GPL-3.0-or-later`, `Apache-2.0`, `MPL-2.0`, `AGPL-3.0` ...), `public-domain`, `freeware` (free to use, source closed) or `proprietary`. The first two count as open source. Take it from the project's own LICENSE file, not from memory; the upstream repository's licence badge is a start, but some projects mix licences |
| `open_alternative` | **required on every `freeware` or `proprietary` program:** the `id` of an open-source program in the catalog that does the same job, or `none` (then `license_note` says why there is none). `tests\check.ps1` checks that the id exists and is open source itself. The Software page shows it in the licence's tooltip, and "Open source only" swaps a ticked closed program for it |
| `license_note` | optional: one line shown in the licence's tooltip, for a mixed or odd case ("the Windows app is closed source", "needs a paid licence in larger companies") |
| `local_only` | `true` = this program can only be installed from a file you supply (`sources.local` gives the path). A program whose default `manager` is `local` and that has no other source is local-only without saying so. When its installer file is not in `Deploy` the wizard greys it out, unticks it and says why in the tooltip, and the tier tick boxes skip it |
| `tier` | `core` (small, useful on every machine), `optional` (nice to have) or `heavy` (large download or long install). Only the tiers in `software_tiers` of `config.json` (default `["core"]`) start ticked in the wizard and are installed when nobody chose; a package without a tier is always on |
| `sources.pinget` | the winget id: it also lets `Tools\Save-Installers.ps1` save the installer to `Deploy\Installers`; a saved program is then installed from that file (see the README, "Saved installers"). Check an id with `winget show --id <id> --exact --source winget` |
| `enabled` | `false` = listed but unticked at the start, whatever its tier |
| `depends_on` | ids (the `id` of other packages in the catalog) that must be installed first. The wizard ticks them with the program; the engine installs them first, and skips the program if one of them fails |
| `params` | choco only: package parameters, for example `"/InstallDir:D:\\Tools"` |
| `args` | `local` installers: the silent switches, for example `"/S"` or `"/VERYSILENT /NORESTART"` |
| `post` | a PowerShell command line to run after a good install, for example `"reg add ..."` |

## On the Software page

The page shows the programs as cards. **Group by** chooses the cards: **Genre** (the default, from each package's `genre`),
**License** (open licences A to Z, then freeware, then proprietary), **Pack** (one card per pack file, as the files are named)
or **Tier** (core, optional, heavy). The choice only changes how the programs are laid out; what you tick is kept, and the
chosen programs are still saved per pack in `config.chosen.json`. Each row shows its licence (closed ones in italics); hover
it for the note and, for a closed program, the open-source alternative.

The three **tier tick boxes** above the cards tick or untick every program of a tier at once. A tick box shows a dash when only
some of that tier is ticked. A program with `"enabled": false`, one that is greyed out and one hidden by the filter are not
touched by them, and a program without a `tier` is not part of any of them.

**Open source only** hides every closed program and unticks it; a ticked closed program is swapped for its `open_alternative`
(when that one can be installed). Unticking the filter gives the closed programs and their ticks back. Profiles cannot tick
what the filter hides.

A **local-only** program without its installer file is greyed out (see `local_only` above); put the file where its pack says
and restart the wizard.

`local` installers: put the file in `Deploy\Installers` (it is copied to `C:\Deploy` with everything else) and give
the path relative to `Deploy`:

```json
{ "manager": "local", "id": "Installers\\Foo-Setup.exe", "name": "Foo", "desc": "What Foo does",
  "args": "/S", "depends_on": ["git"], "post": "setx FOO_HOME C:\\Foo /M" }
```

`.msi` files are run with `/qn /norestart` plus your `args`; `.msix`/`.appx` files are added with `Add-AppxPackage`;
anything else is started with your `args` and waited for.

## Profiles

`Deploy\Profiles\*.json` are the choices in the wizard's Profile dropdown: `{ "name": "Workstation", "packages": ["git", "python"] }`
lists the ids that start ticked. Ids that do not exist are caught by `tests\check.ps1`.

## Checking your change

```powershell
powershell -File tests\check.ps1
```

It reads every pack and tells you about a bad manager, a missing id or name, an id used twice, or a `depends_on`
that points at nothing, then dry-runs a whole deploy.
