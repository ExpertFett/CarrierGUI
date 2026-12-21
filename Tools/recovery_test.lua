-- CarrierGUI recovery test, mission script v2.
-- Built into the test mission by Tools/gen_recovery_mission.py.
--
-- Everything is placed relative to the carrier AT THE MOMENT a player sits
-- down, so the picture is the same however long the server has been up (the
-- ship keeps steaming while it waits).  Traffic is cloned from the late
-- "TPL ..." groups in the mission, which are never activated themselves.
--
--   at once   a section at the initial (first trap under three minutes in)
--             3 flights on the overhead holding circle, 3,000 - 5,000 ft
--             2 flights in marshal, 21 / 22 nm astern, angels 6 / 7
--             3 flights inbound at 20 / 36 / 52 nm
--             a CAP section 45 nm out, the tanker overhead
--   then      a new flight born at 58 nm every four minutes (two in three go
--             straight to the ship, one in three holds in marshal first), for
--             as long as a player is there and fewer than eleven flights are up
--   +12 min   two jets start hot on the deck, to launch and come straight back
--             (on the first check they sat on deck while recoveries went on)
--
-- The overhead stack is the game's own: a flight sent to land while the
-- pattern is busy holds on the 5 nm circle at 3,000 ft and up, steps down as
-- the bottom flight commences, and commences in turn.  This script only feeds
-- it.  Marshal flights are held by the script and let in when the stack has
-- room.  A flight is removed five minutes after it has landed.
--
-- CASE III (CFG.case3, the night mission): no overhead stack.  A section is
-- on final 8 nm out at 1,200 ft, a single is at platform 16 nm out, four
-- flights hold in marshal at angels 6 - 9, and every later flight goes to
-- marshal.  One marshal flight is let in each time the approach has room.
--
-- Nobody in a slot for ten minutes: traffic stops.  The next player to sit
-- down gets a fresh picture.
local CFG = {}   --CFG--  (replaced by the generator)

local NM, FT, KT = 1852.0, 0.3048, 0.514444
local SHIP   = 'Mother'
local BIRTH  = CFG.birth or 240                    -- a new far flight this often...
local MAXUP  = CFG.maxUp or 11                     -- ...while fewer than this many flights are recovering
local IDLE   = 600
local DECK_STAY = 300                              -- a landed flight is removed after this long
local PORT, RING = 2.5, 2.5                        -- the game's holding circle: centre 2.5 nm to port, 5 nm across
local CASE3  = CFG.case3 and true or false
-- NIGHT (v3).  The game marshals every night arrival itself: it sends the jet to
-- its own holding on the final bearing astern and gives it an approach time some
-- minutes ahead, whatever the mission says.  So at night every flight simply gets
-- "land", the traffic runs from mission start (the first trap is a quarter of an
-- hour after the first check-in) and keeps running with nobody on the server.
local AUTO   = CFG.autostart or (CASE3 and 5) or nil
if CASE3 and not CFG.birth then BIRTH = 150 end
if CASE3 then DECK_STAY = 180 end                  -- at night a jet lands about every 75 s: clear the deck sooner
local ANGELS = { 6000, 7000, 8000, 9000, 10000, 11000, 12000, 13000, 14000 }  -- marshal: DME = angels + 15
local BEARINGS = { 150, 215, 110, 250, 180, 70, 290, 20, 330 }   -- relative to the bow
local BLOCKS = { 4, 2, 1, 5 }

local S = { run = 0, started = false, groups = {}, rec = {}, serial = 0, jets = 0, far = 0,
            mlevel = {}, held = {}, heldOrder = {}, seen = 0, born = 0, lastBirth = 0, launched = false }
local TPL = {}

local function log(t) env.info('[CarrierGUI test] ' .. t) end
local function say(t) trigger.action.outText('CarrierGUI test: ' .. t, 10) end

local function copy(t)
    if type(t) ~= 'table' then return t end
    local r = {}
    for k, v in pairs(t) do r[k] = copy(v) end
    return r
end

local function findTemplates()
    local n = 0
    for _, side in pairs(env.mission.coalition or {}) do
        for _, c in pairs(side.country or {}) do
            for _, g in pairs((c.plane and c.plane.group) or {}) do
                if type(g.name) == 'string' and g.name:sub(1, 4) == 'TPL ' then
                    TPL[g.name:sub(5)] = { g = g, country = c.id }
                    n = n + 1
                end
            end
        end
    end
    return n
