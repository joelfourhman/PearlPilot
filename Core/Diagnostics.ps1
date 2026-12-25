# Local diagnostics export. Only explicitly approved status fields may be written.
function Export-PPDiagnostics {
    param([Parameter(Mandatory=$true)][string]$DataRoot)

    function Format-DiagnosticFlag ($Value) {
        if ($Value -isnot [bool]) {return 'Unknown'}
        if ($Value) {return 'Yes'}
        'No'
    }
    function Format-DiagnosticVersion ($Record) {
        $value=Get-PPOption $Record 'Version'
        if ($value -is [string] -and $value -cmatch '\A[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}\z') {return $value}
        'Unknown'
    }

    $root=Initialize-PPDataRoot $DataRoot
    $now=[DateTime]::UtcNow
    $lines=@('PearlPilot diagnostics', ('Generated UTC  '+$now.ToString('u')), '')
    $statusPath=Join-Path $root 'Runtime\backend-status.json'
    $status=$null
    if (Test-Path -LiteralPath $statusPath -PathType Leaf) {
        try { $status=Read-PPJson $statusPath } catch { $status=$null }
    }
    if (-not $status) {
        $lines+='Controller snapshot unavailable. Start PearlPilot and try again.'
    } else {
        # Report fixed categories and typed measurements only. Error text, check
        # details, log lines and arbitrary configuration may contain private data.
        $fresh=Test-PPFreshTimestamp (Get-PPOption $status 'UpdatedUtc') -NowUtc $now
        $lines+=if ($fresh) {'Controller snapshot is current.'} else {'Controller snapshot is stale. Values below are the last known readings.'}
        $states=@('STOPPED','PAUSED','STOPPING','STARTING','MINING','RECOVERING','UPDATING',
            'NOT_CONFIGURED','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')
        $state=Get-PPOption $status 'State'
        if ($state -isnot [string] -or $state -cnotin $states) {$state='Unknown'}
        $installed=Get-PPOption $status 'Installed'
        $telemetry=Get-PPOption $status 'Telemetry'
        $lines+=@(
            "Controller state  $state"
            ('Mining requested  '+(Format-DiagnosticFlag (Get-PPOption $status 'Desired')))
            ('Container running  '+(Format-DiagnosticFlag (Get-PPOption $telemetry 'ContainerRunning')))
            ('Pool connected  '+(Format-DiagnosticFlag (Get-PPOption $telemetry 'PoolConnected')))
            ('GPU telemetry available  '+(Format-DiagnosticFlag (Get-PPOption $status 'TelemetryAvailable')))
            ('Cooling down  '+(Format-DiagnosticFlag (Get-PPOption $status 'Cooling')))
            ''
            ('Installed WildRig  '+(Format-DiagnosticVersion $installed))
            ('Available WildRig  '+(Format-DiagnosticVersion (Get-PPOption $status 'Available')))
            ('GPU validation passed  '+(Format-DiagnosticFlag (Get-PPOption $installed 'GpuValidated')))
            ('Mining validation passed  '+(Format-DiagnosticFlag (Get-PPOption $installed 'MiningValidated')))
            ''
            'Last prerequisite checks'
        )
        $checks=@(Get-PPOption (Get-PPOption $status 'Diagnostics') 'Checks')
        $reported=0
        foreach ($label in @('Host','NVIDIA host driver','Docker Engine','Docker / WSL2','Docker Desktop / WSL2',
            'Host disk','Docker disk','NVIDIA GPU','NVIDIA CUDA driver API','Container GPU / CUDA','Pool TCP')) {
            foreach ($check in $checks) {
                $name=Get-PPOption $check 'Check'
                if ($name -isnot [string] -or $name -cne $label) {continue}
                $result=Format-DiagnosticFlag (Get-PPOption $check 'Ready')
                $lines+="$label ready  $result"
                $reported++
                break
            }
        }
        if (-not $reported) {$lines+='No results. Run Diagnostics in Tools to refresh these checks.'}
    }
    $file='PearlPilot-diagnostics-'+$now.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.txt'
    $path=Join-Path (Join-Path $root 'Logs') $file
    [IO.File]::WriteAllLines($path,[string[]]$lines,[Text.Encoding]::UTF8)
    $path
}
