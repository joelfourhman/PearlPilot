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
    $recovery=Get-PPRecoveryDetail $Snapshot $NowUtc
    if ($recovery) {$statusText=$recovery}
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
    if ($devices.Count -gt 1) {$activity += ('{0} GPUs · see Performance' -f $devices.Count)}
    elseif ($null -ne $usage) { $activity += '{0:N0}% utilization' -f $usage }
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
