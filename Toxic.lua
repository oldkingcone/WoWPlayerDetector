----------------------------------------------------------------------
-- PlayerDetector v4.0 - Toxic
-- Toxic player detection (mob tap stealing with intelligent timing)
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Toxic.lua!") end

-- Track mobs with tap ownership and attack timing
PD.engagedMobs = {}  -- [mobGUID] = { name, firstAttacker, firstAttackTime, tappedBy, ourDamageTime, attackers = {} }

-- Track toxic player alerts (cooldown to prevent spam)
PD.toxicAlertCooldown = {}  -- [playerGUID] = lastAlertTime

----------------------------------------------------------------------
-- Check if a unit is tapped and by whom
----------------------------------------------------------------------
function PD.CheckUnitTap(unit)
    if not UnitExists(unit) then
        return nil, nil
    end

    -- Check if unit is tapped (shows gray nameplate)
    local isTapped = UnitIsTapDenied(unit)

    if isTapped then
        -- Tapped by someone else (we can't loot it)
        return true, "other"
    elseif UnitPlayerControlled(unit) or not UnitCanAttack("player", unit) then
        -- Not a valid combat target
        return false, nil
    else
        -- Not tapped yet, or tapped by us/our group
        return false, "available"
    end
end

----------------------------------------------------------------------
-- Check combat log for mob tap stealing
----------------------------------------------------------------------
function PD.CheckToxic()
    if not PD.db then return end
    PD.db.toxicPlayers = PD.db.toxicPlayers or {}

    -- Only reachable from the combat-log handler; CombatLogGetCurrentEventInfo is absent on Forever.
    local combatLogFunc = rawget(_G, "CombatLogGetCurrentEventInfo")
    if not combatLogFunc then return end
    local timestamp, event, _, sourceGUID, sourceName, sourceFlags, _, destGUID, destName = combatLogFunc()

    -- Only track PvE combat (non-player targets)
    if not destGUID or destGUID:match("^Player") then
        return
    end

    -- Damage events we care about
    local isDamageEvent = event == "SWING_DAMAGE" or event:find("_DAMAGE$")
    if not isDamageEvent then
        return
    end

    -- Initialize mob tracking if not exists
    if not PD.engagedMobs[destGUID] then
        PD.engagedMobs[destGUID] = {
            name = destName,
            firstAttacker = nil,
            firstAttackTime = nil,
            tappedBy = nil,
            ourDamageTime = nil,
            attackers = {}
        }
    end

    local mobInfo = PD.engagedMobs[destGUID]
    local now = GetTime()

    -- Track who attacked first
    if not mobInfo.firstAttacker then
        mobInfo.firstAttacker = sourceGUID
        mobInfo.firstAttackTime = now
        if PD.debugMode then PD.Debug("First attacker on " .. destName .. ": " .. (sourceName or "unknown")) end
    end

    -- Track when WE damage the mob
    if sourceGUID == PD.playerGUID then
        if not mobInfo.ourDamageTime then
            mobInfo.ourDamageTime = now
            if PD.debugMode then PD.Debug("We engaged " .. destName .. " at " .. now) end
        end

        -- Check tap status by trying to target the mob
        -- In Classic/TBC, we can check if nameplate is gray (tapped by others)
        mobInfo.tappedBy = "player"  -- We have tap if we damage it first
    end

    -- Track other friendly players attacking this mob
    if sourceGUID and sourceGUID:match("^Player") and sourceGUID ~= PD.playerGUID then
        -- Extract player name from GUID
        local attackerName = sourceName

        -- Skip party/raid members (they're helping, not griefing)
        local isGroupMember = false
        if UnitInParty(attackerName) or UnitInRaid(attackerName) then
            isGroupMember = true
        end

        if not isGroupMember then
            -- Track attacker timing
            if not mobInfo.attackers[attackerName] then
                mobInfo.attackers[attackerName] = {
                    firstAttackTime = now,
                    isEnemy = PD.IsFriendlyPlayer and not PD.IsFriendlyPlayer("target") or false
                }
                if PD.debugMode then PD.Debug(attackerName .. " attacked " .. destName .. " at " .. now) end
            end

            -- TOXIC DETECTION LOGIC
            -- Case 1: We attacked first, mob is tapped by us, and they attack before our DoT ticks
            if mobInfo.firstAttacker == PD.playerGUID and mobInfo.tappedBy == "player" then
                local timeSinceOurAttack = now - mobInfo.ourDamageTime
                local attacker = mobInfo.attackers[attackerName]

                -- If they attack within 1.5 seconds of our first attack (before DoT tick window)
                -- This is intentional griefing - trying to steal tap
                if timeSinceOurAttack < 1.5 and not attacker.flaggedAsToxic then
                    attacker.flaggedAsToxic = true

                    -- Record toxic behavior
                    local toxicGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(sourceGUID)) or sourceGUID or attackerName
                    if not PD.db.toxicPlayers[toxicGuid] then
                        PD.toxicGen = (PD.toxicGen or 0) + 1
                        PD.db.toxicPlayers[toxicGuid] = {
                            guid = toxicGuid,
                            name = attackerName,
                            count = 0,
                            lastSeen = 0,
                            incidents = {}
                        }
                    end

                    local toxicEntry = PD.db.toxicPlayers[toxicGuid]
                    toxicEntry.name = attackerName or toxicEntry.name
                    toxicEntry.count = toxicEntry.count + 1
                    toxicEntry.lastSeen = time()
                    table.insert(toxicEntry.incidents, {
                        time = time(),
                        mobName = destName,
                        type = "tap_steal_attempt"
                    })

                    PD.Print(PD.ColorText("TOXIC PLAYER", 1, 0.5, 0) .. " detected: " ..
                             PD.ColorText(attackerName, 1, 0, 0) ..
                             " tried to steal your mob (" .. destName .. ")!")
                    if PD.PlayAlertSound then
                        PD.PlayAlertSound("special", tostring(sourceGUID) .. ":toxic-tap", 20, "Master")
                    else
                        PlaySound(SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12867)
                    end
                end
            end

            -- Case 2: They attacked first, but mob is NOT tapped yet, and we attack
            -- This is NOT toxic - fair game, whoever lands damage first gets tap
            -- (No flag needed)

            -- Case 3: Mob is already tapped by THEM and we attack
            -- This is US griefing, not them - don't flag
            if mobInfo.firstAttacker ~= PD.playerGUID and mobInfo.firstAttacker == sourceGUID then
                -- They have legitimate tap, we're the ones assisting/griefing
                -- Don't flag anyone
            end
        end
    end

    -- Clean up old engagements (after 30 seconds)
    for guid, info in pairs(PD.engagedMobs) do
        if info.firstAttackTime and (now - info.firstAttackTime) > 30 then
            PD.engagedMobs[guid] = nil
        end
    end
end

----------------------------------------------------------------------
-- Alert when toxic player is nearby
----------------------------------------------------------------------
function PD.AlertToxicPlayer(name, guid)
    if not name or not guid then return end

    -- Check if this player is in special-alert list using robust GUID/name matching.
    local normalizedGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid
    local toxic = PD.GetToxicRecord and PD.GetToxicRecord(name, guid) or nil
    if not toxic or not toxic.count or toxic.count == 0 then
        return
    end

    -- Check cooldown (alert once per 60 seconds)
    PD.toxicAlertCooldown = PD.toxicAlertCooldown or {}
    local now = time()
    local lastAlert = PD.toxicAlertCooldown[normalizedGuid] or PD.toxicAlertCooldown[name]
    if lastAlert and (now - lastAlert) < 60 then
        return
    end

    PD.toxicAlertCooldown[normalizedGuid] = now
    PD.toxicAlertCooldown[name] = nil

    -- Track their zone presence
    local currentZone = GetZoneText() or "Unknown"
    if not toxic.zones then
        toxic.zones = {}
    end
    if not toxic.zones[currentZone] then
        toxic.zones[currentZone] = 0
    end
    toxic.zones[currentZone] = toxic.zones[currentZone] + 1

    -- Alert message
    local enemyData = (guid and PD.playersByGUID and PD.playersByGUID[guid]) or PD.recentEnemies[name]
    local classColor = PD.GetClassColor(enemyData and enemyData.class or "UNKNOWN")
    PD.Print("|cffFF0000GRIEFER NEARBY|r: " .. classColor .. name .. "|r |cffFF4444(" .. toxic.count .. " incidents)|r")
    PD.Print("|cffFFAAAAAvoid this player - known for mob stealing|r")

    if PD.ShowTopAlert then
        PD.ShowTopAlert(
            "toxic:" .. tostring(normalizedGuid),
            "SPECIAL ALERT ENEMY",
            tostring(name) .. " is nearby (" .. tostring(toxic.count or 0) .. " incidents)",
            { 1, 0.25, 0.25 },
            25,
            3.2
        )
    end

    -- Play dedicated special-alert sound (distinct from generic player-detected sound).
    if PD.PlayAlertSound then
        PD.PlayAlertSound("special", normalizedGuid or name, 25, "Master")
    elseif PD.PlayThreatAlertSound then
        PD.PlayThreatAlertSound("special", normalizedGuid or name, 25)
    else
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12867)
    end
