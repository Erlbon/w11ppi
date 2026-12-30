# Ui.ps1 - small WPF helpers shared by the wizard pages (dot-sourced by Start-Wizard.ps1). ASCII only.

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml
Add-Type -AssemblyName System.Windows.Forms   # only for the folder picker

$script:Ctl = @{}   # every named control of every page, by name

# ------------------------------------------------------------------ icons (a drawn line icon on every button and beside
# every section heading, the family's rule). Drawn on a 16-unit grid like Ianitor's New-IbIcon, so there is nothing to ship.
# A button or an H heading finds its icon by its text (the table below), so pages and code-made buttons need no change;
# w:Icons.Name="key" names one by hand, w:Icons.Fallback="key" is used when no rule matches. Theme.xaml reaches this class
# as xmlns:w="clr-namespace:W11ppiUi;assembly=W11ppiUi"; Read-Xaml puts the real (generated) assembly name in.
if (-not ('W11ppiUi.Icons' -as [type])) {
    $wpfRefs = @([System.Windows.Window].Assembly.Location, [System.Windows.Media.Geometry].Assembly.Location,
        [System.Windows.DependencyObject].Assembly.Location, [System.Xaml.XamlReader].Assembly.Location, [System.Uri].Assembly.Location)
    Add-Type -ReferencedAssemblies $wpfRefs -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Shapes;
namespace W11ppiUi {
public static class Icons {
    static readonly Dictionary<string, Geometry> glyphs = new Dictionary<string, Geometry>(StringComparer.OrdinalIgnoreCase);
    static readonly List<KeyValuePair<Regex, string>> rules = new List<KeyValuePair<Regex, string>>();
    static bool busy;

    public static void AddGlyph(string name, string data) { Geometry g = Geometry.Parse(data); g.Freeze(); glyphs[name] = g; }
    public static void AddRule(string pattern, string name) { rules.Add(new KeyValuePair<Regex, string>(new Regex(pattern, RegexOptions.IgnoreCase), name)); }
    public static Geometry Get(string name) { Geometry g; return (name != null && glyphs.TryGetValue(name, out g)) ? g : null; }
    public static string[] GlyphNames() { return new List<string>(glyphs.Keys).ToArray(); }
    public static string Match(string text) {
        if (string.IsNullOrEmpty(text)) return null;
        text = text.Trim();
        foreach (KeyValuePair<Regex, string> r in rules) { if (r.Key.IsMatch(text)) return r.Value; }
        return null;
    }

    // what the templates draw (null: no icon)
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.RegisterAttached("Glyph", typeof(Geometry), typeof(Icons), new FrameworkPropertyMetadata(null));
    public static Geometry GetGlyph(DependencyObject o) { return (Geometry)o.GetValue(GlyphProperty); }
    public static void SetGlyph(DependencyObject o, Geometry v) { o.SetValue(GlyphProperty, v); }
    // an icon named by hand ("none": no icon)
    public static readonly DependencyProperty NameProperty = DependencyProperty.RegisterAttached("Name", typeof(string), typeof(Icons), new FrameworkPropertyMetadata(null, Changed));
    public static string GetName(DependencyObject o) { return (string)o.GetValue(NameProperty); }
    public static void SetName(DependencyObject o, string v) { o.SetValue(NameProperty, v); }
    // the icon when no rule matches the text
    public static readonly DependencyProperty FallbackProperty = DependencyProperty.RegisterAttached("Fallback", typeof(string), typeof(Icons), new FrameworkPropertyMetadata(null, Changed));
    public static string GetFallback(DependencyObject o) { return (string)o.GetValue(FallbackProperty); }
    public static void SetFallback(DependencyObject o, string v) { o.SetValue(FallbackProperty, v); }
    // set by the Button style: follow the button's text
    public static readonly DependencyProperty AutoProperty = DependencyProperty.RegisterAttached("Auto", typeof(bool), typeof(Icons), new FrameworkPropertyMetadata(false, Hook));
    public static bool GetAuto(DependencyObject o) { return (bool)o.GetValue(AutoProperty); }
    public static void SetAuto(DependencyObject o, bool v) { o.SetValue(AutoProperty, v); }
    // set by the H style: an icon in front of the heading's text
    public static readonly DependencyProperty HeadingProperty = DependencyProperty.RegisterAttached("Heading", typeof(bool), typeof(Icons), new FrameworkPropertyMetadata(false, Hook));
    public static bool GetHeading(DependencyObject o) { return (bool)o.GetValue(HeadingProperty); }
    public static void SetHeading(DependencyObject o, bool v) { o.SetValue(HeadingProperty, v); }
    static readonly DependencyProperty HookedProperty = DependencyProperty.RegisterAttached("Hooked", typeof(bool), typeof(Icons), new FrameworkPropertyMetadata(false));

    static void Hook(DependencyObject d, DependencyPropertyChangedEventArgs e) {
        if (!(bool)e.NewValue) { Update(d); return; }
        if (!(bool)d.GetValue(HookedProperty)) {
            d.SetValue(HookedProperty, true);
            DependencyProperty p = (d is TextBlock) ? TextBlock.TextProperty : ContentControl.ContentProperty;
            DependencyPropertyDescriptor dpd = DependencyPropertyDescriptor.FromProperty(p, d.GetType());
            if (dpd != null) dpd.AddValueChanged(d, OnTextChanged);
        }
        Update(d);
    }
    static void Changed(DependencyObject d, DependencyPropertyChangedEventArgs e) { Update(d); }
    static void OnTextChanged(object sender, EventArgs e) { DependencyObject d = sender as DependencyObject; if (d != null) Update(d); }

    public static string TextOf(DependencyObject d) {
        TextBlock tb = d as TextBlock;
        if (tb != null) return tb.Text;
        ContentControl cc = d as ContentControl;
        if (cc != null) { string s = cc.Content as string; if (s != null) return s; TextBlock inner = cc.Content as TextBlock; if (inner != null) return inner.Text; }
        return null;
    }

    public static void Update(DependencyObject d) {
        if (busy) return;
        string name = (string)d.GetValue(NameProperty);
        if (name == null) {
            name = Match(TextOf(d));
            if (name == null) name = (string)d.GetValue(FallbackProperty);
        }
        d.SetValue(GlyphProperty, Get(name));
        TextBlock tb = d as TextBlock;
        if (tb != null && (bool)tb.GetValue(HeadingProperty)) PlaceHeadingIcon(tb);
    }

    static void PlaceHeadingIcon(TextBlock tb) {
        busy = true;
        try {
            List<Inline> old = new List<Inline>();
            foreach (Inline il in tb.Inlines) { if ("w11icon".Equals(il.Tag)) old.Add(il); }
            foreach (Inline il in old) tb.Inlines.Remove(il);
            Geometry g = (Geometry)tb.GetValue(GlyphProperty);
            if (g == null || tb.Inlines.Count == 0) return;
            Path p = NewPath(g, 16);
            p.Margin = new Thickness(0, 0, 8, 0);
            p.SetResourceReference(Shape.StrokeProperty, "AccentTextBrush");
            InlineUIContainer c = new InlineUIContainer(p);
            c.BaselineAlignment = BaselineAlignment.Center;
            c.Tag = "w11icon";
            tb.Inlines.InsertBefore(tb.Inlines.FirstInline, c);
        } finally { busy = false; }
    }

    // one icon as a shape, for code that places icons itself (Review cards, progress stages)
    public static Path NewPath(Geometry g, double size) {
        Path p = new Path();
        p.Data = g; p.Width = 16; p.Height = 16; p.Stretch = Stretch.None;   // drawn on its 16-unit grid, scaled as a whole
        if (size != 16) p.LayoutTransform = new ScaleTransform(size / 16.0, size / 16.0);
        p.StrokeThickness = 1.5; p.StrokeLineJoin = PenLineJoin.Round; p.StrokeStartLineCap = PenLineCap.Round; p.StrokeEndLineCap = PenLineCap.Round;
        p.SnapsToDevicePixels = false;
        p.VerticalAlignment = VerticalAlignment.Center;
        return p;
    }
    public static Path NewIcon(string name, double size, string brushKey) {
        Path p = NewPath(Get(name), size);
        if (!string.IsNullOrEmpty(brushKey)) p.SetResourceReference(Shape.StrokeProperty, brushKey);
        return p;
    }
}
}
'@
    # 16-unit grid, stroke only (the templates draw them with a 1.5 line, round ends). Same icon for the same thing everywhere.
    $glyphs = [ordered]@{
        back      = 'M10,3 L5,8 L10,13'
        next      = 'M6,3 L11,8 L6,13'
        close     = 'M4,4 L12,12 M12,4 L4,12'
        check     = 'M3,8.5 L6.5,12 L13,4.5'
        pc        = 'M1.5,2 H14.5 V11 H1.5 Z M8,11 V14 M4.5,14 H11.5'
        remote    = 'M1.5,2 H14.5 V11 H1.5 Z M8,11 V14 M4.5,14 H11.5 M5.5,8.5 L10.5,4.5 M7.5,4.5 H10.5 V7.5'
        shield    = 'M8,1.5 L14,3.5 L13,10 L8,14.5 L3,10 L2,3.5 Z'
        lock      = 'M3,7 H13 V14.5 H3 Z M5.2,7 V5 A2.8,2.8 0 0 1 10.8,5 V7 M8,10 V11.5'
        kit       = 'M1.5,5 H14.5 V14 H1.5 Z M5.5,5 V2 H10.5 V5 M1.5,9 H14.5'
        package   = 'M2,4.5 H14 V14 H2 Z M2,4.5 L4.5,1.5 H11.5 L14,4.5 M8,1.5 V4.5 M6,8 H10'
        windows   = 'M2,2 H7.2 V7.2 H2 Z M8.8,2 H14 V7.2 H8.8 Z M2,8.8 H7.2 V14 H2 Z M8.8,8.8 H14 V14 H8.8 Z'
        download  = 'M8,1.5 V10 M4.5,6.5 L8,10 L11.5,6.5 M2,14 H14'
        disc      = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M6,8 A2,2 0 1 1 10,8 A2,2 0 1 1 6,8 Z'
        tools     = 'M2.5,13.5 L8,8 M9.2,2.3 A3.6,3.6 0 1 0 13.7,6.8 L11.2,6.8 L9.2,4.8 Z'
        folder    = 'M1.5,3 H6 L7.5,5 H14.5 V13.5 H1.5 Z'
        usb       = 'M4.5,1.5 H11.5 V6.5 H4.5 Z M3,6.5 H13 V14.5 H3 Z M6.6,3.6 V4.4 M9.4,3.6 V4.4'
        build     = 'M4.5,2.5 L13,8 L4.5,13.5 Z'
        log       = 'M3,1.5 H13 V14.5 H3 Z M5.5,5 H10.5 M5.5,8 H10.5 M5.5,11 H8.5'
        stop      = 'M3.5,3.5 H12.5 V12.5 H3.5 Z'
        ok        = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M4.8,8.3 L7,10.5 L11.2,5.8'
        bad       = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M5.5,5.5 L10.5,10.5 M10.5,5.5 L5.5,10.5'
        warn      = 'M8,1.8 L14.8,14 H1.2 Z M8,6 V9.5 M8,11.7 V11.9'
        info      = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M8,7.2 V11.5 M8,4.6 V4.8'
        refresh   = 'M13.3,6 A5.6,5.6 0 1 0 13.6,9.5 M13.8,2 V6.2 H9.6'
        web       = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M8,1.5 A3,6.5 0 1 1 8,14.5 A3,6.5 0 1 1 8,1.5 Z M1.5,8 H14.5'
        clock     = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M8,4 V8 L11,10'
        code      = 'M5,3.5 L1.5,8 L5,12.5 M11,3.5 L14.5,8 L11,12.5 M9.5,2.5 L6.5,13.5'
        switch    = 'M5,4.5 H11 A3.5,3.5 0 0 1 11,11.5 H5 A3.5,3.5 0 0 1 5,4.5 Z M11,6.5 A1.5,1.5 0 1 1 11,9.5 A1.5,1.5 0 1 1 11,6.5 Z'
        theme     = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z M8,1.5 V14.5 M8,4.5 H12.9 M8,8 H14.5 M8,11.5 H12.9'
        save      = 'M2,2 H11.5 L14,4.5 V14 H2 Z M5,2 V5.5 H10.5 V2 M4.5,14 V9 H11.5 V14'
        keyboard  = 'M1,4 H15 V12.5 H1 Z M3.6,6.9 V7.1 M6.5,6.9 V7.1 M9.5,6.9 V7.1 M12.4,6.9 V7.1 M4.5,10 H11.5'
        user      = 'M5,4.8 A3,3 0 1 1 11,4.8 A3,3 0 1 1 5,4.8 Z M2.5,14.5 A5.5,5 0 0 1 13.5,14.5'
        adduser   = 'M3.8,5 A2.7,2.7 0 1 1 9.2,5 A2.7,2.7 0 1 1 3.8,5 Z M1.5,14 A5,4.6 0 0 1 11.5,14 M13,4.5 V9.5 M10.5,7 H15.5'
        key       = 'M2,10.5 A3,3 0 1 1 8,10.5 A3,3 0 1 1 2,10.5 Z M7.2,8.3 L13.5,2 M11,4.5 L12.8,6.3 M12.6,2.9 L14.3,4.6'
        remove    = 'M2.5,4 H13.5 M6,4 V2 H10 V4 M3.8,4 L4.6,14 H11.4 L12.2,4 M6.6,6.5 V11.5 M9.4,6.5 V11.5'
        checkall  = 'M2,2 H14 V14 H2 Z M4.8,8.2 L7,10.4 L11.2,5.8'
        checknone = 'M2,2 H14 V14 H2 Z'
        network   = 'M5.5,1.5 H10.5 V5.5 H5.5 Z M8,5.5 V8.5 M3,8.5 H13 M3,8.5 V11 M13,8.5 V11 M1,11 H5 V14.5 H1 Z M11,11 H15 V14.5 H11 Z'
        picture   = 'M1.5,2.5 H14.5 V13.5 H1.5 Z M1.5,11 L5.5,7 L9,10.5 L11,8.5 L14.5,12 M10.2,5.5 A1.3,1.3 0 1 1 12.8,5.5 A1.3,1.3 0 1 1 10.2,5.5 Z'
        taskbar   = 'M1.5,2.5 H14.5 V13.5 H1.5 Z M1.5,10.5 H14.5 M4,12 H5.5 M7.2,12 H8.7'
        driver    = 'M4,4 H12 V12 H4 Z M6.5,6.5 H9.5 V9.5 H6.5 Z M6,1.5 V4 M10,1.5 V4 M6,12 V14.5 M10,12 V14.5 M1.5,6 H4 M1.5,10 H4 M12,6 H14.5 M12,10 H14.5'
        edit      = 'M10.5,2.5 L13.5,5.5 L5.5,13.5 L2,14 L2.5,10.5 Z M9,4 L12,7'
        colours   = 'M8,1.5 A6.5,6.5 0 1 0 8,14.5 C9.6,14.5 9.6,12.6 8.6,11.6 C7.6,10.6 8.4,9 10,9 H12.4 C14,9 14.5,8 14.5,7 A6.5,5.5 0 0 0 8,1.5 Z M4.6,8 V8.2 M5.6,4.8 V5 M9.4,4.2 V4.4'
        rows      = 'M5.5,4 H14 M5.5,8 H14 M5.5,12 H14 M2,3.9 V4.1 M2,7.9 V8.1 M2,11.9 V12.1'
        search    = 'M2,6.8 A4.8,4.8 0 1 1 11.6,6.8 A4.8,4.8 0 1 1 2,6.8 Z M10.3,10.3 L14.5,14.5'
        space     = 'M2,3.5 A6,2 0 1 1 14,3.5 A6,2 0 1 1 2,3.5 Z M2,3.5 V12.5 A6,2 0 0 0 14,12.5 V3.5 M2,8 A6,2 0 0 0 14,8'
        cloud     = 'M4.5,13 A3.2,3.2 0 0 1 4.2,6.6 A4.2,4.2 0 0 1 12.2,6.2 A3.4,3.4 0 0 1 12,13 Z'
        book      = 'M8,4 C6,2.5 3.5,2.5 1.5,3 V13.5 C3.5,13 6,13 8,14.5 C10,13 12.5,13 14.5,13.5 V3 C12.5,2.5 10,2.5 8,4 Z M8,4 V14.5'
        stage     = 'M1.5,8 A6.5,6.5 0 1 1 14.5,8 A6.5,6.5 0 1 1 1.5,8 Z'
        copy      = 'M5.5,5.5 H14 V14.5 H5.5 Z M10.5,5.5 V1.5 H2 V10.5 H5.5'
        movein    = 'M1.5,3 H6 L7.5,5 H14.5 V13.5 H1.5 Z M5,9.2 H11 M8.6,6.8 L11,9.2 L8.6,11.6'
    }
    foreach ($k in $glyphs.Keys) { [W11ppiUi.Icons]::AddGlyph($k, $glyphs[$k]) }
    # text -> icon, first match wins; buttons and headings of every W11PPI window. tests\check.ps1 renders the windows and fails
    # on a button or heading that matches nothing, so a new one needs a line here (or w:Icons.Name / w:Icons.Fallback).
    $iconRules = @(
        # buttons
        @('^Back$', 'back'), @('^Next$', 'next'), @('^(Start deploy|Build|Build again|Building)', 'build'), @('^Install$', 'package'),
        @('^(Close|None of them)$', 'close'), @('^(Apply|Use this one)$', 'check'), @('^Refresh$', 'refresh'), @('^Get Rufus', 'download'),
        @('^Open Rufus', 'usb'), @('^(Locate|Detect)', 'search'), @('^Search online', 'search'), @('^Search the web', 'web'),
        @('^Pick or download', 'download'), @('^(Browse( |\.|$)|Open a hand-off|Open a list)', 'folder'), @('^Look again', 'refresh'), @('^Choose', 'picture'), @('^Export', 'save'),
        @('^Save ', 'save'), @('^Add user', 'adduser'), @('^Remove$', 'remove'), @('^Select all', 'checkall'), @('^Select none', 'checknone'),
        @('^Switch to (dark|light)', 'theme'), @('^Test the network', 'network'), @('^Change$', 'edit'), @("^Use the theme's", 'refresh'),
        @('^Copy$', 'copy'), @('^Programs only$', 'package'), @('^Look closer', 'search'), @('^Move in$', 'movein'),
        # headings: Read this PC's size page and the runner (a user's heading names its icon by hand: w:Icons.Name "user")
        @("^This PC's own folders", 'pc'), @('^Install by hand', 'tools'),
        # headings: wizard
        @('^Profile$', 'kit'), @('^Users$', 'user'), @('^Passwords$', 'key'), @('^This computer', 'pc'), @('^Patch window', 'clock'),
        @('^Remote Desktop', 'remote'), @('^Tweaks', 'tools'), @('^Settings$', 'tools'), @('^Desktop$', 'picture'), @('^Software$', 'package'),
        @('^Drivers$', 'driver'), @('^Appearance', 'picture'), @('^Taskbar', 'taskbar'), @('^Start menu', 'folder'), @('^Fixed wallpaper', 'picture'),
        @('^Wallpaper rotator', 'refresh'), @('^Drivers collected', 'driver'), @('^W11DI', 'driver'), @('^Snappy', 'driver'), @('^Export a script', 'code'),
        @('^When it is done', 'info'), @('^Log$', 'log'),
        # headings: the Tweaks groups (Deploy\Hardening\*.json titles)
        @('^Security', 'lock'), @('^Crash resistance', 'shield'), @('^Crash evidence', 'log'), @('^Windows features', 'windows'), @('^No surprise restarts', 'refresh'), @('^No prompts', 'lock'), @('^Windows Update', 'windows'),
        @('^Clock stays', 'clock'), @('^Disk space', 'space'), @('^Notice problems', 'info'), @('^Telemetry', 'bad'), @('^Comfort', 'switch'),
        # headings: Software cards (genres, packs, the App Transfer card)
        @('^Browsers', 'web'), @('^Developer tools|^Development', 'code'), @('^Files', 'folder'), @('^Audio|^Media', 'disc'), @('^Network', 'network'),
        @('^System', 'pc'), @('^Reading', 'book'), @('^Images', 'picture'), @('^Cloud', 'cloud'), @('^From ', 'remote'),
        # headings: stick builder
        @('^Pick the stick', 'usb'), @('^Or a folder', 'folder'), @('^What will happen', 'log'), @('^What goes on it', 'package'),
        @('^Collected drivers', 'driver'), @('^After the install', 'ok'), @('^Room', 'space'), @('^Language', 'keyboard'),
        # headings: info panel settings
        @('^Look$', 'picture'), @('^Colours$', 'colours'), @('^Rows to show', 'rows')
    )
    foreach ($r in $iconRules) { [W11ppiUi.Icons]::AddRule($r[0], $r[1]) }
}

