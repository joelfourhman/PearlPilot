function New-PPTrayPopup {
    param($Icon)
    $colors = $script:menuColors
    $menu = New-Object Windows.Forms.ContextMenuStrip
    $menu.ShowImageMargin = $false
    $menu.ShowCheckMargin = $false
    $menu.BackColor = $colors.Surface
    $menu.Padding = New-Object Windows.Forms.Padding(0,0,0,4)

    $renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer
    $renderer.RoundedEdges = $false
    $renderer.Add_RenderMenuItemBackground({
        param($sender,$eventArgs)
        $color = if ($eventArgs.Item.Selected) { $colors.AccentSoft } else { $colors.Surface }
        $brush = New-Object Drawing.SolidBrush($color)
        try {
            $eventArgs.Graphics.FillRectangle($brush,0,0,$eventArgs.Item.Width,$eventArgs.Item.Height)
        } finally { $brush.Dispose() }
    }.GetNewClosure())
    $menu.Renderer = $renderer

    $header = New-Object Windows.Forms.Panel
    $header.Size = New-Object Drawing.Size(268,205)
    $header.BackColor = $colors.Rail
    $mark = New-Object Windows.Forms.PictureBox
    $mark.Image = $Icon.ToBitmap()
    $mark.SizeMode = 'Zoom'
    $mark.SetBounds(5,11,29,29)
    $header.Controls.Add($mark)
    $menu.Add_Disposed({ $mark.Image.Dispose() }.GetNewClosure())
    $brand = New-PPMenuLabel 'PearlPilot' 12 'RailText' -Bold
    $brand.SetBounds(44,13,214,24)
    $header.Controls.Add($brand)
    $status = New-PPMenuLabel 'Starting' 10 'RailText' -Bold
    $status.SetBounds(6,45,248,20)
    $status.AutoEllipsis = $true
    $header.Controls.Add($status)
    $detail = New-PPMenuLabel '' 9 'RailMuted'
    $detail.SetBounds(6,66,248,18)
    $detail.AutoEllipsis = $true
    $header.Controls.Add($detail)
    $metrics = @{}
    $index = 0
    foreach ($entry in @(@('Hashrate','HASHRATE'),@('Temperature','GPU TEMPERATURE'),@('Power','SELECTED GPU POWER'),@('Efficiency','EFFICIENCY'))) {
        $left = 8 + ($index % 2) * 130
        $top = 99 + [int][Math]::Floor($index / 2) * 51
        $caption = New-PPMenuLabel $entry[1] 8 'RailMuted' -Bold
        $caption.SetBounds($left,$top,124,18)
        $header.Controls.Add($caption)
        $value = New-PPMenuLabel '—' 12 'RailText' -Bold
        $value.SetBounds($left,($top + 18),124,27)
        $value.AutoEllipsis=$true
        $header.Controls.Add($value)
        $metrics[$entry[0]]=$value
        $index++
    }
    $hostItem = New-Object Windows.Forms.ToolStripControlHost($header)
    $hostItem.AutoSize = $false
    $hostItem.Size = $header.Size
    $hostItem.Margin = New-Object Windows.Forms.Padding(0,0,0,4)
    [void]$menu.Items.Add($hostItem)
    $renderer.Add_RenderToolStripBackground({
        param($sender,$eventArgs)
        $background = New-Object Drawing.SolidBrush($colors.Surface)
        $brush = New-Object Drawing.SolidBrush($colors.Rail)
        try {
            $eventArgs.Graphics.FillRectangle($background,$eventArgs.AffectedBounds)
            $eventArgs.Graphics.FillRectangle($brush,1,1,$eventArgs.ToolStrip.Width-2,$header.Height+1)
        } finally { $background.Dispose(); $brush.Dispose() }
    }.GetNewClosure())
    $renderer.Add_RenderToolStripBorder({
        param($sender,$eventArgs)
        $pen = New-Object Drawing.Pen($colors.Border)
        try { $eventArgs.Graphics.DrawRectangle($pen,0,0,$eventArgs.ToolStrip.Width-1,$eventArgs.ToolStrip.Height-1) }
        finally { $pen.Dispose() }
    }.GetNewClosure())
    $renderer.Add_RenderSeparator({
        param($sender,$eventArgs)
        $pen = New-Object Drawing.Pen($colors.Border)
        $line = [int]($eventArgs.Item.Height / 2)
        try { $eventArgs.Graphics.DrawLine($pen,12,$line,$eventArgs.Item.Width-12,$line) }
        finally { $pen.Dispose() }
    }.GetNewClosure())
    [pscustomobject]@{ Menu=$menu; Status=$status; Detail=$detail; Metrics=$metrics }
}

