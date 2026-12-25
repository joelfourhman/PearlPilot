# Sourced by Run-Tests.ps1; native controls are exercised without launching the tray or miner.
Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $root 'Core\Menu.ps1')
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PPMenuTestNative {
    [DllImport("user32.dll")]
    public static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
    [DllImport("shell32.dll")]
    public static extern int GetCurrentProcessExplicitAppUserModelID(out IntPtr appId);
}
'@

function Get-TestMenuControls {
    param($Control)
    foreach ($child in $Control.Controls) {
        $child
        Get-TestMenuControls $child
    }
}

Test-Case 'An exited controller offers a retry and retry launches its replacement before queuing work' {
    $status=Get-PPTrayStatus $null 'Controller exited' $null $true
    Assert-True ($status.CanRetry -and $status.Detail -match 'Retry mining controller')
    $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PearlPilot.ps1'),[ref]$null,[ref]$null)
    $handler=$ast.Find({param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
            $node.Expression -is [Management.Automation.Language.VariableExpressionAst] -and
            $node.Expression.VariablePath.UserPath -eq 'retryItem' -and $node.Member.Value -eq 'Add_Click'
    },$true).Arguments[0].ScriptBlock.GetScriptBlock()
    $calls=New-Object Collections.Generic.List[string]
    . (Join-Path $root 'Core\TrayActions.ps1')
    $appRoot=$root
    $RestartParentId=123
    $manualMining=$true
    $failLaunch=$true
    function Publish-PPIntent {}
    function Start-PPWorkerProcess {
        param($StartInfo)
        $calls.Add('start')
        if ($failLaunch) {throw 'Simulated launch failure'}
        [pscustomobject]@{HasExited=$false}
    }
    function Show-PPTrayError {param($Action,$Exception) $calls.Add('failed')}
    function Send-PPBackendRequest {param($DataRoot,$Action) $calls.Add($Action)}
    function Write-PPLog {param($Message)}
    $dataRoot='unused'
    $script:backendWorker=[pscustomobject]@{HasExited=$true}
    $script:backendWorker | Add-Member ScriptMethod Dispose {$calls.Add('dispose')}
    try {
        & $handler
        Assert-True (($calls -join ',') -eq 'start,failed' -and $script:backendWorker.HasExited) 'Keep a valid exited handle on launch failure.'
        $calls.Clear(); $failLaunch=$false
        & $handler
        Assert-True (($calls -join ',') -eq 'start,dispose,Retry' -and -not $script:backendWorker.HasExited)
        $calls.Clear()
        & $handler
        Assert-True (($calls -join ',') -eq 'Retry') 'A live worker must not be duplicated.'
    } finally {Remove-Variable backendWorker,backendStatus -Scope Script}
}

Test-Case 'PearlPilot does not send Windows notification balloons or toasts' {
    $paths=@((Join-Path $root 'PearlPilot.ps1'))+@(Get-ChildItem (Join-Path $root 'Core') -File | Where-Object { $_.Extension -in @('.ps1','.psm1') } | ForEach-Object { $_.FullName })
    foreach ($path in $paths) {
        $source=[IO.File]::ReadAllText($path)
        Assert-False ($source -match 'ShowBalloonTip|ToastNotificationManager|New-BurntToastNotification') "Windows notification API found in $path."
    }
}

Test-Case 'PearlPilot has its own stable native taskbar identity' {
    foreach ($attempt in @(1,2)) {
        Initialize-PPTaskbarIdentity
        $pointer=[IntPtr]::Zero
        try {
            $result=[PPMenuTestNative]::GetCurrentProcessExplicitAppUserModelID([ref]$pointer)
            Assert-True ($result -eq 0)
            Assert-True ([Runtime.InteropServices.Marshal]::PtrToStringUni($pointer) -eq 'PearlPilot.Desktop')
        } finally {
            if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($pointer) }
        }
    }
}

