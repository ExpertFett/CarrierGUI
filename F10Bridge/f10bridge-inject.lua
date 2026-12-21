-- BEGIN CARRIERGUI_F10_BRIDGE_v2
-- CarrierGUI: lets the CarrierGUI panel press items of the F10 "Other" menu.
-- The panel's hook runs in a different Lua state and cannot reach this module,
-- so the two talk through small files in Saved Games\DCS:
--   carriergui_f10boot.txt  we write once at load (and on every cockpit entry): what this Lua state offers
--   carriergui_f10menu.txt  we write: "CARRIERGUI_F10 <os.time> <count> <tick sources>" + one leaf path per line
--   carriergui_f10cmd.txt   the panel writes: "<id>\n<leaf path>\n"
--   carriergui_f10ack.txt   we write: "<id>\n<ok | notfound | refused | error ...>\n"
-- Only mission (F10 "Other") commands are ever pressed; radio messages are refused.
-- v1 relied on one frame callback and never ran in-game, without saying why.
-- v2 is driven three ways (GUI frame callback, sim timer, the radio menu's own
-- calls) and reports which of them work.
-- Everything is pcall-wrapped: if anything here fails the radio menu is unaffected.
do
  local ok_, err_ = base.pcall(function()
    local io, os, lfs = base.io, base.os, base.lfs
    local type, tostring, pcall = base.type, base.tostring, base.pcall

    local function logLine(msg)
      pcall(function()
        local lg = base.log
        if lg and lg.write and lg.INFO then lg.write('CarrierGUI-F10', lg.INFO, msg)
        elseif lg and lg.info then lg.info('CarrierGUI-F10: ' .. msg) end
      end)
    end

    local dir
    pcall(function() dir = lfs.writedir() end)
    local have = 'io=' .. type(io) .. ' os=' .. type(os) .. ' lfs=' .. type(lfs) .. ' log=' .. type(base.log)
      .. ' timer=' .. type(base.timer) .. ' world=' .. type(base.world) .. ' writedir=' .. type(dir)
    logLine('bridge v2 loading: ' .. have)
    if not (io and os and dir) then
      logLine('cannot run here: file access or the Saved Games path is missing')
      return
    end

    local SEP = ' > '
    local clock = os.clock or os.time
    local src = { gui = 0, timer = 0, call = 0 }
    local inits, guiState, timerState = 0, 'not tried', 'not tried'
    local wrapped = {}
    local lastSig, lastWrite, lastPoll, lastList, lastId, lastTimer = nil, -10, -10, -10, nil, -10
    local dirty = false

    local function writeFile(name, text)
      local f = io.open(dir .. name, 'w')
      if not f then return false end
      f:write(text)
      f:close()
      return true
    end

    local function writeBoot(note)
      return writeFile('carriergui_f10boot.txt', 'CARRIERGUI_F10_BOOT v2 ' .. os.time() .. '\n'
        .. have .. '\n'
        .. 'gui callback: ' .. guiState .. '\n'
        .. 'sim timer: ' .. timerState .. '\n'
        .. 'wrapped: ' .. base.table.concat(wrapped, ' ') .. '\n'
        .. 'cockpit entries: ' .. inits .. '\n'
        .. 'ticks: gui=' .. src.gui .. ' timer=' .. src.timer .. ' call=' .. src.call .. '\n'
        .. (note and (note .. '\n') or ''))
    end

    local function leaves()
      local out, map = {}, {}
      local function walk(menu, path, depth)
        if type(menu) ~= 'table' or type(menu.items) ~= 'table' or depth > 12 then return end
        for _, item in base.pairs(menu.items) do
          if type(item) == 'table' and item.name ~= nil then
            local name = base.string.gsub(tostring(item.name), '[\r\n]+', ' ')
            local p = (path ~= '' and (path .. SEP) or '') .. name
            if type(item.submenu) == 'table' then
              walk(item.submenu, p, depth + 1)
            elseif type(item.command) == 'table' and map[p] == nil then
              out[#out + 1] = p
              map[p] = item
            end
          end
        end
      end
      local root = data and data.menuOther
      if type(root) == 'table' then walk(root.submenu, '', 1) end
      base.table.sort(out)
      return out, map
    end

    local function tick(source)
      src[source] = (src[source] or 0) + 1
      local now = clock()
      if now - lastPoll < 0.2 then return end
      lastPoll = now
      -- 1. a command from the panel
      local f = io.open(dir .. 'carriergui_f10cmd.txt', 'r')
      if f then
        local id = f:read('*l')
        local path = f:read('*l')
        f:close()
        os.remove(dir .. 'carriergui_f10cmd.txt')
        if id and path and id ~= lastId then
          lastId = id
          path = base.string.gsub(path, '[\r\n]+$', '')
          local _, map = leaves()
          local item = map[path]
          local res
          if not item then
            res = 'notfound'
          elseif item.command.actionIndex == nil then
            res = 'refused'            -- not a mission command (never send radio calls)
          else
            local ok, e = pcall(function() item.command:perform({}) end)
            res = ok and 'ok' or ('error ' .. tostring(e))
          end
          writeFile('carriergui_f10ack.txt', id .. '\n' .. res .. '\n')
        end
      end
      -- 2. menu listing + heartbeat (about once a second, at once after a menu change)
      if dirty or now - lastList >= 1 then
        lastList, dirty = now, false
        local list = leaves()
        local sig = base.table.concat(list, '\n')
        if sig ~= lastSig or now - lastWrite >= 2 then
          lastSig, lastWrite = sig, now
          writeFile('carriergui_f10menu.txt', 'CARRIERGUI_F10 ' .. os.time() .. ' ' .. #list
            .. ' gui=' .. src.gui .. ' timer=' .. src.timer .. ' call=' .. src.call .. ' init=' .. inits .. '\n'
            .. sig .. '\n')
        end
      end
    end

    -- source 1: the GUI frame callback
    do
      local ok, e = pcall(function()
        base.require('dxgui').AddUpdateCallback(function() pcall(tick, 'gui') end)
      end)
      guiState = ok and 'registered' or ('failed: ' .. tostring(e))
    end

    -- source 2: the simulation timer (the same one the radio menu uses to hide its tab bar).
    -- Each arm starts a new chain and retires the old one.
    local timerGen, lastArm = 0, -10
    local function armTimer()
      lastArm = clock()
      local ok, e = pcall(function()
        local tm = base.timer
        timerGen = timerGen + 1
        local gen = timerGen
        local step
        step = function()
          if gen ~= timerGen then return nil end
          lastTimer = clock()
          pcall(tick, 'timer')
          pcall(function() tm.scheduleFunction(step, nil, tm.getTime() + 0.25) end)
          return nil
        end
        tm.scheduleFunction(step, nil, tm.getTime() + 0.25)
      end)
      timerState = ok and ('armed x' .. timerGen) or ('failed: ' .. tostring(e))
      return ok
    end
    armTimer()

    -- source 3: the radio menu's own calls.  Wrapping never changes what the
    -- original does or returns; our part runs after it, inside pcall.
    local M = base.getfenv(1)
    local function pack(...) return { n = base.select('#', ...), ... } end
    local function after(name)
      if name == 'initialize' then
        inits = inits + 1
        armTimer()
        writeBoot('cockpit entry ' .. inits)
        logLine('cockpit entry ' .. inits .. ': sim timer ' .. timerState .. ', ticks gui=' .. src.gui
          .. ' timer=' .. src.timer .. ' call=' .. src.call)
      elseif clock() - lastTimer > 3 and clock() - lastArm > 3 then
        armTimer()                     -- the chain died (mission change): start it again
      end
      dirty = true
      tick('call')
    end
    for _, name in base.ipairs({ 'initialize', 'release', 'setUnit', 'setShowMenu', 'updateSelfMenu',
        'addOtherCommand', 'addOtherSubmenu', 'removeOtherMenuItem', 'clearOtherMenu',
        'addSomeCommand', 'addSomeSubmenu', 'removeSomeMenuItem', 'clearSomeMenu',
        'onMsgStart', 'onMsgFinish', 'onMsgEvent' }) do
      local orig = base.rawget(M, name)
      if type(orig) == 'function' then
        M[name] = function(...)
          local r = pack(orig(...))
          pcall(after, name)
          return base.unpack(r, 1, r.n)
        end
        wrapped[#wrapped + 1] = name
      end
    end

    local wrote = writeBoot('loaded')
    logLine('bridge v2 loaded: gui callback ' .. guiState .. ', sim timer ' .. timerState .. ', wrapped '
      .. #wrapped .. ' menu calls, boot file ' .. (wrote and 'written' or 'NOT writable'))
    -- test hook for the offline harness (never set inside DCS)
    if base.__CARRIERGUI_F10_TEST then base.__CARRIERGUI_F10_TEST(tick, M) end
  end)
  if not ok_ then
    base.pcall(function()
      local lg = base.log
      if lg and lg.write and lg.ERROR then lg.write('CarrierGUI-F10', lg.ERROR, 'bridge failed to start: ' .. base.tostring(err_)) end
    end)
  end
end
-- END CARRIERGUI_F10_BRIDGE_v2
