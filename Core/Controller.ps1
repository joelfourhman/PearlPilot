function New-PPControllerState {
    [pscustomobject]@{ State='STOPPED'; Desired=$false; StopPending=$false; Failures=0; MiningFailures=0; NextAttemptUtc=[DateTime]::MinValue; StartedUtc=$null;
        LastError=''; Backend=''; LastTelemetry=$null; LastHealthyUtc=$null; Reconciled=$false; PowerStatus='Inactive'; PowerConfiguration='' }
}

function Stop-PPControllerMiner {
    param($State, [string]$DataRoot)
    # Power restoration runs even when Docker is unavailable. Never renew this
    # run again, even if the container survives and its lease has not expired.
    $State.StopPending=$true
    $State.StartedUtc=$null
    $State.LastHealthyUtc=$null
    $State.LastTelemetry=$null
    $State.PowerConfiguration=''
    try {
        Stop-PPLegacyMiner $DataRoot
        if ((Read-PPInstallation $DataRoot) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'Backend\container-used'))) {
            Stop-PPDockerMiner (Get-PPBackendIdentity $DataRoot)
        }
    } finally {
        try {Restore-PPMiningPower $DataRoot; $State.PowerStatus='Inactive'}
        catch {$State.PowerStatus='Restoration failed: '+$_.Exception.Message; throw}
    }
    $State.StopPending=$false
}

function Test-PPDockerUnavailable {
    param([string]$ErrorMessage)
    # Accept the explicit marker and older CLI diagnostics in persisted state.
    # A response *from* the daemon (missing image, conflict, GPU error) is not
    # evidence that the engine is down. Permissions also require intervention.
    if ($ErrorMessage -match 'access is denied|permission denied|GPU_UNAVAILABLE|could not select device driver|nvidia-container|CUDA initialization') {return $false}
    $message=$ErrorMessage -replace '^(?:Docker failed:\s*)?(?:docker:\s*)?', ''
    $message -match '^DOCKER_UNAVAILABLE\b|^(?:cannot|failed to) connect to (?:the )?docker (?:daemon|api)\b' -or
        $message -match '^(?:error during connect:.*)?open (?:[/\\]{2}\.[/\\]pipe[/\\]docker\S*|/var/run/docker\.sock):' -or
        $message -match '^error during connect:.*(?:connection refused|timed out|cannot find the file|no such file)'
}

function Reset-PPDockerRecovery {
    param($State)
    if (Test-PPDockerUnavailable $State.LastError) {
        $State.Failures=$State.MiningFailures
        $State.NextAttemptUtc=[DateTime]::MinValue
        $State.LastError=''
        if ($State.State -eq 'DOCKER_UNAVAILABLE') {$State.State='STOPPED'}
    }
}

