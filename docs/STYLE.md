# How we write W11PPI's text

W11PPI follows the writing rules of every Erlbon repository:
[STYLE.md in Erlbon/.github](https://github.com/Erlbon/.github/blob/main/STYLE.md). They are plain English, from the
writing rules of ASD-STE100 Simplified Technical English. This page adds W11PPI's own part.

W11PPI needs these rules. Its steps write sticks, install Windows on a disk, make accounts and change policies and
firewall rules, and it has no uninstall. A step that is read wrongly can lose data or leave a PC in a state that only
a new install of Windows can fix.

The rules apply to the text in the windows (the stick builder and the wizard) too.

## Who reads what

| Reader | Files | Rules |
|---|---|---|
| Users: people who build a stick and install a PC with it | `README.md`, `SECURITY.md`, the user pages in `docs/` (`build-the-stick.md`, `how-it-runs.md`, `rules.md`, `drivers.md`, `tweaks.md`, `software.md`, `troubleshooting.md`, `hyper-v.md`), `Deploy/Hardening/README.md`, `Deploy/Packs/README.md`, the text in the windows | All the rules |
| Developers | `docs/code-layout.md` (code layout and checks), `docs/app-transfer-handoff.md` | Developer text |
| Records | `docs/roadmap.md`, `docs/user-data-transfer.md` | Not checked |

Keep developer text out of the README and the user pages (rule 11): put it in `docs/code-layout.md`, and link to it.

## Warnings in the windows

A warning in a window comes before the button that does the step. It uses the danger colour of the wizard
(`DangerBrush`, #B91C1C) and an icon.

## Terms

<!-- vale off -->
| Use | Do not use | What it is |
|---|---|---|
| W11PPI | | the project |
| the stick | the USB, the install stick | the USB stick with the Windows installer and W11PPI |
| the stick builder | the USB builder | W11PPI 1: the window and `Tools/Build-Usb.ps1`, which make the stick |
| the wizard | | the window on the new PC where you choose users, software, drivers and settings |
| the engine | the deploy app | the part that does what the wizard chose (`Deploy/Start-Deploy.ps1`) |
| W11DI | the driver installer (alone) | Erlbon's careful driver installer, a separate program |
| SDI (Snappy Driver Installer) | the driver installer (alone) | the other driver installer, from its own makers |
| the Tweaks page | the Hardening page | the wizard page with the tick boxes from `Deploy/Hardening/` |
| the info panel | | the facts in the corner of the desktop |
| Windows PE | WinPE (in text) | Microsoft's small Windows that starts from the stick |
| Wi-Fi | wifi, WiFi | |
<!-- vale on -->

The first time "W11DI" or "SDI" comes in a text, give its job in brackets: "W11DI (driver installer)".

**The numbers:** "W11PPI 1" is the stick builder and "W11PPI 2" is the wizard and the engine. On the new PC, the
logos count the two steps of W11PPI 2: the wizard is step 1 of 2 ("1/2"), and the progress window of the engine is
step 2 of 2 ("2/2").

## Commit messages

As the shared rules say: `part: what changed`. Use one of these parts: `stick builder`, `wizard`, `engine`,
`info panel`, `Tweaks`, `software`, `drivers`, `wallpaper`, `VM run`, `tests`, `docs` or `README`.

## How the check works

The shared **Docs style** check runs on each pull request that changes Markdown. It adds notes to the changed lines,
and it never stops a merge. See "How the check works" in the shared STYLE.md.

- `.vale.ini` says which files are user text and which are developer text. Its `Packages` line names the version of
  the shared rules (the tag `style-v2`).
- W11PPI's own rules are in `.vale/styles/W11PPI/`: the terms above.
- To check on your own PC: get Vale from vale.sh. In the repository folder, run `vale sync` once, then
  `vale README.md`.
- When a name changes, add it to the terms table above and to `.vale/styles/W11PPI/Terms.yml`.
