# All driver and Docker mutations in these tests are simulated inside a fresh module.
Import-Module (Join-Path $root 'Core\Backend.psm1') -Force
$powerModule=Get-Module Backend
$powerRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\power-'+[guid]::NewGuid().ToString('N')))
[void][IO.Directory]::CreateDirectory((Join-Path $powerRoot 'Backend'))
& $powerModule {
    param($Path)
    $script:powerRealSet=(Get-Command Set-PPPowerDevice).ScriptBlock
    $script:powerRealGet=(Get-Command Get-PPPowerDevice).ScriptBlock
    $script:powerTestRoot=$Path
    $script:devices=@{}
    $script:sets=New-Object Collections.Generic.List[string]
    $script:deny='';$script:failAfterWrite='';$script:minerRunning=$true;$script:startCount=0;$script:stopFailure=$false
    function script:Write-PPLog {param($Message,$DataRoot)}
    function script:Get-PPPowerDevice {param($Id) if ($script:devices.ContainsKey($Id)) {$script:devices[$Id]} else {throw 'Missing GPU'} }
    function script:Get-PPPowerDevices {param($GpuList) foreach($index in ($GpuList -split ',')) {$script:devices[$index]} }
    function script:Set-PPPowerDevice {
        param($Uuid,$Watts)
        # Assert write-ahead durability at the exact driver mutation boundary.
        $journal=Read-PPJson (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')
        if (-not @($journal.Devices | Where-Object {$_.Uuid -eq $Uuid}).Count) {throw 'No durable original before driver write'}
        $script:sets.Add("${Uuid}:$Watts")
        if ($script:deny -eq $Uuid) {throw 'Insufficient permissions'}
        $script:devices[$Uuid].CurrentWatts=$Watts
        if ($script:failAfterWrite -eq $Uuid) {throw 'Verification failed after driver write'}
    }
    function script:Read-PPInstallation {param($DataRoot,$Slot='active') if ($Slot -eq 'active') {[pscustomobject]@{Image='sha256:fake';MiningValidated=$true}} }
    function script:Stop-PPLegacyMiner {param($DataRoot)}
    function script:Stop-PPDockerMiner {param($Identity) if ($script:stopFailure) {throw 'DOCKER_UNAVAILABLE'} }
    function script:Test-PPOtherMinerRunning {param($ExecutablePath,$OwnedProcessId) $false}
    function script:Start-PPDockerMiner {param($Identity,$Configuration,$Installation) $script:startCount++}
    function script:Invoke-PPDocker {
        param($Arguments,$TimeoutSeconds)
        if ($Arguments[0] -eq 'exec') {$script:renewCount++}
        [pscustomobject]@{ExitCode=0;Output='';Error=''}
    }
    function script:Get-PPDockerTelemetry {param($Identity,$Installation) [pscustomobject]@{ContainerRunning=$script:minerRunning;Hashrate=400e12;LastHashUtc=[DateTime]::UtcNow;LastShareUtc=$null;Accepted=2;PoolConnected=$true} }
    function script:Reset-PPPowerTest {
        $script:renewCount=0
        $script:devices=@{};$script:sets.Clear();$script:deny='';$script:failAfterWrite='';$script:minerRunning=$true;$script:startCount=0;$script:stopFailure=$false
        foreach ($i in @(0,1)) {
            $uuid='GPU-00000000-0000-0000-0000-00000000000'+$i
            $d=[pscustomobject]@{Uuid=$uuid;Index=[string]$i;Name='Test GPU';Supported=$true;CurrentWatts=(575-75*$i);DefaultWatts=600;MinimumWatts=200;MaximumWatts=600;PowerWatts=390;Interface='Test';Error=''}
            $script:devices[[string]$i]=$d;$script:devices[$uuid]=$d
        }
        [pscustomobject]@{Configured=$true;Backend='Docker';GpuList='0,1';MiningPowerLimitWatts=450}
    }
} $powerRoot
try {
    Test-Case 'NVML bridge compiles on Windows PowerShell 5.1 without a driver call' {
        Add-Type -Path (Join-Path $root 'Core\NvmlPower.cs') -ErrorAction Stop
        Assert-True ($null -ne ('PearlPilot.NvmlPower' -as [type]))
    }
    Test-Case 'nvidia-smi fallback verifies readback and reports failed or ignored writes' {
        $r=& $powerModule {
            $saved=@{}
            foreach ($name in @('Get-PPPowerDevice','Initialize-PPNvmlPower','Find-PPNvidiaSmi','Invoke-PPCommand')) {$saved[$name]=(Get-Command $name).ScriptBlock}
            try {
                $script:lowWatts=575;$script:ignoreWrite=$false;$script:denyWrite=$false
                function script:Initialize-PPNvmlPower {throw 'Test NVML unavailable'}
                function script:Find-PPNvidiaSmi {'test-smi.exe'}
                function script:Invoke-PPCommand {
                    param($FilePath,$Arguments,$TimeoutSeconds)
                    if ($Arguments -contains '--power-limit') {
                        if ($script:denyWrite) {return [pscustomobject]@{ExitCode=1;Output='';Error='Insufficient Permissions'}}
                        if (-not $script:ignoreWrite) {$script:lowWatts=[double]$Arguments[-1]}
                        return [pscustomobject]@{ExitCode=0;Output='';Error=''}
                    }
                    [pscustomobject]@{ExitCode=0;Error='';Output=('GPU-00000000-0000-0000-0000-000000000000, Test GPU, '+$script:lowWatts+', 600, 200, 600, 390')}
                }
                function script:Get-PPPowerDevice {param($Id) & $script:powerRealGet $Id}
                $device=Get-PPPowerDevice '0'
                & $script:powerRealSet $device.Uuid 450
                $applied=$script:lowWatts
                $script:ignoreWrite=$true;$verification=$false;$permission=$false
                try {& $script:powerRealSet $device.Uuid 425} catch {$verification=$_.Exception.Message -match 'verification failed'}
                $script:denyWrite=$true
                try {& $script:powerRealSet $device.Uuid 400} catch {$permission=$_.Exception.Message -match 'permission'}
                [pscustomobject]@{Interface=$device.Interface;Applied=$applied;Verification=$verification;Permission=$permission}
            } finally {foreach ($name in $saved.Keys) {Set-Item "Function:script:$name" $saved[$name]}}
        }
        Assert-True ($r.Interface -eq 'nvidia-smi' -and $r.Applied -eq 450 -and $r.Verification -and $r.Permission)
    }
    Test-Case 'Forced process termination leaves a durable journal that a fresh process restores' {
        $crashRoot=Initialize-PPDataRoot (Join-Path $powerRoot 'crash-process')
        $process=$null
        try {
            $start=New-Object Diagnostics.ProcessStartInfo
            $start.FileName=Get-PPWindowsPowerShellPath
            $start.Arguments=(@('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $testRoot 'PowerCrashHarness.ps1'),'-DataRoot',$crashRoot,'-Mode','Hold') | ForEach-Object {ConvertTo-PPArgument $_}) -join ' '
            $start.UseShellExecute=$false;$start.CreateNoWindow=$true
            $process=[Diagnostics.Process]::Start($start)
            $deadline=[DateTime]::UtcNow.AddSeconds(15)
            while (-not (Test-Path (Join-Path $crashRoot 'ready')) -and [DateTime]::UtcNow -lt $deadline -and -not $process.HasExited) {Start-Sleep -Milliseconds 50}
            Assert-True (Test-Path (Join-Path $crashRoot 'ready')) 'Simulated driver process did not reach the crash boundary.'
            $process.Kill();$process.WaitForExit()
            Assert-True ((Read-PPJson (Join-Path $crashRoot 'fake-driver.json')).Watts -eq 450)
            Assert-True (Test-Path (Join-Path $crashRoot 'Runtime\gpu-power-recovery.json'))
            $result=Invoke-PPCommand (Get-PPWindowsPowerShellPath) @('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $testRoot 'PowerCrashHarness.ps1'),'-DataRoot',$crashRoot,'-Mode','Recover')
            Assert-True ($result.ExitCode -eq 0) ($result.Error+$result.Output)
            Assert-True ((Read-PPJson (Join-Path $crashRoot 'fake-driver.json')).Watts -eq 575)
            Assert-False (Test-Path (Join-Path $crashRoot 'Runtime\gpu-power-recovery.json'))
        } finally {if ($process) {if (-not $process.HasExited) {$process.Kill()};$process.Dispose()}}
    }
    Test-Case 'Multi-GPU mining captures originals durably before writes and restores each independently' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest
            $status=Start-PPMiningPower $script:powerTestRoot $cfg
            $journal=Read-PPJson (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')
            $applied=@($script:devices['0'].CurrentWatts,$script:devices['1'].CurrentWatts)
            Restore-PPMiningPower $script:powerTestRoot
            [pscustomobject]@{Status=$status;Originals=@($journal.Devices.OriginalWatts);Applied=$applied;Restored=@($script:devices['0'].CurrentWatts,$script:devices['1'].CurrentWatts);Pending=Test-Path (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')}
        }
        Assert-True ($r.Status -eq 'Active' -and ($r.Originals -join ',') -eq '575,500' -and ($r.Applied -join ',') -eq '450,450' -and ($r.Restored -join ',') -eq '575,500' -and -not $r.Pending)
    }
    Test-Case 'Disabled power management never writes limits or creates recovery state' {
        $r=& $powerModule {$cfg=Reset-PPPowerTest;$cfg.MiningPowerLimitWatts=$null;[void](Start-PPMiningPower $script:powerTestRoot $cfg);$script:sets.Count}
        Assert-True ($r -eq 0)
    }
    Test-Case 'Partial apply and verification failure roll back earlier GPUs and preserve failed recovery entries' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$script:failAfterWrite=$script:devices['1'].Uuid
            $failed=$false
            try {Start-PPMiningPower $script:powerTestRoot $cfg} catch {$failed=$true}
            $journal=Read-PPJson (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')
            $first=$script:devices['0'].CurrentWatts
            $script:failAfterWrite='';Restore-PPMiningPower $script:powerTestRoot -Recovery
            [pscustomobject]@{Failed=$failed;Remaining=@($journal.Devices).Count;First=$first;Second=$script:devices['1'].CurrentWatts}
        }
        Assert-True ($r.Failed -and $r.Remaining -eq 1 -and $r.First -eq 575 -and $r.Second -eq 500)
    }
    Test-Case 'Unsupported GPUs and out-of-range requests fail before any GPU is modified' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$script:devices['1'].Supported=$false
            $failed=0
            try {Start-PPMiningPower $script:powerTestRoot $cfg} catch {$failed++}
            $script:devices['1'].Supported=$true;$cfg.MiningPowerLimitWatts=700
            try {Start-PPMiningPower $script:powerTestRoot $cfg} catch {$failed++}
            [pscustomobject]@{Failed=$failed;Writes=$script:sets.Count}
        }
        Assert-True ($r.Failed -eq 2 -and $r.Writes -eq 0)
    }
    Test-Case 'Permission failure blocks mining, retains originals and is recoverable when limiting is disabled' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$script:deny=$script:devices['1'].Uuid
            $state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            $pending=Test-Path (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')
            $errorText=$state.LastError;$script:deny='';$cfg.MiningPowerLimitWatts=$null
            [void](Start-PPMiningPower $script:powerTestRoot $cfg)
            [pscustomobject]@{Starts=$script:startCount;Pending=$pending;Error=$errorText;Restored=$script:devices['1'].CurrentWatts}
        }
        Assert-True ($r.Starts -eq 0 -and $r.Pending -and $r.Error -match 'permissions' -and $r.Restored -eq 500)
    }
    foreach ($reason in @('User active','Workstation unlocked','Stopped manually','Cooling','PearlPilot exited','Windows session ending')) {
        Test-Case "Controller restores original limits on $reason" {
            $r=& $powerModule {
                param($Reason)
                $cfg=Reset-PPPowerTest;$state=New-PPControllerState
                $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
                [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
                $mining=$state.State
                $intent.ShouldMine=$false;$intent.Status=$Reason
                [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
                $count=$script:sets.Count
                [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
                [pscustomobject]@{Mining=$mining;Original=$script:devices['0'].CurrentWatts;Count=$count;Final=$script:sets.Count}
            } $reason
            Assert-True ($r.Mining -eq 'MINING' -and $r.Original -eq 575 -and $r.Count -eq $r.Final)
        }
    }
    Test-Case 'WildRig crash and Docker stop exception both restore power through controller cleanup' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            $script:minerRunning=$false;$script:stopFailure=$true
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            [pscustomobject]@{Original=$script:devices['0'].CurrentWatts;Error=$state.LastError}
        }
        Assert-True ($r.Original -eq 575 -and $r.Error -match 'exited unexpectedly')
    }
    Test-Case 'A surviving miner never gets a lease after a failed stop until cleanup and power setup succeed' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            $now=[DateTime]::UtcNow
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot $now)
            $intent.ShouldMine=$false;$script:stopFailure=$true
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot $now.AddSeconds(1))
            $invalidated=$state.StopPending -and -not $state.StartedUtc -and -not $state.LastTelemetry -and $script:devices['0'].CurrentWatts -eq 575
            $intent.ShouldMine=$true
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot $state.NextAttemptUtc)
            $held=$state.StopPending -and $script:renewCount -eq 1 -and $script:startCount -eq 1 -and $script:devices['0'].CurrentWatts -eq 575
            $script:stopFailure=$false
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot $state.NextAttemptUtc)
            $restarted=$state.State -eq 'MINING' -and -not $state.StopPending -and $script:devices['0'].CurrentWatts -eq 450 -and
                $script:renewCount -eq 2 -and $script:startCount -eq 2
            Stop-PPControllerMiner $state $script:powerTestRoot
            [pscustomobject]@{Invalidated=$invalidated;Held=$held;Restarted=$restarted}
        }
        Assert-True ($r.Invalidated -and $r.Held -and $r.Restarted)
    }
    Test-Case 'A cold controller restores a crash journal even when the saved opt-in setting is off' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;[void](Start-PPMiningPower $script:powerTestRoot $cfg)
            # Discard all controller state, as a worker restart does.
            $cfg.MiningPowerLimitWatts=$null;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$false;Status='Startup';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            [pscustomobject]@{Original=$script:devices['0'].CurrentWatts;Starts=$script:startCount;Pending=Test-Path (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')}
        }
        Assert-True ($r.Original -eq 575 -and $r.Starts -eq 0 -and -not $r.Pending)
    }
    Test-Case 'Policy changes during GPU preparation cancel WildRig startup and restore power' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot -CanStart {$script:sets.Count -eq 0})
            [pscustomobject]@{Original=$script:devices['0'].CurrentWatts;Starts=$script:startCount;Writes=$script:sets.Count;
                Error=$state.LastError;Failures=$state.Failures;State=$state.State}
        }
        Assert-True ($r.Original -eq 575 -and $r.Writes -eq 4 -and $r.Starts -eq 0 -and -not $r.Error -and $r.Failures -eq 0 -and $r.State -eq 'PAUSED')
    }
    Test-Case 'Mining wattage changes stop, restore, recapture and apply the new limit' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            $cfg.MiningPowerLimitWatts=425
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            $journal=Read-PPJson (Join-Path $script:powerTestRoot 'Runtime\gpu-power-recovery.json')
            $applied=$script:devices['0'].CurrentWatts
            Stop-PPControllerMiner $state $script:powerTestRoot
            [pscustomobject]@{Original=$journal.Devices[0].OriginalWatts;Applied=$applied;Starts=$script:startCount}
        }
        Assert-True ($r.Original -eq 575 -and $r.Applied -eq 425 -and $r.Starts -eq 2)
    }
    Test-Case '84 C thermal cutoff reaches the same restore path and preserves hysteresis' {
        $r=& $powerModule {
            $cfg=Reset-PPPowerTest;$state=New-PPControllerState
            $intent=[pscustomobject]@{ShouldMine=$true;Status='Locked';Configuration=$cfg}
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            $thermal=New-PPThermalState
            Update-PPThermalState $thermal 84 $true 84 -MiningRequested $true
            $decision=Get-PPMiningDecision -SessionState Locked -LockedSinceUtc ([DateTime]::UtcNow.AddMinutes(-10)) -ThermalSafe $thermal.Safe
            $intent.ShouldMine=$decision.ShouldMine;$intent.Status=$decision.Status
            [void](Invoke-PPControllerTick $state $intent $script:powerTestRoot)
            [pscustomobject]@{Safe=$thermal.Safe;Original=$script:devices['0'].CurrentWatts}
        }
        Assert-True (-not $r.Safe -and $r.Original -eq 575)
    }
} finally {
    Remove-Module Backend -Force
    Import-Module (Join-Path $root 'Core\PearlPilot.psm1') -Force
}
Test-Case 'One power value persists while the saved 84 C thermal threshold is preserved' {
    $settingsRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\power-config-'+[guid]::NewGuid().ToString('N')))
    $config=Get-PPConfiguration $settingsRoot
    Assert-True ($null -eq $config.MiningPowerLimitWatts)
    $config.MiningPowerLimitWatts=450
    $config.TemperatureLimitC=84
    Save-PPConfiguration $config $settingsRoot
    $saved=Get-PPConfiguration $settingsRoot
    Assert-True ($saved.MiningPowerLimitWatts -eq 450 -and $saved.TemperatureLimitC -eq 84)
}
Test-Case 'Blank disables mining power limiting and invalid watts are rejected' {
    foreach ($value in @($null,'','  ')) {Assert-True ($null -eq (Get-PPConfiguredMiningWatts ([pscustomobject]@{MiningPowerLimitWatts=$value})))}
    foreach ($value in @('abc',0,-1,'NaN','Infinity')) {Assert-Throws {Get-PPConfiguredMiningWatts ([pscustomobject]@{MiningPowerLimitWatts=$value})} 'positive watts'}
}
Test-Case 'Earlier power settings migrate to one conservative value' {
    $settingsRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\power-migration-'+[guid]::NewGuid().ToString('N')))
    Write-PPJson (Join-Path $settingsRoot 'config.json') ([pscustomobject]@{MiningPowerEnabled=$true;MiningPowerLimits=@([pscustomobject]@{Watts=450},[pscustomobject]@{Watts=400});TemperatureLimitC=84})
    $saved=Get-PPConfiguration $settingsRoot
    Assert-True ($saved.MiningPowerLimitWatts -eq 400 -and $saved.TemperatureLimitC -eq 84)
    Assert-True ($null -eq $saved.PSObject.Properties['MiningPowerLimits'])
}
Test-Case 'Power wattage fits the WildRig card with matching inputs and balanced columns' {
    $savedConfig=Get-Variable configuration -Scope Script -ErrorAction SilentlyContinue
    $savedAppRoot=Get-Variable appRoot -Scope Script -ErrorAction SilentlyContinue
    $form=New-Object Windows.Forms.Form
    try {
        $script:configuration=Get-PPConfiguration (Join-Path $testRoot '.test-output\power-ui-config')
        $script:configuration.MiningPowerLimitWatts=450
        $script:appRoot=$root
        $page=New-Object Windows.Forms.Panel;$page.Dock='Fill';$form.Controls.Add($page)
        Add-PPSettingsPage $form $page
        $form.Location=New-Object Drawing.Point(-20000,-20000);$form.StartPosition='Manual';$form.ShowInTaskbar=$false
        $form.Font=New-Object Drawing.Font('Segoe UI',10)
        $form.ForeColor=$script:menuColors.Text;$form.BackColor=$script:menuColors.Canvas
        foreach ($size in @(@(860,560),@(1100,660))) {
            $form.ClientSize=New-Object Drawing.Size($size[0],$size[1]);$form.Show();$form.PerformLayout()
            $controls=@(Get-TestMenuControls $page)
            $power=@($controls | Where-Object {$_.AccessibleName -eq 'GPU power limit (watts; blank to disable)'})
            $intensity=@($controls | Where-Object {$_.AccessibleName -eq 'Intensity (blank for auto)'})[0]
            Assert-True ($power.Count -eq 1 -and $power[0].Text -eq '450')
            $box=$power[0]
            Assert-True ($box.Width -eq $intensity.Width -and $box.Height -eq $intensity.Height)
            Assert-True ($box.Parent.Parent -eq $intensity.Parent.Parent) 'Power and intensity should share the WildRig field grid.'
            $card=$box.Parent.Parent.Parent
            Assert-True ($card.Width -lt $page.Width*0.6 -and $card.Bottom -le $card.Parent.ClientSize.Height)
            Assert-True (@($controls | Where-Object {$_ -is [Windows.Forms.TrackBar] -or $_ -is [Windows.Forms.NumericUpDown]}).Count -eq 0)
            $bitmap=New-Object Drawing.Bitmap($form.Width,$form.Height)
            try {$form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$bitmap.Width,$bitmap.Height)));$bitmap.Save((Join-Path $testRoot ('.test-output\settings-integrated-'+$size[0]+'.png')))} finally {$bitmap.Dispose()}
            $scroll=@(Get-TestMenuControls $page | Where-Object {$_ -is [Windows.Forms.Panel] -and $_.AutoScroll})[0]
            Assert-True ($scroll.AutoScrollMinSize.Height -eq 0)
        }
    } finally {
        $form.Dispose()
        if ($savedConfig) {$script:configuration=$savedConfig.Value} else {Remove-Variable configuration -Scope Script -ErrorAction SilentlyContinue}
        if ($savedAppRoot) {$script:appRoot=$savedAppRoot.Value} else {Remove-Variable appRoot -Scope Script -ErrorAction SilentlyContinue}
    }
}
Test-Case 'Permission errors offer actionable recovery without exposing device identifiers in the overview' {
    $message='GPU GPU-00000000-0000-0000-0000-000000000000 power change failed: Insufficient Permissions'
    Assert-True (Test-PPPowerPermissionRequired $message)
    Assert-False (Test-PPPowerPermissionRequired 'GPU power change verification failed')
    $snapshot=[pscustomobject]@{State='ERROR';Error=$message}
    $tray=Get-PPTrayStatus $snapshot 'Manual mining' $null $false
    Assert-True ($tray.Title -eq 'GPU power needs permission' -and $tray.Detail -match 'Restart as administrator')
    $state=New-PPControllerState
    Set-PPRecovery $state ('GPU_POWER_PERMISSION_REQUIRED: '+$message)
    Assert-True ($state.State -eq 'ERROR' -and $state.Failures -eq 6) 'Permission errors should not repeatedly retry driver writes.'
}
Test-Case 'Administrator restart uses UAC, stays hidden, and does not resume manual mining' {
    $module=Get-Module PearlPilot
    $result=& $module {
        param($Root)
        $script:launchSeen=$null;$script:cancelUac=$false
        function script:Start-Process {
            param($FilePath,$ArgumentList,$Verb,$WindowStyle,[switch]$PassThru,$ErrorAction)
            $script:launchSeen=[pscustomobject]@{FilePath=$FilePath;Arguments=$ArgumentList;Verb=$Verb;WindowStyle=$WindowStyle}
            if ($script:cancelUac) {throw (New-Object ComponentModel.Win32Exception(1223))}
            $fake=New-Object PSObject
            $fake | Add-Member ScriptMethod Dispose {}
            $fake
        }
        try {
            $started=Start-PPAdministratorRestart $Root
            $launch=$script:launchSeen
            $script:cancelUac=$true
            $cancelled=Start-PPAdministratorRestart $Root
            [pscustomobject]@{Started=$started;Cancelled=$cancelled;Launch=$launch}
        } finally {Remove-Item Function:script:Start-Process}
    } $root
    Assert-True ($result.Started -and -not $result.Cancelled)
    Assert-True ($result.Launch.Verb -eq 'RunAs' -and $result.Launch.WindowStyle -eq 'Hidden')
    Assert-True ($result.Launch.Arguments -match '-RestartParentId' -and $result.Launch.Arguments -match '-RestartUserSid')
    Assert-False ($result.Launch.Arguments -match '-MineNow')
    Assert-True ((Get-PPAdministratorLaunch $root -MineNow).Arguments -match '-MineNow')
}
Test-Case 'Sign-in startup always uses the UAC bootstrap instead of bypassing approval' {
    $module=Get-Module PearlPilot
    $result=& $module {
        param($Root)
        $saved=@{}
        foreach ($name in @('Test-PPAdministrator','Get-PPWindowsScriptHostPath')) {$saved[$name]=(Get-Command $name).ScriptBlock}
        $script:testAdmin=$false;$script:runLevel=''
        function script:Test-PPAdministrator {$script:testAdmin}
        function script:Get-PPWindowsScriptHostPath {'C:\Windows\System32\wscript.exe'}
        function script:New-ScheduledTaskAction {param($Execute,$Argument,$WorkingDirectory) 'fake-action'}
        function script:New-ScheduledTaskTrigger {param([switch]$AtLogOn,$User) 'fake-trigger'}
        function script:New-ScheduledTaskPrincipal {param($UserId,$LogonType,$RunLevel) $script:runLevel=$RunLevel;'fake-principal'}
        function script:New-ScheduledTaskSettingsSet {param($MultipleInstances,$ExecutionTimeLimit,[switch]$StartWhenAvailable,[switch]$AllowStartIfOnBatteries,[switch]$DontStopIfGoingOnBatteries) 'fake-settings'}
        function script:Register-ScheduledTask {param($TaskName,$Action,$Trigger,$Principal,$Settings,$Description,[switch]$Force)}
        try {
            Enable-PPStartup $Root
            $limited=$script:runLevel
            $script:testAdmin=$true
            Enable-PPStartup $Root
            $highest=$script:runLevel
            Enable-PPStartup $Root
            [pscustomobject]@{Limited=$limited;Highest=$highest;Disabled=$script:runLevel}
        } finally {
            foreach ($name in $saved.Keys) {Set-Item "Function:script:$name" $saved[$name]}
            foreach ($name in @('New-ScheduledTaskAction','New-ScheduledTaskTrigger','New-ScheduledTaskPrincipal','New-ScheduledTaskSettingsSet','Register-ScheduledTask')) {Remove-Item "Function:script:$name"}
        }
    } $root
    Assert-True ($result.Limited -eq 'Limited' -and $result.Highest -eq 'Limited' -and $result.Disabled -eq 'Limited')
}

