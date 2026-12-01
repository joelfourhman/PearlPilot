Test-Case 'Mining charts preserve gaps and miner-session resets' {
    $now=[DateTime]::UtcNow
    $history=New-PPMiningHistory
    $backend=[pscustomobject]@{UpdatedUtc=$now.ToString('o');State='MINING';Telemetry=[pscustomobject]@{Accepted=4}}
    Update-PPMiningHistory $history $backend 'test' $now
    Update-PPMiningHistory $history $backend 'test' $now
    Assert-True ($history.Samples.Count -eq 1)
    $backend.UpdatedUtc=$now.AddSeconds(2).ToString('o'); $backend.Telemetry.Accepted=1
    Update-PPMiningHistory $history $backend 'test' $now.AddSeconds(2)
    Assert-True ($history.Samples[1].Reset)
    $backend.UpdatedUtc=$now.AddSeconds(3).ToString('o')
    Update-PPMiningHistory $history $backend 'test' $now.AddSeconds(30)
    Assert-True ($null -eq $history.Samples[2].Accepted)
    Update-PPMiningHistory $history $backend 'different-account' $now.AddSeconds(31)
    Assert-True ($history.Samples.Count -eq 1 -and $null -eq $history.LastAccepted)
}

Test-Case 'Shares per minute excludes existing totals and waits for a full rolling five minutes' {
    $now=[DateTime]::UtcNow; $history=New-PPMiningHistory
    $snapshot=[pscustomobject]@{UpdatedUtc='';State='MINING';Telemetry=[pscustomobject]@{Accepted=0}}
    for ($i=0;$i -le 60;$i++) {
        $at=$now.AddSeconds(10*$i);$snapshot.UpdatedUtc=$at.ToString('o');$snapshot.Telemetry.Accepted=10000+3*$i
        Update-PPMiningHistory $history $snapshot 'test' $at
        $latest=$history.Samples[$history.Samples.Count-1]
        if ($i -lt 30) {Assert-True ($null -eq $latest.SharesPerMinute)} else {Assert-True ($latest.SharesPerMinute -eq 18)}
    }
}
Test-Case 'Steady accepted counter produces a real zero rate after five minutes' {
    $now=[DateTime]::UtcNow; $history=New-PPMiningHistory
    foreach ($offset in (0..30 | ForEach-Object {$_*10})) {
        $at=$now.AddSeconds($offset)
        Update-PPMiningHistory $history ([pscustomobject]@{UpdatedUtc=$at.ToString('o');State='MINING';Telemetry=[pscustomobject]@{Accepted=700}}) 'test' $at
    }
    Assert-True ($history.Samples[30].SharesPerMinute -eq 0)
}
Test-Case 'Irregular share polling interpolates the five-minute boundary and reports shares per minute' {
    $now=[DateTime]::UtcNow; $history=New-PPMiningHistory
    foreach ($offset in (@(0..29 | ForEach-Object {$_*10})+@(301))) {
        $at=$now.AddSeconds($offset)
        Update-PPMiningHistory $history ([pscustomobject]@{UpdatedUtc=$at.ToString('o');State='MINING';Telemetry=[pscustomobject]@{Accepted=(100+2*$offset)}}) 'test' $at
    }
    Assert-True ($history.Samples[30].SharesPerMinute -eq 120 -and $history.ShareRatePerMinute -eq 120)
}
Test-Case 'Expired repeated timestamps create one gap and require a fresh rate window' {
    $now=[DateTime]::UtcNow; $history=New-PPMiningHistory
    $snapshot=[pscustomobject]@{UpdatedUtc='';State='MINING';Telemetry=[pscustomobject]@{Accepted=0}}
    foreach ($offset in @(0,10,20,30,40,50,60)) {
        $at=$now.AddSeconds($offset);$snapshot.UpdatedUtc=$at.ToString('o');$snapshot.Telemetry.Accepted=$offset
        Update-PPMiningHistory $history $snapshot 'test' $at
    }
    Update-PPMiningHistory $history $snapshot 'test' $now.AddSeconds(76)
    Update-PPMiningHistory $history $snapshot 'test' $now.AddSeconds(77)
    Assert-True ($history.Samples.Count -eq 8 -and $null -eq $history.Samples[7].SharesPerMinute)
    $snapshot.UpdatedUtc=$now.AddSeconds(80).ToString('o');$snapshot.Telemetry.Accepted=90
    Update-PPMiningHistory $history $snapshot 'test' $now.AddSeconds(80)
    Assert-True ($null -eq $history.Samples[8].SharesPerMinute)
}
Test-Case 'A miner uptime reset breaks the rate even when the new accepted total is higher' {
    $now=[DateTime]::UtcNow; $history=New-PPMiningHistory
    $snapshot=[pscustomobject]@{UpdatedUtc='';State='MINING';Telemetry=[pscustomobject]@{Accepted=0;MinerUptimeSeconds=0}}
    foreach ($offset in @(0,10,20,30,40,50,60,70)) {
        $at=$now.AddSeconds($offset);$snapshot.UpdatedUtc=$at.ToString('o')
        $snapshot.Telemetry.Accepted=if($offset -eq 70){1000}else{$offset}
        $snapshot.Telemetry.MinerUptimeSeconds=if($offset -eq 70){1}else{100+$offset}
        Update-PPMiningHistory $history $snapshot 'test' $at
    }
    Assert-True ($history.Samples[7].Reset -and $null -eq $history.Samples[7].SharesPerMinute)
}
Test-Case 'A telemetry gap or pause cannot bridge accepted counters into a share rate' {
    $now=[DateTime]::UtcNow
    foreach ($pause in @($false,$true)) {
        $history=New-PPMiningHistory
        foreach ($offset in @(0,10,20,30,40,50,60,90)) {
            $at=$now.AddSeconds($offset)
            $state=if ($pause -and $offset -eq 60) {'PAUSED'} else {'MINING'}
            Update-PPMiningHistory $history ([pscustomobject]@{UpdatedUtc=$at.ToString('o');State=$state;Telemetry=[pscustomobject]@{Accepted=$offset}}) 'test' $at
        }
        Assert-True ($null -eq $history.Samples[$history.Samples.Count-1].SharesPerMinute)
    }
}

