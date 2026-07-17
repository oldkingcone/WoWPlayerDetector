local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Utils.lua!") end

function PD.DisplayLevel(unit)
    local lvl = UnitLevel(unit)
    if lvl == -1 then
        return "??"
    end
    return lvl
end

function PD.GetPlayerData(nameOrGuid)
    if not nameOrGuid then return nil end

    if PD.playersByGUID[nameOrGuid] then
        return PD.playersByGUID[nameOrGuid], nameOrGuid
    end

    local guid = PD.guidByName[nameOrGuid]
    if guid and PD.playersByGUID[guid] then
        return PD.playersByGUID[guid], guid
    end

    if PD.recentEnemies[nameOrGuid] then
        return PD.recentEnemies[nameOrGuid], PD.recentEnemies[nameOrGuid].guid
    end
    if PD.friendlyPlayers[nameOrGuid] then
        return PD.friendlyPlayers[nameOrGuid], PD.friendlyPlayers[nameOrGuid].guid
    end

    return nil, nil
end

function PD.GetGuidFromName(name)
    return PD.guidByName[name]
end

function PD.GetNameFromGuid(guid)
    local data = PD.playersByGUID[guid]
    return data and data.name or nil
end

function PD.Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[PD]|r " .. tostring(msg))
end

function PD.Debug(msg)
end

function PD.NormalizePlayerName(name)
    if not name then return nil end
    local s = tostring(name):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    return s
end

function PD.GetPlayerNameAliases(name)
    local n = PD.NormalizePlayerName(name)
    if not n then return nil end
    local short = n:match("^[^-]+") or n
    local aliases = {
        n,
        short,
        string.lower(n),
        string.lower(short),
    }
    return aliases
end

local function BuildAliasSet(name)
    local set = {}
    local aliases = PD.GetPlayerNameAliases(name)
    if not aliases then return set end
    for _, a in ipairs(aliases) do
        set[a] = true
    end
    return set
end

function PD.FindSeenEnemyByName(name)
    local aliasSet = BuildAliasSet(name)
    if not next(aliasSet) then return nil, nil end

    -- Fast path: direct lookup by exact provided key first.
    local direct = PD.recentEnemies and PD.recentEnemies[name]
    if direct then
        return direct, direct.guid
    end

    -- Try exact and short names through guidByName.
    if PD.guidByName then
        for alias, _ in pairs(aliasSet) do
            local guid = PD.guidByName[alias]
            if guid and PD.playersByGUID and PD.playersByGUID[guid] then
                return PD.playersByGUID[guid], guid
            end
        end
    end

    -- Fallback: case-insensitive alias match across seen enemies.
    if PD.recentEnemies then
        for enemyName, enemy in pairs(PD.recentEnemies) do
            local n = enemyName and tostring(enemyName)
            local short = n and (n:match("^[^-]+") or n) or nil
            if (n and aliasSet[n]) or (short and aliasSet[short])
                or (n and aliasSet[string.lower(n)]) or (short and aliasSet[string.lower(short)]) then
                return enemy, enemy.guid
            end
        end
    end

    -- Fallback: match against playersByGUID names.
    if PD.playersByGUID then
        for guid, enemy in pairs(PD.playersByGUID) do
            local n = enemy and enemy.name
            local short = n and (n:match("^[^-]+") or n) or nil
            if (n and aliasSet[n]) or (short and aliasSet[short])
                or (n and aliasSet[string.lower(n)]) or (short and aliasSet[string.lower(short)]) then
                return enemy, guid
            end
        end
    end

    return nil, nil
end

----------------------------------------------------------------------
-- Non-blocking top-screen alert modal
----------------------------------------------------------------------
PD.topAlertQueue = PD.topAlertQueue or {}
PD.topAlertActive = PD.topAlertActive or false
PD.topAlertThrottle = PD.topAlertThrottle or {}
PD.threatSoundThrottle = PD.threatSoundThrottle or {}

function PD.PlayThreatAlertSound(kind, key, cooldown)
    local now = time()
    local throttleKey = tostring(kind or "threat") .. ":" .. tostring(key or "global")
    local last = PD.threatSoundThrottle[throttleKey]
    local minGap = cooldown or 20
    if last and (now - last) < minGap then
        return false
    end
    PD.threatSoundThrottle[throttleKey] = now

    local soundId
    if kind == "ganker" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866
    elseif kind == "targeted_alliance_pvp" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12867
    elseif kind == "trap" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866
    elseif kind == "special" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12867
    elseif kind == "targeted" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1) or 12889
    elseif kind == "ranged" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866
    elseif kind == "resurrect" then
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_3) or 12867
    else
        soundId = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_1) or 12889
    end

    local ok = pcall(PlaySound, soundId)
    if not ok then
        pcall(PlaySound, (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12866)
    end
    return true
end

local function EnsureTopAlertFrame()
    if PD.topAlertFrame then
        return PD.topAlertFrame
    end

    local f = CreateFrame("Frame", "PlayerDetectorTopAlertFrame", UIParent)
    f:SetSize(560, 46)
    f:SetPoint("TOP", UIParent, "TOP", 0, -70)
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel(800)
    f:SetClampedToScreen(true)
    f:EnableMouse(false)
    f:Hide()

    -- Background fill works on all clients without BackdropTemplate support.
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.bg:SetColorTexture(0.02, 0.02, 0.02, 0.82)

    -- Accent bars approximate a border without relying on SetBackdrop.
    f.topBar = f:CreateTexture(nil, "BORDER")
    f.topBar:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.topBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    f.topBar:SetHeight(2)

    f.bottomBar = f:CreateTexture(nil, "BORDER")
    f.bottomBar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)
    f.bottomBar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    f.bottomBar:SetHeight(2)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.title:SetPoint("TOP", f, "TOP", 0, -8)

    f.subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.subtitle:SetPoint("TOP", f.title, "BOTTOM", 0, -4)

    PD.topAlertFrame = f
    return f
