----------------------------------------------------------------------
-- PlayerDetector v4.0 - Tooltip
-- Tooltip enhancements for friendly and enemy players
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Tooltip.lua!") end

local UnitIsPlayer = PD.UnitIsPlayer
local IsSecretValue = issecretvalue

local function FormatSetBreakdown(sets)
    if not sets then return nil end

    local entries = {}
    for setName, count in pairs(sets) do
        local numericCount = tonumber(count)
        if numericCount and numericCount > 0 then
            table.insert(entries, tostring(setName) .. " x" .. numericCount)
        end
    end
    table.sort(entries)

    return #entries > 0 and table.concat(entries, ", ") or nil
end

----------------------------------------------------------------------
-- Hook GameTooltip to show player info
----------------------------------------------------------------------
local function OnTooltipSetUnit(tooltip)
    local _, unit = tooltip:GetUnit()
    if not unit or (IsSecretValue and IsSecretValue(unit)) or not UnitIsPlayer or not UnitIsPlayer(unit) then return end

    local name = UnitName(unit)
    local guid = UnitGUID(unit)
    if not name or (IsSecretValue and (IsSecretValue(name) or IsSecretValue(guid))) then return end

    -- Check if friendly player
    if PD.IsFriendlyPlayer(unit) then
        local friendly = PD.GetPlayerData(guid) or PD.GetPlayerData(name)
        if friendly and friendly.spec then
            local classColor = PD.GetClassColor(friendly.class or "UNKNOWN")
            tooltip:AddLine(classColor .. "Spec: " .. friendly.spec .. "|r", 1, 1, 1)
            if PD.debugMode then PD.Debug("Tooltip: Showing spec for " .. name .. " - " .. friendly.spec) end
        end
    elseif PD.IsEnemyPlayer(unit) then
        -- Enemy player
        local enemy = PD.GetPlayerData(guid) or PD.GetPlayerData(name)
        if enemy then
            if enemy.spec then
                local classColor = PD.GetClassColor(enemy.class or "UNKNOWN")
                tooltip:AddLine(classColor .. "Spec: " .. enemy.spec .. "|r", 1, 1, 1)
            end

            -- Show threat score
            if enemy.class and PD.GetThreatScore then
                local ok, score, label = pcall(PD.GetThreatScore, enemy.class, enemy.spec, name, enemy.level)
                if ok and score and label then
                    local threatColor = score >= 7 and "|cffff0000" or score >= 5 and "|cffffaa00" or "|cff00ff00"
                    tooltip:AddLine(threatColor .. "Threat: " .. label .. " (" .. score .. ")|r", 1, 1, 1)
                end
            end

            -- Show toxic player warning (GRIEFER tag)
            if PD.db and PD.db.toxicPlayers then
                local normGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid
                local toxic = (normGuid and PD.db.toxicPlayers[normGuid]) or PD.db.toxicPlayers[name]
                if toxic and toxic.count and toxic.count > 0 then
                    tooltip:AddLine("|cffFF0000GRIEFER|r |cffFF4444(" .. toxic.count .. " incidents)|r", 1, 1, 1)
                    if toxic.incidents and #toxic.incidents > 0 then
                        local lastIncident = toxic.incidents[#toxic.incidents]
                        if lastIncident then
                            local timeSince = time() - lastIncident.time
                            local timeStr = timeSince < 3600 and math.floor(timeSince / 60) .. " min ago" or
                                           timeSince < 86400 and math.floor(timeSince / 3600) .. " hr ago" or
                                           math.floor(timeSince / 86400) .. " days ago"
                            tooltip:AddLine("|cffFF8888Last seen stealing mobs " .. timeStr .. "|r", 0.9, 0.9, 0.9)
                        end
                    end
                end
            end

            -- Show PvP record (always show, even if both are zero)
            if PD.GetPvPStatsString then
                local pvpStr = PD.GetPvPStatsString(name)
                if pvpStr then
                    tooltip:AddLine(pvpStr, 0.7, 0.7, 0.7)
                end
            else
                local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
                if rec then
                    tooltip:AddLine("PvP: " .. (rec.weKilled or 0) .. " kills / " .. (rec.killedUs or 0) .. " deaths", 0.7, 0.7, 0.7)
                end
            end

            local firstSeenAt = enemy.firstSeen or enemy.lastSeen
            if firstSeenAt then
                local firstZone = enemy.firstSeenZone or enemy.lastSeenZone or "Unknown"
                local seenAgo = time() - firstSeenAt
                local seenAgoStr = seenAgo < 3600 and math.floor(seenAgo / 60) .. "m ago" or
                                   seenAgo < 86400 and math.floor(seenAgo / 3600) .. "h ago" or
                                   math.floor(seenAgo / 86400) .. "d ago"
                tooltip:AddLine("|cff888888First seen: " .. firstZone .. " (" .. seenAgoStr .. ")|r", 0.6, 0.6, 0.6)
            end

            -- Show gear data if available (lookup by GUID)
            local enemyData = enemy
            local playerGuid = (enemyData and enemyData.guid) or guid
            local gear = PD.GetGearData and PD.GetGearData(name, playerGuid)
            if gear then
                if gear.avgIlvl and gear.avgIlvl > 0 then
                    local ilvlColor = gear.avgIlvl >= 140 and "|cffff00ff" or  -- Epic tier (purple)
                                      gear.avgIlvl >= 120 and "|cffa335ee" or  -- Good (purple)
                                      gear.avgIlvl >= 100 and "|cff0070dd" or  -- Rare (blue)
                                      "|cff1eff00"                              -- Uncommon (green)

                    -- Show gear type breakdown
                    local gearTypeStr = gear.gearType or "Mixed"
                    tooltip:AddLine(ilvlColor .. "Avg equipped iLvl: " .. gear.avgIlvl .. "|r |cffFFD700[" .. gearTypeStr .. "]|r", 1, 1, 1)

                    if gear.gearBias and gear.gearBias ~= "Mixed" then
                        tooltip:AddLine("|cffccccccLoadout: " .. gear.gearBias .. "|r", 0.8, 0.8, 0.8)
                    end

                    local tierSets = FormatSetBreakdown(gear.detectedTiers)
                    if tierSets then
                        local tierCount = tonumber(gear.tierGearCount) or 0
                        tooltip:AddLine("|cffa335eeTier sets:|r " .. tierSets .. " |cff888888(" .. tierCount .. " pieces)|r", 1, 1, 1)
                    end

                    local pvpSets = FormatSetBreakdown(gear.pvpSeasons)
                    if pvpSets then
                        local pvpCount = tonumber(gear.pvpGearCount) or 0
                        local pvpPercent = tonumber(gear.pvpGearPercentage) or 0
                        tooltip:AddLine("|cff00ccffPvP sets:|r " .. pvpSets .. " |cff888888(" .. pvpCount .. " pieces, " .. pvpPercent .. "%)|r", 1, 1, 1)
                    end

                    -- Show quality breakdown
                    if gear.qualityCounts then
                        local qualityBreakdown = {}
                        if gear.qualityCounts[5] and gear.qualityCounts[5] > 0 then
                            table.insert(qualityBreakdown, "|cffFF8000" .. gear.qualityCounts[5] .. "L|r")
                        end
                        if gear.qualityCounts[4] and gear.qualityCounts[4] > 0 then
                            table.insert(qualityBreakdown, "|cffa335ee" .. gear.qualityCounts[4] .. "E|r")
                        end
                        if gear.qualityCounts[3] and gear.qualityCounts[3] > 0 then
                            table.insert(qualityBreakdown, "|cff0070dd" .. gear.qualityCounts[3] .. "R|r")
                        end
                        if gear.qualityCounts[2] and gear.qualityCounts[2] > 0 then
                            table.insert(qualityBreakdown, "|cff1eff00" .. gear.qualityCounts[2] .. "U|r")
                        end

                        if #qualityBreakdown > 0 then
                            tooltip:AddLine("|cff888888Quality: " .. table.concat(qualityBreakdown, " /") .. "|r", 0.7, 0.7, 0.7)
                        end
                    end

                    local timeSince = time() - gear.inspectedAt
                    local timeStr = timeSince < 3600 and math.floor(timeSince / 60) .. "m ago" or
                                    timeSince < 86400 and math.floor(timeSince / 3600) .. "h ago" or
                                    math.floor(timeSince / 86400) .. "d ago"
                    tooltip:AddLine("|cff888888Inspected " .. timeStr .. " in " .. (gear.zone or "?") .. "|r", 0.5, 0.5, 0.5)
                end
            end
        end
    end

    tooltip:Show()
end

----------------------------------------------------------------------
-- Initialize tooltip hooks
----------------------------------------------------------------------
function PD.InitTooltipHooks()
    if PD.tooltipHooked then return end

    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
        and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, OnTooltipSetUnit)
        PD.tooltipHooked = true
        PD.Debug("Tooltip hooks initialized")
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Tooltip.lua") end end
