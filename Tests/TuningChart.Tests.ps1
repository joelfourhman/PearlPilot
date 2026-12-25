# Render synthetic wattages without invoking power management or a benchmark.
. (Join-Path $root 'Core\Menu.ps1')

function New-TestTuningReport {
    $measurements=@(
        foreach ($pair in @(@(400,380),@(444,405),@(488,414),@(500,420),@(531,500),@(575,430))) {
            $draw=$pair[0]*0.9
            [pscustomobject]@{Profile=[pscustomobject]@{Watts=$pair[0]};Stable=($pair[0] -ne 531)
                AverageHashrate=$pair[1]*1e12;AveragePowerWatts=$draw;HashesPerWatt=$pair[1]*1e12/$draw}
        }
    )
    [pscustomobject]@{Status='Completed';Results=$measurements;Recommendation=Get-PPPowerTuneRecommendation $measurements
        RestorationPending=$false;Error='';Gpus=@([pscustomobject]@{Uuid='GPU-simulated'});Context='test'}
}

Test-Case 'Power comparison uses the best stable measurement and highlights only a completed recommendation' {
    $report=New-TestTuningReport
    $rows=@(Get-PPTuningComparisonRows $report)
    Assert-True ($rows.Count -eq 6 -and $rows[2].Label -eq 'Balanced' -and $rows[2].Cells[0] -eq '488')
    Assert-True ($rows[4].Label -eq 'Excluded' -and $null -eq $rows[4].Fraction)
    Assert-True ($rows[5].Fraction -eq 1 -and $rows[2].Fraction -eq (414/430))
    $report.Results[4].AverageHashrate=$null
    $report.Status='Interrupted'
    $rows=@(Get-PPTuningComparisonRows $report)
    Assert-True ($rows[4].Cells[2] -eq '—' -and $rows.Label -notcontains 'Balanced')
    $report.Status='Completed'; $report.RestorationPending=$true
    Assert-True (@(Get-PPTuningComparisonRows $report).Label -notcontains 'Balanced')
}

Test-Case 'Power comparison renders at minimum and default window sizes and preserves diagnostics space' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\chart-'+[guid]::NewGuid().ToString('N')))
    $script:configuration=Get-PPConfiguration $dataRoot
    $script:menuWindow=$null
    $iconPath=Join-Path $root 'Assets\PearlPilot.ico'
    $appRoot=$root
    function Publish-PPIntent {throw 'Unexpected intent'}
    function Show-PPTrayError {throw 'Unexpected error'}
    function Switch-PPMining {throw 'Unexpected mining action'}
    function Stop-PPManagedMiner {throw 'Unexpected stop'}
    function Request-PPUpdate {throw 'Unexpected update'}
    $report=New-TestTuningReport
    $installation=[pscustomobject]@{Image='simulated';Version='0.52.3'}
    $report.Context=Get-PPPowerTuneContext $script:configuration $installation $report.Gpus
    $snapshot=[pscustomobject]@{Installed=$installation;Available=$null;Error='';State='PAUSED';Operation=$null;Diagnostics=$null;Telemetry=$null}
    [void][IO.Directory]::CreateDirectory((Join-Path $dataRoot 'Backend'))
    $path=Join-Path $dataRoot 'Backend\power-tuning.json'
    Write-PPJson $path $report
    Show-PPMenu -Offscreen -InitialTab Backend
    $window=$script:menuWindow
    try {
        $chart=$window.Backend.Comparison
        foreach ($width in @(940,1180)) {
            $window.Form.Size=New-Object Drawing.Size($width,600)
            Update-PPBackendPage $window.Backend $snapshot ''
            [Windows.Forms.Application]::DoEvents()
            Assert-True ($chart.Plot.Visible -and $chart.Plot.AccessibleDescription -match '488 W cap.*Balanced')
            Assert-True ($chart.Plot.Width -ge 475 -and $chart.Plot.Height -ge 7*$chart.Plot.Font.Height)
            Assert-True ($window.Backend.Details.Width -ge 275 -and $window.Backend.Details.Height -ge 120)
            Assert-True ($window.Backend.Buttons.ApplyTune.Enabled -and $window.Backend.Details.Text -match 'Balanced: 488 W')
            $bitmap=New-Object Drawing.Bitmap($window.Form.ClientSize.Width,$window.Form.ClientSize.Height)
            try {
                $window.Form.Controls[0].DrawToBitmap($bitmap,$window.Form.ClientRectangle)
                $bitmap.Save((Join-Path $testRoot ('.test-output\tuning-comparison-'+$width+'.png')))
            } finally {$bitmap.Dispose()}
        }
        $report.Results=@(); $report.Status='Running'; $report.Recommendation=$null
        Write-PPJson $path $report
        Update-PPBackendPage $window.Backend $snapshot ''
        Assert-False $chart.Plot.Visible
        Assert-True ($chart.Rows.Count -eq 0 -and $window.Backend.Details.Width -gt 900)
    } finally {$window.Form.Dispose();$script:menuWindow=$null}
}