end

----------------------------------------------------------------------
-- Special-alert player list management
----------------------------------------------------------------------
function PD.AddToxicPlayer(name, reason)
    if not PD.db then return false, "Database not initialized" end
    PD.db.toxicPlayers = PD.db.toxicPlayers or {}

    local clean = PD.NormalizePlayerName and PD.NormalizePlayerName(name) or name
    if not clean or clean == "" then
        return false, "Usage: /pd toxic add <playername> [reason]"
    end

    local seenEnemy, seenGuid = nil, nil
    if PD.FindSeenEnemyByName then
        seenEnemy, seenGuid = PD.FindSeenEnemyByName(clean)
    end

    local keyGuid = seenGuid and ((PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(seenGuid)) or seenGuid) or nil
    local key = keyGuid or clean

    local existing = PD.db.toxicPlayers[key]
    if not existing and PD.GetToxicRecord then
        existing = PD.GetToxicRecord(clean, seenGuid)
    end

    if not existing then
        existing = {
            guid = keyGuid,
            name = (seenEnemy and seenEnemy.name) or clean,
            count = 1,
            lastSeen = time(),
            incidents = {},
            aliases = {},
            manual = true,
        }
    else
        existing.count = math.max(1, tonumber(existing.count) or 1)
        existing.lastSeen = time()
        existing.manual = true
        existing.name = (seenEnemy and seenEnemy.name) or existing.name or clean
        if keyGuid and not existing.guid then
            existing.guid = keyGuid
        end
        existing.aliases = existing.aliases or {}
    end

    local aliases = PD.GetPlayerNameAliases and PD.GetPlayerNameAliases(clean) or { clean }
    for _, alias in ipairs(aliases) do
        existing.aliases[alias] = true
    end
    if existing.name then
        local seenAliases = PD.GetPlayerNameAliases and PD.GetPlayerNameAliases(existing.name) or { existing.name }
        for _, alias in ipairs(seenAliases) do
            existing.aliases[alias] = true
        end
    end

    table.insert(existing.incidents, 1, {
        time = time(),
        type = "manual_special_alert",
        reason = reason,
    })

    PD.toxicGen = (PD.toxicGen or 0) + 1
    PD.db.toxicPlayers[key] = existing
    if keyGuid then
        PD.toxicGen = (PD.toxicGen or 0) + 1
        PD.db.toxicPlayers[clean] = nil
    end

    return true, existing