end

local function PumpTopAlertQueue()
    if PD.topAlertActive then return end
    if #PD.topAlertQueue == 0 then return end

    local nextAlert = table.remove(PD.topAlertQueue, 1)
    if not nextAlert then return end

    local frame = EnsureTopAlertFrame()
    local color = nextAlert.color or { 1, 0.25, 0.25 }
    if frame.topBar then frame.topBar:SetColorTexture(color[1], color[2], color[3], 0.95) end
    if frame.bottomBar then frame.bottomBar:SetColorTexture(color[1], color[2], color[3], 0.95) end
    frame.title:SetText(nextAlert.title or "Enemy Alert")
    frame.title:SetTextColor(color[1], color[2], color[3])
    frame.subtitle:SetText(nextAlert.subtitle or "")
    frame.subtitle:SetTextColor(1, 1, 1)
    frame:SetAlpha(1)
    frame:Show()

    PD.topAlertActive = true
    C_Timer.After(nextAlert.duration or 3.0, function()
        if frame then frame:Hide() end
        PD.topAlertActive = false
        PumpTopAlertQueue()
    end)
end

function PD.ShowTopAlert(key, title, subtitle, color, cooldown, duration)
    local now = time()
    if key then
        local last = PD.topAlertThrottle[key]
        if last and (now - last) < (cooldown or 20) then
            return
        end
        PD.topAlertThrottle[key] = now
    end

    table.insert(PD.topAlertQueue, {
        title = title,
        subtitle = subtitle,
        color = color,
        duration = duration or 3.0,
    })
    PD.Debug("TopAlert queued: " .. tostring(title) .. " | " .. tostring(subtitle))
    PumpTopAlertQueue()
end

----------------------------------------------------------------------
-- Toxic/special-alert matching helpers
----------------------------------------------------------------------
local function BuildToxicLookupNames(name)
    local names = {}
    local aliases = PD.GetPlayerNameAliases(name)
    if aliases then
        for _, a in ipairs(aliases) do
            names[a] = true
        end
    end
    return names
end

function PD.GetToxicRecord(name, guid)
    if not PD.db or not PD.db.toxicPlayers then
        return nil, nil
    end

    local toxicPlayers = PD.db.toxicPlayers
    local normalizedGuid = guid and ((PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid) or nil

    if normalizedGuid and toxicPlayers[normalizedGuid] then
        return toxicPlayers[normalizedGuid], normalizedGuid
    end
    if guid and toxicPlayers[guid] then
        return toxicPlayers[guid], guid
    end

    local lookup = BuildToxicLookupNames(name)
    for k, rec in pairs(toxicPlayers) do
        if type(k) == "string" and lookup[k] then
            return rec, k
        end
        if rec and rec.name and lookup[rec.name] then
            return rec, k
        end
        if rec and rec.aliases then
            for alias, _ in pairs(rec.aliases) do
                if lookup[alias] then
                    return rec, k
                end
            end
        end
    end

    -- Last fallback: try resolving seen enemy by name and match by GUID key.
    local _, seenGuid = PD.FindSeenEnemyByName(name)
    local seenNorm = seenGuid and ((PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(seenGuid)) or seenGuid) or nil
    if seenNorm and toxicPlayers[seenNorm] then
        return toxicPlayers[seenNorm], seenNorm
    end

    return nil, nil
end

----------------------------------------------------------------------
-- Color helper
----------------------------------------------------------------------
function PD.ColorText(text, r, g, b)
    return string.format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, text)
end

----------------------------------------------------------------------
-- Class color
----------------------------------------------------------------------
function PD.GetClassColor(class)
    local colors = RAID_CLASS_COLORS[class]
    if colors then
        return string.format("|cff%02x%02x%02x", colors.r * 255, colors.g * 255, colors.b * 255)
    end
    return "|cffffffff"
end

----------------------------------------------------------------------
-- Threat color based on score
----------------------------------------------------------------------
function PD.GetThreatColor(score)
    if score >= 8 then
        return "|cffFF0000"  -- Red (Extreme)
    elseif score >= 6 then
        return "|cffFF8800"  -- Orange (High)
    elseif score >= 4 then
        return "|cffFFFF00"  -- Yellow (Medium)
    else
        return "|cff00FF00"  -- Green (Low)
    end