function Read-Xaml {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path)
    $text = $text.Replace('assembly=W11ppiUi"', ('assembly={0}"' -f [W11ppiUi.Icons].Assembly.GetName().Name))   # the icon helper above
    $xml = New-Object System.Xml.XmlDocument
    $xml.LoadXml($text)
    return [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
}

function Register-Controls {
    # Finds named controls on a loaded page and stores them in $Ctl.
    param($Root, [string[]]$Names)
    foreach ($n in $Names) {
        $c = $Root.FindName($n)
        if (-not $c) { throw "control '$n' was not found in the page" }
        $script:Ctl[$n] = $c
    }
}

function Show-Msg {
    param([string]$Text)
    if ($SelfTest) { Write-Host "MSG: $Text"; return }
    [void][System.Windows.MessageBox]::Show($Text, 'W11PPI')
}

function Set-Items {
    param($Combo, [string[]]$Items, [int]$Index = 0)
    $Combo.Items.Clear()
    foreach ($i in $Items) { [void]$Combo.Items.Add($i) }
    $Combo.SelectedIndex = $Index
}

function Set-LinkedText {
    # Fills a TextBlock with Text; every http(s) address in it becomes a link that opens in the default browser.
    param($Block, [string]$Text)
    $Block.Inlines.Clear()
    $at = 0
    foreach ($m in [regex]::Matches($Text, 'https?://[^\s()]*[^\s().,;:]')) {
        if ($m.Index -gt $at) { $Block.Inlines.Add((New-Object System.Windows.Documents.Run($Text.Substring($at, $m.Index - $at)))) }
        $link = New-Object System.Windows.Documents.Hyperlink((New-Object System.Windows.Documents.Run($m.Value)))
        $link.NavigateUri = [Uri]$m.Value
        $link.Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
        $Block.Inlines.Add($link)
        $at = $m.Index + $m.Length
    }
    if ($at -lt $Text.Length) { $Block.Inlines.Add((New-Object System.Windows.Documents.Run($Text.Substring($at)))) }
}

