function New-PPThermalState {
    # Per tray-process run, deliberately independent of persistent configuration.
    [pscustomobject]@{ Safe=$true; Cutoffs=0; Restarts=0; AwaitingStop=$false;
        AwaitingRestart=$false; TripUtc=[DateTime]::MinValue; Warning='Unavailable';
        PeakTemperatureC=$null; CoolingSinceUtc=$null; TotalCoolingSeconds=0.0; CompletedCooldowns=0 }
}

function Update-PPThermalState {
    param($State, $TemperatureC, [bool]$TelemetryAvailable, [int]$LimitC,
        $Snapshot, [bool]$MiningRequested, [bool]$CancelRecovery=$false, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $wasSafe = $State.Safe
    if ($TelemetryAvailable -and $null -ne $TemperatureC) {
        if ($null -eq $State.PeakTemperatureC -or $TemperatureC -gt $State.PeakTemperatureC) { $State.PeakTemperatureC=$TemperatureC }
        if ($TemperatureC -ge $LimitC) { $State.Safe = $false }
        elseif ($TemperatureC -le $LimitC - 10) { $State.Safe = $true }
    }
    $State.Warning = if (-not $TelemetryAvailable -or $null -eq $TemperatureC) { 'Unavailable' }
        elseif (-not $State.Safe) { 'Cooling' } elseif ($TemperatureC -ge $LimitC - 5) { 'NearLimit' } else { 'Normal' }

    $fresh = Test-PPFreshTimestamp (Get-PPOption $Snapshot 'UpdatedUtc') -NowUtc $NowUtc
    $backendState = Get-PPOption $Snapshot 'State'
    if ($wasSafe -and -not $State.Safe -and $MiningRequested -and $fresh -and $backendState -in @('MINING','STARTING')) {
        $State.AwaitingStop = $true
        $State.TripUtc = $NowUtc
    }
    # Count acknowledgements, not repeated temperature samples or failed starts.
    if ($State.AwaitingStop -and $fresh -and $backendState -in @('PAUSED','STOPPED') -and
        -not (Get-PPOption $Snapshot 'Desired' $true) -and (Get-PPOption $Snapshot 'PolicyStatus') -eq 'Cooling down' -and
        [DateTime]::Parse($Snapshot.UpdatedUtc).ToUniversalTime() -ge $State.TripUtc) {
        $State.Cutoffs++
        $State.CoolingSinceUtc=[DateTime]::Parse($Snapshot.UpdatedUtc).ToUniversalTime()
        $State.AwaitingStop = $false
        $State.AwaitingRestart = $true
    }
    # Cooling ends at the first valid safe reading, independently of whether
    # session policy or a manual stop allows mining to restart afterwards.
    if ($null -ne $State.CoolingSinceUtc -and $State.Safe -and $TelemetryAvailable) {
        $State.TotalCoolingSeconds += [Math]::Max(0,($NowUtc - $State.CoolingSinceUtc).TotalSeconds)
        $State.CompletedCooldowns++
        $State.CoolingSinceUtc=$null
    }
    if ($CancelRecovery) { $State.AwaitingStop=$false; $State.AwaitingRestart=$false }
    if ($State.AwaitingRestart -and $State.Safe -and $TelemetryAvailable -and $MiningRequested -and $fresh -and
        $backendState -eq 'MINING' -and (Get-PPOption $Snapshot 'Desired' $false) -and
        [DateTime]::Parse($Snapshot.UpdatedUtc).ToUniversalTime() -gt $State.TripUtc) {
        $State.Restarts++
        $State.AwaitingRestart = $false
    }
}

function Get-PPCoolingInsights {
    param($State, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $completed = Get-PPOption $State 'CompletedCooldowns' 0
    $total = [double](Get-PPOption $State 'TotalCoolingSeconds' 0)
    $since = Get-PPOption $State 'CoolingSinceUtc'
    $ongoing = if ($null -ne $since) { [Math]::Max(0,($NowUtc - $since).TotalSeconds) } else { 0 }
    [pscustomobject]@{ PeakTemperatureC=(Get-PPOption $State 'PeakTemperatureC');
        TotalCoolingSeconds=($total + $ongoing); AverageCooldownSeconds=$(if ($completed -gt 0) { $total / $completed } else { $null });
        CoolingActive=($null -ne $since); CompletedCooldowns=$completed }
}

function Get-PPMiningDecision {
    param(
        [ValidateSet('Locked','Unlocked','Unknown')][string]$SessionState,
        [Nullable[DateTime]]$LockedSinceUtc,
        [DateTime]$NowUtc = [DateTime]::UtcNow,
        [int]$DelayMinutes = 3,
        [bool]$AutomaticMining = $true,
        [bool]$ManualMining = $false,
        [bool]$TelemetryAvailable = $true,
        [bool]$ThermalSafe = $true,
        [int]$IdleMinutes = 0,
        [double]$IdleSeconds = 0,
        [bool]$WorkloadBlocked = $false,
        [bool]$Suspended = $false
    )

    if ($Suspended) { return [pscustomobject]@{ ShouldMine=$false; Status='Windows suspended' } }
    if ($WorkloadBlocked) { return [pscustomobject]@{ ShouldMine=$false; Status='Gaming / configured GPU application active' } }
    if ($ManualMining) {
        if (-not $TelemetryAvailable) { return [pscustomobject]@{ ShouldMine=$false; Status='GPU telemetry unavailable' } }
        if (-not $ThermalSafe) { return [pscustomobject]@{ ShouldMine=$false; Status='Cooling down' } }
        return [pscustomobject]@{ ShouldMine=$true; Status='Manual mining' }
    }
    if (-not $AutomaticMining) { return [pscustomobject]@{ ShouldMine=$false; Status='Disabled' } }
    if (-not $TelemetryAvailable) { return [pscustomobject]@{ ShouldMine=$false; Status='GPU telemetry unavailable' } }
    if (-not $ThermalSafe) { return [pscustomobject]@{ ShouldMine=$false; Status='Cooling down' } }
    if ($SessionState -eq 'Unknown') { return [pscustomobject]@{ ShouldMine=$false; Status='Session state unknown' } }
    if ($SessionState -eq 'Unlocked') {
        if ($IdleMinutes -gt 0 -and $IdleSeconds -ge $IdleMinutes*60) { return [pscustomobject]@{ ShouldMine=$true; Status='Idle policy mining' } }
        return [pscustomobject]@{ ShouldMine=$false; Status='Idle' }
    }
    if ($null -eq $LockedSinceUtc) { return [pscustomobject]@{ ShouldMine=$false; Status='Waiting for lock time' } }

    $remaining = [Math]::Ceiling(($LockedSinceUtc.ToUniversalTime().AddMinutes($DelayMinutes) - $NowUtc.ToUniversalTime()).TotalSeconds)
    if ($remaining -gt 0) {
        $countdown = 'Locked · starts in {0}:{1:00}' -f [Math]::Floor($remaining / 60), ($remaining % 60)
        return [pscustomobject]@{ ShouldMine=$false; Status=$countdown }
    }
    [pscustomobject]@{ ShouldMine=$true; Status='Mining' }
}
