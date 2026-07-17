----------------------------------------------------------------------
-- PlayerDetector v4.0 - Detection
-- Enemy scanning and targeting alerts
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local STEALTH_CAPABLE_CLASSES = {
    ROGUE = true,
    DRUID = true,
}
local function MatchKeyword(value, keywords)
    if not value or not keywords then return false end
    local lower = string.lower(tostring(value))
    for _, keyword in ipairs(keywords) do
        if string.find(lower, string.lower(tostring(keyword)), 1, true) then
            return true
        end
    end
    return false
end

local function NormalizeMobName(name)
    if not name then return nil end
    local normalized = tostring(name)
    normalized = normalized:gsub("%s*%b()", "")
    normalized = normalized:gsub("%s+", " ")
    normalized = normalized:gsub("^%s+", ""):gsub("%s+$", "")
    if normalized == "" then return nil end
    return normalized
end

local STEALTH_DETECTOR_FUZZY_PREFIXES = {
    "officer ",
    "thief catcher ",
}

local function MatchFuzzyPrefix(name)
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
    if name and PD.STEALTH_DETECTOR_MOB_NAMES and PD.STEALTH_DETECTOR_MOB_NAMES[name] then
        return "guard-profile"
    end

    local normalized = NormalizeMobName(name)
    if normalized and PD.STEALTH_DETECTOR_MOB_NAMES and PD.STEALTH_DETECTOR_MOB_NAMES[normalized] then
        return "guard-profile"
    end

    if MatchFuzzyPrefix(name) then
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
    local now = time()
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
    PD.trapBaitWatch = PD.trapBaitWatch or {}
    PD.trapBaitAlertThrottle = PD.trapBaitAlertThrottle or {}

    local watch = PD.trapBaitWatch[guid]
    local flagged = IsPvpFlaggedUnit(unit)
    local stationarySeconds = PD.TRAP_BAIT_STATIONARY_SECONDS or 6
    local alertCooldown = PD.TRAP_BAIT_ALERT_COOLDOWN or 60
    local moveEpsilon = PD.TRAP_BAIT_MOVE_EPSILON or 1.5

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
    if watch.anchorMapID and mapID == watch.anchorMapID and watch.anchorX and watch.anchorY and x and y then
        local dx = x - watch.anchorX
        local dy = y - watch.anchorY
        moved = ((dx * dx + dy * dy) ^ 0.5) > moveEpsilon
    end

    if flagged and not watch.wasFlagged then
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

            if PD.PlayThreatAlertSound then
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
                            if PD.PlayThreatAlertSound then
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
                    if UnitExists(unit) and UnitGUID(unit) == guid then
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

    local enemiesFound = 0
    local friendliesFound = 0
    local enemiesInRange = {}

    -- Pre-allocate tables for batch operations
    local unitsToHighlight = {}
    local unitsToInspect = {}
    local inSanctuary = PD.IsInSanctuaryZone()
    local inPvP = PD.IsInPvPInstance() or PD.IsInDangerZone()

    -- Scan nameplates
    for i = 1, 40 do
        local unit = "nameplate" .. i
        if UnitExists(unit) and UnitIsPlayer(unit) then
            local name = UnitName(unit)
            local guid = UnitGUID(unit)
            local _, class = UnitClass(unit)
            local level = PD.DisplayLevel(unit)
            local _, race = UnitRace(unit)

            if PD.IsEnemyPlayer(unit) then
                -- Enemy player
                enemiesFound = enemiesFound + 1
                enemiesInRange[name] = true

                -- Smart detection: use cached data if we have better info
                local cached = PD.recentEnemies[name]
                if cached then
                    -- Keep existing spec/data, just update what we can see
                    class = class or cached.class
                    level = level or cached.level
                    race = race or cached.race
                end

                PD.RecordEnemy(name, guid, class, level, race)

                -- Top-screen alert for known gankers (players with repeated kills on us).
                local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
                if rec and (tonumber(rec.killedUs) or 0) >= 2 and PD.ShowTopAlert then
                    PD.ShowTopAlert(
                        "ganker:" .. tostring(guid),
                        "KNOWN GANKER NEARBY",
                        tostring(name) .. " has killed you " .. tostring(rec.killedUs or 0) .. " times",
                        { 1, 0.45, 0.15 },
                        25,
                        3.2
                    )
                end
                if rec and (tonumber(rec.killedUs) or 0) >= 2 and PD.PlayThreatAlertSound then
                    PD.PlayThreatAlertSound("ganker", guid, 25)
                end

                -- Check if spec data is stale (7 days old)
                local specIsStale = false
                if cached and cached.spec and cached.spec ~= "Unknown" and cached.specDetectedAt then
                    local daysSinceDetection = (time() - cached.specDetectedAt) / 86400
                    if daysSinceDetection >= 7 then
                        specIsStale = true
                        PD.Debug("Spec data is stale for " .. name .. " (" .. math.floor(daysSinceDetection) .. " days old)")
                    end
                end

                -- Try to detect spec from auras (if not known, unknown, or stale)
                if PD.DetectSpecFromAura and (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale) then
                    PD.DetectSpecFromAura(unit, name, guid)
                end

                -- Check stealth state and alert if stealthing
                if PD.CheckStealthState then
                    PD.CheckStealthState(unit, name, guid)
                end

                -- Check for partial stealth detection
                if PD.DetectPartialStealth then
                    PD.DetectPartialStealth(unit, name, guid)
                end

                -- Queue for inspection in sanctuary zones OR PvP zones (if unknown, stale spec, or stale gear)
                if (inSanctuary or inPvP) and PD.QueueInspect then
                    local gearIsStale = true
                    if PD.IsGearDataStale then
                        gearIsStale = PD.IsGearDataStale(name, guid)
                    end
                    local shouldQueue = (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale or gearIsStale)
                    if shouldQueue then
                        table.insert(unitsToInspect, {name = name, unit = unit, isFriendly = false})
                    end
                end

                -- Batch highlight for performance
                table.insert(unitsToHighlight, {unit = unit, isEnemy = true})

                -- Update nameplate text if spec is known
                if cached and cached.spec then
                    PD.UpdateNameplateText(unit, true)
                end

                -- Check if targeting us (enhanced with zone awareness)
                if UnitExists(unit .. "target") and UnitIsUnit(unit .. "target", "player") then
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
                friendliesFound = friendliesFound + 1

                -- Smart detection: use cached data
                local cached = PD.friendlyPlayers[name]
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
                        PD.Debug("Friendly spec data is stale for " .. name .. " (" .. math.floor(daysSinceDetection) .. " days old)")
                    end
                end

                -- Try to detect spec from auras (if not known, unknown, or stale)
                if PD.DetectSpecFromAura and (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale) then
                    PD.DetectSpecFromAura(unit, name, guid)
                end

                -- Queue for inspection (friendlies everywhere when unknown/stale)
                if PD.QueueInspect then
                    local gearIsStale = true
                    if PD.IsGearDataStale then
                        gearIsStale = PD.IsGearDataStale(name, guid)
                    end
                    local shouldQueue = (not cached or not cached.spec or cached.spec == "Unknown" or specIsStale or gearIsStale)
                    if shouldQueue then
                        table.insert(unitsToInspect, {name = name, unit = unit, isFriendly = true})
                    end
                end

                -- Batch nameplate text updates
                if cached and cached.spec then
                    table.insert(unitsToHighlight, {unit = unit, isEnemy = false})
                end
            end
        end
    end

    -- Mark enemies that went out of range
    for name, data in pairs(PD.recentEnemies) do
        if not enemiesInRange[name] then
            data.inRange = false
        else
            data.inRange = true
        end
    end

    -- OPTIMIZATION: Batch process highlights and inspections
    for _, entry in ipairs(unitsToHighlight) do
        if entry.isEnemy then
            PD.ShowHighlight(entry.unit)
        else
            PD.UpdateNameplateText(entry.unit, false)
        end
    end

    -- OPTIMIZATION: Batch queue inspections (avoid repeated zone checks)
    for _, entry in ipairs(unitsToInspect) do
        PD.QueueInspect(entry.name, entry.unit, entry.isFriendly)
    end

    -- Track stealth-detecting NPC patrols in Alliance capitals.
    if PD.ScanForStealthDetectorMobs then
        PD.ScanForStealthDetectorMobs()
    end

    if PD.debugMode and (enemiesFound > 0 or friendliesFound > 0) then
        local totalTracked = 0
        for _ in pairs(PD.recentEnemies) do totalTracked = totalTracked + 1 end
        PD.Debug("Scan: " .. enemiesFound .. " enemies visible, " .. friendliesFound .. " friendlies, " .. totalTracked .. " total tracked")
    end

    -- Check target
    if UnitExists("target") and UnitIsPlayer("target") and PD.IsEnemyPlayer("target") then
        local name = UnitName("target")
        local guid = UnitGUID("target")
        local _, class = UnitClass("target")
        local level = PD.DisplayLevel("target")
        local _, race = UnitRace("target")
        PD.RecordEnemy(name, guid, class, level, race)
    end

    -- Performance tracking
    local scanTime = (debugprofilestop() - startTime) / 1000
    PD.perfStats.scanCount = PD.perfStats.scanCount + 1
    PD.perfStats.scanTime = PD.perfStats.scanTime + scanTime

    if PD.debugMode and scanTime > 0.010 then  -- Warn if scan takes > 10ms
        PD.Debug(string.format("⚠ Slow scan detected: %.2fms", scanTime * 1000))
    end
