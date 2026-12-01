----------------------------------------------------------------------
-- PlayerDetector v4.3 - Small map widget for gank locations
-- Draws a zone's map art the same way Blizzard_MapCanvas's detail layer does
-- (Blizzard_MapCanvasDetailLayer.lua: C_Map.GetMapArtLayers +
-- C_Map.GetMapArtLayerTextures, a grid of tileWidth x tileHeight textures
-- covering layerWidth x layerHeight), scaled down into a clipped frame, with
-- pins at the saved normalized x/y. Mouse wheel zooms around the death pin.
-- Fallback when there is no map ID or no art (instances, old records):
-- zone/subzone text plus coordinates, or "position unavailable".
--
-- v4.4.2: on Forever (as in Classic) the base art layer is the zone's
-- UNEXPLORED look: the land itself comes from the exploration overlays that
-- Blizzard's MapExplorationDataProvider draws on top
-- (C_MapExplorationInfo.GetExploredMapTextures: textureWidth/Height,
-- offsetX/Y, fileDataIDs in tileWidth x tileHeight pieces). 4.4.1 and older
-- drew only the base layer, so the widget showed the masked map. Now:
--   1. OpenMap loaded: its full reveal data (OpenMap.MapReveal, every overlay
--      piece per UiMapArtID, the same data OpenMap uses to remove the fog),
--      with the client's explored pieces taking precedence;
--   2. otherwise the client's explored overlays;
--   3. otherwise the base tiles alone.
-- Built only when a location is shown; textures are pooled per widget.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before GankMap.lua!") end

local IsSecretValue = issecretvalue
local DEATH_PIN = "Interface\\AddOns\\PlayerDetector\\Media\\PinDeathStone"  -- v4.4.4: tombstone (PD.DeathMarkerStyle)
local START_PIN = "Interface\\AddOns\\PlayerDetector\\Media\\PinGankStart"   -- star
local ZOOMS = { 1, 2, 3 }
local DEATH_PIN_SIZE, START_PIN_SIZE = 18, 14
local MINI_END_SCALE = 2 / 3   -- v4.3.4: 18 / 15 / 12 px at 1x / 2x / 3x

