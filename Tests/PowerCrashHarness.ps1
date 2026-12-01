# Test-only process boundary harness. Every GPU mutation writes a simulated driver file.
param([string]$DataRoot,[ValidateSet('Hold','Recover')][string]$Mode)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\PearlPilot.psm1') -Force
$module=Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'Core\Backend.psm1') -Force -PassThru
& $module {
    param($Path,$Action)
    $script:fakePowerRoot=$Path
    function script:Get-PPPowerDevices {
        param($GpuList)
        [pscustomobject]@{Uuid='GPU-00000000-0000-0000-0000-000000000000';Index='0';Supported=$true;CurrentWatts=575;MinimumWatts=200;MaximumWatts=600}
    }
    function script:Set-PPPowerDevice {
        param($Uuid,$Watts)
        Write-PPJson (Join-Path $script:fakePowerRoot 'fake-driver.json') ([pscustomobject]@{Uuid=$Uuid;Watts=$Watts})
    }
    if ($Action -eq 'Hold') {
        $cfg=[pscustomobject]@{GpuList='0';MiningPowerLimitWatts=450}
        [void](Start-PPMiningPower $Path $cfg)
        [IO.File]::WriteAllText((Join-Path $Path 'ready'),'ready')
        while ($true) {Start-Sleep -Milliseconds 100}
    } else {Restore-PPMiningPower $Path -Recovery}
} $DataRoot $Mode
