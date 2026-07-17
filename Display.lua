----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Display.lua — ReportNearby, ShowRecentEnemies, PurgeOld.
----------------------------------------------------------------------


local PD = _G.PlayerDetector
local _, NS = ...

local str_format    = NS.str_format
local str_lower     = NS.str_lower
local str_find      = NS.str_find
local tostring      = NS.tostring
local math_floor    = NS.math_floor
local math_min      = NS.math_min
local tsort         = NS.tsort
local time          = NS.time
local pairs         = NS.pairs
local ipairs        = NS.ipairs
local UnitExists    = NS.UnitExists
local UnitIsPlayer  = NS.UnitIsPlayer
local UnitName      = NS.UnitName
local UnitLevel     = NS.UnitLevel
local UnitClass     = NS.UnitClass

----------------------------------------------------------------------
-- Nearby report (prints current scan to chat)
----------------------------------------------------------------------
function NS.ReportNearby()
    local friendlyPlayers, enemyPlayers, friendlyNPCs, enemyNPCs = {}, {}, {}, {}

    for i = 1, 40 do
        local unit = NS.NAMEPLATE_UNITS[i]
        if UnitExists(unit) then
            local name     = UnitName(unit)
            local isPlayer = UnitIsPlayer(unit)
            local level    = PD.DisplayLevel(unit)
            local reaction = NS.GetReaction(unit)

            local entry = str_format("%s (lvl %s)", name or "Unknown", tostring(level))

            if isPlayer then
                local _, englishClass = UnitClass(unit)
                local cc = NS.ClassColor(englishClass or "UNKNOWN")
                entry = cc .. entry .. "|r"
                if reaction == "hostile" then
                    enemyPlayers[#enemyPlayers + 1] = entry
                else
                    friendlyPlayers[#friendlyPlayers + 1] = entry
                end
            else
                if reaction == "hostile" then
                    enemyNPCs[#enemyNPCs + 1] = entry
                else
                    friendlyNPCs[#friendlyNPCs + 1] = entry
                end
            end
        end
    end

    NS.PrintMsg("--- Nearby Scan ---")

    if #enemyPlayers > 0 then
        NS.PrintMsg(NS.ColorText("Enemy Players (" .. #enemyPlayers .. "):", 1, 0.3, 0.3))
        for _, e in ipairs(enemyPlayers) do NS.PrintMsg("  " .. e) end
    else
        NS.PrintMsg(NS.ColorText("No enemy players nearby.", 0.6, 0.6, 0.6))
    end

    if #friendlyPlayers > 0 then
        NS.PrintMsg(NS.ColorText("Friendly Players (" .. #friendlyPlayers .. "):", 0.3, 1, 0.3))
        for _, e in ipairs(friendlyPlayers) do NS.PrintMsg("  " .. e) end
    end

    if #enemyNPCs > 0 then
        NS.PrintMsg(NS.ColorText("Hostile NPCs (" .. #enemyNPCs .. "):", 1, 0.6, 0.2))
        for _, e in ipairs(enemyNPCs) do NS.PrintMsg("  " .. e) end
    end

    if #friendlyNPCs > 0 then
        NS.PrintMsg(NS.ColorText("Friendly NPCs (" .. #friendlyNPCs .. "):", 0.5, 1, 0.5))
        for _, e in ipairs(friendlyNPCs) do NS.PrintMsg("  " .. e) end
    end
end

----------------------------------------------------------------------
-- Recently-seen enemy list
----------------------------------------------------------------------
function NS.ShowRecentEnemies(filter)
    local db = NS.db
    if not db then return end

    local filterLower = filter and str_lower(filter) or nil
    local sorted = {}
    local n = 0
    for name, info in pairs(NS.recentEnemies) do
        if not filterLower
           or str_find(str_lower(name), filterLower, 1, true)
           or (info.zone and str_find(str_lower(info.zone), filterLower, 1, true))
           or (info.class and str_find(str_lower(info.class), filterLower, 1, true)) then
            n = n + 1
            sorted[n] = name
            sorted[name] = info.lastSeen
        end
    end

    tsort(sorted, function(a, b) return sorted[a] > sorted[b] end)

    if n == 0 then
        NS.PrintMsg("No recently seen enemies" .. (filter and (" matching '" .. filter .. "'") or "") .. ".")
        return
    end

    NS.PrintMsg("--- Recently Seen Enemies" .. (filter and (" [" .. filter .. "]") or "") .. " ---")
    local shown = math_min(n, 20)
    for i = 1, shown do
        local eName = sorted[i]
        local info  = NS.recentEnemies[eName]
        local cc    = NS.ClassColor(info.class)

        local hpStr = ""
        if info.hpMax and info.hpMax > 0 then
            local pct = math_floor(info.hp / info.hpMax * 100 + 0.5)
            hpStr = str_format("  HP: %d/%d (%d%%)", info.hp, info.hpMax, pct)
        end
        local pwrStr = ""
        if info.pwrMax and info.pwrMax > 0 then
            pwrStr = str_format("  %s: %d/%d", info.pwrName or "Power", info.pwr or 0, info.pwrMax)
        end

        local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(info.guid, eName)
        local pvpStr = ""
        if rec then
            pvpStr = str_format("  PvP: %dk/%dd", rec.weKilled, rec.killedUs)
        end

        local gearStr = ""
        if info.avgIlvl then
            local gearData = PD.GetGearData and PD.GetGearData(eName, info.guid)
            local gearType = gearData and gearData.gearType or "?"
            local gearBias = gearData and gearData.gearBias
            if gearBias and gearBias ~= "" then
                gearStr = str_format("  iLvl:%d [%s | %s]", info.avgIlvl, gearType, gearBias)
            else
                gearStr = str_format("  iLvl:%d [%s]", info.avgIlvl, gearType)
            end
        end

        local specStr = info.spec and (info.spec .. " ") or ""

        local threatStr = ""
        if NS.GetThreatScore and info.class then
            local tScore, tLabel = NS.GetThreatScore(info.class, info.spec)
            threatStr = "  Threat: " .. NS.ColorThreat(tScore, tLabel)
        end

        local priorityStr = ""
        if NS.GetTargetPriority and info.class then
            local pScore, pLabel = NS.GetTargetPriority(info.class, info.spec)
            priorityStr = "  Priority: " .. NS.ColorPriority(pScore, pLabel)
        end

        NS.PrintMsg(str_format(
            "  %s%s|r  %s %s%s  lvl %s  %s  (%s)%s%s%s",
            cc, eName, info.race or "", specStr, info.class or "", tostring(info.level),
            info.zone or "", NS.ShortTime(info.lastSeen), pvpStr, threatStr, priorityStr
        ))
        if hpStr ~= "" or pwrStr ~= "" or gearStr ~= "" then
            NS.PrintMsg("    " .. hpStr .. pwrStr .. gearStr)
        end
    end
    if n > shown then
        NS.PrintMsg(str_format("  ... and %d more. Use /pd recent <filter> to narrow.", n - shown))
    end
end

----------------------------------------------------------------------
-- Purge old entries
----------------------------------------------------------------------
function NS.PurgeOld()
    local removed = NS.enemyCount
    wipe(NS.recentEnemies)
    NS.enemyCount = 0
    NS.PrintMsg("Purged " .. removed .. " session entries.")
end
