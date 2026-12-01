----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Alerts.lua — OnTargetEnemy, OnNameplateAdded, friendly notifications.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local _, NS = ...

local time          = NS.time
local str_format    = NS.str_format
local tostring      = NS.tostring
local math_floor    = NS.math_floor
local wipe          = NS.wipe
local UnitExists    = NS.UnitExists
local UnitIsPlayer  = NS.UnitIsPlayer
local UnitName      = NS.UnitName
local UnitGUID      = NS.UnitGUID
local UnitLevel     = NS.UnitLevel
local UnitClass     = NS.UnitClass
local UnitRace      = NS.UnitRace
local GetZoneText   = NS.GetZoneText
local PlaySound     = NS.PlaySound

local function GetPvPRecordByGuidOrName(guid, name)
    if not NS.db or not NS.db.pvpRecord then return nil end

    local pvp = NS.db.pvpRecord

    local norm = nil
    if guid then
        norm = (NS.NormalizePlayerGUID and NS.NormalizePlayerGUID(guid)) or guid
    end

    local shortName = name and (string.match(name, "^[^-]+") or name) or nil
    local upperName = name and string.upper(name) or nil
    local upperShort = shortName and string.upper(shortName) or nil
    local lowerName = name and string.lower(name) or nil
    local lowerShort = shortName and string.lower(shortName) or nil

    if norm and pvp[norm] then
        return pvp[norm]
    end
    if guid and pvp[guid] then
        return pvp[guid]
    end
    if name and pvp[name] then
        return pvp[name]
    end
    if shortName and pvp[shortName] then
        return pvp[shortName]
    end
    if upperName and pvp[upperName] then
        return pvp[upperName]
    end
    if upperShort and pvp[upperShort] then
        return pvp[upperShort]
    end
    if lowerName and pvp[lowerName] then
        return pvp[lowerName]
    end
    if lowerShort and pvp[lowerShort] then
        return pvp[lowerShort]
    end

    return nil
end

----------------------------------------------------------------------
-- Get best available level: use current level, or fall back to cached from PvP record
----------------------------------------------------------------------
local function GetBestLevel(currentLevel, guid, name)
    -- If we have a current level that's not "??", use it
    if currentLevel and currentLevel ~= "??" then
        return currentLevel
    end
    
    -- Try to get cached level from playersByGUID
    if guid and NS.playersByGUID and NS.playersByGUID[guid] and NS.playersByGUID[guid].level then
        local cachedLevel = NS.playersByGUID[guid].level
        if cachedLevel and cachedLevel ~= "??" then
            return cachedLevel
        end
    end
    
    -- Try to get from name lookup in recentEnemies
    if name and NS.recentEnemies and NS.recentEnemies[name] and NS.recentEnemies[name].level then
        local cachedLevel = NS.recentEnemies[name].level
        if cachedLevel and cachedLevel ~= "??" then
            return cachedLevel
        end
    end
    
    -- Try to get from PvP record's recent encounter history
    local rec = GetPvPRecordByGuidOrName(guid, name)
    if rec and rec.reasons and #rec.reasons > 0 then
        for _, entry in ipairs(rec.reasons) do
            if entry.level and entry.level ~= "??" then
                return entry.level
            end
        end
    end
    
    -- Fall back to current level or "??"
    return currentLevel or "??"
end

----------------------------------------------------------------------
-- Friendly-player detection (throttled)
----------------------------------------------------------------------
local function FlushFriendlyQueue()
    NS.friendlyTimer = nil
    local n = #NS.friendlyQueue
    if n == 0 then return end
    if n <= 3 then
        NS.PrintMsg(NS.ColorText("Friendly player(s) nearby: ", 0.3, 1, 0.3)
            .. table.concat(NS.friendlyQueue, ", "))
    else
        local preview = NS.friendlyQueue[1] .. ", " .. NS.friendlyQueue[2] .. ", " .. NS.friendlyQueue[3]
        NS.PrintMsg(NS.ColorText("Friendly player(s) nearby: ", 0.3, 1, 0.3) .. preview
            .. str_format(" (+%d more)", n - 3))
local PD = _G.PlayerDetector
    end
end