end

----------------------------------------------------------------------
-- Check if unit is enemy player (opposite faction)
----------------------------------------------------------------------
function PD.IsEnemyPlayer(unit)
    if not UnitExists(unit) then return false end
    if not UnitIsPlayer(unit) then return false end

    -- Never consider ourselves an enemy
    if UnitIsUnit(unit, "player") then return false end

    local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or nil
    local unitFaction = UnitFactionGroup and UnitFactionGroup(unit) or nil

    -- Opposite-faction players can read as neutral in sanctuary/capital contexts.
    if playerFaction and unitFaction then
        return playerFaction ~= unitFaction
    end

    -- Fallback: reaction 1-2 = hostile, 3-4 = neutral, 5+ = friendly.
    local reaction = UnitReaction and UnitReaction(unit, "player") or nil
    if reaction then
        return reaction <= 2
    end

    return UnitIsEnemy and UnitIsEnemy(unit, "player") or false
end

----------------------------------------------------------------------
-- Check if unit is friendly player (same faction)
----------------------------------------------------------------------
function PD.IsFriendlyPlayer(unit)
    if not UnitExists(unit) then return false end
    if not UnitIsPlayer(unit) then return false end

    -- Skip ourselves
    if UnitIsUnit(unit, "player") then return false end

    local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or nil
    local unitFaction = UnitFactionGroup and UnitFactionGroup(unit) or nil
    if playerFaction and unitFaction then
        return playerFaction == unitFaction
    end

    local reaction = UnitReaction and UnitReaction(unit, "player") or nil
    if reaction then
        return reaction >= 5
    end

    return not (UnitIsEnemy and UnitIsEnemy(unit, "player") or false)
end

----------------------------------------------------------------------
-- Record enemy player with all available info
----------------------------------------------------------------------
local function GetHistoricalFirstSeen(guid, name)
    if not (PD and PD.GetPvPRecordByGuidOrName) then return nil, nil end
    local rec = PD.GetPvPRecordByGuidOrName(guid, name)
    if not rec then return nil, nil end
    return tonumber(rec.firstSeenAt), rec.firstSeenZone
end

local function GetHistoricalKnownLevel(guid, name)
    if not (PD and PD.GetPvPRecordByGuidOrName) then return nil end
    local rec = PD.GetPvPRecordByGuidOrName(guid, name)
    if not rec then return nil end
    local knownLevel = tonumber(rec.knownLevel)
    if knownLevel and knownLevel > 0 then
        return knownLevel
    end
    return nil
end

local function ResolveFirstSeenData(existing, previousByGuid, previousByName, historicalFirstSeen, historicalFirstZone, now, currentZone)
    local firstSeen = existing and tonumber(existing.firstSeen) or nil
    local firstSeenZone = existing and existing.firstSeenZone or nil

    local function Consider(ts, zone)
        ts = tonumber(ts)
        if not ts then return end
        if (not firstSeen) or ts < firstSeen then
            firstSeen = ts
            firstSeenZone = zone or firstSeenZone
        elseif (not firstSeenZone) and zone then
            firstSeenZone = zone
        end
    end

    Consider(previousByGuid and previousByGuid.firstSeen, previousByGuid and previousByGuid.firstSeenZone)
    Consider(previousByName and previousByName.firstSeen, previousByName and previousByName.firstSeenZone)
    Consider(historicalFirstSeen, historicalFirstZone)

    if not firstSeen then
        firstSeen = now
    end
    if not firstSeenZone then
        firstSeenZone = currentZone
    end

    return firstSeen, firstSeenZone
end

local function CountEncounterIfNew(canonical, now, currentZone)
    local settingsWindow = PD and PD.db and PD.db.settings and tonumber(PD.db.settings.encounterWindowSeconds) or nil
    local defaultWindow = (PD and PD.ENCOUNTER_REVISIT_WINDOW) or 120
    local encounterWindow = settingsWindow or defaultWindow
    if encounterWindow < 30 then encounterWindow = 30 end

    local seenCount = tonumber(canonical.seenCount) or 0
    local lastEncounterAt = tonumber(canonical.lastEncounterAt)
    local lastEncounterZone = canonical.lastEncounterZone
    local shouldCount = false

    if seenCount <= 0 or not lastEncounterAt then
        shouldCount = true
    elseif (now - lastEncounterAt) >= encounterWindow then
        shouldCount = true
    elseif currentZone and lastEncounterZone and currentZone ~= lastEncounterZone and (now - lastEncounterAt) >= 30 then
        shouldCount = true
    end

    if shouldCount then
        canonical.seenCount = seenCount + 1
        canonical.lastEncounterAt = now
        canonical.lastEncounterZone = currentZone
    else
        canonical.seenCount = seenCount
    end

    return shouldCount
end

