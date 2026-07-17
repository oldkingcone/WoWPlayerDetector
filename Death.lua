----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Death.lua — Player death handler, death log, call-for-help.
----------------------------------------------------------------------

local _, NS = ...

local time          = NS.time
local str_format    = NS.str_format
local math_floor    = NS.math_floor
local math_min      = NS.math_min
local tinsert       = NS.tinsert
local tremove       = NS.tremove
local GetZoneText   = NS.GetZoneText
local PlaySound     = NS.PlaySound
local SendChatMessage = NS.SendChatMessage

----------------------------------------------------------------------
-- Robust channel finder — iterates the player's channel list and
-- returns the numeric index for a channel whose name contains the
-- given substring (case-insensitive). Returns nil if not found.
----------------------------------------------------------------------
local function FindChannelByName(partialName)
    partialName = NS.str_lower(partialName)
    -- Try GetChannelName first (works in some builds)
    local id = GetChannelName(partialName)
    if id and id > 0 then return id end
    -- Fallback: iterate the channel list
    -- GetChannelList() returns: id1, name1, ..., idN, nameN
    if GetChannelList then
        local channels = { GetChannelList() }
        for i = 1, #channels - 1, 2 do
            local cId   = channels[i]
            local cName = channels[i + 1]
            if cName and NS.str_find(NS.str_lower(cName), partialName, 1, true) then
                return cId
            end
        end
    end
    -- Second fallback: EnumerateServerChannels + GetChannelName
    if EnumerateServerChannels then
        local serverChannels = { EnumerateServerChannels() }
        for _, cName in NS.ipairs(serverChannels) do
            if NS.str_find(NS.str_lower(cName), partialName, 1, true) then
                local cId = GetChannelName(cName)
                if cId and cId > 0 then return cId end
            end
        end
    end
    return nil
end

----------------------------------------------------------------------
-- Get best available level from enemy data or PvP record
----------------------------------------------------------------------
local function GetBestEnemyLevel(killerName)
    local info = NS.recentEnemies and NS.recentEnemies[killerName]
    if info and info.level and info.level ~= "??" then
        return NS.tostring(info.level)
    end
    
    -- Try to get from PvP record's recent encounters
    local PD = _G.PlayerDetector
    if PD and PD.GetPvPRecordByGuidOrName then
        local rec = PD.GetPvPRecordByGuidOrName(nil, killerName)
        if rec and rec.reasons and #rec.reasons > 0 then
            for _, entry in ipairs(rec.reasons) do
                if entry.level and entry.level ~= "??" then
                    return NS.tostring(entry.level)
                end
            end
        end
    end
    
    return "??"
end

