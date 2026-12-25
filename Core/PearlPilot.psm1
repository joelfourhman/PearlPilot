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

. (Join-Path $PSScriptRoot 'Windows.ps1')
. (Join-Path $PSScriptRoot 'MiningPolicy.ps1')
. (Join-Path $PSScriptRoot 'GpuTelemetry.ps1')
. (Join-Path $PSScriptRoot 'History.ps1')

Export-ModuleMember -Function *-PP*
