----------------------------------------------------------------------
-- PlayerDetector v4.0 - Combat
-- Combat log detection and death tracking
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before Combat.lua!") end

local COMBATLOG_OBJECT_REACTION_HOSTILE = 0x00000040
local COMBATLOG_OBJECT_REACTION_FRIENDLY = 0x00000010
local COMBATLOG_OBJECT_TYPE_PLAYER = 0x00000400
local SPELL_PHASE_CASTING = "casting"
local SPELL_PHASE_CAST = "cast"
local SPELL_PHASE_IMPACT = "impact"
local RANGED_PLAYER_ATTACK_EVENTS = {
    RANGE_DAMAGE = true,
    RANGE_MISSED = true,
}
local RESURRECTION_AURA_IDS = {
    [15007] = true, -- Resurrection Sickness
}
local STEALTH_CAPABLE_CLASSES = {
    ROGUE = true,
    DRUID = true,
}
local STEALTH_DETECTION_SPELLS = {
    [20600] = { name = "Perception", kind = "racial", humanOnly = true },
    [1543] = { name = "Flare", kind = "hunter" },
    [19480] = { name = "Paranoia", kind = "pet" },
    [132] = { name = "Detect Invisibility", kind = "buff" },
}

local IsSecretValue = issecretvalue

local function IsUsableCombatValue(value)
    return not (IsSecretValue and IsSecretValue(value)) and value ~= nil
end

local function IsPlayerCombatLogUnit(guid, flags)
    if flags and bit.band(flags, COMBATLOG_OBJECT_TYPE_PLAYER) ~= 0 then
        return true
    end
    return IsUsableCombatValue(guid) and tostring(guid):match("^Player%-") ~= nil
end

local DAMAGE_EVENTS = {
    DAMAGE_SHIELD = true,
    DAMAGE_SPLIT = true,
    ENVIRONMENTAL_DAMAGE = true,
    RANGE_DAMAGE = true,
    SPELL_DAMAGE = true,
    SPELL_PERIODIC_DAMAGE = true,
    SWING_DAMAGE = true,
}

local function IsHostilePlayerCombatLogUnit(guid, flags)
    return IsPlayerCombatLogUnit(guid, flags)
        and flags
        and bit.band(flags, COMBATLOG_OBJECT_REACTION_HOSTILE) ~= 0
end

local function GetCombatLedgerKey(guid)
    if not IsUsableCombatValue(guid) then return nil end
    return (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or string.upper(tostring(guid))
end

local function GetOrCreateCombatLedgerEntry(guid, name, now)
    if not PD.db then return nil end

    local key = GetCombatLedgerKey(guid)
    if not key then return nil end

    PD.db.pvpCombatLedger = PD.db.pvpCombatLedger or {}
    local entry = PD.db.pvpCombatLedger[key]
    if not entry then
        entry = {
            guid = key,
            name = IsUsableCombatValue(name) and name or "Unknown",
            firstSeen = now,
            lastSeen = now,
            combatEvents = 0,
            incomingEvents = 0,
            outgoingEvents = 0,
            incomingDamageEvents = 0,
            outgoingDamageEvents = 0,
            kills = 0,
            deaths = 0,
        }
        PD.db.pvpCombatLedger[key] = entry
    end

    if IsUsableCombatValue(name) then
        entry.name = name
    end
    entry.lastSeen = now
    return entry, key
end

local function TrackCombatLogPvPActivity(event, sourceGUID, sourceName, sourceFlags, destGUID, destName, destFlags, spellID, spellName)
    if not PD.playerGUID then return end

    local enemyGUID, enemyName, direction
    if sourceGUID == PD.playerGUID and IsHostilePlayerCombatLogUnit(destGUID, destFlags) then
        enemyGUID, enemyName, direction = destGUID, destName, "outgoing"
    elseif destGUID == PD.playerGUID and IsHostilePlayerCombatLogUnit(sourceGUID, sourceFlags) then
        enemyGUID, enemyName, direction = sourceGUID, sourceName, "incoming"
    else
        return
    end

    local now = time()
    local entry = GetOrCreateCombatLedgerEntry(enemyGUID, enemyName, now)
    if not entry then return end

    entry.combatEvents = (entry.combatEvents or 0) + 1
    entry.lastEvent = event
    entry.lastEventTime = now
    entry.lastSpellID = spellID
    entry.lastSpellName = spellName
    entry[direction .. "Events"] = (entry[direction .. "Events"] or 0) + 1
    if DAMAGE_EVENTS[event] then
        entry[direction .. "DamageEvents"] = (entry[direction .. "DamageEvents"] or 0) + 1
    end
end

function PD.RecordCombatLogPvPOutcome(guid, name, outcome, eventTime)
    if outcome ~= "kill" and outcome ~= "death" then return end

    local now = eventTime or time()
    local entry, key = GetOrCreateCombatLedgerEntry(guid, name, now)
    if not entry or not key then return end

    PD.pvpCombatOutcomeDedup = PD.pvpCombatOutcomeDedup or {}
    local dedupKey = key .. ":" .. outcome
    local last = PD.pvpCombatOutcomeDedup[dedupKey]
    if last and (now - last) < 5 then return end
    PD.pvpCombatOutcomeDedup[dedupKey] = now

    if outcome == "kill" then
        entry.kills = (entry.kills or 0) + 1
    else
        entry.deaths = (entry.deaths or 0) + 1
    end
    entry.lastOutcome = outcome
    entry.lastOutcomeTime = now
end

-- High-impact enemy spells worth explicit PvP warnings.
-- Boost values are temporary threat increases for the current fight session vs that GUID.
local DANGEROUS_SPELLS = {
    -- CAST START (incoming control or burst setup)
    [118] = { name = "Polymorph", phase = SPELL_PHASE_CASTING, boost = 1.5, cooldown = 8, severity = 3 },
    [5782] = { name = "Fear", phase = SPELL_PHASE_CASTING, boost = 1.2, cooldown = 8, severity = 3 },
    [33786] = { name = "Cyclone", phase = SPELL_PHASE_CASTING, boost = 1.8, cooldown = 8, severity = 4 },
    [20066] = { name = "Repentance", phase = SPELL_PHASE_CASTING, boost = 1.3, cooldown = 8, severity = 3 },
    [19434] = { name = "Aimed Shot", phase = SPELL_PHASE_CASTING, boost = 1.0, cooldown = 8, severity = 2 },
    [11366] = { name = "Pyroblast", phase = SPELL_PHASE_CASTING, boost = 1.3, cooldown = 8, severity = 3 },

    -- CAST SUCCESS (offensive cooldown windows)
    [31884] = { name = "Avenging Wrath", phase = SPELL_PHASE_CAST, boost = 2.0, cooldown = 12, severity = 4 },
    [1719] = { name = "Recklessness", phase = SPELL_PHASE_CAST, boost = 2.0, cooldown = 12, severity = 4 },
    [12042] = { name = "Arcane Power", phase = SPELL_PHASE_CAST, boost = 1.5, cooldown = 12, severity = 3 },
    [12472] = { name = "Icy Veins", phase = SPELL_PHASE_CAST, boost = 1.2, cooldown = 12, severity = 3 },
    [13750] = { name = "Adrenaline Rush", phase = SPELL_PHASE_CAST, boost = 1.5, cooldown = 12, severity = 3 },
    [19574] = { name = "Bestial Wrath", phase = SPELL_PHASE_CAST, boost = 1.5, cooldown = 12, severity = 3 },
    [3045] = { name = "Rapid Fire", phase = SPELL_PHASE_CAST, boost = 1.0, cooldown = 12, severity = 2 },

    -- IMPACT ON PLAYER (hard CC / lockout)
    [853] = { name = "Hammer of Justice", phase = SPELL_PHASE_IMPACT, boost = 2.0, cooldown = 10, severity = 4 },
    [408] = { name = "Kidney Shot", phase = SPELL_PHASE_IMPACT, boost = 2.0, cooldown = 10, severity = 4 },
    [1833] = { name = "Cheap Shot", phase = SPELL_PHASE_IMPACT, boost = 1.8, cooldown = 10, severity = 4 },
    [2094] = { name = "Blind", phase = SPELL_PHASE_IMPACT, boost = 1.7, cooldown = 12, severity = 4 },
    [3355] = { name = "Freezing Trap", phase = SPELL_PHASE_IMPACT, boost = 1.8, cooldown = 12, severity = 4 },
    [8122] = { name = "Psychic Scream", phase = SPELL_PHASE_IMPACT, boost = 1.4, cooldown = 10, severity = 3 },
    [15487] = { name = "Silence", phase = SPELL_PHASE_IMPACT, boost = 1.5, cooldown = 10, severity = 3 },
}

local function GetDangerColor(severity)
    if severity >= 4 then
        return 1, 0.1, 0.1
    elseif severity >= 3 then
        return 1, 0.45, 0.1
    end
    return 1, 0.85, 0.2
end

local function EnsureDangerOverlay()
    if PD.dangerSpellOverlay then
        return PD.dangerSpellOverlay
    end

    local frame = CreateFrame("Frame", nil, UIParent)
    frame:SetAllPoints(UIParent)
    frame:SetFrameStrata("FULLSCREEN_DIALOG")
    frame:SetFrameLevel(20)
    frame.tex = frame:CreateTexture(nil, "OVERLAY")
    frame.tex:SetAllPoints(frame)
    frame:Hide()
    PD.dangerSpellOverlay = frame
    return frame
end

local function ShowDangerSpellVisual(casterName, spellLabel, phase, severity)
    local phaseLabel = (phase == SPELL_PHASE_CASTING and "CASTING") or (phase == SPELL_PHASE_IMPACT and "LANDED") or "CAST"
    local msg = string.format("DANGER: %s %s - %s", casterName or "Enemy", phaseLabel, spellLabel or "Unknown Spell")
    local r, g, b = GetDangerColor(severity or 2)

    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] then
        RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo["RAID_WARNING"])
    end
    PD.Print(PD.ColorText(msg, r, g, b))

    local overlay = EnsureDangerOverlay()
    if overlay and overlay.tex then
        overlay.tex:SetColorTexture(r, g, b, 0.18)
        overlay:SetAlpha(1)
        overlay:Show()
        if UIFrameFadeOut then
            UIFrameFadeOut(overlay, 0.45, 1, 0)
            C_Timer.After(0.5, function()
                if overlay then
                    overlay:Hide()
                end
            end)
        else
            C_Timer.After(0.45, function()
                if overlay then
                    overlay:SetAlpha(0)
                    overlay:Hide()
                end
            end)
        end
    end

    if PD.PlayAlertSound then
        PD.PlayAlertSound("threat", "danger-overlay", 0.2, "Master")
    else
        PlaySound(SOUNDKIT.RAID_WARNING or 8959)
    end
