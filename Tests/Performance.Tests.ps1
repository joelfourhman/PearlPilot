$perfRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\performance-'+[guid]::NewGuid().ToString('N')))
$start=([DateTime]::Today).ToUniversalTime().AddSeconds(-5)
function New-TestPerformanceSample {
    param([int]$At,[int]$Shares,[double]$Rate=400,[int]$Session=0)
    $stamp=$start.AddSeconds($At).ToString('o')
    [pscustomobject]@{UpdatedUtc=$stamp;SessionStartedUtc=$start.AddSeconds($Session).ToString('o');State='MINING';
        Telemetry=[pscustomobject]@{Hashrate=$Rate*1e12;LastHashUtc=$stamp;Accepted=$Shares}}
}
function New-TestPerformanceGpu {
    param([int]$At)
    [pscustomobject]@{UpdatedUtc=$start.AddSeconds($At).ToString('o');Available=$true;Gpus=@(
        [pscustomobject]@{Name='GeForce RTX 5090';Driver='590.01';Index=0;TemperatureC=68;Utilization=94;PowerWatts=350},
        [pscustomobject]@{Name='GeForce RTX 4080';Driver='590.01';Index=1;TemperatureC=62;Utilization=89;PowerWatts=150})}
}
try {
    Test-Case 'GPU polling keeps a distinct temperature and power reading for each selected device' {
        $reading=& (Get-Command Get-PPGpuTemperature).ScriptBlock.Module {
            function Find-PPNvidiaSmi {'synthetic'}
            function Invoke-PPCommand {
                [pscustomobject]@{ExitCode=0;Output="0,Test GPU A,590.00,59,70,123.5`n1,Test GPU B,590.00,68,90,305.25"}
            }
            Get-PPGpuTemperature '0,1'
        }
        Assert-True ($reading.Available -and $reading.TemperatureC -eq 68 -and $reading.Gpus.Count -eq 2)
        Assert-True ($reading.Gpus[0].TemperatureC -eq 59 -and $reading.Gpus[1].TemperatureC -eq 68)
        Assert-True ($reading.Gpus[0].PowerWatts -eq 123.5 -and $reading.Gpus[1].PowerWatts -eq 305.25)
    }
    Test-Case 'Daily retention keeps the 90 latest dates and drops older entries' {
        $daily=New-PPDailyHistory $perfRoot
        foreach ($i in 0..90) {[void](Get-PPDailyBucket $daily $start.AddDays($i))}
        Assert-True ($daily.Days.Count -eq 90 -and -not $daily.Days.ContainsKey($start.ToLocalTime().ToString('yyyy-MM-dd')))
    }
    Test-Case 'Daily totals split at midnight and survive restart without duplicate shares or personal data' {
        $daily=New-PPDailyHistory $perfRoot $start
        $sample=New-TestPerformanceSample 0 1 300
        $sample | Add-Member NoteProperty Wallet 'must-not-persist'
        Update-PPDailyHistory $daily $sample (New-TestPerformanceGpu 0) $start
        foreach ($i in 1,2) {Update-PPDailyHistory $daily (New-TestPerformanceSample 10 4 500) (New-TestPerformanceGpu 10) $start.AddSeconds(10)}
        Save-PPDailyHistory $daily -Force
        Assert-False ((Get-Content -LiteralPath $daily.Path -Raw) -match 'Wallet|must-not-persist|5090|SessionStarted')
        $saved=New-PPDailyHistory $perfRoot $start.AddSeconds(11)
        Update-PPDailyHistory $saved (New-TestPerformanceSample 12 4) (New-TestPerformanceGpu 12) $start.AddSeconds(12)
        $days=@($saved.Days.Values | Sort-Object Date)
        Assert-True ($days.Count -eq 2 -and $days[0].Accepted -eq 1 -and $days[1].Accepted -eq 3)
        foreach ($day in $days) {
            Assert-True ($day.Seconds -eq 5 -and $day.Terahashes -eq 2000 -and $day.WattSeconds -eq 2500 -and $day.PowerSeconds -eq 5)
        }
    }
    Test-Case 'Missing power, pauses, telemetry gaps and restarts do not inflate daily measurements' {
        $daily=New-PPDailyHistory $perfRoot $start
        $daily.Days.Clear()
        foreach ($i in 6,10,40,43,48) {
            $gpu=New-TestPerformanceGpu $i
            if ($i -eq 10) {$gpu.Gpus[1].PowerWatts=$null}
            $sample=New-TestPerformanceSample $i $i
            if ($i -eq 43) {$sample.State='PAUSED'}
            Update-PPDailyHistory $daily $sample $gpu $start.AddSeconds($i)
        }
        Update-PPDailyHistory $daily (New-TestPerformanceSample 50 0 300 49) (New-TestPerformanceGpu 50) $start.AddSeconds(50)
        $day=@($daily.Days.Values)[0]
        Assert-True ($day.Seconds -eq 4 -and $day.PowerSeconds -eq 0 -and $day.Accepted -eq 10)
    }
    Test-Case 'Performance page shows each selected GPU and clears stale readings without losing daily history' {
        $appRoot=$root; $dataRoot=$perfRoot; $iconPath=Join-Path $root 'Assets\PearlPilot.ico'
        $script:configuration=Get-PPConfiguration $perfRoot
        $script:menuWindow=$null
        function Publish-PPIntent {throw 'No intents in UI tests.'}
        function Show-PPTrayError {throw 'Unexpected error.'}
        function Stop-PPManagedMiner {throw 'No operations in UI tests.'}
        Show-PPMenu -Offscreen -InitialTab Logs
        $window=$script:menuWindow
        $form=$window.Form
        try {
            $form.Size=New-Object Drawing.Size(940,600)
            $window.Activity.Buttons.Performance.PerformClick()
            $page=$window.Activity.Performance
            Assert-True ($window.Activity.Section -eq 'Performance' -and (Get-PPMenuPolicyPause $window) -eq '')
            $daily=New-PPDailyHistory $perfRoot
            $daily.Days.Clear()
            foreach ($i in 0..2) {
                $day=Get-PPDailyBucket $daily $start.AddSeconds(10).AddDays(-$i)
                $day.Seconds=14128+$i*1631; $day.PowerSeconds=$day.Seconds
                $day.Terahashes=$day.Seconds*(547.3-$i*0.8)
                $day.WattSeconds=$day.Seconds*(500+$i*2)
                $day.Accepted=276+$i*32
            }
            $gpu=New-TestPerformanceGpu 10
            Update-PPPerformancePage $page $daily $gpu $start.AddSeconds(10)
            [Windows.Forms.Application]::DoEvents()
            Assert-True ($page.Gpus.Rows.Count -eq 2 -and $page.Gpus.Rows[1].Cells[1].Value -eq '62 °C')
            Assert-True ($page.Days.Rows.Count -eq 3 -and $page.Days.Width -gt 800)
            Assert-True ($page.Days.Rows[0].Cells[3].Value -eq ('{0:N3}' -f (14128*500/3600000)))
            $image=New-Object Drawing.Bitmap($form.ClientSize.Width,$form.ClientSize.Height)
            try {
                $form.Controls[0].DrawToBitmap($image,$form.ClientRectangle)
                $image.Save((Join-Path $testRoot '.test-output\performance.png'))
            } finally {$image.Dispose()}
            Update-PPPerformancePage $page $daily $gpu $start.AddSeconds(26)
            Assert-True ($page.Gpus.Rows.Count -eq 0 -and $page.Days.Rows.Count -ge 1)
        } finally {$form.Dispose();$script:menuWindow=$null}
    }
    Test-Case 'Unreadable performance data is preserved and never prevents startup' {
        $path=Join-Path $perfRoot 'Runtime\daily-performance.json'
        Set-Content -LiteralPath $path -Value 'broken'
        $daily=New-PPDailyHistory $perfRoot
        $daily.Dirty=$true
        Save-PPDailyHistory $daily -Force
        Assert-True ($daily.ReadOnly -and $daily.Warning -and (Get-Content -LiteralPath $path) -eq 'broken')
    }
} finally {
    $base=[IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar
    if ([IO.Path]::GetFullPath($perfRoot).StartsWith($base)) {Remove-Item -LiteralPath $perfRoot -Recurse -Force}
}
