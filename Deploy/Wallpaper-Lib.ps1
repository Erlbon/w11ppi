# Wallpaper-Lib.ps1 - sets the signed-in user's wallpaper. Dot-sourced by Rotate-Wallpaper.ps1 and Show-Info.ps1, and (for
# the per-user task below) by the deploy engine and InfoPanel-Lib.ps1. ASCII only.

function Set-Wallpaper {
    param([string]$Path, [string]$Style)
    $styles = @{ fill = @('10', '0'); fit = @('6', '0'); stretch = @('2', '0'); tile = @('0', '1'); center = @('0', '0'); span = @('22', '0') }
    $st = $styles[$Style]
    if (-not $st) { $st = $styles['fill'] }
    $key = 'HKCU:\Control Panel\Desktop'
    Set-ItemProperty -Path $key -Name WallpaperStyle -Value $st[0] -Type String
    Set-ItemProperty -Path $key -Name TileWallpaper -Value $st[1] -Type String
    if (-not ('W11ppiWallpaper' -as [type])) {
        Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public class W11ppiWallpaper {
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
}
'@
    }
    if (-not [W11ppiWallpaper]::SystemParametersInfo(20, 0, $Path, 3)) { throw 'SystemParametersInfo failed' }
}

function Test-InstallWallpaperUser {
    # $true for the deploy account while the install runs: Set-InstallWallpaper (Common.ps1) marks it, and the rotator and the info
    # panel leave its "Setting up this PC" wallpaper alone. The mark goes with the account when the deploy removes it.
    param([string]$Key = 'HKCU:\Software\W11PPI')
    try { return ((Get-ItemProperty -Path $Key -Name InstallWallpaper -ErrorAction Stop).InstallWallpaper -eq 1) } catch { return $false }
}

function New-UserSignInTask {
    # The parts of a task that runs a script for every user (BUILTIN\Users) in their own session: at sign-in, then every
    # $Every (zero = at sign-in only). A wallpaper must be set in the user's own session, hence a task. Registers nothing.
    param([string]$Script, [timespan]$Every = [timespan]::Zero, [int]$LimitMinutes = 5)
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $Script)
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    if ($Every -gt [timespan]::Zero) {
        $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval $Every).Repetition
    }
    $principal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Users' -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes $LimitMinutes)
    @{ Action = $action; Trigger = $trigger; Principal = $principal; Settings = $settings }
}

function Register-UserSignInTask {
    # Registers (or replaces) the task New-UserSignInTask describes. Needs administrator rights.
    param([string]$TaskName, [string]$Script, [timespan]$Every = [timespan]::Zero, [int]$LimitMinutes = 5)
    $p = New-UserSignInTask -Script $Script -Every $Every -LimitMinutes $LimitMinutes
    Register-ScheduledTask -TaskName $TaskName @p -Force
}
