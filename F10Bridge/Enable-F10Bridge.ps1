<#
    CarrierGUI F10 bridge: lets the CarrierGUI buttons (lights, TACAN, ICLS,
    turn into wind, CASE ...) press the matching item of a server's own
    F10 "Other" menu, on servers that do not run the CarrierGUI mission bridge.

    Appends f10bridge-inject.lua (next to this script) to
        Scripts\UI\RadioCommandDialogPanel\RadioCommandDialogsPanel.lua
    The original is kept beside it as RadioCommandDialogsPanel.lua.carriergui.bak.

    - Lua only: no shader is touched.
    - A DCS update or repair restores the stock file: re-run this afterwards.
    - Run with DCS closed (the file is read once, when DCS starts).
    - Safe to re-run. Undo with Disable-F10Bridge.ps1.
    - Self-elevates (UAC): the file is under Program Files.
#>

$principal = New-Object Security.Principal.WindowsPrincipal(
    [Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath))
    exit
}
$ErrorActionPreference = 'Stop'
$logPath = Join-Path $PSScriptRoot 'F10Bridge-install-log.txt'
try { Start-Transcript -Path $logPath -Force | Out-Null } catch {}
function Stop-WithMessage([string]$msg) {
    Write-Host $msg -ForegroundColor Red
    Write-Host '=== FAILED - nothing was changed ===' -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    pause; exit 1
}

Write-Host '=== CarrierGUI F10 bridge installer ===' -ForegroundColor Cyan

if (Get-Process -Name 'DCS' -ErrorAction SilentlyContinue) {
    Stop-WithMessage 'DCS is running. Close DCS first, then run this again.'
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
$dcs = $null
foreach ($d in $drives) {
    if (-not (Test-Path "${d}:\" -ErrorAction SilentlyContinue)) { continue }
    foreach ($s in $suffixes) {
        $p = "${d}:\$s"
        try { if (Test-Path "$p\$rel" -ErrorAction SilentlyContinue) { $dcs = $p; break } } catch { }
    }
    if ($dcs) { break }
}
if (-not $dcs) { Stop-WithMessage 'No DCS install found on drives C-H.' }
Write-Host "DCS: $dcs"

$lua    = Join-Path $dcs $rel
$bak    = "$lua.carriergui.bak"
$inject = Join-Path $PSScriptRoot 'f10bridge-inject.lua'
$marker = 'CARRIERGUI_F10_BRIDGE'
if (-not (Test-Path $inject)) { Stop-WithMessage "f10bridge-inject.lua not found next to this script ($PSScriptRoot)." }

# Update-resilient baseline: a live file without our marker is stock -> it
# becomes the backup.  A live file with the marker is re-patched from the backup.
$enc  = [Text.Encoding]::GetEncoding(28591)   # Latin-1: byte-exact round trip of the game file
$live = $enc.GetString([IO.File]::ReadAllBytes($lua))
if (-not $live.Contains($marker)) {
    Copy-Item $lua $bak -Force
    Write-Host 'Backed up the stock RadioCommandDialogsPanel.lua'
} elseif (-not (Test-Path $bak)) {
    Stop-WithMessage 'The file is already patched but its backup is missing. Run a DCS repair, then run this again.'
}
$stock = $enc.GetString([IO.File]::ReadAllBytes($bak))
if ($stock.Contains($marker)) { Stop-WithMessage 'The backup is not a stock file. Run a DCS repair, then run this again.' }

# Anchors the bridge relies on.  If ED renames them the patch would do nothing
# useful, so refuse instead of installing something broken.
foreach ($a in @("module('RadioCommandDialogsPanel')", 'local data = {', 'menuOther = {', 'DoMissionAction.new(actionIndex)')) {
    if (-not $stock.Contains($a)) { Stop-WithMessage "This DCS version changed the radio menu script (missing: $a). The bridge needs updating." }
}

$code = $enc.GetString([IO.File]::ReadAllBytes($inject)).Replace("`r`n", "`n").Replace("`n", "`r`n")
[IO.File]::WriteAllBytes($lua, $enc.GetBytes($stock.TrimEnd() + "`r`n`r`n" + $code))
Write-Host 'Patched RadioCommandDialogsPanel.lua (F10 bridge appended)' -ForegroundColor Green
Write-Host ''
Write-Host 'NEXT:' -ForegroundColor Cyan
Write-Host '  1. Start DCS and join the server in an AIRCRAFT slot (the F10 menu only exists in a unit).'
Write-Host '  2. Ctrl+Shift+c, press a carrier button. The status line shows the F10 item it pressed.'
Write-Host ''
Write-Host 'Undo: Disable-F10Bridge.ps1.  Re-run this after every DCS update.'
try { Stop-Transcript | Out-Null } catch {}
pause