----------------------------------------------------------------------
-- Call for help in chat
----------------------------------------------------------------------
function NS.CallForHelp(killerName, killedUs, zone, x, y)
    if not NS.db then return end
    if NS.inBattleground then return end
    local now = time()
    local cd  = NS.db.helpCooldown or 60
    if NS.helpSentAt[killerName] and (now - NS.helpSentAt[killerName]) < cd then
        return
    end
    NS.helpSentAt[killerName] = now

    local info = NS.recentEnemies[killerName]
    local classStr = (info and info.class) or "unknown class"
    local lvlStr   = GetBestEnemyLevel(killerName)

    local msg = str_format(
        "Being camped by %s (lvl %s %s) in %s (%.1f, %.1f) - killed me %dx! Need help!",
        killerName, lvlStr, classStr, zone, x, y, killedUs
    )

    local sentTo = {}

    local generalIndex = FindChannelByName("general")
    if generalIndex then
        SendChatMessage(msg, "CHANNEL", nil, generalIndex)
        sentTo[#sentTo + 1] = "General"
    end

    local defenseIndex = FindChannelByName("localdefense")
    if defenseIndex then
        SendChatMessage(msg, "CHANNEL", nil, defenseIndex)
        sentTo[#sentTo + 1] = "LocalDefense"
    end

    if IsInGuild() then
        SendChatMessage(msg, "GUILD")
        sentTo[#sentTo + 1] = "Guild"
    end

    if IsInRaid() then
        SendChatMessage(msg, "RAID")
        sentTo[#sentTo + 1] = "Raid"
    elseif IsInGroup() then
        SendChatMessage(msg, "PARTY")
        sentTo[#sentTo + 1] = "Party"
    end

    if #sentTo > 0 then
        NS.PrintMsg(NS.ColorText("Help request sent!", 1, 1, 0.3)
            .. "  Sent to: " .. table.concat(sentTo, ", ")
            .. "  (" .. killerName .. " has killed you " .. killedUs .. "x)")
    else
        NS.PrintMsg(NS.ColorText("Help request failed!", 1, 0.3, 0.3)
            .. "  Could not find General or LocalDefense channels. Try /join General")
    end
end

----------------------------------------------------------------------
-- Player death handler
----------------------------------------------------------------------
function NS.OnPlayerDead()
    if not NS.db then return end

    if NS.debugMode and NS.DebugMsg then
        NS.DebugMsg("PLAYER_DEAD event triggered")
    end

    local now  = time()
    local zone = GetZoneText() or "Unknown"
    local px, py = 0, 0
    if C_Map and C_Map.GetBestMapForUnit then
        local mapID = C_Map.GetBestMapForUnit("player")
        if mapID then
            local pos = C_Map.GetPlayerMapPosition(mapID, "player")
            if pos then px, py = pos:GetXY() end
        end
    end

    local entry = {
        time       = now,
        zone       = zone,
        x          = NS.tonumber(str_format("%.2f", px * 100)) or 0,
        y          = NS.tonumber(str_format("%.2f", py * 100)) or 0,
    }

    if NS.lastDamageSource.name and (now - NS.lastDamageSource.time) <= 5 then
        entry.killerName = NS.lastDamageSource.name
        entry.killerGuid = NS.lastDamageSource.guid

        if NS.IsPlayerByFlags(NS.lastDamageSource.flags) or NS.IsPlayerByGUID(NS.lastDamageSource.guid) then
            entry.killerType = "player"
        else
            entry.killerType = "npc"
        end
    else
        entry.killerName = "Unknown"
        entry.killerGuid = ""
        entry.killerType = "unknown"
    end

    if entry.killerType == "player" then
        local existing = NS.recentEnemies[entry.killerName]
        if existing then
            existing.lastSeen = now
            existing.zone     = zone
        end
        local guid = NS.NormalizePlayerGUID and NS.NormalizePlayerGUID(entry.killerGuid or entry.killerName)
        local rec = NS.GetPvPRecordByGuidOrName and NS.GetPvPRecordByGuidOrName(guid, entry.killerName)
        if not rec and guid then
            rec = { killedUs = 0, weKilled = 0 }
            NS.db.pvpRecord[guid] = rec
        end
        if rec then
            rec.killedUs = rec.killedUs + 1
        end

        if NS.debugMode and NS.DebugMsg then
            NS.DebugMsg("DEATH BY PLAYER: " .. tostring(entry.killerName) .. " - PvP record: " .. rec.weKilled .. "k/" .. rec.killedUs .. "d")
        end

        -- Log persistent encounter
        NS.LogEncounter(entry.killerName, NS.ENCOUNTER_KILLED_BY, {
            class = existing and existing.class,
            level = existing and existing.level,
            race  = existing and existing.race,
        })

        local scoreStr = str_format("  (score: %d kills / %d deaths)", rec.weKilled, rec.killedUs)
        NS.PrintMsg(NS.ColorText("YOU DIED!", 1, 0.1, 0.1) .. "  Killed by enemy player: "
            .. NS.ColorText(entry.killerName, 1, 0.3, 0.3)
            .. "  in " .. zone .. str_format(" (%.1f, %.1f)", entry.x, entry.y)
            .. scoreStr)
        PlaySound(SOUNDKIT.RAID_WARNING or 8959)

        -- Build the list of all active attackers who were ganking us
        NS.PruneActiveAttackers(now)
        local attackerNames = {}
        for _, a in NS.pairs(NS.activeAttackers) do
            attackerNames[#attackerNames + 1] = a.name
        end
        -- Ensure the killer is in the list even if their last hit expired
        local killerListed = false
        for _, n in NS.ipairs(attackerNames) do
            if n == entry.killerName then killerListed = true break end
        end
        if not killerListed then
            attackerNames[#attackerNames + 1] = entry.killerName
        end

        -- Auto-report gank to General + LocalDefense
        if NS.db.gankReportEnabled and not NS.inBattleground then
            if (now - NS.gankReportSentAt) >= NS.GANK_REPORT_COOLDOWN then
                NS.gankReportSentAt = now

                local classStr = (existing and existing.class) or "unknown"
                local lvlStr   = GetBestEnemyLevel(entry.killerName)
                local attackerStr
                if #attackerNames == 1 then
                    attackerStr = attackerNames[1]
                else
                    attackerStr = table.concat(attackerNames, ", ")
                end

                local reportMsg = str_format(
                    "[PD] Ganked by %s at %s (%.1f, %.1f) - %s (lvl %s %s)",
                    attackerStr, zone, entry.x, entry.y,
                    entry.killerName, lvlStr, classStr
                )
                if #attackerNames >= 2 then
                    reportMsg = reportMsg .. str_format(" +%d attackers", #attackerNames)
                end

                local sentTo = {}

                local generalIndex = FindChannelByName("general")
                if generalIndex then
                    SendChatMessage(reportMsg, "CHANNEL", nil, generalIndex)
                    sentTo[#sentTo + 1] = "General"
                end

                local defenseIndex = FindChannelByName("localdefense")
                if defenseIndex then
                    SendChatMessage(reportMsg, "CHANNEL", nil, defenseIndex)
                    sentTo[#sentTo + 1] = "LocalDefense"
                end

                if #sentTo > 0 then
                    NS.PrintMsg(NS.ColorText("Gank reported!", 1, 1, 0.3)
                        .. "  Sent to: " .. table.concat(sentTo, ", "))
                else
                    NS.PrintMsg(NS.ColorText("Gank report failed!", 1, 0.3, 0.3)
                        .. "  Not in General or LocalDefense channels. Try /join General")
                end
            end
        end

        if rec.killedUs > (NS.db.helpThreshold or 2) then
            NS.CallForHelp(entry.killerName, rec.killedUs, zone, entry.x, entry.y)
        end
    elseif entry.killerType == "npc" then
        NS.PrintMsg(NS.ColorText("YOU DIED!", 1, 0.5, 0.1) .. "  Killed by NPC: "
            .. NS.ColorText(entry.killerName, 1, 0.6, 0.2)
            .. "  in " .. zone .. str_format(" (%.1f, %.1f)", entry.x, entry.y))
    else
        NS.PrintMsg(NS.ColorText("YOU DIED!", 0.8, 0.8, 0.8) .. "  Killer could not be determined  in " .. zone)
    end

    tinsert(NS.db.deathLog, 1, entry)
    local maxD = NS.db.maxDeaths
    while #NS.db.deathLog > maxD do
        tremove(NS.db.deathLog)
    end

    NS.lastDamageSource.name  = nil
    NS.lastDamageSource.guid  = nil
    NS.lastDamageSource.flags = nil
    NS.lastDamageSource.time  = 0
end

----------------------------------------------------------------------
-- Show death log
----------------------------------------------------------------------
function NS.ShowDeathLog(limit)
    if not NS.db then return end
    local count = #NS.db.deathLog
    if count == 0 then
        NS.PrintMsg("No deaths recorded.")
        return
    end
    limit = math_min(limit or 10, count)
    NS.PrintMsg("--- Death Log (" .. count .. " total, showing " .. limit .. ") ---")
    for i = 1, limit do
        local d = NS.db.deathLog[i]
        local typeColor
        if d.killerType == "player" then
            typeColor = NS.ColorText("[PLAYER]", 1, 0.3, 0.3)
        elseif d.killerType == "npc" then
            typeColor = NS.ColorText("[NPC]", 1, 0.6, 0.2)
        else
            typeColor = NS.ColorText("[???]", 0.6, 0.6, 0.6)
        end
        NS.PrintMsg(str_format("  %s %s  by %s  in %s (%.1f, %.1f)  %s",
            typeColor, NS.ShortTime(d.time), d.killerName or "Unknown",
            d.zone or "?", d.x or 0, d.y or 0, NS.date("%m/%d %H:%M", d.time)))
    end
end
