# Use only completed measurements. Excluded points never set the reference speed.
function Get-PPTuningComparisonRows {
    param($Report)
    if (-not $Report) {return}
    $results=@($Report.Results | Sort-Object {$_.Profile.Watts} | Select-Object -First 6)
    $usable=@($results | Where-Object {$_.Stable -and $_.AverageHashrate -gt 0 -and $_.AveragePowerWatts -gt 0 -and $_.HashesPerWatt -gt 0})
    $best=if ($usable.Count) {($usable | Measure-Object AverageHashrate -Maximum).Maximum}
    $choice=if ($Report.Status -eq 'Completed' -and -not $Report.RestorationPending) {$Report.Recommendation}
    foreach ($result in $results) {
        $cap=$result.Profile.Watts
        $fraction=if ($usable -contains $result) {$result.AverageHashrate/$best}
        $label=if ($null -eq $fraction) {'Excluded'}
            elseif ($choice -and $choice.BalancedWatts -eq $cap) {'Balanced'}
            elseif ($choice -and $choice.FastestWatts -eq $cap) {'Fastest'}
            elseif ($choice -and $choice.EfficientWatts -eq $cap) {'Efficient'}
            else {'Stable'}
        $draw=if ($null -ne $result.AveragePowerWatts) {'{0:N1}' -f $result.AveragePowerWatts} else {'—'}
        $rate=if ($null -ne $result.AverageHashrate) {'{0:N1}' -f ($result.AverageHashrate/1e12)} else {'—'}
        $efficiency=if ($null -ne $result.HashesPerWatt) {'{0:N3}' -f ($result.HashesPerWatt/1e12)} else {'—'}
        $percent=if ($null -ne $fraction) {'{0:N1}%' -f (100*$fraction)} else {'—'}
        [pscustomobject]@{Cells=@(('{0:0.###}' -f $cap),$draw,$rate,$efficiency,$percent,$label);Fraction=$fraction;Label=$label}
    }
}

function New-PPTuningComparison {
    param($DetailsCard)
    # Keep the diagnostics scroll area beside the chart even in the smallest window.
    $grid=New-PPMenuGrid 2 @(0)
    $grid.ColumnStyles[0].Width=0
    $card=New-PPMenuGrid 1 @(28,0)
    $card.BackColor=$script:menuColors.Surface
    $card.Padding=New-Object Windows.Forms.Padding(12,10,12,10)
    $card.Margin=New-Object Windows.Forms.Padding(0,0,10,0)
    $heading=New-PPMenuLabel 'Power comparison' 12 'Text' -Bold
    $heading.Dock='Fill'
    $card.Controls.Add($heading,0,0)
    $plot=New-Object Windows.Forms.Panel
    $plot.Dock='Fill'; $plot.Margin=New-Object Windows.Forms.Padding(0)
    $plot.Font=New-Object Drawing.Font('Segoe UI',9)
    $plot.AccessibleName='Power comparison by mining cap'
    $plot.AccessibleRole='Chart'
    $buffered=[Windows.Forms.Control].GetProperty('DoubleBuffered',[Reflection.BindingFlags]'Instance,NonPublic')
    $buffered.SetValue($plot,$true,$null)
    $card.Controls.Add($plot,0,1)
    $card.Visible=$false
    $grid.Controls.Add($card,0,0)
    $grid.Controls.Add($DetailsCard,1,0)
    $chart=[pscustomobject]@{Grid=$grid;Card=$card;Plot=$plot;Rows=@();Signature=''}
    $colors=$script:menuColors
    $flags=[Windows.Forms.TextFormatFlags]'SingleLine,VerticalCenter,NoPadding,NoPrefix,EndEllipsis'
    $plot.Add_SizeChanged({$this.Invalidate()})
    $plot.Add_Paint({
        param($sender,$eventArgs)
        $rows=$chart.Rows
        if (-not $rows.Count -or $sender.Width -lt 200 -or $sender.Height -lt 30) {return}
        $g=$eventArgs.Graphics
        $width=$sender.ClientSize.Width
        $height=[int][Math]::Min(40,[Math]::Floor($sender.ClientSize.Height/($rows.Count+1)))
        $starts=@(0,0.125,0.26,0.39,0.53,0.85,1 | ForEach-Object {[int]($_*$width)})
        $brush=New-Object Drawing.SolidBrush($colors.Border)
        try {
            for ($index=0;$index -le $rows.Count;$index++) {
                $top=$index*$height
                $textColor=$colors.Muted
                $cells=@('Cap (W)','Draw (W)','TH/s','TH/s/W','Of best stable rate','Result')
                if ($index -gt 0) {
                    $row=$rows[$index-1]
                    $cells=$row.Cells
                    $textColor=$colors.Text
                    if ($row.Label -eq 'Balanced') {
                        $brush.Color=$colors.AccentSoft
                        $g.FillRectangle($brush,0,$top,$width,$height)
                        $textColor=$colors.Accent
                    } elseif ($row.Label -eq 'Excluded') {$textColor=$colors.Warning}
                    if ($null -ne $row.Fraction) {
                        $barWidth=$starts[5]-$starts[4]-65
                        $y=$top+[int](($height-7)/2)
                        $brush.Color=$colors.Border
                        $g.FillRectangle($brush,$starts[4],$y,$barWidth,7)
                        $brush.Color=if ($row.Label -eq 'Balanced') {$colors.Accent} else {$colors.RailMuted}
                        $g.FillRectangle($brush,$starts[4],$y,[int]($barWidth*$row.Fraction),7)
                    }
                }
                for ($col=0;$col -lt $cells.Count;$col++) {
                    $left=$starts[$col]+3
                    if ($col -eq 4 -and $index -gt 0) {$left=$starts[5]-57}
                    $bounds=New-Object Drawing.Rectangle($left,$top,($starts[$col+1]-$left-3),$height)
                    [Windows.Forms.TextRenderer]::DrawText($g,$cells[$col],$sender.Font,$bounds,$textColor,$flags)
                }
            }
        } finally {$brush.Dispose()}
    }.GetNewClosure())
    $chart
}

function Update-PPTuningComparison {
    param($Chart,$Report)
    if (-not $Chart) {return}
    try {$rows=@(Get-PPTuningComparisonRows $Report)} catch {$rows=@()}
    $description=($rows | ForEach-Object {'{0} W cap, {1} W draw, {2} TH/s, {3} TH/s/W, {4} of best, {5}' -f $_.Cells}) -join [Environment]::NewLine
    if ($description -ceq $Chart.Signature) {return}
    $Chart.Signature=$description
    $Chart.Plot.AccessibleDescription=$description
    $Chart.Rows=$rows
    $Chart.Grid.ColumnStyles[0].Width=if ($rows.Count) {62} else {0}
    $Chart.Grid.ColumnStyles[1].Width=if ($rows.Count) {38} else {100}
    $Chart.Card.Visible=[bool]$rows.Count
    $Chart.Plot.Invalidate()
}
