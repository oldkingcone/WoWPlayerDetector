----------------------------------------------------------------------
-- PlayerDetector v4.0 - Inspect
-- Auto-inspect system for sanctuary zones
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local NS = select(2, ...)

-- Item slot IDs for gear calculation (all equipment slots)
local GEAR_SLOTS = {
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
}

-- Tier set keywords for detection (TBC/WotLK ONLY - T4 through T10)
local TIER_KEYWORDS = {
    -- Exact tier identifiers ONLY
    "Tier 4", "Tier 5", "Tier 6",  -- TBC
    "Tier 7", "Tier 8", "Tier 9", "Tier 10",  -- WotLK
}

-- Dungeon/Heroic set names to EXCLUDE from tier detection (blue quality sets)
local DUNGEON_SET_KEYWORDS = {
    -- TBC Dungeon Sets (D3)
    "Hallowed", "Incanter's", "Wastewalker", "Assassin's", "Doomplate", "Mana-Etched", "Wastewalker", "Moonchild",
    -- WotLK Heroic Sets
    "Ebon Blade", "Overcaster", "Savage", "Undying", "Frostborne", "Runecaster", "Bloodsoul", "Runic", "Oblivion",
}

----------------------------------------------------------------------
-- Get gear data for a player (by GUID preferred, fallback to name)
----------------------------------------------------------------------
function PD.GetGearData(name, guid)
    if not PD.db or not PD.db.gearData then
        PD.Debug("GetGearData: No db or gearData table")
        return nil
    end

    -- Prefer GUID lookup (accurate cross-session)
    if guid and PD.db.gearData[guid] then
        PD.Debug("GetGearData: Found by GUID for " .. tostring(name) .. " (ilvl: " .. tostring(PD.db.gearData[guid].avgIlvl) .. ")")
        return PD.db.gearData[guid]
    end

    -- Fallback to name lookup (backwards compatibility)
    if name and PD.db.gearData[name] then
        PD.Debug("GetGearData: Found by NAME for " .. tostring(name) .. " (ilvl: " .. tostring(PD.db.gearData[name].avgIlvl) .. ")")
        return PD.db.gearData[name]
    end

    PD.Debug("GetGearData: No data found for " .. tostring(name) .. " (GUID: " .. tostring(guid) .. ")")
    return nil
end

----------------------------------------------------------------------
-- Get dynamic queue size based on nearby players
----------------------------------------------------------------------
function PD.GetDynamicQueueSize(isFriendly)
    -- Count nearby players
    local nearbyCount = 0
    if isFriendly then
        for name, data in pairs(PD.friendlyPlayers) do
            if data.lastSeen and (time() - data.lastSeen) < 30 then
                nearbyCount = nearbyCount + 1
            end
        end
        -- Friendly queue: 50 base + 5 per nearby friendly (max 300)
        -- With 15 workers, large queue ensures workers always have work
        return math.min(50 + (nearbyCount * 5), 300)
    else
        for name, data in pairs(PD.recentEnemies) do
            if data.lastSeen and (time() - data.lastSeen) < 30 then
                nearbyCount = nearbyCount + 1
            end
        end
        -- Enemy queue: 75 base + 10 per nearby enemy (max 500)
        -- With 15 workers, large queue ensures continuous inspection flow
        return math.min(75 + (nearbyCount * 10), 500)
    end
end

