function Publish-PPIntent {
    param([bool]$ShouldMine=$false, [string]$Status='Paused')
    $panelId = if ($Status -eq 'Backend panel open' -and $script:menuWindow) { $script:menuWindow.PanelId } else { '' }
    Write-PPJson $intentPath ([pscustomobject]@{ UpdatedUtc=[DateTime]::UtcNow.ToString('o'); Configuration=$script:configuration;
        ShouldMine=($ShouldMine -and -not $script:userStopped); Status=$Status; PanelId=$panelId;
        TemperatureC=$script:temperatureC; TelemetryAvailable=$script:telemetryAvailable;
        GpuSampleUtc=(Get-PPOption $script:gpuSnapshot 'UpdatedUtc'); SampleGpuList=(Get-PPOption $script:gpuSnapshot 'GpuList');
        ThermalSafe=$script:thermalSafe; Suspended=$script:suspended })
}

function Start-PPBackendWorker {
    Publish-PPIntent
    $parent=Get-Process -Id $PID
    $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $appRoot 'Core\BackendWorker.ps1'),
        '-ParentId',[string]$PID,'-ParentStartedUtc',$parent.StartTime.ToUniversalTime().ToString('o'),'-DataRoot',$dataRoot)
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=Get-PPWindowsPowerShellPath
    $start.Arguments=(@($arguments | ForEach-Object { ConvertTo-PPArgument $_ }) -join ' ')
    $start.UseShellExecute=$false; $start.CreateNoWindow=$true
    $replacement=Start-PPWorkerProcess $start
    if (-not $replacement) {throw 'Windows did not start the mining controller.'}
    $previousWorker=$script:backendWorker
    $script:backendWorker=$replacement
    $script:backendStatus=$null
    if ($previousWorker) {$previousWorker.Dispose()}
}

function Start-PPWorkerProcess {
    param([Diagnostics.ProcessStartInfo]$StartInfo)
    [Diagnostics.Process]::Start($StartInfo)
}

function Complete-PPTrayStartup {
    # A UAC bootstrap is also used at sign-in. Only an explicit manual launch
    # should reset recovery, after any required settings have been saved.
    $script:userStopped=[bool]$configuration.UserStopped
    if ($script:manualMining) {
        $script:userStopped=$false
        $configuration.UserStopped=$false
        Save-PPConfiguration $configuration
        Send-PPBackendRequest $dataRoot 'Retry'
    }
}

function Show-PPTrayError {
    param([Parameter(Mandatory=$true)][string]$Action, [Parameter(Mandatory=$true)][Exception]$Exception)

    $message = "$Action failed: $($Exception.Message)"
    try { Write-PPLog $message } catch { }
    [void][Windows.Forms.MessageBox]::Show($message, 'PearlPilot', 'OK', 'Error')
}

function Stop-PPManagedMiner {
    param([string]$Reason)
    $requestedUtc=[DateTime]::UtcNow
    Publish-PPIntent -Status $Reason
    if (-not $script:backendWorker) { return }
    $deadline=[DateTime]::UtcNow.AddSeconds(25)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $snapshot=Read-PPJson $backendStatusPath
            if (Test-PPStopAcknowledged $snapshot $requestedUtc) { return }
        } catch { }
        if ($script:backendWorker.HasExited) { throw 'Mining controller stopped unexpectedly. Inspect logs before restarting.' }
        Start-Sleep -Milliseconds 100
    }
    throw 'Mining stop has not been confirmed. Check Docker connectivity and controller logs before continuing.'
}

function Switch-PPMining {
    try {
        $stopRequested = $script:manualMining -or $script:miningRequested
        if (-not $stopRequested -and -not $script:isAdministrator) {
            $needsPowerPermission=($null -ne (Get-PPConfiguredMiningWatts $script:configuration)) -or
                (Test-PPPowerPermissionRequired (Get-PPOption $script:backendStatus 'Error' ''))
            if ($needsPowerPermission) {
                # This click authorizes the manual session. Do not persist intent or
                # start the worker until Windows UAC has approved the new instance.
                if (Start-PPAdministratorRestart $appRoot -MineNow) {$script:exitRequested=$true}
                return
            }
        }
        $script:manualMining = -not $stopRequested
        $script:userStopped = $stopRequested
        $script:configuration.UserStopped = $script:userStopped
        Save-PPConfiguration $script:configuration
        if ($script:manualMining) {
            Send-PPBackendRequest $dataRoot 'Retry'
            Write-PPLog 'Manual mining enabled.'
        } else {
            Write-PPLog 'Manual mining disabled.'
            Stop-PPManagedMiner -Reason 'Stopped manually'
        }
    } catch {
        Show-PPTrayError -Action 'Manual mining' -Exception $_.Exception
    }
}