function Set-Check { param($Box, [bool]$Value) $Box.IsChecked = $Value }
function Test-Ticked { param($Box) return [bool]$Box.IsChecked }

function New-Thickness {
    param([double]$Left = 0, [double]$Top = 0, [double]$Right = 0, [double]$Bottom = 0)
    return (New-Object System.Windows.Thickness($Left, $Top, $Right, $Bottom))
}

function Add-ToGrid {
    param($Grid, $Child, [int]$Row, [int]$Column)
    [System.Windows.Controls.Grid]::SetRow($Child, $Row)
    [System.Windows.Controls.Grid]::SetColumn($Child, $Column)
    [void]$Grid.Children.Add($Child)
}

function Select-FilePath {
    param([string]$Filter, [string]$StartIn = '')
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Filter = $Filter
    if ($StartIn -and (Test-Path $StartIn)) { $d.InitialDirectory = $StartIn }
    if ($d.ShowDialog()) { return $d.FileName }
    return $null
}

function Select-FolderPath {
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $d.SelectedPath }
    return $null
}

function Get-MissingIcons {
    # buttons with text and H headings under $Root that found no icon (every one has one); tests\check.ps1 fails on any
    param($Root)
    $miss = New-Object System.Collections.ArrayList
    $walk = {
        param($o)
        if ($o -is [System.Windows.DependencyObject]) {
            if (($o -is [System.Windows.Controls.Button] -and [W11ppiUi.Icons]::GetAuto($o)) -or ($o -is [System.Windows.Controls.TextBlock] -and [W11ppiUi.Icons]::GetHeading($o))) {
                $t = [W11ppiUi.Icons]::TextOf($o)
                if ($t -and $t.Trim() -and $null -eq [W11ppiUi.Icons]::GetGlyph($o) -and [W11ppiUi.Icons]::GetName($o) -ne 'none') { [void]$miss.Add($t.Trim()) }
            }
            foreach ($c in [System.Windows.LogicalTreeHelper]::GetChildren($o)) { & $walk $c }
        }
    }
    & $walk $Root
    return @($miss | Select-Object -Unique)
}

