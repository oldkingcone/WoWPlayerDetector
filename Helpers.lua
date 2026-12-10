local _, NS = ...

-- Export helper namespace for cross-file wiring
_G.PlayerDetectorHelpers = NS
----------------------------------------------------------------------
-- Player GUID normalization (for PvP record keys)
----------------------------------------------------------------------
function NS.NormalizePlayerGUID(guid)
    if not guid then return nil end
    return tostring(guid):upper()
end
-- Ensure global marker data table exists
if not _G.PD_PvPKillMarkerData then
    _G.PD_PvPKillMarkerData = {}
end
-- Ensure PD_PREFIX is defined
PD_PREFIX = PD_PREFIX or "|cff99ccff[PlayerDetector]|r "
----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Helpers.lua — Utility functions shared across modules.
----------------------------------------------------------------------

local str_format     = NS.str_format or (string and string.format) or (_G.string and _G.string.format)
local math_floor     = NS.math_floor or math.floor
local time           = NS.time or _G.time
local GetZoneText    = NS.GetZoneText or _G.GetZoneText
local GetSubZoneText = NS.GetSubZoneText or _G.GetSubZoneText
local UnitHealth     = NS.UnitHealth or _G.UnitHealth
local UnitHealthMax  = NS.UnitHealthMax or _G.UnitHealthMax
local C_NamePlate    = NS.C_NamePlate or _G.C_NamePlate
local band           = NS.band or (_G.bit and _G.bit.band)

----------------------------------------------------------------------
local PD_PREFIX = "|cff00ccff[PD]|r "

function NS.ColorText(text, r, g, b)
    if not str_format then
        return tostring(text or "")
    end
    return str_format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, text)
end

function NS.PrintMsg(msg)
    local pdc = _G.PlayerDetector   -- v4.4.0: categorized chat router (Utils.lua)
    if pdc and pdc.Chat then return pdc.Chat(nil, msg, PD_PREFIX) end
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(PD_PREFIX .. msg)
    else
        print(PD_PREFIX .. msg)
    end
end

local PD_DEBUG_PREFIX = "|cffff8800[PD-DBG]|r "
function NS.DebugMsg(msg)
    if not NS.debugMode then return end
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(PD_DEBUG_PREFIX .. tostring(msg))
    else
        print(PD_DEBUG_PREFIX .. tostring(msg))
    end
end

function NS.ShortTime(epoch)
    local diff = time() - epoch
    if diff < 60 then return diff .. "s ago" end
    if diff < 3600 then return math_floor(diff / 60) .. "m ago" end
    if diff < 86400 then return math_floor(diff / 3600) .. "h ago" end
    return math_floor(diff / 86400) .. "d ago"
end

function NS.GetReaction(unit)
    -- UnitIsEnemy is the most reliable hostile check, especially for
    -- nameplate units where UnitReaction can return nil or neutral.
    if UnitIsEnemy(unit, "player") then return "hostile" end
    local reaction = NS.API_UnitReaction(unit, "player")
    if not reaction then return "neutral" end
    if reaction <= 2 then return "hostile" end
    if reaction >= 5 then return "friendly" end
    return "neutral"
end

-- Cache class-color escape strings
local classColorCache = {}
function NS.ClassColor(englishClass)
    local cached = classColorCache[englishClass]
    if cached then return cached end
    local cc = RAID_CLASS_COLORS[englishClass]
    if cc then
        cached = str_format("|cff%02x%02x%02x", cc.r * 255, cc.g * 255, cc.b * 255)
    else
        cached = "|cffffffff"
    end
    classColorCache[englishClass] = cached
    return cached
end

function NS.IsInExcludedZone()
    if not NS.db then return false end
    local zone = GetZoneText() or ""
    local sub  = GetSubZoneText() or ""
    return NS.db.excludedZones[zone] or NS.db.excludedZones[sub] or false
end

function NS.IsInBattleground()
    if C_PvP and C_PvP.IsBattleground then
        return C_PvP.IsBattleground()
    end
    local _, instanceType = IsInInstance()
    return instanceType == "pvp"
