----------------------------------------------------------------------
-- PlayerDetector v4.3.7 - Map Markers
-- Persistent map pins for PvP kills and deaths
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before MapMarkers.lua!") end

----------------------------------------------------------------------
-- Map Pin System
-- PD.mapPinData  = array of data records (always populated, survives map closed)
-- PD.mapPins     = array of live frames  (only exist while map is open)
-- PD.mapPinPool  = reusable frame pool
----------------------------------------------------------------------
PD.mapPinData = {}
PD.mapPins = {}
PD.mapPinPool = {}
PD.clusterFrames = {}
PD.clusterFramePool = {}
PD._expandedClusters = PD._expandedClusters or {}  -- persists across re-renders

local function GetMapCanvas()
    if not WorldMapFrame then return nil end
    if WorldMapFrame.GetCanvas then
        local c = WorldMapFrame:GetCanvas()
        if c then return c end
    end
    if WorldMapFrame.ScrollContainer and WorldMapFrame.ScrollContainer.Child then
        return WorldMapFrame.ScrollContainer.Child
    end
    local worldMapButton = rawget(_G, "WorldMapButton")
    if worldMapButton then
        return worldMapButton
    end
    return nil
end

local function NormalizeCoords(x, y)
    if not x or not y then return nil, nil end
    x = tonumber(x)
    y = tonumber(y)
    if not x or not y then return nil, nil end

    -- Legacy logs may store coordinates as 0-100 percentages.
    if x > 1 or y > 1 then
        x = x / 100
        y = y / 100
    end

    if x <= 0 or y <= 0 or x > 1 or y > 1 then
        return nil, nil
    end

    return x, y
end

local function SetAutoWaypoint(mapID, x, y)
    if not mapID or not x or not y then return false end
    if x <= 0 or y <= 0 or x > 1 or y > 1 then return false end
    if not C_Map or not C_Map.SetUserWaypoint then return false end

    local point
    local UiMapPointMixin = rawget(_G, "UiMapPointMixin")
    local UiMapPoint = rawget(_G, "UiMapPoint")

    if UiMapPointMixin and UiMapPointMixin.CreateFromCoordinates then
        point = UiMapPointMixin:CreateFromCoordinates(mapID, x, y)
    elseif UiMapPoint and UiMapPoint.CreateFromCoordinates then
        point = UiMapPoint:CreateFromCoordinates(mapID, x, y)
    else
        point = { uiMapID = mapID, position = { x = x, y = y } }
    end

    if not point then return false end

    local ok = pcall(C_Map.SetUserWaypoint, point)
    if ok and C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
        pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
    end

    return ok
end

----------------------------------------------------------------------
-- v4.3.2: zoom-aware pin scaling (shared with GankMap.lua)
-- Our pins are plain frames parented to the map canvas
-- (WorldMapFrame.ScrollContainer.Child), so they inherit the canvas zoom
-- and used to grow 1:1 with it, covering quest POIs. Blizzard's own pins
-- (MapCanvasPinMixin:ApplyCurrentScale in Blizzard_MapCanvas/
-- MapCanvas_DataProviderBase.lua) counter-scale instead:
--   scale = (1 / canvasScale) * Lerp(startScale, endScale,
--           Saturate(scaleFactor * canvasZoomPercent))
-- and position with offsets divided by the pin's own scale
-- (MapCanvasMixin:ApplyPinPosition). We do the same, times the user's size
-- option. v4.3.4: our pins SHRINK as you zoom in (startScale 1.0 -> endScale
-- 0.6, i.e. ~20 px at min zoom down to ~12 px at max zoom, linear in the
-- canvas zoom percent) so they get out of the way of quest icons. Only GetCanvasScale / GetCanvasZoomPercent are read,
-- with fallbacks, so map replacements that keep the MapCanvas (e.g. map
-- skins) work the same way.
----------------------------------------------------------------------
PD.MAP_PIN_SCALING = {
    scaleFactor = 1.0, startScale = 1.0, endScale = 0.6,   -- 20 px -> 12 px
    minEffective = 0.25, maxEffective = 2.5,
    -- Below Blizzard's area POIs, quest blobs/pins, vignettes, flight points.
    frameLevelType = "PIN_FRAME_LEVEL_DIG_SITE",
}

local function Saturate(v)
    if v < 0 then return 0 elseif v > 1 then return 1 end
    return v
end

local function CallNumber(obj, method)
    if not obj or type(obj[method]) ~= "function" then return nil end
    local ok, v = pcall(obj[method], obj)
    if ok and type(v) == "number" and v == v and v > 0 then return v end
    return nil
end

function PD.GetMapCanvasScale(map)
    map = map or WorldMapFrame
    if not map then return 1 end
    local s = CallNumber(map, "GetCanvasScale") or CallNumber(map.ScrollContainer, "GetCanvasScale")
    if not s and map.ScrollContainer and map.ScrollContainer.Child then
        s = CallNumber(map.ScrollContainer.Child, "GetScale")
    end
    return s or 1
end

function PD.GetMapCanvasZoomPercent(map)
    map = map or WorldMapFrame
    if not map then return 0 end
    local ok, v
    if type(map.GetCanvasZoomPercent) == "function" then
        ok, v = pcall(map.GetCanvasZoomPercent, map)
    elseif map.ScrollContainer and type(map.ScrollContainer.GetCanvasZoomPercent) == "function" then
        ok, v = pcall(map.ScrollContainer.GetCanvasZoomPercent, map.ScrollContainer)
    end
    if ok and type(v) == "number" and v == v then return Saturate(v) end
    return 0
end

function PD.GetMapPinSizeMultiplier()
    local pct = tonumber(PD.GetSetting and PD.GetSetting("mapPinSize")) or 100
    if pct < 50 then pct = 50 elseif pct > 200 then pct = 200 end
    return pct / 100
end

-- Returns pinScale (what SetScale gets) and effective on-screen multiplier.
-- endScale overrides the zoomed-in end of the curve (the gank mini map uses 2/3).
function PD.ComputeMapPinScale(canvasScale, zoomPercent, sizeMult, endScale)
    local cfg = PD.MAP_PIN_SCALING
    canvasScale = (type(canvasScale) == "number" and canvasScale > 0) and canvasScale or 1
    local t = Saturate((cfg.scaleFactor or 1) * (zoomPercent or 0))
    local e = endScale or cfg.endScale
    local eff = (sizeMult or 1) * (cfg.startScale + (e - cfg.startScale) * t)
    if eff < cfg.minEffective then eff = cfg.minEffective elseif eff > cfg.maxEffective then eff = cfg.maxEffective end
    return eff / canvasScale, eff
end

function PD.ShouldHideMapPinsAtZoom(zoomPercent)
    local hide = PD.GetSetting and PD.GetSetting("mapPinHideAtMaxZoom")
    return (hide and (zoomPercent or 0) >= 0.99) and true or false
end

function PD.GetMapPinFrameLevel(map, canvas)
    map = map or WorldMapFrame
    if map and type(map.GetPinFrameLevelsManager) == "function" then
        local okM, mgr = pcall(map.GetPinFrameLevelsManager, map)
        if okM and mgr and type(mgr.GetValidFrameLevel) == "function" then
            local ok, lvl = pcall(mgr.GetValidFrameLevel, mgr, PD.MAP_PIN_SCALING.frameLevelType)
            if ok and type(lvl) == "number" then return lvl end
        end
    end
    local base = canvas and CallNumber(canvas, "GetFrameLevel") or 1
    return base + 1
end

