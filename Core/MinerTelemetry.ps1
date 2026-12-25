function ConvertFrom-PPMinerLog {
    param([string]$Text)
    $result = [ordered]@{ Hashrate=$null; AverageHashrate=$null; Accepted=$null; Rejected=$null; Stale=$null; PoolConnected=$null;
        LastShareUtc=$null; LastHashUtc=$null; MinerUptimeSeconds=$null; RecentErrors=@(); Warnings=@() }
    foreach ($line in @($Text -split "`r?`n")) {
        $at = $null
        if ($line -match '^(\d{4}-\d\d-\d\dT\S+)\s') { try { $at=[DateTime]::Parse($Matches[1]).ToUniversalTime() } catch { } }
        if ($line -match '(?i)(?:total speed|total hashrate|speed)\s*[:=]\s*([\d.]+)\s*([kMGT]?)H/s') {
            $factor = switch -CaseSensitive ($Matches[2]) { 'k' {1e3} 'M' {1e6} 'G' {1e9} 'T' {1e12} default {1} }
            $result.Hashrate=[double]::Parse($Matches[1],[Globalization.CultureInfo]::InvariantCulture)*$factor
            $result.LastHashUtc=$at
        }
        if ($line -match '(?i)accepted\s*\((\d+)/(\d+)\)') { $result.Accepted=[long]$Matches[1]; $result.Rejected=[long]$Matches[2]; $result.LastShareUtc=$at; $result.PoolConnected=$true }
        if ($line -match '(?i)Share accepted\s*\((\d+)\)') { $result.Accepted=[long]$Matches[1]; $result.LastShareUtc=$at; $result.PoolConnected=$true }
        if ($line -match '\b(10s|60s):\s+([\d.]+)\s*([kMGT]?)H/s') {
            $window=$Matches[1]; $value=[double]::Parse($Matches[2],[Globalization.CultureInfo]::InvariantCulture)
            $factor=switch -CaseSensitive ($Matches[3]) { 'k' {1e3} 'M' {1e6} 'G' {1e9} 'T' {1e12} default {1} }
            if ($window -eq '10s') { $result.Hashrate=$value*$factor; $result.LastHashUtc=$at }
            else { $result.AverageHashrate=$value*$factor }
        }
        if ($line -match '(?i)(connection lost|connection failed|failed to connect|disconnected|connection error)') { $result.PoolConnected=$false }
        if ($line -match '(?i)(clGetPlatformIDs|Failed to find OpenCL platform)') {$result.Warnings=@($result.Warnings + $line | Select-Object -Last 4)}
        elseif ($line -match '(?i)(error|failed|invalid|no devices|no platforms)') { $result.RecentErrors=@($result.RecentErrors + $line | Select-Object -Last 8) }
    }
    [pscustomobject]$result
}

function Get-PPDockerTelemetry {
    param($Identity, $Installation)
    $container = Get-PPOwnedContainer $Identity
    if (-not $container) { return $null }
    $logs = Invoke-PPDocker @('logs','--timestamps','--since',$container.State.StartedAt,'--tail','2000',$Identity.Name)
    if (Get-PPOption $Identity 'DataRoot') {
        $log=Join-Path $Identity.DataRoot 'Logs\WildRig-Docker.log'
        if ((Test-Path -LiteralPath (Split-Path -Parent $log)) -and (-not (Test-Path -LiteralPath $log) -or (Get-Item -LiteralPath $log).LastWriteTimeUtc -lt [DateTime]::UtcNow.AddSeconds(-10))) {
            $logs.Output + "`n" + $logs.Error | Set-Content -LiteralPath $log -Encoding UTF8
        }
    }
    $metrics = ConvertFrom-PPMinerLog ($logs.Output + "`n" + $logs.Error)
    if ($container.State.Running) {
        try {
            $bindings = $container.NetworkSettings.Ports.'3333/tcp'
            if (@($bindings).Count -ne 1 -or $bindings[0].HostIp -ne '127.0.0.1') { throw 'API must be bound exclusively to IPv4 loopback.' }
            $api = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/" -f [int]$bindings[0].HostPort) -TimeoutSec 3
            $native = ConvertFrom-PPWildRigApi $api
            foreach ($property in @('Hashrate','AverageHashrate','Accepted','Rejected','Stale','PoolConnected','MinerUptimeSeconds')) { $metrics.$property=$native.$property }
            if ($metrics.Hashrate -gt 0) { $metrics.LastHashUtc=[DateTime]::UtcNow }
        } catch { $metrics.RecentErrors=@($metrics.RecentErrors + ('API unavailable: ' + $_.Exception.Message) | Select-Object -Last 8) }
    }
    $metrics | Add-Member NoteProperty ContainerRunning ([bool]$container.State.Running)
    $metrics | Add-Member NoteProperty ContainerUptimeSeconds $(if ($container.State.Running) { ([DateTime]::UtcNow - [DateTime]::Parse($container.State.StartedAt).ToUniversalTime()).TotalSeconds } else { $null })
    $metrics | Add-Member NoteProperty Version $Installation.Version
    foreach ($timestamp in @('LastHashUtc','LastShareUtc')) { if ($metrics.$timestamp -is [DateTime]) {$metrics.$timestamp=$metrics.$timestamp.ToUniversalTime().ToString('o')} }
    $metrics
}

function ConvertFrom-PPWildRigApi {
    param($Api)
    if ($Api.algo -ne 'pearlhash' -or $Api.hashrate.total -isnot [array]) {
        throw 'Unexpected WildRig PearlHash API format.'
    }
    $hashrate=$null; $average=$null; $accepted=$null; $rejected=$null
    if ($Api.hashrate.total.Count -ge 2) {
        if ($null -ne $Api.hashrate.total[0]) { $hashrate=[double]$Api.hashrate.total[0] }
        if ($Api.uptime -ge 60 -and $null -ne $Api.hashrate.total[1]) { $average=[double]$Api.hashrate.total[1] }
    }
    if ($null -ne $Api.results.shares_good) { $accepted=[long]$Api.results.shares_good }
    if ($null -ne $Api.results.shares_rejected) { $rejected=[long]($Api.results.shares_rejected | Measure-Object -Sum).Sum }
    [pscustomobject]@{ Hashrate=$hashrate; AverageHashrate=$average; Accepted=$accepted; Rejected=$rejected;
        Stale=$null; MinerUptimeSeconds=$Api.uptime; PoolConnected=($Api.connection.uptime -gt 0) }
}
