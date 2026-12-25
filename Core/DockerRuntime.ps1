# No shell is involved. On .NET Framework, escape each argv element using the
# CommandLineToArgvW rules; ArgumentList is unavailable in Windows PowerShell 5.1.
function ConvertTo-PPArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-PPCommand {
    param([string]$File, [string[]]$Arguments, [int]$TimeoutSeconds=15,
        [Threading.CancellationToken]$CancellationToken=[Threading.CancellationToken]::None)
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $File
    $start.Arguments = (@($Arguments | ForEach-Object { ConvertTo-PPArgument $_ }) -join ' ')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $start
    try {
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while (-not $process.WaitForExit(100)) {
            if ($CancellationToken.IsCancellationRequested -or [DateTime]::UtcNow -gt $deadline) {
                $process.Kill()
                $process.WaitForExit()
                throw "$File cancelled or timed out after $TimeoutSeconds seconds."
            }
        }
        [pscustomobject]@{ ExitCode=$process.ExitCode; Output=$stdout.Result; Error=$stderr.Result }
    } finally { $process.Dispose() }
}

function Invoke-PPDocker {
    param([string[]]$Arguments, [int]$TimeoutSeconds=15, [switch]$AllowFailure)
    $docker = Get-Command docker -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $docker) { throw 'Install Docker Desktop and enable its WSL2 Linux backend.' }
    try {
        $result = Invoke-PPCommand -File $docker.Source -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
    } catch {
        if ($_.Exception.Message -match 'cancelled or timed out') {
            throw 'DOCKER_UNAVAILABLE: Docker Desktop did not respond. Restart Docker Desktop, then choose Retry mining controller. Detail: ' + $_.Exception.Message
        }
        throw
    }
    if (-not $AllowFailure -and $result.ExitCode -ne 0) {
        $detail=($result.Error.Trim() + ' ' + $result.Output.Trim()).Trim()
        if (Test-PPDockerUnavailable $detail) {throw "DOCKER_UNAVAILABLE: $detail"}
        throw "Docker failed: $detail"
    }
    $result
}

function Get-PPBackendIdentity {
    param([string]$DataRoot)
    $normalized=[IO.Path]::GetFullPath($DataRoot).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
    if ($env:OS -eq 'Windows_NT') {$normalized=$normalized.ToLowerInvariant()}
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $key = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($normalized)))).Replace('-','').Substring(0,16).ToLowerInvariant() }
    finally { $sha.Dispose() }
    [pscustomobject]@{ Name="pearlpilot-$key"; Owner=$key; DataRoot=[IO.Path]::GetFullPath($DataRoot) }
}

function Get-PPOwnedContainer {
    param($Identity)
    $list = Invoke-PPDocker @('container','ls','-a','--filter',"name=^/$($Identity.Name)$",'--format','{{.ID}}')
    if (-not $list.Output.Trim()) { return $null }
    $items = (Invoke-PPDocker @('container','inspect',$Identity.Name)).Output | ConvertFrom-Json
    $item = @($items)[0]
    if ((Get-PPOption $item.Config.Labels 'io.pearlpilot.owner') -ne $Identity.Owner -or
        (Get-PPOption $item.Config.Labels 'io.pearlpilot.app') -ne 'wildrig') {
        throw 'Container name belongs to another resource. PearlPilot will not modify it.'
    }
    $item
}

function Stop-PPDockerMiner {
    param($Identity, [switch]$Remove)
    $container = Get-PPOwnedContainer $Identity
    if ($container) {
        if ($container.State.Running) { [void](Invoke-PPDocker @('container','stop','--time','10',$Identity.Name) -TimeoutSeconds 20) }
        if ($Remove) { [void](Invoke-PPDocker @('container','rm',$Identity.Name)) }
    }
}