function Set-PPSessionState {
    param([string]$State, [string]$Reason)
    if ($State -eq $script:sessionState) { return }

    $script:sessionState = $State
    if ($State -eq 'Locked') {
        $script:lockedSinceUtc = [DateTime]::UtcNow
    } else {
        $script:lockedSinceUtc = $null
    }
    Write-PPLog "Session is $State ($Reason)."
}

function Request-PPUpdate {
    try {
        if (-not (Test-PPUpdateAvailable $script:backendStatus) -or $script:backendStatus.Operation) { return }
        Set-PPMenuPage $script:menuWindow 'Backend'
        Publish-PPIntent -Status 'Backend panel open'
        Send-PPBackendRequest $dataRoot 'Install' -PanelId $script:menuWindow.PanelId
    } catch { Show-PPTrayError -Action 'Updating WildRig' -Exception $_.Exception }
}

function Update-PPTrayView {
    param($Decision,$MenuTab,[bool]$WorkerExited,[DateTime]$Now)
    $displaySnapshot=Get-PPBackendDisplaySnapshot $script:backendStatus $script:miningRequested $workerExited
    $status = Get-PPTrayStatus $displaySnapshot $decision.Status $temperatureC $workerExited
    Set-PPMenuText $tray.Status $status.Title
    Set-PPMenuText $tray.Detail $status.Detail
    Update-PPTrayDashboard $tray $displaySnapshot $gpuSnapshot $thermalState $now
    $tone = if ($status.HasIssue) { 'Warning' } elseif ($status.Mining) { 'Accent' } else { 'RailText' }
    $tray.Status.ForeColor = $script:menuColors[$tone]
    if ($detailsItem.Available -ne $status.HasIssue) { $detailsItem.Available = $status.HasIssue }
    if ($retryItem.Available -ne $status.CanRetry) { $retryItem.Available = $status.CanRetry }
    $adminItem.Available=(-not $script:isAdministrator) -and (($null -ne (Get-PPConfiguredMiningWatts $configuration)) -or (Test-PPPowerPermissionRequired (Get-PPOption $script:backendStatus 'Error' '')))
    $automaticItem.Text = if ($automaticItem.Checked) { 'Automatic mining · On' } else { 'Automatic mining · Off' }
    $miningAction = if ($manualMining -or $script:miningRequested) { 'Stop mining' } else { 'Mine now' }
    Set-PPMenuText $mineNowItem $miningAction
    $mineNowItem.Enabled = -not $workerExited
    if ($menuTab -eq 'Statistics') {
        Set-PPMenuText $script:menuWindow.Statistics.MineButton $miningAction
        $script:menuWindow.Statistics.MineButton.Enabled = -not $workerExited
        $unavailable = if ($workerExited) { $decision.Status } else { 'Waiting for the mining controller' }
        Update-PPStatisticsPage $script:menuWindow.Statistics $displaySnapshot $script:gpuSnapshot $decision.Status $unavailable `
            -ThermalState $thermalState -TemperatureLimitC ([int]$configuration.TemperatureLimitC) -ReadingSnapshot $script:backendStatus
        Update-PPHistoryPage $script:menuWindow.History $temperatureHistory $gpuSnapshot ([int]$configuration.TemperatureLimitC) $now -ThermalState $thermalState
        Update-PPMiningChart $script:menuWindow.Statistics.MiningPlot $miningHistory $now
    }
    $tip = 'PearlPilot · ' + $status.Title
    $notify.Text = $tip.Substring(0, [Math]::Min(63, $tip.Length))
}