function PD.RecordEnemy(name, guid, class, level, race)
    if not name or not guid then
        PD.Debug("RecordEnemy FAILED - name=" .. tostring(name) .. " guid=" .. tostring(guid))
        return
    end

    local now = time()
    local currentZone = PD.currentZone or GetRealZoneText() or "Unknown"
    local previousGuid = PD.guidByName and PD.guidByName[name]
    local previousByGuid = nil
    if previousGuid and previousGuid ~= guid and PD.playersByGUID then
        previousByGuid = PD.playersByGUID[previousGuid]
    end
    local previousByName = PD.recentEnemies and PD.recentEnemies[name]
    local historicalFirstSeen, historicalFirstZone = GetHistoricalFirstSeen(guid, name)
    local historicalKnownLevel = GetHistoricalKnownLevel(guid, name)

    -- Prefer previously stored direct level when current encounter cannot read level.
    local parsedLevel = tonumber(level)
    local levelUnknown = (level == nil) or (level == "??") or (not parsedLevel)
    if levelUnknown and historicalKnownLevel then
        level = historicalKnownLevel
        parsedLevel = historicalKnownLevel
    end

    -- GUID-based indexing (primary)
    local existing = PD.playersByGUID[guid]
    local firstSeen, firstSeenZone = ResolveFirstSeenData(existing, previousByGuid, previousByName, historicalFirstSeen, historicalFirstZone, now, currentZone)
    if existing then
        existing.lastSeen = now
        existing.lastSeenZone = currentZone
        existing.firstSeen = firstSeen
        existing.firstSeenZone = firstSeenZone
        existing.name = name  -- Update name in case it changed
        if class then existing.class = class end
        if level then
            existing.level = level
            existing.levelIsEstimate = false
        end
        if race then existing.race = race end
    else
        PD.playersByGUID[guid] = {
            name = name,
            guid = guid,
            class = class or "UNKNOWN",
            level = level or "??",
            race = race or "Unknown",
            firstSeen = firstSeen,
            firstSeenZone = firstSeenZone,
            lastSeen = now,
            lastSeenZone = currentZone,
            isEnemy = true,
            levelIsEstimate = false,
            specDetectedAt = nil,
            -- Default gear values (will be replaced when inspection completes)
            avgIlvl = 0,  -- 0 indicates unknown/default
            gearScore = 0,
            gearType = "Unknown",
            qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
        }

        -- Check if we have cached spec detection
        if PD.detectedSpecs[guid] then
            PD.playersByGUID[guid].spec = PD.detectedSpecs[guid].spec
            PD.playersByGUID[guid].class = PD.detectedSpecs[guid].class
            PD.playersByGUID[guid].specDetectedAt = PD.detectedSpecs[guid].time
            PD.Debug("New enemy: " .. name .. " with cached spec: " .. PD.detectedSpecs[guid].spec)
        else
            PD.Debug("New enemy: " .. name .. " (" .. (race or "?") .. " " .. (class or "?") .. " lvl " .. (level or "?") .. ") - gear data defaults set")
        end
    end

    -- Update name->GUID lookup
    PD.guidByName[name] = guid

    -- Keep PvP stats persistent per enemy by canonicalizing records to normalized GUID.
    if PD.db and PD.db.pvpRecord then
        local normalizedGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or tostring(guid)
        local pvp = PD.db.pvpRecord
        local canonical = pvp[normalizedGuid]
        local aliasRecord = nil
        local aliasKey = nil

        if PD.GetPvPRecordByGuidOrName then
            aliasRecord, aliasKey = PD.GetPvPRecordByGuidOrName(guid, name)
        else
            aliasRecord = pvp[name]
            aliasKey = name
        end

        if not canonical and aliasRecord then
            canonical = aliasRecord
            if aliasKey and aliasKey ~= normalizedGuid then
                pvp[aliasKey] = nil
            end
        end

        if not canonical then
            canonical = { killedUs = 0, weKilled = 0, reasons = {}, guid = normalizedGuid }
        end

        canonical.killedUs = tonumber(canonical.killedUs) or 0
        canonical.weKilled = tonumber(canonical.weKilled) or 0
        canonical.reasons = canonical.reasons or {}
        canonical.guid = normalizedGuid
        canonical.lastSeenAt = now
        canonical.lastSeenName = name

        if parsedLevel and parsedLevel > 0 then
            canonical.knownLevel = parsedLevel
            canonical.knownLevelAt = now
        end

        if (not canonical.firstSeenAt) and firstSeen then
            canonical.firstSeenAt = firstSeen
        elseif firstSeen and tonumber(canonical.firstSeenAt) and firstSeen < tonumber(canonical.firstSeenAt) then
            canonical.firstSeenAt = firstSeen
        end
        if (not canonical.firstSeenZone) and firstSeenZone then
            canonical.firstSeenZone = firstSeenZone
        end

        CountEncounterIfNew(canonical, now, currentZone)

        pvp[normalizedGuid] = canonical
    end

    -- Legacy compatibility - maintain name-based index
    PD.recentEnemies[name] = PD.playersByGUID[guid]
