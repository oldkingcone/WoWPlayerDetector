----------------------------------------------------------------------
-- PlayerDetector v4.0 - Inspect (DIRECT FIFO - NO QUEUES, NO COROUTINES)
-- Ultra-simple immediate inspection system
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Inspect_Simple.lua!") end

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
    "Tier 4", "Tier 5", "Tier 6",  -- TBC
    "Tier 7", "Tier 8", "Tier 9", "Tier 10",  -- WotLK
}

-- Dungeon/Heroic set names to EXCLUDE from tier detection
local DUNGEON_SET_KEYWORDS = {
    "Hallowed", "Incanter's", "Wastewalker", "Assassin's", "Doomplate", "Mana-Etched", "Moonchild",
    "Ebon Blade", "Overcaster", "Savage", "Undying", "Frostborne", "Runecaster", "Bloodsoul", "Runic", "Oblivion",
}

-- Ordered PvP season checks: specific season names must match before generic "Gladiator".
local PVP_SEASON_RULES = {
    {season = "S8", keywords = {"wrathful"}},
    {season = "S7", keywords = {"relentless", "savage"}},
    {season = "S6", keywords = {"furious", "hateful"}},
    {season = "S5", keywords = {"deadly"}},
    {season = "S4", keywords = {"brutal"}},
    {season = "S3", keywords = {"vengeful"}},
    {season = "S2", keywords = {"merciless"}},
    {season = "S1", keywords = {"gladiator"}},
    {
        season = "Honor",
        keywords = {
            "guardian's", "vindicator's", "champion's",
            "grand marshal's", "marshal's", "field marshal's", "sergeant's", "lieutenant's", "knight's"
        }
    },
}

-- Tier detection by known set-name fragments (TBC/WotLK).
local TIER_RULES = {
    {
        tier = "T10",
        keywords = {
            "sanctified", "lightsworn", "dark coven", "bloodmage", "scourgelord", "frost witch",
            "ymirjar", "ahn'kahar", "lasherweave", "shadowblade"
        }
    },
    {
        tier = "T9",
        keywords = {
            "hellscream's", "wrynn's", "thrall's", "khadgar's", "kel'thuzad's", "malfurion's",
            "nobundo's", "runetotem's", "garona's", "mekkatorque's", "sunstrider's", "velen's",
            "zabra's", "morgraine's", "thassarian's", "koltira's", "turalyon's", "liadrin's"
        }
    },
    {
        tier = "T8",
        keywords = {
            "conqueror's aegis", "conqueror's worldbreaker", "conqueror's nightsong", "conqueror's terrorblade",
            "conqueror's kirin tor", "conqueror's deathbringer", "conqueror's siegebreaker", "conqueror's sanctification",
            "conqueror's scourgestalker", "conqueror's darkruned"
        }
    },
    {
        tier = "T7",
        keywords = {
            "heroes'", "valorous", "redemption", "earthshatter", "dreamwalker", "bonescythe", "frostfire",
            "plagueheart", "dreadnaught", "cryptstalker", "scourgeborne"
        }
    },
    {
        tier = "T6",
        keywords = {
            "lightbringer", "absolution", "slayer's", "thunderheart", "onslaught", "gronnstalker", "skyshatter", "tempest"
        }
    },
    {
        tier = "T5",
        keywords = {
            "crystalforge", "avatar", "nordrassil", "cataclysm", "destroyer", "riftstalker", "rift stalker", "corruptor", "tirisfal"
        }
    },
    {
        tier = "T4",
        keywords = {
            "justicar", "aldor", "incarnate", "cyclone", "warbringer", "demon stalker", "voidheart", "netherblade", "deathmantle"
        }
    },
}

local function ContainsAnyKeyword(lowerText, keywords)
    for _, keyword in ipairs(keywords) do
        local lowerKeyword = tostring(keyword):lower()
        if lowerText:find(lowerKeyword, 1, true) then
            return true
        end
    end
    return false
end

local function GetDominantByOrder(counts, rules, keyName)
    local dominantKey, dominantCount = nil, 0
    for _, rule in ipairs(rules) do
        local key = rule[keyName]
        local count = counts[key] or 0
        if count > dominantCount then
            dominantKey = key
            dominantCount = count
        end
    end
    return dominantKey, dominantCount
