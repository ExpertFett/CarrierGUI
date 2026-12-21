-- carriergui-web.lua  (CarrierGUI v2.0-alpha1, 2026-12-20)
-- The Chromium front end.  Lives in Saved Games\DCS\CarrierGUI\web\ next to the page
-- (index.html, app.js, app.css, img\, fonts\).  Not in Scripts\Hooks: DCS would run it
-- as a hook.  carrier-gui-hook.lua loads it with dofile.
--
-- How it works
--   The panel's logic (marshal, tower, LSO grading, deck...) is unchanged.  It writes
--   to widgets by name, as it always has.  In web mode those widgets are not dxgui
--   widgets but small Lua objects built from carrier-gui.dlg (this file reads the dlg
--   as data).  Every change to a text, position, visibility or skin is recorded, and
--   about 15 times a second the changes go to the page as one JSON message.  The page
--   (DCS's own Chromium, the WebViewWidget DCS uses for "Start Here") draws them.  A
--   click on the page comes back as the widget's name, and the same callback the old
--   dialog button had is called.
--
--   The page is loaded from this folder, first as a mounted folder (the way DCS loads
--   Start Here), then, if that does not answer, through a tiny web server in this file
--   on 127.0.0.1.  If neither answers, the hook goes back to the classic dialog.
--
-- Nothing here runs code sent by the page: the page can only name a widget that exists
-- in the dialog (click / edit), a hotkey from a fixed list, or report its own state.

local base = _G
local M = { VERSION = 'v2.0-alpha1' }

local D_W, D_H = 540, 940            -- the dialog's own size (base units)

-- ------------------------------------------------------------------ JSON out
local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', ['\b'] = '\\b', ['\f'] = '\\f' }
local function enc(v)
    local t = base.type(v)
    if t == 'string' then
        return '"' .. v:gsub('[%c"\\]', function(c) return ESC[c] or string.format('\\u%04x', c:byte()) end) .. '"'
    elseif t == 'number' then
        if v ~= v or v == math.huge or v == -math.huge then return 'null' end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%d', v) end
        return string.format('%.4g', v)
    elseif t == 'boolean' then
        return v and 'true' or 'false'
    elseif t == 'table' then
        local n = #v
        if n > 0 then
            local o = {}
            for i = 1, n do o[i] = enc(v[i]) end
            return '[' .. table.concat(o, ',') .. ']'
        end
        local o = {}
        for k, x in base.pairs(v) do o[#o + 1] = enc(base.tostring(k)) .. ':' .. enc(x) end
        return '{' .. table.concat(o, ',') .. '}'
    end
    return 'null'
end
M.encode = enc

-- a JSON string value out of a request ("name":"btnTabLso")
local function jstr(json, key)
    local s = json:match('"' .. key .. '"%s*:%s*"(.-[^\\])"') or json:match('"' .. key .. '"%s*:%s*""') and ''
    if not s then return nil end
    return (s:gsub('\\u(%x%x%x%x)', function(h)
        local c = base.tonumber(h, 16)
        if c < 128 then return string.char(c) end
        if c < 2048 then return string.char(192 + math.floor(c / 64), 128 + c % 64) end
        return string.char(224 + math.floor(c / 4096), 128 + math.floor(c / 64) % 64, 128 + c % 64)
    end):gsub('\\(.)', { n = '\n', r = '\r', t = '\t', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }))
end
M.jstr = jstr

-- ------------------------------------------------------------------ skins
-- The page needs only what dxgui draws: fill, edge, picture, text colour / font / size /
-- alignment, for the normal, hover, pressed and disabled states.
local function statePart(st)
    if base.type(st) ~= 'table' then return nil end
    local d = {}
    for i = 1, 2 do
        local s = st[i]
        if base.type(s) == 'table' then
            local bk = s.bkg
            if base.type(bk) == 'table' then
                d.bg = d.bg or bk.center_center
                d.edge = d.edge or bk.left_center
                if bk.file then d.file = bk.file end
            end
            local p = s.picture
            if base.type(p) == 'table' and p.file then d.pic = p.file; d.picCol = p.color end
            local t = s.text
            if base.type(t) == 'table' then
                d.col = d.col or t.color
                d.font = d.font or t.font
                d.size = d.size or t.fontSize or t.lineHeight
                d.ha = d.ha or (t.horzAlign and t.horzAlign.type)
                d.va = d.va or (t.vertAlign and t.vertAlign.type)
            end
        end
    end
    return next(d) and d or nil
end
local function skinDesc(sk)
    if base.type(sk) == 'table' and sk.skinData then sk = sk.skinData end
    if base.type(sk) ~= 'table' then return nil end
    local st = sk.states or {}
    local p = sk.params or {}
    return { name = p.name, wrap = p.textWrapping and true or nil,
             n = statePart(st.released), h = statePart(st.hover), p = statePart(st.pressed), x = statePart(st.disabled) }
end

-- ================================================================== the web object
function M.new(o)
    local self = { o = o, W = {}, names = {}, dirty = {}, dirtyN = 0, skinOf = {}, skinDef = {}, skinNew = {},
                   nSkin = 0, seq = 0, hot = {}, state = 'starting', ways = {}, lastPush = 0,
                   cursor = true }
    local log, logErr, DCS = o.log, o.logErr, o.DCS
    local function now() return DCS.getRealTime() or 0 end

    -- -------------------------------------------------------- read the dialog
    local f = base.assert(base.io.open(o.dlgPath, 'rb'))
    local src = f:read('*a'); f:close()
    src = src:gsub('local SCALE = [%d%.]+', 'local SCALE = 1.00', 1)
    local chunk = base.assert(base.loadstring(src, 'carrier-gui.dlg'))
    local env = {}
    base.setfenv(chunk, env)
    chunk()
    local dlg = env.dialog
    self.title = dlg.params and dlg.params.text or 'Carrier Control'

    local function skinId(sk)
        if base.type(sk) == 'table' and sk.skinData then sk = sk.skinData end
        if base.type(sk) ~= 'table' then return nil end
        local d = skinDesc(sk)
        local key = enc(d)
        id = self.skinDef[key]
        if not id then
            self.nSkin = self.nSkin + 1
            id = 's' .. self.nSkin
            self.skinDef[key] = id
            self.skinNew[id] = d
        end
        return id
    end

    local function mark(w, field)
        if not self.dirty[w.name] then
            self.dirty[w.name] = {}
            self.dirtyN = self.dirtyN + 1
        end
        self.dirty[w.name][field] = true
    end

    -- -------------------------------------------------------- mock widgets
    local WM = {}
    WM.__index = function(t, k)
        local m = WM[k]
        if m then return m end
        return function() end                    -- any other dxgui method: harmless no-op
    end
    function WM.setText(w, s) s = base.tostring(s or ''); if w.text ~= s then w.text = s; mark(w, 't') end end
    function WM.getText(w) return w.text end
    function WM.setBounds(w, x, y, ww, hh)
        if w.x ~= x or w.y ~= y or w.w ~= ww or w.h ~= hh then w.x, w.y, w.w, w.h = x, y, ww, hh; mark(w, 'b') end
    end
    function WM.getBounds(w) return w.x, w.y, w.w, w.h end
    function WM.setPosition(w, x, y) WM.setBounds(w, x, y, w.w, w.h) end
    function WM.getPosition(w) return w.x, w.y end
    function WM.setSize(w, ww, hh) WM.setBounds(w, w.x, w.y, ww, hh) end
    function WM.getSize(w) return w.w, w.h end
    function WM.setVisible(w, v) v = v and true or false; if w.vis ~= v then w.vis = v; mark(w, 'v') end end
    function WM.getVisible(w) return w.vis end
    WM.isVisible = WM.getVisible
    function WM.setEnabled(w, v) v = v and true or false; if w.en ~= v then w.en = v; mark(w, 'e') end end
    function WM.getEnabled(w) return w.en end
    function WM.setSkin(w, sk)
        local id = skinId(sk)
        w.skinT = (base.type(sk) == 'table' and sk.skinData) or sk
        if id and w.skin ~= id then w.skin = id; mark(w, 's') end
    end
    function WM.getSkin(w) return { skinData = w.skinT } end
    function WM.setAngle(w, a) if w.angle ~= a then w.angle = a; mark(w, 'b') end end
    function WM.getAngle(w) return w.angle end
    function WM.setZIndex(w, z) if w.z ~= z then w.z = z; mark(w, 'b') end end
    function WM.addChangeCallback(w, fn) w.onChange[#w.onChange + 1] = fn end
    function WM.addMouseDownCallback(w, fn) w.onDown[#w.onDown + 1] = fn end
    function WM.addMouseUpCallback(w, fn) w.onUp[#w.onUp + 1] = fn end
    function WM.addMouseWheelCallback(w, fn) w.onWheel[#w.onWheel + 1] = fn; w.wheel = true end
    function WM.setTooltipText(w, s) s = base.tostring(s or ''); if (w.tip or '') ~= s then w.tip = s; mark(w, 'p') end end
    function WM.getState(w) return w.checked end
    function WM.setState(w, v) w.checked = v end

    for name, def in base.pairs(dlg.children or {}) do
        local p = def.params or {}
        local b = p.bounds or {}
        local w = base.setmetatable({ name = name, type = def.type, x = b.x or 0, y = b.y or 0, w = b.w or 0, h = b.h or 0,
            z = p.zindex or 0, text = base.tostring(p.text or ''), vis = (p.visible ~= false), en = (p.enabled ~= false),
            angle = p.angle or 0, password = p.password and true or nil, skinT = def.skin,
            onChange = {}, onDown = {}, onUp = {}, onWheel = {} }, WM)
        w.skin = skinId(def.skin)
        self.W[name] = w
        self.names[#self.names + 1] = name
    end
    table.sort(self.names)

    -- -------------------------------------------------------- the dialog object
    -- carrier.window is this table: widgets by name, plus the window calls the hook
    -- makes, which go to the real dxgui window that holds the web view.
    local dialog = {}
    for name, w in base.pairs(self.W) do dialog[name] = w end
    self.dialog = dialog
    self.webScale = o.scale or 1
    local DM = {}
    base.setmetatable(dialog, { __index = function(_, k)
        if self.W[k] then return self.W[k] end
        return DM[k]
    end })

    function DM.setSize(_, ww, hh)
        if not self.win then return end
        if (ww or 0) <= 0 or (hh or 0) <= 0 then
            -- hide: remember a size the user dragged, then shrink the window to nothing.
            -- The web view keeps its size, so the page keeps running while hidden.
            local okS, cw, ch = base.pcall(function() return self.win:getSize() end)
            if okS and base.type(cw) == 'number' and cw > 50 and ch > 50 then self.userW, self.userH = cw, ch end
            self.shown = false
            base.pcall(function() self.win:setSize(0, 0) end)
        else
            local sw = self.userW or math.floor(D_W * self.webScale + 0.5)
            local sh = self.userH or math.floor(D_H * self.webScale + 0.5)
            self.shown = true
            base.pcall(function() self.win:setSize(sw, sh) end)
            self:layout(sw, sh)
        end
    end
    function DM.getSize()
        local okS, cw, ch = base.pcall(function() return self.win:getSize() end)
        if okS then return cw, ch end
        return 0, 0
    end
    function DM.setBounds(_, x, y)
        self.x, self.y = x, y
        if self.win then base.pcall(function() self.win:setPosition(x, y) end) end
    end
    function DM.getPosition()
        local okP, x, y = base.pcall(function() return self.win:getPosition() end)
        if okP and base.type(x) == 'number' then return x, y end
        return self.x, self.y
    end
    function DM.setPosition(_, x, y) DM.setBounds(_, x, y) end
    function DM.setVisible(_, v)
        -- the hook calls setVisible(true) and hides with setSize(0, 0); setVisible(false)
        -- would destroy the dxgui window, so it is only passed on when going away
        if v and self.win then base.pcall(function() self.win:setVisible(true) end) end
    end
    function DM.setHasCursor(_, v)
        self.cursor = v and true or false
        if self.win then base.pcall(function() self.win:setHasCursor(v) end) end
    end
    function DM.addHotKeyCallback(_, combo, fn)
        self.hot[base.string.lower(combo)] = fn
        if self.win then
            local okH, err = base.pcall(function() self.win:addHotKeyCallback(combo, fn) end)
            if not okH then logErr('web: hotkey ' .. combo .. ' failed: ' .. base.tostring(err)) end
        end
    end
    function DM.setText(_, s) self.title = s; if self.win then base.pcall(function() self.win:setText(s) end) end end
    function DM.getText() return self.title end
    function DM.addSizeCallback() end
    function DM.addPositionCallback() end
    function DM.setSkin() end
    function DM.getSkin() return { skinData = {} } end
    function DM.close() end
    function DM.destroy() end
    function DM.setZOrder(_, z) if self.win then base.pcall(function() self.win:setZOrder(z) end) end end

    base.setmetatable(self, { __index = M })
    return self
end

-- ================================================================== the real window
function M:layout(w, h)
    if self.wv and w > 0 and h > 0 then base.pcall(function() self.wv:setBounds(0, 0, w, h) end) end
end

-- Ctrl+Shift+I / K: the page scales itself, so only the window changes size.
function M:rescale(sc)
    self.webScale = sc
    self.userW, self.userH = nil, nil
    if self.shown then self.dialog:setSize(1, 1) end
end

function M:openWindow()
    local o = self.o
    local Window, WebViewWidget = o.Window, o.WebViewWidget
    local x, y = self.x or 200, self.y or 100
    local sw, sh = math.floor(D_W * self.webScale + 0.5), math.floor(D_H * self.webScale + 0.5)
    self.win = Window.new(x, y, sw, sh, self.title)
    base.pcall(function() self.win:setResizable(true) end)
    self.win:setVisible(true)
    self.shown = true
    for combo, fn in base.pairs(self.hot) do base.pcall(function() self.win:addHotKeyCallback(combo, fn) end) end
    base.pcall(function()
        self.win:addSizeCallback(function()
            local okS, cw, ch = base.pcall(function() return self.win:getSize() end)
            if okS and base.type(cw) == 'number' and cw > 0 then self:layout(cw, ch) end
        end)
    end)
    self:loadPage(1)
end

-- The ways of loading the page, tried in order.
local WAYS = { 'mount', 'http' }

function M:loadPage(i)
    local o = self.o
    local way = WAYS[i]
    self.way, self.wayIdx = way, i
    self.t0 = o.DCS.getRealTime() or 0
    self.answered, self.loaded, self.mountFailed, self.uiQuery = nil, nil, nil, nil
    if self.wv then
        local old = self.wv
        self.wv = nil
        base.pcall(function() old:destroy() end)
    end
    local ok, err = base.pcall(function()
        local wv
        if way == 'mount' then
            wv = o.WebViewWidget.new('carriergui', self.o.webDir, 'index.html')
        else
            if not self:serveStart() then base.error('no local web server', 0) end
            wv = o.WebViewWidget.new()
            local url = 'http://127.0.0.1:' .. self.port .. '/index.html'
            wv:browserCreated(function() wv:cefLoadUrl(url) end)
        end
        self.wv = wv
        local okS, cw, ch = base.pcall(function() return self.win:getSize() end)
        wv:setBounds(0, 0, (okS and cw) or D_W, (okS and ch) or D_H)
        wv:onPageLoaded(function() self.loaded = true end)
        wv:onMountFailed(function() self.mountFailed = true end)
        wv:edQueryCallback(function(qid, req, persistent) return self:onQuery(qid, req, persistent) end)
        base.pcall(function() wv:edQueryCancelCallback(function(qid) if qid == self.uiQuery then self.uiQuery = nil end end) end)
        self.win:insertWidget(wv)
    end)
    if not ok then
        o.logErr('web: could not create the web view (' .. way .. '): ' .. base.tostring(err))
        self.mountFailed = true
    else
        o.log('web: loading the page (' .. way .. ')')
    end
end

-- ------------------------------------------------- tiny local web server (fallback)
local MIME = { html = 'text/html; charset=utf-8', js = 'text/javascript; charset=utf-8', css = 'text/css; charset=utf-8',
               png = 'image/png', ttf = 'font/ttf', svg = 'image/svg+xml', json = 'application/json' }
function M:serveStart()
    if self.server then return true end
    local socket = self.o.socket
    if not socket then self.o.logErr('web: no luasocket for the local web server'); return false end
    for p = self.o.port or 47400, (self.o.port or 47400) + 9 do
        local s = socket.bind('127.0.0.1', p)
        if s then
            s:settimeout(0)
            self.server, self.port, self.clients = s, p, {}
            self.o.log('web: local web server on 127.0.0.1:' .. p)
            return true
        end
    end
    self.o.logErr('web: no free port for the local web server')
    return false
end
function M:servePoll()
    if not self.server then return end
    local c = self.server:accept()
    if c then c:settimeout(0.02); self.clients[#self.clients + 1] = c end
    for i = #self.clients, 1, -1 do
        local cl = self.clients[i]
        local line, err = cl:receive('*l')
        if line then
            repeat local h = cl:receive('*l') until not h or h == ''
            local path = (line:match('^GET%s+(%S+)') or '/'):gsub('%?.*$', '')
            if path == '/' then path = '/index.html' end
            path = path:gsub('%%(%x%x)', function(h) return string.char(base.tonumber(h, 16)) end)
            local body
            if not path:find('%.%.') and path:match('^/[%w%-_/%.]+$') then
                local fh = base.io.open(self.o.webDir .. path:sub(2):gsub('/', '\\'), 'rb')
                if fh then body = fh:read('*a'); fh:close() end
            end
            local resp
            if body then
                local ext = path:match('%.(%w+)$') or 'html'
                resp = 'HTTP/1.1 200 OK\r\nContent-Type: ' .. (MIME[ext] or 'application/octet-stream') ..
                       '\r\nContent-Length: ' .. #body .. '\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n' .. body
            else
                resp = 'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
            end
            -- send it all (a few files, once, at start; localhost takes them at once)
            cl:settimeout(1)
            local at, tries = 1, 0
            while at <= #resp and tries < 50 do
                local n, e, last = cl:send(resp, at)
                if n then at = n + 1 elseif e == 'timeout' then at = (last or at - 1) + 1; tries = tries + 1 else break end
            end
            cl:close(); table.remove(self.clients, i)
        elseif err ~= 'timeout' then
            cl:close(); table.remove(self.clients, i)
        end
    end
end
function M:serveStop()
    if self.server then base.pcall(function() self.server:close() end) end
    for _, c in base.ipairs(self.clients or {}) do base.pcall(function() c:close() end) end
    self.server, self.clients = nil, {}
end

-- ------------------------------------------------------------------ the page talks
local HOTKEYS = { ['ctrl+shift+c'] = true, ['ctrl+shift+i'] = true, ['ctrl+shift+k'] = true }

function M:snapshot()
    local ws = {}
    for _, name in base.ipairs(self.names) do
        local w = self.W[name]
        ws[#ws + 1] = { name, w.type, w.x, w.y, w.w, w.h, w.z, w.vis and 1 or 0, w.skin or '', w.text, w.angle or 0,
                        w.en and 1 or 0, w.password and 1 or 0, w.wheel and 1 or 0,
                        (#w.onChange + #w.onDown > 0) and 1 or 0, w.tip or '' }
    end
    local defs = {}
    for key, id in base.pairs(self.skinDef) do defs[id] = key end
    self.skinNew = {}
    local parts = {}
    for id, key in base.pairs(defs) do parts[#parts + 1] = enc(id) .. ':' .. key end
    return '{"kind":"full","seq":' .. self.seq .. ',"version":' .. enc(M.VERSION) .. ',"title":' .. enc(self.title) ..
           ',"size":[' .. D_W .. ',' .. D_H .. '],"skins":{' .. table.concat(parts, ',') .. '},"w":' .. enc(ws) .. '}'
end

function M:diff()
    local ch = {}
    for name, fl in base.pairs(self.dirty) do
        local w = self.W[name]
        local d = {}
        if fl.t then d.t = w.text end
        if fl.b then d.b = { w.x, w.y, w.w, w.h, w.z, w.angle or 0 } end
        if fl.v then d.v = w.vis and 1 or 0 end
        if fl.s then d.s = w.skin end
        if fl.e then d.e = w.en and 1 or 0 end
        if fl.p then d.p = w.tip or '' end
        ch[name] = d
    end
    self.dirty, self.dirtyN = {}, 0
    local skins = nil
    if next(self.skinNew) then skins = self.skinNew; self.skinNew = {} end
    return enc({ kind = 'diff', seq = self.seq, w = ch, skins = skins })
end

function M:fire(w, kind)
    local list = (kind == 'down') and w.onDown or (kind == 'up' and w.onUp) or w.onChange
    for _, fn in base.ipairs(list) do
        local ok, err = base.pcall(fn, w)
        if not ok then self.o.logErr('web: ' .. w.name .. ' ' .. kind .. ' failed: ' .. base.tostring(err)) end
    end
end

function M:onQuery(qid, req, persistent)
    req = base.tostring(req or '')
    local method = jstr(req, 'method') or '?'
    local wv = self.wv
    local function ok(s) base.pcall(function() wv:edQuerySuccess(qid, s or '{"ok":true}') end) end
    local function fail(c, m) base.pcall(function() wv:edQueryFailure(qid, c, m) end) end
    if method == 'hello' then
        if not self.answered then
            self.answered = self.o.DCS.getRealTime() or 0
            self.state = 'running'
            self.o.log(string.format('web: the page answered (%s, %.1f s): %s', self.way, self.answered - self.t0,
                (jstr(req, 'agent') or '?'):match('Chrome/[%d%.]+') or '?'))
        end
        ok(enc({ ok = true, version = M.VERSION, way = self.way }))
    elseif method == 'ui' then
        -- persistent: the full picture now, then the changes
        self.uiQuery = qid
        self.dirty, self.dirtyN = {}, 0
        self.seq = self.seq + 1
        ok(self:snapshot())
    elseif method == 'click' or method == 'down' or method == 'up' then
        local w = self.W[jstr(req, 'name') or '']
        if not w then return fail(404, 'no such widget') end
        if w.en == false then return ok() end
        if method == 'click' then
            -- a button runs its change callback; a static (table cell...) its mouse-down
            if #w.onChange > 0 then self:fire(w, 'change') else self:fire(w, 'down') end
        else
            self:fire(w, method)
        end
        ok()
    elseif method == 'wheel' then
        local w = self.W[jstr(req, 'name') or '']
        local d = base.tonumber(req:match('"delta"%s*:%s*(%-?[%d%.]+)')) or 0
        if w and d ~= 0 then
            for _, fn in base.ipairs(w.onWheel) do base.pcall(fn, w, 0, 0, d) end
        end
        ok()
    elseif method == 'move' then
        -- the page is dragged by an empty spot: move the window by the mouse offset
        local dx = base.tonumber(req:match('"dx"%s*:%s*(%-?[%d%.]+)')) or 0
        local dy = base.tonumber(req:match('"dy"%s*:%s*(%-?[%d%.]+)')) or 0
        if self.win and (dx ~= 0 or dy ~= 0) and math.abs(dx) < 4000 and math.abs(dy) < 4000 then
            base.pcall(function()
                local x, y = self.win:getPosition()
                self.win:setPosition(math.floor(x + dx + 0.5), math.floor(y + dy + 0.5))
            end)
        end
        ok()
    elseif method == 'edit' then
        local w = self.W[jstr(req, 'name') or '']
        if not w or w.type ~= 'EditBox' then return fail(404, 'no such edit box') end
        w.text = jstr(req, 'text') or ''             -- not echoed back to the page
        self:fire(w, 'change')
        ok()
    elseif method == 'key' then
        local k = base.string.lower(jstr(req, 'combo') or '')
        local fn = HOTKEYS[k] and self.hot[k]
        if fn then base.pcall(fn) end
        ok()
    elseif method == 'log' then
        self.o.log('web page: ' .. (jstr(req, 'text') or ''):sub(1, 400))
        ok()
    else
        fail(400, 'unknown method')
    end
    return true
end

-- ------------------------------------------------------------------ every frame
-- Returns 'failed' once no way of loading the page has answered.
function M:frame()
    local DCS = self.o.DCS
    local t = DCS.getRealTime() or 0
    base.pcall(function() self:servePoll() end)
    if self.state == 'starting' and self.win then
        local age = t - (self.t0 or t)
        if self.mountFailed or age > (self.o.timeout or 10) then
            self.o.logErr(string.format('web: no answer from the page (%s; loaded event %s, mount failed %s)',
                self.way, self.loaded and 'yes' or 'no', self.mountFailed and 'yes' or 'no'))
            if self.wayIdx < #WAYS then
                self:loadPage(self.wayIdx + 1)
            else
                self.state = 'failed'
                return 'failed'
            end
        end
        return
    end
    -- frame times, logged every 30 s while the panel is on screen (what the browser costs)
    if self.lastT then
        local dt = t - self.lastT
        local fs = self.fs
        if not fs or (self.shown and not fs.shown) then fs = { n = 0, sum = 0, worst = 0, slow = 0, t0 = t, shown = self.shown }; self.fs = fs end
        fs.n, fs.sum = fs.n + 1, fs.sum + dt
        if dt > fs.worst then fs.worst = dt end
        if dt > 1 / 30 then fs.slow = fs.slow + 1 end
        if t - fs.t0 >= 30 then
            if fs.shown then
                self.o.log(string.format('web: frames, last 30 s with the panel shown: mean %.1f ms (%.0f fps), worst %.0f ms, %d over 33 ms',
                    fs.sum / fs.n * 1000, fs.n / fs.sum, fs.worst * 1000, fs.slow))
            end
            self.fs = nil
        end
    end
    self.lastT = t
    if self.state ~= 'running' or not self.uiQuery or not self.wv then return end
    -- about 15 pushes a second while shown, 2 while hidden; nothing when nothing changed
    local gap = self.shown and (1 / 15) or 0.5
    if self.dirtyN > 0 and t - self.lastPush >= gap then
        self.lastPush = t
        self.seq = self.seq + 1
        local msg = self:diff()
        local wv, q = self.wv, self.uiQuery
        local okP, err = base.pcall(function() wv:edQuerySuccess(q, msg) end)
        if not okP then self.o.logErr('web: push failed: ' .. base.tostring(err)) end
    end
end

-- Take the window down (classic fallback, or the mission ending).  Never call this from
-- inside a web view callback: the frame loop does it.
function M:destroy()
    self.state = 'gone'
    self:serveStop()
    local wv, win = self.wv, self.win
    self.wv, self.win, self.uiQuery = nil, nil, nil
    if wv then base.pcall(function() wv:destroy() end) end
    if win then
        base.pcall(function() win:setHasCursor(false) end)
        base.pcall(function() win:setSize(0, 0) end)
    end
end

return M
