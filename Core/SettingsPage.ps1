function Add-PPSettingsPage {
    param($Form, $Page, [switch]$Setup)
    $config = $script:configuration
    $launchRoot = $appRoot
    $stopMiner = ${function:Stop-PPManagedMiner}
    $grid = New-PPMenuGrid 1 @(85,0,53)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $heading = if ($Setup) {
        New-PPMenuHeading 'FIRST-RUN SETUP' 'Set up PearlPilot' 'Add your public payout address to get started.'
    } else {
        New-PPMenuHeading 'PREFERENCES' 'Mining settings' 'Manage your payout, mining policy, and WildRig preferences.'
    }
    $grid.Controls.Add($heading,0,0)

    $scroll = New-Object Windows.Forms.Panel
    $scroll.Dock = 'Fill'
    $scroll.Margin = New-Object Windows.Forms.Padding(0)
    $scroll.AutoScroll = $true
    $grid.Controls.Add($scroll,0,1)
    $columns = New-PPMenuGrid 2 @(0)
    $columns.Dock = 'Top'
    $columns.Height = 468
    $scroll.Controls.Add($columns)
    $left = New-PPMenuGrid 1 @(204,264)
    $right = New-PPMenuGrid 1 @(302,166)
    $left.Margin = New-Object Windows.Forms.Padding(0,0,5,0)
    $right.Margin = New-Object Windows.Forms.Padding(5,0,0,0)
    $columns.Controls.Add($left,0,0)
    $columns.Controls.Add($right,1,0)

    $groups = @(
        @{ Title='Payout & pool'; Column=$left; Row=0; Fields=@(
            @('Wallet','Public PRL wallet'), @('PoolUrl','Pool endpoint'), @('WorkerName','Worker name')
        ) },
        @{ Title='WildRig'; Column=$left; Row=1; Help='Power limit applies only while mining; original limit is restored on stop.'; Fields=@(
            @('PearlHashKernel','PearlHash kernel (blank for auto)'),
            @('GpuIntensity','Intensity (blank for auto)'),
            @('MiningPowerLimitWatts','GPU power limit (watts; blank to disable)')
        ) },
        @{ Title='Mining policy'; Column=$right; Row=0; Fields=@(
            @('GpuList','GPU index'), @('LockDelayMinutes','Start after lock (minutes)'),
            @('IdleMinutes','Unlocked idle minutes (0 to disable)'),
            @('TemperatureLimitC','Stop temperature (°C)'), @('GamingProcesses','Pause for processes (comma-separated)')
        ) }
    )
    $fields = @{}
    $fieldValues = @()
    foreach ($group in $groups) {
        $cardRows=if ($group.ContainsKey('Help')) {@(30,0,30)} else {@(30,0)}
        $card = New-PPMenuGrid 1 $cardRows
        $card.BackColor = $script:menuColors.Surface
        $card.Padding = New-Object Windows.Forms.Padding(14,10,14,10)
        $card.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
        if ($group.Title -eq 'WildRig') {$card.Margin=New-Object Windows.Forms.Padding(0)}
        $title = New-PPMenuLabel $group.Title 12 'Text' -Bold
        $title.Dock = 'Fill'
        $card.Controls.Add($title,0,0)
        $fieldGrid = New-PPMenuGrid 1 (@(49) * $group.Fields.Count)
        $card.Controls.Add($fieldGrid,0,1)
        $row = 0
        foreach ($entry in $group.Fields) {
            $fieldValues += ,$entry
            $field = New-PPMenuGrid 1 @(19,27)
            $label = New-PPMenuLabel $entry[1] 9 'Muted'
            $label.Dock = 'Fill'
            $box = New-Object Windows.Forms.TextBox
            $box.Text = [string]$config.($entry[0])
            $box.AccessibleName = $entry[1]
            $box.Dock = 'Top'
            $box.Margin = New-Object Windows.Forms.Padding(0)
            $box.BackColor = $script:menuColors.Input
            $box.ForeColor = $script:menuColors.Text
            $box.BorderStyle = 'FixedSingle'
            $field.Controls.Add($label,0,0)
            $field.Controls.Add($box,0,1)
            $fieldGrid.Controls.Add($field,0,$row++)
            $fields[$entry[0]] = $box
        }
        if ($group.ContainsKey('Help')) {
            $help=New-PPMenuLabel $group.Help 9 'Muted'
            $help.Dock='Fill'
            $card.Controls.Add($help,0,2)
        }
        $group.Column.Controls.Add($card,0,$group.Row)
    }

    $behavior = New-PPMenuGrid 1 @(29,29,29,29,0)
    $behavior.BackColor = $script:menuColors.Surface
    $behavior.Padding = New-Object Windows.Forms.Padding(14,10,14,10)
    $behavior.Margin = New-Object Windows.Forms.Padding(0)
    $behaviorTitle = New-PPMenuLabel 'Automation' 12 'Text' -Bold
    $behaviorTitle.Dock = 'Fill'
    $behavior.Controls.Add($behaviorTitle,0,0)
    $automatic = New-Object Windows.Forms.CheckBox
    $automatic.Text = 'Mine automatically when locked'
    $automatic.Checked = [bool]$config.AutomaticMining
    $startup = New-Object Windows.Forms.CheckBox
    $startup.Text = 'Start PearlPilot when I sign in'
    $startup.Checked = [bool]$config.StartWithWindows
    $updates = New-Object Windows.Forms.CheckBox
    $updates.Text = 'Auto-update WildRig when idle'
    $updates.Checked = [bool]$config.AutomaticUpdates
    foreach ($box in @($automatic,$startup,$updates)) {
        $box.Dock = 'Fill'
        $box.Margin = New-Object Windows.Forms.Padding(0)
        $box.FlatStyle = 'Flat'
        $box.FlatAppearance.BorderColor = $script:menuColors.Border
        $box.FlatAppearance.CheckedBackColor = $script:menuColors.AccentSoft
    }
    $behavior.Controls.Add($automatic,0,1)
    $behavior.Controls.Add($startup,0,2)
    $behavior.Controls.Add($updates,0,3)
    $note = New-PPMenuLabel 'Mining requires NVIDIA temperature data.' 9 'Muted'
    $note.Dock = 'Fill'
    $behavior.Controls.Add($note,0,4)
    $right.Controls.Add($behavior,0,1)

    $footer = New-PPMenuGrid 2 @(0)
    $footer.Padding = New-Object Windows.Forms.Padding(0,10,0,0)
    $footer.ColumnStyles[1].SizeType = 'Absolute'
    $footer.ColumnStyles[1].Width = 144
    $message = if ($Setup) { 'Your public payout address is enough to get started.' } else { 'Mining pauses while this page is open.' }
    $footerNote = New-PPMenuLabel $message 9 'Muted'
    $footerNote.Dock = 'Fill'
    $footerNote.TextAlign = 'MiddleLeft'
    $footer.Controls.Add($footerNote,0,0)
    $save = New-PPMenuButton 'Save settings' -Primary
    $save.Dock = 'Fill'
    $save.Margin = New-Object Windows.Forms.Padding(0,2,0,2)
    $save.Add_Click({
        try {
            $candidate = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            foreach ($entry in $fieldValues) {
                $name = $entry[0]
                $value = $fields[$name].Text.Trim()
                if ($name -in @('LockDelayMinutes','TemperatureLimitC','IdleMinutes')) {
                    $number = 0
                    if (-not [int]::TryParse($value,[ref]$number)) { throw ($entry[1]+' must be a whole number.') }
                    $candidate.$name = $number
                } else { $candidate.$name = $value }
            }
            $candidate.Configured = $true
            $candidate.AutomaticMining = $automatic.Checked
            if ($candidate.AutomaticMining -and -not $config.AutomaticMining) {$candidate.UserStopped=$false}
            $candidate.AutomaticUpdates = $updates.Checked
            $candidate.StartWithWindows = $startup.Checked
            $candidate.Backend = 'Docker'
            $validation = Test-PPConfiguration -Configuration $candidate
            if (-not $validation.Valid) { throw ($validation.Errors -join "`n") }
            if (-not $Setup) { & $stopMiner -Reason 'Saving settings' }
            Save-PPConfiguration -Configuration $candidate
            if ($candidate.StartWithWindows) { Enable-PPStartup -AppRoot $launchRoot } else { Disable-PPStartup }
            foreach ($property in $candidate.PSObject.Properties) {
                $config | Add-Member NoteProperty $property.Name $property.Value -Force
            }
            $Form.Tag = $true
            $Form.Close()
        } catch {
            [void][Windows.Forms.MessageBox]::Show($Form,$_.Exception.Message,'Cannot save settings','OK','Error')
        }
    }.GetNewClosure())
    $footer.Controls.Add($save,1,0)
    $grid.Controls.Add($footer,0,2)
}

function Set-PPMenuPowerLimitField {
    param($Control,[double]$Watts)
    if (-not $Control) {return}
    foreach($child in $Control.Controls) {
        if ($child -is [Windows.Forms.TextBox] -and $child.AccessibleName -eq 'GPU power limit (watts; blank to disable)') {$child.Text=$Watts.ToString('0.###',[Globalization.CultureInfo]::InvariantCulture)}
        Set-PPMenuPowerLimitField $child $Watts
    }
}
