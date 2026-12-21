<#
    Enable-ElevatorTools.ps1   (CarrierGUI v1.4 - EXPERIMENTAL)

    Tests / drives the DCS Supercarrier deck ELEVATORS from the CarrierGUI
    ELEVATOR tab by patching ONE stock file:

      Mods\tech\Supercarrier\AirBossScreensUI\AirBoss.lua
        Injects a probe + command bridge into update(shipId):
          * one-shot PROBE  - logs (dcs.log) and writes carriergui_elev_result.txt
            telling us whether the engine global setElevatorCommand actually
            exists in the AirBoss screen Lua state.
          * COMMAND POLL    - reads Saved Games\DCS\carriergui_elev_cmd.txt
            ("idx,cmd"; idx 0-3, cmd 1=down/2=up) written by the CarrierGUI hook,
            calls setElevatorCommand(shipId, idx, cmd), and writes the result
            back to carriergui_elev_result.txt (shown on the panel).

    PROBE v2 (2026-12-01): the v1 probe found setElevatorCommand=nil, but stock
    never builds the Elevators screen, so the binding might only appear once
    Elevators.create() runs. v2 calls require('Elevators').create() (window is
    built but never shown), checks setElevatorCommand before / after / ~600
    frames later, scans the whole AirBoss Lua state for any key containing
    "elev", and dumps the Airbase table that Elevators.lua grabs. Results are
    appended to carriergui_elev_result.txt and dcs.log ("CARRIERGUI ELEV").
    The CarrierGUI ELEVATOR tab is gone, so send commands by writing the
    cmd file by hand (see NEXT text at the end).

    WHY this file: setElevatorCommand is referenced (commented out) in
    Elevators.lua but defined nowhere in Lua, so it can only be a C++ engine
    global living in the AirBoss screen state - which the GameGUI hook cannot
    reach. AirBoss.lua runs in that state AND receives a valid shipId, so it is
    the correct place to probe and call it.

    EXPERIMENTAL. Modifies a core Supercarrier file -> FAILS multiplayer
    integrity check. Single-player / IC-free test servers only. DCS reverts it
    on update (just re-run). Fully reversible via Disable-ElevatorTools.ps1.

    Usage:
      Enable-ElevatorTools.ps1                  (auto-find DCS, self-elevate)
      Enable-ElevatorTools.ps1 -DcsRoot <path>  (explicit root, no elevation)
#>
param([string]$DcsRoot)

$ErrorActionPreference = 'Stop'

