Test-Case 'Telemetry freshness rejects missing, future, and stale readings' {
    $now=[DateTime]::UtcNow
    Assert-False (Get-PPTelemetryFreshness $null $now).Fresh
    Assert-False (Get-PPTelemetryFreshness ([pscustomobject]@{ UpdatedUtc='invalid' }) $now).Fresh
    Assert-False (Get-PPTelemetryFreshness ([pscustomobject]@{ UpdatedUtc=$now.AddSeconds(6).ToString('o') }) $now).Fresh
    $reading=Get-PPTelemetryFreshness ([pscustomobject]@{ UpdatedUtc=$now.AddSeconds(-16).ToString('o') }) $now
    Assert-True (-not $reading.Fresh -and $reading.Text -match 'Stale.*16')
    $reading=Get-PPTelemetryFreshness ([pscustomobject]@{ UpdatedUtc=$now.AddSeconds(-3).ToString('o') }) $now
    Assert-True ($reading.Fresh -and $reading.Text -eq 'Updated 3s ago')
}

Test-Case 'Efficiency sums all selected GPU power and rejects partial, stale, and idle metrics' {
    $now=[DateTime]::UtcNow
    $backend=[pscustomobject]@{ State='MINING'; UpdatedUtc=$now.ToString('o'); Telemetry=[pscustomobject]@{ Hashrate=400e12 } }
    $gpu=[pscustomobject]@{ Available=$true; UpdatedUtc=$now.ToString('o'); Gpus=@(
        [pscustomobject]@{PowerWatts=100},[pscustomobject]@{PowerWatts=150}) }
    $result=Get-PPPowerEfficiency $backend $gpu $now
    Assert-True ($result.PowerWatts -eq 250 -and $result.HashesPerWatt -eq 1.6e12)
    foreach ($power in @($null,0,-1,[double]::NaN,[double]::PositiveInfinity)) {
        $gpu.Gpus[1].PowerWatts=$power
        Assert-True ($null -eq (Get-PPPowerEfficiency $backend $gpu $now))
    }
    $gpu.Gpus[1].PowerWatts=150
    $backend.State='PAUSED'
    Assert-True ($null -eq (Get-PPPowerEfficiency $backend $gpu $now))
    $backend.State='MINING'; $gpu.UpdatedUtc=$now.AddSeconds(-16).ToString('o')
    Assert-True ($null -eq (Get-PPPowerEfficiency $backend $gpu $now))
    $gpu.UpdatedUtc=$now.ToString('o'); $backend.UpdatedUtc=$now.AddSeconds(-16).ToString('o')
    Assert-True ($null -eq (Get-PPPowerEfficiency $backend $gpu $now))
}

Test-Case 'Temperature history keeps 15 minutes, gaps, and unique events without replaying expired events' {
    $history=New-PPTemperatureHistory
    $now=[DateTime]::UtcNow
    $gpu=[pscustomobject]@{ Available=$true; TemperatureC=70; UpdatedUtc=$now.ToString('o') }
    Update-PPTemperatureHistory $history $gpu '0' 0 0 $now
    Update-PPTemperatureHistory $history $gpu '0' 1 0 $now
    Update-PPTemperatureHistory $history $gpu '0' 1 1 $now
    Update-PPTemperatureHistory $history $gpu '0' 1 1 $now
    Assert-True ($history.Samples.Count -eq 1 -and $history.Events.Count -eq 2)
    $gpu.Available=$false; $gpu.UpdatedUtc=$now.AddSeconds(10).ToString('o')
    Update-PPTemperatureHistory $history $gpu '0' 1 1 $now.AddSeconds(10)
    Assert-True ($history.Samples.Count -eq 2 -and $null -eq $history.Samples[1].TemperatureC)
    Update-PPTemperatureHistory $history $gpu '0' 1 1 $now.AddMinutes(16)
    Update-PPTemperatureHistory $history $gpu '0' 1 1 $now.AddMinutes(16)
    Assert-True ($history.Samples.Count -eq 0 -and $history.Events.Count -eq 0)
    $gpu.Available=$true; $gpu.UpdatedUtc=$now.AddMinutes(16).ToString('o')
    Update-PPTemperatureHistory $history $gpu '1' 1 1 $now.AddMinutes(16)
    Assert-True ($history.Samples.Count -eq 1 -and $history.Events.Count -eq 0 -and $history.GpuList -eq '1')
}

