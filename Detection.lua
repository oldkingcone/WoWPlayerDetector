----------------------------------------------------------------------
-- PlayerDetector v4.0 - Detection
-- Enemy scanning and targeting alerts
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before Detection.lua!") end

local STEALTH_CAPABLE_CLASSES = {
    ROGUE = true,
    DRUID = true,
}

local function MatchKeyword(value, keywords)
    if not value or not keywords then return false end
    local lower = string.lower(value)
    for _, keyword in ipairs(keywords) do
        if string.find(lower, keyword, 1, true) then
            return true
        end
    end
    return false
end

local function NormalizeMobName(name)
    if not name then return nil end
    local n = tostring(name)
    -- Support list entries that include source disambiguation like "(guard)".
    n = n:gsub("%s*%b()", "")
    n = n:gsub("%s+", " ")
    n = n:gsub("^%s+", ""):gsub("%s+$", "")
    if n == "" then return nil end
    return n
end

local STEALTH_DETECTOR_FUZZY_PREFIXES = {
    "officer ",
    "thief catcher ",
}

local function MatchesStealthDetectorFuzzyName(name)
    local normalized = NormalizeMobName(name)
    if not normalized then return false end

    local lower = string.lower(normalized)
    for _, prefix in ipairs(STEALTH_DETECTOR_FUZZY_PREFIXES) do
        if string.find(lower, prefix, 1, true) == 1 then
            return true
        end
    end

    return false
end

local function GetStealthDetectorReason(unit, name)
    if not name then return nil end

    if name and PD.STEALTH_DETECTOR_MOB_NAMES and PD.STEALTH_DETECTOR_MOB_NAMES[name] then
        return "guard-profile"
    end

    local normalized = NormalizeMobName(name)
    if normalized and PD.STEALTH_DETECTOR_MOB_NAMES and PD.STEALTH_DETECTOR_MOB_NAMES[normalized] then
        return "guard-profile"
    end

    if MatchesStealthDetectorFuzzyName(name) then
        return "name-fuzzy-prefix"
    end

    if name and MatchKeyword(name, PD.STEALTH_DETECTOR_MOB_KEYWORDS) then
        return "name-keyword"
    end

    return nil
end

local function ShouldTrackStealthDetectorMobs()
    if not PD.playerClass and PD.CachePlayerSpec then
        PD.CachePlayerSpec()
    end
    return STEALTH_CAPABLE_CLASSES[PD.playerClass or ""] == true
end