Test-Case 'Durations retain total hours and unavailable placeholders' {
    foreach ($example in @(@(0,'00:00:00'),@(65,'00:01:05'),@(3725,'01:02:05'),@(90000,'25:00:00'),@(360000,'100:00:00'),@(65.9,'00:01:05'))) {
        Assert-True ((Format-PPDuration $example[0]) -eq $example[1])
    }
    Assert-True ((Format-PPDuration $null) -eq '—')
}

Test-Case 'Overview readouts never scroll while diagnostic output scrolls on overflow' {
    $dataRoot = Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\layout-'+[guid]::NewGuid().ToString('N')))
    function Publish-PPIntent { throw 'UI tests must not send mining intents.' }
    function Show-PPTrayError { param($Action,$Exception) throw $Exception }
    $form = New-Object Windows.Forms.Form
    $form.ClientSize = New-Object Drawing.Size(748,616)
    $form.BackColor = $script:menuColors.Canvas
    $form.ShowInTaskbar = $false
    $form.StartPosition = 'Manual'
    $form.Location = New-Object Drawing.Point(-20000,-20000)
    try {
        $stats = Add-PPStatisticsPage $form
        $form.Show()
        [Windows.Forms.Application]::DoEvents()
        $telemetry = [pscustomobject]@{ MinerUptimeSeconds=65; ContainerUptimeSeconds=90000; RecentErrors=@() }
        $snapshot = [pscustomobject]@{ State='STOPPED'; Telemetry=$telemetry; Installed=$null; Available=$null; Error=$null; UpdatedUtc=[DateTime]::UtcNow.ToString('o') }
        Update-PPStatisticsPage $stats $snapshot $null 'Stopped' ''
        Assert-True ($stats.Session.Count -eq 1) 'Only the pool connection belongs in the overview session readout.'
        Assert-True ($stats.SessionNotes.Text -eq '') 'Healthy sessions must not show technical details.'
        $snapshot.Error='Controller test error'
        Update-PPStatisticsPage $stats $snapshot $null 'Stopped manually' ''
        Assert-True ($stats.SessionNotes.Text -match 'Controller test error') 'Errors must remain visible.'
        Assert-True ($stats.Status.Text -eq 'Stopped manually') 'Show one clear status line.'
        $snapshot.Error=$null
        Assert-True ($telemetry.ContainerUptimeSeconds -eq 90000)
        $heat = New-PPThermalState
        $heat.Warning = 'NearLimit'; $heat.Cutoffs=2; $heat.Restarts=1
        $heat.PeakTemperatureC=84; $heat.TotalCoolingSeconds=120; $heat.CompletedCooldowns=2
        $gpu = [pscustomobject]@{ Available=$true; TemperatureC=80; Gpus=@(); UpdatedUtc=[DateTime]::UtcNow.ToString('o') }
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped' '' -ThermalState $heat -TemperatureLimitC 82
        Assert-True ($stats.Temperature.Hint.Text -match 'Heat warning.*82')
        Assert-True ($stats.Temperature.Value.ForeColor -eq $script:menuColors.Warning)
        Assert-True ($stats.GpuNotes.Text -match 'heat stops 2.*restarts 1')
        Assert-True ($stats.GpuNotes.Text -notmatch 'Peak temperature|Cooling time|Average cooldown')
        $heat.Warning = 'Cooling'
        Update-PPStatisticsPage $stats $snapshot $gpu 'Cooling down' '' -ThermalState $heat -TemperatureLimitC 82
        Assert-True ($stats.Temperature.Hint.Text -match 'Cooling.*72')
        $heat.Warning = 'Normal'
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped' '' -ThermalState $heat
        Assert-True ($stats.Temperature.Value.ForeColor -eq $script:menuColors.Text)
        $now=[DateTime]::UtcNow
        $snapshot.UpdatedUtc=$now.ToString('o'); $snapshot.State='MINING'
        $telemetry | Add-Member NoteProperty Hashrate 400e12
        $gpu.UpdatedUtc=$now.ToString('o')
        $gpu.Gpus=@([pscustomobject]@{ Name='Test GPU'; Utilization=90; PowerWatts=250 })
        Update-PPStatisticsPage $stats $snapshot $gpu 'Mining' '' -ThermalState $heat -NowUtc $now
        Assert-True ($stats.GpuPower.Text -eq '90% utilization · 250 W')
        Assert-True ($stats.Title.Text -eq 'Mining Overview')
        Assert-True ($stats.GpuStatus.Text -eq 'GPU: Ready' -and $stats.MinerStatus.Text -eq 'Miner: Mining')
        Assert-True ($stats.GpuStatus.ForeColor -eq $script:menuColors.Accent)
        Update-PPStatisticsPage $stats $snapshot $gpu 'Mining' '' -ThermalState $heat -NowUtc $now.AddSeconds(3)
        Assert-True ($stats.GpuStatus.Text -eq 'GPU: Ready' -and $stats.MinerStatus.Text -eq 'Miner: Mining') 'Healthy status must not tick with telemetry age.'
        $snapshot.State='STOPPED'; $snapshot.Installed=[pscustomobject]@{ Version='test' }
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped manually' '' -ThermalState $heat -NowUtc $now
        Assert-True ($stats.MinerStatus.Text -eq 'Miner: Ready' -and $stats.MinerStatus.ForeColor -eq $script:menuColors.Accent)
        Assert-False $stats.Update.Visible
        $snapshot.Installed.Version='0.52.3'
        $snapshot | Add-Member NoteProperty Available ([pscustomobject]@{ Version='0.52.4' }) -Force
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped manually' '' -ThermalState $heat -NowUtc $now
        Assert-True $stats.Update.Visible 'A newer available version should reveal the overview update action.'
        $snapshot.Available.Version='0.52.3'
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped manually' '' -ThermalState $heat -NowUtc $now
        Assert-False $stats.Update.Visible 'Up-to-date installations should not show an update button.'
        $header=$stats.Title.Parent
        $bitmap=New-Object Drawing.Bitmap($header.Width,$header.Height)
        try {
            $header.DrawToBitmap($bitmap,$header.ClientRectangle)
            $bitmap.Save((Join-Path $testRoot '.test-output\overview-header.png'))
        } finally { $bitmap.Dispose() }
        $snapshot.State='ERROR'
        Update-PPStatisticsPage $stats $snapshot $gpu 'Error' '' -ThermalState $heat -NowUtc $now
        Assert-True ($stats.MinerStatus.Text -eq 'Miner: Needs attention' -and $stats.MinerStatus.ForeColor -eq $script:menuColors.Warning)
        $snapshot.State='STOPPED'; $gpu.Available=$false
        Update-PPStatisticsPage $stats $snapshot $gpu 'Stopped' '' -ThermalState $heat -NowUtc $now
        Assert-True ($stats.GpuStatus.Text -eq 'GPU: Unavailable')
        $gpu.Available=$true
        Update-PPStatisticsPage $stats $snapshot $gpu 'Mining' '' -ThermalState $heat -NowUtc $now.AddSeconds(16)
        Assert-True ($stats.GpuStatus.Text -eq 'GPU: Stale' -and $stats.MinerStatus.Text -eq 'Miner: Stale')
        Assert-True ($stats.Temperature.Value.Text -eq '—' -and $stats.Hashrate.Value.Text -eq '—')
        Assert-True ($stats.GpuPower.Text -notmatch 'TH/s/W')
        # Give the two read-only information controls a standalone visible host
        # for their overflow/resizing checks, independently of dashboard geometry.
        $dashboardRoot=$stats.Body
        foreach ($readout in @($stats.SessionReadout,$stats.GpuReadout)) {
            $readout.Host.Parent.Controls.Remove($readout.Host)
        }
        $dashboardForm=$form
        $form=New-Object Windows.Forms.Form
        $form.ClientSize=New-Object Drawing.Size(748,616)
        $form.ShowInTaskbar=$false; $form.StartPosition='Manual'
        $form.Location=New-Object Drawing.Point(-20000,-20000)
        $notesHost=New-PPMenuGrid 2 @(0)
        $column=0
        foreach ($readout in @($stats.SessionReadout,$stats.GpuReadout)) {
            $notesHost.SetCellPosition($readout.Host,(New-Object Windows.Forms.TableLayoutPanelCellPosition($column,0)))
            $notesHost.Controls.Add($readout.Host)
            $column++
        }
        $form.Controls.Add($notesHost)
        $form.Show()
        $dashboardForm.Dispose()
        [Windows.Forms.Application]::DoEvents()
        foreach ($readout in @($stats.SessionReadout,$stats.GpuReadout)) {
            $readout.Text.Text = 'Fits in the panel.'
            [Windows.Forms.Application]::DoEvents()
            Assert-False $readout.Host.VerticalScroll.Visible 'Fitting information must not scroll.'
            $readout.Text.Text = (@('Overflow content') * 200) -join "`r`n"
            [Windows.Forms.Application]::DoEvents()
            Assert-False $readout.Host.VerticalScroll.Visible 'Overview readouts must never create scrollbars.'
            Assert-False $readout.Host.HorizontalScroll.Visible
            Assert-True ($readout.Text.AutoEllipsis -and $readout.Text.Bounds -eq $readout.Host.ClientRectangle) 'Long messages must stay within the readout bounds.'
        }
        $oldWidth = $stats.GpuReadout.Host.Width
        $oldHeight = $stats.GpuReadout.Host.Height
        $form.ClientSize = New-Object Drawing.Size(950,800)
        [Windows.Forms.Application]::DoEvents()
        Assert-True ($stats.GpuReadout.Host.Width -gt $oldWidth -and $stats.GpuReadout.Host.Height -gt $oldHeight)
        foreach ($readout in @($stats.SessionReadout,$stats.GpuReadout)) {
            $readout.Text.Text = ''
            [Windows.Forms.Application]::DoEvents()
            Assert-False $readout.Host.VerticalScroll.Visible
        }
        $form.Controls.Clear()
        $notesHost.Dispose()
        $dashboardRoot.Dispose()
        $backend = Add-PPBackendPage $form 'test-panel'
        $form.PerformLayout()
        [Windows.Forms.Application]::DoEvents()
        Assert-False (([PPMenuTestNative]::GetWindowLong($backend.Details.Handle,-16) -band 0x200000) -ne 0)
        $backend.Details.Text = (@('Diagnostic output') * 200) -join "`r`n"
        [Windows.Forms.Application]::DoEvents()
        Assert-True (([PPMenuTestNative]::GetWindowLong($backend.Details.Handle,-16) -band 0x200000) -ne 0)
    } finally {
        $form.Dispose()
        $absolute = [IO.Path]::GetFullPath($dataRoot)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) {
            Remove-Item -LiteralPath $absolute -Recurse -Force
        }
    }
}