-- Pin size for a zoom step. The mini map grows the art, not a frame scale,
-- so pins only need a screen-size curve (PD.ComputeMapPinScale with
-- canvasScale 1). v4.3.4: they shrink as you zoom in, 18 -> 15 -> 12 px for
-- the death marker at 1x/2x/3x, times the "map pin size" option.
function PD.GankMapPinSize(base, zoomIndex)
    local zoomPct = (#ZOOMS > 1) and ((math.max(1, math.min(#ZOOMS, zoomIndex or 1)) - 1) / (#ZOOMS - 1)) or 0
    local mult = PD.GetMapPinSizeMultiplier and PD.GetMapPinSizeMultiplier() or 1
    local eff = mult
    if PD.ComputeMapPinScale then eff = select(2, PD.ComputeMapPinScale(1, zoomPct, mult, MINI_END_SCALE)) end
    return math.floor(base * eff + 0.5)
end
PD.GANK_MAP_ZOOMS = ZOOMS

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function SafeCall(fn, ...)
    if not fn then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil end
    return a, b
end

-- Map art for a uiMapID: layer 1 info + tile textures, or nil.
function PD.GetMapArt(mapID)
    if type(mapID) ~= "number" or not C_Map then return nil end
    if C_Map.MapHasArt and SafeCall(C_Map.MapHasArt, mapID) == false then return nil end
    local layers = SafeCall(C_Map.GetMapArtLayers, mapID)
    local info = type(layers) == "table" and layers[1]
    if type(info) ~= "table" then return nil end
    local lw, lh = tonumber(info.layerWidth), tonumber(info.layerHeight)
    local tw, th = tonumber(info.tileWidth), tonumber(info.tileHeight)
    if not (lw and lh and tw and th) or lw <= 0 or lh <= 0 or tw <= 0 or th <= 0 then return nil end
    local textures = SafeCall(C_Map.GetMapArtLayerTextures, mapID, 1)
    if type(textures) ~= "table" or #textures == 0 then return nil end
    return { layerWidth = lw, layerHeight = lh, tileWidth = tw, tileHeight = th, textures = textures }
end

-- Overlay pieces for a uiMapID: list of { ids, x, y, w, h, top }, plus the
-- source ("openmap", "explored" or "base"). Cached per map (small, bounded):
-- parsing OpenMap's strings happens once per map, not per layout.
local overlayCache, overlayCacheN = {}, 0
local function AddPiece(list, seen, key, ids, x, y, w, h, top)
    if seen[key] or type(ids) ~= "table" or #ids == 0 then return end
    if not (x and y and w and h) or w <= 0 or h <= 0 then return end
    seen[key] = true
    list[#list + 1] = { ids = ids, x = x, y = y, w = w, h = h, top = top and true or false }
end
function PD.GetMapOverlays(mapID)
    if type(mapID) ~= "number" then return nil, "base" end
    local c = overlayCache[mapID]
    if c then return c.list, c.source end
    local list, seen, source = {}, {}, "base"
    local explored = C_MapExplorationInfo and SafeCall(C_MapExplorationInfo.GetExploredMapTextures, mapID)
    if type(explored) == "table" then
        for _, info in ipairs(explored) do
            if type(info) == "table" and info.isShownByMouseOver ~= true then
                local w, h, x, y = tonumber(info.textureWidth), tonumber(info.textureHeight), tonumber(info.offsetX), tonumber(info.offsetY)
                if w and h and x and y then
                    AddPiece(list, seen, w .. ":" .. h .. ":" .. x .. ":" .. y, info.fileDataIDs, x, y, w, h, info.isDrawOnTopLayer)
                end
            end
        end
        if #list > 0 then source = "explored" end
    end
    local om = rawget(_G, "OpenMap")
    local reveal = type(om) == "table" and type(om.MapReveal) == "table" and C_Map and C_Map.GetMapArtID
        and om.MapReveal[SafeCall(C_Map.GetMapArtID, mapID) or 0]
    if type(reveal) == "table" then
        local n0 = #list
        for key, idStr in pairs(reveal) do
            if type(key) == "string" and type(idStr) == "string" and not seen[key] then
                local w, h, x, y = key:match("^(%d+):(%d+):(%-?%d+):(%-?%d+)$")
                local ids = {}
                for id in idStr:gmatch("%d+") do ids[#ids + 1] = tonumber(id) end
                AddPiece(list, seen, key, ids, tonumber(x), tonumber(y), tonumber(w), tonumber(h), false)
            end
        end
        if #list > n0 or n0 > 0 then source = "openmap" end
    end
    if overlayCacheN >= 8 then
        for k in pairs(overlayCache) do overlayCache[k] = nil end
        overlayCacheN = 0
    end
    overlayCacheN = overlayCacheN + 1
    overlayCache[mapID] = { list = list, source = source }
    return list, source
end
-- MAP_EXPLORATION_UPDATED: explored pieces changed, rebuild on next show
function PD.GankMapExplorationChanged()
    for k in pairs(overlayCache) do overlayCache[k] = nil end
    overlayCacheN = 0
end

local function Pow2(n) local f = 16; while f < n do f = f * 2 end return f end

function PD.GetMapName(mapID)
    if type(mapID) ~= "number" or not (C_Map and C_Map.GetMapInfo) then return nil end
    local info = SafeCall(C_Map.GetMapInfo, mapID)
    return type(info) == "table" and Usable(info.name) and info.name or nil
end

function PD.FormatMapCoords(x, y)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    return string.format("%.1f, %.1f", x * 100, y * 100)
end

local MapMixin = {}

function MapMixin:ClearTiles()
    for _, t in ipairs(self.tiles) do t:Hide() end
    for _, t in ipairs(self.overlays) do t:Hide() end
end

-- Exploration overlays, tiled exactly like MapExplorationPinMixin:RefreshOverlays:
-- pieces of tileWidth x tileHeight, the last row/column cropped with a
-- power-of-two file size and matching tex coords.
function MapMixin:LayoutOverlays(art, s)
    local list = self.overlayList
    if not list or #list == 0 then return 0 end
    local TW, TH = art.tileWidth, art.tileHeight
    local n = 0
    for _, p in ipairs(list) do
        local wide, tall = math.ceil(p.w / TW), math.ceil(p.h / TH)
        for j = 1, tall do
            local ph, fh = TH, TH
            if j == tall then ph = p.h % TH; if ph == 0 then ph = TH end fh = Pow2(ph) end
            for k = 1, wide do
                local file = p.ids[(j - 1) * wide + k]
                if file then
                    local pw, fw = TW, TW
                    if k == wide then pw = p.w % TW; if pw == 0 then pw = TW end fw = Pow2(pw) end
                    n = n + 1
                    local t = self.overlays[n]
                    if not t then
                        t = self.canvas:CreateTexture(nil, "BACKGROUND", nil, 1)
                        self.overlays[n] = t
                    end
                    t:SetDrawLayer("BACKGROUND", p.top and 2 or 1)
                    t:SetTexture(file, nil, nil, "TRILINEAR")
                    t._u, t._v = pw / fw, ph / fh
                    t:SetTexCoord(0, t._u, 0, t._v)
                    t:SetSize(pw * s, ph * s)
                    t:ClearAllPoints()
                    t:SetPoint("TOPLEFT", self.canvas, "TOPLEFT", (p.x + TW * (k - 1)) * s, -(p.y + TH * (j - 1)) * s)
                    t:Show()
                end
            end
        end
    end
    return n
end

function MapMixin:Layout()
    local art, loc = self.art, self.loc
    local w, h = self.width, self.height
    self:ClearTiles()
    for _, pin in ipairs(self.deathPins) do pin:Hide() end
    self.startPin:Hide()
    if not art then return end

    local fit = math.min(w / art.layerWidth, h / art.layerHeight)
    local zoom = ZOOMS[self.zoomIndex] or 1
    local s = fit * zoom
    local cw, ch = art.layerWidth * s, art.layerHeight * s
    self.canvas:SetSize(cw, ch)

    -- Centre on the death pin when zoomed, clamped to the map edges.
    local ox, oy = (w - cw) / 2, (h - ch) / 2
    if zoom > 1 and loc.x and loc.y then
        ox = w / 2 - loc.x * cw
        oy = h / 2 - loc.y * ch
        ox = math.min(0, math.max(w - cw, ox))
        oy = math.min(0, math.max(h - ch, oy))
    end
    self.canvas:ClearAllPoints()
    self.canvas:SetPoint("TOPLEFT", self, "TOPLEFT", ox, -oy)

    local cols = math.ceil(art.layerWidth / art.tileWidth)
    local rows = math.ceil(art.layerHeight / art.tileHeight)
    local n = 0
    for row = 1, rows do
        for col = 1, cols do
            local tex = art.textures[(row - 1) * cols + col]
            if tex then
                n = n + 1
                local t = self.tiles[n]
                if not t then
                    t = self.canvas:CreateTexture(nil, "BACKGROUND")
                    self.tiles[n] = t
                end
                t:SetTexture(tex, nil, nil, "TRILINEAR")
                t:SetSize(art.tileWidth * s, art.tileHeight * s)
                t:ClearAllPoints()
                t:SetPoint("TOPLEFT", self.canvas, "TOPLEFT", (col - 1) * art.tileWidth * s, -(row - 1) * art.tileHeight * s)
                t:Show()
            end
        end
    end

    self.overlayCount = self:LayoutOverlays(art, s)

    local deathSize = PD.GankMapPinSize(DEATH_PIN_SIZE, self.zoomIndex)
    local dTex, dR, dG, dB, dWord = DEATH_PIN, 1, 1, 1, "tombstone"
    if PD.DeathMarkerStyle then dTex, dR, dG, dB, dWord = PD.DeathMarkerStyle() end
    if self.hint and self._hintWord ~= dWord then
        self._hintWord = dWord
        self.hint:SetText(dWord .. " = death, star = first hit; wheel = zoom")
    end
    self.startPin:SetSize(PD.GankMapPinSize(START_PIN_SIZE, self.zoomIndex), PD.GankMapPinSize(START_PIN_SIZE, self.zoomIndex))
    local function Place(pin, x, y)
        if type(x) ~= "number" or type(y) ~= "number" then return end
        pin:ClearAllPoints()
        pin:SetPoint("CENTER", self.canvas, "TOPLEFT", x * cw, -y * ch)
        pin:Show()
    end
    if loc.startX and loc.startMapID == loc.mapID and (math.abs(loc.startX - (loc.x or -1)) > 0.01 or math.abs((loc.startY or 0) - (loc.y or -1)) > 0.01) then
        Place(self.startPin, loc.startX, loc.startY)
    end
    -- One death marker per death in the encounter that happened on this map (camping
    -- shows several); older records only have the single x/y.
    local spots = {}
    for _, d in ipairs(loc.deaths or {}) do
        if d.mapID == loc.mapID and type(d.x) == "number" then spots[#spots + 1] = d end
    end
    if #spots == 0 and type(loc.x) == "number" then spots[1] = { x = loc.x, y = loc.y } end
    for i, d in ipairs(spots) do
        local pin = self.deathPins[i]
        if not pin then
            pin = self.pinLayer:CreateTexture(nil, "OVERLAY")
            self.deathPins[i] = pin
        end
        pin:SetTexture(dTex)
        pin:SetVertexColor(dR, dG, dB)
        pin:SetSize(deathSize, deathSize)
        Place(pin, d.x, d.y)
    end
end

-- loc = { mapID, x, y, startMapID, startX, startY, zone, subzone }
function MapMixin:SetLocation(loc)
    loc = loc or {}
    self.loc = loc
    self.zoomIndex = 1
    self.art = PD.GetMapArt(loc.mapID) or false
    self.overlayList, self.artSource = nil, "base"
    if self.art then self.overlayList, self.artSource = PD.GetMapOverlays(loc.mapID) end
    local where = tostring(loc.zone or PD.GetMapName(loc.mapID) or "Unknown")
    if loc.subzone and loc.subzone ~= "" and loc.subzone ~= loc.zone then where = where .. " - " .. loc.subzone end
    local coords = PD.FormatMapCoords(loc.x, loc.y)
    self.caption:SetText(where .. (coords and ("  (" .. coords .. ")") or "  (position unavailable)"))
    if self.art then
        self.noArt:Hide()
        self.canvas:Show()
        self.hint:SetShown(loc.x ~= nil)
    else
        self.canvas:Hide()
        self.hint:Hide()
        self.noArt:SetText((loc.mapID and "No map art for this map" or "No map recorded for this death")
            .. "\n" .. where .. (coords and ("\n" .. coords) or ""))
        self.noArt:Show()
    end
    self:Layout()
    self.lastLayoutOK = self.art ~= nil
end

function PD.CreateGankMap(parent, width, height)
    local f = CreateFrame("Frame", nil, parent)
    for k, v in pairs(MapMixin) do f[k] = v end
    f.width, f.height = width, height
    f:SetSize(width, height + 16)
    f.tiles = {}
    f.overlays = {}
    f.overlayCount = 0
    f.artSource = "base"
    f.zoomIndex = 1
    f.art = false
    f.loc = {}
    f.lastLayoutOK = false

    f.viewport = CreateFrame("Frame", nil, f)
    f.viewport:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.viewport:SetSize(width, height)
    f.viewport:SetClipsChildren(true)

    local bg = f.viewport:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetAllPoints(f.viewport)
    bg:SetColorTexture(0.06, 0.06, 0.06, 1)

    f.canvas = CreateFrame("Frame", nil, f.viewport)
    f.canvas:SetClipsChildren(true)

    local pins = CreateFrame("Frame", nil, f.canvas)
    pins:SetAllPoints(f.canvas)
    pins:SetFrameLevel(f.canvas:GetFrameLevel() + 5)
    f.pinLayer = pins
    f.deathPin = pins:CreateTexture(nil, "OVERLAY")
    f.deathPin:SetTexture(DEATH_PIN)
    f.deathPin:SetSize(DEATH_PIN_SIZE, DEATH_PIN_SIZE)
    f.deathPins = { f.deathPin }
    f.startPin = pins:CreateTexture(nil, "OVERLAY")
    f.startPin:SetTexture(START_PIN)
    f.startPin:SetSize(START_PIN_SIZE, START_PIN_SIZE)

    f.noArt = f.viewport:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.noArt:SetPoint("CENTER", f.viewport, "CENTER")
    f.noArt:SetJustifyH("CENTER")

    f.caption = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.caption:SetPoint("TOPLEFT", f.viewport, "BOTTOMLEFT", 0, -2)
    f.caption:SetPoint("TOPRIGHT", f.viewport, "BOTTOMRIGHT", 0, -2)
    f.caption:SetJustifyH("LEFT")

    f.hint = f.viewport:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.hint:SetPoint("BOTTOMRIGHT", f.viewport, "BOTTOMRIGHT", -3, 3)
    f.hint:SetText("tombstone = death, star = first hit; wheel = zoom")

    f.viewport:EnableMouseWheel(true)
    f.viewport:SetScript("OnMouseWheel", function(_, delta)
        if not f.art then return end
        f.zoomIndex = math.max(1, math.min(#ZOOMS, f.zoomIndex + (delta > 0 and 1 or -1)))
        f:Layout()
    end)
    return f
end

do   -- v4.4.2: newly explored pieces show the next time a map is opened
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("MAP_EXPLORATION_UPDATED")
    ev:SetScript("OnEvent", function() PD.GankMapExplorationChanged() end)
end

-- v4.3.2: /pd pins size 50-200 | hide on|off
if PD.RegisterCommand then
    PD.RegisterCommand("pins", function(args)
        local sub = args[2] or ""
        if sub == "size" and tonumber(args[3]) then
            PD.SetSetting("mapPinSize", math.max(50, math.min(200, math.floor(tonumber(args[3])))))
            if PD.MapMarkersRender then PD.MapMarkersRender() end
            PD.Print("Map pin size " .. PD.GetSetting("mapPinSize") .. "% (pins shrink as you zoom in).")
        elseif sub == "hide" and (args[3] == "on" or args[3] == "off") then
            PD.SetSetting("mapPinHideAtMaxZoom", args[3] == "on")
            if PD.MapMarkersRender then PD.MapMarkersRender() end
            PD.Print("Hide map pins at full zoom: " .. args[3] .. ".")
        else
            PD.Print("Usage: /pd pins size 50-200 | hide on|off")
        end
    end, {
        "  /pd pins size P | hide on|off - World map pin size %, hide at full zoom",
    })
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GankMap.lua") end end
