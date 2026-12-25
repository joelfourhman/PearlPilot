function New-PPReadOnlyTable {
    param([string[]]$Headers,[int[]]$Weights)
    $table=New-Object Windows.Forms.DataGridView
    $table.Dock='Fill'; $table.Margin=New-Object Windows.Forms.Padding(0)
    $table.ReadOnly=$true; $table.MultiSelect=$false
    $table.AllowUserToAddRows=$false; $table.AllowUserToDeleteRows=$false
    $table.AllowUserToResizeRows=$false; $table.AllowUserToResizeColumns=$false
    $table.AutoSizeColumnsMode='Fill'; $table.RowHeadersVisible=$false
    $table.SelectionMode='FullRowSelect'; $table.BorderStyle='None'
    $table.EnableHeadersVisualStyles=$false
    $table.ColumnHeadersBorderStyle='None'; $table.CellBorderStyle='SingleHorizontal'
    $table.GridColor=$script:menuColors.Border
    $table.BackgroundColor=$script:menuColors.Surface
    $table.ColumnHeadersHeightSizeMode='DisableResizing'
    $table.ColumnHeadersHeight=32; $table.RowTemplate.Height=34
    foreach ($style in @($table.ColumnHeadersDefaultCellStyle,$table.DefaultCellStyle)) {
        $style.Padding=New-Object Windows.Forms.Padding(10,0,10,0)
        $style.BackColor=$script:menuColors.Surface; $style.ForeColor=$script:menuColors.Text
        $style.SelectionBackColor=$script:menuColors.AccentSoft; $style.SelectionForeColor=$script:menuColors.Accent
    }
    $table.ColumnHeadersDefaultCellStyle.ForeColor=$script:menuColors.Muted
    $table.ColumnHeadersDefaultCellStyle.Font=New-Object Drawing.Font('Segoe UI Semibold',9)
    $table.DefaultCellStyle.Font=New-Object Drawing.Font('Segoe UI',10)
    $table.AlternatingRowsDefaultCellStyle.BackColor=$script:menuColors.Rail
    for ($i=0;$i -lt $Headers.Count;$i++) {
        $column=New-Object Windows.Forms.DataGridViewTextBoxColumn
        $column.HeaderText=$Headers[$i]; $column.SortMode='NotSortable'
        $column.FillWeight=$Weights[$i]
        if ($i -gt 0) {
            $column.DefaultCellStyle.Alignment='MiddleRight'
            $column.HeaderCell.Style.Alignment='MiddleRight'
        }
        [void]$table.Columns.Add($column)
    }
    $table
}

function Add-PPPerformancePage {
    param($Page)
    $grid=New-PPMenuGrid 1 @(36,0,46,0,30)
    $grid.RowStyles[1].Height=38; $grid.RowStyles[3].Height=62
    $Page.Controls.Add($grid)
    $devices=New-PPMenuLabel 'Selected GPUs' 14 'Text' -Bold
    $daily=New-PPMenuLabel 'Daily mining history' 14 'Text' -Bold
    $note=New-PPMenuLabel '' 9 'Muted'
    foreach ($label in @($devices,$daily,$note)) {
        $label.Dock='Fill'; $label.TextAlign='MiddleLeft'; $label.AutoEllipsis=$true
    }
    $gpus=New-PPReadOnlyTable @('GPU','Temperature','Load','Power','Driver') @(39,17,13,15,16)
    $days=New-PPReadOnlyTable @('Date','Mining time','Avg TH/s','GPU kWh','Coverage','Accepted') @(18,17,16,16,16,17)
    $days.Columns[2].DefaultCellStyle.ForeColor=$script:menuColors.Accent
    $grid.Controls.Add($devices,0,0); $grid.Controls.Add($gpus,0,1)
    $grid.Controls.Add($daily,0,2); $grid.Controls.Add($days,0,3); $grid.Controls.Add($note,0,4)
    [pscustomobject]@{Gpus=$gpus;Days=$days;Note=$note;DevicesTitle=$devices;DailyTitle=$daily;Revision=-1;GpuStamp=''}
}

function Update-PPPerformancePage {
    param($Page,$History,$Gpu,[DateTime]$NowUtc=[DateTime]::UtcNow)
    $fresh=(Get-PPOption $Gpu 'Available' $false) -and (Get-PPTelemetryFreshness $Gpu $NowUtc).Fresh
    $stamp=if ($fresh) {$Gpu.UpdatedUtc} else {'unavailable'}
    if ($stamp -ne $Page.GpuStamp) {
        $Page.Gpus.Rows.Clear()
        $Page.DevicesTitle.Text=if ($fresh) {'Selected GPUs'} else {'Selected GPUs · awaiting fresh readings'}
        if ($fresh) {
            foreach ($device in $Gpu.Gpus) {
                $name='GPU {0}   {1}' -f $device.Index,$device.Name
                $temp=if ($null -ne $device.TemperatureC) {'{0:N0} °C' -f $device.TemperatureC} else {'—'}
                $load=if ($null -ne $device.Utilization) {'{0:N0}%' -f $device.Utilization} else {'—'}
                $power=if ($null -ne $device.PowerWatts) {'{0:N0} W' -f $device.PowerWatts} else {'—'}
                [void]$Page.Gpus.Rows.Add([object[]]@($name,$temp,$load,$power,$device.Driver))
            }
        }
        $Page.Gpus.ClearSelection()
        $Page.GpuStamp=$stamp
    }
    if ($History.Warning) {
        $Page.Note.ForeColor=$script:menuColors.Warning; $Page.Note.Text=$History.Warning
    } else {
        $Page.Note.ForeColor=$script:menuColors.Muted
        $Page.Note.Text='Local dates  ·  GPU kWh estimates draw during mining. Coverage shows how much mining time has power readings.'
    }
    if ($Page.Revision -eq $History.Revision) {return}
    $records=@($History.Days.Values | Sort-Object Date -Descending)
    $Page.DailyTitle.Text=if ($records.Count) {'Daily mining history'} else {'Daily mining history · no recorded sessions yet'}
    $Page.Days.RowCount=$records.Count
    for ($i=0;$i -lt $records.Count;$i++) {
        $day=$records[$i]
        $avg=if ($day.Seconds -gt 0) {'{0:N1}' -f ($day.Terahashes/$day.Seconds)} else {'—'}
        $energy=if ($day.PowerSeconds -gt 0) {'{0:N3}' -f ($day.WattSeconds/3600000)} else {'—'}
        $coverage=if ($day.Seconds -gt 0) {'{0:P0}' -f ($day.PowerSeconds/$day.Seconds)} else {'—'}
        $values=@($day.Date,(Format-PPDuration $day.Seconds),$avg,$energy,$coverage,('{0:N0}' -f $day.Accepted))
        $row=$Page.Days.Rows[$i]
        for ($j=0;$j -lt $values.Count;$j++) {
            if ($row.Cells[$j].Value -ne $values[$j]) {$row.Cells[$j].Value=$values[$j]}
        }
    }
    if ($Page.Revision -lt 0) {$Page.Days.ClearSelection()}
    $Page.Revision=$History.Revision
}
