# Native dashboard presentation helpers. Mining and telemetry collection stay outside the UI.
function Initialize-PPHeadingLabel {
    if (-not ('PearlPilot.HeadingLabel' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -WarningAction SilentlyContinue -TypeDefinition @'
using System.Windows.Forms;
namespace PearlPilot {
    // Label.OnTextChanged requests preferred-size layout even for docked values.
    // A fixed metric owns its painting and never resizes when its digits change.
    public sealed class MetricLabel : Control {
        public MetricLabel() {
            SetStyle(ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer |
                ControlStyles.AllPaintingInWmPaint | ControlStyles.ResizeRedraw | ControlStyles.Opaque, true);
            TabStop = false;
            AccessibleRole = AccessibleRole.StaticText;
        }
        protected override void OnTextChanged(System.EventArgs e) {
            base.OnTextChanged(e);
            Invalidate();
        }
        protected override void OnPaintBackground(PaintEventArgs e) { }
        protected override void OnPaint(PaintEventArgs e) {
            using (var brush = new System.Drawing.SolidBrush(BackColor)) {
                e.Graphics.FillRectangle(brush, ClientRectangle);
            }
            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, ForeColor,
                TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine |
                TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
            base.OnPaint(e);
        }
    }
    public sealed class HeadingLabel : Label {
        public HeadingLabel() {
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.ResizeRedraw, true);
        }
        protected override void OnPaint(PaintEventArgs e) {
            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, ForeColor,
                TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter);
        }
    }
}
'@
    }
}

function Set-PPRoundedControl {
    param($Control, [int]$Radius=12)
    $apply={
        if ($Control.Width -lt $Radius*2 -or $Control.Height -lt $Radius*2) { return }
        $path=New-Object Drawing.Drawing2D.GraphicsPath
        try {
            $diameter=$Radius*2
            $path.AddArc(0,0,$diameter,$diameter,180,90)
            $path.AddArc(($Control.Width-$diameter-1),0,$diameter,$diameter,270,90)
            $path.AddArc(($Control.Width-$diameter-1),($Control.Height-$diameter-1),$diameter,$diameter,0,90)
            $path.AddArc(0,($Control.Height-$diameter-1),$diameter,$diameter,90,90)
            $path.CloseFigure()
            $old=$Control.Region
            $Control.Region=New-Object Drawing.Region($path)
            if ($old) { $old.Dispose() }
        } finally { $path.Dispose() }
    }.GetNewClosure()
    $Control.Add_SizeChanged($apply)
    & $apply
}

function New-PPChartHeading {
    param([string]$Title, [string]$Caption)
    $heading=New-PPMenuGrid 1 @(28,22)
    $heading.Margin=New-Object Windows.Forms.Padding(0)
    $titleLabel=New-PPMenuLabel $Title 15 'Text' -Bold -Tight
    $titleLabel.Dock='Fill'
    $captionLabel=New-PPMenuLabel $Caption 9 'Muted' -Tight
    $captionLabel.Dock='Fill'
    $heading.Controls.Add($titleLabel,0,0); $heading.Controls.Add($captionLabel,0,1)
    $heading
}

function Set-PPChartGeometry {
    param($Chart)
    $Chart.Margin=New-Object Windows.Forms.Padding(0)
    $area=$Chart.ChartAreas[0]
    $area.Position=New-Object Windows.Forms.DataVisualization.Charting.ElementPosition(0,0,100,100)
    $area.InnerPlotPosition=New-Object Windows.Forms.DataVisualization.Charting.ElementPosition(10,8,72,78)
    $area.BackColor=$script:menuColors.Surface
    foreach ($axis in @($area.AxisX,$area.AxisY)) {
        $axis.IsLabelAutoFit=$false
        $axis.LabelStyle.Font=New-Object Drawing.Font('Segoe UI',8)
        $axis.Title=''
        $axis.MajorGrid.LineColor=$script:menuColors.Hover
    }
}

function New-PPInlineMetric {
    param([string]$Title, [string]$Hint)
    $grid=New-PPMenuGrid 1 @(18,32,20)
    $grid.Margin=New-Object Windows.Forms.Padding(0)
    $caption=New-PPMenuLabel $Title 9 'Muted' -Tight
    Initialize-PPHeadingLabel
    $value=New-Object PearlPilot.MetricLabel
    $value.Text='—'; $value.Font=New-Object Drawing.Font('Segoe UI Semibold',21)
    $value.ForeColor=$script:menuColors.Text; $value.BackColor=$script:menuColors.Surface
    $value.Margin=New-Object Windows.Forms.Padding(0)
    $detail=New-PPMenuLabel $Hint 8 'Muted' -Tight
    foreach ($label in @($caption,$value,$detail)) { $label.Dock='Fill' }
    $caption.AutoEllipsis=$detail.AutoEllipsis=$true
    $grid.Controls.Add($caption,0,0); $grid.Controls.Add($value,0,1); $grid.Controls.Add($detail,0,2)
    [pscustomobject]@{Card=$grid;Value=$value;Hint=$detail}
}