end

function NS.RefreshZonePause()
    local was = NS.scanPaused
    NS.scanPaused = NS.IsInExcludedZone()
    NS.inBattleground = NS.IsInBattleground()
    if NS.scanPaused and not was then
        NS.PrintMsg(NS.ColorText("Scanning paused", 0.6, 0.6, 0.6) .. " (" .. (GetZoneText() or "city") .. " is excluded).")
    elseif not NS.scanPaused and was then
        NS.PrintMsg("Scanning resumed.")
    end
    if NS.inBattleground then
        NS.PrintMsg(NS.ColorText("Battleground mode", 0.4, 0.8, 1) .. " — alerts suppressed, idle callouts active.")
    end
    -- Refresh highlights whenever zone state changes
    C_Timer.After(0.5, NS.RefreshAllHighlights)
end

----------------------------------------------------------------------
-- GUID / flag helpers
----------------------------------------------------------------------
function NS.IsPlayerByGUID(guid)
    if not guid then return false end
    return guid:byte(1) == 80 -- 'P'
end

function NS.IsPlayerByFlags(flags)
    if not flags then return false end
    return band(flags, NS.FLAG_TYPE_PLAYER) > 0
end

----------------------------------------------------------------------
-- Health from Plater nameplate frame (falls back to WoW API)
----------------------------------------------------------------------
function NS.GetHealthFromPlate(unit)
    if not C_NamePlate then
        return UnitHealth(unit), UnitHealthMax(unit)
    end
    local plate = C_NamePlate.GetNamePlateForUnit(unit)
    if plate then
        local uf = plate.unitFrame
        if uf and uf.healthBar then
            local bar = uf.healthBar
            local val = bar.currentHealth or bar:GetValue()
            local _, maxVal = bar:GetMinMaxValues()
            if val and maxVal and maxVal > 0 then
                return val, maxVal
            end
        end
        uf = plate.UnitFrame
        if uf and uf.healthBar then
            local bar = uf.healthBar
            local val = bar:GetValue()
            local _, maxVal = bar:GetMinMaxValues()
            if val and maxVal and maxVal > 0 then
                return val, maxVal
            end
        end
    end
    return UnitHealth(unit), UnitHealthMax(unit)
end

-- Add a map marker (waypoint) at the given mapID, x, y, with an optional label
function NS.AddMapMarker(mapID, x, y, label)
    -- C_Map.CanSetUserWaypoint does not exist on Forever; rely on SetUserWaypoint's result instead.
    if not mapID or not x or not y or not C_Map or not C_Map.SetUserWaypoint then
        return false
    end
    local UiMapPointMixin = rawget(_G, 'UiMapPointMixin')
    if not UiMapPointMixin or not UiMapPointMixin.CreateFromCoordinates then
        NS.PrintMsg("Cannot set map marker: UiMapPointMixin unavailable.")
        return false
    end
    local point = UiMapPointMixin:CreateFromCoordinates(mapID, x, y)
    local okSet, wasSet = pcall(C_Map.SetUserWaypoint, point)
    if not okSet or wasSet == false then
        NS.PrintMsg("Cannot set map marker: waypoints not supported on this map.")
        return false
    end
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
        C_SuperTrack.SetSuperTrackedUserWaypoint(true)
    end
    if label then
        NS.PrintMsg("Map marker set: " .. label .. string.format(" (%.1f, %.1f)", x * 100, y * 100))
    end
    return true
end

