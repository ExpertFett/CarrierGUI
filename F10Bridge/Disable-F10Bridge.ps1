<#
    Removes the CarrierGUI F10 bridge: restores the stock
    Scripts\UI\RadioCommandDialogPanel\RadioCommandDialogsPanel.lua from the
    .carriergui.bak made by Enable-F10Bridge.ps1.  Run with DCS closed.
    Self-elevates (UAC).
#>

$principal = New-Object Security.Principal.WindowsPrincipal(
    [Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath))
    exit
}
if (Get-Process -Name 'DCS' -ErrorAction SilentlyContinue) {
    Write-Host 'DCS is running. Close DCS first, then run this again.' -ForegroundColor Red
    pause; exit 1
}
$rel = 'Scripts\UI\RadioCommandDialogPanel\RadioCommandDialogsPanel.lua'
$drives   = 'C','D','E','F','G','H'
$suffixes = @(
    'Program Files\Eagle Dynamics\DCS World',
    'Program Files\Eagle Dynamics\DCS World OpenBeta',
    'Program Files (x86)\Eagle Dynamics\DCS World',
    'Program Files (x86)\Eagle Dynamics\DCS World OpenBeta',
    'SteamLibrary\steamapps\common\DCSWorld',
    'Games\DCS World',
    'Games\Eagle Dynamics\DCS World',
    'DCS World',
    'Eagle Dynamics\DCS World'
)
$restored = 0
foreach ($d in $drives) {
    if (-not (Test-Path "${d}:\" -ErrorAction SilentlyContinue)) { continue }
    foreach ($s in $suffixes) {
        $lua = "${d}:\$s\$rel"
        $bak = "$lua.carriergui.bak"
        try {
            if ((Test-Path $lua -ErrorAction SilentlyContinue) -and (Test-Path $bak)) {
                if ([IO.File]::ReadAllText($lua).Contains('CARRIERGUI_F10_BRIDGE')) {
                    Copy-Item $bak $lua -Force
                    Write-Host "Restored the stock radio menu script (${d}:\$s)" -ForegroundColor Green
                    $restored++
                } else {
                    Write-Host "Already stock (${d}:\$s)"
                }
            }
        } catch { Write-Host "Could not restore ${d}:\$s : $_" -ForegroundColor Red }
    }
}
if ($restored -eq 0) { Write-Host 'Nothing to revert.' } else { Write-Host 'Done. CarrierGUI F10 bridge removed.' -ForegroundColor Cyan }
pause
