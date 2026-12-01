Set-StrictMode -Version 2.0

Import-Module (Join-Path $PSScriptRoot 'Backend.psm1') -Force

function Get-PPDataRoot {
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PearlPilot'
}

function Initialize-PPDataRoot {
    param([string]$DataRoot=(Get-PPDataRoot))
    $root = [IO.Path]::GetFullPath($DataRoot)
    foreach ($directory in @($root, (Join-Path $root 'Logs'), (Join-Path $root 'Runtime'))) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }
    $root
}

function Initialize-PPTaskbarIdentity {
    # Set before creating windows so Explorer groups the pearl-icon forms under
    # PearlPilot instead of the PowerShell host's taskbar identity.
    if (-not ('PearlPilot.TaskbarIdentity' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System.Runtime.InteropServices;
namespace PearlPilot {
    public static class TaskbarIdentity {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
    }
}
'@
    }
    [Runtime.InteropServices.Marshal]::ThrowExceptionForHR(
        [PearlPilot.TaskbarIdentity]::SetCurrentProcessExplicitAppUserModelID('PearlPilot.Desktop'))
}

function Get-PPWindowsPowerShellPath {
    $command = Get-Command powershell.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1
    if (-not $command.Source -or -not (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        throw 'Windows PowerShell 5.1 was not found.'
    }
    $command.Source
}

function Get-PPWindowsScriptHostPath {
    $path = Join-Path $env:SystemRoot 'System32\wscript.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'Windows Script Host was not found.'
    }
    $path
}

function Get-PPConfiguration {
    param([string]$DataRoot=(Get-PPDataRoot))

    $root = Initialize-PPDataRoot -DataRoot $DataRoot
    $configPath = Join-Path $root 'config.json'
    $configuration = [pscustomobject]@{
        Configured = $false
        Wallet = ''
        WorkerName = 'pearlpilot'
        GpuList = '0'
        LockDelayMinutes = 3
        TemperatureLimitC = 82
        IdleMinutes = 0
        GamingProcesses = ''
        AutomaticMining = $true
        AutomaticUpdates = $false
        StartWithWindows = $true
        PoolUrl = 'pool.pearlhash.xyz:9000'
        PearlHashKernel = '2'
        GpuIntensity = ''
        MiningPowerLimitWatts = $null
        UserStopped = $false
    }

    if (Test-Path -LiteralPath $configPath) {
        try {
            $saved = Read-PPJson $configPath
            foreach ($property in $saved.PSObject.Properties.Name) {
                $configuration | Add-Member NoteProperty $property $saved.$property -Force
            }
        } catch { throw "Cannot read saved settings at $configPath. Repair or restore this file before starting PearlPilot. $($_.Exception.Message)" }
    }

    # Migrate the earlier power controls to a single wattage; preserve the lowest
    # enabled limit rather than increasing any previously configured mining cap.
    if ($null -eq $configuration.MiningPowerLimitWatts -and (Get-PPOption $configuration 'MiningPowerEnabled' $false)) {
        $limits=@(Get-PPOption $configuration 'MiningPowerLimits' @())
        if ($limits.Count) {$configuration.MiningPowerLimitWatts=($limits | Measure-Object Watts -Minimum).Minimum}
    }
    foreach ($obsolete in @('MiningPowerEnabled','MiningPowerLimits','ElectricityRatePerKWh','MiningHoursPerDay')) {
        $configuration.PSObject.Properties.Remove($obsolete)
    }

    # Migrate legacy Native/Auto preferences to the isolated backend. Preserve the
    # old executable path for process detection, but never launch it.
    $configuration | Add-Member NoteProperty Backend 'Docker' -Force
    $configuration
}

function Save-PPConfiguration {
    param([Parameter(Mandatory=$true)]$Configuration, [string]$DataRoot=(Get-PPDataRoot))

    $root = Initialize-PPDataRoot -DataRoot $DataRoot
    $path = Join-Path $root 'config.json'
    Write-PPJson $path $Configuration
}

function Write-PPLog {
    param([Parameter(Mandatory=$true)][string]$Message, [string]$DataRoot=(Get-PPDataRoot))

    $path = Join-Path $DataRoot 'Logs\PearlPilot.log'
    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 2MB) {
        Move-Item -LiteralPath $path -Destination "$path.old" -Force
    }
    Add-Content -LiteralPath $path -Value ('{0:o} {1}' -f [DateTime]::UtcNow, $Message) -Encoding UTF8
}

