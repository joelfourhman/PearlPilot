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
            $backend.UpdatedUtc=$at.ToString('o'); $backend.Telemetry.Accepted=[int](($seconds+840)/7)
            Update-PPTemperatureHistory $temperatures $gpu '0' 0 0 $at
            Update-PPMiningHistory $mining $backend 'preview' $at
        }
        Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now
        $stats.MineButton.Text='Stop mining'
        Update-PPHistoryPage $stats.TemperaturePlot $temperatures $gpu 82 $now -ThermalState $heat
        Update-PPMiningChart $stats.MiningPlot $mining $now
        Assert-True ($stats.Session.PoolConnected.Text -eq 'Connected' -and $stats.Session.Count -eq 1)
        $technicalLabels=@(Get-TestMenuControls $stats.Mining | Where-Object { $_ -is [Windows.Forms.Label] -and $_.Text -match 'Rejected shares|Stale shares|Miner uptime|Container uptime|Last share|Installed WildRig' })
        Assert-True ($technicalLabels.Count -eq 0 -and $stats.SessionNotes.Text -eq '') 'Mining must show essentials without technical rows or version notes.'
        $metricChanges=[pscustomobject]@{Count=0}
        $stats.Hashrate.Value.Add_TextChanged({ $metricChanges.Count++ }.GetNewClosure())
        foreach ($offset in @(1,2,3)) { Update-PPStatisticsPage $stats $backend $gpu 'Manual mining' '' -ThermalState $heat -NowUtc $now.AddSeconds($offset) }
        Assert-True ($metricChanges.Count -eq 0) 'Identical polling results must not rewrite hashrate.'
        $styleMethod=[Windows.Forms.Control].GetMethod('GetStyle',[Reflection.BindingFlags]'Instance,NonPublic')
        Assert-True ($styleMethod.Invoke($stats.Hashrate.Value,@([Windows.Forms.ControlStyles]::OptimizedDoubleBuffer))) 'Live metrics must buffer background and text painting together.'
        $changes=[pscustomobject]@{Count=0}
        $stats.TemperaturePlot.Freshness.Add_TextChanged({ $changes.Count++ }.GetNewClosure())
        foreach ($offset in @(1,2,3)) { Update-PPHistoryPage $stats.TemperaturePlot $temperatures $gpu 82 $now.AddSeconds($offset) -ThermalState $heat }
        Assert-True ($changes.Count -eq 0) 'The footer must not be assigned two different values per refresh.'
        Assert-True ($stats.TemperaturePlot.Freshness.Text -notmatch 'GPU') 'The redundant GPU footer label should be removed.'
        foreach ($size in @((New-Object Drawing.Size(940,700)),(New-Object Drawing.Size(1180,800)))) {
            $window.Form.ClientSize=$size
            [Windows.Forms.Application]::DoEvents()
            Assert-False $window.Pages.Statistics.VerticalScroll.Visible "Unified dashboard scrollbar: client $($window.Pages.Statistics.ClientSize); content $($stats.Heading.Parent.Bounds); display $($window.Pages.Statistics.DisplayRectangle)."
            Assert-True ($stats.Title.PointToScreen([Drawing.Point]::Empty).X -eq $stats.Heading.Parent.PointToScreen([Drawing.Point]::Empty).X) 'The title and dashboard must share the same left edge.'
            Assert-True ($stats.TemperaturePlot.Chart.Width -gt 300 -and $stats.MiningPlot.Chart.Width -gt 300)
            Assert-True ($stats.TemperaturePlot.Chart.PointToScreen([Drawing.Point]::Empty).Y -eq $stats.MiningPlot.Chart.PointToScreen([Drawing.Point]::Empty).Y) 'Charts must begin at the same vertical position.'
            Assert-True ($stats.TemperaturePlot.Chart.Height -eq $stats.MiningPlot.Chart.Height) 'Chart heights must match.'
            Assert-True ($stats.TemperaturePlot.Chart.ChartAreas[0].InnerPlotPosition.ToString() -eq $stats.MiningPlot.Chart.ChartAreas[0].InnerPlotPosition.ToString()) 'Plot areas must use the same geometry.'
            Assert-True ($stats.TemperaturePlot.Chart.Height -gt 120 -and $stats.MiningPlot.Chart.Height -gt 120)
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
            $bitmap=New-Object Drawing.Bitmap($size.Width,$size.Height)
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
