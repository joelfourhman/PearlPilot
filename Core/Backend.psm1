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

. (Join-Path $PSScriptRoot 'Controller.ps1')
. (Join-Path $PSScriptRoot 'Benchmark.ps1')
. (Join-Path $PSScriptRoot 'MinerTelemetry.ps1')
. (Join-Path $PSScriptRoot 'Installation.ps1')
. (Join-Path $PSScriptRoot 'DockerRuntime.ps1')

Export-ModuleMember -Function *-PP*
