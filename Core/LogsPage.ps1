function Get-PPMenuLogLines {
    param([string[]]$Lines, [string]$ClearedUtc)
    if (-not $ClearedUtc) { return $Lines }
    $cutoff = [DateTimeOffset]::Parse($ClearedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $include = $false
    foreach ($line in $Lines) {
        if ($line -match '^(\d{4}-\d\d-\d\dT\S+)\s') {
            # Docker emits nanoseconds; .NET timestamps have seven decimal places.
            $stamp = $Matches[1] -replace '(\.\d{7})\d+', '$1'
            $at = [DateTimeOffset]::MinValue
            $include = [DateTimeOffset]::TryParse($stamp, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$at) -and $at -gt $cutoff
        }
        if ($include) { $line }
    }
}

function Get-PPMenuLogView {
    param([string]$Path)
    $cleared = [pscustomobject]@{}
    if (Test-Path -LiteralPath $Path) {
        try {
            $saved = Read-PPJson $Path
            foreach ($name in @('PearlPilot.log','WildRig-Docker.log')) {
                $value = Get-PPOption $saved $name
                $at = [DateTimeOffset]::MinValue
                if ($value -is [string] -and [DateTimeOffset]::TryParse($value,[Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None,[ref]$at)) {
                    $cleared | Add-Member NoteProperty $name ($at.ToString('o'))
                }
            }
        } catch {
            # View preferences must never prevent opening the menu. The next
            # successful clear atomically replaces unreadable view state.
        }
    }
    [pscustomobject]@{ Cleared=$cleared; Source='' }
}

function Clear-PPMenuLogView {
    param($View, [string]$Name, [string]$Path, [DateTimeOffset]$Now=[DateTimeOffset]::UtcNow)
    $candidate = $View.Cleared.PSObject.Copy()
    $candidate | Add-Member NoteProperty $Name ($Now.ToString('o')) -Force
    Write-PPJson $Path $candidate
    $View.Cleared = $candidate
}

function Set-PPMenuLogText {
    param($Control, [string]$Text, [bool]$Reset=$false)
    if ($Control.Text -ceq $Text) { return }
    if (-not ('PearlPilot.LogViewport' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
namespace PearlPilot {
    public static class LogViewport {
        [StructLayout(LayoutKind.Sequential)]
        private struct ScrollInfo {
            public int Size, Mask, Min, Max, Page, Position, Track;
        }
        [DllImport("user32.dll")]
        private static extern bool GetScrollInfo(IntPtr window, int bar, ref ScrollInfo info);
        [DllImport("user32.dll")]
        private static extern int GetScrollPos(IntPtr window, int bar);
        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
        private static int FirstLine(TextBox box) {
            return (int)SendMessage(box.Handle, 0xCE, IntPtr.Zero, IntPtr.Zero);
        }
        public static void SetText(TextBox box, string text, bool reset) {
            var info = new ScrollInfo { Size = Marshal.SizeOf(typeof(ScrollInfo)), Mask = 7 };
            bool follow = reset || box.TextLength == 0 ||
                (!GetScrollInfo(box.Handle, 1, ref info) || info.Position >= info.Max - Math.Max(1, info.Page) + 1);
            follow = reset || (follow && box.SelectionLength == 0);
            int first = FirstLine(box), horizontal = GetScrollPos(box.Handle, 0);
            int selection = box.SelectionStart, length = box.SelectionLength;
            string[] oldLines = box.Lines;
            box.Text = text;
            if (follow) {
                box.Select(box.TextLength, 0);
                box.ScrollToCaret();
                return;
            }
            // Tail reads can drop lines at the front. Match the retained suffix
            // to the new prefix so the same visible entry stays in place.
            string[] newLines = box.Lines;
            int removed = 0;
            for (int start = 0; start < oldLines.Length; start++) {
                int count = oldLines.Length - start;
                if (count > newLines.Length) continue;
                bool match = true;
                for (int i = 0; i < count; i++) {
                    if (oldLines[start + i] != newLines[i]) { match = false; break; }
                }
                if (match) { removed = start; break; }
            }
            int removedChars = 0;
            for (int i = 0; i < removed; i++) removedChars += oldLines[i].Length + 2;
            selection = Math.Max(0, Math.Min(box.TextLength, selection - removedChars));
            box.Select(selection, Math.Min(length, box.TextLength - selection));
            SendMessage(box.Handle, 0xB6, (IntPtr)(horizontal - GetScrollPos(box.Handle, 0)),
                (IntPtr)(Math.Max(0, first - removed) - FirstLine(box)));
        }
    }
}
'@
    }
    [PearlPilot.LogViewport]::SetText($Control,$Text,$Reset)
}

function Add-PPLogsPage {
    param($Page)
    $grid = New-PPMenuGrid 1 @(85,49,0)
    $grid.RowStyles[0].SizeType = 'AutoSize'
    $Page.Controls.Add($grid)
    $header = New-PPMenuGrid 3 @(0)
    $header.AutoSize = $true
    $header.RowStyles[0].SizeType = 'AutoSize'
    $header.ColumnStyles[1].SizeType = 'Absolute'
    $header.ColumnStyles[1].Width = 174
    $header.ColumnStyles[2].SizeType = 'Absolute'
    $header.ColumnStyles[2].Width = 112
    $header.Controls.Add((New-PPMenuHeading '' 'Logs' 'Recent controller and miner messages'),0,0)
    $export = New-PPMenuButton 'Export diagnostics'
    $export.Anchor = 'Top,Right'
    $export.Width = 166
    $export.Margin = New-Object Windows.Forms.Padding(8,0,0,0)
    $header.Controls.Add($export,1,0)
    $clear = New-PPMenuButton 'Clear Logs'
    $clear.Anchor = 'Top,Right'
    $clear.Width = 104
    $clear.Margin = New-Object Windows.Forms.Padding(8,0,0,0)
    $header.Controls.Add($clear,2,0)
    $grid.Controls.Add($header,0,0)
    $tools = New-PPMenuGrid 3 @(0)
    $tools.Margin = New-Object Windows.Forms.Padding(0,0,0,10)
    $tools.ColumnStyles[1].SizeType = 'Absolute'
    $tools.ColumnStyles[1].Width = 104
    $tools.ColumnStyles[2].SizeType = 'Absolute'
    $tools.ColumnStyles[2].Width = 134
    $choice = New-Object Windows.Forms.ComboBox
    $choice.DropDownStyle = 'DropDownList'
    $choice.FlatStyle = 'Flat'
    $choice.BackColor = $script:menuColors.Input
    $choice.ForeColor = $script:menuColors.Text
    $choice.AccessibleName = 'Log file'
    $choice.Anchor = 'Left,Right'
    $choice.Margin = New-Object Windows.Forms.Padding(0,0,10,0)
    $choice.Items.AddRange(@('PearlPilot.log','WildRig-Docker.log'))
    $choice.SelectedIndex = 0
    $tools.Controls.Add($choice,0,0)
    $refresh = New-PPMenuButton 'Refresh'
    $refresh.Dock = 'Fill'
    $refresh.Margin = New-Object Windows.Forms.Padding(0,0,8,0)
    $tools.Controls.Add($refresh,1,0)
    $open = New-PPMenuButton 'Open log folder'
    $open.Dock = 'Fill'
    $open.Margin = New-Object Windows.Forms.Padding(0)
    $tools.Controls.Add($open,2,0)
    $grid.Controls.Add($tools,0,1)

    $console = New-Object Windows.Forms.Panel
    $console.Dock = 'Fill'
    $console.Margin = New-Object Windows.Forms.Padding(0)
    $console.Padding = New-Object Windows.Forms.Padding(13)
    $console.BackColor = $script:menuColors.Console
    $text = New-PPMenuTextBox -Console
    $console.Controls.Add($text)
    $grid.Controls.Add($console,0,2)

    $logRoot = Join-Path $dataRoot 'Logs'
    $viewPath = Join-Path $dataRoot 'Runtime\log-view.json'
    $view = Get-PPMenuLogView $viewPath
    $showError = ${function:Show-PPTrayError}
    $readLog = {
        $file = Join-Path $logRoot ([string]$choice.SelectedItem)
        try {
            if (Test-Path -LiteralPath $file) {
                $lines = @(Get-Content -LiteralPath $file -Tail 150 -ErrorAction Stop)
                $cleared = Get-PPOption $view.Cleared ([string]$choice.SelectedItem)
                $content = @(Get-PPMenuLogLines $lines $cleared) -join "`r`n"
                $source = [string]$choice.SelectedItem
                Set-PPMenuLogText $text $content ($view.Source -ne $source)
                $view.Source = $source
            } else {
                $text.Text = if (Get-PPOption $view.Cleared ([string]$choice.SelectedItem)) { '' } else { 'No log has been written yet.' }
            }
        } catch { $text.Text = 'Cannot read the log. Try Refresh.' }
    }.GetNewClosure()
    $choice.Add_SelectedIndexChanged($readLog)
    $refresh.Add_Click($readLog)
    $clear.Add_Click({
        try {
            Clear-PPMenuLogView $view ([string]$choice.SelectedItem) $viewPath
            $text.Clear()
        } catch { & $showError -Action 'Clearing logs' -Exception $_.Exception }
    }.GetNewClosure())
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 2000
    $timer.Add_Tick($readLog)
    $Page.Add_VisibleChanged({
        $timer.Enabled = $Page.Visible
        if ($Page.Visible) { & $readLog }
    }.GetNewClosure())
    $Page.Add_Disposed({ $timer.Dispose() }.GetNewClosure())
    $diagnosticsRoot=$dataRoot
    $export.Add_Click({
        try {
            $reportPath=Export-PPDiagnostics -DataRoot $diagnosticsRoot
            Start-Process explorer.exe -ArgumentList ('/select,' + (ConvertTo-PPArgument $reportPath))
        } catch { & $showError -Action 'Exporting diagnostics' -Exception $_.Exception }
    }.GetNewClosure())
    $open.Add_Click({
        try { Start-Process explorer.exe -ArgumentList (ConvertTo-PPArgument $logRoot) }
        catch { & $showError -Action 'Opening logs' -Exception $_.Exception }
    }.GetNewClosure())
}
