$workerRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\recovery-'+[guid]::NewGuid().ToString('N')))
$runtime=Join-Path $workerRoot 'Runtime'
[void](New-Item -ItemType Directory -Path (Join-Path $workerRoot 'Backend'))
try {
    Test-Case 'Normal elevated startup preserves recovery and uses the stop preference saved in setup' {
        . (Join-Path $root 'Core\TrayActions.ps1')
        $RestartParentId=42
        $configuration=[pscustomobject]@{UserStopped=$true}
        $requests=New-Object Collections.Generic.List[string]
        function Save-PPConfiguration {param($Config) $requests.Add('save')}
        function Send-PPBackendRequest {param($DataRoot,$Action) $requests.Add($Action)}
        $dataRoot=$workerRoot
        try {
            $script:manualMining=$false
            Complete-PPTrayStartup
            Assert-True ($script:userStopped -and $requests.Count -eq 0)
            $configuration.UserStopped=$false
            Complete-PPTrayStartup
            Assert-True (-not $script:userStopped -and $requests.Count -eq 0)
            $script:manualMining=$true
            Complete-PPTrayStartup
            Assert-True (($requests -join ',') -eq 'save,Retry')
        } finally {Remove-Variable manualMining,userStopped -Scope Script -ErrorAction SilentlyContinue}
    }
    Test-Case 'A confirmed idle stop allows settings repair without clearing six failures or masking a failed stop' {
        $state=New-PPControllerState
        $state.Reconciled=$true; $state.Backend='Docker'; $state.Desired=$true
        $intent=[pscustomobject]@{ShouldMine=$false;Status='Settings open';Configuration=[pscustomobject]@{Backend='Docker';Configured=$true}}
        $now=[DateTime]::UtcNow
        1..6 | ForEach-Object {Set-PPRecovery $state 'Mining cap out of range' $now}
        [void](Invoke-PPControllerTick $state $intent $workerRoot $now)
        [void](Invoke-PPControllerTick $state $intent $workerRoot $now.AddSeconds(2))
        $intent.Status='Saving settings'
        [void](Invoke-PPControllerTick $state $intent $workerRoot $now.AddSeconds(4))
        Assert-True ($state.State -eq 'PAUSED' -and $state.MiningFailures -eq 6 -and -not $state.Desired)
        $state.StopPending=$true
        [void](Invoke-PPControllerTick $state $intent $workerRoot $now.AddSeconds(6))
        Assert-True ($state.State -eq 'ERROR' -and $state.StopPending)
    }
    Test-Case 'Recovery details show a live countdown and separate manual retry from a Docker wait' {
        $at=[DateTime]::UtcNow
        $snapshot=[pscustomobject]@{State='DOCKER_UNAVAILABLE';Error='DOCKER_UNAVAILABLE: starting';Failures=6;NextAttemptUtc=$at.AddSeconds(65).ToString('o')}
        Assert-True ((Get-PPRecoveryDetail $snapshot $at) -eq 'Docker offline · retry in 65s')
        Assert-True ((Get-PPRecoveryDetail $snapshot $at.AddSeconds(64)) -eq 'Docker offline · retry in 1s')
        $snapshot.State='ERROR'; $snapshot.Error='Error response from daemon: No such image'
        Assert-True ((Get-PPRecoveryDetail $snapshot $at) -eq 'Image missing · retry manually')
    }
    Test-Case 'Startup handles a fresh Retry and exit before a long backoff expires' {
        $clock=[DateTime]::UtcNow
        $s=New-PPControllerState
        $s.Failures=6; $s.LastError='DOCKER_UNAVAILABLE: starting'; $s.NextAttemptUtc=$clock.AddSeconds(163)
        $intent=[pscustomobject]@{ShouldMine=$false; Status='Idle'; UpdatedUtc=$clock.ToString('o')}
        $other=Join-Path $runtime 'request-1.json'
        $retry=Join-Path $runtime 'request-2.json'
        Write-PPJson $other ([pscustomobject]@{Action='Install'; RequestedUtc=$clock.ToString('o')})
        Write-PPJson $retry ([pscustomobject]@{Action='Retry'; RequestedUtc=$clock.AddMinutes(-3).ToString('o')})
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock) -eq 'Wait')
        Write-PPJson $retry ([pscustomobject]@{Action='Retry'; RequestedUtc=$clock.ToString('o')})
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock.AddSeconds(1)) -eq 'Retry')
        Assert-True ((Test-Path -LiteralPath $other) -and -not (Test-Path -LiteralPath $retry))
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock.AddSeconds(2)) -eq 'Wait')
        $intent.Status='PearlPilot exited'
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock.AddSeconds(3)) -eq 'Exit')
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock.AddSeconds(164)) -eq 'Recover')
        $s.LastError='Permanent failure'
        Assert-True ((Get-PPStartupDirective $s $intent $runtime $clock.AddSeconds(164)) -eq 'Wait')
    }
    Test-Case 'Shared installer rejects policy failures before switching slots and retains validation for the same image' {
        $module=Import-Module (Join-Path $root 'Core\Backend.psm1') -Force -PassThru
        & $module {
            param($Path)
            $allowed=$false
            function Assert-PPInstallationImage {if (-not $allowed) {throw 'Rejected candidate'}}
            function Test-PPDockerPrerequisites {param($DataRoot,$Image,[switch]$SkipPoolCheck) [pscustomobject]@{Ready=$true}}
            $active=[pscustomobject]@{Image='first';MiningValidated=$true;GpuValidated=$true}
            $candidate=[pscustomobject]@{Image='second';MiningValidated=$false;GpuValidated=$false}
            Set-PPActiveInstallation $Path $active
            try {[void](Complete-PPInstallation $Path $candidate); throw 'Allowed bad image'} catch {if ($_.Exception.Message -ne 'Rejected candidate') {throw}}
            if ((Read-PPInstallation $Path).Image -ne 'first' -or (Read-PPInstallation $Path 'previous')) {throw 'Rejection changed installation slots.'}
            $allowed=$true
            [void](Complete-PPInstallation $Path $candidate)
            if (-not (Read-PPInstallation $Path candidate).GpuValidated) {throw 'Missing candidate validation.'}
            $candidate.MiningValidated=$true
            Set-PPActiveInstallation $Path $candidate
            $candidate.MiningValidated=$false
            Set-PPActiveInstallation $Path $candidate
            if (-not (Read-PPInstallation $Path).MiningValidated -or (Read-PPInstallation $Path previous).Image -ne 'first') {throw 'Lost validation or backup.'}
        } $workerRoot
    }
} finally {
    $base=[IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar
    if ([IO.Path]::GetFullPath($workerRoot).StartsWith($base)) {Remove-Item -LiteralPath $workerRoot -Recurse -Force}
}
