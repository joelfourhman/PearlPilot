[CmdletBinding()]
param([switch]$Setup, [switch]$MineNow, [int]$RestartParentId=0, [string]$RestartParentStartedUtc='', [string]$RestartUserSid='')

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$appRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $appRoot 'Core\PearlPilot.psm1') -Force
if ($RestartParentId -eq 0) {
    if (Request-PPStartupElevation -AppRoot $appRoot -Setup:$Setup -MineNow:$MineNow) {exit 0}
}
try { Initialize-PPTaskbarIdentity } catch { } # Branding failure must not prevent safe supervision.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
. (Join-Path $appRoot 'Core\Menu.ps1')

if ($RestartParentId -gt 0) {
    if (-not (Test-PPAdministrator) -or $RestartUserSid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
        [void][Windows.Forms.MessageBox]::Show('Restart PearlPilot with administrator permission for the same Windows account. A different account would use different settings.','PearlPilot','OK','Error')
        exit 1
    }
    $deadline=[DateTime]::UtcNow.AddSeconds(45)
    while (Test-PPOwnedProcess $RestartParentId ([DateTime]::Parse($RestartParentStartedUtc))) {
        if ([DateTime]::UtcNow -ge $deadline) {throw 'The previous PearlPilot instance has not exited. Exit it before restarting.'}
        Start-Sleep -Milliseconds 100
    }
}
$dataRoot = Initialize-PPDataRoot
$iconPath = Join-Path $appRoot 'Assets\PearlPilot.ico'
$script:isAdministrator=Test-PPAdministrator
$script:configuration = Get-PPConfiguration
if ($configuration.StartWithWindows) {
    try {Enable-PPStartup -AppRoot $appRoot}
    catch {Write-PPLog ('Sign-in task update failed: '+$_.Exception.Message)}
}
$script:exitRequested = $false
$script:sessionState = Get-PPCurrentSessionState
$script:lockedSinceUtc = if ($sessionState -eq 'Locked') { [DateTime]::UtcNow } else { $null }
$script:temperatureC = $null
$script:telemetryAvailable = $false
$script:gpuSnapshot = $null
$script:thermalSafe = $true
$script:thermalState = New-PPThermalState
$script:gpuPoller = New-PPGpuPoller
$script:temperatureHistory = New-PPTemperatureHistory
$script:miningHistory = New-PPMiningHistory
$script:lastReconcileUtc = [DateTime]::UtcNow
$script:manualMining = [bool]$MineNow
$script:miningRequested = $false
$script:menuWindow = $null
$script:requestedMenuTab = ''
$script:suspended = $false
$script:backendWorker = $null
$script:backendStatus = $null
$script:lastIntentUtc = [DateTime]::MinValue
$script:lastLoopUtc = [DateTime]::UtcNow
$script:userStopped = [bool]$configuration.UserStopped
if ($MineNow) { $script:userStopped=$false; $configuration.UserStopped=$false; Save-PPConfiguration $configuration }
$intentPath = Join-Path $dataRoot 'Runtime\backend-intent.json'
$backendStatusPath = Join-Path $dataRoot 'Runtime\backend-status.json'

