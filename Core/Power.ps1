# Loaded inside Backend.psm1: the existing backend mutex serializes all mutations.
$script:powerNativePath=Join-Path $PSScriptRoot 'NvmlPower.cs'
$script:powerLogMessages=@{}
function Initialize-PPNvmlPower {
    if (-not ('PearlPilot.NvmlPower' -as [type])) { Add-Type -Path $script:powerNativePath -ErrorAction Stop }
}
function Get-PPPowerDevice {
    param([string]$Id)
    $nvmlError=''
    try { Initialize-PPNvmlPower; return [PearlPilot.NvmlPower]::Query($Id) } catch { $nvmlError=$_.Exception.Message }
    try {
        $path=Find-PPNvidiaSmi
        if (-not $path) { throw 'nvidia-smi unavailable' }
        $result=Invoke-PPCommand $path @('-i',$Id,'--query-gpu=uuid,name,power.limit,power.default_limit,power.min_limit,power.max_limit,power.draw','--format=csv,noheader,nounits') 5
        if ($result.ExitCode -ne 0) { throw ($result.Error+' '+$result.Output) }
        $p=@($result.Output.Trim() -split ',' | ForEach-Object {$_.Trim()})
        if ($p.Count -ne 7 -or $p[0] -notmatch '^GPU-[a-fA-F0-9-]+$') { throw 'Invalid GPU identity or power response' }
        $values=@()
        foreach ($part in $p[2..5]) {
            $v=0.0
            if (-not [double]::TryParse($part,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$v) -or $v -le 0 -or [double]::IsInfinity($v) -or [double]::IsNaN($v)) { throw 'Power limits unsupported by this GPU/driver' }
            $values += $v
        }
        $power=0.0; $draw=$null
        if ([double]::TryParse($p[6],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$power) -and $power -ge 0) {$draw=$power}
        [pscustomobject]@{Uuid=$p[0];Name=$p[1];Index=$Id;CurrentWatts=$values[0];DefaultWatts=$values[1];MinimumWatts=$values[2];MaximumWatts=$values[3];PowerWatts=$draw;Supported=$true;Interface='nvidia-smi';Error=''}
    } catch {
        [pscustomobject]@{Uuid='';Index=$Id;Name=('GPU '+$Id);Supported=$false;Error=($nvmlError+'; '+$_.Exception.Message);CurrentWatts=$null;DefaultWatts=$null;MinimumWatts=$null;MaximumWatts=$null;PowerWatts=$null;Interface='Unavailable'}
    }
}
function Get-PPPowerDevices {
    param([string]$GpuList)
    foreach ($id in @($GpuList -split ',' | Select-Object -Unique)) { Get-PPPowerDevice $id.Trim() }
}
function Set-PPPowerDevice {
    param([string]$Uuid, [double]$Watts)
    if ($Uuid -notmatch '^GPU-[a-fA-F0-9-]+$' -or $Watts -le 0 -or [double]::IsNaN($Watts) -or [double]::IsInfinity($Watts)) { throw 'Invalid GPU power request' }
    $before=Get-PPPowerDevice $Uuid
    if (-not $before.Supported -or $before.Uuid -ne $Uuid) { throw "GPU $Uuid power management unsupported/unavailable: $($before.Error)" }
    if ($Watts -lt $before.MinimumWatts -or $Watts -gt $before.MaximumWatts) { throw "GPU $Uuid power limit is outside supported range" }
    if ([Math]::Abs($before.CurrentWatts-$Watts) -le 0.01) {return}
    try { Initialize-PPNvmlPower; [PearlPilot.NvmlPower]::Set($Uuid,$Watts) } catch {
        $path=Find-PPNvidiaSmi
        if (-not $path) {
            if ($_.Exception.Message -match 'NVML error 4') {throw 'GPU_POWER_PERMISSION_REQUIRED: GPU power limiting requires administrator permission. Use the tray Restart as administrator action.'}
            throw
        }
        $result=Invoke-PPCommand $path @('-i',$Uuid,'--power-limit',$Watts.ToString('0.###',[Globalization.CultureInfo]::InvariantCulture)) 5
        if ($result.ExitCode -ne 0) {
            if (($result.Error+' '+$result.Output) -match 'Insufficient Permissions|Access is denied|not permitted|permission denied') {
                throw "GPU_POWER_PERMISSION_REQUIRED: GPU power limiting requires administrator permission. Use the tray Restart as administrator action. Driver: $($result.Error) $($result.Output)"
            }
            throw "GPU $Uuid power change failed: $($result.Error) $($result.Output)"
        }
    }
    $after=Get-PPPowerDevice $Uuid
    if (-not $after.Supported -or $after.Uuid -ne $Uuid -or [Math]::Abs($after.CurrentWatts-$Watts) -gt 0.01) { throw "GPU $Uuid power change verification failed; requested $Watts W" }
}
function Write-PPPowerEvent {
    param([string]$DataRoot,[string]$Message,[switch]$Throttle)
    # Repeated restoration retries must not flood the log.
    $key=$DataRoot+'|'+$Message
    if (-not $Throttle -or -not $script:powerLogMessages.ContainsKey($key) -or ([DateTime]::UtcNow-$script:powerLogMessages[$key]).TotalMinutes -ge 5) {
        # Log I/O must never prevent restoration of the remaining GPUs.
        try {
            Write-PPLog -DataRoot $DataRoot -Message $Message
            $script:powerLogMessages[$key]=[DateTime]::UtcNow
        } catch { }
    }
}
function Write-PPPowerJournal {
    param([string]$Path,$Journal)
    $temp="$Path.$PID.tmp"
    try {
        $bytes=[Text.Encoding]::UTF8.GetBytes(($Journal | ConvertTo-Json -Depth 10))
        $stream=[IO.File]::Open($temp,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)} finally {$stream.Dispose()}
        $deadline=[DateTime]::UtcNow.AddSeconds(2)
        while ($true) {
            try {
                if ([IO.File]::Exists($Path)) {[IO.File]::Replace($temp,$Path,[NullString]::Value)} else {[IO.File]::Move($temp,$Path)}
                break
            } catch [IO.IOException] {
                if ([DateTime]::UtcNow -ge $deadline) {throw}
                Start-Sleep -Milliseconds 10
            }
        }
    } finally {if (Test-Path -LiteralPath $temp) {Remove-Item -LiteralPath $temp -Force}}
}
function Restore-PPMiningPower {
    param([string]$DataRoot,[switch]$Recovery)
    $path=Join-Path $DataRoot 'Runtime\gpu-power-recovery.json'
    if (-not (Test-Path -LiteralPath $path)) {return}
    $journal=Read-PPJson $path
    if ((Get-PPOption $journal 'Version') -ne 1 -or -not $journal.PSObject.Properties['Devices']) {throw 'Invalid GPU power recovery journal; preserve it for recovery'}
    if ($Recovery) {Write-PPPowerEvent $DataRoot 'GPU power crash recovery: restoring saved original limits before accepting mining intent.'}
    $errors=@()
    foreach ($device in @($journal.Devices)) {
        try {
            Set-PPPowerDevice $device.Uuid ([double]$device.OriginalWatts)
            # Retain failed devices, including writes that succeeded but failed verification.
            $journal.Devices=@($journal.Devices | Where-Object {$_.Uuid -ne $device.Uuid})
            Write-PPPowerJournal $path $journal
            Write-PPPowerEvent $DataRoot "Original GPU power limit restored: $($device.Uuid) = $($device.OriginalWatts) W."
        } catch {
            $message="Original GPU power restoration failed: $($device.Uuid): $($_.Exception.Message)"
            Write-PPPowerEvent $DataRoot $message -Throttle
            $errors += $message
        }
    }
    if ($errors.Count) {throw ($errors -join '; ')}
    Remove-Item -LiteralPath $path -Force
}
function Start-PPMiningPower {
    param([string]$DataRoot,$Configuration)
    # Even disabled settings must never discard an outstanding restoration.
    Restore-PPMiningPower $DataRoot
    $watts=Get-PPConfiguredMiningWatts $Configuration
    if ($null -eq $watts) {return 'Disabled'}
    $path=Join-Path $DataRoot 'Runtime\gpu-power-recovery.json'
    $devices=@(Get-PPPowerDevices $Configuration.GpuList)
    $saved=@()
    foreach ($device in $devices) {
        if (-not $device.Supported) {throw "GPU $($device.Index) power management unsupported: $($device.Error)"}
        if ([double]::IsNaN($watts) -or [double]::IsInfinity($watts) -or $watts -lt $device.MinimumWatts -or $watts -gt $device.MaximumWatts -or $watts -gt $device.CurrentWatts) {throw "GPU $($device.Index) mining power limit must be within the supported range and no higher than its original limit"}
        $saved += [pscustomobject]@{Uuid=$device.Uuid;OriginalWatts=$device.CurrentWatts;MiningWatts=$watts}
    }
    if (-not $saved.Count) {throw 'No NVIDIA GPUs selected for power management'}
    # Durable write-ahead record for ALL GPUs before the first driver mutation.
    Write-PPPowerJournal $path ([pscustomobject]@{Version=1;CapturedUtc=[DateTime]::UtcNow.ToString('o');Devices=$saved})
    try {
        foreach ($device in $saved) {
            Write-PPPowerEvent $DataRoot "Original GPU power limit captured: $($device.Uuid) = $($device.OriginalWatts) W."
            Set-PPPowerDevice $device.Uuid $device.MiningWatts
            Write-PPPowerEvent $DataRoot "Mining GPU power limit applied and verified: $($device.Uuid) = $($device.MiningWatts) W."
        }
    } catch {
        $failure=$_.Exception.Message
        Write-PPPowerEvent $DataRoot "Mining GPU power limit failed: $failure"
        try {Restore-PPMiningPower $DataRoot} catch {$failure+='; '+$_.Exception.Message}
        throw $failure
    }
    'Active'
}
function Get-PPMiningPowerSignature {
    param($Configuration)
    # Include the full mining configuration so an in-flight start cannot use stale settings.
    $Configuration | ConvertTo-Json -Depth 20 -Compress
}
function Get-PPConfiguredMiningWatts {
    param($Configuration)
    $value=Get-PPOption $Configuration 'MiningPowerLimitWatts'
    if ([string]::IsNullOrWhiteSpace([string]$value)) {return}
    $watts=0.0
    if (-not [double]::TryParse([Convert]::ToString($value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$watts) -or
        $watts -le 0 -or [double]::IsNaN($watts) -or [double]::IsInfinity($watts)) {
        throw 'Mining GPU power limit must be positive watts, or blank to disable.'
    }
    $watts
}
function Test-PPPowerPermissionRequired {
    param([string]$Message)
    $Message -match 'GPU_POWER_PERMISSION_REQUIRED|(?is)power.*(Insufficient Permissions|permission denied|NVML error 4)'
}
function Get-PPPowerTunePlan {
    param($Configuration)
    $devices=@(Get-PPPowerDevices $Configuration.GpuList)
    if (-not $devices.Count -or @($devices | Where-Object {-not $_.Supported}).Count) {throw 'Power tuning requires supported power limits on every selected NVIDIA GPU.'}
    $lower=[Math]::Ceiling(($devices | Measure-Object MinimumWatts -Maximum).Maximum)
    $upper=[Math]::Floor(($devices | ForEach-Object {[Math]::Min($_.CurrentWatts,$_.MaximumWatts)} | Measure-Object -Minimum).Minimum)
    if ($upper -le $lower) {throw 'Selected GPUs have no shared adjustable power range below their original limits.'}
    $watts=@(0..4 | ForEach-Object {[Math]::Round($lower+($upper-$lower)*$_/4)})
    $configured=Get-PPConfiguredMiningWatts $Configuration
    if ($null -ne $configured -and $configured -ge $lower -and $configured -le $upper) {$watts += $configured}
    [pscustomobject]@{Devices=$devices;Watts=@($watts | Sort-Object -Unique);MinimumWatts=$lower;MaximumWatts=$upper}
}
function Get-PPPowerTuneContext {
    param($Configuration,$Installation,$Devices)
    $context=[pscustomobject]@{Image=$Installation.Image;GpuList=$Configuration.GpuList;Kernel=$Configuration.PearlHashKernel;
        Intensity=$Configuration.GpuIntensity;Cutoff=$Configuration.TemperatureLimitC;Devices=@($Devices | ForEach-Object {$_.Uuid} | Sort-Object)}
    $sha=[Security.Cryptography.SHA256]::Create()
    try {[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($context | ConvertTo-Json -Depth 5 -Compress)))).Replace('-','').ToLowerInvariant()} finally {$sha.Dispose()}
}
function Get-PPPowerTuneRecommendation {
    param([object[]]$Results)
    $stable=@($Results | Where-Object {$_.Stable -and $_.AverageHashrate -gt 0 -and $_.AveragePowerWatts -gt 0 -and $_.HashesPerWatt -gt 0})
    if ($stable.Count -lt 2) {return}
    $fastest=@($stable | Sort-Object AverageHashrate -Descending)[0]
    $efficient=@($stable | Sort-Object HashesPerWatt -Descending)[0]
    $balanced=@($stable | Where-Object {$_.AverageHashrate -ge $fastest.AverageHashrate*0.95} | Sort-Object @{Expression={$_.Profile.Watts}},AveragePowerWatts)[0]
    [pscustomobject]@{BalancedWatts=$balanced.Profile.Watts;FastestWatts=$fastest.Profile.Watts;EfficientWatts=$efficient.Profile.Watts;
        BestHashrate=$fastest.AverageHashrate;BalancedHashrate=$balanced.AverageHashrate;BalancedPowerWatts=$balanced.AveragePowerWatts;
        RetainedHashrate=$balanced.AverageHashrate/$fastest.AverageHashrate;Threshold=0.95}
}
function Invoke-PPPowerTune {
    param([string]$DataRoot,$Configuration,$Installation,[switch]$Authorized,[scriptblock]$Cancelled={$false},[scriptblock]$Progress={param($Sample)},
        [scriptblock]$Clock={[DateTime]::UtcNow},[scriptblock]$Wait={param($Seconds) Start-Sleep -Seconds $Seconds},$ThermalState)
    if (-not $Authorized) {throw 'Power tuning requires explicit user authorization.'}
    Restore-PPMiningPower $DataRoot
    $plan=Get-PPPowerTunePlan $Configuration
    $profiles=@($plan.Watts | ForEach-Object {[pscustomobject]@{Name=("$_ W");Kernel=$Configuration.PearlHashKernel;Intensity=$Configuration.GpuIntensity;Watts=$_}})
    $report=[pscustomobject]@{Version=1;Status='Running';StartedUtc=(& $Clock).ToString('o');CompletedUtc='';
        Context=(Get-PPPowerTuneContext $Configuration $Installation $plan.Devices);
        Gpus=@($plan.Devices | Select-Object Uuid,Name,MinimumWatts,MaximumWatts,CurrentWatts);Results=@();Recommendation=$null;Error='';RestorationPending=$false}
    $path=Join-Path $DataRoot 'Backend\power-tuning.json'
    Write-PPJson $path $report
    Write-PPPowerEvent $DataRoot ('Power tuning started: '+($plan.Watts -join ', ')+' W. Balanced target: at least 95% of fastest stable hashrate.')
    try {
        [void](Invoke-PPBenchmark $DataRoot $Configuration $Installation -Authorized -ThermalState $ThermalState -Profiles $profiles -WarmupSeconds 30 -Seconds 60 -SaveResults $false -Cancelled $Cancelled -Progress $Progress -Clock $Clock -Wait $Wait -ProfileCompleted {
            param($Result)
            $report.Results += $Result
            Write-PPJson $path $report
            Write-PPPowerEvent $DataRoot ('Power tuning measured '+$Result.Profile.Watts+' W; stable: '+$Result.Stable)
        })
        $report.Recommendation=Get-PPPowerTuneRecommendation $report.Results
        $report.Status='Completed'
        if (-not $report.Recommendation) {$report.Error='At least two stable measurements are needed for a recommendation. Review cooling, pool connectivity, and measurement stability.'}
    } catch {$report.Status=if($_.Exception.Message -like 'Benchmark cancelled*'){'Cancelled'}else{'Interrupted'};$report.Error=$_.Exception.Message;throw}
    finally {
        $report.CompletedUtc=(& $Clock).ToString('o')
        $report.RestorationPending=Test-Path -LiteralPath (Join-Path $DataRoot 'Runtime\gpu-power-recovery.json')
        Write-PPJson $path $report
        Write-PPPowerEvent $DataRoot ('Power tuning '+$report.Status+': '+$report.Error)
    }
    $report
}
function Set-PPPowerTuneRecommendation {
    param([string]$DataRoot,$Configuration)
    if (Test-Path -LiteralPath (Join-Path $DataRoot 'Runtime\gpu-power-recovery.json')) {throw 'Original GPU power restoration is pending. Restore it before applying a tuning result.'}
    $status=Read-PPJson (Join-Path $DataRoot 'Runtime\backend-status.json')
    if (-not (Test-PPFreshTimestamp $status.UpdatedUtc) -or $status.Desired -or $status.Operation -or $status.State -notin @('STOPPED','PAUSED')) {throw 'Pause mining and wait for tuning to finish before applying a result.'}
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'Runtime') -Filter 'request-*.json')) {
        if ((Read-PPJson $file.FullName).Action -in @('Tune','Benchmark')) {throw 'A benchmark is queued. Wait before applying a result.'}
    }
    $report=Read-PPJson (Join-Path $DataRoot 'Backend\power-tuning.json')
    if ($report.Status -ne 'Completed' -or $report.RestorationPending -or -not $report.Recommendation) {throw 'Complete a successful power tune before applying a recommendation.'}
    $installation=Read-PPInstallation $DataRoot
    $devices=@(Get-PPPowerDevices $Configuration.GpuList)
    if ($report.Context -ne (Get-PPPowerTuneContext $Configuration $installation $devices)) {throw 'GPU, miner, or mining settings changed. Run power tuning again.'}
    $recommendation=Get-PPPowerTuneRecommendation @($report.Results)
    if (-not $recommendation) {throw 'No stable balanced recommendation is available.'}
    $watts=[double]$recommendation.BalancedWatts
    foreach ($device in $devices) {
        if (-not $device.Supported -or $watts -lt $device.MinimumWatts -or $watts -gt [Math]::Min($device.MaximumWatts,$device.CurrentWatts)) {throw 'Recommended watts no longer fit the GPU limits. Run tuning again.'}
    }
    $candidate=$Configuration | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $candidate | Add-Member NoteProperty MiningPowerLimitWatts $watts -Force
    Save-PPConfiguration $candidate $DataRoot
    $Configuration | Add-Member NoteProperty MiningPowerLimitWatts $watts -Force
    Write-PPPowerEvent $DataRoot "Balanced mining power limit saved: $watts W. It will apply only on the next mining session."
    $watts
}
function Test-PPPowerTuneCancelRequest {
    param([string]$DataRoot,[string]$PanelId,[DateTime]$StartedUtc)
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'Runtime') -Filter 'request-*.json')) {
        try {
            $request=Read-PPJson $file.FullName
            if ($request.Action -eq 'CancelTune' -and $request.PanelId -ceq $PanelId -and
                (Test-PPFreshTimestamp $request.RequestedUtc 120) -and [DateTime]::Parse($request.RequestedUtc).ToUniversalTime() -ge $StartedUtc) {
                Remove-Item -LiteralPath $file.FullName -Force
                return $true
            }
        } catch { }
    }
    $false
}
function Repair-PPInterruptedPowerTune {
    param([string]$DataRoot)
    $path=Join-Path $DataRoot 'Backend\power-tuning.json'
    if (-not (Test-Path -LiteralPath $path)) {return}
    try {
        $report=Read-PPJson $path
        if ($report.Status -eq 'Running' -or $report.RestorationPending) {
            $report.Status='Interrupted';$report.Recommendation=$null
            $report.Error='The previous power tune was interrupted. Run tuning again before applying a recommendation.'
            $report.CompletedUtc=[DateTime]::UtcNow.ToString('o')
            $report.RestorationPending=Test-Path -LiteralPath (Join-Path $DataRoot 'Runtime\gpu-power-recovery.json')
            Write-PPJson $path $report
            Write-PPPowerEvent $DataRoot ('Power tuning crash recovery: marked interrupted; original power restoration pending: '+$report.RestorationPending)
        }
    } catch {Write-PPPowerEvent $DataRoot ('Power tuning report recovery failed: '+$_.Exception.Message) -Throttle}
}