function Get-PPMiningArgv {
    param($Configuration, [string]$HelpText='')
    $wallet = [string]$Configuration.Wallet
    $worker = [string]$Configuration.WorkerName
    $pool = [string](Get-PPOption $Configuration 'PoolUrl' 'pool.pearlhash.xyz:9000')
    if ($wallet -notmatch '^prl1[0-9a-z]{20,}$') { throw 'Enter a public PRL wallet beginning with prl1.' }
    if ($worker -notmatch '^[A-Za-z0-9._-]{1,32}$') { throw 'Invalid worker name.' }
    if ($pool -notmatch '^(stratum\+tcp://|stratum\+ssl://)?[A-Za-z0-9.-]+:[0-9]{1,5}$') { throw 'Pool must be host:port or stratum+tcp/ssl://host:port.' }
    $port=[int]($pool -replace '^.*:','')
    if ($port -lt 1 -or $port -gt 65535) { throw 'Invalid pool port.' }
    if ([string]$Configuration.GpuList -notmatch '^\d+(,\d+)*$') { throw 'Invalid GPU list.' }
    $kernel = [string](Get-PPOption $Configuration 'PearlHashKernel' '2')
    $intensity = [string](Get-PPOption $Configuration 'GpuIntensity' '')
    if ($kernel -notin @('','1','2')) { throw 'Kernel must be default (empty), 1, or 2.' }
    if ($intensity -and $intensity -notmatch '^([1-9]|[1-5][0-9]|6[0-4])$') { throw 'Intensity must be empty or 1-64.' }
    $args = @('--algo','pearlhash','--url',$pool,'--user',$wallet,'--worker',$worker,'--gpu-list',[string]$Configuration.GpuList,
        '--gpu-temp-limit',[string]$Configuration.TemperatureLimitC,'--gpu-temp-resume',[string]([int]$Configuration.TemperatureLimitC-10),
        '--watchdog','--print-time','10','--no-color')
    if ($kernel) {
        if ($HelpText -and $HelpText -notmatch '--pearlhash-kernel') { throw 'Installed WildRig does not advertise --pearlhash-kernel; select default kernel.' }
        $args += @('--pearlhash-kernel',$kernel)
    }
    if ($intensity) { $args += @('--gpu-intensity',$intensity) }
    if ($HelpText -and ($HelpText -notmatch 'pearlhash' -or $HelpText -notmatch '--gpu-list')) { throw 'WildRig CLI does not advertise required PearlHash/device support.' }
    $args
}

function Get-PPContainerSecurityArgs {
    # Apply the same restrictions to validation and mining. Never trust the
    # image's USER instruction or Docker defaults to provide these controls.
    @('--pull','never','--user','65532:65532','--restart','no','--init','--read-only',
        '--tmpfs','/tmp:rw,noexec,nosuid,nodev,size=128m','--cap-drop','ALL','--security-opt','no-new-privileges',
        '--pids-limit','128','--memory','4g','--memory-swap','4g','--cpus','4','--ulimit','core=0',
        '--log-driver','local','--log-opt','max-size=10m','--log-opt','max-file=3')
}

function Assert-PPInstallationImage {
    param($Identity, $Installation)
    if ($Installation.Image -notmatch '^sha256:[a-f0-9]{64}$') { throw 'Expected an immutable Docker image ID.' }
    $image=@((Invoke-PPDocker @('image','inspect',$Installation.Image)).Output | ConvertFrom-Json)[0]
    $volumes=Get-PPOption $image.Config 'Volumes'
    if ($image.Id -cne $Installation.Image -or $image.Os -ne 'linux' -or $image.Architecture -ne 'amd64' -or
        (Get-PPOption $image.Config.Labels 'io.pearlpilot.app') -ne 'wildrig' -or
        (Get-PPOption $image.Config.Labels 'io.pearlpilot.owner') -ne $Identity.Owner -or
        (Get-PPOption $image.Config.Labels 'io.pearlpilot.version') -cne $Installation.Version -or
        (Get-PPOption $image.Config.Labels 'io.pearlpilot.sha256') -cne $Installation.Sha256 -or
        (Get-PPOption $image.Config.Labels 'io.pearlpilot.security-revision') -ne '2' -or
        $image.Config.User -ne '65532:65532' -or
        (@($image.Config.Entrypoint) -join ',') -ne '/opt/pearlpilot/supervisor.sh' -or
        ($volumes -and @($volumes.PSObject.Properties | Where-Object {$_.MemberType -eq 'NoteProperty'}).Count -gt 0)) {
        throw 'Installed image does not match the approved Linux runtime policy. Rebuild it from the Backend tab in Menu.'
    }
}

function Get-PPContainerCreateArgs {
    param($Identity, [string]$Image, [string[]]$MinerArguments)
    # No restart: only the policy controller may enable mining. Loopback API only.
    @('container','create','--name',$Identity.Name,'--label','io.pearlpilot.app=wildrig','--label',"io.pearlpilot.owner=$($Identity.Owner)",
        '--gpus','all','--env','NVIDIA_DRIVER_CAPABILITIES=compute,utility') + @(Get-PPContainerSecurityArgs) + @(
        '--publish','127.0.0.1::3333','--stop-timeout','10',$Image) + $MinerArguments + @('--api-port','3333')
}

function Assert-PPMiningAuthorized {
    param([scriptblock]$CanStart)
    if (-not (& $CanStart)) {
        throw [OperationCanceledException]::new('Mining policy or settings changed during preparation or supervision. Mining cancelled.')
    }
}

