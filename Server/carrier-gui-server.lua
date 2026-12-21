-- carrier-gui-server.lua  (v5 - beta70)
-- CarrierGUI SERVER hook.  Runs on the DCS server (dedicated or hosted).
--
-- 1. BRIDGE INJECTOR.  On every mission start it loads carrier-gui-bridge.lua
--    into the mission, which builds the F10 "Carrier Control" menu and does the
--    actual work (beacons, turn into wind, recovery case).  No .miz edit needed.
--    (Deck lights are the exception: they need the mission patched with
--    Patcher\Patch Mission.bat.)
--
-- 2. PANEL COMMAND CHANNEL.  A player's CarrierGUI panel sends a chat line
--    starting with "#cg ".  This hook takes that line out of the chat (nobody
--    sees it), sets the matching mission flag, and answers that one player
--    privately with a line starting "[CarrierGUI] ".  Players need nothing but
--    the panel: no game-file patch, no mission edit, nothing that fails the
--    integrity check.  This is the same private-chat mechanism SRS uses for
--    its auto-connect.
--
-- 3. GAME LSO RESULTS.  The game scores every carrier landing itself (grade,
--    remarks and the WIRE).  This hook listens for that and passes it to the
--    panels that asked for it, so the panel's trap sheet has the real wire
--    instead of an estimate.
--
-- INSTALL: put this file and carrier-gui-bridge.lua in
--   Saved Games\<server profile>\Scripts\Hooks\      then restart the server.
-- REMOVE:  delete the two files, restart the server.

local BRIDGE = lfs.writedir() .. [[Scripts\Hooks\carrier-gui-bridge.lua]]
local TAG    = '[CarrierGUI] '
local PROTO  = 4      -- 3: deck lights get a second answer; 4: the game's LSO results ("sub" / "lso")

-- Who may use the panel's command channel.  Empty = everyone, which is the same
-- access the F10 "Carrier Control" menu already gives every player.  To restrict
-- it, list player UCIDs:   local ALLOW_UCIDS = { ['abc123...'] = true }
local ALLOW_UCIDS = {}

