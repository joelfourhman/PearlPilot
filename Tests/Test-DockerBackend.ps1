[CmdletBinding()]
param([switch]$Install, [string]$Version='', [switch]$AuthorizeMining,
    [ValidateRange(30,180)][int]$Seconds=60, [string]$DataRoot='')
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\PearlPilot.psm1') -Force

function Invoke-PPDockerSmoke {
    param([Parameter(Mandatory=$true)][string]$DataRoot, [switch]$Install, [string]$Version,
        [switch]$AuthorizeMining, [ValidateRange(30,180)][int]$Seconds=60,
        [scriptblock]$Clock={ [DateTime]::UtcNow }, [scriptblock]$Wait={ Start-Sleep -Seconds 3 })
    $identity=Get-PPBackendIdentity $DataRoot
    $evidence=[ordered]@{ TestedUtc=(& $Clock).ToString('o'); Version=$null; Preflight=$null; MiningAuthorized=[bool]$AuthorizeMining;
        MiningValidated=$false; Telemetry=$null; Gpu=$null; StopConfirmed=$null; StopExitCode=$null; PowerRestored=$null; Error=$null }
    try {
        $configuration=Get-PPConfiguration -DataRoot $DataRoot
        if ($Install) { $installation=Install-PPDockerWildRig $DataRoot $Version }
        else { $installation=Read-PPInstallation $DataRoot; if (-not $installation) {$installation=Read-PPInstallation $DataRoot 'candidate'} }
        if (-not $installation) { throw 'Install the official backend first, or use -Install.' }
        $evidence.Version=$installation.Version
        if ($Install -and -not $AuthorizeMining) {
            $evidence.Preflight=Complete-PPInstallation $DataRoot $installation
            return
        }
        Assert-PPInstallationImage $identity $installation
        $evidence.Preflight=Test-PPDockerPrerequisites $DataRoot $installation.Image $configuration.PoolUrl
        if (-not $evidence.Preflight.Ready) { throw (($evidence.Preflight.Checks | Where-Object {-not $_.Ready} | ForEach-Object {$_.Detail}) -join "`n") }
        if (-not $AuthorizeMining) {return}

        if (Test-PPOtherMinerRunning (Get-PPOption $configuration 'WildRigPath' '') $null) {throw 'Stop native WildRig before testing Docker.'}
        $validation=Test-PPConfiguration $configuration
        if (-not $validation.Valid) {throw ($validation.Errors -join '; ')}
        $thermal=New-PPThermalState
        $readGpu={
            if (Test-PPGamingProcess $configuration.GamingProcesses) {throw 'Configured gaming application detected. Smoke test stopped.'}
            $sample=Get-PPGpuTemperature $configuration.GpuList
            if (-not $sample -or -not $sample.Available -or $sample.GpuList -cne $configuration.GpuList -or
                -not (Test-PPMiningTemperature $thermal $sample.TemperatureC $configuration.TemperatureLimitC $sample.UpdatedUtc (& $Clock))) {
                throw 'Thermal safety stopped the smoke test.'
            }
            $sample
        }
        $evidence.StopConfirmed=$false
        $evidence.PowerRestored=$false
        try {
            Stop-PPDockerMiner $identity -Remove
            [void](& $readGpu)
            [void](Start-PPMiningPower $DataRoot $configuration)
            [void](& $readGpu)
            [void](Start-PPDockerMiner $identity $configuration $installation -CanStart {
                [void](& $readGpu)
                $true
            })
            $end=(& $Clock).AddSeconds($Seconds)
            $hashing=$false; $utilized=$false; $shared=$false
            while ((& $Clock) -lt $end) {
                $telemetry=Get-PPDockerTelemetry $identity $installation
                if (-not $telemetry -or -not $telemetry.ContainerRunning) {throw 'Miner exited during smoke test.'}
                # Docker telemetry can block. Use a new GPU reading at renewal.
                $gpu=& $readGpu
                if ((& $Clock) -ge $end) {break}
                [void](Invoke-PPDocker @('exec',$identity.Name,'touch','/tmp/pearlpilot.lease') -TimeoutSeconds 5)
                $evidence.Telemetry=$telemetry; $evidence.Gpu=$gpu
                if ($telemetry.Hashrate -gt 0 -and $telemetry.PoolConnected -eq $true) {$hashing=$true}
                if (@($gpu.Gpus | Where-Object {$null -ne $_.Utilization -and $_.Utilization -gt 20}).Count) {$utilized=$true}
                if ($telemetry.Accepted -gt 0) {$shared=$true}
                & $Wait
            }
            if (-not ($hashing -and $utilized -and $shared)) {throw 'Mining acceptance requires positive hashrate, pool connectivity, GPU utilization and an accepted share. A short session may not find a share.'}
        } finally {
            try {
                Stop-PPDockerMiner $identity
                $stopped=Get-PPOwnedContainer $identity
                if ($stopped) { $evidence.StopExitCode=$stopped.State.ExitCode }
                Stop-PPDockerMiner $identity -Remove
                if (Get-PPOwnedContainer $identity) {throw 'Container cleanup could not be confirmed.'}
                $evidence.StopConfirmed=$true
            } finally {
                Restore-PPMiningPower $DataRoot
                $evidence.PowerRestored=$true
            }
        }
        # A failed stop or power restoration must not promote the candidate.
        $installation | Add-Member NoteProperty GpuValidated $true -Force
        $installation | Add-Member NoteProperty MiningValidated $true -Force
        Set-PPActiveInstallation $DataRoot $installation
        $evidence.MiningValidated=$true
    } catch { $evidence.Error=$_.Exception.Message; throw }
    finally {
        Write-PPJson (Join-Path $DataRoot 'smoke-result.json') $evidence
        $evidence | ConvertTo-Json -Depth 12
    }
}

if (-not $DataRoot) { $DataRoot=Get-PPDataRoot }
$DataRoot=Initialize-PPDataRoot -DataRoot $DataRoot
$identity=Get-PPBackendIdentity $DataRoot
$created=$false
$mutex=New-Object Threading.Mutex($true,"Local\PearlPilotBackend-$($identity.Owner)",[ref]$created)
if (-not $created) { $mutex.Dispose(); throw 'Exit PearlPilot before running the independent smoke test.' }
try {
    Invoke-PPDockerSmoke -DataRoot $DataRoot -Install:$Install -Version $Version -AuthorizeMining:$AuthorizeMining -Seconds $Seconds
    if (-not $AuthorizeMining) {Write-Host 'Prerequisites and CUDA visibility passed. Mining was not authorized or tested.'}
} finally {$mutex.ReleaseMutex(); $mutex.Dispose()}