-- Place a PvP kill marker on the map
function NS.AddPvPKillMarker(mapID, x, y, enemyName)
    if not mapID or not x or not y then
        NS.PrintMsg("Cannot set PvP kill marker: missing mapID, x, or y")
        return false
    end

    -- Validate coordinates are normalized (0-1 range)
    if x < 0 or x > 1 or y < 0 or y > 1 then
        NS.PrintMsg(string.format("Cannot set PvP kill marker: invalid coordinates (%.2f, %.2f) - must be 0-1 range", x, y))
        return false
    end

    local label = "PvP Kill: " .. (enemyName or "Unknown")

    -- Check if C_Map APIs are available
    -- C_Map.CanSetUserWaypoint does not exist on Forever; the pcall'd SetUserWaypoint below reports failure.
    if not C_Map or not C_Map.SetUserWaypoint then
        NS.PrintMsg("Cannot set PvP kill marker: C_Map API unavailable (Classic version?)")
        return false
    end

    -- Try to create waypoint using UiMapPoint
    local UiMapPoint = rawget(_G, 'UiMapPoint')
    local point = nil

    if UiMapPoint and UiMapPoint.CreateFromCoordinates then
        -- Retail/modern API
        point = UiMapPoint:CreateFromCoordinates(mapID, x, y)
    elseif C_Map.GetPlayerMapPosition then
        -- Alternative: use simple table structure for Classic-compatible maps
        point = { uiMapID = mapID, position = { x = x, y = y } }
    else
        NS.PrintMsg("Cannot set PvP kill marker: no compatible waypoint API found")
        return false
    end

    if not point then
        NS.PrintMsg("Cannot set PvP kill marker: failed to create map point")
        return false
    end

    -- Set the waypoint
    local success = pcall(C_Map.SetUserWaypoint, point)
    if not success then
        NS.PrintMsg("Cannot set PvP kill marker: SetUserWaypoint failed")
        return false
    end

    -- Enable supertracking if available
    if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
        pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
    end

    -- Store tooltip data for this marker
    local key = string.format("%d:%.1f:%.1f", mapID, x, y)
    _G.PD_PvPKillMarkerData[key] = { enemy = enemyName }

    NS.PrintMsg("PvP kill marker set: " .. label .. string.format(" (%.1f, %.1f)", x * 100, y * 100))
    return true
end

----------------------------------------------------------------------
-- PvP Kill Tracking Helper
----------------------------------------------------------------------
-- Tracks and retrieves PvP kill/death stats for enemy players
local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
local function IsUsablePlayerIdentity(value)
    return not (issecretvalue and issecretvalue(value)) and value ~= nil
end

function NS.GetPvPRecordKey(guid, name)
    if IsUsablePlayerIdentity(guid) then
        return NS.NormalizePlayerGUID(guid)
    end

    if not IsUsablePlayerIdentity(name) then return nil end
    local normalizedName = tostring(name):gsub("^%s+", ""):gsub("%s+$", "")
    -- v4.5.10: the key is the full "First Last" (no quotes, no realm suffix)
    if PD and PD.SplitName then normalizedName = PD.SplitName(normalizedName) or normalizedName end
    if normalizedName == "" then return nil end
    return "NAME:" .. string.upper(normalizedName)
end

local function GetOrCreatePvPRecord(guid, name)
    if not PD or not PD.db then return nil end
    PD.db.pvpRecord = PD.db.pvpRecord or {}
    local key = NS.GetPvPRecordKey(guid, name)
    if not key then return nil end
    local record = PD.db.pvpRecord[key]
    if not record then
        record = { killedUs = 0, weKilled = 0, reasons = {}, guid = key }
        PD.db.pvpRecord[key] = record
    end
    return record
end

local variantCache, variantN = {}, 0
local function NameVariants(name)
    if not IsUsablePlayerIdentity(name) then return nil end
    local v = type(name) == "string" and variantCache[name]
    if v then return v[1], v[2], v[3], v[4], v[5], v[6] end
    local nameKey = NS.GetPvPRecordKey(nil, name)
    local shortName = (PD and PD.SplitName and PD.SplitName(name)) or string.match(name, "^[^-]+") or name
    local upperName = string.upper(name)
    local upperShort = string.upper(shortName)
    local lowerName = string.lower(name)
    local lowerShort = string.lower(shortName)
    if type(name) == "string" then
        if variantN >= 256 then variantCache = {}; variantN = 0 end
        variantCache[name] = { nameKey or false, shortName, upperName, upperShort, lowerName, lowerShort }
        variantN = variantN + 1
    end
    return nameKey, shortName, upperName, upperShort, lowerName, lowerShort
end