local function NotifyFriendly(unit)
    local guid = UnitGUID(unit)
    if not guid or NS.friendlySeen[guid] then return end
    NS.friendlySeen[guid] = true

    local name = UnitName(unit) or "Unknown"
    local _, englishClass = UnitClass(unit)
    local cc = NS.ClassColor(englishClass or "UNKNOWN")
    NS.friendlyQueue[#NS.friendlyQueue + 1] = cc .. name .. "|r"

    if not NS.friendlyTimer then
        NS.friendlyTimer = C_Timer.After(NS.FRIENDLY_THROTTLE, FlushFriendlyQueue)
    end
end

----------------------------------------------------------------------
-- Show PvP stats when the player selects an enemy player
----------------------------------------------------------------------
function NS.OnTargetEnemy()
    if NS.scanPaused then return end
    if not UnitExists("target") then NS.lastTargetAlertGUID = nil return end
    if not UnitIsPlayer("target") then NS.lastTargetAlertGUID = nil return end
    if not NS.IsEnemyPlayer("target") then NS.lastTargetAlertGUID = nil return end

    local guid = UnitGUID("target")
    if guid == NS.lastTargetAlertGUID then return end
    NS.lastTargetAlertGUID = guid

    -- Per-GUID time throttle — suppress repeated alerts for the same enemy
    local now = time()
    local lastAlert = NS.targetAlertThrottle[guid]
    if lastAlert and (now - lastAlert) < NS.TARGET_ALERT_COOLDOWN then return end
    NS.targetAlertThrottle[guid] = now

    local name = UnitName("target")
    local _, englishClass = UnitClass("target")
    local level = PD.DisplayLevel("target")
    local _, race = UnitRace("target")
    local cc = NS.ClassColor(englishClass or "UNKNOWN")

    local zone = GetZoneText() or "Unknown"
    NS.RecordEnemy(name, level, englishClass, race, zone, guid, "target")

    -- In BGs, trigger idle callout instead
    if NS.inBattleground then
        NS.CalloutBGIdle(name, englishClass, level)
        return
    end

    local parts = {}

    local info = NS.recentEnemies[name]
    if info and info.hpMax and info.hpMax > 0 then
        local pct = math_floor(info.hp / info.hpMax * 100 + 0.5)
        parts[#parts + 1] = str_format("HP:%d/%d (%d%%)", info.hp, info.hpMax, pct)
    end

    if info and info.pwrMax and info.pwrMax > 0 then
        parts[#parts + 1] = str_format("%s:%d/%d", info.pwrName or "Power", info.pwr or 0, info.pwrMax)
    end

    if info and info.avgIlvl then
        local gearData = NS.GetGearData and NS.GetGearData(name, info.guid)
        if gearData and gearData.gearType then
            if gearData.gearBias and gearData.gearBias ~= "" then
                parts[#parts + 1] = str_format("iLvl:%d [%s | %s]", info.avgIlvl, gearData.gearType, gearData.gearBias)
            else
                parts[#parts + 1] = str_format("iLvl:%d [%s]", info.avgIlvl, gearData.gearType)
            end
        else
            parts[#parts + 1] = str_format("iLvl:%d", info.avgIlvl)
        end
    end


    local rec = GetPvPRecordByGuidOrName(guid, name)
    if rec and (rec.weKilled > 0 or rec.killedUs > 0) then
        parts[#parts + 1] = str_format("PvP: %dk/%dd", rec.weKilled, rec.killedUs)
        if rec.killedUs > rec.weKilled then
            parts[#parts + 1] = NS.ColorText("(losing)", 1, 0.3, 0.3)
        elseif rec.weKilled > rec.killedUs then
            parts[#parts + 1] = NS.ColorText("(winning)", 0.3, 1, 0.3)
        else
            parts[#parts + 1] = NS.ColorText("(even)", 1, 1, 0.3)
        end
    else
        parts[#parts + 1] = "PvP: no encounters"
    end

    if rec and rec.killedUs >= 2 then
        parts[#parts + 1] = NS.ColorText("DANGER!", 1, 0.2, 0.2)
    end

    local attacking, idle = NS.CountFriendlySupport()
    if attacking > 0 or idle > 0 then
        local total = attacking + idle
        local supportStr = str_format("%d friendly nearby", total)
        if attacking > 0 then
            supportStr = supportStr .. str_format(" (%s attacking",
                NS.ColorText(tostring(attacking), 0.3, 1, 0.3))
        else
            supportStr = supportStr .. " (" .. NS.ColorText("0 attacking", 1, 0.5, 0.3)
        end
        if idle > 0 then
            supportStr = supportStr .. str_format(", %s idle)",
                NS.ColorText(tostring(idle), 1, 1, 0.3))
        else
            supportStr = supportStr .. ")"
        end
        parts[#parts + 1] = supportStr
    end

    local statsLine = #parts > 0 and ("  " .. table.concat(parts, "  ")) or ""
    local specStr = ""
    if info and info.spec then specStr = info.spec .. " " end

    -- Threat score
    local threatStr = ""
    if NS.GetThreatScore and info and info.class then
        local tScore, tLabel = NS.GetThreatScore(info.class, info.spec)
        threatStr = "  Threat: " .. NS.ColorThreat(tScore, tLabel)
        if NS.DebugMsg then
            NS.DebugMsg("THREAT (target): " .. name .. " class=" .. (info.class or "?") .. " spec=" .. (info.spec or "?")
                .. " myClass=" .. tostring(NS.playerClass) .. " mySpec=" .. tostring(NS.playerSpec)
                .. " => score=" .. tScore .. " (" .. tLabel .. ")")
        end
    end

    -- Use best available level from PvP record if current is ??
    level = GetBestLevel(level, guid, name)

    NS.PrintMsg(str_format("Target: %s%s|r (lvl %s %s %s%s)%s%s",
        cc, name, tostring(level), race or "", specStr, englishClass or "", statsLine, threatStr))
end

----------------------------------------------------------------------
-- Nameplate added
----------------------------------------------------------------------
function NS.OnNameplateAdded(unit)
    if not UnitIsPlayer(unit) then return end
    local isEnemy = NS.IsEnemyPlayer(unit)

    if isEnemy and NS.debugMode and NS.DebugMsg then
        local uName = UnitName(unit) or "?"
    end

    -- ALWAYS draw highlight boxes regardless of scan-pause or BG state
    if isEnemy then
        NS.ShowHighlight(unit)
    else
        local fname = UnitName(unit)
        if fname and NS.db and NS.db.toxicPlayers and NS.db.toxicPlayers[fname] then
            NS.ShowHighlight(unit)
        end
    end

    -- Alerts / detection logic is gated by scanPaused
    if NS.scanPaused then return end

    if not isEnemy then
        if not NS.inBattleground then
            NotifyFriendly(unit)
            NS.CheckToxicNearby(unit)
            NS.QueueFriendlyInspect(unit)
            -- Show spec icon on friendly nameplate if known
            local fName = UnitName(unit)
            if fName then
                local fSpec = NS.GetFriendlySpec(fName)
                if fSpec then
                    local _, fClass = UnitClass(unit)
                    NS.ShowSpecIcon(unit, fClass, fSpec, false)
                end
            end
        end
        return
    end

    local name = UnitName(unit)
    local guid = UnitGUID(unit)
    local _, englishClass = UnitClass(unit)
    local level = PD.DisplayLevel(unit)

    local zone = GetZoneText() or "Unknown"
    local _, race = UnitRace(unit)
    NS.RecordEnemy(name, level, englishClass, race, zone, guid, unit)

    if NS.inBattleground then
        NS.CalloutBGIdle(name, englishClass, level)
        return
    end

    NS.CheckEnemyTargetingMe(unit, name, englishClass, level)

    -- Per-GUID time throttle for spotted alerts
    local now = time()
    local lastSpotted = guid and NS.spottedAlertThrottle[guid]
    if guid and (not lastSpotted or (now - lastSpotted) >= NS.SPOTTED_ALERT_COOLDOWN) then
        NS.spottedAlertThrottle[guid] = now
        NS.alerted[guid] = true
        local cc = NS.ClassColor(englishClass or "UNKNOWN")

        local extras = ""
        local rec = GetPvPRecordByGuidOrName(guid, name)
        if rec and (rec.killedUs > 0 or rec.weKilled > 0) then
            extras = extras .. str_format("  PvP: %dk/%dd", rec.weKilled, rec.killedUs)
        end
        local info = NS.recentEnemies[name]
        if info and info.hpMax and info.hpMax > 0 then
            local pct = math_floor(info.hp / info.hpMax * 100 + 0.5)
            extras = extras .. str_format("  HP:%d/%d (%d%%)", info.hp, info.hpMax, pct)
        end
        if info and info.avgIlvl then
            local gearData = NS.GetGearData and NS.GetGearData(name, info.guid)
            if gearData and gearData.gearType then
                if gearData.gearBias and gearData.gearBias ~= "" then
                    extras = extras .. str_format("  iLvl:%d [%s | %s]", info.avgIlvl, gearData.gearType, gearData.gearBias)
                else
                    extras = extras .. str_format("  iLvl:%d [%s]", info.avgIlvl, gearData.gearType)
                end
            else
                extras = extras .. str_format("  iLvl:%d", info.avgIlvl)
            end
        end
        if rec and rec.killedUs > 0 then
            extras = extras .. "  " .. NS.ColorText("DANGER: has killed you " .. rec.killedUs .. "x!", 1, 0.2, 0.2)
        end

        local specStr = ""
        local spInfo = NS.recentEnemies[name]
        if spInfo and spInfo.spec then specStr = spInfo.spec .. " " end

        -- Threat score for spotted alert
        local threatStr = ""
        if NS.GetThreatScore then
            local tScore, tLabel = NS.GetThreatScore(englishClass, spInfo and spInfo.spec)
            threatStr = "  Threat: " .. NS.ColorThreat(tScore, tLabel)
            if NS.DebugMsg then
                NS.DebugMsg("THREAT (spotted): " .. name .. " class=" .. (englishClass or "?") .. " spec=" .. (spInfo and spInfo.spec or "?")
                    .. " => score=" .. tScore .. " (" .. tLabel .. ")")
            end
        end

        -- Use best available level from PvP record if current is ??
        level = GetBestLevel(level, guid, name)

        NS.PrintMsg(str_format("Enemy spotted: %s%s|r (lvl %s %s%s)%s%s", cc, name, tostring(level), specStr, englishClass or "", extras, threatStr))
        PlaySound(SOUNDKIT.RAID_WARNING or 8959)
    end
end

local PD = _G.PlayerDetector