-- The only mission flags a panel may set (the bridge's command flags).
local ALLOWED = {}
do
    local function range(a, b) for n = a, b do ALLOWED[n] = true end end
    range(1, 8)        -- TACAN / ICLS / LINK4 / ACLS off+on
    range(10, 14)      -- deck lights
    range(100, 106)    -- turn into wind: stop, 30m .. 8h
    range(200, 204)    -- marshal broadcast, charlie, CASE I / II / III
    range(210, 216)    -- LSO: wave off, roger ball, ..., add power (216)
end

local function L(m)
    if log and log.write then log.write('CarrierGUI-Server', log.INFO, m) end
end

local function isServer()
    local ok, r = pcall(function() return DCS.isServer() end)
    return ok and r == true
end

local function say(id, text)
    pcall(function() net.send_chat_to(TAG .. text, id) end)
end

local function inMission(code)
    local res
    local ok, err = pcall(function() res = net.dostring_in('server', code) end)
    return ok, ok and res or err
end

local function bridgeLoaded()
    local ok, res = inMission('return tostring(trigger.misc.getUserFlag("carriergui_bridge_loaded"))')
    return ok and tostring(res) == '1'
end

local function hello(id)
    say(id, 'server bridge v' .. PROTO .. ' ready bridge=' .. (bridgeLoaded() and '1' or '0'))
end

-- How many players sit in a slot (aircraft or carrier station), as the mission
-- user flag "carriergui_seated".  A mission cannot see a player in an LSO or
-- Air Boss station by itself (coalition.getPlayers only lists aircraft).
local function seated()
    local n = 0
    pcall(function()
        for _, pid in ipairs(net.get_player_list() or {}) do
            local slot = net.get_player_info(pid, 'slot')
            local side = net.get_player_info(pid, 'side')
            if slot ~= nil and tostring(slot) ~= '' and side ~= 0 then n = n + 1 end
        end
    end)
    inMission(string.format('trigger.action.setUserFlag("carriergui_seated", %d)', n))
    return n
end

local function allowed(id)
    if next(ALLOW_UCIDS) == nil then return true end
    local ucid
    pcall(function() ucid = net.get_player_info(id, 'ucid') end)
    return ucid ~= nil and ALLOW_UCIDS[ucid] == true
end

-- Deck lights are set by triggers that Patch Mission adds to the mission:
-- the trigger sees the flag, sets the lights and clears the flag.  So a flag
-- that is still set a few seconds later means the mission has no such trigger.
-- The panel is told which, and a flag nobody took is cleared again.
local LIGHT_WAIT = 2.5      -- mission triggers are checked once a second
local lightChecks = {}
local function now()
    local ok, t = pcall(function() return DCS.getRealTime() end)
    return ok and tonumber(t) or os.time()
end
local function checkLights()
    if #lightChecks == 0 then return end
    local t = now()
    for i = #lightChecks, 1, -1 do
        local c = lightChecks[i]
        if t >= c.at then
            table.remove(lightChecks, i)
            local ok, res = inMission(string.format('return tostring(trigger.misc.getUserFlag("%d"))', c.n))
            local taken = ok and tostring(res) == '0'
            if not taken then inMission(string.format('trigger.action.setUserFlag("%d", false)', c.n)) end
            say(c.id, 'lights ' .. c.n .. (taken and ' applied' or ' ignored'))
            L('deck lights flag ' .. c.n .. (taken and ': taken by the mission' or ': NOT taken (mission has no deck-light triggers); cleared'))
        end
    end
end

-- The game's LSO result for each landing.  A small listener in the mission
-- keeps them in a list; this hook empties the list once a second and sends
-- each one to the panels that subscribed ("#cg sub").  A player without the
-- panel is never sent anything.
local LSO_WATCH = [[
    if not world or not world.addEventHandler then return 'no world.addEventHandler here' end
    carriergui_lso = carriergui_lso or { q = {} }
    if not carriergui_lso.h then
        local MARK = (world.event and world.event.S_EVENT_LANDING_QUALITY_MARK) or 36
        local h = {}
        function h:onEvent(e)
            if e and e.id == MARK then
                local name, cs, tail = '', '', ''
                pcall(function() name = e.initiator:getName() end)
                pcall(function() cs = e.initiator:getCallsign() end)
                pcall(function() tail = e.initiator:getProperty('Tail#') end)
                local function f(v) return (tostring(v or ''):gsub('[|%c]', ' ')) end
                local q = carriergui_lso.q
                q[#q + 1] = f(name) .. '|' .. f(cs) .. '|' .. f(tail) .. '|' .. f(e.comment)
                if #q > 20 then table.remove(q, 1) end
            end
        end
        world.addEventHandler(h)
        carriergui_lso.h = h
    end
    return 'ok'
]]
local LSO_TAKE = [[
    if not carriergui_lso or #carriergui_lso.q == 0 then return '' end
    local s = table.concat(carriergui_lso.q, '\n')
    carriergui_lso.q = {}
    return s
]]
local lsoWatch, lsoNext, subs = false, 0, {}
local function watchLso()
    local ok, res = inMission(LSO_WATCH)
    lsoWatch = ok and tostring(res) == 'ok'
    L(lsoWatch and "game LSO results: listening (sent to panels that subscribe)"
               or  ('game LSO results: NOT available on this server: ' .. tostring(res)))
end
-- The panel names a jet in different ways depending on where its picture comes
-- from (the number ending the unit name, the tail number, the callsign, or the
-- whole unit name), so send every one of them: the panel matches on any.
local function idsOf(name, cs, tail)
    local out, seen = {}, {}
    local function add(v)
        v = tostring(v or ''):gsub('%s+', '_'):gsub(',', '')
        if v ~= '' and not seen[v] then seen[v] = true; out[#out + 1] = v end
    end
    add(tostring(name or ''):match('(%d%d%d)%s*$'))
    add(tail); add(cs); add(name)
    if #out == 0 then out[1] = '?' end
    return table.concat(out, ',')
end
local function pollLso()
    local t = now()
    if t < lsoNext then return end
    lsoNext = t + 1.0
    local ok, res = inMission(LSO_TAKE)
    if not ok or type(res) ~= 'string' or res == '' then return end
    for line in res:gmatch('[^\n]+') do
        local name, cs, tail, comment = line:match('^(.-)|(.-)|(.-)|(.*)$')
        if name then
            local wire = comment:match('WIRE#%s*(%d)') or '0'
            local text = comment:gsub('%s+', ' ')
            L('game LSO result: ' .. name .. ': ' .. text)
            for id in pairs(subs) do say(id, 'lso ' .. idsOf(name, cs, tail) .. ' ' .. wire .. ' ' .. text) end
        end
    end
end

local function handle(id, cmd, arg)
    if cmd == 'hello' then
        hello(id)
        return
    end
    if cmd == 'sub' then
        subs[id] = true
        say(id, lsoWatch and 'ok sub' or 'err game LSO results are not available on this server')
        return
    end
    if cmd ~= 'flag' then
        say(id, 'err unknown command')
        return
    end
    local n = tonumber(arg)
    if not n or n ~= math.floor(n) or not ALLOWED[n] then
        say(id, 'err ' .. tostring(arg) .. ' not a panel command')
        return
    end
    if not allowed(id) then
        say(id, 'err ' .. n .. ' not permitted for you on this server')
        L('refused flag ' .. n .. ' from player ' .. tostring(id) .. ' (not on the allow list)')
        return
    end
    local ok, res = inMission(string.format('trigger.action.setUserFlag("%d", true)', n))
    if ok then
        say(id, 'ok ' .. n)
        L('flag ' .. n .. ' set for player ' .. tostring(id))
        if n >= 10 and n <= 14 then
            lightChecks[#lightChecks + 1] = { id = id, n = n, at = now() + LIGHT_WAIT }
        end
    else
        say(id, 'err ' .. n .. ' server could not set the flag')
        L('ERROR flag ' .. n .. ': ' .. tostring(res))
    end
end

local function serverId()
    local ok, id = pcall(function() return net.get_server_id() end)
    return ok and id or 1
end

-- One "#cg <command> <argument> [sequence]" line from a panel.  The panel may
-- send a command twice (direct message, then team chat): the sequence number
-- makes the second copy a no-op.  Returns true when the line was ours.
local seen = {}
local function receive(id, msg, via)
    if type(msg) ~= 'string' then return false end
    local cmd, arg, seq = msg:match('^%s*#cg%s+(%a+)%s*(%S*)%s*(%S*)')
    if not cmd then return false end
    if seq ~= '' then
        if seen[id] == seq then return true end
        seen[id] = seq
    end
    L('command from player ' .. tostring(id) .. ' (' .. via .. '): ' .. cmd .. ' ' .. tostring(arg))
    local ok, err = pcall(handle, id, cmd:lower(), arg)
    if not ok then L('ERROR command "' .. cmd .. '": ' .. tostring(err)) end
    return true
end

local cb = {}

function cb.onSimulationStart()
    if not isServer() then return end
    local ok, err = pcall(function()
        local f = io.open(BRIDGE, 'r')
        if not f then
            L('ERROR bridge file not found: ' .. BRIDGE)
            return
        end
        local code = f:read('*a')
        f:close()
        if not code or code == '' then
            L('ERROR bridge file empty: ' .. BRIDGE)
            return
        end
        net.dostring_in('server', code)
        L('bridge injected (' .. tostring(#code) .. ' bytes); loaded flag = ' .. tostring(bridgeLoaded()))
    end)
    if not ok then L('ERROR inject failed: ' .. tostring(err)) end
    pcall(watchLso)
end

-- Tell each player's panel that this server has the command channel.
function cb.onPlayerConnect(id)
    seen[id] = nil
    subs[id] = nil
    if isServer() and id ~= serverId() then pcall(hello, id) end
end
function cb.onPlayerChangeSlot(id)
    if not isServer() then return end
    pcall(hello, id)
    local ok, n = pcall(seated)
    L('player ' .. tostring(id) .. ' changed slot; players in a slot: ' .. tostring(ok and n or '?'))
end
function cb.onPlayerDisconnect(id)
    subs[id] = nil
    if isServer() then pcall(seated) end
end

-- Returning a string replaces the chat line; '' drops it.  Returning nothing
-- leaves the line (and every other hook) alone.
function cb.onPlayerTrySendChat(id, msg, all)
    if not isServer() then return end
    if receive(id, msg, 'chat hook') then return '' end
end

-- The game offers a chat line to the hooks LAST loaded first, and stops at the
-- first one that returns anything (seen 2026-12-14 on DCS 2.9.33: a hook
-- loaded after this one returned every line it did not want, so the callback
-- above never ran).  The panel therefore addresses its command to the server
-- itself; a line nobody dropped is then delivered here.
function cb.onChatMessage(msg, from)
    if not isServer() then return end
    receive(from, msg, 'delivered message')
end

function cb.onSimulationFrame()
    if #lightChecks > 0 and isServer() then pcall(checkLights) end
    if lsoWatch and isServer() then pcall(pollLso) end
end

DCS.setUserCallbacks(cb)
L('CarrierGUI server hook loaded (bridge injector + panel command channel v' .. PROTO .. ')')

-- offline test harness only (never set inside DCS)
if __CARRIERGUI_SERVER_TEST then __CARRIERGUI_SERVER_TEST(cb) end
