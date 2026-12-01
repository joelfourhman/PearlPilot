# Deterministic integration tests: all Docker/GPU writes are simulated.
Import-Module (Join-Path $root 'Core\Backend.psm1') -Force
$tuneModule=Get-Module Backend
$tuneRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\tune-'+[guid]::NewGuid().ToString('N')))
& $tuneModule {
    param($Root)
    $script:tuneTestRoot=$Root
    function script:Reset-PPTuneTest {
        $script:clock=[DateTime]::UtcNow;$script:cancelAt=$null;$script:thermalAt=$null;$script:crashAt=$null
        $script:denyApply=$false;$script:denyRestore=$false;$script:running=$false;$script:startCount=0;$script:poll=0;$script:warmSpike=$true;$script:measureNoise=$false
        $script:currentRoot=Initialize-PPDataRoot (Join-Path $script:tuneTestRoot ([guid]::NewGuid().ToString('N')))
        [void][IO.Directory]::CreateDirectory((Join-Path $script:currentRoot 'Backend'))
        $script:devices=@{}
        foreach($i in @(0,1)) {
            $d=[pscustomobject]@{Uuid=('GPU-00000000-0000-0000-0000-00000000000'+$i);Index=[string]$i;Name='Simulated GPU';Supported=$true;CurrentWatts=575;MinimumWatts=400;MaximumWatts=600}
            $script:devices[[string]$i]=$d;$script:devices[$d.Uuid]=$d
        }
        $script:installation=[pscustomobject]@{Image='sha256:test-only';Version='0.52.3';Help='--algo pearlhash --gpu-list --pearlhash-kernel --gpu-intensity';MiningValidated=$true}
        $cfg=Get-PPConfiguration $script:currentRoot
        $cfg.Configured=$true;$cfg.Wallet='prl1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';$cfg.TemperatureLimitC=84;$cfg.MiningPowerLimitWatts=500
        $cfg
    }
    function script:Get-PPPowerDevices {param($GpuList) foreach($id in ($GpuList -split ',')) {$script:devices[$id]} }
    function script:Get-PPPowerDevice {param($Id) $script:devices[$Id]}
    function script:Set-PPPowerDevice {
        param($Uuid,$Watts)
        if (-not (Test-Path (Join-Path $script:currentRoot 'Runtime\gpu-power-recovery.json'))) {throw 'Missing original power journal'}
        if ($script:denyApply -and $Watts -ne 575) {throw 'Insufficient Permissions'}
        if ($script:denyRestore -and $Watts -eq 575) {throw 'Restoration permission denied'}
        $script:devices[$Uuid].CurrentWatts=$Watts
    }
    function script:Get-PPGpuTemperature {
        param($GpuList)
        $temperature=if($script:thermalAt -and $script:clock -ge $script:thermalAt){84}else{70}
        [pscustomobject]@{Available=$true;UpdatedUtc=$script:clock.ToString('o');TemperatureC=$temperature;
            Gpus=@($GpuList -split ',' | ForEach-Object {[pscustomobject]@{PowerWatts=$script:devices[$_].CurrentWatts*0.9}})}
    }
    function script:Test-PPOtherMinerRunning {param($ExecutablePath,$OwnedProcessId) $false}
    function script:Test-PPGamingProcess {param($Names) $false}
    function script:Start-PPDockerMiner {param($Identity,$Configuration,$Installation) $script:running=$true;$script:startCount++;$script:poll=0}
    function script:Stop-PPDockerMiner {param($Identity,[switch]$Remove) $script:running=$false}
    function script:Invoke-PPDocker {param($Arguments,$TimeoutSeconds) [pscustomobject]@{ExitCode=0;Output='';Error=''} }
    function script:Read-PPInstallation {param($DataRoot,$Slot='active') if($Slot -eq 'active') {$script:installation}}
    function script:Get-PPDockerTelemetry {
        param($Identity,$Installation)
        $script:poll++
        $power=[double]$script:devices['0'].CurrentWatts
        $hash=switch ($power) {400 {380e12};444 {405e12};488 {414e12};500 {420e12};531 {425e12};575 {430e12};default {$power*0.8e12}}
        if ($script:warmSpike -and $script:poll -le 10) {$hash*=2}
        if ($script:measureNoise -and $script:poll -gt 10 -and $script:poll % 2 -eq 0) {$hash*=0.7}
        $running=$script:running -and (-not $script:crashAt -or $script:clock -lt $script:crashAt)
        [pscustomobject]@{ContainerRunning=$running;Hashrate=$hash;LastHashUtc=$script:clock.ToString('o');Accepted=$script:poll;Rejected=0;PoolConnected=$true;RecentErrors=@()}
    }
    function script:Invoke-PPSimulatedTune {
        param($Cfg)
        Invoke-PPPowerTune $script:currentRoot $Cfg $script:installation -Authorized -Clock {$script:clock} -Wait {param($Seconds) $script:clock=$script:clock.AddSeconds($Seconds)} -Cancelled {$null -ne $script:cancelAt -and $script:clock -ge $script:cancelAt}
    }
} $tuneRoot
try {
    Test-Case 'Power tuning requires authorization before driver or miner access' {
        Assert-Throws {Invoke-PPPowerTune $tuneRoot $null $null} 'authorization'
    }
    Test-Case 'Power sweep uses supported limits, includes configured watts, and respects multiple GPU originals' {
        $r=& $tuneModule {
            $cfg=Reset-PPTuneTest
            $first=Get-PPPowerTunePlan $cfg
            $cfg.GpuList='0,1';$script:devices['1'].MinimumWatts=450;$script:devices['1'].CurrentWatts=500
            $second=Get-PPPowerTunePlan $cfg
            [pscustomobject]@{First=$first.Watts;Second=$second.Watts;Maximum=$second.MaximumWatts}
        }
        Assert-True (($r.First -join ',') -eq '400,444,488,500,531,575')
        Assert-True ($r.Maximum -eq 500 -and ($r.Second | Measure-Object -Minimum).Minimum -eq 450 -and ($r.Second | Measure-Object -Maximum).Maximum -eq 500)
    }
    Test-Case 'Power tune measures six caps, excludes warmup, restores 575 W and recommends the lowest cap retaining 95 percent' {
        $r=& $tuneModule {
            $cfg=Reset-PPTuneTest;$report=Invoke-PPSimulatedTune $cfg
            [pscustomobject]@{Report=$report;Original=$script:devices['0'].CurrentWatts;Configured=$cfg.MiningPowerLimitWatts;Running=$script:running;Starts=$script:startCount}
        }
        Assert-True ($r.Report.Status -eq 'Completed' -and $r.Report.Results.Count -eq 6 -and $r.Starts -eq 6)
        Assert-True (@($r.Report.Results | Where-Object {-not $_.Stable -or $_.Samples -ne 20}).Count -eq 0)
        Assert-True ($r.Report.Results[0].AverageHashrate -eq 380e12) 'Warmup spikes must not affect averages.'
        Assert-True ($r.Report.Recommendation.BalancedWatts -eq 488 -and $r.Report.Recommendation.FastestWatts -eq 575 -and $r.Report.Recommendation.EfficientWatts -eq 400)
        Assert-True ($r.Original -eq 575 -and $r.Configured -eq 500 -and -not $r.Running -and -not $r.Report.RestorationPending)
    }
    foreach($scenario in @('cancel','thermal','crash','permission','restoration')) {
        Test-Case "Power tune handles $scenario and retains recovery when needed" {
            $r=& $tuneModule {
                param($Scenario)
                $cfg=Reset-PPTuneTest
                switch($Scenario) {
                    'cancel' {$script:cancelAt=$script:clock.AddSeconds(36)}
                    'thermal' {$script:thermalAt=$script:clock.AddSeconds(36)}
                    'crash' {$script:crashAt=$script:clock.AddSeconds(36)}
                    'permission' {$script:denyApply=$true}
                    'restoration' {$script:denyRestore=$true;$script:cancelAt=$script:clock.AddSeconds(36)}
                }
                $failed=$false
                try {Invoke-PPSimulatedTune $cfg} catch {$failed=$true}
                $report=Read-PPJson (Join-Path $script:currentRoot 'Backend\power-tuning.json')
                $original=$script:devices['0'].CurrentWatts
                $pending=Test-Path (Join-Path $script:currentRoot 'Runtime\gpu-power-recovery.json')
                $script:denyRestore=$false;Restore-PPMiningPower $script:currentRoot
                [pscustomobject]@{Failed=$failed;Report=$report;Original=$original;Pending=$pending;Running=$script:running}
            } $scenario
            Assert-True ($r.Failed -and $r.Report.Status -eq $(if($scenario -eq 'cancel'){'Cancelled'}else{'Interrupted'}) -and $null -eq $r.Report.Recommendation -and -not $r.Running)
            if ($scenario -eq 'restoration') {Assert-True ($r.Pending -and $r.Report.RestorationPending)} else {Assert-True ($r.Original -eq 575 -and -not $r.Pending)}
        }
    }
    Test-Case 'Unstable measurements cannot produce an applyable recommendation' {
        $r=& $tuneModule {
            $cfg=Reset-PPTuneTest;$script:measureNoise=$true
            Invoke-PPSimulatedTune $cfg
        }
        Assert-True ($r.Status -eq 'Completed' -and $null -eq $r.Recommendation -and @($r.Results | Where-Object {$_.Stable}).Count -eq 0)
    }
    Test-Case 'A multi-GPU tune uses one common cap and restores different original limits' {
        $r=& $tuneModule {
            $cfg=Reset-PPTuneTest;$cfg.GpuList='0,1';$script:devices['1'].MinimumWatts=450;$script:devices['1'].CurrentWatts=500
            $report=Invoke-PPSimulatedTune $cfg
            [pscustomobject]@{Report=$report;First=$script:devices['0'].CurrentWatts;Second=$script:devices['1'].CurrentWatts}
        }
        Assert-True ($r.Report.Status -eq 'Completed' -and $r.Report.Results.Count -eq 5 -and $r.First -eq 575 -and $r.Second -eq 500)
    }
    Test-Case 'Applying a completed balanced result changes only the saved mining cap and rejects stale context or active mining' {
        $r=& $tuneModule {
            $cfg=Reset-PPTuneTest;$report=Invoke-PPSimulatedTune $cfg
            $statusPath=Join-Path $script:currentRoot 'Runtime\backend-status.json'
            Write-PPJson $statusPath ([pscustomobject]@{UpdatedUtc=[DateTime]::UtcNow.ToString('o');State='PAUSED';Desired=$false;Operation=$null})
            $cfg.GpuIntensity='20';$stale=$false
            try {Set-PPPowerTuneRecommendation $script:currentRoot $cfg} catch {$stale=$true}
            $cfg.GpuIntensity='';$applied=Set-PPPowerTuneRecommendation $script:currentRoot $cfg
            $saved=Get-PPConfiguration $script:currentRoot
            Write-PPJson $statusPath ([pscustomobject]@{UpdatedUtc=[DateTime]::UtcNow.ToString('o');State='MINING';Desired=$true;Operation=$null})
            $active=$false;try {Set-PPPowerTuneRecommendation $script:currentRoot $cfg} catch {$active=$true}
            [pscustomobject]@{Stale=$stale;Active=$active;Applied=$applied;Saved=$saved.MiningPowerLimitWatts;Original=$script:devices['0'].CurrentWatts;Cutoff=$saved.TemperatureLimitC}
        }
        Assert-True ($r.Stale -and $r.Active -and $r.Applied -eq 488 -and $r.Saved -eq 488 -and $r.Original -eq 575 -and $r.Cutoff -eq 84)
    }
    Test-Case 'Tools show tuning results, balanced apply, cancellation progress, and keep the existing wattage field in sync' {
        $oldConfig=Get-Variable configuration -Scope Script -ErrorAction SilentlyContinue
        $form=New-Object Windows.Forms.Form
        try {
            $case=& $tuneModule {
                $cfg=Reset-PPTuneTest;$report=Invoke-PPSimulatedTune $cfg
                [pscustomobject]@{Root=$script:currentRoot;Config=$cfg;Installation=$script:installation}
            }
            $dataRoot=$case.Root;$script:configuration=$case.Config
            $form.ClientSize=New-Object Drawing.Size(1050,600)
            $form.Font=New-Object Drawing.Font('Segoe UI',10);$form.ForeColor=$script:menuColors.Text;$form.BackColor=$script:menuColors.Canvas
            $form.StartPosition='Manual';$form.Location=New-Object Drawing.Point(-20000,-20000);$form.ShowInTaskbar=$false
            $page=Add-PPBackendPage $form 'tune-test-panel'
            $snapshot=[pscustomobject]@{UpdatedUtc=[DateTime]::UtcNow.ToString('o');State='PAUSED';Desired=$false;Installed=$case.Installation;Available=$null;Operation=$null;Error='';Telemetry=$null;Diagnostics=$null}
            $form.Show();Update-PPBackendPage $page $snapshot ''
            Assert-True ($page.Buttons.Count -eq 5 -and $page.Buttons.ApplyTune.Enabled)
            Assert-True ($page.Details.Text -match 'Balanced: 488 W' -and $page.Details.Text -match 'Most efficient: 400 W')
            $bitmap=New-Object Drawing.Bitmap($form.Width,$form.Height)
            try {$form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$bitmap.Width,$bitmap.Height)));$bitmap.Save((Join-Path $testRoot '.test-output\power-tune-tools.png'))} finally {$bitmap.Dispose()}
            $snapshot.Operation='Tune'
            $snapshot.Telemetry=[pscustomobject]@{Hashrate=400e12;BenchmarkIndex=2;BenchmarkCount=6;BenchmarkName='444 W';BenchmarkPhase='Warming up'}
            Update-PPBackendPage $page $snapshot ''
            Assert-True ($page.Buttons.Tune.Text -eq 'Cancel tuning' -and $page.Buttons.Tune.Enabled -and -not $page.Buttons.ApplyTune.Enabled)
            Assert-True ($page.Details.Text -match '2/6: 444 W - Warming up')
            $field=New-Object Windows.Forms.TextBox;$field.AccessibleName='GPU power limit (watts; blank to disable)';$field.Text='500';$form.Controls.Add($field)
            Set-PPMenuPowerLimitField $form 488
            Assert-True ($field.Text -eq '488')
            $snapshot.Operation=$null;$script:configuration.GpuIntensity='20'
            Update-PPBackendPage $page $snapshot ''
            Assert-False $page.Buttons.ApplyTune.Enabled
        } finally {
            $form.Dispose()
            if ($oldConfig) {$script:configuration=$oldConfig.Value} else {Remove-Variable configuration -Scope Script -ErrorAction SilentlyContinue}
        }
    }
    Test-Case 'Startup marks a crashed tuning run interrupted and clears a recommendation until it is rerun' {
        $path=Join-Path $tuneRoot 'Backend'
        [void][IO.Directory]::CreateDirectory($path)
        $reportPath=Join-Path $path 'power-tuning.json'
        Write-PPJson $reportPath ([pscustomobject]@{Status='Running';Recommendation=[pscustomobject]@{BalancedWatts=450};Error='';CompletedUtc='';RestorationPending=$false})
        Repair-PPInterruptedPowerTune $tuneRoot
        $report=Read-PPJson $reportPath
        Assert-True ($report.Status -eq 'Interrupted' -and $null -eq $report.Recommendation -and -not $report.RestorationPending)
    }
    Test-Case 'Tuning requests require the current open panel and cancellation is tied to its run' {
        $cfg=Get-PPConfiguration $tuneRoot
        $at=[DateTime]::UtcNow
        $intent=[pscustomobject]@{ShouldMine=$false;Status='Backend panel open';PanelId='current';UpdatedUtc=$at.ToString('o');Configuration=$cfg}
        $request=[pscustomobject]@{Action='Tune';PanelId='old';RequestedUtc=$at.ToString('o')}
        Assert-Throws {Assert-PPBackendRequest $request $intent} 'current'
        $request.PanelId='current';Assert-PPBackendRequest $request $intent
        Send-PPBackendRequest $tuneRoot 'CancelTune' -PanelId 'old'
        Assert-False (Test-PPPowerTuneCancelRequest $tuneRoot 'current' $at)
        Send-PPBackendRequest $tuneRoot 'CancelTune' -PanelId 'current'
        Assert-True (Test-PPPowerTuneCancelRequest $tuneRoot 'current' $at)
    }
} finally {
    Remove-Module Backend -Force
    Import-Module (Join-Path $root 'Core\PearlPilot.psm1') -Force
}
