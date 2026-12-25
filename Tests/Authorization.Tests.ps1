# Simulated worker and GPU readings only. Docker and power operations stay mocked.
function New-TestAuthorizationIntent {
    param([DateTime]$Time)
    [pscustomobject]@{
        UpdatedUtc=$Time.ToString('o'); GpuSampleUtc=$Time.ToString('o')
        ShouldMine=$true; TelemetryAvailable=$true; TemperatureC=70; SampleGpuList='0'
        ThermalSafe=$true; Suspended=$false
        Configuration=[pscustomobject]@{GpuList='0';TemperatureLimitC=82;GamingProcesses=''}
    }
}

Test-Case 'A fresh heartbeat cannot extend the original temperature reading' {
    $time=[DateTime]::UtcNow
    $intent=New-TestAuthorizationIntent $time
    $latch=New-PPThermalState
    $intent.GpuSampleUtc=$time.AddSeconds(-14).ToString('o')
    Assert-True (Test-PPMiningAuthorization $intent $latch $time)
    Assert-False (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(2))
    Assert-False (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(2) -ForBenchmark)
}

Test-Case 'Worker refuses malformed, mismatched or unsafe samples for both normal mining and tuning' {
    $time=[DateTime]::UtcNow
    foreach ($item in @(@('ThermalSafe',$false),@('Suspended',$true),@('TelemetryAvailable',$false),
        @('GpuSampleUtc',$null),@('GpuSampleUtc',$time.AddMinutes(1).ToString('o')), @('SampleGpuList','1'),
        @('TemperatureC',$null),@('TemperatureC',[double]::NaN),@('TemperatureC',-1),@('TemperatureC',82),
        @('ThermalSafe','false'),@('UpdatedUtc',$time.AddSeconds(-16).ToString('o')))) {
        $intent=New-TestAuthorizationIntent $time
        $intent.($item[0])=$item[1]
        $latch=New-PPThermalState
        Assert-False (Test-PPMiningAuthorization $intent $latch $time) "Unexpected approval for $($item[0])"
        Assert-False (Test-PPMiningAuthorization $intent $latch $time -ForBenchmark) "Unexpected tuning approval for $($item[0])"
    }
    $intent=New-TestAuthorizationIntent $time
    $intent.Configuration.TemperatureLimitC=120
    Assert-False (Test-PPMiningAuthorization $intent $latch $time)
}

Test-Case 'A normal trip blocks tuning until the resume threshold even with a fresh panel heartbeat' {
    $time=[DateTime]::UtcNow
    $intent=New-TestAuthorizationIntent $time
    $latch=New-PPThermalState
    $intent.TemperatureC=82
    Assert-False (Test-PPMiningAuthorization $intent $latch $time)
    $intent.ShouldMine=$false
    $intent.TemperatureC=81
    $intent.GpuSampleUtc=$time.AddSeconds(1).ToString('o')
    Assert-False (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(1) -ForBenchmark)
    $intent.TemperatureC=72
    $intent.GpuSampleUtc=$time.AddSeconds(2).ToString('o')
    Assert-False (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(2))
    Assert-True (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(2) -ForBenchmark)
}

Test-Case 'A benchmark trip survives closing Tools and replaying an older cool tray reading' {
    $time=[DateTime]::UtcNow
    $intent=New-TestAuthorizationIntent $time
    $latch=New-PPThermalState
    $message=& (Get-Command Get-PPBenchmarkGpu).ScriptBlock.Module {
        param($Config,$State,$Now)
        function Get-PPGpuTemperature {[pscustomobject]@{Available=$true;UpdatedUtc=$Now.ToString('o');TemperatureC=82;GpuList='0'}}
        function Test-PPGamingProcess {$false}
        try {Get-PPBenchmarkGpu $Config {$false} $Now $State} catch {$_.Exception.Message}
    } $intent.Configuration $latch $time
    Assert-True ($message -like 'Thermal safety*' -and -not $latch.Safe)
    $intent.GpuSampleUtc=$time.AddSeconds(-1).ToString('o')
    Assert-False (Test-PPMiningAuthorization $intent $latch $time)
    $intent.GpuSampleUtc=$time.AddSeconds(1).ToString('o')
    $intent.TemperatureC=73
    Assert-False (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(1))
    $intent.GpuSampleUtc=$time.AddSeconds(2).ToString('o')
    $intent.TemperatureC=72
    Assert-True (Test-PPMiningAuthorization $intent $latch $time.AddSeconds(2))
}

foreach ($phase in @('preparation','telemetry')) {
    Test-Case "Benchmark cancellation during $phase prevents a subsequent start or lease renewal" {
        $result=& (Get-Command Invoke-PPBenchmark).ScriptBlock.Module {
            param($Phase,$Root)
            $tracking=[pscustomobject]@{Cancelled=$false;Starts=0;Renewals=0;Restored=$false;Error=''}
            function Test-PPOtherMinerRunning {$false}
            function Get-PPMiningArgv {}
            function Test-PPGamingProcess {$false}
            function Get-PPGpuTemperature {[pscustomobject]@{Available=$true;UpdatedUtc=[DateTime]::UtcNow.ToString('o');TemperatureC=65;GpuList='0'}}
            function Start-PPMiningPower {}
            function Restore-PPMiningPower {$tracking.Restored=$true}
            function Start-PPDockerMiner {
                param($Identity,$Configuration,$Installation,$CanStart)
                if ($Phase -eq 'preparation') {$tracking.Cancelled=$true}
                if (& $CanStart) {$tracking.Starts++}
            }
            function Stop-PPDockerMiner {}
            function Get-PPDockerTelemetry {
                $tracking.Cancelled=$true
                [pscustomobject]@{ContainerRunning=$true}
            }
            function Invoke-PPDocker {$tracking.Renewals++;throw 'Unexpected lease renewal'}
            $cfg=[pscustomobject]@{GpuList='0';TemperatureLimitC=82;GamingProcesses='';PearlHashKernel='';GpuIntensity=''}
            try {
                [void](Invoke-PPBenchmark $Root $cfg ([pscustomobject]@{Help=''}) -Authorized -Cancelled {$tracking.Cancelled} -SaveResults $false)
            } catch {$tracking.Error=$_.Exception.Message}
            $tracking
        } $phase (Join-Path $testRoot '.test-output\authorization')
        Assert-True ($result.Error -like 'Benchmark cancelled*' -and $result.Restored) $result.Error
        Assert-True ($result.Starts -eq [int]($phase -eq 'telemetry') -and $result.Renewals -eq 0)
    }
}