local function BuildStealthDetectorScanUnits()
    local units = { "target", "mouseover", "focus" }
    for i = 1, 5 do
        units[#units + 1] = "boss" .. i
        units[#units + 1] = "arena" .. i
    end
    for i = 1, 40 do
        units[#units + 1] = "nameplate" .. i
    end
    return units
end

local function ReadUnitPosition(unit)
    if not UnitPosition then return nil, nil, nil end
    local mapID, x, y = UnitPosition(unit)
    if not mapID or not x or not y then return nil, nil, nil end
    return mapID, x, y
end

local function IsPvpFlaggedUnit(unit)
    return (UnitIsPVP and UnitIsPVP(unit)) or (UnitIsPVPFreeForAll and UnitIsPVPFreeForAll(unit)) or false
end

local function IsTrapBaitCandidate(level)
    local enemyLevel = tonumber(level)
    if not enemyLevel or enemyLevel <= 0 then return false end

    local playerLevel = UnitLevel and UnitLevel("player") or 0
    local levelDiff = (playerLevel > 0) and (playerLevel - enemyLevel) or 0
    local maxLevel = PD.TRAP_BAIT_MAX_LEVEL or 45
    local minDiff = PD.TRAP_BAIT_LEVEL_DIFF or 10

    return enemyLevel <= maxLevel and levelDiff >= minDiff
end

local function UpdateTrapBaitWatch(unit, name, guid, level)
    if not guid or not name then return end
    if not ((PD.IsInAllianceTerritory and PD.IsInAllianceTerritory()) or (PD.IsInAllianceCapital and PD.IsInAllianceCapital())) then
        if PD.trapBaitWatch then
            PD.trapBaitWatch[guid] = nil
        end
        return
    end

    if not IsTrapBaitCandidate(level) then
        if PD.trapBaitWatch then
            PD.trapBaitWatch[guid] = nil
        end
        return
    end

    local mapID, x, y = ReadUnitPosition(unit)
    if not mapID or not x or not y then return end

    PD.trapBaitWatch = PD.trapBaitWatch or {}
    PD.trapBaitAlertThrottle = PD.trapBaitAlertThrottle or {}

    local now = time()
    local watch = PD.trapBaitWatch[guid]
    local flagged = IsPvpFlaggedUnit(unit)
    local moveEpsilon = PD.TRAP_BAIT_MOVE_EPSILON or 1.5
    local stationarySeconds = PD.TRAP_BAIT_STATIONARY_SECONDS or 6
    local alertCooldown = PD.TRAP_BAIT_ALERT_COOLDOWN or 60

    if not watch then
        watch = {
            name = name,
            wasFlagged = flagged,
            flaggedSince = nil,
            anchorMapID = mapID,
            anchorX = x,
            anchorY = y,
            lastSeenAt = now,
            alertedAt = nil,
        }
        PD.trapBaitWatch[guid] = watch
    end

    local moved = false
    if watch.anchorMapID and mapID == watch.anchorMapID and watch.anchorX and watch.anchorY then
        local dx = x - watch.anchorX
        local dy = y - watch.anchorY
        moved = ((dx * dx + dy * dy) ^ 0.5) > moveEpsilon
    end

    if flagged and not watch.wasFlagged then
        watch.flaggedSince = now
        watch.anchorMapID = mapID
        watch.anchorX = x
        watch.anchorY = y
    elseif flagged and not watch.flaggedSince then
        watch.flaggedSince = now
        watch.anchorMapID = mapID
        watch.anchorX = x
        watch.anchorY = y
    elseif flagged and moved then
        watch.flaggedSince = now
        watch.anchorMapID = mapID
        watch.anchorX = x
        watch.anchorY = y
    end

    watch.name = name
    watch.wasFlagged = flagged
    watch.lastSeenAt = now

    if flagged and watch.flaggedSince and ((now - watch.flaggedSince) >= stationarySeconds) then
        local throttleLast = PD.trapBaitAlertThrottle[guid]
        if (not throttleLast) or ((now - throttleLast) >= alertCooldown) then
            PD.trapBaitAlertThrottle[guid] = now
            local classColor = PD.GetClassColor((PD.playersByGUID and PD.playersByGUID[guid] and PD.playersByGUID[guid].class) or "UNKNOWN")
            local enemyLevel = tonumber(level) or level or "??"
            local zoneLabel = PD.currentZone or GetRealZoneText() or "Unknown"
            local title = "POTENTIAL TRAP / BAIT"
            local subtitle = classColor .. tostring(name) .. "|r (lvl " .. tostring(enemyLevel) .. ") flagged and stationary in " .. tostring(zoneLabel)

            if PD.ShowTopAlert then
                PD.ShowTopAlert("trapbait:" .. tostring(guid), title, subtitle, { 1, 0.55, 0 }, alertCooldown, 4.0)
            else
                PD.Print(title .. " " .. subtitle)
            end

            if PD.PlayAlertSound then
                PD.PlayAlertSound("trap", guid, alertCooldown, "Master")
            elseif PD.PlayThreatAlertSound then
                PD.PlayThreatAlertSound("trap", guid, alertCooldown)
            end
        end
    end

    if not flagged then
        watch.flaggedSince = nil
        watch.anchorMapID = mapID
        watch.anchorX = x
        watch.anchorY = y
    end
end

function PD.ScanForStealthDetectorMobs()
    if not ShouldTrackStealthDetectorMobs() then
        if PD.HideAllStealthDetectorMobHighlights then
            PD.HideAllStealthDetectorMobHighlights()
        end
        return
    end

    if not (PD.IsInAllianceCapital and PD.IsInAllianceCapital()) then
        if PD.HideAllStealthDetectorMobHighlights then
            PD.HideAllStealthDetectorMobHighlights()
        end
        return
    end

    local activeGuids = {}
    local now = time()
    PD.stealthMobLastSeenAt = PD.stealthMobLastSeenAt or {}
    PD.STEALTH_MOB_HIDE_GRACE = PD.STEALTH_MOB_HIDE_GRACE or 8

    for _, unit in ipairs(BuildStealthDetectorScanUnits()) do
        if UnitExists(unit) and (not UnitIsPlayer(unit)) then
            local guid = UnitGUID(unit)
            local name = UnitName(unit)
            if guid and name then
                local reaction = UnitReaction and UnitReaction(unit, "player") or nil
                local hostile = (reaction and reaction <= 3) or (UnitCanAttack and UnitCanAttack("player", unit))
                if hostile then
                    local reason = GetStealthDetectorReason(unit, name)
                    if reason then
                        activeGuids[guid] = true
                        local throttleKey = NormalizeMobName(name) or tostring(name)
                        PD.stealthMobLastSeenAt[guid] = now
                        PD.stealthMobLastSeenAt[throttleKey] = now
                        if PD.ShowStealthDetectorMobHighlight then
                            PD.ShowStealthDetectorMobHighlight(unit, reason)
                        end

                        local last = PD.stealthMobAlertThrottle[throttleKey]
                        if (not last) or (now - last) >= 20 then
                            PD.stealthMobAlertThrottle[throttleKey] = now
                            PD.Print(PD.ColorText("STEALTH DETECTOR MOB:", 1, 0.8, 0.2) .. " " .. tostring(name) .. " [" .. tostring(reason) .. "]")
                            if PD.PlayAlertSound then
                                PD.PlayAlertSound("special", "mob:" .. tostring(throttleKey), 20, "Master")
                            elseif PD.PlayThreatAlertSound then
                                PD.PlayThreatAlertSound("special", "mob:" .. tostring(throttleKey), 20)
                            else
                                PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866)
                            end
                        end
                    end
                end
            end
        end
    end

    if PD.stealthMobHighlightsByGUID then
        for guid, nameplate in pairs(PD.stealthMobHighlightsByGUID) do
            if not activeGuids[guid] then
                local lastSeen = PD.stealthMobLastSeenAt and PD.stealthMobLastSeenAt[guid] or nil
                if lastSeen and (now - lastSeen) < (PD.STEALTH_MOB_HIDE_GRACE or 8) then
                    -- Keep the detector marker alive briefly after the unit drops out of the visible list.
                else
                local removed = false
                for _, unit in ipairs(BuildStealthDetectorScanUnits()) do
                    if UnitExists(unit) and PD.SafeUnitGUID(unit) == guid then
                        if PD.HideStealthDetectorMobHighlight then
                            PD.HideStealthDetectorMobHighlight(unit)
                        end
                        removed = true
                        break
                    end
                end
                if (not removed) and nameplate and PD.stealthMobHighlightFrames and PD.stealthMobHighlightFrames[nameplate] then
                    local frame = PD.stealthMobHighlightFrames[nameplate]
                    if frame._pulseTicker then
                        frame._pulseTicker:Cancel()
                        frame._pulseTicker = nil
                    end
                    frame:Hide()
                    PD.stealthMobHighlightFrames[nameplate] = nil
                    PD.stealthMobHighlightsByGUID[guid] = nil
                    if PD.stealthMobLastSeenAt then
                        PD.stealthMobLastSeenAt[guid] = nil
                    end
                end
                end
            end
        end
    end
end

----------------------------------------------------------------------
-- Scan for enemies and friendlies (AUTOMATIC - runs every 2s)
-- PAUSED in excluded zones (sanctuary/capitals)
-- OPTIMIZED: Performance tracking, early exits, batch operations
----------------------------------------------------------------------
-- v4.4.1: the per-plate scan is a module function run under pcall (no
-- closure per plate per scan); results go to reused scratch arrays.
local PLATE_UNITS, TARGET_OF = {}, {}
for i = 1, 40 do
    PLATE_UNITS[i] = "nameplate" .. i
    TARGET_OF[PLATE_UNITS[i]] = "nameplate" .. i .. "target"
end
local SS = { enemies = 0, friendlies = 0, inRange = {}, hlUnit = {}, hlEnemy = {}, hlN = 0,
             inName = {}, inUnit = {}, inFriendly = {}, inN = 0 }
PD.scanScratch = SS
local function AddHighlight(unit, isEnemy)
    local n = SS.hlN + 1
    SS.hlN = n
    SS.hlUnit[n], SS.hlEnemy[n] = unit, isEnemy
end
local function AddInspect(name, unit, isFriendly)
    local n = SS.inN + 1
    SS.inN = n
    SS.inName[n], SS.inUnit[n], SS.inFriendly[n] = name, unit, isFriendly
end
local function ScanPlate(i)
        local unit = PLATE_UNITS[i]
        -- Skip units whose identity is a secret value (restricted) instead of erroring on
        -- inRange[nil] / secret table keys, which aborted the scan for every
        -- remaining nameplate.
        local scanName, scanRealm = nil, nil
        local scanGuid = nil
        if UnitExists(unit) and PD.SafeUnitBool and PD.SafeUnitBool(UnitIsPlayer, unit) then
            scanName, scanRealm = UnitName(unit)
            if issecretvalue and issecretvalue(scanName) then scanName = nil end
            if issecretvalue and issecretvalue(scanRealm) then scanRealm = nil end
            scanGuid = PD.GetCanonicalPlayerGUID(UnitGUID(unit))
        end
        if scanName and scanGuid then
            local name = scanName
            local guid = scanGuid
            local _, class = UnitClass(unit)
            local level = PD.DisplayLevel(unit)
            local _, race = UnitRace(unit)

            if PD.IsEnemyPlayer(unit) then
                -- Enemy player
                SS.enemies = SS.enemies + 1
                SS.inRange[guid] = true

                -- Smart detection: use cached data if we have better info
                local cached = PD.GetPlayerData(guid)
                if cached then
                    -- Keep existing spec/data, just update what we can see
                    class = class or cached.class
                    level = level or cached.level
                    race = race or cached.race
                end

                PD.RecordEnemy(name, guid, class, level, race, scanRealm)
                if PD.NoteKillerCandidate then PD.NoteKillerCandidate(unit, guid, name) end

                -- Top-screen alert for known gankers (players with repeated kills on us).
                local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
                if rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)) >= 2 and PD.ShowTopAlert then
                    PD.ShowTopAlert(
                        "ganker:" .. tostring(guid),
                        "KNOWN GANKER NEARBY",
                        tostring(name) .. " has killed you " .. tostring(rec.killedUs or 0) .. " times",
                        { 1, 0.45, 0.15 },
                        25,
                        3.2
                    )
                end
                if rec and (tonumber(rec.killedUs) or 0) >= 2 and PD.PlayAlertSound then
                    PD.PlayAlertSound("gank", guid, 25, "Master")
                elseif rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)) >= 2 and PD.PlayThreatAlertSound then
                    PD.PlayThreatAlertSound("ganker", guid, 25)
                end

                -- Check if spec data is stale (7 days old)
                local specIsStale = false
                if cached and cached.spec and cached.spec ~= "Unknown" and cached.specDetectedAt then
                    local daysSinceDetection = (time() - cached.specDetectedAt) / 86400
                    if daysSinceDetection >= 7 then
                        specIsStale = true
                        if PD.debugMode then PD.Debug("Spec data is stale for " .. name .. " (" .. math.floor(daysSinceDetection) .. " days old)") end
                    end
                end

                -- Try to detect spec from auras (if not known, unknown, or stale)
                if PD.DetectSpecFromAura and (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale) then
                    pcall(PD.DetectSpecFromAura, unit, name, guid)
                end

                -- Check stealth state and alert if stealthing
                if PD.CheckStealthState then
                    PD.CheckStealthState(unit, name, guid)
                end

                -- Check for partial stealth detection
                if PD.DetectPartialStealth then
                    PD.DetectPartialStealth(unit, name, guid)
                end

                -- Forever permits inspections outside sanctuary/PvP instances.
                if PD.QueueInspect then
                    local gearIsStale = true
                    if PD.IsGearDataStale then
                        gearIsStale = PD.IsGearDataStale(name, guid)
                    end
                    local shouldQueue = (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale or gearIsStale)
                    if shouldQueue then
                        AddInspect(name, unit, false)
                    end
                end

                -- Batch highlight for performance
                AddHighlight(unit, true)

                -- Update nameplate text if spec is known
                if cached and cached.spec then
                    PD.UpdateNameplateText(unit, true)
                end

                -- Check if targeting us (enhanced with zone awareness)
                if PD.SafeUnitBool(UnitExists, TARGET_OF[unit]) and PD.SafeUnitBool(UnitIsUnit, TARGET_OF[unit], "player") then   -- v4.4.0: secret-safe
                    local zoneThreat = PD.GetZoneThreatLevel()
                    PD.AlertTargeting(unit, name, class, level, race, zoneThreat)
                end

                -- Detect low-level PvP flag flips that may indicate trap/bait behavior.
                UpdateTrapBaitWatch(unit, name, guid, level)

                -- Alert if toxic player is nearby
                if PD.AlertToxicPlayer then
                    PD.AlertToxicPlayer(name, guid)
                end
            elseif PD.IsFriendlyPlayer(unit) then
                -- Friendly player (same faction)
                SS.friendlies = SS.friendlies + 1

                -- Smart detection: use cached data
                local cached = PD.GetPlayerData(guid)
                if cached then
                    class = class or cached.class
                    level = level or cached.level
                    race = race or cached.race
                end

                -- Record friendly player data
                PD.RecordFriendly(name, guid, class, level, race)

                -- Check if spec data is stale (7 days old)
                local specIsStale = false
                if cached and cached.spec and cached.spec ~= "Unknown" and cached.specDetectedAt then
                    local daysSinceDetection = (time() - cached.specDetectedAt) / 86400
                    if daysSinceDetection >= 7 then
                        specIsStale = true
                        if PD.debugMode then PD.Debug("Friendly spec data is stale for " .. name .. " (" .. math.floor(daysSinceDetection) .. " days old)") end
                    end
                end

                -- Try to detect spec from auras (if not known, unknown, or stale)
                if PD.DetectSpecFromAura and (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale) then
                    pcall(PD.DetectSpecFromAura, unit, name, guid)
                end

                -- Queue for inspection (friendlies everywhere when unknown/stale)
                if PD.QueueInspect then
                    local gearIsStale = true
                    if PD.IsGearDataStale then
                        gearIsStale = PD.IsGearDataStale(name, guid)
                    end
                    local shouldQueue = (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale or gearIsStale)
                    if shouldQueue then
                        AddInspect(name, unit, true)
                    end
                end

                -- Batch nameplate text updates
                if cached and cached.spec then
                    AddHighlight(unit, false)
                end
            end
        elseif (scanName == nil or scanGuid == nil) and UnitExists(unit) and PD.SafeUnitBool and PD.SafeUnitBool(UnitIsPlayer, unit)
            and PD.IsEnemyPlayer(unit) and not (PD.boxByUnit and PD.boxByUnit[unit] and PD.boxByUnit[unit]:IsShown()) then
            -- v4.3.6: identity is secret -> still draw the (plain) box
            AddHighlight(unit, true)
        end