function New-PPReadout {
    $panel=New-Object Windows.Forms.Panel
    $panel.Dock='Fill'
    $panel.Margin=New-Object Windows.Forms.Padding(0)
    # Overview text is a bounded readout, not a nested scrolling document.
    # AutoEllipsis keeps lengthy errors within the available space and exposes
    # their complete text in the label's standard Windows tooltip.
    $label=New-PPMenuLabel '' 9 'Muted'
    $label.Dock='Fill'; $label.AutoEllipsis=$true
    $panel.Controls.Add($label)
    [pscustomobject]@{Host=$panel;Text=$label}
}

function Add-PPMiningChart {
    param($Page, [switch]$Embedded)
    Add-Type -AssemblyName System.Windows.Forms.DataVisualization
    $grid=New-PPMenuGrid 1 @(56,0,52)
    $grid.Padding=New-Object Windows.Forms.Padding(16,14,16,12)
    $grid.BackColor=$script:menuColors.Surface
    Set-PPRoundedControl $grid 14
    $Page.Controls.Add($grid)
    $heading=New-PPChartHeading 'Mining' 'Hashrate · last 5 minutes'
    $grid.Controls.Add($heading,0,0)
    if ($Embedded) {
        $grid.Padding=New-Object Windows.Forms.Padding(0)
        $grid.RowStyles[0].Height=0; $heading.Visible=$false; $grid.RowStyles[2].Height=26
    }
    $plot=[pscustomobject]@{ Chart=$null; Detail=$null; Revision=-1; LastPlotUtc=[DateTime]::MinValue; ShareRateHint=$null }
    $chart=New-Object Windows.Forms.DataVisualization.Charting.Chart
    $chart.Dock='Fill'; $chart.Margin=New-Object Windows.Forms.Padding(0,8,0,0)
    $chart.BackColor=$script:menuColors.Surface
    [Windows.Forms.Control].GetProperty('DoubleBuffered',[Reflection.BindingFlags]'Instance,NonPublic').SetValue($chart,$true,$null)
    $area=New-Object Windows.Forms.DataVisualization.Charting.ChartArea('Activity')
    $area.BackColor=$script:menuColors.Surface
    foreach ($axis in @($area.AxisX,$area.AxisY)) {
        $axis.LineColor=$axis.MajorTickMark.LineColor=$script:menuColors.Border
        $axis.LabelStyle.ForeColor=$axis.TitleForeColor=$script:menuColors.Muted
        $axis.LabelStyle.Font=New-Object Drawing.Font('Segoe UI',9)
        $axis.MajorGrid.LineColor=$script:menuColors.Hover
    }
    $area.AxisX.MajorGrid.Enabled=$false
    $area.AxisX.LabelStyle.Format='HH:mm'; $area.AxisX.Interval=1; $area.AxisX.IntervalType='Minutes'
    $area.AxisY.Minimum=0; $area.AxisY.IsStartedFromZero=$false
    $chart.ChartAreas.Add($area)
    $series=New-Object Windows.Forms.DataVisualization.Charting.Series('Activity')
    $series.ChartType='Line'; $series.BorderWidth=2; $series.Color=$script:menuColors.Accent
    $series.XValueType='DateTime'; $series.IsVisibleInLegend=$false
    $series.EmptyPointStyle.Color=[Drawing.Color]::Transparent
    $series.ToolTip='#VALX{HH:mm:ss}: #VALY{0.0} TH/s'
    $series.Font=New-Object Drawing.Font('Segoe UI',9)
    $chart.Series.Add($series); $grid.Controls.Add($chart,0,1); $plot.Chart=$chart
    Set-PPChartGeometry $chart
    $footer=New-PPMenuGrid 1 @(26,26)
    $detail=New-PPMenuLabel 'Hashrate (TH/s) · last 5 minutes' 9 'Muted'
    $detail.Dock='Fill'; $detail.AutoEllipsis=$true
    $detail.TextAlign='MiddleLeft'
    $footer.Controls.Add($detail,0,0)
    $explanation=New-PPMenuLabel 'Gaps indicate pauses, missing readings, or a miner restart.' 9 'Muted'
    $explanation.Dock='Fill'; $explanation.TextAlign='MiddleLeft'; $explanation.AutoEllipsis=$true
    $footer.Controls.Add($explanation,0,1)
    if ($Embedded) { $explanation.Visible=$false; $footer.RowStyles[1].Height=0 }
    $grid.Controls.Add($footer,0,2); $plot.Detail=$detail
    $plot
}

