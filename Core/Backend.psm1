Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot 'Power.ps1')

function Read-PPJson {
    param([string]$Path)
    $deadline=[DateTime]::UtcNow.AddSeconds(2)
    while ($true) {
        $stream=$null; $reader=$null
        try {
            $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            $reader=New-Object IO.StreamReader($stream,[Text.Encoding]::UTF8,$true)
            return ($reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop)
        } catch [IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) {throw}
            Start-Sleep -Milliseconds 10
        } finally {
            if ($reader) {$reader.Dispose()} elseif ($stream) {$stream.Dispose()}
        }
    }
}

function Get-PPOption {
    param($Object, [string]$Name, $Default=$null)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    $Default
}

function Test-PPFreshTimestamp {
    param([string]$Timestamp, [int]$MaxAgeSeconds=15, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $parsed=[DateTime]::MinValue
    if (-not [DateTime]::TryParse($Timestamp,[Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind,[ref]$parsed)) {return $false}
    $age=($NowUtc.ToUniversalTime()-$parsed.ToUniversalTime()).TotalSeconds
    $age -ge -5 -and $age -le $MaxAgeSeconds
}

function Get-PPBackendDisplaySnapshot {
    param($Snapshot, [bool]$ShouldMine, [bool]$WorkerExited=$false, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ($WorkerExited -or -not (Test-PPFreshTimestamp (Get-PPOption $Snapshot 'UpdatedUtc') -NowUtc $NowUtc)) {
        return
    }

    if (-not $ShouldMine) {
        $stopping = $Snapshot.State -in @('MINING','STARTING')
        if ($stopping -or $Snapshot.Telemetry) {
            # Keep the reported state intact for callers that need the actual acknowledgement.
            $Snapshot = $Snapshot.PSObject.Copy()
            if ($stopping) { $Snapshot.State = 'STOPPING' }
            $Snapshot.Telemetry = $null
        }
    }
    $Snapshot
}

function Send-PPBackendRequest {
    param([string]$DataRoot,
        [ValidateSet('Check','Install','Diagnostics','Rollback','Retry','Benchmark','Tune','CancelTune')][string]$Action,
        [string]$Version='', [string]$PanelId='')
    $request=[pscustomobject]@{Action=$Action;Version=$Version;PanelId=$PanelId;RequestedUtc=[DateTime]::UtcNow.ToString('o')}
    $name='request-'+[DateTime]::UtcNow.Ticks+'-'+[guid]::NewGuid().ToString('N')+'.json'
    Write-PPJson (Join-Path $DataRoot ('Runtime\'+$name)) $request
}

function Assert-PPBackendRequest {
    param($Request, $Intent, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ((Get-PPOption $Request 'Action') -notin @('Check','Install','Diagnostics','Rollback','Retry','Benchmark','Tune','CancelTune')) {
        throw 'Unknown backend operation.'
    }
    if (-not (Test-PPFreshTimestamp (Get-PPOption $Request 'RequestedUtc' '') 120 $NowUtc)) {
        throw 'Backend request expired or has an invalid timestamp. Submit it again.'
    }
    if ($Request.Action -in @('Benchmark','Tune','CancelTune') -and ($Intent.ShouldMine -or $Intent.Status -ne 'Backend panel open' -or
        -not (Get-PPOption $Request 'PanelId' '') -or (Get-PPOption $Request 'PanelId') -cne (Get-PPOption $Intent 'PanelId') -or
        -not (Test-PPFreshTimestamp $Intent.UpdatedUtc 15 $NowUtc))) {
        throw 'Benchmark requires a current, open backend panel with mining paused.'
    }
}

function Get-PPStartupDirective {
    param($State,$Intent,[string]$Runtime,[DateTime]$NowUtc=[DateTime]::UtcNow)
    # During crash recovery only exit and a fresh, explicit Retry can interrupt the wait.
    if ($Intent -and -not $Intent.ShouldMine -and $Intent.Status -eq 'PearlPilot exited' -and
        (Test-PPFreshTimestamp $Intent.UpdatedUtc -NowUtc $NowUtc)) {return 'Exit'}
    $blocked=$State.Failures -ge 6 -and -not (Test-PPDockerUnavailable $State.LastError)
    if (-not $blocked -and $NowUtc -ge $State.NextAttemptUtc) {return 'Recover'}
    foreach ($file in @(Get-ChildItem -LiteralPath $Runtime -Filter 'request-*.json' -File | Sort-Object Name)) {
        try {
            $request=Read-PPJson $file.FullName
            if ((Get-PPOption $request 'Action') -ne 'Retry') {continue}
            Assert-PPBackendRequest $request $Intent $NowUtc
        } catch {continue} # The normal request loop logs and discards invalid files.
        Remove-Item -LiteralPath $file.FullName -Force
        return 'Retry'
    }
    'Wait'
}

function Test-PPStopAcknowledged {
    param($Snapshot, [DateTime]$RequestedUtc)
    if (-not $Snapshot -or $Snapshot.Desired -or $Snapshot.State -notin @('STOPPED','PAUSED','NOT_CONFIGURED')) {return $false}
    $ack=Get-PPOption $Snapshot 'IntentUpdatedUtc' ''
    if (-not (Test-PPFreshTimestamp $ack)) {return $false}
    [DateTime]::Parse($ack).ToUniversalTime() -ge $RequestedUtc.ToUniversalTime()
}

function Write-PPJson {
    param([string]$Path, $Value)
    $temporary = "$Path.$PID.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $Value | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $temporary -Encoding UTF8
        $deadline=[DateTime]::UtcNow.AddSeconds(2)
        while ($true) {
            try {
                if ([IO.File]::Exists($Path)) {[IO.File]::Replace($temporary,$Path,[NullString]::Value)}
                else {[IO.File]::Move($temporary,$Path)}
                break
            } catch [IO.IOException] {
                if ([DateTime]::UtcNow -ge $deadline) {throw}
                Start-Sleep -Milliseconds 10
            }
        }
    } finally {Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue}
}

function Test-PPMiningTemperature {
    param($ThermalState, $TemperatureC, $LimitC, [string]$SampleUtc, [DateTime]$NowUtc)
    $limit=0; $temperature=0.0
    if (-not [int]::TryParse([string]$LimitC,[ref]$limit) -or $limit -lt 50 -or $limit -gt 95 -or
        -not [double]::TryParse([string]$TemperatureC,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$temperature) -or
        [double]::IsNaN($temperature) -or $temperature -lt 0 -or $temperature -gt 150 -or
        -not (Test-PPFreshTimestamp $SampleUtc -NowUtc $NowUtc)) {return $false}

    # The worker samples more often than the tray during tuning. A cached tray
    # reading from before a worker trip must never release the cooldown.
    $at=[DateTime]::Parse($SampleUtc,[Globalization.CultureInfo]::InvariantCulture).ToUniversalTime()
    if ($at -le $ThermalState.TripUtc) {return $false}
    if ($temperature -ge $limit) {
        $ThermalState.Safe=$false
        $ThermalState.TripUtc=$at
    } elseif ($temperature -le $limit-10) {
        $ThermalState.Safe=$true
    }
    $ThermalState.Safe
}

function Test-PPMiningAuthorization {
    param($Intent, $ThermalState, [DateTime]$NowUtc=[DateTime]::UtcNow, [switch]$ForBenchmark)
    $configuration=Get-PPOption $Intent 'Configuration'
    $selection=Get-PPOption $configuration 'GpuList'
    $available=Get-PPOption $Intent 'TelemetryAvailable'
    if (-not (Test-PPFreshTimestamp (Get-PPOption $Intent 'UpdatedUtc') -NowUtc $NowUtc) -or
        $available -isnot [bool] -or -not $available -or $selection -isnot [string] -or
        $selection -notmatch '^\d+(,\d+)*$' -or $selection -cne (Get-PPOption $Intent 'SampleGpuList')) {return $false}

    # Update the shared latch even during a policy pause. The heartbeat alone
    # does not establish when the selected GPUs were last measured.
    if (-not (Test-PPMiningTemperature $ThermalState (Get-PPOption $Intent 'TemperatureC') (Get-PPOption $configuration 'TemperatureLimitC') (Get-PPOption $Intent 'GpuSampleUtc') $NowUtc)) {return $false}
    $safe=Get-PPOption $Intent 'ThermalSafe'
    $suspended=Get-PPOption $Intent 'Suspended'
    $requested=Get-PPOption $Intent 'ShouldMine'
    $safe -is [bool] -and $safe -and $suspended -is [bool] -and -not $suspended -and
        ($ForBenchmark -or ($requested -is [bool] -and $requested))
}

. (Join-Path $PSScriptRoot 'Controller.ps1')
. (Join-Path $PSScriptRoot 'Benchmark.ps1')
. (Join-Path $PSScriptRoot 'MinerTelemetry.ps1')
. (Join-Path $PSScriptRoot 'Installation.ps1')
. (Join-Path $PSScriptRoot 'DockerRuntime.ps1')

Export-ModuleMember -Function *-PP*
