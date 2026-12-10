----------------------------------------------------------------------
-- PlayerDetector v4.3 - Commands
-- Slash commands
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape

local SOUND_GROUP_LABELS = {
    detected = "enemy player detected",
    kill = "player kill",
    death = "player death",
    gank = "player ganked/camped",
    targeted = "enemy targeting you",
    threat = "incoming threat/ranged",
    special = "special/toxic/stealth",
    trap = "trap or bait",
    resurrect = "enemy resurrected",
}

-- v4.5.3: one sound system - status is the per-event choice of Sounds.lua
local function PrintSoundStatus()
    PD.Print("Alert sounds (per event; change them in /pd config sounds or /pd alerts set):")
    for _, e in ipairs(PD.ALERT_EVENTS or {}) do
        PD.Print(string.format("  %s = %s", e.key, PD.AlertChoiceLabel(PD.AlertSoundChoice(e.key))))
    end
end

local function PrintTextureStatus()
    local activeTheme = PD.GetConfiguredTextureTheme and PD.GetConfiguredTextureTheme() or "builtin"
    PD.Print("Texture theme: " .. activeTheme)
end

local function PrintUnifiedThemeStatus()
    local tex = PD.GetConfiguredTextureTheme and PD.GetConfiguredTextureTheme() or "builtin"
    local snd = PD.GetConfiguredSoundTheme and PD.GetConfiguredSoundTheme("detected") or "builtin"
    local tag = (tex == snd) and "cohesive" or "mixed"
    PD.Print("Unified theme status: " .. tag .. " (texture=" .. tex .. ", sound=" .. snd .. ")")
end

local function PrintSelectableAssets()
    local unifiedThemes = PD.GetAvailableUnifiedThemes and PD.GetAvailableUnifiedThemes() or { "builtin" }

    PD.Print("Selectable assets:")
    PD.Print("  Top-level themes: " .. table.concat(unifiedThemes, ", "))
    PD.Print("Use /pd assets <theme> to set both texture and sound themes")
    PD.Print("Use /pd texture <theme> or /pd sound <theme> for one-side overrides")
end

local function PrintSoundHelp()
    PD.Print("Sound controls:")
    PD.Print("  /pd assets builtin              - Built-in WoW textures and sounds only")
    PD.Print("  /pd assets custom               - Addon textures + default custom sound theme")
    PD.Print("  /pd assets custom <theme>       - Set both texture/sound themes together")
    PD.Print("  /pd texture builtin             - Built-in textures")
    PD.Print("  /pd texture <theme>             - Example: /pd texture ominous")
    PD.Print("  /pd texture list                - List texture themes")
    PD.Print("  /pd theme <name>                - Set both texture and sound themes")
    PD.Print("  /pd theme list                  - List shared sound+texture themes")
    PD.Print("  /pd theme status                - Show cohesive/mixed theme status")
    PD.Print("  /pd sound status                - Show the sound of every alert")
    PD.Print("  /pd sound list                  - List classic packs and alert groups")
    PD.Print("  /pd sound builtin               - Reset every alert to the PlayerDetector default")
    PD.Print("  /pd sound <pack>                - Use a Classic PD pack for all alerts (e.g. sirens)")
    PD.Print("  /pd sound set <group> <pack>    - Classic pack for one alert group")
    PD.Print("  /pd sound clear <group>         - Reset one alert group to the default")
    PD.Print("  /pd sound test <group>          - Preview one alert group")
    PD.Print("  /pd config sounds               - Pick any sound for any alert")
end

