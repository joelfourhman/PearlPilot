# Native dashboard presentation helpers. Mining and telemetry collection stay outside the UI.
function Initialize-PPHeadingLabel {
    if (-not ('PearlPilot.HeadingLabel' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -WarningAction SilentlyContinue -TypeDefinition @'
using System.Windows.Forms;
namespace PearlPilot {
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
    $area.InnerPlotPosition=New-Object Windows.Forms.DataVisualization.Charting.ElementPosition(13,8,84,80)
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
    $value=New-PPMenuLabel '—' 21 'Text' -Bold -Tight
    $detail=New-PPMenuLabel $Hint 8 'Muted' -Tight
    foreach ($label in @($caption,$value,$detail)) { $label.Dock='Fill'; $label.AutoEllipsis=$true }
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
    $heading=New-PPChartHeading 'Mining' 'Accepted shares · last 15 minutes'
    $grid.Controls.Add($heading,0,0)
    if ($Embedded) {
        $grid.Padding=New-Object Windows.Forms.Padding(0)
        $grid.RowStyles[0].Height=0; $heading.Visible=$false; $grid.RowStyles[2].Height=26
    }
    $plot=[pscustomobject]@{ Chart=$null; Detail=$null; Revision=-1; LastPlotUtc=[DateTime]::MinValue }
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
    $area.AxisX.LabelStyle.Format='HH:mm'; $area.AxisX.Interval=5; $area.AxisX.IntervalType='Minutes'
    $area.AxisY.Minimum=0; $area.AxisY.IsStartedFromZero=$true
    $chart.ChartAreas.Add($area)
    $series=New-Object Windows.Forms.DataVisualization.Charting.Series('Activity')
    $series.ChartType='StepLine'; $series.BorderWidth=3; $series.Color=$script:menuColors.Accent
    $series.XValueType='DateTime'; $series.IsVisibleInLegend=$false
    $series.EmptyPointStyle.Color=[Drawing.Color]::Transparent
    $series.ToolTip='#VALX{HH:mm:ss}: #VALY{0.####}'
    $chart.Series.Add($series); $grid.Controls.Add($chart,0,1); $plot.Chart=$chart
    Set-PPChartGeometry $chart
    $footer=New-PPMenuGrid 1 @(26,26)
    $detail=New-PPMenuLabel 'Accepted shares · current miner session' 9 'Muted'
    $detail.Dock='Fill'; $detail.AutoEllipsis=$true
    $detail.TextAlign='MiddleLeft'
    $footer.Controls.Add($detail,0,0)
    $explanation=New-PPMenuLabel 'Gaps indicate missing readings or a miner restart.' 9 'Muted'
    $explanation.Dock='Fill'; $explanation.TextAlign='MiddleLeft'; $explanation.AutoEllipsis=$true
    $footer.Controls.Add($explanation,0,1)
    if ($Embedded) { $explanation.Visible=$false; $footer.RowStyles[1].Height=0 }
    $grid.Controls.Add($footer,0,2); $plot.Detail=$detail
    $plot
}

function Update-PPMiningChart {
    param($Page, $History, [DateTime]$NowUtc=[DateTime]::UtcNow)
    Set-PPMenuText $Page.Detail 'Accepted shares · current miner session'
    if ($Page.Revision -eq $History.Revision -and ($NowUtc-$Page.LastPlotUtc).TotalSeconds -lt 10) { return }
    $Page.Revision=$History.Revision; $Page.LastPlotUtc=$NowUtc
    $chart=$Page.Chart; $series=$chart.Series[0]
    $series.Points.SuspendUpdates()
    try {
        $series.Points.Clear()
        $area=$chart.ChartAreas[0]
        $area.AxisX.Minimum=$NowUtc.AddMinutes(-15).ToLocalTime().ToOADate()
        $area.AxisX.Maximum=$NowUtc.ToLocalTime().ToOADate()
        $area.AxisY.Title=''
        $area.AxisY.LabelStyle.Format='0'
        $maximum=1.0
        foreach ($sample in $History.Samples) {
            if ($sample.At -lt $NowUtc.AddMinutes(-15)) { continue }
            $value=$sample.Accepted
            if ($null -ne $value) { $maximum=[Math]::Max($maximum,[double]$value) }
            $point=$series.Points.AddXY($sample.At.ToLocalTime().ToOADate(),[double]$value)
            if ($null -eq $value -or $sample.Reset) { $series.Points[$point].IsEmpty=$true }
        }
        $step=[Math]::Max(1,[Math]::Ceiling($maximum/4))
        $area.AxisY.Interval=$step
        $area.AxisY.Maximum=[Math]::Ceiling($maximum*1.1/$step)*$step
    } finally { $series.Points.ResumeUpdates() }
}