local function GetPvPRecordByGuidOrName(guid, name)
    if not PD or not PD.db or not PD.db.pvpRecord then return nil, nil end

    local pvp = PD.db.pvpRecord
    local norm = IsUsablePlayerIdentity(guid) and NS.NormalizePlayerGUID(guid) or nil

    if norm and pvp[norm] then
        return pvp[norm], norm
    end
    if IsUsablePlayerIdentity(guid) and pvp[guid] then
        return pvp[guid], guid
    end
    -- v4.4.1: the name variants are derived only after the GUID lookups
    -- missed, and cached per name (transient, wiped past 256 names).
    local nameKey, shortName, upperName, upperShort, lowerName, lowerShort = NameVariants(name)
    if nameKey and pvp[nameKey] then
        return pvp[nameKey], nameKey
    end
    if IsUsablePlayerIdentity(name) and pvp[name] then
        return pvp[name], name
    end
    if shortName and pvp[shortName] then
        return pvp[shortName], shortName
    end
    if upperName and pvp[upperName] then
        return pvp[upperName], upperName
    end
    if upperShort and pvp[upperShort] then
        return pvp[upperShort], upperShort
    end
    if lowerName and pvp[lowerName] then
        return pvp[lowerName], lowerName
    end
    if lowerShort and pvp[lowerShort] then
        return pvp[lowerShort], lowerShort
    end
    -- v4.5.10: a record saved by 4.5.9 and older under the first name only still answers to "First Last"
    -- (the caller re-keys it to the GUID, so it is adopted once and history is kept)
    if shortName and string.find(shortName, " ", 1, true) then
        local first = string.match(shortName, "^(%S+)")
        if first then
            local lk = "NAME:" .. string.upper(first)
            if pvp[lk] then return pvp[lk], lk end
            if pvp[first] then return pvp[first], first end
        end
    end

    return nil, norm or (IsUsablePlayerIdentity(guid) and guid or nil)
end

NS.GetPvPRecordByGuidOrName = GetPvPRecordByGuidOrName
if PD then
    PD.GetPvPRecordByGuidOrName = function(guid, name)
        local rec = GetPvPRecordByGuidOrName(guid, name)
        return rec
    end
end

function NS.PrintPvPStats(name, guid, context)
    if not name then return end
    local rec = GetPvPRecordByGuidOrName(guid, name)
    local kills = rec and (rec.weKilled or 0) or 0
    local deaths = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)) or 0

    local status = "even"
    local statusColor = NS.ColorText("(even)", 1, 1, 0.4)
    if kills > deaths then
        status = "winning"
        statusColor = NS.ColorText("(winning)", 0.3, 1, 0.3)
    elseif deaths > kills then
        status = "losing"
        statusColor = NS.ColorText("(losing)", 1, 0.3, 0.3)
    end

    local ctx = context and (" [" .. context .. "]") or ""
    NS.PrintMsg(str_format("PvP Stats%s vs %s: %dk/%dd %s", ctx, name, kills, deaths, statusColor))

    local ku = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or rec.killedUs) or 0
    if rec and ku >= 3 then
        NS.PrintMsg(NS.ColorText("CAMP ALERT: this player has killed you " .. ku .. "x", 1, 0.2, 0.2))
    elseif rec and ku >= 2 then
        NS.PrintMsg(NS.ColorText("GANK ALERT: this player has killed you " .. ku .. "x", 1, 0.45, 0.2))
    end
end