end

function PD.RemoveToxicPlayer(name)
    if not PD.db or not PD.db.toxicPlayers then
        return false
    end
    local clean = PD.NormalizePlayerName and PD.NormalizePlayerName(name) or name
    if not clean or clean == "" then
        return false
    end

    local rec, recKey = PD.GetToxicRecord and PD.GetToxicRecord(clean, nil) or nil, nil
    if PD.GetToxicRecord then
        rec, recKey = PD.GetToxicRecord(clean, nil)
    end
    if recKey and PD.db.toxicPlayers[recKey] then
        PD.toxicGen = (PD.toxicGen or 0) + 1
        PD.db.toxicPlayers[recKey] = nil
        return true, rec and rec.name or clean
    end

    if PD.db.toxicPlayers[clean] then
        PD.toxicGen = (PD.toxicGen or 0) + 1
        PD.db.toxicPlayers[clean] = nil
        return true, clean
    end

    return false
end

----------------------------------------------------------------------
-- Get toxic player hotspots (most common zones for griefers)
----------------------------------------------------------------------
function PD.GetToxicHotspots()
    if not PD.db or not PD.db.toxicPlayers then
        return {}
    end

    local zoneCounts = {}  -- [zoneName] = count of toxic players seen there

    for playerName, toxic in pairs(PD.db.toxicPlayers) do
        if toxic.zones then
            for zone, count in pairs(toxic.zones) do
                zoneCounts[zone] = (zoneCounts[zone] or 0) + count
            end
        end
    end

    -- Sort zones by count
    local sortedZones = {}
    for zone, count in pairs(zoneCounts) do
        table.insert(sortedZones, {zone = zone, count = count})
    end
    table.sort(sortedZones, function(a, b) return a.count > b.count end)

    return sortedZones
end

----------------------------------------------------------------------
-- Suggest alternative farming spots (avoid toxic hotspots)
----------------------------------------------------------------------
function PD.SuggestAlternativeZones()
    local hotspots = PD.GetToxicHotspots()
    local currentZone = GetZoneText() or "Unknown"

    -- Check if current zone is a hotspot
    local isHotspot = false
    local hotspotRank = 0
    for i, data in ipairs(hotspots) do
        if data.zone == currentZone then
            isHotspot = true
            hotspotRank = i
            break
        end
    end

    if isHotspot and hotspotRank <= 3 then
        PD.Print("|cffFFAA00WARNING|r: " .. currentZone .. " is a griefer hotspot (#" .. hotspotRank .. ")")
        PD.Print("|cffFFAAAAConsider farming elsewhere to avoid toxic players|r")
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Toxic.lua") end end