Test-Case 'Mine now requests UAC only when needed and cancellation preserves stopped intent' {
    $tokens=$null;$parseErrors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Core\TrayActions.ps1'),[ref]$tokens,[ref]$parseErrors)
    $definition=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Switch-PPMining'},$true)
    $harness=New-Module -ScriptBlock {
        param($Definition)
        . ([scriptblock]::Create($Definition))
        function Start-PPAdministratorRestart {param($AppRoot,[switch]$MineNow) $script:prompts++;$script:mineAfterUac=[bool]$MineNow;$script:approve}
        function Save-PPConfiguration {param($Configuration) $script:saves++}
        function Send-PPBackendRequest {param($DataRoot,$Action) $script:retries++}
        function Stop-PPManagedMiner {param($Reason) $script:stops++}
        function Write-PPLog {param($Message)}
        function Show-PPTrayError {param($Action,$Exception) throw $Exception}
        function Invoke-Click {
            param($Admin,$Watts,$Active,$Approve)
            $script:isAdministrator=$Admin;$script:configuration=[pscustomobject]@{MiningPowerLimitWatts=$Watts;UserStopped=(-not $Active)}
            $script:manualMining=$Active;$script:miningRequested=$false;$script:backendStatus=$null;$script:exitRequested=$false
            $script:approve=$Approve;$script:prompts=0;$script:saves=0;$script:retries=0;$script:stops=0;$script:mineAfterUac=$false
            $script:appRoot='test-only';$script:dataRoot='test-only'
            Switch-PPMining
            [pscustomobject]@{Prompts=$script:prompts;MineAfterUac=$script:mineAfterUac;Saves=$script:saves;Retries=$script:retries;Stops=$script:stops;
                Exiting=$script:exitRequested;Manual=$script:manualMining;UserStopped=$script:configuration.UserStopped}
        }
        Export-ModuleMember -Function Invoke-Click
    } -ArgumentList $definition.Extent.Text
    $approved=& $harness {Invoke-Click $false 450 $false $true}
    Assert-True ($approved.Prompts -eq 1 -and $approved.MineAfterUac -and $approved.Exiting -and $approved.Saves -eq 0 -and $approved.Retries -eq 0)
    $cancelled=& $harness {Invoke-Click $false 450 $false $false}
    Assert-True ($cancelled.Prompts -eq 1 -and -not $cancelled.Exiting -and -not $cancelled.Manual -and $cancelled.UserStopped -and $cancelled.Saves -eq 0)
    $elevated=& $harness {Invoke-Click $true 450 $false $false}
    Assert-True ($elevated.Prompts -eq 0 -and $elevated.Manual -and $elevated.Retries -eq 1)
    $unlimited=& $harness {Invoke-Click $false $null $false $false}
    Assert-True ($unlimited.Prompts -eq 0 -and $unlimited.Manual -and $unlimited.Retries -eq 1)
    $stop=& $harness {Invoke-Click $false 450 $true $false}
    Assert-True ($stop.Prompts -eq 0 -and $stop.Stops -eq 1 -and -not $stop.Manual -and $stop.UserStopped)
}

