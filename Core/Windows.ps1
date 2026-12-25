function Initialize-PPTaskbarIdentity {
    # Set before creating windows so Explorer groups the pearl-icon forms under
    # PearlPilot instead of the PowerShell host's taskbar identity.
    if (-not ('PearlPilot.TaskbarIdentity' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System.Runtime.InteropServices;
namespace PearlPilot {
    public static class TaskbarIdentity {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
    }
}
'@
    }
    [Runtime.InteropServices.Marshal]::ThrowExceptionForHR(
        [PearlPilot.TaskbarIdentity]::SetCurrentProcessExplicitAppUserModelID('PearlPilot.Desktop'))
}

function Get-PPWindowsPowerShellPath {
    $command = Get-Command powershell.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1
    if (-not $command.Source -or -not (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
        throw 'Windows PowerShell 5.1 was not found.'
    }
    $command.Source
}

function Get-PPWindowsScriptHostPath {
    $path = Join-Path $env:SystemRoot 'System32\wscript.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'Windows Script Host was not found.'
    }
    $path
}

function Get-PPCurrentSessionState {
    try {
        $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
        $logonUi = @(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId })
        if ($logonUi.Count -gt 0) { return 'Locked' }

        $explorer = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId })
        if ($explorer.Count -gt 0 -and [Environment]::UserInteractive) { return 'Unlocked' }
    } catch { }
    'Unknown'
}

function Test-PPOwnedProcess {
    param([int]$ProcessId, [DateTime]$StartedUtc)
    if (-not $ProcessId) { return $false }
    try {
        $process = Get-Process -Id $ProcessId -ErrorAction Stop
        ([Math]::Abs(($process.StartTime.ToUniversalTime() - $StartedUtc.ToUniversalTime()).TotalSeconds) -le 2)
    } catch { $false }
}

function Stop-PPOwnedProcess {
    param([int]$ProcessId, [DateTime]$StartedUtc)
    if (-not (Test-PPOwnedProcess -ProcessId $ProcessId -StartedUtc $StartedUtc)) { return $false }

    try { (Get-Process -Id $ProcessId).CloseMainWindow() | Out-Null } catch { }
    try { Wait-Process -Id $ProcessId -Timeout 1 -ErrorAction SilentlyContinue } catch { }
    if (-not (Test-PPOwnedProcess -ProcessId $ProcessId -StartedUtc $StartedUtc)) { return $true }

    $process = Get-Process -Id $ProcessId -ErrorAction Stop
    $process.Kill()
    if (-not $process.WaitForExit(5000)) {
        throw "Process $ProcessId did not stop."
    }
    $process.Dispose()
    $true
}

# Compatibility cleanup only; no native process can be launched by PearlPilot.
function Stop-PPLegacyMiner {
    param([string]$DataRoot)
    $marker=Join-Path $DataRoot 'Runtime\owned-miner.json'
    if (-not (Test-Path -LiteralPath $marker)) {return}
    $owned=Read-PPJson $marker
    [void](Stop-PPOwnedProcess -ProcessId ([int]$owned.ProcessId) -StartedUtc ([DateTime]::Parse($owned.StartedUtc)))
    Remove-Item -LiteralPath $marker -Force
}

function Test-PPOtherMinerRunning {
    param([string]$ExecutablePath, [Nullable[int]]$OwnedProcessId)
    if (-not $ExecutablePath) { return $false }
    $expected = [IO.Path]::GetFullPath($ExecutablePath)
    $expectedName = [IO.Path]::GetFileNameWithoutExtension($expected)
    foreach ($process in @(Get-Process -ErrorAction SilentlyContinue)) {
        if ($OwnedProcessId -and $process.Id -eq $OwnedProcessId.Value) { continue }
        try {
            if ($process.Path -and [IO.Path]::GetFullPath($process.Path) -eq $expected) { return $true }
        } catch { }
        if ($process.ProcessName -eq $expectedName) { return $true }
    }
    $false
}

function Get-PPIdleSeconds {
    if (-not ('PearlPilot.Input' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PearlPilot {
 public static class Input {
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint size; public uint time; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
  public static double Idle() {
   var info = new LASTINPUTINFO(); info.size = (uint)Marshal.SizeOf(info);
   if (!GetLastInputInfo(ref info)) return 0;
   return unchecked((uint)Environment.TickCount - info.time) / 1000.0;
  }
 }
}
'@
    }
    [PearlPilot.Input]::Idle()
}

function Test-PPGamingProcess {
    param([string]$Names)
    foreach ($name in @($Names -split ',')) {
        $trimmed = $name.Trim() -replace '\.exe$',''
        if ($trimmed -and (Get-Process -Name $trimmed -ErrorAction SilentlyContinue)) { return $true }
    }
    $false
}

function Test-PPAdministrator {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal=New-Object Security.Principal.WindowsPrincipal($identity)
        $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally {$identity.Dispose()}
}

function Get-PPAdministratorLaunch {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$MineNow, [switch]$Setup)
    $scriptPath=Join-Path $AppRoot 'PearlPilot.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {throw 'PearlPilot.ps1 is missing.'}
    $parent=Get-Process -Id $PID
    $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$scriptPath,
        '-RestartParentId',[string]$PID,'-RestartParentStartedUtc',$parent.StartTime.ToUniversalTime().ToString('o'),
        '-RestartUserSid',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    if ($MineNow) {$arguments += '-MineNow'}
    if ($Setup) {$arguments += '-Setup'}
    [pscustomobject]@{FilePath=Get-PPWindowsPowerShellPath;Arguments=(@($arguments | ForEach-Object {ConvertTo-PPArgument $_}) -join ' ')}
}

