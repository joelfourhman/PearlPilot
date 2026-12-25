# Diagnostic exports use isolated worker snapshots, never user data or live probes.
Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $root 'Core\Menu.ps1')

Test-Case 'Diagnostic exports retain useful checks while omitting personal data and arbitrary fields' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\diagnostics-'+[guid]::NewGuid().ToString('N')))
    $private='prl1'+('q'*32)+' C:\private\example GPU-abcdef-012345 user@example.test'
    $snapshot=[pscustomobject]@{
        State='DOCKER_UNAVAILABLE'; UpdatedUtc=[DateTime]::UtcNow.ToString('o')
        Desired=$false; Cooling=$true; TelemetryAvailable=$true
        Installed=@{Version='0.51.9';Image=$private;Help=$private;GpuValidated=$true;MiningValidated=$false}
        Available=@{Version=("0.52.0"+[Environment]::NewLine+$private)}
        Telemetry=@{PoolConnected=$false;ContainerRunning=$true;RecentErrors=@($private)}
        Configuration=@{Wallet=$private}; PolicyStatus=$private; PowerStatus=$private; Error=$private
        Diagnostics=@{Checks=@(@{Check='Docker Engine';Ready=$false;Detail=$private},@{Check=$private;Ready=$true})}
    }
    $path=Join-Path $dataRoot 'Runtime\backend-status.json'
    Write-PPJson $path $snapshot
    $report=Export-PPDiagnostics -DataRoot $dataRoot
    Assert-True ((Split-Path -Parent $report) -eq (Join-Path $dataRoot 'Logs'))
    $text=Get-Content -LiteralPath $report -Raw
    Assert-True ($text -match 'snapshot is current' -and $text -match 'DOCKER_UNAVAILABLE' -and $text -match 'Docker Engine ready  No')
    Assert-True ($text -match '0\.51\.9' -and $text -match 'Mining validation passed  No' -and $text -match 'Cooling down  Yes')
    Assert-False ($text -match 'prl1|private|GPU-abcdef|example\.test|0\.52\.0')
    $snapshot.State=$private
    $snapshot.Desired=$private
    $snapshot.UpdatedUtc=[DateTime]::UtcNow.AddMinutes(-5).ToString('o')
    Write-PPJson $path $snapshot
    $second=Export-PPDiagnostics -DataRoot $dataRoot
    $text=Get-Content -LiteralPath $second -Raw
    Assert-True ($report -ne $second -and $text -match 'snapshot is stale' -and $text -match 'Controller state  Unknown')
    Assert-False ($text -match 'prl1|private|GPU-abcdef|example\.test')
}

Test-Case 'Missing or malformed diagnostics snapshot produces a useful report without raw exceptions' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\diagnostics-'+[guid]::NewGuid().ToString('N')))
    foreach ($malformed in @($false,$true)) {
        if ($malformed) {Set-Content -LiteralPath (Join-Path $dataRoot 'Runtime\backend-status.json') -Value '{malformed sample' -Encoding UTF8}
        $report=Export-PPDiagnostics -DataRoot $dataRoot
        $text=Get-Content -LiteralPath $report -Raw
        Assert-True ($text -match 'snapshot unavailable' -and $text -notmatch 'malformed|backend-status|test-output')
    }
}

Test-Case 'Logs shows an unclipped Export diagnostics action alongside Clear Logs' {
    $dataRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\diagnostics-ui-'+[guid]::NewGuid().ToString('N')))
    $form=New-Object Windows.Forms.Form
    $form.StartPosition='Manual'
    $form.ShowInTaskbar=$false
    $form.Location=New-Object Drawing.Point(-20000,-20000)
    $form.ClientSize=New-Object Drawing.Size(748,420)
    try {
        Add-PPLogsPage $form
        $form.Show()
        $buttons=@(Get-TestMenuControls $form | Where-Object {$_ -is [Windows.Forms.Button]})
        $export=$buttons | Where-Object {$_.Text -eq 'Export diagnostics'}
        $clear=$buttons | Where-Object {$_.Text -eq 'Clear Logs'}
        Assert-True ($export.Visible -and $export.Enabled -and $export.Right -le $clear.Left)
        $size=[Windows.Forms.TextRenderer]::MeasureText($export.Text,$export.Font)
        Assert-True ($size.Width -le $export.ClientSize.Width -and $size.Height -le $export.ClientSize.Height)
    } finally {$form.Dispose()}
}

Test-Case 'Export click selects the new report in Explorer even for a path with spaces' {
    $diagnosticsRoot=Initialize-PPDataRoot (Join-Path $testRoot ('.test-output\report sample '+[guid]::NewGuid().ToString('N')))
    $handler=(Get-Command Add-PPLogsPage).ScriptBlock.Ast.Find({param($node)
        $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
        $node.Expression -is [Management.Automation.Language.VariableExpressionAst] -and
        $node.Expression.VariablePath.UserPath -eq 'export' -and $node.Member.Value -eq 'Add_Click'
    },$true).Arguments[0].Expression.ScriptBlock.GetScriptBlock()
    $showError={param($Action,$Exception) throw $Exception}
    function Start-Process {param($FilePath,$ArgumentList) "$FilePath $ArgumentList"}
    $command=& $handler
    $reports=@(Get-ChildItem -LiteralPath (Join-Path $diagnosticsRoot 'Logs') -File -Filter '*.txt')
    Assert-True ($reports.Count -eq 1 -and $command -eq ('explorer.exe /select,"'+$reports[0].FullName+'"'))
}
