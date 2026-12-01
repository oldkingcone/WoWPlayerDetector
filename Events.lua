----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Events.lua — Frame event registration and the OnEvent dispatcher.
-- Must load LAST so every other module has registered its functions.
----------------------------------------------------------------------

local ADDON_NAME, NS = ...

local time          = NS.time
local wipe          = NS.wipe
local pairs         = NS.pairs
local type          = NS.type
local str_format    = NS.str_format
local UnitGUID      = NS.UnitGUID
local UnitName      = NS.UnitName
local GetZoneText   = NS.GetZoneText

----------------------------------------------------------------------
-- Register events on the shared frame
----------------------------------------------------------------------
local frame = NS.frame

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
frame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
frame:RegisterEvent("PLAYER_TARGET_CHANGED")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED")
frame:RegisterEvent("ZONE_CHANGED_INDOORS")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
frame:RegisterEvent("PLAYER_DEAD")
frame:RegisterEvent("INSPECT_READY")
frame:RegisterEvent("INSPECT_TALENT_UPDATE")
frame:RegisterEvent("WHO_LIST_UPDATE")
frame:RegisterEvent("PLAYER_TALENT_UPDATE")
-- Removed deprecated event LEARNED_SPELL_IN_TAB

----------------------------------------------------------------------
-- Cache the player's own class and spec.
-- Uses GetTalentTabInfo(i, false) to read OUR OWN talents (not inspect).
-- Called on login, zone-in, and whenever talents change.
----------------------------------------------------------------------
function NS.CachePlayerSpec()
    local _, myClass = UnitClass("player")
    NS.playerClass = myClass

    -- Resolve talent API from globals at call time (may not exist at
    -- file-load time in Classic Anniversary 1.15.x).
    local GTT = NS.GetTalentTabInfo
    local GNT = NS.GetNumTalentTabs
    if not GTT then
        if NS.debugMode and NS.DebugMsg then
            NS.DebugMsg("CachePlayerSpec: GetTalentTabInfo API not available")
        end
        return
    end

    -- Classic: GetNumTalentTabs() takes NO parameters, always returns 3.
    local numTabs = (GNT and GNT()) or 3
    local trees = {}
    for t = 1, numTabs do
        -- GetTalentTabInfo(tab, isInspect, isPet) — false = our own talents
        local ok, tabName, _, pts = pcall(GTT, t, false, false)
        if ok and tabName then
            trees[t] = { name = tabName, pts = pts or 0 }
        else
            trees[t] = { name = "Unknown", pts = 0 }
        end
    end

    -- Use hybrid-aware classification
    local specName, isHybrid, hybridDesc = NS.ClassifySpec(myClass, trees)
    NS.playerSpec = specName

    if NS.debugMode and NS.DebugMsg then
        local parts = {}
        for _, t in ipairs(trees) do
            parts[#parts + 1] = t.name .. "(" .. t.pts .. ")"
        end
        NS.DebugMsg("CachePlayerSpec: class=" .. tostring(myClass)
            .. " spec=" .. tostring(specName)
            .. (isHybrid and " [HYBRID: " .. (hybridDesc or "") .. "]" or "")
            .. " trees=" .. table.concat(parts, "/"))
    end
end

----------------------------------------------------------------------
-- Main event dispatcher
----------------------------------------------------------------------
frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        print("ADDON_LOADED fired for:", loadedAddon, "Expected:", ADDON_NAME)
        if loadedAddon ~= ADDON_NAME then return end
        print("PlayerDetector starting initialization...")

        -- Initialise saved variables with defaults
        if not PlayerDetectorDB then
            PlayerDetectorDB = {}
        end
        for k, v in pairs(NS.DEFAULTS) do
            if PlayerDetectorDB[k] == nil then
                if type(v) == "table" then
                    PlayerDetectorDB[k] = {}
                    -- Deep copy default table values if necessary (simple here)
                    for vk, vv in pairs(v) do
                        PlayerDetectorDB[k][vk] = vv
                    end
                else
                    PlayerDetectorDB[k] = v
                end
            end
        end
        NS.db = PlayerDetectorDB

        -- Automatic purge/clear after a week (7 days)
        local now = time()
        local week = 7 * 24 * 60 * 60
        if NS.db.lastPurge then
            if now - NS.db.lastPurge > week then
                wipe(NS.recentEnemies)
                NS.enemyCount = 0
                if NS.db.deathLog then wipe(NS.db.deathLog) end
                NS.db.lastPurge = now
            end
        else
            NS.db.lastPurge = now
        end

        -- Session-only enemy cache (not persisted)
        NS.recentEnemies = {}
        NS.enemyCount = 0

        -- Clear any stale recentEnemies from old saved data
        if NS.db.recentEnemies then NS.db.recentEnemies = nil end

        -- Prune encounter log entries older than 30 days (keeps kills/attacks)
        NS.PruneEncounterLog()

        -- Cache player GUID
        NS.playerGUID = UnitGUID("player")

        -- Merge any new default excluded zones the user doesn't have yet
        if not NS.db.excludedZones then NS.db.excludedZones = {} end
        for z, v in pairs(NS.DEFAULTS.excludedZones) do
            if NS.db.excludedZones[z] == nil then
                NS.db.excludedZones[z] = v
            end
        end

        -- Push nameplate CVars to maximum for best detection range
        if SetCVar then
            -- Max nameplate render range (41 yd is the Classic cap)
            SetCVar("nameplateMaxDistance", 41)
            -- Always show enemy nameplates
            SetCVar("nameplateShowEnemies", 1)
            -- Show all nameplates (not just targeted)
            SetCVar("nameplateShowAll", 1)
            -- Don't clamp to screen edges (lets us detect further)
            pcall(SetCVar, "nameplateOtherTopInset", -1)
            pcall(SetCVar, "nameplateOtherBottomInset", -1)
            -- Increase stacking distance so overlapping plates still render
            pcall(SetCVar, "nameplateOverlapV", 0.5)
        end

        -- Check if we are already in an excluded zone
        NS.RefreshZonePause()

        -- Start background scanning ticker
        NS.ticker = C_Timer.NewTicker(NS.db.scanInterval, function()
            NS.ScanUnits()
            NS.PruneEngagedMobs()
            NS.PruneOurTargets()
        end)

        -- Hook GameTooltip for spec display (Tooltip.lua)
        NS.InitTooltipHooks()

        -- Debug output
        if NS.DebugMsg then
            NS.DebugMsg("=== PlayerDetector INITIALIZED ===")
            NS.DebugMsg("Debug mode: " .. tostring(NS.debugMode))
            NS.DebugMsg("Player GUID: " .. tostring(NS.playerGUID))
            NS.DebugMsg("Scan interval: " .. tostring(NS.db.scanInterval) .. "s")
            NS.DebugMsg("Highlighting: ALWAYS ENABLED")
        end

        if NS.PrintMsg then
            NS.PrintMsg(NS.ColorText("Player Detector v3.0", 0.4, 0.8, 1) .. " ready. Type " .. NS.ColorText("/pd", 1, 1, 0.3) .. " for commands.")
        else
            print("|cff00ccff[PD]|r Player Detector v3.0 ready. Type /pd for commands.")
        end

        print("PlayerDetector initialization complete!")
        self:UnregisterEvent("ADDON_LOADED")

    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        if NS.debugMode and NS.DebugMsg then
            local nm = UnitName(unit) or "?"
            local isPlayer = UnitIsPlayer and UnitIsPlayer(unit)
            local isEnemy = NS.IsEnemyPlayer and NS.IsEnemyPlayer(unit)
            NS.DebugMsg("NAME_PLATE_ADDED: " .. tostring(unit) .. " name=" .. nm .. " isPlayer=" .. tostring(isPlayer) .. " isEnemy=" .. tostring(isEnemy))
        end
        NS.OnNameplateAdded(unit)

    elseif event == "PLAYER_TARGET_CHANGED" or event == "UPDATE_MOUSEOVER_UNIT" then
        NS.ScanUnits()
        if event == "PLAYER_TARGET_CHANGED" then
            NS.OnTargetEnemy()
            NS.TryInspectTarget()
        end

    elseif event == "PLAYER_ENTERING_WORLD" then
        NS.playerGUID = UnitGUID("player")
        wipe(NS.alerted)
        wipe(NS.targetAlertThrottle)
        wipe(NS.spottedAlertThrottle)
        wipe(NS.friendlySeen)
        wipe(NS.friendlyQueue)
        wipe(NS.targetingAlerted)
        wipe(NS.cleuDiscovered)
        wipe(NS.engagedMobs)
        wipe(NS.toxicAlerted)
        wipe(NS.activeAttackers)
        wipe(NS.friendlyAttackAlerted)
        wipe(NS.ourTargets)
        wipe(NS.recentDamageToPlayer)
        wipe(NS.indirectKillCredited)
        wipe(NS.recentEnemies)
        wipe(NS.friendlyInspectQueue)
        wipe(NS.friendlyInspectSet)
        wipe(NS.knownFriendlySpecs)
        NS.friendlyInspectBusy = false
        NS.pendingInspectClass = nil
        NS.pendingInspectGUID = nil
        NS.enemyCount = 0
        NS.gankAlertedAt = 0

        -- Cache player class and spec for threat score calculations
        -- Talent data is often not ready at PLAYER_ENTERING_WORLD,
        -- so we try immediately and also retry after a short delay.
        NS.CachePlayerSpec()
        C_Timer.After(3, NS.CachePlayerSpec)

        NS.gankReportSentAt = 0
        NS.friendlyTimer = nil
        NS.whoQueryPending = false
        C_Timer.After(1, NS.RefreshZonePause)
        C_Timer.After(2, NS.RefreshAllHighlights)

    elseif event == "PLAYER_TALENT_UPDATE" then
        NS.CachePlayerSpec()

    elseif event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" or event == "ZONE_CHANGED_NEW_AREA" then
        NS.RefreshZonePause()

    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        NS.OnCombatLogEvent()

    elseif event == "PLAYER_DEAD" then
        NS.OnPlayerDead()

    elseif event == "INSPECT_READY" then
        -- Classic Anniversary: INSPECT_READY fires with GUID arg
        NS.OnInspectReady(...)

    elseif event == "INSPECT_TALENT_UPDATE" then
        -- Classic Anniversary: INSPECT_TALENT_UPDATE fires when talent
        -- data is available after NotifyInspect.  No args.
        NS.OnInspectReady(nil)

    elseif event == "WHO_LIST_UPDATE" then
        if NS.whoQueryPending then
            NS.whoQueryPending = false
            local numResults = C_FriendList and C_FriendList.GetNumWhoResults
                and C_FriendList.GetNumWhoResults() or 0
            if numResults == 0 and NS.GetNumWhoResults then
                numResults = NS.GetNumWhoResults() or 0
            end
            if numResults == 0 then
                NS.PrintMsg(NS.ColorText("Zone scan:", 0.5, 0.8, 1) .. " No other friendly players found in the zone.")
                return
            end

            local zone = GetZoneText() or "Unknown"
            local names = {}
            for i = 1, numResults do
                local info
                if C_FriendList and C_FriendList.GetWhoInfo then
                    info = C_FriendList.GetWhoInfo(i)
                end
                if info then
                    local wName  = info.fullName or ""
                    local wLevel = info.level or "??"
                    local wClass = info.filename
                    if wName ~= "" and wName ~= UnitName("player") then
                        local cc = NS.ClassColor(wClass or "UNKNOWN")
                        names[#names + 1] = str_format("%s%s|r (%s)", cc, wName, tostring(wLevel))
                    end
                end
            end

            local total = #names
            if total == 0 then
                NS.PrintMsg(NS.ColorText("Zone scan:", 0.5, 0.8, 1) .. " No other friendly players found in the zone.")
            elseif total <= 5 then
                NS.PrintMsg(NS.ColorText("Zone scan:", 0.5, 0.8, 1) .. str_format(" %d friendly player(s) in %s:", total, zone))
                for _, entry in NS.ipairs(names) do
                    NS.PrintMsg("  " .. entry)
                end
            else
                NS.PrintMsg(NS.ColorText("Zone scan:", 0.5, 0.8, 1) .. str_format(" %d friendly players in %s:", total, zone))
                for j = 1, 5 do
                    NS.PrintMsg("  " .. names[j])
                end
                NS.PrintMsg(str_format("  ... and %d more.", total - 5))
            end
        end

    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        local unit = ...
        if NS.debugMode and NS.DebugMsg then
            NS.DebugMsg("EVENT NAME_PLATE_UNIT_REMOVED: unit=" .. tostring(unit))
        end
        NS.HideHighlight(unit)
    end
end)
