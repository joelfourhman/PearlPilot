function New-PPTemperatureHistory {
    [pscustomobject]@{ Samples=(New-Object Collections.ArrayList); Events=(New-Object Collections.ArrayList); GpuList=''; LastSampleUtc=''; Cutoffs=0; Restarts=0; Revision=0 }
}

function Update-PPTemperatureHistory {
    param($History, $Gpu, [string]$GpuList, [int]$Cutoffs, [int]$Restarts, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $changed=$false
    if ($History.GpuList -ne $GpuList) {
        $changed=$true
        $History.Samples.Clear(); $History.Events.Clear(); $History.LastSampleUtc=''; $History.GpuList=$GpuList
        $History.Cutoffs=$Cutoffs; $History.Restarts=$Restarts
    }
    $stamp = Get-PPOption $Gpu 'UpdatedUtc'
    if ($stamp -and $stamp -ne $History.LastSampleUtc -and (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh) {
        $temperature = if (Get-PPOption $Gpu 'Available' $false) { Get-PPOption $Gpu 'TemperatureC' } else { $null }
        [void]$History.Samples.Add([pscustomobject]@{ At=[DateTime]::Parse($stamp).ToUniversalTime(); TemperatureC=$temperature })
        $History.LastSampleUtc=$stamp
        $changed=$true
    }
    foreach ($kind in @('Stop','Restart')) {
        $count = if ($kind -eq 'Stop') { $Cutoffs } else { $Restarts }
        $previous = if ($kind -eq 'Stop') { $History.Cutoffs } else { $History.Restarts }
        if ($count -gt $previous) {
            [void]$History.Events.Add([pscustomobject]@{ At=$NowUtc; Kind=$kind; Count=$count })
            $changed=$true
        }
    }
    $History.Cutoffs=$Cutoffs; $History.Restarts=$Restarts
    $since = $NowUtc.AddMinutes(-15)
    while ($History.Samples.Count -and ($History.Samples[0].At -lt $since -or $History.Samples.Count -gt 180)) { $History.Samples.RemoveAt(0); $changed=$true }
    while ($History.Events.Count -and ($History.Events[0].At -lt $since -or $History.Events.Count -gt 300)) { $History.Events.RemoveAt(0); $changed=$true }
    if ($changed) { $History.Revision++ }
}

function New-PPMiningHistory {
    [pscustomobject]@{ Samples=(New-Object Collections.ArrayList); Window=(New-Object Collections.ArrayList);
        Revision=0; LastStamp=''; LastAccepted=$null; LastUptime=$null; LastAt=$null; AccountKey=''; ShareRatePerMinute=$null; ShareRateUpdatedUtc='' }
}

function Update-PPMiningHistory {
    param($History, $Snapshot, [string]$AccountKey, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ($History.AccountKey -ne $AccountKey) {
        $History.Samples.Clear(); $History.Window.Clear(); $History.LastStamp=''; $History.LastAccepted=$null
        $History.LastUptime=$null; $History.LastAt=$null; $History.ShareRatePerMinute=$null; $History.ShareRateUpdatedUtc=''; $History.AccountKey=$AccountKey; $History.Revision++
    }
    $stamp=Get-PPOption $Snapshot 'UpdatedUtc'
    $accepted=$null; $hashrate=$null; $uptime=$null; $at=$NowUtc
    if ((Get-PPTelemetryFreshness $Snapshot $NowUtc).Fresh -and (Get-PPOption $Snapshot 'State') -in @('MINING','STARTING','RECOVERING')) {
        $telemetry=Get-PPOption $Snapshot 'Telemetry'
        $at=[DateTime]::Parse($stamp).ToUniversalTime()
        $uptime=Get-PPOption $telemetry 'MinerUptimeSeconds'
        $rawHash=Get-PPOption $telemetry 'Hashrate'
        $hash=0.0
        $lastHash=Get-PPOption $telemetry 'LastHashUtc'
        if ($null -ne $rawHash -and [double]::TryParse([Convert]::ToString($rawHash,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$hash) -and
            $hash -ge 0 -and -not [double]::IsNaN($hash) -and -not [double]::IsInfinity($hash) -and
            (-not $lastHash -or (Test-PPFreshTimestamp $lastHash 45 $NowUtc))) {$hashrate=$hash/1e12}
        $value=if ((Get-PPOption $Snapshot 'State') -eq 'MINING') {Get-PPOption $telemetry 'Accepted'} else {$null}
        $parsed=0.0
        if ($null -ne $value -and [double]::TryParse([Convert]::ToString($value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed) -and
            -not [double]::IsNaN($parsed) -and -not [double]::IsInfinity($parsed) -and $parsed -ge 0 -and [Math]::Floor($parsed) -eq $parsed) {
            $accepted=$parsed; $at=[DateTime]::Parse($stamp).ToUniversalTime()
            $uptime=Get-PPOption $telemetry 'MinerUptimeSeconds'
        }
    }
    # Expired data produces one gap even when the worker timestamp stops changing.
    $hasReading=$null -ne $accepted -or $null -ne $hashrate
    $key=if ($hasReading) {[string]$stamp} else {'gap'}
    if ($key -eq $History.LastStamp) {return}
    if ($hasReading -and $null -ne $History.LastAt -and $at -le $History.LastAt) {return}
    $History.LastStamp=$key
    $reset=($null -ne $accepted -and $null -ne $History.LastAccepted -and $accepted -lt $History.LastAccepted) -or
        ($null -ne $uptime -and $null -ne $History.LastUptime -and $uptime -lt $History.LastUptime)
    $gap=$History.Window.Count -and ($at-$History.Window[$History.Window.Count-1].At).TotalSeconds -gt 15
    if ($null -eq $accepted -or $reset -or $gap) {$History.Window.Clear()}
    $rate=$null
    if ($null -ne $accepted) {
        [void]$History.Window.Add([pscustomobject]@{At=$at;Accepted=$accepted})
        $cutoff=$at.AddSeconds(-300)
        # Keep one reading at/before the window boundary for interpolation.
        while ($History.Window.Count -gt 1 -and $History.Window[1].At -le $cutoff) {$History.Window.RemoveAt(0)}
        if ($History.Window.Count -gt 1 -and $History.Window[0].At -le $cutoff) {
            $before=$History.Window[0]; $after=$History.Window[1]
            $fraction=($cutoff-$before.At).TotalSeconds/($after.At-$before.At).TotalSeconds
            $baseline=$before.Accepted+($after.Accepted-$before.Accepted)*$fraction
            $rate=[Math]::Max(0,($accepted-$baseline)/5)
        }
    }
    [void]$History.Samples.Add([pscustomobject]@{ At=$at; Accepted=$accepted; HashrateTHs=$hashrate; SharesPerMinute=$rate; Reset=$reset })
    $History.ShareRatePerMinute=$rate; $History.ShareRateUpdatedUtc=if ($null -ne $accepted) {$at.ToString('o')} else {''}
    $History.LastAt=$at; $History.LastAccepted=$accepted; $History.LastUptime=$uptime
    while ($History.Samples.Count -and ($History.Samples[0].At -lt $NowUtc.AddMinutes(-15) -or $History.Samples.Count -gt 1000)) {$History.Samples.RemoveAt(0)}
    $History.Revision++
}