function Update-PPTrayDashboard {
    param($Tray, $Snapshot, $Gpu, $ThermalState, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $minerFresh = (Get-PPTelemetryFreshness $Snapshot $NowUtc).Fresh
    $gpuFresh = (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh -and (Get-PPOption $Gpu 'Available' $false)
    $rate = if ($minerFresh -and (Get-PPOption $Snapshot 'State') -eq 'MINING') { Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate' } else { $null }
    $temperature = if ($gpuFresh) { Get-PPOption $Gpu 'TemperatureC' } else { $null }
    $power = Get-PPGpuPower $Gpu $NowUtc
    $efficiency = Get-PPPowerEfficiency $Snapshot $Gpu $NowUtc
    Set-PPMenuText $Tray.Metrics.Hashrate $(if ($null -ne $rate) { '{0:N1} TH/s' -f ($rate / 1e12) } else { '—' })
    Set-PPMenuText $Tray.Metrics.Temperature $(if ($null -ne $temperature) { '{0:N0} °C' -f $temperature } else { '—' })
    Set-PPMenuText $Tray.Metrics.Power $(if ($null -ne $power) { '{0:N0} W' -f $power } else { '—' })
    Set-PPMenuText $Tray.Metrics.Efficiency $(if ($efficiency) { '{0:N2} TH/s/W' -f ($efficiency.HashesPerWatt / 1e12) } else { '—' })
    $Tray.Metrics.Hashrate.ForeColor=$script:menuColors[$(if ($null -ne $rate) { 'Accent' } else { 'RailMuted' })]
    $Tray.Metrics.Temperature.ForeColor=$script:menuColors[$(if ($gpuFresh -and (Get-PPOption $ThermalState 'Warning') -in @('Cooling','NearLimit')) { 'Warning' } elseif ($gpuFresh) { 'RailText' } else { 'RailMuted' })]
}

function Add-PPTrayAction {
    param($Menu, [string]$Text, [switch]$Primary)
    $item = New-Object Windows.Forms.ToolStripMenuItem($Text)
    $item.AutoSize = $false
    $item.Size = New-Object Drawing.Size(268,32)
    $item.Padding = New-Object Windows.Forms.Padding(13,0,8,0)
    $family = if ($Primary) { 'Segoe UI Semibold' } else { 'Segoe UI' }
    $item.Font = New-Object Drawing.Font($family,10)
    $item.ForeColor = if ($Primary) { $script:menuColors.Accent } else { $script:menuColors.Text }
    [void]$Menu.Items.Add($item)
    $item
}

function Get-PPRecoveryDetail {
    param($Snapshot, [DateTime]$NowUtc=[DateTime]::UtcNow)
    $state=Get-PPOption $Snapshot 'State'
    if ($state -notin @('RECOVERING','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')) {return ''}
    $message=Get-PPOption $Snapshot 'Error' ''
    if (Test-PPPowerPermissionRequired $message) {return 'Power limit needs administrator access'}
    $reason=if ($state -eq 'DOCKER_UNAVAILABLE') {'Docker offline'}
        elseif ($state -eq 'GPU_UNAVAILABLE') {'GPU offline'}
        elseif ($message -match 'No such image') {'Image missing'}
        elseif ($message -match 'restoration failed') {'Power restore failed'}
        elseif ($message -match 'power') {'Power limit failed'}
        elseif ($message -match 'pool connectivity') {'Pool or work stalled'}
        elseif ($message -match 'exited unexpectedly') {'Miner exited'}
        elseif ($message -match 'already running') {'Miner already active'}
        else {'Controller error'}
    $failures=[int](Get-PPOption $Snapshot 'Failures' 0)
    if ($state -eq 'ERROR' -or ($failures -ge 6 -and $state -ne 'DOCKER_UNAVAILABLE')) {
        return "$reason · retry manually"
    }
    $next=[DateTime]::MinValue
    if ($failures -gt 0 -and [DateTime]::TryParse((Get-PPOption $Snapshot 'NextAttemptUtc' ''),[ref]$next)) {
        $seconds=[Math]::Ceiling(($next.ToUniversalTime()-$NowUtc).TotalSeconds)
        if ($seconds -gt 0) {return "$reason · retry in ${seconds}s"}
        return "$reason · retrying"
    }
    if ($state -eq 'RECOVERING' -and -not $message) {return 'Waiting for pool or hashrate'}
    $reason
}

function Get-PPTrayStatus {
    param($Snapshot, [string]$Policy, $Temperature, [bool]$WorkerExited)
    $state = Get-PPOption $Snapshot 'State'
    $title = switch ($state) {
        'MINING' { 'Mining' }
        'STARTING' { 'Starting miner' }
        'STOPPING' { 'Stopping miner' }
        'PAUSED' { if ($Policy -eq 'Idle') { 'Ready to mine' } else { 'Mining paused' } }
        'STOPPED' { 'Mining stopped' }
        'UPDATING' {
            if ($Snapshot.Operation -eq 'Install') { 'Updating WildRig' } else { 'Backend busy' }
        }
        'RECOVERING' { 'Recovering miner' }
        'NOT_CONFIGURED' { 'Backend setup needed' }
        'DOCKER_UNAVAILABLE' { 'Docker unavailable' }
        'GPU_UNAVAILABLE' { 'GPU unavailable' }
        'ERROR' { 'Backend needs attention' }
        default { if ($WorkerExited) { 'Controller offline' } else { 'Connecting to controller' } }
    }
    $hint = switch ($Policy) {
        'Idle' { 'Windows is unlocked' }
        'Disabled' { 'Automatic mining is off' }
        'Backend panel open' { 'Backend is open' }
        'Settings open' { 'Settings is open' }
        'Gaming / configured GPU application active' { 'GPU application active' }
        default { $Policy }
    }
    $recovery=Get-PPRecoveryDetail $Snapshot
    if ($recovery) {$hint=$recovery}
    if (Test-PPPowerPermissionRequired (Get-PPOption $Snapshot 'Error' '')) {$title='GPU power needs permission';$hint='Tray: Restart as administrator'}
    if ($WorkerExited) { $hint = 'Tray: Retry mining controller' }
    $rate = Get-PPOption (Get-PPOption $Snapshot 'Telemetry') 'Hashrate'
    if ($state -eq 'MINING' -and $null -ne $rate) { $hint = '{0:N1} TH/s' -f ($rate / 1e12) }
    $parts = @($hint)
    if ($null -ne $Temperature -and -not $recovery) { $parts += '{0:N0} °C' -f $Temperature }
    $issue = $WorkerExited -or $state -in @('RECOVERING','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE','NOT_CONFIGURED') -or
        [bool](Get-PPOption $Snapshot 'Error')
    [pscustomobject]@{ Title=$title; Detail=($parts -join '  ·  '); Mining=($state -eq 'MINING'); HasIssue=$issue;
        CanRetry=($WorkerExited -or $state -in @('RECOVERING','ERROR','DOCKER_UNAVAILABLE','GPU_UNAVAILABLE')) }
}