end

----------------------------------------------------------------------
-- Record friendly player with all available info
----------------------------------------------------------------------
function PD.RecordFriendly(name, guid, class, level, race)
    if not name or not guid then
        PD.Debug("RecordFriendly FAILED - name=" .. tostring(name) .. " guid=" .. tostring(guid))
        return
    end

    local now = time()
    local currentZone = PD.currentZone or GetRealZoneText() or "Unknown"
    local previousGuid = PD.guidByName and PD.guidByName[name]
    local previousByGuid = nil
    if previousGuid and previousGuid ~= guid and PD.playersByGUID then
        previousByGuid = PD.playersByGUID[previousGuid]
    end
    local previousByName = PD.friendlyPlayers and PD.friendlyPlayers[name]

    -- GUID-based indexing (primary)
    local existing = PD.playersByGUID[guid]
    if existing then
        existing.lastSeen = now
        existing.lastSeenZone = currentZone
        if not existing.firstSeen then
            existing.firstSeen = (previousByGuid and previousByGuid.firstSeen) or (previousByName and previousByName.firstSeen) or now
        end
        if not existing.firstSeenZone then
            existing.firstSeenZone = (previousByGuid and previousByGuid.firstSeenZone) or (previousByName and previousByName.firstSeenZone) or currentZone
        end
        existing.name = name  -- Update name in case it changed
        if class then existing.class = class end
        if level then existing.level = level end
        if race then existing.race = race end
    else
        PD.playersByGUID[guid] = {
            name = name,
            guid = guid,
            class = class or "UNKNOWN",
            level = level or "??",
            race = race or "Unknown",
            firstSeen = (previousByGuid and previousByGuid.firstSeen) or (previousByName and previousByName.firstSeen) or now,
            firstSeenZone = (previousByGuid and previousByGuid.firstSeenZone) or (previousByName and previousByName.firstSeenZone) or currentZone,
            lastSeen = now,
            lastSeenZone = currentZone,
            isEnemy = false,
            spec = nil,
            specDetectedAt = nil,
            -- Default gear values (will be replaced when inspection completes)
            avgIlvl = 0,  -- 0 indicates unknown/default
            gearScore = 0,
            gearType = "Unknown",
            qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
        }
        PD.Debug("New friendly: " .. name .. " (" .. (race or "?") .. " " .. (class or "?") .. " lvl " .. (level or "?") .. ") - gear data defaults set")
    end

    -- Update name->GUID lookup
    PD.guidByName[name] = guid

    -- Legacy compatibility - maintain name-based index
    PD.friendlyPlayers[name] = PD.playersByGUID[guid]
end

----------------------------------------------------------------------
-- Check if unit is stealthed
----------------------------------------------------------------------
function PD.IsUnitStealthed(unit)
    if not UnitExists(unit) then return false end

    -- Check common stealth buffs
    local stealthSpells = {
        1784,   -- Stealth (Rogue)
        5215,   -- Prowl (Druid)
        66,     -- Invisibility (Mage)
        32612,  -- Invisibility (Mage - greater)
        58984,  -- Shadowmeld (Night Elf racial)
    }



    -- Use rawget to safely reference UnitBuff, fallback accepts same args
    local unitBuff = rawget(_G, "UnitBuff") or function(unit, index)
        return nil
    end

    for i = 1, 40 do
        local name, _, _, _, _, _, _, _, _, spellId = unitBuff(unit, i)
        if not name then break end
        for _, stealthId in ipairs(stealthSpells) do
            if spellId == stealthId then
                return true, name
            end
        end
    end

    return false
end

----------------------------------------------------------------------
-- Detect stealth state change
----------------------------------------------------------------------
function PD.CheckStealthState(unit, name, guid)
    if not name or not guid then return end

    local enemy = PD.recentEnemies[name]
    if not enemy then return end

    local isStealthed, stealthName = PD.IsUnitStealthed(unit)
    local wasStealthed = enemy.isStealthed

    -- State changed: not stealthed -> stealthed
    if isStealthed and not wasStealthed then
        enemy.isStealthed = true
        enemy.stealthSpell = stealthName
        PD.stealthedEnemies[guid] = { guid = guid, name = name, lastSeen = time(), partiallyVisible = false }

        -- Alert user (with cooldown to prevent spam)
        local lastAlert = PD.stealthAlertCooldown[guid] or PD.stealthAlertCooldown[name]
        if not lastAlert or (time() - lastAlert) > 10 then
            PD.stealthAlertCooldown[guid] = time()
            PD.stealthAlertCooldown[name] = nil

            local classColor = PD.GetClassColor(enemy.class or "UNKNOWN")
            local msg = PD.ColorText("⚠ STEALTH ", 1, 0.5, 0) .. classColor .. name .. "|r"
            if enemy.class then
                msg = msg .. " (" .. enemy.class
                if enemy.spec then
                    msg = msg .. " " .. enemy.spec
                end
                msg = msg .. ")"
            end

            PD.Print(msg)
            PlaySound(SOUNDKIT.ALARM_CLOCK_WARNING_3 or 12867)
        end

    -- State changed: stealthed -> not stealthed
    elseif not isStealthed and wasStealthed then
        enemy.isStealthed = false
        enemy.stealthSpell = nil
        PD.stealthedEnemies[guid] = nil
        PD.stealthedEnemies[name] = nil

        PD.Debug("Destealthed: " .. name)
    end
