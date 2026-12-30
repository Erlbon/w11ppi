# Rules the deploy follows, and names on your PC

Back to the [README](../README.md).

It was called
"ltsc-deploy" until 2026-10-20. Its scheduled tasks were named `Ltsc*` and its folder `C:\ProgramData\LtscDeploy`; they are now `W11PPI-*`
and `C:\ProgramData\W11PPI` (see "Names on your PC"). A machine deployed under the old names is carried over by the next engine run.

### Names on your PC

Scheduled tasks: `W11PPI-AccessGuard`, `W11PPI-PatchWindow`, `W11PPI-InfoOverlay`, `W11PPI-WallpaperRotator`, `W11PPI-EventWatch`,
`W11PPI-DiskHealth`, `W11PPI-CleanCache`, `W11PPI-NetChange` and `W11PPI-RunAsSystem` (one-time helpers), and during a deploy
`W11PPI-DeployResume` and `W11PPI-DeployCleanup`. Folders: `C:\Deploy` (the copy from the stick; only administrators can change it), `C:\ProgramData\W11PPI` (installed
scripts, logs, backups for `-Undo`, the initial-password note) and `%LOCALAPPDATA%\W11PPI` per user (wallpaper cache). Policies are
under `HKLM\SOFTWARE\Policies`. Under the old project name the tasks were `Ltsc*` and the folders `LtscDeploy`; the engine renames
them on its next run (`Update-LegacyInstall` in `Deploy\Common.ps1`: folders moved, each task registered again under the new name
and then removed, a task that cannot be re-registered keeps its old name). The scripts installed under the old name are replaced
when the stages that install them run again: `-Redo settings,hardening,desktop`.

## Rules the deploy follows

- **Neutral defaults, your own values in a machine preset.** `config.json` ships one example user (`owner`, an admin), keeps
  the time zone the computer has, allows Remote Desktop from the home network only, has the driver installer off, and the
  answer file and `Tools\usb-settings.json` say English (US), US keyboard, UTC. Values that belong to one particular owner live
  in `Deploy\Profiles\Machines\<name>.json` (`"usb"` = overlay for `usb-settings.json`, `"config"` = overlay for `config.json`)
  and are picked on purpose: `Tools\Build-Usb.ps1 -Machine <name>` (answer file and the stick's `config.json`) or
  `Deploy\Start-Wizard.ps1 -Machine <name>` (the wizard's starting values). `example.json` is a filled-in example (Norwegian
  locale, two admin accounts, Tailscale range, repairing guard, the W11DI driver installer); copy it as a template. Your own
  presets, App Transfer records and the profiles built on them stay out of git (`.gitignore`): they name your accounts, network and PCs.
  For the same reason a stick gets only the preset picked with `-Machine` and the record it uses, and both are removed from `C:\Deploy` at the end.
- **Safe defaults.** Out of the box: Remote Desktop is off (and, when you switch it on, from the home network only, with
  Windows' own session time limits), an account locks after 10 wrong passwords (`account_lockout_threshold`; `disable_account_lockout`
  gives 0 = never), passwords can be any length but not empty (`min_password_length`, 1 by default; Remote Desktop refuses empty passwords; raise it if you want a minimum: the wizard and the Run script enforce it, and the settings stage also sets it as Windows policy, `net accounts /minpwlen`, capped at 14 which is all Windows takes there) and expire as Windows decides
  (`password_never_expires` is off). With Remote Desktop on, the wizard warns about that: an expired password cannot be changed over it. Every one of these is a setting in `config.json` or a tick box in the wizard.
- **Your own access is paramount** (remote-only machine). The *access guard* (`Access-Guard.ps1`, SYSTEM task at start-up
  and every 15 minutes) is installed when Remote Desktop is on. By default (`rdp.access_guard`: `"report"`) it only
  **reports**: what is off goes to `access-guard.log` and `access-guard.status.json`, nothing is changed. Set `"repair"` (the
  wizard's "Access guard repairs by itself" tick box) and it puts back what keeps you out: the Remote Desktop service, the
  firewall rule and its allowed addresses, and the accounts (enabled, not locked, password never expires if configured,
  administrator and Remote Desktop membership), plus the lockout threshold and Tailscale. `"off"` does not install it.
  `Access-Guard.ps1 -Check` only reports. The guard does not touch a firewall rule's network profile; a Public network is
  only noted (set `rdp.make_network_private` to `true`, with repair on, to have it switched to Private).
- **Remote Desktop fails closed.** `rdp.allowed_from` is checked before anything is switched on (LocalSubnet, Any, an address,
  a range `a-b`, or a network `a/24`). The firewall rules get their addresses first and are enabled afterwards; an empty list,
  a typo or a rule that will not take the list leaves Remote Desktop **off** and the problem in `failures.txt`. "Any address"
  is allowed but logged as a warning, and the wizard's Review page shows one too.
- **The deploy account is locked down from the moment the wizard opens.** `deploy-tmp` is an administrator with no password.
  Between the end of Setup and the wizard's first line it exists with no restriction of the deploy's own; Windows' rule that a
  blank-password account may sign in only at the console (the "Limit local account use of blank passwords to console logon
  only" policy, on by default) keeps it off the network in that window. The wizard (and the engine, again) deny it every network and Remote Desktop logon and give it an
  expiry date 3 days ahead, so it is useless to anyone except the local autologon, even if the deploy dies half way.
  When no other administrator is ready at the end, the expiry date is taken away (else nobody could manage the PC after 3 days); the other limits stay. Side
  effect in a Hyper-V VM: the enhanced session (copy and paste) uses Remote Desktop and stops working for it; for VM tests only,
  `tests\New-TestVm.ps1` therefore sets `"lock_temp_account": false` (under `settings`) in its own copy of the config, never in the repo.
- **`C:\ProgramData\W11PPI` can only be changed by administrators.** Its scripts run as SYSTEM or administrator. The engine, the runner and
  `Hardening.ps1` lock it before they use it; a file there that no administrator made is moved to a `set-aside-<time>` folder and not used.
- **A restart in the middle resumes** through the scheduled task `W11PPI-DeployResume` (elevated, at logon of the deploy account,
  with the chosen config and work folder on its command line), not a Run key. The task is registered before the first stage, so the deploy also goes on after a power cut (programs that
  were already installed are not installed again), and once more before each restart; if that fails the deploy does not restart: it lists the problem, carries on with the other stages and leaves the restart to you.
- **An error in one stage does not stop the deploy.** It is logged with its stack and listed as a problem, and the stage is not marked
  done: it is tried once more after the next restart, and `-Redo <stage>` runs it again by hand. A log file that is in use never stops a stage; the later stages,
  the failure list and the clean-up still run. Failures are saved with each finished stage, so a restart does not forget them.
  The one thing that does not run after a failure is the removal of the deploy account and autologon: it needs another
  administrator that is ready (see the timeline in [how-it-runs.md](how-it-runs.md)), so a failed accounts stage cannot lock you out.
- **Never restart by itself** is a wizard setting (`settings.allow_deploy_reboots`); **off by default**: the deploy restarts in the
  middle when a step needs it (it resumes by itself) and at the end, the same default in the wizard and the engine, and the Review
  page says which applies. Ticked, it stops the deploy's own restarts;
  the Hardening page has matching items that stop Windows Update restarting the machine. The automatic restart after a blue
  screen stays on on purpose.
- **An install that takes more than 5 minutes is broken.** It is killed, listed as a failure, and the deploy goes on;
  packages that depend on it are skipped. Only Docker Desktop (25), the VS Build Tools (40) and the C++ workload (60)
  have longer limits (`timeout_minutes` in the pack file).