end

local function GetItemInfoCompat(item)
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then return nil end
    return getItemInfo(item)
end

local function GetForeverGearFlags(unit, slotId)
    if not PD.foreverGearTooltip then
        PD.foreverGearTooltip = CreateFrame("GameTooltip", "PDForeverGearTooltip", UIParent, "GameTooltipTemplate")
        PD.foreverGearTooltip:SetOwner(UIParent, "ANCHOR_NONE")
    end

    local tooltip = PD.foreverGearTooltip
    tooltip:ClearLines()
    tooltip:SetInventoryItem(unit, slotId)

    local isPvP, isSet = false, false
    for i = 2, tooltip:NumLines() do
        local line = _G["PDForeverGearTooltipTextLeft" .. i]
        local text = line and line:GetText()
        if text then
            local lower = text:lower()
            if lower:find("pvp", 1, true)
                or lower:find("honor", 1, true)
                or lower:find("battleground", 1, true)
                or lower:find("arena", 1, true) then
                isPvP = true
            end
            if lower:find("set:", 1, true)
                or lower:find("set bonus", 1, true) then
                isSet = true
            end
        end
    end
    return isPvP, isSet
end

local function ReadForeverInspectSpec(unit)
    local _, class = UnitClass(unit)
    local getTalentTabInfo = rawget(_G, "GetTalentTabInfo")
    if not class or type(getTalentTabInfo) ~= "function" or not PD.ClassifySpec then
        return nil, nil
    end

    local getNumTalentTabs = rawget(_G, "GetNumTalentTabs")
    local tabCount = type(getNumTalentTabs) == "function" and getNumTalentTabs() or 3
    local trees = {}
    local totalPoints = 0
    for i = 1, tabCount do
        local ok, treeName, _, points = pcall(getTalentTabInfo, i, true, false)
        if not ok or not treeName then
            return nil, nil
        end
        points = points or 0
        trees[i] = { name = treeName, pts = points }
        totalPoints = totalPoints + points
    end
    if totalPoints == 0 then return nil, nil end

    local spec = PD.ClassifySpec(class, trees)
    return spec, trees
end

local function DetectPvPSeason(itemName)
    if not itemName then return nil end
    local lowerName = itemName:lower()
    for _, rule in ipairs(PVP_SEASON_RULES) do
        if ContainsAnyKeyword(lowerName, rule.keywords) then
            return rule.season
        end
    end
    return nil
end

local function DetectTierName(itemName)
    if not itemName then return nil end

    local lowerName = itemName:lower()
    if ContainsAnyKeyword(lowerName, DUNGEON_SET_KEYWORDS) then
        return nil
    end

    for _, rule in ipairs(TIER_RULES) do
        if ContainsAnyKeyword(lowerName, rule.keywords) then
            return rule.tier
        end
    end

    return nil
end

----------------------------------------------------------------------
-- Direct Inspection State (NO QUEUES, NO COROUTINES)
----------------------------------------------------------------------
PD.currentInspect = nil  -- Currently inspecting: {name, unit, guid, isFriendly, startTime}
PD.inspectCooldowns = {}  -- [guid] = timestamp
PD.lastInspectAttempt = 0  -- Global throttle
local INSPECT_TIMEOUT = 3.0  -- 3 seconds for server response
local INSPECT_COOLDOWN = 600  -- 10 minutes between re-inspections (per GUID)
local INSPECT_THROTTLE = 0.5  -- 0.5 seconds between any inspect attempts
local INSPECT_FAILURE_BACKOFF = 5  -- seconds after failed inspect before retry
local INSPECT_MAX_FAILURE_BACKOFF = 30  -- cap retry delay

local function EnsureInspectState()
    PD.inspectCooldowns = PD.inspectCooldowns or {}
    PD.inspectFailureBackoff = PD.inspectFailureBackoff or {}
end

local function ApplyInspectFailureBackoff(guid)
    if not guid then return end
    EnsureInspectState()

    local now = time()
    local retryUntil = PD.inspectFailureBackoff[guid]
    local delay = INSPECT_FAILURE_BACKOFF
    if retryUntil and retryUntil > now then
        local remaining = retryUntil - now
        delay = math.min(math.max(remaining * 2, INSPECT_FAILURE_BACKOFF), INSPECT_MAX_FAILURE_BACKOFF)
    end
    PD.inspectFailureBackoff[guid] = now + delay