end

----------------------------------------------------------------------
-- Check for partial stealth detection (spotted but still hidden)
----------------------------------------------------------------------
function PD.DetectPartialStealth(unit, name, guid)
    if not name or not guid then return end
    if not UnitExists(unit) then return end

    -- If we can see the nameplate but unit is not fully visible, they're partially spotted
    local isStealthed = PD.IsUnitStealthed(unit)

    if isStealthed then
        local stealthEntry = PD.stealthedEnemies[guid] or PD.stealthedEnemies[name]
        if stealthEntry and not stealthEntry.partiallyVisible then
            stealthEntry.partiallyVisible = true
            stealthEntry.lastSeen = time()

            -- Alert about partial detection
            local enemy = PD.recentEnemies[name]
            local classColor = enemy and PD.GetClassColor(enemy.class or "UNKNOWN") or "|cffffffff"

            PD.Print(PD.ColorText("👁 SPOTTED ", 1, 1, 0) .. classColor .. name .. "|r" .. " (partially visible)")
            PlaySound(SOUNDKIT.ALARM_CLOCK_WARNING_2 or 12867)
        end
    end
end

----------------------------------------------------------------------
-- Get player's average item level
----------------------------------------------------------------------
PD.playerIlvlCache = nil
PD.playerIlvlCacheTime = 0

function PD.GetPlayerAverageIlvl()
    local now = time()

    -- Cache for 60 seconds to avoid repeated scans
    if PD.playerIlvlCache and (now - PD.playerIlvlCacheTime) < 60 then
        return PD.playerIlvlCache
    end

    local totalIlvl = 0
    local slotCount = 0

    -- Equipment slots to check
    local slots = {
        1,  -- Head
        2,  -- Neck
        3,  -- Shoulder
        5,  -- Chest
        6,  -- Waist
        7,  -- Legs
        8,  -- Feet
        9,  -- Wrist
        10, -- Hands
        11, -- Finger 1
        12, -- Finger 2
        13, -- Trinket 1
        14, -- Trinket 2
        15, -- Back
        16, -- Main Hand
        17, -- Off Hand
        18, -- Ranged
    }

    for _, slotId in ipairs(slots) do
        local itemLink = GetInventoryItemLink("player", slotId)
        if itemLink then
            local ilvl = nil


            -- Use only GetItemInfo (GetDetailedItemLevelInfo is deprecated)
            local _, _, _, itemLevel = GetItemInfo(itemLink)
            -- In modern WoW, GetItemInfo may return nil if not cached
            if itemLevel and itemLevel > 0 then
                totalIlvl = totalIlvl + itemLevel
                slotCount = slotCount + 1
            end
        end
    end

    if slotCount == 0 then
        return nil
    end

    local avgIlvl = math.floor(totalIlvl / slotCount)

    -- Update cache
    PD.playerIlvlCache = avgIlvl
    PD.playerIlvlCacheTime = now

    PD.Debug("Player average ilvl: " .. avgIlvl .. " (" .. slotCount .. " slots)")

    return avgIlvl
end