Test-Case 'Sidebar-free dashboard renders two main charts and top-level Settings at supported sizes' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\dashboard-'+[guid]::NewGuid().ToString('N')))
    $appRoot=$root; $iconPath=Join-Path $root 'Assets\PearlPilot.ico'
    $script:configuration=Get-PPConfiguration -DataRoot $dataRoot
    $script:menuWindow=$null
    function Publish-PPIntent { throw 'Dashboard preview must not publish mining intents.' }
    function Stop-PPManagedMiner { throw 'Dashboard preview must not control mining.' }
    function Show-PPTrayError { param($Action,$Exception) throw $Exception }
    try {
        Show-PPMenu -Offscreen
        $window=$script:menuWindow
        $stats=$window.Statistics
        Assert-True ($window.Form.Controls[0].ColumnCount -eq 1) 'The permanent sidebar must be removed.'
        Assert-True ($window.Navigation.ContainsKey('History') -and $window.Navigation.History.Parent.RowCount -eq 1)
        Assert-True ($stats.Sections.Controls.Count -eq 2 -and $stats.Performance.Parent -eq $stats.Mining.Parent)
        Assert-True ($stats.GpuNotes.Visible -and $stats.SessionNotes.Visible)
        $drawerButtons=@(Get-TestMenuControls $window.Form | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Session details' })
        Assert-True ($drawerButtons.Count -eq 0) 'Information should be inline without a Session details button.'
        Assert-True ($window.Navigation.Count -eq 2) 'Settings and Activity should share one destination.'
        $branding=@(Get-TestMenuControls $window.Form | Where-Object { $_ -is [Windows.Forms.PictureBox] -or ($_.Text -eq 'PearlPilot' -and $_ -is [Windows.Forms.Label]) })
        Assert-True ($branding.Count -eq 0) 'The window title is sufficient branding.'
        Assert-True ($stats.Title.Parent -eq $window.Toolbar) 'The title belongs on the same header row as navigation.'
        $now=[DateTime]::UtcNow
        $gpu=[pscustomobject]@{Available=$true;TemperatureC=64;UpdatedUtc=$now.ToString('o');Gpus=@([pscustomobject]@{Name='Preview GPU';Utilization=92;PowerWatts=250})}
        $backend=[pscustomobject]@{UpdatedUtc=$now.ToString('o');State='MINING';Installed=[pscustomobject]@{Version='0.52.3'};Available=[pscustomobject]@{Version='0.52.3'};Error=$null;Operation=$null;
            Telemetry=[pscustomobject]@{Hashrate=400e12;Accepted=120;PoolConnected=$true;Rejected=0;Stale=0;MinerUptimeSeconds=3600;ContainerUptimeSeconds=3725;RecentErrors=@()}}
        $heat=New-PPThermalState
        $heat.Warning='Normal'; $heat.PeakTemperatureC=68
        $temperatures=New-PPTemperatureHistory; $mining=New-PPMiningHistory
        for ($seconds=-840; $seconds -le 0; $seconds+=10) {
            $at=$now.AddSeconds($seconds)
            $gpu.UpdatedUtc=$at.ToString('o'); $gpu.TemperatureC=64+3*[Math]::Sin($seconds/80)
            $backend.UpdatedUtc=$at.ToString('o'); $backend.Telemetry.Accepted=[int](($seconds+840)/7); $backend.Telemetry.Hashrate=(400+20*[Math]::Sin($seconds/60))*1e12
            Update-PPTemperatureHistory $temperatures $gpu '0' 0 0 $at
            Update-PPMiningHistory $mining $backend 'preview' $at
        }
        Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now
        $stats.MineButton.Text='Stop mining'
        Update-PPHistoryPage $stats.TemperaturePlot $temperatures $gpu 82 $now -ThermalState $heat
        Update-PPMiningChart $stats.MiningPlot $mining $now
        Assert-True ($stats.MiningPlot.Detail.Text -eq 'Hashrate (TH/s) · last 5 minutes')
        $points=@($stats.MiningPlot.Chart.Series[0].Points | Where-Object {-not $_.IsEmpty})
        Assert-True ($points.Count -gt 0 -and @($points | Where-Object {$_.YValues[0] -lt 380 -or $_.YValues[0] -gt 420}).Count -eq 0) 'The plotted values must be hashrate in TH/s.'

        Assert-True ($stats.Shares.Hint.Text -match '/min · 5-min average')
        Assert-True ($stats.Session.PoolConnected.Text -eq 'Connected' -and $stats.Session.Count -eq 1)
        $technicalLabels=@(Get-TestMenuControls $stats.Mining | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -match 'Rejected shares|Stale shares|Miner uptime|Container uptime|Last share|Installed WildRig' })
        Assert-True ($technicalLabels.Count -eq 0 -and $stats.SessionNotes.Text -eq '') 'Mining must show essentials without technical rows or version notes.'
        $metricChanges=[pscustomobject]@{Count=0}
        $stats.Hashrate.Value.Add_TextChanged({ $metricChanges.Count++ }.GetNewClosure())
        foreach ($offset in @(1,2,3)) { Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now.AddSeconds($offset) }
        Assert-True ($metricChanges.Count -eq 0) 'Identical polling results must not rewrite hashrate.'
        $styleMethod=[Windows.Forms.Control].GetMethod('GetStyle',[Reflection.BindingFlags]'Instance,NonPublic')
        Assert-True ($styleMethod.Invoke($stats.Hashrate.Value,@([Windows.Forms.ControlStyles]::OptimizedDoubleBuffer))) 'Live metrics must buffer background and text painting together.'
        # Exercise changing values, not only repeated identical snapshots: Label
        # used to invalidate and relayout the metric's parent on each new sample.
        $metricParent=$stats.Hashrate.Value.Parent
        $metricEvents=[pscustomobject]@{Layouts=0;Invalidations=0}
        $onLayout={ $metricEvents.Layouts++ }.GetNewClosure()
        $onInvalidated={ $metricEvents.Invalidations++ }.GetNewClosure()
        $metricParent.Add_Layout($onLayout); $metricParent.Add_Invalidated($onInvalidated)
        $metricBounds=$stats.Hashrate.Value.Bounds
        try {
            foreach ($rate in @(9.9e12,99.9e12,431.4e12,1000.1e12)) {
                $backend.Telemetry.Hashrate=$rate
                Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now
                [Windows.Forms.Application]::DoEvents()
                Assert-True ($stats.Hashrate.Value.Text -eq ('{0:N1} TH/s' -f ($rate/1e12))) 'Every new hashrate must still be displayed.'
                Assert-True ($stats.Hashrate.Value.Bounds -eq $metricBounds) 'Changing digit widths must not resize the metric.'
            }
            Assert-True ($metricEvents.Layouts -eq 0 -and $metricEvents.Invalidations -eq 0) 'New hashrate samples must not relayout or erase the parent panel.'
        } finally {
            $metricParent.Remove_Layout($onLayout); $metricParent.Remove_Invalidated($onInvalidated)
        }
        $backend.Telemetry.Hashrate=400e12
        Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now
        $changes=[pscustomobject]@{Count=0}
        $stats.TemperaturePlot.Freshness.Add_TextChanged({ $changes.Count++ }.GetNewClosure())
        foreach ($offset in @(1,2,3)) { Update-PPHistoryPage $stats.TemperaturePlot $temperatures $gpu 82 $now.AddSeconds($offset) -ThermalState $heat }
        Assert-True ($changes.Count -eq 0) 'The footer must not be assigned two different values per refresh.'
        Assert-True ($stats.TemperaturePlot.Freshness.Text -notmatch 'GPU') 'The redundant GPU footer label should be removed.'
        Assert-True ($window.Form.ClientSize.Height -le 600) 'Overview should open at a compact height.'
        $previousChartHeight=0;$previousPageHeight=0
        foreach ($size in @((New-Object Drawing.Size(940,600)),(New-Object Drawing.Size(940,700)),(New-Object Drawing.Size(1180,800)),(New-Object Drawing.Size(1800,1100)))) {
            $window.Form.ClientSize=$size
            [Windows.Forms.Application]::DoEvents()
            Assert-False $window.Pages.Statistics.VerticalScroll.Visible "Unified dashboard scrollbar: client $($window.Pages.Statistics.ClientSize); content $($stats.Heading.Parent.Bounds); display $($window.Pages.Statistics.DisplayRectangle)."
            Assert-True ($stats.Title.PointToScreen([Drawing.Point]::Empty).X -eq $stats.Heading.Parent.PointToScreen([Drawing.Point]::Empty).X) 'The title and dashboard must share the same left edge.'
            Assert-True ($stats.TemperaturePlot.Chart.Width -gt 300 -and $stats.MiningPlot.Chart.Width -gt 300)
            Assert-True ($stats.TemperaturePlot.Chart.PointToScreen([Drawing.Point]::Empty).Y -eq $stats.MiningPlot.Chart.PointToScreen([Drawing.Point]::Empty).Y) 'Charts must begin at the same vertical position.'
            Assert-True ($stats.TemperaturePlot.Chart.Height -eq $stats.MiningPlot.Chart.Height) 'Chart heights must match.'
            Assert-True ($stats.TemperaturePlot.Chart.ChartAreas[0].InnerPlotPosition.ToString() -eq $stats.MiningPlot.Chart.ChartAreas[0].InnerPlotPosition.ToString()) 'Plot areas must use the same geometry.'
            Assert-True ($stats.TemperaturePlot.Chart.Height -gt 120 -and $stats.MiningPlot.Chart.Height -gt 120)
            Assert-True ($stats.Body.Bottom -eq $window.Pages.Statistics.ClientSize.Height) 'Overview must fill the available page without unused space below.'
            # Hosted desktops can clamp requested sizes to native tracking limits.
            # Compare actual page growth, not an unaccepted requested window height.
            if ($window.Pages.Statistics.ClientSize.Height -gt $previousPageHeight) {
                Assert-True ($stats.TemperaturePlot.Chart.Height -gt $previousChartHeight) 'Charts should use the extra height when the actual page grows.'
            }
            $previousChartHeight=$stats.TemperaturePlot.Chart.Height;$previousPageHeight=$window.Pages.Statistics.ClientSize.Height
            $stats.SessionNotes.Text=(@('Long diagnostic message')*100) -join "`r`n"
            $stats.GpuNotes.Text=(@('Long heat warning')*100) -join "`r`n"
            [Windows.Forms.Application]::DoEvents()
            foreach ($container in @(Get-TestMenuControls $window.Pages.Statistics | Where-Object { $_ -is [Windows.Forms.ScrollableControl] })) {
                Assert-False ($container.VerticalScroll.Visible -or $container.HorizontalScroll.Visible) 'No overview control may create a scrollbar, even for long messages.'
            }
            $stats.SessionNotes.Text=''; $stats.GpuNotes.Text=''
            Assert-False $stats.GpuReadout.Host.VerticalScroll.Visible 'Standard GPU information must fit inline.'
            Assert-False $stats.SessionReadout.Host.VerticalScroll.Visible 'Standard session information must fit inline.'
            Assert-True ($stats.GpuNotes.Text -eq '') 'Normal performance must not show thermal diagnostics.'
            $bitmap=New-Object Drawing.Bitmap($window.Form.ClientSize.Width,$window.Form.ClientSize.Height)
            try {
                $window.Form.Controls[0].DrawToBitmap($bitmap,$window.Form.ClientRectangle)
                $bitmap.Save((Join-Path $testRoot ('.test-output\dashboard-'+$size.Width+'.png')))
            } finally { $bitmap.Dispose() }
        }
        Set-PPMenuPage $window 'History'
        Assert-True ($window.Activity.Panels.Logs.Visible -and (Get-PPMenuPolicyPause $window) -eq '') 'Opening the combined view must not pause mining before preferences or tools are selected.'
        Set-PPMenuPage $window 'Settings'
        Assert-True ($window.Activity.Panels.Preferences.Visible -and (Get-PPMenuPolicyPause $window) -eq 'Settings open')
        Set-PPActivitySection $window.Activity 'Logs'
        Assert-True ($window.Activity.Panels.Logs.Visible -and (Get-PPMenuPolicyPause $window) -eq '')
        Set-PPActivitySection $window.Activity 'Tools'
        Assert-True ((Get-PPMenuPolicyPause $window) -eq 'Backend panel open')
    } finally {
        if ($script:menuWindow) { $script:menuWindow.Form.Dispose(); $script:menuWindow=$null }
        $absolute=[IO.Path]::GetFullPath($dataRoot)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) { Remove-Item -LiteralPath $absolute -Recurse -Force }
    }
}
Test-Case 'Hashrate history works without share counts and rejects stale throughput' {
    $now=[DateTime]::UtcNow;$history=New-PPMiningHistory
    $snapshot=[pscustomobject]@{UpdatedUtc=$now.ToString('o');State='MINING';Telemetry=[pscustomobject]@{Hashrate=400e12;LastHashUtc=$now.ToString('o')}}
    Update-PPMiningHistory $history $snapshot 'test' $now
    Assert-True ($history.Samples[0].HashrateTHs -eq 400 -and $null -eq $history.Samples[0].Accepted)
    $snapshot.UpdatedUtc=$now.AddSeconds(10).ToString('o');$snapshot.Telemetry.Hashrate=0
    Update-PPMiningHistory $history $snapshot 'test' $now.AddSeconds(10)
    Assert-True ($history.Samples[1].HashrateTHs -eq 0)
    $snapshot.UpdatedUtc=$now.AddSeconds(50).ToString('o');$snapshot.Telemetry.Hashrate=400e12
    Update-PPMiningHistory $history $snapshot 'test' $now.AddSeconds(50)
    Assert-True ($null -eq $history.Samples[2].HashrateTHs)
}
Test-Case 'Temperature chart keeps the cutoff in its adaptive range and shows resume only while cooling' {
    $form=New-Object Windows.Forms.Form
    try {
        $form.ClientSize=New-Object Drawing.Size(500,300)
        $hostPanel=New-Object Windows.Forms.Panel;$hostPanel.Dock='Fill';$form.Controls.Add($hostPanel)
        $page=Add-PPHistoryPage $hostPanel -Compact -Embedded
        $now=[DateTime]::UtcNow;$history=New-PPTemperatureHistory
        $gpu=[pscustomobject]@{Available=$true;TemperatureC=79;UpdatedUtc=$now.ToString('o')}
        Update-PPTemperatureHistory $history $gpu '0' 0 0 $now
        $heat=New-PPThermalState
        Update-PPHistoryPage $page $history $gpu 84 $now -ThermalState $heat
        $axis=$page.Chart.ChartAreas[0].AxisY
        Assert-True ($axis.Minimum -eq 75 -and $axis.Maximum -eq 85)
        Assert-False $page.Chart.Series['Resume'].Enabled
        Assert-True ($page.Chart.Series['Cutoff'].Points[0].Label -eq 'Cutoff 84 °C')
        Assert-True ($page.Chart.Series['Temperature'].Points[0].Label -eq '79 °C')
        $heat.Safe=$false;$heat.Warning='Cooling'
        Update-PPHistoryPage $page $history $gpu 84 $now.AddSeconds(1) -ThermalState $heat
        Assert-True ($page.Chart.Series['Resume'].Enabled -and $page.Freshness.Text -match '74 °C')
        $heat.Safe=$true;$heat.Warning='Normal'
        Update-PPHistoryPage $page $history $gpu 84 $now.AddSeconds(2) -ThermalState $heat
        Assert-False $page.Chart.Series['Resume'].Enabled
        Assert-True ($heat.Safe -and $heat.Cutoffs -eq 0) 'Chart changes must not mutate thermal policy.'
    } finally {$form.Dispose()}
}