Test-Case 'Cleared log filtering handles Docker nanoseconds and multiline controller entries' {
    $lines = @('2026-01-01T00:00:00.000000000Z old','old detail','2026-01-01T00:00:02.123456789Z new','new detail')
    $filtered = @(Get-PPMenuLogLines $lines '2026-01-01T00:00:01Z')
    Assert-True ($filtered.Count -eq 2 -and $filtered[1] -eq 'new detail')
    Assert-True (@(Get-PPMenuLogLines $lines '').Count -eq 4)
}

Test-Case 'Clear Logs survives refresh, source switching, history rewrites, and reopening' {
    $dataRoot = Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\menu-'+[guid]::NewGuid().ToString('N')))
    $form = New-Object Windows.Forms.Form
    $form.ClientSize = New-Object Drawing.Size(748,616)
    $form.ShowInTaskbar = $false
    $form.StartPosition = 'Manual'
    $form.Location = New-Object Drawing.Point(-20000,-20000)
    try {
        foreach ($name in @('PearlPilot.log','WildRig-Docker.log')) {
            Set-Content (Join-Path $dataRoot "Logs\$name") '2020-01-01T00:00:00.000000000Z old entry' -Encoding UTF8
        }
        Add-PPLogsPage $form
        $form.Show()
        $controls = @(Get-TestMenuControls $form)
        $choice = $controls | Where-Object { $_ -is [Windows.Forms.ComboBox] }
        $text = $controls | Where-Object { $_ -is [Windows.Forms.TextBox] }
        $clear = $controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Clear Logs' }
        $refresh = $controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Refresh' }
        foreach ($index in @(0,1)) {
            $choice.SelectedIndex = $index
            $refresh.PerformClick()
            Assert-True ($text.Text -match 'old entry')
            $clear.PerformClick()
            Assert-True ($text.Text -eq '')
            $refresh.PerformClick()
            Assert-True ($text.Text -eq '')
            $path = Join-Path $dataRoot ('Logs\'+$choice.SelectedItem)
            Assert-True ((Get-Content $path -Raw) -match 'old entry') 'Clearing must leave source logs intact.'
            # Docker rewrites history, whereas the controller appends. Both must filter identically.
            $new = [DateTimeOffset]::UtcNow.AddSeconds(1).ToString('o')+' new entry'
            if ($index -eq 1) {
                Set-Content $path @('2020-01-01T00:00:00.000000000Z old entry',$new) -Encoding UTF8
            } else { Add-Content $path $new -Encoding UTF8 }
            $refresh.PerformClick()
            Assert-True ($text.Text -match 'new entry' -and $text.Text -notmatch 'old entry')
            Assert-True ($text.ScrollBars -eq 'Both')
        }
        $form.Dispose()
        $form = New-Object Windows.Forms.Form
        $form.ClientSize = New-Object Drawing.Size(748,616)
        $form.ShowInTaskbar = $false
        $form.StartPosition = 'Manual'
        $form.Location = New-Object Drawing.Point(-20000,-20000)
        Add-PPLogsPage $form
        $form.Show()
        $controls = @(Get-TestMenuControls $form)
        $text = $controls | Where-Object { $_ -is [Windows.Forms.TextBox] }
        ($controls | Where-Object { $_ -is [Windows.Forms.Button] -and $_.Text -eq 'Refresh' }).PerformClick()
        Assert-True ($text.Text -match 'new entry' -and $text.Text -notmatch 'old entry')
        Add-Content (Join-Path $dataRoot 'Logs\PearlPilot.log') ([DateTimeOffset]::UtcNow.AddSeconds(2).ToString('o')+' polled entry') -Encoding UTF8
        $deadline = [DateTime]::UtcNow.AddSeconds(4)
        while ($text.Text -notmatch 'polled entry' -and [DateTime]::UtcNow -lt $deadline) {
            [Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 25
        }
        Assert-True ($text.Text -match 'polled entry' -and $text.Text -notmatch 'old entry') 'Polling must display only new log entries.'
    } finally {
        $form.Dispose()
        $absolute = [IO.Path]::GetFullPath($dataRoot)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) {
            Remove-Item -LiteralPath $absolute -Recurse -Force
        }
    }
}

Test-Case 'Damaged log-view state recovers and failed clears preserve the active cutoff' {
    $output = Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\log-state-'+[guid]::NewGuid().ToString('N')))
    try {
        $path = Join-Path $output 'Runtime\log-view.json'
        Set-Content $path '{invalid json' -Encoding UTF8
        $view = Get-PPMenuLogView $path
        Assert-True ($null -eq (Get-PPOption $view.Cleared 'PearlPilot.log'))
        Set-Content $path '{"PearlPilot.log":"not a timestamp","WildRig-Docker.log":"2026-01-01T00:00:00Z"}' -Encoding UTF8
        $view = Get-PPMenuLogView $path
        Assert-True ($null -eq (Get-PPOption $view.Cleared 'PearlPilot.log'))
        $before = Get-PPOption $view.Cleared 'WildRig-Docker.log'
        Assert-True ($null -ne $before)
        Assert-Throws { Clear-PPMenuLogView $view 'WildRig-Docker.log' (Join-Path $output 'missing\state.json') }
        Assert-True ((Get-PPOption $view.Cleared 'WildRig-Docker.log') -eq $before)
        $now = [DateTimeOffset]::UtcNow
        Clear-PPMenuLogView $view 'WildRig-Docker.log' $path $now
        $saved = Get-PPMenuLogView $path
        Assert-True ((Get-PPOption $view.Cleared 'WildRig-Docker.log') -eq $now.ToString('o'))
        Assert-True ((Get-PPOption $saved.Cleared 'WildRig-Docker.log') -eq $now.ToString('o'))
    } finally {
        $absolute = [IO.Path]::GetFullPath($output)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) {
            Remove-Item -LiteralPath $absolute -Recurse -Force
        }
    }
}

