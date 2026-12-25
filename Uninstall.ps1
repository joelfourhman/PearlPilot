[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
param([switch]$DeleteUserData)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$appRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $appRoot 'Core\PearlPilot.psm1') -Force

$dataRoot = Get-PPDataRoot
$action='Stop PearlPilot and remove its sign-in startup and owned container'
if ($DeleteUserData) {$action+='; delete its settings and logs'}
if (-not $PSCmdlet.ShouldProcess($dataRoot,$action)) {return}

function Wait-PPUninstallLock {
    param([Threading.Mutex]$Lock, [int]$Milliseconds)
    try { $Lock.WaitOne($Milliseconds) } catch [Threading.AbandonedMutexException] { $true }
}

$identity=Get-PPBackendIdentity $dataRoot
$tray=New-Object Threading.Mutex($false,"Local\$(Get-PPStartupTaskName)")
$trayAcquired=$false
$mutex=$null
$acquired=$false
try {
    # Keep both locks until deletion is complete. A concurrent relaunch cannot
    # recreate startup or write settings while uninstall removes them.
    $trayAcquired=Wait-PPUninstallLock $tray 0
    if (-not $trayAcquired) {
        try { $requested=Request-PPTrayShutdown -AppRoot $appRoot -DataRoot $dataRoot }
        catch { $requested=$false }
        $trayAcquired=Wait-PPUninstallLock $tray $(if ($requested) {40000} else {0})
        if (-not $trayAcquired) {throw 'Close setup or exit PearlPilot from the tray, then retry uninstall from the same checkout and user account.'}
    }
    $mutex=New-Object Threading.Mutex($false,"Local\PearlPilotBackend-$($identity.Owner)")
    $acquired=Wait-PPUninstallLock $mutex 30000
    if (-not $acquired) {throw 'Mining controller is still shutting down. Retry uninstall after it releases the backend lock.'}
    try {
        Stop-PPLegacyMiner $dataRoot
        if ((Read-PPInstallation $dataRoot) -or (Test-Path -LiteralPath (Join-Path $dataRoot 'Backend\container-used'))) {
            Stop-PPDockerMiner $identity -Remove
        }
    } finally {Restore-PPMiningPower $dataRoot}

    Disable-PPStartup
    if ($DeleteUserData -and (Test-Path -LiteralPath $dataRoot)) {
        $expected = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PearlPilot'))
        $target = [IO.Path]::GetFullPath($dataRoot)
        if ($target -ne $expected -or ((Get-Item -LiteralPath $target -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to delete unexpected data path: $target"
        }
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop
    }

    Write-Host 'PearlPilot startup and owned processes removed.'
} finally {
    if ($acquired) {$mutex.ReleaseMutex()}
    if ($mutex) {$mutex.Dispose()}
    if ($trayAcquired) {$tray.ReleaseMutex()}
    $tray.Dispose()
}