Test-Case 'Live axes exclude old startup readings but include real drops in the visible window' {
    $form=New-Object Windows.Forms.Form
    try {
        $form.ClientSize=New-Object Drawing.Size(1000,320)
        $hostPanel=New-Object Windows.Forms.Panel;$hostPanel.Dock='Fill';$form.Controls.Add($hostPanel)
        $plot=Add-PPMiningChart $hostPanel -Embedded
        $now=[DateTime]::UtcNow;$history=New-PPMiningHistory
        [void]$history.Samples.Add([pscustomobject]@{At=$now.AddMinutes(-8);HashrateTHs=0;Reset=$false})
        foreach ($offset in @(-280,-270,-260,-250,-240,-230,-220,-210,-200,-190,-180,-170,-160,-150,-140,-130,-120,-110,-100,-90,-80,-70,-60,-50,-40,-30,-20,-10,0)) {
            [void]$history.Samples.Add([pscustomobject]@{At=$now.AddSeconds($offset);HashrateTHs=420;Reset=$false})
        }
        $history.Revision++
        Update-PPMiningChart $plot $history $now
        $axis=$plot.Chart.ChartAreas[0].AxisY
        Assert-True ($axis.Minimum -ge 390 -and $axis.Minimum -lt 420 -and $axis.Maximum -gt 420 -and $axis.Maximum -le 460)
        Assert-True ($axis.Maximum-$axis.Minimum -ge 42) 'Steady throughput needs a sensible minimum range.'
        Assert-True ([Math]::Abs(($plot.Chart.ChartAreas[0].AxisX.Maximum-$plot.Chart.ChartAreas[0].AxisX.Minimum)*1440-5) -lt 0.001)
        [void]$history.Samples.Add([pscustomobject]@{At=$now.AddSeconds(2);HashrateTHs=0;Reset=$false});$history.Revision++
        Update-PPMiningChart $plot $history $now.AddSeconds(2)
        Assert-True ($axis.Minimum -eq 0 -and $axis.Maximum -ge 420) 'A real recent drop to zero must remain visible.'
    } finally {$form.Dispose()}
}
Test-Case 'Temperature scaling ignores expired idle samples and still includes all recent values and cutoff' {
    $form=New-Object Windows.Forms.Form
    try {
        $hostPanel=New-Object Windows.Forms.Panel;$hostPanel.Dock='Fill';$form.Controls.Add($hostPanel)
        $plot=Add-PPHistoryPage $hostPanel -Compact -Embedded
        $now=[DateTime]::UtcNow;$history=New-PPTemperatureHistory
        [void]$history.Samples.Add([pscustomobject]@{At=$now.AddMinutes(-8);TemperatureC=39})
        [void]$history.Samples.Add([pscustomobject]@{At=$now;TemperatureC=78});$history.Revision++
        $gpu=[pscustomobject]@{Available=$true;TemperatureC=78;UpdatedUtc=$now.ToString('o')}
        Update-PPHistoryPage $plot $history $gpu 84 $now -ThermalState (New-PPThermalState)
        Assert-True ($plot.Chart.ChartAreas[0].AxisY.Minimum -eq 75 -and $plot.Chart.ChartAreas[0].AxisY.Maximum -eq 85)
        Assert-True ($plot.Chart.Series['Temperature'].Points.Count -eq 1)
    } finally {$form.Dispose()}
}