Test-Case 'Log polling preserves the visible entry and resumes following at the bottom' {
    $form = New-Object Windows.Forms.Form
    $form.ClientSize = New-Object Drawing.Size(500,160)
    $form.ShowInTaskbar = $false
    $form.StartPosition = 'Manual'
    $form.Location = New-Object Drawing.Point(-20000,-20000)
    $text = New-PPMenuTextBox -Console
    $form.Controls.Add($text)
    try {
        $form.Show()
        $lines = @(1..150 | ForEach-Object { 'Log entry {0:000}' -f $_ })
        Set-PPMenuLogText $text ($lines -join "`r`n") $true
        [void][PPMenuTestNative]::SendMessage($text.Handle,0xB6,[IntPtr]::Zero,[IntPtr](-50))
        $first = [PPMenuTestNative]::SendMessage($text.Handle,0xCE,[IntPtr]::Zero,[IntPtr]::Zero).ToInt32()
        Assert-True ($first -gt 5 -and $first -lt 100)
        $visible = $text.Lines[$first]
        $lines = @(6..155 | ForEach-Object { 'Log entry {0:000}' -f $_ })
        Set-PPMenuLogText $text ($lines -join "`r`n")
        $after = [PPMenuTestNative]::SendMessage($text.Handle,0xCE,[IntPtr]::Zero,[IntPtr]::Zero).ToInt32()
        Assert-True ($text.Lines[$after] -eq $visible) 'Polling moved the entry being read.'
        $text.SelectionStart = $text.TextLength
        $text.ScrollToCaret()
        $lines += 'Log entry 156'
        Set-PPMenuLogText $text ($lines -join "`r`n")
        Assert-True ($text.SelectionStart -eq $text.TextLength)
        Assert-True ($text.GetPositionFromCharIndex($text.TextLength).Y -lt $text.ClientSize.Height) 'New entries should follow when at the bottom.'
    } finally { $form.Dispose() }
}