function Publish-PPIntent {
    param([bool]$ShouldMine=$false, [string]$Status='Paused')
    $panelId = if ($Status -eq 'Backend panel open' -and $script:menuWindow) { $script:menuWindow.PanelId } else { '' }
    Write-PPJson $intentPath ([pscustomobject]@{ UpdatedUtc=[DateTime]::UtcNow.ToString('o'); Configuration=$script:configuration;
        ShouldMine=($ShouldMine -and -not $script:userStopped); Status=$Status; PanelId=$panelId;
        TemperatureC=$script:temperatureC; TelemetryAvailable=$script:telemetryAvailable })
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
    $script:backendWorker=[Diagnostics.Process]::Start($start)
    if ($script:manualMining -or $RestartParentId -gt 0) {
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

$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -replace '[^A-Za-z0-9]', '-'
$created = $false
$mutex = New-Object Threading.Mutex($true, "Local\PearlPilot-$sid", [ref]$created)
if (-not $created) { exit 0 }
Start-PPBackendWorker

if ($Setup -or -not [bool]$configuration.Configured) {
    if (-not (Show-PPMenu -Setup)) {
        $mutex.ReleaseMutex()
        $mutex.Dispose()
        exit 0
    }
}

$notify = New-Object Windows.Forms.NotifyIcon
$appIcon = New-Object Drawing.Icon($iconPath)
$notify.Icon = $appIcon
$notify.Text = 'PearlPilot: starting'
$notify.Visible = $true

$tray = New-PPTrayPopup $appIcon
$menu = $tray.Menu

$mineNowItem = Add-PPTrayAction $menu $(if ($manualMining) { 'Stop mining' } else { 'Mine now' }) -Primary
$mineNowItem.Add_Click({ Switch-PPMining })
$menuItem = Add-PPTrayAction $menu 'Open Menu'
$menuItem.Add_Click({ $script:requestedMenuTab = 'Statistics' })

$automaticItem = Add-PPTrayAction $menu 'Automatic mining'
$automaticItem.Checked = [bool]$configuration.AutomaticMining
$automaticItem.Add_Click({
    $previous = [bool]$configuration.AutomaticMining
    try {
        $script:configuration.AutomaticMining = -not $previous
        Save-PPConfiguration -Configuration $configuration
        $automaticItem.Checked = [bool]$configuration.AutomaticMining
        if ($configuration.AutomaticMining) {
            $script:userStopped=$false; $configuration.UserStopped=$false; Save-PPConfiguration $configuration
        }
    } catch {
        $script:configuration.AutomaticMining = $previous
        $automaticItem.Checked = $previous
        Show-PPTrayError -Action 'Saving automatic-mining preference' -Exception $_.Exception
    }
})

$detailsItem = Add-PPTrayAction $menu 'View backend details'
$detailsItem.Available = $false
$detailsItem.Add_Click({ $script:requestedMenuTab = 'Backend' })
$retryItem = Add-PPTrayAction $menu 'Retry mining controller'
$retryItem.Available = $false
$retryItem.Add_Click({
    try {
        Send-PPBackendRequest $dataRoot 'Retry'
        Write-PPLog 'Mining controller retry requested.'
    } catch { Show-PPTrayError -Action 'Retrying mining controller' -Exception $_.Exception }
})
$adminItem=Add-PPTrayAction $menu 'Restart as administrator'
$adminItem.Available=$false
$adminItem.Add_Click({
    try {
        if (Start-PPAdministratorRestart $appRoot) {$script:exitRequested=$true}
    } catch {Show-PPTrayError -Action 'Restarting as administrator' -Exception $_.Exception}
})
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))

$exitItem = Add-PPTrayAction $menu 'Exit PearlPilot'
$exitItem.Add_Click({ $script:exitRequested = $true })

$notify.ContextMenuStrip = $menu
$notify.Add_DoubleClick({ $menuItem.PerformClick() })