function Find-PPNvidiaSmi {
    $candidates = @()
    if ($env:ProgramFiles) {
        $candidates += Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'
    }
    $command = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $command) { $command=Get-Command nvidia-smi -ErrorAction SilentlyContinue }
    if ($command) { $candidates += $command.Source }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $null
}

function Test-PPConfiguration {
    param([Parameter(Mandatory=$true)]$Configuration, [switch]$AllowMissingTelemetry)

    $errors = @()
    # Installation readiness is diagnosed separately; no native binary is needed.
    if ([string]$Configuration.Wallet -notmatch '^prl1[0-9a-z]{20,}$') {
        $errors += 'Enter a valid-looking public PRL wallet beginning with prl1.'
    }
    if ([string]$Configuration.WorkerName -notmatch '^[A-Za-z0-9._-]{1,32}$') {
        $errors += 'Worker name must be 1-32 letters, numbers, dots, underscores, or hyphens.'
    }
    if ([string]$Configuration.GpuList -notmatch '^\d+(,\d+)*$') {
        $errors += 'GPU index must be one or more comma-separated numbers.'
    }
    if ([int]$Configuration.LockDelayMinutes -lt 0 -or [int]$Configuration.LockDelayMinutes -gt 60) {
        $errors += 'The lock delay must be between 0 and 60 minutes.'
    }
    if ([int]$Configuration.TemperatureLimitC -lt 50 -or [int]$Configuration.TemperatureLimitC -gt 95) {
        $errors += 'The temperature limit must be between 50 and 95 °C.'
    }
    if ($Configuration.PSObject.Properties['Backend']) {
        if ($Configuration.Backend -notin @('Auto','Docker')) { $errors += 'Only the isolated Docker backend is supported.' }
        if ([int]$Configuration.IdleMinutes -lt 0 -or [int]$Configuration.IdleMinutes -gt 120) { $errors += 'Idle minutes must be 0 (disabled) through 120.' }
        if ($Configuration.GamingProcesses -and $Configuration.GamingProcesses -notmatch '^[A-Za-z0-9_. -]+(,[A-Za-z0-9_. -]+)*$') { $errors += 'Gaming processes must be comma-separated process names.' }
        try { [void](Get-PPMiningArgv $Configuration) } catch { $errors += $_.Exception.Message }
    }
    try {[void](Get-PPConfiguredMiningWatts $Configuration)} catch {$errors += $_.Exception.Message}
    if (-not $AllowMissingTelemetry -and -not (Find-PPNvidiaSmi)) {
        $errors += 'nvidia-smi.exe was not found; thermal safety cannot be enforced.'
    }

    [pscustomobject]@{ Valid=($errors.Count -eq 0); Errors=$errors }
}

function Get-PPCurrentSessionState {
    try {
        $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
        $logonUi = @(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId })
        if ($logonUi.Count -gt 0) { return 'Locked' }

        $explorer = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId })
        if ($explorer.Count -gt 0 -and [Environment]::UserInteractive) { return 'Unlocked' }
    } catch { }
    'Unknown'
}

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

function Test-PPOwnedProcess {
    param([int]$ProcessId, [DateTime]$StartedUtc)
    if (-not $ProcessId) { return $false }
    try {
        $process = Get-Process -Id $ProcessId -ErrorAction Stop
        ([Math]::Abs(($process.StartTime.ToUniversalTime() - $StartedUtc.ToUniversalTime()).TotalSeconds) -le 2)
    } catch { $false }
}