Test-Case 'Every unelevated launch requests UAC and cancellation never continues to the tray' {
    $module=Get-Module PearlPilot
    $r=& $module {
        $savedAdmin=(Get-Command Test-PPAdministrator).ScriptBlock
        $savedRestart=(Get-Command Start-PPAdministratorRestart).ScriptBlock
        $script:admin=$false;$script:approved=$true;$script:prompts=0;$script:setupSeen=$false;$script:mineSeen=$false
        function script:Test-PPAdministrator {$script:admin}
        function script:Start-PPAdministratorRestart {param($AppRoot,[switch]$Setup,[switch]$MineNow) $script:prompts++;$script:setupSeen=[bool]$Setup;$script:mineSeen=[bool]$MineNow;$script:approved}
        try {
            $normal=Request-PPStartupElevation 'test-only'
            $normalPrompts=$script:prompts
            $script:approved=$false
            $cancelled=Request-PPStartupElevation 'test-only' -Setup -MineNow
            $setup=$script:setupSeen;$mine=$script:mineSeen
            $script:admin=$true
            $elevated=Request-PPStartupElevation 'test-only'
            [pscustomobject]@{Normal=$normal;NormalPrompts=$normalPrompts;Cancelled=$cancelled;Prompts=$script:prompts;Setup=$setup;Mine=$mine;Elevated=$elevated}
        } finally {Set-Item Function:script:Test-PPAdministrator $savedAdmin;Set-Item Function:script:Start-PPAdministratorRestart $savedRestart}
    }
    Assert-True ($r.Normal -and $r.NormalPrompts -eq 1 -and $r.Cancelled -and $r.Prompts -eq 2)
    Assert-True ($r.Setup -and $r.Mine -and -not $r.Elevated)
    $launch=Get-PPAdministratorLaunch $root -Setup -MineNow
    Assert-True ($launch.Arguments -match '-Setup' -and $launch.Arguments -match '-MineNow')
}
