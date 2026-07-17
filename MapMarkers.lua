----------------------------------------------------------------------
-- PlayerDetector v4.1 - Map Markers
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

-- Pin types with distinct appearances using built-in WoW textures
-- No custom textures needed - uses raid target icons and built-in UI elements
local PIN_TYPES = {
    PLAYER_KILL = {
        texture = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1",  -- Yellow star (tinted green)
        color = {0, 1, 0},  -- Green tint
        size = 20,
        alpha = 0.9,
    },
    KILL = {  -- Backward compatibility for older saved pin type references
        texture = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1",
        color = {0, 1, 0},
        size = 20,
        alpha = 0.9,
    },
    DEATH = {
        texture = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_6",  -- Skull
        color = {1, 0.2, 0.2},  -- Bright red tint
        size = 20,
        alpha = 0.9,
    },
    GANK = {
        texture = "Interface\\RaidFrame\\ReadyCheck-NotReady",  -- Red X
        color = {1, 0.5, 0},  -- Orange tint
        size = 24,
        alpha = 0.95,
    }
}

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
        local cleaned = {}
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
                table.insert(cleaned, entry)
            else
                removedInvalid = removedInvalid + 1
            end
        end
        PD.db.pvpKillLog = cleaned
    end

    if PD.db.deathLog then
        local cleaned = {}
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
                table.insert(cleaned, entry)
            else
                removedInvalid = removedInvalid + 1
            end
        end
        PD.db.deathLog = cleaned
    end

    return { removed = removedInvalid, remapped = remapped }
end

----------------------------------------------------------------------
-- Create a visible pin frame for a data entry (only called when map is open)
----------------------------------------------------------------------
local function CreatePinFrame(entry, canvas, dx, dy)
    local pinConfig = PIN_TYPES[entry.pinType]
    if not pinConfig then return nil end

    local pin = table.remove(PD.mapPinPool)
    if not pin then
        pin = CreateFrame("Frame", nil, canvas)
        pin.texture = pin:CreateTexture(nil, "OVERLAY")
        pin.texture:SetAllPoints()
    else
        pin:SetParent(canvas)
    end

    pin:SetFrameStrata("HIGH")
    pin:SetFrameLevel(200)

    pin:SetSize(pinConfig.size, pinConfig.size)
    pin.texture:SetTexture(pinConfig.texture)
    pin.texture:SetVertexColor(unpack(pinConfig.color))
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
    pin:ClearAllPoints()
    pin:SetPoint("CENTER", canvas, "TOPLEFT",
        entry.x * cw + (dx or 0),
        -entry.y * ch + (dy or 0))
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
    cf:SetFrameStrata("HIGH")
    cf:SetFrameLevel(210)
    return cf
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

    if not cf._hooksSet then
        cf:EnableMouse(true)
        cf:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if PD._expandedClusters[self.clusterKey] then
                GameTooltip:AddLine("|cffffff00" .. self.clusterN .. " markers|r - click to collapse", 1, 1, 1)
            else
                local kills, deaths, ganks = 0, 0, 0
                for _, idx in ipairs(self.entryList) do
                    local e = self.matchingRef[idx]
                    if e.pinType == "PLAYER_KILL" or e.pinType == "KILL" then kills = kills + 1
                    elseif e.pinType == "GANK" then ganks = ganks + 1
                    else deaths = deaths + 1 end
                end
                GameTooltip:AddLine("|cffffff00" .. self.clusterN .. " markers at this location|r", 1, 1, 1)
                if kills  > 0 then GameTooltip:AddLine("|cff00ff00  Kills: "  .. kills  .. "|r") end
                if deaths > 0 then GameTooltip:AddLine("|cffff5555  Deaths: " .. deaths .. "|r") end
                if ganks  > 0 then GameTooltip:AddLine("|cffff8800  Ganks: "  .. ganks  .. "|r") end
                GameTooltip:AddLine("|cff888888Left-click to expand|r")
            end
            GameTooltip:Show()
        end)
        cf:SetScript("OnLeave", function() GameTooltip:Hide() end)
        cf:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" then
                if PD._expandedClusters[self.clusterKey] then
                    PD._expandedClusters[self.clusterKey] = nil
                else
                    PD._expandedClusters[self.clusterKey] = true
                end
                _lastRenderedMapID = nil  -- force the ticker to re-render
            end
        end)
        cf._hooksSet = true
    end

    cf:ClearAllPoints()
    cf:SetPoint("CENTER", canvas, "TOPLEFT", cx, -cy)
    cf:Show()
