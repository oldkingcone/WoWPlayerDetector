----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- SlashCommands.lua — /pd and /playerdetector slash command handling.
----------------------------------------------------------------------

local _, NS = ...

local str_lower     = NS.str_lower
local str_match     = NS.str_match
local str_gmatch    = NS.str_gmatch
local str_format    = NS.str_format
local math_floor    = NS.math_floor
local math_min      = NS.math_min
local tostring      = NS.tostring
local tonumber      = NS.tonumber
local wipe          = NS.wipe
local pairs         = NS.pairs
local tsort         = NS.tsort
local time          = NS.time
local UnitExists    = NS.UnitExists
local UnitIsPlayer  = NS.UnitIsPlayer
local UnitName      = NS.UnitName
local GetZoneText   = NS.GetZoneText

----------------------------------------------------------------------
local function HandleSlash(msg)
    local args = {}
    for word in str_gmatch(msg, "%S+") do args[#args + 1] = str_lower(word) end
    local cmd = args[1] or "help"
    local db  = NS.db

    if cmd == "scan" or cmd == "s" then
        NS.ReportNearby()

    elseif cmd == "recent" or cmd == "r" then
        local filter = str_match(msg, "^%S+%s+(.+)$")
        NS.ShowRecentEnemies(filter)

    elseif cmd == "count" or cmd == "c" then
        NS.PrintMsg("Tracked enemies this session: " .. (NS.enemyCount or 0))

    elseif cmd == "clear" then
        NS.PurgeOld()

    elseif cmd == "purge" then
        local secs = tonumber(args[2])
        if secs then
            NS.PurgeByTime(secs)
        else
            NS.PrintMsg("Usage: /pd purge <seconds>")
        end

    elseif cmd == "info" or cmd == "i" then
        local target = str_match(msg, "^%S+%s+(.+)$")
        if not target then
            if UnitExists("target") then target = UnitName("target") end
        end
        NS.ShowPlayerInfo(target)

    elseif cmd == "score" then
        NS.ShowScoreboard()

    elseif cmd == "deaths" then
        local n = tonumber(args[2]) or 10
        NS.ShowDeaths(n)

    elseif cmd == "cleardeaths" then
        NS.ClearDeaths()

    elseif cmd == "zones" then
        NS.ListExcludedZones()

    elseif cmd == "addzone" then
        local zone = str_match(msg, "^%S+%s+(.+)$")
        if not zone then zone = GetZoneText() end
        NS.AddExcludedZone(zone)

    elseif cmd == "removezone" then
        local zone = str_match(msg, "^%S+%s+(.+)$")
        NS.RemoveExcludedZone(zone)

    elseif cmd == "gankreport" then
        db.gankReportEnabled = not db.gankReportEnabled
        NS.PrintMsg("Gank auto-report: " .. (db.gankReportEnabled and "|cff00ff00ENABLED|r" or "|cffff0000DISABLED|r"))

    elseif cmd == "fights" then
        local n = tonumber(args[2]) or 10
        NS.ShowFights(n)

    elseif cmd == "who" then
        local zone = GetZoneText()
        if zone and zone ~= "" then
            NS.whoQueryPending = true
            if C_FriendList and C_FriendList.SendWho then
                C_FriendList.SendWho('z-"' .. zone .. '"')
            elseif NS.SendWho then
                NS.SendWho('z-"' .. zone .. '"')
            end
            NS.PrintMsg("Scanning for friendly players in " .. zone .. "...")
        else
            NS.PrintMsg("Could not determine current zone.")
        end

    ----------------------------------------------------------------
    -- Encounter log commands
    ----------------------------------------------------------------
    elseif cmd == "encounters" or cmd == "enc" then
        local filter = str_match(msg, "^%S+%s+(.+)$")
        NS.ShowEncounters(filter)

    elseif cmd == "history" or cmd == "h" then
        local target = str_match(msg, "^%S+%s+(.+)$")
        if not target then
            if UnitExists("target") then target = UnitName("target") end
        end
        NS.ShowPlayerHistory(target)

    ----------------------------------------------------------------
    -- Toxic player commands
    ----------------------------------------------------------------
    elseif cmd == "toxic" then
        local sub = args[2]
        if sub == "add" then
            -- Everything after "toxic add " is the name + optional reason
            local rest = str_match(msg, "^%S+%s+%S+%s+(.+)$")
            if rest then
                -- First word is the name, rest is reason
                local tName = str_match(rest, "^(%S+)")
                local reason = str_match(rest, "^%S+%s+(.+)$")
                NS.AddToxicPlayer(tName, reason)
            else
                NS.PrintMsg("Usage: /pd toxic add <PlayerName> [reason]")
            end
        elseif sub == "remove" or sub == "rm" then
            local tName = args[3]
            NS.RemoveToxicPlayer(tName)
        elseif sub == "clear" then
            NS.ClearToxicPlayers()
        else
            local filter = str_match(msg, "^%S+%s+(.+)$")
            NS.ShowToxicPlayers(filter)
        end

    ----------------------------------------------------------------
    -- Highlight commands
    ----------------------------------------------------------------
    elseif cmd == "highlight" or cmd == "hl" then
        local sub = args[2]
        if sub == "on" or sub == "off" then
                NS.PrintMsg("Enemy highlighting is " .. NS.ColorText("ALWAYS ENABLED", 0.3, 1, 0.3) .. " and cannot be toggled.")
                NS.RefreshAllHighlights()
        elseif sub == "color" then
            local r = tonumber(args[3])
            local g = tonumber(args[4])
            local b = tonumber(args[5])
            if r and g and b then
                -- Accept 0-255 or 0-1 ranges
                if r > 1 then r = r / 255 end
                if g > 1 then g = g / 255 end
                if b > 1 then b = b / 255 end
                db.highlightColorR = r
                db.highlightColorG = g
                db.highlightColorB = b
                NS.PrintMsg("Highlight color set to " .. NS.ColorText("this color", r, g, b) .. ".")
                NS.RefreshAllHighlights()
            else
                NS.PrintMsg(str_format("Current color: R=%.2f G=%.2f B=%.2f  Usage: /pd highlight color <r> <g> <b>",
                    db.highlightColorR, db.highlightColorG, db.highlightColorB))
            end
        elseif sub == "alpha" then
            local a = tonumber(args[3])
            if a and a >= 0 and a <= 1 then
                db.highlightAlpha = a
                NS.PrintMsg(str_format("Highlight alpha set to %.2f.", a))
                NS.RefreshAllHighlights()
            else
                NS.PrintMsg("Current alpha: " .. db.highlightAlpha .. ".  Usage: /pd highlight alpha <0-1>")
            end
        elseif sub == "size" then
            local s = tonumber(args[3])
            if s and s >= 1 and s <= 20 then
                db.highlightSize = s
                NS.PrintMsg("Highlight border size set to " .. s .. "px.")
                NS.RefreshAllHighlights()
            else
                NS.PrintMsg("Current size: " .. db.highlightSize .. "px.  Usage: /pd highlight size <1-20>")
            end
        elseif sub == "flash" then
            local sub2 = args[3]
            if sub2 == "on" then
                db.dangerFlashEnabled = true
                NS.PrintMsg("Danger flash " .. NS.ColorText("enabled", 0.3, 1, 0.3) .. ".")
                NS.RefreshAllHighlights()
            elseif sub2 == "off" then
                db.dangerFlashEnabled = false
                NS.PrintMsg("Danger flash " .. NS.ColorText("disabled", 1, 0.3, 0.3) .. ".")
                NS.RefreshAllHighlights()
            elseif sub2 == "color" then
                local r = tonumber(args[4])
                local g = tonumber(args[5])
                local b = tonumber(args[6])
                if r and g and b then
                    if r > 1 then r = r / 255 end
                    if g > 1 then g = g / 255 end
                    if b > 1 then b = b / 255 end
                    db.dangerFlashColorR = r
                    db.dangerFlashColorG = g
                    db.dangerFlashColorB = b
                    NS.PrintMsg("Flash color set to " .. NS.ColorText("this color", r, g, b) .. ".")
                    NS.RefreshAllHighlights()
                else
                    NS.PrintMsg(str_format("Flash color: R=%.2f G=%.2f B=%.2f  Usage: /pd hl flash color <r> <g> <b>",
                        db.dangerFlashColorR, db.dangerFlashColorG, db.dangerFlashColorB))
                end
            elseif sub2 == "speed" then
                local v = tonumber(args[4])
                if v and v >= 0.05 and v <= 2.0 then
                    db.dangerFlashSpeed = v
                    NS.PrintMsg(str_format("Flash speed set to %.2fs per cycle.", v))
                    NS.RefreshAllHighlights()
                else
                    NS.PrintMsg(str_format("Flash speed: %.2fs.  Usage: /pd hl flash speed <0.05-2.0>", db.dangerFlashSpeed))
                end
            else
                NS.PrintMsg("Danger Flash: " .. (db.dangerFlashEnabled and NS.ColorText("ON", 0.3, 1, 0.3) or NS.ColorText("OFF", 1, 0.3, 0.3)))
                NS.PrintMsg(str_format("  Flash color: R=%.2f G=%.2f B=%.2f  Speed=%.2fs",
                    db.dangerFlashColorR, db.dangerFlashColorG, db.dangerFlashColorB, db.dangerFlashSpeed))
                NS.PrintMsg("  Alternates between base highlight color and flash color.")
                NS.PrintMsg("  Activates on enemies who have killed you. More kills = faster flash.")
            end
        else
            NS.PrintMsg("Highlight: " .. NS.ColorText("ALWAYS ON", 0.3, 1, 0.3))
            NS.PrintMsg(str_format("  Color: R=%.2f G=%.2f B=%.2f  Alpha=%.2f  Size=%dpx",
                db.highlightColorR, db.highlightColorG, db.highlightColorB,
                db.highlightAlpha, db.highlightSize))
            NS.PrintMsg("  Danger Flash: " .. (db.dangerFlashEnabled and NS.ColorText("ON", 0.3, 1, 0.3) or NS.ColorText("OFF", 1, 0.3, 0.3))
                .. str_format("  Color: R=%.2f G=%.2f B=%.2f  Speed=%.2fs",
                    db.dangerFlashColorR, db.dangerFlashColorG, db.dangerFlashColorB, db.dangerFlashSpeed))
            NS.PrintMsg("  /pd hl on|off|color|alpha|size|flash")
        end

    ----------------------------------------------------------------
    -- Debug / diagnostic command
    ----------------------------------------------------------------
    elseif cmd == "debug" then
        local sub = args[2]
        if sub == "on" then
            NS.debugMode = true
            NS.PrintMsg("Debug mode " .. NS.ColorText("ENABLED", 0.3, 1, 0.3) .. ". Verbose logging active.")
        elseif sub == "off" then
            NS.debugMode = false
            NS.PrintMsg("Debug mode " .. NS.ColorText("DISABLED", 1, 0.3, 0.3) .. ".")
        else
            -- Show diagnostic info
            NS.PrintMsg(NS.ColorText("--- Highlight Diagnostic ---", 1, 0.8, 0.2))
            NS.PrintMsg("  debugMode: " .. tostring(NS.debugMode))
            NS.PrintMsg("  highlighting: ALWAYS ENABLED")
            NS.PrintMsg("  C_NamePlate (global): " .. tostring(C_NamePlate ~= nil))
            NS.PrintMsg("  GetNamePlateForUnit: " .. tostring(C_NamePlate and C_NamePlate.GetNamePlateForUnit ~= nil))
            NS.PrintMsg("  scanPaused: " .. tostring(NS.scanPaused))
            NS.PrintMsg("  playerClass: " .. tostring(NS.playerClass) .. "  playerSpec: " .. tostring(NS.playerSpec))
            NS.PrintMsg("  recentEnemies count: " .. tostring(NS.enemyCount or 0))
            -- Count known friendly specs
            local fSpecCount = 0
            if NS.knownFriendlySpecs then
                for _ in pairs(NS.knownFriendlySpecs) do fSpecCount = fSpecCount + 1 end
            end
            NS.PrintMsg("  knownFriendlySpecs: " .. fSpecCount .. " players")
            -- Inspect API availability (Classic Anniversary 1.15.x)
            NS.PrintMsg(NS.ColorText("--- Inspect API ---", 1, 0.8, 0.2))
            NS.PrintMsg("  GetTalentTabInfo: " .. tostring(NS.GetTalentTabInfo ~= nil))
            NS.PrintMsg("  GetNumTalentTabs: " .. tostring(NS.GetNumTalentTabs ~= nil))
            NS.PrintMsg("  NotifyInspect: " .. tostring(NotifyInspect ~= nil))
            NS.PrintMsg("  ClearInspectPlayer: " .. tostring(ClearInspectPlayer ~= nil))
            NS.PrintMsg("  CanInspect: " .. tostring(CanInspect ~= nil))
            NS.PrintMsg("  CheckInteractDistance: " .. tostring(CheckInteractDistance ~= nil))
            if NS.GetNumTalentTabs then
                local ok, numTabs = pcall(NS.GetNumTalentTabs)
                NS.PrintMsg("  GetNumTalentTabs() = " .. (ok and tostring(numTabs) or "ERROR"))
            end
            if NS.GetTalentTabInfo then
                for t = 1, 3 do
                    local ok, name, _, pts = pcall(NS.GetTalentTabInfo, t, false, false)
                    NS.PrintMsg("  Own tab " .. t .. ": " .. (ok and (tostring(name) .. "(" .. tostring(pts) .. ")") or "ERROR"))
                end
            end
            NS.PrintMsg("  friendlyInspectBusy: " .. tostring(NS.friendlyInspectBusy))
            NS.PrintMsg("  pendingInspect: " .. tostring(NS.pendingInspect))
            NS.PrintMsg("  friendlyInspectQueue: " .. #NS.friendlyInspectQueue .. " entries")
            -- Count visible nameplates and enemy players
            local totalPlates, enemyPlates, highlightShown = 0, 0, 0
            for i = 1, 40 do
                local unit = "nameplate" .. i
                if UnitExists(unit) then
                    totalPlates = totalPlates + 1
                    if UnitIsPlayer(unit) and NS.IsEnemyPlayer(unit) then
                        enemyPlates = enemyPlates + 1
                        local api = C_NamePlate
                        local np = api and api.GetNamePlateForUnit and api.GetNamePlateForUnit(unit)
                        if np then
                            local f = NS.highlightFrames[np]
                            if f and f:IsShown() then highlightShown = highlightShown + 1 end
                        end
                    end
                end
            end
            NS.PrintMsg(str_format("  Nameplates visible: %d  Enemy players: %d  Highlights shown: %d",
                totalPlates, enemyPlates, highlightShown))
            local frameCount = 0
            for _ in pairs(NS.highlightFrames) do frameCount = frameCount + 1 end
            NS.PrintMsg("  Cached highlight frames: " .. frameCount)
            NS.PrintMsg("  Forcing RefreshAllHighlights...")
            NS.RefreshAllHighlights()
            NS.PrintMsg("  Use " .. NS.ColorText("/pd debug on", 1, 1, 0.3) .. " to enable live debug logging.")
        end

    else
        NS.PrintMsg("Commands:")
        NS.PrintMsg("  /pd scan              \226\128\147 Scan nearby & print report")
        NS.PrintMsg("  /pd recent [filter]   \226\128\147 Show recently seen enemies")
        NS.PrintMsg("  /pd count             \226\128\147 Count tracked enemies")
        NS.PrintMsg("  /pd clear             \226\128\147 Wipe enemy history")
        NS.PrintMsg("  /pd purge [secs]      \226\128\147 Remove entries older than N seconds")
        NS.PrintMsg("  /pd interval <s>      \226\128\147 Set background scan interval")
        NS.PrintMsg("  /pd info [name]       \226\128\147 Detailed profile of an enemy player")
        NS.PrintMsg("  /pd score             \226\128\147 PvP kill/death scoreboard")
        NS.PrintMsg("  /pd deaths [n]        \226\128\147 Show last n deaths (default 10)")
        NS.PrintMsg("  /pd cleardeaths       \226\128\147 Wipe death log")
        NS.PrintMsg("  /pd zones             \226\128\147 List excluded zones")
        NS.PrintMsg("  /pd addzone [name]    \226\128\147 Exclude a zone")
        NS.PrintMsg("  /pd removezone <name> \226\128\147 Stop excluding a zone")
        NS.PrintMsg("  /pd who               \226\128\147 Show friendly players in the zone")
        NS.PrintMsg("  /pd gankreport        \226\128\147 Toggle auto-report ganks to General/LocalDefense")
        NS.PrintMsg("  /pd fights [n]        \226\128\147 Show active fights & session fight log")
        NS.PrintMsg("  " .. NS.ColorText("--- Encounters ---", 0.5, 0.8, 1))
        NS.PrintMsg("  /pd encounters [filter] \226\128\147 Persistent encounter log")
        NS.PrintMsg("  /pd history <name>    \226\128\147 Full history for a player")
        NS.PrintMsg("  " .. NS.ColorText("--- Toxic Players ---", 1, 0.5, 0))
        NS.PrintMsg("  /pd toxic [filter]    \226\128\147 Show toxic player list")
        NS.PrintMsg("  /pd toxic add <name> [reason] \226\128\147 Flag a player")
        NS.PrintMsg("  /pd toxic remove <name> \226\128\147 Unflag a player")
        NS.PrintMsg("  /pd toxic clear       \226\128\147 Wipe toxic player list")
        NS.PrintMsg("  " .. NS.ColorText("--- Highlights ---", 1, 0.3, 0.3))
        NS.PrintMsg("  /pd highlight         \226\128\147 Show highlight status")
        NS.PrintMsg("  /pd hl on|off         \226\128\147 Toggle enemy highlight")
        NS.PrintMsg("  /pd hl color <r g b>  \226\128\147 Set highlight color")
        NS.PrintMsg("  /pd hl alpha <0-1>    \226\128\147 Set highlight opacity")
        NS.PrintMsg("  /pd hl size <1-20>    \226\128\147 Set highlight border size")
        NS.PrintMsg("  /pd hl flash          \226\128\147 Danger flash status")
        NS.PrintMsg("  /pd hl flash on|off   \226\128\147 Toggle danger flash")
        NS.PrintMsg("  /pd hl flash color <r g b> \226\128\147 Flash alt color")
        NS.PrintMsg("  /pd hl flash speed <s> \226\128\147 Flash cycle (0.05-2.0s)")
        NS.PrintMsg("  " .. NS.ColorText("--- Diagnostics ---", 1, 0.8, 0.2))
        NS.PrintMsg("  /pd debug             \226\128\147 Check highlight pipeline health")
        NS.PrintMsg("  /pd debug on|off      \226\128\147 Toggle live debug logging")
    end
end

SLASH_PLAYERDETECTOR1 = "/pd"
SLASH_PLAYERDETECTOR2 = "/playerdetector"
SlashCmdList["PLAYERDETECTOR"] = HandleSlash
