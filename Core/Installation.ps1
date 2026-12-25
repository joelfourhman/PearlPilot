function Get-PPReleaseAsset {
    param($Release)
    if ($Release.draft -or $Release.prerelease -or $Release.tag_name -notmatch '^v?\d+\.\d+\.\d+$') { throw 'Only stable official releases are supported.' }
    $version = $Release.tag_name -replace '^v',''
    $assets = @($Release.assets | Where-Object { $_.name -ceq "wildrig-multi-linux-$version.tar.gz" })
    if ($assets.Count -ne 1) { throw 'Official Linux x86_64 tar.gz asset is missing or ambiguous.' }
    $asset = $assets[0]
    $expected = 'https://github.com/andru-kun/wildrig-multi/releases/download/' + $Release.tag_name + '/' + $asset.name
    if ($asset.browser_download_url -cne $expected) { throw 'Refusing a non-official artifact URL.' }
    $digest = [string](Get-PPOption $asset 'digest' '')
    if ($digest -and $digest -notmatch '^sha256:[a-fA-F0-9]{64}$') {
        throw 'The official WildRig download has an invalid digest.'
    }
    $hash = if ($digest) { $digest.Substring(7).ToLowerInvariant() } else { '' }
    [pscustomobject]@{ Version=$version; Tag=$Release.tag_name; Name=$asset.name; Url=$expected; Sha256=$hash; Size=[long]$asset.size }
}

