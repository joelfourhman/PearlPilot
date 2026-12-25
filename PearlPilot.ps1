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
$created = $false
$mutex = New-Object Threading.Mutex($true, "Local\$(Get-PPStartupTaskName)", [ref]$created)
if (-not $created) { $mutex.Dispose(); exit 0 }
$dataRoot = Initialize-PPDataRoot
$shutdownSignal = New-PPTrayShutdownSignal -AppRoot $appRoot -DataRoot $dataRoot
$iconPath = Join-Path $appRoot 'Assets\PearlPilot.ico'
$script:isAdministrator=Test-PPAdministrator
$script:configuration = Get-PPConfiguration
$startupPlan = Get-PPStartupPlan $configuration -Setup:$Setup -MineNow:$MineNow
if ($startupPlan.RegisterStartup) {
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
$script:dailyHistory = New-PPDailyHistory $dataRoot
$script:lastReconcileUtc = [DateTime]::UtcNow
$script:manualMining = $startupPlan.MineNow
$script:miningRequested = $false
$script:menuWindow = $null
$script:requestedMenuTab = ''
$script:suspended = $false
$script:backendWorker = $null
$script:backendStatus = $null
$script:lastIntentUtc = [DateTime]::MinValue
$script:lastLoopUtc = [DateTime]::UtcNow
$script:userStopped = [bool]$configuration.UserStopped
$intentPath = Join-Path $dataRoot 'Runtime\backend-intent.json'
$backendStatusPath = Join-Path $dataRoot 'Runtime\backend-status.json'

. (Join-Path $appRoot 'Core\TrayActions.ps1')
Start-PPBackendWorker

if ($startupPlan.NeedsSetup) {
    if ($startupPlan.Errors.Count) {
        [void][Windows.Forms.MessageBox]::Show(($startupPlan.Errors -join [Environment]::NewLine),
            'Review saved settings before mining','OK','Warning')
    }
    if (-not (Show-PPMenu -Setup)) {
        $shutdownSignal.Dispose()
        $mutex.ReleaseMutex()
        $mutex.Dispose()
        exit 0
    }
}

Complete-PPTrayStartup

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
        if (-not $script:backendWorker -or $script:backendWorker.HasExited) {
            Start-PPBackendWorker
        }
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
        if ($shutdownSignal.WaitOne(0)) {break}
        [Windows.Forms.Application]::DoEvents()

        if ($script:menuWindow -and $script:menuWindow.Form.IsDisposed) {
            if ($script:menuWindow.Form.Tag) {
                $script:lockedSinceUtc = if ($sessionState -eq 'Locked') { [DateTime]::UtcNow } else { $null }
                $script:gpuPoller.LastStartedUtc = [DateTime]::MinValue
                $script:gpuPoller.Snapshot = $null
                $automaticItem.Checked = [bool]$configuration.AutomaticMining
                $script:userStopped = [bool]$configuration.UserStopped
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
        $workerCooling=(Get-PPOption $script:backendStatus 'Cooling' $false) -and
            (Test-PPFreshTimestamp (Get-PPOption $script:backendStatus 'UpdatedUtc') -NowUtc $now)
        if ($workerCooling) {
            $thermalState.Safe=$false
            if ($telemetryAvailable) {$thermalState.Warning='Cooling'}
        }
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
        $workerExited=(-not $script:backendWorker -or $script:backendWorker.HasExited)
        if ($workerExited) {
            $decision=[pscustomobject]@{ ShouldMine=$false; Status='ERROR: Mining controller exited; choose Retry mining controller' }
        }
        $script:miningRequested=$decision.ShouldMine
        if (($now-$script:lastIntentUtc).TotalSeconds -ge 1 -or $menuTab -ne $lastMenuTab) {
            Publish-PPIntent -ShouldMine $script:miningRequested -Status $decision.Status
            $script:lastIntentUtc=$now
            $lastMenuTab=$menuTab
            try { $script:backendStatus=Read-PPJson $backendStatusPath } catch { }
            try {
                $current=Get-PPBackendDisplaySnapshot $script:backendStatus $script:miningRequested $workerExited $now
                Update-PPDailyHistory $dailyHistory $current $gpuSnapshot $now
                if ($menuTab -eq 'History' -and $script:menuWindow.Activity.Section -eq 'Performance') {
                    Update-PPPerformancePage $script:menuWindow.Activity.Performance $dailyHistory $gpuSnapshot $now
                }
            } catch {$dailyHistory.Warning='Daily performance readings are temporarily unavailable.'}
            if ($maintenanceOpen) {
                if ($workerExited) { Update-PPBackendPage $script:menuWindow.Backend $null $decision.Status }
                else { Update-PPBackendPage $script:menuWindow.Backend $script:backendStatus 'Waiting for the mining controller.' }
            }

        }
        Update-PPTrayView $decision $menuTab $workerExited $now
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
    Save-PPDailyHistory $dailyHistory -Force
    Stop-PPGpuPoller $gpuPoller
    if ($script:menuWindow) { $script:menuWindow.Form.Dispose() }
    Unregister-Event -SourceIdentifier 'PearlPilot.Session' -ErrorAction SilentlyContinue
    Unregister-Event -SourceIdentifier 'PearlPilot.Power' -ErrorAction SilentlyContinue
    Unregister-Event -SourceIdentifier 'PearlPilot.Ending' -ErrorAction SilentlyContinue
    $notify.Visible = $false
    $notify.Dispose()
    $menu.Dispose()
    $appIcon.Dispose()
    $shutdownSignal.Dispose()
    if ($script:backendWorker) {$script:backendWorker.Dispose()}
    try { Write-PPLog 'PearlPilot stopped.' }
    finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}