end

local function IsActivelyEngagingPlayer(sourceGUID, destGUID)
    if not sourceGUID then return false end
    if destGUID and destGUID == PD.playerGUID then return true end
    if PD.activeAttackers and PD.activeAttackers[sourceGUID] then return true end
    if PD.lastDamageSource and PD.lastDamageSource.guid == sourceGUID and (time() - (PD.lastDamageSource.time or 0)) <= 20 then
        return true
    end
    if UnitAffectingCombat and UnitAffectingCombat("player") and UnitExists and UnitExists("target") then
        local targetGuid = UnitGUID("target")
        if targetGuid and targetGuid == sourceGUID then
            return true
        end
    end
    return false
end

local function FindFriendlyInRenderRangeByGUID(targetGUID)
    if not targetGUID then return nil, nil end

    -- Fast path: visible friendly player nameplates (v4.7.0: live plates only).
    local PS = PD.plates
    for k = 1, PS and PS.n or 40 do
        local unit = PS and PS.list[k] or ("nameplate" .. k)
        if UnitExists(unit) and PD.SafeUnitGUID(unit) == targetGUID and PD.IsFriendlyPlayer(unit) then
            return unit, UnitName(unit)
        end
    end

    -- Fallbacks when friendly nameplates are hidden or out of plate range.
    local fixedUnits = { "target", "mouseover", "focus" }
    for _, unit in ipairs(fixedUnits) do
        if UnitExists(unit) and PD.SafeUnitGUID(unit) == targetGUID and PD.IsFriendlyPlayer(unit) then
            return unit, UnitName(unit)
        end
    end

    local maxParty = (GetNumSubgroupMembers and GetNumSubgroupMembers()) or 0
    for i = 1, maxParty do
        local unit = "party" .. i
        if UnitExists(unit) and PD.SafeUnitGUID(unit) == targetGUID and PD.IsFriendlyPlayer(unit) then
            return unit, UnitName(unit)
        end
    end

    if IsInRaid and IsInRaid() then
        local maxRaid = (GetNumGroupMembers and GetNumGroupMembers()) or 0
        for i = 1, maxRaid do
            local unit = "raid" .. i
            if UnitExists(unit) and PD.SafeUnitGUID(unit) == targetGUID and PD.IsFriendlyPlayer(unit) then
                return unit, UnitName(unit)
            end
        end
    end

    return nil, nil
end

local FRIENDLY_UNDER_ATTACK_EVENTS = {
    SWING_DAMAGE = true,
    SWING_MISSED = true,
    RANGE_DAMAGE = true,
    RANGE_MISSED = true,
    SPELL_DAMAGE = true,
    SPELL_MISSED = true,
    SPELL_PERIODIC_DAMAGE = true,
    SPELL_PERIODIC_MISSED = true,
    SPELL_AURA_APPLIED = true,
    SPELL_AURA_REFRESH = true,
}

local function IsFriendlyUnderAttackEvent(event)
    return event and FRIENDLY_UNDER_ATTACK_EVENTS[event] == true
end

local function GetBestPlayerMapPoint()
    if not C_Map or not C_Map.GetBestMapForUnit or not C_Map.GetPlayerMapPosition then
        return nil, nil, nil
    end

    local function ReadPos(mapID)
        if not mapID then return nil, nil, nil end
        local pos = C_Map.GetPlayerMapPosition(mapID, "player")
        if not pos then return nil, nil, nil end
        local x, y = pos:GetXY()
        if not x or not y then return nil, nil, nil end
        if x <= 0.005 or y <= 0.005 or x >= 0.995 or y >= 0.995 then
            return nil, nil, nil
        end
        x = math.floor(x * 1000) / 1000
        y = math.floor(y * 1000) / 1000
        return mapID, x, y
    end

    local bestMapID = C_Map.GetBestMapForUnit("player")
    local mapID, x, y = ReadPos(bestMapID)
    if mapID then
        return mapID, x, y
    end

    -- Fallback: try child maps if the best map has no reliable player position.
    if bestMapID and C_Map.GetMapChildrenInfo then
        local children = C_Map.GetMapChildrenInfo(bestMapID) or {}
        for _, child in ipairs(children) do
            local cMapID = child and child.mapID
            local cm, cx, cy = ReadPos(cMapID)
            if cm then
                return cm, cx, cy
            end
        end
    end

    return nil, nil, nil
end

local function ShortName(name)
    if not name then return nil end
    return string.match(name, "^[^-]+") or name
end

local function UnitMatchesEnemy(unit, guid, name)
    if not unit or not UnitExists(unit) then return false end

    if guid and PD.SafeUnitGUID(unit) == guid then
        return true
    end

    if name then
        local unitName = UnitName(unit)
        if unitName and ShortName(unitName) == ShortName(name) then
            return true
        end
    end

    return false
end

local function FindEnemyUnitByGuidOrName(guid, name)
    local fixedUnits = { "target", "mouseover", "focus" }
    for _, unit in ipairs(fixedUnits) do
        if UnitMatchesEnemy(unit, guid, name) then
            return unit
        end
    end

    local PS = PD.plates   -- v4.7.0: live plates only
    for k = 1, PS and PS.n or 40 do
        local unit = PS and PS.list[k] or ("nameplate" .. k)
        if UnitMatchesEnemy(unit, guid, name) then
            return unit
        end
    end

    for i = 1, 5 do
        local unit = "arena" .. i
        if UnitMatchesEnemy(unit, guid, name) then
            return unit
        end
    end

    for i = 1, 5 do
        local unit = "boss" .. i
        if UnitMatchesEnemy(unit, guid, name) then
            return unit
        end
    end

    return nil
end

local function MergeCombatLogEnemyInfo(guid, name)
    local info = {
        guid = guid,
        name = name,
        class = nil,
        level = nil,
        race = nil,
        spec = nil,
        faction = nil,
        guild = nil,
        avgIlvl = nil,
        gearType = nil,
        gearBias = nil,
    }

    local cached = guid and PD.playersByGUID and PD.playersByGUID[guid]
    if cached then
        info.class = cached.class
        info.level = cached.level
        info.race = cached.race
        info.spec = cached.spec
        info.avgIlvl = cached.avgIlvl
    end

    if guid and PD.detectedSpecs and PD.detectedSpecs[guid] then
        local detected = PD.detectedSpecs[guid]
        if detected.class then info.class = detected.class end
        if detected.spec then info.spec = detected.spec end
    end

    local unit = FindEnemyUnitByGuidOrName(guid, name)
    if unit then
        local unitName = UnitName(unit)
        if unitName then
            info.name = unitName
        end

        local _, class = UnitClass(unit)
        local _, race = UnitRace(unit)
        local faction = UnitFactionGroup and UnitFactionGroup(unit)
        local guildName = GetGuildInfo and GetGuildInfo(unit)
        local level = PD.DisplayLevel and PD.DisplayLevel(unit)

        if class then info.class = class end
        if race then info.race = race end
        if faction then info.faction = faction end
        if guildName then info.guild = guildName end
        if level then info.level = level end
    end

    if PD.RecordEnemy and info.name and guid then
        PD.RecordEnemy(info.name, guid, info.class, info.level, info.race)
    end

    cached = guid and PD.playersByGUID and PD.playersByGUID[guid]
    if cached then
        if (not info.class or info.class == "UNKNOWN") and cached.class then info.class = cached.class end
        if (not info.level or info.level == "??") and cached.level then info.level = cached.level end
        if (not info.race or info.race == "Unknown") and cached.race then info.race = cached.race end
        if (not info.spec or info.spec == "Unknown") and cached.spec then info.spec = cached.spec end
        if not info.avgIlvl and cached.avgIlvl then info.avgIlvl = cached.avgIlvl end
    end

    if PD.GetGearData and info.name and guid then
        local gearData = PD.GetGearData(info.name, guid)
        if gearData then
            if gearData.avgIlvl and gearData.avgIlvl > 0 then
                info.avgIlvl = gearData.avgIlvl
            end
            if gearData.gearType then
                info.gearType = gearData.gearType
            end
            if gearData.gearBias then
                info.gearBias = gearData.gearBias
            end
        end
    end

    return info