SLASH_PLAYERDETECTOR1 = "/pd"
SlashCmdList["PLAYERDETECTOR"] = function(msg)
    local args = {}
    for word in msg:gmatch("%S+") do
        table.insert(args, word:lower())
    end

    local cmd = args[1] or "help"
    local subcmd = args[2] or ""

    -- Enhancement modules (Rivals.lua, KOS.lua, StatsWindow.lua, OptionsPanel.lua)
    -- register their commands here; they get the lower-cased args plus the raw text
    -- so player names and notes keep their case.
    local extra = PD.ExtraCommands and PD.ExtraCommands[cmd]
    if extra then
        local ok, err = pcall(extra, args, msg)
        if not ok then
            PD.Print("|cffff4444Command error:|r " .. tostring(err))
        end
        return
    end

    if cmd == "debug" then
        if args[2] == "boxes" and PD.BoxDebugCommand then
            PD.BoxDebugCommand(args)
        elseif args[2] == "pins" and PD.MapPinsDebugReport then
            PD.MapPinsDebugReport()
        elseif args[2] == "on" then
            PD.debugMode = true
            PD.Print("Debug mode " .. PD.ColorText("ENABLED", 0, 1, 0))
        elseif args[2] == "off" then
            PD.debugMode = false
            PD.Print("Debug mode " .. PD.ColorText("DISABLED", 1, 0, 0))
        else
            PD.Print("Debug mode: " .. (PD.debugMode and "ON" or "OFF"))
            PD.Print("Usage: /pd debug on|off | /pd debug boxes [off] | /pd debug pins")
        end

    elseif cmd == "list" then
        local count = 0
        for name, data in pairs(PD.recentEnemies) do
            count = count + 1
        end
        PD.Print("Tracked enemies: " .. count)
        for name, data in pairs(PD.recentEnemies) do
            local classColor = PD.GetClassColor(data.class or "UNKNOWN")
            local info = classColor .. name .. "|r"
            if data.level then info = info .. " (lvl " .. data.level .. ")" end
            if data.race then info = info .. " " .. data.race end
            if data.class then info = info .. " " .. data.class end
            if data.spec then info = info .. " [" .. data.spec .. "]" end
            if data.inRange then
                info = info .. " " .. PD.ColorText("[IN RANGE]", 1, 0, 0)
            else
                info = info .. " " .. PD.ColorText("[out of range]", 0.5, 0.5, 0.5)
            end

            -- Show PvP record if exists
            local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(data.guid, name)
            if rec then
                info = info .. " (K:" .. rec.weKilled .. " D:" .. ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or rec.killedUs) .. ")"
            end

            PD.Print("  " .. info)
        end

    elseif cmd == "debugui" then
        -- Dump nameplate highlight state for current target
        if not UnitExists("target") then
            PD.Print(PD.ColorText("Error: No target selected", 1, 0, 0))
            return
        end
        local name = UnitName("target")
        local guid = UnitGUID("target")
        local nameplate = C_NamePlate.GetNamePlateForUnit("target")
        if not nameplate then
            PD.Print(PD.ColorText("Error: Target nameplate not active", 1, 0.5, 0))
            return
        end
        local frame = PD.highlightFrames[nameplate]
        if not frame then
            PD.Print(PD.ColorText("Error: No highlight frame for target", 1, 0.5, 0))
            return
        end
        PD.Print("--- UI Debug: " .. name .. " ---")
        PD.Print("GUID: " .. (guid or "nil"))
        PD.Print("Frame: Shown=" .. (frame:IsShown() and "YES" or "NO") .. " Strata=" .. (frame:GetFrameStrata()) .. " Level=" .. (frame:GetFrameLevel()))
        PD.Print("FrameSize: " .. (frame:GetWidth()) .. "x" .. (frame:GetHeight()))
        PD.Print("InfoBox ref: " .. (frame._infoBox and "OK" or "MISSING"))
        if frame._infoBox then
            PD.Print("InfoBox: Shown=" .. (frame._infoBox:IsShown() and "YES" or "NO") .. " W=" .. (frame._infoBox:GetWidth()) .. " H=" .. (frame._infoBox:GetHeight()))
            PD.Print("iLvlText val: " .. (frame._ilvlText and frame._ilvlText:GetText() or "nil"))
            PD.Print("QualityText val: " .. (frame._qualityText and frame._qualityText:GetText() or "nil"))
            PD.Print("GearTypeText val: " .. (frame._gearTypeText and frame._gearTypeText:GetText() or "nil"))
        end
        PD.Print("SpecText ref: " .. (frame._specText and "OK" or "MISSING"))
        if frame._specText then
            PD.Print("SpecText: Shown=" .. (frame._specText:IsShown() and "YES" or "NO") .. " val: " .. (frame._specText:GetText() or "nil"))
        end
        local playerData = PD.playersByGUID[guid]
        PD.Print("Data: Class=" .. (playerData and playerData.class or "nil") .. " Spec=" .. (playerData and playerData.spec or "nil"))
        PD.Print("---------------------------")
        -- Force a refresh
        PD.ShowHighlight("target")
        PD.Print("UI Refresh forced.")

    elseif cmd == "alerttest" then
        if PD.ShowTopAlert then
            PD.ShowTopAlert(
                "manual:test",
                "PLAYER DETECTOR ALERT TEST",
                "Top-screen modal is working",
                { 1, 0.8, 0.2 },
                0,
                4.0
            )
            PD.Print("Triggered top-screen alert test")
        else
            PD.Print("Top alert system unavailable")
        end

    elseif cmd == "deaths" then
        if not PD.db or not PD.db.deathLog or #PD.db.deathLog == 0 then
            PD.Print("No deaths recorded")
            return
        end
        PD.Print("Recent deaths:")
        for i = 1, math.min(10, #PD.db.deathLog) do
            local death = PD.db.deathLog[i]
            local how = ""
            if death.kind == "pve" then how = " (PvE" .. (death.npcName and (": " .. death.npcName) or "") .. ")"
            elseif death.kind == "duel" then how = " (duel)"
            elseif death.flagged then how = " (flagged, not counted as a gank)"
            elseif death.attribution == "probable" then how = " (probable)"
            end
            PD.Print("  " .. (death.killer or death.npcName or "Unknown") .. how .. " - " .. date("%H:%M:%S", death.time))
        end

    elseif cmd == "attribution" then
        local subcmd = args[2]
        if subcmd == "review" and PD.ReviewFlaggedKillers then
            PD.ReviewFlaggedKillers()
        elseif subcmd == "unflag" and args[3] and PD.UnflagKiller then
            PD.UnflagKiller(PD.SlashRest(msg, 2))   -- v4.5.10: the whole "First Last"
        elseif subcmd == "flag" and args[3] and PD.FlagKiller then
            PD.FlagKiller(PD.SlashRest(msg, 2))
        elseif PD.PrintAttributionStatus then
            PD.PrintAttributionStatus()
            PD.Print("  /pd attribution review | flag <name> | unflag <name>")
        else
            PD.Print("Attribution module not loaded")
        end

    elseif cmd == "toxic" then
        local sub = args[2]
        if sub == "add" then
            -- v4.5.10: "First Last" is one name; a reason follows ' - ' or '|'; quotes optional
            local rawName, _, reason = PD.ParseNameAndReason(PD.SlashRest(msg, 2))
            if not rawName or rawName == "" then
                PD.Print("Usage: /pd toxic add <First Last> [- reason]")
                return
            end
            if reason == "" then reason = nil end
            local ok, payload = false, "Special alert system unavailable"
            if PD.AddToxicPlayer then
                ok, payload = PD.AddToxicPlayer(rawName, reason)
            end
            if ok and type(payload) == "table" then
                local who = payload.name or rawName
                local linked = payload.guid and " [linked to seen enemy GUID]" or ""
                PD.Print(PD.ColorText("Special alert added", 1, 0.5, 0) .. ": " .. who .. linked)
            else
                PD.Print(payload or "Failed to add special alert")
            end

        elseif sub == "remove" or sub == "rm" then
            local rawName = PD.CleanName(PD.SlashRest(msg, 2))
            if not rawName or rawName == "" then
                PD.Print("Usage: /pd toxic remove <First Last>")
                return
            end
            local ok, removedName = false, nil
            if PD.RemoveToxicPlayer then
                ok, removedName = PD.RemoveToxicPlayer(rawName)
            end
            if ok then
                PD.Print(PD.ColorText("Special alert removed", 0.8, 1, 0.8) .. ": " .. tostring(removedName or rawName))
            else
                PD.Print("No special alert entry found for: " .. rawName)
            end

        elseif sub == "clear" then
            -- Clear toxic player list
            local count = 0
            if PD.db and PD.db.toxicPlayers then
                for _ in pairs(PD.db.toxicPlayers) do count = count + 1 end
                PD.toxicGen = (PD.toxicGen or 0) + 1
                PD.db.toxicPlayers = {}
            end
            PD.toxicAlertCooldown = {}  -- Clear alert cooldowns too
            PD.Print(PD.ColorText("Toxic player list cleared", 0, 1, 0) .. " (" .. count .. " players removed)")
        elseif args[2] == "hotspots" then
            -- Show griefer hotspot zones
            local hotspots = PD.GetToxicHotspots()
            if #hotspots == 0 then
                PD.Print("No griefer hotspots tracked yet")
                return
            end
            PD.Print("Griefer Hotspots (Top 5):")
            for i = 1, math.min(5, #hotspots) do
                local data = hotspots[i]
                PD.Print("  " .. i .. ". " .. PD.ColorText(data.zone, 1, 0.5, 0) .. " - " .. data.count .. " incidents")
            end
        else
            -- List toxic/special-alert players
            local count = 0
            for _ in pairs(PD.db.toxicPlayers) do count = count + 1 end
            if count == 0 then
                PD.Print("No toxic players tracked")
                return
            end
            PD.Print("Toxic players: " .. count)
            for key, data in pairs(PD.db.toxicPlayers) do
                local mostActiveZone = nil
                local maxCount = 0
                if data.zones then
                    for zone, zoneCount in pairs(data.zones) do
                        if zoneCount > maxCount then
                            maxCount = zoneCount
                            mostActiveZone = zone
                        end
                    end
                end
                local zoneInfo = mostActiveZone and " |cff888888[" .. mostActiveZone .. "]|r" or ""
                local displayName = (type(data) == "table" and data.name) or key
                PD.Print("  " .. PD.ColorText(tostring(displayName), 1, 0.5, 0) .. " - " .. data.count .. " incidents" .. zoneInfo)
            end
            PD.Print("Usage: /pd toxic add <player> [reason]")
            PD.Print("       /pd toxic remove <player>")
            PD.Print("       /pd toxic clear")
            PD.Print("       /pd toxic hotspots")
        end

    elseif cmd == "clear" then
        PD.recentEnemies = {}
        PD.Print("Enemy list cleared")

    elseif cmd == "gankreport" or cmd == "channels" then
        -- v4.3: one opt-in switch for public gank reports (default OFF). The
        -- report itself is sent from a click / typed command (GankReport.lua).
        local on = not PD.GetSetting("gankReportChannels")
        PD.SetSetting("gankReportChannels", on)
        if on then
            PD.Print("Public gank reports " .. PD.ColorText("ON", 0, 1, 0)
                .. " - after a gank you get a Send button / /pd report (LocalDefense or General, one report per gank encounter of up to 15 min)")
        else
            PD.Print("Public gank reports " .. PD.ColorText("OFF", 1, 0, 0) .. " (deaths are still recorded locally)")
        end

    elseif cmd == "pvpflag" then
        if not PD.db or not PD.db.settings then
            PD.Print("Error: Database not initialized")
            return
        end

        local current = not (PD.db.settings.enemyTerritoryPvPOnly == false)
        if args[2] == "off" then
            PD.db.settings.enemyTerritoryPvPOnly = false
        elseif args[2] == "on" then
            PD.db.settings.enemyTerritoryPvPOnly = true
        else
            PD.db.settings.enemyTerritoryPvPOnly = not current
        end

        PD.Print("Enemy territory PvP-flag-only highlights: " .. (PD.db.settings.enemyTerritoryPvPOnly and "|cff00ff00ON|r" or "|cffff0000OFF|r"))
        PD.Print("  Usage: /pd pvpflag on|off")

    elseif cmd == "border" then
        local width = tonumber(args[2])
        if width and width >= 1 and width <= 10 then
            PD.db.settings.borderWidth = width
            PD.Print("Border width set to " .. PD.ColorText(tostring(width) .. "px", 0, 1, 0))
            PD.Print("|cffFFFF00Reload UI (/reload) for border changes to take effect|r")
        else
            PD.Print("Usage: /pd border <1-10>")
            PD.Print("Current border width: " .. PD.GetBorderWidth() .. "px")
        end

    elseif cmd == "color" then
        local preset = args[2]
        if preset and PD.COLOR_PRESETS[preset] then
            PD.db.settings.colorPreset = preset
            PD.Print("Color preset set to: " .. PD.ColorText(preset:upper(), 0, 1, 0))
            PD.Print("|cffFFFF00Reload UI (/reload) for color changes to take effect|r")
        else
            PD.Print("Usage: /pd color <preset>")
            PD.Print("Available presets: default, vibrant, stealth, neon, classic")
            PD.Print("Current preset: " .. (PD.db.settings.colorPreset or "default"))
        end

    elseif cmd == "assets" then
        local scope = args[2] or "status"
        local value = args[3]
        PD.db.settings = PD.db.settings or {}

        if scope == "list" or scope == "select" or scope == "available" then
            PrintSelectableAssets()
        elseif scope == "builtin" then
            if PD.SetTextureTheme then
                PD.SetTextureTheme("builtin")
            end
            if PD.SetSoundTheme then
                PD.SetSoundTheme("builtin")
            end
            if PD.ClearAllSoundThemeOverrides then
                PD.ClearAllSoundThemeOverrides()
            end
            PD.Print("Asset mode: built-in WoW textures and sounds")
        elseif scope == "status" then
            PrintUnifiedThemeStatus()
            PrintTextureStatus()
            PrintSoundStatus()
        else
            local themeName = scope
            if value and value ~= "" then
                themeName = value
            end

            if not (PD.IsValidUnifiedTheme and PD.IsValidUnifiedTheme(themeName)) then
                PD.Print("Unknown asset theme: " .. tostring(themeName) .. ". Use /pd assets list")
                return
            end

            if PD.SetUnifiedTheme then
                PD.SetUnifiedTheme(themeName, true)
            end
            PD.Print("Asset theme set to: " .. themeName)
        end

        if PD.LoadMapPinsFromDB and WorldMapFrame and WorldMapFrame:IsShown() then
            PD.LoadMapPinsFromDB()
        end

    elseif cmd == "theme" or cmd == "themes" then
        local arg1 = args[2] or "status"
        if arg1 == "status" then
            PrintUnifiedThemeStatus()
        elseif arg1 == "list" then
            local themes = PD.GetAvailableUnifiedThemes and PD.GetAvailableUnifiedThemes() or { "builtin" }
            PD.Print("Unified themes: " .. table.concat(themes, ", "))
        else
            if not (PD.IsValidUnifiedTheme and PD.IsValidUnifiedTheme(arg1)) then
                PD.Print("Unknown unified theme. Use /pd theme list")
                return
            end
            if PD.SetUnifiedTheme then
                PD.SetUnifiedTheme(arg1, true)
            end
            PrintUnifiedThemeStatus()
            PrintTextureStatus()
            PrintSoundStatus()
        end

        if PD.LoadMapPinsFromDB and WorldMapFrame and WorldMapFrame:IsShown() then
            PD.LoadMapPinsFromDB()
        end

    elseif cmd == "texture" or cmd == "textures" then
        local arg1 = args[2] or "status"

        if arg1 == "status" then
            PrintTextureStatus()
        elseif arg1 == "list" then
            local themes = PD.GetAvailableTextureThemes and PD.GetAvailableTextureThemes() or {}
            PD.Print("Texture themes: " .. table.concat(themes, ", "))
        else
            if not (PD.IsValidTextureTheme and PD.IsValidTextureTheme(arg1)) then
                PD.Print("Unknown texture theme. Use /pd texture list")
                return
            end
            if PD.SetTextureTheme then
                PD.SetTextureTheme(arg1)
            end
            PrintTextureStatus()
        end

        if PD.LoadMapPinsFromDB and WorldMapFrame and WorldMapFrame:IsShown() then
            PD.LoadMapPinsFromDB()
        end

    elseif cmd == "sound" or cmd == "sounds" then
        local arg1 = args[2] or "status"
        local arg2 = args[3]
        local arg3 = args[4]

        if arg1 == "status" then
            PrintSoundStatus()
        elseif arg1 == "list" then
            local themes = PD.GetAvailableSoundThemes and PD.GetAvailableSoundThemes() or {}
            PD.Print("Alert groups:")
            for _, g in ipairs(PD.GetSoundGroupOrder and PD.GetSoundGroupOrder() or {}) do
                PD.Print("  " .. g .. " - " .. (SOUND_GROUP_LABELS[g] or g))
            end
            PD.Print("Classic packs: " .. table.concat(themes, ", "))
        elseif arg1 == "test" then
            local testGroup = arg2
            if not (PD.IsValidSoundGroup and PD.IsValidSoundGroup(testGroup)) then
                PD.Print("Usage: /pd sound test <detected|kill|death|gank|targeted|threat|special|trap|resurrect>")
                return
            end
            local ev = PD.AlertEventForKind and PD.AlertEventForKind(testGroup) or "spotted"
            local ok = PD.PreviewSound and PD.PreviewSound(ev)
            PD.Print("Sound group " .. testGroup .. " (" .. ev .. "): " .. (ok and "played" or "not played (/pd alerts debug " .. ev .. ")"))
        elseif arg1 == "set" then
            local groupName = arg2
            local themeName = arg3
            if not groupName or not themeName then
                PD.Print("Usage: /pd sound set <group> <builtin|pack>")
                return
            end
            local ok, canonical   -- v4.5.8: "x and f()" kept only the first return (canonical was always nil)
            if PD.SetSoundThemeOverride then ok, canonical = PD.SetSoundThemeOverride(groupName, themeName) end
            if not ok then
                PD.Print("Unknown group or theme. Use /pd sound list")
                return
            end
            PD.Print(string.format("Alert group %s now uses %s", tostring(canonical or groupName), tostring(themeName)))
        elseif arg1 == "clear" then
            local groupName = arg2
            if not groupName then
                PD.Print("Usage: /pd sound clear <group>")
                return
            end
            local ok, canonical
            if PD.ClearSoundThemeOverride then ok, canonical = PD.ClearSoundThemeOverride(groupName) end
            if not ok then
                PD.Print("Unknown sound group. Use /pd sound list")
                return
            end
            PD.Print(string.format("Alert group %s reset to the default sound", tostring(canonical or groupName)))
        else
            local themeName = arg1
            if not (PD.IsValidSoundTheme and PD.IsValidSoundTheme(themeName)) then
                PD.Print("Unknown sound theme. Use /pd sound list")
                return
            end
            if PD.SetSoundTheme then
                PD.SetSoundTheme(themeName)
            end
            PD.Print("Sound pack applied to every alert: " .. themeName)
        end

    elseif cmd == "zone" then
        -- Show current zone threat level
        local threatLevel, threatLabel = PD.GetZoneThreatLevel()
        local zoneName = PD.currentZone or GetRealZoneText() or "Unknown"

        PD.Print("Current Zone: " .. zoneName)

        if threatLevel == 0 then
            PD.Print("Threat Level: " .. PD.ColorText(threatLabel, 0, 1, 0) .. " (Safe - No PvP)")
        elseif threatLevel == 1 then
            PD.Print("Threat Level: " .. PD.ColorText(threatLabel, 0.5, 1, 0) .. " (Friendly Territory)")
        elseif threatLevel == 2 then
            PD.Print("Threat Level: " .. PD.ColorText(threatLabel, 1, 1, 0) .. " (High PvP Activity)")
        elseif threatLevel == 3 then
            PD.Print("Threat Level: " .. PD.ColorText(threatLabel, 1, 0, 0) .. " (DANGEROUS - Alliance Zone)")
        end

        -- Show enemy count
        local enemyCount = 0
        for _ in pairs(PD.recentEnemies) do enemyCount = enemyCount + 1 end
        PD.Print("Tracked enemies: " .. enemyCount)

    elseif cmd == "info" then
        local targetName = PD.CleanName(PD.SlashRest(msg, 1))   -- v4.5.10: "First Last"
        if not targetName and UnitExists("target") and UnitIsPlayer("target") then
            targetName = UnitName("target")
        end

        if not targetName then
            PD.Print("Usage: /pd info <playername> or target a player")
            return
        end

        local enemy = PD.recentEnemies[targetName]
        local enemyGuid = (enemy and enemy.guid) or (PD.guidByName and PD.guidByName[targetName])
        local pvp = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(enemyGuid, targetName)

        if not enemy and not pvp then
            PD.Print("No data found for: " .. targetName)
            return
        end

        PD.Print("--- Enemy Info: " .. targetName .. " ---")

        if enemy then
            local classColor = PD.GetClassColor(enemy.class or "UNKNOWN")
            local info = classColor
            if enemy.level then info = info .. "Level " .. enemy.level .. " " end
            if enemy.race then info = info .. enemy.race .. " " end
            if enemy.class then info = info .. enemy.class end
            if enemy.spec then info = info .. " [" .. enemy.spec .. "]" end
            info = info .. "|r"
            PD.Print(info)

            if enemy.inRange then
                PD.Print("Status: " .. PD.ColorText("IN RANGE", 1, 0, 0))
            else
                PD.Print("Status: " .. PD.ColorText("Out of range", 0.5, 0.5, 0.5))
            end

            if enemy.lastSeen then
                local ago = time() - enemy.lastSeen
                if ago < 60 then
                    PD.Print("Last seen: " .. ago .. " seconds ago")
                elseif ago < 3600 then
                    PD.Print("Last seen: " .. math.floor(ago / 60) .. " minutes ago")
                else
                    PD.Print("Last seen: " .. math.floor(ago / 3600) .. " hours ago")
                end
            end

            -- Threat score
            if enemy.class and PD.GetThreatScore then
                local score, label = PD.GetThreatScore(enemy.class, enemy.spec, targetName, enemy.level)
                PD.Print("Threat: " .. PD.ColorThreat(score, label))
            end
        end

        if pvp then
            PD.Print("PvP Record: " .. pvp.weKilled .. " kills / " .. ((PD.CountedKilledUs and PD.CountedKilledUs(pvp)) or pvp.killedUs) .. " deaths")

            if pvp.reasons and #pvp.reasons > 0 then
                PD.Print("Recent encounters:")
                for i = 1, math.min(5, #pvp.reasons) do
                    local r = pvp.reasons[i]
                    local reasonColor = r.reason == "camped" and PD.ColorText(r.reason:upper(), 1, 0, 0)
                        or r.reason == "ganked" and PD.ColorText(r.reason, 1, 0.5, 0)
                        or r.reason
                    local coords = ""
                    if r.x and r.y and r.x > 0 and r.y > 0 then
                        coords = string.format(" (%.1f, %.1f)", r.x, r.y)
                    end
                    PD.Print("  " .. reasonColor .. " in " .. (r.zone or "?") .. coords)
                end
            end
        end

    elseif cmd == "pvp" then
        -- Show all PvP kill locations from pvpKillLog
        if not PD.db or not PD.db.pvpKillLog or #PD.db.pvpKillLog == 0 then
            PD.Print("No PvP kills recorded.")
            return
        end
        PD.Print("All PvP kill locations:")
        local NS = PD
        for i, entry in ipairs(PD.db.pvpKillLog) do
            if entry.x and entry.y and entry.x > 0 and entry.y > 0 and entry.zone then
                local t = entry.time and date("%H:%M:%S", entry.time) or "?"
                local zone = entry.zone or "?"
                local displayX = entry.x
                local displayY = entry.y
                if displayX <= 1 and displayY <= 1 then
                    displayX = displayX * 100
                    displayY = displayY * 100
                end
                local xy = string.format("(%.1f, %.1f)", displayX, displayY)
                local info = string.format("  %s - %s %s - %s kills, %s deaths", t, zone, xy, entry.streak or 1, entry.deaths or 0)
                PD.Print(info)
                local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
                if mapID and NS and NS.AddPvPKillMarker then
                    local markerX = entry.x
                    local markerY = entry.y
                    if markerX > 1 or markerY > 1 then
                        markerX = markerX / 100
                        markerY = markerY / 100
                    end
                    NS.AddPvPKillMarker(mapID, markerX, markerY, entry.enemy, entry)
                end
            end
        end
        return
    elseif cmd == "gear" then
        -- Debug command to check gear data
        if not PD.db or not PD.db.gearData then
            PD.Print("No gear data available")
            return
        end

        local count = 0
        PD.Print("=== Gear Data (by GUID) ===")
        for guid, data in pairs(PD.db.gearData) do
            count = count + 1
            if count <= 10 then  -- Show first 10
                local name = data.name or "?"
                local ilvl = data.avgIlvl or "?"
                local gearType = data.gearType or "?"
                local gearBias = data.gearBias or "?"
                PD.Print(string.format("%s: %s ilvl [%s | %s] (GUID: %s...)", name, ilvl, gearType, gearBias, string.sub(guid, 1, 16)))
            end
        end
        PD.Print("Total gear entries: " .. count)

    elseif cmd == "history" then
        if not PD.db or not PD.db.deathLog or #PD.db.deathLog == 0 then
            PD.Print("No deaths or kills recorded.")
            return
        end
        if not PD.HistoryFrame then
            PD.HistoryFrame = CreateFrame("Frame", "PDHistoryFrame", UIParent, "BasicFrameTemplateWithInset")
            PD.HistoryFrame:SetSize(600, 400)
            PD.HistoryFrame:SetPoint("CENTER")
            PD.HistoryFrame:SetMovable(true)
            PD.HistoryFrame:EnableMouse(true)
            PD.HistoryFrame:RegisterForDrag("LeftButton")
            PD.HistoryFrame:SetScript("OnDragStart", PD.HistoryFrame.StartMoving)
            PD.HistoryFrame:SetScript("OnDragStop", PD.HistoryFrame.StopMovingOrSizing)
            PD.HistoryFrame.title = PD.HistoryFrame:CreateFontString(nil, "OVERLAY")
            PD.HistoryFrame.title:SetFontObject("GameFontHighlight")
            PD.HistoryFrame.title:SetPoint("LEFT", PD.HistoryFrame.TitleBg, "LEFT", 5, 0)
            PD.HistoryFrame.title:SetText("PlayerDetector: Kill/Death History")
            PD.HistoryFrame.scroll = CreateFrame("ScrollFrame", nil, PD.HistoryFrame, "UIPanelScrollFrameTemplate")
            PD.HistoryFrame.scroll:SetPoint("TOPLEFT", 10, -40)
            PD.HistoryFrame.scroll:SetPoint("BOTTOMRIGHT", -30, 10)
            PD.HistoryFrame.content = CreateFrame("Frame", nil, PD.HistoryFrame)
            PD.HistoryFrame.content:SetSize(560, 2000)
            PD.HistoryFrame.scroll:SetScrollChild(PD.HistoryFrame.content)
            PD.HistoryFrame.rows = {}
            -- Add column headers
            if not PD.HistoryFrame.header then
                PD.HistoryFrame.header = {}
                local headers = {"Time", "Killer/Victim", "Type", "Zone", "Coords"}
                local widths = {140, 120, 80, 140, 80}
                local x = 0
                for idx, text in ipairs(headers) do
                    local h = PD.HistoryFrame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                    h:SetPoint("TOPLEFT", x, 0)
                    h:SetWidth(widths[idx])
                    h:SetJustifyH("LEFT")
                    h:SetText(text)
                    PD.HistoryFrame.header[idx] = h
                    x = x + widths[idx]
                end
            end
        end
        -- Clear old rows
        for _, row in ipairs(PD.HistoryFrame.rows) do for _, cell in ipairs(row) do cell:Hide() end end
        local widths = {140, 120, 80, 140, 80}
        local i = 1
        for _, entry in ipairs(PD.db.deathLog) do
            local row = PD.HistoryFrame.rows[i]
            if not row then
                row = {}
                local y = -20 * i
                local x = 0
                for col = 1, 5 do
                    local cell = PD.HistoryFrame.content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    cell:SetPoint("TOPLEFT", x, y)
                    cell:SetWidth(widths[col])
                    cell:SetJustifyH("LEFT")
                    row[col] = cell
                    x = x + widths[col]
                end
                PD.HistoryFrame.rows[i] = row
            end
            local t = date("%Y-%m-%d %H:%M:%S", entry.time)
            local killer = entry.killer or "?"
            local reason = entry.reason or "?"
            local zone = entry.zone or "?"
            local xy = (entry.x and entry.y) and (string.format("(%.1f, %.1f)", entry.x, entry.y)) or ""
            -- Color and label for reason
            local reasonLabel, reasonColor
            if reason == "ganked" then
                reasonLabel = "GANKED"
                reasonColor = "|cffff8000"
            elseif reason == "camped" then
                reasonLabel = "CAMPED"
                reasonColor = "|cffff0000"
            elseif reason == "killed" then
                reasonLabel = "DEATH"
                reasonColor = "|cffffcc00"
            elseif reason == "killed_by_us" or reason == "kill" then
                reasonLabel = "KILL"
                reasonColor = "|cff00ff00"
            else
                reasonLabel = reason
                reasonColor = "|cffffffff"
            end
            row[1]:SetText(t)
            row[2]:SetText(killer)
            row[3]:SetText(reasonColor .. reasonLabel .. "|r")
            row[4]:SetText(zone)
            row[5]:SetText(xy)
            for _, cell in ipairs(row) do cell:Show() end
            i = i + 1
            if i > 50 then break end
        end
        PD.HistoryFrame:Show()
        return
    elseif cmd == "map" then
        if not PD.db or not PD.db.deathLog or #PD.db.deathLog == 0 then
            PD.Print("No deaths or kills recorded.")
            return
        end
        PD.Print("Recent gank/kill locations:")
        local NS = PD
        if subcmd == "kills" then
            -- Show PvP kill locations from pvpRecord
            if not PD.db or not PD.db.pvpRecord then
                PD.Print("No PvP kills recorded.")
                return
            end
            PD.Print("PvP kill locations:")
            for enemy, rec in pairs(PD.db.pvpRecord) do
                if rec.reasons then
                    for _, entry in ipairs(rec.reasons) do
                        if entry.reason == "killed_by_us" and entry.x and entry.y and entry.x > 0 and entry.y > 0 and entry.zone then
                            count = count + 1
                            local t = entry.time and date("%H:%M:%S", entry.time) or "?"
                            local zone = entry.zone or "?"
                            local xy = string.format("(%.1f, %.1f)", entry.x, entry.y)
                            local info = string.format("  %s - %s %s - %s kills, %s deaths", t, zone, xy, rec.weKilled or 0, (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0))
                            PD.Print(info)
                            local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
                            if mapID and NS and NS.AddPvPKillMarker then
                                NS.AddPvPKillMarker(mapID, entry.x / 100, entry.y / 100, enemy, entry)
                            end
                        end
                    end
                end
            end
            if count == 0 then
                PD.Print("No PvP kill locations recorded.")
            end
            return
        elseif subcmd == "deaths" or subcmd == "" then
            -- Show death markers from deathLog
            if not PD.db or not PD.db.deathLog or #PD.db.deathLog == 0 then
                PD.Print("No deaths or kills recorded.")
                return
            end
            PD.Print("Recent gank/kill locations:")
            for i = 1, math.min(10, #PD.db.deathLog) do
                local entry = PD.db.deathLog[i]
                local t = date("%H:%M:%S", entry.time)
                local zone = entry.zone or "?"
                local xy = (entry.x and entry.y) and (string.format("(%.1f, %.1f)", entry.x, entry.y)) or ""
                local reason = entry.reason or "?"
                local reasonLabel, reasonColor
                if reason == "ganked" then
                    reasonLabel = "GANKED"
                    reasonColor = "|cffff8000"
                elseif reason == "camped" then
                    reasonLabel = "CAMPED"
                    reasonColor = "|cffff0000"
                elseif reason == "killed" then
                    reasonLabel = "DEATH"
                    reasonColor = "|cffffcc00"
                elseif reason == "killed_by_us" or reason == "kill" then
                    reasonLabel = "KILL"
                    reasonColor = "|cff00ff00"
                else
                    reasonLabel = reason
                    reasonColor = "|cffffffff"
                end
                PD.Print("  " .. t .. " - " .. zone .. " " .. xy .. " - " .. reasonColor .. reasonLabel .. "|r")
                -- Add map marker using helper
                if entry.x and entry.y and entry.x > 0 and entry.y > 0 then
                    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
                    if mapID and NS and NS.AddMapMarker then
                        NS.AddMapMarker(mapID, entry.x / 100, entry.y / 100, zone .. " " .. reasonLabel)
                    end
                end
            end
            return
        end
    elseif cmd == "alert" and args[2] then
        local alertRest = PD.SlashRest(msg, 1)
        local alertOff = alertRest:lower():match("%s+off$") ~= nil
        local target = PD.CleanName(alertOff and alertRest:gsub("%s+[Oo][Ff][Ff]$", "") or alertRest) or args[2]
        target = PD.TidyName(target):gsub("^%l", string.upper)
        PD.db.settings = PD.db.settings or {}
        PD.db.settings.customAlerts = PD.db.settings.customAlerts or {}
        if alertOff then
            PD.db.settings.customAlerts[target] = nil
            PD.Print("Custom alert for " .. target .. " removed.")
        else
            PD.db.settings.customAlerts[target] = true
            PD.Print("Custom alert enabled for " .. target .. ".")
        end
        return
    -- end

    elseif cmd == "perf" then
        -- v4.4.1: memory + driver + pools + cache sizes (always a command reply)
        PD.PerfReport()
        if PD.GetPerformanceStats then
            local ok, stats = pcall(PD.GetPerformanceStats)
            if ok and stats then PD.Reply(stats) end
        end

    elseif cmd == "perfmode" then
        if not PD.db or not PD.db.settings then
            PD.Print("Error: Database not initialized")
            return
        end
        PD.db.settings.performanceMode = not PD.db.settings.performanceMode
        PD.Print("Performance mode: " .. (PD.db.settings.performanceMode and "|cff00ff00ON|r" or "|cffff0000OFF|r"))
        PD.Print("  (Reduces scan frequency and worker count for better FPS)")

    elseif cmd == "cleanup" then
        PD.CleanupOldData()
        PD.Print("Manual cleanup completed")

    elseif cmd == "memory" then
        UpdateAddOnMemoryUsage()
        local mem = GetAddOnMemoryUsage("PlayerDetector")
        local memMB = mem / 1024
        PD.Print(string.format("Memory Usage: %.2f MB (%.0f KB)", memMB, mem))

        -- Show data counts
        local enemyCount = 0
        for _ in pairs(PD.recentEnemies) do enemyCount = enemyCount + 1 end
        local pvpRecordCount = 0
        if PD.db and PD.db.pvpRecord then
            for _ in pairs(PD.db.pvpRecord) do pvpRecordCount = pvpRecordCount + 1 end
        end
        local gearDataCount = 0
        if PD.db and PD.db.gearData then
            for _ in pairs(PD.db.gearData) do gearDataCount = gearDataCount + 1 end
        end

        PD.Print(string.format("Tracked Enemies (session cache): %d/%d", enemyCount, PD.MAX_RECENT_ENEMIES))
        PD.Print(string.format("PvP Records: %d (kept forever)", pvpRecordCount))
        PD.Print(string.format("Gear Data: %d (kept forever)", gearDataCount))
        PD.Print("More detail: /pd perf")

    elseif cmd == "users" or cmd == "addonusers" or cmd == "whoaddon" then
        local activeWindow = tonumber(args[2]) or 900
        if activeWindow < 60 then activeWindow = 60 end

        local users = PD.GetActiveAddonUsers and PD.GetActiveAddonUsers(activeWindow) or {}
        if #users == 0 then
            PD.Print("No addon peers seen in the last " .. tostring(activeWindow) .. "s.")
            return
        end

        PD.Print(string.format("Addon peers seen in last %ds: %d", activeWindow, #users))
        for i = 1, #users do
            local info = users[i]
            local age = time() - (info.lastSeen or time())
            local ago = age < 60 and (age .. "s") or (math.floor(age / 60) .. "m")
            PD.Print(string.format("  %s - %s %s (%s ago)",
                tostring(info.name or "?"),
                tostring(info.version or "?"),
                tostring(info.zone or "Unknown"),
                ago))
        end

    elseif cmd == "errors" then
        if subcmd == "clear" then
            if PD.ClearAddonErrors then
                PD.ClearAddonErrors()
                PD.Print("Addon error log cleared")
            else
                PD.Print("Error log API unavailable")
            end
            return
        end

        local maxCount = 10
        if args[2] == "all" then
            maxCount = 50
        elseif tonumber(args[2]) then
            maxCount = math.max(1, math.min(50, tonumber(args[2])))
        end

        local errors = PD.GetRecentAddonErrors and PD.GetRecentAddonErrors(maxCount) or {}
        if #errors == 0 then
            PD.Print("No addon errors captured")
            return
        end

        PD.Print(string.format("Recent addon errors (%d shown):", #errors))
        for i = 1, #errors do
            local entry = errors[i]
            local at = entry.time and date("%m/%d %H:%M:%S", entry.time) or "?"
            local msg = tostring(entry.error or "unknown")
            if string.len(msg) > 180 then
                msg = string.sub(msg, 1, 177) .. "..."
            end
            PD.Print(string.format("  %s [%s] %s", at, tostring(entry.source or "runtime"), msg))
        end
        PD.Print("Use /pd errors clear to reset")

    elseif cmd == "resetperf" then
        PD.ResetPerformanceStats()

    elseif cmd == "autocleanup" then
        if not PD.db or not PD.db.settings then
            PD.Print("Error: Database not initialized")
            return
        end
        PD.db.settings.autoCleanup = not PD.db.settings.autoCleanup
        PD.Print("Auto cleanup: " .. (PD.db.settings.autoCleanup and "|cff00ff00ON|r" or "|cffff0000OFF|r"))

    elseif cmd == "mapload" or cmd == "loadmap" then
        if PD.LoadMapPinsFromDB then
            PD.LoadMapPinsFromDB()
            local killCount = (PD.db and PD.db.pvpKillLog and #PD.db.pvpKillLog) or 0
            local deathCount = (PD.db and PD.db.deathLog and #PD.db.deathLog) or 0
            local dataCount = (PD.mapPinData and #PD.mapPinData) or 0
            PD.Print(string.format("Pins populated: %d (kills=%d, deaths=%d)", dataCount, killCount, deathCount))
            C_Timer.After(0.1, function()
                local frameCount = (PD.mapPins and #PD.mapPins) or 0
                local mapLoaded = (WorldMapFrame and WorldMapFrame:IsShown()) and "YES" or "NO"
                PD.Print(string.format("Map loaded: %s | Visible pins: %d", mapLoaded, frameCount))
            end)
        else
            PD.Print("Map marker system not available")
        end

    elseif cmd == "mapclear" or cmd == "clearmap" then
        if PD.ClearAllMapPins then
            PD.ClearAllMapPins()
            PD.Print("All map markers cleared")
        else
            PD.Print("Map marker system not available")
        end

    elseif cmd == "showmap" then
        if WorldMapFrame then
            WorldMapFrame:Show()
            if PD.LoadMapPinsFromDB then
                C_Timer.After(0.1, function()
                    PD.LoadMapPinsFromDB()
                end)
            end
        end

    else
        PD.Print("|cff00ff00PlayerDetector v4.3 Commands:|r")
        PD.Print("|cffFFFF00Core:|r")
        PD.Print("  /pd debug on|off     - Toggle debug messages")
        PD.Print("  /pd debug boxes [off] - Why each nameplate got (or didn't get) a box + a test box at screen centre")
        PD.Print("  /pd debug pins       - World map pin sizes, zoom and which update path fired (open the map first)")
        PD.Print("  /pd list             - Show tracked enemies")
        PD.Print("  /pd info [name]      - Detailed enemy info")
        PD.Print("  /pd zone             - Show current zone threat level")
        PD.Print("  /pd clear            - Clear enemy list")
        PD.Print("|cffFFFF00PvP & Tracking:|r")
        PD.Print("  /pd deaths           - Show recent deaths")
        PD.Print("  /pd attribution      - Show how kills/deaths are being attributed")
        PD.Print("  /pd attribution review | flag <name> | unflag <name>")
        PD.Print("  /pd pvp              - PvP module controls")
        PD.Print("  /pd toxic            - Show toxic players")
        PD.Print("  /pd toxic clear      - Clear toxic player list")
        PD.Print("  /pd toxic hotspots   - Show griefer hotspot zones")
        PD.Print("  /pd channels         - Public gank reports on/off (default OFF; alias /pd gankreport)")
        PD.Print("  /pd map              - Show gank/kill locations")
        PD.Print("  /pd history          - Show kill/death history")
        PD.Print("|cffFFFF00Customization:|r")
        PD.Print("  /pd border <1-10>    - Set border width")
        PD.Print("  /pd color <preset>   - Set color preset")
        PD.Print("  /pd assets ...       - Toggle builtin/custom textures and sounds")
        PD.Print("  /pd assets list      - List top-level asset themes")
        PD.Print("  /pd assets <theme>   - Set both texture and sound themes")
        PD.Print("  /pd theme ...        - Set matching sound + texture themes")
        PD.Print("  /pd texture ...      - Select texture theme folders")
        PD.Print("  /pd sound ...        - Route alert groups to builtin or named sound themes")
        PD.Print("  /pd pvpflag on|off   - Enemy territory requires PvP flag for box")
        PD.Print("  /pd alert <name>     - Add custom alert")
        PD.Print("|cffFFFF00Performance:|r")
        PD.Print("  /pd perf             - Job times, addon memory, polling pace, live plates (v4.7.0)")
        PD.Print("  /pd perfmode         - Toggle performance mode")
        PD.Print("  /pd memory           - Show memory usage")
        PD.Print("  /pd users [seconds]  - Show addon users seen recently")
        PD.Print("  /pd errors [n|all]   - Show captured addon errors")
        PD.Print("  /pd errors clear     - Clear captured addon errors")
        PD.Print("  /pd cleanup          - Manual cleanup")
        PD.Print("  /pd autocleanup      - Toggle auto cleanup")
        PD.Print("  /pd resetperf        - Reset perf stats")
        PD.Print("  /pd gear             - Show gear data cache")
        PD.Print("|cffFFFF00Map Markers:|r")
        PD.Print("  /pd mapload          - Load all map markers")
        PD.Print("  /pd mapclear         - Clear all map markers")
        PD.Print("  /pd showmap          - Open map with markers")
        if PD.PrintEnhancementHelp then
            PD.PrintEnhancementHelp()
        end
    end
end

-- v4.4.0: every bare PD.Print() inside a typed /pd command is a "reply" and
-- always reaches chat, whatever the chat level (see PD.Chat in Utils.lua).
do
    local rawSlash = SlashCmdList["PLAYERDETECTOR"]
    PD.RawSlashHandler = rawSlash
    SlashCmdList["PLAYERDETECTOR"] = function(msg)
        PD._inCommand = (PD._inCommand or 0) + 1
        local ok, err = pcall(rawSlash, msg or "")
        PD._inCommand = math.max(0, (PD._inCommand or 1) - 1)
        if not ok then PD.ChatError("|cffff4444Command error:|r " .. tostring(err)) end
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Commands.lua") end end