end

local function GetInspectRescanDays()
    local days = 7
    if PD.db and PD.db.settings and type(PD.db.settings.inspectRescanDays) == "number" then
        days = math.floor(PD.db.settings.inspectRescanDays)
    end
    if days < 7 then
        days = 7
    end
    return days
end

function PD.GetInspectRescanSeconds()
    return GetInspectRescanDays() * 86400
end

function PD.IsGearDataStale(name, guid)
    if not PD.db or not PD.db.gearData then
        return true
    end

    local gearData = nil
    if guid and PD.db.gearData[guid] then
        gearData = PD.db.gearData[guid]
    elseif name and PD.db.gearData[name] then
        gearData = PD.db.gearData[name]
    end

    if not gearData or not gearData.inspectedAt then
        return true
    end

    return (time() - gearData.inspectedAt) >= PD.GetInspectRescanSeconds()
end

----------------------------------------------------------------------
-- DIRECT INSPECTION - No queue, inspect immediately if possible
----------------------------------------------------------------------
function PD.TryInspectUnit(unit, isFriendly)
    EnsureInspectState()

    if not unit or not UnitExists(unit) then
        return false
    end

    local name = UnitName(unit)
    local guid = UnitGUID(unit)

    if not name or not guid then
        return false
    end

    -- Global throttle check
    local now = GetTime()
    if now - PD.lastInspectAttempt < INSPECT_THROTTLE then
        return false
    end

    -- Already inspecting someone
    if PD.currentInspect then
        -- Check for timeout
        local elapsed = now - PD.currentInspect.startTime
        if elapsed > INSPECT_TIMEOUT then
            PD.Debug(string.format("[INSPECT] TIMEOUT after %.1fs for %s", elapsed, PD.currentInspect.name))
            ApplyInspectFailureBackoff(PD.currentInspect.guid)
            PD.currentInspect = nil
            if ClearInspectPlayer then
                pcall(ClearInspectPlayer)
            end
        else
            return false  -- Still waiting
        end
    end

    -- Check cooldown (per GUID)
    local lastInspect = PD.inspectCooldowns[guid]
    if lastInspect and (time() - lastInspect) < INSPECT_COOLDOWN then
        return false
    end

    local retryAt = PD.inspectFailureBackoff[guid]
    if retryAt and time() < retryAt then
        return false
    end

    -- Respect configured rescan window (minimum 7 days)
    if PD.IsGearDataStale and not PD.IsGearDataStale(name, guid) then
        return false
    end

    -- Validate inspect conditions
    if not UnitIsPlayer(unit) then
        return false
    end

    if not UnitIsVisible(unit) then
        return false
    end

    if not UnitIsConnected(unit) then
        return false
    end

    if not InCombatLockdown() then
        if not CheckInteractDistance(unit, 1) then
            return false
        end
    end

    if CanInspect and not CanInspect(unit) then
        return false
    end

    -- Start inspection immediately
    PD.currentInspect = {
        name = name,
        unit = unit,
        guid = guid,
        isFriendly = isFriendly,
        startTime = now
    }
    PD.lastInspectAttempt = now
    if PD.inspectQueueTicker and PD.inspectQueueTicker.Resume then PD.inspectQueueTicker:Resume() end   -- v4.4.1: timeout watch

    PD.Debug("================================================================================")
    PD.Debug(string.format("[INSPECT] IMMEDIATE INSPECTION:"))
    PD.Debug(string.format("[INSPECT]   Name: %s", name))
    PD.Debug(string.format("[INSPECT]   Unit: %s", unit))
    PD.Debug(string.format("[INSPECT]   GUID: %s", guid))
    PD.Debug(string.format("[INSPECT]   Type: %s", isFriendly and "FRIENDLY" or "ENEMY"))

    if type(NotifyInspect) ~= "function" then
        PD.Debug("[INSPECT] FAIL NotifyInspect unavailable")
        ApplyInspectFailureBackoff(guid)
        PD.currentInspect = nil
        return false
    end

    local success, err = pcall(NotifyInspect, unit)
    if not success then
        PD.Debug(string.format("[INSPECT] FAIL NotifyInspect() ERROR: %s", tostring(err)))
        ApplyInspectFailureBackoff(guid)
        PD.currentInspect = nil
        return false
    end

    if PD.debugMode then PD.Debug(string.format("[INSPECT] OK NotifyInspect() called - waiting for INSPECT_READY (timeout: %.1fs)...", INSPECT_TIMEOUT)) end
    return true