end

local function BuildCombatLogEnemyAlertInfo(info)
    local enemyClass = (info and info.class and info.class ~= "UNKNOWN") and info.class or "UNKNOWN"
    local classColor = PD.GetClassColor(enemyClass)
    local name = (info and info.name) or "Unknown"
    local parts = {}

    if info then
        if info.level and info.level ~= "" then
            parts[#parts + 1] = "lvl " .. tostring(info.level)
        end
        if info.race and info.race ~= "Unknown" then
            parts[#parts + 1] = tostring(info.race)
        end
        if info.class and info.class ~= "UNKNOWN" then
            parts[#parts + 1] = tostring(info.class)
        end
        if info.spec and info.spec ~= "Unknown" then
            parts[#parts + 1] = tostring(info.spec)
        end
        if info.faction and info.faction ~= "" then
            parts[#parts + 1] = tostring(info.faction)
        end
        if info.guild and info.guild ~= "" then
            parts[#parts + 1] = "<" .. tostring(info.guild) .. ">"
        end
        if info.avgIlvl and tonumber(info.avgIlvl) and tonumber(info.avgIlvl) > 0 then
            local ilvl = math.floor(tonumber(info.avgIlvl) + 0.5)
            if info.gearType and info.gearType ~= "" and info.gearType ~= "Unknown" then
                if info.gearBias and info.gearBias ~= "" then
                    parts[#parts + 1] = "iLvl " .. tostring(ilvl) .. " [" .. tostring(info.gearType) .. " | " .. tostring(info.gearBias) .. "]"
                else
                    parts[#parts + 1] = "iLvl " .. tostring(ilvl) .. " [" .. tostring(info.gearType) .. "]"
                end
            else
                parts[#parts + 1] = "iLvl " .. tostring(ilvl)
            end
        end
    end

    local formatted = classColor .. name .. "|r"
    if #parts > 0 then
        formatted = formatted .. " (" .. table.concat(parts, ", ") .. ")"
    end

    if PD.db and PD.db.pvpRecord and info then
        local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(info.guid, info.name)
        if rec then
            local kills = rec.weKilled or 0
            local deaths = (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)
            formatted = formatted .. string.format(" [PvP %dk/%dd]", kills, deaths)
        end
    end

    return formatted
end

local function HandleEnemyAttackingFriendlyInRange(event, sourceGUID, sourceName, sourceFlags, destGUID, destName, destFlags, spellName)
    if not sourceGUID or not sourceName or not destGUID then return end
    if not IsFriendlyUnderAttackEvent(event) then return end
    if not IsUsableCombatValue(sourceGUID) or not sourceGUID:match("^Player%-") then return end
    if sourceGUID == PD.playerGUID then return end

    -- Hostile enemy source only
    if not sourceFlags or bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) == 0 then
        return
    end

    -- Destination must be player and friendly to us, and currently rendered
    if not IsUsableCombatValue(destGUID) or not destGUID:match("^Player%-") then return end
    if destGUID == PD.playerGUID then return end
    if not destFlags or bit.band(destFlags, COMBATLOG_OBJECT_REACTION_FRIENDLY) == 0 then return end

    local friendlyUnit, friendlyName = FindFriendlyInRenderRangeByGUID(destGUID)
    if not friendlyUnit then return end
    local now = time()

    -- Track this state for highlight info-box indicator
    PD.enemyAttackingFriendly = PD.enemyAttackingFriendly or {}
    PD.enemyAttackingFriendly[sourceGUID] = {
        lastSeen = now,
        friendlyGuid = destGUID,
        friendlyName = friendlyName or destName,
        spellName = spellName
    }

    -- Record/update detected enemy from this engagement
    if PD.RecordEnemy then
        PD.RecordEnemy(sourceName, sourceGUID, nil, nil, nil)
    end

    -- Infer enemy class/spec from combat-log spell usage
    if spellName and PD.DetectSpecFromSpell then
        pcall(PD.DetectSpecFromSpell, sourceGUID, sourceName, spellName)
    end

    -- Throttled chat-only alert (no sound for generic friendly-attack detection)
    PD.friendlyUnderAttackThrottle = PD.friendlyUnderAttackThrottle or {}
    local key = sourceGUID .. ":" .. destGUID
    local last = PD.friendlyUnderAttackThrottle[key]
    if last and (now - last) < 15 then return end
    PD.friendlyUnderAttackThrottle[key] = now

    local school = spellName and (" via " .. spellName) or ""
    local enemyClass = (PD.playersByGUID and PD.playersByGUID[sourceGUID] and PD.playersByGUID[sourceGUID].class) or "UNKNOWN"
    local enemyColor = PD.GetClassColor(enemyClass or "UNKNOWN")
    PD.Print(PD.ColorText("Enemy attacking friendly:", 1, 0.75, 0.2) .. " " ..
        (enemyColor .. sourceName .. "|r") .. " -> " .. (friendlyName or destName or "Friendly") .. school)
end

local function ApplySessionThreatBoost(sourceGUID, amount)
    if not sourceGUID or not amount or amount <= 0 then return end
    PD.sessionThreatBoost = PD.sessionThreatBoost or {}

    local now = time()
    local existing = PD.sessionThreatBoost[sourceGUID]
    local currentBoost = existing and existing.boost or 0
    local nextBoost = math.min(4, currentBoost + amount)

    PD.sessionThreatBoost[sourceGUID] = {
        boost = nextBoost,
        lastEvent = now,
        expires = now + 180
    }
end

local function HandleDangerousEnemySpell(event, sourceGUID, sourceName, sourceFlags, destGUID, spellID, spellName)
    if not sourceGUID or not sourceName or sourceGUID == PD.playerGUID then return end
    if not IsUsableCombatValue(sourceGUID) or not sourceGUID:match("^Player%-") then return end
    if not sourceFlags or bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) == 0 then return end

    local spellDef = spellID and DANGEROUS_SPELLS[spellID]
    if not spellDef then return end

    local phase = nil
    if event == "SPELL_CAST_START" then
        phase = SPELL_PHASE_CASTING
    elseif event == "SPELL_CAST_SUCCESS" then
        phase = SPELL_PHASE_CAST
    elseif event == "SPELL_AURA_APPLIED" and destGUID == PD.playerGUID then
        phase = SPELL_PHASE_IMPACT
    end
    if not phase then return end
    if spellDef.phase and spellDef.phase ~= phase then return end

    if not IsActivelyEngagingPlayer(sourceGUID, destGUID) then
        return
    end

    PD.spellAlertThrottle = PD.spellAlertThrottle or {}
    local key = sourceGUID .. ":" .. tostring(spellID) .. ":" .. phase
    local now = time()
    local cd = spellDef.cooldown or 10
    local last = PD.spellAlertThrottle[key]
    if last and (now - last) < cd then
        return
    end
    PD.spellAlertThrottle[key] = now

    -- Keep this attacker marked active for the session while warning about casts.
    PD.activeAttackers[sourceGUID] = PD.activeAttackers[sourceGUID] or { name = sourceName, time = now }
    PD.activeAttackers[sourceGUID].name = sourceName
    PD.activeAttackers[sourceGUID].time = now

    ApplySessionThreatBoost(sourceGUID, spellDef.boost or 0)
    ShowDangerSpellVisual(sourceName, spellDef.name or spellName or ("Spell " .. tostring(spellID)), phase, spellDef.severity or 2)
end

local function DiscoverEnemyFromCombatLog(guid, name, flags)
    if not guid or not name or not flags then return end
    if guid == PD.playerGUID then return end
    if not guid:match("^Player%-") then return end
    if name == UnitName("player") then return end

    local isHostile = bit.band(flags, COMBATLOG_OBJECT_REACTION_HOSTILE) > 0
    if not isHostile then return end

    local now = time()
    PD.combatLogDiscovery = PD.combatLogDiscovery or {}
    local lastSeen = PD.combatLogDiscovery[guid]
    if lastSeen and (now - lastSeen) < 15 then
        return
    end
    PD.combatLogDiscovery[guid] = now

    local enemyInfo = MergeCombatLogEnemyInfo(guid, name)

    if PD.playersByGUID and PD.playersByGUID[guid] then
        PD.playersByGUID[guid].detectedViaCombatLog = now
    end

    -- Chat output is throttled using spotted alert cooldown to avoid spam
    local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
    if inSanctuary then
        return
    end

    PD.spottedAlertThrottle = PD.spottedAlertThrottle or {}
    local lastAlert = PD.spottedAlertThrottle[guid]
    if not lastAlert or (now - lastAlert) >= PD.SPOTTED_ALERT_COOLDOWN then
        PD.spottedAlertThrottle[guid] = now
        local info = BuildCombatLogEnemyAlertInfo(enemyInfo)
        PD.Print(PD.ColorText("Enemy detected (combat log):", 1, 0.5, 0) .. " " .. info)
        if PD.PrintPvPStats then
            PD.PrintPvPStats(name, guid, "combatlog")
        end
        local inAllianceCapital = PD.IsInAllianceCapital and PD.IsInAllianceCapital()
        if (not inAllianceCapital) and ((not PD.ShouldPlayEnemyDetectedSound) or PD.ShouldPlayEnemyDetectedSound(guid)) then
            if PD.PlayEnemyDetectedSound then
                PD.PlayEnemyDetectedSound()
            else
                PlaySound(SOUNDKIT.RAID_WARNING or 8959)
            end
        end
    end
end

local function MarkRecentlyKilledEnemy(guid, name, now)
    PD.recentKillTargets = PD.recentKillTargets or {}
    local t = now or time()

    if guid and guid:match("^Player%-") then
        PD.recentKillTargets[guid] = t
    end

    local short = ShortName(name)
    if short and short ~= "" then
        PD.recentKillTargets[string.lower(short)] = t
    end
end

local function WasRecentlyKilledByUs(guid, name, now)
    local cache = PD.recentKillTargets
    if not cache then return false end

    local t = now or time()
    local window = PD.REZ_ALERT_WINDOW or 900

    local byGuid = guid and cache[guid]
    if byGuid and (t - byGuid) <= window then
        return true
    end

    local short = ShortName(name)
    local byName = short and cache[string.lower(short)]
    if byName and (t - byName) <= window then
        return true
    end

    return false
end

local function HandleEnemyResurrectionEvent(event, sourceGUID, sourceName, destGUID, destName, spellID, spellName)
    if not destGUID or not destName then return end
    if not IsUsableCombatValue(destGUID) or not destGUID:match("^Player%-") then return end

    local isResurrectEvent = false
    if event == "SPELL_RESURRECT" then
        isResurrectEvent = true
    elseif event == "SPELL_AURA_APPLIED" and spellID and RESURRECTION_AURA_IDS[spellID] then
        isResurrectEvent = true
    end
    if not isResurrectEvent then return end

    local now = time()
    if not WasRecentlyKilledByUs(destGUID, destName, now) then
        return
    end

    PD.recentResAlertThrottle = PD.recentResAlertThrottle or {}
    local last = PD.recentResAlertThrottle[destGUID]
    if last and (now - last) < 45 then
        return
    end
    PD.recentResAlertThrottle[destGUID] = now

    if PD.RecordEnemy then
        PD.RecordEnemy(destName, destGUID, nil, nil, nil)
    end

    local caster = sourceName and (" by " .. sourceName) or ""
    local spellText = spellName and (" (" .. spellName .. ")") or ""
    PD.Print(PD.ColorText("Enemy resurrected:", 1, 0.25, 0.25) .. " " .. tostring(destName) .. caster .. spellText)

    if PD.PlayAlertSound then
        PD.PlayAlertSound("resurrect", destGUID, 20, "Master")
    elseif PD.PlayThreatAlertSound then
        PD.PlayThreatAlertSound("resurrect", destGUID, 20)
    else
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12867)
    end
end

local function HandleEnemyRangedAttackOnPlayer(event, sourceGUID, sourceName, sourceFlags, destGUID, spellID, spellName)
    if not RANGED_PLAYER_ATTACK_EVENTS[event] then return end
    if destGUID ~= PD.playerGUID then return end
    if not sourceGUID or not sourceName or sourceGUID == PD.playerGUID then return end
    if not IsUsableCombatValue(sourceGUID) or not sourceGUID:match("^Player%-") then return end
    if not sourceFlags or bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) == 0 then return end

    local now = time()
    PD.rangedAlertThrottle = PD.rangedAlertThrottle or {}
    local cd = PD.RANGED_ALERT_COOLDOWN or 12
    local last = PD.rangedAlertThrottle[sourceGUID]
    if last and (now - last) < cd then
        return
    end
    PD.rangedAlertThrottle[sourceGUID] = now

    if PD.RecordEnemy then
        PD.RecordEnemy(sourceName, sourceGUID, nil, nil, nil)
    end

    PD.activeAttackers[sourceGUID] = PD.activeAttackers[sourceGUID] or { name = sourceName, time = now }
    PD.activeAttackers[sourceGUID].name = sourceName
    PD.activeAttackers[sourceGUID].time = now

    local attackLabel = spellName or (event == "RANGE_MISSED" and "ranged attack (missed)") or "ranged attack"
    local enemyClass = (PD.playersByGUID and PD.playersByGUID[sourceGUID] and PD.playersByGUID[sourceGUID].class) or "UNKNOWN"
    local classColor = PD.GetClassColor(enemyClass)
    PD.Print(PD.ColorText("Ranged attack on you:", 1, 0.5, 0.15) .. " " .. classColor .. sourceName .. "|r via " .. attackLabel)

    if PD.PlayAlertSound then
        PD.PlayAlertSound("threat", sourceGUID, cd, "Master")
    elseif PD.PlayThreatAlertSound then
        PD.PlayThreatAlertSound("ranged", sourceGUID, cd)
    else
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866)
    end
end

local function ShouldShowStealthDetectionAlert()
    if not PD.playerClass and PD.CachePlayerSpec then
        PD.CachePlayerSpec()
    end
    return STEALTH_CAPABLE_CLASSES[PD.playerClass or ""] == true
end

local function ResolveEnemyRace(sourceGUID, sourceName)
    local enemy = (PD.playersByGUID and PD.playersByGUID[sourceGUID]) or (PD.recentEnemies and PD.recentEnemies[sourceName])
    if enemy and enemy.race then
        return enemy.race
    end

    local function ReadRaceFromUnit(unit)
        if not unit or not UnitExists(unit) then return nil end
        if sourceGUID and PD.SafeUnitGUID(unit) ~= sourceGUID then return nil end
        local _, race = UnitRace(unit)
        if race and race ~= "Unknown" then
            local unitName = UnitName(unit)
            local _, class = UnitClass(unit)
            local level = PD.DisplayLevel and PD.DisplayLevel(unit) or nil
            if PD.RecordEnemy and unitName and sourceGUID then
                PD.RecordEnemy(unitName, sourceGUID, class, level, race)
            end
            return race
        end
        return nil
    end

    local units = { "target", "mouseover", "focus" }
    for _, unit in ipairs(units) do
        local race = ReadRaceFromUnit(unit)
        if race then return race end
    end

    local PS = PD.plates   -- v4.7.0: live plates only
    for k = 1, PS and PS.n or 40 do
        local race = ReadRaceFromUnit(PS and PS.list[k] or ("nameplate" .. k))
        if race then return race end
    end

    return nil
end

local function IsStealthDetectionSpell(spellID, spellName)
    local byId = spellID and STEALTH_DETECTION_SPELLS[spellID]
    if byId then return byId end

    if not spellName then return nil end
    local lower = string.lower(spellName)
    if lower == "perception" then
        return { name = "Perception", kind = "racial", humanOnly = true }
    end
    if lower == "flare" then
        return { name = "Flare", kind = "hunter" }
    end

    -- Catch consumables and buffs that explicitly advertise stealth/visibility detection.
    if (string.find(lower, "detect", 1, true) and string.find(lower, "invis", 1, true))
        or string.find(lower, "catseye", 1, true)
        or string.find(lower, "paranoia", 1, true)
        or string.find(lower, "stealth detection", 1, true) then
        return { name = spellName, kind = "detection" }
    end

    return nil
end

local function ResolveUnitByGUID(guid)
    if not guid then return nil end

    local fixedUnits = { "target", "mouseover", "focus" }
    for _, unit in ipairs(fixedUnits) do
        if UnitExists(unit) and PD.SafeUnitGUID(unit) == guid then
            return unit
        end
    end

    local PS = PD.plates   -- v4.7.0: live plates only
    for k = 1, PS and PS.n or 40 do
        local unit = PS and PS.list[k] or ("nameplate" .. k)
        if UnitExists(unit) and PD.SafeUnitGUID(unit) == guid then
            return unit
        end
    end

    return nil
end

local function IsLikelyHostileSource(sourceGUID, sourceFlags, sourceName)
    if not IsUsableCombatValue(sourceGUID) or not sourceGUID:match("^Player-") then return false end

    if sourceFlags and bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) > 0 then
        return true
    end

    local cached = (PD.playersByGUID and PD.playersByGUID[sourceGUID]) or (sourceName and PD.recentEnemies and PD.recentEnemies[sourceName])
    if cached and cached.isEnemy ~= nil then
        return cached.isEnemy == true
    end

    local unit = ResolveUnitByGUID(sourceGUID)
    if unit and UnitIsPlayer(unit) then
        local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or nil
        local unitFaction = UnitFactionGroup and UnitFactionGroup(unit) or nil
        if playerFaction and unitFaction then
            return playerFaction ~= unitFaction
        end
        if UnitIsEnemy then
            return UnitIsEnemy(unit, "player") == true
        end
    end

    return false
end

local function HandleStealthDetectionAlert(event, sourceGUID, sourceName, sourceFlags, spellID, spellName)
    -- Spell-based stealth-detection alerts are player-only; NPC detector units are tracked in Detection.lua.
    if (event ~= "SPELL_CAST_SUCCESS") and (event ~= "SPELL_AURA_APPLIED") then return end
    if not sourceGUID or not sourceName or sourceGUID == PD.playerGUID then return end
    if not IsUsableCombatValue(sourceGUID) or not sourceGUID:match("^Player%-") then return end
    if not ShouldShowStealthDetectionAlert() then return end

    local detectDef = IsStealthDetectionSpell(spellID, spellName)
    if not detectDef then return end

    local race = ResolveEnemyRace(sourceGUID, sourceName)
    if detectDef.humanOnly and race and race ~= "Human" then return end

    PD.stealthDetectAlertThrottle = PD.stealthDetectAlertThrottle or {}
    local now = time()
    local throttleKey = sourceGUID .. ":" .. tostring(spellID or detectDef.name)
    local last = PD.stealthDetectAlertThrottle[throttleKey]
    if last and (now - last) < 20 then
        return
    end
    PD.stealthDetectAlertThrottle[throttleKey] = now

    local enemyClass = (PD.playersByGUID and PD.playersByGUID[sourceGUID] and PD.playersByGUID[sourceGUID].class) or "UNKNOWN"
    local classColor = PD.GetClassColor(enemyClass)
    local label = detectDef.name or spellName or "Stealth Detection"
    local raceText = race and (" (" .. race .. ")") or ""
    PD.Print(PD.ColorText("STEALTH DETECTION:", 1, 0.9, 0.2) .. " " .. classColor .. sourceName .. "|r used " .. label .. raceText)

    if PD.PlayThreatAlertSound then
        PD.PlayThreatAlertSound("special", sourceGUID, 20)
    else
        PlaySound((SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866)
    end
end

----------------------------------------------------------------------
-- Record a kill of an enemy player by the user.
-- Shared by the legacy combat-log path (dead on Forever: the client has no
-- CombatLogGetCurrentEventInfo) and by the PARTY_KILL event handler in
-- ForeverAttribution.lua, which is the path that works on Forever 1.60.
-- opts (optional): { class = "WARRIOR", level = 60, realm = "Realm" }
----------------------------------------------------------------------
function PD.RecordEnemyPlayerKill(destGUID, destName, event, opts)
    if not IsUsableCombatValue(destName) then return false end
    opts = opts or {}
    event = event or "PARTY_KILL"

    -- Deduplicate: PARTY_KILL and UNIT_DIED (or honor-gain) can describe the same kill.
    -- Only process the first event per victim within a 2-second window.
    PD.recentKillDedup = PD.recentKillDedup or {}
    local now_dedup = time()
    local dedupKey = IsUsableCombatValue(destGUID) and GetCombatLedgerKey(destGUID) or ("NAME:" .. string.upper(ShortName(destName) or destName))
    local lastKill = PD.recentKillDedup[dedupKey]
    if lastKill and (now_dedup - lastKill) < 2 then
        -- Duplicate event within 2s for same victim; skip
        return false
    end
    PD.recentKillDedup[dedupKey] = now_dedup
    PD.recentKillDedup["NAME:" .. string.upper(ShortName(destName) or destName)] = now_dedup
    local eventTime = time()
    local eventMapID, eventX, eventY = GetBestPlayerMapPoint()
    eventX = eventX or 0
    eventY = eventY or 0
    local eventZone = GetZoneText() or GetRealZoneText() or "Unknown"

    -- Do not record if the victim is the player themself
    if destGUID == PD.playerGUID or destName == UnitName("player") then return false end

    -- Do not record if the victim is in the player's party or raid
    if IsUsableCombatValue(destGUID) and IsGUIDInGroup and IsGUIDInGroup(destGUID) then return false end
    for i = 1, GetNumGroupMembers() do
        local unit = IsInRaid() and ("raid" .. i) or ("party" .. i)
        if UnitExists(unit) and PD.SafeUnitName(unit) == destName then return false end
    end

    -- Try to get class and level from the event, the player tables or nameplates
    local enemyClass, enemyLevel = opts.class, opts.level
    local guid = IsUsableCombatValue(destGUID) and destGUID or nil
    local canonicalGuid = guid and GetCombatLedgerKey(guid) or nil

    -- Try to get data from player tables (by GUID - most reliable; keys are canonical GUIDs)
    local playerData = canonicalGuid and PD.playersByGUID and (PD.playersByGUID[canonicalGuid] or PD.playersByGUID[guid])
    if playerData then
        enemyClass = enemyClass or playerData.class
        enemyLevel = enemyLevel or playerData.level
    end

    -- Fallback to recentEnemies (by name)
    if not enemyClass and PD.recentEnemies and PD.recentEnemies[destName] then
        enemyClass = PD.recentEnemies[destName].class
        enemyLevel = enemyLevel or PD.recentEnemies[destName].level
    end

    -- Fallback to target
    local okTN, targetName = pcall(UnitName, "target")   -- v4.3.7: may be a secret value
    if not enemyClass and UnitExists and UnitExists("target") and okTN and IsUsableCombatValue(targetName) and targetName == destName then
        local _, class = UnitClass("target")
        enemyClass = class
        enemyLevel = PD.DisplayLevel("target")
    end

    -- Realm-qualified display name for cross-realm victims (data stays GUID keyed)
    local displayName = destName
    if IsUsableCombatValue(opts.realm) and opts.realm ~= "" and not string.find(destName, "-", 1, true) then
        displayName = destName .. "-" .. opts.realm
    end

    -- Big on-screen notification (also maintains PD.killStreak used below)
    if PD.ShowKillNotification then
        local enemySpec = playerData and playerData.spec or nil
        pcall(PD.ShowKillNotification, displayName, enemyClass, enemySpec, enemyLevel, guid)
    end

    -- Record PvP kill with all available data
    if PD.RecordPvPKill then
        pcall(PD.RecordPvPKill, destName, enemyClass, enemyLevel, guid)
    end
    PD.RecordCombatLogPvPOutcome(guid, destName, "kill", eventTime)
    MarkRecentlyKilledEnemy(guid, destName, eventTime)

        -- Add kill marker to map (same pattern as death path)
        local function PlaceKillMarker(mID, mx, my)
            if mID and mx and my and mx > 0 and my > 0 and PD.AddKillMarker then
                PD.AddKillMarker(mID, mx, my, destName, enemyClass, nil, enemyLevel, guid, PD.killStreak or 1, eventTime, "you_killed_enemy")
                if PD.db and PD.db.pvpKillLog then
                    for i = 1, math.min(5, #PD.db.pvpKillLog) do
                        local e = PD.db.pvpKillLog[i]
                        local matchesVictim = (guid and e and e.enemyGuid == guid)
                            or (not guid and e and e.enemy == destName)
                        if matchesVictim and ((not e.x) or e.x == 0 or (not e.y) or e.y == 0) then
                            e.mapID = mID
                            e.x = mx
                            e.y = my
                            break
                        end
                    end
                end
            end
        end

        if eventMapID and eventX and eventY and eventX > 0 and eventY > 0 then
            PlaceKillMarker(eventMapID, eventX, eventY)
        else
            C_Timer.After(0.3, function()
                local retryMapID, rx, ry = GetBestPlayerMapPoint()
                PlaceKillMarker(retryMapID, rx or 0, ry or 0)
            end)
        end

    -- Show kill in chat (from kill log)
    PD.ChatImportant("You killed " .. displayName .. " (" .. event .. ")")
    return true
end

----------------------------------------------------------------------
-- Combat log handler
----------------------------------------------------------------------
function PD.OnCombatLog()
    local combatLogFunc = rawget(_G, "CombatLogGetCurrentEventInfo")
    if not combatLogFunc then return end
    local _, event, _, sourceGUID, sourceName, sourceFlags, _, destGUID, destName, destFlags, _, spellID, spellName = combatLogFunc()
    local playerName = UnitName("player")

    TrackCombatLogPvPActivity(event, sourceGUID, sourceName, sourceFlags, destGUID, destName, destFlags, spellID, spellName)
    if event == "UNIT_DIED" and destGUID == PD.playerGUID then
        local lastDamage = PD.lastDamageSource
        if lastDamage and lastDamage.guid and (time() - (lastDamage.time or 0)) <= 5 then
            PD.RecordCombatLogPvPOutcome(lastDamage.guid, lastDamage.name, "death")
        end
    end

    -- Extended discovery: detect hostile players from combat log beyond nameplate range
    DiscoverEnemyFromCombatLog(sourceGUID, sourceName, sourceFlags)
    DiscoverEnemyFromCombatLog(destGUID, destName, destFlags)
    HandleEnemyResurrectionEvent(event, sourceGUID, sourceName, destGUID, destName, spellID, spellName)
    HandleEnemyRangedAttackOnPlayer(event, sourceGUID, sourceName, sourceFlags, destGUID, spellID, spellName)
    HandleDangerousEnemySpell(event, sourceGUID, sourceName, sourceFlags, destGUID, spellID, spellName)
    HandleStealthDetectionAlert(event, sourceGUID, sourceName, sourceFlags, spellID, spellName)
    HandleEnemyAttackingFriendlyInRange(event, sourceGUID, sourceName, sourceFlags, destGUID, destName, destFlags, spellName)

    -- Infer enemy class/spec from combat log spell usage whenever possible
    if IsUsableCombatValue(sourceGUID) and sourceName and sourceGUID:match("^Player%-") and sourceGUID ~= PD.playerGUID and spellName then
        if sourceFlags and bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) > 0 and PD.DetectSpecFromSpell then
            pcall(PD.DetectSpecFromSpell, sourceGUID, sourceName, spellName)
        end
    end

    -- Track kills of enemy players by the user (legacy combat-log path).
    -- On Forever this handler never runs (CombatLogGetCurrentEventInfo is absent);
    -- ForeverAttribution.lua feeds PARTY_KILL into PD.RecordEnemyPlayerKill instead.
    local isPlayerKillEvent = (event == "PARTY_KILL" or event == "UNIT_DIED" or event == "SPELL_INSTAKILL")
    local isOurKill = (sourceGUID == PD.playerGUID) or (sourceName and playerName and sourceName == playerName)
    if isPlayerKillEvent and isOurKill and IsUsableCombatValue(destName) and IsPlayerCombatLogUnit(destGUID, destFlags) then
        PD.RecordEnemyPlayerKill(destGUID, destName, event)
    end

    -- Check for toxic behavior
    if PD.CheckToxic then
        PD.CheckToxic()
    end

    -- Detect stealth spells being cast
    -- (legacy combat-log path, not run on Forever). v4.5.4: the table is built
    -- once, and only a Player- source counts (a pet's Prowl / Lesser
    -- Invisibility has a Pet- / Creature- GUID and a pet spell ID).
    if event == "SPELL_CAST_SUCCESS" or event == "SPELL_AURA_APPLIED" then
        PD.CLEU_STEALTH_SPELLS = PD.CLEU_STEALTH_SPELLS or {
            [1784] = "Stealth",        -- Rogue Stealth
            [5215] = "Prowl",          -- Druid Prowl
            [66] = "Invisibility",     -- Mage Invisibility
            [32612] = "Invisibility",  -- Mage Greater Invisibility
            [58984] = "Shadowmeld",    -- Night Elf Shadowmeld
            [1856] = "Vanish",         -- Rogue Vanish
        }
        local stealthSpells = PD.CLEU_STEALTH_SPELLS
        if spellID and IsUsableCombatValue(spellID) and stealthSpells[spellID] and sourceGUID and sourceName
            and not (PD.IsPetStealthSpell and PD.IsPetStealthSpell(spellID)) then
            if IsUsableCombatValue(sourceGUID) and PD.StealthGuidKind and PD.StealthGuidKind(sourceGUID) == "player" and sourceGUID ~= PD.playerGUID then
                -- Enemy player entered stealth
                local enemy = PD.recentEnemies[sourceName]
                if enemy and not enemy.isStealthed then
                    enemy.isStealthed = true
                    enemy.stealthSpell = stealthSpells[spellID]
                    PD.stealthedEnemies[sourceGUID] = { guid = sourceGUID, name = sourceName, lastSeen = time(), partiallyVisible = false }

                    -- Alert only when this enemy is actively engaging us
                    if IsActivelyEngagingPlayer(sourceGUID, destGUID) then
                        local lastAlert = PD.stealthAlertCooldown[sourceGUID] or PD.stealthAlertCooldown[sourceName]
                        if not lastAlert or (time() - lastAlert) > 10 then
                            PD.stealthAlertCooldown[sourceGUID] = time()
                            PD.stealthAlertCooldown[sourceName] = nil

                            local classColor = PD.GetClassColor(enemy.class or "UNKNOWN")
                            local msg = PD.ColorText("STEALTH ", 1, 0.5, 0) .. classColor .. sourceName .. "|r"
                            if enemy.class then
                                msg = msg .. " (" .. enemy.class
                                if enemy.spec then
                                    msg = msg .. " " .. enemy.spec
                                end
                                msg = msg .. ") - " .. stealthSpells[spellID]
                            end

                            PD.Print(msg)
                            if PD.PlayAlertSound then
                                PD.PlayAlertSound("special", tostring(sourceGUID) .. ":stealth", 20, "Master")
                            else
                                PlaySound(SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12867)
                            end
                        end
                    end
                end
            end
        end
    end

    -- Track damage to player with stricter checks
    if destGUID == PD.playerGUID and sourceName and IsUsableCombatValue(sourceGUID) and sourceGUID:match("^Player") then
        -- Do not record if the source is the player themself
        if sourceGUID == PD.playerGUID or sourceName == UnitName("player") then return end

        -- Do not record if the source is in the player's party or raid
        for i = 1, GetNumGroupMembers() do
            local unit = IsInRaid() and ("raid" .. i) or ("party" .. i)
            if UnitExists(unit) and PD.SafeUnitName(unit) == sourceName then return end
        end

        -- Do not record if the source is friendly (same faction)
        if UnitIsFriend("player", sourceName) then return end

        -- Only record if hostile (not same faction)
        local isHostile = false
        if sourceFlags then
            isHostile = bit.band(sourceFlags, COMBATLOG_OBJECT_REACTION_HOSTILE) > 0
        end
        if not isHostile then return end

        -- Passed all checks, record as last damage source
        PD.lastDamageSource.name = sourceName
        PD.lastDamageSource.guid = sourceGUID
        PD.lastDamageSource.time = time()

        -- EXCEPTION: In excluded zones, record enemy when attacked
        if PD.IsInExcludedZone() then
            -- Try to get info from target if they're attacking us
            local targetUnit = nil
            local PS = PD.plates   -- v4.7.0: live plates only
            for k = 1, PS and PS.n or 40 do
                local unit = PS and PS.list[k] or ("nameplate" .. k)
                if UnitExists(unit) and PD.SafeUnitName(unit) == sourceName then
                    targetUnit = unit
                    break
                end
            end
            if targetUnit then
                local _, class = UnitClass(targetUnit)
                local level = PD.DisplayLevel(targetUnit)
                local _, race = UnitRace(targetUnit)
                PD.RecordEnemy(sourceName, sourceGUID, class, level, race)
                PD.ShowHighlight(targetUnit)
                PD.UpdateNameplateText(targetUnit, true)
                PD.Print(PD.ColorText("ATTACKED IN SAFE ZONE!", 1, 0, 0) .. " by " .. (PD.GetClassColor(class or "UNKNOWN") .. sourceName .. "|r"))
            else
                -- Record with minimal info
                PD.RecordEnemy(sourceName, sourceGUID, nil, nil, nil)
                PD.Print(PD.ColorText("ATTACKED IN SAFE ZONE!", 1, 0, 0) .. " by " .. sourceName)
            end
        end

        -- Track multiple attackers for gank detection
        PD.activeAttackers[sourceGUID] = { name = sourceName, time = time() }

        -- Clean up old attackers (>10 seconds)
        for guid, data in pairs(PD.activeAttackers) do
            if time() - data.time > 10 then
                PD.activeAttackers[guid] = nil
            end
        end

        -- Count active attackers
        local attackerCount = 0
        local attackerNames = {}
        for guid, data in pairs(PD.activeAttackers) do
            attackerCount = attackerCount + 1
            table.insert(attackerNames, data.name)
        end

        -- Alert if being ganked by 2+ players
        if attackerCount >= 2 and (time() - PD.gankAlertedAt) > 30 then
            PD.gankAlertedAt = time()
            PD.Print(PD.ColorText("GANK ALERT!", 1, 0, 0) .. " " .. attackerCount .. " enemies attacking: " .. table.concat(attackerNames, ", "))
            if PD.PlayAlertSound then
                PD.PlayAlertSound("gank", "multi-attackers", 30, "Master")
            else
                PlaySound(SOUNDKIT.RAID_WARNING or 8959)
            end
            if PD.debugMode then PD.Debug("Gank detected: " .. attackerCount .. " attackers") end
        end

        local enemyInfo = MergeCombatLogEnemyInfo(sourceGUID, sourceName)
        local infoText = BuildCombatLogEnemyAlertInfo(enemyInfo)
        PD.Print(PD.ColorText("Enemy detected!", 1, 0.5, 0) .. " " .. infoText .. " - via combat log")
        PD.Debug("Enemy via CLEU: " .. tostring(enemyInfo and enemyInfo.name or sourceName)
            .. " (" .. tostring(enemyInfo and enemyInfo.class or "?")
            .. " lvl " .. tostring(enemyInfo and enemyInfo.level or "?") .. ")")
    end
end

----------------------------------------------------------------------
-- v4.5.7: a death with no eligible enemy player (mob, fall, duel, unknown)
----------------------------------------------------------------------
function PD.RecordPveDeath(npcName, now, zone, mapID, x, y)
    if not PD.db then return end
    PD.db.deathLog = PD.db.deathLog or {}
    table.insert(PD.db.deathLog, 1, {
        time = now or time(),
        kind = "pve",
        npcName = npcName,
        zone = zone or (GetZoneText and GetZoneText()) or "Unknown",
        mapID = mapID,
        x = x, y = y,
        playerName = UnitName and UnitName("player") or "Unknown",
        eventType = "pve_death",
    })
    if PD.attribution then
        PD.attribution.pveDeaths = (PD.attribution.pveDeaths or 0) + 1
    end
end

function PD.RecordDuelDeath(opponent, guid, now, zone, mapID, x, y)
    if not PD.db then return end
    PD.db.deathLog = PD.db.deathLog or {}
    table.insert(PD.db.deathLog, 1, {
        time = now or time(),
        kind = "duel",
        killer = opponent,
        guid = guid,
        zone = zone or (GetZoneText and GetZoneText()) or "Unknown",
        mapID = mapID,
        x = x, y = y,
        playerName = UnitName and UnitName("player") or "Unknown",
        eventType = "duel_loss",
    })
    if PD.attribution then
        PD.attribution.duelDeaths = (PD.attribution.duelDeaths or 0) + 1
    end
end

----------------------------------------------------------------------
-- Player death handler
----------------------------------------------------------------------
function PD.OnPlayerDead()
    if not PD.db then return end
    PD.db.pvpRecord = PD.db.pvpRecord or {}
    PD.db.deathLog = PD.db.deathLog or {}

    local now = time()
    local killer = PD.lastDamageSource.name

    -- Get player coordinates - FIX: Store normalized coordinates (0-1 range)
    local mapID, x, y = GetBestPlayerMapPoint()
    x = x or 0
    y = y or 0

    local zone = GetZoneText() or GetRealZoneText() or "Unknown"
    local inInstance, instanceType = IsInInstance()
    local inStructuredPvP = inInstance and (instanceType == "pvp" or instanceType == "arena")

    local src = PD.lastDamageSource
    local kind = src.kind
    -- v4.5.7: ForeverAttribution sets kind/eligible from the killing blow.
    -- A Player- GUID or a name in recentEnemies / pvpRecord is not enough:
    -- that is how party members and friendlies were blamed for mob deaths.
    if kind ~= "pvp" and kind ~= "duel" then
        local within = killer and src.time and (now - src.time) <= 5
        if kind ~= "pve" and within and src.eligible == true then
            kind = "pvp"
        end
    end
    if kind == "pve" or not kind or (killer and kind ~= "pvp" and kind ~= "duel") then
        if kind ~= "duel" then
            local npcName = src.npcName or (kind == "pve" and killer) or nil
            PD.RecordPveDeath(npcName, now, zone, mapID, x, y)
            if npcName then
                PD.ChatImportant(PD.ColorText("KILLED", 1, 0.5, 0) .. " by NPC: " .. npcName)
            else
                PD.ChatImportant(PD.ColorText("YOU DIED", 1, 0.5, 0))
            end
            if PD.PlayAlertSound then
                PD.PlayAlertSound("death", "npc-death", 0.2, "Master")
            end
            PD.lastDamageSource.name = nil
            PD.lastDamageSource.guid = nil
            PD.lastDamageSource.time = 0
            PD.lastDamageSource.source = nil
            PD.lastDamageSource.kind = nil
            PD.lastDamageSource.eligible = nil
            return
        end
    end

    if kind == "duel" then
        PD.RecordDuelDeath(killer, src.guid, now, zone, mapID, x, y)
        PD.ChatImportant(PD.ColorText("DUEL LOSS", 1, 0.7, 0.2) .. (killer and (" vs " .. killer) or ""))
        if PD.PlayAlertSound then
            PD.PlayAlertSound("death", "duel-death", 0.2, "Master")
        end
        PD.lastDamageSource.name = nil
        PD.lastDamageSource.guid = nil
        PD.lastDamageSource.time = 0
        PD.lastDamageSource.source = nil
        PD.lastDamageSource.kind = nil
        PD.lastDamageSource.eligible = nil
        return
    end

    if killer and (now - (src.time or 0)) <= 5 then
        local killerGUID = src.guid
        local killerNormGuid = nil
        if IsUsableCombatValue(killerGUID) then
            killerNormGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(killerGUID)) or killerGUID
        end
        local killerUnit = PD.FindUnitTokenForGUID and PD.FindUnitTokenForGUID(killerGUID) or nil
        if PD.IsEligibleKiller and PD.IsEligibleKiller(killerUnit, killerGUID, killer) ~= true then
            PD.RecordPveDeath(nil, now, zone, mapID, x, y)
            PD.ChatImportant(PD.ColorText("YOU DIED", 1, 0.5, 0))
            if PD.PlayAlertSound then
                PD.PlayAlertSound("death", "npc-death", 0.2, "Master")
            end
            PD.lastDamageSource.name = nil
            PD.lastDamageSource.guid = nil
            PD.lastDamageSource.time = 0
            PD.lastDamageSource.source = nil
            PD.lastDamageSource.kind = nil
            PD.lastDamageSource.eligible = nil
            return
        end
        if killer and killerNormGuid and PD.guidByName then
            PD.guidByName[killer] = killerNormGuid
        end

        PD.RecordCombatLogPvPOutcome(killerGUID, killer, "death", now)

        -- Record death (PLAYERS ONLY) - GUID keyed, fallback to name for legacy entries
        local recordKey = (PD.GetPvPRecordKey and PD.GetPvPRecordKey(killerGUID, killer)) or killerNormGuid or killer
        local record = PD.db.pvpRecord[recordKey]
        if not record then
            record = { killedUs = 0, weKilled = 0, reasons = {} }
            PD.db.pvpRecord[recordKey] = record
        end
        record.killedUs = tonumber(record.killedUs) or 0
        if not record.faction and PD.playersByGUID and killerNormGuid and PD.playersByGUID[killerNormGuid] then
            record.faction = PD.playersByGUID[killerNormGuid].faction
        end
        record.isEnemy = true

        -- Track reason (ganked vs killed)
        local reason = "killed"
        if inStructuredPvP then
            if PD.debugMode then PD.Debug("Structured PvP death excluded from ganker metrics: " .. tostring(killer)) end
        else
            record.killedUs = record.killedUs + 1
            if record.killedUs >= 2 then
                reason = "ganked"
            end
            if record.killedUs >= 3 then
                reason = "camped"
            end
        end

        if not record.reasons then record.reasons = {} end
        table.insert(record.reasons, 1, {
            time = now,
            reason = reason,
            eventType = reason == "camped" and "enemy_camped_you" or (reason == "ganked" and "enemy_ganked_you" or "enemy_killed_you"),
            zone = zone,
            x = x,
            y = y
        })

        -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.

        -- Get killer info
        local killerClass, killerSpec = nil, nil
        local killerGuid = PD.lastDamageSource.guid
        local killerData = killerNormGuid and PD.playersByGUID and (PD.playersByGUID[killerNormGuid] or PD.playersByGUID[killerGuid])
        if killerData then
            killerClass = killerData.class
            killerSpec = killerData.spec
        elseif PD.recentEnemies and PD.recentEnemies[killer] then
            killerClass = PD.recentEnemies[killer].class
            killerSpec = PD.recentEnemies[killer].spec
        end

        -- Snapshot active attackers (players who hit us in the last 15 seconds)
        local attackCount = 0
        local attackNames = {}
        if PD.activeAttackers then
            for guid, data in pairs(PD.activeAttackers) do
                if now - data.time <= 15 then
                    attackCount = attackCount + 1
                    table.insert(attackNames, data.name)
                end
            end
        end

        -- Character name this death occurred on
        local playerCharName = UnitName("player") or "Unknown"

        -- Add to death log
        table.insert(PD.db.deathLog, 1, {
            time = now,
            killer = killer,
            killerClass = killerClass,
            killerSpec = killerSpec,
            guid = PD.lastDamageSource.guid,
            attribution = PD.lastDamageSource.source,  -- "deathrecap" | "probable" (ForeverAttribution.lua)
            kind = "pvp",
            eventType = reason == "camped" and "enemy_camped_you" or (reason == "ganked" and "enemy_ganked_you" or "enemy_killed_you"),
            zone = zone,
            mapID = mapID,
            x = x,
            y = y,
            reason = reason,
            playerName = playerCharName,
            attackerCount = attackCount,
            attackerNames = attackNames,
        })

        -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.

        -- Add death marker to map
        if mapID and x and y and x > 0 and y > 0 then
            if PD.AddDeathMarker then
                PD.AddDeathMarker(mapID, x, y, killer, killerClass, killerSpec, reason, nil, nil, nil, playerCharName, attackCount, attackNames)
                PD.Debug(string.format("Added death marker at (%.3f, %.3f) - %s", x, y, killer))
            end
        end

        PD.ChatImportant(PD.ColorText("KILLED", 1, 0, 0) .. " by " .. killer .. " (Total deaths: " .. ((PD.CountedKilledUs and PD.CountedKilledUs(record)) or record.killedUs) .. ")")
        if PD.PlayAlertSound then
            local deathKind = (reason == "ganked" or reason == "camped") and "gank" or "death"
            PD.PlayAlertSound(deathKind, killerGuid or killer or "death", 0.2, "Master")
        end
        if PD.PrintPvPStats then
            PD.PrintPvPStats(killer, killerGuid, "death")
        end

        -- Get enemy info
        local enemy = PD.recentEnemies[killer]
        local classColor = PD.GetClassColor(enemy and enemy.class or "UNKNOWN")

        -- Calculate threat and priority if we have class info
        if enemy and enemy.class then
            if PD.GetThreatScore then
                local score, label = PD.GetThreatScore(enemy.class, enemy.spec, enemy.name, enemy.level)
                PD.Print("Threat level: " .. PD.ColorThreat(score, label))
            end
            if PD.GetTargetPriority then
                local pScore, pLabel = PD.GetTargetPriority(enemy.class, enemy.spec)
                PD.Print("Target priority: " .. PD.ColorPriority(pScore, pLabel))
            end
        end

        -- Auto-report gank to channels
        if (not inStructuredPvP) and PD.db.gankReportEnabled ~= false then  -- enabled by default
            PD.ReportGank(killer, enemy, zone, x, y, (PD.CountedKilledUs and PD.CountedKilledUs(record)) or record.killedUs, reason)
        end
    else
        PD.ChatImportant(PD.ColorText("YOU DIED", 1, 0.5, 0))
        if PD.PlayAlertSound then
            PD.PlayAlertSound("death", "unknown-death", 0.2, "Master")
        end
    end

    -- Reset damage source
    PD.lastDamageSource.name = nil
    PD.lastDamageSource.guid = nil
    PD.lastDamageSource.time = 0
    PD.lastDamageSource.source = nil
end

----------------------------------------------------------------------
-- Report gank to General and LocalDefense channels (SMART - avoids spam)
----------------------------------------------------------------------
function PD.ReportGank(killerName, enemyData, zone, x, y, deathCount, reason)
    if not killerName or not zone then return end

    local now = time()
    local lastReport = PD.lastGankReport[killerName]

    -- Determine if we should report and what type
    local shouldReport = false
    local reportType = reason
    local timeSinceLastDeath = lastReport and (now - lastReport.time) or 999

    if not lastReport then
        -- First death - only report if it's a gank (not single kill)
        if deathCount == 1 then
            -- Don't report first kill - wait to see if it becomes a gank
            PD.lastGankReport[killerName] = { time = now, deathCount = deathCount, reported = false }
            PD.Debug("First death - not reporting yet")
            return
        else
            -- First report but we have multiple deaths (rejoined after disconnect?)
            shouldReport = true
            reportType = deathCount >= 3 and "camped" or "ganked"
        end
    else
        -- Subsequent deaths
        if timeSinceLastDeath < 120 then  -- Within 2 minutes = still camping
            -- Upgrade report type based on pattern
            if deathCount == 2 and not lastReport.reported then
                -- Second death - report as GANK
                shouldReport = true
                reportType = "ganked"
            elseif deathCount >= 3 then
                -- Third+ death - upgrade to CAMPING
                if lastReport.reported and reportType == "ganked" then
                    -- Upgrade previous gank to camping
                    shouldReport = true
                    reportType = "camped"
                elseif not lastReport.reported then
                    shouldReport = true
                    reportType = "camped"
                elseif deathCount % 2 == 0 then
                    -- Report every 2 deaths while camping to keep alerting
                    shouldReport = true
                    reportType = "camped"
                end
            end
        else
            -- More than 2 minutes since last death - treat as new encounter
            if deathCount >= 2 then
                shouldReport = true
                reportType = deathCount >= 3 and "camped" or "ganked"
            end
        end
    end

    if not shouldReport then
        PD.lastGankReport[killerName] = { time = now, deathCount = deathCount, reported = false }
        if PD.debugMode then PD.Debug("Not reporting - death count: " .. deathCount .. ", time since last: " .. timeSinceLastDeath) end
        return
    end

    -- Build message
    local message = "[PlayerDetector] "

    if reportType == "camped" then
        message = message .. "CORPSE CAMPING: "
    elseif reportType == "ganked" then
        message = message .. "GANK: "
    else
        message = message .. "Killed by: "
    end

    -- Build killer info
    message = message .. killerName

    if enemyData then
        if enemyData.level then
            message = message .. " (lvl " .. enemyData.level .. ")"
        end
        if enemyData.race then
            message = message .. " " .. enemyData.race
        end
        if enemyData.class then
            message = message .. " " .. enemyData.class
        end
        if enemyData.spec then
            message = message .. " [" .. enemyData.spec .. "]"
        end
    end

    message = message .. " at " .. zone
    if x > 0 and y > 0 then
        message = message .. string.format(" (%.1f, %.1f)", x, y)
    end

    if deathCount > 1 then
        message = message .. " - " .. deathCount .. "x deaths!"
    end

    -- Send to channels (if enabled - enabled by default)
    local sentTo = {}
    local sendToChannels = PD.db.settings.gankReportChannels ~= false

    if sendToChannels then
        local generalID = GetChannelName("General")
        if generalID and generalID > 0 then
            -- Deprecated: SendChatMessage to numbered channels is not supported in modern WoW
            -- SendChatMessage(message, "CHANNEL", nil, generalID)
            table.insert(sentTo, "General")
            if PD.debugMode then PD.Debug("Sent gank report to General: " .. reportType) end
        end

        local defenseID = GetChannelName("LocalDefense")
        if defenseID and defenseID > 0 then
            -- Deprecated: SendChatMessage to numbered channels is not supported in modern WoW
            -- SendChatMessage(message, "CHANNEL", nil, defenseID)
            table.insert(sentTo, "LocalDefense")
            if PD.debugMode then PD.Debug("Sent gank report to LocalDefense: " .. reportType) end
        end

        local worldDefenseID = GetChannelName("WorldDefense")
        if worldDefenseID and worldDefenseID > 0 then
            -- Deprecated: SendChatMessage to numbered channels is not supported in modern WoW
            -- SendChatMessage(message, "CHANNEL", nil, worldDefenseID)
            table.insert(sentTo, "WorldDefense")
            if PD.debugMode then PD.Debug("Sent gank report to WorldDefense: " .. reportType) end
        end
    end

    -- Update tracking
    PD.lastGankReport[killerName] = { time = now, deathCount = deathCount, reported = true, type = reportType }

    if #sentTo > 0 then
        PD.Print(PD.ColorText("Gank reported!", 1, 1, 0) .. " (" .. reportType:upper() .. ") Sent to: " .. table.concat(sentTo, ", "))
    else
        PD.Print(PD.ColorText("Could not send gank report", 1, 0.5, 0) .. " - Not in General/Defense channels")
    end
end

-- Custom alert for tracked enemies is now handled inside PD.OnCombatLog where sourceName is in scope

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Combat.lua") end end
