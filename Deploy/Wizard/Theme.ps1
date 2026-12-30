# Theme.ps1 - light and dark palettes for the wizard. Controls refer to the brushes with DynamicResource,
# so replacing an entry in the Theme.xaml dictionary re-colours the whole window at once.

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class W11ppiDwm {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
}
'@

# the surfaces, lines, text and red that Roda and Ianitor share, with W11PPI's own teal as the accent (the logo's colour).
# Warn and Good are the family's amber and green, for warning lines and done marks.
$script:Palettes = @{
    light = @{
        BgBrush = '#EEF0F5'; CardBrush = '#FFFFFF'; TextBrush = '#1D2330'; MutedBrush = '#636B7D'; LineBrush = '#D9DDE7'
        LineStrongBrush = '#B9BFCC'; InputBrush = '#FFFFFF'; ButtonBrush = '#F5F6FA'; AccentBrush = '#0F766E'
        AccentSoftBrush = '#D5F2EE'; AccentTextBrush = '#0F766E'; DangerBrush = '#B3382C'; OnAccentBrush = '#FFFFFF'
        WarnBrush = '#8A6410'; GoodBrush = '#2E7D46'
    }
    dark = @{
        BgBrush = '#171C27'; CardBrush = '#1E2535'; TextBrush = '#E6E9EF'; MutedBrush = '#8A93A3'; LineBrush = '#313B4F'
        LineStrongBrush = '#4A566E'; InputBrush = '#121722'; ButtonBrush = '#2A3344'; AccentBrush = '#5EEAD4'
        AccentSoftBrush = '#1D4048'; AccentTextBrush = '#5EEAD4'; DangerBrush = '#D9776B'; OnAccentBrush = '#171C27'
        WarnBrush = '#E8A33D'; GoodBrush = '#7FB98A'
    }
}
$script:ThemeName = 'light'

function Get-SystemTheme {
    try {
        $v = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme'
        if ($v -eq 0) { return 'dark' }
    } catch { }
    return 'light'
}

function Set-TitleBarTheme {
    # Dark title bar on Windows 10 1809+ / 11. Needs the window handle, so it does nothing until the window exists.
    param([bool]$Dark)
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
    if ($h -eq [IntPtr]::Zero) { return }
    $v = [int]$Dark
    [void][W11ppiDwm]::DwmSetWindowAttribute($h, 20, [ref]$v, 4)
}

function Set-Theme {
    param([ValidateSet('light', 'dark')][string]$Name)
    foreach ($key in $Palettes[$Name].Keys) {
        $color = [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($Palettes[$Name][$key])
        $script:ThemeDict[$key] = [System.Windows.Media.SolidColorBrush]::new($color)
    }
    $script:ThemeName = $Name
    $Ctl.btnTheme.Content = $(if ($Name -eq 'dark') { 'Switch to light' } else { 'Switch to dark' })
    Set-TitleBarTheme ($Name -eq 'dark')
}