function Save-PageSnapshots {
    # Renders every page of a step window to a PNG without showing it (to check the layout from a script).
    # $GoToPage is called with the page number (0-based) and must show that page.
    param($Window, [string]$Dir, [string[]]$Names, [scriptblock]$GoToPage, [int]$Width = 1120, [int]$Height = 760)
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $root = $Window.Content
    $root.Background = $Window.FindResource('BgBrush')
    for ($k = 0; $k -lt $Names.Count; $k++) {
        & $GoToPage $k
        $root.Measure((New-Object System.Windows.Size($Width, $Height)))
        $root.Arrange((New-Object System.Windows.Rect(0, 0, $Width, $Height)))
        $root.UpdateLayout()
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($Width, $Height, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        [void]$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $file = Join-Path $Dir ('{0}-{1}.png' -f ($k + 1), $Names[$k])
        $fs = [System.IO.File]::Create($file)
        $enc.Save($fs)
        $fs.Close()
        Write-Host "saved $file"
        foreach ($m in (Get-MissingIcons $root)) { Write-Host "NOICON: $m" }   # tests\check.ps1 looks for these lines
    }
}

function Get-SummaryLine {
    param([string]$Text, $Box)
    return ('  [{0}] {1}' -f $(if (Test-Ticked $Box) { 'x' } else { ' ' }), $Text)
}