----------------------------------------------------------------------
-- Queue player for inspection (enemies in sanctuary/PvP zones, friendlies everywhere)
----------------------------------------------------------------------
function PD.QueueInspect(name, unit, isFriendly)
    -- Enemies: inspect in sanctuary zones AND PvP zones
    -- Friendlies: ALWAYS inspect (everywhere)
    if not isFriendly then
        local inSanctuary = PD.IsInSanctuaryZone()
        local inPvP = PD.IsInPvPInstance() or PD.IsInDangerZone()

        if not inSanctuary and not inPvP then
            PD.Debug("QueueInspect SKIPPED (enemy not in sanctuary/PvP zone): " .. tostring(name))
            return
        end
    end

    if not name or not unit then
        PD.Debug("QueueInspect FAILED - name=" .. tostring(name) .. " unit=" .. tostring(unit))
        return
    end

    PD.Debug("[QUEUE] QueueInspect called: " .. name .. " (" .. (isFriendly and "friendly" or "enemy") .. ")")

    -- Reduced cooldown: 5 minutes for friendlies, 10 minutes for enemies (to re-check gear)
    local cooldownTime = isFriendly and 300 or 600
    local lastInspect = PD.inspectCooldowns[name]
    if lastInspect and (time() - lastInspect) < cooldownTime then
        local remaining = cooldownTime - (time() - lastInspect)
        PD.Debug("[QUEUE] Cooldown active for " .. name .. " (" .. math.floor(remaining) .. "s remaining)")
        return  -- Silent skip, no debug spam
    end

    -- Select appropriate queue
    local queue = isFriendly and PD.friendlyInspectQueue or PD.enemyInspectQueue

    -- Check if already in queue
    for _, queueEntry in ipairs(queue) do
        if queueEntry.name == name then
            PD.Debug("[QUEUE] Already queued: " .. name)
            return
        end
    end

    -- Dynamic queue size based on nearby players
    local maxQueueSize = PD.GetDynamicQueueSize(isFriendly)
    if #queue >= maxQueueSize then
        PD.Debug("[QUEUE] Queue full (" .. #queue .. "/" .. maxQueueSize .. "), skipping: " .. name)
        return
    end

    -- Calculate distance for priority (closer = higher priority)
    local distance = 100  -- default high distance
    if UnitExists(unit) and CheckInteractDistance(unit, 1) then
        -- Unit is in interact range (close!)
        distance = 1
    elseif UnitExists(unit) and CheckInteractDistance(unit, 2) then
        -- Unit is in trade range (medium)
        distance = 10
    elseif UnitExists(unit) and CheckInteractDistance(unit, 3) then
        -- Unit is in duel range (far)
        distance = 30
    end

    -- Add to queue with priority (lower distance = inserted earlier)
    local inserted = false
    for i, queueEntry in ipairs(queue) do
        if (queueEntry.distance or 100) > distance then
            table.insert(queue, i, {name = name, unit = unit, isFriendly = isFriendly, distance = distance})
            inserted = true
            PD.Debug("[QUEUE] ✓ PRIORITY QUEUED: " .. name .. " (distance=" .. distance .. ", queue=" .. #queue .. "/" .. maxQueueSize .. ")")
            break
        end
    end

    if not inserted then
        -- Add to end of queue
        table.insert(queue, {name = name, unit = unit, isFriendly = isFriendly, distance = distance})
        PD.Debug("[QUEUE] ✓ QUEUED: " .. name .. " (distance=" .. distance .. ", queue=" .. #queue .. "/" .. maxQueueSize .. ")")
    end
end

----------------------------------------------------------------------
-- Coroutine-based queue processor worker (per-queue type)
-- OPTIMIZED: Fast-fail, zombie prevention, efficient processing
----------------------------------------------------------------------
local function InspectQueueWorker(coroutineId, isFriendly)
    local consecutiveFailures = 0
    local MAX_CONSECUTIVE_FAILURES = 10

    while true do
        -- Get next player from appropriate queue
        local queue = isFriendly and PD.friendlyInspectQueue or PD.enemyInspectQueue
        local queueEntry = table.remove(queue, 1)

        if not queueEntry then
            -- No more entries, yield and wait
            consecutiveFailures = 0  -- Reset failure counter when idle
            coroutine.yield()
        else
            local name = queueEntry.name
            local targetUnit = queueEntry.unit

            -- FAST FAIL 1: Check if we already have spec data
            local playerData = isFriendly and PD.friendlyPlayers[name] or PD.recentEnemies[name]
            if not (playerData and playerData.spec and playerData.spec ~= "Unknown") then

                -- FAST FAIL 2: Check cooldown (check by GUID if available)
                local skipInspect = false
                local cachedGuid = playerData and playerData.guid
                if cachedGuid and PD.db.gearData and PD.db.gearData[cachedGuid] then
                    local gearData = PD.db.gearData[cachedGuid]
                    -- Weekly expiration: 7 days = 604800 seconds
                    local weeklyExpiration = 604800
                    if gearData.inspectedAt and (time() - gearData.inspectedAt) < weeklyExpiration then
                        -- Within weekly cache, skip unless forced re-inspection needed
                        skipInspect = true
                    end
                end

                if not skipInspect then
                    -- Re-validate unit
                    if not UnitExists(targetUnit) or UnitName(targetUnit) ~= name then
                        targetUnit = nil
                        if UnitExists("target") and UnitName("target") == name then
                            targetUnit = "target"
                        else
                            for i = 1, 40 do
                                local unit = "nameplate" .. i
                                if UnitExists(unit) and UnitName(unit) == name then
                                    targetUnit = unit
                                    break
                                end
                            end
                        end
                    end

                    -- FAST FAIL checks with detailed logging
                    local canInspect = false
                    local failReason = nil

                    if not targetUnit then
                        failReason = "no target unit"
                    elseif not UnitExists(targetUnit) then
                        failReason = "unit doesn't exist"
                    elseif not UnitIsPlayer(targetUnit) then
                        failReason = "not a player"
                    elseif not UnitIsVisible(targetUnit) then
                        failReason = "not visible"
                    elseif not UnitIsConnected(targetUnit) then
                        failReason = "not connected"
                    elseif not CheckInteractDistance(targetUnit, 1) then
                        failReason = "out of range"
                    elseif CanInspect and not CanInspect(targetUnit) then
                        failReason = "CanInspect returned false"
                    else
                        canInspect = true
                    end

                    if canInspect then
                        -- Request inspect
                        local targetGuid = UnitGUID(targetUnit)
                        PD.inspectInProgress[coroutineId] = name
                        PD.lastInspectTime[coroutineId] = GetTime()

                        -- Enhanced logging
                        PD.Debug("[Worker " .. coroutineId .. "] ======================================")
                        PD.Debug("[Worker " .. coroutineId .. "] INSPECT START:")
                        PD.Debug("[Worker " .. coroutineId .. "]   Name: " .. name)
                        PD.Debug("[Worker " .. coroutineId .. "]   Unit: " .. targetUnit)
                        PD.Debug("[Worker " .. coroutineId .. "]   GUID: " .. tostring(targetGuid))
                        PD.Debug("[Worker " .. coroutineId .. "]   Range: " .. (CheckInteractDistance(targetUnit, 1) and "YES" or "NO"))
                        PD.Debug("[Worker " .. coroutineId .. "]   Visible: " .. (UnitIsVisible(targetUnit) and "YES" or "NO"))
                        PD.Debug("[Worker " .. coroutineId .. "]   Connected: " .. (UnitIsConnected(targetUnit) and "YES" or "NO"))

                        local success, err = pcall(function()
                            if NotifyInspect then
                                NotifyInspect(targetUnit)
                                PD.Debug("[Worker " .. coroutineId .. "] NotifyInspect() CALLED successfully")
                                return true
                            end
                            PD.Debug("[Worker " .. coroutineId .. "] ERROR: NotifyInspect function not available")
                            return false
                        end)

                        if success and err ~= false then
                            -- Setup timeout (0.5s) with auto-resume
                            C_Timer.After(0.5, function()
                                if PD.inspectInProgress[coroutineId] == name then
                                    PD.Debug("[Worker " .. coroutineId .. "] ⏱ TIMEOUT (0.5s) - INSPECT_READY never fired for: " .. name)
                                    PD.Debug("[Worker " .. coroutineId .. "]   This means the server didn't respond to NotifyInspect()")
                                    PD.inspectInProgress[coroutineId] = nil
                                    if ClearInspectPlayer then pcall(ClearInspectPlayer) end

                                    consecutiveFailures = consecutiveFailures + 1

                                    -- Resume coroutine (zombie prevention)
                                    local pool = isFriendly and PD.friendlyInspectCoroutines or PD.enemyInspectCoroutines
                                    local co = pool[coroutineId]
                                    if co and coroutine.status(co) == "suspended" then
                                        local ok, resumeErr = pcall(coroutine.resume, co)
                                        if not ok then
                                            PD.Debug("[Worker " .. coroutineId .. "] ERROR resuming: " .. tostring(resumeErr))
                                        end
                                    end
                                else
                                    PD.Debug("[Worker " .. coroutineId .. "] ✓ INSPECT_READY fired before timeout for: " .. name)
                                end
                            end)
                            -- Yield for throttle
                            coroutine.yield()
                            consecutiveFailures = 0  -- Success path - reset counter
                        else
                            PD.Debug("[Worker " .. coroutineId .. "] NotifyInspect FAILED for: " .. name)
                            PD.inspectInProgress[coroutineId] = nil
                            if ClearInspectPlayer then pcall(ClearInspectPlayer) end
                            consecutiveFailures = consecutiveFailures + 1
                        end
                    else
                        PD.Debug("[Worker " .. coroutineId .. "] Cannot inspect " .. name .. " - " .. tostring(failReason))
                        consecutiveFailures = consecutiveFailures + 1
                    end
                end
            end

            -- Check for zombie worker condition (too many consecutive failures)
            if consecutiveFailures >= MAX_CONSECUTIVE_FAILURES then
                PD.Debug("[Worker " .. coroutineId .. "] ZOMBIE DETECTED - " .. consecutiveFailures .. " consecutive failures. Pausing...")
                -- Pause for 2 seconds to prevent CPU thrashing
                C_Timer.After(2, function()
                    local pool = isFriendly and PD.friendlyInspectCoroutines or PD.enemyInspectCoroutines
                    local co = pool[coroutineId]
                    if co and coroutine.status(co) == "suspended" then
                        coroutine.resume(co)
                    end
                end)
                consecutiveFailures = 0  -- Reset after pause
                coroutine.yield()
            end

            -- Throttle between inspects (0.01s minimal delay)
            coroutine.yield()
        end
    end
end

----------------------------------------------------------------------
-- Initialize inspect coroutine pools (more workers for faster throughput)
----------------------------------------------------------------------
function PD.InitInspectWorkers()
    -- Initialize friendly inspect workers (10 workers - friendlies less priority)
    for i = 1, 10 do
        local coroutineId = "friendly_" .. i
        PD.friendlyInspectCoroutines[i] = coroutine.create(function()
            InspectQueueWorker(coroutineId, true)
        end)
        PD.inspectInProgress[coroutineId] = nil
        PD.lastInspectTime[coroutineId] = 0
    end

    -- Initialize enemy inspect workers (30 workers - enemies are priority!)
    for i = 1, 30 do
        local coroutineId = "enemy_" .. i
        PD.enemyInspectCoroutines[i] = coroutine.create(function()
            InspectQueueWorker(coroutineId, false)
        end)
        PD.inspectInProgress[coroutineId] = nil
        PD.lastInspectTime[coroutineId] = 0
    end

    PD.Debug("Initialized 40 inspect workers (10 friendly + 30 enemy)")
end

----------------------------------------------------------------------
-- Process inspect queue (parallel coroutine-based with optimized workers)
-- OPTIMIZED: Batch resume, fail-fast dead worker detection
----------------------------------------------------------------------
function PD.ProcessInspectQueue()
    -- Initialize workers if not done yet
    if #PD.friendlyInspectCoroutines == 0 or #PD.enemyInspectCoroutines == 0 then
        PD.InitInspectWorkers()
    end

    local now = GetTime()
    local deadWorkers = 0

    -- Resume friendly workers (10 workers) - OPTIMIZED
    for i = 1, 10 do
        local co = PD.friendlyInspectCoroutines[i]
        local coroutineId = "friendly_" .. i
        if co then
            local status = coroutine.status(co)
            if status == "dead" then
                -- Recreate dead worker (zombie recovery)
                PD.Debug("[RECOVERY] Friendly worker " .. i .. " died - recreating")
                PD.friendlyInspectCoroutines[i] = coroutine.create(function()
                    InspectQueueWorker(coroutineId, true)
                end)
                co = PD.friendlyInspectCoroutines[i]
                deadWorkers = deadWorkers + 1
            end

            if coroutine.status(co) == "suspended" then
                local timeSinceLastInspect = now - (PD.lastInspectTime[coroutineId] or 0)
                -- Fast throttle: 0.01s (10ms) between inspects per worker
                if timeSinceLastInspect >= 0.01 then
                    local ok, err = pcall(coroutine.resume, co)
                    if not ok then
                        PD.Debug("[ERROR] Failed to resume friendly worker " .. i .. ": " .. tostring(err))
                    end
                end
            end
        end
    end

    -- Resume enemy workers (30 workers - aggressive inspection!) - OPTIMIZED
    for i = 1, 30 do
        local co = PD.enemyInspectCoroutines[i]
        local coroutineId = "enemy_" .. i
        if co then
            local status = coroutine.status(co)
            if status == "dead" then
                -- Recreate dead worker (zombie recovery)
                PD.Debug("[RECOVERY] Enemy worker " .. i .. " died - recreating")
                PD.enemyInspectCoroutines[i] = coroutine.create(function()
                    InspectQueueWorker(coroutineId, false)
                end)
                co = PD.enemyInspectCoroutines[i]
                deadWorkers = deadWorkers + 1
            end

            if coroutine.status(co) == "suspended" then
                local timeSinceLastInspect = now - (PD.lastInspectTime[coroutineId] or 0)
                -- Fast throttle: 0.01s (10ms) between inspects per worker
                if timeSinceLastInspect >= 0.01 then
                    local ok, err = pcall(coroutine.resume, co)
                    if not ok then
                        PD.Debug("[ERROR] Failed to resume enemy worker " .. i .. ": " .. tostring(err))
                    end
                end
            end
        end
    end

    -- Alert if too many dead workers (system health check)
    if deadWorkers > 5 then
        PD.Debug("[WARNING] " .. deadWorkers .. " dead workers recovered - potential system issue")
    end
end


----------------------------------------------------------------------
-- Handle INSPECT_READY event
----------------------------------------------------------------------
function PD.OnInspectReady(guid)
    PD.Debug("INSPECT_READY event fired with guid: " .. tostring(guid))

    -- Find which worker is handling this inspect
    local name = nil
    local coroutineId = nil
    local isFriendly = nil

    -- Log all inspections in progress
    local inspectCount = 0
    for id, inspectName in pairs(PD.inspectInProgress) do
        inspectCount = inspectCount + 1
        PD.Debug("  In-progress inspect [" .. id .. "]: " .. inspectName)
    end
    PD.Debug("Total in-progress inspections: " .. inspectCount)

    for id, inspectName in pairs(PD.inspectInProgress) do
        local playerData = PD.recentEnemies[inspectName] or PD.friendlyPlayers[inspectName]
        if playerData and playerData.guid == guid then
            name = inspectName
            coroutineId = id
            isFriendly = PD.friendlyPlayers[inspectName] ~= nil
            PD.Debug("INSPECT_READY: Matched player " .. inspectName .. " (worker: " .. id .. ")")
            break
        end
    end

    if not name or not coroutineId then
        PD.Debug("INSPECT_READY: No active inspect found for guid: " .. tostring(guid))
        return
    end

    local playerData = PD.recentEnemies[name] or PD.friendlyPlayers[name]
    if not playerData then
        PD.Debug("INSPECT_READY: Player data not found for " .. name)
        PD.inspectInProgress[coroutineId] = nil
        if ClearInspectPlayer then pcall(ClearInspectPlayer) end
        PD.ProcessInspectQueue()
        return
    end

    -- Get player GUID
    local playerGuid = playerData.guid
    if not playerGuid then
        PD.Debug("INSPECT_READY: No GUID found for " .. name)
        PD.inspectInProgress[coroutineId] = nil
        if ClearInspectPlayer then pcall(ClearInspectPlayer) end
        PD.ProcessInspectQueue()
        return
    end

    -- Find the inspect unit
    local inspectUnit = nil
    if UnitExists("target") and UnitGUID("target") == guid then
        inspectUnit = "target"
    else
        -- Search nameplates
        for i = 1, 40 do
            local unit = "nameplate" .. i
            if UnitExists(unit) and UnitGUID(unit) == guid then
                inspectUnit = unit
                break
            end
        end
    end

    if not inspectUnit then
        PD.Debug("Cannot find inspect unit for " .. name)
        ClearInspectPlayer()
        PD.inspectInProgress[coroutineId] = nil
        PD.ProcessInspectQueue()
        return
    end

    -- Process immediately (no delay - data is ready after INSPECT_READY event)
    local function ProcessInspectData()
        PD.Debug("[INSPECT_READY] ======================================")
        PD.Debug("[INSPECT_READY] Processing gear data for: " .. name)
        PD.Debug("[INSPECT_READY] Unit: " .. inspectUnit)
        PD.Debug("[INSPECT_READY] GUID: " .. tostring(guid))

        -- Calculate gear score
        local gearScore = 0
        local itemCount = 0
        local gearList = {}
        local slotsScanned = 0
        local slotsWithItems = 0

        -- Quality counts: 0=Poor, 1=Common, 2=Uncommon, 3=Rare, 4=Epic, 5=Legendary
        local qualityCounts = {
            [0] = 0, -- Poor (gray)
            [1] = 0, -- Common (white)
            [2] = 0, -- Uncommon (green)
            [3] = 0, -- Rare (blue)
            [4] = 0, -- Epic (purple)
            [5] = 0, -- Legendary (orange)
        }

        -- After INSPECT_READY, gear data should be available on the inspected unit
        local unitLevel = UnitLevel(inspectUnit) or 70

        PD.Debug("[INSPECT_READY] Scanning " .. #GEAR_SLOTS .. " gear slots (using ALL detection methods)...")
        for _, slotId in ipairs(GEAR_SLOTS) do
            slotsScanned = slotsScanned + 1
            local itemLink = GetInventoryItemLink(inspectUnit, slotId)
            if itemLink then
                slotsWithItems = slotsWithItems + 1
                PD.Debug("[INSPECT_READY]   Slot " .. slotId .. ": " .. itemLink)
                local itemQuality = GetInventoryItemQuality(inspectUnit, slotId)
                local itemID = tonumber(itemLink:match("item:(%d+)"))
                local itemLevel, itemName = nil, nil

                -- Use only GetItemInfo for item level (GetDetailedItemLevelInfo is deprecated)
                if itemID then
                    local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, _, _, ilvl = pcall(GetItemInfo, itemID)
                    if ok and ilvl and ilvl > 0 then
                        itemLevel = ilvl
                        itemName = name
                        PD.Debug("[INSPECT_READY]     Method: GetItemInfo -> " .. itemLevel)
                    end
                end

                -- METHOD 3: Parse from item link string
                if (not itemLevel or itemLevel == 0) and itemLink then
                    local linkComponents = {strsplit(":", itemLink)}
                    if linkComponents[10] then
                        local levelFromLink = tonumber(linkComponents[10])
                        if levelFromLink and levelFromLink > 0 then
                            itemLevel = levelFromLink
                            PD.Debug("[INSPECT_READY]     Method 3: Link parsing -> " .. itemLevel)
                        end
                    end
                end

                -- METHOD 4: Tooltip scanning (last resort)
                if (not itemLevel or itemLevel == 0) then
                    local invItemID = GetInventoryItemID(inspectUnit, slotId)
                    if invItemID and invItemID > 0 then
                        if not PD.scanTooltip then
                            PD.scanTooltip = CreateFrame("GameTooltip", "PDScanTooltip", UIParent, "GameTooltipTemplate")
                            PD.scanTooltip:SetOwner(UIParent, "ANCHOR_NONE")
                        end
                        PD.scanTooltip:ClearLines()
                        PD.scanTooltip:SetInventoryItem(inspectUnit, slotId)

                        for i = 2, PD.scanTooltip:NumLines() do
                            local line = _G["PDScanTooltipTextLeft" .. i]
                            if line then
                                local text = line:GetText()
                                if text then
                                    local ilvlMatch = text:match("Item Level (%d+)")
                                    if ilvlMatch then
                                        itemLevel = tonumber(ilvlMatch)
                                        PD.Debug("[INSPECT_READY]     Method 4: Tooltip scan -> " .. itemLevel)
                                        break
                                    end
                                end
                            end
                        end
                    end
                end

                -- METHOD 5: Estimate based on quality and level (absolute last resort)
                if not itemLevel or itemLevel == 0 then
                    if unitLevel == 70 then
                        itemLevel = itemQuality == 4 and 115 or itemQuality == 3 and 105 or itemQuality == 2 and 95 or 85
                    else
                        itemLevel = math.max(unitLevel - 5, 1)
                    end
                    PD.Debug("[INSPECT_READY]     Method 5: Estimation (fallback) -> " .. itemLevel)
                end

                if itemLevel > 0 then
                    gearScore = gearScore + itemLevel
                    itemCount = itemCount + 1
                    if itemQuality then
                        qualityCounts[itemQuality] = (qualityCounts[itemQuality] or 0) + 1
                    end
                    table.insert(gearList, {slot = slotId, link = itemLink, ilvl = itemLevel, rarity = itemQuality})
                end
            else
                PD.Debug("[INSPECT_READY]   Slot " .. slotId .. ": EMPTY or nil")
            end
        end

        local avgIlvl = itemCount > 0 and math.floor(gearScore/itemCount) or 0
        PD.Debug("[INSPECT_READY] ======================================")
        PD.Debug("[INSPECT_READY] RESULTS:")
        PD.Debug("[INSPECT_READY]   Slots scanned: " .. slotsScanned)
        PD.Debug("[INSPECT_READY]   Slots with items: " .. slotsWithItems)
        PD.Debug("[INSPECT_READY]   Item count: " .. itemCount)
        PD.Debug("[INSPECT_READY]   Gear score: " .. gearScore)
        PD.Debug("[INSPECT_READY]   Average iLvl: " .. avgIlvl)

        -- COMPREHENSIVE spec detection - try ALL methods
        local detectedSpec = nil
        local detectedSpecID = nil
        local talentString = nil

        PD.Debug("[INSPECT_READY] ======================================")
        PD.Debug("[INSPECT_READY] SPEC DETECTION - Trying all methods...")

        -- METHOD 1: GetInspectSpecialization (WotLK+ / Retail API)
        if GetInspectSpecialization then
            local ok, specID = pcall(GetInspectSpecialization, inspectUnit)
            if ok and specID and specID > 0 then
                if GetSpecializationInfoByID then
                    local ok2, specName = pcall(GetSpecializationInfoByID, specID)
                    if ok2 and specName then
                        detectedSpec = specName
                        detectedSpecID = specID
                        PD.Debug("[INSPECT_READY]   ✓ Method 1: GetInspectSpecialization -> " .. specName .. " (ID: " .. specID .. ")")
                    end
                end
            end
        end

        -- METHOD 2: Talent tabs (Classic/TBC/Wrath talent system)
        if not detectedSpec then
            local GetNumTalentTabs = rawget(_G, "GetNumTalentTabs")
            local GetTalentTabInfo = rawget(_G, "GetTalentTabInfo")
            if GetNumTalentTabs and GetTalentTabInfo then
                local ok, numTabs = pcall(GetNumTalentTabs, true, false)
                if ok and numTabs and numTabs > 0 then
                    local maxPoints, maxTab = 0, nil
                    local talentBreakdown = {}
                    for i = 1, numTabs do
                        local ok2, tabName, _, pointsSpent = pcall(GetTalentTabInfo, i, true, false)
                        if ok2 and tabName and pointsSpent then
                            local pts = tonumber(pointsSpent) or 0
                            talentBreakdown[i] = {name = tabName, points = pts}
                            if pts > maxPoints then
                                maxPoints = pts
                                maxTab = tabName
                            end
                        end
                    end
                    if maxTab and maxPoints > 0 then
                        detectedSpec = maxTab
                        local breakdown = ""
                        for i = 1, 3 do
                            if talentBreakdown[i] then
                                breakdown = breakdown .. (i > 1 and "/" or "") .. talentBreakdown[i].points
                            end
                        end
                        talentString = breakdown
                        PD.Debug("[INSPECT_READY]   ✓ Method 2: Talent tabs -> " .. maxTab .. " (" .. maxPoints .. " pts, " .. talentString .. ")")
                    end
                end
            end
        end

        -- METHOD 3: Check stored spec from Inspection.lua system (ReadInspectSpec)
        if not detectedSpec and NS and NS.ReadInspectSpec then
            local playerClass = select(2, UnitClass(inspectUnit))
            local ok, spec, isHybrid, hybridDesc, trees = pcall(NS.ReadInspectSpec, playerClass)
            if ok and spec then
                detectedSpec = spec
                PD.Debug("[INSPECT_READY]   ✓ Method 3: NS.ReadInspectSpec -> " .. spec .. (isHybrid and " [HYBRID]" or ""))
            end
        end

        -- METHOD 4: Check stored spec data from previous CLEU events
        if not detectedSpec then
            local playerData = isFriendly and PD.friendlyPlayers[name] or PD.recentEnemies[name]
            if playerData and playerData.spec and playerData.spec ~= "Unknown" then
                detectedSpec = playerData.spec
                PD.Debug("[INSPECT_READY]   ✓ Method 4: Using cached spec from CLEU -> " .. detectedSpec)
            end
        end

        -- METHOD 5: Check global knownPlayers database
        if not detectedSpec and PD.db and PD.db.knownPlayers and PD.db.knownPlayers[name] then
            local kp = PD.db.knownPlayers[name]
            if kp.spec and kp.spec ~= "Unknown" then
                detectedSpec = kp.spec
                PD.Debug("[INSPECT_READY]   ✓ Method 5: Using database spec -> " .. detectedSpec)
            end
        end

        -- METHOD 6: Check NS.knownFriendlySpecs (if friendly)
        if not detectedSpec and isFriendly and NS and NS.knownFriendlySpecs and NS.knownFriendlySpecs[name] then
            local specData = NS.GetFriendlySpec and NS.GetFriendlySpec(name) or NS.knownFriendlySpecs[name]
            if type(specData) == "string" and specData ~= "Unknown" then
                detectedSpec = specData
                PD.Debug("[INSPECT_READY]   ✓ Method 6: NS.knownFriendlySpecs -> " .. detectedSpec)
            elseif type(specData) == "table" and specData.spec then
                detectedSpec = specData.spec
                PD.Debug("[INSPECT_READY]   ✓ Method 6: NS.knownFriendlySpecs table -> " .. detectedSpec)
            end
        end

        if not detectedSpec then
            PD.Debug("[INSPECT_READY]   ✗ ALL METHODS FAILED: No spec detected")
            detectedSpec = "Unknown"
        end

        PD.Debug("[INSPECT_READY] FINAL SPEC: " .. tostring(detectedSpec))

        -- ENHANCED PvP gear detection
        local pvpGearCount = 0
        local pvpItems = {}
        for _, gearItem in ipairs(gearList) do
            local itemID = tonumber(gearItem.link and gearItem.link:match("item:(%d+)"))
            if itemID then
                local itemName = GetItemInfo(itemID)
                if not itemName then itemName = "?" end
                if itemName and (itemName:find("Gladiator") or itemName:find("Vindicator") or
                   itemName:find("Merciless") or itemName:find("Vengeful") or
                   itemName:find("Brutal") or itemName:find("Guardian's") or
                   itemName:find("Deadly") or itemName:find("Furious") or itemName:find("Relentless") or itemName:find("Wrathful")) then
                    pvpGearCount = pvpGearCount + 1
                    table.insert(pvpItems, itemName)
                end
            end
        end
        local pvpGearPercentage = itemCount > 0 and math.floor((pvpGearCount / itemCount) * 100) or 0
        local isPvPGeared = pvpGearPercentage >= 30

        -- TIER set detection (RAID TIER ONLY - exclude dungeon sets)
        local tierGearCount = 0
        local tierItems = {}
        local detectedTiers = {}
        local epicTierCount = 0  -- Track how many tier pieces are epic quality
        for _, gearItem in ipairs(gearList) do
            local itemID = tonumber(gearItem.link and gearItem.link:match("item:(%d+)"))
            if itemID then
                local itemName = GetItemInfo(itemID)
                if not itemName then itemName = "?" end
                if itemName then
                    -- First check if it's a dungeon/heroic set (EXCLUDE these)
                    local isDungeonSet = false
                    for _, dungeonKeyword in ipairs(DUNGEON_SET_KEYWORDS) do
                        if itemName:find(dungeonKeyword) then
                            isDungeonSet = true
                            PD.Debug("Skipping dungeon set item: " .. itemName)
                            break
                        end
                    end

                    -- Only count as tier if NOT a dungeon set
                    if not isDungeonSet then
                        for _, tierKeyword in ipairs(TIER_KEYWORDS) do
                            if itemName:find(tierKeyword) then
                                tierGearCount = tierGearCount + 1
                                table.insert(tierItems, itemName)
                                -- Track quality of tier pieces (4 = epic)
                                if gearItem.rarity == 4 then
                                    epicTierCount = epicTierCount + 1
                                end
                                -- Track which tier
                                if tierKeyword:match("Tier %d+") or tierKeyword:match("T%d+") then
                                    detectedTiers[tierKeyword] = (detectedTiers[tierKeyword] or 0) + 1
                                end
                                break
                            end
                        end
                    end
                end
            end
        end
        local tierGearPercentage = itemCount > 0 and math.floor((tierGearCount / itemCount) * 100) or 0
        local hasTierSet = tierGearCount >= 2 -- At least 2 tier pieces
        local hasEpicTier = epicTierCount >= 2 -- At least 2 epic tier pieces

        -- Determine dominant tier set
        local dominantTier = nil
        local maxTierCount = 0
        for tier, count in pairs(detectedTiers) do
            if count > maxTierCount then
                maxTierCount = count
                dominantTier = tier
            end
        end

        -- Enhanced gear type breakdown with quality indicators
        local gearType = "Mixed"

        -- Pure PvP gear (30%+ PvP, <20% tier)
        if isPvPGeared and tierGearPercentage < 20 then
            gearType = "PvP (" .. pvpGearPercentage .. "%)"

        -- Pure PvE tier gear (<20% PvP)
        elseif hasTierSet and pvpGearPercentage < 20 then
            -- Distinguish epic tier vs rare tier
            if hasEpicTier then
                gearType = "Epic Tier" .. (dominantTier and " (" .. dominantTier .. " x" .. maxTierCount .. ")" or " (x" .. tierGearCount .. ")")
            else
                gearType = "Rare Tier" .. (dominantTier and " (" .. dominantTier .. " x" .. maxTierCount .. ")" or " (x" .. tierGearCount .. ")")
            end

        -- Hybrid: Both PvP and Tier
        elseif isPvPGeared and hasTierSet then
            if hasEpicTier then
                gearType = "PvP/Epic Tier (" .. pvpGearPercentage .. "%/" .. tierGearCount .. "pc)"
            else
                gearType = "PvP/Tier Mix (" .. pvpGearPercentage .. "%/" .. tierGearCount .. "pc)"
            end

        -- Check if mostly epic quality but no tier
        elseif qualityCounts[4] >= (itemCount * 0.5) then
            gearType = "Epic Gear (" .. qualityCounts[4] .. "/" .. itemCount .. ")"

        -- Check if mostly rare quality
        elseif qualityCounts[3] >= (itemCount * 0.5) then
            gearType = "Rare Gear (" .. qualityCounts[3] .. "/" .. itemCount .. ")"
        end

        -- Calculate average item level
        local avgIlvl = itemCount > 0 and math.floor(gearScore / itemCount) or 0

        PD.Debug("Gear scan complete: " .. gearScore .. " total / " .. itemCount .. " items = " .. avgIlvl .. " avg")
        PD.Debug("Gear type: " .. gearType .. " | PvP: " .. pvpGearCount .. " | Tier: " .. tierGearCount)

        -- Store gear data BY GUID (not name, for persistence across sessions)
        if not PD.db.gearData then
            PD.db.gearData = {}
        end

        PD.Debug("[INSPECT_READY] ======================================")
        PD.Debug("[INSPECT_READY] STORING gear data:")
        PD.Debug("[INSPECT_READY]   Player: " .. name)
        PD.Debug("[INSPECT_READY]   GUID: " .. tostring(playerGuid))
        PD.Debug("[INSPECT_READY]   Avg iLvl: " .. avgIlvl)
        PD.Debug("[INSPECT_READY]   Gear Type: " .. gearType)

        PD.db.gearData[playerGuid] = {
            name = name,  -- Store name for reference
            avgIlvl = avgIlvl,
            totalScore = gearScore,
            itemCount = itemCount,
            sampleGear = gearList,
            inspectedAt = time(),
            zone = PD.currentZone,
            spec = detectedSpec,
            specID = detectedSpecID,
            -- PvP gear info
            pvpGearCount = pvpGearCount,
            pvpGearPercentage = pvpGearPercentage,
            isPvPGeared = isPvPGeared,
            pvpItems = pvpItems,
            -- Tier set info
            tierGearCount = tierGearCount,
            tierGearPercentage = tierGearPercentage,
            hasTierSet = hasTierSet,
            hasEpicTier = hasEpicTier,
            epicTierCount = epicTierCount,
            tierItems = tierItems,
            dominantTier = dominantTier,
            dominantTierCount = maxTierCount,
            -- Gear breakdown
            gearType = gearType,
            qualityCounts = qualityCounts,
            slotsScanned = #GEAR_SLOTS,
            slotsWithItems = slotsWithItems
        }

        -- VERIFY storage worked
        local verify = PD.db.gearData[playerGuid]
        if verify and verify.avgIlvl then
            PD.Debug("✓ VERIFIED: Gear data stored and retrievable - " .. name .. " ilvl: " .. verify.avgIlvl)
        else
            PD.Debug("✗ ERROR: Gear data storage failed for " .. name)
        end

        -- Update player data (both legacy and GUID-based)
        playerData.avgIlvl = avgIlvl
        playerData.gearScore = gearScore

        -- Also update GUID-based table
        if PD.playersByGUID[playerGuid] then
            PD.playersByGUID[playerGuid].avgIlvl = avgIlvl
            PD.playersByGUID[playerGuid].gearScore = gearScore
            PD.playersByGUID[playerGuid].gearType = gearType
            PD.Debug("Updated playersByGUID[" .. playerGuid .. "] with gear data")
        end

        -- Update spec if detected from talents
        if detectedSpec and playerData.spec ~= detectedSpec then
            playerData.spec = detectedSpec
            if PD.playersByGUID[playerGuid] then
                PD.playersByGUID[playerGuid].spec = detectedSpec
            end
            PD.Debug("Applied talent spec to " .. (isFriendly and "friendly" or "enemy") .. " data: " .. detectedSpec)
        end

        -- IMMEDIATELY refresh nameplate and highlight with new gear/spec data (GUID-based lookup)
        -- CRITICAL: This must happen with ZERO DELAY for real-time display
        local foundUnit = nil
        for i = 1, 40 do
            local unit = "nameplate" .. i
            if UnitExists(unit) and UnitGUID(unit) == playerGuid then
                foundUnit = unit
                break
            end
        end

        if foundUnit then
            PD.Debug("[INSPECT_READY] ======================================")
            PD.Debug("[INSPECT_READY] TRIPLE-LAYER REFRESH:")
            PD.Debug("[INSPECT_READY]   Found unit: " .. foundUnit)

            -- Update nameplate text first
            if isFriendly then
                PD.UpdateNameplateText(foundUnit, false)
            else
                PD.UpdateNameplateText(foundUnit, true)
            end
            PD.Debug("[INSPECT_READY]   Layer 1: Updated nameplate text")

            -- CRITICAL: Force immediate highlight refresh (NO DELAY)
            -- This is the most important part - ensures gear data is visible instantly
            if PD.ShowHighlight then
                local success, err = pcall(PD.ShowHighlight, foundUnit)
                if not success then
                    PD.Debug("[INSPECT_READY]   Layer 2: ERROR refreshing highlight: " .. tostring(err))
                else
                    PD.Debug("[INSPECT_READY]   Layer 2: ✓ ShowHighlight() called successfully")
                end
            end

            -- BROADCAST: Force all nameplates to check for this GUID and refresh
            -- This ensures the data is visible even if the unit token changes
            if PD.highlightsByGUID and PD.highlightsByGUID[playerGuid] then
                local nameplate = PD.highlightsByGUID[playerGuid]
                local frame = PD.highlightFrames[nameplate]
                if frame and frame:IsShown() then
                    -- Verify frame has gear elements and force show
                    if frame._topLeftInfo then
                        frame._topLeftInfo:SetText("|cff00FF00" .. avgIlvl .. " iLvl|r")
                        frame._topLeftInfo:Show()
                        PD.Debug("[INSPECT_READY]   Layer 3: ✓ Direct frame update (topLeftInfo)")
                    end
                    if frame._topLeftBg then
                        frame._topLeftBg:Show()
                    end
                else
                    PD.Debug("[INSPECT_READY]   Layer 3: Frame not shown or not found")
                end
            else
                PD.Debug("[INSPECT_READY]   Layer 3: No GUID mapping found")
            end

            PD.Debug("[INSPECT_READY] ✓ TRIPLE-LAYER REFRESH COMPLETE")
        else
            PD.Debug("[INSPECT_READY] ⚠ Could not find nameplate unit for GUID: " .. playerGuid)
        end

        -- Mark cooldown
        PD.inspectCooldowns[name] = time()

        -- Log inspection completion to debug
        PD.Debug("[INSPECT_READY] ======================================")
        PD.Debug("[INSPECT_READY] INSPECTION COMPLETE!")
        PD.Debug("[INSPECT_READY]   Player: " .. name)
        PD.Debug("[INSPECT_READY]   Result: " .. (avgIlvl > 0 and "SUCCESS" or "FAILED"))
        if avgIlvl > 0 then
            PD.Debug("[INSPECT_READY]   Avg iLvl: " .. avgIlvl)
            PD.Debug("[INSPECT_READY]   Items: " .. slotsWithItems .. "/" .. #GEAR_SLOTS)
            PD.Debug("[INSPECT_READY]   Gear Type: " .. gearType)
            if detectedSpec then
                PD.Debug("[INSPECT_READY]   Spec: " .. detectedSpec)
            end
        else
            PD.Debug("[INSPECT_READY]   Found " .. slotsWithItems .. " items but unable to calculate iLvl")
        end
        PD.Debug("[INSPECT_READY] ======================================")

        -- Clear inspect and continue queue IMMEDIATELY (no delay)
        if ClearInspectPlayer then
            pcall(ClearInspectPlayer)
        end
        PD.inspectInProgress[coroutineId] = nil

        -- Resume the specific worker coroutine that handled this inspect (OPTIMIZED)
        local pool = isFriendly and PD.friendlyInspectCoroutines or PD.enemyInspectCoroutines
        for i, co in ipairs(pool) do
            local workerId = (isFriendly and "friendly_" or "enemy_") .. i
            if workerId == coroutineId and coroutine.status(co) == "suspended" then
                local ok, err = pcall(coroutine.resume, co)
                if not ok then
                    PD.Debug("[ERROR] Failed to resume worker " .. coroutineId .. " after inspect: " .. tostring(err))
                end
                break
            end
        end
    end

    -- Call immediately (no delay!)
    ProcessInspectData()
end