end

----------------------------------------------------------------------
-- Wrapper function for backward compatibility
----------------------------------------------------------------------
function PD.QueueInspect(name, unit, isFriendly)
    -- Just try to inspect directly, no queueing
    PD.TryInspectUnit(unit, isFriendly)
end

----------------------------------------------------------------------
-- Process inspection - just checks for timeout (called by ticker)
----------------------------------------------------------------------
-- v4.4.1: the inspect-queue driver job sleeps while nothing is in flight
function PD.InspectQueueIdle() return PD.currentInspect == nil end

function PD.ProcessInspectQueue()
    EnsureInspectState()

    -- Only check for timeouts, no queue processing
    if PD.currentInspect then
        if not PD.currentInspect.startTime or not PD.currentInspect.guid then
            PD.Debug("[INSPECT] Invalid currentInspect state detected - resetting")
            ApplyInspectFailureBackoff(PD.currentInspect.guid)
            PD.currentInspect = nil
            if ClearInspectPlayer then
                pcall(ClearInspectPlayer)
            end
            return
        end

        local elapsed = GetTime() - PD.currentInspect.startTime
        if elapsed > INSPECT_TIMEOUT then
            PD.Debug(string.format("[INSPECT] TIMEOUT - clearing stuck inspection for %s", PD.currentInspect.name))
            ApplyInspectFailureBackoff(PD.currentInspect.guid)
            PD.currentInspect = nil
            if ClearInspectPlayer then
                pcall(ClearInspectPlayer)
            end
        end
    end
end

