# How it runs: the timeline

Back to the [README](../README.md).

## How it is triggered (the timeline)

> [!WARNING]
> Make sure that you choose the correct disk in Windows Setup. A partition that you delete or format there loses all
> its data, and you cannot get it back.

1. **Boot from the stick, pick edition and disk yourself, click Next.** The answer file supplies language, licence, a generic
   LTSC product key (selects the edition only, does not activate) and the temporary admin account `deploy-tmp`.
   Setup finds `autounattend.xml` only on **removable media** (USB stick, DVD), never on a fixed disk.
2. **Setup finishes, reboots, and logs in as `deploy-tmp` by itself** (autologon, up to 10 logons).
3. **First-logon commands run, already with administrator rights** (this is the moment the wizard starts):
   1. If `C:\Deploy` is missing (it is only there when Setup copied `$OEM$`), it is copied from any drive that holds a
      `Deploy` folder (the test VM's DVD, or a plain USB stick with `Deploy` at its root).
   2. `powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C:\Deploy\Start-Wizard.ps1`.
4. **The wizard opens** (seven pages). It fits itself to the screen and takes the focus for a few seconds, because the
   desktop is still settling at first logon (an open Start menu used to cover it). You choose users, settings,
   tweaks, desktop, software and drivers, then press Review > Start. Choices go to `C:\Deploy\work\config.chosen.json`
   (never a password).
5. **The engine runs in the same process** (`Start-Deploy.ps1`), stage by stage:
   accounts > settings (+ access guard) > drivers (before) > hardening > desktop (+ wallpaper rotator + info panel) >
   software > hardening (second pass) > drivers (after) > finalize. **The network is tested first** (adapter up, IPv4 address, name lookup, HTTPS to
   community.chocolatey.org). With the driver installer on and set to "automatic" (the default), a failing test runs it
   *before* anything else, so a missing network or Wi-Fi driver comes up first; a working network lets it run last. Before
   the software stage the test runs again (waiting up to a minute for DHCP or Wi-Fi); with no network the online packages
   fail at once with the reason, instead of each sitting out its 5-minute limit, and local installers still run.
6. **A restart in the middle** (only if a stage asks for one and "Never restart by itself" is off) resumes through a
   scheduled task and autologon of `deploy-tmp`. The task is there from the start of the engine, so a power cut resumes the same way:
   finished stages and installed programs are not run again. (A power cut while the wizard is still open does not: start the wizard by hand, see below.) **At the end** autologon is removed, `deploy-tmp` is deleted at the next start-up,
   and the computer restarts, unless "Never restart by itself" is ticked: then it logs `RESTART NEEDED` and stops.
   **Only if another administrator is ready**: the deploy first checks that an enabled, non-expired administrator other than
   `deploy-tmp` with a password set exists (the cleanup task checks again before it deletes). If not, autologon and `deploy-tmp`
   stay, the account's 3-day expiry date is taken away, the problem is logged and listed in `failures.txt`, a text with the commands to
   make an administrator and finish (`-Redo finalize`) opens on the screen, and nothing restarts.
   User names equal to `deploy-tmp`, `Administrator`, `Guest`, the other built-in accounts or the computer name are refused.
   The removal itself is checked: if the account is still there afterwards (a loaded profile, say), the cleanup task disables it,
   writes the reason to `C:\Deploy\work\cleanup.log`, stays registered and tries again at every start.
7. Logs: `C:\Deploy\work\deploy-*.log`. Problems are listed in `C:\Deploy\work\failures.txt`. A stage that an error
   stopped is not marked done: it is tried once more after the next restart, then only by hand (`-Redo <stage>`).
8. **The progress window** (the 2/2 logo; the wizard is 1/2). The engine opens `Deploy\Show-Progress.ps1` in a process of its own at
   the start of every run, so it is there again after each restart. It only reads the newest `deploy-*.log` and `state.json`, every
   two seconds, and shows the ten stages (done, current, waiting), the step in progress ("Installing git (14 of 38 programs)"),
   a progress bar, the last five log lines and the problems so far. Closing it does not stop or change the install; a second copy
   ends at once. A dry run does not open it, and `W11PPI_NO_PROGRESS=1` in the environment switches it off. To look at it without a
   deploy: `powershell -STA -File Deploy\Show-Progress.ps1 -WorkDir <a folder with a deploy log> -SnapshotPath out.png` renders it to a picture.

If the wizard does not come up, or you closed it, start it by hand in an **administrator** PowerShell:
`powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C:\Deploy\Start-Wizard.ps1`. Started without administrator
rights it asks for them (a UAC prompt) and re-opens itself; that prompt does not appear in the normal first-logon flow.

**If `C:\Deploy` cannot be found at first logon** (no `$OEM$` copy and no drive D: to P: with `\Deploy\Start-Wizard.ps1`), the
first-logon command says so in a console window that stays open: what is missing, where it should be, and the command to run
once the stick is plugged in. Without it nothing would have been shown, with an administrator session (autologon of
`deploy-tmp`, up to 10 logons) left on the desktop.

**On a computer that has been deployed already** every stage is marked done in `C:\Deploy\work\state.json`. The wizard then asks
whether to run every stage again (Yes) or close (No); the engine, started by hand, says "nothing was run: every stage is already marked
done" instead of ending as if it had worked, and `-Redo all` (or `-Redo <stage names>`) runs the stages again. Delete `state.json` to
start from nothing.

## Run it again without questions: Export script and the default folder

The wizard's last page has **Export script**: it saves everything the page lists as `Run-<name>.ps1` plus a double-click
`Run-<name>.cmd`. The script is self-contained (the choices are inside it, so there is nothing to import): on a machine it asks for
administrator rights, prints the list, counts down 30 seconds (Enter starts at once, any other key cancels) and installs with no
more questions. It can hold an **initial password** in plain text (warned about in the page and in the file) so that nothing is
asked at all; without one it asks once for the password of all the accounts. The password must be plain ASCII and at least the
minimum length (the script is an ASCII file, so a national letter would silently become `?`: the export refuses it with a
message); the choices themselves (computer name, paths) keep national letters. Change that password after the install: the wallpaper
panel shows a red row, "CHANGE the install password of: alice, ...", until each account's password has changed (the deploy notes
when the password was set, in `C:\ProgramData\W11PPI\initial-passwords.json`, and compares). The plain-text password is
blanked in the scripts on the machine as soon as the accounts exist (and again at the end), so it does not stay in `C:\Deploy`;
the copy on your stick is yours to look after.

A folder called **`Deploy\Presets\default\`** is special: when it holds a `Run-*.ps1` (the newest, if several), the wizard's first
start runs it by itself, countdown first; cancelling the countdown opens the wizard as usual (`-NoDefault` skips the folder). The
export dialog saves into that folder; save elsewhere (`Presets\<name>\`) to keep a spare. The folder is not in git, because
scripts can hold a password. `Tools\Build-Usb.ps1` copies only `Presets\default` (and the README) to the stick: spares stay on
your PC, unless you pass `-IncludeSparePresets`; `-Preset <name>` puts that one script into `default` on the stick. Presets are for machines you install again, such as the media server or the AI desktop.