end

-- The ship's position, heading and speed now.
local function frame()
    local u = Unit.getByName(SHIP)
    if not u or not u:isExist() then return nil end
    local p = u:getPosition()
    local h = math.atan2(p.x.z, p.x.x)
    local v = u:getVelocity()
    return { x = p.p.x, z = p.p.z, h = h, fx = math.cos(h), fz = math.sin(h),
             vx = v.x, vz = v.z, id = tonumber(u:getID()) }
end

-- A point <astern> nm behind and <stbd> nm to starboard of where the ship
-- will be <lead> seconds from now.
local function at(F, astern, stbd, lead)
    lead = lead or 0
    return F.x + F.vx * lead - astern * NM * F.fx - stbd * NM * F.fz,
           F.z + F.vz * lead - astern * NM * F.fz + stbd * NM * F.fx
end

-- A point <nm> from the ship on a bearing relative to the bow (clockwise).
local function pol(F, relBrg, nm, lead)
    local b = math.rad(relBrg)
    return at(F, -nm * math.cos(b), nm * math.sin(b), lead)
end

local function nextModex()
    local n = S.jets
    S.jets = n + 1
    return string.format('%d%02d', BLOCKS[math.floor(n / 12) % #BLOCKS + 1], n % 12 + 1)
end

local function later(dt, fn)
    local run = S.run
    timer.scheduleFunction(function()
        if run ~= S.run then return nil end
        local ok, err = pcall(fn)
        if not ok then log('ERROR ' .. tostring(err)) end
        return nil
    end, nil, timer.getTime() + math.max(dt, 0.1))
end

local function patchTasks(pt, o)
    local list = pt.task and pt.task.params and pt.task.params.tasks
    if not list then return end
    for _, t in pairs(list) do
        local orbit
        if t.id == 'ControlledTask' and t.params and t.params.task and t.params.task.id == 'Orbit' then
            orbit = t.params.task
            if o.flag then
                t.params.stopCondition = t.params.stopCondition or {}
                t.params.stopCondition.userFlag = o.flag
                t.params.stopCondition.userFlagValue = true
            end
        elseif t.id == 'Orbit' then
            orbit = t
        end
        if orbit and orbit.params then
            if o.alt then orbit.params.altitude = o.alt * FT end
            if o.kts then orbit.params.speed = o.kts * KT end
        end
    end
end

-- Clone a template.  pts = { { x, z, altFt, kts }, ... } for the template's
-- route points in order; the landing point (if any) is tied to the ship.
-- o.flag / o.alt / o.kts patch the orbit task, o.hdg the spawn heading,
-- o.modex fixes the side number, o.deck starts the group on the flight deck.
local function spawn(kind, label, n, pts, o)
    o = o or {}
    local T = TPL[kind]
    local F = frame()
    if not T or not F then log('cannot spawn ' .. label .. ': no template "' .. kind .. '" or no carrier'); return nil end
    local g = copy(T.g)
    S.serial = S.serial + 1
    g.name = string.format('%s %d', label, S.serial)
    g.groupId, g.lateActivation, g.start_time, g.uncontrolled, g.hidden = nil, false, 0, false, false

    local k = 0
    for i = 1, #g.route.points do
        local p = g.route.points[i]
        if p.type == 'Land' or (o.deck and i == 1) then
            p.x, p.y = F.x, F.z
            p.helipadId, p.linkUnit = F.id, F.id
        else
            k = k + 1
            local q = pts[k] or pts[#pts]
            p.x, p.y, p.alt, p.alt_type, p.speed = q[1], q[2], q[3] * FT, 'BARO', q[4] * KT
        end
        patchTasks(p, o)
    end

    local first = g.route.points[1]
    g.x, g.y = first.x, first.y
    local hdg = o.hdg
    if not hdg then
        local nx, ny = F.x, F.z
        if g.route.points[2] then nx, ny = g.route.points[2].x, g.route.points[2].y end
        hdg = math.atan2(ny - first.y, nx - first.x)
    end
    while #g.units > n do table.remove(g.units) end
    local names = {}
    for i, u in ipairs(g.units) do
        local mx = o.modex or nextModex()
        u.unitId = nil
        u.name = g.name .. ' ' .. mx          -- ends in the side number: that is what the panel shows
        u.onboard_num = mx
        if o.deck then
            u.x, u.y, u.alt, u.speed = F.x, F.z, 0, 0
            u.parking, u.parking_id = nil, nil
        else
            local back, right = 60 * (i - 1), 60 * (i - 1)
            u.x = first.x - back * math.cos(hdg) - right * math.sin(hdg)
            u.y = first.y - back * math.sin(hdg) + right * math.cos(hdg)
            u.alt, u.alt_type, u.speed = first.alt, 'BARO', first.speed
        end
        u.heading, u.psi = hdg, -hdg
        names[#names + 1] = mx
    end

    local ok, res = pcall(coalition.addGroup, T.country, Group.Category.AIRPLANE, g)
    if not ok or not res then log('ERROR spawning ' .. g.name .. ': ' .. tostring(res)); return nil end
    S.groups[#S.groups + 1] = g.name
    S.born = S.born + 1
    return g.name, table.concat(names, ', ')
end

local function recovering(name, flag, fromDeck)
    if name then S.rec[#S.rec + 1] = { name = name, flag = flag, fromDeck = fromDeck } end
end

-- Straight to the ship: the game stacks it overhead if the pattern is busy.
local function toShip(F, sx, sz, n, startAlt, label)
    local d = math.sqrt((sx - F.x) ^ 2 + (sz - F.z) ^ 2) / NM
    local name, mx
    if d > 14 and not CASE3 then
        -- stay high until 12 nm, so the far scope shows a believable height
        local k = 12 / d
        local gx, gz = F.x + (sx - F.x) * k, F.z + (sz - F.z) * k
        name, mx = spawn('Via', label or 'Inbound', n, { { sx, sz, startAlt, 400 }, { gx, gz, math.min(startAlt, 10000), 400 } }, {})
    else
        name, mx = spawn('Direct', label or 'Inbound', n, { { sx, sz, startAlt, d > 14 and 400 or 250 } }, {})
    end
    recovering(name)
    if name then log(string.format('%s (%s): %.0f nm out at %d ft, straight to the ship', name, mx, d, startAlt)) end
    return name
end

-- Holds in marshal on the final bearing astern (DME = angels + 15) until let in.
local function toMarshal(F, sx, sz, n, startAlt)
    local alt
    for _, a in ipairs(ANGELS) do if not S.mlevel[a] then alt = a; break end end
    alt = alt or ANGELS[#ANGELS]
    local dme = alt / 1000 + 15
    local flag = tostring(9000 + S.serial + 1)
    local ax, az = pol(F, 171, dme, 300)          -- the ship will be 1.2 nm further on by mid-hold
    local bx, bz = pol(F, 171, dme + 8, 300)
    local ix, iz, ialt, ikts = at(F, 10, 0.5, 900)
    ialt, ikts = 5000, 300
    if CASE3 then ix, iz = pol(F, 171, 12, 900); ialt, ikts = 1200, 250 end   -- 12 nm on the final bearing
    local d = math.sqrt((sx - ax) ^ 2 + (sz - az) ^ 2) / NM
    local name, mx = spawn('Marshal', 'Marshal', n,
        { { sx, sz, startAlt or alt, d > 8 and 400 or 250 }, { ax, az, alt, d > 8 and 400 or 250 },
          { bx, bz, alt, 250 }, { ix, iz, ialt, ikts } },
        { flag = flag, alt = alt, kts = 250 })
    if not name then return nil end
    recovering(name, flag)
    S.mlevel[alt] = flag
    S.held[flag] = { text = string.format('%s (%s), marshal angels %d,', name, mx, alt / 1000), alt = alt,
                     since = timer.getTime() + d / 400 * 3600 }
    S.heldOrder[#S.heldOrder + 1] = flag
    log(string.format('%s (%s): %.0f nm from marshal, holds at angels %d, %d nm astern', name, mx, d, alt / 1000, dme))
    return name
end

local function letIn(flag)
    local h = S.held[flag]
    if not h then return end
    trigger.action.setUserFlag(flag, true)
    S.held[flag] = nil
    S.mlevel[h.alt] = nil
    for i, f in ipairs(S.heldOrder) do if f == flag then table.remove(S.heldOrder, i); break end end
    say(h.text .. ' cleared in from marshal')
    log(h.text .. ' cleared in from marshal')
end

-- Who is where, among the flights that are coming aboard.
local function census()
    local F = frame()
    if not F then return nil end
    local now = timer.getTime()
    local c = { stack = 0, inb = 0, mar = 0, pat = 0, deck = 0 }
    for i = #S.rec, 1, -1 do
        local r = S.rec[i]
        local g = Group.getByName(r.name)
        if not g or not g:isExist() then
            table.remove(S.rec, i)
        else
            local air, near, low = 0, 1e9, false
            for _, u in ipairs(g:getUnits() or {}) do
                if u:isExist() and u:inAir() then
                    air = air + 1
                    local p = u:getPoint()
                    local nm = math.sqrt((p.x - F.x) ^ 2 + (p.z - F.z) ^ 2) / NM
                    if nm < near then near, low = nm, (p.y / FT <= 1600) end
                end
            end
            if air == 0 and r.fromDeck and not r.flown then
                c.deck = c.deck + 1            -- started on the deck and has not launched yet
            elseif air == 0 then
                r.down = r.down or now
                c.deck = c.deck + 1
                if now - r.down > DECK_STAY then
                    pcall(g.destroy, g)
                    table.remove(S.rec, i)
                end
            else
                r.down, r.flown = nil, true
                if r.flag and S.held[r.flag] then c.mar = c.mar + 1
                elseif near > 8 then c.inb = c.inb + 1
                elseif low then c.pat = c.pat + 1
                else c.stack = c.stack + 1 end
            end
        end
    end
    return c
end

-- busy = the stack is already deep: the new flight goes to marshal instead.
local function birth(busy)
    local F = frame()
    if not F then return end
    S.far = S.far + 1
    S.lastBirth = timer.getTime()
    local b = BEARINGS[(S.far - 1) % #BEARINGS + 1]
    local n = (S.far % 2 == 1) and 2 or 1
    local sx, sz = pol(F, b, 58)
    if (not CASE3) and (S.far % 3 == 0 or busy) then
        toMarshal(F, sx, sz, n, 18000)
    else
        toShip(F, sx, sz, n, 18000)
    end
end

local function control()
    later(30, control)                 -- first, so one bad pass cannot stop the traffic
    local c = census()
    if c then
        local now = timer.getTime()
        S.count = c
        -- marshal: the longest-held flight comes in when the stack has room; after 15
        -- minutes it comes in unless the stack is deep
        local flag = S.heldOrder[1]
        local h = flag and S.held[flag]
        local coming = c.stack + c.inb
        if CASE3 then
            -- nothing to let in: the game holds and pushes them itself
        elseif h and now - h.since >= 180 and (coming <= 2 or (now - h.since >= 900 and coming <= 4)) then
            letIn(flag)
        end
        if coming + c.mar + c.pat < MAXUP and now - S.lastBirth >= BIRTH then birth(coming >= 4) end
    end
end

-- Two jets start on the flight deck, take off and come straight back.  A late
-- group in the mission, so once per mission run.
local function launch()
    if S.launched then return end
    local g = Group.getByName('Launch')
    if not g then log('no "Launch" group in the mission'); return end
    S.launched = true
    trigger.action.activateGroup(g)
    recovering('Launch', nil, true)
    S.groups[#S.groups + 1] = 'Launch'
    say('Launch (601, 602) starting on the deck')
    log('Launch (601, 602) starting on the deck')
end

local function seed()
    local F = frame()
    if not F then log('ERROR carrier "' .. SHIP .. '" not found: nothing spawned'); return end
    local now = timer.getTime()
    S.t0, S.rec, S.mlevel, S.held, S.heldOrder, S.far, S.lastBirth = now, {}, {}, {}, {}, 0, now

    if CASE3 then
        -- where the game will hold them anyway: four flights 21 - 24 nm astern on the
        -- final bearing at angels 6 - 9, three more on the way in
        for i = 1, 4 do
            local sx, sz = pol(F, 171, 20 + i)
            toShip(F, sx, sz, (i % 2 == 1) and 2 or 1, 5000 + i * 1000, 'Marshal')
        end
        for _, f in ipairs({ { 200, 30, 1, 14000 }, { 135, 42, 2, 16000 }, { 255, 54, 1, 18000 } }) do
            local sx, sz = pol(F, f[1], f[2])
            toShip(F, sx, sz, f[3], f[4])
        end
    else
        -- at the initial: breaks in about 40 s, first trap under 3 min in
        local x, z = at(F, 3.5, 0.15)
        local name, mx = spawn('Direct', 'Wave', 2, { { x, z, 800, 350 } }, { hdg = F.h })
        recovering(name)
        if name then log(name .. ' (' .. mx .. '): at the initial, 3.5 nm astern, 800 ft') end

        -- on the holding circle, flying it left-handed, one flight per 1,000 ft
        for i = 1, 3 do
            local phi = math.rad(90 - (i - 1) * 120)
            local sx, sz = at(F, -RING * math.cos(phi), -PORT + RING * math.sin(phi))
            local hx = math.sin(phi) * F.fx + math.cos(phi) * F.fz
            local hz = math.sin(phi) * F.fz - math.cos(phi) * F.fx
            local alt = 2000 + i * 1000
            local n = (i % 2 == 1) and 2 or 1
            local sname, smx = spawn('Direct', 'Stack', n, { { sx, sz, alt, 250 } }, { hdg = math.atan2(hz, hx) })
            recovering(sname)
            if sname then log(string.format('%s (%s): on the holding circle at %d ft', sname, smx, alt)) end
        end

        -- marshal, already holding
        for i = 1, 2 do
            local sx, sz = pol(F, 171, 21 + i)
            toMarshal(F, sx, sz, (i == 1) and 2 or 1)
        end

        -- inbound, spread over the CCZ
        for _, f in ipairs({ { 200, 20, 1, 9000 }, { 135, 36, 2, 14000 }, { 255, 52, 1, 18000 } }) do
            local sx, sz = pol(F, f[1], f[2])
            toShip(F, sx, sz, f[3], f[4])
        end

    end

    -- CAP 45 nm ahead to port, tanker overhead (both drift astern as the ship steams on)
    local c1x, c1z = pol(F, 320, 45)
    local c2x, c2z = pol(F, 320, 55)
    spawn('Station', 'CAP', 2, { { c1x, c1z, 24000, 300 }, { c2x, c2z, 24000, 300 } }, { alt = 24000, kts = 300 })
    local t1x, t1z = at(F, 2, 4)
    local t2x, t2z = at(F, -18, 4)
    spawn('Tanker', 'Texaco', 1, { { t1x, t1z, 6000, 220 }, { t2x, t2z, 6000, 220 } }, { alt = 6000, kts = 220, modex = '700' })

    later(30, control)
    -- by day two jets launch 12 minutes in; at night the deck is left clear for the
    -- recovery (one jet a minute comes down the approach): F10 menu only
    if CFG.launchAt or not CASE3 then later(CFG.launchAt or 720, launch) end
    if CASE3 then
        say('night traffic running: 4 flights in marshal, 3 inbound to 54 nm, a new one every ' .. BIRTH .. ' s')
    else
        say('picture laid out: section at the initial, 3 in the stack, 2 in marshal, 3 inbound to 52 nm')
    end
end

local function clear()
    S.run = S.run + 1
    for _, n in ipairs(S.groups) do
        local g = Group.getByName(n)
        if g and g:isExist() then pcall(g.destroy, g) end
    end
    S.groups = {}
end

local function start(why)
    clear()
    S.started = true
    S.seen = timer.getTime()
    log('laying out the picture (' .. why .. ')')
    local ok, err = pcall(seed)
    if not ok then log('ERROR ' .. tostring(err)) end
end

-- Where everybody is, in the ship's frame.
local function picture(full)
    local F = frame()
    if not F then return end
    local c = { far = 0, inb = 0, hold = 0, low = 0, deck = 0 }
    local rows = {}
    for _, g in ipairs(coalition.getGroups(coalition.side.BLUE, Group.Category.AIRPLANE) or {}) do
        for _, u in ipairs(g:getUnits() or {}) do
            if u:isExist() and u:isActive() then
                local p = u:getPoint()
                local dx, dz = p.x - F.x, p.z - F.z
                local ahead = (dx * F.fx + dz * F.fz) / NM
                local stbd = (-dx * F.fz + dz * F.fx) / NM
                local nm = math.sqrt(ahead * ahead + stbd * stbd)
                local alt = p.y / FT
                if not u:inAir() then c.deck = c.deck + 1
                elseif nm > 25 then c.far = c.far + 1
                elseif nm > 8 then c.inb = c.inb + 1
                elseif alt <= 1600 then c.low = c.low + 1
                else c.hold = c.hold + 1 end
                rows[#rows + 1] = string.format('%s a%.1f s%.1f %d', u:getName(), -ahead, stbd, alt)
            end
        end
    end
    log(string.format('picture +%d s: %d beyond 25 nm, %d at 8-25 nm, %d holding inside 8 nm, %d low inside 8 nm, %d on deck',
        timer.getTime() - (S.t0 or 0), c.far, c.inb, c.hold, c.low, c.deck))
    if S.count then
        log(string.format('  recovering: %d in the pattern, %d in the stack, %d inbound, %d in marshal, %d landed',
            S.count.pat, S.count.stack, S.count.inb, S.count.mar, S.count.deck))
    end
    if full then
        for i = 1, #rows, 5 do
            log('  at ' .. table.concat(rows, ' | ', i, math.min(i + 4, #rows)))
        end
    end
end

-- A player in an LSO / Air Boss station is not a unit, so coalition.getPlayers
-- misses them.  Also ask the network layer, and the CarrierGUI server hook's
-- "carriergui_seated" flag.
local function seatedPlayers()
    local ok, players = pcall(coalition.getPlayers, coalition.side.BLUE)
    if ok and players and #players > 0 then return #players, 'aircraft' end
    local n = 0
    pcall(function()
        for _, pid in ipairs(net.get_player_list() or {}) do
            local slot = net.get_player_info(pid, 'slot')
            local side = net.get_player_info(pid, 'side')
            if slot ~= nil and tostring(slot) ~= '' and side ~= 0 then n = n + 1 end
        end
    end)
    if n > 0 then return n, 'slot list' end
    local okF, v = pcall(trigger.misc.getUserFlag, 'carriergui_seated')
    if okF and type(v) == 'number' and v > 0 then return v, 'server hook' end
    return 0, 'nobody'
end

local nTpl = findTemplates()
local waited = 0
timer.scheduleFunction(function(_, t)
    local ok, err = pcall(function()
        local now = timer.getTime()
        local n, how = seatedPlayers()
        if n > 0 then
            if not S.started then start(n .. ' player(s) in a slot, seen by: ' .. how) end
            S.seen = now
        elseif S.started and not AUTO and now - S.seen > IDLE then
            S.started = false
            S.run = S.run + 1
            log('nobody in a slot for 10 minutes: traffic stopped; the next player gets a fresh picture')
        end
        if AUTO and not S.started and now >= AUTO then start(CFG.autostart and 'autostart' or 'night: traffic runs from mission start') end
        if not S.started then
            waited = waited + 2
            if waited % 120 == 0 then log('still waiting for a player in a slot') end
        elseif math.floor(now) % (CFG.debug and 20 or 60) < 2 then
            picture(CFG.debug)
        end
    end)
    if not ok then log('ERROR ' .. tostring(err)) end
    return t + 2
end, nil, timer.getTime() + 2)

local root = missionCommands.addSubMenu('CarrierGUI test')
missionCommands.addCommand('Lay out a fresh picture now', root, function() start('F10 menu') end)
missionCommands.addCommand('Clear every marshal flight in now', root, function()
    for i = #S.heldOrder, 1, -1 do letIn(S.heldOrder[i]) end
end)
missionCommands.addCommand('Launch two jets from the deck', root, function() pcall(launch) end)

log(string.format('v3 armed (%s): %d templates, a new flight every %d s up to %d; %s',
    CASE3 and 'CASE III, night' or 'CASE I, day', nTpl, BIRTH, MAXUP,
    AUTO and 'traffic starts by itself' or 'waiting for a player in a slot'))
