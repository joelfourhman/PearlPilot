# Thermal transitions use simulated samples and controller acknowledgements; no mining.
function New-TestThermalSnapshot {
    param([string]$State='MINING', [bool]$Desired=$true, [string]$Policy='Manual mining', [DateTime]$At=[DateTime]::UtcNow)
    [pscustomobject]@{ State=$State; Desired=$Desired; PolicyStatus=$Policy; UpdatedUtc=$At.ToString('o') }
}

Test-Case 'Heat warnings and cooling preserve the configured hysteresis without counting idle heat' {
    $heat = New-PPThermalState
    Update-PPThermalState $heat 77 $true 82 $null $false
    Assert-True ($heat.Safe -and $heat.Warning -eq 'NearLimit')
    Update-PPThermalState $heat 82 $true 82 $null $false
    Assert-True (-not $heat.Safe -and $heat.Warning -eq 'Cooling' -and $heat.Cutoffs -eq 0)
    Update-PPThermalState $heat 73 $true 82 $null $false
    Assert-False $heat.Safe
    Update-PPThermalState $heat 72 $true 82 $null $false
    Assert-True ($heat.Safe -and $heat.Warning -eq 'Normal' -and $heat.Restarts -eq 0)
}

Test-Case 'Heat counters count confirmed stop and restart once per cycle and reset per app run' {
    $heat = New-PPThermalState
    $now = [DateTime]::UtcNow
    foreach ($cycle in @(1,2)) {
        $now = $now.AddSeconds(4)
        Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot -At $now) $true -NowUtc $now
        Assert-True ($heat.AwaitingStop -and $heat.Cutoffs -eq $cycle - 1)
        $paused = New-TestThermalSnapshot 'PAUSED' $false 'Cooling down' $now.AddSeconds(1)
        Update-PPThermalState $heat 83 $true 82 $paused $false -NowUtc $now.AddSeconds(1)
        Update-PPThermalState $heat 83 $true 82 $paused $false -NowUtc $now.AddSeconds(1)
        Assert-True ($heat.Cutoffs -eq $cycle -and $heat.Restarts -eq $cycle - 1)
        Update-PPThermalState $heat 72 $true 82 $paused $false -NowUtc $now.AddSeconds(2)
        $starting = New-TestThermalSnapshot 'STARTING' $true 'Manual mining' $now.AddSeconds(2)
        Update-PPThermalState $heat 72 $true 82 $starting $true -NowUtc $now.AddSeconds(2)
        Assert-True ($heat.Restarts -eq $cycle - 1) 'A requested start is not a confirmed restart.'
        $mining = New-TestThermalSnapshot -At $now.AddSeconds(3)
        Update-PPThermalState $heat 72 $true 82 $mining $true -NowUtc $now.AddSeconds(3)
        Update-PPThermalState $heat 72 $true 82 $mining $true -NowUtc $now.AddSeconds(3)
        Assert-True ($heat.Cutoffs -eq $cycle -and $heat.Restarts -eq $cycle)
    }
    $nextRun = New-PPThermalState
    Assert-True ($nextRun.Cutoffs -eq 0 -and $nextRun.Restarts -eq 0)
}

Test-Case 'Stale, failed, and unrelated controller states do not increment heat counters' {
    $heat = New-PPThermalState
    $now = [DateTime]::UtcNow
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot -At $now.AddSeconds(-16)) $true -NowUtc $now
    Assert-False $heat.AwaitingStop
    $heat = New-PPThermalState
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot -At $now) $true -NowUtc $now
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot 'ERROR' $false 'Cooling down' $now) $false -NowUtc $now
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot 'PAUSED' $false 'Settings open' $now) $false -NowUtc $now
    Assert-True ($heat.Cutoffs -eq 0 -and $heat.Restarts -eq 0)
}

