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

function New-PPTrayPopup {
    param($Icon)
    $colors = $script:menuColors
    $menu = New-Object Windows.Forms.ContextMenuStrip
    $menu.ShowImageMargin = $false
    $menu.ShowCheckMargin = $false
    $menu.BackColor = $colors.Surface
    $menu.Padding = New-Object Windows.Forms.Padding(0,0,0,4)

    $renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer
    $renderer.RoundedEdges = $false
    $renderer.Add_RenderMenuItemBackground({
        param($sender,$eventArgs)
        $color = if ($eventArgs.Item.Selected) { $colors.AccentSoft } else { $colors.Surface }
        $brush = New-Object Drawing.SolidBrush($color)
        try {
            $eventArgs.Graphics.FillRectangle($brush,0,0,$eventArgs.Item.Width,$eventArgs.Item.Height)
        } finally { $brush.Dispose() }
    }.GetNewClosure())
    $menu.Renderer = $renderer

    $header = New-Object Windows.Forms.Panel
    $header.Size = New-Object Drawing.Size(268,205)
    $header.BackColor = $colors.Rail
    $mark = New-Object Windows.Forms.PictureBox
    $mark.Image = $Icon.ToBitmap()
    $mark.SizeMode = 'Zoom'
    $mark.SetBounds(5,11,29,29)
    $header.Controls.Add($mark)
    $menu.Add_Disposed({ $mark.Image.Dispose() }.GetNewClosure())
    $brand = New-PPMenuLabel 'PearlPilot' 12 'RailText' -Bold
    $brand.SetBounds(44,13,214,24)
    $header.Controls.Add($brand)
    $status = New-PPMenuLabel 'Starting' 10 'RailText' -Bold
    $status.SetBounds(6,45,248,20)
    $status.AutoEllipsis = $true
    $header.Controls.Add($status)
    $detail = New-PPMenuLabel '' 9 'RailMuted'
    $detail.SetBounds(6,66,248,18)
    $detail.AutoEllipsis = $true
    $header.Controls.Add($detail)
    $metrics = @{}
    $index = 0
    foreach ($entry in @(@('Hashrate','HASHRATE'),@('Temperature','GPU TEMPERATURE'),@('Power','SELECTED GPU POWER'),@('Efficiency','EFFICIENCY'))) {
        $left = 8 + ($index % 2) * 130
        $top = 99 + [int][Math]::Floor($index / 2) * 51
        $caption = New-PPMenuLabel $entry[1] 8 'RailMuted' -Bold
        $caption.SetBounds($left,$top,124,18)
        $header.Controls.Add($caption)
        $value = New-PPMenuLabel '—' 12 'RailText' -Bold
        $value.SetBounds($left,($top + 18),124,27)
        $value.AutoEllipsis=$true
        $header.Controls.Add($value)
        $metrics[$entry[0]]=$value
        $index++
    }
    $hostItem = New-Object Windows.Forms.ToolStripControlHost($header)
    $hostItem.AutoSize = $false
    $hostItem.Size = $header.Size
    $hostItem.Margin = New-Object Windows.Forms.Padding(0,0,0,4)
    [void]$menu.Items.Add($hostItem)
    $renderer.Add_RenderToolStripBackground({
        param($sender,$eventArgs)
        $background = New-Object Drawing.SolidBrush($colors.Surface)
        $brush = New-Object Drawing.SolidBrush($colors.Rail)
        try {
            $eventArgs.Graphics.FillRectangle($background,$eventArgs.AffectedBounds)
            $eventArgs.Graphics.FillRectangle($brush,1,1,$eventArgs.ToolStrip.Width-2,$header.Height+1)
        } finally { $background.Dispose(); $brush.Dispose() }
    }.GetNewClosure())
    $renderer.Add_RenderToolStripBorder({
        param($sender,$eventArgs)
        $pen = New-Object Drawing.Pen($colors.Border)
        try { $eventArgs.Graphics.DrawRectangle($pen,0,0,$eventArgs.ToolStrip.Width-1,$eventArgs.ToolStrip.Height-1) }
        finally { $pen.Dispose() }
    }.GetNewClosure())
    $renderer.Add_RenderSeparator({
        param($sender,$eventArgs)
        $pen = New-Object Drawing.Pen($colors.Border)
        $line = [int]($eventArgs.Item.Height / 2)
        try { $eventArgs.Graphics.DrawLine($pen,12,$line,$eventArgs.Item.Width-12,$line) }
        finally { $pen.Dispose() }
    }.GetNewClosure())
    [pscustomobject]@{ Menu=$menu; Status=$status; Detail=$detail; Metrics=$metrics }
}

