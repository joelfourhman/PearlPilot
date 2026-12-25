function Add-PPBackendPage {
    param($Page, [string]$PanelId)
    $grid = New-PPMenuGrid 1 @(40,114,46,0)
    $Page.Controls.Add($grid)
    $heading=New-PPMenuLabel 'Maintenance' 16 'Text' -Bold -Tight
    $heading.Dock='Fill'
    $grid.Controls.Add($heading,0,0)
    $versions = New-PPMenuGrid 3 @(0)
    $installed = New-PPMenuMetric 'INSTALLED' 'Docker WildRig'
    $available = New-PPMenuMetric 'AVAILABLE' 'Checks automatically'
    $operation = New-PPMenuMetric 'CONTROLLER' 'Mining pauses on this page'
    $operation.Value.Font = New-Object Drawing.Font('Segoe UI Semibold',17)
    $operation.Card.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
    $versions.Controls.Add($installed.Card,0,0)
    $versions.Controls.Add($available.Card,1,0)
    $versions.Controls.Add($operation.Card,2,0)
    $grid.Controls.Add($versions,0,1)

    $actions = New-PPMenuGrid 5 @(40)
    $backendDataRoot=$dataRoot
    $publishIntent=${function:Publish-PPIntent};$showError=${function:Show-PPTrayError}
    $tuningConfiguration=$script:configuration;$settingsForm=$Page.FindForm()
    $buttonMap=@{}
    $buttons=@(@('Diagnostics','Diagnostics'),@('Tune power (~9m)','Tune'),@('Apply balanced','ApplyTune'),@('Rollback','Rollback'),@('Retry controller','Retry'))
    for ($index=0;$index -lt $buttons.Count;$index++) {
        $entry=$buttons[$index];$action=$entry[1]
        $button=New-PPMenuButton $entry[0] -Primary:($action -eq 'Tune')
        $button.Dock='Fill';$button.Margin=New-Object Windows.Forms.Padding(0,0,$(if($index -eq 4){0}else{8}),6)
        $button.AccessibleName=$entry[0]
        if ($action -eq 'ApplyTune') {$button.Enabled=$false}
        $button.Add_Click({
            try {
                if ($action -eq 'ApplyTune') {
                    $watts=Set-PPPowerTuneRecommendation $backendDataRoot $tuningConfiguration
                    Set-PPMenuPowerLimitField $settingsForm $watts
                    $button.Enabled=$false
                } else {
                    & $publishIntent -Status 'Backend panel open'
                    $requested=if($action -eq 'Tune' -and $button.Text -eq 'Cancel tuning'){'CancelTune'}else{$action}
                    if ($requested -eq 'Tune') {
                        $prompt='Run mining at up to six power limits? Each uses 30 seconds of warmup and 60 seconds of measurement (about 9 minutes total). Normal wattage is restored afterward. Keep Tools open; Cancel tuning or leaving Tools stops the test.'
                        if ([Windows.Forms.MessageBox]::Show($settingsForm,$prompt,'Tune GPU power','OKCancel','Information') -ne 'OK') {return}
                    }
                    Send-PPBackendRequest $backendDataRoot $requested -PanelId $PanelId
                    if ($requested -in @('Tune','CancelTune')) {$button.Tag=[pscustomobject]@{Action=$requested;AtUtc=[DateTime]::UtcNow};$button.Enabled=$false}
                }
            } catch {& $showError -Action 'Power tuning / backend operation' -Exception $_.Exception}
        }.GetNewClosure())
        $buttonMap[$action]=$button
        $actions.Controls.Add($button,$index,0)
    }
    $grid.Controls.Add($actions,0,2)
    $details = New-PPMenuDetails 'Diagnostics & tuning results'
    $details.Text.Font=New-Object Drawing.Font('Consolas',10)
    $details.Text.Text = 'Waiting for the mining controller.'
    $comparison=New-PPTuningComparison $details.Card
    $grid.Controls.Add($comparison.Grid,0,3)
    [pscustomobject]@{ Installed=$installed; Available=$available; Operation=$operation; Details=$details.Text; Buttons=$buttonMap; Comparison=$comparison }
}

