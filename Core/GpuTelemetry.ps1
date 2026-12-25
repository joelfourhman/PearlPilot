function Find-PPNvidiaSmi {
    $candidates = @()
    if ($env:ProgramFiles) {
        $candidates += Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'
    }
    $command = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $command) { $command=Get-Command nvidia-smi -ErrorAction SilentlyContinue }
    if ($command) { $candidates += $command.Source }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $null
}

function Get-PPGpuTemperature {
    param([string]$GpuList = '0', [Threading.CancellationToken]$CancellationToken=[Threading.CancellationToken]::None)

    $updated = [DateTime]::UtcNow.ToString('o')
    $path = Find-PPNvidiaSmi
    if (-not $path) { return [pscustomobject]@{ Available=$false; TemperatureC=$null; UpdatedUtc=$updated; GpuList=$GpuList } }
    try {
        $result = Invoke-PPCommand $path @('--query-gpu=index,name,driver_version,temperature.gpu,utilization.gpu,power.draw','--format=csv,noheader,nounits') 5 -CancellationToken $CancellationToken
        if ($result.ExitCode -ne 0) { throw 'nvidia-smi failed.' }
        $selected = @($GpuList -split ',' | ForEach-Object { $_.Trim() })
        $temperatures = @()
        $gpus = @()
        foreach ($line in @($result.Output -split "`r?`n")) {
            $parts = @($line -split ',' | ForEach-Object { $_.Trim() })
            if ($parts.Count -eq 6 -and $selected -contains $parts[0]) {
                $value = 0.0
                if ([double]::TryParse($parts[3],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$value) -and
                    -not [double]::IsNaN($value) -and -not [double]::IsInfinity($value) -and $value -ge 0 -and $value -le 150) { $temperatures += $value }
                $util=$null; $power=$null; $parsed=0.0
                if ([double]::TryParse($parts[4],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed)) { $util=$parsed }
                if ([double]::TryParse($parts[5],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed)) { $power=$parsed }
                $gpus += [pscustomobject]@{ Index=$parts[0]; Name=$parts[1]; Driver=$parts[2]; TemperatureC=$value; Utilization=$util; PowerWatts=$power }
            }
        }
        if ($temperatures.Count -ne $selected.Count) { throw 'Temperature unavailable for one or more configured GPUs.' }
        [pscustomobject]@{ Available=$true; TemperatureC=($temperatures | Measure-Object -Maximum).Maximum; Gpus=$gpus; UpdatedUtc=$updated; GpuList=$GpuList }
    } catch {
        [pscustomobject]@{ Available=$false; TemperatureC=$null; UpdatedUtc=$updated; GpuList=$GpuList }
    }
}

function New-PPGpuPoller {
    [pscustomobject]@{ Pipeline=$null; Pending=$null; GpuList=''; Snapshot=$null;
        ModulePath=(Join-Path $PSScriptRoot 'PearlPilot.psm1'); Cancellation=$null; LastStartedUtc=[DateTime]::MinValue }
}

function Update-PPGpuPoller {
    param($Poller, [string]$GpuList, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ($Poller.Pending -and $Poller.Pending.IsCompleted) {
        try {
            $results = @($Poller.Pipeline.EndInvoke($Poller.Pending))
            if ($results.Count -and $Poller.GpuList -eq $GpuList) { $Poller.Snapshot = $results[-1] }
        } catch {
            $Poller.Snapshot = $null
        } finally {
            $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null
            $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null
        }
    }
    if ($Poller.GpuList -ne $GpuList) { $Poller.Snapshot=$null }
    if (-not $Poller.Pending -and ($Poller.GpuList -ne $GpuList -or ($NowUtc - $Poller.LastStartedUtc).TotalSeconds -ge 10)) {
        $Poller.GpuList = $GpuList
        $Poller.LastStartedUtc = $NowUtc
        $Poller.Pipeline = [PowerShell]::Create()
        $Poller.Cancellation = New-Object Threading.CancellationTokenSource
        [void]$Poller.Pipeline.AddScript({
            param($ModulePath,$SelectedGpus,$CancellationToken)
            $ErrorActionPreference = 'Stop'
            Import-Module $ModulePath -Force
            Get-PPGpuTemperature -GpuList $SelectedGpus -CancellationToken $CancellationToken
        }.ToString()).AddArgument($Poller.ModulePath).AddArgument($GpuList).AddArgument($Poller.Cancellation.Token)
        try { $Poller.Pending = $Poller.Pipeline.BeginInvoke() }
        catch { $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Snapshot=$null; $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null }
    }
}

function Stop-PPGpuPoller {
    param($Poller)
    if ($Poller -and $Poller.Pipeline) {
        try {
            # Let the command runner kill its child process before stopping the runspace.
            $Poller.Cancellation.Cancel()
            if ($Poller.Pending) { [void]$Poller.Pending.AsyncWaitHandle.WaitOne(1000) }
            $Poller.Pipeline.Stop()
        } finally {
            $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null
            $Poller.Cancellation.Dispose(); $Poller.Cancellation=$null
        }
    }
}

function Get-PPTelemetryFreshness {
    param($Snapshot, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $stamp = Get-PPOption $Snapshot 'UpdatedUtc'
    $at = [DateTime]::MinValue
    if (-not [DateTime]::TryParse($stamp,[Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind,[ref]$at) -or ($at.ToUniversalTime() - $NowUtc).TotalSeconds -gt 5) {
        return [pscustomobject]@{ Fresh=$false; AgeSeconds=$null; Text='No reading' }
    }
    $age = [Math]::Max(0,[Math]::Floor(($NowUtc - $at.ToUniversalTime()).TotalSeconds))
    $fresh = Test-PPFreshTimestamp $stamp -NowUtc $NowUtc
    $text = if ($fresh) { 'Updated {0}s ago' -f $age } else { 'Stale ({0}s old)' -f $age }
    [pscustomobject]@{ Fresh=$fresh; AgeSeconds=$age; Text=$text }
}

function Get-PPGpuPower {
    param($Gpu, [DateTime]$NowUtc=[DateTime]::UtcNow, [switch]$RequirePositive)
    if (-not (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh -or -not (Get-PPOption $Gpu 'Available' $false)) { return }
    $devices = @(Get-PPOption $Gpu 'Gpus' @())
    if (-not $devices.Count) { return }
    $watts = 0.0
    foreach ($device in $devices) {
        $power = Get-PPOption $device 'PowerWatts'
        if ($null -eq $power -or $power -lt 0 -or ($RequirePositive -and $power -eq 0) -or [double]::IsNaN($power) -or [double]::IsInfinity($power)) { return }
        $watts += $power
    }
    $watts
}

function Get-PPPowerEfficiency {
    param($Snapshot, $Gpu, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if (-not (Get-PPTelemetryFreshness $Snapshot $NowUtc).Fresh) { return }
    $watts = Get-PPGpuPower $Gpu $NowUtc -RequirePositive
    if ($null -eq $watts -or $watts -le 0) { return }
    $rate = Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate'
    if ((Get-PPOption $Snapshot 'State') -ne 'MINING' -or $null -eq $rate -or $rate -le 0 -or
        [double]::IsNaN($rate) -or [double]::IsInfinity($rate)) { return }
    [pscustomobject]@{ PowerWatts=$watts; HashesPerWatt=($rate / $watts) }
}
