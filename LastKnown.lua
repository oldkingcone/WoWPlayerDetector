----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - last-known map pins
--
-- Where each enemy player was last seen (your own position at the moment
-- you saw them - enemies are within plate range - or the position a party
-- member shared). Shown on the world map (the map you are looking at) and on
-- the minimap, fading out over lastKnownMinutes (default 5). Runtime only,
-- 64 pooled records (oldest replaced; this is not the saved history).
-- No taint: no Blizzard function is hooked or replaced; pins are our own
-- frames on the map canvas / the minimap, refreshed by one driver job that
-- sleeps when there is nothing to show.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before LastKnown.lua!") end

local LK = PD.lastKnown or { recs = {}, byKey = {}, notes = 0, worldPins = {}, miniPins = {}, worldShown = 0, miniShown = 0 }
PD.lastKnown = LK
local MAX = 64
local NOTE_GAP = 3           -- s between position updates of one enemy
local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) or IsSecret(c) or IsSecret(d) then return nil end
    return a, b, c, d
end
local function Setting(k) return PD.GetSetting and PD.GetSetting(k) end
local function TTL()
    local m = tonumber(Setting("lastKnownMinutes")) or 5
    if m < 1 then m = 1 elseif m > 60 then m = 60 end
    return m * 60
end

-- your map position, read at most every 2 s (GetPlayerMapPosition makes a vector per call)
local POS = { at = -100 }
local function PlayerPos()
    local now = GetTime()
    if now - POS.at < 2 then return POS.mapID, POS.x, POS.y end
    POS.at = now
    POS.mapID, POS.x, POS.y = nil, nil, nil
    local mapID = C_Map and C_Map.GetBestMapForUnit and SV(C_Map.GetBestMapForUnit, "player")
    if type(mapID) ~= "number" then return nil end
    local pos = C_Map.GetPlayerMapPosition and SV(C_Map.GetPlayerMapPosition, mapID, "player")
    if type(pos) ~= "table" or not pos.GetXY then return nil end
    local ok, x, y = pcall(pos.GetXY, pos)
    if not ok or IsSecret(x) or type(x) ~= "number" or type(y) ~= "number" or x <= 0 or y <= 0 then return nil end
    POS.mapID, POS.x, POS.y = mapID, x, y
    return mapID, x, y
end
PD.LastKnownPlayerPos = PlayerPos

-- world coordinates of a map point (for the minimap), once per record update
local function WorldOf(mapID, x, y)
    if not (C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D) then return nil end
    local okV, v = pcall(CreateVector2D, x, y)
    if not okV or not v then return nil end
    local cont, p = SV(C_Map.GetWorldPosFromMapPos, mapID, v)
    if type(p) ~= "table" then return nil end
    local a, b = p.x, p.y
    if type(a) ~= "number" or type(b) ~= "number" or IsSecret(a) then return nil end
    return a, b, cont
end

