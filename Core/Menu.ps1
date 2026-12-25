$script:menuColors = @{}
$palette = @{
    Canvas='#101114'; Surface='#1C1D22'; Rail='#141519'; RailActive='#303238'
    RailText='#EDF5FC'; RailMuted='#A6B8CB'; Text='#F4F4F6'; Muted='#A1A3AD'
    Border='#363840'; Input='#15161A'; Accent='#6ADFC5'; AccentSoft='#203F3D'
    AccentInk='#102824'; AccentHover='#95EAD7'; AccentPressed='#55C6AE'
    Hover='#292B32'; Warning='#FFD29D'; WarningSoft='#472F24'; Console='#121317'
}
foreach ($color in $palette.GetEnumerator()) {
    $script:menuColors[$color.Key] = [Drawing.ColorTranslator]::FromHtml($color.Value)
}

function Set-PPDarkCaption {
    param($Window)
    try {
        if (-not ('PearlPilot.WindowChrome' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace PearlPilot {
    public static class WindowChrome {
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

        public static void SetColors(IntPtr window, int background, int foreground) {
            const int CaptionColor = 35;
            const int TextColor = 36;
            DwmSetWindowAttribute(window, CaptionColor, ref background, sizeof(int));
            DwmSetWindowAttribute(window, TextColor, ref foreground, sizeof(int));
        }
    }
}
'@
        }
        [PearlPilot.WindowChrome]::SetColors($Window.Handle,
            [Drawing.ColorTranslator]::ToWin32($script:menuColors.Rail),
            [Drawing.ColorTranslator]::ToWin32($script:menuColors.Text))
    } catch {
        # The standard Windows caption is available if custom caption colors fail.
    }
}

function New-PPMenuLabel {
    param([string]$Text, [float]$Size=10, [string]$Tone='Text', [switch]$Bold, [switch]$Tight)
    if ($Tight) { Initialize-PPHeadingLabel }
    $label = if ($Tight) { New-Object PearlPilot.HeadingLabel } else { New-Object Windows.Forms.Label }
    $label.Text = $Text
    $label.UseMnemonic = $false
    $label.ForeColor = $script:menuColors[$Tone]
    $family = if ($Bold) { 'Segoe UI Semibold' } else { 'Segoe UI' }
    $label.Font = New-Object Drawing.Font($family,$Size)
    $label.Margin = New-Object Windows.Forms.Padding(0)
    $label
}

function New-PPMenuButton {
    param([string]$Text, [switch]$Primary)
    $colors = $script:menuColors
    $button = New-Object Windows.Forms.Button
    $button.Text = $Text
    $button.FlatStyle = 'Flat'
    $button.UseVisualStyleBackColor = $false
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Font = New-Object Drawing.Font('Segoe UI Semibold',9)
    $button.BackColor = if ($Primary) { $colors.Accent } else { $colors.Surface }
    $button.ForeColor = if ($Primary) { $colors.AccentInk } else { $colors.Text }
    $button.FlatAppearance.BorderColor = if ($Primary) { $colors.Accent } else { $colors.Border }
    $button.FlatAppearance.MouseOverBackColor = if ($Primary) { $colors.AccentHover } else { $colors.Hover }
    $button.FlatAppearance.MouseDownBackColor = if ($Primary) { $colors.AccentPressed } else { $colors.RailActive }
    $button.Height = 35
    Set-PPRoundedControl $button 9
    $button
}

function New-PPMenuGrid {
    param([int]$Columns, [int[]]$Rows)
    $grid = New-Object Windows.Forms.TableLayoutPanel
    $grid.Dock = 'Fill'
    $grid.Margin = New-Object Windows.Forms.Padding(0)
    $grid.ColumnCount = $Columns
    $grid.RowCount = $Rows.Count
    $grid.GrowStyle = 'FixedSize'
    for ($column = 0; $column -lt $Columns; $column++) {
        [void]$grid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', (100 / $Columns))))
    }
    foreach ($height in $Rows) {
        if ($height -gt 0) { [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute',$height))) }
        else { [void]$grid.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent',100))) }
    }
    $grid
}

function New-PPMenuHeading {
    param([string]$Kicker, [string]$Title, [string]$Description)
    $heading = New-PPMenuGrid 1 @(0,0,0)
    $heading.AutoSize = $true
    $heading.AutoSizeMode = 'GrowAndShrink'
    $heading.Margin = New-Object Windows.Forms.Padding(0,0,0,12)
    $heading.Controls.Add((New-PPMenuLabel $Kicker 8 'Accent' -Bold),0,0)
    $heading.Controls.Add((New-PPMenuLabel $Title 23 'Text' -Bold -Tight),0,1)
    $heading.Controls.Add((New-PPMenuLabel $Description 10 'Muted'),0,2)
    foreach ($row in $heading.RowStyles) { $row.SizeType = 'AutoSize' }
    foreach ($label in $heading.Controls) {
        $label.AutoSize = $true
        $label.Dock = 'Top'
        $label.Margin = New-Object Windows.Forms.Padding(0,0,0,3)
    }
    if (-not $Kicker) { $heading.GetControlFromPosition(0,0).Visible=$false; $heading.RowStyles[0].SizeType='Absolute'; $heading.RowStyles[0].Height=0 }
    $heading
}

function New-PPMenuMetric {
    param([string]$Title, [string]$InitialHint)
    $card = New-PPMenuGrid 1 @(20,37,24)
    $card.Padding = New-Object Windows.Forms.Padding(14,11,14,8)
    $card.BackColor = $script:menuColors.Surface
    Set-PPRoundedControl $card 14
    $card.Margin = New-Object Windows.Forms.Padding(0,0,10,10)
    $caption = New-PPMenuLabel $Title 9 'Muted' -Bold
    $value = New-PPMenuLabel '—' 21 'Text' -Bold
    $value.AutoEllipsis = $true
    $hint = New-PPMenuLabel $InitialHint 9 'Muted'
    $hint.AutoEllipsis = $true
    # Draw changing telemetry in one paint pass to avoid a blank frame.
    $doubleBuffered = [Windows.Forms.Control].GetProperty('DoubleBuffered',[Reflection.BindingFlags]'Instance,NonPublic')
    foreach ($control in @($card,$value,$hint)) { $doubleBuffered.SetValue($control,$true,$null) }
    $card.Controls.Add($caption,0,0)
    $card.Controls.Add($value,0,1)
    $card.Controls.Add($hint,0,2)
    foreach ($label in $card.Controls) { $label.Dock = 'Fill' }
    [pscustomobject]@{ Card=$card; Value=$value; Hint=$hint }
}

function New-PPMenuTextBox {
    param([switch]$Console)
    # TextBox reserves a vertical scrollbar even when all text fits. RichTextBox
    # uses content-aware scrollbars and recalculates wrapping when docked/resized.
    $text = if ($Console) { New-Object Windows.Forms.TextBox } else { New-Object Windows.Forms.RichTextBox }
    if (-not $Console) {
        $text.DetectUrls = $false
        $text.RichTextShortcutsEnabled = $false
    }
    $text.Multiline = $true
    $text.ReadOnly = $true
    $text.Dock = 'Fill'
    $text.BorderStyle = 'None'
    $text.ScrollBars = if ($Console) { 'Both' } else { 'Vertical' }
    $text.WordWrap = -not $Console
    $text.BackColor = if ($Console) { $script:menuColors.Console } else { $script:menuColors.Surface }
    $text.ForeColor = if ($Console) { $script:menuColors.RailText } else { $script:menuColors.Text }
    $font = if ($Console) { 'Consolas' } else { 'Segoe UI' }
    $text.Font = New-Object Drawing.Font($font,10)
    $text
}

function New-PPMenuDetails {
    param([string]$Title)
    $card = New-PPMenuGrid 1 @(28,0)
    $card.Padding = New-Object Windows.Forms.Padding(15,12,15,12)
    $card.BackColor = $script:menuColors.Surface
    $heading = New-PPMenuLabel $Title 12 'Text' -Bold
    $heading.Dock = 'Fill'
    $text = New-PPMenuTextBox
    $text.Margin = New-Object Windows.Forms.Padding(0)
    $card.Controls.Add($heading,0,0)
    $card.Controls.Add($text,0,1)
    [pscustomobject]@{ Card=$card; Text=$text }
}

function Set-PPMenuText {
    param($Control, [string]$Text)
    # RichTextBox returns LF even when assigned CRLF. Normalize before comparing
    # so unchanged telemetry does not reset the user's selection or scroll position.
    if ($Control -is [Windows.Forms.RichTextBox]) { $Text = $Text.Replace("`r`n","`n") }
    if ($Control.Text -cne $Text) { $Control.Text = $Text }
}

function Format-PPDuration {
    param($Seconds)
    if ($null -eq $Seconds) { return '—' }
    $whole = [Math]::Floor([double]$Seconds)
    '{0:00}:{1:00}:{2:00}' -f [Math]::Floor($whole / 3600), [Math]::Floor(($whole % 3600) / 60), ($whole % 60)
}

function Set-PPActivitySection {
    param($Activity, [ValidateSet('Preferences','Performance','Logs','Tools')][string]$Section)
    $Activity.Section=$Section
    foreach ($name in $Activity.Panels.Keys) {
        $selected=$name -eq $Section
        $Activity.Panels[$name].Visible=$selected
        $Activity.Buttons[$name].BackColor=$script:menuColors[$(if ($selected) { 'RailActive' } else { 'Surface' })]
        $Activity.Buttons[$name].ForeColor=$script:menuColors[$(if ($selected) { 'Text' } else { 'Muted' })]
    }
}

function Add-PPActivityPage {
    param($Page, [string]$PanelId, $Form)
    $grid=New-PPMenuGrid 1 @(50,0)
    $Page.Controls.Add($grid)
    $sectionNames=if ($Form) { @('Preferences','Performance','Logs','Tools') } else { @('Logs','Tools') }
    $segments=New-PPMenuGrid $sectionNames.Count @(36)
    $segments.Margin=New-Object Windows.Forms.Padding(0,0,0,14)
    $grid.Controls.Add($segments,0,0)
    $hostPanel=New-Object Windows.Forms.Panel
    $hostPanel.Dock='Fill'; $hostPanel.Margin=New-Object Windows.Forms.Padding(0)
    $grid.Controls.Add($hostPanel,0,1)
    $activity=[pscustomobject]@{ Section=''; Panels=@{}; Buttons=@{}; History=$null; Backend=$null; Performance=$null }
    foreach ($name in $sectionNames) {
        $panel=New-Object Windows.Forms.Panel
        $panel.Dock='Fill'; $panel.Visible=$false
        $hostPanel.Controls.Add($panel); $activity.Panels[$name]=$panel
        $button=New-PPMenuButton $name
        $button.Dock='Fill'; $button.FlatAppearance.BorderSize=0
        $button.Margin=New-Object Windows.Forms.Padding(2,0,2,0)
        $button.Add_Click({ Set-PPActivitySection $activity $name }.GetNewClosure())
        $segments.Controls.Add($button); $activity.Buttons[$name]=$button
    }
    if ($Form) { Add-PPSettingsPage $Form $activity.Panels.Preferences }
    if ($Form) { $activity.Performance=Add-PPPerformancePage $activity.Panels.Performance }
    Add-PPLogsPage $activity.Panels.Logs
    $activity.Backend=Add-PPBackendPage $activity.Panels.Tools $PanelId
    Set-PPActivitySection $activity 'Logs'
    $activity
}

function Get-PPMenuPolicyPause {
    param($Window)
    if (-not $Window) { return '' }
    if ($Window.SelectedPage -eq 'Settings') { return 'Settings open' }
    if ($Window.SelectedPage -eq 'History') {
        if ($Window.Activity.Section -eq 'Preferences') { return 'Settings open' }
        if ($Window.Activity.Section -eq 'Tools') { return 'Backend panel open' }
    }
    ''
}

function Set-PPMenuPage {
    param($Window, [string]$Name)
    if ($Name -in @('Backend','Logs','Settings') -and $Window.Activity) {
        Set-PPActivitySection $Window.Activity $(if ($Name -eq 'Backend') { 'Tools' } elseif ($Name -eq 'Settings') { 'Preferences' } else { 'Logs' })
        $Name='History'
    }
    if ($Window.SelectedPage -eq $Name) { return }
    $Window.SelectedPage = $Name
    Set-PPMenuText $Window.Title $(if ($Name -eq 'Statistics') { 'Mining Overview' } elseif ($Name -eq 'History') { 'Settings & Activity' } else { 'Settings' })
    if ($Window.Navigation.ContainsKey('Statistics') -and $Window.Navigation.ContainsKey('History')) {
        $Window.Navigation.Statistics.Visible=$Name -ne 'Statistics'
        $Window.Toolbar.ColumnStyles[1].Width=if ($Name -eq 'Statistics') { 0 } else { 108 }
        $Window.Navigation.History.Visible=$Name -ne 'History'
        $Window.Toolbar.ColumnStyles[2].Width=if ($Name -eq 'History') { 0 } else { 170 }
    }
    foreach ($key in $Window.Pages.Keys) {
        $selected = $key -eq $Name
        $Window.Pages[$key].Visible = $selected
        $Window.Navigation[$key].BackColor = if ($selected) { $script:menuColors.RailActive } else { $script:menuColors.Rail }
        $Window.Navigation[$key].ForeColor = if ($selected) { $script:menuColors.RailText } else { $script:menuColors.RailMuted }
    }
}

function Show-PPMenu {
    param([string]$InitialTab='Statistics', [switch]$Setup, [switch]$Offscreen)
    if ($script:menuWindow) {
        Set-PPMenuPage $script:menuWindow $InitialTab
        if ($script:menuWindow.Form.WindowState -eq 'Minimized') { $script:menuWindow.Form.WindowState = 'Normal' }
        $script:menuWindow.Form.Activate()
        return
    }

    $form = New-Object Windows.Forms.Form
    $form.Text = 'PearlPilot'
    $form.StartPosition = 'CenterScreen'
    if ($Offscreen) { $form.StartPosition='Manual'; $form.Location=New-Object Drawing.Point(-20000,-20000); $form.ShowInTaskbar=$false }
    $form.Font = New-Object Drawing.Font('Segoe UI',10)
    $form.BackColor = $script:menuColors.Canvas
    $form.ForeColor = $script:menuColors.Text
    $form.AutoScaleDimensions = New-Object Drawing.SizeF(96,96)
    $form.AutoScaleMode = 'Dpi'
    $windowHeight=if ($Setup) {800} else {580}
    $minimumHeight=if ($Setup) {700} else {600}
    $form.ClientSize = New-Object Drawing.Size(1180,$windowHeight)
    $form.MinimumSize = New-Object Drawing.Size(940,$minimumHeight)
    $form.Add_HandleCreated({ Set-PPDarkCaption $this })
    $form.Add_Shown({ $this.Activate() })
    $form.SuspendLayout()

    $layout=New-PPMenuGrid 1 @(60,0)
    $layout.Padding=New-Object Windows.Forms.Padding(28,14,28,20)
    $form.Controls.Add($layout)
    $toolbar=New-PPMenuGrid 3 @(40)
    $toolbar.ColumnStyles[1].SizeType='Absolute'; $toolbar.ColumnStyles[1].Width=108
    $toolbar.ColumnStyles[2].SizeType='Absolute'; $toolbar.ColumnStyles[2].Width=170
    $layout.Controls.Add($toolbar,0,0)
    $form.Icon=New-Object Drawing.Icon($iconPath)
    $windowTitle=New-PPMenuLabel 'Mining Overview' 23 'Text' -Bold -Tight
    $windowTitle.Dock='Fill'; $windowTitle.Margin=New-Object Windows.Forms.Padding(0)
    $toolbar.Controls.Add($windowTitle,0,0)
    $windowIcon=$form.Icon
    $form.Add_Disposed({ $windowIcon.Dispose() }.GetNewClosure())
    $pageHost=New-Object Windows.Forms.Panel
    $pageHost.Dock='Fill'; $pageHost.Margin=New-Object Windows.Forms.Padding(0)
    $layout.Controls.Add($pageHost,0,1)
    $window = [pscustomobject]@{
        Form=$form; Pages=@{}; Navigation=@{}; SelectedPage=''; PanelId=[guid]::NewGuid().ToString('N')
        Statistics=$null; Backend=$null; History=$null; Activity=$null; Title=$windowTitle; Toolbar=$toolbar
    }
    $selectPage = ${function:Set-PPMenuPage}
    $pageNames = if ($Setup) { 'Settings' } else { 'Statistics','History' }
    $row = 1
    foreach ($name in $pageNames) {
        $page = New-Object Windows.Forms.Panel
        $page.Dock = 'Fill'
        $page.Padding = New-Object Windows.Forms.Padding(0)
        $page.Visible = $false
        $pageHost.Controls.Add($page)
        $window.Pages[$name] = $page
        $caption = if ($name -eq 'Statistics') { 'Overview' } elseif ($name -eq 'History') { 'Settings && Activity' } else { $name }
        $button = New-PPMenuButton $caption
        $button.Dock = 'Fill'
        $button.FlatAppearance.BorderSize = 0
        $button.FlatAppearance.MouseOverBackColor = $script:menuColors.RailActive
        $button.TextAlign = 'MiddleCenter'
        $button.Padding = New-Object Windows.Forms.Padding(0)
        $button.Margin = New-Object Windows.Forms.Padding(6,2,0,2)
        $button.Add_Click({ & $selectPage $window $name }.GetNewClosure())
        $toolbar.Controls.Add($button,$row++,0)
        $window.Navigation[$name] = $button
    }
    if ($Setup) { Add-PPSettingsPage $form $window.Pages['Settings'] -Setup }
    if (-not $Setup) {
        $window.Statistics = Add-PPStatisticsPage $window.Pages['Statistics']
        $toolbar.Controls.Remove($windowTitle); $windowTitle.Dispose()
        $window.Title=$window.Statistics.Title
        $window.Statistics.Heading.Controls.Remove($window.Title)
        $window.Title.AutoSize=$false; $window.Title.Dock='Fill'; $window.Title.Margin=New-Object Windows.Forms.Padding(0)
        $toolbar.Controls.Add($window.Title,0,0)
        $window.Activity=Add-PPActivityPage $window.Pages['History'] $window.PanelId -Form $form
        $window.Backend=$window.Activity.Backend
        $window.History=$window.Statistics.TemperaturePlot
    }
    Set-PPMenuPage $window $(if ($Setup) { 'Settings' } else { $InitialTab })
    $form.ResumeLayout($true)

    if ($Setup) {
        try { [void]$form.ShowDialog(); return [bool]$form.Tag }
        finally { $form.Dispose() }
    }
    $script:menuWindow = $window
    try { $form.Show() }
    catch { $form.Dispose(); $script:menuWindow = $null; throw }
}

. (Join-Path $PSScriptRoot 'TrayMenu.ps1')
. (Join-Path $PSScriptRoot 'Overview.ps1')
. (Join-Path $PSScriptRoot 'SettingsPage.ps1')
. (Join-Path $PSScriptRoot 'MaintenancePage.ps1')
. (Join-Path $PSScriptRoot 'LogsPage.ps1')
. (Join-Path $PSScriptRoot 'PerformancePage.ps1')

. (Join-Path $PSScriptRoot 'Dashboard.ps1')
. (Join-Path $PSScriptRoot 'TuningChart.ps1')