Test-Case 'Temperature chart renders thresholds, gaps, and thermal markers at minimum and larger sizes' {
    $form=New-Object Windows.Forms.Form
    $form.ClientSize=New-Object Drawing.Size(588,482)
    $form.BackColor=$script:menuColors.Canvas
    $form.ShowInTaskbar=$false
    $form.StartPosition='Manual'
    $form.Location=New-Object Drawing.Point(-20000,-20000)
    try {
        $hostPanel=New-Object Windows.Forms.Panel
        $hostPanel.Dock='Fill'
        $form.Controls.Add($hostPanel)
        $page=Add-PPHistoryPage $hostPanel
        $form.Show()
        $now=[DateTime]::UtcNow
        $history=New-PPTemperatureHistory
        $gpu=[pscustomobject]@{ Available=$true; TemperatureC=70; UpdatedUtc=$now.AddMinutes(-14).ToString('o') }
        Update-PPTemperatureHistory $history $gpu '0' 0 0 $now.AddMinutes(-14)
        for ($seconds=-830; $seconds -le -120; $seconds+=10) {
            $gpu.TemperatureC=70 + 3 * [Math]::Sin($seconds / 60)
            $gpu.UpdatedUtc=$now.AddSeconds($seconds).ToString('o')
            Update-PPTemperatureHistory $history $gpu '0' 0 0 $now.AddSeconds($seconds)
        }
        $gpu.TemperatureC=83; $gpu.UpdatedUtc=$now.AddMinutes(-1).ToString('o')
        Update-PPTemperatureHistory $history $gpu '0' 1 0 $now.AddMinutes(-1)
        $gpu.Available=$false; $gpu.UpdatedUtc=$now.AddSeconds(-40).ToString('o')
        Update-PPTemperatureHistory $history $gpu '0' 1 0 $now.AddSeconds(-40)
        $gpu.Available=$true; $gpu.TemperatureC=72; $gpu.UpdatedUtc=$now.AddSeconds(-10).ToString('o')
        Update-PPTemperatureHistory $history $gpu '0' 1 1 $now.AddSeconds(-10)
        $heat=New-PPThermalState
        $heat.PeakTemperatureC=83; $heat.TotalCoolingSeconds=50; $heat.CompletedCooldowns=1
        Update-PPHistoryPage $page $history $gpu 82 $now -ThermalState $heat
        Assert-True ($page.Insights.Text -match 'Peak 83.*Cooling 00:00:50.*Average 00:00:50')
        Assert-True ($page.Chart.Series['Heat stops'].Points.Count -eq 1 -and $page.Chart.Series['Heat restarts'].Points.Count -eq 1)
        Assert-True ($page.Chart.Series['Cutoff'].LegendText -match '82' -and $page.Chart.Series['Resume'].LegendText -match '72')
        Assert-True (@($page.Chart.Series['Temperature'].Points | Where-Object { $_.IsEmpty }).Count -gt 0)
        $point=$page.Chart.Series['Temperature'].Points[0]
        $readyText=$page.Freshness.Text
        Update-PPHistoryPage $page $history $gpu 82 $now.AddSeconds(1) -ThermalState $heat
        Assert-True ([object]::ReferenceEquals($point,$page.Chart.Series['Temperature'].Points[0])) 'Unchanged samples must not rebuild the chart every second.'
        Assert-True ($page.Freshness.Text -eq $readyText -and $readyText -match 'Ready') 'GPU readiness should not tick with sample age.'
        $before=$page.Chart.Width
        foreach ($size in @((New-Object Drawing.Size(588,482)),(New-Object Drawing.Size(900,700)))) {
            $form.ClientSize=$size
            [Windows.Forms.Application]::DoEvents()
            $bitmap=New-Object Drawing.Bitmap($form.ClientSize.Width,$form.ClientSize.Height)
            try {
                $hostPanel.DrawToBitmap($bitmap,$hostPanel.ClientRectangle)
                $bitmap.Save((Join-Path $testRoot ('.test-output\temperature-history-'+$size.Width+'.png')))
            } finally { $bitmap.Dispose() }
        }
        Assert-True ($page.Chart.Width -gt $before)
        Update-PPHistoryPage $page $history $gpu 82 $now.AddSeconds(16)
        Assert-True ($page.Freshness.Text -match 'Stale')
    } finally { $form.Dispose() }
}

