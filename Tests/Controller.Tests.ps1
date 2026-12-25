# The real controller, Docker launch sequence and recovery logic run against
# in-memory commands. No test looks up Docker, writes power limits or mines.
$controller=Import-Module (Join-Path $root 'Core\Backend.psm1') -Force -PassThru
$controllerRoot=Join-Path $testRoot ('.test-output\controller-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory((Join-Path $controllerRoot 'Backend'))
try {
    Test-Case 'Docker command errors distinguish offline transport from permanent daemon responses' {
        $cases=@(
            @('error during connect: Get URL: open //./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified.', $true),
            @('failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine', $true),
            @('Cannot connect to the Docker daemon at unix:///var/run/docker.sock', $true),
            @('Error response from daemon: No such image: missing', $false),
            @('Error response from daemon: Conflict. The container name is already in use.', $false),
            @('Error response from daemon: could not select device driver with capabilities: [[gpu]]', $false),
            @('error during connect: open //./pipe/dockerDesktopLinuxEngine: Access is denied.', $false)
        )
        foreach ($case in $cases) {
            $errorText=& $controller {
                param($Detail)
                function Get-Command {[pscustomobject]@{Source='fake-docker'}}
                function Invoke-PPCommand {[pscustomobject]@{ExitCode=1;Error=$Detail;Output=''}}
                try {Invoke-PPDocker @('info')} catch {$_.Exception.Message}
            } $case[0]
            Assert-True (($errorText -match '^DOCKER_UNAVAILABLE:') -eq $case[1]) $errorText
            Assert-True ((Test-PPDockerUnavailable $errorText) -eq $case[1]) $errorText
        }
    }
    Test-Case 'An engine outage preserves the prior crash budget and permanent failures stop at six' {
        $state=New-PPControllerState
        $failure='Docker failed: Error response from daemon: No such image: missing'
        1..5 | ForEach-Object {Set-PPRecovery $state $failure}
        1..8 | ForEach-Object {Set-PPRecovery $state 'DOCKER_UNAVAILABLE: engine starting'}
        Assert-True ($state.State -eq 'DOCKER_UNAVAILABLE' -and $state.MiningFailures -eq 5)
        Reset-PPDockerRecovery $state
        Assert-True ($state.Failures -eq 5 -and -not $state.LastError)
        Set-PPRecovery $state $failure
        Assert-True ($state.State -eq 'ERROR' -and $state.MiningFailures -eq 6)
        $intent=[pscustomobject]@{ShouldMine=$true;Configuration=[pscustomobject]@{Configured=$true}}
        [void](Invoke-PPControllerTick $state $intent $controllerRoot $state.NextAttemptUtc.AddSeconds(1))
        Assert-True ($state.State -eq 'ERROR' -and -not $state.Reconciled)
    }
    Test-Case 'A new pause overrides backoff once and successful idle cleanup clears the engine outage' {
        $r=& $controller {
            param($Path)
            $attempts=New-Object Collections.Generic.List[string]
            function Stop-PPControllerMiner {
                $attempts.Add('stop')
                if ($attempts.Count -eq 1) {throw 'DOCKER_UNAVAILABLE: offline'}
            }
            $state=New-PPControllerState
            $state.Desired=$true;$state.Backend='Docker';$state.Reconciled=$true
            $now=[DateTime]::UtcNow
            Set-PPRecovery $state 'DOCKER_UNAVAILABLE: offline' $now
            $intent=[pscustomobject]@{ShouldMine=$false;Status='Idle';Configuration=[pscustomobject]@{Configured=$true}}
            [void](Invoke-PPControllerTick $state $intent $Path $now)
            $immediate=$attempts.Count
            foreach ($seconds in @(2,4,6)) {[void](Invoke-PPControllerTick $state $intent $Path $now.AddSeconds($seconds))}
            $before=$attempts.Count
            [void](Invoke-PPControllerTick $state $intent $Path $state.NextAttemptUtc)
            [pscustomobject]@{Immediate=$immediate;Before=$before;Total=$attempts.Count;State=$state}
        } $controllerRoot
        Assert-True ($r.Immediate -eq 1 -and $r.Before -eq 1 -and $r.Total -eq 2)
        Assert-True ($r.State.State -eq 'PAUSED' -and -not $r.State.LastError -and $r.State.Failures -eq 0)
    }
    foreach ($phase in @('power','create','start','telemetry')) {
        Test-Case "Revocation during $phase stops the candidate without a lease, rollback or crash charge" {
            $r=& $controller {
                param($Path,$Revoke)
                $calls=New-Object Collections.Generic.List[string]
                function Read-PPInstallation {
                    param($DataRoot,$Slot='active')
                    [pscustomobject]@{Image=$Slot;Help='';MiningValidated=($Slot -eq 'previous')}
                }
                function Assert-PPInstallationImage {}
                function Set-PPActiveInstallation {$calls.Add('rollback')}
                function Test-PPOtherMinerRunning {$false}
                function Stop-PPLegacyMiner {}
                function Start-PPMiningPower {$calls.Add('power');'Active'}
                function Restore-PPMiningPower {$calls.Add('restore')}
                function Stop-PPDockerMiner {$calls.Add('stop')}
                function Get-PPOwnedContainer {}
                function Get-PPMiningArgv {'test-only'}
                function Invoke-PPDocker {
                    param($Arguments)
                    if ($Arguments[0] -eq 'exec') {$calls.Add('lease')} else {$calls.Add($Arguments[1])}
                }
                function Get-PPDockerTelemetry {
                    $calls.Add('telemetry')
                    [pscustomobject]@{ContainerRunning=$true;LastShareUtc=$null;Accepted=0}
                }
                $state=New-PPControllerState
                $state.Backend='Docker';$state.Reconciled=$true
                $intent=[pscustomobject]@{ShouldMine=$true;Configuration=[pscustomobject]@{Configured=$true}}
                [void](Invoke-PPControllerTick $state $intent $Path -CanStart {-not $calls.Contains($Revoke)})
                [pscustomobject]@{Calls=$calls;State=$state}
            } $controllerRoot $phase
            Assert-True ($r.Calls.Contains($phase) -and ($r.Calls -join ',') -match 'stop,restore$')
            Assert-False ($r.Calls.Contains('lease') -or $r.Calls.Contains('rollback'))
            Assert-True ($r.Calls.Contains('start') -eq ($phase -in @('start','telemetry')))
            Assert-True ($r.State.State -eq 'PAUSED' -and -not $r.State.StartedUtc -and $r.State.Failures -eq 0)
        }
    }
} finally {
    Remove-Module $controller -Force
    Import-Module (Join-Path $root 'Core\PearlPilot.psm1') -Force
}