local function Rec(key)
    local r = LK.byKey[key]
    if r then return r end
    local recs = LK.recs
    if #recs < MAX then
        r = {}
        recs[#recs + 1] = r
    else
        r = recs[1]
        for i = 2, #recs do if (recs[i].at or 0) < (r.at or 0) then r = recs[i] end end
        LK.byKey[r.key] = nil
    end
    r.key = key
    LK.byKey[key] = r
    return r
end

-- note a sighting. mapID/x/y default to your own position; via = "seen" | "party"
function PD.LastKnownNote(key, name, class, mapID, x, y, via, at)
    if Setting("lastKnownPins") == false then return false end
    if type(key) ~= "string" or IsSecret(key) then return false end
    local now = GetTime()
    local r = LK.byKey[key]
    if r and not mapID and now - (r.noteAt or -100) < NOTE_GAP then r.at = at or time(); return true end
    if not mapID then mapID, x, y = PlayerPos() end
    if type(mapID) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then return false end
    r = Rec(key)
    r.name = (type(name) == "string" and not IsSecret(name)) and name or r.name
    r.class = (type(class) == "string" and not IsSecret(class)) and class or r.class
    if r.mapID ~= mapID or r.x ~= x or r.y ~= y then
        r.mapID, r.x, r.y = mapID, x, y
        r.wa, r.wb, r.cont = WorldOf(mapID, x, y)
    end
    r.at, r.noteAt, r.via = at or time(), now, via or "seen"
    LK.notes = LK.notes + 1
    PD.LastKnownWake()
    return true
end

function PD.LastKnownAlpha(r, now)
    local age = (now or time()) - (r.at or 0)
    local ttl = TTL()
    if age >= ttl then return 0 end
    return 1 - 0.8 * age / ttl          -- 1 .. 0.2, then gone
end
function PD.LastKnownCount()
    local n, now = 0, time()
    for _, r in ipairs(LK.recs) do if r.key and PD.LastKnownAlpha(r, now) > 0 then n = n + 1 end end
    return n
end
function PD.LastKnownClear()
    for i = #LK.recs, 1, -1 do LK.byKey[LK.recs[i].key or ""] = nil; LK.recs[i] = nil end
    for _, p in ipairs(LK.worldPins) do p:Hide() end
    for _, p in ipairs(LK.miniPins) do p:Hide() end
    LK.worldShown, LK.miniShown = 0, 0
end

local function ClassRGB(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then return c.r, c.g, c.b end
    return 1, 0.3, 0.3
end
local function Tint(p, class, a)
    local qa = math.floor(a * 20 + 0.5) / 20          -- fade in 5% steps
    if p._a == qa and p._cls == class then return end
    p._a, p._cls = qa, class
    local cr, cg, cb = ClassRGB(class)
    p.tex:SetVertexColor(cr, cg, cb, qa)
end
local DOT = "Interface\\AddOns\\PlayerDetector\\Media\\RadarDot"
local function Pin(pool, i, parent, size)
    local p = pool[i]
    if p and p:GetParent() ~= parent then p:SetParent(parent) end
    if p then return p end
    p = CreateFrame("Frame", nil, parent)
    p:SetSize(size, size)
    p.tex = p:CreateTexture(nil, "OVERLAY")
    p.tex:SetAllPoints(p)
    p.tex:SetTexture(DOT)
    p:EnableMouse(true)
    p:SetScript("OnEnter", function(self)
        local r = self.rec
        if not r or not GameTooltip then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine((r.name or "Enemy player") .. "  |cffaaaaaa(last known)|r")
        local age = math.floor((time() - (r.at or 0)) / 60)
        GameTooltip:AddLine((r.via == "party" and "shared by your group, " or "seen ") .. (age < 1 and "under a minute ago" or (age .. " min ago")), 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    p:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    pool[i] = p
    return p
end

-- world map: pins for records on the map being viewed
local function MapCanvas()
    local wm = WorldMapFrame
    if not wm or not wm.IsShown or not wm:IsShown() then return nil end
    local c = wm.GetCanvas and SV(wm.GetCanvas, wm)
    if not c and wm.ScrollContainer then c = wm.ScrollContainer.Child end
    return c, wm.GetMapID and SV(wm.GetMapID, wm)
end
function PD.LastKnownRefreshWorld()
    local n = 0
    local canvas, mapID = MapCanvas()
    if canvas and mapID and Setting("lastKnownPins") ~= false then
        local w, h = canvas:GetWidth(), canvas:GetHeight()
        local scale = PD.GetMapCanvasScale and PD.GetMapCanvasScale(WorldMapFrame) or 1
        if type(scale) ~= "number" or scale <= 0 then scale = 1 end
        local now = time()
        for _, r in ipairs(LK.recs) do
            local a = r.key and r.mapID == mapID and PD.LastKnownAlpha(r, now) or 0
            if a > 0 and w and h and w > 0 then
                n = n + 1
                local p = Pin(LK.worldPins, n, canvas, 12)
                p.rec = r
                -- dirty flags: re-anchor / recolour only when something changed
                if p._s ~= scale then p._s = scale; p:SetScale(1 / scale); p._x = nil end
                local px, py = r.x * w * scale, -r.y * h * scale
                if p._x ~= px or p._y ~= py then
                    p._x, p._y = px, py
                    p:ClearAllPoints()
                    p:SetPoint("CENTER", canvas, "TOPLEFT", px, py)
                end
                if not p._strata then p._strata = true; p:SetFrameStrata("HIGH") end
                Tint(p, r.class, a)
                if not p:IsShown() then p:Show() end
            end
        end
    end
    for i = n + 1, #LK.worldPins do local p = LK.worldPins[i]; if p:IsShown() then p:Hide() end p.rec = nil end
    LK.worldShown = n
    return n
end

local function AnyWorld()
    local now = time()
    for _, r in ipairs(LK.recs) do if r.key and r.wa and PD.LastKnownAlpha(r, now) > 0 then return true end end
    return false
end
-- minimap: yards from you, minimap zoom radius, optional rotation (needs a live check per client)
local OUTDOOR = { [0] = 466 + 2 / 3, 400, 333 + 1 / 3, 266 + 2 / 3, 200, 133 + 1 / 3 }
local INDOOR = { [0] = 300, 240, 180, 120, 80, 50 }
function PD.LastKnownRefreshMinimap()
    local n = 0
    local mm = Minimap
    if mm and Setting("lastKnownMinimap") ~= false and Setting("lastKnownPins") ~= false and AnyWorld() then
        local pa, pb, _, pm = SV(UnitPosition, "player")
        if type(pa) == "number" and type(pb) == "number" then
            local zoom = mm.GetZoom and SV(mm.GetZoom, mm) or 0
            local indoor = IsIndoors and SV(IsIndoors) == true
            local diam = (indoor and INDOOR or OUTDOOR)[zoom or 0] or 466
            local radius = diam / 2
            local rotate = GetCVar and SV(GetCVar, "rotateMinimap") == "1"
            local facing = rotate and GetPlayerFacing and SV(GetPlayerFacing) or nil
            local mw, mh = (mm:GetWidth() or 140) / 2, (mm:GetHeight() or 140) / 2
            local now = time()
            for _, r in ipairs(LK.recs) do
                local a = (r.key and r.wa) and PD.LastKnownAlpha(r, now) or 0
                if a > 0 and (pm == nil or r.cont == nil or pm == r.cont) then
                    local xd, yd = pb - r.wb, pa - r.wa          -- yards east/west and north/south of you
                    if facing then
                        local s, c = math.sin(facing), math.cos(facing)
                        xd, yd = xd * c - yd * s, xd * s + yd * c
                    end
                    local dx, dy = xd / radius, yd / radius
                    if dx * dx + dy * dy <= 1 then
                        n = n + 1
                        local p = Pin(LK.miniPins, n, mm, 8)
                        p.rec = r
                        local px, py = math.floor(dx * mw * 2 + 0.5) / 2, math.floor(-dy * mh * 2 + 0.5) / 2
                        if p._x ~= px or p._y ~= py then
                            p._x, p._y = px, py
                            p:ClearAllPoints()
                            p:SetPoint("CENTER", mm, "CENTER", px, py)
                        end
                        Tint(p, r.class, a)
                        if not p:IsShown() then p:Show() end
                    end
                end
            end
        end
    end
    for i = n + 1, #LK.miniPins do local p = LK.miniPins[i]; if p:IsShown() then p:Hide() end p.rec = nil end
    LK.miniShown = n
    return n
end

local function Moving() return IsPlayerMoving and SV(IsPlayerMoving) == true end
local function MapShown() return WorldMapFrame and WorldMapFrame.IsShown and WorldMapFrame:IsShown() and true or false end
LK.fadePending = false
local function FadeRefresh()
    LK.fadePending = false
    PD.LastKnownWake()
end
-- runs every 0.5 s only while the world map is open or you move with pins around;
-- otherwise it sleeps, and a 30 s engine timer (no OnUpdate) steps the fade
function PD.LastKnownTick()
    LK.ticks = (LK.ticks or 0) + 1
    if #LK.recs == 0 or PD.LastKnownCount() == 0 then
        pcall(PD.LastKnownRefreshWorld); pcall(PD.LastKnownRefreshMinimap)
        return PD.DRIVER_SLEEP
    end
    pcall(PD.LastKnownRefreshWorld)
    pcall(PD.LastKnownRefreshMinimap)
    if MapShown() or (Moving() and AnyWorld()) then return end
    if (LK.worldShown + LK.miniShown) > 0 and not LK.fadePending and PD.DriverAfter then
        LK.fadePending = true
        PD.DriverAfter(30, FadeRefresh)
    end
    return PD.DRIVER_SLEEP
end
function PD.LastKnownWake()
    if LK.job and not LK.job:IsCancelled() then
        if not LK.job.active then LK.job:Resume(true) end
    elseif PD.DriverEvery then
        LK.job = PD.DriverEvery("last-known pins", 0.5, PD.LastKnownTick)
    end
end
-- wake on movement (minimap pins move) and when the world map opens (a child frame's
-- OnShow: nothing of Blizzard's is hooked)
local lkEv = CreateFrame("Frame")
pcall(lkEv.RegisterEvent, lkEv, "PLAYER_STARTED_MOVING")
lkEv:SetScript("OnEvent", function()
    if LK.job and not LK.job.active and Setting("lastKnownPins") ~= false and AnyWorld() then PD.LastKnownWake() end
end)
local function WatchMap()
    if LK.mapWatch or not WorldMapFrame then return end
    local w = CreateFrame("Frame", nil, WorldMapFrame)
    w:SetSize(1, 1)
    w:SetScript("OnShow", function() if PD.LastKnownCount() > 0 then PD.LastKnownWake() end end)
    LK.mapWatch = w
end
pcall(WatchMap)
if not LK.mapWatch then
    lkEv:RegisterEvent("ADDON_LOADED")
    lkEv:SetScript("OnEvent", function(_, event)
        if event == "ADDON_LOADED" then pcall(WatchMap) return end
        if LK.job and not LK.job.active and Setting("lastKnownPins") ~= false and AnyWorld() then PD.LastKnownWake() end
    end)
end

-- every sighting of an enemy player (scan, target watch, plate-less) runs the enemy-seen handlers
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = function(name, guid, class)
    if type(guid) ~= "string" then return end
    local g = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid) or guid
    PD.LastKnownNote(g, name, class)
end

PD.RegisterCommand("lastseen", function()
    local n = PD.LastKnownCount()
    PD.Reply("Last-known pins: " .. n .. " enem" .. (n == 1 and "y" or "ies") .. " on the map (fade after " .. (TTL() / 60) .. " min); "
        .. LK.worldShown .. " on the open world map, " .. LK.miniShown .. " on the minimap.")
    local list, now = {}, time()
    for _, r in pairs(LK.byKey) do if r.at and PD.LastKnownAlpha(r, now) > 0 then list[#list + 1] = r end end
    table.sort(list, function(a, b) return a.at > b.at end)
    for i = 1, math.min(10, #list) do
        local r = list[i]
        local info = C_Map and C_Map.GetMapInfo and SV(C_Map.GetMapInfo, r.mapID)
        local zone = (type(info) == "table" and type(info.name) == "string") and info.name or ("map " .. tostring(r.mapID))
        PD.Reply(string.format("  %s - %s %d,%d, %s%s", tostring(r.name or "?"), zone, math.floor((r.x or 0) * 100 + 0.5), math.floor((r.y or 0) * 100 + 0.5),
            (now - r.at) < 60 and "just now" or (math.floor((now - r.at) / 60) .. " min ago"), r.via == "party" and " (shared by your group)" or ""))
    end
end, { "  /pd lastseen         - Last-known enemy positions on the world map / minimap (fading pins)" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("LastKnown.lua") end end