function Invoke-PPControllerTick {
    param($State, $Intent, [string]$DataRoot, [DateTime]$NowUtc=[DateTime]::UtcNow, [scriptblock]$CanStart={ $true })
    $configuration=$Intent.Configuration
    $installation=Read-PPInstallation $DataRoot
    $backend=[string](Get-PPOption $configuration 'Backend' 'Docker')
    if ($backend -eq 'Auto') { $backend='Docker' }
    $newPause=$State.Desired -and -not $Intent.ShouldMine
    $State.Desired=[bool]$Intent.ShouldMine
    $powerConfiguration=Get-PPMiningPowerSignature $configuration
    $invalidateRun=$State.StartedUtc -and (-not $State.Desired -or -not $installation -or
        -not $configuration.Configured -or $State.PowerConfiguration -ne $powerConfiguration)
    # A previously confirmed stop is sufficient to repair settings while starts
    # are blocked. A failed stop or outstanding power restoration still blocks it.
    if (-not $State.Desired -and $Intent.Status -eq 'Saving settings' -and $State.Reconciled -and
        -not $State.StopPending -and -not $State.StartedUtc -and $State.Backend -eq $backend) {
        $State.State='PAUSED'
        return $State
    }
    # A new stop wins immediately. Repeated cleanup attempts (even while idle)
    # and cold starts respect the same deadline and permanent failure limit.
    if (-not $newPause -and -not $invalidateRun) {
        if ($State.Failures -ge 6 -and -not (Test-PPDockerUnavailable $State.LastError)) {
            $State.State='ERROR'
            return $State
        }
        if ($NowUtc -lt $State.NextAttemptUtc) {
            if ($State.State -notin @('DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')) {$State.State='RECOVERING'}
            return $State
        }
    }
    if ($State.StopPending -or $invalidateRun -or -not $State.Desired -or $State.Backend -ne $backend -or -not $State.Reconciled) {
        try {Stop-PPControllerMiner $State $DataRoot}
        catch {Set-PPRecovery $State $_.Exception.Message $NowUtc; return $State}
        $State.Backend=$backend; $State.Reconciled=$true
        Reset-PPDockerRecovery $State
    }
    if (-not $State.Desired) {
        $State.State=if ($Intent.Status -eq 'Stopped manually' -or $Intent.Status -eq 'Disabled') {'STOPPED'} else {'PAUSED'}
        return $State
    }
    if (-not $configuration.Configured) { $State.State='NOT_CONFIGURED'; return $State }
    if ($State.MiningFailures -ge 6) { $State.State='ERROR'; return $State }
    $candidateFailed=$false
    try {
        if ($backend -ne 'Docker') { throw 'Only the isolated Docker backend is supported; native execution is disabled.' }
        if (-not $installation) { $State.State='NOT_CONFIGURED'; $State.LastError='Install a validated Docker backend from the Backend tab in Menu.'; return $State }
        $identity=Get-PPBackendIdentity $DataRoot
        if (-not $State.StartedUtc) {
            if (Test-PPOtherMinerRunning -ExecutablePath (Get-PPOption $configuration 'WildRigPath' '') -OwnedProcessId $null) { throw 'A native WildRig process is already running. Stop it before using Docker.' }
            $State.State='STARTING'
            Assert-PPMiningAuthorized $CanStart
            [void](New-Item -ItemType File -Path (Join-Path $DataRoot 'Backend\container-used') -Force)
            $State.PowerStatus=Start-PPMiningPower $DataRoot $configuration
            $State.PowerConfiguration=$powerConfiguration
            Assert-PPMiningAuthorized $CanStart
            [void](Start-PPDockerMiner $identity $configuration $installation -CanStart $CanStart)
            Reset-PPDockerRecovery $State
            $State.StartedUtc=$NowUtc
        }
        Assert-PPMiningAuthorized $CanStart
        $metrics=Get-PPDockerTelemetry $identity $installation
        if ($metrics -and $metrics.ContainerRunning -and -not $metrics.LastShareUtc -and $State.LastTelemetry -and $metrics.Accepted -eq $State.LastTelemetry.Accepted) { $metrics.LastShareUtc=$State.LastTelemetry.LastShareUtc }
        Assert-PPMiningAuthorized $CanStart
        if (-not $metrics -or -not $metrics.ContainerRunning) {
            $candidateFailed=$true
            throw 'WildRig container exited unexpectedly.'
        }
        [void](Invoke-PPDocker @('exec',$identity.Name,'touch','/tmp/pearlpilot.lease') -TimeoutSeconds 5)
        Assert-PPMiningAuthorized $CanStart
        $State.LastTelemetry=$metrics
        if ($metrics.Hashrate -gt 0 -and $metrics.LastHashUtc -and ($NowUtc-([DateTime]$metrics.LastHashUtc).ToUniversalTime()).TotalSeconds -lt 45 -and $metrics.PoolConnected -eq $true) {
            $State.State='MINING'
            $State.LastHealthyUtc=$NowUtc
            $State.LastError=''
            if (-not $installation.MiningValidated -and $metrics.Accepted -gt 0) {
                $installation.MiningValidated=$true
                Write-PPJson (Join-Path $DataRoot 'Backend\active.json') $installation
            }
            if (($NowUtc-$State.StartedUtc).TotalMinutes -ge 10) { $State.Failures=0; $State.MiningFailures=0 }
        } else {
            $lastHealthy=if ($State.LastHealthyUtc) {$State.LastHealthyUtc} else {$State.StartedUtc}
            if (($NowUtc-$lastHealthy).TotalSeconds -gt 120) {throw 'No recent PearlHash work or pool connectivity for 120 seconds.'}
            $State.State=if($State.LastHealthyUtc){'RECOVERING'}else{'STARTING'}
        }
    } catch [OperationCanceledException] {
        # Losing permission is an ordinary pause. Only failed cleanup enters recovery.
        $State.Desired=$false
        try {
            Stop-PPControllerMiner $State $DataRoot
            Reset-PPDockerRecovery $State
            $State.State='PAUSED'; $State.LastError=''
        } catch {Set-PPRecovery $State $_.Exception.Message $NowUtc}
    } catch {
        $failure=$_.Exception.Message
        try { Stop-PPControllerMiner $State $DataRoot } catch { $failure += ' Cleanup: ' + $_.Exception.Message }
        # Only a failed candidate run warrants rollback. Connectivity, policy,
        # power and other preparation failures are independent of the image.
        if ($candidateFailed -and -not $installation.MiningValidated) {
            $previous=Read-PPInstallation $DataRoot 'previous'
            if ($previous -and $previous.MiningValidated -and $previous.Image -ne $installation.Image) {
                try {
                    Assert-PPInstallationImage (Get-PPBackendIdentity $DataRoot) $previous
                    Set-PPActiveInstallation $DataRoot $previous -Rollback
                    $failure += ' Rolled back to last known-good image.'
                } catch { $failure += ' Rollback unavailable: ' + $_.Exception.Message }
            }
        }
        Set-PPRecovery $State $failure $NowUtc
    }
    $State
}

function Set-PPRecovery {
    param($State, [string]$ErrorMessage, [DateTime]$NowUtc=[DateTime]::UtcNow)
    # Failures drives the current backoff. A separate mining count survives
    # engine outages, which neither consume nor reset the crash budget.
    $unavailable=Test-PPDockerUnavailable $ErrorMessage
    if ($unavailable) {
        $State.Failures=if (Test-PPDockerUnavailable $State.LastError) {[Math]::Min(6,$State.Failures+1)} else {1}
    } else {
        $State.MiningFailures=[Math]::Min(6,$State.MiningFailures+1)
        if (Test-PPPowerPermissionRequired $ErrorMessage) {$State.MiningFailures=6}
        $State.Failures=$State.MiningFailures
    }
    $State.LastError=$ErrorMessage
    $State.State=if ($ErrorMessage -match 'GPU_UNAVAILABLE|could not select device driver|nvidia-container|CUDA initialization') {'GPU_UNAVAILABLE'} elseif ($unavailable) {'DOCKER_UNAVAILABLE'} elseif ($State.Failures -ge 6) {'ERROR'} else {'RECOVERING'}
    $State.NextAttemptUtc=$NowUtc.AddSeconds([Math]::Min(300,5*[Math]::Pow(2,$State.Failures-1)) + (Get-Random -Minimum 0 -Maximum 4))
}
