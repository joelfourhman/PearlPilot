function Invoke-PPBenchmark {
    param([string]$DataRoot, $Configuration, $Installation, [switch]$Authorized,
        [ValidateRange(30,180)][int]$Seconds=60, [scriptblock]$Cancelled={ $false }, [scriptblock]$Progress={param($Sample)},
        [object[]]$Profiles=@(), [ValidateRange(0,120)][int]$WarmupSeconds=0, [bool]$SaveResults=$true,
        [scriptblock]$ProfileCompleted={param($Result)}, [scriptblock]$Clock={ [DateTime]::UtcNow },
        [scriptblock]$Wait={param($Seconds) Start-Sleep -Seconds $Seconds}, $ThermalState)
    if (-not $Authorized) {throw 'Benchmark requires explicit user authorization.'}
    if (-not $ThermalState) {$ThermalState=New-PPThermalState}
    if (Test-PPOtherMinerRunning (Get-PPOption $Configuration 'WildRigPath' '') $null) {throw 'Stop native WildRig before benchmarking.'}
    $identity=Get-PPBackendIdentity $DataRoot
    if (-not $Profiles.Count) {
        $Profiles=@([pscustomobject]@{Name='WildRig defaults';Kernel='';Intensity=''},
            [pscustomobject]@{Name='Configured PearlHash profile';Kernel=$Configuration.PearlHashKernel;Intensity=$Configuration.GpuIntensity})
    }
    $results=@();$index=0
    try {
        foreach ($profile in $Profiles) {
            $index++
            $cfg=$Configuration | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            $cfg.PearlHashKernel=$profile.Kernel;$cfg.GpuIntensity=$profile.Intensity
            if ($profile.PSObject.Properties['Watts']) {$cfg | Add-Member NoteProperty MiningPowerLimitWatts $profile.Watts -Force}
            [void](Get-PPMiningArgv $cfg $Installation.Help)
            # Check safety before applying power or launching the miner, then on every poll.
            [void](Get-PPBenchmarkGpu $cfg $Cancelled -ThermalState $ThermalState -Clock $Clock)
            [void](Start-PPMiningPower $DataRoot $cfg)
            [void](Get-PPBenchmarkGpu $cfg $Cancelled -ThermalState $ThermalState -Clock $Clock)
            [void](Start-PPDockerMiner $identity $cfg $Installation -CanStart {
                [void](Get-PPBenchmarkGpu $cfg $Cancelled -ThermalState $ThermalState -Clock $Clock)
                $true
            })
            $samples=@();$last=$null;$first=$null;$errors=@();$polls=0
            $started=& $Clock;$end=$started.AddSeconds($WarmupSeconds+$Seconds)
            while ((& $Clock) -lt $end) {
                if (& $Cancelled) {throw 'Benchmark cancelled; mining stopped.'}
                $metrics=Get-PPDockerTelemetry $identity $Installation
                if (-not $metrics -or -not $metrics.ContainerRunning) {throw 'Benchmark miner exited.'}
                # A slow Docker/API call can outlive the panel or its heartbeat.
                $gpu=Get-PPBenchmarkGpu $cfg $Cancelled -ThermalState $ThermalState -Clock $Clock
                [void](Invoke-PPDocker @('exec',$identity.Name,'touch','/tmp/pearlpilot.lease') -TimeoutSeconds 5)
                $now=& $Clock
                $last=$metrics;$elapsed=($now-$started).TotalSeconds
                $phase=if($elapsed -lt $WarmupSeconds){'Warming up'}else{'Measuring'}
                $progressSample=$metrics.PSObject.Copy()
                foreach($entry in @(@('BenchmarkName',$profile.Name),@('BenchmarkPhase',$phase),@('BenchmarkIndex',$index),@('BenchmarkCount',$Profiles.Count),@('BenchmarkWatts',(Get-PPOption $profile 'Watts')))) {
                    $progressSample | Add-Member NoteProperty $entry[0] $entry[1] -Force
                }
                & $Progress $progressSample
                if ($elapsed -ge $WarmupSeconds) {
                    $polls++
                    if (-not $first) {$first=$metrics}
                    $errors += @(Get-PPOption $metrics 'RecentErrors' @())
                    $watts=Get-PPGpuPower $gpu $now -RequirePositive
                    $hash=Get-PPOption $metrics 'Hashrate'
                    $lastHash=Get-PPOption $metrics 'LastHashUtc'
                    $selectedCount=@($cfg.GpuList -split ',' | Select-Object -Unique).Count
                    if ($null -ne $hash -and $hash -gt 0 -and -not [double]::IsNaN($hash) -and -not [double]::IsInfinity($hash) -and
                        $null -ne $watts -and @($gpu.Gpus).Count -eq $selectedCount -and $metrics.PoolConnected -eq $true -and
                        (-not $lastHash -or (Test-PPFreshTimestamp $lastHash 15 $now))) {
                        $samples += [pscustomobject]@{Hashrate=[double]$hash;PowerWatts=$watts;TemperatureC=$gpu.TemperatureC}
                    }
                }
                & $Wait 3
            }
            try {Stop-PPDockerMiner $identity -Remove} finally {Restore-PPMiningPower $DataRoot}
            $hash=$null;$power=$null;$efficiency=$null;$variation=$null;$rejectRate=$null;$accepted=$null;$rejected=$null
            if ($samples.Count) {
                $hash=($samples | Measure-Object Hashrate -Average).Average;$power=($samples | Measure-Object PowerWatts -Average).Average
                $efficiency=$hash/$power
                $variance=0.0;foreach($sample in $samples){$variance += [Math]::Pow($sample.Hashrate-$hash,2)}
                $variation=[Math]::Sqrt($variance/$samples.Count)/$hash
            }
            if ($first -and $last) {
                if ($null -ne (Get-PPOption $first 'Accepted') -and $null -ne (Get-PPOption $last 'Accepted')) {$accepted=[Math]::Max(0,$last.Accepted-$first.Accepted)}
                if ($null -ne (Get-PPOption $first 'Rejected') -and $null -ne (Get-PPOption $last 'Rejected')) {$rejected=[Math]::Max(0,$last.Rejected-$first.Rejected)}
                if ($null -ne $accepted -and $null -ne $rejected -and ($accepted+$rejected) -gt 0) {$rejectRate=$rejected/($accepted+$rejected)}
            }
            $errors=@($errors | Where-Object {$_} | Select-Object -Unique)
            $result=[pscustomobject]@{Profile=$profile;Seconds=$Seconds;WarmupSeconds=$WarmupSeconds;Samples=$samples.Count;
                AverageHashrate=$hash;AveragePowerWatts=$power;HashesPerWatt=$efficiency;HashrateVariation=$variation;
                PeakTemperatureC=$(if($samples.Count){($samples | Measure-Object TemperatureC -Maximum).Maximum}else{$null});
                RejectedShareRate=$rejectRate;Accepted=$accepted;RecentErrors=$errors;
                Stable=($samples.Count -ge 10 -and $samples.Count -ge $polls*0.8 -and $variation -le 0.05 -and $errors.Count -eq 0 -and ($null -eq $rejectRate -or $rejectRate -le 0.02))}
            $results += $result
            & $ProfileCompleted $result
        }
        if ($SaveResults) {Write-PPJson (Join-Path $DataRoot 'Backend\benchmark.json') $results}
        $results
    } finally {try {Stop-PPDockerMiner $identity -Remove} finally {Restore-PPMiningPower $DataRoot}}
}

function Get-PPBenchmarkGpu {
    param($Configuration,[scriptblock]$Cancelled,[DateTime]$NowUtc=[DateTime]::UtcNow,
        $ThermalState=(New-PPThermalState),[scriptblock]$Clock)
    if (& $Cancelled) {throw 'Benchmark cancelled; mining stopped.'}
    if (Test-PPGamingProcess $Configuration.GamingProcesses) {throw 'Configured gaming application detected; benchmark stopped.'}
    $gpu=Get-PPGpuTemperature $Configuration.GpuList
    if ($Clock) {$NowUtc=& $Clock}
    if (-not $gpu.Available -or (Get-PPOption $gpu 'GpuList' $Configuration.GpuList) -cne $Configuration.GpuList -or
        -not (Test-PPMiningTemperature $ThermalState $gpu.TemperatureC $Configuration.TemperatureLimitC $gpu.UpdatedUtc $NowUtc)) {
        throw 'Thermal safety stopped the benchmark.'
    }
    if (& $Cancelled) {throw 'Benchmark cancelled; mining stopped.'}
    $gpu
}