function Update-PPMiningChart {
    param($Page, $History, [DateTime]$NowUtc=[DateTime]::UtcNow)
    Set-PPMenuText $Page.Detail 'Hashrate (TH/s) · last 5 minutes'
    if ($Page.ShareRateHint) {
        $rate=if (Test-PPFreshTimestamp $History.ShareRateUpdatedUtc 15 $NowUtc) {$History.ShareRatePerMinute} else {$null}
        $hint=if ($null -ne $rate) {'{0:N1} /min · 5-min average' -f $rate} elseif (Test-PPFreshTimestamp $History.ShareRateUpdatedUtc 15 $NowUtc) {'5-min average warming up'} else {'5-min average: —'}
        Set-PPMenuText $Page.ShareRateHint $hint
    }
    if ($Page.Revision -eq $History.Revision -and ($NowUtc-$Page.LastPlotUtc).TotalSeconds -lt 10) { return }
    $Page.Revision=$History.Revision; $Page.LastPlotUtc=$NowUtc
    $chart=$Page.Chart; $series=$chart.Series[0]
    $series.Points.SuspendUpdates()
    try {
        $series.Points.Clear()
        $area=$chart.ChartAreas[0]
        $area.AxisX.Minimum=$NowUtc.AddMinutes(-5).ToLocalTime().ToOADate()
        $area.AxisX.Maximum=$NowUtc.ToLocalTime().ToOADate()
        $area.AxisY.Title=''
        $area.AxisY.LabelStyle.Format='0.#'
        $minimum=[double]::MaxValue; $maximum=0.0; $count=0
        $previous=$null; $latest=$null
        foreach ($sample in $History.Samples) {
            if ($sample.At -lt $NowUtc.AddMinutes(-5)) { continue }
            if ($previous -and ($sample.At-$previous.At).TotalSeconds -gt 15) {
                $gap=$series.Points.AddXY($previous.At.AddSeconds(10).ToLocalTime().ToOADate(),0)
                $series.Points[$gap].IsEmpty=$true
            }
            $value=$sample.HashrateTHs
            if ($null -ne $value -and -not $sample.Reset) {$minimum=[Math]::Min($minimum,[double]$value);$maximum=[Math]::Max($maximum,[double]$value);$count++}
            $point=$series.Points.AddXY($sample.At.ToLocalTime().ToOADate(),[double]$value)
            if ($null -eq $value -or $sample.Reset) {$series.Points[$point].IsEmpty=$true; $latest=$null} else {$latest=$series.Points[$point]}
            $previous=$sample
        }
        if ($latest -and $previous -and ($NowUtc-$previous.At).TotalSeconds -le 15) {
            $latest.Label='{0:N1} TH/s' -f $latest.YValues[0]
            $latest.LabelForeColor=$script:menuColors.Accent
            $latest.LabelBackColor=$script:menuColors.Surface
            $latest.MarkerStyle='Circle'; $latest.MarkerSize=6
            $latest.SetCustomProperty('LabelStyle','Right')
        }
        if ($count) {
            # Preserve real drops, including zero, but avoid a permanent zero
            # baseline or magnifying tiny fluctuations in a steady session.
            $center=($minimum+$maximum)/2
            $span=[Math]::Max(1,[Math]::Max(($maximum-$minimum)*1.2,$center*0.1))
            $low=[Math]::Max(0,$center-$span/2);$high=$center+$span/2
            $magnitude=[Math]::Pow(10,[Math]::Floor([Math]::Log10($span/4)))
            $normalized=$span/4/$magnitude
            $unit=if ($normalized -lt 1.5) {1} elseif ($normalized -lt 3) {2} elseif ($normalized -lt 7.5) {5} else {10}
            $step=[Math]::Max(0.1,$unit*$magnitude)
            $area.AxisY.Minimum=[Math]::Floor($low/$step)*$step
            $area.AxisY.Maximum=[Math]::Ceiling($high/$step)*$step
            $area.AxisY.Interval=$step
        } else {$area.AxisY.Minimum=0;$area.AxisY.Maximum=1;$area.AxisY.Interval=1}
    } finally { $series.Points.ResumeUpdates() }
}
