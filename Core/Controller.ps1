function New-PPControllerState {
    [pscustomobject]@{ State='STOPPED'; Desired=$false; Failures=0; NextAttemptUtc=[DateTime]::MinValue; StartedUtc=$null;
        LastError=''; Backend=''; LastTelemetry=$null; LastHealthyUtc=$null; Reconciled=$false; PowerStatus='Inactive'; PowerConfiguration='' }
}

function Stop-PPControllerMiner {
    param($State, [string]$DataRoot)
    try {
        Stop-PPLegacyMiner $DataRoot
        if ((Read-PPInstallation $DataRoot) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'Backend\container-used'))) {
            Stop-PPDockerMiner (Get-PPBackendIdentity $DataRoot)
        }
    } finally {
        try {Restore-PPMiningPower $DataRoot; $State.PowerStatus='Inactive'}
        catch {$State.PowerStatus='Restoration failed: '+$_.Exception.Message; throw}
    }
    $State.StartedUtc=$null
    $State.LastHealthyUtc=$null
    $State.LastTelemetry=$null
}

function Invoke-PPControllerTick {
    param($State, $Intent, [string]$DataRoot, [DateTime]$NowUtc=[DateTime]::UtcNow, [scriptblock]$CanStart={ $true })
    $configuration=$Intent.Configuration
    $installation=Read-PPInstallation $DataRoot
    $backend=[string](Get-PPOption $configuration 'Backend' 'Docker')
    if ($backend -eq 'Auto') { $backend='Docker' }
    $State.Desired=[bool]$Intent.ShouldMine
    $powerConfiguration=Get-PPMiningPowerSignature $configuration
    if ($State.StartedUtc -and $State.PowerConfiguration -ne $powerConfiguration) {
        Stop-PPControllerMiner $State $DataRoot
    }
    # A cold-start daemon outage must obey the same backoff as a mining crash.
    # Otherwise a slow Docker startup can exhaust all retries in a few seconds.
    if (-not $State.Reconciled -and $State.Failures -gt 0) {
        if ($State.Failures -ge 6 -and $State.Desired) {$State.State='ERROR';return $State}
        if ($NowUtc -lt $State.NextAttemptUtc) {return $State}
    }
    if ($State.Backend -ne $backend -or -not $State.Reconciled) {
        # Reboot/crash reconciliation always stops an inherited miner first. Manual
        # intent is never restored; the UI must reevaluate its current policy.
        Stop-PPControllerMiner $State $DataRoot
        $State.Backend=$backend; $State.Reconciled=$true
    }
    if (-not $State.Desired) {
        Stop-PPControllerMiner $State $DataRoot
        $State.State=if ($Intent.Status -eq 'Stopped manually' -or $Intent.Status -eq 'Disabled') {'STOPPED'} else {'PAUSED'}
        return $State
    }
    if (-not $configuration.Configured) { $State.State='NOT_CONFIGURED'; return $State }
    if ($State.Failures -ge 6) { $State.State='ERROR'; return $State }
    if ($NowUtc -lt $State.NextAttemptUtc) {
        if ($State.State -notin @('DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')) {$State.State='RECOVERING'}
        return $State
    }
    try {
        if ($backend -ne 'Docker') { throw 'Only the isolated Docker backend is supported; native execution is disabled.' }
        if (-not $installation) { $State.State='NOT_CONFIGURED'; $State.LastError='Install a validated Docker backend from the Backend tab in Menu.'; return $State }
        $identity=Get-PPBackendIdentity $DataRoot
        if (-not $State.StartedUtc) {
            if (Test-PPOtherMinerRunning -ExecutablePath (Get-PPOption $configuration 'WildRigPath' '') -OwnedProcessId $null) { throw 'A native WildRig process is already running. Stop it before using Docker.' }
            $State.State='STARTING'
            [void](New-Item -ItemType File -Path (Join-Path $DataRoot 'Backend\container-used') -Force)
            $State.PowerStatus=Start-PPMiningPower $DataRoot $configuration
            $State.PowerConfiguration=$powerConfiguration
            if (-not (& $CanStart)) {throw 'Mining policy or settings changed during GPU power preparation; start cancelled.'}
            [void](Start-PPDockerMiner $identity $configuration $installation)
            $State.StartedUtc=$NowUtc
        }
        $metrics=Get-PPDockerTelemetry $identity $installation
        if ($metrics -and $metrics.ContainerRunning -and -not $metrics.LastShareUtc -and $State.LastTelemetry -and $metrics.Accepted -eq $State.LastTelemetry.Accepted) { $metrics.LastShareUtc=$State.LastTelemetry.LastShareUtc }
        if ($metrics -and $metrics.ContainerRunning) { [void](Invoke-PPDocker @('exec',$identity.Name,'touch','/tmp/pearlpilot.lease') -TimeoutSeconds 5) }
        $State.LastTelemetry=$metrics
        if (-not $metrics -or -not $metrics.ContainerRunning) { throw 'WildRig container exited unexpectedly.' }
        if ($metrics.Hashrate -gt 0 -and $metrics.LastHashUtc -and ($NowUtc-([DateTime]$metrics.LastHashUtc).ToUniversalTime()).TotalSeconds -lt 45 -and $metrics.PoolConnected -eq $true) {
            $State.State='MINING'
            $State.LastHealthyUtc=$NowUtc
            $State.LastError=''
            if (-not $installation.MiningValidated -and $metrics.Accepted -gt 0) {
                $installation.MiningValidated=$true
                Write-PPJson (Join-Path $DataRoot 'Backend\active.json') $installation
            }
            if (($NowUtc-$State.StartedUtc).TotalMinutes -ge 10) { $State.Failures=0; $State.LastError='' }
        } else {
            $lastHealthy=if ($State.LastHealthyUtc) {$State.LastHealthyUtc} else {$State.StartedUtc}
            if (($NowUtc-$lastHealthy).TotalSeconds -gt 120) {throw 'No recent PearlHash work or pool connectivity for 120 seconds.'}
            $State.State=if($State.LastHealthyUtc){'RECOVERING'}else{'STARTING'}
        }
    } catch {
        $failure=$_.Exception.Message
        try { Stop-PPControllerMiner $State $DataRoot } catch { $failure += ' Cleanup: ' + $_.Exception.Message }
        $State.PowerStatus='Failed: '+$failure
        # Probationary update failed: restore last proven image for the next tick.
        if ($backend -eq 'Docker' -and $installation -and -not $installation.MiningValidated) {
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
    $State.Failures++
    if (Test-PPPowerPermissionRequired $ErrorMessage) {$State.Failures=6} # Retrying cannot obtain an administrator token.
    $State.LastError=$ErrorMessage
    $State.State=if ($ErrorMessage -match 'GPU_UNAVAILABLE|could not select device driver|nvidia-container|CUDA initialization') {'GPU_UNAVAILABLE'} elseif ($ErrorMessage -match 'DOCKER_UNAVAILABLE|connect.*docker|docker.*connect|daemon|pipe') {'DOCKER_UNAVAILABLE'} elseif ($State.Failures -ge 6) {'ERROR'} else {'RECOVERING'}
    $State.NextAttemptUtc=$NowUtc.AddSeconds([Math]::Min(300,5*[Math]::Pow(2,$State.Failures-1)) + (Get-Random -Minimum 0 -Maximum 4))
}