try {
    Register-ObjectEvent `
        -InputObject ([Microsoft.Win32.SystemEvents]) `
        -EventName SessionSwitch `
        -SourceIdentifier 'PearlPilot.Session' | Out-Null
    Register-ObjectEvent `
        -InputObject ([Microsoft.Win32.SystemEvents]) `
        -EventName PowerModeChanged `
        -SourceIdentifier 'PearlPilot.Power' | Out-Null
    Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) -EventName SessionEnding -SourceIdentifier 'PearlPilot.Ending' | Out-Null
    Write-PPLog 'PearlPilot started.'
    if ($manualMining) { Write-PPLog 'Manual mining enabled at launch.' }

    $lastMenuTab = ''
    while (-not $exitRequested) {
        [Windows.Forms.Application]::DoEvents()

        if ($script:menuWindow -and $script:menuWindow.Form.IsDisposed) {
            if ($script:menuWindow.Form.Tag) {
                $script:lockedSinceUtc = if ($sessionState -eq 'Locked') { [DateTime]::UtcNow } else { $null }
                $script:gpuPoller.LastStartedUtc = [DateTime]::MinValue
                $script:gpuPoller.Snapshot = $null
                $automaticItem.Checked = [bool]$configuration.AutomaticMining
            }
            $script:menuWindow = $null
        }
        if ($script:requestedMenuTab -and -not $exitRequested) {
            $initialTab = $script:requestedMenuTab
            $script:requestedMenuTab = ''
            try { Show-PPMenu -InitialTab $initialTab }
            catch { Show-PPTrayError -Action 'Opening Menu' -Exception $_.Exception }
        }
        $menuTab = if ($script:menuWindow) { $script:menuWindow.SelectedPage } else { '' }

        foreach ($event in @(Get-Event -SourceIdentifier 'PearlPilot.Session' -ErrorAction SilentlyContinue)) {
            $reason = [string]$event.SourceEventArgs.Reason
            if ($reason -eq 'SessionLock') { Set-PPSessionState -State Locked -Reason $reason }
            if ($reason -eq 'SessionUnlock') { Set-PPSessionState -State Unlocked -Reason $reason }
            Remove-Event -EventIdentifier $event.EventIdentifier -ErrorAction SilentlyContinue
        }
        foreach ($event in @(Get-Event -SourceIdentifier 'PearlPilot.Power' -ErrorAction SilentlyContinue)) {
            $mode = [string]$event.SourceEventArgs.Mode
            if ($mode -eq 'Suspend') { $script:suspended=$true; Set-PPSessionState -State Unknown -Reason Suspend }
            if ($mode -eq 'Resume') { $script:suspended=$false; $script:lockedSinceUtc=$null; Set-PPSessionState -State (Get-PPCurrentSessionState) -Reason Resume }
            Remove-Event -EventIdentifier $event.EventIdentifier -ErrorAction SilentlyContinue
        }

        if (@(Get-Event -SourceIdentifier 'PearlPilot.Ending' -ErrorAction SilentlyContinue).Count) {
            $script:exitRequested=$true
            Stop-PPManagedMiner -Reason 'Windows session ending'
            break
        }
        $now = [DateTime]::UtcNow
        if (($now-$script:lastLoopUtc).TotalSeconds -gt 20) {
            $script:sessionState='Unknown'; $script:lockedSinceUtc=$null
            Set-PPSessionState -State (Get-PPCurrentSessionState) -Reason 'Resume or supervision gap'
            $script:gpuPoller.LastStartedUtc=[DateTime]::MinValue
            $script:gpuPoller.Snapshot=$null
        }
        $script:lastLoopUtc=$now
        if (($now - $lastReconcileUtc).TotalSeconds -ge 30) {
            Set-PPSessionState -State (Get-PPCurrentSessionState) -Reason Reconciliation
            $script:lastReconcileUtc = $now
        }

        Update-PPGpuPoller $gpuPoller ([string]$configuration.GpuList) $now
        $script:gpuSnapshot = $gpuPoller.Snapshot
        $script:telemetryAvailable = (Get-PPOption $gpuSnapshot 'Available' $false) -and (Get-PPTelemetryFreshness $gpuSnapshot $now).Fresh
        $script:temperatureC = if ($telemetryAvailable) { Get-PPOption $gpuSnapshot 'TemperatureC' } else { $null }
        Update-PPMiningHistory $miningHistory $script:backendStatus ($configuration.PoolUrl+'|'+$configuration.Wallet) $now

        $previousWarning = $thermalState.Warning
        $previousCutoffs = $thermalState.Cutoffs
        $previousRestarts = $thermalState.Restarts
        Update-PPThermalState $thermalState $temperatureC $telemetryAvailable ([int]$configuration.TemperatureLimitC) `
            $script:backendStatus $script:miningRequested -CancelRecovery:$script:userStopped -NowUtc $now
        $script:thermalSafe = $thermalState.Safe
        if ($thermalState.Cutoffs -gt $previousCutoffs) {
            Write-PPLog ('Mining stopped by heat protection. This run: {0} heat stops, {1} heat restarts.' -f $thermalState.Cutoffs,$thermalState.Restarts)
        }
        if ($thermalState.Warning -ne $previousWarning -and $thermalState.Warning -in @('NearLimit','Cooling')) {
            $heatMessage = if ($thermalState.Warning -eq 'Cooling') {
                'GPU at {0} °C. Mining is blocked by heat protection until {1} °C or below.' -f $temperatureC,([int]$configuration.TemperatureLimitC - 10)
            } else { 'GPU at {0} °C, near the {1} °C mining cutoff.' -f $temperatureC,$configuration.TemperatureLimitC }
            Write-PPLog $heatMessage
        }
        if ($thermalState.Restarts -gt $previousRestarts) {
            Write-PPLog ('Mining resumed after cooling. This run: {0} heat stops, {1} heat restarts.' -f $thermalState.Cutoffs,$thermalState.Restarts)
        }
        Update-PPTemperatureHistory $temperatureHistory $gpuSnapshot ([string]$configuration.GpuList) $thermalState.Cutoffs $thermalState.Restarts $now

        $decision = Get-PPMiningDecision `
            -SessionState $sessionState `
            -LockedSinceUtc $lockedSinceUtc `
            -NowUtc $now `
            -DelayMinutes ([int]$configuration.LockDelayMinutes) `
            -AutomaticMining ([bool]$configuration.AutomaticMining) `
            -ManualMining $manualMining `
            -TelemetryAvailable $telemetryAvailable `
            -ThermalSafe $thermalSafe `
            -IdleMinutes ([int]$configuration.IdleMinutes) `
            -IdleSeconds (Get-PPIdleSeconds) `
            -WorkloadBlocked (Test-PPGamingProcess $configuration.GamingProcesses) `
            -Suspended $suspended

        if ($script:userStopped) { $decision=[pscustomobject]@{ ShouldMine=$false; Status='Stopped manually' } }
        $menuPause=Get-PPMenuPolicyPause $script:menuWindow
        if ($menuPause) { $decision=[pscustomobject]@{ ShouldMine=$false; Status=$menuPause } }
        $maintenanceOpen=$menuTab -eq 'History' -and $script:menuWindow.Activity.Section -eq 'Tools'
        if ($maintenanceOpen) { $decision=[pscustomobject]@{ ShouldMine=$false; Status='Backend panel open' } }
        $workerExited=$script:backendWorker.HasExited
        if ($workerExited) {
            $decision=[pscustomobject]@{ ShouldMine=$false; Status='ERROR: Mining controller exited; restart PearlPilot' }
        }
        $script:miningRequested=$decision.ShouldMine
        if (($now-$script:lastIntentUtc).TotalSeconds -ge 1 -or $menuTab -ne $lastMenuTab) {
            Publish-PPIntent -ShouldMine $script:miningRequested -Status $decision.Status
            $script:lastIntentUtc=$now
            $lastMenuTab=$menuTab
            try { $script:backendStatus=Read-PPJson $backendStatusPath } catch { }
            if ($maintenanceOpen) {
                if ($workerExited) { Update-PPBackendPage $script:menuWindow.Backend $null $decision.Status }
                else { Update-PPBackendPage $script:menuWindow.Backend $script:backendStatus 'Waiting for the mining controller.' }
            }

        }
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
        Start-Sleep -Milliseconds 100
    }
} catch {
    Write-PPLog ('Fatal error: ' + $_.Exception.ToString())
    [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'PearlPilot stopped', 'OK', 'Error')
} finally {
    try {
        Stop-PPManagedMiner -Reason 'PearlPilot exited'
        if ($script:backendWorker -and -not $script:backendWorker.WaitForExit(10000)) {
            throw 'Mining controller shutdown is still in progress; the next launch will wait for its backend lock.'
        }
    } catch { Write-PPLog $_.Exception.Message }
    Stop-PPGpuPoller $gpuPoller
    if ($script:menuWindow) { $script:menuWindow.Form.Dispose() }
    Unregister-Event -SourceIdentifier 'PearlPilot.Session' -ErrorAction SilentlyContinue
    Unregister-Event -SourceIdentifier 'PearlPilot.Power' -ErrorAction SilentlyContinue
    Unregister-Event -SourceIdentifier 'PearlPilot.Ending' -ErrorAction SilentlyContinue
    $notify.Visible = $false
    $notify.Dispose()
    $menu.Dispose()
    $appIcon.Dispose()
    try { $mutex.ReleaseMutex(); $mutex.Dispose() } catch { }
    Write-PPLog 'PearlPilot stopped.'
}