end

local function ScanTargetEnemy()
    if PD.SafeUnitBool(UnitExists, "target") and PD.SafeUnitBool(UnitIsPlayer, "target") and PD.IsEnemyPlayer("target") then
        local name = PD.SafeUnitName and PD.SafeUnitName("target")
        local rawGuid = PD.SafeUnitGUID and PD.SafeUnitGUID("target")
        if not name or not rawGuid then return end
        local guid = PD.GetCanonicalPlayerGUID(rawGuid)
        local _, class = UnitClass("target")
        local level = PD.DisplayLevel("target")
        local _, race = UnitRace("target")
        if issecretvalue and issecretvalue(class) then class = nil end
        if issecretvalue and issecretvalue(race) then race = nil end
        PD.RecordEnemy(name, guid, class, level, race)
        if PD.NoteKillerCandidate then PD.NoteKillerCandidate("target", guid, name) end
    end
end

function PD.ScanForEnemies()
    -- Performance tracking
    local startTime = debugprofilestop()

    -- Skip scanning in excluded zones (unless attacked/targeted via combat log)
    if PD.IsInExcludedZone() then
        PD.Debug("Scan skipped (excluded zone)")
        return
    end

    -- Performance mode: reduce scan frequency
    if PD.db and PD.db.settings and PD.db.settings.performanceMode then
        -- Only scan every other tick in performance mode (4s instead of 2s)
        PD.perfScanSkip = not PD.perfScanSkip
        if PD.perfScanSkip then
            return
        end
    end

    SS.enemies, SS.friendlies = 0, 0
    for k in pairs(SS.inRange) do SS.inRange[k] = nil end
    for k = SS.hlN, 1, -1 do SS.hlUnit[k] = nil; SS.hlEnemy[k] = nil end
    for k = SS.inN, 1, -1 do SS.inName[k] = nil; SS.inUnit[k] = nil; SS.inFriendly[k] = nil end
    SS.hlN, SS.inN = 0, 0

    -- Scan nameplates
    -- v4.4.0: each plate is scanned under pcall: one secret/odd unit used to
    -- throw and abort the whole scan (and the batch box pass after it).
    -- v4.7.0: only the plates that exist (PD.plates, kept by NAME_PLATE_UNIT_ADDED / _REMOVED)
    local PS = PD.plates
    local nScan = PS and PS.n or 40
    PD.scanPlatesWalked = (PD.scanPlatesWalked or 0) + nScan
    for k = 1, nScan do
      local i = PS and PS.num[k] or k
      local okScan, errScan = pcall(ScanPlate, i)
      if not okScan then
          PD.scanErrors = (PD.scanErrors or 0) + 1
          if PD.BoxDebugNote then PD.BoxDebugNote(PLATE_UNITS[i], "scan error: " .. tostring(errScan)) end
      end
    end

    -- Mark enemies that went out of range
    for guid, data in pairs(PD.playersByGUID) do
        if data.isEnemy then
            data.inRange = SS.inRange[guid] == true
        end
    end

    -- OPTIMIZATION: Batch process highlights and inspections
    for k = 1, SS.hlN do
        local unit = SS.hlUnit[k]
        if SS.hlEnemy[k] then
            local okH, errH = pcall(PD.ShowHighlight, unit)
            if not okH and PD.BoxDebugNote then PD.BoxDebugNote(unit, "ShowHighlight error: " .. tostring(errH)) end
        else
            PD.UpdateNameplateText(unit, false)
        end
    end

    -- OPTIMIZATION: Batch queue inspections (avoid repeated zone checks)
    for k = 1, SS.inN do
        PD.QueueInspect(SS.inName[k], SS.inUnit[k], SS.inFriendly[k])
    end

    -- v4.7.0: stealth radar aura scan of the visible enemy units
    if PD.StealthRadarScan then pcall(PD.StealthRadarScan) end

    -- Track stealth-detecting NPC patrols in Alliance capitals.
    if PD.ScanForStealthDetectorMobs then
        PD.ScanForStealthDetectorMobs()
    end

    local enemiesFound, friendliesFound = SS.enemies, SS.friendlies
    if PD.debugMode and (enemiesFound > 0 or friendliesFound > 0) then
        local totalTracked = 0
        for _ in pairs(PD.recentEnemies) do totalTracked = totalTracked + 1 end
        if PD.debugMode then PD.Debug("Scan: " .. enemiesFound .. " enemies visible, " .. friendliesFound .. " friendlies, " .. totalTracked .. " total tracked") end
    end

    -- Check target (v4.4.0: secret-safe; identity may be secret)
    pcall(ScanTargetEnemy)

    -- Performance tracking
    local scanTime = (debugprofilestop() - startTime) / 1000
    PD.perfStats.scanCount = PD.perfStats.scanCount + 1
    PD.perfStats.scanTime = PD.perfStats.scanTime + scanTime

    if PD.debugMode and scanTime > 0.010 then  -- Warn if scan takes > 10ms
        PD.Debug(string.format("Slow scan detected: %.2fms", scanTime * 1000))
    end