function Update-PPBackendPage {
    param($Page, $Snapshot, [string]$UnavailableStatus)
    $comparison=Get-PPOption $Page 'Comparison'
    if (-not $Snapshot) {
        Update-PPTuningComparison $comparison $null
        foreach ($card in @($Page.Installed,$Page.Available,$Page.Operation)) { Set-PPMenuText $card.Value '—' }
        Set-PPMenuText $Page.Available.Hint 'Checks automatically'
        $Page.Available.Hint.ForeColor = $script:menuColors.Muted
        foreach($button in (Get-PPOption $Page 'Buttons' @{}).Values){$button.Enabled=$false}
        Set-PPMenuText $Page.Details $UnavailableStatus
        return
    }
    Set-PPMenuText $Page.Installed.Value $(if ($Snapshot.Installed) { $Snapshot.Installed.Version } else { '—' })
    Set-PPMenuText $Page.Available.Value $(if ($Snapshot.Available) { $Snapshot.Available.Version } else { '—' })
    $releaseHint = 'Checks automatically'
    $releaseTone = 'Muted'
    if ($Snapshot.Available) {
        if (-not $Snapshot.Installed -or [version]$Snapshot.Available.Version -gt [version]$Snapshot.Installed.Version) {
            $releaseHint = 'Ready to update'
            $releaseTone = 'Accent'
        } else { $releaseHint = 'Up to date' }
    }
    Set-PPMenuText $Page.Available.Hint $releaseHint
    $Page.Available.Hint.ForeColor = $script:menuColors[$releaseTone]
    $state = if ($Snapshot.Operation) {
        @{ Check='Checking'; Diagnostics='Diagnosing'; Install='Updating'; Rollback='Rolling back'; Retry='Retrying'; Benchmark='Benchmarking'; Tune='Tuning power'; CancelTune='Cancelling' }[$Snapshot.Operation]
    } else {
        switch ($Snapshot.State) {
            'DOCKER_UNAVAILABLE' { 'Offline' }
            'GPU_UNAVAILABLE' { 'GPU offline' }
            'NOT_CONFIGURED' { 'Setup needed' }
            default { [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToTitleCase($Snapshot.State.ToLowerInvariant()) }
        }
    }
    Set-PPMenuText $Page.Operation.Value $state
    $recovery=Get-PPRecoveryDetail $Snapshot
    if ($Page.Operation.PSObject.Properties['Hint']) {
        Set-PPMenuText $Page.Operation.Hint $(if ($recovery) {$recovery} else {'Mining pauses on this page'})
    }
    $lines = @()
    if ($Snapshot.Error) { $lines += @('Controller message',$Snapshot.Error,'') }
    if ($Snapshot.Operation -in @('Benchmark','Tune') -and $Snapshot.Telemetry) {
        $lines += @(('{0}/{1}: {2} - {3}   {4:N1} TH/s' -f (Get-PPOption $Snapshot.Telemetry 'BenchmarkIndex' 0),(Get-PPOption $Snapshot.Telemetry 'BenchmarkCount' 0),(Get-PPOption $Snapshot.Telemetry 'BenchmarkName' 'Benchmark'),(Get-PPOption $Snapshot.Telemetry 'BenchmarkPhase' ''),($Snapshot.Telemetry.Hashrate/1e12)), '')
    }
    $checks = Get-PPOption $Snapshot.Diagnostics 'Checks'
    foreach ($check in $checks) {
        $result = if ($check.Ready) { 'PASS' } else { 'REVIEW' }
        $lines += @("$result    $($check.Check)",$check.Detail,'')
    }
    $buttons=Get-PPOption $Page 'Buttons' @{}
    foreach($key in $buttons.Keys){$buttons[$key].Enabled=(-not $Snapshot.Operation -and $key -ne 'ApplyTune')}
    if ($buttons.ContainsKey('Tune')) {
        $tuning=$Snapshot.Operation -in @('Tune','Benchmark')
        Set-PPMenuText $buttons.Tune $(if($tuning){'Cancel tuning'}else{'Tune power (~9m)'})
        $buttons.Tune.Enabled=$tuning -or (-not $Snapshot.Operation -and [bool]$Snapshot.Installed)
        $pending=$buttons.Tune.Tag
        if ($pending) {
            $ack=($pending.Action -eq 'Tune' -and $tuning) -or ($pending.Action -eq 'CancelTune' -and -not $tuning)
            if ($ack -or ([DateTime]::UtcNow-$pending.AtUtc).TotalSeconds -gt 15) {$buttons.Tune.Tag=$null} else {$buttons.Tune.Enabled=$false}
        }
    }
    $tunePath=Join-Path $dataRoot 'Backend\power-tuning.json'
    $chartReport=$null
    if (Test-Path -LiteralPath $tunePath) {
        try {
            $report=Read-PPJson $tunePath
            $lines += 'GPU power tune - '+$report.Status
            if ($report.Recommendation) {
                $r=$report.Recommendation
                $lines += @('',('Balanced: {0:N0} W - {1:P1} of best hashrate' -f $r.BalancedWatts,$r.RetainedHashrate),
                    ('Most efficient: {0:N0} W | Fastest: {1:N0} W' -f $r.EfficientWatts,$r.FastestWatts),'Apply balanced saves the mining limit; normal desktop wattage stays unchanged.')
                if ($buttons.ContainsKey('ApplyTune')) {
                    $sameContext=$report.Context -eq (Get-PPPowerTuneContext $script:configuration $Snapshot.Installed $report.Gpus)
                    $buttons.ApplyTune.Enabled=(-not $Snapshot.Operation -and -not $buttons.Tune.Tag -and $report.Status -eq 'Completed' -and -not $report.RestorationPending -and $sameContext -and
                        (Get-PPConfiguredMiningWatts $script:configuration) -ne $r.BalancedWatts)
                }
            }
            if ($report.Error) {$lines += $report.Error}
            if ($report.RestorationPending) {$lines += 'Original wattage restoration is pending. Check the controller error before mining again.'}
            $chartReport=$report
            $lines += ''
        } catch {$lines += 'Power tuning results are temporarily unavailable.'}
    }
    Update-PPTuningComparison $comparison $chartReport
    $benchmarkPath = Join-Path $dataRoot 'Backend\benchmark.json'
    if (Test-Path -LiteralPath $benchmarkPath) {
        try {
            $results = @(Read-PPJson $benchmarkPath)
            if ($results.Count) { $lines += 'Last benchmark' }
            foreach ($result in $results) {
                $rate = if ($null -ne $result.AverageHashrate) { '{0:N1} TH/s' -f ($result.AverageHashrate / 1e12) } else { 'Hashrate unavailable' }
                $power = if ($null -ne $result.AveragePowerWatts) { '   •   {0:N0} W' -f $result.AveragePowerWatts } else { '' }
                $efficiency = if ($null -ne $result.HashesPerWatt) { '   •   {0:N2} TH/s/W' -f ($result.HashesPerWatt / 1e12) } else { '' }
                $lines += "$($result.Profile)    $rate$power$efficiency"
                $stability = if ($result.Stable) { 'Stable' } else { 'Insufficient stable samples' }
                $lines += '{0} seconds   •   {1} samples   •   {2} accepted shares   •   {3}' -f $result.Seconds,$result.Samples,$result.Accepted,$stability
                if ($null -ne $result.RejectedShareRate) { $lines += 'Rejected shares   {0:P1}' -f $result.RejectedShareRate }
                if ($result.RecentErrors) { $lines += $result.RecentErrors }
                $lines += ''
            }
        } catch { $lines += 'Benchmark results are temporarily unavailable.' }
    }
    if (-not $lines.Count) { $lines = @('Choose Diagnostics to check Docker, CUDA, and pool connectivity.','Tune power tests wattage against hashrate (~9 min). Normal wattage is restored. Balanced selects the lowest cap within 95% of the fastest stable result.') }
    Set-PPMenuText $Page.Details ($lines -join "`r`n")
}