end

local function ClearPinsAndClusters()
    for _, pin in ipairs(PD.mapPins) do
        pin:Hide()
        pin:ClearAllPoints()
        table.insert(PD.mapPinPool, pin)
    end
    PD.mapPins = {}
    ReturnClusterFramesToPool()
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
    pin:Hide()
    pin:ClearAllPoints()
    table.insert(PD.mapPinPool, pin)
    for i, p in ipairs(PD.mapPins) do
        if p == pin then table.remove(PD.mapPins, i) break end
    end
end

----------------------------------------------------------------------
-- Clear all map pins (data + frames)
----------------------------------------------------------------------
function PD.ClearAllMapPins()
    for _, pin in ipairs(PD.mapPins) do
        pin:Hide()
        pin:ClearAllPoints()
        table.insert(PD.mapPinPool, pin)
    end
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

local function StartMapViewTicker()
    if _mapViewTicker then return end
    _mapViewTicker = C_Timer.NewTicker(0.15, function()
        if not WorldMapFrame or not WorldMapFrame:IsShown() then
            return
        end
        local currentMapID = WorldMapFrame.GetMapID and WorldMapFrame:GetMapID()
        if currentMapID ~= _lastRenderedMapID then
            _lastRenderedMapID = currentMapID
            OnWorldMapChanged()
        end
    end)
end

local function StopMapViewTicker()
    if _mapViewTicker then
        _mapViewTicker:Cancel()
        _mapViewTicker = nil
    end
    _lastRenderedMapID = nil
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

    -- Collect entries for this map
    local matchingEntries = {}
    for _, entry in ipairs(PD.mapPinData) do
        if entry.mapID == mapID then
            table.insert(matchingEntries, entry)
        end
    end

    -- Bucket into clusters by 10px cell; accumulate centroid
    local BUCKET = 10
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
            local R = math.max(16, math.ceil(n * 22 / (2 * math.pi)))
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
        C_Timer.After(1.0, function()
            if PD and PD.EnsureMapPinsLoaded and not PD._mapPinsLoaded then
                PD.EnsureMapPinsLoaded()
            end
        end)
    end

    return false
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
        C_Timer.After(1.0, function()
            if PD and PD.EnsureMapPinsInitialized and not PD._mapPinsInitialized then
                PD.EnsureMapPinsInitialized()
            end
        end)
    end

    return false
end

----------------------------------------------------------------------
-- Initialize map pin system
----------------------------------------------------------------------
function PD.InitializeMapPins()
    if not WorldMapFrame then
        if UIParentLoadAddOn then
            pcall(UIParentLoadAddOn, "Blizzard_WorldMap")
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
    hooksecurefunc(WorldMapFrame, "Show", function()
        if PD.EnsureMapPinsLoaded then
            PD.EnsureMapPinsLoaded()
        end
        _lastRenderedMapID = nil  -- force immediate re-render on open
        StartMapViewTicker()
        OnWorldMapChanged()
    end)

    -- Return all pin frames to pool when map is closed
    WorldMapFrame:HookScript("OnHide", function()
        StopMapViewTicker()
        OnWorldMapChanged()
    end)

    if WorldMapFrame.RefreshAllDataProviders then
        hooksecurefunc(WorldMapFrame, "RefreshAllDataProviders", OnWorldMapChanged)
    end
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