end

----------------------------------------------------------------------
-- Alert when enemy targets us (ENHANCED with zone awareness)
----------------------------------------------------------------------
function PD.AlertTargeting(unit, name, class, level, race, zoneThreat)
    local guid = PD.GetCanonicalPlayerGUID(UnitGUID(unit))
    if not guid then return end

    local now = time()
    local last = PD.targetAlertThrottle[guid]

    -- Shorter cooldown in dangerous zones (10s vs 30s), standard otherwise
    local cooldown = (zoneThreat and zoneThreat >= 2) and 10 or PD.TARGET_ALERT_COOLDOWN
    if last and (now - last) < cooldown then return end

    PD.targetAlertThrottle[guid] = now

    local classColor = PD.GetClassColor(class or "UNKNOWN")
    local info = classColor .. (name or "Enemy") .. "|r"
    if level then info = info .. " (lvl " .. level end
    if race then info = info .. " " .. race end
    if class then info = info .. " " .. class end
    if level then info = info .. ")" end

    -- Enhanced message with zone context
    local alertPrefix = "!! TARGETED !!"
    if zoneThreat == 3 then
        alertPrefix = "TARGETED IN ENEMY TERRITORY"
    elseif zoneThreat == 2 then
        alertPrefix = "TARGETED (CONTESTED)"
    end

    PD.Print(PD.ColorText(alertPrefix, 1, 0, 0) .. " by " .. info)

    -- Show zone
    if PD.currentZone and zoneThreat and zoneThreat >= 2 then
        local _, zoneLabel = PD.GetZoneThreatLevel()
        PD.Print("Zone: " .. PD.currentZone .. " [" .. PD.ColorText(zoneLabel, 1, 0.5, 0) .. "]")
    end

    -- Show threat score
    if class and PD.GetThreatScore then
        local enemy = PD.GetPlayerData(guid)
        local spec = enemy and enemy.spec or nil
        local enemyLevel = enemy and enemy.level or nil
        local score, label = PD.GetThreatScore(class, spec, name, enemyLevel)
        PD.Print("Threat: " .. PD.ColorThreat(score, label))
    end

    -- Dedicated targeting alert sound, with a different sound for PvP-flagged enemies
    -- inside Alliance territory/capitals.
    local isFlagged = (UnitIsPVP and UnitIsPVP(unit)) or (UnitIsPVPFreeForAll and UnitIsPVPFreeForAll(unit)) or false
    local inAllianceZone = (PD.IsInAllianceTerritory and PD.IsInAllianceTerritory()) or (PD.IsInAllianceCapital and PD.IsInAllianceCapital())
    local soundKind = (isFlagged and inAllianceZone) and "targeted_alliance_pvp" or "targeted"

    if PD.PlayAlertSound then
        PD.PlayAlertSound(soundKind, guid, 12, "Master")
        if zoneThreat == 3 then
            C_Timer.After(0.3, function()
                if PD and PD.PlayAlertSound then
                    PD.PlayAlertSound(soundKind, tostring(guid) .. ":burst", 1, "Master")
                elseif PD and PD.PlayThreatAlertSound then
                    PD.PlayThreatAlertSound(soundKind, tostring(guid) .. ":burst", 1)
                end
            end)
        end
    elseif PD.PlayThreatAlertSound then
        PD.PlayThreatAlertSound(soundKind, guid, 12)
        if zoneThreat == 3 then
            C_Timer.After(0.3, function()
                if PD and PD.PlayThreatAlertSound then
                    PD.PlayThreatAlertSound(soundKind, tostring(guid) .. ":burst", 1)
                end
            end)
        end
    elseif zoneThreat == 3 then
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1) or 12889)
        C_Timer.After(0.3, function() PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1) or 12889) end)
    else
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1) or 12889)
    end
    return true   -- v4.5.8: the target watch counts real (un-throttled) alerts