function Start-PPAdministratorRestart {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$MineNow, [switch]$Setup)
    $launch=Get-PPAdministratorLaunch $AppRoot -MineNow:$MineNow -Setup:$Setup
    try {
        $process=Start-Process -FilePath $launch.FilePath -ArgumentList $launch.Arguments -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
        if (-not $process) {throw 'Windows did not start the administrator instance.'}
        $process.Dispose()
        $true
    } catch [ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -eq 1223) {return $false} # UAC cancelled; retain the current instance.
        throw
    }
}

function Request-PPStartupElevation {
    param([Parameter(Mandatory=$true)][string]$AppRoot, [switch]$Setup, [switch]$MineNow)
    if (Test-PPAdministrator) {return $false}
    [void](Start-PPAdministratorRestart $AppRoot -Setup:$Setup -MineNow:$MineNow)
    # Both approval and cancellation end the unelevated bootstrap. No tray,
    # worker, settings writes, or mining may start without administrator approval.
    $true
}

function Get-PPStartupTaskName {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -replace '[^A-Za-z0-9-]', '-'
    "PearlPilot-$sid"
}

function Get-PPTraySignalName {
    param([string]$ScriptPath, [int]$ProcessId, [long]$StartedTicks)
    $checkout=(Get-PPBackendIdentity $ScriptPath).Owner
    "Local\$(Get-PPStartupTaskName)-shutdown-$checkout-$ProcessId-$StartedTicks"
}

function New-PPTrayShutdownSignal {
    param([string]$AppRoot, [string]$DataRoot)
    $owner=[pscustomobject]@{
        ScriptPath=[IO.Path]::GetFullPath((Join-Path $AppRoot 'PearlPilot.ps1'))
        UserSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        ProcessId=$PID
        StartedTicks=(Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
    }
    $name=Get-PPTraySignalName $owner.ScriptPath $owner.ProcessId $owner.StartedTicks
    $signal=[Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::AutoReset,$name)
    try { Write-PPJson (Join-Path $DataRoot 'Runtime\tray-owner.json') $owner }
    catch { $signal.Dispose(); throw }
    $signal
}

function Request-PPTrayShutdown {
    param([string]$AppRoot, [string]$DataRoot)
    # A cooperating tray owns the named event. Never infer ownership from text
    # in a shell command line, or force-kill a process if its identity is stale.
    $path=Join-Path $DataRoot 'Runtime\tray-owner.json'
    if (-not (Test-Path -LiteralPath $path)) {return $false}
    $owner=Read-PPJson $path
    $scriptPath=[IO.Path]::GetFullPath((Join-Path $AppRoot 'PearlPilot.ps1'))
    if ($scriptPath -ne $owner.ScriptPath -or
        [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $owner.UserSid) {return $false}
    $process=Get-Process -Id ([int]$owner.ProcessId) -ErrorAction SilentlyContinue
    if (-not $process) {return $false}
    try {
        $started=$process.StartTime.ToUniversalTime().Ticks
        if ($started -ne $owner.StartedTicks) {return $false}
        $name=Get-PPTraySignalName $scriptPath $process.Id $started
        $signal=[Threading.EventWaitHandle]::OpenExisting($name)
        try {return $signal.Set()} finally {$signal.Dispose()}
    } finally {$process.Dispose()}
}

function Enable-PPStartup {
    param([Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$AppRoot)

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $launcherPath = Join-Path $AppRoot 'RunPearlPilot.vbs'
    if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) {
        throw "PearlPilot is incomplete; missing $launcherPath"
    }
    $arguments = ConvertTo-PPArgument $launcherPath
    $action = New-ScheduledTaskAction -Execute (Get-PPWindowsScriptHostPath) -Argument $arguments -WorkingDirectory $AppRoot
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
    # Go through the normal UAC bootstrap at sign-in too; do not bypass the
    # requested prompt with a highest-privilege scheduled task.
    $runLevel='Limited'
    $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel $runLevel
    $settings = New-ScheduledTaskSettingsSet `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries
    Register-ScheduledTask `
        -TaskName (Get-PPStartupTaskName) `
        -Action $action `
        -Trigger $trigger `
        -Principal $principal `
        -Settings $settings `
        -Description 'Start PearlPilot after sign-in' `
        -Force | Out-Null
}

function Disable-PPStartup {
    $name=Get-PPStartupTaskName
    try {
        Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false -ErrorAction Stop
    } catch {
        # Already absent is success. Surface access failures before deleting data.
        if ($_.CategoryInfo.Category -ne [Management.Automation.ErrorCategory]::ObjectNotFound -or
            $_.Exception -is [Management.Automation.CommandNotFoundException]) {throw}
    }
}