function Update-PPTrayDashboard {
    param($Tray, $Snapshot, $Gpu, $ThermalState, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $minerFresh = (Get-PPTelemetryFreshness $Snapshot $NowUtc).Fresh
    $gpuFresh = (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh -and (Get-PPOption $Gpu 'Available' $false)
    $rate = if ($minerFresh -and (Get-PPOption $Snapshot 'State') -eq 'MINING') { Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate' } else { $null }
    $temperature = if ($gpuFresh) { Get-PPOption $Gpu 'TemperatureC' } else { $null }
    $power = Get-PPGpuPower $Gpu $NowUtc
    $efficiency = Get-PPPowerEfficiency $Snapshot $Gpu $NowUtc
    Set-PPMenuText $Tray.Metrics.Hashrate $(if ($null -ne $rate) { '{0:N1} TH/s' -f ($rate / 1e12) } else { '—' })
    Set-PPMenuText $Tray.Metrics.Temperature $(if ($null -ne $temperature) { '{0:N0} °C' -f $temperature } else { '—' })
    Set-PPMenuText $Tray.Metrics.Power $(if ($null -ne $power) { '{0:N0} W' -f $power } else { '—' })
    Set-PPMenuText $Tray.Metrics.Efficiency $(if ($efficiency) { '{0:N2} TH/s/W' -f ($efficiency.HashesPerWatt / 1e12) } else { '—' })
    $Tray.Metrics.Hashrate.ForeColor=$script:menuColors[$(if ($null -ne $rate) { 'Accent' } else { 'RailMuted' })]
    $Tray.Metrics.Temperature.ForeColor=$script:menuColors[$(if ($gpuFresh -and (Get-PPOption $ThermalState 'Warning') -in @('Cooling','NearLimit')) { 'Warning' } elseif ($gpuFresh) { 'RailText' } else { 'RailMuted' })]
}

function Add-PPTrayAction {
    param($Menu, [string]$Text, [switch]$Primary)
    $item = New-Object Windows.Forms.ToolStripMenuItem($Text)
    $item.AutoSize = $false
    $item.Size = New-Object Drawing.Size(268,32)
    $item.Padding = New-Object Windows.Forms.Padding(13,0,8,0)
    $family = if ($Primary) { 'Segoe UI Semibold' } else { 'Segoe UI' }
    $item.Font = New-Object Drawing.Font($family,10)
    $item.ForeColor = if ($Primary) { $script:menuColors.Accent } else { $script:menuColors.Text }
    [void]$Menu.Items.Add($item)
    $item
}

function Get-PPTrayStatus {
    param($Snapshot, [string]$Policy, $Temperature, [bool]$WorkerExited)
    $state = Get-PPOption $Snapshot 'State'
    $title = switch ($state) {
        'MINING' { 'Mining' }
        'STARTING' { 'Starting miner' }
        'STOPPING' { 'Stopping miner' }
        'PAUSED' { if ($Policy -eq 'Idle') { 'Ready to mine' } else { 'Mining paused' } }
        'STOPPED' { 'Mining stopped' }
        'UPDATING' {
            if ($Snapshot.Operation -eq 'Install') { 'Updating WildRig' } else { 'Backend busy' }
        }
        'RECOVERING' { 'Recovering miner' }
        'NOT_CONFIGURED' { 'Backend setup needed' }
        'DOCKER_UNAVAILABLE' { 'Docker unavailable' }
        'GPU_UNAVAILABLE' { 'GPU unavailable' }
        'ERROR' { 'Backend needs attention' }
        default { if ($WorkerExited) { 'Controller offline' } else { 'Connecting to controller' } }
    }
    $hint = switch ($Policy) {
        'Idle' { 'Windows is unlocked' }
        'Disabled' { 'Automatic mining is off' }
        'Backend panel open' { 'Backend is open' }
        'Settings open' { 'Settings is open' }
        'Gaming / configured GPU application active' { 'GPU application active' }
        default { $Policy }
    }
    if (Test-PPPowerPermissionRequired (Get-PPOption $Snapshot 'Error' '')) {$title='GPU power needs permission';$hint='Tray: Restart as administrator'}
    if ($WorkerExited) { $hint = 'Restart PearlPilot' }
    $rate = Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate'
    if ($state -eq 'MINING' -and $null -ne $rate) { $hint = '{0:N1} TH/s' -f ($rate / 1e12) }
    $parts = @($hint)
    if ($null -ne $Temperature) { $parts += '{0:N0} °C' -f $Temperature }
    $issue = $WorkerExited -or $state -in @('RECOVERING','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE','NOT_CONFIGURED') -or
        [bool](Get-PPOption $Snapshot 'Error')
    [pscustomobject]@{ Title=$title; Detail=($parts -join '  ·  '); Mining=($state -eq 'MINING'); HasIssue=$issue;
        CanRetry=($state -in @('RECOVERING','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')) }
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

function Add-PPStatisticsPage {
    param($Page)
    $grid = New-PPMenuGrid 1 @(40,0)
    $grid.BackColor=$script:menuColors.Surface
    $grid.Padding=New-Object Windows.Forms.Padding(20,14,20,12)
    Set-PPRoundedControl $grid 14
    # Use a compact initial window, then let both plots share any extra height
    # when the user resizes or maximizes it. Do not leave an unused bottom row.
    $Page.AutoScroll=$false
    $grid.Dock='Fill'
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $heading = New-PPMenuGrid 2 @(0,0)
    $heading.ColumnStyles[1].SizeType='Absolute'
    $heading.ColumnStyles[1].Width=0
    $heading.AutoSize=$true
    $heading.AutoSizeMode='GrowAndShrink'
    $heading.Margin=New-Object Windows.Forms.Padding(0,0,0,16)
    foreach ($row in $heading.RowStyles) { $row.SizeType='AutoSize' }
    $overviewTitle = New-PPMenuLabel 'Mining Overview' 23 'Text' -Bold -Tight
    $overviewTitle.AutoSize=$true
    $overviewTitle.Margin=New-Object Windows.Forms.Padding(0,0,0,6)
    $overviewTitle.UseCompatibleTextRendering=$false
    $heading.Controls.Add($overviewTitle,0,0)
    $health = New-Object Windows.Forms.FlowLayoutPanel
    $health.AutoSize=$true
    $health.AutoSizeMode='GrowAndShrink'
    $health.Dock='Top'
    $health.WrapContents=$false
    $health.Margin=New-Object Windows.Forms.Padding(0)
    $gpuStatus = New-PPMenuLabel 'GPU: Connecting' 9 'Muted'
    $minerStatus = New-PPMenuLabel 'Miner: Connecting' 9 'Muted'
    $gpuStatus.AutoSize=$minerStatus.AutoSize=$true
    $gpuStatus.Margin=New-Object Windows.Forms.Padding(0,0,20,0)
    $health.Controls.Add($gpuStatus)
    $health.Controls.Add($minerStatus)
    $heading.Controls.Add($health,0,1)
    $update = New-PPMenuButton 'Update WildRig' -Primary
    $update.Visible=$false
    $update.Width=136
    $update.Anchor='Top,Right'
    $update.Margin=New-Object Windows.Forms.Padding(12,0,0,0)
    $update.Add_Click({ Request-PPUpdate })
    $heading.Controls.Add($update,1,0)
    $heading.SetRowSpan($update,2)
    $grid.Controls.Add($heading,0,0)

    $sections=New-PPMenuGrid 2 @(0)
    $performance=New-PPMenuGrid 1 @(36,70,54,0)
    $mining=New-PPMenuGrid 1 @(36,70,54,0)
    $performance.Margin=New-Object Windows.Forms.Padding(0,0,12,0)
    $mining.Margin=New-Object Windows.Forms.Padding(12,0,0,0)
    $sections.Controls.Add($performance,0,0); $sections.Controls.Add($mining,1,0)
    $grid.Controls.Add($sections,0,1)
    $performanceTitle=New-PPMenuLabel 'Performance' 15 'Text' -Bold -Tight
    $performanceTitle.Dock='Fill'; $performance.Controls.Add($performanceTitle,0,0)
    $miningHeading=New-PPMenuGrid 2 @(0)
    $miningHeading.ColumnStyles[1].SizeType='Absolute'; $miningHeading.ColumnStyles[1].Width=120
    $miningTitle=New-PPMenuLabel 'Mining' 15 'Text' -Bold -Tight
    $miningTitle.Dock='Fill'; $miningHeading.Controls.Add($miningTitle,0,0)
    $mineButton=New-PPMenuButton 'Mine now' -Primary
    $mineButton.Dock='Fill'; $mineButton.Margin=New-Object Windows.Forms.Padding(0,0,0,4)
    $mineButton.Add_Click({ Switch-PPMining })
    $miningHeading.Controls.Add($mineButton,1,0); $mining.Controls.Add($miningHeading,0,0)

    $performanceMetrics=New-PPMenuGrid 2 @(0)
    $hashrate=New-PPInlineMetric 'Hashrate' ''
    $hashrate.Value.ForeColor=$script:menuColors.Accent
    $temperature=New-PPInlineMetric 'Temperature' ''
    $performanceMetrics.Controls.Add($hashrate.Card,0,0); $performanceMetrics.Controls.Add($temperature.Card,1,0)
    $performance.Controls.Add($performanceMetrics,0,1)
    $miningMetrics=New-PPMenuGrid 2 @(0)
    $shares=New-PPInlineMetric 'Accepted shares' ''
    $poolMetric=New-PPInlineMetric 'Pool' ''
    $poolMetric.Value.Font=New-Object Drawing.Font('Segoe UI Semibold',15)
    $miningMetrics.Controls.Add($shares.Card,0,0); $miningMetrics.Controls.Add($poolMetric.Card,1,0)
    $mining.Controls.Add($miningMetrics,0,1)

    $gpu=New-PPMenuGrid 1 @(26,0)
    $gpuPower=New-PPMenuLabel 'GPU activity unavailable' 9 'Muted'
    $gpuPower.Dock='Fill'; $gpuPower.AutoEllipsis=$true
    $gpuReadout=New-PPReadout
    $gpuNotes=$gpuReadout.Text
    $gpuReadout.Host.Margin=New-Object Windows.Forms.Padding(0,4,0,4)
    $gpu.Controls.Add($gpuPower,0,0); $gpu.Controls.Add($gpuReadout.Host,0,1)
    $performance.Controls.Add($gpu,0,2)

    $session=New-PPMenuGrid 1 @(26,0)
    $status=New-PPMenuLabel 'Connecting' 9 'Muted' -Bold
    $status.Dock='Fill'; $status.AutoEllipsis=$true
    $session.Controls.Add($status,0,0)
    $sessionValues=@{PoolConnected=$poolMetric.Value}
    $sessionReadout=New-PPReadout
    $sessionNotes=$sessionReadout.Text
    $sessionReadout.Host.Margin=New-Object Windows.Forms.Padding(0,2,0,0)
    $session.Controls.Add($sessionReadout.Host,0,1)
    $mining.Controls.Add($session,0,2)

    $temperatureHost=New-Object Windows.Forms.Panel
    $temperatureHost.Dock='Fill'; $temperatureHost.Margin=New-Object Windows.Forms.Padding(0)
    $miningHost=New-Object Windows.Forms.Panel
    $miningHost.Dock='Fill'; $miningHost.Margin=New-Object Windows.Forms.Padding(0)
    $performance.Controls.Add($temperatureHost,0,3); $mining.Controls.Add($miningHost,0,3)
    $temperaturePlot=Add-PPHistoryPage $temperatureHost -Compact -Embedded
    $miningPlot=Add-PPMiningChart $miningHost -Embedded
    $miningPlot.ShareRateHint=$shares.Hint
    [pscustomobject]@{Status=$status;MineButton=$mineButton;Hashrate=$hashrate;Temperature=$temperature;Shares=$shares;
        Session=$sessionValues;SessionNotes=$sessionNotes;
        GpuPower=$gpuPower;GpuNotes=$gpuNotes;Title=$overviewTitle;GpuStatus=$gpuStatus;MinerStatus=$minerStatus;Update=$update;
        Heading=$heading;TemperaturePlot=$temperaturePlot;MiningPlot=$miningPlot;Performance=$performance;Mining=$mining;Sections=$sections;Body=$grid;
        GpuReadout=$gpuReadout;SessionReadout=$sessionReadout}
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

function Update-PPStatisticsPage {
    param($Page, $Snapshot, $Gpu, [string]$Policy, [string]$UnavailableStatus, $ThermalState, [int]$TemperatureLimitC=82,
        $ReadingSnapshot=$Snapshot, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $gpuAge = Get-PPTelemetryFreshness $Gpu $NowUtc
    $minerAge = Get-PPTelemetryFreshness $ReadingSnapshot $NowUtc
    $canUpdate=Test-PPUpdateAvailable $ReadingSnapshot $NowUtc
    $Page.Update.Visible=$canUpdate
    $Page.Heading.ColumnStyles[1].Width=if ($canUpdate) { 148 } else { 0 }
    $Page.Update.Enabled=$canUpdate -and -not (Get-PPOption $ReadingSnapshot 'Operation')
    $gpuFresh = $gpuAge.Fresh -and (Get-PPOption $Gpu 'Available' $false)
    $gpuHealth='Ready'; $gpuTone='Accent'
    if (-not $gpuAge.Fresh) {
        $gpuHealth=if ($null -eq $gpuAge.AgeSeconds) { 'Connecting' } else { 'Stale' }
        $gpuTone=if ($null -eq $gpuAge.AgeSeconds) { 'Muted' } else { 'Warning' }
    } elseif (-not $gpuFresh) { $gpuHealth='Unavailable'; $gpuTone='Warning' }
    elseif ((Get-PPOption $ThermalState 'Warning') -eq 'Cooling') { $gpuHealth='Cooling'; $gpuTone='Warning' }
    elseif ((Get-PPOption $ThermalState 'Warning') -eq 'NearLimit') { $gpuHealth='Heat warning'; $gpuTone='Warning' }
    $minerHealth='Ready'; $minerTone='Accent'
    if ($UnavailableStatus -like 'ERROR:*') { $minerHealth='Offline'; $minerTone='Warning' }
    elseif (-not $minerAge.Fresh) {
        $minerHealth=if ($null -eq $minerAge.AgeSeconds) { 'Connecting' } else { 'Stale' }
        $minerTone=if ($null -eq $minerAge.AgeSeconds) { 'Muted' } else { 'Warning' }
    } else {
        switch (Get-PPOption $ReadingSnapshot 'State') {
            'MINING' { $minerHealth='Mining' }
            'STARTING' { $minerHealth='Starting'; $minerTone='Muted' }
            'UPDATING' { $minerHealth='Busy'; $minerTone='Muted' }
            'STOPPING' { $minerHealth='Stopping'; $minerTone='Muted' }
            'RECOVERING' { $minerHealth='Recovering'; $minerTone='Warning' }
            'ERROR' { $minerHealth='Needs attention'; $minerTone='Warning' }
            'DOCKER_UNAVAILABLE' { $minerHealth='Docker unavailable'; $minerTone='Warning' }
            'GPU_UNAVAILABLE' { $minerHealth='GPU unavailable'; $minerTone='Warning' }
            'NOT_CONFIGURED' { $minerHealth='Setup needed'; $minerTone='Warning' }
            { $_ -in @('STOPPED','PAUSED') } {
                if (-not (Get-PPOption $ReadingSnapshot 'Installed')) { $minerHealth='Setup needed'; $minerTone='Warning' }
            }
            default { $minerHealth='Connecting'; $minerTone='Muted' }
        }
    }
    Set-PPMenuText $Page.GpuStatus ('GPU: '+$gpuHealth)
    Set-PPMenuText $Page.MinerStatus ('Miner: '+$minerHealth)
    $Page.GpuStatus.ForeColor=$script:menuColors[$gpuTone]
    $Page.MinerStatus.ForeColor=$script:menuColors[$minerTone]
    if (-not $minerAge.Fresh) { $Snapshot=$null }
    $state = Get-PPOption $Snapshot 'State' 'CONNECTING'
    $status = switch ($state) {
        'DOCKER_UNAVAILABLE' { 'Docker unavailable' }
        'GPU_UNAVAILABLE' { 'GPU unavailable' }
        'NOT_CONFIGURED' { 'Setup needed' }
        default { [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToTitleCase(([string]$state).ToLowerInvariant()) }
    }
    $statusTone = 'Muted'
    $statusBackground = 'Input'
    if ($state -eq 'MINING') { $statusTone = 'Accent'; $statusBackground = 'AccentSoft' }
    if ($state -in @('ERROR','RECOVERING','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE','STOPPING')) {
        $statusTone = 'Warning'
        $statusBackground = 'WarningSoft'
    }
    if ($UnavailableStatus -like 'ERROR:*') { $status = 'Controller offline'; $statusTone = 'Warning'; $statusBackground = 'WarningSoft' }
    $statusText=if ($Snapshot -and $Policy) { $Policy } else { $status }
    if ($UnavailableStatus -like 'ERROR:*') { $statusText='Controller offline' }
    Set-PPMenuText $Page.Status $statusText
    $Page.Status.ForeColor = $script:menuColors[$statusTone]
    $Page.Status.BackColor = $script:menuColors.Surface

    $telemetry = Get-PPOption $Snapshot 'Telemetry'
    $rate = Get-PPOption $telemetry 'Hashrate'
    $temperature = if ($gpuFresh) { Get-PPOption $Gpu 'TemperatureC' } else { $null }
    $accepted = Get-PPOption $telemetry 'Accepted'
    Set-PPMenuText $Page.Hashrate.Value $(if ($null -ne $rate) { '{0:N1} TH/s' -f ($rate / 1e12) } else { '—' })

    Set-PPMenuText $Page.Temperature.Value $(if ($null -ne $temperature) { '{0:N0} °C' -f $temperature } else { '—' })
    $heatWarning = if ($gpuFresh) { Get-PPOption $ThermalState 'Warning' 'Unavailable' } else { 'Unavailable' }
    $heatHint = switch ($heatWarning) {
        'Cooling' { 'Cooling · resume at {0} °C' -f ($TemperatureLimitC - 10) }
        'NearLimit' { 'Heat warning · cutoff {0} °C' -f $TemperatureLimitC }
        'Normal' { '' }
        default { if ($null -ne $gpuAge.AgeSeconds -and -not $gpuAge.Fresh) { $gpuAge.Text } else { 'Temperature unavailable' } }
    }
    Set-PPMenuText $Page.Temperature.Hint $heatHint
    $heatTone = if ($heatWarning -in @('Cooling','NearLimit') -or ($null -ne $gpuAge.AgeSeconds -and -not $gpuAge.Fresh)) { 'Warning' } else { 'Text' }
    $Page.Temperature.Value.ForeColor = $script:menuColors[$heatTone]
    $Page.Temperature.Hint.ForeColor = $script:menuColors[$(if ($heatTone -eq 'Warning') { 'Warning' } else { 'Muted' })]
    Set-PPMenuText $Page.Shares.Value $(if ($null -ne $accepted) { '{0:N0}' -f $accepted } else { '—' })
    $pool = Get-PPOption $telemetry 'PoolConnected'
    Set-PPMenuText $Page.Session.PoolConnected $(if ($pool -eq $true) { 'Connected' } elseif ($pool -eq $false) { 'Disconnected' } else { '—' })
    $Page.Session.PoolConnected.ForeColor=$script:menuColors[$(if ($pool -eq $true) { 'Accent' } elseif ($pool -eq $false) { 'Warning' } else { 'Muted' })]
    $session = @()
    if ($telemetry -and $telemetry.RecentErrors) { $session += @('','Recent miner messages') + $telemetry.RecentErrors }
    if ($Snapshot -and $Snapshot.Error) {
        $session += if (Test-PPPowerPermissionRequired $Snapshot.Error) {'GPU power limit needs administrator permission. Tray: Restart as administrator.'} else {$Snapshot.Error}
    }
    if ($UnavailableStatus -like 'ERROR:*') { $session += $UnavailableStatus }
    $Page.SessionNotes.ForeColor=$script:menuColors.Warning
    Set-PPMenuText $Page.SessionNotes ($session -join "`r`n")

    $devices = @(if ($gpuFresh) { $Gpu.Gpus })
    $primary = if ($devices.Count) { $devices[0] } else { $null }
    $usage = Get-PPOption $primary 'Utilization'
    $power = Get-PPGpuPower $Gpu $NowUtc
    $activity=@()
    if ($null -ne $usage) { $activity += '{0:N0}% utilization' -f $usage }
    if ($null -ne $power) { $activity += '{0:N0} W' -f $power }
    Set-PPMenuText $Page.GpuPower $(if ($activity.Count) { $activity -join ' · ' } else { 'GPU activity unavailable' })
    $additional=@()
    $cutoffs=Get-PPOption $ThermalState 'Cutoffs' 0
    $restarts=Get-PPOption $ThermalState 'Restarts' 0
    if ($cutoffs -gt 0 -or $restarts -gt 0) { $additional += 'This run: heat stops {0} · restarts {1}' -f $cutoffs,$restarts }
    if ($heatWarning -eq 'Cooling') { $additional += 'Heat protection: waiting for {0} °C or below.' -f ($TemperatureLimitC - 10) }
    elseif ($heatWarning -eq 'NearLimit') { $additional += 'Heat warning: mining stops at {0} °C.' -f $TemperatureLimitC }
    Set-PPMenuText $Page.GpuNotes ($additional -join "`r`n")
}

function Add-PPHistoryPage {
    param($Page, [switch]$Compact, [switch]$Embedded)
    Add-Type -AssemblyName System.Windows.Forms.DataVisualization
    $grid = New-PPMenuGrid 1 @(85,0,52)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $historyHeading=New-PPMenuHeading '' $(if ($Compact) { 'Temperature' } else { 'Temperature History' }) 'Live · last 5 minutes'
    if ($Compact) {
        $historyHeading.Dispose()
        $historyHeading=New-PPChartHeading 'Temperature' 'Live · last 5 minutes'
        $grid.RowStyles[0].SizeType='Absolute'; $grid.RowStyles[0].Height=56
        $grid.Padding=New-Object Windows.Forms.Padding(16,14,16,12)
        $grid.BackColor=$script:menuColors.Surface
        Set-PPRoundedControl $grid 14
    }
    $grid.Controls.Add($historyHeading,0,0)
    if ($Embedded) {
        $grid.Padding=New-Object Windows.Forms.Padding(0)
        $grid.RowStyles[0].SizeType='Absolute'; $grid.RowStyles[0].Height=0; $historyHeading.Visible=$false
        $grid.RowStyles[2].Height=26
    }
    $chart = New-Object Windows.Forms.DataVisualization.Charting.Chart
    $chart.Dock = 'Fill'
    $chart.Margin = New-Object Windows.Forms.Padding(0)
    $chart.BackColor = $script:menuColors.Surface
    $chart.ForeColor = $script:menuColors.Text
    [Windows.Forms.Control].GetProperty('DoubleBuffered',[Reflection.BindingFlags]'Instance,NonPublic').SetValue($chart,$true,$null)
    $area = New-Object Windows.Forms.DataVisualization.Charting.ChartArea('Temperature')
    $area.BackColor = $script:menuColors.Console
    foreach ($axis in @($area.AxisX,$area.AxisY)) {
        $axis.LineColor = $axis.MajorTickMark.LineColor = $script:menuColors.Border
        $axis.MajorGrid.LineColor = $script:menuColors.Surface
        $axis.LabelStyle.ForeColor = $axis.TitleForeColor = $script:menuColors.Muted
        $axis.LabelStyle.Font = New-Object Drawing.Font('Segoe UI',9)
    }
    $area.AxisX.LabelStyle.Format = 'HH:mm'
    $area.AxisX.Interval = 1
    $area.AxisX.IntervalType = 'Minutes'
    $area.AxisY.Title = 'Temperature (°C)'
    $area.AxisY.IsStartedFromZero=$false
    $area.AxisY.Interval = 10
    if ($Compact) {
        $area.AxisY.Interval=20
        $area.AxisY.Title=''
        $area.AxisY.LabelStyle.Format='0°'
        foreach ($axis in @($area.AxisX,$area.AxisY)) { $axis.IsLabelAutoFit=$false; $axis.LabelStyle.Font=New-Object Drawing.Font('Segoe UI',8) }
    }
    $area.AxisX.MajorGrid.Enabled=$false
    $area.AxisY.MajorTickMark.Enabled=$false
    $chart.ChartAreas.Add($area)
    $legend = New-Object Windows.Forms.DataVisualization.Charting.Legend
    $legend.Docking = 'Bottom'
    $legend.BackColor = $script:menuColors.Surface
    $legend.ForeColor = $script:menuColors.Text
    $legend.Font = New-Object Drawing.Font('Segoe UI',9)
    $chart.Legends.Add($legend)
    foreach ($name in @('Temperature','Cutoff','Resume','Heat stops','Heat restarts')) {
        $series = New-Object Windows.Forms.DataVisualization.Charting.Series($name)
        $series.ChartType = if ($name -like 'Heat*') { 'Point' } else { 'Line' }
        $series.XValueType = 'DateTime'
        $series.Color = if ($name -in @('Cutoff','Heat stops')) { $script:menuColors.Warning }
            elseif ($name -eq 'Resume') { $script:menuColors.Muted } else { $script:menuColors.Accent }
        $series.BorderWidth = 2
        $series.EmptyPointStyle.Color = [Drawing.Color]::Transparent
        if ($name -in @('Cutoff','Resume')) { $series.BorderDashStyle = 'Dash' }
        if ($name -like 'Heat*') { $series.MarkerSize=10; $series.MarkerStyle=if ($name -eq 'Heat stops') { 'Triangle' } else { 'Diamond' } }
        if ($name -eq 'Temperature') {$series.Font=New-Object Drawing.Font('Segoe UI',9)}
        $series.ToolTip = '#VALX{HH:mm:ss}: #VALY{0} °C'
        if ($Compact) { $series.IsVisibleInLegend=$false }
        $chart.Series.Add($series)
    }
    $grid.Controls.Add($chart,0,1)
    if ($Compact) { Set-PPChartGeometry $chart }
    $footer = New-PPMenuGrid 1 @(26,26)
    $freshness = New-PPMenuLabel 'Waiting for GPU telemetry.' 9 'Muted'
    $freshness.Dock = 'Fill'
    $freshness.TextAlign = 'MiddleLeft'
    $footer.Controls.Add($freshness,0,0)
    $insights = New-PPMenuLabel 'Cooling insights · this run' 9 'Muted'
    $insights.Dock='Fill'
    $insights.TextAlign='MiddleLeft'
    $insights.AutoEllipsis=$true
    $footer.Controls.Add($insights,0,1)
    if ($Embedded) { $insights.Visible=$false; $footer.RowStyles[1].Height=0 }
    $grid.Controls.Add($footer,0,2)
    [pscustomobject]@{ Chart=$chart; Freshness=$freshness; Insights=$insights; LastRenderUtc=[DateTime]::MinValue;
        LastPlotUtc=[DateTime]::MinValue; PlotRevision=-1; PlotLimit=0; PlotCooling=$false; Compact=[bool]$Compact }
}

function Update-PPHistoryPage {
    param($Page, $History, $Gpu, [int]$LimitC, [DateTime]$NowUtc=[DateTime]::UtcNow, $ThermalState)
    if (($NowUtc - $Page.LastRenderUtc).TotalSeconds -lt 1) { return }
    $Page.LastRenderUtc=$NowUtc
    $insights = Get-PPCoolingInsights $ThermalState $NowUtc
    $peak = if ($null -ne $insights.PeakTemperatureC) { '{0:N0} °C' -f $insights.PeakTemperatureC } else { '—' }
    Set-PPMenuText $Page.Insights ('This run · Peak {0} · Cooling {1} · Average {2}' -f $peak,
        (Format-PPDuration $insights.TotalCoolingSeconds),(Format-PPDuration $insights.AverageCooldownSeconds))
    $age = Get-PPTelemetryFreshness $Gpu $NowUtc
    $available = $age.Fresh -and (Get-PPOption $Gpu 'Available' $false)
    $detail = if ($available) { 'Ready' } elseif ($age.Fresh) { 'Unavailable' } elseif ($null -eq $age.AgeSeconds) { 'Connecting' } else { 'Stale' }
    $cooling=(Get-PPOption $ThermalState 'Safe' $true) -eq $false -or (Get-PPOption $ThermalState 'Warning') -eq 'Cooling'
    $footerText=if ($Page.Compact) {if ($cooling) {'Cooling · resumes at {0} °C' -f ($LimitC-10)} else {'Temperature (°C) · last 5 minutes'}} else {$detail}
    Set-PPMenuText $Page.Freshness $footerText
    $Page.Freshness.ForeColor=$script:menuColors[$(if ($Page.Compact) { 'Muted' } elseif ($available) { 'Accent' } else { 'Warning' })]
    if ($Page.PlotRevision -eq $History.Revision -and $Page.PlotLimit -eq $LimitC -and $Page.PlotCooling -eq $cooling -and ($NowUtc-$Page.LastPlotUtc).TotalSeconds -lt 10) { return }
    $Page.PlotRevision=$History.Revision; $Page.PlotLimit=$LimitC; $Page.PlotCooling=$cooling; $Page.LastPlotUtc=$NowUtc
    $chart = $Page.Chart
    $chart.SuspendLayout()
    foreach ($series in $chart.Series) { $series.Points.SuspendUpdates() }
    try {
    foreach ($series in $chart.Series) { $series.Points.Clear() }
    $start = $NowUtc.AddMinutes(-5).ToLocalTime().ToOADate()
    $end = $NowUtc.ToLocalTime().ToOADate()
    $chart.ChartAreas[0].AxisX.Minimum=$start; $chart.ChartAreas[0].AxisX.Maximum=$end
    $values=@($LimitC)
    if ($cooling) {$values += ($LimitC-10)}
    $values += @($History.Samples | Where-Object {$_.At -ge $NowUtc.AddMinutes(-5) -and $null -ne $_.TemperatureC} | ForEach-Object {$_.TemperatureC})
    $low=[Math]::Floor((($values | Measure-Object -Minimum).Minimum-2)/5)*5
    $high=[Math]::Ceiling((($values | Measure-Object -Maximum).Maximum+1)/5)*5
    if ($high-$low -lt 10) {$low=$high-10}
    $step=if ($high-$low -le 20) {5} elseif ($high-$low -le 40) {10} else {20}
    $axis=$chart.ChartAreas[0].AxisY
    $axis.Minimum=[Math]::Max(0,[Math]::Floor($low/$step)*$step)
    $axis.Maximum=[Math]::Ceiling($high/$step)*$step; $axis.Interval=$step
    $chart.Series['Resume'].Enabled=$cooling
    foreach ($entry in @(@('Cutoff',$LimitC),@('Resume',($LimitC - 10)))) {
        $series=$chart.Series[$entry[0]]
        $series.LegendText='{0} {1} °C' -f $entry[0],$entry[1]
        $first=$series.Points.AddXY($start,[double]$entry[1]); [void]$series.Points.AddXY($end,[double]$entry[1])
        $series.Points[$first].Label='{0} {1} °C' -f $entry[0],$entry[1]
        $series.Points[$first].LabelForeColor=$series.Color
        $series.Points[$first].LabelBackColor=$script:menuColors.Surface
        $series.Points[$first].SetCustomProperty('LabelStyle','Right')
    }
    $previous=$null; $latest=$null
    foreach ($sample in $History.Samples) {
        if ($sample.At -lt $NowUtc.AddMinutes(-5)) { continue }
        if ($previous -and ($sample.At - $previous.At).TotalSeconds -gt 20) {
            $gap=$chart.Series['Temperature'].Points.AddXY($previous.At.AddSeconds(10).ToLocalTime().ToOADate(),0)
            $chart.Series['Temperature'].Points[$gap].IsEmpty=$true
        }
        $y = if ($null -eq $sample.TemperatureC) { 0 } else { $sample.TemperatureC }
        $point=$chart.Series['Temperature'].Points.AddXY($sample.At.ToLocalTime().ToOADate(),[double]$y)
        if ($null -eq $sample.TemperatureC) {$chart.Series['Temperature'].Points[$point].IsEmpty=$true; $latest=$null} else {$latest=$chart.Series['Temperature'].Points[$point]}
        $previous=$sample
    }
    if ($latest -and $available -and $previous -and ($NowUtc-$previous.At).TotalSeconds -le 15) {
        $latest.Label='{0:N0} °C' -f $latest.YValues[0]
        $latest.LabelForeColor=$script:menuColors.Accent
        $latest.LabelBackColor=$script:menuColors.Surface
        $latest.MarkerStyle='Circle'; $latest.MarkerSize=6
        $latest.SetCustomProperty('LabelStyle','Right')
    }
    foreach ($event in $History.Events) {
        if ($event.At -lt $NowUtc.AddMinutes(-5)) { continue }
        $sample=$History.Samples | Where-Object { $_.At -le $event.At -and $null -ne $_.TemperatureC } | Select-Object -Last 1
        $y=if ($sample) { $sample.TemperatureC } elseif ($event.Kind -eq 'Stop') { $LimitC } else { $LimitC - 10 }
        $series=$chart.Series[$(if ($event.Kind -eq 'Stop') { 'Heat stops' } else { 'Heat restarts' })]
        [void]$series.Points.AddXY($event.At.ToLocalTime().ToOADate(),[double]$y)
    }
    } finally {
        foreach ($series in $chart.Series) { $series.Points.ResumeUpdates() }
        $chart.ResumeLayout($true)
    }
}

function Add-PPSettingsPage {
    param($Form, $Page, [switch]$Setup)
    $config = $script:configuration
    $launchRoot = $appRoot
    $stopMiner = ${function:Stop-PPManagedMiner}
    $grid = New-PPMenuGrid 1 @(85,0,53)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $heading = if ($Setup) {
        New-PPMenuHeading 'FIRST-RUN SETUP' 'Set up PearlPilot' 'Add your public payout address to get started.'
    } else {
        New-PPMenuHeading 'PREFERENCES' 'Mining settings' 'Manage your payout, mining policy, and WildRig preferences.'
    }
    $grid.Controls.Add($heading,0,0)

    $scroll = New-Object Windows.Forms.Panel
    $scroll.Dock = 'Fill'
    $scroll.Margin = New-Object Windows.Forms.Padding(0)
    $scroll.AutoScroll = $true
    $grid.Controls.Add($scroll,0,1)
    $columns = New-PPMenuGrid 2 @(0)
    $columns.Dock = 'Top'
    $columns.Height = 468
    $scroll.Controls.Add($columns)
    $left = New-PPMenuGrid 1 @(204,264)
    $right = New-PPMenuGrid 1 @(302,166)
    $left.Margin = New-Object Windows.Forms.Padding(0,0,5,0)
    $right.Margin = New-Object Windows.Forms.Padding(5,0,0,0)
    $columns.Controls.Add($left,0,0)
    $columns.Controls.Add($right,1,0)

    $groups = @(
        @{ Title='Payout & pool'; Column=$left; Row=0; Fields=@(
            @('Wallet','Public PRL wallet'), @('PoolUrl','Pool endpoint'), @('WorkerName','Worker name')
        ) },
        @{ Title='WildRig'; Column=$left; Row=1; Help='Power limit applies only while mining; original limit is restored on stop.'; Fields=@(
            @('PearlHashKernel','PearlHash kernel (blank for auto)'),
            @('GpuIntensity','Intensity (blank for auto)'),
            @('MiningPowerLimitWatts','GPU power limit (watts; blank to disable)')
        ) },
        @{ Title='Mining policy'; Column=$right; Row=0; Fields=@(
            @('GpuList','GPU index'), @('LockDelayMinutes','Start after lock (minutes)'),
            @('IdleMinutes','Unlocked idle minutes (0 to disable)'),
            @('TemperatureLimitC','Stop temperature (°C)'), @('GamingProcesses','Pause for processes (comma-separated)')
        ) }
    )
    $fields = @{}
    $fieldValues = @()
    foreach ($group in $groups) {
        $cardRows=if ($group.ContainsKey('Help')) {@(30,0,30)} else {@(30,0)}
        $card = New-PPMenuGrid 1 $cardRows
        $card.BackColor = $script:menuColors.Surface
        $card.Padding = New-Object Windows.Forms.Padding(14,10,14,10)
        $card.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
        if ($group.Title -eq 'WildRig') {$card.Margin=New-Object Windows.Forms.Padding(0)}
        $title = New-PPMenuLabel $group.Title 12 'Text' -Bold
        $title.Dock = 'Fill'
        $card.Controls.Add($title,0,0)
        $fieldGrid = New-PPMenuGrid 1 (@(49) * $group.Fields.Count)
        $card.Controls.Add($fieldGrid,0,1)
        $row = 0
        foreach ($entry in $group.Fields) {
            $fieldValues += ,$entry
            $field = New-PPMenuGrid 1 @(19,27)
            $label = New-PPMenuLabel $entry[1] 9 'Muted'
            $label.Dock = 'Fill'
            $box = New-Object Windows.Forms.TextBox
            $box.Text = [string]$config.($entry[0])
            $box.AccessibleName = $entry[1]
            $box.Dock = 'Top'
            $box.Margin = New-Object Windows.Forms.Padding(0)
            $box.BackColor = $script:menuColors.Input
            $box.ForeColor = $script:menuColors.Text
            $box.BorderStyle = 'FixedSingle'
            $field.Controls.Add($label,0,0)
            $field.Controls.Add($box,0,1)
            $fieldGrid.Controls.Add($field,0,$row++)
            $fields[$entry[0]] = $box
        }
        if ($group.ContainsKey('Help')) {
            $help=New-PPMenuLabel $group.Help 9 'Muted'
            $help.Dock='Fill'
            $card.Controls.Add($help,0,2)
        }
        $group.Column.Controls.Add($card,0,$group.Row)
    }

    $behavior = New-PPMenuGrid 1 @(29,29,29,29,0)
    $behavior.BackColor = $script:menuColors.Surface
    $behavior.Padding = New-Object Windows.Forms.Padding(14,10,14,10)
    $behavior.Margin = New-Object Windows.Forms.Padding(0)
    $behaviorTitle = New-PPMenuLabel 'Automation' 12 'Text' -Bold
    $behaviorTitle.Dock = 'Fill'
    $behavior.Controls.Add($behaviorTitle,0,0)
    $automatic = New-Object Windows.Forms.CheckBox
    $automatic.Text = 'Mine automatically when locked'
    $automatic.Checked = [bool]$config.AutomaticMining
    $startup = New-Object Windows.Forms.CheckBox
    $startup.Text = 'Start PearlPilot when I sign in'
    $startup.Checked = [bool]$config.StartWithWindows
    $updates = New-Object Windows.Forms.CheckBox
    $updates.Text = 'Auto-update WildRig when idle'
    $updates.Checked = [bool]$config.AutomaticUpdates
    foreach ($box in @($automatic,$startup,$updates)) {
        $box.Dock = 'Fill'
        $box.Margin = New-Object Windows.Forms.Padding(0)
        $box.FlatStyle = 'Flat'
        $box.FlatAppearance.BorderColor = $script:menuColors.Border
        $box.FlatAppearance.CheckedBackColor = $script:menuColors.AccentSoft
    }
    $behavior.Controls.Add($automatic,0,1)
    $behavior.Controls.Add($startup,0,2)
    $behavior.Controls.Add($updates,0,3)
    $note = New-PPMenuLabel 'Mining requires NVIDIA temperature data.' 9 'Muted'
    $note.Dock = 'Fill'
    $behavior.Controls.Add($note,0,4)
    $right.Controls.Add($behavior,0,1)

    $footer = New-PPMenuGrid 2 @(0)
    $footer.Padding = New-Object Windows.Forms.Padding(0,10,0,0)
    $footer.ColumnStyles[1].SizeType = 'Absolute'
    $footer.ColumnStyles[1].Width = 144
    $message = if ($Setup) { 'Your public payout address is enough to get started.' } else { 'Mining pauses while this page is open.' }
    $footerNote = New-PPMenuLabel $message 9 'Muted'
    $footerNote.Dock = 'Fill'
    $footerNote.TextAlign = 'MiddleLeft'
    $footer.Controls.Add($footerNote,0,0)
    $save = New-PPMenuButton 'Save settings' -Primary
    $save.Dock = 'Fill'
    $save.Margin = New-Object Windows.Forms.Padding(0,2,0,2)
    $save.Add_Click({
        try {
            $candidate = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            foreach ($entry in $fieldValues) {
                $name = $entry[0]
                $value = $fields[$name].Text.Trim()
                if ($name -in @('LockDelayMinutes','TemperatureLimitC','IdleMinutes')) {
                    $number = 0
                    if (-not [int]::TryParse($value,[ref]$number)) { throw ($entry[1]+' must be a whole number.') }
                    $candidate.$name = $number
                } else { $candidate.$name = $value }
            }
            $candidate.Configured = $true
            $candidate.AutomaticMining = $automatic.Checked
            $candidate.AutomaticUpdates = $updates.Checked
            $candidate.StartWithWindows = $startup.Checked
            $candidate.Backend = 'Docker'
            $validation = Test-PPConfiguration -Configuration $candidate
            if (-not $validation.Valid) { throw ($validation.Errors -join "`n") }
            if (-not $Setup) { & $stopMiner -Reason 'Saving settings' }
            Save-PPConfiguration -Configuration $candidate
            if ($candidate.StartWithWindows) { Enable-PPStartup -AppRoot $launchRoot } else { Disable-PPStartup }
            foreach ($property in $candidate.PSObject.Properties) {
                $config | Add-Member NoteProperty $property.Name $property.Value -Force
            }
            $Form.Tag = $true
            $Form.Close()
        } catch {
            [void][Windows.Forms.MessageBox]::Show($Form,$_.Exception.Message,'Cannot save settings','OK','Error')
        }
    }.GetNewClosure())
    $footer.Controls.Add($save,1,0)
    $grid.Controls.Add($footer,0,2)
}

function Add-PPBackendPage {
    param($Page, [string]$PanelId)
    $grid = New-PPMenuGrid 1 @(85,114,46,0)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $grid.Controls.Add((New-PPMenuHeading '' 'Maintenance' 'Diagnostics and recovery · mining pauses while these tools are open'),0,0)
    $versions = New-PPMenuGrid 3 @(0)
    $installed = New-PPMenuMetric 'INSTALLED' 'Docker WildRig'
    $available = New-PPMenuMetric 'AVAILABLE' 'Checks automatically'
    $operation = New-PPMenuMetric 'CONTROLLER' 'Mining pauses on this page'
    $operation.Value.Font = New-Object Drawing.Font('Segoe UI Semibold',17)
    $operation.Card.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
    $versions.Controls.Add($installed.Card,0,0)
    $versions.Controls.Add($available.Card,1,0)
    $versions.Controls.Add($operation.Card,2,0)
    $grid.Controls.Add($versions,0,1)

    $actions = New-PPMenuGrid 5 @(40)
    $backendDataRoot=$dataRoot
    $publishIntent=${function:Publish-PPIntent};$showError=${function:Show-PPTrayError}
    $tuningConfiguration=$script:configuration;$settingsForm=$Page.FindForm()
    $buttonMap=@{}
    $buttons=@(@('Diagnostics','Diagnostics'),@('Tune power (~9m)','Tune'),@('Apply balanced','ApplyTune'),@('Rollback','Rollback'),@('Retry controller','Retry'))
    for ($index=0;$index -lt $buttons.Count;$index++) {
        $entry=$buttons[$index];$action=$entry[1]
        $button=New-PPMenuButton $entry[0] -Primary:($action -eq 'Tune')
        $button.Dock='Fill';$button.Margin=New-Object Windows.Forms.Padding(0,0,$(if($index -eq 4){0}else{8}),6)
        $button.AccessibleName=$entry[0]
        if ($action -eq 'ApplyTune') {$button.Enabled=$false}
        $button.Add_Click({
            try {
                if ($action -eq 'ApplyTune') {
                    $watts=Set-PPPowerTuneRecommendation $backendDataRoot $tuningConfiguration
                    Set-PPMenuPowerLimitField $settingsForm $watts
                    $button.Enabled=$false
                } else {
                    & $publishIntent -Status 'Backend panel open'
                    $requested=if($action -eq 'Tune' -and $button.Text -eq 'Cancel tuning'){'CancelTune'}else{$action}
                    if ($requested -eq 'Tune') {
                        $prompt='Run mining at up to six power limits? Each uses 30 seconds of warmup and 60 seconds of measurement (about 9 minutes total). Normal wattage is restored afterward. Keep Tools open; Cancel tuning or leaving Tools stops the test.'
                        if ([Windows.Forms.MessageBox]::Show($settingsForm,$prompt,'Tune GPU power','OKCancel','Information') -ne 'OK') {return}
                    }
                    Send-PPBackendRequest $backendDataRoot $requested -PanelId $PanelId
                    if ($requested -in @('Tune','CancelTune')) {$button.Tag=[pscustomobject]@{Action=$requested;AtUtc=[DateTime]::UtcNow};$button.Enabled=$false}
                }
            } catch {& $showError -Action 'Power tuning / backend operation' -Exception $_.Exception}
        }.GetNewClosure())
        $buttonMap[$action]=$button
        $actions.Controls.Add($button,$index,0)
    }
    $grid.Controls.Add($actions,0,2)
    $details = New-PPMenuDetails 'Diagnostics & tuning results'
    $details.Text.Font=New-Object Drawing.Font('Consolas',10)
    $details.Text.Text = 'Waiting for the mining controller.'
    $grid.Controls.Add($details.Card,0,3)
    [pscustomobject]@{ Installed=$installed; Available=$available; Operation=$operation; Details=$details.Text; Buttons=$buttonMap }
}

function Update-PPBackendPage {
    param($Page, $Snapshot, [string]$UnavailableStatus)
    if (-not $Snapshot) {
        foreach ($card in @($Page.Installed,$Page.Available,$Page.Operation)) { Set-PPMenuText $card.Value '—' }
        Set-PPMenuText $Page.Available.Hint 'Checks automatically'
        $Page.Available.Hint.ForeColor = $script:menuColors.Muted
        foreach($button in (Get-PPOption $Page 'Buttons' @{}).Values){$button.Enabled=$false}
        Set-PPMenuText $Page.Details $UnavailableStatus
        return
    }
    Set-PPMenuText $Page.Installed.Value $(if ($Snapshot.Installed) { $Snapshot.Installed.Version } else { '—' })
    Set-PPMenuText $Page.Available.Value $(if ($Snapshot.Available) { $Snapshot.Available.Version } else { '—' })
    $releaseHint = 'Checks automatically'
    $releaseTone = 'Muted'
    if ($Snapshot.Available) {
        if (-not $Snapshot.Installed -or [version]$Snapshot.Available.Version -gt [version]$Snapshot.Installed.Version) {
            $releaseHint = 'Ready to update'
            $releaseTone = 'Accent'
        } else { $releaseHint = 'Up to date' }
    }
    Set-PPMenuText $Page.Available.Hint $releaseHint
    $Page.Available.Hint.ForeColor = $script:menuColors[$releaseTone]
    $state = if ($Snapshot.Operation) {
        @{ Check='Checking'; Diagnostics='Diagnosing'; Install='Updating'; Rollback='Rolling back'; Retry='Retrying'; Benchmark='Benchmarking'; Tune='Tuning power'; CancelTune='Cancelling' }[$Snapshot.Operation]
    } else {
        switch ($Snapshot.State) {
            'DOCKER_UNAVAILABLE' { 'Offline' }
            'GPU_UNAVAILABLE' { 'GPU offline' }
            'NOT_CONFIGURED' { 'Setup needed' }
            default { [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToTitleCase($Snapshot.State.ToLowerInvariant()) }
        }
    }
    Set-PPMenuText $Page.Operation.Value $state
    $lines = @()
    if ($Snapshot.Error) { $lines += @('Controller message',$Snapshot.Error,'') }
    if ($Snapshot.Operation -in @('Benchmark','Tune') -and $Snapshot.Telemetry) {
        $lines += @(('{0}/{1}: {2} - {3}   {4:N1} TH/s' -f (Get-PPOption $Snapshot.Telemetry 'BenchmarkIndex' 0),(Get-PPOption $Snapshot.Telemetry 'BenchmarkCount' 0),(Get-PPOption $Snapshot.Telemetry 'BenchmarkName' 'Benchmark'),(Get-PPOption $Snapshot.Telemetry 'BenchmarkPhase' ''),($Snapshot.Telemetry.Hashrate/1e12)), '')
    }
    $checks = Get-PPOption $Snapshot.Diagnostics 'Checks'
    foreach ($check in $checks) {
        $result = if ($check.Ready) { 'PASS' } else { 'REVIEW' }
        $lines += @("$result    $($check.Check)",$check.Detail,'')
    }
    $buttons=Get-PPOption $Page 'Buttons' @{}
    foreach($key in $buttons.Keys){$buttons[$key].Enabled=(-not $Snapshot.Operation -and $key -ne 'ApplyTune')}
    if ($buttons.ContainsKey('Tune')) {
        $tuning=$Snapshot.Operation -in @('Tune','Benchmark')
        Set-PPMenuText $buttons.Tune $(if($tuning){'Cancel tuning'}else{'Tune power (~9m)'})
        $buttons.Tune.Enabled=$tuning -or (-not $Snapshot.Operation -and [bool]$Snapshot.Installed)
        $pending=$buttons.Tune.Tag
        if ($pending) {
            $ack=($pending.Action -eq 'Tune' -and $tuning) -or ($pending.Action -eq 'CancelTune' -and -not $tuning)
            if ($ack -or ([DateTime]::UtcNow-$pending.AtUtc).TotalSeconds -gt 15) {$buttons.Tune.Tag=$null} else {$buttons.Tune.Enabled=$false}
        }
    }
    $tunePath=Join-Path $dataRoot 'Backend\power-tuning.json'
    if (Test-Path -LiteralPath $tunePath) {
        try {
            $report=Read-PPJson $tunePath
            $lines += @('GPU power tune - '+$report.Status,'Power cap     Average TH/s     Actual W     TH/s/W     Stability')
            foreach($row in $report.Results) {
                $lines += ('{0,6:N0} W     {1,10:N1}     {2,8:N1}     {3,6:N3}     {4}' -f $row.Profile.Watts,($row.AverageHashrate/1e12),$row.AveragePowerWatts,($row.HashesPerWatt/1e12),$(if($row.Stable){'Stable'}else{'Excluded'}))
            }
            if ($report.Recommendation) {
                $r=$report.Recommendation
                $lines += @('',('Balanced: {0:N0} W - {1:P1} of best hashrate' -f $r.BalancedWatts,$r.RetainedHashrate),
                    ('Most efficient: {0:N0} W | Fastest: {1:N0} W' -f $r.EfficientWatts,$r.FastestWatts),'Apply balanced saves the mining limit; normal desktop wattage stays unchanged.')
                if ($buttons.ContainsKey('ApplyTune')) {
                    $sameContext=$report.Context -eq (Get-PPPowerTuneContext $script:configuration $Snapshot.Installed $report.Gpus)
                    $buttons.ApplyTune.Enabled=(-not $Snapshot.Operation -and -not $buttons.Tune.Tag -and $report.Status -eq 'Completed' -and -not $report.RestorationPending -and $sameContext -and
                        (Get-PPConfiguredMiningWatts $script:configuration) -ne $r.BalancedWatts)
                }
            }
            if ($report.Error) {$lines += $report.Error}
            if ($report.RestorationPending) {$lines += 'Original wattage restoration is pending. Check the controller error before mining again.'}
            $lines += ''
        } catch {$lines += 'Power tuning results are temporarily unavailable.'}
    }
    $benchmarkPath = Join-Path $dataRoot 'Backend\benchmark.json'
    if (Test-Path -LiteralPath $benchmarkPath) {
        try {
            $results = @(Read-PPJson $benchmarkPath)
            if ($results.Count) { $lines += 'Last benchmark' }
            foreach ($result in $results) {
                $rate = if ($null -ne $result.AverageHashrate) { '{0:N1} TH/s' -f ($result.AverageHashrate / 1e12) } else { 'Hashrate unavailable' }
                $power = if ($null -ne $result.AveragePowerWatts) { '   •   {0:N0} W' -f $result.AveragePowerWatts } else { '' }
                $efficiency = if ($null -ne $result.HashesPerWatt) { '   •   {0:N2} TH/s/W' -f ($result.HashesPerWatt / 1e12) } else { '' }
                $lines += "$($result.Profile)    $rate$power$efficiency"
                $stability = if ($result.Stable) { 'Stable' } else { 'Insufficient stable samples' }
                $lines += '{0} seconds   •   {1} samples   •   {2} accepted shares   •   {3}' -f $result.Seconds,$result.Samples,$result.Accepted,$stability
                if ($null -ne $result.RejectedShareRate) { $lines += 'Rejected shares   {0:P1}' -f $result.RejectedShareRate }
                if ($result.RecentErrors) { $lines += $result.RecentErrors }
                $lines += ''
            }
        } catch { $lines += 'Benchmark results are temporarily unavailable.' }
    }
    if (-not $lines.Count) { $lines = @('Choose Diagnostics to check Docker, CUDA, and pool connectivity.','Tune power tests wattage against hashrate (~9 min). Normal wattage is restored. Balanced selects the lowest cap within 95% of the fastest stable result.') }
    Set-PPMenuText $Page.Details ($lines -join "`r`n")
}

function Set-PPMenuPowerLimitField {
    param($Control,[double]$Watts)
    if (-not $Control) {return}
    foreach($child in $Control.Controls) {
        if ($child -is [Windows.Forms.TextBox] -and $child.AccessibleName -eq 'GPU power limit (watts; blank to disable)') {$child.Text=$Watts.ToString('0.###',[Globalization.CultureInfo]::InvariantCulture)}
        Set-PPMenuPowerLimitField $child $Watts
    }
}

function Get-PPMenuLogLines {
    param([string[]]$Lines, [string]$ClearedUtc)
    if (-not $ClearedUtc) { return $Lines }
    $cutoff = [DateTimeOffset]::Parse($ClearedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $include = $false
    foreach ($line in $Lines) {
        if ($line -match '^(\d{4}-\d\d-\d\dT\S+)\s') {
            # Docker emits nanoseconds; .NET timestamps have seven decimal places.
            $stamp = $Matches[1] -replace '(\.\d{7})\d+', '$1'
            $at = [DateTimeOffset]::MinValue
            $include = [DateTimeOffset]::TryParse($stamp, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$at) -and $at -gt $cutoff
        }
        if ($include) { $line }
    }
}

function Get-PPMenuLogView {
    param([string]$Path)
    $cleared = [pscustomobject]@{}
    if (Test-Path -LiteralPath $Path) {
        try {
            $saved = Read-PPJson $Path
            foreach ($name in @('PearlPilot.log','WildRig-Docker.log')) {
                $value = Get-PPOption $saved $name
                $at = [DateTimeOffset]::MinValue
                if ($value -is [string] -and [DateTimeOffset]::TryParse($value,[Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None,[ref]$at)) {
                    $cleared | Add-Member NoteProperty $name ($at.ToString('o'))
                }
            }
        } catch {
            # View preferences must never prevent opening the menu. The next
            # successful clear atomically replaces unreadable view state.
        }
    }
    [pscustomobject]@{ Cleared=$cleared; Source='' }
}

function Clear-PPMenuLogView {
    param($View, [string]$Name, [string]$Path, [DateTimeOffset]$Now=[DateTimeOffset]::UtcNow)
    $candidate = $View.Cleared.PSObject.Copy()
    $candidate | Add-Member NoteProperty $Name ($Now.ToString('o')) -Force
    Write-PPJson $Path $candidate
    $View.Cleared = $candidate
}

function Set-PPMenuLogText {
    param($Control, [string]$Text, [bool]$Reset=$false)
    if ($Control.Text -ceq $Text) { return }
    if (-not ('PearlPilot.LogViewport' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
namespace PearlPilot {
    public static class LogViewport {
        [StructLayout(LayoutKind.Sequential)]
        private struct ScrollInfo {
            public int Size, Mask, Min, Max, Page, Position, Track;
        }
        [DllImport("user32.dll")]
        private static extern bool GetScrollInfo(IntPtr window, int bar, ref ScrollInfo info);
        [DllImport("user32.dll")]
        private static extern int GetScrollPos(IntPtr window, int bar);
        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
        private static int FirstLine(TextBox box) {
            return (int)SendMessage(box.Handle, 0xCE, IntPtr.Zero, IntPtr.Zero);
        }
        public static void SetText(TextBox box, string text, bool reset) {
            var info = new ScrollInfo { Size = Marshal.SizeOf(typeof(ScrollInfo)), Mask = 7 };
            bool follow = reset || box.TextLength == 0 ||
                (!GetScrollInfo(box.Handle, 1, ref info) || info.Position >= info.Max - Math.Max(1, info.Page) + 1);
            follow = reset || (follow && box.SelectionLength == 0);
            int first = FirstLine(box), horizontal = GetScrollPos(box.Handle, 0);
            int selection = box.SelectionStart, length = box.SelectionLength;
            string[] oldLines = box.Lines;
            box.Text = text;
            if (follow) {
                box.Select(box.TextLength, 0);
                box.ScrollToCaret();
                return;
            }
            // Tail reads can drop lines at the front. Match the retained suffix
            // to the new prefix so the same visible entry stays in place.
            string[] newLines = box.Lines;
            int removed = 0;
            for (int start = 0; start < oldLines.Length; start++) {
                int count = oldLines.Length - start;
                if (count > newLines.Length) continue;
                bool match = true;
                for (int i = 0; i < count; i++) {
                    if (oldLines[start + i] != newLines[i]) { match = false; break; }
                }
                if (match) { removed = start; break; }
            }
            int removedChars = 0;
            for (int i = 0; i < removed; i++) removedChars += oldLines[i].Length + 2;
            selection = Math.Max(0, Math.Min(box.TextLength, selection - removedChars));
            box.Select(selection, Math.Min(length, box.TextLength - selection));
            SendMessage(box.Handle, 0xB6, (IntPtr)(horizontal - GetScrollPos(box.Handle, 0)),
                (IntPtr)(Math.Max(0, first - removed) - FirstLine(box)));
        }
    }
}
'@
    }
    [PearlPilot.LogViewport]::SetText($Control,$Text,$Reset)
}

function Add-PPLogsPage {
    param($Page)
    $grid = New-PPMenuGrid 1 @(85,49,0)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $header = New-PPMenuGrid 2 @(0)
    $header.AutoSize = $true
    $header.RowStyles[0].SizeType = 'AutoSize'
    $header.ColumnStyles[1].SizeType = 'Absolute'
    $header.ColumnStyles[1].Width = 112
    $header.Controls.Add((New-PPMenuHeading '' 'Logs' 'Recent controller and miner messages'),0,0)
    $clear = New-PPMenuButton 'Clear Logs'
    $clear.Anchor = 'Top,Right'
    $clear.Width = 104
    $clear.Margin = New-Object Windows.Forms.Padding(8,0,0,0)
    $header.Controls.Add($clear,1,0)
    $grid.Controls.Add($header,0,0)
    $tools = New-PPMenuGrid 3 @(0)
    $tools.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
    $tools.ColumnStyles[1].SizeType = 'Absolute'
    $tools.ColumnStyles[1].Width = 104
    $tools.ColumnStyles[2].SizeType = 'Absolute'
    $tools.ColumnStyles[2].Width = 134
    $choice = New-Object Windows.Forms.ComboBox
    $choice.DropDownStyle = 'DropDownList'
    $choice.FlatStyle = 'Flat'
    $choice.BackColor = $script:menuColors.Input
    $choice.ForeColor = $script:menuColors.Text
    $choice.AccessibleName = 'Log file'
    $choice.Anchor = 'Left,Right'
    $choice.Margin = New-Object Windows.Forms.Padding(0,0,10,0)
    $choice.Items.AddRange(@('PearlPilot.log','WildRig-Docker.log'))
    $choice.SelectedIndex = 0
    $tools.Controls.Add($choice,0,0)
    $refresh = New-PPMenuButton 'Refresh'
    $refresh.Dock = 'Fill'
    $refresh.Margin = New-Object Windows.Forms.Padding(0,0,8,0)
    $tools.Controls.Add($refresh,1,0)
    $open = New-PPMenuButton 'Open log folder'
    $open.Dock = 'Fill'
    $open.Margin = New-Object Windows.Forms.Padding(0)
    $tools.Controls.Add($open,2,0)
    $grid.Controls.Add($tools,0,1)

    $console = New-Object Windows.Forms.Panel
    $console.Dock = 'Fill'
    $console.Margin = New-Object Windows.Forms.Padding(0)
    $console.Padding = New-Object Windows.Forms.Padding(13)
    $console.BackColor = $script:menuColors.Console
    $text = New-PPMenuTextBox -Console
    $console.Controls.Add($text)
    $grid.Controls.Add($console,0,2)

    $logRoot = Join-Path $dataRoot 'Logs'
    $viewPath = Join-Path $dataRoot 'Runtime\log-view.json'
    $view = Get-PPMenuLogView $viewPath
    $showError = ${function:Show-PPTrayError}
    $readLog = {
        $file = Join-Path $logRoot ([string]$choice.SelectedItem)
        try {
            if (Test-Path -LiteralPath $file) {
                $lines = @(Get-Content -LiteralPath $file -Tail 150 -ErrorAction Stop)
                $cleared = Get-PPOption $view.Cleared ([string]$choice.SelectedItem)
                $content = @(Get-PPMenuLogLines $lines $cleared) -join "`r`n"
                $source = [string]$choice.SelectedItem
                Set-PPMenuLogText $text $content ($view.Source -ne $source)
                $view.Source = $source
            } else {
                $text.Text = if (Get-PPOption $view.Cleared ([string]$choice.SelectedItem)) { '' } else { 'No log has been written yet.' }
            }
        } catch { $text.Text = 'Cannot read the log. Try Refresh.' }
    }.GetNewClosure()
    $choice.Add_SelectedIndexChanged($readLog)
    $refresh.Add_Click($readLog)
    $clear.Add_Click({
        try {
            Clear-PPMenuLogView $view ([string]$choice.SelectedItem) $viewPath
            $text.Clear()
        } catch { & $showError -Action 'Clearing logs' -Exception $_.Exception }
    }.GetNewClosure())
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 2000
    $timer.Add_Tick($readLog)
    $Page.Add_VisibleChanged({
        $timer.Enabled = $Page.Visible
        if ($Page.Visible) { & $readLog }
    }.GetNewClosure())
    $Page.Add_Disposed({ $timer.Dispose() }.GetNewClosure())
    $open.Add_Click({
        try { Start-Process explorer.exe -ArgumentList (ConvertTo-PPArgument $logRoot) }
        catch { & $showError -Action 'Opening logs' -Exception $_.Exception }
    }.GetNewClosure())
}

function Set-PPActivitySection {
    param($Activity, [ValidateSet('Preferences','Logs','Tools')][string]$Section)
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
    $sectionNames=if ($Form) { @('Preferences','Logs','Tools') } else { @('Logs','Tools') }
    $segments=New-PPMenuGrid $sectionNames.Count @(36)
    $segments.Margin=New-Object Windows.Forms.Padding(0,0,0,14)
    $grid.Controls.Add($segments,0,0)
    $hostPanel=New-Object Windows.Forms.Panel
    $hostPanel.Dock='Fill'; $hostPanel.Margin=New-Object Windows.Forms.Padding(0)
    $grid.Controls.Add($hostPanel,0,1)
    $activity=[pscustomobject]@{ Section=''; Panels=@{}; Buttons=@{}; History=$null; Backend=$null }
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

. (Join-Path $PSScriptRoot 'Dashboard.ps1')