function Get-PPWildRigRelease {
    param([string]$CacheRoot, [string]$Version='latest', [switch]$Refresh, [int]$TimeoutSeconds=30)
    if ($Version -ne 'latest' -and $Version -notmatch '^\d+\.\d+\.\d+$') { throw 'Version must be latest or an explicit stable version such as 0.51.8.' }
    [void](New-Item -ItemType Directory -Path $CacheRoot -Force)
    $path = Join-Path $CacheRoot "release-$Version.json"
    if (-not $Refresh -and (Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).LastWriteTimeUtc -gt [DateTime]::UtcNow.AddHours(-6)) {
        return Get-PPReleaseAsset (Read-PPJson $path)
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $suffix = if ($Version -eq 'latest') { 'latest' } else { "tags/$Version" }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/andru-kun/wildrig-multi/releases/$suffix" -Headers @{ 'User-Agent'='PearlPilot'; Accept='application/vnd.github+json' } -TimeoutSec $TimeoutSeconds
    $asset = Get-PPReleaseAsset $release
    Write-PPJson $path $release
    $asset
}

function Test-PPUpdateAvailable {
    param($Snapshot, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if (-not (Test-PPFreshTimestamp (Get-PPOption $Snapshot 'UpdatedUtc') -NowUtc $NowUtc)) { return $false }
    $available=Get-PPOption $Snapshot 'Available'
    $installed=Get-PPOption $Snapshot 'Installed'
    $newVersion=$null; $oldVersion=$null
    if (-not [version]::TryParse([string](Get-PPOption $available 'Version'),[ref]$newVersion)) { return $false }
    if (-not $installed) { return $true }
    [version]::TryParse([string](Get-PPOption $installed 'Version'),[ref]$oldVersion) -and $newVersion -gt $oldVersion
}

function New-PPReleasePoller {
    param([string]$CacheRoot)
    [pscustomobject]@{ CacheRoot=$CacheRoot; ModulePath=(Join-Path $PSScriptRoot 'Backend.psm1');
        Pipeline=$null; Pending=$null; Available=$null; NextCheckUtc=[DateTime]::MinValue }
}

function Update-PPReleasePoller {
    param($Poller, [DateTime]$NowUtc=[DateTime]::UtcNow)
    if ($Poller.Pending -and $Poller.Pending.IsCompleted) {
        try {
            $result=@($Poller.Pipeline.EndInvoke($Poller.Pending))
            if ($Poller.Pipeline.HadErrors -or -not $result.Count) { throw 'Release check failed.' }
            $Poller.Available=$result[-1]
            $Poller.NextCheckUtc=$NowUtc.AddHours(6)
        } catch { $Poller.NextCheckUtc=$NowUtc.AddMinutes(15) }
        finally { $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null }
    }
    if (-not $Poller.Pending -and $NowUtc -ge $Poller.NextCheckUtc) {
        $Poller.Pipeline=[PowerShell]::Create()
        [void]$Poller.Pipeline.AddScript({
            param($ModulePath,$CacheRoot)
            $ErrorActionPreference='Stop'
            Import-Module $ModulePath -Force
            Get-PPWildRigRelease $CacheRoot -TimeoutSeconds 10
        }.ToString()).AddArgument($Poller.ModulePath).AddArgument($Poller.CacheRoot)
        $Poller.NextCheckUtc=$NowUtc.AddMinutes(15)
        try { $Poller.Pending=$Poller.Pipeline.BeginInvoke() }
        catch { $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null }
    }
}

function Stop-PPReleasePoller {
    param($Poller)
    if ($Poller -and $Poller.Pipeline) {
        try { $Poller.Pipeline.Stop() }
        finally { $Poller.Pipeline.Dispose(); $Poller.Pipeline=$null; $Poller.Pending=$null }
    }
}

function Test-PPAutomaticUpdateDue {
    param($Intent, $State, $Release, [string]$LastAttempt)
    ($null -ne $Release) -and ($Release.Version -ne $LastAttempt) -and
        (Get-PPOption $Intent.Configuration 'AutomaticUpdates' $false) -and
        (-not $Intent.ShouldMine) -and ($Intent.Status -in @('Idle','Disabled','Stopped manually')) -and
        $State.Reconciled -and ($State.State -in @('PAUSED','STOPPED')) -and
        (Test-PPFreshTimestamp $Intent.UpdatedUtc)
}

function Test-PPArtifact {
    param([string]$Path, $Asset)
    if ((Get-Item -LiteralPath $Path).Length -ne $Asset.Size) { throw 'WildRig archive size mismatch; download is incomplete.' }
    if ($Asset.Sha256 -and (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Asset.Sha256) { throw 'WildRig download checksum mismatch.' }
    $stream = [IO.File]::OpenRead($Path)
    try { if ($stream.ReadByte() -ne 31 -or $stream.ReadByte() -ne 139) { throw 'Expected gzip archive.' } }
    finally { $stream.Dispose() }
}

function Read-PPStream {
    param([IO.Stream]$Stream, [byte[]]$Buffer, [int]$Length)
    $offset = 0
    while ($offset -lt $Length) {
        $read = $Stream.Read($Buffer, $offset, $Length-$offset)
        if ($read -eq 0) { throw 'Truncated tar archive.' }
        $offset += $read
    }
}

# Deliberately supports only regular files/directories. Reject links, devices,
# extended headers, duplicate paths, Windows ADS, traversal, and archive bombs.
function Expand-PPArchive {
    param([string]$Path, [string]$Destination)
    if (Test-Path -LiteralPath $Destination) { throw 'Extraction destination must be new.' }
    [void](New-Item -ItemType Directory -Path $Destination)
    $root = [IO.Path]::GetFullPath($Destination).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $file = [IO.File]::OpenRead($Path)
    $gzip = New-Object IO.Compression.GZipStream($file, [IO.Compression.CompressionMode]::Decompress)
    $seen = @{}
    $total = 0L
    try {
        $header = New-Object byte[] 512
        $buffer = New-Object byte[] 65536
        while ($true) {
            Read-PPStream $gzip $header 512
            if (@($header | Where-Object { $_ -ne 0 }).Count -eq 0) { break }
            $sum = 0
            for ($i=0; $i -lt 512; $i++) { if ($i -ge 148 -and $i -lt 156) { $sum += 32 } else { $sum += $header[$i] } }
            $expected = [Convert]::ToInt32([Text.Encoding]::ASCII.GetString($header,148,8).Trim([char]0,' '),8)
            if ($sum -ne $expected) { throw 'Invalid tar header checksum.' }
            $name = [Text.Encoding]::UTF8.GetString($header,0,100).TrimEnd([char]0)
            $prefix = [Text.Encoding]::UTF8.GetString($header,345,155).TrimEnd([char]0)
            if ($prefix) { $name = "$prefix/$name" }
            if ($name -match '(^[/\\]|(^|[/\\])\.\.([/\\]|$)|[:\\])' -or $name -match '[\x00-\x1f]') { throw 'Unsafe archive path.' }
            $target = [IO.Path]::GetFullPath((Join-Path $Destination $name))
            if (-not $target.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or $seen.ContainsKey($target)) { throw 'Unsafe or duplicate archive path.' }
            $seen[$target]=$true
            if ($seen.Count -gt 4096) { throw 'Archive has too many files.' }
            $size = [Convert]::ToInt64([Text.Encoding]::ASCII.GetString($header,124,12).Trim([char]0,' '),8)
            $total += $size
            if ($size -gt 512MB -or $total -gt 1GB) { throw 'Archive exceeds extraction limit.' }
            $type = $header[156]
            if ($type -eq 53 -and $size -eq 0) { [void](New-Item -ItemType Directory -Path $target -Force) }
            elseif ($type -eq 0 -or $type -eq 48) {
                [void](New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force)
                $output = [IO.File]::Create($target)
                try {
                    $remaining=$size
                    while ($remaining -gt 0) { $count=[int][Math]::Min($remaining,$buffer.Length); Read-PPStream $gzip $buffer $count; $output.Write($buffer,0,$count); $remaining-=$count }
                } finally { $output.Dispose() }
            } else { throw 'Archive contains unsupported links, devices, or extended entries.' }
            $padding = [int]((512-($size%512))%512)
            if ($padding) { Read-PPStream $gzip $buffer $padding }
        }
        $executables = @(Get-ChildItem -LiteralPath $Destination -Recurse -File | Where-Object { $_.Name -eq 'wildrig-multi' })
        if ($executables.Count -ne 1) { throw 'Archive must contain exactly one wildrig-multi executable.' }
        $elf = [IO.File]::OpenRead($executables[0].FullName)
        try { $bytes=New-Object byte[] 20; Read-PPStream $elf $bytes 20 } finally { $elf.Dispose() }
        if ($bytes[0] -ne 127 -or $bytes[1] -ne 69 -or $bytes[2] -ne 76 -or $bytes[3] -ne 70 -or $bytes[4] -ne 2 -or $bytes[5] -ne 1 -or $bytes[18] -ne 62 -or $bytes[19] -ne 0) { throw 'WildRig is not a Linux ELF x86_64 binary.' }
        $executables[0].FullName
    } finally { $gzip.Dispose(); $file.Dispose() }
}

function Install-PPDockerWildRig {
    param([string]$DataRoot, [string]$Version='latest', [switch]$UpdateOnly)
    if (-not $Version) { $Version='latest' }
    $DataRoot=[IO.Path]::GetFullPath($DataRoot)
    $cache = Join-Path $DataRoot 'Backend'
    # Explicit installations of latest must bypass the discovery cache. Resolve
    # once, then use this exact version/digest for the entire download/build.
    $asset = Get-PPWildRigRelease $cache $Version -Refresh:($Version -eq 'latest')
    if ($UpdateOnly) {
        $active = Read-PPInstallation $DataRoot
        if ($active -and [version]$asset.Version -le [version]$active.Version) { return }
    }
    $archive = Join-Path $cache $asset.Name
    if (Test-Path -LiteralPath $archive) {
        if (-not $asset.Sha256) { Remove-Item -LiteralPath $archive -Force }
        else { try { Test-PPArtifact $archive $asset } catch { Remove-Item -LiteralPath $archive -Force } }
    }
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = "$archive.partial"
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $asset.Url -OutFile $partial -TimeoutSec 180 -Headers @{ 'User-Agent'='PearlPilot' }
            Test-PPArtifact $partial $asset
            Move-Item -LiteralPath $partial -Destination $archive -Force
        } finally { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
    }
    if (-not $asset.Sha256) {
        $asset.Sha256 = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $stage = Join-Path $cache ('build-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $stage)
    try {
        $distribution = Join-Path $stage 'distribution'
        $binary = Expand-PPArchive $archive $distribution
        if ((Split-Path -Parent $binary) -ne $distribution) { throw 'Unexpected archive layout: executable must be at archive root.' }
        $dockerRoot = Join-Path $PSScriptRoot 'Docker'
        $recipeHashes = foreach ($file in @('Dockerfile','cuda-probe.c','supervisor.sh')) {
            $stagedFile = Join-Path $stage $file
            Copy-Item -LiteralPath (Join-Path $dockerRoot $file) -Destination $stagedFile
            (Get-FileHash -LiteralPath $stagedFile).Hash
        }
        $recipe = $recipeHashes -join ''
        $sha=[Security.Cryptography.SHA256]::Create()
        try { $recipeHash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($recipe)))).Replace('-','').Substring(0,12).ToLowerInvariant() } finally { $sha.Dispose() }
        $identity=Get-PPBackendIdentity $DataRoot
        $tag = "pearlpilot/wildrig:$($asset.Version)-$($asset.Sha256.Substring(0,12))-$recipeHash-$($identity.Owner)"
        $build = Invoke-PPDocker @('build','--pull','--label',"io.pearlpilot.owner=$($identity.Owner)",'--build-arg',"WILDRIG_VERSION=$($asset.Version)",'--build-arg',"WILDRIG_SHA256=$($asset.Sha256)",'-t',$tag,$stage) -TimeoutSeconds 600 -AllowFailure
        $build.Output + $build.Error | Set-Content -LiteralPath (Join-Path $cache 'last-build.log') -Encoding UTF8
        if ($build.ExitCode -ne 0) { throw 'Docker build failed. See Backend/last-build.log for diagnostics.' }
        $image = @((Invoke-PPDocker @('image','inspect',$tag)).Output | ConvertFrom-Json)[0].Id
        $versionResult = Invoke-PPImageValidation $identity $image '--version'
        if ($versionResult.ExitCode -notin @(0,1)) { throw 'WildRig version command failed.' }
        $versionText = $versionResult.Output + $versionResult.Error
        if ($versionText -notmatch ('WildRig Multi\s+'+[regex]::Escape($asset.Version)+'(?:\s|$)')) { throw 'WildRig reports an unexpected version.' }
        $helpResult = Invoke-PPImageValidation $identity $image '--help'
        if ($helpResult.ExitCode -notin @(0,1)) { throw 'WildRig help command failed.' }
        $help = $helpResult.Output + $helpResult.Error
        if ($help -notmatch 'pearlhash' -or $help -notmatch '--gpu-list') { throw 'Official binary does not advertise required PearlHash CLI support.' }
        $record = [pscustomobject]@{ Version=$asset.Version; Image=$image; Tag=$tag; Sha256=$asset.Sha256; Help=$help; InstalledUtc=[DateTime]::UtcNow.ToString('o'); MiningValidated=$false; GpuValidated=$false }
        Write-PPJson (Join-Path $cache 'candidate.json') $record
        $record
    } finally {
        # stage is a fresh UUID directory, always under this backend cache.
        if ([IO.Path]::GetFullPath($stage).StartsWith([IO.Path]::GetFullPath($cache) + [IO.Path]::DirectorySeparatorChar)) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
}

function Read-PPInstallation {
    param([string]$DataRoot, [ValidateSet('active','previous','candidate')][string]$Slot='active')
    $path = Join-Path $DataRoot "Backend\$Slot.json"
    if (Test-Path -LiteralPath $path) { return (Read-PPJson $path) }
    return $null
}

function Set-PPActiveInstallation {
    param([string]$DataRoot, $Installation, [switch]$Rollback)
    $active = Read-PPInstallation $DataRoot
    if ($active -and $active.Image -eq $Installation.Image) {
        # A successful smoke test can promote the current image. Rebuilding the
        # same image must not erase previous validation or rotate the backup.
        $changed=$false
        foreach ($flag in @('GpuValidated','MiningValidated')) {
            if ((Get-PPOption $Installation $flag $false) -and -not (Get-PPOption $active $flag $false)) {
                $active | Add-Member NoteProperty $flag $true -Force
                $changed=$true
            }
        }
        if ($changed) {Write-PPJson (Join-Path $DataRoot 'Backend\active.json') $active}
        return
    }
    if ($active -and (-not $Rollback) -and $active.MiningValidated) { Write-PPJson (Join-Path $DataRoot 'Backend\previous.json') $active }
    Write-PPJson (Join-Path $DataRoot 'Backend\active.json') $Installation
}

function Complete-PPInstallation {
    param([string]$DataRoot,$Candidate)
    Assert-PPInstallationImage (Get-PPBackendIdentity $DataRoot) $Candidate
    $checks=Test-PPDockerPrerequisites $DataRoot $Candidate.Image -SkipPoolCheck
    if (-not $checks.Ready) {
        throw (($checks.Checks | Where-Object {-not $_.Ready} | ForEach-Object {$_.Check+': '+$_.Detail}) -join [Environment]::NewLine)
    }
    $Candidate.GpuValidated=$true
    Write-PPJson (Join-Path $DataRoot 'Backend\candidate.json') $Candidate
    Set-PPActiveInstallation $DataRoot $Candidate
    $checks
}

function Remove-PPObsoleteResources {
    param([string]$DataRoot)
    $identity=Get-PPBackendIdentity $DataRoot
    $keep=@('active','previous','candidate' | ForEach-Object { $record=Read-PPInstallation $DataRoot $_; if ($record) {$record.Image} })
    $images=(Invoke-PPDocker @('image','ls','--filter',"label=io.pearlpilot.owner=$($identity.Owner)",'--filter','label=io.pearlpilot.app=wildrig','--quiet','--no-trunc')).Output -split "`r?`n"
    foreach ($id in @($images | Where-Object { $_ -and $_ -notin $keep } | Select-Object -Unique | Select-Object -First 10)) {
        # No force: Docker refuses to remove an image referenced by a container.
        [void](Invoke-PPDocker @('image','rm',$id) -AllowFailure)
    }
    $containers=(Invoke-PPDocker @('container','ls','-a','--filter',"label=io.pearlpilot.owner=$($identity.Owner)",'--filter','label=io.pearlpilot.app=wildrig','--filter','status=exited','--format','{{.Names}}')).Output -split "`r?`n"
    foreach ($name in @($containers | Where-Object { $_ -and $_ -ne $identity.Name } | Select-Object -First 10)) {
        Stop-PPDockerMiner ([pscustomobject]@{ Name=$name; Owner=$identity.Owner }) -Remove
    }
    $archives=@(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'Backend') -Filter 'wildrig-multi-linux-*.tar.gz' | Sort-Object LastWriteTimeUtc -Descending | Select-Object -Skip 3)
    foreach ($archive in $archives) { Remove-Item -LiteralPath $archive.FullName -Force }
}