# ---- self-elevate (auto mode only) -------------------------------------------
if (-not $DcsRoot) {
    $principal = New-Object Security.Principal.WindowsPrincipal(
        [Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
        Start-Process powershell.exe -Verb RunAs -ArgumentList @(
            '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath))
        exit
    }
}

$logPath = Join-Path $PSScriptRoot 'ElevatorTools-install-log.txt'
try { Start-Transcript -Path $logPath -Force | Out-Null } catch {}

Write-Host '=== CarrierGUI ELEVATOR tools installer (EXPERIMENTAL) ===' -ForegroundColor Cyan
Write-Host "Started: $(Get-Date)"
Write-Host "Log:     $logPath"
Write-Host ''

# ---- refuse to run while DCS holds the file ----------------------------------
$running = @(Get-Process -Name 'DCS','DCS_server' -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    Write-Host 'ERROR: DCS is running. Close DCS (and any server) first, then re-run.' -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    pause; exit 1
}

# ---- locate DCS --------------------------------------------------------------
function Find-Dcs {
    $drives   = 'C','D','E','F','G','H'
    $suffixes = @(
        'Program Files\Eagle Dynamics\DCS World',
        'Program Files\Eagle Dynamics\DCS World OpenBeta',
        'Program Files (x86)\Eagle Dynamics\DCS World',
        'Program Files (x86)\Eagle Dynamics\DCS World OpenBeta',
        'SteamLibrary\steamapps\common\DCSWorld',
        'Games\DCS World','DCS World','Eagle Dynamics\DCS World')
    foreach ($d in $drives) {
        if (-not (Test-Path "${d}:\" -ErrorAction SilentlyContinue)) { continue }
        foreach ($s in $suffixes) {
            $p = "${d}:\$s"
            try {
                if (Test-Path "$p\Mods\tech\Supercarrier\AirBossScreensUI\AirBoss.lua" -ErrorAction SilentlyContinue) {
                    return $p
                }
            } catch {}
        }
    }
    return $null
}

if ($DcsRoot) { $dcs = $DcsRoot } else { $dcs = Find-Dcs }
if (-not $dcs) {
    Write-Host 'ERROR: No DCS install with the Supercarrier module found.' -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    pause; exit 1
}
Write-Host "Using DCS: $dcs" -ForegroundColor Cyan

$lua    = Join-Path $dcs 'Mods\tech\Supercarrier\AirBossScreensUI\AirBoss.lua'
$luaBak = "$lua.cgelev.bak"
if (-not (Test-Path $lua)) {
    Write-Host "ERROR: AirBoss.lua not found at $lua" -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    pause; exit 1
}

$MARK = 'CARRIERGUI_ELEVATOR_TOOLS'

# ---- update-resilient backup (always patch from a clean baseline) ------------
$live = [IO.File]::ReadAllText($lua)
if (-not $live.Contains($MARK)) {
    Copy-Item $lua $luaBak -Force
    Write-Host 'Backed up AirBoss.lua (fresh clean baseline)'
} elseif (Test-Path $luaBak) {
    Copy-Item $luaBak $lua -Force
    Write-Host 'Restored clean AirBoss.lua from backup before re-patching'
} else {
    Copy-Item $lua $luaBak -Force
}

$t = [IO.File]::ReadAllText($luaBak)
$anchor = 'function update(shipId)'
if (-not $t.Contains($anchor)) {
    Write-Host "ERROR: anchor '$anchor' not found in AirBoss.lua (DCS layout changed?)" -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    pause; exit 1
}

# Injected Lua. base = _G in AirBoss.lua, so base.io / base.os / base.tonumber
# reach the (unsanitized) GUI-side std libs; print + string + lfs are locals.
$inject = @'

  -- BEGIN CARRIERGUI_ELEVATOR_TOOLS
  base.pcall(function()
    local wd = lfs.writedir()
    local resFile = wd .. 'carriergui_elev_result.txt'
    local function report(msg)
      base.print('CARRIERGUI ELEV ' .. msg)
      if base.io then
        local f = base.io.open(resFile, 'a')
        if f then f:write(msg .. '\n') f:close() end
      end
    end
    -- walk the AirBoss Lua state (3 levels, cycle-safe) for any key containing "elev"
    local function scan(tag)
      local seen, hits, n = {}, {}, 0
      local function walk(t, path, depth)
        if seen[t] or depth > 3 then return end
        seen[t] = true
        for k, v in base.pairs(t) do
          if base.type(k) == 'string' then
            local p = path .. '.' .. k
            if string.find(string.lower(k), 'elev', 1, true) then
              n = n + 1
              if n <= 80 then hits[#hits + 1] = p .. '=' .. base.type(v) end
            end
            if base.type(v) == 'table' then walk(v, p, depth + 1) end
          end
        end
      end
      local ok, err = base.pcall(walk, base, '_G', 1)
      report(tag .. ': ' .. n .. ' elev keys (walk ok=' .. base.tostring(ok) .. (ok and '' or (' err=' .. base.tostring(err))) .. '): ' .. table.concat(hits, ' '))
    end

    if not base.__cgElevProbed then
      base.__cgElevProbed = true
      base.__cgElevFrames = 0
      if base.io then
        local f = base.io.open(resFile, 'w')
        if f then f:close() end
      end
      report('probe v2 shipId=' .. base.tostring(shipId) .. ' BEFORE create: setElevatorCommand=' .. base.type(base.setElevatorCommand))
      scan('scan BEFORE create')

      local ab = base.Airbase
      if base.type(ab) == 'table' then
        local ks = {}
        for k, v in base.pairs(ab) do ks[#ks + 1] = base.tostring(k) .. ':' .. base.type(v) end
        local mt = base.getmetatable(ab)
        if mt and base.type(mt.__index) == 'table' and mt.__index ~= ab then
          for k, v in base.pairs(mt.__index) do ks[#ks + 1] = 'mt.' .. base.tostring(k) .. ':' .. base.type(v) end
        end
        report('Airbase keys: ' .. table.concat(ks, ' '))
      else
        report('Airbase=' .. base.type(ab))
      end

      local rok, E = base.pcall(require, 'Elevators')
      if rok and base.type(E) == 'table' then
        E.shipId = shipId
        local cok, cerr = base.pcall(E.create)
        report('Elevators.create() ok=' .. base.tostring(cok) .. ' err=' .. base.tostring(cerr) .. ' window=' .. base.tostring(E.window_))
      else
        report('require(Elevators) failed: ' .. base.tostring(E))
      end
      report('AFTER create: setElevatorCommand=' .. base.type(base.setElevatorCommand))
      scan('scan AFTER create')
    elseif base.__cgElevFrames then
      base.__cgElevFrames = base.__cgElevFrames + 1
      if base.__cgElevFrames == 600 then
        base.__cgElevFrames = nil
        report('LATE check (~600 updates): setElevatorCommand=' .. base.type(base.setElevatorCommand))
        scan('scan LATE')
      end
    end

    if base.io then
      local cf = wd .. 'carriergui_elev_cmd.txt'
      local h = base.io.open(cf, 'r')
      if h then
        local line = h:read('*a') or ''
        h:close()
        if base.os then base.os.remove(cf) end
        local i, c = string.match(line, '(%d+)%s*,%s*(%d+)')
        if i then
          local fn = base.setElevatorCommand
          if base.type(fn) == 'function' then
            local ok, err = base.pcall(fn, shipId, base.tonumber(i), base.tonumber(c))
            report('cmd idx=' .. i .. ' cmd=' .. c .. ' ok=' .. base.tostring(ok) .. ' err=' .. base.tostring(err))
          else
            report('cmd idx=' .. i .. ' cmd=' .. c .. ' NOT SENT: setElevatorCommand=' .. base.type(fn))
          end
        end
      end
    end
  end)
  -- END CARRIERGUI_ELEVATOR_TOOLS
'@

$t = $t.Replace($anchor, $anchor + $inject)
[IO.File]::WriteAllText($lua, $t)   # WriteAllText = UTF-8 no BOM (DCS-safe)
Write-Host 'Patched AirBoss.lua (elevator probe + command bridge)' -ForegroundColor Green
Write-Host ''
Write-Host 'NEXT:' -ForegroundColor Cyan
Write-Host '  1. Launch DCS (single player is fine) and start a mission with a Supercarrier CVN.'
Write-Host '  2. Open the AirBoss / deck-control interface so the airboss screens tick.'
Write-Host '  3. Read Saved Games\DCS\carriergui_elev_result.txt - the AFTER create line:'
Write-Host '       setElevatorCommand=function  => binding appears! go to step 4'
Write-Host '       setElevatorCommand=nil       => still absent; also check the scan / LATE lines'
Write-Host '  4. To send a command, write "idx,cmd" (idx 0-3, cmd 1=down 2=up) to'
Write-Host '     Saved Games\DCS\carriergui_elev_cmd.txt, e.g. in PowerShell:'
Write-Host '       Set-Content "$env:USERPROFILE\Saved Games\DCS\carriergui_elev_cmd.txt" "3,1"'
Write-Host '     then watch elevator 4 and read the result file again.'
Write-Host 'Undo: Disable-ElevatorTools.ps1'
Write-Host ''
try { Stop-Transcript | Out-Null } catch {}
if (-not $DcsRoot) { pause }