function Start-PPDockerMiner {
    param($Identity, $Configuration, $Installation, [scriptblock]$CanStart={ $true })
    Assert-PPInstallationImage $Identity $Installation
    $argv = @(Get-PPMiningArgv $Configuration $Installation.Help)
    Stop-PPDockerMiner $Identity -Remove
    [void](Invoke-PPDocker (Get-PPContainerCreateArgs $Identity $Installation.Image $argv))
    # Inspection, cleanup and creation can outlast the tray heartbeat.
    Assert-PPMiningAuthorized $CanStart
    [void](Invoke-PPDocker @('container','start',$Identity.Name))
    Assert-PPMiningAuthorized $CanStart
    Get-PPOwnedContainer $Identity
}

function Invoke-PPImageValidation {
    param($Identity, [string]$Image, [string]$Option)
    $helper=[pscustomobject]@{Name=($Identity.Name+'-validate');Owner=$Identity.Owner}
    try {
        Stop-PPDockerMiner $helper -Remove
        Invoke-PPDocker (@('run','--rm','--name',$helper.Name,'--label','io.pearlpilot.app=wildrig',
            '--label',"io.pearlpilot.owner=$($helper.Owner)",'--network','none') +
            @(Get-PPContainerSecurityArgs) + @($Image,$Option)) -AllowFailure -TimeoutSeconds 30
    } finally {
        # Killing a timed-out docker CLI does not stop its container. Always
        # remove the owned helper, even if the miner ignores its lease/signals.
        Stop-PPDockerMiner $helper -Remove
    }
}

function Test-PPPoolConnection {
    param([string]$PoolUrl)
    $endpoint = $PoolUrl -replace '^stratum\+(tcp|ssl)://',''
    if ($endpoint -notmatch '^([A-Za-z0-9.-]+):([0-9]{1,5})$') { throw 'Invalid pool endpoint.' }
    $client = New-Object Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Matches[1], [int]$Matches[2])
        if (-not $task.Wait(5000) -or -not $client.Connected) { throw 'Pool TCP connection timed out; check DNS, firewall and pool availability.' }
    } finally { $client.Dispose() }
}

