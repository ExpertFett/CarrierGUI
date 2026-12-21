-- Offline test of the v2.0 web panel: the REAL hook in web mode, with DCS stood in for.
-- usage: luae web_offline.lua <repo root> <fake Saved Games dir (ends in \)> <out dir (ends in \)>
-- The fake Saved Games dir must hold Scripts\Hooks\carrier-gui.dlg (+ art) and
-- CarrierGUI\web\carriergui-web.lua.  This writes the Olympus client stand-in there,
-- loads the hook, plays the page (hello, ui, clicks), flies fake traffic, and writes:
--   <out>demo-<tab>.json   a fresh full picture of each tab (for previews)
--   <out>seq.json          a full picture, every diff after it, and a full picture at the
--                          end (check_seq.py proves the diffs rebuild the end picture)
local ROOT, SG, OUT = arg[1], arg[2], arg[3]
local function slurp(p) local f = assert(io.open(p, 'rb')); local s = f:read('*a'); f:close(); return s end
local function spit(p, s) local f = assert(io.open(p, 'wb')); f:write(s); f:close() end

-- ------------------------------------------------------------ clock, log
local clock = 1000
local LOG = {}
log = { INFO = 1, WARNING = 2, ERROR = 3, write = function(n, l, m) LOG[#LOG + 1] = m; if l == 3 then print('  ERR ' .. m) end end }

-- ------------------------------------------------------------ fake traffic (as test_stack72)
local LAT0, LON0 = 42.48, 39.48
local csrc = slurp(ROOT .. 'Hooks\\carrier-gui-olympus-client.lua'):gsub('\r\n', '\n')
local compute, CG = assert(loadstring(csrc:sub(1, assert(csrc:find('-- ── connection state machine', 1, true)) - 1) .. '\nreturn compute, CGOLY', 'client'))()
CG._setTerrain({ convertLatLonToMeters = function(lat, lon) return (lat - LAT0) * 111320.0, (lon - LON0) * 111320.0 * math.cos(math.rad(LAT0)) end })
local HDG = 270
local FB = (HDG - 9) % 360
local function unit(name, brgFromShip, nm, altFt, hdg, gs, ground)
    local r = math.rad(brgFromShip)
    local n, e = nm * math.cos(r), nm * math.sin(r)
    local h = math.rad(hdg % 360)
    return { category = 'Aircraft', name = 'FA-18C_hornet', unitName = name, alive = 1, airborne = ground and 0 or 1, speed = (gs or 250) / 1.94384,
        heading = h, track = h, position = { lat = LAT0 + n * 1852 / 111320.0, lng = LON0 + e * 1852 / (111320.0 * math.cos(math.rad(LAT0))), alt = altFt / 3.28084 } }
end
local function picture(t)
    local u = { { category = 'NavyUnit', name = 'CVN_71', alive = 1, heading = math.rad(HDG), speed = 8, position = { lat = LAT0, lng = LON0, alt = 20 } } }
    local radial = (FB + 180) % 360
    -- the marshal stack: angels 6..11 at 21..26 nm on the radial, drifting along their racetrack
    for i = 0, 5 do
        local d = 21 + i + 2 * math.sin(t / 60 + i)
        u[#u + 1] = unit('Marshal 40' .. (i + 1), radial + 2 * math.cos(t / 60 + i), d, (6 + i) * 1000, FB + (i % 2) * 180)
    end
    u[#u + 1] = unit('Inbound 311', radial + 25, 45 - t * 0.05, 15000, radial + 205, 350)       -- checking in
    u[#u + 1] = unit('Platform 312', radial, 10 - t * 0.02, 1200, FB, 250)                       -- commenced
    u[#u + 1] = unit('Final 313', radial, 3 - (t * 0.04) % 2.5, 900, FB, 140)                     -- on the ball
    u[#u + 1] = unit('Deck 300', 0, 0.05, 60, HDG, 0, true)
    return u
end
local FAKE = { on = false, res = nil }
CG_FAKE_CLIENT = {
    socketAvailable = function() return true end,
    configure = function() return true end,
    start = function() FAKE.on = true end,
    stop = function() FAKE.on = false end,
    tick = function() if FAKE.on then FAKE.res = compute(picture(clock - 1000)) end end,
    active = function() return FAKE.on end,
    status = function() return { enabled = true, ok = FAKE.on, fails = 0, ageSecs = 0, units = 10, carrier = FAKE.res ~= nil } end,
    result = function() return FAKE.res end,
}
spit(SG .. 'Scripts\\Hooks\\carrier-gui-olympus-client.lua', 'return CG_FAKE_CLIENT\n')

-- ------------------------------------------------------------ fake DCS GUI
local WV                                    -- the one fake web view
local SENT = {}                             -- queryId -> list of answers
local function newWin()
    local w = { size = { 0, 0 }, vis = false, hot = {} }
    local mt = { __index = function(t, k) return function() end end }
    function w:setSize(a, b) self.size = { a, b } end
    function w:getSize() return self.size[1], self.size[2] end
    function w:setVisible(v) self.vis = v end
    function w:addHotKeyCallback(c, fn) self.hot[c] = fn end
    function w:insertWidget(x) self.child = x end
    function w:getPosition() return 200, 100 end
    return setmetatable(w, mt)
end
local Window = { new = function(x, y, w, h, t) local o = newWin(); o.size = { w, h }; o.title = t; return o end }
local WebViewWidget = { new = function(name, dir, page)
    local v = { name = name, dir = dir, page = page }
    function v:edQueryCallback(cb) self.cb = cb end
    function v:edQuerySuccess(q, s) SENT[q] = SENT[q] or {}; table.insert(SENT[q], s) end
    function v:edQueryFailure(q, c, m) SENT[q] = SENT[q] or {}; table.insert(SENT[q], 'FAIL ' .. c .. ' ' .. m) end
    function v:browserCreated(cb) self.created = cb end
    function v:onPageLoaded(cb) self.loaded = cb end
    function v:onMountFailed(cb) self.failed = cb end
    function v:cefLoadUrl(u) self.url = u end
    function v:setBounds(...) self.bounds = { ... } end
    function v:destroy() self.dead = true end
    WV = setmetatable(v, { __index = function() return function() end end })
    return WV
end }
local NETCALLS = {}
net = { dostring_in = function(state, code) NETCALLS[#NETCALLS + 1] = code; return '' end, get_server_id = function() return 0 end,
        send_chat = function() end, send_chat_to = function() end }
local handler
local mods = {
    lfs = { writedir = function() return SG end, attributes = function(p) local f = io.open(p, 'rb'); if f then f:close(); return { mode = 'file' } end end,
            mkdir = function() return true end },
    DCS = { getRealTime = function() return clock end, getModelTime = function() return clock - 900 end,
            getCurrentMission = function() return { mission = { start_time = 66600, date = { Year = 2026, Month = 12, Day = 20 } } } end,
            setUserCallbacks = function(h) handler = h end },
    DialogLoader = { spawnDialogFromFile = function()
        if arg[4] ~= 'silent' then error('web mode must not spawn the classic dialog') end
        CLASSIC = (CLASSIC or 0) + 1               -- a do-nothing classic dialog
        local stub; stub = setmetatable({}, { __index = function(t, k)
            if k:match('^[a-z][a-zA-Z0-9_]*$') and not k:match('^[sg]et') and not k:match('^add') then
                local w = setmetatable({}, { __index = function() return function() return '' end end }); rawset(t, k, w); return w
            end
            return function() return 0, 0 end end })
        return stub
    end },
    Skin = {}, dxgui = {}, Window = Window, WebViewWidget = WebViewWidget,
}
local realRequire = require
require = function(n) if mods[n] then return mods[n] end return realRequire(n) end

-- ------------------------------------------------------------ load the hook
assert(loadfile(ROOT .. 'Hooks\\carrier-gui-hook.lua'))()
assert(handler, 'the hook did not register its callbacks')
local function frames(n) for _ = 1, n do clock = clock + 1 / 30; handler.onSimulationFrame() end end
handler.onMissionLoadEnd()
frames(3)
assert(WV and WV.cb, 'no web view was made (web mode not chosen?)')
assert(WV.name == 'carriergui' and WV.page == 'index.html', 'mounted the wrong page')

if arg[4] == 'silent' then                        -- the page never answers
    frames(30 * 25)
    local saw = false
    for _, m in ipairs(LOG) do if m:find('using the classic panel', 1, true) then saw = true end end
    assert(saw and CLASSIC == 1, 'no fallback to the classic panel')
    assert(WV.dead, 'the web view was not taken down')
    for _, m in ipairs(LOG) do if m:find('web') then print('  log: ' .. m) end end
    print('OK: silent page -> classic panel after ' .. string.format('%.0f s', clock - 1000))
    return
end
-- ------------------------------------------------------------ play the page
local qn = 0
local function ask(req, persistent)
    qn = qn + 1
    WV.cb(qn, req, persistent)
    return qn, SENT[qn] and SENT[qn][#SENT[qn]]
end
local _, hello = ask('{"method":"hello","agent":"Mozilla/5.0 Chrome/119.0.6045.160"}', false)
assert(hello and hello:find('"ok":true'), 'hello: ' .. tostring(hello))
local uiQ, full0 = ask('{"method":"ui"}', true)
assert(full0 and full0:find('"kind":"full"'), 'no full picture')
local seq = { full0 }
local nFull = select(2, full0:gsub('%[%"', ''))
print(string.format('full picture: %d bytes', #full0))
local taken = { [uiQ] = 1 }                  -- answers of each ui query already in seq
local function drain()
    local list = SENT[uiQ]
    for i = (taken[uiQ] or 0) + 1, #list do seq[#seq + 1] = list[i] end
    taken[uiQ] = #list
end
local function click(name)
    local _, r = ask('{"method":"click","name":"' .. name .. '"}', false)
    assert(r == '{"ok":true}', name .. ': ' .. tostring(r))
end

-- log in (the fake Olympus), then visit each tab with traffic flying
ask('{"method":"edit","name":"edHost","text":"127.0.0.1"}', false)
ask('{"method":"edit","name":"edPort","text":"3000"}', false)
ask('{"method":"edit","name":"edPass","text":"x"}', false)
click('btnConnect')
ask('{"method":"key","combo":"ctrl+shift+c"}', false)      -- show the panel (the hook skips work while hidden)
frames(60); drain()
local function scene(tab, btn)
    if btn then click(btn) end
    frames(90); drain()
    local q, snap = ask('{"method":"ui"}', true)   -- a fresh full picture (the page reloading)
    uiQ = q; taken[q] = 1
    spit(OUT .. 'demo-' .. tab .. '.json', '[' .. snap .. ']')
    seq[#seq + 1] = snap
    print(string.format('%-9s %6d bytes, %d messages so far', tab, #snap, #seq))
end
scene('marshall')
scene('stack', 'btnTabStack')
scene('tower', 'btnTabTower')
scene('lso', 'btnTabLso')
scene('deckboss', 'btnTabDeckboss')
click('btnTabMarshall'); click('btnCaseM3')
scene('marshall3')
scene('lso3', 'btnTabLso')
click('lsoR1M')                                     -- swap the first jet's approach
scene('lso3swap')
scene('stack3', 'btnTabStack')
-- diffs-only stretch for check_seq: no fresh full picture until the end
local fromSeq = #seq
click('btnTabMarshall'); frames(120); drain()
click('btnTabLso'); frames(60); drain()
local q, snapEnd = ask('{"method":"ui"}', true)
local tail = {}
for i = fromSeq, #seq do tail[#tail + 1] = seq[i] end
tail[#tail + 1] = snapEnd
spit(OUT .. 'seq.json', '[' .. table.concat(tail, ',\n') .. ']')
local bytes = 0
for i = fromSeq + 1, #seq do bytes = bytes + #seq[i] end
print(string.format('diff stretch: %d diffs, %.1f KB in %.1f s of play', #seq - fromSeq, bytes / 1024, 180 / 30))

-- unknown widget / method are refused, hotkey forwards
local _, bad = ask('{"method":"click","name":"nope"}', false)
assert(bad:find('^FAIL 404'), 'unknown widget must be refused')
local _, bad2 = ask('{"method":"os.execute"}', false)
assert(bad2:find('^FAIL 400'), 'unknown method must be refused')
local _, mv = ask('{"method":"move","dx":12,"dy":-5}', false)
assert(mv == '{"ok":true}', 'move: ' .. tostring(mv))
-- the hook's own log, errors first
local errs = 0
for _, m in ipairs(LOG) do if m:find('fail') or m:find('ERR') then errs = errs + 1 end end
for _, m in ipairs(LOG) do if m:find('web') then print('  log: ' .. m) end end
print('log lines with "fail": ' .. errs)
print('OK')
