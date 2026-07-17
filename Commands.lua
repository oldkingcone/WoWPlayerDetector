local PD = _G.PlayerDetector

SLASH_PLAYERDETECTOR1 = "/pd"
SlashCmdList["PLAYERDETECTOR"] = function(msg)
    local args = {}
    for word in msg:gmatch("%S+") do
        table.insert(args, word:lower())
    end

    local cmd = args[1] or "help"
    local subcmd = args[2] or ""

    if cmd == "list" then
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

            local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(data.guid, name)
            if rec then
                info = info .. " (K:" .. rec.weKilled .. " D:" .. rec.killedUs .. ")"
            end

            PD.Print("  " .. info)
        end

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
            PD.Print("  " .. (death.killer or "Unknown") .. " - " .. date("%H:%M:%S", death.time))
        end

    elseif cmd == "toxic" then
        local sub = args[2]
        if sub == "add" then
            local rawName = args[3]
            if not rawName or rawName == "" then
                PD.Print("Usage: /pd toxic add <playername> [reason]")
                return
            end
            local reason = nil
            if #args > 3 then
                reason = table.concat(args, " ", 4)
            end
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
            local rawName = args[3]
            if not rawName or rawName == "" then
                PD.Print("Usage: /pd toxic remove <playername>")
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

    elseif cmd == "gankreport" then
        if PD.db.gankReportEnabled == false then
            PD.db.gankReportEnabled = true
            PD.Print("Gank auto-report " .. PD.ColorText("ENABLED", 0, 1, 0))
        else
            PD.db.gankReportEnabled = false
            PD.Print("Gank auto-report " .. PD.ColorText("DISABLED", 1, 0, 0))
        end

    elseif cmd == "channels" then
        -- Toggle channel broadcasting for gank reports
        if PD.db.settings.gankReportChannels == false then
            PD.db.settings.gankReportChannels = true
            PD.Print("Gank report broadcasting " .. PD.ColorText("ENABLED", 0, 1, 0) .. " (General/LocalDefense/WorldDefense)")
        else
            PD.db.settings.gankReportChannels = false
            PD.Print("Gank report broadcasting " .. PD.ColorText("DISABLED", 1, 0, 0))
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
        local targetName = args[2]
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
            PD.Print("PvP Record: " .. pvp.weKilled .. " kills / " .. pvp.killedUs .. " deaths")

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
                            local info = string.format("  %s - %s %s - %s kills, %s deaths", t, zone, xy, rec.weKilled or 0, rec.killedUs or 0)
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
        local target = args[2]:gsub("^%l", string.upper)
        PD.db.settings = PD.db.settings or {}
        PD.db.settings.customAlerts = PD.db.settings.customAlerts or {}
        if args[3] == "off" then
            PD.db.settings.customAlerts[target] = nil
            PD.Print("Custom alert for " .. target .. " removed.")
        else
            PD.db.settings.customAlerts[target] = true
            PD.Print("Custom alert enabled for " .. target .. ".")
        end
        return
    -- end

    elseif cmd == "perf" then
        local stats = PD.GetPerformanceStats()
        PD.Print(stats)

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

        PD.Print(string.format("Tracked Enemies: %d/%d", enemyCount, PD.MAX_RECENT_ENEMIES))
        PD.Print(string.format("PvP Records: %d/%d", pvpRecordCount, PD.MAX_PVP_RECORDS))
        PD.Print(string.format("Gear Data: %d", gearDataCount))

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
        PD.Print("|cff00ff00PlayerDetector v4.0 Commands:|r")
        PD.Print("|cffFFFF00Core:|r")
        PD.Print("  /pd list             - Show tracked enemies")
        PD.Print("  /pd info [name]      - Detailed enemy info")
        PD.Print("  /pd zone             - Show current zone threat level")
        PD.Print("  /pd clear            - Clear enemy list")
        PD.Print("|cffFFFF00PvP & Tracking:|r")
        PD.Print("  /pd deaths           - Show recent deaths")
        PD.Print("  /pd pvp              - PvP module controls")
        PD.Print("  /pd toxic            - Show toxic players")
        PD.Print("  /pd toxic clear      - Clear toxic player list")
        PD.Print("  /pd toxic hotspots   - Show griefer hotspot zones")
        PD.Print("  /pd gankreport       - Toggle auto gank reporting")
        PD.Print("  /pd channels         - Toggle gank broadcast")
        PD.Print("  /pd map              - Show gank/kill locations")
        PD.Print("  /pd history          - Show kill/death history")
        PD.Print("|cffFFFF00Customization:|r")
        PD.Print("  /pd border <1-10>    - Set border width")
        PD.Print("  /pd color <preset>   - Set color preset")
        PD.Print("  /pd pvpflag on|off   - Enemy territory requires PvP flag for box")
        PD.Print("  /pd alert <name>     - Add custom alert")
        PD.Print("|cffFFFF00Performance:|r")
        PD.Print("  /pd perf             - Show performance stats")
        PD.Print("  /pd perfmode         - Toggle performance mode")
        PD.Print("  /pd memory           - Show memory usage")
        PD.Print("  /pd cleanup          - Manual cleanup")
        PD.Print("  /pd autocleanup      - Toggle auto cleanup")
        PD.Print("  /pd resetperf        - Reset perf stats")
        PD.Print("  /pd gear             - Show gear data cache")
        PD.Print("|cffFFFF00Map Markers:|r")
        PD.Print("  /pd mapload          - Load all map markers")
        PD.Print("  /pd mapclear         - Clear all map markers")
        PD.Print("  /pd showmap          - Open map with markers")
    end
end