Test-Case 'Missing temperature cannot release thermal protection and manual stop cancels heat recovery' {
    $heat = New-PPThermalState
    $now = [DateTime]::UtcNow
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot -At $now) $true -NowUtc $now
    Update-PPThermalState $heat 83 $true 82 (New-TestThermalSnapshot 'PAUSED' $false 'Cooling down' $now) $false -NowUtc $now
    Update-PPThermalState $heat $null $false 82 $null $false
    Assert-True (-not $heat.Safe -and $heat.Warning -eq 'Unavailable' -and $heat.Cutoffs -eq 1)
    Update-PPThermalState $heat 72 $true 82 $null $false -CancelRecovery:$true
    Update-PPThermalState $heat 72 $true 82 (New-TestThermalSnapshot -At $now.AddSeconds(1)) $true -NowUtc $now.AddSeconds(1)
    Assert-True ($heat.Restarts -eq 0 -and $heat.Cutoffs -eq 1)
}

Test-Case 'Cooling insights track confirmed cooldown time and average completed cycles only' {
    $heat=New-PPThermalState
    $now=[DateTime]::UtcNow
    $initial=Get-PPCoolingInsights $heat $now
    Assert-True ($null -eq $initial.PeakTemperatureC -and $null -eq $initial.AverageCooldownSeconds -and $initial.TotalCoolingSeconds -eq 0)
    foreach ($duration in @(30,90)) {
        Update-PPThermalState $heat 84 $true 82 (New-TestThermalSnapshot -At $now) $true -NowUtc $now
        $paused=New-TestThermalSnapshot 'PAUSED' $false 'Cooling down' $now.AddSeconds(1)
        Update-PPThermalState $heat 84 $true 82 $paused $false -NowUtc $now.AddSeconds(1)
        $during=Get-PPCoolingInsights $heat $now.AddSeconds(11)
        Assert-True ($during.CoolingActive -and $during.TotalCoolingSeconds -eq $heat.TotalCoolingSeconds + 10)
        # Duplicated snapshots and missing temperature must not finish a cooldown.
        Update-PPThermalState $heat $null $false 82 $null $false -NowUtc $now.AddSeconds(11)
        Assert-True ($heat.CompletedCooldowns -eq $heat.Cutoffs - 1)
        Update-PPThermalState $heat 72 $true 82 $null $false -CancelRecovery:$true -NowUtc $now.AddSeconds(1 + $duration)
        $after=Get-PPCoolingInsights $heat $now.AddSeconds(1 + $duration)
        Assert-True (-not $after.CoolingActive -and $after.CompletedCooldowns -eq $heat.Cutoffs)
        $now=$now.AddMinutes(3)
    }
    $final=Get-PPCoolingInsights $heat $now
    Assert-True ($final.PeakTemperatureC -eq 84 -and $final.TotalCoolingSeconds -eq 120 -and $final.AverageCooldownSeconds -eq 60)
    Assert-True ($heat.Restarts -eq 0) 'Cooling duration must not depend on a mining restart.'
    Update-PPThermalState $heat 100 $false 82 $null $false -NowUtc $now
    Assert-True ($heat.PeakTemperatureC -eq 84) 'Unavailable readings must not change the peak.'
    Assert-True ((Get-PPCoolingInsights (New-PPThermalState) $now).TotalCoolingSeconds -eq 0)
}

Test-Case 'Idle heat and unconfirmed stops do not create cooling-duration statistics' {
    $heat=New-PPThermalState
    $now=[DateTime]::UtcNow
    Update-PPThermalState $heat 85 $true 82 $null $false -NowUtc $now
    Update-PPThermalState $heat 72 $true 82 $null $false -NowUtc $now.AddMinutes(1)
    $insights=Get-PPCoolingInsights $heat $now.AddMinutes(2)
    Assert-True ($insights.PeakTemperatureC -eq 85 -and $insights.TotalCoolingSeconds -eq 0 -and $null -eq $insights.AverageCooldownSeconds)
}