----------------------------------------------------------------------
-- Handle INSPECT_READY event (OPTIMIZED with performance tracking)
----------------------------------------------------------------------
function PD.OnInspectReady(guid)
    EnsureInspectState()

    local startTime = debugprofilestop()

    PD.Debug("================================================================================")
    PD.Debug(string.format("[INSPECT_READY] OK EVENT FIRED!"))
    PD.Debug(string.format("[INSPECT_READY]   GUID: %s", tostring(guid)))

    if not guid and PD.currentInspect and PD.currentInspect.guid then
        guid = PD.currentInspect.guid
    end

    if not PD.currentInspect then
        PD.Debug("[INSPECT_READY] FAIL No current inspection in progress")
        return
    end

    if PD.currentInspect.guid ~= guid then
        PD.Debug(string.format("[INSPECT_READY] FAIL GUID mismatch (expected %s, got %s)",
            tostring(PD.currentInspect.guid), tostring(guid)))
        return
    end

    local name = PD.currentInspect.name
    local unit = PD.currentInspect.unit
    local isFriendly = PD.currentInspect.isFriendly
    local elapsed = GetTime() - PD.currentInspect.startTime

    PD.Debug(string.format("[INSPECT_READY] OK MATCHED: %s (%.3fs elapsed)", name, elapsed))

    -- Find inspect unit
    local inspectUnit = nil
    if UnitExists(unit) and PD.SafeUnitGUID(unit) == guid then
        inspectUnit = unit
    elseif UnitExists("target") and PD.SafeUnitGUID("target") == guid then
        inspectUnit = "target"
    else
        for i = 1, 40 do
            local np = "nameplate" .. i
            if UnitExists(np) and PD.SafeUnitGUID(np) == guid then
                inspectUnit = np
                break
            end
        end
    end

    if not inspectUnit then
        PD.Debug("[INSPECT_READY] FAIL Cannot find unit for GUID")
        PD.currentInspect = nil
        if ClearInspectPlayer then pcall(ClearInspectPlayer) end
        return
    end

    PD.Debug(string.format("[INSPECT_READY]   Inspect unit: %s", inspectUnit))

    -- Scan gear - TRY ALL METHODS to get item levels
    local gearScore = 0
    local itemCount = 0
    local ilvlItemCount = 0
    local gearList = {}
    local qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
    local slotsWithItems = 0

    if PD.debugMode then PD.Debug(string.format("[INSPECT_READY]   Scanning %d gear slots...", #GEAR_SLOTS)) end

    for _, slotId in ipairs(GEAR_SLOTS) do
        local itemLink = GetInventoryItemLink(inspectUnit, slotId)
        if itemLink then
            slotsWithItems = slotsWithItems + 1
            local itemQuality = GetInventoryItemQuality(inspectUnit, slotId)
            local itemID = tonumber(itemLink:match("item:(%d+)"))
            local itemLevel = nil

            -- METHOD 1: GetDetailedItemLevelInfo (TBC/Wrath)
            -- Forever only has the C_Item version (global GetDetailedItemLevelInfo is absent).
            local getDetailedItemLevel = (C_Item and C_Item.GetDetailedItemLevelInfo) or rawget(_G, "GetDetailedItemLevelInfo")
            if getDetailedItemLevel and itemLink then
                local ok, result = pcall(getDetailedItemLevel, itemLink)
                if ok and result and result > 0 then
                    itemLevel = result
                    PD.Debug(string.format("[INSPECT_READY]     Slot %d: iLvl %d via GetDetailedItemLevelInfo", slotId, itemLevel))
                end
            end

            -- METHOD 2: Item metadata (fallback)
            if (not itemLevel or itemLevel == 0) and itemID then
                local _, _, _, ilvl = GetItemInfoCompat(itemID)
                if ilvl and ilvl > 0 then
                    itemLevel = ilvl
                    PD.Debug(string.format("[INSPECT_READY]     Slot %d: iLvl %d via GetItemInfo", slotId, itemLevel))
                end
            end

            -- METHOD 3: Tooltip scan (last resort)
            if (not itemLevel or itemLevel == 0) then
                local invItemID = GetInventoryItemID(inspectUnit, slotId)
                if invItemID and invItemID > 0 then
                    -- Try tooltip scanning (creates hidden tooltip)
                    if not PD.scanTooltip then
                        PD.scanTooltip = CreateFrame("GameTooltip", "PDScanTooltip", UIParent, "GameTooltipTemplate")
                        PD.scanTooltip:SetOwner(UIParent, "ANCHOR_NONE")
                    end
                    PD.scanTooltip:ClearLines()
                    PD.scanTooltip:SetInventoryItem(inspectUnit, slotId)

                    -- Scan tooltip text for "Item Level XX"
                    for i = 2, PD.scanTooltip:NumLines() do
                        local line = _G["PDScanTooltipTextLeft" .. i]
                        if line then
                            local text = line:GetText()
                            if text then
                                local ilvlMatch = text:match("Item Level (%d+)")
                                if ilvlMatch then
                                    itemLevel = tonumber(ilvlMatch)
                                    PD.Debug(string.format("[INSPECT_READY]     Slot %d: iLvl %d via tooltip scan", slotId, itemLevel))
                                    break
                                end
                            end
                        end
                    end
                end
            end

            itemCount = itemCount + 1
            local itemName = GetItemInfoCompat(itemID or itemLink)
            local isPvP, isSet = GetForeverGearFlags(inspectUnit, slotId)
            if itemLevel and itemLevel > 0 then
                gearScore = gearScore + itemLevel
                ilvlItemCount = ilvlItemCount + 1
            end
            if itemQuality then
                qualityCounts[itemQuality] = (qualityCounts[itemQuality] or 0) + 1
            end
            table.insert(gearList, {
                slot = slotId,
                link = itemLink,
                id = itemID,
                name = itemName,
                ilvl = itemLevel,
                rarity = itemQuality,
                isPvP = isPvP,
                isSet = isSet,
            })
        end
    end

    local avgIlvl = ilvlItemCount > 0 and math.floor(gearScore / ilvlItemCount) or 0
    local inspectedSpec, talentTrees = ReadForeverInspectSpec(inspectUnit)

    PD.Debug("--------------------------------------------------------------------------------")
    PD.Debug(string.format("[INSPECT_READY] GEAR SCAN RESULTS:"))
    PD.Debug(string.format("[INSPECT_READY]   Slots with items: %d/%d", slotsWithItems, #GEAR_SLOTS))
    PD.Debug(string.format("[INSPECT_READY]   Item count: %d", itemCount))
    PD.Debug(string.format("[INSPECT_READY]   Total score: %d", gearScore))
    PD.Debug(string.format("[INSPECT_READY]   Average iLvl: %d", avgIlvl))

    -- Forever exposes PvP provenance through item tooltip metadata rather
    -- than the historical arena-season naming convention.
    local pvpGearCount = 0
    local pvpSeasons = {}

    for _, gearItem in ipairs(gearList) do
        if gearItem.isPvP then
            pvpGearCount = pvpGearCount + 1
            pvpSeasons.Forever = (pvpSeasons.Forever or 0) + 1
            PD.Debug(string.format("[PVP_MATCH] Found Forever PvP gear: %s", gearItem.name or "Unknown"))
        end
    end

    local dominantSeason = pvpGearCount > 0 and "Forever PvP" or nil

    local pvpGearPercentage = itemCount > 0 and math.floor((pvpGearCount / itemCount) * 100) or 0

    -- Secondary metric: classify overall loadout bias (PvP vs non-PvP)
    local gearBias = "Mixed"
    if itemCount >= 4 then
        if pvpGearPercentage >= 60 then
            gearBias = "Mostly PvP"
        elseif pvpGearPercentage <= 35 then
            gearBias = "Mostly PvE"
        end
    end

    -- Set membership comes from the item tooltip so new Forever sets do not
    -- need to be maintained as an item-name list.
    local tierGearCount = 0
    local detectedTiers = {}

    for _, gearItem in ipairs(gearList) do
        if gearItem.isSet then
            tierGearCount = tierGearCount + 1
            detectedTiers["Forever Set"] = (detectedTiers["Forever Set"] or 0) + 1
        end
    end

    local dominantTier = tierGearCount > 0 and "Forever Set" or nil

    local tierGearPercentage = itemCount > 0 and math.floor((tierGearCount / itemCount) * 100) or 0
    local hasTierSet = tierGearCount >= 2

    -- Simplified Forever loadout classification.
    local gearType = "Mix"

    PD.Debug(string.format("[GEAR_CLASSIFY] Total items: %d", itemCount))
    PD.Debug(string.format("[GEAR_CLASSIFY] PvP: %d pieces (%d%%), Season: %s", pvpGearCount, pvpGearPercentage, dominantSeason or "None"))
    PD.Debug(string.format("[GEAR_CLASSIFY] Tier: %d pieces (%d%%), hasTierSet: %s, Tier: %s", tierGearCount, tierGearPercentage, tostring(hasTierSet), dominantTier or "None"))
    PD.Debug(string.format("[GEAR_CLASSIFY] Secondary bias: %s", gearBias))

    -- Determine primary gear type based on percentage (lowered from 30% to 20%)
    if hasTierSet and tierGearPercentage >= 20 then
        -- Primarily set gear
        gearType = dominantTier or "Tier"
        PD.Debug(string.format("[GEAR_CLASSIFY] Classified as TIER: %s (tierGearPercentage: %d >= 20)", gearType, tierGearPercentage))
    elseif pvpGearCount >= 2 and pvpGearPercentage >= 20 then
        -- Primarily PvP gear
        gearType = dominantSeason or "PvP"
        PD.Debug(string.format("[GEAR_CLASSIFY] Classified as PVP: %s (pvpGearCount: %d >= 2, pvpGearPercentage: %d >= 20)", gearType, pvpGearCount, pvpGearPercentage))
    else
        -- Mixed gear (no clear set)
        gearType = "Mix"
        PD.Debug(string.format("[GEAR_CLASSIFY] Classified as MIX (no clear set detected)"))
    end

    PD.Debug(string.format("[INSPECT_READY]   Final Gear type: %s", gearType))

    -- Store gear data
    if not PD.db then
        PD.db = {}
    end
    if not PD.db.gearData then
        PD.db.gearData = {}
    end

    PD.db.gearData[guid] = {
        name = name,
        avgIlvl = avgIlvl,
        totalScore = gearScore,
        itemCount = itemCount,
        sampleGear = gearList,
        inspectedAt = time(),
        zone = PD.currentZone,
        -- Simplified Forever gear type (Mix / Forever Set / Forever PvP)
        gearType = gearType,
        -- Secondary loadout metric
        gearBias = gearBias,
        -- PvP info
        pvpGearCount = pvpGearCount,
        pvpGearPercentage = pvpGearPercentage,
        dominantSeason = dominantSeason,
        pvpSeasons = pvpSeasons,
        -- Set info
        tierGearCount = tierGearCount,
        tierGearPercentage = tierGearPercentage,
        hasTierSet = hasTierSet,
        dominantTier = dominantTier,
        detectedTiers = detectedTiers,
        -- Quality breakdown
        qualityCounts = qualityCounts,
        slotsScanned = #GEAR_SLOTS,
        slotsWithItems = slotsWithItems,
        talentTrees = talentTrees,
        spec = inspectedSpec,
        specSource = inspectedSpec and "inspect" or nil,
    }

    PD.Debug(string.format("[INSPECT_READY] OK Gear data stored for GUID: %s", guid))

    -- Update player tables
    local playerData = PD.GetPlayerData(guid) or PD.GetPlayerData(name)
    if playerData then
        playerData.avgIlvl = avgIlvl
        playerData.gearScore = gearScore
        playerData.gearType = gearType
        playerData.gearBias = gearBias
        if inspectedSpec then
            playerData.spec = inspectedSpec
            playerData.specDetectedAt = time()
        end
    end

    if PD.playersByGUID[guid] then
        PD.playersByGUID[guid].avgIlvl = avgIlvl
        PD.playersByGUID[guid].gearScore = gearScore
        PD.playersByGUID[guid].gearType = gearType
        PD.playersByGUID[guid].gearBias = gearBias
        if inspectedSpec then
            PD.playersByGUID[guid].spec = inspectedSpec
            PD.playersByGUID[guid].specDetectedAt = time()
        end
    end
    if inspectedSpec then
        local _, inspectedClass = UnitClass(inspectUnit)
        PD.detectedSpecs[guid] = { class = inspectedClass, spec = inspectedSpec, time = time() }
    end

    -- Force immediate highlight refresh
    local foundUnit = nil
    for i = 1, 40 do
        local np = "nameplate" .. i
        if UnitExists(np) and PD.SafeUnitGUID(np) == guid then
            foundUnit = np
            break
        end
    end

    if foundUnit and PD.ShowHighlight then
        if PD.debugMode then PD.Debug(string.format("[INSPECT_READY]   Refreshing highlight for %s...", name)) end
        local success, err = pcall(PD.ShowHighlight, foundUnit)
        if success then
            PD.Debug(string.format("[INSPECT_READY] OK Highlight refreshed"))
        else
            PD.Debug(string.format("[INSPECT_READY] FAIL Highlight refresh error: %s", tostring(err)))
        end
    end

    -- Mark cooldown BY GUID (not name)
    PD.inspectCooldowns[guid] = time()
    PD.inspectFailureBackoff[guid] = nil

    -- Performance tracking
    local inspectTime = (debugprofilestop() - startTime) / 1000
    PD.perfStats.inspections = PD.perfStats.inspections + 1
    PD.perfStats.inspectionTime = PD.perfStats.inspectionTime + inspectTime

    PD.Debug("================================================================================")
    PD.Debug(string.format("[INSPECT_READY] OK INSPECTION COMPLETE: %s (iLvl %d, %s) [%.2fms]", name, avgIlvl, gearType, inspectTime * 1000))
    PD.Debug("================================================================================")

    -- Clear current inspection
    PD.currentInspect = nil
    if ClearInspectPlayer then
        pcall(ClearInspectPlayer)
    end

    -- No queue processing - ready for next immediate inspect
end

----------------------------------------------------------------------
-- Initialize (no-op for direct inspection system)
----------------------------------------------------------------------
function PD.InitInspectWorkers()
    PD.Debug("[INSPECT] Initialized DIRECT FIFO inspection system (NO QUEUES, NO COROUTINES)")
end

----------------------------------------------------------------------
-- Get gear data by name/GUID
----------------------------------------------------------------------
function PD.GetGearData(name, guid)
    if not PD.db or not PD.db.gearData then
        return nil
    end

    if guid and PD.db.gearData[guid] then
        return PD.db.gearData[guid]
    end

    if name and PD.db.gearData[name] then
        return PD.db.gearData[name]
    end

    return nil
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Inspect_Simple.lua") end end