function Stop-PPOwnedProcess {
    param([int]$ProcessId, [DateTime]$StartedUtc)
    if (-not (Test-PPOwnedProcess -ProcessId $ProcessId -StartedUtc $StartedUtc)) { return $false }

    try { (Get-Process -Id $ProcessId).CloseMainWindow() | Out-Null } catch { }
    try { Wait-Process -Id $ProcessId -Timeout 1 -ErrorAction SilentlyContinue } catch { }
    if (-not (Test-PPOwnedProcess -ProcessId $ProcessId -StartedUtc $StartedUtc)) { return $true }

    $process = Get-Process -Id $ProcessId -ErrorAction Stop
    $process.Kill()
    if (-not $process.WaitForExit(5000)) {
        throw "Process $ProcessId did not stop."
    }
    $process.Dispose()
    $true
}

# Compatibility cleanup only; no native process can be launched by PearlPilot.
function Stop-PPLegacyMiner {
    param([string]$DataRoot)
    $marker=Join-Path $DataRoot 'Runtime\owned-miner.json'
    if (-not (Test-Path -LiteralPath $marker)) {return}
    $owned=Read-PPJson $marker
    [void](Stop-PPOwnedProcess -ProcessId ([int]$owned.ProcessId) -StartedUtc ([DateTime]::Parse($owned.StartedUtc)))
    Remove-Item -LiteralPath $marker -Force
}

function Test-PPOtherMinerRunning {
    param([string]$ExecutablePath, [Nullable[int]]$OwnedProcessId)
    if (-not $ExecutablePath) { return $false }
    $expected = [IO.Path]::GetFullPath($ExecutablePath)
    $expectedName = [IO.Path]::GetFileNameWithoutExtension($expected)
    foreach ($process in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($OwnedProcessId -and $process.Id -eq $OwnedProcessId.Value) { continue }
        try {
            if ($process.Path -and [IO.Path]::GetFullPath($process.Path) -eq $expected) { return $true }
        } catch { }
        if ($process.ProcessName -eq $expectedName) { return $true }
    }
    $false
}

function Get-PPGpuTemperature {
    param([string]$GpuList = '0', [Threading.CancellationToken]$CancellationToken=[Threading.CancellationToken]::None)

    $updated = [DateTime]::UtcNow.ToString('o')
    $path = Find-PPNvidiaSmi
    if (-not $path) { return [pscustomobject]@{ Available=$false; TemperatureC=$null; UpdatedUtc=$updated; GpuList=$GpuList } }
    try {
        $result = Invoke-PPCommand $path @('--query-gpu=index,name,driver_version,temperature.gpu,utilization.gpu,power.draw','--format=csv,noheader,nounits') 5 -CancellationToken $CancellationToken
        if ($result.ExitCode -ne 0) { throw 'nvidia-smi failed.' }
        $selected = @($GpuList -split ',' | ForEach-Object { $_.Trim() })
        $temperatures = @()
        $gpus = @()
        foreach ($line in @($result.Output -split "`r?`n")) {
            $parts = @($line -split ',' | ForEach-Object { $_.Trim() })
            if ($parts.Count -eq 6 -and $selected -contains $parts[0]) {
                $value = 0.0
                if ([double]::TryParse($parts[3],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$value) -and
                    -not [double]::IsNaN($value) -and -not [double]::IsInfinity($value) -and $value -ge 0 -and $value -le 150) { $temperatures += $value }
                $util=$null; $power=$null; $parsed=0.0
                if ([double]::TryParse($parts[4],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed)) { $util=$parsed }
                if ([double]::TryParse($parts[5],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed)) { $power=$parsed }
                $gpus += [pscustomobject]@{ Index=$parts[0]; Name=$parts[1]; Driver=$parts[2]; Utilization=$util; PowerWatts=$power }
            }
        }
        if ($temperatures.Count -ne $selected.Count) { throw 'Temperature unavailable for one or more configured GPUs.' }
        [pscustomobject]@{ Available=$true; TemperatureC=($temperatures | Measure-Object -Maximum).Maximum; Gpus=$gpus; UpdatedUtc=$updated; GpuList=$GpuList }
    } catch {
        [pscustomobject]@{ Available=$false; TemperatureC=$null; UpdatedUtc=$updated; GpuList=$GpuList }
    }
}

function New-PPGpuPoller {
    [pscustomobject]@{ Pipeline=$null; Pending=$null; GpuList=''; Snapshot=$null;
        ModulePath=(Join-Path $PSScriptRoot 'PearlPilot.psm1'); Cancellation=$null; LastStartedUtc=[DateTime]::MinValue }
}