Test-Case 'Background GPU queries do not block, overlap, or publish a previous GPU selection' {
    $output=Join-Path $testRoot ('.test-output\poller-'+[guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $output -Force)
    $poller=New-PPGpuPoller
    try {
        $poller.ModulePath=Join-Path $output 'TestGpu.psm1'
        @'
function Get-PPGpuTemperature {
    param($GpuList,$CancellationToken)
    $until=[DateTime]::UtcNow.AddMilliseconds(700)
    while ([DateTime]::UtcNow -lt $until) {
        if ($CancellationToken.IsCancellationRequested) { return }
        Start-Sleep -Milliseconds 20
    }
    [pscustomobject]@{ Available=$true; TemperatureC=60; GpuList=$GpuList; UpdatedUtc=[DateTime]::UtcNow.ToString('o') }
}

'@ | Set-Content $poller.ModulePath -Encoding UTF8
        $watch=[Diagnostics.Stopwatch]::StartNew()
        Update-PPGpuPoller $poller '0'
        Assert-True ($watch.ElapsedMilliseconds -lt 500) 'Starting a query blocked the caller.'
        $pending=$poller.Pending
        Update-PPGpuPoller $poller '0'
        Assert-True ([object]::ReferenceEquals($pending,$poller.Pending)) 'A query overlapped the current one.'
        $deadline=[DateTime]::UtcNow.AddSeconds(8)
        do {
            Update-PPGpuPoller $poller '1'
            Start-Sleep -Milliseconds 25
        } while (-not $poller.Snapshot -and [DateTime]::UtcNow -lt $deadline)
        Assert-True ($null -ne $poller.Snapshot -and $poller.Snapshot.GpuList -eq '1')
        $poller.LastStartedUtc=[DateTime]::MinValue
        Update-PPGpuPoller $poller '1'
        Stop-PPGpuPoller $poller
        Assert-True ($null -eq $poller.Pending -and $null -eq $poller.Pipeline -and $null -eq $poller.Cancellation)
    } finally {
        Stop-PPGpuPoller $poller
        $absolute=[IO.Path]::GetFullPath($output)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) {
            Remove-Item -LiteralPath $absolute -Recurse -Force
        }
    }
}


Test-Case 'Update discovery is nonblocking and reveals only a fresh newer release' {
    $now=[DateTime]::UtcNow
    $snapshot=[pscustomobject]@{ UpdatedUtc=$now.ToString('o'); Installed=[pscustomobject]@{ Version='0.52.3' }; Available=$null }
    Assert-False (Test-PPUpdateAvailable $snapshot $now)
    $snapshot.Available=[pscustomobject]@{ Version='0.52.4' }
    Assert-True (Test-PPUpdateAvailable $snapshot $now)
    Assert-False (Test-PPUpdateAvailable $snapshot $now.AddSeconds(16))
    foreach ($version in @('0.52.3','0.52.2','invalid')) {
        $snapshot.Available.Version=$version
        Assert-False (Test-PPUpdateAvailable $snapshot $now)
    }
    $output=Join-Path $testRoot ('.test-output\release-poller-'+[guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $output -Force)
    $poller=New-PPReleasePoller $output
    try {
        $poller.ModulePath=Join-Path $output 'TestRelease.psm1'
        @'
function Get-PPWildRigRelease {
    param($CacheRoot,$TimeoutSeconds)
    Start-Sleep -Milliseconds 500
    [pscustomobject]@{ Version='0.52.4' }
}
'@ | Set-Content $poller.ModulePath -Encoding UTF8
        Update-PPReleasePoller $poller $now
        $pending=$poller.Pending
        Assert-False $pending.IsCompleted 'Starting a metadata check should not wait for the result.'
        Update-PPReleasePoller $poller $now
        Assert-True ([object]::ReferenceEquals($pending,$poller.Pending))
        $deadline=[DateTime]::UtcNow.AddSeconds(8)
        do { Update-PPReleasePoller $poller; Start-Sleep -Milliseconds 25 } while (-not $poller.Available -and [DateTime]::UtcNow -lt $deadline)
        Assert-True ($poller.Available.Version -eq '0.52.4' -and $poller.NextCheckUtc -gt $now.AddHours(5))
        Update-PPReleasePoller $poller
        Assert-True ($null -eq $poller.Pending) 'Metadata checks must not run continuously.'
    } finally {
        Stop-PPReleasePoller $poller
        $absolute=[IO.Path]::GetFullPath($output)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) { Remove-Item -LiteralPath $absolute -Recurse -Force }
    }
}