end

----------------------------------------------------------------------
-- Alert when enemy targets us (ENHANCED with zone awareness)
----------------------------------------------------------------------
function PD.AlertTargeting(unit, name, class, level, race, zoneThreat)
    local guid = UnitGUID(unit)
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
        alertPrefix = "⚠⚠ TARGETED IN ENEMY TERRITORY ⚠⚠"
    elseif zoneThreat == 2 then
        alertPrefix = "⚠ TARGETED (CONTESTED) ⚠"
    end

    PD.Print(PD.ColorText(alertPrefix, 1, 0, 0) .. " by " .. info)

    -- Show zone
    if PD.currentZone and zoneThreat and zoneThreat >= 2 then
        local _, zoneLabel = PD.GetZoneThreatLevel()
        PD.Print("Zone: " .. PD.currentZone .. " [" .. PD.ColorText(zoneLabel, 1, 0.5, 0) .. "]")
    end

    -- Show threat score
    if class and PD.GetThreatScore then
        local enemy = PD.recentEnemies[name]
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

    if PD.PlayThreatAlertSound then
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
end

----------------------------------------------------------------------
-- Check current target
----------------------------------------------------------------------
function PD.CheckTarget()
    if not UnitExists("target") then return end
    if not UnitIsPlayer("target") then return end
    if not PD.IsEnemyPlayer("target") then return end

    local name = UnitName("target")
    local guid = UnitGUID("target")
    local _, class = UnitClass("target")
    local level = PD.DisplayLevel("target")
    local _, race = UnitRace("target")

    PD.RecordEnemy(name, guid, class, level, race)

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
        local enemyData = name and PD.recentEnemies and PD.recentEnemies[name] or nil
        local enemySpec = enemyData and enemyData.spec or nil
        local enemyLevel = enemyData and enemyData.level or level
        local score, label = PD.GetThreatScore(class, enemySpec, name, enemyLevel)
        PD.Print("Threat: " .. PD.ColorThreat(score, label))
    end
end