function Update-PPGpuPoller {
    param($Poller, [string]$GpuList, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ($Poller.Pending -and $Poller.Pending.IsCompleted) {
        try {
            $results = @($Poller.Pipeline.EndInvoke($Poller.Pending))
            if ($results.Count -and $Poller.GpuList -eq $GpuList) { $Poller.Snapshot = $results[-1] }
        } catch {
            $Poller.Snapshot = $null
        } finally {
            $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null
            $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null
        }
    }
    if ($Poller.GpuList -ne $GpuList) { $Poller.Snapshot=$null }
    if (-not $Poller.Pending -and ($Poller.GpuList -ne $GpuList -or ($NowUtc - $Poller.LastStartedUtc).TotalSeconds -ge 10)) {
        $Poller.GpuList = $GpuList
        $Poller.LastStartedUtc = $NowUtc
        $Poller.Pipeline = [PowerShell]::Create()
        $Poller.Cancellation = New-Object Threading.CancellationTokenSource
        [void]$Poller.Pipeline.AddScript({
            param($ModulePath,$SelectedGpus,$CancellationToken)
            $ErrorActionPreference = 'Stop'
            Import-Module $ModulePath -Force
            Get-PPGpuTemperature -GpuList $SelectedGpus -CancellationToken $CancellationToken
        }.ToString()).AddArgument($Poller.ModulePath).AddArgument($GpuList).AddArgument($Poller.Cancellation.Token)
        try { $Poller.Pending = $Poller.Pipeline.BeginInvoke() }
        catch { $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Snapshot=$null; $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null }
    }
}

function Stop-PPGpuPoller {
    param($Poller)
    if ($Poller -and $Poller.Pipeline) {
        try {
            # Let the command runner kill its child process before stopping the runspace.
            $Poller.Cancellation.Cancel()
            if ($Poller.Pending) { [void]$Poller.Pending.AsyncWaitHandle.WaitOne(1000) }
            $Poller.Pipeline.Stop()
        } finally {
            $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null
            $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null
        }
    }
}

function Get-PPTelemetryFreshness {
    param($Snapshot, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $stamp = Get-PPOption $Snapshot 'UpdatedUtc'
    $at = [DateTime]::MinValue
    if (-not [DateTime]::TryParse($stamp,[Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind,[ref]$at) -or ($at.ToUniversalTime() - $NowUtc).TotalSeconds -gt 5) {
        return [pscustomobject]@{ Fresh=$false; AgeSeconds=$null; Text='No reading' }
    }
    $age = [Math]::Max(0,[Math]::Floor(($NowUtc - $at.ToUniversalTime()).TotalSeconds))
    $fresh = Test-PPFreshTimestamp $stamp -NowUtc $NowUtc
    $text = if ($fresh) { 'Updated {0}s ago' -f $age } else { 'Stale ({0}s old)' -f $age }
    [pscustomobject]@{ Fresh=$fresh; AgeSeconds=$age; Text=$text }
}

function Get-PPGpuPower {
    param($Gpu, [DateTime]$NowUtc=[DateTime]::UtcNow, [switch]$RequirePositive)
    if (-not (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh -or -not (Get-PPOption $Gpu 'Available' $false)) { return }
    $devices = @(Get-PPOption $Gpu 'Gpus' @())
    if (-not $devices.Count) { return }
    $watts = 0.0
    foreach ($device in $devices) {
        $power = Get-PPOption $device 'PowerWatts'
        if ($null -eq $power -or $power -lt 0 -or ($RequirePositive -and $power -eq 0) -or [double]::IsNaN($power) -or [double]::IsInfinity($power)) { return }
        $watts += $power
    }
    $watts
}

function Get-PPPowerEfficiency {
    param($Snapshot, $Gpu, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if (-not (Get-PPTelemetryFreshness $Snapshot $NowUtc).Fresh) { return }
    $watts = Get-PPGpuPower $Gpu $NowUtc -RequirePositive
    if ($null -eq $watts -or $watts -le 0) { return }
    $rate = Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate'
    if ((Get-PPOption $Snapshot 'State') -ne 'MINING' -or $null -eq $rate -or $rate -le 0 -or
        [double]::IsNaN($rate) -or [double]::IsInfinity($rate)) { return }
    [pscustomobject]@{ PowerWatts=$watts; HashesPerWatt=($rate / $watts) }
}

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

function Get-PPIdleSeconds {
    if (-not ('PearlPilot.Input' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PearlPilot {
 public static class Input {
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint size; public uint time; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
  public static double Idle() {
   var info = new LASTINPUTINFO(); info.size = (uint)Marshal.SizeOf(info);
   if (!GetLastInputInfo(ref info)) return 0;
   return unchecked((uint)Environment.TickCount - info.time) / 1000.0;
  }
 }
}
'@
    }
    [PearlPilot.Input]::Idle()
}

function Test-PPGamingProcess {
    param([string]$Names)
    foreach ($name in @($Names -split ',')) {
        $trimmed = $name.Trim() -replace '\.exe$',''
        if ($trimmed -and (Get-Process -Name $trimmed -ErrorAction SilentlyContinue)) { return $true }
    }
    $false
}

function Test-PPAdministrator {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal=New-Object Security.Principal.WindowsPrincipal($identity)
        $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally {$identity.Dispose()}
}

function Get-PPAdministratorLaunch {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$MineNow, [switch]$Setup)
    $scriptPath=Join-Path $AppRoot 'PearlPilot.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {throw 'PearlPilot.ps1 is missing.'}
    $parent=Get-Process -Id $PID
    $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$scriptPath,
        '-RestartParentId',[string]$PID,'-RestartParentStartedUtc',$parent.StartTime.ToUniversalTime().ToString('o'),
        '-RestartUserSid',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    if ($MineNow) {$arguments += '-MineNow'}
    if ($Setup) {$arguments += '-Setup'}
    [pscustomobject]@{FilePath=Get-PPWindowsPowerShellPath;Arguments=(@($arguments | ForEach-Object {ConvertTo-PPArgument $_}) -join ' ')}
}

function Start-PPAdministratorRestart {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$MineNow, [switch]$Setup)
    $launch=Get-PPAdministratorLaunch $AppRoot -MineNow:$MineNow -Setup:$Setup
    try {
        $process=Start-Process -FilePath $launch.FilePath -ArgumentList $launch.Arguments -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
        if (-not $process) {throw 'Windows did not start the administrator instance.'}
        $process.Dispose()
        $true
    } catch [ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -eq 1223) {return $false} # UAC cancelled; retain the current instance.
        throw
    }
}

function Request-PPStartupElevation {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$Setup, [switch]$MineNow)
    if (Test-PPAdministrator) {return $false}
    [void](Start-PPAdministratorRestart $AppRoot -Setup:$Setup -MineNow:$MineNow)
    # Both approval and cancellation end the unelevated bootstrap. No tray,
    # worker, settings writes, or mining may start without administrator approval.
    $true
}

function Get-PPStartupTaskName {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -replace '[^A-Za-z0-9-]', '-'
    "PearlPilot-$sid"
}

function Enable-PPStartup {
    param([Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$AppRoot)

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $launcherPath = Join-Path $AppRoot 'RunPearlPilot.vbs'
    if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) {
        throw "PearlPilot is incomplete; missing $launcherPath"
    }
    $arguments = ConvertTo-PPArgument $launcherPath
    $action = New-ScheduledTaskAction -Execute (Get-PPWindowsScriptHostPath) -Argument $arguments -WorkingDirectory $AppRoot
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
    # Go through the normal UAC bootstrap at sign-in too; do not bypass the
    # requested prompt with a highest-privilege scheduled task.
    $runLevel='Limited'
    $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel $runLevel
    $settings = New-ScheduledTaskSettingsSet `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries
    Register-ScheduledTask `
        -TaskName (Get-PPStartupTaskName) `
        -Action $action `
        -Trigger $trigger `
        -Principal $principal `
        -Settings $settings `
        -Description 'Start PearlPilot after sign-in' `
        -Force | Out-Null
}

function Disable-PPStartup {
    Unregister-ScheduledTask -TaskName (Get-PPStartupTaskName) -Confirm:$false -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function *-PP*
