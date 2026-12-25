# Load just the smoke function. Never execute the hardware entry point in CI.
$tokens=$null;$parseErrors=$null
$source=[Management.Automation.Language.Parser]::ParseFile((Join-Path $testRoot 'Test-DockerBackend.ps1'),[ref]$tokens,[ref]$parseErrors)
$definition=$source.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PPDockerSmoke'},$true)
. ([scriptblock]::Create($definition.Extent.Text))

function Invoke-TestSmokeScenario {
    param([string]$Scenario)
    $scenarioRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\smoke-'+[guid]::NewGuid().ToString('N')))
    [void][IO.Directory]::CreateDirectory((Join-Path $scenarioRoot 'Backend'))
    Write-PPJson (Join-Path $scenarioRoot 'Backend\active.json') ([pscustomobject]@{
        Version='1.0.0';Image='test-only';GpuValidated=$false;MiningValidated=$false
    })
    $calls=New-Object Collections.Generic.List[string]
    $time=[pscustomobject]@{Now=[DateTime]::UtcNow}
    function Get-PPConfiguration {
        param($DataRoot)
        if ($DataRoot -cne $scenarioRoot) {throw 'Smoke test used the wrong data root.'}
        $calls.Add('settings')
        [pscustomobject]@{GpuList='1';PoolUrl='pool.invalid:9000';GamingProcesses='';TemperatureLimitC=82;MiningPowerLimitWatts=300}
    }
    function Test-PPConfiguration {[pscustomobject]@{Valid=$true}}
    function Assert-PPInstallationImage {}
    function Test-PPDockerPrerequisites {[pscustomobject]@{Ready=$true}}
    function Test-PPOtherMinerRunning {$false}
    function Test-PPGamingProcess {$false}
    function Get-PPGpuTemperature {
        param($GpuList)
        $calls.Add('gpu')
        $temperature=if (($Scenario -eq 'create' -and $calls.Contains('create')) -or
            ($Scenario -eq 'renewal' -and $calls.Contains('telemetry'))) {82} else {68}
        $at=if ($Scenario -eq 'stale') {$time.Now.AddSeconds(-16)} else {$time.Now}
        [pscustomobject]@{Available=($Scenario -ne 'missing');GpuList=$GpuList;TemperatureC=$temperature;
            UpdatedUtc=$at.ToString('o');Gpus=@([pscustomobject]@{Utilization=90})}
    }
    function Start-PPMiningPower {
        param($DataRoot,$Configuration)
        if ($DataRoot -cne $scenarioRoot -or $Configuration.MiningPowerLimitWatts -ne 300) {throw 'Unexpected power settings.'}
        $calls.Add('power')
    }
    function Restore-PPMiningPower {
        param($DataRoot)
        if ($DataRoot -cne $scenarioRoot) {throw 'Unexpected recovery root.'}
        $calls.Add('restore')
        if ($Scenario -eq 'restore') {throw 'Mock restoration failed.'}
    }
    function Start-PPDockerMiner {
        param($Identity,$Configuration,$Installation,[scriptblock]$CanStart)
        $calls.Add('create')
        if (-not (& $CanStart)) {throw 'Not authorized.'}
        $calls.Add('start')
    }
    function Get-PPDockerTelemetry {
        $calls.Add('telemetry')
        [pscustomobject]@{ContainerRunning=$true;Hashrate=1;PoolConnected=$true;Accepted=1}
    }
    function Invoke-PPDocker {$calls.Add('lease')}
    function Stop-PPDockerMiner {
        $calls.Add('stop')
        if ($Scenario -eq 'stop' -and $calls.Contains('start')) {throw 'Mock stop failed.'}
    }
    function Get-PPOwnedContainer {}
    $failure=''
    try {
        [void](Invoke-PPDockerSmoke -DataRoot $scenarioRoot -AuthorizeMining:($Scenario -ne 'preflight') -Seconds 30 `
            -Clock {$time.Now} -Wait {$time.Now=$time.Now.AddSeconds(30)})
    } catch {$failure=$_.Exception.Message}
    [pscustomobject]@{Calls=$calls;Error=$failure;Evidence=(Read-PPJson (Join-Path $scenarioRoot 'smoke-result.json'));
        Active=(Read-PPInstallation $scenarioRoot);Previous=(Read-PPInstallation $scenarioRoot 'previous')}
}

Test-Case 'Smoke preflight uses the supplied data root without mining, GPU power changes or miner cleanup' {
    $r=Invoke-TestSmokeScenario 'preflight'
    Assert-True (-not $r.Error -and ($r.Calls -join ',') -eq 'settings' -and -not $r.Evidence.MiningAuthorized) $r.Error
}
foreach ($scenario in @('missing','stale','create','renewal')) {
    Test-Case "Smoke test with $scenario telemetry failure withholds the lease and restores power" {
        $r=Invoke-TestSmokeScenario $scenario
        Assert-True ($r.Error -match 'Thermal safety' -and $r.Evidence.PowerRestored -and -not $r.Active.MiningValidated) $r.Error
        Assert-True ($r.Calls.Contains('power') -eq ($scenario -in @('create','renewal')))
        Assert-True ($r.Calls.Contains('start') -eq ($scenario -eq 'renewal'))
        Assert-False $r.Calls.Contains('lease')
    }
}
foreach ($scenario in @('stop','restore')) {
    Test-Case "Smoke test attempts restoration and blocks promotion after a failed $scenario" {
        $r=Invoke-TestSmokeScenario $scenario
        Assert-True ($r.Error -match 'Mock .* failed' -and $r.Calls.Contains('restore') -and -not $r.Active.MiningValidated) $r.Error
        Assert-True ($r.Evidence.StopConfirmed -eq ($scenario -eq 'restore') -and $r.Evidence.PowerRestored -eq ($scenario -eq 'stop'))
    }
}
Test-Case 'Successful smoke persists validation on the same image after stop and power restoration' {
    $r=Invoke-TestSmokeScenario 'success'
    Assert-True (-not $r.Error -and $r.Evidence.StopConfirmed -and $r.Evidence.PowerRestored -and $r.Evidence.MiningValidated) $r.Error
    Assert-True ($r.Active.GpuValidated -and $r.Active.MiningValidated -and -not $r.Previous)
    Assert-True (($r.Calls -join ',') -match 'gpu,power,gpu,create,gpu,start,telemetry,gpu,lease,stop,stop,restore$')
}
