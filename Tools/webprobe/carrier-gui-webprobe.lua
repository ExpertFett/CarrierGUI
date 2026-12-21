-- carrier-gui-webprobe.lua  (CarrierGUI, 2026-12-20)
-- A one-off test hook for the Chromium rebuild.  It answers, in dcs.log:
--   1. can a hook show a web page that lives in Saved Games (not in the game install)?
--   2. which way of loading works: a mounted folder, a tiny local web server in this
--      hook, or a file:// address?
--   3. how fast can Lua push data to the page, and how smooth does the page draw?
--   4. does DCS's own frame time change while the page is open?
--
-- It runs by itself 8 s into every mission (single player is fine), shows an 800 x 600
-- window for about 30 s, then closes it.  It changes nothing else.  Remove the file
-- (Scripts\Hooks\carrier-gui-webprobe.lua) when the test is done.
--
-- Everything it finds is in Saved Games\DCS\Logs\dcs.log, lines "CarrierGUI-WebProbe".

local base = _G

local function probe()
    package.path = package.path .. ';.\\LuaSocket\\?.lua;.\\Scripts\\?.lua;.\\Scripts\\UI\\?.lua;'
    local require = base.require
    local lfs = require('lfs')
    local DCS = require('DCS')
    local log = base.log

    local function L(m) log.write('CarrierGUI-WebProbe', log.INFO, tostring(m)) end
    local function E(m) log.write('CarrierGUI-WebProbe', log.ERROR, tostring(m)) end

    local okW, Window = base.pcall(require, 'Window')
    local okV, WebViewWidget = base.pcall(require, 'WebViewWidget')
    if not okW or not okV then
        E('no Window / WebViewWidget in this Lua state: ' .. tostring(Window) .. ' / ' .. tostring(WebViewWidget))
        return
    end
    local okS, socket = base.pcall(require, 'socket')
    if not okS then socket = nil end

    local W, H = 800, 600
    local PORT = 47411
    local WEBDIR = lfs.writedir() .. 'CarrierGUI\\webprobe\\'
    local function now() return DCS.getRealTime() end

    -- ------------------------------------------------------------ tiny JSON out
    local function enc(v)
        local t = base.type(v)
        if t == 'number' then return (v ~= v or v == math.huge or v == -math.huge) and 'null' or string.format('%.6g', v) end
        if t == 'boolean' then return v and 'true' or 'false' end
        if t == 'string' then
            return '"' .. v:gsub('[%c"\\]', function(c)
                local m = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
                return m[c] or string.format('\\u%04x', c:byte())
            end) .. '"'
        end
        if t == 'table' then
            if #v > 0 or next(v) == nil then
                local o = {}
                for i = 1, #v do o[i] = enc(v[i]) end
                return '[' .. table.concat(o, ',') .. ']'
            end
            local o = {}
            for k, x in base.pairs(v) do o[#o + 1] = enc(base.tostring(k)) .. ':' .. enc(x) end
            return '{' .. table.concat(o, ',') .. '}'
        end
        return 'null'
    end

    -- --------------------------------------------- a tiny local web server (way B)
    local server, clients = nil, {}
    local MIME = { html = 'text/html; charset=utf-8', js = 'text/javascript', css = 'text/css', png = 'image/png', svg = 'image/svg+xml' }
    local function serveStart()
        if server or not socket then return server ~= nil end
        local s, err = socket.bind('127.0.0.1', PORT)
        if not s then E('local web server: bind ' .. PORT .. ' failed: ' .. tostring(err)); return false end
        s:settimeout(0)
        server = s
        L('local web server listening on 127.0.0.1:' .. PORT)
        return true
    end
    local function serveStop()
        if server then base.pcall(function() server:close() end) end
        server = nil
        for _, c in base.ipairs(clients) do base.pcall(function() c:close() end) end
        clients = {}
    end
    local function servePoll()
        if not server then return end
        local c = server:accept()
        if c then c:settimeout(0.02); clients[#clients + 1] = c end
        for i = #clients, 1, -1 do
            local c2 = clients[i]
            local line, err = c2:receive('*l')
            if line then
                local path = line:match('^GET%s+(%S+)') or '/'
                repeat local h = c2:receive('*l') until not h or h == ''
                path = path:gsub('%?.*$', '')
                if path == '/' then path = '/index.html' end
                local file = path:gsub('^/', ''):gsub('%.%.', '')
                local f = base.io.open(WEBDIR .. file:gsub('/', '\\'), 'rb')
                if f then
                    local body = f:read('*a'); f:close()
                    local ext = file:match('%.(%w+)$') or 'html'
                    c2:send('HTTP/1.1 200 OK\r\nContent-Type: ' .. (MIME[ext] or 'application/octet-stream') ..
                            '\r\nContent-Length: ' .. #body .. '\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n' .. body)
                else
                    c2:send('HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                end
                c2:close(); table.remove(clients, i)
            elseif err ~= 'timeout' then
                c2:close(); table.remove(clients, i)
            end
        end
    end

    -- ------------------------------------------------------------ the test
    local P = {}            -- state of the current run
    local frames = {}       -- frame-time samples per phase
    local function sample(phase, dt)
        local f = frames[phase] or { n = 0, sum = 0, max = 0, over = 0 }
        frames[phase] = f
        f.n = f.n + 1; f.sum = f.sum + dt
        if dt > f.max then f.max = dt end
        if dt > 1 / 30 then f.over = f.over + 1 end
    end
    local function frameReport(phase)
        local f = frames[phase]
        if not f or f.n == 0 then return phase .. ': no frames' end
        return string.format('%s: %d frames, mean %.1f ms (%.0f fps), worst %.1f ms, %d over 33 ms',
            phase, f.n, f.sum / f.n * 1000, f.n / f.sum, f.max * 1000, f.over)
    end

    local WAYS = {
        { id = 'A-mount', desc = 'mounted folder in Saved Games (backslashes)' },
        { id = 'A2-mount', desc = 'mounted folder in Saved Games (forward slashes)' },
        { id = 'B-http', desc = 'tiny web server in this hook, http://127.0.0.1:' .. PORT },
        { id = 'C-file', desc = 'file:// address' },
    }

    local function closeWindow()
        -- never from inside a web view callback: the frame loop calls this
        if P.wv then base.pcall(function() P.wv:destroy() end) end
        if P.win then base.pcall(function() P.win:setHasCursor(false) end); base.pcall(function() P.win:close() end) end
        P.wv, P.win = nil, nil
    end

    local function onQuery(queryId, jsonRequest, persistent)
        local method = base.tostring(jsonRequest):match('"method"%s*:%s*"([^"]+)"') or '?'
        P.queries = (P.queries or 0) + 1
        if method == 'hello' then
            P.hello = now()
            L(string.format('way %s: the page answered (%.2f s after the window opened): %s', P.way.id, P.hello - P.t0, jsonRequest))
            P.wv:edQuerySuccess(queryId, enc({ ok = true, lua = now(), way = P.way.id }))
        elseif method == 'ping' then
            P.wv:edQuerySuccess(queryId, enc({ lua = now() }))
        elseif method == 'state' then
            P.stateId = queryId               -- persistent: answered again every frame
            L('page subscribed to the data stream (persistent=' .. base.tostring(persistent) .. ')')
        elseif method == 'click' then
            L('click from the page: ' .. jsonRequest)
            P.wv:edQuerySuccess(queryId, enc({ ok = true }))
        elseif method == 'report' then
            L('PAGE REPORT: ' .. jsonRequest)
            P.report = true
            P.wv:edQuerySuccess(queryId, enc({ ok = true }))
        else
            P.wv:edQueryFailure(queryId, 404, 'unknown method ' .. method)
        end
        return true
    end

    local function openWay(i)
        P.way = WAYS[i]; P.wayIdx = i
        P.t0 = now(); P.hello = nil; P.loaded = nil; P.failed = nil; P.stateId = nil; P.seq = 0
        local ok, err = base.pcall(function()
            local x, y = 60, 60
            P.win = Window.new(x, y, W, H, 'CarrierGUI web test - ' .. P.way.id)
            P.win:setVisible(true)
            P.win:setBounds(x, y, W, H)
            local id = P.way.id
            local wv
            if id == 'A-mount' then
                wv = WebViewWidget.new('carrierguiprobe', WEBDIR, 'index.html')
            elseif id == 'A2-mount' then
                wv = WebViewWidget.new('carrierguiprobe2', (WEBDIR:gsub('\\', '/')), 'index.html')
            else
                wv = WebViewWidget.new()
                local url = (id == 'B-http') and ('http://127.0.0.1:' .. PORT .. '/index.html?way=B')
                            or ('file:///' .. (WEBDIR:gsub('\\', '/')) .. 'index.html?way=C')
                if id == 'B-http' then serveStart() end
                wv:browserCreated(function()
                    L('way ' .. id .. ': browser created, loading ' .. url:gsub('Users/[^/]+', 'Users/<user>'))
                    wv:cefLoadUrl(url)
                end)
            end
            P.wv = wv
            wv:setBounds(0, 0, W, H)
            wv:onPageLoaded(function() P.loaded = now(); L(string.format('way %s: page loaded event (%.2f s)', id, P.loaded - P.t0)) end)
            wv:onMountFailed(function() P.failed = now(); E('way ' .. id .. ': MOUNT FAILED') end)
            wv:edQueryCallback(onQuery)
            base.pcall(function() wv:edQueryCancelCallback(function(qid) if qid == P.stateId then P.stateId = nil end; L('query cancelled ' .. base.tostring(qid)) end) end)
            P.win:insertWidget(wv)
            P.win:setHasCursor(true)
        end)
        if ok then L('way ' .. P.way.id .. ' (' .. P.way.desc .. '): window opened')
        else E('way ' .. P.way.id .. ': could not open: ' .. base.tostring(err)); P.failed = now() end
    end

    local cb = {}
    local lastT, started, running, done = nil, nil, false, false
    local nextAt

    function cb.onSimulationStart()
        started = now(); done = false; running = false; frames = {}; nextAt = nil; P = {}
        L('mission started; the web test opens in 8 s (DCS ' .. base.tostring(base.__DCS_VERSION__ or '?') .. ')')
    end

    function cb.onSimulationFrame()
        local t = now()
        local dt = lastT and (t - lastT) or nil
        lastT = t
        base.pcall(servePoll)
        if not started or done then return end
        if dt and dt < 1 then sample(running and 'open' or (P.closedAt and 'after' or 'before'), dt) end

        if not running and not P.closedAt and t - started >= 8 then
            running = true
            openWay(1)
            return
        end
        if running then
            -- stream: one message a frame, up to ~60 a second
            if P.stateId and P.wv and (not P.lastPush or t - P.lastPush >= 1 / 60) then
                P.lastPush = t; P.seq = P.seq + 1
                base.pcall(function()
                    P.wv:edQuerySuccess(P.stateId, string.format('{"seq":%d,"lua":%.4f,"brg":%.2f}', P.seq, t, (t * 36) % 360))
                end)
            end
            local age = t - P.t0
            local giveUp = (not P.hello) and (P.failed or age > 8)
            local finished = P.hello and (P.report or age > 40)
            if giveUp or finished then
                if giveUp then E(string.format('way %s: NO ANSWER from the page (loaded event: %s, mount failed: %s)', P.way.id,
                    P.loaded and 'yes' or 'no', P.failed and 'yes' or 'no')) end
                closeWindow()
                if finished then
                    running = false; P.closedAt = t
                    L('the working way is ' .. P.way.id .. ' (' .. P.way.desc .. ')')
                elseif P.wayIdx < #WAYS then
                    openWay(P.wayIdx + 1)
                else
                    running = false; P.closedAt = t
                    E('no way of loading the page worked')
                end
            end
        elseif P.closedAt and t - P.closedAt > 8 then
            done = true
            serveStop()
            L('DCS frame times ' .. frameReport('before') .. ' | ' .. frameReport('open') .. ' | ' .. frameReport('after'))
            L('test finished; see the lines above.  cef log: Saved Games\\DCS\\Logs\\cef_log.log if present')
        end
    end

    function cb.onSimulationStop()
        closeWindow(); serveStop(); started = nil; running = false
    end

    DCS.setUserCallbacks(cb)
    L('loaded (Window and WebViewWidget available; luasocket ' .. (socket and 'yes' or 'NO') .. ')')
end

local ok, err = base.pcall(probe)
if not ok then base.log.write('CarrierGUI-WebProbe', base.log.ERROR, 'load failed: ' .. base.tostring(err)) end
