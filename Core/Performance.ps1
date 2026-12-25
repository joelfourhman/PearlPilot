# Keep only aggregates on disk. Never serialize live snapshots, settings or identifiers.
function New-PPDailyHistory {
    param([string]$DataRoot,[DateTime]$NowUtc=[DateTime]::UtcNow)
    $history=[pscustomobject]@{
        Path=(Join-Path $DataRoot 'Runtime\daily-performance.json'); Days=@{}; Previous=$null
        StartedUtc=$NowUtc; LastSession=''; Dirty=$false; NextSaveUtc=$NowUtc; Revision=0
        ReadOnly=$false; Warning=''
    }
    if (Test-Path -LiteralPath $history.Path) {
        try {
            $record=Read-PPJson $history.Path
            if ($record.Version -ne 1) {throw 'Unsupported history format.'}
            foreach ($day in $record.Days) {
                [void][DateTime]::ParseExact($day.Date,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
                foreach ($key in @('Seconds','Terahashes','WattSeconds','PowerSeconds','Accepted')) {
                    if ($null -eq $day.$key -or [double]$day.$key -lt 0 -or [double]::IsNaN($day.$key) -or [double]::IsInfinity($day.$key)) {
                        throw 'Invalid daily total.'
                    }
                }
                $history.Days[$day.Date]=$day
            }
        } catch {
            $history.ReadOnly=$true
            $history.Days=@{}
            $history.Warning='Daily history could not be read. New readings are available for this session only.'
        }
    }
    $history
}

function Save-PPDailyHistory {
    param($History,[DateTime]$NowUtc=[DateTime]::UtcNow,[switch]$Force)
    if (-not $History.Dirty -or $History.ReadOnly -or (-not $Force -and $NowUtc -lt $History.NextSaveUtc)) {return}
    $History.NextSaveUtc=$NowUtc.AddSeconds(60)
    try {
        $days=@($History.Days.Values | Sort-Object Date -Descending | Select-Object Date,Seconds,Terahashes,WattSeconds,PowerSeconds,Accepted -First 90)
        Write-PPJson $History.Path ([pscustomobject]@{Version=1;Days=$days})
        $History.Dirty=$false
        $History.Warning=''
    } catch {
        $History.Warning='Daily history could not be saved. PearlPilot will retry in one minute.'
    }
}

function Get-PPDailyBucket {
    param($History,[DateTime]$AtUtc)
    $key=$AtUtc.ToLocalTime().ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    if (-not $History.Days.ContainsKey($key)) {
        $History.Days[$key]=[pscustomobject]@{Date=$key;Seconds=0.0;Terahashes=0.0;WattSeconds=0.0;PowerSeconds=0.0;Accepted=0L}
        foreach ($old in @($History.Days.Keys | Sort-Object -Descending | Select-Object -Skip 90)) {$History.Days.Remove($old)}
    }
    $History.Days[$key]
}

function Update-PPDailyHistory {
    param($History,$Snapshot,$Gpu,[DateTime]$NowUtc=[DateTime]::UtcNow)
    Save-PPDailyHistory $History $NowUtc
    $stamp=Get-PPOption $Snapshot 'UpdatedUtc'
    $session=Get-PPOption $Snapshot 'SessionStartedUtc'
    $telemetry=Get-PPOption $Snapshot 'Telemetry'
    $hash=Get-PPOption $telemetry 'Hashrate'
    $lastHash=Get-PPOption $telemetry 'LastHashUtc'
    if ((Get-PPOption $Snapshot 'State') -ne 'MINING' -or -not $session -or
        -not (Test-PPFreshTimestamp $stamp -NowUtc $NowUtc) -or
        -not (Test-PPFreshTimestamp $lastHash 45 $NowUtc) -or
        $null -eq $hash -or $hash -le 0 -or [double]::IsNaN($hash) -or [double]::IsInfinity($hash)) {
        $History.Previous=$null
        return
    }
    $previous=$History.Previous
    if ($previous -and $previous.Stamp -eq $stamp) {return}
    $at=[DateTime]::Parse($stamp).ToUniversalTime()
    $watts=Get-PPGpuPower $Gpu $NowUtc -RequirePositive
    $accepted=Get-PPOption $telemetry 'Accepted'
    $current=[pscustomobject]@{Stamp=$stamp;At=$at;Rate=([double]$hash/1e12);Watts=$watts;Accepted=$accepted}
    $delta=0L
    if ($session -ne $History.LastSession) {
        $previous=$null
        $History.LastSession=$session
        # A run started under this tray can already have shares by its first poll.
        if ($accepted -gt 0 -and [DateTime]::Parse($session).ToUniversalTime() -ge $History.StartedUtc) {$delta=[long]$accepted}
    }
    $History.Previous=$current
    if ($previous -and $at -gt $previous.At -and ($at-$previous.At).TotalSeconds -le 15) {
        if ($null -ne $accepted -and $null -ne $previous.Accepted -and $accepted -ge $previous.Accepted) {
            $delta=[long]$accepted-[long]$previous.Accepted
        }
        # Split at local midnight, using UTC for durations even across clock changes.
        $start=$previous.At
        while ($start -lt $at) {
            $end=$start.ToLocalTime().Date.AddDays(1).ToUniversalTime()
            if ($end -gt $at -or $end -le $start) {$end=$at}
            $day=Get-PPDailyBucket $History $start
            $seconds=($end-$start).TotalSeconds
            $day.Seconds+=$seconds
            $day.Terahashes+=($previous.Rate+$current.Rate)*0.5*$seconds
            if ($null -ne $previous.Watts -and $null -ne $watts) {
                $day.WattSeconds+=($previous.Watts+$watts)*0.5*$seconds
                $day.PowerSeconds+=$seconds
            }
            $start=$end
        }
        $History.Dirty=$true
    }
    if ($delta -gt 0) {
        $day=Get-PPDailyBucket $History $at
        $day.Accepted+=$delta
        $History.Dirty=$true
    }
    $History.Revision++
}