Test-Case 'Tray mini-dashboard renders fresh metrics and hides stale or partial readings' {
    $icon=New-Object Drawing.Icon((Join-Path $root 'Assets\PearlPilot.ico'))
    $tray=New-PPTrayPopup $icon
    try {
        $now=[DateTime]::UtcNow
        $backend=[pscustomobject]@{ State='MINING'; UpdatedUtc=$now.ToString('o'); Telemetry=[pscustomobject]@{ Hashrate=400e12 } }
        $gpu=[pscustomobject]@{ Available=$true; TemperatureC=80; UpdatedUtc=$now.ToString('o'); Gpus=@(
            [pscustomobject]@{ PowerWatts=100 },[pscustomobject]@{ PowerWatts=150 }) }
        $heat=New-PPThermalState
        $heat.Warning='NearLimit'
        Update-PPTrayDashboard $tray $backend $gpu $heat $now
        Assert-True ($tray.Metrics.Hashrate.Text -eq '400.0 TH/s' -and $tray.Metrics.Temperature.Text -eq '80 °C')
        Assert-True ($tray.Metrics.Power.Text -eq '250 W' -and $tray.Metrics.Efficiency.Text -eq '1.60 TH/s/W')
        Assert-True ($tray.Metrics.Temperature.ForeColor -eq $script:menuColors.Warning)
        $header=$tray.Status.Parent
        foreach ($metric in $tray.Metrics.Values) {
            Assert-True ($header.ClientRectangle.Contains($metric.Bounds)) 'A tray metric is clipped.'
        }
        $tray.Status.Text='Mining'; $tray.Detail.Text='Current selected GPU readings'
        $bitmap=New-Object Drawing.Bitmap($header.Width,$header.Height)
        try {
            $header.DrawToBitmap($bitmap,$header.ClientRectangle)
            $bitmap.Save((Join-Path $testRoot '.test-output\tray-dashboard.png'))
        } finally { $bitmap.Dispose() }
        Update-PPTrayDashboard $tray $backend $gpu $heat $now.AddSeconds(16)
        foreach ($metric in $tray.Metrics.Values) { Assert-True ($metric.Text -eq '—') }
        $backend.State='PAUSED'
        Update-PPTrayDashboard $tray $backend $gpu $heat $now
        Assert-True ($tray.Metrics.Hashrate.Text -eq '—' -and $tray.Metrics.Efficiency.Text -eq '—' -and $tray.Metrics.Power.Text -eq '250 W')
        $gpu.Gpus[1].PowerWatts=$null
        Update-PPTrayDashboard $tray $backend $gpu $heat $now
        Assert-True ($tray.Metrics.Power.Text -eq '—')
        $gpu.Gpus[0].PowerWatts=0; $gpu.Gpus[1].PowerWatts=0
        Update-PPTrayDashboard $tray $backend $gpu $heat $now
        Assert-True ($tray.Metrics.Power.Text -eq '0 W' -and $tray.Metrics.Efficiency.Text -eq '—')
    } finally { $tray.Menu.Dispose(); $icon.Dispose() }
}