function NS.RecordPvPKill(enemyName, enemyClass, enemyLevel, guid)
    if not IsUsablePlayerIdentity(guid) then guid = UnitGUID and UnitGUID("target") or nil end
    if not IsUsablePlayerIdentity(guid) and IsUsablePlayerIdentity(NS.lastEnemyGUID) then guid = NS.lastEnemyGUID end
    local safeGuid = IsUsablePlayerIdentity(guid) and guid or nil
    if not safeGuid and not IsUsablePlayerIdentity(enemyName) then return false end

    -- Get enemy spec from playersByGUID
    local enemySpec = nil
    if safeGuid and PD and PD.playersByGUID and PD.playersByGUID[safeGuid] then
        enemySpec = PD.playersByGUID[safeGuid].spec
    end

    local rec = GetOrCreatePvPRecord(safeGuid, enemyName)
    if not rec then return false end
    rec.weKilled = (rec.weKilled or 0) + 1
    local now = time()
    local zone = GetZoneText() or "Unknown"
    local subzone = GetSubZoneText and GetSubZoneText() or ""

    -- Get coordinates - FIX: Store normalized coordinates (0-1 range) instead of scaled values
    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local x, y = 0, 0
    if mapID and C_Map.GetPlayerMapPosition then
        local pos = C_Map.GetPlayerMapPosition(mapID, "player")
        if pos then
            -- Store NORMALIZED coordinates (0-1 range) - DO NOT multiply by 100 here
            x, y = pos:GetXY()
            -- Round to 3 decimal places for storage (e.g., 0.456 instead of 45.6)
            x = math_floor(x * 1000) / 1000
            y = math_floor(y * 1000) / 1000
        end
    end
    -- Track time of day
    local hour = tonumber(date("%H"))
    local minute = tonumber(date("%M"))
    -- Track kill streaks
    rec.streak = (rec.streak or 0) + 1
    rec.lastKillTime = now
    -- Track kills by zone
    if not rec.killsByZone then rec.killsByZone = {} end
    rec.killsByZone[zone] = (rec.killsByZone[zone] or 0) + 1
    -- Store metrics in reasons
    local entry = {
        time = now,
        reason = "killed_by_us",
        eventType = "you_killed_enemy",
        zone = zone,
        subzone = subzone,
        x = x,
        y = y,
        hour = hour,
        minute = minute,
        class = enemyClass,
        level = enemyLevel,
        streak = rec.streak or 0,
        killsInZone = rec.killsByZone and rec.killsByZone[zone] or 1,
        enemy = enemyName,
        guid = safeGuid
    }
    if not rec.reasons then rec.reasons = {} end
    table.insert(rec.reasons, 1, entry)
    -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    -- Log to global PvP kill log with enhanced data
    if PD and PD.db then
        local killLogEntry = {
            enemy = enemyName,
            enemyGuid = safeGuid,
            enemyClass = enemyClass,
            enemySpec = enemySpec,
            enemyLevel = enemyLevel,
            eventType = "you_killed_enemy",
            zone = zone,
            mapID = mapID,
            x = x,
            y = y,
            time = now,
            streak = PD.killStreak or 1,
            deaths = (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)
        }
        PD.db.pvpKillLog = PD.db.pvpKillLog or {}
        table.insert(PD.db.pvpKillLog, 1, killLogEntry)
        -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    end

    -- Chat announcement
    if PD and PD.AnnouncePvPKill then
        PD.AnnouncePvPKill(enemyName, enemyClass, enemySpec)
    end

    -- Always show PvP record in default chat on kill
    NS.PrintPvPStats(enemyName, safeGuid, "kill")

    return true
end

function NS.GetPvPStatsString(guid)
    local targetName = UnitName and UnitName("target") or nil
    if not IsUsablePlayerIdentity(guid) then guid = UnitGUID and UnitGUID("target") or nil end
    if not IsUsablePlayerIdentity(guid) and IsUsablePlayerIdentity(NS.lastEnemyGUID) then guid = NS.lastEnemyGUID end
    if not IsUsablePlayerIdentity(guid) and not IsUsablePlayerIdentity(targetName) then return nil end
    local rec = GetPvPRecordByGuidOrName(guid, targetName)
    if rec then
        return "PvP: " .. (rec.weKilled or 0) .. " kills / " .. ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)) .. " deaths"
    end
    return nil
end

function NS.GetPvPKillMarkerTooltip(mapID, x, y)
    local key = string.format("%d:%.1f:%.1f", mapID, x, y)
    return _G.PD_PvPKillMarkerData and _G.PD_PvPKillMarkerData[key]
end

-- Attach helpers to PD for global access
if PD then
    -- (Moved to Core.lua for guaranteed assignment after all modules loaded)
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Helpers.lua") end end
