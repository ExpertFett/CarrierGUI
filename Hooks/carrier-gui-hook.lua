-- CarrierGUI Hook  (rebuild v1.3-beta64 — F10 via game-side bridge, single-fire clicks, NVG OFF/ON; beta63: flat style on every tab; beta62: flat tab bar/footer + restyled DECKBOSS; beta61: F10-menu buttons, Saved-Games images, NVG patch check; was beta60: DONE-day: drawn conga, audit fixes, hardened live resize)
--   CARRIER  — F10 menu controls.  Unchanged.
--   MARSHALL — NEW. 60nm CCZ tracker + marshal radio readout.
--   TOWER    — was old MARSHALL.  Now has STACK / CHARLIE'D / COMMENCING
--              roster sections fed by the bridge enumeration.
--   LSO      — Rebuilt.  CASE I pattern roster + WAVE OFF / ROGER BALL / ADD POWER lights +
--              NVG bar + RESET CAM.  Wire/Deck/Zoom/Bingo/RecovOK retired.
--   DECKBOSS — NEW.  Top-down deck silhouette + modex positions +
--              conga-line toggle (view-only).
-- Panel: 540 × 800.
-- ============================================================================
-- Loads the carrier-gui.dlg dialog and toggles it with Ctrl+Shift+c.
-- Each button fires a numbered user flag via net.dostring_in("server", ...).
-- The in-mission Bridge (carrier-gui-bridge.lua, embedded per-.miz) reacts.
--
-- INSTALL:
--   Copy this file AND carrier-gui.dlg to <DCS Saved Games>\Scripts\Hooks\
--
-- HOTKEY:  Ctrl+Shift+c   (lowercase 'c' — memory gotcha #3)
-- ============================================================================

local base = _G

-- Hook env mini-module so 'log' / 'require' globals don't shadow when we
-- reload via DCS.setUserCallbacks across reloads.
local function load()

    package.path  = package.path .. ';.\\LuaSocket\\?.lua;' .. '.\\Scripts\\?.lua;' .. '.\\Scripts\\UI\\?.lua;'

    local require        = base.require
    local lfs            = require('lfs')
    local DCS            = require('DCS')
    local DialogLoader   = require('DialogLoader')
    local Skin           = require('Skin')
    local Gui            = require('dxgui')
    local net            = base.net
    local log            = base.log
    local io             = base.io

    local function logInfo(msg)
        log.write('CarrierGUI', log.INFO, tostring(msg))
    end
    local function logErr(msg)
        log.write('CarrierGUI', log.ERROR, tostring(msg))
    end

    -- ── MULTIPLAYER RELAY MODE (auto-detected) ────────────────────────────
    -- When a controller runs the companion agent (connected to a remote server
    -- where net.dostring_in('server') can't reach the mission), the agent
    -- rewrites carriergui_relay_active.txt every second.  While that value keeps
    -- changing we're in RELAY MODE: the panel renders from the companion-written
    -- carriergui_*.txt files and routes button presses to carriergui_panel_cmd.txt
    -- for the agent to POST.  No agent running (SP / listen-host) -> direct mode.
    -- No hook editing required.
    local PANEL_CMD_FILE = 'carriergui_panel_cmd.txt'
    local HEARTBEAT_FILE = 'carriergui_relay_active.txt'
    local _relayHbLast, _relayStale, _relayMode = nil, 99, false
    -- Refresh once per poll (from runMissionQuery); a changing heartbeat = the
    -- companion agent is live = relay mode.  Unchanged for >4 polls = direct mode.
    local function updateRelayState()
        local v
        base.pcall(function()
            local f = io.open(lfs.writedir() .. HEARTBEAT_FILE, 'r')
            if f then v = f:read('*a'); f:close() end
        end)
        if v and v ~= '' and v ~= _relayHbLast then
            _relayHbLast = v; _relayStale = 0; _relayMode = true
        else
            _relayStale = _relayStale + 1
            if _relayStale > 4 then _relayMode = false end
        end
    end
    local function relayMode() return _relayMode end
    local function relayCmd(flagNum)
        base.pcall(function()
            local f = io.open(lfs.writedir() .. PANEL_CMD_FILE, 'a')
            if f then f:write(tostring(flagNum) .. '\n'); f:close() end
        end)
    end

    -- --------------------------------------------------------- flag dispatch --
    -- Gotcha #1: when embedding inner string.format inside the chunk, double '%'.
    -- This chunk has no inner format so plain quoting is fine.
    local f10Fallback = nil   -- set below: drives the server's own F10 menu
    local chatFallback = nil  -- set below: asks the server's CarrierGUI hook (private chat)
    local bridgeMissing = nil -- set below: true when this mission has no bridge
    -- Returns true when the command went somewhere that can act on it.
    local function fireFlag(flagNum)
        if relayMode() then
            relayCmd(flagNum)
            logInfo('relay cmd ' .. tostring(flagNum))
            return true
        end
        -- a server running the CarrierGUI server hook takes commands over
        -- private chat: nothing to patch on this PC, nothing in the mission
        if chatFallback and chatFallback(flagNum) then return true end
        -- no bridge in this mission (someone else's server): press the matching
        -- item of the server's own F10 menu instead, if it has one
        if f10Fallback then
            local handled, sent = f10Fallback(flagNum)
            if handled then return sent == true end
        end
        local chunk = string.format('trigger.action.setUserFlag("%d", true)', flagNum)
        local ok, err = base.pcall(function() net.dostring_in('server', chunk) end)
        if not ok then logErr('fireFlag(' .. tostring(flagNum) .. ') failed: ' .. tostring(err))
        else            logInfo('fireFlag ' .. tostring(flagNum)) end
        return ok and not (bridgeMissing and bridgeMissing())
    end

    -- ---------------------------------------------------------- state ---------
    local carrier = {
        window           = nil,
        visible          = false,
        windowCreated    = false,
        showX            = 200,
        showY            = 100,
        bridgeProbeAt    = nil,   -- absolute time to probe bridge flag
        bridgeStatus     = '?',   -- 'ok' | 'missing' | '?'
        tab              = 'login',  -- beta50: LOGIN owns the window until connect
        loggedIn         = false, -- flips on Olympus connect / local-mode pick
        dataMode         = nil,   -- 'olympus' | 'local' (nil = still on login)
        olympusActive    = false, -- true while live Olympus data is flowing
        connecting       = false, -- CONNECT pressed, waiting for first fetch
        congaOn          = false, -- DECKBOSS conga-line (taxi flow) overlay
        recoveryCase     = 'I',   -- 'I' | 'II' | 'III' — set by the CASE buttons;
                                  -- switches the marshalling/approach procedures.
        marshalFlights   = 1,     -- stepper: # of flights in the marshal stack
        charlieMin       = 15,    -- stepper: minutes to Charlie / push
        nvgGain          = 0,     -- LSO tab NVG gain, 0..100 (percent)
        -- v1.1 LSO additions:
        foulDeck         = false, -- DECK STATUS toggle
        desiredWire      = 3,     -- WIRE TARGET: 1..4 (3-wire is the standard)
        platZoom         = 0,     -- PLAT ZOOM index 0..3 → WIDE/MED/TIGHT/TELE
        shipHdg          = nil,   -- live, from bridge state file
        shipWindFrom     = nil,
        shipWindKts      = nil,
        shipHeadKts      = nil,
        shipCrossKts     = nil,
        shipStateReadAt  = nil,   -- last poll time
    }

    -- ── OLYMPUS CLIENT (beta50 — the primary data path) ──────────────────
    -- In-hook Olympus login: luasocket + binary-feed decoder, no agents.
    -- dofile'd (not auto-relied-on) so we hold the returned API table.
    local CGOLY = nil
    do
        local ok, mod = base.pcall(dofile,
            lfs.writedir() .. 'Scripts\\Hooks\\carrier-gui-olympus-client.lua')
        if ok and type(mod) == 'table' then
            CGOLY = mod
            logInfo('Olympus client loaded (socket=' .. tostring(mod.socketAvailable()) .. ')')
        else
            logErr('Olympus client failed to load: ' .. tostring(mod))
        end
    end

    -- login persistence: host/port (NOT the password) survive restarts
    local LOGIN_FILE = 'carriergui_olympus_login.txt'
    local function saveLogin(host, port)
        base.pcall(function()
            local f = io.open(lfs.writedir() .. LOGIN_FILE, 'w')
            if f then f:write('host=' .. host .. '\nport=' .. tostring(port) .. '\n'); f:close() end
        end)
    end
    local function loadLogin()
        local host, port = '', '3000'
        base.pcall(function()
            local f = io.open(lfs.writedir() .. LOGIN_FILE, 'r')
            if not f then return end
            for line in f:lines() do
                local k, v = line:match('^(%w+)=(.*)$')
                if k == 'host' then host = v elseif k == 'port' then port = v end
            end
            f:close()
        end)
        return host, port
    end

    -- button child name -> flag number (simple fire-and-forget buttons)
    local BUTTON_FLAGS = {
        btnLightsOff      = 10,
        btnLightsAuto     = 11,
        btnLightsNav      = 12,
        btnLightsLaunch   = 13,
        btnLightsRecovery = 14,
        -- beacons (flags 1-8: off / on pairs) have one RESTART button each
        -- since beta69, wired separately (carrier.restartBeacon)
        btnWindStop       = 100,
        btnWind30m        = 101,
        btnWind60m        = 102,
        btnWind90m        = 103,
        btnWind2h         = 104,
        btnWind4h         = 105,
        btnWind8h         = 106,
        -- recovery CASE broadcasts — two button sets (MARSHALL + CARRIER tabs)
        btnCaseM1         = 202,
        btnCaseM2         = 203,
        btnCaseM3         = 204,
        -- LSO lights: WAVE OFF, ROGER BALL (was CUT), ADD POWER.  The bridge
        -- sends each one only to the jet in the groove.
        btnWaveOff        = 210,
        btnRogerBall      = 211,
        btnAddPower       = 216,
    }

    -- Which dialog children belong to which tab (for show/hide). The two tab
    -- buttons and the status line stay visible on both tabs.
    -- beta50: LOGIN tab — the front door.  Shown alone until the user connects
    -- to Olympus (or picks local/host mode); then hidden behind the tab bar.
    local LOGIN_WIDGETS = {
        'lblLoginHdr','lblLoginSub','lblLoginSub2',
        'lblHostCap','edHost','lblPortCap','edPort','lblPassCap','edPass',
        'btnConnect','btnLocalMode','lblLoginStatus',
        'lblLoginHelp1','lblLoginHelp2','lblLoginHelp3',
        'btnUiScale','lblUiScaleCap',
    }
    local TAB_BAR = { 'btnTabMarshall','btnTabTower','btnTabLso','btnTabDeckboss','btnLogout','tabUnder' }
    -- beta72: STACK, a fifth tab for the instrument cases (II and III): the
    -- marshal stack from above and from the side.  btnTabStack is not in TAB_BAR:
    -- showTab shows it only for those cases.
    carrier.STACK_W = { 'skTopBg','skTopLn','skHdr','skMeta','skBg','skBT','skBB','skBL','skBR','skNoArt',
        'skaTopBg','skaTopLn','skaHdr','skaHd','skaBT','skaBB','skaBL','skaBR','skaSep',
        'skaH1','skaH2','skaH3','skaH4','skaH5',
        'skhTopBg','skhTopLn','skhHdr','skhHd','skhBT','skhBB','skhBL','skhBR','skhSep',
        'skhH1','skhH2','skhH3','skhH4','skhH5','skhH6','skFoot' }
    for i = 1, 16 do
        for _, n in base.ipairs({ 'skDot', 'skVa', 'skVb', 'skLbl', 'svDot', 'svLbl' }) do
            table.insert(carrier.STACK_W, n .. i)
        end
    end
    for r = 1, 4 do for ccol = 1, 5 do table.insert(carrier.STACK_W, 'skaC' .. r .. '_' .. ccol) end end
    for r = 1, 14 do for ccol = 1, 6 do table.insert(carrier.STACK_W, 'skhC' .. r .. '_' .. ccol) end end
    -- TOWER: mini overhead + side view radars on top, three roster sections
    -- below, existing broadcast buttons at the bottom.
    -- TOWER (beta31): CASE I overhead circle + angels ladder + three bordered
    -- tables (STACK / CHARLIE'D / COMMENCING).  Widget names match
    -- Tools/gen_tower_stack.py.
    -- beta70: the stack radar (tc*, t3*) moved to MARSHALL; TOWER's picture is
    -- the pattern scope (tp*): commence from point 3, initial, break, pattern,
    -- and whoever bolters or is waved off.  The angels ladder (tcSv*) is retired.
    local TOWER_WIDGETS = {
        'lblTwrPatHdr','lblTwrSvHdr',
        'tpBg','tpBT','tpBB','tpBL','tpBR','tpAx','tpShip','tpBowL',
        -- table headers (STACK + middle table shared; bottom is CASE I-only)
        'tsHdr','tdHdr',
    }
    -- beta68 drawn artwork: one picture per diagram (Tools/gen_scope_art.py).
    -- instr = true: shown for the instrument cases only (TOWER: II and III,
    -- LSO: III); false: the visual cases; nil: always.  Kept on `carrier`, not
    -- in a local: this chunk is close to Lua's limit of 200 locals.
    carrier.artList = {
        { widget = 'artMar',  file = 'art_marshall.tga',    tab = 'marshall' },
        { widget = 'artLso1', file = 'art_lso_case1.tga',   tab = 'lso',   instr = false },
        { widget = 'artLso3', file = 'art_lso_case3.tga',   tab = 'lso',   instr = true  },
        -- the stack radar, on MARSHALL since beta70 (instrument marshal = CASE II and III)
        { widget = 'artTwr1', file = 'art_tower_case1.tga', tab = 'marshall', instr = false },
        { widget = 'artTwr3', file = 'art_tower_case3.tga', tab = 'marshall', instr = true  },
        -- TOWER pattern scope (pat: the visual picture for CASE I and II, like LSO)
        { widget = 'artTwrP1', file = 'art_tower_pattern1.tga', tab = 'tower', instr = false, pat = true },
        { widget = 'artTwrP3', file = 'art_tower_pattern3.tga', tab = 'tower', instr = true,  pat = true },
        -- deck picture with the conga route drawn in; applyConga() shows it
        { widget = 'artConga', file = 'art_deck_conga.tga', tab = 'deckboss', conga = true },
        -- STACK tab (beta72): plan view over side view of the marshal stack
        { widget = 'artStk', file = 'art_stack_case3.tga', tab = 'stack' },
    }
    -- CASE I-only TOWER drawing (overhead circle); hidden in CASE III.
    -- (beta70: that drawing is on MARSHALL now: carrier.stkC1.  TOWER_C1 keeps
    -- the CASE I-only parts of the TOWER tab.)
    carrier.stkC1 = { 'tcAxH','tcAxV','tcShip',
        'tcPt2','tcPt3','tcPt4','tcPtN1','tcPtN2','tcPtN3','tcPtN4' }
    for i = 1, 52 do table.insert(carrier.stkC1, 'tcRing' .. i) end
    local TOWER_C1 = { 'tpInit','tpInitL','tpPt3','tpPt3L','tpDwL' }
    -- beta58: the bottom COMMENCING table (tm*) is RETIRED — replaced by the
    -- LEVEL-OFF radar (lvl*, 700-1600 ft side profile: commence→break + spin).
    -- tm* widgets stay in the dlg but are force-hidden every showTab.
    local HIDDEN_WIDGETS = { 'tmHdr', 't3Hdr',    -- t3Hdr: duplicate of lblTwrOhHdr
        -- beta70: the angels ladders are retired (the stack radar's datablocks
        -- and the marshal table carry the altitude)
        'tcSvBg','tcSvBT','tcSvBB','tcSvBL','tcSvBR',
        'lblMarStackHdr','sBoxT','sBoxB','sBoxL','sBoxR','sBoxSep','sBoxV','sBoxHd',
        'lblStkH1','lblStkH2',
        'lblStkA2','lblStkA3','lblStkA4','lblStkA5','lblStkA6','lblStkA7',
        'sRung2','sRung3','sRung4','sRung5','sRung6' }
    for i = 1, 9  do table.insert(HIDDEN_WIDGETS, 'tcSvG' .. i); table.insert(HIDDEN_WIDGETS, 'tcSvA' .. i) end
    for i = 1, 10 do table.insert(HIDDEN_WIDGETS, 'tcSv' .. i) end
    for i = 1, 12 do table.insert(HIDDEN_WIDGETS, 'stkSlot' .. i) end
    for _, s in base.ipairs({ 'BT','BB','BL','BR','Sep','V1','V2','V3','V4','H1','H2','H3','H4','H5' }) do
        table.insert(HIDDEN_WIDGETS, 'tm' .. s)
    end
    for r = 1, 5 do for ccol = 1, 5 do table.insert(HIDDEN_WIDGETS, 'tmCell'..r..'_'..ccol) end end
    for _, n in base.ipairs({ 'lvlHdr','lvlBg','lvlBT','lvlBB','lvlBL','lvlBR',
                              'lvlL15','lvlL12','lvlL08','lvlC15','lvlC12','lvlC08','lvlCR' }) do
        table.insert(TOWER_C1, n)
    end
    for i = 1, 8 do
        table.insert(TOWER_C1, 'lvlDot' .. i)
        table.insert(TOWER_C1, 'lvlLbl' .. i)
    end
    -- CASE III-only TOWER drawing (marshal-holding OVERHEAD racetrack, t3*).
    local TOWER_C3 = { 't3Boat','t3Rad','t3RtIn','t3RtOut',
        't3Comm','t3CommL','t3MarshL' }
    for i = 1, 4 do table.insert(TOWER_C3, 't3GR' .. i) end
    for i = 1, 4 do table.insert(TOWER_C3, 't3LR' .. i) end
    for i = 1, 7 do table.insert(TOWER_C3, 't3RtT' .. i) end
    for i = 1, 7 do table.insert(TOWER_C3, 't3RtB' .. i) end
    for i = 1, 12 do
        table.insert(TOWER_WIDGETS, 'tpDot' .. i); table.insert(TOWER_WIDGETS, 'tpLbl' .. i)
        table.insert(TOWER_WIDGETS, 'tpv' .. i .. 'a'); table.insert(TOWER_WIDGETS, 'tpv' .. i .. 'b')
    end
    for i = 1, 8 do table.insert(TOWER_WIDGETS, 'tpHold' .. i); table.insert(TOWER_WIDGETS, 'tpHoldL' .. i) end
    for i = 1, 12 do
        table.insert(TOWER_WIDGETS, 'tvec' .. i .. 'a')
        table.insert(TOWER_WIDGETS, 'tvec' .. i .. 'b')
    end
    for i = 1, 8  do table.insert(TOWER_WIDGETS, 'tsBtn' .. i) end
    for i = 1, 5  do table.insert(TOWER_WIDGETS, 'tdBtn' .. i) end
    for _, p in base.ipairs({ 'ts', 'td' }) do
        for _, s in base.ipairs({ 'BT','BB','BL','BR','Sep',
                                  'V1','V2','V3','V4',
                                  'H1','H2','H3','H4','H5' }) do
            table.insert(TOWER_WIDGETS, p .. s)
        end
    end
    for r = 1, 8 do for ccol = 1, 5 do table.insert(TOWER_WIDGETS, 'tsCell'..r..'_'..ccol) end end
    for r = 1, 5 do for ccol = 1, 5 do table.insert(TOWER_WIDGETS, 'tdCell'..r..'_'..ccol) end end
    -- MARSHALL (beta14): dot-ring radar + scripted readout + stack + table.
    local MARSHALL_WIDGETS = {
        'lblMarshallHdr',
        'mScope','mBordT','mBordB','mBordL','mBordR','mCrossV','mCrossH',
        'mShip','lblBrcTip',
        'hdgDot1','hdgDot2','hdgDot3','hdgDot4','hdgDot5','hdgDot6','hdgDot7',
        'lblMRcv','lblMR20','lblMR40','lblMR60','lblMRN','lblMRS','lblMRE','lblMRW',
        'rowCcz1','rowCcz2','rowCcz3','rowCcz4','rowCcz5','rowCcz6',
        'rowCcz7','rowCcz8','rowCcz9','rowCcz10','rowCcz11','rowCcz12',
        'lblMarRadioHdr',
        'lblMarCaseHdr','btnCaseM1','btnCaseM2','btnCaseM3','btnMarshalBroadcast',
        'lblMotherHdr','lblBoat1','lblBoat2',
        'mCardN','mCardE','mCardS','mCardW',
        -- beta70: the stack radar, under the CCZ tracker (was on TOWER)
        'lblTwrOhHdr','tcBg','tcBT','tcBB','tcBL','tcBR',
        'lblMTblHdr',
        'mTblBT','mTblBB','mTblBL','mTblBR','mTblHL',
        'mTblV1','mTblV2','mTblV3','mTblV4','mTblV5',
        'lblMTh1','lblMTh2','lblMTh3','lblMTh4','lblMTh5','lblMTh6',
        'lblMarStatus',
        -- beta43: weather blurb + TURN INTO WIND (moved from CARRIER)
        'lblMarWx','lblWind',
        'btnWindStop','btnWind30m','btnWind60m','btnWind90m',
        'btnWind2h','btnWind4h','btnWind8h',
    }
    for i = 1,  5 do table.insert(MARSHALL_WIDGETS, 'rowMarCall' .. i) end
    for i = 1, 12 do table.insert(MARSHALL_WIDGETS, 'tcDot' .. i); table.insert(MARSHALL_WIDGETS, 'tcLbl' .. i) end
    for i = 1, 12 do table.insert(MARSHALL_WIDGETS, 'cczDot' .. i) end
    for i = 1, 16 do table.insert(MARSHALL_WIDGETS, 'cczNear' .. i) end
    table.insert(MARSHALL_WIDGETS, 'lblCczNear')
    for i = 1, 12 do
        table.insert(MARSHALL_WIDGETS, 'mvec' .. i .. 'a')
        table.insert(MARSHALL_WIDGETS, 'mvec' .. i .. 'b')
    end
    for r = 1, 13 do for ccol = 1, 6 do
        table.insert(MARSHALL_WIDGETS, 'mCell' .. r .. '_' .. ccol)
    end end
    for i = 1,  39 do table.insert(MARSHALL_WIDGETS, 'mDotA' .. i) end
    for i = 1,  97 do table.insert(MARSHALL_WIDGETS, 'mDotB' .. i) end
    for i = 1, 193 do table.insert(MARSHALL_WIDGETS, 'mDotC' .. i) end
    -- DECKBOSS (beta32): top-down deck IMAGE + live aircraft overlay + ON DECK
    -- list + conga toggle.  The deck image (dbImg) is gated separately by
    -- showTab (like the MARSHALL radar image), so it is NOT in this list.
    local DECKBOSS_WIDGETS = {
        'lblDbHdr','lblDbHdrBg','lblDbHdrLn','lblDbHdrMeta',
        -- deck-area frame + no-image hint (under the image)
        'dbBg','dbBT','dbBB','dbBL','dbBR','lblDbImgHint',
        -- Aircraft slot pool
        'spotDb1','spotDb2','spotDb3','spotDb4','spotDb5','spotDb6','spotDb7','spotDb8',
        'spotDb9','spotDb10','spotDb11','spotDb12','spotDb13','spotDb14','spotDb15','spotDb16',
        'dbDot1','dbDot2','dbDot3','dbDot4','dbDot5','dbDot6','dbDot7','dbDot8',
        'dbDot9','dbDot10','dbDot11','dbDot12','dbDot13','dbDot14','dbDot15','dbDot16',
        -- On-deck table (beta62: one label per cell + zebra strips)
        'lblDbOnDeckHdr','lblDbOnDeckHdrBg','lblDbOnDeckHdrLn','lblDbOnDeckHdrMeta',
        'dbColM','dbColA','dbColX','dbColZ',
        'dbZ2','dbZ4','dbZ6','dbZ8','dbZ10',
        -- Conga OFF | ON
        'lblDbCongaCap','btnDbCongaOff','btnDbCongaOn','lblDbCongaHint',
        -- SHIP SYSTEMS cards (lights + beacons).  led*On is NOT listed: paintSys
        -- shows each one only while that beacon was last commanded ON.
        'lblDbSysHdr','lblDbSysHdrBg','lblDbSysHdrLn','lblDbSysHdrMeta',
        'cardLtBg','cardLtT','cardLtB','cardLtL','cardLtR',
        'cardBcBg','cardBcT','cardBcB','cardBcL','cardBcR',
        'lblLights','btnLightsOff','btnLightsAuto','btnLightsNav','btnLightsLaunch','btnLightsRecovery',
        'lblBeacons',
        'ledTacanOff','ledIclsOff','ledLink4Off','ledAclsOff',
        'lblTacan','btnTacanRestart','lblIcls','btnIclsRestart',
        'lblLink4','btnLink4Restart','lblAcls','btnAclsRestart',
    }
    for i = 1, 10 do
        for _, col in base.ipairs({ 'M', 'A', 'X', 'Z' }) do
            table.insert(DECKBOSS_WIDGETS, 'dbR' .. i .. col)
        end
    end
    -- (ELEVATOR tab removed — experimental setElevatorCommand test bed dropped.)
    -- LSO: racetrack visual (landmarks + outline + aircraft slot pool) +
    -- lights + PLAT cam (NVG / RESET CAM only) + ship + events.
    local LSO_WIDGETS = {
        -- scope box (shared by both cases)
        'pScope','pBordT','pBordB','pBordL','pBordR',
        -- Aircraft slot pool + bearing leaders
        'acftPat1','acftPat2','acftPat3','acftPat4','acftPat5','acftPat6','acftPat7','acftPat8',
        'acftDot1','acftDot2','acftDot3','acftDot4','acftDot5','acftDot6','acftDot7','acftDot8',
        'lvec1a','lvec1b','lvec2a','lvec2b','lvec3a','lvec3b','lvec4a','lvec4b',
        'lvec5a','lvec5b','lvec6a','lvec6b','lvec7a','lvec7b','lvec8a','lvec8b',
        -- LSO lights
        'lblLightsHdr','btnWaveOff','btnRogerBall','btnAddPower',
        -- PLAT camera
        'lblLsoNvg', 'btnNvgOff', 'btnNvgOn', 'lblNvgVal',
        'ledNvg1','ledNvg2','ledNvg3','ledNvg4','ledNvg5',
        'ledNvg6','ledNvg7','ledNvg8','ledNvg9','ledNvg10',
        'lblTick0','lblTick50','lblTick100',
        -- SHIP + EVENTS readout
        'lblShipHdr', 'lblShipHdg', 'lblShipWind',
        'lblEventsHdr', 'lblEvent1', 'lblEvent2', 'lblEvent3',
        'lblNvgState',
        -- Groove timer
        'lblGrooveHdr', 'lblGrooveTimer', 'lblGrooveLast',
        -- beta43: ON APPROACH list (deadspot bridge)
        'lblLsoApproachHdr',
    }

    -- v1.3-beta29: register the drawn-scope widgets (solid fills, rings,
    -- lines, arcs) with their tabs so they hide on tab switch.  Stale beta8
    -- names still present in the literal lists above are harmless —
    -- setWidgetVisible no-ops on missing children.  c.bgPanel (the whole-
    -- panel dark backdrop) is deliberately in NO list: always visible.
    local function addAll(list, names)
        for _, n in base.ipairs(names) do table.insert(list, n) end
    end
    -- (beta31: the old TOWER scope/ring/oh-dot widgets are gone; the new TOWER
    -- widget set is fully enumerated in the TOWER_WIDGETS block above.)
    -- CASE I-only LSO drawing (rounded racetrack + landmarks); hidden in CASE III.
    local LSO_C1 = { 'lblPatHdr','pLegT','pLegB','pShip','pShipBow',
        'lblPatInitial','lblPatBreak','lblPatDwnwd','lblPatAbeam',
        'lblPat180','lblPat90','lblPatGroove','lblPatTrap','lblPatCv' }
    -- counts MUST match gen_lso_pattern.py output (beta54: 13 arc dots per
    -- side, 8 groove dots) — extra names silently no-op and mask real drift
    for i = 1, 13 do table.insert(LSO_C1, 'pArcL' .. i) end
    for i = 1, 13 do table.insert(LSO_C1, 'pArcR' .. i) end
    for i = 1, 8  do table.insert(LSO_C1, 'pGrv'  .. i) end
    -- CASE III-only LSO drawing (final-approach OVERHEAD + distance gates, l3*).
    local LSO_C3 = { 'l3Hdr','l3CL','l3Boat','l3Cv','l3LblD' }
    for i = 1, 5 do table.insert(LSO_C3, 'l3GD' .. i) end
    for i = 1, 5 do table.insert(LSO_C3, 'l3LD' .. i) end
    for i = 1, 5 do table.insert(LSO_C3, 'l3LN' .. i) end
    -- (beta32: the DECKBOSS box-drawn silhouette is gone — replaced by the
    -- deck image (dbImg, gated by showTab) + frame/hint enumerated above.)

    -- beta63 restyle: section strips, table-head strips, the MARSHALL control
    -- dock and the LSO approach table cells.
    for _, n in base.ipairs({ 'twrTopBg','twrTopLn','tsHdrBg','tsHdrLn','tsHd','tdHdrBg','tdHdrLn','tdHd' }) do
        table.insert(TOWER_WIDGETS, n)
    end
    table.insert(TOWER_C1, 'lvlHdrBg'); table.insert(TOWER_C1, 'lvlHdrLn')
    for _, n in base.ipairs({ 'marTopBg','marTopLn','lblMarRadioHdrBg','lblMarRadioHdrLn',
                              'lblMotherHdrBg','lblMotherHdrLn','marStkBg','marStkLn',
                              'mTblHd','marDockBg','marDockLn' }) do
        table.insert(MARSHALL_WIDGETS, n)
    end
    for _, n in base.ipairs({ 'lsoTopBg','lsoTopLn','lblLightsHdrBg','lblLightsHdrLn',
                              'lblLsoNvgBg','lblLsoNvgLn','lblShipHdrBg','lblShipHdrLn',
                              'lblEventsHdrBg','lblEventsHdrLn','lblGrooveHdrBg','lblGrooveHdrLn',
                              'lblLsoApproachHdrBg','lblLsoApproachHdrLn',
                              'lsoColM','lsoColP','lsoColA','lsoColG','lsoZ2','lsoZ4' }) do
        table.insert(LSO_WIDGETS, n)
    end
    for i = 1, 4 do
        for _, k in base.ipairs({ 'M', 'P', 'A', 'G' }) do table.insert(LSO_WIDGETS, 'lsoR' .. i .. k) end
    end

    -- Skins for the LED bar segments. setSkin(table) on a Static accepts a
    -- table in this shape. LIT = bright NVG green, DIM = near-black so the
    -- unlit cells fade into the panel background.
    local function makeLedSkin(color, lh)
        return {
            params = { name = 'staticSkin', textWrapping = false },
            states = {
                released = {
                    [1] = {
                        text = {
                            color      = color,
                            font       = 'DejaVuLGCSansCondensed-Bold.ttf',
                            lineHeight = lh or 32,
                        },
                    },
                },
            },
        }
    end
    local LED_SKIN_LIT = makeLedSkin('0x3ddc84ff')
    local LED_SKIN_DIM = makeLedSkin('0x26323aff')
    -- (rebuilt scale-aware by rebuildRowSkins each window spawn)

    -- --------------------------------------------------------- show / hide ---
    -- Gotcha #4: setVisible(false) destroys the dialog. We toggle visibility
    -- via the SRS-style pattern: real setVisible(true), then either setSize(0,0)
    -- (= hidden) or restore to full size.
    -- NOTE: window sizing sites multiply by carrier.uiScale (dlg scales itself)
    local FULL_W, FULL_H = 540, 940   -- MUST match the .dlg W/H (940 since beta43's
                                      -- +40 for the LSO list; 900 clipped lblStatus)

    -- Set a value-flag (used to pass numeric params like flight count / minutes
    -- to the bridge before firing the action flag).
    local function setFlagValue(name, val)
        local chunk = string.format('trigger.action.setUserFlag("%s", %d)', name, val)
        base.pcall(function() net.dostring_in('server', chunk) end)
    end

    local function show()
        if not carrier.window then return end
        carrier.window:setSize(math.floor(FULL_W * (carrier.uiScale or 1) + 0.5), math.floor(FULL_H * (carrier.uiScale or 1) + 0.5))
        carrier.window:setHasCursor(true)
        carrier.window:setVisible(true)
        carrier.visible = true
    end

    local function hide()
        if not carrier.window then return end
        carrier.window:setSize(0, 0)
        carrier.window:setHasCursor(false)
        carrier.window:setVisible(true)   -- IMPORTANT: keep true; size=0 hides it
        carrier.visible = false
    end

    local function toggle()
        -- DEBOUNCE: hotkeys are bound per-window, and live-rescale orphans old
        -- windows whose callbacks may still fire — without this, one keypress
        -- after a rescale toggles twice (panel flashes and stays hidden).
        local nowD = DCS.getRealTime() or 0
        if nowD - (carrier._lastToggle or -9) < 0.35 then return end
        carrier._lastToggle = nowD
        if carrier.visible then hide() else show() end
        logInfo('toggle -> ' .. tostring(carrier.visible))
    end

    -- ── beta62 FLAT CONTROL SKINS ─────────────────────────────────────────
    -- Runtime copies of the dlg's flat button skins (same colours — keep them in
    -- step with carrier-gui.dlg) plus the lit variants.  Rebuilt each window
    -- spawn so the font tracks the live UI scale.
    local function flatBtnSkin(fill, hover, press, edge, text, textHover, size)
        local function nine(col)
            return { center_center = col,
                     center_bottom = edge, center_top = edge,
                     left_bottom = edge, left_center = edge, left_top = edge,
                     right_bottom = edge, right_center = edge, right_top = edge,
                     insets = { bottom = 1, left = 1, right = 1, top = 1 } }
        end
        local function txt(color)
            return { blur = 0, color = color, font = 'DejaVuLGCSansCondensed-Bold.ttf',
                     fontSize = math.floor((size or 12) * (carrier.uiScale or 1) + 0.5), lineHeight = 0,
                     horzAlign = { type = 'middle' }, vertAlign = { type = 'middle' },
                     shadowOffset = { horz = 0, vert = 0 } }
        end
        return {
            params = { name = 'buttonSkin_msg',
                       insets = { bottom = 1, left = 1, right = 1, top = 1 },
                       minSize = { horz = 0, vert = 0 } },
            states = {
                released = { [1] = { bkg = nine(fill),  text = txt(text) } },
                hover    = { [1] = { bkg = nine(hover), text = txt(textHover) } },
                pressed  = { [1] = { bkg = nine(press), text = txt(textHover) } },
                disabled = { [1] = { bkg = nine(fill),  text = txt('0x55626bff') } },
            },
        }
    end
    -- one table so the lit variants cost a single local/upvalue
    local FLAT = {}
    local function rebuildFlatSkins()
        FLAT.tab    = flatBtnSkin('0x11171bff', '0x1a2228ff', '0x151c21ff', '0x11171bff', '0x7f8d97ff', '0xd7dee3ff', 13)
        FLAT.tabOn  = flatBtnSkin('0x151c21ff', '0x1a2228ff', '0x151c21ff', '0x151c21ff', '0xf2b13cff', '0xf2b13cff', 13)
        FLAT.seg    = flatBtnSkin('0x1a2228ff', '0x222c33ff', '0x2a3640ff', '0x2f3d47ff', '0x9aa7b0ff', '0xd7dee3ff', 12)
        FLAT.segOn  = flatBtnSkin('0x1f6b45ff', '0x257a50ff', '0x1f6b45ff', '0x2f8f5fff', '0xeafff3ff', '0xffffffff', 12)   -- lit: on
        FLAT.segSel = flatBtnSkin('0x3a4650ff', '0x445260ff', '0x3a4650ff', '0x55656eff', '0xeef2f4ff', '0xffffffff', 12)   -- lit: off
        FLAT.segAmber = flatBtnSkin('0x3a2f14ff', '0x4a3c18ff', '0x3a2f14ff', '0xf2b13cff', '0xf2b13cff', '0xffd27aff', 12)   -- lit: active CASE
        FLAT.wave     = flatBtnSkin('0x3a1719ff', '0x4d1d20ff', '0x6a2327ff', '0x8a2f35ff', '0xff9a9aff', '0xffd0d0ff', 16)
        FLAT.waveLit  = flatBtnSkin('0xd23b3bff', '0xe04a4aff', '0xd23b3bff', '0xff8080ff', '0xffffffff', '0xffffffff', 16)
        FLAT.cut      = flatBtnSkin('0x14321fff', '0x1a4229ff', '0x1f6b45ff', '0x2f8f5fff', '0x8fe8b5ff', '0xd6ffe6ff', 16)
        FLAT.cutLit   = flatBtnSkin('0x2fbf71ff', '0x3ddc84ff', '0x2fbf71ff', '0x9af5c4ff', '0x06210fff', '0x06210fff', 16)
    end
    rebuildFlatSkins()
    local function setBtnSkin(name, skin)
        local w = carrier.window and carrier.window[name]
        if w and skin then base.pcall(function() w:setSkin(skin) end) end
    end

    -- SHIP SYSTEMS last-commanded state.  flag -> { group, button, off = true? }
    local SYS_FLAGS = {
        [10] = { 'lights', 'btnLightsOff', off = true }, [11] = { 'lights', 'btnLightsAuto' },
        [12] = { 'lights', 'btnLightsNav' },             [13] = { 'lights', 'btnLightsLaunch' },
        [14] = { 'lights', 'btnLightsRecovery' },
    }
    -- Beacon RESTART (beta69): key -> { off flag, on flag, name }.  The light
    -- and the lit button show only while the beacon is off mid-restart.
    local SYS_LED = { Tacan = { 1, 2, 'TACAN' }, Icls = { 3, 4, 'ICLS' }, Link4 = { 5, 6, 'LINK 4' }, Acls = { 7, 8, 'ACLS' } }
    local TAB_BTN = { marshall = 'btnTabMarshall', stack = 'btnTabStack', tower = 'btnTabTower', lso = 'btnTabLso', deckboss = 'btnTabDeckboss' }
    -- four tabs at 124 px, or five at 99 px with STACK in the instrument cases
    carrier.tabOrder = function()
        if carrier.recoveryCase == 'II' or carrier.recoveryCase == 'III' then
            return { 'marshall', 'stack', 'tower', 'lso', 'deckboss' }, 99
        end
        return { 'marshall', 'tower', 'lso', 'deckboss' }, 124
    end

    -- ------------------------------------------------------ tab switching ---
    local function setWidgetVisible(name, vis)
        local w = carrier.window and carrier.window[name]
        if w then base.pcall(function() w:setVisible(vis) end) end
    end

    -- setText / setBounds live here (with setWidgetVisible) so applyConga() —
    -- defined just below — can call setBounds.  (A local's scope starts AFTER
    -- its declaration, so these must precede their first caller.)
    local function setText(name, text)
        local w = carrier.window and carrier.window[name]
        if w then base.pcall(function() w:setText(text) end) end
    end
    -- hover text (v2.0): the web panel shows it in a box under the mouse;
    -- the classic panel passes it to dxgui's own tooltip
    local function setTip(name, text)
        local w = carrier.window and carrier.window[name]
        if w then base.pcall(function() if w.setTooltipText then w:setTooltipText(text or '') end end) end
    end

    -- UI SCALE (beta55): the dlg has a pure-arithmetic `local SCALE = N.NN`
    -- baked into its constructors (the DialogLoader env has NO globals — a
    -- file-reading block there killed the whole dialog in beta53/54).  The
    -- HOOK owns all file I/O: it reads the dlg's CURRENT line (that is what
    -- this session's window is built at), and the UI SIZE button rewrites the
    -- line in place for the next spawn.  carriergui_scale.txt persists the
    -- user's intent across mod updates (reconciled into the dlg at load).
    local DLG_PATH = lfs.writedir() .. 'Scripts\\Hooks\\carrier-gui.dlg'
    local SCALE_MARK = '%-%- CARRIERGUI_UI_SCALE'
    local function readDlgScale()
        local v = nil
        base.pcall(function()
            local f = io.open(DLG_PATH, 'r')
            if not f then return end
            local src = f:read('*a')
            f:close()
            v = tonumber(src:match('local SCALE = ([%d%.]+) ' .. SCALE_MARK))
        end)
        return v
    end
    local function writeDlgScale(mult)
        local okW = false
        base.pcall(function()
            local f = io.open(DLG_PATH, 'r')
            if not f then return end
            local src = f:read('*a')
            f:close()
            local rep, n = src:gsub('local SCALE = [%d%.]+ ' .. SCALE_MARK,
                string.format('local SCALE = %.2f -- CARRIERGUI_UI_SCALE', mult), 1)
            if n == 1 then
                local w = io.open(DLG_PATH, 'w')
                if w then w:write(rep); w:close(); okW = true end
            end
        end)
        return okW
    end
    local UI_SCALE = readDlgScale() or 1.0     -- what THIS session renders at
    do  -- reconcile saved intent (survives mod updates overwriting the dlg)
        local want = nil
        base.pcall(function()
            local f = io.open(lfs.writedir() .. 'carriergui_scale.txt', 'r')
            if f then
                local v = tonumber(f:read('*a'))
                f:close()
                if v and v >= 50 and v <= 250 then want = v / 100 end
            end
        end)
        if want and math.abs(want - UI_SCALE) > 0.001 then
            if writeDlgScale(want) then
                logInfo(string.format('UI scale: dlg set to %d%% (applies next DCS start)', want * 100))
            end
        end
    end
    carrier.uiScale = UI_SCALE
    carrier.writeDlgScale = writeDlgScale
    if UI_SCALE ~= 1.0 then logInfo(string.format('UI scale %d%%', UI_SCALE * 100)) end

    local function setBounds(name, x, y, w, h)
        local widg = carrier.window and carrier.window[name]
        if widg then
            base.pcall(function()
                local s = UI_SCALE
                widg:setBounds(math.floor(x * s + 0.5), math.floor(y * s + 0.5),
                               math.floor(w * s + 0.5), math.floor(h * s + 0.5))
            end)
        end
    end

    -- ── off-altitude flagging (beta58) ───────────────────────────────────
    -- Table altitude cells show the nearest 50 ft; >100 ft off the ASSIGNED
    -- marshal altitude turns the cell RED (setSkin swap — proven on statics
    -- by the LED bar).  Skins are rebuilt each window spawn so lineHeight
    -- tracks the live UI scale.
    local function mkRowSkin(color)
        return { params = { name = 'staticSkin', textWrapping = false },
                 states = { released = { [1] = { text = {
                     color = color, font = 'DejaVuLGCSansCondensed.ttf',
                     lineHeight = math.floor(14 * (UI_SCALE or 1) + 0.5) } } } } }
    end
    local ROWSKIN_STD = mkRowSkin('0xe0e0e0ff')
    local ROWSKIN_RED = mkRowSkin('0xff4040ff')
    local function rebuildRowSkins()
        ROWSKIN_STD = mkRowSkin('0xe0e0e0ff')
        ROWSKIN_RED = mkRowSkin('0xff4040ff')
        carrier._altRed = {}
        local lh = math.floor(32 * (UI_SCALE or 1) + 0.5)
        LED_SKIN_LIT = makeLedSkin('0x3ddc84ff', lh)
        LED_SKIN_DIM = makeLedSkin('0x26323aff', lh)
    end
    -- altFt: true altitude; assignedAng: angels (thousands) or nil = no check
    local function setAltCell(name, altFt, assignedAng)
        setText(name, string.format('%5d', math.floor(altFt / 50 + 0.5) * 50))
        local red = false
        if assignedAng then red = math.abs(altFt - assignedAng * 1000) > 100 end
        carrier._altRed = carrier._altRed or {}
        if carrier._altRed[name] ~= red then
            carrier._altRed[name] = red
            local w = carrier.window and carrier.window[name]
            if w then base.pcall(function() w:setSkin(red and ROWSKIN_RED or ROWSKIN_STD) end) end
        end
    end

    -- Conga line — the COUNTER-CLOCKWISE taxi/respot flow over the DECKBOSS deck
    -- image, traced from the deck-spotting diagram.  Coords are deck-image pixels
    -- (box x 10..530, y 54..193; BOW = left, island/starboard = top, port =
    -- bottom, stern = right).  Flow: clear the landing area (right) → forward up
    -- THE STREET on the starboard side → around the bow to CATS 1 & 2 → down
    -- through the crotch → back to the WAIST CATS 3 & 4.  Tunable schematic.
    -- TRACED FROM THE USER'S DRAWING (grid map, 2026-07-15): a closed LOOP —
    -- bow-cat JBDs → aft down THE STREET/SIXPACK lane past the island → around
    -- at the stern/fantail → forward along the landing-area edge → back up to
    -- the bow JBDs — plus a SPUR from the landing-edge down to the waist cats.
    -- {-1,-1} = pen-up break between the loop and the spur.
    local CONGA_ANCHORS = {
        { 186, 104 },   -- cat 1/2 JBD area
        { 238,  98 },   -- aft down THE STREET
        { 293,  97 },
        { 337, 100 },   -- inboard of the island
        { 381, 102 },
        { 425, 104 },
        { 465, 103 },   -- patio corner
        { 483, 112 },   -- around the stern
        { 480, 126 },
        { 440, 131 },   -- forward along the landing-area edge
        { 398, 129 },
        { 363, 133 },
        { 320, 131 },
        { 280, 131 },
        { 240, 129 },
        { 207, 130 },
        { 190, 118 },   -- up to close the loop at the bow JBDs
        { 186, 104 },
        {  -1,  -1 },   -- pen up
        { 363, 133 },   -- spur: branch off the landing edge
        { 385, 157 },   -- down to WAIST CATS 3 & 4
    }
    local CONGA_POOL = 56
    local function applyConga()
        local show = (carrier.tab == 'deckboss') and carrier.congaOn
        -- beta69: with the artwork installed the route is a second deck picture
        -- (art_deck_conga.tga) shown in place of the plain one; the dots stay
        -- parked.  Without it the dots below draw the route as before.
        local pic = carrier.art ~= nil and carrier.art.artConga == true
        setWidgetVisible('artConga', pic and show or false)
        if pic and carrier.tab == 'deckboss' then
            setWidgetVisible('dbImg',   not show and carrier.deckImgOk == true)
            setWidgetVisible('dbImgSG', not show and carrier.deckImgSG == true)
        end
        if pic or not show then
            for i = 1, CONGA_POOL do setBounds('congaDot' .. i, -300, -300, 8, 8) end
            return
        end
        -- walk the anchor polyline, a dot every ~16 px; {-1,-1} anchors are
        -- pen-up breaks (loop vs spur are separate strokes).
        local dots, seg = {}, 0
        for a = 1, #CONGA_ANCHORS - 1 do
            local x1, y1 = CONGA_ANCHORS[a][1],   CONGA_ANCHORS[a][2]
            local x2, y2 = CONGA_ANCHORS[a+1][1], CONGA_ANCHORS[a+1][2]
            if x1 >= 0 and x2 >= 0 then
                local dx, dy = x2 - x1, y2 - y1
                local len = math.sqrt(dx*dx + dy*dy)
                local steps = math.max(1, math.floor(len / 16 + 0.5))
                for s = 0, steps - 1 do
                    seg = seg + 1
                    if seg <= CONGA_POOL then
                        dots[seg] = { math.floor(x1 + dx * s / steps),
                                      math.floor(y1 + dy * s / steps) }
                    end
                end
            end
        end
        local last = CONGA_ANCHORS[#CONGA_ANCHORS]
        if seg < CONGA_POOL and last[1] >= 0 then
            seg = seg + 1
            dots[seg] = { last[1], last[2] }
        end
        for i = 1, CONGA_POOL do
            local p = dots[i]
            if p then setBounds('congaDot' .. i, p[1] - 4, p[2] - 4, 8, 8)
            else      setBounds('congaDot' .. i, -300, -300, 8, 8) end
        end
    end

    -- Light the last-commanded lights / beacon / conga choices (beta62).
    local function paintSys()
        carrier.sys = carrier.sys or {}
        for flag, e in base.pairs(SYS_FLAGS) do
            local sel = (carrier.sys[e[1]] == flag)
            setBtnSkin(e[2], sel and (e.off and FLAT.segSel or FLAT.segOn) or FLAT.seg)
        end
        for key in base.pairs(SYS_LED) do
            local busy = carrier.restart ~= nil and carrier.restart[key] ~= nil
            setWidgetVisible('led' .. key .. 'On', carrier.tab == 'deckboss' and busy)
            setBtnSkin('btn' .. key .. 'Restart', busy and FLAT.segOn or FLAT.seg)
        end
        setBtnSkin('btnDbCongaOn',  carrier.congaOn and FLAT.segOn or FLAT.seg)
        setBtnSkin('btnDbCongaOff', carrier.congaOn and FLAT.seg or FLAT.segSel)
        for cs, name in base.pairs({ I = 'btnCaseM1', II = 'btnCaseM2', III = 'btnCaseM3' }) do
            setBtnSkin(name, (carrier.recoveryCase == cs) and FLAT.segAmber or FLAT.seg)
        end
    end
    -- Active tab: amber text + the amber underline parked beneath it.
    local function paintTabs(tab)
        for t, name in base.pairs(TAB_BTN) do
            setBtnSkin(name, (t == tab) and FLAT.tabOn or FLAT.tab)
        end
        local order, w = carrier.tabOrder()
        setBounds('btnTabStack', -300, -300, 99, 26)
        setBounds('tabUnder', -300, -300, w, 2)
        for i, t in base.ipairs(order) do
            setBounds(TAB_BTN[t], 6 + (i - 1) * w, 4, w, 26)
            if t == tab then setBounds('tabUnder', 6 + (i - 1) * w, 29, w, 2) end
        end
    end

    local function showTab(tab)
        -- pre-login the LOGIN tab owns the window, no exceptions
        if tab ~= 'login' and not carrier.loggedIn then tab = 'login' end
        -- STACK exists in the instrument cases only
        if tab == 'stack' and carrier.recoveryCase ~= 'II' and carrier.recoveryCase ~= 'III' then tab = 'marshall' end
        carrier.tab = tab
        local loginVis    = (tab == 'login')
        local marshallVis = (tab == 'marshall')
        local towerVis    = (tab == 'tower')
        local lsoVis      = (tab == 'lso')
        local deckbossVis = (tab == 'deckboss')
        -- login owns the window until connected; tab bar hides with it
        for _, n in base.ipairs(LOGIN_WIDGETS) do setWidgetVisible(n, loginVis) end
        for _, n in base.ipairs(TAB_BAR)       do setWidgetVisible(n, not loginVis) end
        for _, n in base.ipairs(MARSHALL_WIDGETS) do setWidgetVisible(n, marshallVis) end
        for _, n in base.ipairs(TOWER_WIDGETS)    do setWidgetVisible(n, towerVis)    end
        for _, n in base.ipairs(LSO_WIDGETS)      do setWidgetVisible(n, lsoVis)      end
        for _, n in base.ipairs(DECKBOSS_WIDGETS) do setWidgetVisible(n, deckbossVis) end
        for _, n in base.ipairs(carrier.STACK_W)  do setWidgetVisible(n, tab == 'stack') end
        -- Case-specific drawings.  CASE II is a HYBRID — instrument marshal like
        -- III, visual terminal like I:
        --   TOWER — marshal-holding racetrack (t3*) for II & III; the 5 nm
        --           overhead circle (tc*) for CASE I only.
        --   LSO   — instrument glideslope final (l3*) for CASE III only; the
        --           visual overhead racetrack (p*/acft*) for I & II (CASE II
        --           completes the recovery with a visual break at the ship).
        local case       = carrier.recoveryCase
        local towerInstr = (case == 'II' or case == 'III')
        local lsoInstr   = (case == 'III')
        setWidgetVisible('btnTabStack', (not loginVis) and towerInstr)
        for _, n in base.ipairs(TOWER_C1) do setWidgetVisible(n, towerVis and not towerInstr) end
        -- beta70: the stack radar is on MARSHALL (circle for CASE I, marshal
        -- radial for II and III)
        for _, n in base.ipairs(carrier.stkC1) do setWidgetVisible(n, marshallVis and not towerInstr) end
        for _, n in base.ipairs(TOWER_C3) do setWidgetVisible(n, marshallVis and towerInstr)     end
        for _, n in base.ipairs(LSO_C1)   do setWidgetVisible(n, lsoVis   and not lsoInstr)   end
        for _, n in base.ipairs(LSO_C3)   do setWidgetVisible(n, lsoVis   and lsoInstr)       end
        -- Radar scope image overlay: only on MARSHALL, and only if the bundled
        -- TGA is present in the DCS install (else the dot rings show through).
        setWidgetVisible('mScopeImg', marshallVis and carrier.radarImgOk == true)
        setWidgetVisible('mScopeImgSG', marshallVis and carrier.radarImgSG == true)
        -- DECKBOSS deck image: show only when its TGA is installed; otherwise
        -- the dark frame + "run the LSO patch" hint show instead.
        setWidgetVisible('dbImg',        deckbossVis and carrier.deckImgOk == true)
        setWidgetVisible('dbImgSG',      deckbossVis and carrier.deckImgSG == true)
        setWidgetVisible('lblDbImgHint', deckbossVis and carrier.deckImgOk ~= true
                                         and carrier.deckImgSG ~= true)
        -- beta68 drawn artwork: the picture for this tab and case sits on top
        -- of the old dot-built drawing, which the dialog keeps one layer down.
        for _, a in base.ipairs(carrier.artList) do
            local on = (tab == a.tab) and carrier.art ~= nil and carrier.art[a.widget] == true
            if on and a.instr ~= nil then
                local instr = towerInstr                    -- the stack radar: II and III are instrument
                if a.tab == 'lso' or a.pat then instr = lsoInstr end
                on = (instr == a.instr)
            end
            if not a.conga then setWidgetVisible(a.widget, on) end      -- applyConga() below owns that one
        end
        if carrier.art and carrier.art.artMar then
            -- the old see-through ring overlay shares the picture's layer
            setWidgetVisible('mScopeImg', false)
            setWidgetVisible('mScopeImgSG', false)
        end
        -- shared status bar: noise on the login screen (bridge warnings are
        -- irrelevant before a mode is chosen) — hide it there
        setWidgetVisible('lblStatus', not loginVis)
        -- retired widgets (dlg keeps them; never shown)
        for _, n in base.ipairs(HIDDEN_WIDGETS) do setWidgetVisible(n, false) end
        applyConga()   -- re-draw / hide the conga overlay for this tab
        paintTabs(tab)
        paintSys()
        logInfo('tab -> ' .. tab)
    end

    -- ------------------------------------------------------ PLAT-cam NVG IPC ---
    -- We write the NVG gain as a percent ("0".."100") to Saved Games\DCS\
    -- carriergui_nvg.txt. The patched PLATCameraUI.lua reads it each frame
    -- and sets the PLAT widget color's ALPHA byte accordingly — the patched
    -- gui.fx then uses that alpha as a lerp mixer between the normal feed
    -- and the NVG-amplified output. 0% = normal feed, 100% = full NVG.
    -- File IPC because the SC dxgui dialog runs in a different Lua state.
    local NVG_FILE = 'carriergui_nvg.txt'
    local NVG_MISSING_TEXT = 'PLAT NVG patch missing - run Enable-LsoTools'

    -- Is the LSO-tools patch (PLATCameraUI.lua reader + gui.fx mixer) present in
    -- the DCS install?  true / false / nil (could not read).  Every DCS update
    -- restores the stock files, which leaves the dial dead and the feed green.
    local function lsoPatchInstalled()
        local function has(rel, marker)
            local ok, r = base.pcall(function()
                local f = io.open(rel, 'r')
                if not f then return nil end
                local s = f:read('*a') or ''
                f:close()
                return s:find(marker, 1, true) ~= nil
            end)
            if ok then return r end
            return nil
        end
        local luaRel = 'Mods\\tech\\Supercarrier\\PLATCameraUI\\PLATCameraUI.lua'
        local lua = has(luaRel, 'CARRIERGUI_LSO_TOOLS')
        if lua == false then lua = has(luaRel, 'PLATCAM_NVG_v1') end   -- standalone PlatCamNVG patch
        local fx = has('Bazar\\shaders\\MissionEditor\\gui.fx', '_amp')
        return lua, fx
    end

    local function writeNvgState()
        local path = lfs.writedir() .. NVG_FILE
        local ok, err = base.pcall(function()
            local f = io.open(path, 'w')
            if f then
                f:write(tostring(carrier.nvgGain))
                f:close()
            end
        end)
        if not ok then logErr('NVG file write failed: ' .. tostring(err)) end
    end

    local function updateNvgDisplay()
        if not carrier.window then return end
        local g = carrier.nvgGain
        -- Big centre readout: "OFF" at zero, "NN%" otherwise.
        if carrier.window.lblNvgVal then
            local txt = (g <= 0) and 'OFF' or (tostring(g) .. '%')
            -- DCS updates wipe the PLAT shader patch; without it the dial does
            -- nothing and the feed stays stock green.  Don't pretend otherwise.
            if carrier.nvgPatch == 'onoff' then txt = (g <= 0) and 'OFF' or 'ON' end
            if carrier.nvgPatch == false then txt = 'N/A' end
            base.pcall(function() carrier.window.lblNvgVal:setText(txt) end)
        end
        setBtnSkin('btnNvgOff', (g <= 0) and FLAT.segSel or FLAT.seg)
        setBtnSkin('btnNvgOn',  (g > 0)  and FLAT.segOn  or FLAT.seg)
        -- 10 LED bar segments. Segment N (1..10) lit IFF gain >= N*10.
        for i = 1, 10 do
            local led = carrier.window['ledNvg' .. i]
            if led then
                local skin = (g >= i * 10) and LED_SKIN_LIT or LED_SKIN_DIM
                base.pcall(function() led:setSkin(skin) end)
            end
        end
        -- lblNvgState is now the shared LSO-tab status line; the bridge-probe
        -- handler drives it. NVG status is conveyed by the big readout text.
    end

    -- =====================================================================
    -- v1.1 LSO additions: DECK / WIRE / ZOOM file IPC + ship status read
    -- =====================================================================

    -- File names under lfs.writedir(). The patched PLATCameraUI reads these
    -- each frame and calls the appropriate Supercarrier function (setFoulDeck,
    -- setDesiredRope, adjustGate). The hook also reads carriergui_shipstate.txt
    -- (written by the bridge) for the live HDG / wind readouts.
    local FOUL_FILE       = 'carriergui_foul.txt'
    local WIRE_FILE       = 'carriergui_wire.txt'
    local ZOOM_FILE       = 'carriergui_zoom.txt'
    local SHIPSTATE_FILE  = 'carriergui_shipstate.txt'

    -- PLAT FOV table for the zoom stepper. Index 0 = "DEFAULT" = let DCS's
    -- own dynamic zoom run (the patched lua skips adjustGate when fov=0).
    -- Indices 1..3 override with progressively narrower FOVs.
    local ZOOM_LEVELS = {
        [0] = {label = 'DEFAULT', fov =  0},  -- 0 = no override; DCS controls
        [1] = {label = 'MED',     fov = 30},
        [2] = {label = 'TIGHT',   fov = 18},
        [3] = {label = 'TELE',    fov = 10},
    }

    local function writeStateFile(name, body)
        local path = lfs.writedir() .. name
        local ok, err = base.pcall(function()
            local f = io.open(path, 'w')
            if f then f:write(body); f:close() end
        end)
        if not ok then logErr(name .. ' write failed: ' .. tostring(err)) end
    end

    local function writeFoulState()
        writeStateFile(FOUL_FILE, carrier.foulDeck and '1' or '0')
    end
    local function writeWireState()
        writeStateFile(WIRE_FILE, tostring(carrier.desiredWire))
    end
    local function writeZoomState()
        local lvl = ZOOM_LEVELS[carrier.platZoom] or ZOOM_LEVELS[0]
        writeStateFile(ZOOM_FILE, tostring(lvl.fov))
    end

    -- v1.3: WIRE / DECK / ZOOM buttons were retired (they didn't reliably
    -- drive in-game state).  This function is a no-op kept so the few
    -- legacy call sites (RESET CAM, initial setup) don't have to be
    -- surgically edited.
    local function updateLsoDisplay() end

    -- Ship state reader. The bridge writes carriergui_shipstate.txt with
    -- key=value lines every ~1s. The hook reads it on the same cadence and
    -- updates the SHIP readout labels.
    local function parseShipState(text)
        local s = {}
        for line in text:gmatch('[^\r\n]+') do
            -- NOTE: [%w_] not %w — Lua %w excludes underscore, which silently
            -- broke every underscore key (wind_from/wind_kts/head_kts/...).
            local k, v = line:match('^([%w_]+)=(.+)$')
            if k then s[k] = v end
        end
        return s
    end

    -- ── Magnetic variation ───────────────────────────────────────────────
    -- DCS carrier ops — BRC, marshal radials, TACAN, ICLS — are all MAGNETIC,
    -- but every heading we read is TRUE (mission getPosition() and the Olympus
    -- feed).  We keep TRUE internally so ALL scope/racetrack geometry stays
    -- correct, and convert to magnetic ONLY at the text readouts via mag().
    -- Variation is a per-theatre estimate from the carrier's lat/lon (good to
    -- ~1-2°, within BRC rounding); unknown location -> 0 (= true, no change).
    local MAGVAR_ZONES = {
        -- latMin,latMax,  lonMin, lonMax,  magvarEast(+)
        {  39, 48,    36,   48,   8 },   -- Caucasus (Black Sea / Georgia, ~2026 WMM)
        {  23, 31,    47,   60,   2 },   -- Persian Gulf
        {  31, 38,    32,   43,   5 },   -- Syria
        {  26, 31,    32,   35,   5 },   -- Sinai
        {  33, 39,  -119, -113,  12 },   -- Nevada (NTTR)
        {  47, 52,    -6,    3,  -1 },   -- Normandy / Channel
        {  12, 16,   143,  147,   1 },   -- Marianas
        {  66, 72,    14,   42,  15 },   -- Kola
        {  28, 40,    59,   75,   3 },   -- Afghanistan
    }
    -- EXACT declination via DCS's own lua-magvar.dll — the same call the
    -- Mission Editor status bar uses (me_statusbar.lua):
    --   require('magvar'); magvar.init(month, year); get_mag_decl(lat, lon) → RADIANS
    -- Per-position AND per-mission-date, so it matches the jets' HSI exactly
    -- (the hand table was ~2° off vs the miz).  Zone table stays as fallback.
    local _mv = nil
    do
        local okMV, mv = base.pcall(require, 'magvar')
        if okMV and type(mv) == 'table' and mv.get_mag_decl then _mv = mv end
    end
    local _mvInited = false
    local function magvarFor(lat, lon)
        if not lat or not lon then return 0 end
        if _mv then
            if not _mvInited then
                base.pcall(function()
                    local d = DCS.getCurrentMission().mission.date
                    _mv.init(d.Month or 6, d.Year or 2016)
                end)
                _mvInited = true   -- init once per mission (reset on sim stop)
            end
            local okD, decl = base.pcall(_mv.get_mag_decl, lat, lon)
            if okD and type(decl) == 'number' then return math.deg(decl) end
        end
        for _, z in base.ipairs(MAGVAR_ZONES) do
            if lat >= z[1] and lat <= z[2] and lon >= z[3] and lon <= z[4] then
                return z[5]
            end
        end
        return 0
    end
    carrier.resetMagvarInit = function() _mvInited = false end
    -- Heading -> MAGNETIC for display (integer, 0..359).  The game's "magnetic"
    -- is the map-grid heading minus variation, and its own readouts cut the
    -- decimals off instead of rounding (PLAT cam: string.format('SH %03d DEG')
    -- of 263.7 shows 263).  Do the same so BRC here matches the PLAT cam.
    local function mag(h)
        if not h then return h end
        return math.floor((h - (carrier.magvar or 0)) % 360 + 0.0001) % 360
    end
    carrier.mag = mag   -- expose for readers defined earlier in the file

    local function readShipState()
        -- v1.3-beta29: primary source is the mission query (carrier.q.ship);
        -- the bridge file only exists on desanitized servers.
        local content = (carrier.q and carrier.q.ship) or ''
        if content == '' and not carrier.olympusActive then
            local ok, c = base.pcall(function()
                local f = io.open(lfs.writedir() .. SHIPSTATE_FILE, 'r')
                if not f then return nil end
                local t = f:read('*a')
                f:close()
                return t
            end)
            if ok and c then content = c end
        end
        if content == '' then return end
        local s = parseShipState(content)
        -- Magnetic variation for this carrier's location (drives mag() readouts).
        -- Only recompute when a location is present, so a lat/lon-less poll (e.g.
        -- a transient coord.LOtoLL failure) keeps the last-good value instead of
        -- snapping every heading by ~magvar for one frame.
        if s.lat and s.lon then
            carrier.magvar = magvarFor(tonumber(s.lat), tonumber(s.lon))
        end
        carrier.shipSpd       = tonumber(s.spd) or carrier.shipSpd
        carrier.shipHdg       = tonumber(s.hdg)
        carrier.shipWindFrom  = tonumber(s.wind_from)
        carrier.shipWindKts   = tonumber(s.wind_kts)
        carrier.shipHeadKts   = tonumber(s.head_kts)
        carrier.shipCrossKts  = tonumber(s.cross_kts)
        carrier.callsign      = s.callsign or carrier.callsign
        carrier.altimeter     = s.altimeter or carrier.altimeter
        carrier.shipFB        = tonumber(s.fb) or carrier.shipFB
        carrier.shipTod       = tonumber(s.tod) or carrier.shipTod
        carrier.shipId        = tonumber(s.id) or carrier.shipId
        -- (elevator args now come from pollElevatorArgs, which is independent of
        -- data mode so the instrument works even sitting on the login tab)
        -- Live weather → cloud/vis text used by the marshal call AND the blurb.
        carrier.wxCloudDens = tonumber(s.cloud_dens) or carrier.wxCloudDens
        carrier.wxCloudBase = tonumber(s.cloud_base) or carrier.wxCloudBase
        carrier.wxVisM      = tonumber(s.vis_m) or carrier.wxVisM
        carrier.wxPrecip    = tonumber(s.precip) or carrier.wxPrecip
        if not carrier.window then return end
        if carrier.window.lblShipHdg then
            local txt = carrier.shipHdg and ('HDG: ' .. string.format('%03d', mag(carrier.shipHdg)) .. '°M') or 'HDG: --'
            base.pcall(function() carrier.window.lblShipHdg:setText(txt) end)
        end
        if carrier.window.lblShipWind then
            local txt = 'Wind: --'
            if carrier.shipWindFrom and carrier.shipWindKts then
                txt = string.format('Wind %03d/%d  (%dH/%dX)',
                    carrier.shipWindFrom, carrier.shipWindKts,
                    carrier.shipHeadKts or 0, carrier.shipCrossKts or 0)
            elseif carrier.olympusActive and carrier.shipSpd then
                -- Olympus feed has no ambient wind; show the ship's own speed
                -- (the dominant WOD component when steaming into the wind).
                txt = string.format('Ship %d kt  (ambient wind: local mode)', carrier.shipSpd)
            end
            base.pcall(function() carrier.window.lblShipWind:setText(txt) end)
        end
    end

    -- ── Olympus-mode weather backfill ────────────────────────────────────
    -- The Olympus units feed carries NO QNH/weather/wind, but a CLIENT sitting
    -- in the mission holds the mission's static weather locally via
    -- DCS.getCurrentMission().  Fill the gaps from there (was: altimeter stuck
    -- on the 29.92 default while the miz said 29.45).  Same field conventions
    -- as CG_QUERY server-side: qnh mmHg/25.4 → inHg; atGround.dir = FROM.
    local function readClientMissionWx()
        local okM, wx = base.pcall(function()
            return DCS.getCurrentMission().mission.weather
        end)
        if not okM or type(wx) ~= 'table' then return end
        if wx.qnh then carrier.altimeter = string.format('%.2f', wx.qnh / 25.4) end
        base.pcall(function()
            local c = wx.clouds
            if c then
                carrier.wxCloudDens = c.density or carrier.wxCloudDens
                if c.base then carrier.wxCloudBase = math.floor(c.base * 3.28084) end
                carrier.wxPrecip = c.iprecptns or carrier.wxPrecip
            end
            if wx.visibility and wx.visibility.distance then
                carrier.wxVisM = wx.visibility.distance
            end
        end)
        base.pcall(function()
            local g = wx.wind and wx.wind.atGround
            if not g then return end
            local spdMs = g.speed or 0
            -- MIZ CONVENTION: weather.wind.*.dir is the direction the wind blows
            -- TOWARD (the ME UI converts to FROM for display; weather injectors
            -- add 180 when writing).  FROM = dir + 180.
            carrier.shipWindFrom = math.floor((g.dir or 0) + 180.5) % 360
            carrier.shipWindKts  = math.floor(spdMs * 1.94384 + 0.5)
            -- over-deck components on the angled deck (ambient + ship motion),
            -- mirroring CG_QUERY's decomposition signs
            if carrier.shipHdg and carrier.shipSpd then
                local toR  = math.rad((g.dir or 0) % 360)   -- stored dir IS "toward"
                local wN, wE = math.cos(toR) * spdMs, math.sin(toR) * spdMs
                local shR  = math.rad(carrier.shipHdg)
                local sMs  = (carrier.shipSpd or 0) / 1.94384
                local relN, relE = wN - math.cos(shR) * sMs, wE - math.sin(shR) * sMs
                local fbR = math.rad((carrier.shipHdg - 9) % 360)
                local fdx, fdz = math.cos(fbR), math.sin(fbR)
                local fwd = relN * fdx + relE * fdz
                local crs = relN * (-fdz) + relE * fdx
                carrier.shipHeadKts  = math.floor(-fwd * 1.94384 + 0.5)
                carrier.shipCrossKts = math.floor(crs * 1.94384 + 0.5)
            end
        end)
    end

    -- Recovery events tailing: read carriergui_lso_events.txt (bridge appends
    -- when inbound aircraft cross CASE III milestones) and show last 3 lines.
    local LSO_EVENTS_FILE = 'carriergui_lso_events.txt'

    local function readLsoEvents()
        -- The events file is written ONLY by the mission bridge (CASE III
        -- milestone crossings).  In Olympus mode there's no bridge, so the file
        -- on disk is stale from a previous local session — don't show it.
        if carrier.olympusActive then
            if carrier.window then
                base.pcall(function() carrier.window.lblEvent1:setText('(recovery events: local / bridge mode only)') end)
                base.pcall(function() carrier.window.lblEvent2:setText('') end)
                base.pcall(function() carrier.window.lblEvent3:setText('') end)
            end
            return
        end
        local path = lfs.writedir() .. LSO_EVENTS_FILE
        local ok, content = base.pcall(function()
            local f = io.open(path, 'r')
            if not f then return nil end
            local c = f:read('*a')
            f:close()
            return c
        end)
        if not ok or not content or content == '' then return end
        local lines = {}
        for line in content:gmatch('[^\r\n]+') do
            table.insert(lines, line)
        end
        if #lines == 0 then return end
        -- Take last 3 (most-recent at the bottom of the file).
        local last3 = { '', '', '' }
        local idx = 1
        for i = math.max(1, #lines - 2), #lines do
            last3[idx] = lines[i] or ''
            idx = idx + 1
        end
        if not carrier.window then return end
        for i = 1, 3 do
            local w = carrier.window['lblEvent' .. i]
            if w then base.pcall(function() w:setText(last3[i]) end) end
        end
    end

    -- =====================================================================
    -- v1.3-beta29: MISSION QUERY — the hook pulls all live data itself via
    -- net.dostring_in('server', chunk).  Field debugging found DCS's default
    -- MissionScripting.lua sanitizes io/lfs/os in the mission env, so the
    -- bridge can NEVER write IPC files on a stock install — every
    -- bridge→file→hook feature was silently dead.  dostring_in returns the
    -- data as a string instead: no file I/O in the sanitized env, and the
    -- radar/roster feeds no longer require a patched mission at all.
    -- The bridge file-writers remain for desanitized dedicated servers;
    -- readers below fall back to the files when the query returns nothing.
    --
    -- The chunk persists tracking state in the mission env via __CGQ
    -- (first-seen times, Charlie/commence marks, modex map from
    -- env.mission onboard_num — the ME "Tail #" field).
    -- Returns 5 sections joined by '\n@@\n': SHIP / STACK / CCZ / PATTERN / DECK.
    local CG_QUERY = [==[
local okQ, resQ = pcall(function()
    __CGQ = __CGQ or { fs = {}, ln = {}, ch = {}, co = {} }
    local Q = __CGQ
    local NM = 1852.0

    -- one-time modex map: unit name -> ME Tail# (onboard_num)
    if not Q.mx then
        Q.mx = {}
        pcall(function()
            for _, coa in pairs(env.mission.coalition) do
                if type(coa) == 'table' and coa.country then
                    for _, ctry in pairs(coa.country) do
                        for _, cat in pairs({'plane', 'helicopter'}) do
                            if ctry[cat] and ctry[cat].group then
                                for _, grp in pairs(ctry[cat].group) do
                                    for _, un in pairs(grp.units or {}) do
                                        if un.name and un.onboard_num and tostring(un.onboard_num) ~= '' then
                                            -- Unit:getName() returns the RAW ME unit name, so key by
                                            -- that directly.  ALSO key by the dict-resolved name for
                                            -- localized missions (getValueDictByKey alone returns nil
                                            -- for plain names — the old bug that emptied this map).
                                            local board = tostring(un.onboard_num)
                                            Q.mx[un.name] = board
                                            local okr, resolved = pcall(env.getValueDictByKey, un.name)
                                            if okr and resolved and resolved ~= '' and resolved ~= un.name then
                                                Q.mx[resolved] = board
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end)
    end

    local function norm(a) a = a % 360 if a < 0 then a = a + 360 end return a end
    local function angDelta(a, b) return (a - b + 540) % 360 - 180 end

    -- find first CVN
    local carrier = nil
    for _, side in pairs({coalition.side.BLUE, coalition.side.RED, coalition.side.NEUTRAL}) do
        local groups = coalition.getGroups(side, Group.Category.SHIP)
        if groups then
            for _, g in pairs(groups) do
                if g:isExist() then
                    for _, u in pairs(g:getUnits() or {}) do
                        if u:isExist() then
                            local tn = u:getTypeName() or ''
                            if tn:find('CVN') or tn:find('Stennis') or tn:find('VINSON') or tn:find('Forrestal') then
                                carrier = u
                                break
                            end
                        end
                    end
                end
                if carrier then break end
            end
        end
        if carrier then break end
    end
    if not carrier then return '\n@@\n\n@@\n\n@@\n\n@@\n' end

    local cp  = carrier:getPoint()
    local cpx = carrier:getPosition().x
    -- DCS convention: +x = north, +z = east.  hdg = atan2(east, north).
    local hdg = norm(math.deg(math.atan2(cpx.z, cpx.x)))
    local fb  = norm(hdg - 9)   -- CVN angled deck

    -- ship state — robust: hdg + fb always emitted; wind in its own pcall so a
    -- getWind failure can't wipe the rest; mission-weather fallback if the
    -- live wind query is unavailable.
    local shipLines = {}
    -- ONE decimal: rounding to whole degrees BEFORE the magvar subtraction caused
    -- +-1 deg display disagreements vs the game (double rounding)
    shipLines[#shipLines + 1] = string.format('hdg=%.1f', hdg)
    shipLines[#shipLines + 1] = string.format('fb=%.1f', fb)
    -- carrier lat/lon → the hook derives magnetic variation for BRC/radials.
    pcall(function()
        local lat, lon = coord.LOtoLL(cp)
        shipLines[#shipLines + 1] = 'lat=' .. string.format('%.4f', lat)
        shipLines[#shipLines + 1] = 'lon=' .. string.format('%.4f', lon)
    end)
    pcall(function()
        local v = carrier:getVelocity()
        shipLines[#shipLines + 1] = 'spd=' .. math.floor(math.sqrt(v.x*v.x + v.z*v.z) * 1.94384 + 0.5)
    end)
    -- carrier runtime object id — the ELEVATOR tab feeds this to the GUI-state
    -- setElevatorCommand(shipId, ...).  Unit:getID() is the sim object id the
    -- AirBoss screens key their room by.
    pcall(function() shipLines[#shipLines + 1] = 'id=' .. tostring(carrier:getID()) end)
    -- (elevator animation args are read by the standalone CG_ELEV_QUERY poller,
    -- which runs regardless of login/data mode — see pollElevatorArgs)

    local gotWind = false
    pcall(function()
        local w = atmosphere.getWind({x = cp.x, y = cp.y + 18, z = cp.z})
        if not w then return end
        local wspd = math.sqrt(w.x * w.x + w.z * w.z)
        if wspd < 0.05 then
            shipLines[#shipLines + 1] = 'wind_from=0'
            shipLines[#shipLines + 1] = 'wind_kts=0'
            gotWind = true
            return
        end
        local wfrom = norm(math.deg(math.atan2(w.z, w.x)) + 180)
        shipLines[#shipLines + 1] = 'wind_from=' .. math.floor(wfrom + 0.5)
        shipLines[#shipLines + 1] = 'wind_kts='  .. math.floor(wspd * 1.94384 + 0.5)
        gotWind = true
        pcall(function()
            local vel = carrier:getVelocity()
            local relx, relz = w.x - vel.x, w.z - vel.z
            -- Decompose the relative (over-deck) wind onto the ANGLED DECK
            -- (FB), not the ship centerline (BRC).  Turned into wind, the
            -- centerline crosswind is ~0; what matters for landing is the
            -- component across the angled landing area (BRC-9 deg).
            local fbR = math.rad(fb)
            local fdx, fdz = math.cos(fbR), math.sin(fbR)
            local fwd = relx * fdx + relz * fdz
            local crs = relx * (-fdz) + relz * fdx
            shipLines[#shipLines + 1] = 'head_kts='  .. math.floor(-fwd * 1.94384 + 0.5)
            shipLines[#shipLines + 1] = 'cross_kts=' .. math.floor(crs * 1.94384 + 0.5)
        end)
    end)
    -- Fallback: mission-editor ground wind.  MIZ stores dir as the direction
    -- the wind blows TOWARD (ME UI shows FROM) — convert: FROM = dir + 180.
    if not gotWind then
        pcall(function()
            local g = env.mission.weather.wind.atGround
            if g then
                shipLines[#shipLines + 1] = 'wind_from=' .. math.floor((g.dir or 0) + 180.5) % 360
                shipLines[#shipLines + 1] = 'wind_kts='  .. math.floor((g.speed or 0) * 1.94384 + 0.5)
            end
        end)
    end

    -- mission time-of-day (for EAT): start_time is seconds since midnight.
    pcall(function()
        local st = (env.mission and env.mission.start_time) or 43200
        shipLines[#shipLines + 1] = 'tod=' .. math.floor(st + timer.getTime())
    end)

    -- beta14: carrier RADIO CODENAME (not ship name) + altimeter for the
    -- scripted marshal readout.  Codenames are the controller callsigns
    -- pilots actually hear.
    pcall(function()
        -- AUTHORITATIVE DCS ATC callsigns (Scripts/Speech/common.lua, MARSHAL-NN).
        local CS = {
            CVN_71 = 'Rough Rider',      -- Theodore Roosevelt (MARSHAL-71)
            CVN_72 = 'Union',            -- Abraham Lincoln     (MARSHAL-72)
            CVN_73 = 'Warfighter',       -- George Washington   (MARSHAL-73)
            CVN_74 = 'Courage',          -- John C. Stennis     (MARSHAL-74)
            CVN_75 = 'Lone Warrior',     -- Harry S. Truman     (MARSHAL-75)
            Stennis = 'Courage',         -- older Stennis asset
            Forrestal = 'Forrestal',
            VINSON = 'Gold Eagle',       -- Carl Vinson         (MARSHAL-70)
        }
        local tn = carrier:getTypeName() or ''
        local cs = CS[tn]
        if not cs then for k, v in pairs(CS) do if tn:find(k) then cs = v break end end end
        shipLines[#shipLines + 1] = 'callsign=' .. (cs or (carrier:getName() or 'Mother'))
        local qnh = 760
        if env and env.mission and env.mission.weather and env.mission.weather.qnh then
            qnh = env.mission.weather.qnh
        end
        shipLines[#shipLines + 1] = string.format('altimeter=%.2f', qnh / 25.4)
    end)

    -- Live weather so the marshal call + blurb MATCH the mission: cloud density
    -- (0-10), cloud base (ft), surface visibility (m, reduced by fog/dust), and
    -- precipitation (0 none / 1 rain / 2 thunderstorm).  All nil-guarded.
    pcall(function()
        local wx = env and env.mission and env.mission.weather
        if not wx then return end
        local dens = (wx.clouds and wx.clouds.density) or 0
        local base = (wx.clouds and wx.clouds.base) or 0
        shipLines[#shipLines + 1] = 'cloud_dens=' .. math.floor(dens + 0.5)
        shipLines[#shipLines + 1] = 'cloud_base=' .. math.floor(base * 3.28084 + 0.5)
        local vis = (wx.visibility and wx.visibility.distance) or 80000
        if wx.enable_fog and wx.fog and wx.fog.visibility and wx.fog.visibility < vis then
            vis = wx.fog.visibility
        end
        if wx.enable_dust and wx.dust_density and wx.dust_density > 0 and wx.dust_density < vis then
            vis = wx.dust_density
        end
        shipLines[#shipLines + 1] = 'vis_m=' .. math.floor(vis + 0.5)
        local precip = (wx.clouds and wx.clouds.iprecptns) or 0
        shipLines[#shipLines + 1] = 'precip=' .. math.floor(precip + 0.5)
    end)

    local stackRaw, ccz, pattern, deck = {}, {}, {}, {}
    local now = timer.getTime()
    local seen = {}

    for _, side in pairs({coalition.side.BLUE, coalition.side.RED, coalition.side.NEUTRAL}) do
        local groups = coalition.getGroups(side, Group.Category.AIRPLANE)
        if groups then
            for _, g in pairs(groups) do
                if g:isExist() then
                    for _, u in pairs(g:getUnits() or {}) do
                        pcall(function()
                            if not u:isExist() then return end
                            local name = u:getName() or ''
                            -- IDENTIFIER: prefer the ME Tail#/modex; else the
                            -- radio CALLSIGN (unique per flight: Shell11);
                            -- never the trailing digit of the unit name — that
                            -- collapses every AI flight to "1" and they collide.
                            local okc, cs = pcall(function() return u:getCallsign() end)
                            cs = (okc and cs) or ''
                            local modex = Q.mx[name]
                            if not modex or modex == '' then
                                modex = (cs ~= '' and cs) or name
                            end
                            if modex == '' then return end

                            -- Support aircraft (tankers / AWACS) are IGNORED —
                            -- they aren't part of a recovery.  Detect by TYPE and
                            -- by CALLSIGN (catches an A-6E flying as "Shell", an
                            -- E-2 as "Wizard", etc.) and skip them entirely.
                            local tn = u:getTypeName() or ''
                            local support =
                                   tn:find('KC%-?130') or tn:find('KC%-?135') or tn:find('KC135')
                                or tn:find('Tanker')  or tn:find('IL%-78')
                                or tn:find('E%-3')     or tn:find('E%-2')   or tn:find('A%-50')
                                or tn:find('KJ%-2000') or tn:find('AWACS')  or tn:find('Tu%-95')
                                -- A-6 = the F-14 community's recovery tanker (buddy stores)
                                or tn:find('A%-6')     or tn:find('A_6')    or tn:find('Intruder')
                                or cs:find('Shell')  or cs:find('Texaco') or cs:find('Arco')
                                or cs:find('Mobil')  or cs:find('Roman')
                                or cs:find('Wizard') or cs:find('Magic')  or cs:find('Overlord')
                                or cs:find('Focus')  or cs:find('Darkstar') or cs:find('Sentry')
                            if support then return end   -- tankers/AWACS: ignore entirely
                            -- helos are shown (carrier ops) but marked so the
                            -- on-station guard bird can be suppressed below.
                            local okH, isHelo = pcall(function() return u:hasAttribute('Helicopters') end)
                            isHelo = okH and isHelo
                            local role = isHelo and 'HELO' or 'REC'

                            local up = u:getPoint()
                            local dx, dz = up.x - cp.x, up.z - cp.z
                            local nm  = math.sqrt(dx * dx + dz * dz) / NM
                            local brg = norm(math.deg(math.atan2(dz, dx)))
                            local altM = up.y
                            local altFt = math.floor(altM * 3.28084)
                            local vel = u:getVelocity()
                            local ias = math.floor(math.sqrt(vel.x * vel.x + vel.z * vel.z) * 1.94384)
                            local achdg = norm(math.deg(math.atan2(vel.z, vel.x)))
                            local inAir = u:inAir()
                            -- suppress the airborne on-station plane-guard helo
                            -- (close + low); recovering helos still show.
                            if isHelo and inAir and nm < 3 and altFt < 1000 then return end

                            seen[modex] = true
                            if not Q.fs[modex] then Q.fs[modex] = now end
                            local inT = math.floor(now - Q.fs[modex])

                            local lastNm = Q.ln[modex] or nm
                            local closing = (nm < lastNm - 0.05)
                            Q.ln[modex] = nm

                            -- On deck ONLY if it's actually sitting/taxiing on the
                            -- deck: low ground speed AND inside the deck footprint
                            -- (~333 m long x ~77 m wide, plus the angled-deck
                            -- overhang to port).  This rejects (a) a unit well
                            -- astern (plane-guard / orbiting tanker) by footprint,
                            -- and (b) an aircraft flying low OVER the deck — which
                            -- can momentarily read not-inAir — by speed.  DCS
                            -- auto-callsigns mean a transiting tanker shows as
                            -- "Arco/Texaco/Shell", so this keeps fly-overs off.
                            -- Deck-frame position relative to the ship (metres):
                            -- acAhead(+) = toward the bow along the BRC, acStbd(+)
                            -- = to starboard.  Shared by the on-deck test, the
                            -- pattern classifier, AND the LSO live relative plot.
                            local acAhead = dx * cpx.x  + dz * cpx.z
                            local acStbd  = dx * (-cpx.z) + dz * cpx.x

                            if (not inAir) and ias < 50 then
                                if math.abs(acAhead) < 185 and acStbd > -65 and acStbd < 55 then
                                    deck[#deck + 1] = modex .. '|' .. math.floor(acAhead + 0.5) .. '|' .. math.floor(acStbd + 0.5)
                                end
                            end
                            if not inAir then return end

                            -- CASE I pattern classification — models the actual
                            -- left-hand overhead pattern using the jet's deck-
                            -- frame position AND its heading (not just bearing):
                            --   dBRC ~ 0  -> flying up the BRC (upwind),
                            --   dREC ~ 0  -> flying downwind (reciprocal).
                            -- Flow: INITIAL up the starboard side ~800' -> BREAK
                            -- over the bow -> DOWNWIND to port ~1.2 nm / 600' ->
                            -- ABEAM -> 180 (descending left turn ~300') -> GROOVE
                            -- (lined up on final, low, closing) -> TRAP.
                            -- Thresholds in metres/deg — TUNE vs live AI.
                            -- beta69: the landing pattern tops out at 1,200 ft (spin);
                            -- the overhead stack starts at 2,000.  Above 1,600 ft a jet
                            -- is holding, whatever its heading, and gets no pattern name.
                            local point = 'enroute'
                            if nm <= 4 and altM > 490 then
                                point = 'STACK'
                            elseif nm <= 4 then
                                local dBRC  = math.abs(angDelta(achdg, hdg))
                                local dREC  = math.abs(angDelta(achdg, norm(hdg + 180)))
                                if nm < 0.45 and altM < 90 then
                                    point = 'TRAP'
                                elseif acAhead < 300 and math.abs(acStbd) < 650 and altM < 150 and closing and dBRC < 60 then
                                    point = 'GROOVE'
                                elseif acStbd < -650 and dREC < 55 then
                                    if acAhead > 350 then point = 'DOWNWIND'
                                    elseif acAhead > -550 then point = 'ABEAM'
                                    else point = '180' end
                                elseif acStbd < -300 and acAhead < -250 and altM < 175 then
                                    point = '180'
                                elseif acStbd > -550 and dBRC < 45 and altM > 165 then
                                    point = 'INITIAL'
                                elseif altM > 150 and dBRC >= 45 and dBRC <= 130 and acAhead > -300 then
                                    point = 'BREAK'
                                else
                                    point = 'pattern'
                                end
                            end

                            -- Deck-frame position of the aircraft, relative to
                            -- the ship: jx = nm to STARBOARD (+) / port (-),
                            -- jy = nm AHEAD (+) along the final bearing.  This
                            -- is what the TOWER overhead circle plots, and what
                            -- drives the point-3 auto-commence.
                            local fbR = math.rad(fb)
                            local jy  = ( dx * math.cos(fbR) + dz * math.sin(fbR)) / NM
                            local jx  = (-dx * math.sin(fbR) + dz * math.cos(fbR)) / NM
                            -- Phase around the CASE I holding circle: 5 nm ACROSS,
                            -- tangent to the BRC with point 1 overhead the ship, so
                            -- its centre is 2.5 nm to PORT (beta69: was 5 nm, which
                            -- put point 3 at the centre).  Measured in the ship's
                            -- heading frame.  pt1 = 0deg, pt2 = 90, pt3 = 180, pt4 = 270.
                            local PR    = 2.5
                            local phase = norm(math.deg(math.atan2(acAhead / NM, acStbd / NM + PR)))

                            -- HOLD / CHARLIE / COMMENCING state machine.  A jet
                            -- only commences once it has been Charlie'd (from the
                            -- TOWER panel); it then auto-commences when it swings
                            -- through point 3 (far side of the circle from the
                            -- boat) or is clearly rolling into the groove.
                            local state = 'HOLD'
                            if Q.co[modex] then
                                state = 'COMMENCING'
                            elseif Q.ch[modex] then
                                local atPt3   = (nm < 12) and (math.abs(angDelta(phase, 180)) < 35)
                                local onFinal = (altM < 250) and (nm < 3) and closing
                                if atPt3 or onFinal then
                                    Q.co[modex] = true
                                    state = 'COMMENCING'
                                else
                                    state = 'CHARLIE'
                                end
                            end

                            if nm < 25 then
                                -- carry deck-frame jx/jy (nm, ship-relative) for
                                -- the overhead circle + tables.
                                stackRaw[#stackRaw + 1] = {
                                    modex = modex, altFt = altFt, ias = ias,
                                    inT = inT, point = point, state = state,
                                    jx = jx, jy = jy,
                                }
                            end
                            if nm < 60 and nm > 8 then
                                ccz[#ccz + 1] = string.format('%s|%d|%.1f|%d|%d|%s|%d', modex, math.floor(brg + 0.5), nm, altFt, ias, role, math.floor(achdg + 0.5))
                            end
                            if nm < 12 then
                                -- modex|alt|ias|point|acAhead|acStbd  (metres,
                                -- deck-frame).  Out to 12 nm so the CASE III LSO
                                -- approach profile sees the platform (10 nm);
                                -- CASE I only uses the <5 nm pattern points.
                                pattern[#pattern + 1] = string.format('%s|%d|%d|%s|%d|%d',
                                    modex, altFt, ias, point,
                                    math.floor(acAhead + 0.5), math.floor(acStbd + 0.5))
                            end
                        end)
                    end
                end
            end
        end
    end

    -- TOWER stack rows.  beta31: the overhead circle is ship-anchored (boat on
    -- the right edge), so we emit each aircraft's deck-frame jx/jy directly —
    -- no centroid.  Format: modex|alt|ias|inT|point|state|jx|jy
    local stack = {}
    for _, r in pairs(stackRaw) do
        stack[#stack + 1] = string.format('%s|%d|%d|%d|%s|%s|%.2f|%.2f',
            r.modex, r.altFt, r.ias, r.inT, r.point, r.state, r.jx, r.jy)
    end

    -- GC stale modexes
    for m in pairs(Q.fs) do
        if not seen[m] then Q.fs[m] = nil Q.ln[m] = nil Q.ch[m] = nil Q.co[m] = nil end
    end

    return table.concat(shipLines, '\n') .. '\n@@\n' ..
           table.concat(stack, '\n')     .. '\n@@\n' ..
           table.concat(ccz, '\n')       .. '\n@@\n' ..
           table.concat(pattern, '\n')   .. '\n@@\n' ..
           table.concat(deck, '\n')
end)
if okQ then return resQ end
return 'ERR|' .. tostring(resQ)
]==]

    -- Query results cache, refreshed at 1 Hz by runMissionQuery().
    carrier.q = { ship = '', stack = '', ccz = '', pattern = '', deck = '' }

    -- ── ELEVATOR RESEARCH INSTRUMENT (v1.4) ──────────────────────────────
    -- Deliberately standalone: it does NOT go through runMissionQuery, so it
    -- keeps working while the panel is still on the login tab (dataMode nil)
    -- and in Olympus mode.  Runs in the MISSION (server) state, so the values
    -- are AUTHORITATIVE — if an arg moves here it moved for every client.
    -- Arg numbers are from the stock ship DB (USS_CVN_7X.lua):
    --   elevators = {57,58,59,60}   elevators_doors = {47,48,53,54}
    -- Stock DCS drives these from the AI deck cycle (GT.Elevators in
    -- USS_Nimitz_RunwaysAndRoutes.lua: 1/2/3 = DESPAWN, 4 = SPAWN).
    -- Pure getDrawArgumentValue reads: sanctioned API, IC-safe.
    local CG_ELEV_QUERY = [==[
local okE, resE = pcall(function()
    local cv = nil
    for _, side in pairs({coalition.side.BLUE, coalition.side.RED, coalition.side.NEUTRAL}) do
        local gs = coalition.getGroups(side, Group.Category.SHIP)
        if gs then
            for _, g in pairs(gs) do
                if g:isExist() then
                    for _, u in pairs(g:getUnits() or {}) do
                        if u:isExist() then
                            local tn = u:getTypeName() or ''
                            if tn:find('CVN') or tn:find('Stennis') or tn:find('VINSON') or tn:find('Forrestal') then
                                cv = u
                                break
                            end
                        end
                    end
                end
                if cv then break end
            end
        end
        if cv then break end
    end
    if not cv then return 'NOCV' end
    local e, d = {}, {}
    for _, a in pairs({57, 58, 59, 60}) do
        e[#e + 1] = string.format('%.3f', cv:getDrawArgumentValue(a) or 0)
    end
    for _, a in pairs({47, 48, 53, 54}) do
        d[#d + 1] = string.format('%.3f', cv:getDrawArgumentValue(a) or 0)
    end
    return table.concat(e, ',') .. '|' .. table.concat(d, ',')
end)
if okE then return tostring(resE) end
return 'ERR|' .. tostring(resE)
]==]

    local function elevNums(s)
        local t = {}
        for v in tostring(s):gmatch('[^,]+') do t[#t + 1] = tonumber(v) or 0 end
        return t
    end

    local function pollElevatorArgs()
        local ok, res = base.pcall(function()
            return net.dostring_in('server', CG_ELEV_QUERY)
        end)
        if not ok or base.type(res) ~= 'string' or res == '' then return end
        if res == 'NOCV' then
            if not carrier.elevNoCvLogged then
                carrier.elevNoCvLogged = true
                logInfo('elevator poll: no carrier in mission yet')
            end
            return
        end
        if res:sub(1, 4) == 'ERR|' then
            if not carrier.elevErrLogged then
                carrier.elevErrLogged = true
                logErr('elevator poll failed: ' .. res:sub(5, 160))
            end
            return
        end
        local es, ds = res:match('^([^|]*)|(.*)$')
        if not es then return end
        local cur = elevNums(es)
        local prev = carrier.elevArgs
        if prev then
            for i = 1, #cur do
                local a, b = prev[i] or 0, cur[i] or 0
                if math.abs(a - b) > 0.01 then
                    logInfo(string.format(
                        'ELEVATOR %d MOVED %.3f -> %.3f  (doors=%s)', i, a, b, ds))
                end
            end
        else
            logInfo('elevator args (baseline): ' .. es .. '  doors: ' .. ds)
        end
        carrier.elevArgs  = cur
        carrier.elevDoors = elevNums(ds)
    end

    local function runMissionQuery()
        -- OLYMPUS mode (primary): the in-hook client owns the picture — copy
        -- its latest computed sections into carrier.q.  Readers consume them
        -- exactly like mission-query output.
        if carrier.dataMode == 'olympus' then
            carrier.olympusActive = (CGOLY ~= nil) and CGOLY.active() or false
            local res = CGOLY and CGOLY.result and CGOLY.result()
            local st  = CGOLY and CGOLY.status and CGOLY.status()
            local fresh = st and (st.ageSecs == nil or st.ageSecs <= 10)
            if res and fresh then
                carrier.q.ship    = res.ship or ''
                carrier.q.stack   = res.stack or ''
                carrier.q.ccz     = res.ccz or ''
                carrier.q.pattern = res.pattern or ''
                carrier.q.deck    = res.deck or ''
            elseif not fresh then
                -- stale feed: blank the picture (the frame watchdog shows the
                -- STALE banner) instead of freezing on old data
                carrier.q.ship, carrier.q.stack, carrier.q.ccz = '', '', ''
                carrier.q.pattern, carrier.q.deck = '', ''
            end
            return
        end
        carrier.olympusActive = false
        if carrier.dataMode ~= 'local' then return end   -- still on the login tab
        updateRelayState()   -- refresh auto relay-mode from the agent heartbeat
        -- Relay mode: skip the server query entirely (it can't reach a remote
        -- mission and may return junk).  Leaving carrier.q empty makes every
        -- reader fall back to slurp() of the companion-written files.
        if relayMode() then return end
        local ok, res = base.pcall(function()
            return net.dostring_in('server', CG_QUERY)
        end)
        if not ok or type(res) ~= 'string' or res == '' then return end
        if res:sub(1, 4) == 'ERR|' then
            logErr('mission query failed: ' .. res:sub(5, 200))
            return
        end
        local parts = {}
        for s in (res .. '\n@@\n'):gmatch('(.-)\n@@\n') do
            table.insert(parts, s)
        end
        carrier.q.ship    = parts[1] or ''
        carrier.q.stack   = parts[2] or ''
        carrier.q.ccz     = parts[3] or ''
        carrier.q.pattern = parts[4] or ''
        carrier.q.deck    = parts[5] or ''
    end

    -- =====================================================================
    -- v1.3 data readers — feed TOWER / MARSHALL / LSO / DECKBOSS tabs.
    -- Primary source: the mission query above.  Fallback: bridge-written
    -- files (only exist on desanitized dedicated servers).
    -- =====================================================================
    local STACK_FILE_V13   = 'carriergui_stack.txt'
    local CCZ_FILE_V13     = 'carriergui_ccz.txt'
    local PATTERN_FILE_V13 = 'carriergui_pattern.txt'
    local DECK_FILE_V13    = 'carriergui_deck.txt'

    local function slurp(name)
        local path = lfs.writedir() .. name
        local ok, content = base.pcall(function()
            local f = io.open(path, 'r')
            if not f then return '' end
            local c = f:read('*a')
            f:close()
            return c or ''
        end)
        if not ok then return '' end
        return content
    end

    local function fmtTime(sec)
        return string.format('%02d:%02d', math.floor(sec / 60), sec % 60)
    end

    -- ─── TOWER: CASE I overhead circle + angels ladder + 3 bordered tables ──
    -- Stack rows: modex|alt|ias|inT|point|state|jx|jy  (jx = nm starboard,
    -- jy = nm ahead, both deck-frame relative to the ship).  The overhead
    -- circle is ship-anchored — boat on the far-right edge, the 5 nm holding
    -- ring to port.  Rows are split HOLD / CHARLIE'D / COMMENCING and filled
    -- into the three bordered tables; STACK rows are clickable (→ Charlie).
    -- CASE III TOWER: marshal-holding OVERHEAD (boat at top, FB radial astern) +
    -- the altitude ladder relabelled 5..13k.  Recovering aircraft (CCZ data) are
    -- projected onto the radial (along astern + lateral).  Matches gen_case3.py.
    -- shared between the TOWER (overhead) and MARSHALL readers so EAT push
    -- times are identical regardless of which tab is open.
    local function clockFromSecs(s)
        s = s % 86400
        return string.format('%02d:%02d', math.floor(s / 3600), math.floor((s % 3600) / 60))
    end
    -- Assign + persist push times (EAT) on carrier.marshalEAT.  SINGLE OWNER:
    -- only readCczState assigns/GCs (per flight LEAD); readMarshalOverhead just
    -- LOOKS UP (via carrier.flightLead for wingmen).  Two writers previously
    -- fought: leads-only GC deleted wingman entries every poll and the TOWER
    -- reader re-chained them at maxEat+60 — phantom/shifting push times.
    --   rows     = entries to ASSIGN (flight leads, nm-sorted)
    --   keepSet  = modex set that PROTECTS entries from GC (all jets in the
    --              feed, members + commenced included); nil → GC to rows only.
    local function assignMarshalEAT(rows, keepSet)
        carrier.marshalEAT = carrier.marshalEAT or {}
        local present, maxEat = {}, nil
        for _, r in base.ipairs(rows) do
            if not r.support then
                present[r.modex] = true
                local e = carrier.marshalEAT[r.modex]
                if e and (not maxEat or e > maxEat) then maxEat = e end
            end
        end
        local nowT = carrier.shipTod or 0
        for _, r in base.ipairs(rows) do
            if not r.support then
                if not carrier.marshalEAT[r.modex] then
                    local b = (maxEat and (maxEat + 60)) or (nowT + 90)
                    carrier.marshalEAT[r.modex] = b
                    maxEat = b
                end
                r.eat = carrier.marshalEAT[r.modex]
            end
        end
        for m in base.pairs(carrier.marshalEAT) do
            if not present[m] and not (keepSet and keepSet[m]) then
                carrier.marshalEAT[m] = nil
            end
        end
    end

    local function readMarshalOverhead()
        local content = (carrier.q and carrier.q.ccz) or ''
        if content == '' and not carrier.olympusActive then content = slurp(CCZ_FILE_V13) end
        -- HOLDING picture (>= ~5500 ft, still in the stack) vs jets that have
        -- COMMENCED (pushed below platform, descending/inbound).  The overhead +
        -- STACK table show holding; the middle table becomes COMMENCING.
        local rows, commencing = {}, {}
        for line in content:gmatch('[^\r\n]+') do
            local modex, brg, nm, alt, ias, role, ahdg =
                line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)|(%-?%d+)')
            if not modex then  -- back-compat (older bridge w/o heading field)
                modex, brg, nm, alt, ias, role =
                    line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)')
            end
            if modex and role ~= 'TKR' then
                local rec = { modex = modex, brg = tonumber(brg) or 0,
                    nm = tonumber(nm) or 0, alt = tonumber(alt) or 0,
                    gs = tonumber(ias) or 0, hdg = tonumber(ahdg) }
                if rec.alt >= 5500 then table.insert(rows, rec)
                else table.insert(commencing, rec) end
            end
        end
        -- beta72: the stack is listed bottom up (it was nearest first, which
        -- reshuffled the rows every lap); jets on one level in side-number order
        table.sort(rows, function(a, b)
            local la, lb = math.floor(a.alt / 1000 + 0.5), math.floor(b.alt / 1000 + 0.5)
            if la ~= lb then return la < lb end
            return a.modex < b.modex
        end)
        table.sort(commencing, function(a, b) return a.nm < b.nm end)
        -- EAT: LOOKUP ONLY (readCczState is the single assigner/GC owner);
        -- wingmen resolve through their flight lead's entry.
        do
            local M  = carrier.marshalEAT or {}
            local FL = carrier.flightLead or {}
            for _, r in base.ipairs(rows) do
                r.eat = M[r.modex] or (FL[r.modex] and M[FL[r.modex]]) or nil
            end
        end
        -- CASE III: no CHARLIE'D (it's all push times).  STACK columns become
        -- LEG + EAT; the middle table is repurposed as COMMENCING; the bottom
        -- COMMENCING table is hidden (TOWER_C1, CASE I-only).
        setText('tsH4', 'LEG')
        setText('tsH5', 'EAT')
        setText('tdHdr', "COMMENCING  ·  pushed from marshal")
        setText('tdH3', 'GS'); setText('tdH4', 'STATE'); setText('tdH5', 'RANGE')
        -- FB = BRC-9 (approach course); the marshal RADIAL is its reciprocal.
        local fb = carrier.shipFB
        local radBrg = fb and ((fb + 180) % 360) or nil
        -- Which leg of the left-hand holding racetrack a jet is on, from its
        -- heading vs the Final Bearing: UPWIND = toward the boat (hdg~FB),
        -- DOWNWIND = away (hdg~FB+180); the two 180 turns pass through FB+-90
        -- (left/CCW: upwind->downwind via FB-90, downwind->upwind via FB+90).
        local function holdLeg(h)
            if not h or not fb then return 'MARSHAL' end
            local cand = { { math.abs(angDelta(h, fb)), 'UPWIND' },
                           { math.abs(angDelta(h, (fb + 180) % 360)), 'DOWNWIND' },
                           { math.abs(angDelta(h, (fb + 90)  % 360)), 'UPWIND TURN' },
                           { math.abs(angDelta(h, (fb + 270) % 360)), 'DOWNWIND TURN' } }
            local best = cand[1]
            for k = 2, 4 do if cand[k][1] < best[1] then best = cand[k] end end
            return best[2]
        end
        setText('lblTwrOhHdr', fb
            and string.format('HOLDING  ·  FB %03d  ·  RADIAL %03d', mag(fb), mag(radBrg))
            or  ('HOLDING  ·  CASE ' .. (carrier.recoveryCase or 'III') .. '  ·  radial'))
        for i = 1, 9 do setText('tcSvA' .. i, string.format('%2dk', 14 - i)) end  -- top 13k .. bottom 5k

        -- overhead: boat (143,58), radial down (7.87 px/nm).  Project onto the
        -- astern radial using the FB; lateral spreads jets so they don't overlap.
        local placed = {}
        local function freeY(lx, ly)
            for _ = 1, 6 do
                local hit = false
                for _, p in base.ipairs(placed) do
                    if math.abs(p.x - lx) < 54 and math.abs(p.y - ly) < 12 then hit = true break end
                end
                if not hit then break end
                ly = ly + 12
            end
            return ly
        end
        local nextX, nextY = nil, nil   -- plotted pos of the next-to-commence jet
        for i = 1, 12 do
            local r = rows[i]
            if r then
                local along, cross = r.nm, 0
                if radBrg then
                    local d = math.rad(r.brg - radBrg)
                    along = r.nm * math.cos(d)
                    cross = r.nm * math.sin(d)
                end
                -- beta72: 15 nm (top) .. 40 nm (bottom), 9.44 px per nm both
                -- ways (it was 15 .. 30, and the game holds jets out to 38), and a
                -- TRUE view from above: the ship is up the screen, so a jet
                -- clockwise of the radial is to the LEFT.  Until now it was
                -- drawn to the right: the picture was a mirror image, left-hand
                -- holding looked right-hand and sat on the wrong side of the line.
                local off = (not radBrg) or along < 14 or along > 41.5 or math.abs(cross) > 12.5
                if along < 15 then along = 15 elseif along > 40 then along = 40 end
                local x = math.floor(143 - cross * 9.44 + 0.5)
                local y = math.floor(58 + (along - 15) * 9.44 + 0.5) + carrier.STK_DY
                if off then x, y = -300, -300 end       -- not in the marshal area: the table still lists it
                setBounds('tcDot' .. i, x - 2, y - 2, 5, 5)
                -- heading leader in this screen frame: +y = away down the
                -- radial, +x = counter-clockwise of it
                if r.hdg and radBrg and not off then
                    local d = math.rad(r.hdg - radBrg)
                    local vx, vy = -math.sin(d), math.cos(d)
                    setBounds('tvec' .. i .. 'a', x + math.floor(vx * 7 + 0.5) - 1,
                                                  y + math.floor(vy * 7 + 0.5) - 1, 3, 3)
                    setBounds('tvec' .. i .. 'b', x + math.floor(vx * 12 + 0.5) - 1,
                                                  y + math.floor(vy * 12 + 0.5) - 1, 3, 3)
                else
                    setBounds('tvec' .. i .. 'a', -300, -300, 3, 3)
                    setBounds('tvec' .. i .. 'b', -300, -300, 3, 3)
                end
                if off then
                    setText('tcLbl' .. i, '')
                    setBounds('tcLbl' .. i, -300, -300, 64, 13)
                else
                    if not nextX then nextX, nextY, carrier.t3Next = x, y, r.modex end   -- lowest in the area = next to commence
                    -- the pattern is only 27 px wide at this scale: the names go in
                    -- a column to the right of it, level with their jets
                    local lx = 192
                    local ly = freeY(lx, y - 6)
                    if ly > 283 + carrier.STK_DY then ly = 283 + carrier.STK_DY end
                    table.insert(placed, { x = lx, y = ly })
                    setText('tcLbl' .. i, string.format('%s %dk', r.modex:sub(1, 6), math.floor(r.alt / 1000 + 0.5)))
                    setBounds('tcLbl' .. i, lx, ly, 64, 13)
                end
            else
                setBounds('tcDot' .. i, -300, -300, 5, 5)
                setText('tcLbl' .. i, '')
                setBounds('tcLbl' .. i, -300, -300, 64, 13)
                setBounds('tvec' .. i .. 'a', -300, -300, 3, 3)
                setBounds('tvec' .. i .. 'b', -300, -300, 3, 3)
            end
        end

        -- Commence highlight now TRACKS the next jet to push (the lowest in the
        -- stack), instead of a fixed point — since each higher jet sits +1000 ft
        -- and +1 DME up the radial, the bottom jet is always the one commencing.
        if nextX then
            setBounds('t3Comm', nextX - 6, nextY - 6, 13, 13)
            setText('t3CommL', string.format('%s  NEXT', (carrier.t3Next or ''):sub(1, 6)))
            setBounds('t3CommL', 22, 52 + carrier.STK_DY, 120, 13)
        else
            setBounds('t3Comm', -300, -300, 13, 13)
            -- the drawn picture carries this caption itself (beta68)
            setText('t3CommL', (carrier.art and carrier.art.artTwr3) and '' or 'COMMENCE 21/6k')
            setBounds('t3CommL', 147, 108 + carrier.STK_DY, 120, 13)
        end

        -- altitude ladder (right): 13k -> top(56), 5k -> bottom(290).
        for i = 1, 10 do
            local r = rows[i]
            if r then
                local a = r.alt
                if a > 13000 then a = 13000 elseif a < 5000 then a = 5000 end
                local y = math.floor(56 + (13000 - a) * (234 / 8000))
                local x = 316 + ((i - 1) % 5) * 40
                setText('tcSv' .. i, r.modex:sub(1, 6))
                setBounds('tcSv' .. i, x, y - 7, 44, 14)
            else
                setText('tcSv' .. i, '')
                setBounds('tcSv' .. i, -200, -200, 44, 14)
            end
        end

        for i = 1, 8 do
            local r = rows[i]
            if r then
                setText('tsCell'..i..'_1', ' ' .. r.modex:sub(1, 8))
                local AA = carrier.assignedAngels or {}
                local ang = AA[r.modex] or (carrier.flightLead and carrier.flightLead[r.modex]
                                            and AA[carrier.flightLead[r.modex]])
                setAltCell('tsCell'..i..'_2', r.alt, ang)
                setText('tsCell'..i..'_3', string.format('%4d', r.gs or 0))
                setText('tsCell'..i..'_4', holdLeg(r.hdg))
                setText('tsCell'..i..'_5', r.eat and clockFromSecs(r.eat) or '--:--')
            else
                for ccol = 1, 5 do setText('tsCell'..i..'_'..ccol, '') end
            end
            setWidgetVisible('tsBtn' .. i, false)
        end
        -- middle table = COMMENCING (jets pushed from marshal, sorted nearest).
        for i = 1, 5 do
            local r = commencing[i]
            if r then
                setText('tdCell'..i..'_1', ' ' .. r.modex:sub(1, 8))
                setText('tdCell'..i..'_2', string.format('%5d', r.alt))
                setText('tdCell'..i..'_3', string.format('%4d', r.gs or 0))
                setText('tdCell'..i..'_4', 'INBOUND')
                setText('tdCell'..i..'_5', string.format('%4.1f', r.nm))
            else
                for ccol = 1, 5 do setText('tdCell'..i..'_'..ccol, '') end
            end
            setWidgetVisible('tdBtn' .. i, false)
        end
    end

    -- ═══ STACK TAB (beta72) — the marshal stack from above and from the side ═══
    -- One DME scale for both views: ship at the right (x 488 in the picture),
    -- 10.6 px per nm, 45 nm at the left edge.  PLAN: the marshal radial runs
    -- along y 70; inbound jets fly to the right and a pilot's left is up, so it
    -- is a true view from above (not mirrored).  SIDE: 0 ft at y 362, 14.8 px
    -- per 1,000 ft.  Outside 8 nm the jets come from the CCZ feed, inside it
    -- from the pattern feed.  Geometry in Tools/gen_scope_art.py stack_case3().
    carrier.readStackTab = function()
        if carrier.tab ~= 'stack' then return end
        local OX, OY, XS, PXNM, YR, Y0, PXK = 14, 54, 488, 10.6, 70, 362, 14.8
        local fb = carrier.shipFB
        local rad = fb and ((fb + 180) % 360) or nil
        setText('skMeta', fb and string.format('FB %03d  ·  RADIAL %03d', mag(fb), mag(rad)) or 'no final bearing yet')
        setText('skNoArt', (carrier.art and carrier.art.artStk) and ''
            or 'art_stack_case3.tga is not next to the hook: reinstall CarrierGUI')
        local jets = {}
        if fb then
            local content = (carrier.q and carrier.q.ccz) or ''
            if content == '' and not carrier.olympusActive then content = slurp(CCZ_FILE_V13) end
            for line in content:gmatch('[^\r\n]+') do
                local modex, brg, nm, alt, gs, role, ahdg =
                    line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)|(%-?%d+)')
                if not modex then
                    modex, brg, nm, alt, gs, role =
                        line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)')
                end
                if modex and role ~= 'TKR' then
                    local d, n = math.rad((tonumber(brg) or 0) - rad), tonumber(nm) or 0
                    jets[#jets + 1] = { modex = modex, nm = n, along = n * math.cos(d), cross = n * math.sin(d),
                        alt = tonumber(alt) or 0, gs = tonumber(gs) or 0, hdg = tonumber(ahdg) }
                end
            end
            local pc = (carrier.q and carrier.q.pattern) or ''
            if pc == '' and not carrier.olympusActive then pc = slurp(PATTERN_FILE_V13) end
            local c9, s9 = math.cos(math.rad(9)), math.sin(math.rad(9))
            for line in pc:gmatch('[^\r\n]+') do
                local modex, alt, gs, ahead, stbd =
                    line:match('([^|]+)|(%-?%d+)|(%-?%d+)|[^|]+|(%-?[%d%.]+)|(%-?[%d%.]+)')
                ahead, stbd = tonumber(ahead), tonumber(stbd)
                if modex and ahead and (ahead * ahead + stbd * stbd) <= (8 * 1852) ^ 2 then
                    local al, cr = -(ahead * c9 - stbd * s9) / 1852, -(ahead * s9 + stbd * c9) / 1852
                    jets[#jets + 1] = { modex = modex, nm = math.sqrt(al * al + cr * cr), along = al, cross = cr,
                        alt = tonumber(alt) or 0, gs = tonumber(gs) or 0, near = true }
                end
            end
        end
        -- who is where.  In the corridor = within 7 nm of the radial, astern.
        local hold, appr, elsewhere = {}, {}, 0
        for _, j in base.ipairs(jets) do
            j.inCor = (math.abs(j.cross) <= 7) and (j.along >= -0.3)
            if j.near and not j.inCor then
                -- ahead of the ship or wide in the pattern: TOWER's business
            elseif j.alt >= 5500 then hold[#hold + 1] = j
            elseif j.inCor then appr[#appr + 1] = j
            else elsewhere = elsewhere + 1 end
        end
        table.sort(hold, function(a, b)
            local la, lb = math.floor(a.alt / 1000 + 0.5), math.floor(b.alt / 1000 + 0.5)
            if la ~= lb then return la < lb end
            return a.modex < b.modex
        end)
        table.sort(appr, function(a, b) return a.nm < b.nm end)
        if carrier.recoveryCase == 'III' then
            local mxs = {}
            for _, j in base.ipairs(appr) do mxs[#mxs + 1] = { j.modex, j.nm } end
            base.pcall(carrier.apchAssign, mxs)
        end

        -- the two pictures
        local placedP, placedS = {}, {}
        local function free(placed, lx, ly, lo, hi)
            for _ = 1, 6 do
                local hit = false
                for _, q in base.ipairs(placed) do
                    if math.abs(q[1] - lx) < 40 and math.abs(q[2] - ly) < 12 then hit = true break end
                end
                if not hit then break end
                ly = ly - 12
                if ly < lo then ly = hi end
            end
            placed[#placed + 1] = { lx, ly }
            return ly
        end
        local k = 0
        local function plot(j)
            if k >= 16 or not j.inCor then return end
            k = k + 1
            local x = OX + XS - math.min(j.along, 45.4) * PXNM
            local yp = OY + YR - j.cross * PXNM
            setBounds('skDot' .. k, math.floor(x + 0.5) - 2, math.floor(yp + 0.5) - 2, 5, 5)
            if j.hdg then
                local d = math.rad(j.hdg - fb)
                local vx, vy = math.cos(d), math.sin(d)
                setBounds('skVa' .. k, math.floor(x + vx * 7 + 0.5) - 1, math.floor(yp + vy * 7 + 0.5) - 1, 3, 3)
                setBounds('skVb' .. k, math.floor(x + vx * 12 + 0.5) - 1, math.floor(yp + vy * 12 + 0.5) - 1, 3, 3)
            else
                setBounds('skVa' .. k, -300, -300, 3, 3)
                setBounds('skVb' .. k, -300, -300, 3, 3)
            end
            local lx = math.min(math.floor(x) + 5, OX + 512 - 42)
            setText('skLbl' .. k, j.modex:sub(1, 5))
            setBounds('skLbl' .. k, lx, free(placedP, lx, math.floor(yp) - 14, OY + 3, OY + 110), 44, 13)
            local ys = OY + Y0 - math.max(0, math.min(j.alt, 15000)) / 1000 * PXK
            setBounds('svDot' .. k, math.floor(x + 0.5) - 2, math.floor(ys + 0.5) - 2, 5, 5)
            setText('svLbl' .. k, j.modex:sub(1, 5))
            setBounds('svLbl' .. k, lx, free(placedS, lx, math.floor(ys) - 13, OY + 136, OY + 356), 44, 13)
        end
        for _, j in base.ipairs(appr) do plot(j) end
        for _, j in base.ipairs(hold) do plot(j) end
        for i = k + 1, 16 do
            for _, n in base.ipairs({ 'skDot', 'svDot' }) do setBounds(n .. i, -300, -300, 5, 5) end
            for _, n in base.ipairs({ 'skVa', 'skVb' }) do setBounds(n .. i, -300, -300, 3, 3) end
            for _, n in base.ipairs({ 'skLbl', 'svLbl' }) do setText(n .. i, ''); setBounds(n .. i, -300, -300, 44, 13) end
        end

        -- ON APPROACH
        for i = 1, 4 do
            local j = appr[i]
            if j then
                local where = 'DESCENDING'
                if j.nm <= 3.2 then where = 'FINAL'
                elseif j.alt <= 1500 then where = (j.nm <= 10) and 'INSIDE 10 NM' or 'LEVEL 1,200 FT'
                elseif j.alt >= 4800 and j.alt <= 5200 then where = 'PLATFORM' end
                setText('skaC' .. i .. '_1', ' ' .. j.modex:sub(1, 8))
                setText('skaC' .. i .. '_2', string.format('%4.1f', j.nm))
                setText('skaC' .. i .. '_3', string.format('%5d', math.floor(j.alt / 10 + 0.5) * 10))
                setText('skaC' .. i .. '_4', string.format('%4d', j.gs))
                local ap = carrier.apchWord(carrier.apchOf(j.modex))
                setText('skaC' .. i .. '_5', ap and (ap .. '  ·  ' .. where) or where)
            else
                for ccol = 1, 5 do setText('skaC' .. i .. '_' .. ccol, '') end
            end
        end
        setText('skaHdr', string.format('ON APPROACH  ·  %d pushed, nearest first', #appr))

        -- HOLDING
        local M, FL = carrier.marshalEAT or {}, carrier.flightLead or {}
        for i = 1, 14 do
            local j = hold[i]
            if j then
                local lvl = math.floor(j.alt / 1000 + 0.5)
                local leg = 'ARRIVING'
                if j.inCor and j.along <= 46 then
                    leg = '--'
                    if j.hdg then
                        local di, dout = math.abs(angDelta(j.hdg, fb)), math.abs(angDelta(j.hdg, rad))
                        leg = (di < 40) and 'INBOUND' or ((dout < 40) and 'OUTBOUND' or 'TURNING')
                    end
                end
                local e = M[j.modex] or (FL[j.modex] and M[FL[j.modex]]) or nil
                setText('skhC' .. i .. '_1', ' ' .. j.modex:sub(1, 8))
                setText('skhC' .. i .. '_2', string.format('%4.1f', j.alt / 1000))
                setText('skhC' .. i .. '_3', string.format('%4.1f', j.nm))
                setText('skhC' .. i .. '_4', leg)
                setText('skhC' .. i .. '_5', string.format('%2d', lvl + 15))
                setText('skhC' .. i .. '_6', e and clockFromSecs(e) or '--:--')
            else
                for ccol = 1, 6 do setText('skhC' .. i .. '_' .. ccol, '') end
            end
        end
        setText('skhHdr', string.format('HOLDING  ·  %d, bottom of the stack first', #hold))
        setText('skFoot', (#hold > 14 and string.format('%d more holding than fit  ·  ', #hold - 14) or '')
            .. ((elsewhere > 0) and string.format('%d low outside the approach corridor', elsewhere)
                or 'FIX = angels + 15 on the marshal radial'))
    end

    -- CASE I holding circle: 5 nm across, left-hand, tangent to the BRC with
    -- point 1 overhead the ship.  beta69: the radius was 5 nm, so jets flying
    -- the real pattern drew a circle half the size of the one on the scope.
    local PR = 2.5                     -- holding-circle radius (nm)
    carrier.STK_DY = 508               -- beta70: the stack radar sits this far down the MARSHALL tab
    local FB_OFF = math.rad(9)         -- final bearing is 9 deg left of the bow
    local function readStackState()
        -- CASE II & III both use the instrument marshal-holding overhead.
        if carrier.recoveryCase == 'III' or carrier.recoveryCase == 'II' then
            carrier.stkState = nil
            return readMarshalOverhead()
        end
        -- restore CASE I column captions / table headers (CASE III renamed them)
        setText('tsH4', 'POINT')
        setText('tsH5', 'IN-STK')
        setText('tdH3', 'GS'); setText('tdH4', 'POINT'); setText('tdH5', 'IN-STK')
        setText('tdHdr', "CHARLIE'D  ·  cleared   (U = undo)")
        local content = (carrier.q and carrier.q.stack) or ''
        if content == '' and not carrier.olympusActive then content = slurp(STACK_FILE_V13) end
        local hold, charlie, commence = {}, {}, {}
        for line in content:gmatch('[^\r\n]+') do
            local modex, alt, ias, inT, pt, state, jx, jy =
                line:match('([^|]+)|(%-?%d+)|(%-?%d+)|(%-?%d+)|([^|]+)|([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)')
            if not modex then
                modex, alt, ias, inT, pt, state =
                    line:match('([^|]+)|(%-?%d+)|(%-?%d+)|(%-?%d+)|([^|]+)|([^|]+)')
            end
            -- TOWER shows only the CASE I recovery stack: angels 2–6 (the
            -- marshal stack STOPS at 6 — angels 7 is the tanker's).  Higher
            -- traffic shows on the MARSHALL radar instead.
            -- beta69: and only what is within 10 nm.  The feed reaches 25 nm for
            -- the CASE III picture; a jet 20 nm astern at angels 6 is in marshal,
            -- not in this stack.
            jx, jy = tonumber(jx), tonumber(jy)
            if modex and jx and (jx * jx + jy * jy) > 100 then modex = nil end
            if modex and (tonumber(alt) or 0) <= 6400 then
                -- the feed's jx/jy are in the final-bearing frame; the holding
                -- circle is flown against the ship's heading, so turn them 9 deg
                if jx then
                    jx, jy = jx * math.cos(FB_OFF) - jy * math.sin(FB_OFF),
                             jy * math.cos(FB_OFF) + jx * math.sin(FB_OFF)
                end
                local r = { modex = modex, alt = tonumber(alt) or 0,
                            ias = tonumber(ias) or 0, inT = tonumber(inT) or 0,
                            pt = pt, state = state,
                            jx = jx, jy = jy }
                -- beta70: under the stack (1,600 ft) a jet has left it, whatever
                -- the feed calls it: it is TOWER's (pattern scope), not a row in
                -- the holding table.  A jet given its Charlie stays in that table.
                if r.alt <= 1600 and state ~= 'CHARLIE' then state = 'COMMENCING'; r.state = state end
                if state == 'CHARLIE' then        table.insert(charlie,  r)
                elseif state == 'COMMENCING' then table.insert(commence, r)
                else                              table.insert(hold,     r) end
            end
        end

        setText('lblTwrOhHdr', 'STACK  ·  CASE I  ·  5 nm circle')
        -- CASE I altitude ladder: angels 2..6 in 500 ft rungs (stack stops at
        -- 6; CASE III rewrites these to 5..13k)
        local A26 = { '6k', '5.5', '5k', '4.5', '4k', '3.5', '3k', '2.5', '2k' }
        for i = 1, 9 do setText('tcSvA' .. i, A26[i]) end

        -- Panel-side Charlie clicks (carrier.panelCh): instant visual feedback.
        -- The mission query is authoritative for real jets (it also auto-commences
        -- at point 3) but lags a poll; this promotes HOLD->CHARLIE / demotes
        -- CHARLIE->HOLD immediately so a click responds without waiting.
        local pc = carrier.panelCh or {}
        for i = #hold, 1, -1 do
            if pc[hold[i].modex] == true then
                local r = table.remove(hold, i); r.state = 'CHARLIE'
                table.insert(charlie, r)
            end
        end
        for i = #charlie, 1, -1 do
            if pc[charlie[i].modex] == false then
                local r = table.remove(charlie, i); r.state = 'HOLD'
                table.insert(hold, r)
            end
        end

        -- Lowest angels first (next to recover at the top of each table).
        local byAltAsc = function(a, b) return a.alt < b.alt end
        table.sort(hold,     byAltAsc)
        table.sort(charlie,  byAltAsc)
        table.sort(commence, byAltAsc)

        -- POINT column: descriptive pattern point if the jet is in the visual
        -- pattern, otherwise the nearest cardinal holding point (1..4).
        local function ptCol(r)
            local p = r.pt or ''
            if p == 'INITIAL' or p == 'BREAK' or p == 'DOWNWIND'
               or p == 'ABEAM' or p == '180' or p == 'GROOVE' then
                return p
            end
            if r.jx then
                local phase = math.deg(math.atan2(r.jy or 0, (r.jx or 0) + PR)) % 360
                local nearest = math.floor((phase + 45) / 90) % 4   -- 0→pt1 .. 3→pt4
                return 'PT ' .. (nearest + 1)
            end
            return '--'
        end

        -- Fill a bordered table (MODEX | ALT | IAS | POINT | IN-STK), record
        -- each row's modex for click handling, and show/hide the per-row action
        -- button (hasBtn tables only) so empty rows don't show a stray button.
        -- Only touch button visibility while the TOWER tab is showing, else we
        -- override showTab's tab gating and leak buttons onto other tabs.
        local onTower = (carrier.tab == 'tower')
        local function fillTable(rows, prefix, maxRows, rowModex, hasBtn, flagAlt)
            for i = 1, maxRows do
                local r = rows[i]
                if rowModex then rowModex[i] = r and r.modex or nil end
                if r then
                    setText(prefix..'Cell'..i..'_1', ' ' .. r.modex:sub(1, 8))
                    -- rounded to 50 ft; HOLDING rows flag >100 ft off the
                    -- assigned marshal altitude in red
                    local ang = nil
                    if flagAlt then
                        local AA = carrier.assignedAngels or {}
                        ang = AA[r.modex]
                            or (carrier.flightLead and carrier.flightLead[r.modex]
                                and AA[carrier.flightLead[r.modex]])
                    end
                    setAltCell(prefix..'Cell'..i..'_2', r.alt, ang)
                    setText(prefix..'Cell'..i..'_3', string.format('%3d kt', r.ias))
                    setText(prefix..'Cell'..i..'_4', ptCol(r))
                    setText(prefix..'Cell'..i..'_5', fmtTime(r.inT))
                else
                    for ccol = 1, 5 do setText(prefix..'Cell'..i..'_'..ccol, '') end
                end
                if hasBtn and onTower then
                    setWidgetVisible(prefix..'Btn'..i, r ~= nil)
                end
            end
        end
        carrier.stackRowModex   = carrier.stackRowModex   or {}
        carrier.charlieRowModex = carrier.charlieRowModex or {}
        fillTable(hold,     'ts', 8, carrier.stackRowModex,   true, true)
        fillTable(charlie,  'td', 5, carrier.charlieRowModex, true)
        -- (COMMENCING table retired — the LEVEL-OFF radar below shows the
        --  commence→break descent + spin band instead)

        local allAir = {}
        for _, r in base.ipairs(hold)     do table.insert(allAir, r) end
        for _, r in base.ipairs(charlie)  do table.insert(allAir, r) end
        for _, r in base.ipairs(commence) do table.insert(allAir, r) end
        -- for the TOWER pattern scope: who is holding and who has been cleared down
        carrier.stkState = {}
        for _, r in base.ipairs(hold)     do carrier.stkState[r.modex] = 'HOLD' end
        for _, r in base.ipairs(charlie)  do carrier.stkState[r.modex] = 'CHARLIE' end
        for _, r in base.ipairs(commence) do carrier.stkState[r.modex] = 'COMMENCING' end

        -- Side-view angels ladder: 6k → y=56, 2k → y=290 (4000 ft / 234 px).
        for i = 1, 10 do
            local r = allAir[i]
            if r then
                local a = r.alt
                if a > 6000 then a = 6000 elseif a < 2000 then a = 2000 end
                local y = math.floor(56 + (6000 - a) * (234 / 4000))
                local x = 316 + ((i - 1) % 5) * 40
                setText('tcSv' .. i, r.modex:sub(1, 6))
                setBounds('tcSv' .. i, x, y - 7, 44, 14)
            else
                setText('tcSv' .. i, '')
                setBounds('tcSv' .. i, -200, -200, 44, 14)
            end
        end

        -- Overhead circle: plot each jet by its position off the ship (jx nm to
        -- starboard, jy nm ahead of the bow).  Ring centre (143,173), 116 px =
        -- 2.5 nm; ship on the ring at the right.  px = CX + scale*(jx+PR),
        -- py = CY - scale*jy.  A jet outside the picture is pinned to its edge
        -- and its datablock carries the range.  Datablocks decluttered downward.
        local CX, CY, SCALE = 143, 173 + carrier.STK_DY, 116 / PR
        local tplaced = {}
        local function tfreeY(lx, ly)
            for _ = 1, 6 do
                local hit = false
                for _, p in base.ipairs(tplaced) do
                    if math.abs(p.x - lx) < 54 and math.abs(p.y - ly) < 12 then hit = true break end
                end
                if not hit then break end
                ly = ly + 12
            end
            return ly
        end
        carrier.twrPrev = carrier.twrPrev or {}
        local twrSeen = {}
        -- beta70: the stack radar shows the stack: nothing under 1,600 ft (those
        -- are on TOWER's pattern scope)
        local inStack = {}
        for _, r in base.ipairs(allAir) do if r.alt > 1600 then inStack[#inStack + 1] = r end end
        for i = 1, 12 do
            local r = inStack[i]
            if r and r.jx then
                local px = math.floor(CX + SCALE * (r.jx + PR) + 0.5)
                local py = math.floor(CY - SCALE * (r.jy or 0) + 0.5)
                local off = false
                if px < 18  then px, off = 18,  true elseif px > 268 then px, off = 268, true end
                if py < 48 + carrier.STK_DY then py, off = 48 + carrier.STK_DY, true
                elseif py > 298 + carrier.STK_DY then py, off = 298 + carrier.STK_DY, true end
                setBounds('tcDot' .. i, px - 2, py - 2, 5, 5)
                -- bearing leader from movement delta (stack feed has no heading)
                twrSeen[r.modex] = true
                local pv = carrier.twrPrev[r.modex]
                local vdx, vdy = pv and (px - pv.x) or 0, pv and (py - pv.y) or 0
                local vlen = math.sqrt(vdx * vdx + vdy * vdy)
                if vlen > 1.2 then
                    local ux, uy = vdx / vlen, vdy / vlen
                    setBounds('tvec' .. i .. 'a', px + math.floor(ux * 7 + 0.5) - 1,
                                                  py + math.floor(uy * 7 + 0.5) - 1, 3, 3)
                    setBounds('tvec' .. i .. 'b', px + math.floor(ux * 12 + 0.5) - 1,
                                                  py + math.floor(uy * 12 + 0.5) - 1, 3, 3)
                else
                    setBounds('tvec' .. i .. 'a', -300, -300, 3, 3)
                    setBounds('tvec' .. i .. 'b', -300, -300, 3, 3)
                end
                carrier.twrPrev[r.modex] = { x = px, y = py }
                local altk = math.floor((r.alt or 0) / 1000 + 0.5)
                local text
                if off then
                    text = string.format('%s %dk %dnm', r.modex:sub(1, 4), altk,
                        math.floor(math.sqrt(r.jx * r.jx + (r.jy or 0) * (r.jy or 0)) + 0.5))
                else
                    text = string.format('%s %dk', r.modex:sub(1, 6), altk)
                end
                -- beta70: the datablock stays inside the scope (the marshal table
                -- is right beside it): near the right edge it goes left of the blip
                local lx = px + 6
                if lx + #text * 7 > 270 then lx = px - 8 - #text * 7 end
                local ly = tfreeY(lx, py - 6)
                if ly > 296 + carrier.STK_DY then ly = 296 + carrier.STK_DY end
                if ly < 47 + carrier.STK_DY then ly = 47 + carrier.STK_DY end
                table.insert(tplaced, { x = lx, y = ly })
                setText('tcLbl' .. i, text)
                setBounds('tcLbl' .. i, lx, ly, 96, 13)
            else
                setBounds('tcDot' .. i, -300, -300, 5, 5)
                setText('tcLbl' .. i, '')
                setBounds('tcLbl' .. i, -300, -300, 64, 13)
                setBounds('tvec' .. i .. 'a', -300, -300, 3, 3)
                setBounds('tvec' .. i .. 'b', -300, -300, 3, 3)
            end
        end
        for m in base.pairs(carrier.twrPrev) do
            if not twrSeen[m] then carrier.twrPrev[m] = nil end
        end

        -- ── LEVEL-OFF radar (700-1600 ft, ≤4 nm): the commence→break descent
        -- gap + the 1200 ft SPIN pattern, as a range/altitude side profile. ──
        local lvl = {}
        for _, r in base.ipairs(allAir) do
            local rng = r.jx and math.sqrt(r.jx * r.jx + (r.jy or 0) * (r.jy or 0)) or 99
            if r.alt >= 700 and r.alt <= 1600 and rng <= 4 then
                lvl[#lvl + 1] = { modex = r.modex, alt = r.alt, rng = rng }
            end
        end
        table.sort(lvl, function(a, b) return a.rng < b.rng end)
        for i = 1, 8 do
            local r = lvl[i]
            if r then
                local x = math.floor(14 + r.rng / 4 * 500)
                local y = math.floor(786 + (1600 - r.alt) * 98 / 1100)       -- beta70: strip moved down 100
                if y < 788 then y = 788 elseif y > 882 then y = 882 end
                if x < 18 then x = 18 elseif x > 508 then x = 508 end
                setBounds('lvlDot' .. i, x - 2, y - 2, 5, 5)
                setText('lvlLbl' .. i, string.format('%s %d',
                    r.modex:sub(1, 6), math.floor(r.alt / 50 + 0.5) * 50))
                -- keep the label inside the strip: flip it to the left of the
                -- dot near the right edge (would otherwise clip past x=540)
                local lx = (x > 450) and (x - 70) or (x + 6)
                setBounds('lvlLbl' .. i, lx, y - 6, 64, 13)
            else
                setBounds('lvlDot' .. i, -300, -300, 5, 5)
                setText('lvlLbl' .. i, '')
                setBounds('lvlLbl' .. i, -300, -300, 64, 13)
            end
        end
    end

    -- ─── CASE III: APPROACH ALPHA / BRAVO ─────────────────────────────────
    -- 224's way: the first jet to push goes to Approach Alpha for its talk-down,
    -- the next to Approach Bravo, and so on, alternating in push order.  A jet
    -- keeps its controller until it has been off the picture 3 minutes (landed
    -- or gone), so a bolter comes round on the same one.  Clicking a jet's label
    -- or row on the LSO tab swaps it.
    -- Each reader (marshal push, STACK, LSO final) hands in the jets it sees
    -- pushed with their range; apchCommit, after all of them each poll, gives
    -- the new ones their controller nearest first (= the order they pushed).
    carrier.apch, carrier.apchPend = {}, {}
    carrier.apchAssign = function(list, touchOnly)          -- list of { modex, nm }
        local A, P, now = carrier.apch, carrier.apchPend, DCS.getRealTime() or 0
        for _, j in base.ipairs(list) do
            local mx, nm = j[1], j[2] or 99
            if A[mx] then A[mx].t = now
            elseif not touchOnly and (not P[mx] or nm < P[mx]) then P[mx] = nm end
        end
    end
    carrier.apchCommit = function()
        local A, now, new = carrier.apch, DCS.getRealTime() or 0, {}
        for mx, nm in base.pairs(carrier.apchPend) do if not A[mx] then new[#new + 1] = { mx, nm } end end
        carrier.apchPend = {}
        table.sort(new, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1] < b[1] end)
        for _, j in base.ipairs(new) do
            local k = (carrier.apchLast == 'A') and 'B' or 'A'
            carrier.apchLast = k
            A[j[1]] = { k = k, t = now }
            logInfo(string.format('approach: %s -> %s (%.1f nm)', j[1], carrier.apchWord(k), j[2]))
        end
        for mx, e in base.pairs(A) do if now - (e.t or now) > 180 then A[mx] = nil end end
    end
    carrier.apchWord = function(k) return (k == 'A' and 'ALPHA') or (k == 'B' and 'BRAVO') or nil end
    carrier.apchOf = function(mx) local e = mx and carrier.apch[mx]; return e and e.k or nil end
    carrier.apchSwap = function(mx)
        local e = mx and carrier.apch[mx]
        if not e or carrier.recoveryCase ~= 'III' then return end
        e.k = (e.k == 'A') and 'B' or 'A'
        logInfo('approach: ' .. mx .. ' swapped to ' .. carrier.apchWord(e.k))
    end

    -- ─── MARSHALL: scope scatter + scripted readout + stack racetrack ─────
    -- Scope centre (270,212), 60 nm = 150 px (2.5 px/nm), N up.  Marshal
    -- angels assigned by range order: closest inbound = angels 2, stacking up.
    local function readCczState()
        local content = (carrier.q and carrier.q.ccz) or ''
        if content == '' and not carrier.olympusActive then content = slurp(CCZ_FILE_V13) end
        local rows = {}
        for line in content:gmatch('[^\r\n]+') do
            -- prefer the 7-field form (with aircraft heading — drives the
            -- bearing leader on the scope); fall back to 6 / 5 fields
            local modex, brg, nm, alt, ias, role, ahdg =
                line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)|(%-?%d+)')
            if not modex then
                modex, brg, nm, alt, ias, role =
                    line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)')
            end
            if not modex then
                -- back-compat parse (older bridge w/o role field)
                modex, brg, nm, alt, ias =
                    line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)')
            end
            if modex then
                table.insert(rows, {
                    modex = modex, brg = tonumber(brg) or 0,
                    nm = tonumber(nm) or 0, alt = tonumber(alt) or 0,
                    ias = tonumber(ias) or 0, hdg = tonumber(ahdg),
                    support = (role == 'TKR'),
                })
            end
        end
        table.sort(rows, function(a, b) return a.nm < b.nm end)
        -- Assign marshal slots ONLY to recovering aircraft (tankers/AWACS get
        -- none).  The base differs by recovery case:
        --   CASE I   — VISUAL overhead, lowest flight angels 2, +1000 ft each.
        --   CASE III — INSTRUMENT marshal radial, lowest flight angels 6 at
        --              21 DME, each higher flight +1000 ft and +1 DME, with EATs.
        local caseIII      = (carrier.recoveryCase == 'III')
        -- CASE II & III both marshal on instruments (radial, angels 6 at 21 DME,
        -- +1000 ft / +1 DME per flight, EAT push times).  Only the terminal
        -- approach differs, so all the marshal GEOMETRY keys off instrMarshal.
        local instrMarshal = caseIII or (carrier.recoveryCase == 'II')
        local baseAng = instrMarshal and 6 or 2

        -- FLIGHT CLUSTERING — jets "holding hands" (formation: within 1.5 nm
        -- and 600 ft of each other) are ONE flight and hold ONE marshal slot,
        -- instead of each wingman eating the next 1000-ft rung.  The nearest
        -- jet of each cluster is the lead; members inherit its angels/DME/EAT.
        -- beta72: STEADY ROWS.  Until now flights were built and given their
        -- level in RANGE order, so every time two jets passed each other in the
        -- hold the leads, the assigned angels and the table rows all swapped.
        -- Now: a flight is built in side-number order (its lowest side number
        -- leads), keeps the level it was first given for as long as any of its
        -- jets is on the scope, and the table lists the levels bottom up.  A new
        -- flight takes the lowest free level (nearest first when several
        -- arrive together).
        local flights = {}
        local byModex = {}
        for _, r in base.ipairs(rows) do byModex[#byModex + 1] = r end
        table.sort(byModex, function(a, b) return a.modex < b.modex end)
        for _, r in base.ipairs(byModex) do
            if not r.support then
                r.px = r.nm * math.sin(math.rad(r.brg))
                r.py = r.nm * math.cos(math.rad(r.brg))
                local joined = nil
                for _, f in base.ipairs(flights) do
                    local lead = f[1]
                    local dx, dy = r.px - lead.px, r.py - lead.py
                    if (dx * dx + dy * dy) < 2.25 and math.abs(r.alt - lead.alt) < 600 then
                        joined = f
                        break
                    end
                end
                if joined then
                    joined[#joined + 1] = r
                    r.isLead = false
                else
                    flights[#flights + 1] = { r }
                    r.isLead = true
                end
            end
        end
        do
            carrier.mSlot = carrier.mSlot or {}          -- modex -> { level index, last seen }
            local SL, nowS = carrier.mSlot, (DCS.getRealTime() or 0)
            local used, fresh = {}, {}
            local radB = (instrMarshal and carrier.shipFB) and ((carrier.shipFB + 180) % 360) or nil
            -- A flight that has PUSHED (below the bottom of the stack, coming down
            -- the radial) has given its level back: it is listed above the stack,
            -- nearest the ship first, with no level and no altitude warning.
            local function pushedNow(f)
                if not radB then return false end
                local l = f[1]
                local d = math.rad(l.brg - radB)
                local along, cross = l.nm * math.cos(d), l.nm * math.sin(d)
                if along < 0 or along > 23 or math.abs(cross) > 4 then return false end
                if l.alt < baseAng * 1000 - 500 then return true end
                local e = SL[l.modex]
                return (e and e[6] and l.alt < baseAng * 1000 - 200) and true or false
            end
            for _, f in base.ipairs(flights) do
                if pushedNow(f) then
                    f.push = true
                else
                    local slot
                    for _, m in base.ipairs(f) do
                        local e = SL[m.modex]
                        if e and e[1] and (not slot or e[1] < slot) then slot = e[1] end
                    end
                    if slot and used[slot] then slot = nil end      -- two flights merged or split: one keeps it
                    if slot then used[slot] = true; f.slot = slot else fresh[#fresh + 1] = f end
                end
            end
            -- A flight that is ESTABLISHED in the marshal holding (within 4 nm of
            -- the radial, level on a whole thousand, no nearer than 2 nm inside
            -- that level's fix) has that level already: from the game's own
            -- marshal, or from a controller before this panel was opened.  The
            -- panel takes it over when it is free (a new flight at once, a flight
            -- it had put elsewhere after 20 s there) rather than listing an
            -- assignment nobody is flying.
            local function established(f)
                if not radB then return nil end
                local l = f[1]
                local d = math.rad(l.brg - radB)
                local along, cross = l.nm * math.cos(d), l.nm * math.sin(d)
                local lvl = math.floor(l.alt / 1000 + 0.5)
                local slot = lvl - baseAng + 1
                if slot < 1 or slot > 9 or math.abs(l.alt - lvl * 1000) > 200 then return nil end
                if math.abs(cross) > 4 or along < lvl + 13 or along > 50 then return nil end
                return slot
            end
            for _, f in base.ipairs(flights) do
                local want = f.slot and established(f)
                local e = SL[f[1].modex]
                if want and want ~= f.slot and not used[want] then
                    if e and e[4] == want and nowS - (e[5] or nowS) >= 20 then
                        used[f.slot] = nil; used[want] = true; f.slot = want
                    else
                        f.est = want
                    end
                end
            end
            table.sort(fresh, function(a, b)
                if a[1].nm ~= b[1].nm then return a[1].nm < b[1].nm end
                return a[1].modex < b[1].modex
            end)
            for _, f in base.ipairs(fresh) do        -- first the ones already holding somewhere
                local want = established(f)
                if want and not used[want] then used[want] = true; f.slot = want end
            end
            for _, f in base.ipairs(fresh) do
                if not f.slot then
                    local slot = 1
                    while used[slot] do slot = slot + 1 end
                    used[slot] = true; f.slot = slot
                end
            end
            for _, f in base.ipairs(flights) do
                for _, m in base.ipairs(f) do
                    local born = (SL[m.modex] and SL[m.modex][3]) or nowS
                    local old = SL[m.modex]
                    SL[m.modex] = { f.slot, nowS, born, f.est,
                                    f.est and ((old and old[4] == f.est and old[5]) or nowS) or nil, f.push }
                    if not f.born or born < f.born then f.born = born end
                    m.angels = f.slot and (baseAng + (f.slot - 1)) or nil
                    m.dme    = f.slot and (21 + (f.slot - 1)) or nil
                end
            end
            -- a jet that drops off the feed for a moment keeps its level for 45 s
            for mx, e in base.pairs(SL) do if nowS - e[2] > 45 then SL[mx] = nil end end
            table.sort(flights, function(a, b)
                local ap, bp = a.push and true or false, b.push and true or false
                if ap ~= bp then return ap end
                if not ap then return a.slot < b.slot end
                if a[1].nm ~= b[1].nm then return a[1].nm < b[1].nm end
                return a[1].modex < b[1].modex
            end)
        end

        -- Publish member→lead map (wingman EAT lookups on the TOWER tab) and
        -- the ASSIGNED marshal altitude per jet (off-altitude red flagging).
        carrier.flightLead = {}
        carrier.assignedAngels = {}
        for _, f in base.ipairs(flights) do
            for k = 2, #f do carrier.flightLead[f[k].modex] = f[1].modex end
            for _, m in base.ipairs(f) do carrier.assignedAngels[m.modex] = m.angels end
        end

        -- EAT push times: one per FLIGHT (leads only; members inherit).
        if instrMarshal then
            carrier.marshalEAT = carrier.marshalEAT or {}
            local M = carrier.marshalEAT
            -- lead re-election churn guard: if today's lead has no EAT but
            -- another member of the SAME flight does (they swapped ranges in
            -- the hold), the flight ADOPTS the earliest member entry instead
            -- of being chained to the back of the queue.
            for _, f in base.ipairs(flights) do
                if not M[f[1].modex] then
                    local best = nil
                    for k = 2, #f do
                        local e = M[f[k].modex]
                        if e and (not best or e < best) then best = e end
                    end
                    if best then M[f[1].modex] = best end
                end
                -- the lead's key is authoritative; member keys would go stale
                for k = 2, #f do M[f[k].modex] = nil end
            end
            local leads, keep = {}, {}
            for _, f in base.ipairs(flights) do leads[#leads + 1] = f[1] end
            for _, r in base.ipairs(rows) do keep[r.modex] = true end
            assignMarshalEAT(leads, keep)
            for _, f in base.ipairs(flights) do
                for k = 2, #f do f[k].eat = f[1].eat end
            end
        end

        -- CASE III: each jet that has pushed gets Approach Alpha or Bravo
        if carrier.recoveryCase == 'III' then
            local pushed = {}
            for _, f in base.ipairs(flights) do                 -- pushed flights come first, nearest first
                if f.push then
                    local mem = {}
                    for _, m in base.ipairs(f) do mem[#mem + 1] = m end
                    table.sort(mem, function(a, b) return a.nm < b.nm end)
                    for _, m in base.ipairs(mem) do pushed[#pushed + 1] = { m.modex, m.nm } end
                end
            end
            base.pcall(carrier.apchAssign, pushed)
        end

        -- Display rows: one line per FLIGHT ("203 +1" = lead + wingman count).
        local disp = {}
        for _, f in base.ipairs(flights) do
            local lead = f[1]
            local mx = (#f > 1) and (lead.modex:sub(1, 5) .. '+' .. (#f - 1)) or lead.modex
            local ap = ''
            for _, m in base.ipairs(f) do
                local k = carrier.apchOf(m.modex)
                if k and not ap:find(k, 1, true) then ap = ap .. k end
            end
            disp[#disp + 1] = { modex = mx, alt = lead.alt, nm = lead.nm, brg = lead.brg,
                                angels = lead.angels, dme = lead.dme, eat = lead.eat,
                                support = false, count = #f, born = f.born, push = f.push, apch = ap }
        end

        -- Scope scatter (N up).  60 nm = 148 px.  A blip DOT at the true
        -- position and the flight lead's side number beside it, nothing else:
        -- the rest (range, altitude, speed, flight, marshal slot, EAT, push)
        -- is in the hover box on the number or the dot.  Numbers declutter —
        -- if one would overlap an already-placed one, it's nudged down.
        local cx, cy, pxPerNm = 270, 206, 148/60
        local placed = {}
        local flightOf = {}
        for _, f in base.ipairs(flights) do for _, m in base.ipairs(f) do flightOf[m.modex] = f end end
        local function blipTip(r)
            local f = flightOf[r.modex]
            local L = {}
            if r.support then
                L[1] = r.modex .. '  ·  TANKER'
            elseif f and #f > 1 then
                local mx = {}
                for _, m in base.ipairs(f) do mx[#mx + 1] = m.modex end
                L[1] = string.format('%s  ·  flight of %d: %s', r.modex, #f, table.concat(mx, ' '))
            else
                L[1] = r.modex
            end
            L[#L + 1] = string.format('BRG %03d  ·  %.1f nm  ·  %d ft', mag(r.brg) % 360, r.nm, r.alt or 0)
            L[#L + 1] = (r.ias and r.ias > 0 and (r.ias .. ' kt') or '-- kt') ..
                        (r.hdg and string.format('  ·  HDG %03d', mag(r.hdg) % 360) or '')
            if f and f.push then
                local k = carrier.apchWord(carrier.apchOf(r.modex))
                L[#L + 1] = 'PUSHED' .. (k and ('  ·  Approach ' .. k) or '')
            elseif r.angels then
                local s = 'Marshal: angels ' .. r.angels
                if instrMarshal and r.dme then s = s .. ' / ' .. r.dme .. ' DME' end
                if r.eat then s = s .. '  ·  EAT ' .. clockFromSecs(r.eat) end
                L[#L + 1] = s
                local off = (r.alt or 0) - r.angels * 1000
                if math.abs(off) > 100 then L[#L + 1] = string.format('off altitude: %+d ft', off) end
            end
            return table.concat(L, '\n')
        end
        local function freeY(lx, ly)
            for _ = 1, 8 do
                local hit = false
                for _, p in base.ipairs(placed) do
                    if math.abs(p.x - lx) < 44 and math.abs(p.y - ly) < 13 then hit = true break end
                end
                if not hit then break end
                ly = ly + 13
            end
            return ly
        end
        -- Dots for EVERY jet (a formation reads as a tight cluster), but a
        -- DATABLOCK only per flight LEAD ("203+1 5k") — with a big CQ stack the
        -- per-jet labels were unreadable soup.
        local labIdx = 0
        for i = 1, 12 do
            local r = rows[i]
            if r then
                local brgR = math.rad(r.brg)
                local nmC = r.nm
                if nmC > 60 then nmC = 60 end
                local dxp = math.floor(cx + nmC * pxPerNm * math.sin(brgR))
                local dyp = math.floor(cy - nmC * pxPerNm * math.cos(brgR))
                setBounds('cczDot' .. i, dxp - 2, dyp - 2, 5, 5)
                local tip = blipTip(r)
                setTip('cczDot' .. i, tip)
                -- bearing leader: 2 dots off the blip along the jet's track
                if r.hdg then
                    local hr = math.rad(r.hdg)
                    local vx, vy = math.sin(hr), -math.cos(hr)
                    setBounds('mvec' .. i .. 'a', dxp + math.floor(vx * 7 + 0.5) - 1,
                                                  dyp + math.floor(vy * 7 + 0.5) - 1, 3, 3)
                    setBounds('mvec' .. i .. 'b', dxp + math.floor(vx * 12 + 0.5) - 1,
                                                  dyp + math.floor(vy * 12 + 0.5) - 1, 3, 3)
                else
                    setBounds('mvec' .. i .. 'a', -300, -300, 3, 3)
                    setBounds('mvec' .. i .. 'b', -300, -300, 3, 3)
                end
                if r.isLead or r.support then
                    labIdx = labIdx + 1
                    local lx = dxp + 6
                    local ly = freeY(lx, dyp - 6)
                    table.insert(placed, { x = lx, y = ly })
                    setText('rowCcz' .. labIdx, r.modex:sub(1, 6))
                    setTip('rowCcz' .. labIdx, tip)
                    setBounds('rowCcz' .. labIdx, lx, ly, 44, 13)
                end
            else
                setBounds('cczDot' .. i, -300, -300, 5, 5)
                setTip('cczDot' .. i, '')
                setBounds('mvec' .. i .. 'a', -300, -300, 3, 3)
                setBounds('mvec' .. i .. 'b', -300, -300, 3, 3)
            end
        end
        for i = labIdx + 1, 12 do
            setText('rowCcz' .. i, '')
            setTip('rowCcz' .. i, '')
            setBounds('rowCcz' .. i, -300, -300, 44, 13)
        end

        -- beta69: jets INSIDE 8 nm (the overhead stack and the pattern).  The
        -- marshal list above starts at 8 nm so these never take a marshal slot,
        -- but the scope left them out too and the stack looked empty.  They
        -- come from the pattern feed (metres ahead / to starboard of the ship);
        -- at this scale 8 nm is 20 px, so they get dots and ONE count label.
        local nearN = 0
        if carrier.shipHdg then
            local pc = (carrier.q and carrier.q.pattern) or ''
            if pc == '' and not carrier.olympusActive then pc = slurp(PATTERN_FILE_V13) end
            local hr = math.rad(carrier.shipHdg)
            for line in pc:gmatch('[^\r\n]+') do
                local ahead, stbd = line:match('[^|]+|%-?%d+|%-?%d+|[^|]+|(%-?[%d%.]+)|(%-?[%d%.]+)')
                ahead, stbd = tonumber(ahead), tonumber(stbd)
                if ahead and (ahead * ahead + stbd * stbd) <= (8 * 1852) ^ 2 and nearN < 16 then
                    nearN = nearN + 1
                    local n = (ahead * math.cos(hr) - stbd * math.sin(hr)) / 1852
                    local e = (ahead * math.sin(hr) + stbd * math.cos(hr)) / 1852
                    setBounds('cczNear' .. nearN, math.floor(cx + e * pxPerNm + 0.5) - 1,
                                                  math.floor(cy - n * pxPerNm + 0.5) - 1, 3, 3)
                end
            end
        end
        for i = nearN + 1, 16 do setBounds('cczNear' .. i, -300, -300, 3, 3) end
        if nearN > 0 then
            setText('lblCczNear', nearN .. ' inside 8 nm')
            setBounds('lblCczNear', cx - 44, cy + 24, 96, 13)
        else
            setText('lblCczNear', '')
            setBounds('lblCczNear', -300, -300, 96, 13)
        end

        -- BRC heading vector — dots from scope centre outward along the ship's
        -- heading (north-up scope), so the boat's heading is visible and
        -- rotates with it.  No widget rotation needed (just re-position dots).
        local hdg = carrier.shipHdg
        if hdg then
            local hr = math.rad(hdg)
            local sx, sy = math.sin(hr), -math.cos(hr)
            for i = 1, 7 do
                local rr = 12 + (i - 1) * 9
                setBounds('hdgDot' .. i,
                    math.floor(cx + rr * sx - 2), math.floor(cy + rr * sy - 2), 4, 4)
            end
            -- the BRC readout sits in the scope's top-left corner, clear of the
            -- traffic round the ship (it used to ride the tip of the vector)
            setText('lblBrcTip', 'BRC ' .. string.format('%03d', mag(hdg)))
            setBounds('lblBrcTip', 24, 60, 90, 18)
        else
            for i = 1, 7 do setBounds('hdgDot' .. i, -300, -300, 4, 4) end
            setText('lblBrcTip', '')
        end

        -- Table/stack/readback consume the per-FLIGHT display rows.
        local tblRows = disp

        -- ONE scripted marshal call (nearest recovering aircraft) — phrased for
        -- the active recovery case.
        local cs  = carrier.callsign or 'Mother'
        local alt = carrier.altimeter or '29.92'
        local brc = carrier.shipHdg
        -- (clockFromSecs is shared at the reader scope above)
        -- Weather text derived from the LIVE mission weather, so the radio call
        -- and the blurb MATCH what's actually set.  cloudWord = sky condition,
        -- visPhrase = "limited" under 10 nm else "N miles", precipWord appended.
        local function weatherText()
            local d = carrier.wxCloudDens
            local cloud = 'clear'
            if d then
                if     d <= 2 then cloud = 'clear'
                elseif d <= 4 then cloud = 'few clouds'
                elseif d <= 6 then cloud = 'scattered clouds'
                elseif d <= 8 then cloud = 'broken clouds'
                else               cloud = 'overcast' end
            end
            local precip = carrier.wxPrecip or 0
            local pword = (precip >= 2) and 'thunderstorms' or (precip == 1) and 'rain' or nil
            if pword then cloud = cloud .. ' with ' .. pword end
            local visNm = carrier.wxVisM and (carrier.wxVisM / 1852) or nil
            local visStr, limited
            if not visNm or visNm >= 10 then visStr, limited = '10 plus miles', false
            elseif visNm >= 1 then visStr, limited = string.format('%d miles', math.floor(visNm + 0.5)), true
            else visStr, limited = string.format('%.1f miles', visNm), true end
            return cloud, visStr, limited, visNm
        end
        local wxCloud, wxVisStr, wxLimited = weatherText()
        local wxVisCall = wxLimited and 'limited' or wxVisStr

        local lineIdx = 0
        local function put(txt)
            lineIdx = lineIdx + 1
            if lineIdx <= 5 then setText('rowMarCall' .. lineIdx, txt) end
        end
        -- the call is for the flight that checked in last (beta72; it was the
        -- nearest one, which changed with every lap of the hold)
        local r1 = nil
        for _, r in base.ipairs(tblRows) do
            if not r.support and not r.push and (not r1 or (r.born or 0) > (r1.born or 0)) then r1 = r end
        end
        if instrMarshal then
            -- CASE II & III share the INSTRUMENT marshal readback (radial/DME/
            -- angels); shown at all times since the boat info is constant.  The
            -- approach TYPE differs: III = CV-1 instrument approach to the ship;
            -- II = penetration, then a VISUAL overhead break at the ship.
            local fb     = carrier.shipFB and mag(carrier.shipFB) or nil   -- magnetic
            local fbStr  = fb and string.format('%03d', fb) or '---'
            local recip  = fb and ((fb + 180) % 360) or nil
            local recipS = recip and string.format('%03d', recip) or '---'
            local mx     = r1 and r1.modex or '----'
            local ang    = r1 and r1.angels or baseAng
            local dme    = r1 and r1.dme or 21
            local approach = caseIII
                and "   Case III recovery in effect, expect CV-1 approach."
                or  "   Case II recovery in effect, expect visual approach at the ship."
            put(string.format("%s, %s Marshall, Mother's weather is %s, visibility %s,", mx, cs, wxCloud, wxVisCall))
            put(approach)
            put(string.format("   Altimeter reads %s, FB %s,", alt, fbStr))
            put(string.format("   marshal on Mother's %s radial, angels %d, %d DME,", recipS, ang, dme))
            put("   report when established.")
        else
            -- CASE I readback — squadron SOP phrasing; shown AT ALL TIMES (boat
            -- info is constant), lead modex fills in as a jet checks in.
            local ang    = r1 and r1.angels or baseAng
            local mx     = r1 and r1.modex or '----'
            local brcStr = brc and string.format('%03d', mag(brc)) or '---'
            put(string.format("%s, %s Marshall, Case I recovery in effect, CV-1 approach,", mx, cs))
            put(string.format("   Mother's weather %s, visibility %s,", wxCloud, wxVisStr))
            put(string.format("   altimeter %s, expected BRC %s.", alt, brcStr))
            put(string.format("   Marshal overhead angels %d, report see me at ten.", ang))
        end
        for i = lineIdx + 1, 5 do setText('rowMarCall' .. i, '') end

        -- Weather blurb (bottom of MARSHALL) — WEATHER ONLY.  Wind/altimeter/
        -- BRC live in the MOTHER block (and the radio call) — they were shown
        -- in three places.
        do
            local parts = { 'WX ' .. wxCloud }
            parts[#parts + 1] = 'vis ' .. wxVisStr
            if carrier.wxCloudBase and carrier.wxCloudDens and carrier.wxCloudDens > 2 then
                parts[#parts + 1] = string.format('base %d ft', carrier.wxCloudBase)
            end
            setText('lblMarWx', table.concat(parts, '  ·  '))
        end

        -- MOTHER boat-info block (replaces the old 2nd call).  CASE III shows the
        -- Final Bearing (BRC-9, the approach course) + its reciprocal (the marshal
        -- radial pilots hold on) instead of the BRC.
        do
            local brcM = brc and mag(brc) or nil              -- magnetic BRC/FB/RECIP
            local fbM  = carrier.shipFB and mag(carrier.shipFB) or nil
            local brcS = brcM and string.format('%03d', brcM) or '---'
            local fb   = fbM
            local fbS  = fb and string.format('%03d', fb) or '---'
            if instrMarshal then
                local recip  = fb and ((fb + 180) % 360) or nil
                local recipS = recip and string.format('%03d', recip) or '---'
                setText('lblBoat1', string.format(
                    'FINAL BEARING %s (BRC-9)   RECIP %s   ALT %s', fbS, recipS, alt))
            else
                setText('lblBoat1', string.format('BRC %s   FB %s   ALT %s', brcS, fbS, alt))
            end
            if carrier.shipWindFrom and carrier.shipWindKts then
                setText('lblBoat2', string.format(
                    'WIND %03d/%d kt   ACROSS DECK %dH %dX',
                    carrier.shipWindFrom, carrier.shipWindKts,
                    carrier.shipHeadKts or 0, carrier.shipCrossKts or 0))
            elseif carrier.olympusActive and carrier.shipSpd then
                setText('lblBoat2', string.format(
                    'SHIP %d kt   (wind n/a on Olympus feed)', carrier.shipSpd))
            else
                setText('lblBoat2', 'WIND ---/-- kt   ACROSS DECK --')
            end
        end

        -- Marshal assignment table — per cell: MODEX/ALT/RNG/BRG/ANG/EAT.
        -- EAT (Expected Approach Time) is a CASE III concept — 1 min spacing
        -- from the carrier's time-of-day; CASE I overhead has none ("--").
        local tod = carrier.shipTod
        for i = 1, 13 do
            local r = tblRows[i]
            if r then
                setText('mCell'..i..'_1', ' ' .. r.modex:sub(1, 7))
                setAltCell('mCell'..i..'_2', r.alt or 0, (not r.support) and r.angels or nil)
                setText('mCell'..i..'_3', string.format('%4.1f', r.nm or 0))
                setText('mCell'..i..'_4', string.format('%3d', mag(r.brg or 0)))
                if r.support then
                    -- tanker/AWACS: altitude only, no marshal slot
                    setText('mCell'..i..'_5', 'TKR')
                    setText('mCell'..i..'_6', ' --')
                elseif r.push then
                    setText('mCell'..i..'_5', '--')
                    setText('mCell'..i..'_6', (r.apch and r.apch ~= '') and ('PUSH ' .. r.apch) or ' PUSH')
                else
                    setText('mCell'..i..'_5', string.format('%2d', r.angels or 0))
                    if instrMarshal then
                        setText('mCell'..i..'_6', r.eat and clockFromSecs(r.eat) or '--:--')
                    else
                        setText('mCell'..i..'_6', '  --')
                    end
                end
            else
                for ccol = 1, 6 do setText('mCell'..i..'_'..ccol, '') end
            end
        end

        -- Marshal stack: bordered angels grid (6 rungs).  The rung labels +
        -- modex placement shift with the case — CASE I shows angels 2..7,
        -- CASE III shows the marshal-radial angels 6..11.
        local rungBase = instrMarshal and 6 or 2
        for k = 2, 7 do
            setText('lblStkA' .. k, tostring(rungBase + (k - 2)))   -- A2=bottom .. A7=top
        end
        setText('lblMarStackHdr', instrMarshal and 'STACK  ·  marshal radial' or 'STACK  ·  angels')
        for i = 1, 12 do
            local r = tblRows[i]
            if r and r.angels then
                local rel = r.angels - rungBase
                if rel < 0 then rel = 0 elseif rel > 5 then rel = 5 end
                local y = 578 + (5 - rel) * 38 + 6
                setText('stkSlot' .. i, r.modex:sub(1, 8))
                setBounds('stkSlot' .. i, 134, y, 92, 13)
            else
                setText('stkSlot' .. i, '')
                setBounds('stkSlot' .. i, -300, -300, 92, 13)
            end
        end

        setText('lblMTblHdr', instrMarshal
            and ('MARSHAL  ·  CASE ' .. (carrier.recoveryCase or 'III') .. ' radial (DME/EAT)')
            or  'MARSHAL  ·  CASE I overhead')
        setText('lblMarRadioHdr', 'RADIO READOUT  ·  CASE ' .. (carrier.recoveryCase or 'I'))
        if #rows > 0 then
            setText('lblMarStatus', string.format('CASE %s  ·  %d aircraft / %d flights in CCZ',
                carrier.recoveryCase or 'I', #rows, #flights))
        else
            setText('lblMarStatus', 'CASE ' .. (carrier.recoveryCase or 'I') .. '  ·  (no aircraft in CCZ)')
        end
    end

    -- ─── LSO CASE I pattern visual ───────────────────────────────────────
    -- v1.3-beta29: aircraft slots (acftPat1..8) get repositioned to the
    -- landmark coords for whichever pattern point the bridge classified
    -- them at.  Multiple aircraft at the same point stack vertically.
    -- v1.3-beta29: HORIZONTAL racetrack — bottom leg y=220 (upwind, ship at
    -- the right end), right leg x=468 (break climb), top leg y=90 (downwind,
    -- right→left), rounded 180 on the left.
    -- ─── Groove timer ────────────────────────────────────────────────────
    -- Nominal CASE I groove is ~15-18 s (see the pattern diagram's "17s").
    -- beta69: the bands are the grading rule set's (squadron 15-22 s; Hornet
    -- School NESA under 12, (LIG) over 22, _LIG_ over 25)
    -- beta71: the read-out is the grader's own clock (carrier.grooveShow in
    -- the auto-paddles block), so it shows the number the grade gets.
    local function updateGrooveTimer()
        if carrier.window and carrier.grooveShow then carrier.grooveShow() end
    end

    -- Pixel position each classified point SNAPS to on the rounded racetrack
    -- (must match Tools/gen_lso_pattern.py POINTS).
    -- Nominal station positions (doc only since the live plot — beta54 values
    -- from gen_lso_pattern.py, real-tacview-derived geometry).
    local PATTERN_XY = {
        INITIAL  = { 210, 216 },
        BREAK    = { 413, 116 },
        DOWNWIND = { 320,  91 },
        ABEAM    = { 262,  91 },
        ['180']  = { 127, 172 },
        GROOVE   = { 218, 186 },
        TRAP     = { 290, 193 },
    }
    -- Per-frame smoother for the CASE I/II live plot: eases each aircraft dot
    -- toward its latest target (set ~1 Hz by readPatternState in carrier.acftLerp)
    -- so a pass flies the pattern fluidly instead of snapping between stations.
    local function updateAcftLerp()
        local L = carrier.acftLerp
        if not L then return end
        for s = 1, 8 do
            local e = L[s]
            if e and e.active then
                e.x = e.x + (e.tx - e.x) * 0.18
                e.y = e.y + (e.ty - e.y) * 0.18
                local x, y = math.floor(e.x + 0.5), math.floor(e.y + 0.5)
                setBounds('acftDot' .. s, x - 2, y - 2, 5, 5)
                -- bearing leader along the jet's track
                if e.vx then
                    setBounds('lvec' .. s .. 'a', x + math.floor(e.vx * 7 + 0.5) - 1,
                                                  y + math.floor(e.vy * 7 + 0.5) - 1, 3, 3)
                    setBounds('lvec' .. s .. 'b', x + math.floor(e.vx * 12 + 0.5) - 1,
                                                  y + math.floor(e.vy * 12 + 0.5) - 1, 3, 3)
                end
                -- label only changes at 1 Hz — setText only when it actually does
                local lb = string.format('%s %d', e.modex:sub(1, 7), e.alt or 0)        -- exact feet
                if lb ~= e.lb then setText('acftPat' .. s, lb); e.lb = lb end
                setBounds('acftPat' .. s, x + 7, y - 6, 84, 13)
                e.parked = false
            elseif e and not e.parked then
                -- park ONCE (don't churn setBounds/setText every idle frame); the
                -- entry stays so a continuing jet keeps easing, while a NEW jet on
                -- this slot is force-snapped by readPatternState (fresh handling).
                setBounds('acftDot' .. s, -300, -300, 5, 5)
                setText('acftPat' .. s, '')
                setBounds('acftPat' .. s, -300, -300, 64, 13)
                setBounds('lvec' .. s .. 'a', -300, -300, 3, 3)
                setBounds('lvec' .. s .. 'b', -300, -300, 3, 3)
                e.parked = true
                e.lb = nil
                e.vx, e.vy = nil, nil
            end
        end
    end

    -- ═══ AUTO-PADDLES — LSO pass grading (beta69: Marvin's LSO-bot rules) ════
    -- Rules and limits follow the squadron notebook note carrier/lso-bot-grading
    -- (Marvin, 2026-12-14): positions by distance from the aim point, three
    -- deviation sizes, and two rule sets, squadron "default v3" and Hornet
    -- School "hs v1".  What this panel CANNOT see from its feed: angle of attack
    -- (no fast / slow calls) and a nose-first landing (no cut for that).
    -- GEOMETRY (beta70).  The centreline is the game's own landing strip for
    -- the carrier (USS_Nimitz_RunwaysAndRoutes.lua: through deck -45 / -10.49,
    -- 9.1359 deg left of the bow, 240 m long, so its aft end, the ramp, is
    -- 120 m behind that point).  Everything is measured for the HOOK: the wire
    -- is decided where the hook reaches the deck, not the wheels.  Calibrated
    -- on eight AI Hornet traps the game itself scored "WIRE# 2" (server log
    -- and Tacview, 2026-12-14): a Hornet sits 22.03 m above the sea on deck;
    -- its hook is taken to touch when the jet is 1.2 m above that (the height
    -- at which all eight fall inside one 12.2 m wire spacing), which puts the
    -- 2-wire 12.2 m short of the aim point used here, the middle of the
    -- 3-wire's catch.  On that scale the ideal 3.5 deg pass clears the ramp by
    -- 4.5 m (14.8 ft).  Not yet checked against a human pass.
    local LSO = {
        CL_A = -45.0, CL_S = -10.49,     -- a point on the landing centreline, deck metres (ahead, starboard)
        AIM = -37.8,                     -- metres along the strip from that point where the jet is when its hook touches for a 3-wire
        HOOK_H = 1.2,                    -- jet's height above its on-deck height when the hook touches, m
        WIRE_M = 12.2,                   -- wire spacing, m
        DECK_M = 22.03,                  -- Hornet reference height on deck, m above sea
        GS_DEG = 3.5,
        RAMP = 74,                       -- jet's distance from the aim point when its hook is over the ramp, m
        S9 = math.sin(math.rad(9.1359)), C9 = math.cos(math.rad(9.1359)),
        POS = { { 'X', 1389, 926 }, { 'IM', 926, 463 }, { 'IC', 463, 150 }, { 'AR', 150, 70 }, { 'IW', 70, 0 } },
        -- slight / plain / very.  Degrees at X, IM, IC; metres at AR and IW.
        GS = { X = { 0.35, 0.7, 1.2 }, IM = { 0.35, 0.7, 1.2 }, IC = { 0.35, 0.7, 1.2 }, AR = { 0.7, 1.4, 2.2 } },
        LU = { X = { 1.5, 3, 5 }, IM = { 0.8, 1.6, 3 }, IC = { 0.7, 1.4, 2.5 }, AR = { 1.5, 3, 5 }, IW = { 1.5, 3, 5 } },
        -- Hornet School points are in the note.  The squadron set's are not:
        -- these are the usual greenie-board values.
        POINTS = { SQN = { ['_OK_'] = 5, OK = 4, ['(OK)'] = 3, B = 2.5, ['--'] = 2, WO = 1, C = 0 },
                   HS  = { OK = 4, ['(OK)'] = 3, B = 2.5, ['--'] = 2, WO = 1, C = 0 } },
        NAME = { SQN = 'squadron', HS = 'Hornet School' },
    }
    LSO.size = function(v, lim)
        local a = math.abs(v)
        if a >= lim[3] then return 3 elseif a >= lim[2] then return 2 elseif a >= lim[1] then return 1 end
        return 0
    end
    LSO.mark = function(sym, size)
        if size == 3 then return '_' .. sym .. '_' elseif size == 2 then return sym end
        return '(' .. sym .. ')'
    end
    -- one sample -> position, glideslope error, lineup error (+ = high / right)
    LSO.measure = function(dtg, lu, hM)
        for _, z in base.ipairs(LSO.POS) do
            if dtg < z[2] and dtg >= z[3] then
                if z[1] == 'IW' then return 'IW', nil, lu end
                if z[1] == 'AR' then return 'AR', hM - dtg * math.tan(math.rad(LSO.GS_DEG)), lu end
                return z[1], math.deg(math.atan2(hM, dtg)) - LSO.GS_DEG, math.deg(math.atan2(lu, dtg))
            end
        end
    end
    -- which rule set: squadron unless the user switched (kept across restarts)
    LSO.rules = function(set)
        if set then
            carrier.lsoRules = set
            base.pcall(function()
                local dir = lfs.writedir() .. 'CarrierGUI\\'
                if not lfs.attributes(dir) then lfs.mkdir(dir) end
                local f = io.open(dir .. 'lso-rules.txt', 'w'); if f then f:write(set); f:close() end
            end)
        elseif not carrier.lsoRules then
            carrier.lsoRules = 'SQN'
            base.pcall(function()
                local f = io.open(lfs.writedir() .. 'CarrierGUI\\lso-rules.txt', 'r')
                if f then if (f:read('*l') or '') == 'HS' then carrier.lsoRules = 'HS' end f:close() end
            end)
        end
        return carrier.lsoRules
    end
    -- groove-time call: tag and cost (0 none, 1 one grade down, 2 automatic --)
    LSO.groove = function(secs, rules)
        if not secs or secs <= 0 then return '', 0 end
        if rules == 'HS' then
            if secs > 25 then return '_LIG_', 2 elseif secs > 22 then return '(LIG)', 1 elseif secs < 12 then return 'NESA', 0 end
        else
            if secs > 22 then return 'LIG', 1 elseif secs < 15 then return 'NESA', 1 end
        end
        return '', 0
    end
    -- THE GROOVE CLOCK on the LSO tab reads the pass the grader is timing: it
    -- starts when the grader starts the groove (established on final inside
    -- 3/4 nm), stops at touchdown, and after the pass shows the very number the
    -- grade got.  Until beta71 it ran off the feed's coarse GROOVE label, which
    -- starts and stops at other moments.  CASE III is not timed.
    carrier.grooveShow = function()
        local now = DCS.getRealTime() or 0
        local m, e, down, t0
        if carrier.recoveryCase ~= 'III' then
            for modex, p in base.pairs(carrier.lsoPass or {}) do
                if p.t0 and ((not t0) or p.t0 > t0) then
                    local stop = p.tT or (p.goneT and (p.t1 or p.goneT))    -- touched down, or last seen flying
                    m, t0, e, down = modex, p.t0, (stop or now) - p.t0, (stop ~= nil)
                end
            end
        end
        local g = carrier.lastGroove
        if m then
            setText('lblGrooveTimer', string.format('%d s', math.floor(math.max(e, 0) + (down and 0.5 or 0))))
            setText('lblGrooveLast', (down and 'ON DECK:  ' or 'IN GROOVE:  ') .. m:sub(1, 8))
        elseif g and (g.secs or 0) > 0 then
            local tag = LSO.groove(g.secs, LSO.rules())
            setText('lblGrooveTimer', string.format('%d s', g.secs))
            setText('lblGrooveLast', string.format('LAST PASS:  %s   (%s)', g.modex:sub(1, 8), (tag ~= '') and tag or 'on time'))
        elseif g then
            setText('lblGrooveTimer', '-- s')
            setText('lblGrooveLast', string.format('LAST PASS:  %s   (%s)', g.modex:sub(1, 8), g.why or 'not timed'))
        else
            setText('lblGrooveTimer', '-- s')
            setText('lblGrooveLast', '(waiting for a pass)')
        end
    end
    -- zacc[pos] = { gs = sum, gn = samples, lu = sum, ln = samples }: the MEAN
    -- over a position is what gets sized.  endState TRAP / B / WO; wire 1-4 or
    -- nil; secs = groove time (nil or 0 = not timed); cut = hook low at the ramp.
    LSO.grade = function(zacc, endState, wire, secs, rules, cut)
        local hs = (rules == 'HS')
        local sh, anyVery, anyPlain, plainClose, devPos = {}, false, false, 0, 0
        for _, z in base.ipairs(LSO.POS) do
            local name, a = z[1], zacc[z[1]]
            if a then
                local worst = 0
                if LSO.GS[name] and (a.gn or 0) > 0 then
                    local v = a.gs / a.gn
                    local s = LSO.size(v, LSO.GS[name])
                    if s > 0 then sh[#sh + 1] = LSO.mark(v > 0 and 'H' or 'LO', s) .. name end
                    if s > worst then worst = s end
                end
                if (a.ln or 0) > 0 then
                    local v = a.lu / a.ln
                    local s = LSO.size(v, LSO.LU[name])
                    if s > 0 then sh[#sh + 1] = LSO.mark(v > 0 and 'LUR' or 'LUL', s) .. name end
                    if s > worst then worst = s end
                end
                if worst == 3 then anyVery = true end
                if worst == 2 then anyPlain = true end
                if worst >= 2 and (name == 'IC' or name == 'AR' or name == 'IW') then plainClose = plainClose + 1 end
                if worst >= 1 then devPos = devPos + 1 end
            end
        end
        local tag, late = LSO.groove(secs, rules)
        if tag ~= '' then sh[#sh + 1] = tag end
        local grade
        if cut then grade = 'C'
        elseif endState == 'WO' then grade = 'WO'
        elseif endState == 'B' then grade = 'B'
        elseif anyVery or plainClose >= 2 or late == 2 then grade = '--'
        else
            local step                               -- 0 _OK_, 1 OK, 2 (OK), 3 --
            if anyPlain then step = 2
            elseif (not hs) and devPos >= 3 then step = 2
            elseif devPos > 0 then step = 1
            elseif (not hs) and wire == 3 then step = 0
            else step = 1 end
            step = step + late
            if hs and step < 1 then step = 1 end
            grade = ({ [0] = '_OK_', 'OK', '(OK)', '--' })[step]
            if wire == 1 then
                if hs then
                    if grade == 'OK' or grade == '(OK)' then grade = '--' end
                elseif grade == 'OK' or grade == '_OK_' then
                    grade = '(OK)'
                end
            end
        end
        return grade, table.concat(sh, ' '), (LSO.POINTS[hs and 'HS' or 'SQN'][grade] or 0)
    end

    do  -- self-test: one case per rule that can go wrong
        local function mk(gs, lu)
            local t = {}
            for _, z in base.ipairs(LSO.POS) do t[z[1]] = { gs = gs, gn = 1, lu = lu, ln = 1 } end
            return t
        end
        local hi = mk(0, 0); hi.X = { gs = 0.5, gn = 1, lu = 0, ln = 1 }                 -- (H)X only
        local got = table.concat({
            (LSO.grade(mk(0, 0), 'TRAP', 3, 18, 'SQN')),      -- _OK_
            (LSO.grade(mk(0, 0), 'TRAP', 2, 18, 'SQN')),      -- OK
            (LSO.grade(mk(0, 0), 'TRAP', 3, 24, 'SQN')),      -- OK   (long groove costs one)
            (LSO.grade(hi, 'TRAP', 3, 18, 'SQN')),            -- OK
            (LSO.grade(hi, 'TRAP', 1, 18, 'SQN')),            -- (OK) (1-wire)
            (LSO.grade(mk(0.5, 0), 'TRAP', 3, 18, 'SQN')),    -- (OK) (small at 3+ positions)
            (LSO.grade(mk(0, 0), 'TRAP', 3, 18, 'HS')),       -- OK   (no _OK_)
            (LSO.grade(hi, 'TRAP', 1, 18, 'HS')),             -- --   (1-wire)
            (LSO.grade(mk(0, 0), 'TRAP', 3, 26, 'HS')),       -- --   (_LIG_)
            (LSO.grade(mk(0, 0), 'TRAP', 3, 18, 'SQN', true)),-- C
        }, ' ')
        if got == '_OK_ OK OK OK (OK) (OK) OK -- -- C' then
            logInfo('auto-paddles self-test PASS')
        else
            logErr('auto-paddles SELF-TEST FAILED: ' .. got)
        end
    end

    -- TRAP SHEET: greenie points per grade, a session tally on the panel and
    -- every pass appended to Saved Games\DCS\CarrierGUI\trapsheet.csv so the
    -- board survives a restart (all in game, no web page).
    local function lsoTally(add)
        local t = carrier.lsoTally or { n = 0, pts = 0, traps = 0, tries = 0 }
        carrier.lsoTally = t
        if add then
            t.n = t.n + 1
            t.pts = t.pts + (add.pts or 0)
            t.tries = t.tries + 1
            if add.grade ~= 'B' and add.grade ~= 'WO' then t.traps = t.traps + 1 end
        end
        return t
    end
    local function lsoTrapSheet(g)
        base.pcall(function()
            local dir = lfs.writedir() .. 'CarrierGUI\\'
            if not lfs.attributes(dir) then lfs.mkdir(dir) end
            local path = dir .. 'trapsheet.csv'
            -- wire: a bare number is the game's own; "~2" is this panel's estimate
            local HDR = 'date,time,mission_time_s,modex,grade,points,shorthand,wire,groove_s,rules,game_lso'
            -- a sheet with other columns (an older build): keep it under a
            -- dated name and start a new one
            local old = io.open(path, 'r')
            if old then
                local first = old:read('*l') or ''
                old:close()
                if first ~= HDR then os.rename(path, dir .. 'trapsheet-until-' .. os.date('%Y%m%d-%H%M%S') .. '.csv') end
            end
            local isNew = not lfs.attributes(path)
            local f = io.open(path, 'a'); if not f then return end
            if isNew then f:write(HDR .. '\n') end
            local mt = (DCS.getModelTime and DCS.getModelTime()) or 0
            f:write(string.format('%s,%s,%d,%s,%s,%s,%s,%s,%d,%s,%s\n', os.date('%Y-%m-%d'), os.date('%H:%M:%S'),
                math.floor(mt), (g.modex or ''):gsub(',', ' '), g.grade, tostring(g.pts or 0),
                g.sh or '', g.wire and ((g.wireEst and '~' or '') .. g.wire) or '', g.secs or 0, g.rules or '',
                g.game or ''))
            f:close()
        end)
    end

    local function finishLsoPass(modex, p, endState)
        carrier.lsoPass[modex] = nil
        -- not an approach at all (a jet crossing the window high): no grade
        if not p.touched and (p.minH or 999) > 110 then return end
        -- touchdown point and time, carried on from the last two samples in the
        -- air: the feed is about one sample a second, 55 m apart
        -- (s.h is the HOOK's height; the samples are the last two with the
        -- hook still clear of the deck, so the flare after that does not matter)
        local wire, tTouch = nil, p.t1
        local s1, s2 = p.a1, p.a2
        if s1 and s2 and s2.h > s1.h and s2.dtg > s1.dtg then
            local td = s1.dtg - s1.h * (s2.dtg - s1.dtg) / (s2.h - s1.h)
            if endState == 'TRAP' then
                wire = 3 - math.floor(td / LSO.WIRE_M + 0.5)
                if wire < 1 then wire = 1 elseif wire > 4 then wire = 4 end
            end
            if s1.t > s2.t then tTouch = s1.t + (s1.dtg - td) * (s1.t - s2.t) / (s2.dtg - s1.dtg) end
            -- came down before the next sample past the ramp: carry the same
            -- line on to the ramp for the height over it
            if not p.rampH and endState ~= 'WO' and s1.dtg > LSO.RAMP then
                p.rampH = s1.h - (s1.dtg - LSO.RAMP) * (s2.h - s1.h) / (s2.dtg - s1.dtg)
            end
        end
        local secs = (p.t0 and tTouch and endState ~= 'WO') and math.floor(tTouch - p.t0 + 0.5) or 0
        -- CASE III is a straight-in from miles out: groove time means nothing
        local timed = (carrier.recoveryCase ~= 'III') and secs or 0
        carrier.lastGroove = { modex = modex, secs = timed,
            why = (endState == 'WO') and 'wave-off' or ((carrier.recoveryCase == 'III') and 'CASE III: not timed' or 'not timed') }
        local rules = LSO.rules()
        local cut = (p.rampH ~= nil and p.rampH < 1.5)
        -- THE WIRE.  The game's own LSO result, when this server passes it on
        -- (server hook v5), is the truth and is used for the wire rules.  The
        -- wire worked out here from one position a second is an estimate: it
        -- is shown as "~2-wire" and does NOT move the grade.
        local g = { modex = modex, sh = '', wire = wire, wireEst = (wire ~= nil), secs = secs, rules = rules,
                    z = p.z or {}, endState = endState, timed = timed, cut = cut, t = DCS.getRealTime() or 0 }
        local game = nil
        for i, w in base.ipairs(carrier.lsoGame or {}) do
            if (g.t - w.t) < 40 and LSO.sameJet(modex, w.ids) then game = table.remove(carrier.lsoGame, i); break end
        end
        if game then
            g.game = game.text
            if endState == 'TRAP' and game.wire then g.wire, g.wireEst = game.wire, false end
        end
        g.grade, g.sh, g.pts = LSO.grade(g.z, endState, (not g.wireEst) and g.wire or nil, timed, rules, cut)
        -- on a server that sends results, hold the tally and the trap sheet a
        -- few seconds so a result that comes just after still gets in
        if carrier.lsoGameOn and not g.game then g.due = g.t + 6 end
        carrier.lsoGrades = carrier.lsoGrades or {}
        table.insert(carrier.lsoGrades, 1, g)
        while #carrier.lsoGrades > 5 do
            local old = table.remove(carrier.lsoGrades)
            if old.due then old.due = nil; lsoTally(old); lsoTrapSheet(old) end
        end
        if not g.due then lsoTally(g); lsoTrapSheet(g) end
        -- TOWER scope: flag the jet that is coming round again
        if carrier.towerNote and (g.grade == 'B' or g.grade == 'WO') then
            carrier.towerNote(modex, g.grade == 'B' and 'BOLTER' or 'WAVE-OFF')
        end
        logInfo(string.format('auto-paddles (%s): %s %s %s %s %ds%s%s', LSO.NAME[rules], modex, g.grade,
            g.sh ~= '' and g.sh or 'clean', g.wire and ((g.wireEst and '~' or '') .. g.wire .. '-wire') or '-', secs,
            p.rampH and string.format('  hook over ramp %.1f m', p.rampH) or '',
            g.game and ('  game: ' .. g.game) or ''))
    end

    carrier.lsoGameResult = function(...) return LSO.gameResult(...) end
    -- the game's own LSO result for a pass, passed on by the server hook:
    -- "<ids> <wire or 0> <the LSO comment>".  ids = every way the server can name
    -- the jet (number ending the unit name, tail number, callsign, unit name),
    -- comma-separated: the panel's own name for it depends on the data source.
    LSO.key = function(v) return (tostring(v or ''):lower():gsub('[^%w]', '')) end
    LSO.sameJet = function(modex, ids)
        local k = LSO.key(modex)
        if k == '' then return false end
        for id in tostring(ids or ''):gmatch('[^,]+') do if LSO.key(id) == k then return true end end
        return false
    end
    LSO.gameResult = function(modex, wire, text)
        local nowT = DCS.getRealTime() or 0
        wire = tonumber(wire)
        if wire and (wire < 1 or wire > 4) then wire = nil end
        text = (text or ''):gsub('^%s*LSO:%s*', ''):gsub('%s+', ' '):gsub('[,\r\n]', ' ')
        logInfo('game LSO result: ' .. tostring(modex) .. '  ' .. text)
        -- a pass already graded and still held: put the result in
        for _, g in base.ipairs(carrier.lsoGrades or {}) do
            if LSO.sameJet(g.modex, modex) and not g.game and (nowT - (g.t or 0)) < 20 then
                g.game = text
                if g.endState == 'TRAP' and wire then
                    g.wire, g.wireEst = wire, false
                    local old = g.pts
                    g.grade, g.sh, g.pts = LSO.grade(g.z or {}, g.endState, wire, g.timed, g.rules, g.cut)
                    if not g.due and carrier.lsoTally then carrier.lsoTally.pts = carrier.lsoTally.pts + (g.pts - old) end
                end
                if g.due then g.due = nil; lsoTally(g); lsoTrapSheet(g) end
                return
            end
        end
        carrier.lsoGame = carrier.lsoGame or {}                              -- pass not finished here yet
        table.insert(carrier.lsoGame, 1, { ids = modex, wire = wire, text = text, t = nowT })
        while #carrier.lsoGame > 12 do table.remove(carrier.lsoGame) end
    end

    -- fed once per poll from readPatternState (works CASE I/II visual + III)
    local function feedLsoGrader(list)
        carrier.lsoPass = carrier.lsoPass or {}
        local P = carrier.lsoPass
        local nowT = DCS.getRealTime() or 0
        local deckStr = (carrier.q and carrier.q.deck) or ''
        local seen = {}
        -- held grades whose wait for the game's result is over
        for _, g in base.ipairs(carrier.lsoGrades or {}) do
            if g.due and nowT >= g.due then g.due = nil; lsoTally(g); lsoTrapSheet(g) end
        end
        for _, r in base.ipairs(list) do
            seen[r.modex] = true
            local ra, rs = (r.ahead or 0) - LSO.CL_A, (r.stbd or 0) - LSO.CL_S
            local dtg = LSO.AIM - (ra * LSO.C9 - rs * LSO.S9)   -- metres to go along the centreline to the aim point
            local lu  = ra * LSO.S9 + rs * LSO.C9               -- metres right (+) / left (-) of it
            -- HOOK height over the deck (feed altitude is whole feet, rounded down)
            local hM  = ((r.alt or 0) + 0.5) / 3.28084 - LSO.DECK_M - LSO.HOOK_H
            local p = P[r.modex]
            if dtg > -130 and dtg < 2800 and math.abs(lu) < 400 and hM < 200 then
                if not p then
                    p = { z = {} }
                    P[r.modex] = p
                end
                if p.goneT then p.goneT = nil; p.touched = true end      -- lost on deck, flying again: touch and go
                local s1 = p.s1
                if not s1 or s1.dtg ~= dtg or s1.h ~= hM then           -- a new sample, not a repeat of the last
                    p.t1 = nowT
                    if dtg < (p.minDtg or 9e9) then p.minDtg = dtg end
                    if hM < (p.minH or 9e9) then p.minH = hM end
                    -- GROOVE START: established on final (tracking within 15 deg
                    -- of the centreline and within 3 deg of it) or crossing it,
                    -- inside 3/4 nm
                    if not p.t0 and s1 and dtg <= 1389 and (s1.dtg - dtg) > 3 then
                        local trk = math.deg(math.atan2(lu - s1.lu, s1.dtg - dtg))
                        if lu * s1.lu < 0 then
                            -- crossed it between the two samples: the moment it did
                            p.t0 = s1.t + (nowT - s1.t) * math.abs(s1.lu) / (math.abs(s1.lu) + math.abs(lu))
                        elseif math.abs(trk) < 15 and math.abs(math.deg(math.atan2(lu, dtg))) < 3 then
                            -- flew this whole step lined up, so it was established
                            -- by the start of it (not before 3/4 nm)
                            p.t0 = (s1.dtg <= 1389) and s1.t or nowT
                        end
                    end
                    -- deviations count from the start of the groove: the turn
                    -- onto final is not an error at the X
                    local name, gsE, luE = LSO.measure(dtg, lu, hM)
                    if name and p.t0 and hM > 0 then
                        local a = p.z[name] or { gs = 0, gn = 0, lu = 0, ln = 0 }
                        p.z[name] = a
                        if gsE then a.gs, a.gn = a.gs + gsE, a.gn + 1 end
                        a.lu, a.ln = a.lu + luE, a.ln + 1
                    end
                    -- height over the ramp, between the samples either side of it
                    if s1 and s1.dtg > LSO.RAMP and dtg <= LSO.RAMP and not p.rampH then
                        p.rampH = s1.h + (hM - s1.h) * (s1.dtg - LSO.RAMP) / (s1.dtg - dtg)
                    end
                    if hM < 0 and dtg < 80 then                              -- hook on the deck
                        p.touched = true
                        p.tT = p.tT or (s1 and (s1.t + nowT) / 2 or nowT)   -- touched down between the two samples
                    end
                    local s = { dtg = dtg, lu = lu, h = hM, t = nowT }
                    p.s1 = s
                    if hM > 0.3 then p.a2 = p.a1; p.a1 = s end
                end
            elseif p then
                -- still flying but out of the window: bolter if it touched the
                -- deck, otherwise a wave-off
                -- (lost for a moment while rolling on deck, or seen within
                -- 1.5 m of it, counts as touching)
                if p.goneT or (p.minH or 9) < 0.3 then p.touched = true end
                finishLsoPass(r.modex, p, p.touched and 'B' or 'WO')
            end
        end
        -- jets that vanished from the pattern feed mid-pass
        for modex, p in base.pairs(P) do
            if not seen[modex] then
                p.goneT = p.goneT or nowT
                if deckStr:find(modex, 1, true) then
                    finishLsoPass(modex, p, 'TRAP')                      -- stopped on deck
                elseif nowT - p.goneT >= 3 then
                    -- gone three seconds: rolling out on deck (trap) if it was
                    -- last seen down at the wires, else it left (wave-off)
                    if (p.minDtg or 999) < 80 and (p.minH or 999) < 6 then finishLsoPass(modex, p, 'TRAP')
                    else finishLsoPass(modex, p, p.touched and 'B' or 'WO') end
                end
            end
        end
    end

    local function renderLsoGrades()
        local t = lsoTally()
        local rules = LSO.rules()
        local other = (rules == 'HS') and 'squadron' or 'Hornet School'
        if t.n > 0 then
            setText('lblEventsHdr', string.format('LSO  %dx  %.1f  BR %d%%  ·  %s rules  (click: %s)',
                t.n, t.pts / t.n, math.floor(100 * t.traps / math.max(1, t.tries) + 0.5), LSO.NAME[rules], other))
        else
            setText('lblEventsHdr', string.format('LSO GRADES  ·  %s rules  (click: %s)', LSO.NAME[rules], other))
        end
        local G = carrier.lsoGrades or {}
        for i = 1, 3 do
            local g = G[i]
            if g then
                local w = g.wire and ((g.wireEst and '~' or '') .. g.wire .. '-wire') or (g.grade == 'B' and 'bolter' or '')
                local gt = g.secs or 0
                setText('lblEvent' .. i, string.format('%-7s  %-4s %s  %s   %s   %s%s',
                    g.modex:sub(1, 7), g.grade, tostring(g.pts or 0),
                    g.sh ~= '' and g.sh or 'clean', w, gt > 0 and (gt .. 's') or '',
                    g.game and ('   game: ' .. g.game:sub(1, 26)) or ''))
            elseif i == 1 then
                setText('lblEvent1', '(no graded passes yet)')
            else
                setText('lblEvent' .. i, '')
            end
        end
    end

    local LSO_CEIL_FT = 1500
    -- ─── TOWER pattern scope (beta70) ─────────────────────────────────────
    -- Everyone who has left the stack: the commence from point 3, the initial,
    -- the break, the pattern, the groove, and whoever bolters or is waved off
    -- and comes round again.  Bow to the RIGHT, port UP (the view from the
    -- tower), 46 px per nm, ship at (312,320): 6.5 nm astern .. 4.6 nm ahead,
    -- 6 nm to port .. 1.8 nm to starboard.  Positions are the pattern feed's
    -- (metres ahead / to starboard of the ship, ship-heading frame).
    --   bright = inbound: cleared down (Charlie), commencing, or under the
    --            stack (1,600 ft; 2,000 ft in CASE III); tagged with where it
    --            is in the pattern, or BOLTER / WAVE-OFF for 90 s after one
    --   dim    = still holding overhead
    -- A bright jet outside the picture is pinned to its edge with its range.
    carrier.TP = { X = 312, Y = 320, S = 46, L = 18, R = 522, T = 48, B = 398 }
    carrier.towerNote = function(modex, text)
        carrier.twrNote = carrier.twrNote or {}
        carrier.twrNote[modex] = { text = text, t = DCS.getRealTime() or 0 }
    end
    carrier.readTowerScope = function()
        local TP = carrier.TP
        local nowT = DCS.getRealTime() or 0
        local instr = (carrier.recoveryCase == 'III')
        local st = carrier.stkState or {}
        local notes = carrier.twrNote or {}
        local NAMED = { INITIAL = true, BREAK = true, DOWNWIND = true, ABEAM = true, ['180'] = true, ['90'] = true, GROOVE = true }
        local act, hold = {}, {}
        for _, r in base.ipairs(carrier.patAll or {}) do
            local e = { modex = r.modex, alt = r.alt, a = r.ahead / 1852.0, s = r.stbd / 1852.0 }
            e.nm = math.sqrt(e.a * e.a + e.s * e.s)
            local note = notes[r.modex]
            if note and nowT - note.t > 90 then notes[r.modex] = nil; note = nil end
            local state = st[r.modex]
            local low = r.alt <= (instr and 2000 or 1600)
            if note then e.tag = note.text
            elseif low and NAMED[r.point] then e.tag = r.point
            elseif state == 'CHARLIE' or state == 'COMMENCING' then e.tag = low and '' or 'COMMENCE'
            else e.tag = '' end
            if low or note or state == 'CHARLIE' or state == 'COMMENCING' then act[#act + 1] = e
            else hold[#hold + 1] = e end
        end
        table.sort(act,  function(a, b) return a.nm < b.nm end)
        table.sort(hold, function(a, b) return a.nm < b.nm end)
        setText('lblTwrPatHdr', instr and 'APPROACH  ·  final bearing  ·  bolter pattern'
                                       or  'PATTERN  ·  commence -> break -> groove')
        setText('lblTwrSvHdr', string.format('%d inbound  ·  %d holding', #act, #hold))
        local placed = {}
        -- a datablock goes beside its blip; if another is there it steps down,
        -- then up, a line at a time, staying inside the scope
        local function freeY(lx, ly0, w)
            local ly = ly0
            for k = 0, 16 do
                local step = math.floor((k + 1) / 2) * 12
                ly = ly0 + ((k % 2 == 1) and step or -step)
                if k == 0 then ly = ly0 end
                local hit = (ly < TP.T - 2) or (ly > TP.B - 10)
                if not hit then
                    for _, q in base.ipairs(placed) do
                        if lx < q.x + q.w and q.x < lx + w and math.abs(q.y - ly) < 12 then hit = true break end
                    end
                end
                if not hit then break end
            end
            placed[#placed + 1] = { x = lx, y = ly, w = w }
            return ly
        end
        carrier.tpPrev = carrier.tpPrev or {}
        local seen = {}
        for i = 1, 12 do
            local e = act[i]
            if e then
                local px = math.floor(TP.X + e.a * TP.S + 0.5)
                local py = math.floor(TP.Y + e.s * TP.S + 0.5)
                local off = false
                if px < TP.L then px, off = TP.L, true elseif px > TP.R then px, off = TP.R, true end
                if py < TP.T then py, off = TP.T, true elseif py > TP.B then py, off = TP.B, true end
                setBounds('tpDot' .. i, px - 2, py - 2, 5, 5)
                -- leader: which way it is moving on the picture
                seen[e.modex] = true
                local pv = carrier.tpPrev[e.modex]
                local vx, vy = pv and (px - pv.x) or 0, pv and (py - pv.y) or 0
                local vl = math.sqrt(vx * vx + vy * vy)
                if vl > 0.5 and vl < 40 and not off then pv.ux, pv.uy = vx / vl, vy / vl end
                local ux, uy = pv and pv.ux, pv and pv.uy
                if ux and not off then
                    setBounds('tpv' .. i .. 'a', px + math.floor(ux * 7 + 0.5) - 1, py + math.floor(uy * 7 + 0.5) - 1, 3, 3)
                    setBounds('tpv' .. i .. 'b', px + math.floor(ux * 12 + 0.5) - 1, py + math.floor(uy * 12 + 0.5) - 1, 3, 3)
                else
                    setBounds('tpv' .. i .. 'a', -300, -300, 3, 3)
                    setBounds('tpv' .. i .. 'b', -300, -300, 3, 3)
                end
                carrier.tpPrev[e.modex] = { x = px, y = py, ux = ux, uy = uy }
                local altTxt = (e.alt < 2000) and tostring(math.floor(e.alt / 50 + 0.5) * 50)
                                               or string.format('%.1fk', e.alt / 1000)
                local text = e.modex:sub(1, 6) .. ' ' .. altTxt
                if e.tag ~= '' then text = text .. ' ' .. e.tag end
                if off then text = text .. string.format(' %dnm', math.floor(e.nm + 0.5)) end
                local w = #text * 7 + 4
                local lx = px + 7
                if lx + w > TP.R + 4 then lx = px - 7 - w end       -- near the right edge: datablock on the left
                local ly = freeY(lx, py - 6, w)
                setText('tpLbl' .. i, text)
                setBounds('tpLbl' .. i, lx, ly, 150, 13)
            else
                setBounds('tpDot' .. i, -300, -300, 5, 5)
                setText('tpLbl' .. i, '')
                setBounds('tpLbl' .. i, -300, -300, 118, 13)
                setBounds('tpv' .. i .. 'a', -300, -300, 3, 3)
                setBounds('tpv' .. i .. 'b', -300, -300, 3, 3)
            end
        end
        for m in base.pairs(carrier.tpPrev) do if not seen[m] then carrier.tpPrev[m] = nil end end
        -- holding jets: dim, and only where they are inside the picture
        local k = 0
        for _, e in base.ipairs(hold) do
            local px = math.floor(TP.X + e.a * TP.S + 0.5)
            local py = math.floor(TP.Y + e.s * TP.S + 0.5)
            if k < 8 and px >= TP.L and px <= TP.R and py >= TP.T and py <= TP.B then
                k = k + 1
                local text = string.format('%s %dk', e.modex:sub(1, 4), math.floor(e.alt / 1000 + 0.5))
                local w = #text * 6 + 4
                local lx = px + 6
                if lx + w > TP.R + 4 then lx = px - 6 - w end
                setBounds('tpHold' .. k, px - 2, py - 2, 4, 4)
                setText('tpHoldL' .. k, text)
                setBounds('tpHoldL' .. k, lx, freeY(lx, py - 6, w), 60, 12)
            end
        end
        for i = k + 1, 8 do
            setBounds('tpHold' .. i, -300, -300, 4, 4)
            setText('tpHoldL' .. i, '')
            setBounds('tpHoldL' .. i, -300, -300, 60, 12)
        end
    end

    local function readPatternState()
        local content = (carrier.q and carrier.q.pattern) or ''
        if content == '' and not carrier.olympusActive then content = slurp(PATTERN_FILE_V13) end
        local list, all = {}, {}
        carrier.patAll = all
        for line in content:gmatch('[^\r\n]+') do
            -- modex|alt|ias|point|acAhead|acStbd
            local modex, alt, ias, point, ahead, stbd =
                line:match('([^|]+)|(%-?%d+)|(%-?%d+)|([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)')
            -- The LSO's picture is the landing pattern only: nothing above
            -- LSO_CEIL_FT (the overhead stack starts at 2000 ft and belongs to
            -- TOWER / MARSHALL).  Break 800, downwind 600, spin and CASE III
            -- final 1200 all sit under it.
            -- (the TOWER scope takes every jet in the feed, holding ones included)
            if modex then
                all[#all + 1] = { modex = modex, alt = tonumber(alt) or 0, point = point,
                    ahead = tonumber(ahead) or 0, stbd = tonumber(stbd) or 0 }
            end
            if modex and (tonumber(alt) or 0) > LSO_CEIL_FT then modex = nil end
            if modex then
                table.insert(list, { modex = modex, alt = tonumber(alt) or 0,
                    ias = tonumber(ias) or 0, point = point,
                    ahead = tonumber(ahead) or 0, stbd = tonumber(stbd) or 0 })
            end
        end
        -- Busy CQ: more jets inside 12 nm than display slots (8) — sort
        -- nearest-the-boat first so the 8 that matter to the LSO get the dots.
        table.sort(list, function(a, b)
            return (a.ahead * a.ahead + a.stbd * a.stbd) < (b.ahead * b.ahead + b.stbd * b.stbd)
        end)
        -- AUTO-PADDLES: feed every pattern jet through the pass grader
        base.pcall(feedLsoGrader, list)
        if carrier.recoveryCase == 'III' then
            -- CASE III: final-approach OVERHEAD — boat at the right (trap),
            -- centreline running astern (left).  Plot each jet by distance-to-go
            -- along the centreline (x) + lineup (acStbd) as lateral offset (y);
            -- altitude rides in the datablock.  Matches gen_case3.py l3*.
            local fb = carrier.shipFB and mag(carrier.shipFB) or nil   -- magnetic
            -- glideslope view draws its own approach line — no bearing leaders
            for i = 1, 8 do
                setBounds('lvec' .. i .. 'a', -300, -300, 3, 3)
                setBounds('lvec' .. i .. 'b', -300, -300, 3, 3)
            end
            local function lnm(nm) local n=nm; if n>10 then n=10 elseif n<-0.3 then n=-0.3 end; return math.floor(498 - n*45.4) end
            local placed3 = {}
            local function pfree(lx, ly)
                for _ = 1, 6 do
                    local hit = false
                    for _, p in base.ipairs(placed3) do
                        if math.abs(p.x-lx) < 80 and math.abs(p.y-ly) < 12 then hit = true break end
                    end
                    if not hit then break end
                    ly = ly + 12
                end
                return ly
            end
            -- distance to go for everyone, then Approach Alpha / Bravo for any jet
            -- on final the marshal did not see push (nearest first), and keep the
            -- rest of the pattern's letters alive (a bolter keeps its controller)
            local fin, all = {}, {}
            for _, r in base.ipairs(list) do
                all[#all + 1] = { r.modex }
                local ra, rs = (r.ahead or 0) - LSO.CL_A, (r.stbd or 0) - LSO.CL_S
                local d = (LSO.AIM - (ra * LSO.C9 - rs * LSO.S9)) / 1852.0
                if d >= -0.3 and d <= 11 then fin[#fin + 1] = { mx = r.modex, d = d } end
            end
            table.sort(fin, function(a, b) return a.d < b.d end)
            local finMx = {}
            for _, f in base.ipairs(fin) do finMx[#finMx + 1] = { f.mx, f.d } end
            base.pcall(carrier.apchAssign, finMx)
            base.pcall(carrier.apchAssign, all, true)
            local onA, onB                                          -- nearest jet on each controller
            for _, f in base.ipairs(fin) do
                local k = carrier.apchOf(f.mx)
                if k == 'A' and not onA then onA = f.mx elseif k == 'B' and not onB then onB = f.mx end
            end
            setText('l3Hdr', string.format('CASE III  ·  FB %s (BRC-9)  ·  ALPHA %s  ·  BRAVO %s',
                fb and string.format('%03d', fb) or '---', onA or '--', onB or '--'))
            carrier.l3Mx = {}
            for i = 1, 8 do
                local r = list[i]
                -- measured along and across the LANDING centreline (angled 9 deg to
                -- port), the frame the grader uses: a jet on final sits on the line.
                -- (Off the ship's own track, a jet on final at 6 nm read 0.9 nm right.)
                local dtg, lat
                if r then
                    local ra, rs = (r.ahead or 0) - LSO.CL_A, (r.stbd or 0) - LSO.CL_S
                    dtg = (LSO.AIM - (ra * LSO.C9 - rs * LSO.S9)) / 1852.0
                    lat = (ra * LSO.S9 + rs * LSO.C9) / 1852.0
                end
                if r and dtg and dtg >= -0.3 and dtg <= 11 then
                    if lat < -1.2 then lat = -1.2 elseif lat > 1.2 then lat = 1.2 end
                    local x = lnm(dtg)
                    local y = math.floor(150 + lat * 38)
                    setBounds('acftDot' .. i, x - 2, y - 2, 5, 5)
                    local lx = x + 6
                    local ly = pfree(lx, y - 6)
                    table.insert(placed3, { x = lx, y = ly })
                    carrier.l3Mx[i] = r.modex
                    setText('acftPat' .. i, string.format('%s %d %s', r.modex:sub(1, 6), r.alt or 0,   -- exact feet
                        carrier.apchOf(r.modex) or ''))
                    setBounds('acftPat' .. i, lx, ly, 84, 13)
                else
                    setBounds('acftDot' .. i, -300, -300, 5, 5)
                    setText('acftPat' .. i, '')
                    setBounds('acftPat' .. i, -300, -300, 64, 13)
                end
            end
        else
            -- CASE I & II: LIVE plot.  Each jet is placed at its REAL deck-frame
            -- position (acAhead/acStbd, metres) on the racetrack scope: boat at
            -- (270,163), bow to the RIGHT (+ahead → +x), starboard DOWN (+stbd →
            -- +y) so the PORT downwind rides the top leg.  We only set the TARGET
            -- here (~1 Hz); updateAcftLerp() eases the dot toward it every frame,
            -- so a pass flies smoothly and the groove shows the jet actually
            -- flying up the final instead of snapping onto the boat.
            -- ISOTROPIC mapping sized from the squadron's own tacview data
            -- (beta54): the old 2:1 x/y squash is why real tracks looked
            -- warped against the drawing.  Same constants as gen_lso_pattern.
            local BX, BY, SX, SY = 290, 193, 0.06, 0.06
            carrier.acftLerp = carrier.acftLerp or {}
            carrier.acftSlot = carrier.acftSlot or {}
            local L, SLOT = carrier.acftLerp, carrier.acftSlot
            for s = 1, 8 do if L[s] then L[s].active = false end end
            local liveMx = {}
            for _, r in base.ipairs(list) do liveMx[r.modex] = true end
            for mx, s in base.pairs(SLOT) do if not liveMx[mx] then SLOT[mx] = nil end end
            local taken = {}
            for _, s in base.pairs(SLOT) do taken[s] = true end
            local usedThisPoll = {}
            for _, r in base.ipairs(list) do
                local s = SLOT[r.modex]
                local fresh = false
                if s and usedThisPoll[s] then s = nil end   -- duplicate modex this poll
                if not s then
                    fresh = true                            -- new (or dup) → SNAP, don't swim
                    for k = 1, 8 do
                        if not taken[k] and not usedThisPoll[k] then s = k; break end
                    end
                    -- persist the mapping only for a genuinely new (non-dup) modex;
                    -- a duplicate gets a transient slot so BOTH jets still show.
                    if s and SLOT[r.modex] == nil then taken[s] = true; SLOT[r.modex] = s end
                end
                if s then
                    usedThisPoll[s] = true
                    local tx = BX + (r.ahead or 0) * SX
                    local ty = BY + (r.stbd or 0) * SY
                    if tx < 22 then tx = 22 elseif tx > 518 then tx = 518 end
                    if ty < 52 then ty = 52 elseif ty > 274 then ty = 274 end
                    if fresh or not L[s] then
                        L[s] = { x = tx, y = ty, tx = tx, ty = ty }   -- appear AT position
                    else
                        -- track direction (bearing leader) from target movement
                        local mvx, mvy = tx - L[s].tx, ty - L[s].ty
                        local mlen = math.sqrt(mvx * mvx + mvy * mvy)
                        if mlen > 0.8 then L[s].vx, L[s].vy = mvx / mlen, mvy / mlen end
                        L[s].tx = tx; L[s].ty = ty                    -- ease continuing jet
                    end
                    L[s].active = true
                    L[s].modex  = r.modex
                    L[s].altk   = math.floor((r.alt or 0) / 1000 + 0.5)
                    L[s].alt    = r.alt or 0
                    L[s].parked = false
                end
            end
        end

        -- GROOVE TIMER: the grader's clock (beta71), see carrier.grooveShow
        updateGrooveTimer()

        -- NEXT / UPCOMING — the recovery SEQUENCE the LSO works, nearest-to-land
        -- first.  Bridges the deadspot too (TOWER marshal reaches in to 15 nm,
        -- the LSO final scope out to 10 nm).  Built for BOTH cases:
        --   CASE III — pattern jets (on final, range = distance-to-go) merged
        --              with commenced CCZ jets (below ~5500 ft), sorted by range.
        --   CASE I   — pattern jets ordered by pattern point (GROOVE -> INITIAL).
        local caseIII = (carrier.recoveryCase == 'III')
        local caseII  = (carrier.recoveryCase == 'II')
        local seq, seen = {}, {}
        local PT_ORDER = { TRAP=0, GROOVE=1, ['90']=2, ['180']=3, ABEAM=4,
                           DOWNWIND=5, BREAK=6, INITIAL=7 }
        for _, r in base.ipairs(list) do
            local dtg = (-r.ahead) / 1852                       -- nm to go (astern +)
            local rng = (dtg >= 0) and dtg or (math.abs(r.ahead) / 1852)
            -- CASE III straight-in orders purely by range; CASE I & II visual
            -- pattern orders by pattern point (GROOVE first).
            seq[#seq + 1] = {
                modex = r.modex, alt = r.alt, gs = r.ias,
                rng = rng, key = caseIII and rng or (PT_ORDER[r.point] or 8),
                pos = caseIII and string.format('%4.1f nm', rng) or (r.point or '--'),
            }
            seen[r.modex] = true
        end
        -- Deadspot bridge: penetrating jets (below the marshal, not yet in the
        -- pattern) merged from the CCZ.  CASE III interleaves them by range;
        -- CASE II keys them 100+nm so they list AFTER the visual-pattern jets
        -- (a jet already in the overhead break recovers before one still
        -- penetrating at the same range).
        if caseIII or caseII then
            local cczC = (carrier.q and carrier.q.ccz) or ''
            for line in cczC:gmatch('[^\r\n]+') do
                local mx, _b, nm, alt, ias, role =
                    line:match('([^|]+)|(%-?[%d%.]+)|(%-?[%d%.]+)|(%-?%d+)|(%-?%d+)|(%a+)')
                if mx and role ~= 'TKR' and not seen[mx] then
                    local nmv, altv = tonumber(nm) or 0, tonumber(alt) or 0
                    if altv < 5500 and nmv < 25 then
                        seq[#seq + 1] = { modex = mx, alt = altv, gs = tonumber(ias) or 0,
                            rng = nmv, key = caseIII and nmv or (100 + nmv),
                            pos = string.format('%4.1f nm', nmv) }
                        seen[mx] = true
                    end
                end
            end
        end
        table.sort(seq, function(a, b) return a.key < b.key end)
        setText('lblLsoApproachHdr', caseIII
            and 'NEXT / UPCOMING  ·  recovery sequence (nearest first)'
            or  (caseII and 'NEXT / UPCOMING  ·  pattern + inbound'
                        or  'NEXT / UPCOMING  ·  in the pattern'))
        setText('lsoColP', caseIII and 'RANGE  ·  APPROACH' or 'POINT')
        carrier.lsoSeqMx = {}
        for i = 1, 4 do
            local r = seq[i]
            if r then
                carrier.lsoSeqMx[i] = caseIII and r.modex or nil
                local ap = caseIII and carrier.apchWord(carrier.apchOf(r.modex))
                setText('lsoR' .. i .. 'M', ((i == 1) and '> ' or '') .. r.modex:sub(1, 7))
                setText('lsoR' .. i .. 'P', tostring(r.pos) .. (ap and ('  ' .. ap) or ''))
                setText('lsoR' .. i .. 'A', string.format('%d ft', r.alt))
                setText('lsoR' .. i .. 'G', string.format('%d kt', r.gs))
            else
                for _, k in base.ipairs({ 'M', 'P', 'A', 'G' }) do setText('lsoR' .. i .. k, '') end
            end
        end
    end

    -- ─── DECKBOSS top-down deck view ─────────────────────────────────────
    -- Deck picture <-> ship metres (along = + toward the bow, across = + to
    -- starboard, from the ship model's origin at mid-length).  Measured
    -- 2026-12-14 from a Tacview recording of the test mission: a jet parked in
    -- the patio sat at along -140 / across +24, a jet stopped on the landing
    -- centreline at -11 / -15.  The picture is 520x139 for a 333 m hull, bow at
    -- its x=5: 1.496 px per metre along; the hull centreline is at its y=61 and
    -- 1.6 px per metre across puts both jets where the picture shows them.
    local DECK_IMG_X, DECK_IMG_Y = 10, 54          -- picture's corner in the dialog
    local DECK_BOW_X, DECK_HALF_LEN, DECK_PX_ALONG = 5, 166, 1.496
    local DECK_CL_Y, DECK_PX_ACROSS = 61, 1.6
    local function deckXY(along, across)
        if along > 170 then along = 170 elseif along < -170 then along = -170 end
        if across > 37 then across = 37 elseif across < -44 then across = -44 end
        return math.floor(DECK_IMG_X + DECK_BOW_X + (DECK_HALF_LEN - along) * DECK_PX_ALONG + 0.5),
               math.floor(DECK_IMG_Y + DECK_CL_Y - across * DECK_PX_ACROSS + 0.5)
    end
    -- Named area for a deck position (same names as the picture).
    local function deckZone(along, across)
        if across > 12 and along < 90 then
            if along > 42 then return 'POINT' end
            if along > 15 then return 'EL 1' end
            if along > -8 then return 'CORRAL' end
            if along > -31 then return 'EL 2' end
            if along > -62 then return 'ISLAND' end
            if along > -85 then return 'JUNK YARD' end
            if along > -108 then return 'EL 3' end
            return 'PATIO'
        end
        -- the angled deck: 9 deg to port of the keel, through -11 / -15
        local off = across - (-15.3 - 0.158 * (along + 10.8))
        if along < 60 and off > -13 and off < 13 then return 'LANDING AREA' end
        if along > 60 then return 'BOW' end
        if across > -10 and along > -62 then return 'STREET/6-PACK' end
        if along < -100 then return 'FANTAIL' end
        return 'PORT SIDE'
    end

    local function readDeckState()
        local content = (carrier.q and carrier.q.deck) or ''
        if content == '' and not carrier.olympusActive then content = slurp(DECK_FILE_V13) end
        local rows = {}
        for line in content:gmatch('[^\r\n]+') do
            local modex, along, across = line:match('([^|]+)|(%-?%d+)|(%-?%d+)')
            if modex then
                table.insert(rows, {
                    modex = modex, along = tonumber(along) or 0,
                    across = tonumber(across) or 0
                })
            end
        end

        -- ON DECK summary list
        for i = 1, 10 do
            local r = rows[i]
            if r then
                local zone = deckZone(r.along, r.across)
                setText('dbR' .. i .. 'M', r.modex:sub(1, 8))
                setText('dbR' .. i .. 'A', string.format('%+d m', r.along))
                setText('dbR' .. i .. 'X', string.format('%+d m', r.across))
                setText('dbR' .. i .. 'Z', zone)
            else
                for _, col in base.ipairs({ 'M', 'A', 'X', 'Z' }) do setText('dbR' .. i .. col, '') end
            end
        end
        setText('lblDbOnDeckHdrMeta', (#rows > 0) and (#rows .. ' aircraft') or 'deck clear')

        -- Deck spots: blip + number over the deck picture (bow LEFT, starboard
        -- TOP; mapping is deckXY() above).  beta69: a number always sits right
        -- against its own blip.  It tries eight places round the blip and takes
        -- the first that covers no other blip and no other number (else the one
        -- that covers least).  The old rule slid a number down 12 px at a time,
        -- up to 72 px, which left it beside the waist cats with no jet near it.
        local pts = {}
        for i = 1, 16 do
            local r = rows[i]
            if r then
                local dxp, dyp = deckXY(r.along, r.across)
                pts[i] = { x = dxp, y = dyp, text = r.modex:sub(1, 8) }
            end
        end
        local boxes = {}                                   -- numbers already placed
        local function overlap(x, y, w, h, bx, by, bw, bh)
            return x < bx + bw and bx < x + w and y < by + bh and by < y + h
        end
        local function cost(x, y, w, h, own)
            local n = 0
            for j, q in base.pairs(pts) do
                if j ~= own and overlap(x, y, w, h, q.x - 4, q.y - 4, 8, 8) then n = n + 2 end
            end
            for _, bx in base.ipairs(boxes) do
                if overlap(x, y, w, h, bx[1], bx[2], bx[3], bx[4]) then n = n + 3 end
            end
            if x < DECK_IMG_X or x + w > DECK_IMG_X + 520 or y < DECK_IMG_Y or y + h > DECK_IMG_Y + 139 then n = n + 1 end
            return n
        end
        for i = 1, 16 do
            local q = pts[i]
            if q then
                local w, h = #q.text * 8 + 4, 13
                local cand = {
                    { q.x + 6,           q.y - 6  },   -- right
                    { q.x - 6 - w,       q.y - 6  },   -- left
                    { q.x - math.floor(w / 2), q.y - 18 },  -- above
                    { q.x - math.floor(w / 2), q.y + 6  },  -- below
                    { q.x + 5,           q.y - 17 },   -- upper right
                    { q.x + 5,           q.y + 5  },   -- lower right
                    { q.x - 5 - w,       q.y - 17 },   -- upper left
                    { q.x - 5 - w,       q.y + 5  },   -- lower left
                }
                local best, bestCost = cand[1], 1e9
                for _, c in base.ipairs(cand) do
                    local n = cost(c[1], c[2], w, h, i)
                    if n < bestCost then best, bestCost = c, n end
                    if n == 0 then break end
                end
                boxes[#boxes + 1] = { best[1], best[2], w, h }
                setBounds('dbDot' .. i, q.x - 3, q.y - 3, 6, 6)
                setText('spotDb' .. i, q.text)
                setBounds('spotDb' .. i, best[1], best[2], w, h)
            else
                setBounds('dbDot' .. i, -300, -300, 6, 6)
                setText('spotDb' .. i, '')
                setBounds('spotDb' .. i, -300, -300, 56, 13)
            end
        end
    end

    -- ─── LSO lights: each button stays lit as long as its light shows ─────
    --   WAVE OFF 5 s, ROGER BALL steady 3 s, ADD POWER a 1 s flash.
    local LIGHT_SECS = { btnWaveOff = 5, btnRogerBall = 3, btnAddPower = 1 }
    local lightActiveUntil = { btnWaveOff = 0, btnRogerBall = 0, btnAddPower = 0 }
    local function setLightLit(btnName, lit)
        local w = carrier.window and carrier.window[btnName]
        if not w then return end
        local off, on = FLAT.wave, FLAT.waveLit
        if btnName ~= 'btnWaveOff' then off, on = FLAT.cut, FLAT.cutLit end
        base.pcall(function() w:setSkin(lit and on or off) end)
    end
    local function pulseLight(btnName)
        lightActiveUntil[btnName] = (DCS.getRealTime() or 0) + (LIGHT_SECS[btnName] or 3)
        setLightLit(btnName, true)
    end
    local function updateLights()
        local now = DCS.getRealTime() or 0
        for name, t in base.pairs(lightActiveUntil) do
            if t > 0 and now > t then
                lightActiveUntil[name] = 0
                setLightLit(name, false)
            end
        end
    end

    -- (conga toggle state lives on carrier.congaOn; overlay drawn by applyConga)

    -- ------------------------------------------------ bridge-present probe ---
    local function setStatus(text)
        -- keep a message on screen for a few seconds (the Olympus watchdog
        -- used to blank the line every second, wiping button feedback)
        if text and text ~= '' then
            base.pcall(function() carrier.statusHold = (DCS.getRealTime() or 0) + 6 end)
        end
        if carrier.window and carrier.window.lblStatus then
            base.pcall(function() carrier.window.lblStatus:setText(text) end)
        end
    end

    local function probeBridge()
        -- Bridge sets user flag 'carriergui_bridge_loaded' to 1 on its first
        -- run. Query it from the hook via net.dostring_in. If '1' -> patched.
        local code = 'return tostring(trigger.misc.getUserFlag("carriergui_bridge_loaded"))'
        local ok, result = base.pcall(function()
            return net.dostring_in('server', code)
        end)
        local function setNvgStateText(t)
            if carrier.nvgPatch == false then t = NVG_MISSING_TEXT end
            if carrier.window and carrier.window.lblNvgState then
                base.pcall(function() carrier.window.lblNvgState:setText(t) end)
            end
        end
        if ok and tostring(result) == '1' then
            carrier.bridgeStatus = 'ok'
            setStatus('Bridge: online')
            setNvgStateText('Bridge: online')
            logInfo('bridge probe: present')
        else
            carrier.bridgeStatus = 'missing'
            -- v1.3-beta29: radar/roster data comes from the mission query and
            -- works unpatched.  Only the BUTTONS (beacons/wind/lights/
            -- broadcasts) need the embedded bridge.
            setStatus('No CarrierGUI bridge in this mission — control buttons use the\n' ..
                     "server's own F10 menu where it has a matching command.")
            setNvgStateText('No bridge - buttons use the server F10 menu')
            logInfo('bridge probe: missing (result=' .. tostring(result) .. ')')
        end
    end


    -- =====================================================================
    -- F10 MENU DRIVER — carrier buttons on servers we do not administer.
    -- The control buttons normally set user flags for our mission bridge.  On
    -- someone else's server there is no bridge, but the server's own carrier
    -- script usually offers the same actions on its F10 "Other" radio menu.
    -- That menu lives client-side in Scripts/UI/RadioCommandDialogPanel, in a Lua
    -- state this hook cannot reach (probed in beta61-63: not in the hook state,
    -- not through net.dostring_in).  F10Bridge\Enable-F10Bridge.ps1 appends a
    -- small bridge to that script; we talk to it through files in Saved Games:
    --   carriergui_f10menu.txt  bridge -> us   heartbeat line + one leaf path per line
    --   carriergui_f10cmd.txt   us -> bridge   "<id>\n<leaf path>"
    --   carriergui_f10ack.txt   bridge -> us   "<id>\n<ok|notfound|refused|error ...>"
    -- A button "presses" the leaf whose path matches it by WORDS, never by
    -- position, and only on exactly ONE match, so an ambiguous menu does
    -- nothing but report.
    -- =====================================================================
    local f10 = { leaves = {}, sig = '', alive = false, seen = false, pending = nil, seq = 0, boot = nil, stats = '' }
    local F10_MENU, F10_CMD, F10_ACK = 'carriergui_f10menu.txt', 'carriergui_f10cmd.txt', 'carriergui_f10ack.txt'
    local F10_BOOT = 'carriergui_f10boot.txt'
    local F10_LOADED = os.time()          -- anything the bridge wrote before this is from an earlier DCS run

    -- The bridge's own report of what it found in the game's Lua state.  Copied
    -- into dcs.log whenever it changes, so one log tells the whole story.
    -- Returns 'none' (never started this run) or 'started'.
    local function f10Boot()
        local text
        base.pcall(function()
            local f = io.open(lfs.writedir() .. F10_BOOT, 'r')
            if not f then return end
            text = f:read('*a')
            f:close()
        end)
        local stamp = text and tonumber(text:match('^CARRIERGUI_F10_BOOT %S+ (%d+)'))
        if not stamp or stamp < F10_LOADED - 600 then return 'none' end
        if text ~= f10.boot then
            f10.boot = text
            for line in text:gmatch('[^\r\n]+') do logInfo('F10 bridge report: ' .. line) end
        end
        return 'started'
    end

    -- lower-case, punctuation to spaces, padded: " turn into wind 30 minutes "
    local function f10Norm(s)
        s = tostring(s or ''):lower():gsub('[^%w]+', ' ')
        return ' ' .. s .. ' '
    end

    -- The bridge rewrites the menu file about once a second.  A stamp older
    -- than 6 s means it is not running: not installed, or no mission loaded.
    local function f10Scan()
        local f = io.open(lfs.writedir() .. F10_MENU, 'r')
        if not f then return nil end
        local head = f:read('*l') or ''
        local stamp = tonumber(head:match('^CARRIERGUI_F10 (%d+)'))
        if not stamp or math.abs(os.time() - stamp) > 6 then f:close() return nil end
        f10.stats = head:match('^CARRIERGUI_F10 %d+ %d+ (.+)$') or ''
        local leaves = {}
        for line in f:lines() do
            line = line:gsub('[\r\n]+$', '')
            if line ~= '' then leaves[#leaves + 1] = { path = line, norm = f10Norm(line) } end
        end
        f:close()
        table.sort(leaves, function(a, b) return a.path < b.path end)
        return leaves
    end

    local function f10Say(text)
        logInfo(text)
        setStatus(text)
    end

    -- called at 1 Hz: bridge heartbeat, menu changes, result of the last press
    local function f10Tick(now)
        local leaves = f10Scan()
        local alive = (leaves ~= nil)
        local boot = f10Boot()
        if alive ~= f10.alive or not f10.seen or boot ~= f10.bootState then
            f10.seen, f10.alive, f10.bootState = true, alive, boot
            if alive then logInfo('F10 bridge: alive (' .. f10.stats .. ')')
            elseif boot == 'started' then logInfo('F10 bridge: installed and started, but not running right now')
            else logInfo('F10 bridge: not started in this DCS run (Enable-F10Bridge not installed?)') end
        end
        if leaves then
            local names = {}
            for i, l in base.ipairs(leaves) do names[i] = l.path end
            local sig = table.concat(names, '\n')
            f10.leaves = leaves
            if sig ~= f10.sig then
                f10.sig = sig
                logInfo('F10 menu: ' .. #leaves .. ' commands')
                for i = 1, math.min(#leaves, 80) do logInfo('  F10: ' .. leaves[i].path) end
            end
        end
        local p = f10.pending
        if p then
            local id, res
            base.pcall(function()
                local f = io.open(lfs.writedir() .. F10_ACK, 'r')
                if not f then return end
                id, res = f:read('*l'), f:read('*l')
                f:close()
            end)
            if id == p.id then
                f10.pending = nil
                if res == 'ok' then f10Say('F10 > ' .. p.path .. '  (pressed)')
                else f10Say(p.label .. ': F10 press failed - ' .. tostring(res)) end
            elseif os.time() - p.t > 4 then
                f10.pending = nil
                f10Say(p.label .. ': no answer from the F10 bridge')
            end
        end
    end

    -- flag -> what the leaf's path must say.  Each inner list is alternatives
    -- (whole words / phrases); every list must hit.  `no` words must not appear.
    local ON  = { 'on', 'enable', 'activate', 'start' }
    local OFF = { 'off', 'disable', 'deactivate', 'stop' }
    local WIND = { 'wind', 'recovery', 'cyclic' }
    local F10_MAP = {
        [1]   = { 'TACAN OFF',  { { 'tacan' }, OFF } },
        [2]   = { 'TACAN ON',   { { 'tacan' }, ON }, no = OFF },
        [3]   = { 'ICLS OFF',   { { 'icls' }, OFF } },
        [4]   = { 'ICLS ON',    { { 'icls' }, ON }, no = OFF },
        [5]   = { 'LINK4 OFF',  { { 'link4', 'link 4' }, OFF } },
        [6]   = { 'LINK4 ON',   { { 'link4', 'link 4' }, ON }, no = OFF },
        [7]   = { 'ACLS OFF',   { { 'acls' }, OFF } },
        [8]   = { 'ACLS ON',    { { 'acls' }, ON }, no = OFF },
        [10]  = { 'LIGHTS OFF',      { { 'lights', 'light', 'lighting' }, { 'off' } } },
        [11]  = { 'LIGHTS AUTO',     { { 'lights', 'light', 'lighting' }, { 'auto' } } },
        [12]  = { 'LIGHTS NAV',      { { 'lights', 'light', 'lighting' }, { 'nav', 'navigation' } } },
        [13]  = { 'LIGHTS LAUNCH',   { { 'lights', 'light', 'lighting' }, { 'launch' } } },
        [14]  = { 'LIGHTS RECOVERY', { { 'lights', 'light', 'lighting' }, { 'recovery', 'recover' } } },
        [100] = { 'WIND STOP', { WIND, { 'stop', 'cancel', 'resume', 'end' } } },
        [101] = { 'WIND 30M',  { WIND, { '30', '30m', '30min' } } },
        [102] = { 'WIND 60M',  { WIND, { '60', '60m', '60min', '1h', '1 hour', '1 hr' } } },
        [103] = { 'WIND 90M',  { WIND, { '90', '90m', '90min' } } },
        [104] = { 'WIND 2H',   { WIND, { '120', '2h', '2 hours', '2 hrs', '2 hr' } } },
        [105] = { 'WIND 4H',   { WIND, { '240', '4h', '4 hours', '4 hrs', '4 hr' } } },
        [106] = { 'WIND 8H',   { WIND, { '480', '8h', '8 hours', '8 hrs', '8 hr' } } },
        [202] = { 'CASE I',    { { 'case i', 'case 1' } } },
        [203] = { 'CASE II',   { { 'case ii', 'case 2' } } },
        [204] = { 'CASE III',  { { 'case iii', 'case 3' } } },
    }

    local function f10Matches(flagNum)
        local m = F10_MAP[flagNum]
        local hits = {}
        if not m then return hits, nil end
        for _, l in base.ipairs(f10.leaves) do
            local good = true
            for _, alts in base.ipairs(m[2]) do
                local any = false
                for _, w in base.ipairs(alts) do
                    if l.norm:find(' ' .. w .. ' ', 1, true) then any = true break end
                end
                if not any then good = false break end
            end
            if good and m.no then
                for _, w in base.ipairs(m.no) do
                    if l.norm:find(' ' .. w .. ' ', 1, true) then good = false break end
                end
            end
            if good then hits[#hits + 1] = l end
        end
        return hits, m[1]
    end

    -- more than one hit: keep the ones that name the carrier we are tracking
    local function f10Narrow(hits)
        local name = carrier.callsign
        if #hits < 2 or base.type(name) ~= 'string' or name == '' then return hits end
        local want, out = f10Norm(name), {}
        for _, l in base.ipairs(hits) do
            if l.norm:find(want, 1, true) then out[#out + 1] = l end
        end
        return (#out > 0) and out or hits
    end

    f10Fallback = function(flagNum)
        if carrier.bridgeStatus ~= 'missing' then return false end   -- our bridge handles it
        local label = (F10_MAP[flagNum] and F10_MAP[flagNum][1]) or ('flag ' .. tostring(flagNum))
        local fresh = f10Scan()
        if not fresh then
            if f10Boot() == 'started' then
                f10Say(label .. ': F10 bridge is installed but not running (sit in an aircraft; see dcs.log)')
            else
                f10Say(label .. ': needs the F10 bridge on this server (run Enable-F10Bridge, restart DCS)')
            end
            return false
        end
        f10.leaves = fresh
        if #f10.leaves == 0 then
            f10Say(label .. ': this server has no F10 menu commands (are you in an aircraft?)')
            return true, false
        end
        local hits = f10Narrow((f10Matches(flagNum)))
        if #hits == 0 then
            f10Say(label .. ': no matching F10 command on this server')
            return true, false
        end
        if #hits > 1 then
            f10Say(label .. ': ' .. #hits .. ' F10 commands match - not guessing (see dcs.log)')
            for _, l in base.ipairs(hits) do logInfo('  F10 candidate: ' .. l.path) end
            return true, false
        end
        local l = hits[1]
        f10.seq = f10.seq + 1
        local id = os.time() .. '-' .. f10.seq
        local ok = base.pcall(function()
            local f = base.assert(io.open(lfs.writedir() .. F10_CMD, 'w'))
            f:write(id .. '\n' .. l.path .. '\n')
            f:close()
        end)
        if ok then
            f10.pending = { id = id, label = label, path = l.path, t = os.time() }
            f10Say('F10 > ' .. l.path)
        else
            f10Say(label .. ': could not write the F10 command file')
        end
        return true, ok
    end
    bridgeMissing = function() return carrier.bridgeStatus == 'missing' end

    -- ---------------------------------------- server command channel (chat) ---
    -- A server with Server\carrier-gui-server.lua announces itself to each
    -- player with a private chat line "[CarrierGUI] server bridge v1 ready".
    -- From then on a button press is sent as the chat line "#cg flag <n>",
    -- which that hook removes from the chat, runs, and answers privately.
    -- We never send "#cg" lines to a server that has not announced itself:
    -- there they would show up as ordinary chat.
    local chat = { ok = false, pending = nil, seq = os.time() % 100000 }
    local CHAT_TAG = '[CarrierGUI] '

    local function chatLabel(n)
        n = tonumber(n)
        return (n and F10_MAP[n] and F10_MAP[n][1]) or ('command ' .. tostring(n))
    end

    local function chatFromServer(from)
        local ok, sid = base.pcall(function() return net.get_server_id() end)
        if not ok or sid == nil then return true end     -- cannot tell: accept
        return from == sid
    end

    local function chatMessage(message, from)
        if base.type(message) ~= 'string' or message:sub(1, #CHAT_TAG) ~= CHAT_TAG then return end
        if not chatFromServer(from) then return end      -- another player typing our tag
        local body = message:sub(#CHAT_TAG + 1)
        local v, b = body:match('^server bridge v(%d+) ready bridge=(%d)')
        if v then
            if not chat.ok then logInfo('server command channel: available (v' .. v .. ', mission bridge ' .. (b == '1' and 'loaded' or 'NOT loaded') .. ')') end
            chat.ok, chat.bridge, chat.ver = true, (b == '1'), tonumber(v) or 0
            -- server v4 passes on the game's own LSO result (grade and WIRE)
            -- to panels that ask for it
            if chat.ver >= 4 and not chat.sub then
                chat.sub = true
                chat.seq = chat.seq + 1
                base.pcall(function() net.send_chat_to('#cg sub 1 ' .. tostring(chat.seq), net.get_server_id()) end)
            end
            return
        end
        if body:match('^ok sub') then
            if not carrier.lsoGameOn then logInfo('game LSO results: this server sends them (wire comes from the game)') end
            carrier.lsoGameOn = true
            return
        end
        local lm, lw, lt = body:match('^lso (%S+) (%d) ?(.*)$')
        if lm then
            if carrier.lsoGameResult then base.pcall(carrier.lsoGameResult, lm, lw, lt) end
            return
        end
        -- server v3: a second answer for deck lights, once the mission has had
        -- time to act on the command
        local ln, lres = body:match('^lights (%d+) (%a+)')
        if ln then
            local text = chatLabel(ln) .. ((lres == 'applied')
                and ': set by the mission'
                or  ': NOT set - this mission has no deck-light triggers (run Patch Mission on it)')
            logInfo(text); setStatus(text)
            return
        end
        local okN = body:match('^ok (%d+)')
        if okN then
            if chat.pending and chat.pending.n == tonumber(okN) then chat.pending = nil end
            local text = chatLabel(okN) .. ((chat.bridge == false)
                and ': flag set, but the mission bridge is NOT loaded on the server'
                or ': done by the server')
            local fn = tonumber(okN)
            if fn and fn >= 10 and fn <= 14 and chat.bridge ~= false then
                text = chatLabel(okN) .. (((chat.ver or 0) >= 3)
                    and ': sent, checking that the mission took it...'
                    or  ': sent (deck lights only work in a patched mission)')
            end
            logInfo(text); setStatus(text)
            return
        end
        local err = body:match('^err (.+)$')
        if err then
            chat.pending = nil
            local text = 'server refused: ' .. err
            logInfo(text); setStatus(text)
        end
    end

    -- 'direct' = a message addressed to the server alone (no other player sees
    -- it); 'team' = a coalition chat line, the fallback.
    local function chatSend(line, how)
        if how == 'direct' then
            return base.pcall(function() net.send_chat_to(line, net.get_server_id()) end)
        end
        return base.pcall(function() net.send_chat(line, false) end)
    end

    chatFallback = function(flagNum)
        if not chat.ok or carrier.bridgeStatus == 'ok' then return false end   -- 'ok' = we host the mission ourselves
        -- the trailing number lets the server drop a command it gets twice
        chat.seq = chat.seq + 1
        local line = '#cg flag ' .. tostring(flagNum) .. ' ' .. tostring(chat.seq)
        -- note the request before sending: the answer may arrive at once
        chat.pending = { n = flagNum, t = os.time(), line = line, tries = 1 }
        local text = chatLabel(flagNum) .. ': sent to the server...'
        logInfo(text); setStatus(text)
        local sent = chatSend(line, 'direct')
        if not sent then
            chat.pending.tries = 2
            sent = chatSend(line, 'team')
        end
        if not sent then chat.pending = nil return false end
        return true
    end

    -- 1 Hz: a server that stops answering loses the channel (so nothing more
    -- is typed into its chat) until it announces itself again
    local function chatTick()
        local p = chat.pending
        if p and p.tries == 1 and os.time() - p.t >= 2 then
            p.tries = 2
            logInfo(chatLabel(p.n) .. ': no answer to the direct message - trying team chat')
            chatSend(p.line, 'team')
        end
        if p and os.time() - p.t > 5 then
            chat.pending, chat.ok = nil, false
            local text = chatLabel(p.n) .. ': the server did not answer - command channel dropped'
            logInfo(text); setStatus(text)
        end
    end

    local function chatReset()
        chat.ok, chat.pending, chat.bridge = false, nil, nil
        chat.sub, carrier.lsoGameOn = nil, false
    end

    -- Window caption = live title strip (beta62): ship, BRC, speed, data source.
    local function updateTitle()
        if not carrier.window then return end
        local parts = { 'CARRIERGUI' }
        if carrier.loggedIn then
            if carrier.callsign and tostring(carrier.callsign) ~= '' then
                parts[#parts + 1] = tostring(carrier.callsign)
            end
            if carrier.shipHdg and carrier.mag then
                parts[#parts + 1] = string.format('BRC %03d', carrier.mag(carrier.shipHdg))
            end
            if carrier.shipSpd then
                parts[#parts + 1] = string.format('%d KTS', math.floor(carrier.shipSpd + 0.5))
            end
            parts[#parts + 1] = relayMode() and 'RELAY'
                or (carrier.dataMode == 'olympus' and 'OLYMPUS' or 'LOCAL')
        end
        local t = table.concat(parts, '  ·  ')
        if t ~= carrier._title then
            carrier._title = t
            base.pcall(function() carrier.window:setText(t) end)
        end
    end

    -- ------------------------------------------------ window construction ---
    -- Wire an arbitrary on-click handler to a button child.
    local function wireClick(name, fn)
        local btn = carrier.window[name]
        if not btn then
            logErr('button ' .. name .. ' not found in dialog')
            return
        end
        -- Attach BOTH callbacks, each guarded: Buttons fire addChangeCallback
        -- on press; Statics (e.g. table cells) only ever emit mouse events, and
        -- some widgets lack one method entirely.  pcall so a missing/!throwing
        -- method on one widget can't abort the rest of createWindow.
        -- beta64: a Button raises BOTH (mouse-down on press, change on release),
        -- which ran every command twice.  Once a widget has shown it raises
        -- "change", only that counts; the mouse-down that came first is paired
        -- with it and swallowed.  Statics never raise "change", so for them
        -- every mouse-down fires.
        local isBtn, downFired = false, false
        if btn.addChangeCallback then
            base.pcall(function() btn:addChangeCallback(function(self)
                isBtn = true
                if downFired then downFired = false return end
                fn()
            end) end)
        end
        if btn.addMouseDownCallback then
            base.pcall(function() btn:addMouseDownCallback(function()
                if isBtn then return end
                downFired = true
                fn()
            end) end)
        end
    end

    local function wireButton(name, flagNum)
        wireClick(name, function()
            local sent = fireFlag(flagNum)
            local e = SYS_FLAGS[flagNum]
            if sent and e then
                carrier.sys = carrier.sys or {}
                carrier.sys[e[1]] = flagNum
                base.pcall(paintSys)
            end
        end)
    end

    -- BEACON RESTART (beta69): the off command, two seconds, the on command.
    -- Two ordinary commands, so it works with every server-side version and
    -- through every path fireFlag has.  A second press mid-restart is ignored.
    carrier.restartBeacon = function(key)
        local r = SYS_LED[key]
        carrier.restart = carrier.restart or {}
        if not r or carrier.restart[key] then return end
        if not fireFlag(r[1]) then return end          -- fireFlag has already said why
        carrier.restart[key] = (DCS.getRealTime() or 0) + 2.0
        logInfo(r[3] .. ' restart: off, back on in 2 s')
        base.pcall(paintSys)
    end
    carrier.restartTick = function()
        if not carrier.restart then return end
        local now = DCS.getRealTime() or 0
        for key, at in base.pairs(carrier.restart) do
            if now >= at then
                carrier.restart[key] = nil
                local sent = fireFlag(SYS_LED[key][2])
                logInfo(SYS_LED[key][3] .. ' restart: ' .. (sent and 'on again' or 'the ON command was NOT sent - press RESTART again'))
                base.pcall(paintSys)
            end
        end
    end

    local respawnWindow   -- forward-declared: button callbacks inside
                          -- createWindow close over it (assigned below)

    -- UI-scale stepping, shared by the login button (cycle) and the
    -- Ctrl+Shift+I / Ctrl+Shift+K hotkeys (up / down, any tab).  Debounced —
    -- hotkeys are window-bound and rescale orphans old windows.
    local SCALE_STEPS = { 75, 100, 125, 150 }
    local function applyScaleStep(dir, wrap)
        local nowD = DCS.getRealTime() or 0
        if nowD - (carrier._lastScaleKey or -9) < 0.6 then return end
        carrier._lastScaleKey = nowD
        local cur = math.floor((carrier._pendingScale or (carrier.web and carrier.web.webScale) or carrier.uiScale or 1) * 100 + 0.5)
        local idx = 2
        for i, v in base.ipairs(SCALE_STEPS) do if v == cur then idx = i end end
        idx = idx + dir
        if wrap then
            if idx > #SCALE_STEPS then idx = 1 elseif idx < 1 then idx = #SCALE_STEPS end
        else
            if idx > #SCALE_STEPS then idx = #SCALE_STEPS elseif idx < 1 then idx = 1 end
        end
        local nxt = SCALE_STEPS[idx]
        if nxt == cur then return end
        carrier._pendingScale = nxt / 100
        base.pcall(function()
            local f = io.open(lfs.writedir() .. 'carriergui_scale.txt', 'w')
            if f then f:write(tostring(nxt)); f:close() end
        end)
        local patched = carrier.writeDlgScale and carrier.writeDlgScale(nxt / 100)
        logInfo('ui scale -> ' .. tostring(nxt) .. ' (dlg patched=' .. tostring(patched) .. ')')
        if patched and respawnWindow then respawnWindow() end
    end

    -- ── v2.0 CHROMIUM PANEL ──────────────────────────────────────────────
    -- The same panel, drawn by the browser DCS has built in (the one "Start
    -- Here" uses).  The page and its Lua side live in Saved Games\DCS\
    -- CarrierGUI\web\ (not here: every .lua in Scripts\Hooks runs as a hook).
    -- carrier.window becomes a stand-in dialog with the same widget names, so
    -- everything below works unchanged.  "classic" in carriergui_ui.txt, a
    -- missing web folder, or a page that does not answer = the old panel.
    carrier.webDir = lfs.writedir() .. 'CarrierGUI\\web\\'
    carrier.webWanted = function()
        if carrier.webFailed then return false end
        local f = io.open(carrier.webDir .. 'carriergui-web.lua', 'rb')
        if not f then return false end
        f:close()
        local mode = ''
        local g = io.open(lfs.writedir() .. 'carriergui_ui.txt', 'r')
        if g then mode = string.lower(g:read('*a') or ''); g:close() end
        return not mode:find('classic', 1, true)
    end
    carrier.webOpen = function(dlgPath)
        local okW, webOrErr = base.pcall(function()
            local mod = base.dofile(carrier.webDir .. 'carriergui-web.lua')
            local okS, socket = base.pcall(require, 'socket')
            local web = mod.new({ dlgPath = dlgPath, webDir = carrier.webDir, DCS = DCS,
                Window = require('Window'), WebViewWidget = require('WebViewWidget'),
                socket = okS and socket or nil, log = logInfo, logErr = logErr,
                scale = readDlgScale() or 1, port = 47400, timeout = 10 })
            web.x, web.y = carrier.showX, carrier.showY
            web:openWindow()
            return web
        end)
        if not okW then
            logErr('web panel could not start, using the classic panel: ' .. tostring(webOrErr))
            carrier.webFailed = true
            return nil
        end
        carrier.web = webOrErr
        logInfo('web panel ' .. tostring(webOrErr.VERSION) .. ': window open, waiting for the page')
        return webOrErr
    end

    local function createWindow()
        -- re-read the dlg's baked scale each spawn — a LIVE RESCALE patches the
        -- line then re-spawns, so this is where the new size takes effect
        UI_SCALE = readDlgScale() or 1.0
        carrier.uiScale = UI_SCALE
        rebuildRowSkins()   -- row-skin fonts track the scale; red-cache reset
        rebuildFlatSkins()  -- flat button skins track the scale too
        carrier._title = nil
        local dlgPath = lfs.writedir() .. 'Scripts/Hooks/carrier-gui.dlg'
        local ok, winOrErr = base.pcall(function()
            if carrier.webWanted() then
                local web = carrier.webOpen(dlgPath)
                if web then
                    -- the page scales the whole panel itself: build it at 100 %
                    UI_SCALE = 1.0
                    carrier.uiScale = 1.0
                    rebuildRowSkins()
                    rebuildFlatSkins()
                    return web.dialog
                end
            end
            return DialogLoader.spawnDialogFromFile(dlgPath)
        end)
        if not ok or not winOrErr then
            logErr('spawnDialogFromFile failed: ' .. tostring(winOrErr) ..
                   ' (path: ' .. dlgPath .. ')')
            return false
        end
        carrier.window = winOrErr

        -- Gotcha #5: addHotKeyCallback only fully binds after setVisible(true)
        -- has been called at least once. Show, then immediately shrink to hide.
        carrier.window:setBounds(carrier.showX, carrier.showY,
            math.floor(FULL_W * (carrier.uiScale or 1) + 0.5), math.floor(FULL_H * (carrier.uiScale or 1) + 0.5))
        carrier.window:setVisible(true)

        -- register hotkey now that the window is visible
        local hkOk, hkErr = base.pcall(function()
            carrier.window:addHotKeyCallback('Ctrl+Shift+c', function()
                toggle()
            end)
        end)
        if not hkOk then
            logErr('addHotKeyCallback failed: ' .. tostring(hkErr))
        else
            logInfo('hotkey Ctrl+Shift+c registered')
        end
        -- UI-scale hotkeys — work from ANY tab (I = bigger, K = smaller)
        base.pcall(function()
            carrier.window:addHotKeyCallback('Ctrl+Shift+i', function() applyScaleStep(1) end)
            carrier.window:addHotKeyCallback('Ctrl+Shift+k', function() applyScaleStep(-1) end)
        end)

        -- wire every simple fire-flag button
        for name, flag in base.pairs(BUTTON_FLAGS) do
            wireButton(name, flag)
        end
        for key in base.pairs(SYS_LED) do
            wireClick('btn' .. key .. 'Restart', function() carrier.restartBeacon(key) end)
        end

        -- tab buttons (4 tabs; CARRIER removed in beta44)
        wireClick('btnTabMarshall', function() showTab('marshall') end)
        wireClick('btnTabStack', function() showTab('stack') end)
        wireClick('btnTabTower',    function() showTab('tower')    end)
        wireClick('btnTabLso',      function() showTab('lso')      end)
        wireClick('btnTabDeckboss', function() showTab('deckboss') end)
        -- CASE III: click a jet's label or NEXT / UPCOMING row on the LSO tab to
        -- swap it between Approach Alpha and Bravo
        for i = 1, 8 do
            wireClick('acftPat' .. i, function()
                if carrier.recoveryCase == 'III' and carrier.l3Mx then carrier.apchSwap(carrier.l3Mx[i]) end
            end)
        end
        for i = 1, 4 do
            wireClick('lsoR' .. i .. 'M', function() carrier.apchSwap(carrier.lsoSeqMx and carrier.lsoSeqMx[i]) end)
            wireClick('lsoR' .. i .. 'P', function() carrier.apchSwap(carrier.lsoSeqMx and carrier.lsoSeqMx[i]) end)
        end

        -- ── LOGIN (beta50): Olympus is the front door ─────────────────────
        local function loginField(name, fallback)
            local v = nil
            base.pcall(function()
                local w = carrier.window and carrier.window[name]
                if w and w.getText then v = w:getText() end
            end)
            if v ~= nil and tostring(v) ~= '' then return tostring(v) end
            return fallback
        end
        local function setLoginStatus(txt)
            base.pcall(function() setText('lblLoginStatus', txt or '') end)
        end
        -- clear all live/session picture state so a mode change never renders
        -- a frozen copy of the previous source (and never blocks the file
        -- fallback, which is gated on empty carrier.q strings)
        local function clearPicture()
            carrier.q = { ship = '', stack = '', ccz = '', pattern = '', deck = '' }
            carrier.panelCh = {}
            carrier.marshalEAT = {}
            carrier.shipHdg, carrier.shipFB, carrier.shipTod = nil, nil, nil
            carrier.shipWindFrom, carrier.shipWindKts = nil, nil
            carrier.shipHeadKts, carrier.shipCrossKts = nil, nil
            carrier.callsign, carrier.altimeter = nil, nil
            carrier.olympusActive = false
        end
        wireClick('btnConnect', function()
            if not CGOLY then setLoginStatus('Olympus client failed to load - see dcs.log') return end
            if not CGOLY.socketAvailable() then setLoginStatus('luasocket unavailable in this DCS install') return end
            local savedHost, savedPort = loadLogin()
            local host = loginField('edHost', savedHost)
            local port = loginField('edPort', savedPort)
            local pass = loginField('edPass', '')
            if host == '' then setLoginStatus('Enter the Olympus host / IP.') return end
            local okCfg, cfgErr = CGOLY.configure(host, port, pass)
            if not okCfg then setLoginStatus(cfgErr or 'bad host') return end
            CGOLY.start()
            carrier.connecting = true
            carrier._loginHost, carrier._loginPort = host, port
            setLoginStatus('CONNECTING to ' .. host .. ':' .. tostring(port) .. ' ...')
            logInfo('Olympus connect -> ' .. host .. ':' .. tostring(port))
        end)
        wireClick('btnLocalMode', function()
            if CGOLY then CGOLY.stop() end
            clearPicture()
            carrier.connecting = false
            carrier.loggedIn = true
            carrier.dataMode = 'local'
            showTab('marshall')
            logInfo('local/host mode selected')
        end)
        -- UI SIZE: applies INSTANTLY via live respawn.  Button cycles the
        -- steps; Ctrl+Shift+I / Ctrl+Shift+K step up/down from ANY tab; the
        -- window corner-drag also rescales on release.
        base.pcall(function()
            setText('btnUiScale', string.format('UI SIZE: %d%%',
                math.floor((carrier.uiScale or 1) * 100 + 0.5)))
        end)
        wireClick('btnUiScale', function() applyScaleStep(1, true) end)

        wireClick('btnLogout', function()
            if CGOLY then CGOLY.stop() end
            clearPicture()
            carrier.connecting = false
            carrier.loggedIn = false
            carrier.dataMode = nil
            setLoginStatus('')
            -- wipe the GM password field (shared/streamed machines)
            base.pcall(function()
                if carrier.window.edPass and carrier.window.edPass.setText then
                    carrier.window.edPass:setText('')
                end
            end)
            showTab('login')
            logInfo('logged out')
        end)

        -- Recovery CASE buttons (MARSHALL): set the active case, which switches
        -- the marshalling/approach procedures across the panel.
        -- (They ALSO fire flags 202/203/204 via BUTTON_FLAGS to broadcast it.)
        local function setRecoveryCase(c)
            carrier.recoveryCase = c
            base.pcall(function() net.dostring_in('server', '__cgCase = "' .. c .. '"') end)
            base.pcall(function() showTab(carrier.tab) end)   -- re-gate CASE I/III drawings
            logInfo('recovery case -> CASE ' .. c)
        end
        wireClick('btnCaseM1', function() setRecoveryCase('I')   end)
        wireClick('btnCaseM2', function() setRecoveryCase('II')  end)
        wireClick('btnCaseM3', function() setRecoveryCase('III') end)

        -- (v1.3-beta29's runtime image overlay removed in beta22: dxgui's
        -- picture loader does not load a bkg.file via runtime setSkin — the
        -- call succeeds but nothing renders.  Rings are now solid overlapping
        -- dots instead.)

        -- LSO tab: NVG gain bar gauge
        local function setNvgGain(pct)
            if pct < 0   then pct = 0   end
            if pct > 100 then pct = 100 end
            -- snap to 10% steps
            pct = math.floor(pct / 10 + 0.5) * 10
            -- Lua patch without the shader patch: no gain, just the stock green
            -- feed (100) or the raw feed (0)
            if carrier.nvgPatch == 'onoff' then
                if pct > carrier.nvgGain then pct = 100 elseif pct < carrier.nvgGain then pct = 0 end
            end
            if pct == carrier.nvgGain then return end
            carrier.nvgGain = pct
            if pct > 0 then carrier.nvgLast = pct end
            writeNvgState()
            updateNvgDisplay()
            logInfo('NVG gain -> ' .. pct .. '%')
        end

        -- Mouse wheel: scroll up = +10%, scroll down = -10%. The wheel
        -- callback's arg signature varies across DCS versions; we accept any
        -- non-zero numeric and use its sign.
        local function wheelDelta(...)
            local args = {...}
            for i = #args, 1, -1 do
                local v = args[i]
                if type(v) == 'number' and v ~= 0 then return v end
            end
            return 0
        end
        local function onWheel(self, ...)
            local d = wheelDelta(...)
            if d > 0 then setNvgGain(carrier.nvgGain + 10)
            elseif d < 0 then setNvgGain(carrier.nvgGain - 10) end
        end
        -- Attach the wheel handler to EVERY visible widget in the bar cluster
        -- (readout + every LED + tick labels). Previously only the readout
        -- had it, which was confusing — the user's natural hover target is
        -- the bar itself, not the % text above it.
        local wheelTargets = {
            'lblNvgVal',
            'ledNvg1','ledNvg2','ledNvg3','ledNvg4','ledNvg5',
            'ledNvg6','ledNvg7','ledNvg8','ledNvg9','ledNvg10',
            'lblTick0','lblTick50','lblTick100',
        }
        local attached = 0
        for _, name in base.ipairs(wheelTargets) do
            local w = carrier.window[name]
            if w and w.addMouseWheelCallback then
                base.pcall(function() w:addMouseWheelCallback(onWheel) end)
                attached = attached + 1
            end
        end
        if attached > 0 then
            logInfo('NVG wheel handler attached to ' .. attached .. ' widgets')
        else
            logErr('no widgets accepted addMouseWheelCallback — wheel disabled')
        end

        -- Click any LED segment to jump to that gain. Segment N (1..10) sets
        -- gain to N*10%. To go all the way to 0 you scroll wheel down (or
        -- click LED 1 then scroll once more — easy enough).
        for i = 1, 10 do
            local pct = i * 10
            wireClick('ledNvg' .. i, function() setNvgGain(pct) end)
        end

        -- Sync the on-disk file with our initial state (0%) so a fresh DCS
        -- launch doesn't inherit a stale value from a previous session.
        writeNvgState()
        updateNvgDisplay()

        -- v1.3: WIRE / DECK / ZOOM button wiring removed — those widgets
        -- no longer exist in the dialog (the in-game effect was unreliable
        -- and the UI clutter wasn't worth it).  The IPC files are still
        -- written from RESET CAM (with default values) so the patched
        -- PLATCameraUI keeps reading consistent state, but no per-tab
        -- controls drive them.

        -- OFF / ON pair (replaces RESET CAM, which did the same as OFF).  ON
        -- returns to the last gain used, 50% the first time.
        local function nvgBlocked()
            if carrier.nvgPatch ~= false then return false end
            setStatus('PLAT NVG: patch not installed - close DCS and run LSO\\Enable-LsoTools.ps1')
            return true
        end
        wireClick('btnNvgOff', function()
            if nvgBlocked() then return end
            setNvgGain(0)
        end)
        wireClick('btnNvgOn', function()
            if nvgBlocked() then return end
            if carrier.nvgGain <= 0 then setNvgGain(carrier.nvgLast or 50) end
        end)

        -- v1.3-beta29: WIRE / DECK / ZOOM were retired in beta4, but the hook
        -- was still writing carriergui_wire/foul/zoom.txt — so the patched
        -- PLATCameraUI kept forcing the desired wire (=3) / foul deck / FOV
        -- every frame, overriding DCS's own PLAT readout.  Stop writing them;
        -- delete any stale files so the patch's readers see nothing and leave
        -- the PLAT cam alone.  (NVG is the only thing we still drive.)
        base.pcall(function() base.os.remove(lfs.writedir() .. WIRE_FILE) end)
        base.pcall(function() base.os.remove(lfs.writedir() .. FOUL_FILE) end)
        base.pcall(function() base.os.remove(lfs.writedir() .. ZOOM_FILE) end)

        -- LSO light pulses (lit for LIGHT_SECS after press).
        -- These wireClick calls compose with the BUTTON_FLAGS auto-wiring
        -- (which fires user-flags 210/211/216) — both callbacks run on press.
        wireClick('btnWaveOff',   function() pulseLight('btnWaveOff')   end)
        wireClick('btnRogerBall', function() pulseLight('btnRogerBall') end)
        wireClick('btnAddPower',  function() pulseLight('btnAddPower')  end)

        -- v1.3: DECKBOSS conga-line toggle — draws the preferred taxi/respot
        -- flow over the deck image (view-only; no game-state writes).
        local function setConga(on)
            carrier.congaOn = on
            base.pcall(applyConga)
            base.pcall(paintSys)
            logInfo('conga -> ' .. tostring(carrier.congaOn))
        end
        wireClick('btnDbCongaOn',  function() setConga(true)  end)
        -- beta69: click the LSO grades header to change the grading rule set
        wireClick('lblEventsHdr', function()
            local set = (LSO.rules() == 'HS') and 'SQN' or 'HS'
            LSO.rules(set)
            carrier.lsoTally = nil                       -- points differ between the sets: start the tally again
            base.pcall(renderLsoGrades)
            logInfo('auto-paddles rules -> ' .. LSO.NAME[set])
            setStatus('LSO grading: ' .. LSO.NAME[set] .. ' rules (tally restarted)')
        end)
        wireClick('btnDbCongaOff', function() setConga(false) end)

        -- BROADCAST MARSHAL STACK — lives on the CARRIER tab as of beta30.
        -- Count is taken live from the CCZ rather than a manual flight stepper.
        wireClick('btnMarshalBroadcast', function()
            local n = 0
            for _ in tostring(carrier.q and carrier.q.stack or ''):gmatch('[^\r\n]+') do n = n + 1 end
            setFlagValue('cg_marshal_flights', math.max(1, n))
            fireFlag(200)
        end)
        -- beta31: TOWER click-to-Charlie.  Clicking any cell in a STACK row
        -- gives that jet a Charlie (panel-only — it hops to the CHARLIE'D
        -- table); clicking a CHARLIE'D row undoes it.  The row→modex maps are
        -- refreshed every poll by readStackState.  __CGQ.ch lives in the
        -- mission state; the query reads it to drive the state machine, and
        -- auto-commences the jet when it swings through point 3.
        local function setCharlie(modex, on)
            if not modex or modex == '' then return end
            -- panel-side flag for instant feedback; readStackState applies it each poll.
            carrier.panelCh = carrier.panelCh or {}
            carrier.panelCh[modex] = on and true or false
            -- authoritative flag in the mission state (query reads it, and
            -- auto-commences the jet when it swings through point 3).
            base.pcall(function()
                net.dostring_in('server', string.format(
                    'if __CGQ then __CGQ.ch[%q] = %s end',
                    modex, on and 'true' or 'nil'))
            end)
        end
        -- Per-row action buttons (reliable click target).  STACK 'C' → Charlie;
        -- CHARLIE'D 'U' → undo.
        for r = 1, 8 do
            wireClick('tsBtn' .. r, function()
                setCharlie(carrier.stackRowModex and carrier.stackRowModex[r], true)
            end)
        end
        for r = 1, 5 do
            wireClick('tdBtn' .. r, function()
                setCharlie(carrier.charlieRowModex and carrier.charlieRowModex[r], false)
            end)
        end
        -- Also make the whole row clickable, in case Static cells DO emit mouse
        -- events on this build (harmless duplicate of the button handler).
        for r = 1, 8 do
            for ccol = 1, 5 do
                wireClick('tsCell' .. r .. '_' .. ccol, function()
                    setCharlie(carrier.stackRowModex and carrier.stackRowModex[r], true)
                end)
            end
        end
        for r = 1, 5 do
            for ccol = 1, 5 do
                wireClick('tdCell' .. r .. '_' .. ccol, function()
                    setCharlie(carrier.charlieRowModex and carrier.charlieRowModex[r], false)
                end)
            end
        end

        -- Probe for an image TGA in the DCS install (placed by Enable-LsoTools).
        -- If found, the matching image overlay is allowed to show; otherwise it
        -- stays hidden and the drawn fallback remains.
        local function probeTga(fileName)
            local rel = 'Mods\\tech\\Supercarrier\\PLATCameraUI\\' .. fileName
            local cands = {
                rel, '..\\' .. rel, '.\\' .. rel,
                'C:\\Program Files\\Eagle Dynamics\\DCS World\\' .. rel,
                'C:\\Program Files\\Eagle Dynamics\\DCS World OpenBeta\\' .. rel,
                'D:\\Eagle Dynamics\\DCS World\\' .. rel,
                'D:\\DCS World\\' .. rel,
                'E:\\Eagle Dynamics\\DCS World\\' .. rel,
            }
            for _, p in base.ipairs(cands) do
                local ok, f = base.pcall(function() return base.io.open(p, 'rb') end)
                if ok and f then f:close() return true end
            end
            return false
        end
        carrier.radarImgOk = probeTga('carriergui_radar.tga')
        carrier.deckImgOk  = probeTga('carriergui_deck.tga')
        logInfo('radar image TGA ' .. (carrier.radarImgOk and 'found — overlay enabled' or 'not found — using dot rings'))
        logInfo('deck image TGA '  .. (carrier.deckImgOk  and 'found — overlay enabled' or 'not found — using hint'))

        -- Fallback: the same TGAs ship next to this hook in Saved Games, where a
        -- DCS update cannot delete them.  A `picture` skin element (unlike
        -- bkg.file) can be pointed at a file at runtime — it is how the game
        -- itself shows the PLAT feed and briefing images — so use those copies
        -- whenever the install-folder copy is absent.
        local function savedGamesPicture(widgetName, fileName)
            local path = lfs.writedir() .. 'Scripts\\Hooks\\' .. fileName
            local f = io.open(path, 'rb')
            if not f then return false end
            f:close()
            local w = carrier.window and carrier.window[widgetName]
            if not w then return false end
            local ok, err = base.pcall(function()
                local sk = w:getSkin()
                sk.skinData.states.released[1].picture.file = path
                w:setSkin(sk)
            end)
            if not ok then logErr(widgetName .. ' picture failed: ' .. tostring(err)) end
            return ok
        end
        carrier.radarImgSG = (not carrier.radarImgOk) and savedGamesPicture('mScopeImgSG', 'radar_scope.tga')
        carrier.deckImgSG  = (not carrier.deckImgOk)  and savedGamesPicture('dbImgSG',     'deck_overhead.tga')
        if carrier.radarImgSG then logInfo('radar image: using the Saved Games copy') end
        if carrier.deckImgSG  then logInfo('deck image: using the Saved Games copy')  end
        -- beta68 drawn artwork, from the copies next to this hook
        carrier.art = {}
        do
            local found, missing = {}, {}
            for _, a in base.ipairs(carrier.artList) do
                carrier.art[a.widget] = savedGamesPicture(a.widget, a.file) == true
                table.insert(carrier.art[a.widget] and found or missing, a.file)
            end
            logInfo('artwork: ' .. #found .. ' of ' .. #carrier.artList .. ' pictures set'
                    .. (#missing > 0 and ('; not found (old drawing stays): ' .. table.concat(missing, ', ')) or ''))
        end

        -- true = full gain dial, 'onoff' = Lua patch only (OFF/ON, no gain),
        -- false = nothing installed, nil = could not read the DCS install
        do
            local pl, pf = lsoPatchInstalled()
            if pl == false then carrier.nvgPatch = false
            elseif pl == true and pf == true then carrier.nvgPatch = true
            elseif pl == true and pf == false then carrier.nvgPatch = 'onoff'
            else carrier.nvgPatch = nil end
            logInfo('PLAT NVG patch: ' .. (carrier.nvgPatch == true and 'installed (gain dial)'
                or carrier.nvgPatch == 'onoff' and 'Lua part only - OFF/ON works, no gain (shader patch not installed)'
                or carrier.nvgPatch == false and 'NOT installed (NVG controls are dead until Enable-LsoTools is run)'
                or 'unknown (could not read the DCS install)'))
            if carrier.nvgPatch == 'onoff' then
                if carrier.nvgGain > 0 and carrier.nvgGain < 100 then carrier.nvgGain = 100; base.pcall(writeNvgState) end
                setText('lblNvgState', 'PLAT NVG: OFF / ON only (no shader patch)')
            end
            base.pcall(updateNvgDisplay)
        end
        if carrier.nvgPatch == false then
            setText('lblNvgState', NVG_MISSING_TEXT)
            base.pcall(updateNvgDisplay)
        end

        -- beta50: LOGIN is the front door; prefill host/port from the last
        -- successful connect (password is never persisted to disk).  A live
        -- rescale keeps whatever was TYPED (incl. password) via _loginKeep.
        base.pcall(function()
            local keep = carrier._loginKeep
            carrier._loginKeep = nil
            local h, po = loadLogin()
            local pw = ''
            if keep then
                if keep.host ~= '' then h = keep.host end
                if keep.port ~= '' then po = keep.port end
                pw = keep.pass or ''
            end
            if h ~= '' and carrier.window.edHost and carrier.window.edHost.setText then
                carrier.window.edHost:setText(h)
            end
            if po ~= '' and carrier.window.edPort and carrier.window.edPort.setText then
                carrier.window.edPort:setText(po)
            end
            if pw ~= '' and carrier.window.edPass and carrier.window.edPass.setText then
                carrier.window.edPass:setText(pw)
            end
        end)
        -- restore the working tab on a live-rescale respawn; fresh start = login
        showTab(carrier.tab or 'login')
        -- re-drive state the dlg defaults would otherwise contradict:
        base.pcall(paintSys)
        do  -- WAVE OFF / CUT still inside their 5 s latch: re-light on the new window
            local nowL = DCS.getRealTime() or 0
            for name, tUntil in base.pairs(lightActiveUntil) do
                if tUntil > nowL then base.pcall(setLightLit, name, true) end
            end
        end

        carrier.windowCreated = true
        if carrier._respawnShow then
            carrier._respawnShow = nil
            show()                      -- live rescale: stay on screen
        else
            hide()                      -- fresh start: hidden until hotkey
        end
        logInfo(string.format('window created (scale %d%%)', (carrier.uiScale or 1) * 100))
        return true
    end

    -- LIVE RESCALE: hide + abandon the current window, patch already done by
    -- the caller, then let the next frame's createWindow() rebuild everything
    -- at the new baked scale.  All state (login/Olympus/EATs/tabs) lives in
    -- `carrier`/CGOLY, not the window, so nothing disconnects.  The old window
    -- is orphaned (dxgui has no reliable destroy) — shrunk to 0x0, harmless.
    respawnWindow = function()
        if carrier.web then                       -- web panel: only the window size changes
            base.pcall(function() carrier.web:rescale(carrier._pendingScale or carrier.web.webScale or 1) end)
            carrier._pendingScale = nil
            return
        end
        carrier._respawnShow = carrier.visible
        -- keep whatever the user typed on the login form across the respawn
        base.pcall(function()
            carrier._loginKeep = {
                host = carrier.window.edHost and carrier.window.edHost:getText() or '',
                port = carrier.window.edPort and carrier.window.edPort:getText() or '',
                pass = carrier.window.edPass and carrier.window.edPass:getText() or '',
            }
        end)
        -- keep the panel where the user dragged it (API-guarded)
        base.pcall(function()
            local x, y = carrier.window:getPosition()
            if type(x) == 'number' and type(y) == 'number' then
                carrier.showX, carrier.showY = x, y
            end
        end)
        base.pcall(function()
            carrier.window:setVisible(false)
            carrier.window:setSize(0, 0)
        end)
        carrier.window = nil
        carrier.windowCreated = false
        carrier.createAttempts = 0
        carrier._baseW, carrier._dragW = nil, nil   -- fresh drag baseline
        carrier._pendingScale = nil                 -- dlg line is authoritative now
        carrier.nvgReapplied, carrier.nvgReapplyAt = nil, nil  -- re-arm LED stomp guard
        -- force the live-plot labels/parking to re-drive on the new window
        if carrier.acftLerp then
            for _, e in base.pairs(carrier.acftLerp) do e.lb, e.parked = nil, false end
        end
        -- re-probe the bridge so lblStatus/lblNvgState repaint (local mode)
        carrier.bridgeProbeAt = (DCS.getRealTime() or 0) + 1
        logInfo('live rescale: respawning window')
    end

    -- the page never answered: take the web window down, build the classic one
    carrier.webFallback = function()
        local web = carrier.web
        carrier.web, carrier.webFailed = nil, true
        carrier._respawnShow = carrier.visible
        if web then base.pcall(function() web:destroy() end) end
        carrier.window, carrier.windowCreated, carrier.createAttempts = nil, false, 0
        carrier._baseW, carrier._dragW, carrier._pendingScale = nil, nil, nil
        carrier.nvgReapplied, carrier.nvgReapplyAt = nil, nil
        if carrier.acftLerp then
            for _, e in base.pairs(carrier.acftLerp) do e.lb, e.parked = nil, false end
        end
        carrier.bridgeProbeAt = (DCS.getRealTime() or 0) + 1
        logErr('web panel: the page did not answer - using the classic panel (Logs\\cef_log.log may say why)')
    end

    -- ------------------------------------------------ DCS hook callbacks ---
    local handler = {}

    function handler.onSimulationFrame()
        -- Cap window-creation attempts.  On a normal client the dialog spawns on
        -- attempt 1.  On a HEADLESS dedicated server there is no GUI Lua state
        -- (DialogLoader/dxgui absent), so creation fails — without this cap it
        -- would retry and log every frame forever.  Try a handful of times, then
        -- give up quietly so the hook is harmless on a server.
        if not carrier.windowCreated then
            carrier.createAttempts = (carrier.createAttempts or 0) + 1
            if carrier.createAttempts <= 30 then
                base.pcall(createWindow)
                if not carrier.windowCreated and carrier.createAttempts == 30 then
                    logErr('window not created after 30 tries — disabling ' ..
                           '(headless server / no GUI state?)')
                end
            end
        end
        if carrier.web then
            local okF, r = base.pcall(carrier.web.frame, carrier.web)
            if not okF then logErr('web panel frame: ' .. tostring(r))
            elseif r == 'failed' then base.pcall(carrier.webFallback) end
        end
        if carrier.bridgeProbeAt and DCS.getRealTime() >= carrier.bridgeProbeAt then
            carrier.bridgeProbeAt = nil
            base.pcall(probeBridge)
        end
        if carrier.restart and carrier.restartTick then base.pcall(carrier.restartTick) end
        -- ── kneeboard-style drag rescale ─────────────────────────────────
        -- Watch the frame size; once the user releases the drag (~0.6 s at a
        -- stable size different from the built size) snap the scale to the
        -- dragged WIDTH and rebuild the panel at it (live, no restart).
        if carrier.windowCreated and carrier.window and carrier.visible
           and not carrier._noGetSize and not carrier.web then
            local dnow = DCS.getRealTime() or 0
            local okS, gw = base.pcall(function() return carrier.window:getSize() end)
            if not okS or type(gw) ~= 'number' then
                carrier._noGetSize = true   -- API absent: drag off (button still works)
                logInfo('drag-rescale: getSize unavailable, using button only')
            elseif not carrier._baseW then
                -- baseline = the size dxgui ACTUALLY spawned at (not our math):
                -- comparing against a computed width could disagree by a few px
                -- and trigger an endless respawn loop.
                carrier._baseW = gw
            else
                if math.abs(gw - carrier._baseW) > 10 then
                    if gw ~= carrier._dragW then
                        carrier._dragW, carrier._dragT = gw, dnow
                    elseif dnow - (carrier._dragT or 0) > 0.6 then
                        -- drag released: derive scale from the dragged width
                        -- relative to the 100% width
                        local sc = (carrier.uiScale or 1) * gw / carrier._baseW
                        if sc < 0.5 then sc = 0.5 elseif sc > 2.5 then sc = 2.5 end
                        sc = math.floor(sc * 20 + 0.5) / 20      -- 5% steps
                        carrier._dragW = nil
                        base.pcall(function()
                            local f = io.open(lfs.writedir() .. 'carriergui_scale.txt', 'w')
                            if f then f:write(tostring(math.floor(sc * 100 + 0.5))); f:close() end
                        end)
                        if carrier.writeDlgScale and carrier.writeDlgScale(sc) and respawnWindow then
                            respawnWindow()
                        end
                    end
                else
                    carrier._dragW = nil
                end
            end
        end
        -- ── Olympus client pump + login state machine ────────────────────
        if CGOLY then
            base.pcall(CGOLY.tick)
            if carrier.connecting then
                local st = CGOLY.status()
                if st.ok then
                    carrier.connecting = false
                    carrier.loggedIn = true
                    carrier.dataMode = 'olympus'
                    saveLogin(carrier._loginHost or '', carrier._loginPort or '')
                    showTab('marshall')
                    logInfo('Olympus connected — live')
                elseif not st.enabled then
                    -- auth rejection (client disables itself) or hard stop
                    carrier.connecting = false
                    base.pcall(function()
                        setText('lblLoginStatus', st.lastError or 'connection failed')
                    end)
                elseif st.fails >= 3 then
                    carrier.connecting = false
                    CGOLY.stop()
                    base.pcall(function()
                        setText('lblLoginStatus', (st.lastError or 'connection failed')
                            .. '  - check host/port and that Olympus is running')
                    end)
                end
            elseif carrier.dataMode == 'olympus' then
                -- CONNECTED session watchdog: auth revoked mid-session = forced
                -- logout; a quiet feed = visible STALE banner (never a silent
                -- frozen picture).
                local st = CGOLY.status()
                if not st.enabled then
                    carrier.loggedIn = false
                    carrier.dataMode = nil
                    carrier.olympusActive = false
                    carrier.q = { ship = '', stack = '', ccz = '', pattern = '', deck = '' }
                    base.pcall(function()
                        setText('lblLoginStatus', st.lastError or 'Olympus connection lost')
                    end)
                    showTab('login')
                    logInfo('Olympus session dropped -> login')
                else
                    base.pcall(function()
                        if st.ageSecs and st.ageSecs > 5 then
                            setText('lblStatus', string.format(
                                'OLYMPUS: STALE %ds — reconnecting...', math.floor(st.ageSecs)))
                        elseif st.ok and (DCS.getRealTime() or 0) > (carrier.statusHold or 0) then
                            if st.carrier == false then
                                setText('lblStatus', string.format(
                                    'OLYMPUS: no carrier in its picture (%d units) - it only sees its own server',
                                    st.units or 0))
                            else
                                setText('lblStatus', '')
                            end
                        end
                    end)
                end
            end
        end
        local now = DCS.getRealTime() or 0
        -- One-shot NVG bar re-apply ~2s after creation: the initial setSkin
        -- during createWindow can get stomped by DialogLoader finishing up,
        -- which left all 10 LEDs in their .dlg default (lit green) at OFF.
        if carrier.windowCreated and not carrier.nvgReapplied then
            if not carrier.nvgReapplyAt then
                carrier.nvgReapplyAt = now + 2
            elseif now > carrier.nvgReapplyAt then
                carrier.nvgReapplied = true
                base.pcall(updateNvgDisplay)
            end
        end
        -- 1 Hz: run the mission query, then refresh every data display.
        if (carrier.shipStateReadAt or 0) + 1.0 < now then
            carrier.shipStateReadAt = now
            -- Elevator instrument FIRST and unconditionally: it must run even
            -- when dataMode is nil (still on the login tab), which is exactly
            -- the case that produced a silent no-op on the first test run.
            base.pcall(pollElevatorArgs)
            base.pcall(f10Tick, now)
            base.pcall(chatTick)
            base.pcall(updateTitle)
            base.pcall(runMissionQuery)
            base.pcall(readShipState)
            -- Olympus mode: backfill QNH/weather/wind from the client's own
            -- mission copy (the units feed doesn't carry them)
            if carrier.dataMode == 'olympus' then base.pcall(readClientMissionWx) end
            base.pcall(renderLsoGrades)   -- (replaces bridge event tailing)
            base.pcall(readStackState)
            base.pcall(readCczState)
            base.pcall(readPatternState)
            base.pcall(carrier.readTowerScope)
            base.pcall(carrier.readStackTab)
            if carrier.apchCommit then base.pcall(carrier.apchCommit) end   -- after every reader has said who pushed
            base.pcall(readDeckState)
        end
        -- Every frame: decay WAVE OFF / CUT light timers (short-lived state)
        -- and tick the groove timer so it climbs smoothly between 1 Hz polls.
        base.pcall(updateLights)
        base.pcall(updateGrooveTimer)
        -- Smoothly ease the CASE I/II live aircraft dots every frame (CASE III
        -- positions its own dots directly in readPatternState).
        if carrier.tab == 'lso' and carrier.recoveryCase ~= 'III' then
            base.pcall(updateAcftLerp)
        end
    end

    function handler.onMissionLoadEnd()
        carrier.apch, carrier.apchPend, carrier.apchLast = {}, {}, nil   -- Approach Alpha / Bravo start over
        -- Schedule a bridge probe ~5s after mission load. Bridge runs at
        -- TIME MORE 1 so it should have set its flag by then.
        carrier.bridgeProbeAt = DCS.getRealTime() + 5
        carrier.bridgeStatus  = '?'
        f10.leaves, f10.sig, f10.seen, f10.pending = {}, '', false, nil
        carrier.sys = {}               -- last-commanded lights/beacons are per mission
        if carrier.windowCreated then base.pcall(paintSys) end
        if carrier.windowCreated then
            setStatus('Bridge: checking...')
        end
    end

    function handler.onChatMessage(message, from)
        base.pcall(chatMessage, message, from)
    end

    function handler.onNetDisconnect()
        base.pcall(chatReset)
    end

    function handler.onSimulationStop()
        if carrier.window then
            base.pcall(function() carrier.window:setSize(0, 0) end)
        end
        carrier.visible = false
        -- next mission may have a different date → re-init magvar for it
        if carrier.resetMagvarInit then base.pcall(carrier.resetMagvarInit) end
    end

    DCS.setUserCallbacks(handler)
    logInfo('hook loaded (v2.0-alpha1, web panel or classic)')
end

local ok, err = pcall(load)
if not ok then
    -- last-ditch logging — at this point even our log helper might not exist
    if base.log and base.log.write then
        base.log.write('CarrierGUI', base.log.ERROR, 'load failed: ' .. tostring(err))
    end
end
