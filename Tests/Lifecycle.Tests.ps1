# Only local test roots and a test-owned event. No scheduled tasks or processes are changed.
Test-Case 'Tray shutdown reaches only the matching checkout, account and running instance' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\lifecycle-'+[guid]::NewGuid().ToString('N')))
    $checkout=Join-Path $dataRoot 'sample checkout'
    $marker=Join-Path $dataRoot 'Runtime\tray-owner.json'
    Assert-False (Request-PPTrayShutdown $checkout $dataRoot)
    $signal=New-PPTrayShutdownSignal $checkout $dataRoot
    try {
        $original=Read-PPJson $marker
        Assert-False (Request-PPTrayShutdown ($checkout+' other') $dataRoot)
        foreach ($field in @('UserSid','ScriptPath','StartedTicks')) {
            $changed=$original.PSObject.Copy()
            if ($field -eq 'StartedTicks') {$changed.$field--} else {$changed.$field+='-other'}
            Write-PPJson $marker $changed
            Assert-False (Request-PPTrayShutdown $checkout $dataRoot)
            Assert-False ($signal.WaitOne(0))
        }
        Write-PPJson $marker $original
        Assert-True (Request-PPTrayShutdown $checkout $dataRoot)
        Assert-True ($signal.WaitOne(0))
    } finally {$signal.Dispose()}
}

Test-Case 'Initial setup and explicit setup defer sign-in task registration until Save' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\setup-'+[guid]::NewGuid().ToString('N')))
    $settings=Get-PPConfiguration $dataRoot
    $plan=Get-PPStartupPlan $settings
    Assert-True ($plan.NeedsSetup -and -not $plan.RegisterStartup -and -not $plan.Errors.Count)
    Assert-False (Test-Path -LiteralPath (Join-Path $dataRoot 'config.json'))
    $settings.Wallet='prl1'+('q'*32)
    $settings.Configured=$true
    $plan=Get-PPStartupPlan $settings -Setup
    Assert-True ($plan.NeedsSetup -and -not $plan.RegisterStartup)
    $plan=Get-PPStartupPlan $settings
    Assert-True (-not $plan.NeedsSetup -and $plan.RegisterStartup)
    $settings.StartWithWindows=$false
    Assert-False (Get-PPStartupPlan $settings).RegisterStartup
}

Test-Case 'Sign-in task removal surfaces failure and targets only this account in the root task folder' {
    $remove=(Get-Command Disable-PPStartup).ScriptBlock.ToString()
    function Get-PPStartupTaskName {'PearlPilot-test-user'}
    function Unregister-ScheduledTask {
        param($TaskPath,$TaskName,[switch]$Confirm,$ErrorAction)
        if ($TaskPath -ne '\' -or $TaskName -ne 'PearlPilot-test-user' -or $Confirm -or $ErrorAction -ne 'Stop') {
            throw 'Unexpected task or options.'
        }
        throw 'Simulated scheduler failure.'
    }
    $message=''
    try {& ([scriptblock]::Create($remove))} catch {$message=$_.Exception.Message}
    Assert-True ($message -eq 'Simulated scheduler failure.') $message
}

Test-Case 'Unsafe saved settings request repair without clearing a manual stop or rewriting preferences' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\repair-'+[guid]::NewGuid().ToString('N')))
    $path=Join-Path $dataRoot 'config.json'
    $settings=Get-PPConfiguration $dataRoot
    $settings.Wallet='prl1'+('q'*32)
    $settings.Configured=$true
    $settings.UserStopped=$true
    $settings | Add-Member NoteProperty CustomSetting 'keep'
    foreach ($entry in @(
        @('TemperatureLimitC',105),@('TemperatureLimitC','bad'),@('TemperatureLimitC',84.5),
        @('LockDelayMinutes',-1),@('IdleMinutes','invalid'),@('AutomaticUpdates','false'),
        @('AutomaticMining','false'),@('MiningPowerLimitWatts',-1),@('PoolUrl','invalid')
    )) {
        $candidate=$settings.PSObject.Copy()
        $candidate.($entry[0])=$entry[1]
        Save-PPConfiguration $candidate $dataRoot
        $before=Get-Content -LiteralPath $path -Raw
        $loaded=Get-PPConfiguration $dataRoot
        $plan=Get-PPStartupPlan $loaded -MineNow
        Assert-True ($plan.NeedsSetup -and $plan.Errors.Count -gt 0 -and -not $plan.MineNow -and -not $plan.RegisterStartup) $entry[0]
        Assert-True ($loaded.UserStopped -and $loaded.CustomSetting -eq 'keep' -and -not $loaded.AutomaticUpdates)
        Assert-True ((Get-Content -LiteralPath $path -Raw) -ceq $before)
    }
}