----------------------------------------------------------------------
-- Get player's gear breakdown (PvP/PvE, quality counts)
----------------------------------------------------------------------
function PD.GetPlayerGearBreakdown()
    -- Cache for 30 seconds
    local now = time()
    if PD.playerGearCache and PD.playerGearCacheTime and (now - PD.playerGearCacheTime) < 30 then
        return PD.playerGearCache
    end

    local slots = {1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17}
    local pvpGearCount = 0
    local tierGearCount = 0
    local totalItems = 0
    local qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
    local totalIlvl = 0

    -- PvP gear keywords
    local pvpKeywords = {"Gladiator", "Vindicator", "Merciless", "Vengeful", "Brutal", "Guardian's", "Deadly", "Furious", "Relentless", "Wrathful"}

    -- Tier set-name fragments across T4-T10
    local tierKeywords = {
        -- T4/T5/T6
        "justicar", "aldor", "incarnate", "cyclone", "warbringer", "demon stalker", "voidheart", "netherblade", "deathmantle",
        "crystalforge", "avatar", "nordrassil", "cataclysm", "destroyer", "riftstalker", "rift stalker", "corruptor", "tirisfal",
        "lightbringer", "absolution", "slayer's", "thunderheart", "onslaught", "gronnstalker", "skyshatter", "tempest",
        -- T7/T8/T9/T10
        "heroes'", "valorous", "redemption", "earthshatter", "dreamwalker", "bonescythe", "frostfire", "plagueheart", "dreadnaught", "cryptstalker", "scourgeborne",
        "conqueror's aegis", "conqueror's worldbreaker", "conqueror's nightsong", "conqueror's terrorblade", "conqueror's kirin tor", "conqueror's deathbringer", "conqueror's siegebreaker", "conqueror's sanctification", "conqueror's scourgestalker", "conqueror's darkruned",
        "hellscream's", "wrynn's", "thrall's", "khadgar's", "kel'thuzad's", "malfurion's", "nobundo's", "runetotem's", "garona's", "mekkatorque's", "sunstrider's", "velen's", "zabra's", "morgraine's", "thassarian's", "koltira's", "turalyon's", "liadrin's",
        "sanctified", "lightsworn", "dark coven", "bloodmage", "scourgelord", "frost witch", "ymirjar", "ahn'kahar", "lasherweave", "shadowblade",
    }

    -- Dungeon/Heroic sets to EXCLUDE
    local dungeonKeywords = {"Hallowed", "Incanter's", "Wastewalker", "Assassin's", "Doomplate", "Mana-Etched", "Moonchild", "Ebon Blade", "Overcaster", "Savage", "Undying", "Frostborne", "Runecaster", "Bloodsoul", "Runic"}

    for _, slotId in ipairs(slots) do
        local itemLink = GetInventoryItemLink("player", slotId)
        if itemLink then
            totalItems = totalItems + 1

            -- Get item quality
            local quality = GetInventoryItemQuality("player", slotId)
            if quality then
                qualityCounts[quality] = qualityCounts[quality] + 1
            end

            -- Get item level (GetDetailedItemLevelInfo is deprecated)
            local _, _, _, itemLevel = GetItemInfo(itemLink)
            -- In modern WoW, GetItemInfo may return nil if not cached
            if itemLevel and itemLevel > 0 then
                totalIlvl = totalIlvl + itemLevel
            end

            -- Check for PvP gear
            local itemID = tonumber(itemLink:match("item:(%d+)"))
            if itemID then
                -- Note: GetItemInfo is async in modern WoW; may return nil if not cached
                local itemName = GetItemInfo(itemID)
                if itemName then
                    local lowerName = itemName:lower()

                    for _, keyword in ipairs(pvpKeywords) do
                        if lowerName:find(keyword:lower(), 1, true) then
                            pvpGearCount = pvpGearCount + 1
                            break
                        end
                    end

                    -- Check for tier gear (EXCLUDE dungeon sets first)
                    local isDungeonSet = false
                    for _, dungeonKeyword in ipairs(dungeonKeywords) do
                        if lowerName:find(dungeonKeyword:lower(), 1, true) then
                            isDungeonSet = true
                            break
                        end
                    end

                    -- Only count as tier if NOT a dungeon set
                    if not isDungeonSet then
                        for _, keyword in ipairs(tierKeywords) do
                            if lowerName:find(keyword:lower(), 1, true) then
                                tierGearCount = tierGearCount + 1
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    if totalItems == 0 then
        return nil
    end

    local avgIlvl = math.floor(totalIlvl / totalItems)
    local pvpPercentage = math.floor((pvpGearCount / totalItems) * 100)
    local tierPercentage = math.floor((tierGearCount / totalItems) * 100)

    -- Determine gear type
    local isPvPGeared = pvpPercentage >= 30
    local hasTierSet = tierGearCount >= 2

    local gearType = "Mixed"
    if isPvPGeared and tierPercentage < 20 then
        gearType = "PvP"
    elseif hasTierSet and pvpPercentage < 20 then
        gearType = "PvE"
    elseif isPvPGeared and hasTierSet then
        gearType = "Hybrid"
    end

    local breakdown = {
        avgIlvl = avgIlvl,
        totalItems = totalItems,
        pvpGearCount = pvpGearCount,
        pvpPercentage = pvpPercentage,
        isPvPGeared = isPvPGeared,
        tierGearCount = tierGearCount,
        tierPercentage = tierPercentage,
        hasTierSet = hasTierSet,
        gearType = gearType,
        qualityCounts = qualityCounts
    }

    -- Update cache
    PD.playerGearCache = breakdown
    PD.playerGearCacheTime = now

    PD.Debug(string.format("Player gear: %d ilvl, %s type, %d%% PvP, %d%% tier",
        avgIlvl, gearType, pvpPercentage, tierPercentage))

    return breakdown
end