Test-Case 'History and Logs use an explicit section switch with balanced maintenance actions' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\activity-'+[guid]::NewGuid().ToString('N')))
    function Publish-PPIntent { throw 'UI tests must not send mining intents.' }
    function Show-PPTrayError { param($Action,$Exception) throw $Exception }
    $form=New-Object Windows.Forms.Form
    $form.ClientSize=New-Object Drawing.Size(748,616)
    $form.BackColor=$script:menuColors.Canvas
    $form.ShowInTaskbar=$false; $form.StartPosition='Manual'
    $form.Location=New-Object Drawing.Point(-20000,-20000)
    try {
        $activity=Add-PPActivityPage $form 'test-panel'
        $form.Show(); [Windows.Forms.Application]::DoEvents()
        Assert-True ($activity.Section -eq 'Logs' -and $activity.Panels.Logs.Visible)
        Assert-False $activity.Panels.Tools.Visible
        $activity.Buttons.Logs.PerformClick()
        Assert-True $activity.Panels.Logs.Visible
        $activity.Buttons.Tools.PerformClick()
        Assert-True ($activity.Panels.Tools.Visible -and -not $activity.Panels.Logs.Visible)
        $buttons=@(Get-TestMenuControls $activity.Panels.Tools | Where-Object { $_ -is [Windows.Forms.Button] })
        Assert-True ($buttons.Count -eq 5)
        Assert-True (@($buttons | Select-Object -ExpandProperty Top -Unique).Count -eq 1) 'Maintenance actions must occupy one balanced row.'
        Assert-False (@($buttons | Where-Object { $_.Text -in @('Update','Check for updates') }).Count -gt 0)
        foreach ($section in @('Logs','Tools')) {
            Set-PPActivitySection $activity $section
            [Windows.Forms.Application]::DoEvents()
            $bitmap=New-Object Drawing.Bitmap($form.ClientSize.Width,$form.ClientSize.Height)
            try {
                $form.Controls[0].DrawToBitmap($bitmap,$form.ClientRectangle)
                $bitmap.Save((Join-Path $testRoot ('.test-output\activity-'+$section+'.png')))
            } finally { $bitmap.Dispose() }
        }
    } finally {
        $form.Dispose()
        $absolute=[IO.Path]::GetFullPath($dataRoot)
        if ($absolute.StartsWith([IO.Path]::GetFullPath((Join-Path $testRoot '.test-output'))+[IO.Path]::DirectorySeparatorChar)) { Remove-Item -LiteralPath $absolute -Recurse -Force }
    }
}