function Test-PPDockerPrerequisites {
    param([string]$DataRoot, [string]$Image='', [string]$PoolUrl='pool.pearlhash.xyz:9000', [switch]$SkipPoolCheck)
    $checks = New-Object Collections.Generic.List[object]
    $windows = $env:OS -eq 'Windows_NT'
    $checks.Add([pscustomobject]@{ Check='Host'; Ready=([Environment]::Is64BitOperatingSystem -and (-not $windows -or [Environment]::OSVersion.Version.Build -ge 22000)); Detail='Requires Windows 11 x64 (or native Linux x64 backend tools).' })
    try {
        $smi=Find-PPNvidiaSmi
        if (-not $smi) {throw 'Install the supported NVIDIA host driver; nvidia-smi is unavailable.'}
        $driver=Invoke-PPCommand $smi @('--query-gpu=name,driver_version','--format=csv,noheader') 5
        if ($driver.ExitCode -ne 0 -or -not $driver.Output.Trim()) {throw 'The NVIDIA host driver is not responding.'}
        $checks.Add([pscustomobject]@{Check='NVIDIA host driver';Ready=$true;Detail=$driver.Output.Trim()})
    } catch {$checks.Add([pscustomobject]@{Check='NVIDIA host driver';Ready=$false;Detail=$_.Exception.Message})}
    try {
        $version = (Invoke-PPDocker @('version','--format','{{json .Server}}')).Output | ConvertFrom-Json
        if ($version.Os -ne 'linux' -or $version.Arch -ne 'amd64' -or [version]$version.ApiVersion -lt [version]'1.40') { throw 'Switch Docker to Linux amd64 containers; Engine API 1.40+ is required.' }
        $info = (Invoke-PPDocker @('info','--format','{{json .}}')).Output | ConvertFrom-Json
        $checks.Add([pscustomobject]@{ Check='Docker Engine'; Ready=$true; Detail="Linux amd64, API $($version.ApiVersion)" })
        if ($windows) {
            if ($info.OperatingSystem -notmatch 'Docker Desktop' -or $info.KernelVersion -notmatch 'WSL2') { throw 'Enable Docker Desktop > Settings > General > Use the WSL 2 based engine. Remote Docker engines are not supported on Windows.' }
            $endpoint=$env:DOCKER_HOST
            if (-not $endpoint) {$endpoint=(Invoke-PPDocker @('context','inspect','--format','{{json .Endpoints.docker.Host}}')).Output | ConvertFrom-Json}
            if ($endpoint -notlike 'npipe:////./pipe/*') {throw 'Select a local Docker Desktop named-pipe context (usually desktop-linux). Remote engines cannot supply local GPU telemetry or the loopback API.'}
            $wsl = Invoke-PPCommand wsl.exe @('--status') 10
            if ($wsl.ExitCode -ne 0) { throw 'WSL is unavailable. Check wsl --status and Docker Desktop WSL2 integration.' }
            $checks.Add([pscustomobject]@{ Check='Docker Desktop / WSL2'; Ready=$true; Detail=$info.KernelVersion })
        } else {
            $checks.Add([pscustomobject]@{ Check='Native Linux'; Ready=$true; Detail='Requires host NVIDIA driver and NVIDIA Container Toolkit, separately configured by administrator.' })
        }
    } catch { $checks.Add([pscustomobject]@{ Check='Docker / WSL2'; Ready=$false; Detail=$_.Exception.Message }) }
    try {
        $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($DataRoot)))
        $checks.Add([pscustomobject]@{ Check='Host disk'; Ready=($drive.AvailableFreeSpace -ge 2GB); Detail='At least 2 GiB on the data drive; also check Docker Desktop virtual disk capacity.' })
    } catch { $checks.Add([pscustomobject]@{ Check='Host disk'; Ready=$false; Detail=$_.Exception.Message }) }
    if (-not $SkipPoolCheck) {
        try { Test-PPPoolConnection $PoolUrl; $checks.Add([pscustomobject]@{ Check='Pool TCP'; Ready=$true; Detail=$PoolUrl }) }
        catch { $checks.Add([pscustomobject]@{ Check='Pool TCP'; Ready=$false; Detail=$_.Exception.Message }) }
    }
    if ($Image) {
        try {
            # /tmp is deliberately a small tmpfs; check Docker's backing rootfs.
            $disk=Invoke-PPDocker (@('run','--rm','--network','none') + @(Get-PPContainerSecurityArgs) + @('--entrypoint','df',$Image,'-Pk','/'))
            $columns=@(($disk.Output.Trim() -split "`n" | Select-Object -Last 1) -split '\s+')
            if ($columns.Count -lt 6 -or [long]$columns[3] -lt 2MB) {throw 'Docker virtual disk needs at least 2 GiB free. Review Docker Desktop disk settings.'}
            $checks.Add([pscustomobject]@{Check='Docker disk';Ready=$true;Detail=('{0:N1} GiB available' -f ([long]$columns[3]/1MB))})
        } catch {$checks.Add([pscustomobject]@{Check='Docker disk';Ready=$false;Detail=$_.Exception.Message})}
        $identity = Get-PPBackendIdentity $DataRoot
        foreach ($probe in @(@('NVIDIA GPU','nvidia-smi'),@('NVIDIA CUDA driver API','cuda'))) {
            $name = "$($identity.Name)-probe"
            try {
                $args = @('run','--rm','--name',$name,'--label',"io.pearlpilot.owner=$($identity.Owner)",'--label','io.pearlpilot.app=wildrig',
                    '--gpus','all','--network','none','--env','NVIDIA_DRIVER_CAPABILITIES=compute,utility') + @(Get-PPContainerSecurityArgs)
                if ($probe[1] -eq 'nvidia-smi') { $args += @('--entrypoint','nvidia-smi',$Image,'--query-gpu=name,driver_version','--format=csv,noheader') }
                else { $args += @('--entrypoint','/opt/pearlpilot/cuda-probe',$Image) }
                $result = Invoke-PPDocker $args -TimeoutSeconds 30
                $detail = $result.Output + $result.Error
                if ($detail -notmatch '(?i)(NVIDIA|GeForce|RTX)') { throw "GPU_UNAVAILABLE: NVIDIA container driver initialization failed. $detail" }
                $checks.Add([pscustomobject]@{ Check=$probe[0]; Ready=$true; Detail=$detail.Trim() })
            } catch { $checks.Add([pscustomobject]@{ Check=$probe[0]; Ready=$false; Detail=$_.Exception.Message }) }
            finally {
                # Clean a timed-out probe only after checking its ownership label.
                $probeIdentity = [pscustomobject]@{ Name=$name; Owner=$identity.Owner }
                try { Stop-PPDockerMiner $probeIdentity -Remove } catch { }
            }
        }
    } else { $checks.Add([pscustomobject]@{ Check='Container GPU / CUDA'; Ready=$false; Detail='Install the backend image, then run diagnostics to verify NVIDIA runtime and CUDA driver access.' }) }
    [pscustomobject]@{ Ready=(@($checks | Where-Object { -not $_.Ready }).Count -eq 0); CheckedUtc=[DateTime]::UtcNow.ToString('o'); Checks=@($checks.ToArray()) }
}