----------------------------------------------------------------------
-- Calculate gear advantage/disadvantage modifier for threat
-- Returns adjustment value: negative = we have advantage, positive = they have advantage
----------------------------------------------------------------------
function PD.CalculateGearAdvantage(enemyName)
    if not enemyName then return 0 end

    -- Get player's gear breakdown
    local myGear = PD.GetPlayerGearBreakdown()
    if not myGear then return 0 end

    -- Get enemy's gear data (by GUID if available)
    local enemyData = PD.recentEnemies[enemyName]
    local enemyGuid = enemyData and enemyData.guid
    local enemyGear = PD.GetGearData and PD.GetGearData(enemyName, enemyGuid)

    -- CRITICAL: Only use gear data if it's been actually inspected (not default values)
    -- avgIlvl = 0 means default/uninspected, avgIlvl > 0 means real data
    if not enemyGear or not enemyGear.avgIlvl or enemyGear.avgIlvl == 0 then
        PD.Debug("CalculateGearAdvantage: No valid gear data for " .. enemyName .. " (not inspected yet)")
        return 0
    end

    local gearAdj = 0

    -- GEAR TYPE CLASSIFICATION (New simplified system)
    -- Types: Mix, T4-T10 (PvE tier), Honor/S1-S8 (PvP seasons)
    local myType = myGear.gearType
    local enemyType = enemyGear.gearType

    -- Helper: Determine if gear type is PvP
    local function isPvPGear(gearType)
        if not gearType then return false end
        return gearType == "Honor" or (type(gearType) == "string" and gearType:match("^S%d+$"))
    end

    -- Helper: Determine if gear type is Tier
    local function isTierGear(gearType)
        if not gearType then return false end
        return type(gearType) == "string" and gearType:match("^T%d+$")
    end

    -- Helper: Get tier/season number for progression comparison
    local function getProgression(gearType)
        if not gearType or type(gearType) ~= "string" then return nil end
        if gearType:match("^T(%d+)$") then
            return tonumber(gearType:match("^T(%d+)$"))
        elseif gearType:match("^S(%d+)$") then
            return tonumber(gearType:match("^S(%d+)$"))
        elseif gearType == "Honor" then
            return 0  -- Pre-season
        end
        return nil
    end

    local myIsPvP = isPvPGear(myType)
    local enemyIsPvP = isPvPGear(enemyType)
    local myIsTier = isTierGear(myType)
    local enemyIsTier = isTierGear(enemyType)

    -- PVP vs PVE MATCHUP (Resilience matters!)
    if myIsPvP and enemyIsTier then
        -- We have PvP gear (resilience) vs their PvE tier gear
        gearAdj = gearAdj - 1.5
        PD.Debug(string.format("Gear matchup: %s (PvP) vs %s (Tier) = -1.5 threat", myType, enemyType))
    elseif myIsTier and enemyIsPvP then
        -- We have PvE tier gear vs their PvP gear (they have resilience)
        gearAdj = gearAdj + 1.5
        PD.Debug(string.format("Gear matchup: %s (Tier) vs %s (PvP) = +1.5 threat", myType, enemyType))
    elseif myType == "Mix" and (enemyIsPvP or enemyIsTier) then
        -- We have mixed gear vs their complete set
        gearAdj = gearAdj + 1.0
        PD.Debug(string.format("Gear matchup: Mix vs %s (complete set) = +1.0 threat", enemyType))
    elseif (myIsPvP or myIsTier) and enemyType == "Mix" then
        -- We have complete set vs their mixed gear
        gearAdj = gearAdj - 1.0
        PD.Debug(string.format("Gear matchup: %s (complete set) vs Mix = -1.0 threat", myType))
    end

    -- GEAR PROGRESSION COMPARISON (T6 > T5 > T4, S4 > S3 > S2 > S1 > Honor)
    local myProgression = getProgression(myType)
    local enemyProgression = getProgression(enemyType)

    if myProgression and enemyProgression then
        -- Both have tier/season gear - compare progression
        local progressionDiff = myProgression - enemyProgression

        if math.abs(progressionDiff) >= 1 then
            -- Each tier/season difference = 0.5 threat adjustment
            local progressionAdj = -(progressionDiff * 0.5)
            progressionAdj = math.max(-2.0, math.min(2.0, progressionAdj))
            gearAdj = gearAdj + progressionAdj
            PD.Debug(string.format("Progression: %s vs %s, diff=%d, adj=%.1f",
                myType, enemyType, progressionDiff, progressionAdj))
        end
    end

    -- ILVL-BASED ADJUSTMENT (already handled in GetThreatScore, but add small bonus for gear sets)
    local myIlvl = myGear.avgIlvl or 0
    local enemyIlvl = enemyGear.avgIlvl or 0
    local ilvlDiff = myIlvl - enemyIlvl

    -- Set bonus: Players with complete sets get a small advantage
    if (myIsPvP or myIsTier) and enemyType == "Mix" and ilvlDiff >= -10 then
        gearAdj = gearAdj - 0.5
        PD.Debug("Set bonus: Complete set with similar ilvl = -0.5 threat")
    elseif (enemyIsPvP or enemyIsTier) and myType == "Mix" and ilvlDiff <= 10 then
        gearAdj = gearAdj + 0.5
        PD.Debug("Set bonus (enemy): Their complete set with similar ilvl = +0.5 threat")
    end

    -- Cap adjustment to reasonable bounds
    gearAdj = math.max(-4, math.min(4, gearAdj))

    if gearAdj ~= 0 then
        PD.Debug(string.format("Total gear advantage adjustment: %.1f (negative = our advantage)", gearAdj))
    end

    return gearAdj
end