end

----------------------------------------------------------------------
-- Check current target
----------------------------------------------------------------------
function PD.CheckTarget()
    -- v4.4.0: secret-safe (identity of a target can be secret in Forever)
    if not PD.SafeUnitBool(UnitExists, "target") then return end
    if not PD.SafeUnitBool(UnitIsPlayer, "target") then return end
    if not PD.IsEnemyPlayer("target") then return end

    local name = PD.SafeUnitName("target")
    local rawGuid = PD.SafeUnitGUID("target")
    if not name or not rawGuid then return end
    local guid = PD.GetCanonicalPlayerGUID(rawGuid)
    local _, class = UnitClass("target")
    local level = PD.DisplayLevel("target")
    local _, race = UnitRace("target")
    if issecretvalue and issecretvalue(class) then class = nil end
    if issecretvalue and issecretvalue(race) then race = nil end

    PD.RecordEnemy(name, guid, class, level, race)
    if PD.NoteKillerCandidate then PD.NoteKillerCandidate("target", guid, name) end

    local classColor = PD.GetClassColor(class or "UNKNOWN")
    local info = classColor .. name .. "|r"
    if level then info = info .. " (lvl " .. level end
    if race then info = info .. " " .. race end
    if class then info = info .. " " .. class end
    if level then info = info .. ")" end

    PD.Print("Target: " .. info)

    -- Show PvP record (always show, even if 0)
    if PD.PrintPvPStats then
        PD.PrintPvPStats(name, guid, "target")
    end

    -- Show threat score
    if class and PD.GetThreatScore then
        local enemyData = PD.GetPlayerData(guid)
        local enemySpec = enemyData and enemyData.spec or nil
        local enemyLevel = enemyData and enemyData.level or level
        local score, label = PD.GetThreatScore(class, enemySpec, name, enemyLevel)
        PD.Print("Threat: " .. PD.ColorThreat(score, label))
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Detection.lua") end end