----------------------------------------------------------------------
-- v4.3.5: the LIVE zoom, whatever changes it.
-- OpenMap (github.com/openmap-world/openmap, Map/WorldMap.lua) keeps the map
-- inside Blizzard's WorldMapFrame: its wheel zoom writes
-- ScrollContainer.currentScale/targetScale, calls ScrollContainer.Child:SetScale
-- and then WorldMapFrame:OnCanvasScaleChanged(); its own zoom levels (whole
-- world -> deepest, x1.25 a notch) replace ScrollContainer.zoomLevels. Other
-- map addons may scale the canvas child or the whole WorldMapFrame instead.
-- So nothing here trusts one variable:
--   * on-screen multiplier = canvas:GetEffectiveScale() / UIParent:GetEffectiveScale()
--     (covers canvas scale, child SetScale, frame SetScale, UI scale);
--   * zoom progress = log(current / min) / log(max / min), current = the
--     canvas child's real scale, min/max = ScrollContainer:GetScaleForMinZoom /
--     GetScaleForMaxZoom (OpenMap's levels when it is on), i.e. linear in
--     wheel notches; fallback GetCanvasZoomPercent(), else 0.
-- Pin scale = target on-screen size / on-screen multiplier. Never a slider.
----------------------------------------------------------------------
function PD.GetMapZoomState(map, canvas)
    map = map or WorldMapFrame
    local sc = map and map.ScrollContainer
    canvas = canvas or (sc and sc.Child)
    local screen
    local ce = canvas and CallNumber(canvas, "GetEffectiveScale")
    local ue = UIParent and CallNumber(UIParent, "GetEffectiveScale")
    if ce and ue then screen = ce / ue else screen = PD.GetMapCanvasScale(map) end
    local cur = (canvas and CallNumber(canvas, "GetScale")) or (sc and CallNumber(sc, "GetCanvasScale"))
    local lo = sc and CallNumber(sc, "GetScaleForMinZoom")
    local hi = sc and CallNumber(sc, "GetScaleForMaxZoom")
    local progress
    if cur and lo and hi and hi > lo * 1.0001 then
        progress = Saturate(math.log(cur / lo) / math.log(hi / lo))
    else
        progress = PD.GetMapCanvasZoomPercent(map)
    end
    return screen, progress
end

-- OpenMap's public API (docs/api.md): CallbackHandler event
-- "OpenMap_ViewChanged" (u, v, zoom). Read-only, guarded.
local omListener = {}
function PD.HookOpenMapView()
    if PD._openMapHooked then return true end
    local OM = rawget(_G, "OpenMapAPI")
    if type(OM) ~= "table" or OM.major ~= 1 or type(OM.RegisterCallback) ~= "function" then return false end
    local ok = pcall(OM.RegisterCallback, omListener, "OpenMap_ViewChanged", function()
        if PD._NoteMapPinPath then PD._NoteMapPinPath("OpenMap_ViewChanged") end
        if PD.MapPinsRescale then PD.MapPinsRescale() end
    end)
    PD._openMapHooked = ok and true or false
    return PD._openMapHooked
end

-- Current render context, refreshed on every render / rescale.
local pinCtx = { pinScale = 1, eff = 1, canvasScale = 1, screen = 1, zoom = 0, level = 2 }
PD._mapPinCtx = pinCtx

local function RefreshPinContext(canvas)
    pinCtx.canvasScale = PD.GetMapCanvasScale(WorldMapFrame)
    pinCtx.screen, pinCtx.zoom = PD.GetMapZoomState(WorldMapFrame, canvas)
    pinCtx.pinScale, pinCtx.eff = PD.ComputeMapPinScale(pinCtx.screen, pinCtx.zoom, PD.GetMapPinSizeMultiplier())
    pinCtx.level = PD.GetMapPinFrameLevel(WorldMapFrame, canvas)
    return pinCtx
end
PD.RefreshMapPinContext = RefreshPinContext

-- Pin types prefer addon-local textures and fall back to built-in WoW art.
local PIN_TYPES = {
    PLAYER_KILL = {
        textureKey = "mapKill",
        builtinTexture = "Interface\\AddOns\\PlayerDetector\\Media\\PinKill",
        color = {1, 1, 1},
        size = 20,
        alpha = 0.9,
    },
    KILL = {  -- Backward compatibility for older saved pin type references
        textureKey = "mapKill",
        builtinTexture = "Interface\\AddOns\\PlayerDetector\\Media\\PinKill",
        color = {1, 1, 1},
        size = 20,
        alpha = 0.9,
    },
    DEATH = {
        textureKey = "mapDeath",
        builtinTexture = "Interface\\AddOns\\PlayerDetector\\Media\\PinDeathStone",   -- v4.4.4 (style: PD.DeathMarkerStyle)
        color = {1, 1, 1},
        size = 20,
        alpha = 0.9,
    },
    GANK = {
        textureKey = "mapGank",
        builtinTexture = "Interface\\AddOns\\PlayerDetector\\Media\\PinGankStart",
        color = {1, 0.6, 0.2},  -- Orange tint
        size = 24,
        alpha = 0.95,
    }
}

-- v4.4.4: texture and tint for a pin type. Death pins follow the death marker
-- option (tombstone / blood drop / skull, and a colour) unless a texture theme is picked.
local function PinArt(pinType, cfg)
    cfg = cfg or PIN_TYPES[pinType]
    if not cfg then return nil end
    if pinType == "DEATH" and PD.DeathMarkerStyle then
        local theme = PD.GetConfiguredTextureTheme and PD.GetConfiguredTextureTheme() or "builtin"
        if theme == "builtin" then
            local tex, r, g, b = PD.DeathMarkerStyle()
            return tex, r, g, b
        end
    end
    local c = cfg.color
    local ck = PD.GetColor and ((pinType == "PLAYER_KILL" or pinType == "KILL") and "pinKill" or (pinType == "GANK" and "pinGank") or nil)
    if ck then c = PD.GetColor(ck) end   -- v4.5.0: Colors tab
    return PD.ResolveTexturePath(cfg.textureKey, cfg.builtinTexture), c[1], c[2], c[3]
end
PD.MapPinArt = PinArt

local function EnforceMapPinCap()
    local maxPins = PD.MAX_MAP_PINS or 150
    while #PD.mapPinData > maxPins do
        table.remove(PD.mapPinData)  -- trim oldest (appended at end by LoadMapPinsFromDB)
    end
end

local ZONE_CODEX_MAX_MAP_ID = 2500
local ZoneCodex = nil

local function IsMapApiReady()
    if not C_Map or not C_Map.GetBestMapForUnit or not C_Map.GetMapInfo then
        return false
    end
    local playerMapID = C_Map.GetBestMapForUnit("player")
    if not playerMapID then
        return false
    end
    return C_Map.GetMapInfo(playerMapID) ~= nil
end

local function NormalizeZoneName(zoneName)
    if not zoneName then return nil end
    local s = tostring(zoneName):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    return string.lower(s)
end

local function IsZoneLikeMapID(mapID)
    if not mapID or not C_Map or not C_Map.GetMapInfo then return false end
    local info = C_Map.GetMapInfo(mapID)
    if not info or not info.mapType then return false end
    return info.mapType == 3 or info.mapType == 4
end

local function GetZoneCodex()
    if ZoneCodex then return ZoneCodex end
    ZoneCodex = { byName = {} }
    if not C_Map or not C_Map.GetMapInfo then return ZoneCodex end

    for mapID = 1, ZONE_CODEX_MAX_MAP_ID do
        local info = C_Map.GetMapInfo(mapID)
        if info and info.name and (info.mapType == 3 or info.mapType == 4) then
            local key = NormalizeZoneName(info.name)
            if key then
                local list = ZoneCodex.byName[key]
                if not list then
                    list = {}
                    ZoneCodex.byName[key] = list
                end
                list[#list + 1] = mapID
            end
        end
    end

    return ZoneCodex
end

local function ResolveMapIDFromZoneName(zoneName)
    local key = NormalizeZoneName(zoneName)
    if not key then return nil end
    local codex = GetZoneCodex()
    local list = codex.byName[key]
    if not list or #list == 0 then return nil end
    return list[1]
end

-- v4.3: shared with GankTracker.lua to give migrated gank encounters a map ID.
PD.ResolveMapIDFromZoneName = ResolveMapIDFromZoneName

local function NormalizeMapEntry(mapID, x, y, zoneName)
    local m = tonumber(mapID)
    if not m or m <= 0 or (not IsZoneLikeMapID(m)) then
        m = ResolveMapIDFromZoneName(zoneName)
        if not m then
            return nil, nil, nil
        end
    end

    x, y = NormalizeCoords(x, y)
    if not x or not y then return nil, nil, nil end

    -- Edge values are commonly bad captures (continent/ocean spillover).
    if x < 0.005 or y < 0.005 or x > 0.995 or y > 0.995 then
        return nil, nil, nil
    end

    return m, x, y
end

function PD.ReconcileMapLogsWithZoneCodex()
    if not PD.db then
        return { removed = 0, remapped = 0 }
    end

    local removedInvalid = 0
    local remapped = 0

    if PD.db.pvpKillLog then
        for _, entry in ipairs(PD.db.pvpKillLog) do
            local oldMapID = entry.mapID
            local mapID, x, y = NormalizeMapEntry(entry.mapID, entry.x, entry.y, entry.zone)
            if mapID and x and y then
                if oldMapID ~= mapID then
                    remapped = remapped + 1
                end
                entry.mapID = mapID
                entry.x = x
                entry.y = y
            else
                removedInvalid = removedInvalid + 1   -- v4.4.1: kept (no map pin), never deleted
            end
        end
    end

    if PD.db.deathLog then
        for _, entry in ipairs(PD.db.deathLog) do
            local oldMapID = entry.mapID
            local mapID, x, y = NormalizeMapEntry(entry.mapID, entry.x, entry.y, entry.zone)
            if mapID and x and y then
                if oldMapID ~= mapID then
                    remapped = remapped + 1
                end
                entry.mapID = mapID
                entry.x = x
                entry.y = y
            else
                removedInvalid = removedInvalid + 1   -- v4.4.1: kept (no map pin), never deleted
            end
        end
    end

    return { removed = 0, unmapped = removedInvalid, remapped = remapped }
end

----------------------------------------------------------------------
-- Create a visible pin frame for a data entry (only called when map is open)
----------------------------------------------------------------------
----------------------------------------------------------------------
-- v4.3.6: our pins are real MapCanvas pins when the client allows it
-- (WorldMapFrame:AcquirePin with the XML template PlayerDetectorMapPinTemplate,
-- MapPinTemplates.xml, mixin = MapCanvasPinMixin + the overrides below).
-- Then the map itself positions them (ApplyPinPosition), sets their frame
-- level (UseFrameLevelType) and calls pin:OnCanvasScaleChanged() ->
-- ApplyCurrentScale() on EVERY zoom step - Blizzard's and OpenMap's
-- (OpenMap's SetView calls map:OnCanvasScaleChanged(), "every addon's pins
-- rescaled"), and OpenMap carries map.pinPools pins into its own view in
-- combat. ApplyCurrentScale is ours: Blizzard's default is
-- 1/canvasScale * Lerp(start, end, zoomPercent) with zoomPercent linear in
-- scale, which over OpenMap's 72x range stays at ~start until very deep.
-- Plain canvas frames remain the fallback (no MapCanvasPinMixin / template).
----------------------------------------------------------------------
local PIN_TEMPLATE = "PlayerDetectorMapPinTemplate"
PD.MAP_PIN_TEMPLATE = PIN_TEMPLATE
PlayerDetectorMapPinMixin = PlayerDetectorMapPinMixin or {}   -- filled in by SetupPinMixin (XML mixin=)
local pinMixinReady = false
local pinPathCounts = {}          -- which update path fired (for /pd debug pins)
PD._mapPinPathCounts = pinPathCounts
local function NotePath(name) pinPathCounts[name] = (pinPathCounts[name] or 0) + 1; pinPathCounts._last = name end
PD._NoteMapPinPath = NotePath

local function SetupPinMixin()
    if pinMixinReady then return true end
    local base = rawget(_G, "MapCanvasPinMixin")
    if type(base) ~= "table" then return false end
    local M = PlayerDetectorMapPinMixin
    for k, v in pairs(base) do if M[k] == nil then M[k] = v end end
    M._pdBaseOnReleased = base.OnReleased
    function M:OnLoad()
        self:UseFrameLevelType(PD.MAP_PIN_SCALING.frameLevelType)
    end
    function M:OnAcquired() self.isPD = true end
    function M:OnReleased()
        if self._pdBaseOnReleased then pcall(self._pdBaseOnReleased, self) end
        self.entry, self.data, self.isCluster, self._nx, self._ny = nil, nil, nil, nil, nil
        if self.Label then self.Label:Hide() end
        if self.Bg then self.Bg:Hide() end
    end
    -- keep Ctrl+Right-Click (remove) on our pins instead of passing it to the map
    function M:CheckMouseButtonPassthrough() end
    function M:ApplyCurrentScale()
        local map = self:GetMap()
        if not map then return end
        -- one context per frame AND per canvas scale (a zoom inside the same
        -- frame changes the canvas effective scale -> recomputed)
        local now = GetTime and GetTime() or 0
        local canvas = GetMapCanvas()
        local ce = canvas and CallNumber(canvas, "GetEffectiveScale") or 0
        if pinCtx._stamp ~= now or pinCtx._stampEff ~= ce then
            RefreshPinContext(canvas)
            pinCtx._stamp, pinCtx._stampEff = now, ce
        end
        self:SetScale(pinCtx.pinScale)
        self:ApplyCurrentPosition()
        NotePath("map:OnCanvasScaleChanged -> pin:ApplyCurrentScale")
    end
    function M:OnMouseEnter()
        if self.isCluster then
            if PD._ShowClusterTooltip then PD._ShowClusterTooltip(self) end
        else
            PD.ShowMapPinTooltip(self)
        end
    end
    function M:OnMouseLeave() GameTooltip:Hide() end
    function M:OnMouseDown(button)
        if self.isCluster then
            if button == "LeftButton" and PD._ToggleCluster then PD._ToggleCluster(self) end
        elseif button == "RightButton" and IsControlKeyDown and IsControlKeyDown() then
            PD.RemoveMapPin(self)
        end
    end
    function M:OnMouseUp() end
    function M:OnClick() end
    pinMixinReady = true
    return true
end
PD._SetupMapPinMixin = SetupPinMixin

local function UseProviderPins()
    if PD._forcePlainMapPins then return false end
    if not WorldMapFrame or type(WorldMapFrame.AcquirePin) ~= "function" then return false end
    if C_XMLUtil and C_XMLUtil.GetTemplateInfo then
        local ok, info = pcall(C_XMLUtil.GetTemplateInfo, PIN_TEMPLATE)
        if not ok or not info then return false end
    end
    return SetupPinMixin()
end
PD.MapPinsUseProvider = UseProviderPins

-- Explicit sizes everywhere: the icon texture is sized and centred, never
-- SetAllPoints / native file size, so no art can draw larger than its pin.
local function StyleIcon(tex, size)
    tex:ClearAllPoints()
    tex:SetPoint("CENTER")
    tex:SetSize(size, size)
end

local function ProviderPin(entry, canvas, nx, ny, isCluster)
    local ok, pin = pcall(WorldMapFrame.AcquirePin, WorldMapFrame, PIN_TEMPLATE)
    if not ok or not pin then
        PD._mapPinProviderError = tostring(pin)
        PD._forcePlainMapPins = true          -- fall back to plain frames from now on
        return nil
    end
    pin.isCluster = isCluster and true or false
    pin._nx, pin._ny = nx, ny
    pin.normalizedX, pin.normalizedY = nx, ny
    pin:UseFrameLevelType(PD.MAP_PIN_SCALING.frameLevelType)
    pin:SetScale(pinCtx.pinScale)
    if pin.SetPosition then pin:SetPosition(nx, ny) end
    pin:ApplyCurrentScale()
    pin:Show()
    return pin
end

local function CreatePinFrame(entry, canvas, dx, dy)
    local pinConfig = PIN_TYPES[entry.pinType]
    if not pinConfig then return nil end

    if UseProviderPins() then
        local cw, ch = canvas:GetWidth(), canvas:GetHeight()
        local nx = entry.x + (dx or 0) / ((cw and cw > 0) and cw or 1)
        local ny = entry.y + (dy or 0) / ((ch and ch > 0) and ch or 1)
        local pin = ProviderPin(entry, canvas, nx, ny, false)
        if pin then
            pin:SetSize(pinConfig.size, pinConfig.size)
            local icon = pin.Icon or pin.texture
            if icon then
                StyleIcon(icon, pinConfig.size)
                local tex, r, g, b = PinArt(entry.pinType, pinConfig)
                icon:SetTexture(tex)
                icon:SetVertexColor(r, g, b)
                icon:SetAlpha(pinConfig.alpha or 1)
                icon:Show()
            end
            pin.texture = icon
            pin.entry, pin.pinType, pin.mapID = entry, entry.pinType, entry.mapID
            pin.x, pin.y, pin.data = entry.x, entry.y, entry.data
            pin._size = pinConfig.size
            return pin
        end
    end

    local pin = table.remove(PD.mapPinPool)
    if not pin then
        pin = CreateFrame("Frame", nil, canvas)
        pin.texture = pin:CreateTexture(nil, "OVERLAY")
    else
        pin:SetParent(canvas)
    end

    -- v4.3.2: inherit the canvas strata and sit at a Blizzard pin level
    -- below quest POIs (was strata HIGH / level 200, above everything).
    pin:SetFrameLevel(pinCtx.level)
    pin:SetScale(pinCtx.pinScale)

    pin:SetSize(pinConfig.size, pinConfig.size)
    StyleIcon(pin.texture, pinConfig.size)
    pin._size = pinConfig.size
    local tex, r, g, b = PinArt(entry.pinType, pinConfig)
    pin.texture:SetTexture(tex)
    pin.texture:SetVertexColor(r, g, b)
    pin.texture:SetAlpha(pinConfig.alpha or 1)

    -- Link back to data entry
    pin.entry = entry
    pin.pinType = entry.pinType
    pin.mapID = entry.mapID
    pin.x = entry.x
    pin.y = entry.y
    pin.data = entry.data

    if not pin._hooksSet then
        pin:EnableMouse(true)
        pin:SetScript("OnEnter", function(self) PD.ShowMapPinTooltip(self) end)
        pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
        pin:SetScript("OnMouseDown", function(self, button)
            if button == "RightButton" and IsControlKeyDown() then
                PD.RemoveMapPin(self)
            end
        end)
        pin._hooksSet = true
    end

    local cw = canvas:GetWidth()
    local ch = canvas:GetHeight()
    local sc = pinCtx.pinScale
    pin._cx, pin._cy = entry.x * cw + (dx or 0), -entry.y * ch + (dy or 0)   -- canvas units (rescale)
    pin:ClearAllPoints()
    -- Offsets are in the pin's own (scaled) units, as in ApplyPinPosition.
    pin:SetPoint("CENTER", canvas, "TOPLEFT", pin._cx / sc, pin._cy / sc)
    pin:Show()
    return pin
end

-- Forward declarations needed by ShowClusterFrame closures below.
local OnWorldMapChanged
local _lastRenderedMapID = nil

----------------------------------------------------------------------
-- Cluster frame helpers
----------------------------------------------------------------------
local function ReturnClusterFramesToPool()
    for _, cf in ipairs(PD.clusterFrames) do
        cf:Hide()
        cf:ClearAllPoints()
        table.insert(PD.clusterFramePool, cf)
    end
    PD.clusterFrames = {}
end

local function MakeClusterFrame(canvas)
    if UseProviderPins() then
        local cf = ProviderPin(nil, canvas, 0, 0, true)
        if cf then
            cf.bg = cf.Bg
            cf.label = cf.Label
            if cf.Icon then cf.Icon:Hide() end
            if cf.bg then cf.bg:Show() end
            if cf.label then cf.label:Show() end
            return cf
        end
    end
    local cf = table.remove(PD.clusterFramePool)
    if not cf then
        cf = CreateFrame("Frame", nil, canvas)
        cf.bg = cf:CreateTexture(nil, "BACKGROUND")
        cf.bg:SetAllPoints()
        cf.label = cf:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        cf.label:SetPoint("CENTER", 0, 0)
    else
        cf:SetParent(canvas)
    end
    cf:SetFrameLevel(pinCtx.level + 1)
    cf:SetScale(pinCtx.pinScale)
    return cf
end

function PD._clusterOnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if PD._expandedClusters[self.clusterKey] then
        GameTooltip:AddLine("|cffffff00" .. self.clusterN .. " markers|r - click to collapse", 1, 1, 1)
    else
        local kills, deaths, ganks = 0, 0, 0
        for _, idx in ipairs(self.entryList or {}) do
            local e = self.matchingRef[idx]
            if e.pinType == "PLAYER_KILL" or e.pinType == "KILL" then kills = kills + 1
            elseif e.pinType == "GANK" then ganks = ganks + 1
            else deaths = deaths + 1 end
        end
        GameTooltip:AddLine("|cffffff00" .. tostring(self.clusterN) .. " markers at this location|r", 1, 1, 1)
        if kills  > 0 then GameTooltip:AddLine("|cff00ff00  Kills: "  .. kills  .. "|r") end
        if deaths > 0 then GameTooltip:AddLine("|cffff5555  Deaths: " .. deaths .. "|r") end
        if ganks  > 0 then GameTooltip:AddLine("|cffff8800  Ganks: "  .. ganks  .. "|r") end
        GameTooltip:AddLine("|cff888888Left-click to expand|r")
    end
    GameTooltip:Show()
end

local function ShowClusterFrame(cf, clusterKey, entryList, matchingEntries, cx, cy, canvas, isCollapsed)
    local n = #entryList
    cf:SetSize(24, 24)
    cf.bg:SetColorTexture(0.05, 0.05, 0.12, 0.92)

    local hasKill, hasDeath = false, false
    for _, idx in ipairs(entryList) do
        local e = matchingEntries[idx]
        if e.pinType == "PLAYER_KILL" or e.pinType == "KILL" then hasKill = true
        else hasDeath = true end
    end

    if isCollapsed then
        cf.label:SetText(tostring(n))
        if hasKill and hasDeath then
            cf.label:SetTextColor(1, 0.7, 0)     -- orange = mixed
        elseif hasKill then
            cf.label:SetTextColor(0.2, 1, 0.2)   -- green = kills only
        else
            cf.label:SetTextColor(1, 0.3, 0.3)   -- red = deaths only
        end
    else
        -- Collapse button shown when expanded
        cf.label:SetText("x")
        cf.label:SetTextColor(0.8, 0.8, 0.8)
    end

    cf.clusterKey     = clusterKey
    cf.clusterN       = n
    cf.entryList      = entryList
    cf.matchingRef    = matchingEntries

    if not cf._hooksSet and not cf.isPD then
        cf:EnableMouse(true)
        cf:SetScript("OnEnter", PD._clusterOnEnter)
        cf:SetScript("OnLeave", function() GameTooltip:Hide() end)
        cf:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" then PD._ToggleCluster(self) end
        end)
        cf._hooksSet = true
    end

    cf._size = 24
    if cf.isPD then
        local cw, ch = canvas:GetWidth(), canvas:GetHeight()
        cf._nx, cf._ny = cx / ((cw and cw > 0) and cw or 1), cy / ((ch and ch > 0) and ch or 1)
        cf.normalizedX, cf.normalizedY = cf._nx, cf._ny
        if cf.SetPosition then cf:SetPosition(cf._nx, cf._ny) end
        cf:ApplyCurrentScale()
        cf:Show()
        return
    end
    cf._cx, cf._cy = cx, -cy
    cf:ClearAllPoints()
    cf:SetPoint("CENTER", canvas, "TOPLEFT", cx / pinCtx.pinScale, -cy / pinCtx.pinScale)
    cf:Show()
end

function PD._ShowClusterTooltip(self) PD._clusterOnEnter(self) end
function PD._ToggleCluster(self)
    if PD._expandedClusters[self.clusterKey] then
        PD._expandedClusters[self.clusterKey] = nil
    else
        PD._expandedClusters[self.clusterKey] = true
    end
    _lastRenderedMapID = nil
end

local function ReleasePinFrame(pin)
    if pin.isPD and pin.GetMap and pin:GetMap() then
        local map = pin:GetMap()
        pcall(map.RemovePin, map, pin)
        return
    end
    pin:Hide()
    pin:ClearAllPoints()
    table.insert(PD.mapPinPool, pin)
end
PD._ReleaseMapPinFrame = ReleasePinFrame

local function ClearPinsAndClusters()
    for _, pin in ipairs(PD.mapPins) do ReleasePinFrame(pin) end
    PD.mapPins = {}
    local plainClusters = {}
    for _, cf in ipairs(PD.clusterFrames) do
        if cf.isPD then ReleasePinFrame(cf) else plainClusters[#plainClusters + 1] = cf end
    end
    PD.clusterFrames = plainClusters
    ReturnClusterFramesToPool()
    if WorldMapFrame and WorldMapFrame.RemoveAllPinsByTemplate and pinMixinReady then
        pcall(WorldMapFrame.RemoveAllPinsByTemplate, WorldMapFrame, PIN_TEMPLATE)
    end
end

----------------------------------------------------------------------
-- Show tooltip for map pin
----------------------------------------------------------------------
function PD.ShowMapPinTooltip(pin)
    if not pin or not pin.data then return end

    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")

    local data = pin.data
    local pinType = pin.pinType

    -- Title
    local isKillPin = (pinType == "PLAYER_KILL" or pinType == "KILL")

    if isKillPin then
        GameTooltip:AddLine("|cff00ff00Enemy Player Kill|r", 1, 1, 1)
        GameTooltip:AddLine("Victim: " .. (data.enemyName or "Unknown"), 1, 1, 0)
        GameTooltip:AddLine("|cff77ff77You killed this enemy|r", 0.7, 1, 0.7)
    elseif pinType == "GANK" then
        GameTooltip:AddLine("|cffff8800GANKED|r", 1, 1, 1)
        if data.playerName then
            GameTooltip:AddLine("Character: |cffffffff" .. data.playerName .. "|r", 0.9, 0.7, 0.2)
        end
        GameTooltip:AddLine("Killer: " .. (data.killer or "Unknown"), 1, 0.5, 0)
        GameTooltip:AddLine("|cffffaa55Enemy ganked/camped you here|r", 1, 0.6, 0.3)
    elseif pinType == "DEATH" then
        GameTooltip:AddLine("|cffff0000Death|r", 1, 1, 1)
        if data.playerName then
            GameTooltip:AddLine("Character: |cffffffff" .. data.playerName .. "|r", 0.9, 0.3, 0.3)
        end
        GameTooltip:AddLine("Killer: " .. (data.killer or "Unknown"), 1, 0, 0)
        GameTooltip:AddLine("|cffff7777Enemy killed you here|r", 1, 0.35, 0.35)
    end

    -- Enemy class/spec
    if data.enemyClass then
        local classColor = PD.GetClassColor(data.enemyClass)
        local specText = data.enemySpec and (" " .. data.enemySpec) or ""
        GameTooltip:AddLine(classColor .. data.enemyClass .. specText .. "|r")
    end

    -- Level
    if data.enemyLevel then
        GameTooltip:AddLine("Level " .. data.enemyLevel, 0.8, 0.8, 0.8)
    end

    -- Location
    if data.zone then
        GameTooltip:AddLine("Zone: " .. data.zone, 0.7, 0.7, 0.7)
    end
    if pin.x and pin.y then
        GameTooltip:AddLine(string.format("Coords: (%.1f, %.1f)", pin.x * 100, pin.y * 100), 0.7, 0.7, 0.7)
    end

    -- Time
    if data.time then
        local timeStr = date("%H:%M:%S", data.time)
        local dateStr = date("%Y-%m-%d", data.time)
        GameTooltip:AddLine(dateStr .. " " .. timeStr, 0.6, 0.6, 0.6)
    end

    -- Streak info (for kills)
    if isKillPin and data.streak and data.streak > 1 then
        GameTooltip:AddLine("|cffffcc00Killing Spree: " .. data.streak .. "|r")
    end

    -- PvP stats (for kills)
    if isKillPin and data.enemyGuid then
        local pvpRecord = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(data.enemyGuid, data.enemyName)
        if pvpRecord then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("|cffffff00PvP History:|r", 0.8, 0.8, 0.8)
            GameTooltip:AddLine(string.format("  Kills: %d | Deaths: %d",
                pvpRecord.weKilled or 0, pvpRecord.killedUs or 0), 0.7, 0.7, 0.7)
        end
    end

    -- Attacker count (for deaths/ganks)
    if (pinType == "DEATH" or pinType == "GANK") and data.attackerCount and data.attackerCount > 0 then
        GameTooltip:AddLine(" ")
        local countColor = data.attackerCount >= 3 and "|cffff0000" or (data.attackerCount >= 2 and "|cffff8800" or "|cffff4444")
        GameTooltip:AddLine(countColor .. "Attackers: " .. data.attackerCount .. "|r", 1, 0.8, 0.8)
        if data.attackerNames and #data.attackerNames > 0 then
            GameTooltip:AddLine(table.concat(data.attackerNames, ", "), 0.8, 0.6, 0.6)
        end
    end

    -- Gank reason (for deaths/ganks)
    if (pinType == "DEATH" or pinType == "GANK") and data.reason then
        GameTooltip:AddLine(" ")
        if data.reason == "camped" then
            GameTooltip:AddLine("|cffff0000CORPSE CAMPED|r")
        elseif data.reason == "ganked" then
            GameTooltip:AddLine("|cffff8800Ganked (unfair fight)|r")
        end
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cff888888Ctrl+Right-Click to remove|r", 0.5, 0.5, 0.5)
    GameTooltip:Show()
end

----------------------------------------------------------------------
-- Remove a map pin frame and its data entry
----------------------------------------------------------------------
function PD.RemoveMapPin(pin)
    if not pin then return end
    -- Remove the data entry
    if pin.entry then
        for i, e in ipairs(PD.mapPinData) do
            if e == pin.entry then
                table.remove(PD.mapPinData, i)
                break
            end
        end
    end
    ReleasePinFrame(pin)
    for i, p in ipairs(PD.mapPins) do
        if p == pin then table.remove(PD.mapPins, i) break end
    end
end

----------------------------------------------------------------------
-- Clear all map pins (data + frames)
----------------------------------------------------------------------
function PD.ClearAllMapPins()
    for _, pin in ipairs(PD.mapPins) do ReleasePinFrame(pin) end
    PD.mapPins = {}
    PD.mapPinData = {}
end

----------------------------------------------------------------------
-- Add a kill marker (always stores data; frame created only when map open)
----------------------------------------------------------------------
function PD.AddKillMarker(mapID, x, y, enemyName, enemyClass, enemySpec, enemyLevel, enemyGuid, streak, eventTime, eventType, zoneName)
    if not mapID or not x or not y then return end
    zoneName = zoneName or GetZoneText() or "Unknown"
    mapID, x, y = NormalizeMapEntry(mapID, x, y, zoneName)
    if not mapID or not x or not y then return end

    local entry = {
        pinType = "PLAYER_KILL",
        mapID = mapID,
        x = x,
        y = y,
        data = {
            enemyName = enemyName,
            enemyClass = enemyClass,
            enemySpec = enemySpec,
            enemyLevel = enemyLevel,
            enemyGuid = enemyGuid,
            time = eventTime or time(),
            zone = zoneName,
            streak = streak or 1,
            eventType = eventType or "you_killed_enemy"
        }
    }
    table.insert(PD.mapPinData, 1, entry)
    EnforceMapPinCap()
    PD.Debug(string.format("Stored KILL marker data at (%.3f, %.3f) for %s", x, y, tostring(enemyName)))

    -- Re-render all pins so cluster offsets are recalculated with the new entry.
    if WorldMapFrame and WorldMapFrame:IsShown() then
        _lastRenderedMapID = nil  -- force ticker to re-render on next tick
    end
end

----------------------------------------------------------------------
-- Add a death marker (always stores data; frame created only when map open)
----------------------------------------------------------------------
function PD.AddDeathMarker(mapID, x, y, killer, killerClass, killerSpec, reason, eventTime, eventType, zoneName, playerName, attackerCount, attackerNames)
    if not mapID or not x or not y then return end
    zoneName = zoneName or GetZoneText() or "Unknown"
    mapID, x, y = NormalizeMapEntry(mapID, x, y, zoneName)
    if not mapID or not x or not y then return end

    local pinType = (reason == "ganked" or reason == "camped") and "GANK" or "DEATH"

    local entry = {
        pinType = pinType,
        mapID = mapID,
        x = x,
        y = y,
        data = {
            killer = killer,
            enemyClass = killerClass,
            enemySpec = killerSpec,
            time = eventTime or time(),
            zone = zoneName,
            reason = reason,
            perspective = "enemy",
            eventType = eventType or (reason == "camped" and "enemy_camped_you" or (reason == "ganked" and "enemy_ganked_you" or "enemy_killed_you")),
            playerName = playerName,
            attackerCount = attackerCount,
            attackerNames = attackerNames,
        }
    }
    table.insert(PD.mapPinData, 1, entry)
    EnforceMapPinCap()
    PD.Debug(string.format("Stored %s marker data at (%.3f, %.3f) - %s", pinType, x, y, tostring(killer)))

    -- Re-render all pins so cluster offsets are recalculated with the new entry.
    if WorldMapFrame and WorldMapFrame:IsShown() then
        _lastRenderedMapID = nil  -- force ticker to re-render on next tick
    end
end

----------------------------------------------------------------------
----------------------------------------------------------------------
-- Continuous map-view tracker
-- Runs every 0.15s while WorldMapFrame is shown; re-renders pins whenever
-- the viewed mapID changes (zoom in, zoom out, navigate to zone, etc.).
----------------------------------------------------------------------
local _mapViewTicker = nil
local _lastRenderedScale = nil   -- on-screen multiplier at the last full render (re-cluster)
local _lastTickScale = nil

local function ZoomSig()
    local screen = PD.GetMapZoomState(WorldMapFrame, GetMapCanvas())
    return screen
end

local function Differs(a, b) return not a or not b or math.abs(a - b) > math.max(1e-4, b * 0.01) end

-- v4.3.5: cheap path for live zoom: rescale + re-place the pins we have
-- (no re-clustering). Called from the scale-changed hook, the wheel hook,
-- OpenMap's ViewChanged callback and the ticker.
local function RescalePins()
    if not WorldMapFrame or not WorldMapFrame:IsShown() then return end
    local canvas = GetMapCanvas()
    if not canvas then return end
    local wasHidden = pinCtx.hidden and true or false
    RefreshPinContext(canvas)
    if PD.ShouldHideMapPinsAtZoom(pinCtx.zoom) ~= wasHidden then
        _lastRenderedMapID = nil
        OnWorldMapChanged()
        return
    end
    local s = pinCtx.pinScale
    pinCtx._stamp = GetTime and GetTime() or 0
    pinCtx._stampEff = CallNumber(canvas, "GetEffectiveScale") or 0
    for _, list in ipairs({ PD.mapPins, PD.clusterFrames }) do
        for _, f in ipairs(list) do
            if f.isPD then
                f:SetScale(s)
                f:ApplyCurrentPosition()
            elseif f._cx then
                f:SetScale(s)
                f:ClearAllPoints()
                f:SetPoint("CENTER", canvas, "TOPLEFT", f._cx / s, f._cy / s)
            end
        end
    end
end
PD.MapPinsRescale = RescalePins

local function StartMapViewTicker()
    if _mapViewTicker then return end
    -- Throttled fallback (0.15 s) for zoom paths that fire no hook.
    _mapViewTicker = C_Timer.NewTicker(0.15, function()
        if not WorldMapFrame or not WorldMapFrame:IsShown() then
            return
        end
        local currentMapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
        local scale = ZoomSig()
        if currentMapID ~= _lastRenderedMapID then
            _lastRenderedMapID = currentMapID
            _lastRenderedScale = scale
            OnWorldMapChanged()
        elseif Differs(scale, _lastRenderedScale) then
            if not Differs(scale, _lastTickScale) then
                _lastRenderedScale = scale          -- zoom settled: re-cluster at the new scale
                NotePath("ticker: zoom settled, re-cluster")
                OnWorldMapChanged()
            else
                NotePath("ticker (0.15 s fallback)")
                RescalePins()                       -- still zooming: just keep the size right
            end
        end
        _lastTickScale = scale
    end)
end

local function StopMapViewTicker()
    if _mapViewTicker then
        _mapViewTicker:Cancel()
        _mapViewTicker = nil
    end
    _lastRenderedMapID = nil
    _lastRenderedScale = nil
    _lastTickScale = nil
end

----------------------------------------------------------------------
-- Refresh map pins when map changes
----------------------------------------------------------------------
OnWorldMapChanged = function()
    if not WorldMapFrame or not WorldMapFrame:IsShown() then
        ClearPinsAndClusters()
        return
    end

    local canvas = GetMapCanvas()
    if not canvas then
        ClearPinsAndClusters()
        return
    end

    local mapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
    if not mapID then
        ClearPinsAndClusters()
        return
    end

    -- Hard lock: only render on zone-like maps.
    if not IsZoneLikeMapID(mapID) then
        ClearPinsAndClusters()
        return
    end

    local cw = canvas:GetWidth()
    local ch = canvas:GetHeight()
    if not cw or not ch or cw <= 1 or ch <= 1 then
        C_Timer.After(0.05, function()
            if WorldMapFrame and WorldMapFrame:IsShown() then
                OnWorldMapChanged()
            end
        end)
        return
    end

    ClearPinsAndClusters()

    RefreshPinContext(canvas)
    pinCtx.hidden = PD.ShouldHideMapPinsAtZoom(pinCtx.zoom)
    if pinCtx.hidden then
        return
    end

    -- Collect entries for this map
    local matchingEntries = {}
    for _, entry in ipairs(PD.mapPinData) do
        if entry.mapID == mapID then
            table.insert(matchingEntries, entry)
        end
    end

    -- Bucket into clusters by 10px cell; accumulate centroid
    -- Cluster in screen space: 10 screen px expressed in canvas units.
    local BUCKET = 10 * pinCtx.pinScale
    local clusterOrder = {}
    local clusterData  = {}
    for i, entry in ipairs(matchingEntries) do
        local bx = math.floor(entry.x * cw / BUCKET)
        local by = math.floor(entry.y * ch / BUCKET)
        local key = bx .. "," .. by
        if not clusterData[key] then
            clusterData[key] = { entries = {}, cx = 0, cy = 0 }
            table.insert(clusterOrder, key)
        end
        local c = clusterData[key]
        table.insert(c.entries, i)
        c.cx = c.cx + entry.x * cw
        c.cy = c.cy + entry.y * ch
    end
    for _, key in ipairs(clusterOrder) do
        local c = clusterData[key]
        local n = #c.entries
        c.cx = c.cx / n
        c.cy = c.cy / n
    end

    -- Render each cluster
    for _, key in ipairs(clusterOrder) do
        local c = clusterData[key]
        local n = #c.entries

        if n == 1 then
            -- Single pin: place at exact position
            local entry = matchingEntries[c.entries[1]]
            local pin = CreatePinFrame(entry, canvas, 0, 0)
            if pin then table.insert(PD.mapPins, pin) end

        elseif PD._expandedClusters[key] then
            -- Expanded: fan individual pins in a ring around the centroid
            local R = math.max(16, math.ceil(n * 22 / (2 * math.pi))) * pinCtx.pinScale
            for slot, idx in ipairs(c.entries) do
                local angle = (2 * math.pi * (slot - 1) / n) - (math.pi / 2)
                local entry = matchingEntries[idx]
                -- dx/dy is offset from the entry's own canvas position to the ring position
                local rx = c.cx + math.cos(angle) * R
                local ry = c.cy + math.sin(angle) * R
                local dx = rx - entry.x * cw
                local dy = ry - entry.y * ch
                local pin = CreatePinFrame(entry, canvas, dx, dy)
                if pin then table.insert(PD.mapPins, pin) end
            end
            -- Small collapse button at the centroid
            local cf = MakeClusterFrame(canvas)
            ShowClusterFrame(cf, key, c.entries, matchingEntries, c.cx, c.cy, canvas, false)
            table.insert(PD.clusterFrames, cf)

        else
            -- Collapsed: single badge at centroid showing count
            local cf = MakeClusterFrame(canvas)
            ShowClusterFrame(cf, key, c.entries, matchingEntries, c.cx, c.cy, canvas, true)
            table.insert(PD.clusterFrames, cf)
        end
    end
end

----------------------------------------------------------------------
-- Load pins from database
----------------------------------------------------------------------
function PD.LoadMapPinsFromDB(silent)
    if not PD.db then return end

    -- Startup can occur before map APIs are fully ready; defer instead of wiping data.
    if not IsMapApiReady() then
        if not silent then
            PD.Print("Map system not ready yet; deferring pin load...")
        end
        return false
    end

    PD.ClearAllMapPins()

    local reconcile = PD.ReconcileMapLogsWithZoneCodex and PD.ReconcileMapLogsWithZoneCodex() or { removed = 0, remapped = 0 }
    local removedInvalid = reconcile.removed or 0
    local remapped = reconcile.remapped or 0

    -- Load kill markers from pvpKillLog
    if PD.db.pvpKillLog then
        for _, entry in ipairs(PD.db.pvpKillLog) do
            if entry.mapID and entry.x and entry.y then
                PD.AddKillMarker(entry.mapID, entry.x, entry.y,
                    entry.enemy or "Unknown", entry.enemyClass, entry.enemySpec,
                    entry.enemyLevel, entry.enemyGuid, entry.streak, entry.time, entry.eventType, entry.zone)
            end
        end
    end

    -- Load death markers from deathLog
    if PD.db.deathLog then
        for _, entry in ipairs(PD.db.deathLog) do
            if entry.mapID and entry.x and entry.y then
                PD.AddDeathMarker(entry.mapID, entry.x, entry.y,
                    entry.killer or "Unknown", entry.killerClass, entry.killerSpec,
                    entry.reason, entry.time, entry.eventType, entry.zone,
                    entry.playerName, entry.attackerCount, entry.attackerNames)
            end
        end
    end

    -- If map is currently open, rebuild visible frames from loaded data now.
    if WorldMapFrame and WorldMapFrame:IsShown() then
        OnWorldMapChanged()
    end

    EnforceMapPinCap()

    if not silent then
        local killCount = (PD.db and PD.db.pvpKillLog and #PD.db.pvpKillLog) or 0
        local deathCount = (PD.db and PD.db.deathLog and #PD.db.deathLog) or 0
        local mapLoaded = (WorldMapFrame and WorldMapFrame:IsShown()) and "YES" or "NO"
        PD.Print(string.format("Pins populated: %d (kills=%d, deaths=%d)", #PD.mapPinData, killCount, deathCount))
        PD.Print(string.format("Map loaded: %s | Visible pins: %d", mapLoaded, #PD.mapPins))
        if remapped > 0 then
            PD.Print(string.format("Map codex: remapped %d entries to zone map IDs", remapped))
        end
        if removedInvalid > 0 then
            PD.Print(string.format("Map cleanup: removed %d invalid marker entries", removedInvalid))
        end
    end

    return true
end

function PD.EnsureMapPinsLoaded()
    if PD.EnsureMapPinsInitialized then
        PD.EnsureMapPinsInitialized()
    end

    if PD._mapPinsLoaded then
        if WorldMapFrame and WorldMapFrame:IsShown() then
            OnWorldMapChanged()
        end
        return true
    end

    PD._mapPinsLoadAttempts = (PD._mapPinsLoadAttempts or 0) + 1
    local loaded = PD.LoadMapPinsFromDB and PD.LoadMapPinsFromDB(true)
    if loaded then
        PD._mapPinsLoaded = true
        if WorldMapFrame and WorldMapFrame:IsShown() then
            OnWorldMapChanged()
        end
        return true
    end

    if PD._mapPinsLoadAttempts < 30 then
        PD.DriverAfter(1.0, PD.MapPinsLoadRetry)   -- v4.4.1: pooled one-shot, no closure
    end

    return false
end

function PD.MapPinsInitRetry()
    if PD.EnsureMapPinsInitialized and not PD._mapPinsInitialized then PD.EnsureMapPinsInitialized() end
end
function PD.MapPinsLoadRetry()
    if PD.EnsureMapPinsLoaded and not PD._mapPinsLoaded then PD.EnsureMapPinsLoaded() end
end
function PD.EnsureMapPinsInitialized()
    if PD._mapPinsInitialized then
        return true
    end

    PD._mapPinsInitAttempts = (PD._mapPinsInitAttempts or 0) + 1
    local ok = PD.InitializeMapPins and PD.InitializeMapPins()
    if ok then
        PD._mapPinsInitialized = true
        return true
    end

    if PD._mapPinsInitAttempts < 60 then
        PD.DriverAfter(1.0, PD.MapPinsInitRetry)   -- v4.4.1: pooled one-shot, no closure
    end

    return false
end

----------------------------------------------------------------------
-- Initialize map pin system
----------------------------------------------------------------------
function PD.InitializeMapPins()
    if not WorldMapFrame then
        -- UIParentLoadAddOn is absent on Forever; C_AddOns.LoadAddOn is the live loader.
        if C_AddOns and C_AddOns.LoadAddOn then
            pcall(C_AddOns.LoadAddOn, "Blizzard_WorldMap")
        end
    end

    if not WorldMapFrame then
        PD.Debug("WorldMapFrame not available yet; will retry initialization")
        return false
    end

    if PD._mapPinsHooksBound then
        return true
    end

    -- Hook world map events
    local function OnMapShown()
        if PD.EnsureMapPinsLoaded then
            PD.EnsureMapPinsLoaded()
        end
        _lastRenderedMapID = nil  -- force immediate re-render on open
        PD.HookOpenMapView()      -- v4.3.5: OpenMap loaded after us -> hook its callback now
        StartMapViewTicker()
        NotePath("map shown")
        OnWorldMapChanged()
    end
    -- v4.3.6: OnShow script hook too (ShowUIPanel / SetShown paths), not only the Show method.
    local lastShownAt
    local function OnMapShownOnce()
        local now = GetTime and GetTime() or 0
        if lastShownAt == now then return end
        lastShownAt = now
        OnMapShown()
    end
    hooksecurefunc(WorldMapFrame, "Show", OnMapShownOnce)
    WorldMapFrame:HookScript("OnShow", OnMapShownOnce)

    -- Return all pin frames to pool when map is closed
    WorldMapFrame:HookScript("OnHide", function()
        StopMapViewTicker()
        OnWorldMapChanged()
    end)

    if WorldMapFrame.RefreshAllDataProviders then
        hooksecurefunc(WorldMapFrame, "RefreshAllDataProviders", OnWorldMapChanged)
    end
    -- v4.3.5: follow the live zoom. Blizzard's and OpenMap's zoom both end
    -- in WorldMapFrame:OnCanvasScaleChanged(); the wheel post-hook and
    -- OpenMap's ViewChanged callback cover the rest; the ticker is the
    -- fallback. All of them only rescale (cheap); the ticker re-clusters
    -- once the zoom settles.
    if type(WorldMapFrame.OnCanvasScaleChanged) == "function" then
        hooksecurefunc(WorldMapFrame, "OnCanvasScaleChanged", function()
            NotePath("WorldMapFrame:OnCanvasScaleChanged hook")
            RescalePins()
        end)
    end
    local scroll = WorldMapFrame.ScrollContainer
    if scroll and scroll.HookScript then
        scroll:HookScript("OnMouseWheel", function()
            NotePath("ScrollContainer OnMouseWheel hook")
            RescalePins()
            C_Timer.After(0, RescalePins)       -- after the zoom handler / its first animation frame
        end)
    end
    PD.HookOpenMapView()
    SetupPinMixin()
    PD._mapPinsHooksBound = true

    -- If the map is already open when hooks are bound, start the ticker now.
    if WorldMapFrame:IsShown() then
        StartMapViewTicker()
    end

    -- Automatically populate map pins from saved logs on startup.
    C_Timer.After(0.25, function()
        if PD.EnsureMapPinsLoaded then
            PD.EnsureMapPinsLoaded()
        elseif PD.LoadMapPinsFromDB then
            PD.LoadMapPinsFromDB(true)
        end
    end)

    PD.Debug("Map pin system initialized")
    return true
end

-- Initialize when addon loads
C_Timer.After(1, function()
    if PD.EnsureMapPinsInitialized then
        PD.EnsureMapPinsInitialized()
    else
        PD.InitializeMapPins()
    end
end)

----------------------------------------------------------------------
-- v4.3.6: /pd debug pins - numbers from the live client.
----------------------------------------------------------------------
local function Num(v) return type(v) == "number" and string.format("%.3f", v) or tostring(v) end
function PD.MapPinsDebugReport(out)
    out = out or PD.Print
    local map = WorldMapFrame
    if not map then out("pins: WorldMapFrame not loaded"); return end
    local shown = map.IsShown and map:IsShown()
    out(string.format("pins: map shown=%s mapID=%s zoneLike=%s", tostring(shown),
        tostring(map.GetMapID and map:GetMapID()), tostring(map.GetMapID and IsZoneLikeMapID(map:GetMapID()))))
    local provider = UseProviderPins()
    out("pins: mode=" .. (provider and "MapCanvas pins (AcquirePin, Blizzard positions/rescales them)" or "plain canvas frames")
        .. (PD._mapPinProviderError and (" | provider error: " .. PD._mapPinProviderError) or ""))
    out("pins: OpenMap " .. (rawget(_G, "OpenMapAPI") and "loaded" or "not loaded") .. ", callback hooked=" .. tostring(PD._openMapHooked and true or false)
        .. ((rawget(_G, "OpenMapAPI") and type(rawget(_G, "OpenMapAPI").IsStitched) == "function") and (", stitched=" .. tostring(select(2, pcall(rawget(_G, "OpenMapAPI").IsStitched)))) or ""))
    local canvas = GetMapCanvas()
    local sc = map.ScrollContainer
    local okz, blzZoom = pcall(function() return map:GetCanvasZoomPercent() end)
    out(string.format("pins: canvasScale=%s canvas:GetScale()=%s minZoomScale=%s maxZoomScale=%s Blizzard zoom%%=%s",
        Num(PD.GetMapCanvasScale(map)), Num(canvas and CallNumber(canvas, "GetScale")),
        Num(sc and CallNumber(sc, "GetScaleForMinZoom")), Num(sc and CallNumber(sc, "GetScaleForMaxZoom")),
        okz and Num(blzZoom) or "error"))
    RefreshPinContext(canvas)
    out(string.format("pins: canvas eff=%s UIParent eff=%s screen mult=%s zoom progress=%s -> pin scale=%s, target %s px (x size option %d%%)",
        Num(canvas and CallNumber(canvas, "GetEffectiveScale")), Num(UIParent and CallNumber(UIParent, "GetEffectiveScale")),
        Num(pinCtx.screen), Num(pinCtx.zoom), Num(pinCtx.pinScale), Num(20 * pinCtx.eff), math.floor(PD.GetMapPinSizeMultiplier() * 100 + 0.5)))
    local ue = (UIParent and CallNumber(UIParent, "GetEffectiveScale")) or 1
    local n = 0
    for _, list in ipairs({ PD.mapPins, PD.clusterFrames }) do
        for _, f in ipairs(list) do
            n = n + 1
            if n <= 12 then
                local w = CallNumber(f, "GetWidth") or 0
                local e = CallNumber(f, "GetEffectiveScale") or 0
                local icon = f.texture or f.Icon
                local iw = icon and CallNumber(icon, "GetWidth") or 0
                local tex = icon and icon.GetTexture and icon:GetTexture() or "-"
                out(string.format("  #%d %s %s: frame %.0f px, on screen %.1f px, icon %.1f px, level %s, tex %s",
                    n, f.isPD and "pin" or "frame", f.isCluster and "cluster" or tostring(f.pinType or "cluster"),
                    w, w * e / ue, iw * e / ue, tostring(f.GetFrameLevel and f:GetFrameLevel()), tostring(tex)))
            end
        end
    end
    out(string.format("pins: %d pin(s)/cluster(s) drawn, %d stored", n, #PD.mapPinData))
    local paths = {}
    for k, v in pairs(pinPathCounts) do if k ~= "_last" then paths[#paths + 1] = k .. " x" .. v end end
    table.sort(paths)
    out("pins: update paths fired: " .. (#paths > 0 and table.concat(paths, "; ") or "none yet") .. (pinPathCounts._last and (" | last: " .. pinPathCounts._last) or ""))
    if not shown then out("pins: open the map (and zoom) first, then run /pd debug pins again") end
end

-- v4.3.2: exposed for tests and for the options panel (size / hide toggles).
PD.MapMarkersRender = function() _lastRenderedMapID = nil; OnWorldMapChanged() end
PD._CreateMapPinFrame = CreatePinFrame

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("MapMarkers.lua") end end
