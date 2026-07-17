----------------------------------------------------------------------
-- PlayerDetector  v3.0
-- Encounters.lua — Persistent encounter log that survives across
--                  sessions.  Every significant event (spotted, killed,
--                  killed-by, targeted-by, toxic) is appended here.
----------------------------------------------------------------------

local _, NS = ...

local time          = NS.time
local date          = NS.date
local str_format    = NS.str_format
local str_lower     = NS.str_lower
local str_find      = NS.str_find
local math_min      = NS.math_min
local math_floor    = NS.math_floor
local tinsert       = NS.tinsert
local tremove       = NS.tremove
local pairs         = NS.pairs
local ipairs        = NS.ipairs
local tsort         = NS.tsort

----------------------------------------------------------------------
-- Event types that represent kills or attacks (kept indefinitely)
----------------------------------------------------------------------
local KEEP_EVENTS = {
    killed      = true,
    killed_by   = true,
    ganked      = true,
    attacked    = true,
    atk_friendly = true,
}

local ONE_MONTH = 30 * 24 * 3600  -- 30 days in seconds

----------------------------------------------------------------------
-- Prune old encounter entries that are not kills/attacks (> 30 days)
----------------------------------------------------------------------
function NS.PruneEncounterLog()
    local db = NS.db
    if not db or not db.encounterLog then return end

    local cutoff = time() - ONE_MONTH
    local kept = {}
    local removed = 0
    for i = 1, #db.encounterLog do
        local entry = db.encounterLog[i]
        if KEEP_EVENTS[entry.event] or entry.time >= cutoff then
            kept[#kept + 1] = entry
        else
            removed = removed + 1
        end
    end

    if removed > 0 then
        db.encounterLog = kept
    end
end

----------------------------------------------------------------------
-- Append an encounter entry to the persistent log
----------------------------------------------------------------------
function NS.LogEncounter(name, eventType, extra)
    local db = NS.db
    if not db then return end
    if not db.encounterLog then db.encounterLog = {} end

    local entry = {
        name      = name,
        event     = eventType,
        time      = time(),
        zone      = NS.GetZoneText() or "Unknown",
    }
    -- Merge any extra fields (class, level, race, notes, etc.)
    if extra then
        for k, v in pairs(extra) do
            entry[k] = v
        end
    end

    tinsert(db.encounterLog, entry)

    -- Prune oldest if over cap
    while #db.encounterLog > db.maxEncounters do
        tremove(db.encounterLog, 1)
    end
end

----------------------------------------------------------------------
-- Pretty-print a single log entry
----------------------------------------------------------------------
local EVENT_LABELS = {
    spotted      = { text = "Spotted",      r = 1,   g = 0.8, b = 0.2 },
    killed       = { text = "Killed",       r = 0.2, g = 1,   b = 0.2 },
    killed_by    = { text = "Killed by",    r = 1,   g = 0.2, b = 0.2 },
    targeted_by  = { text = "Targeted by",  r = 1,   g = 0.5, b = 0.0 },
    toxic        = { text = "Toxic player", r = 1,   g = 0.5, b = 0.0 },
}

local function FormatEntry(entry, index)
    local lbl = EVENT_LABELS[entry.event] or { text = entry.event, r = 0.7, g = 0.7, b = 0.7 }
    local cc = ""
    if entry.class then
        cc = NS.ClassColor(entry.class)
    end
    local dateStr = date("%m/%d %H:%M", entry.time)
    local lvlStr = entry.level and (" lvl " .. entry.level) or ""
    local noteStr = entry.notes and ("  " .. entry.notes) or ""
    return str_format("  %s  %s  %s%s|r%s  %s%s",
        dateStr,
        NS.ColorText(lbl.text, lbl.r, lbl.g, lbl.b),
        cc, entry.name, lvlStr, entry.zone or "", noteStr)
end

----------------------------------------------------------------------
-- /pd encounters [filter]  — show persistent encounter log
----------------------------------------------------------------------
function NS.ShowEncounters(filter)
    local db = NS.db
    if not db or not db.encounterLog then
        NS.PrintMsg("No encounter log data.")
        return
    end

    local filterLower = filter and str_lower(filter) or nil
    local results = {}
    for i, entry in ipairs(db.encounterLog) do
        if not filterLower
           or str_find(str_lower(entry.name), filterLower, 1, true)
           or str_find(str_lower(entry.zone or ""), filterLower, 1, true)
           or str_find(str_lower(entry.event or ""), filterLower, 1, true)
           or (entry.class and str_find(str_lower(entry.class), filterLower, 1, true)) then
            results[#results + 1] = entry
        end
    end

    if #results == 0 then
        NS.PrintMsg("No encounters" .. (filter and (" matching '" .. filter .. "'") or "") .. ".")
        return
    end

    NS.PrintMsg("--- Encounter Log" .. (filter and (" [" .. filter .. "]") or "") .. " ---")
    -- Show newest first, cap at 30
    local start = math.max(1, #results - 29)
    for i = #results, start, -1 do
        NS.PrintMsg(FormatEntry(results[i], i))
    end
    if #results > 30 then
        NS.PrintMsg(str_format("  ... %d older entries. Use /pd encounters <filter> to narrow.", #results - 30))
    end
    NS.PrintMsg(str_format("  Total: %d encounter(s) logged.", #results))
end

----------------------------------------------------------------------
-- /pd history <name>  — show all encounters with a specific player
----------------------------------------------------------------------
function NS.ShowPlayerHistory(playerName)
    local db = NS.db
    if not db or not db.encounterLog or not playerName then
        NS.PrintMsg("Usage: /pd history <PlayerName>")
        return
    end

    local nameLower = str_lower(playerName)
    local results = {}
    for i, entry in ipairs(db.encounterLog) do
        if str_lower(entry.name) == nameLower then
            results[#results + 1] = entry
        end
    end

    if #results == 0 then
        NS.PrintMsg("No encounter history for '" .. playerName .. "'.")
        return
    end

    -- Also pull current data from recentEnemies
    local guid = NS.NormalizePlayerGUID and NS.NormalizePlayerGUID(playerName)
    local info = guid and NS.recentEnemies and NS.recentEnemies[guid]
    local rec  = NS.GetPvPRecordByGuidOrName and NS.GetPvPRecordByGuidOrName(guid, playerName)
    local toxic = guid and db.toxicPlayers and db.toxicPlayers[guid]

    NS.PrintMsg("--- History: " .. playerName .. " ---")
    if info then
        local cc = NS.ClassColor(info.class or "UNKNOWN")
        NS.PrintMsg(str_format("  %s%s|r  %s %s  lvl %s  zone: %s",
            cc, playerName, info.race or "", info.class or "", NS.tostring(info.level), info.zone or "?"))
    end
    if rec then
        NS.PrintMsg(str_format("  PvP: %d kills / %d deaths", rec.weKilled, rec.killedUs))
    end
    if toxic then
        NS.PrintMsg(str_format("  " .. NS.ColorText("TOXIC", 1, 0.5, 0) .. ": %d incident(s)", toxic.incidents or 0))
    end

    NS.PrintMsg("  Encounters (" .. #results .. "):")
    local start = math.max(1, #results - 39)
    for i = #results, start, -1 do
        NS.PrintMsg(FormatEntry(results[i], i))
    end
    if #results > 40 then
        NS.PrintMsg(str_format("  ... and %d older.", #results - 40))
    end
end
