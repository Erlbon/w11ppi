# Hardening items

Each `.json` file here is a list of settings. `02` to `05` are the security lists; the others are for an always-on machine:
mostly reliability and comfort, and some that lower security (see "Tweaks" in `docs/tweaks.md`). The wizard shows them on its **Tweaks** page (called Hardening before) as tick boxes, the deploy applies the ticked ones right after the accounts and settings stages
(and after the driver installer, so the network card exists), and `Deploy\Hardening.ps1` can check or undo them later.
Add an item by adding a line; add a file for a new group. Files starting with `_` are ignored.

```json
{ "title": "Crash resistance", "items": [
  { "id": "sleep-never", "type": "powercfg", "subgroup": "SUB_SLEEP", "setting": "STANDBYIDLE", "value": 0, "desc": "Never sleep" }
] }
```

| `type` | fields | what it does |
| --- | --- | --- |
| `nic_property` | `name`, `value` | an advanced property of the network card, by its display name (skipped when the driver does not have it) |
| `nic_power_mgmt` | `value` (`Disabled`/`Enabled`) | "Allow the computer to turn off this device to save power"; restarts the adapter once |
| `powercfg` | `subgroup`, `setting`, `value` | a power-plan value on mains power; names or GUIDs as `powercfg` accepts them |
| `registry` | `path`, `name`, `value`, `regtype`, `restart_service` | a registry value (`regtype` defaults to `DWord`); the optional service is restarted after a change |
| `task_state` | `taskpath`, `taskname`, `value` (`Disabled`/`Enabled`) | switch a scheduled task off or on (falls back to SYSTEM when Windows refuses an administrator) |
| `service_start` | `service`, `value` (`Automatic`/`Manual`/`Disabled`) | a service's start type; skipped when the service is not installed |
| `service_recovery` | `service`, `value` (`Restart`/`None`) | restart the service after a failure (60 s, three times); skipped when not installed |
| `defender_exclusion` | `paths` (environment variables allowed), `value` (`Excluded`/`Scanned`) | Defender does not scan those folders |
| `maintenance_task` | `taskname`, `job`, `schedule` (`startup`/`daily`/`weekly`), `value` (`Installed`/`None`) | installs a SYSTEM task that runs one job of `Maintenance.ps1` (EventWatch, DiskHealth, CleanCache) |
| `event_log_size` | `log`, `value` (MB) | the maximum size of an event log (System, Application) |
| `event_log_channel` | `log`, `value` (`Enabled`/`Disabled`) | switches an operational log on or off (Storport, Kernel-PnP) |
| `pagefile` | `value` (MB, or `Automatic`) | a fixed page file on the system drive, initial size = maximum size, or back to automatic |
| `system_restore` | `value` (`5%`, or `Off`) | System Restore on the system drive with that much room for restore points, or off |
| `windows_feature` | `features` (names), `value` (`Enabled`/`Disabled`) | Windows optional features (WSL needs a restart, which the deploy does at its end) |
| `defender_preference` | `name` (a `Set-MpPreference` parameter), `value` (`Enabled`/`AuditMode`/`Disabled`) | a Defender setting; read back after the change, because tamper protection can ignore it |
| `asr_rule` | `rule` (GUID), `value` (`Enabled`/`AuditMode`/`Disabled`) | an attack surface reduction rule |
| `smb_server` | `name` (a `Set-SmbServerConfiguration` parameter), `value` (number) | a minimum of the SMB server, never lowered |
| `security_state` | `name`, `value` (`On`/`Off`) | only with `"check_only": true`: `Hardening.ps1 -Check` reports it, nothing changes it |

`"goal": "security"` or `"declutter"` lets `Hardening.ps1 -Goal` pick those items alone, for a PC that is not an always-on
machine. An `AuditMode` value never replaces a rule that already blocks. `source` says where the setting comes from. Two items
must not change the same setting.

An item with `"default": false` starts **unticked** in the wizard and is skipped by the deploy and by `Hardening.ps1` unless it is
ticked on purpose (or named with `-Only`, or `-IncludeOptional` is given). Use it for anything that trades safety for comfort.

A config (a machine preset, for example) can override the defaults: `"hardening": { "on": [ids], "off": [ids] }`. `off` wins over
`on`, `on` over the item's default (the example machine preset turns on the fixed page file, System Restore, WSL and no automatic restart
after a crash).

Every item has a unique `id` and a one-line `desc` (what the wizard shows). Before anything is changed, the current
values of the ticked items are saved to `%ProgramData%\W11PPI\hardening-backup-<time>.json`.
`tests\check.ps1` reads every item and reports a missing id, an unknown type or a duplicate id.
