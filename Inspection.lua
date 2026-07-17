----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Inspection.lua — Gear inspection helpers.
----------------------------------------------------------------------

local _, NS = ...

local ipairs        = NS.ipairs
local str_format    = NS.str_format
local str_lower     = NS.str_lower
local str_find      = NS.str_find
local math_floor    = NS.math_floor
local time          = NS.time
local UnitExists    = NS.UnitExists
local UnitIsPlayer  = NS.UnitIsPlayer
local UnitName      = NS.UnitName
local NotifyInspect = NS.NotifyInspect
local GetInventoryItemLink = NS.GetInventoryItemLink
local GetItemInfo   = NS.GetItemInfo

-- NOTE: Do NOT cache GetTalentTabInfo / GetNumTalentTabs from NS at
-- file-load time.  In Classic Anniversary 1.15.x these globals may not
-- be available yet.  We resolve them from the global namespace at call
-- time inside ReadInspectSpec.
local GetTime = GetTime

----------------------------------------------------------------------
function NS.ReadInspectGear(unit)
    local totalIlvl, slotCount = 0, 0
    local sources = {}
    local tierCounts = { T4 = 0, T5 = 0, T6 = 0 }

    for _, slot in ipairs(NS.INSPECT_SLOTS) do
        local link = GetInventoryItemLink(unit, slot)
        if link then
            local ilvl
            if GetDetailedItemLevelInfo then
                ilvl = GetDetailedItemLevelInfo(link)
            end
            if not ilvl then
                local _, _, _, itemLevel = GetItemInfo(link)
                ilvl = itemLevel
            end
            if ilvl and ilvl > 0 then
                totalIlvl = totalIlvl + ilvl
                slotCount = slotCount + 1
            end

            local lowerLink = str_lower(link)
            if str_find(lowerLink, "gladiator", 1, true)
               or str_find(lowerLink, "merciless", 1, true)
               or str_find(lowerLink, "vengeful", 1, true)
               or str_find(lowerLink, "brutal", 1, true)
               or str_find(lowerLink, "deadly", 1, true)
               or str_find(lowerLink, "hateful", 1, true)
               or str_find(lowerLink, "savage", 1, true)
               or str_find(lowerLink, "wrathful", 1, true)
               or str_find(lowerLink, "relentless", 1, true)
               or str_find(lowerLink, "furious", 1, true) then
                sources["PvP"] = (sources["PvP"] or 0) + 1
            -- T6 Sets (Black Temple/Hyjal)
            elseif str_find(lowerLink, "lightbringer", 1, true)  -- Paladin T6
               or str_find(lowerLink, "absolution", 1, true)  -- Priest T6
               or str_find(lowerLink, "slayer's", 1, true)  -- Rogue T6
               or str_find(lowerLink, "thunderheart", 1, true)  -- Druid T6
               or str_find(lowerLink, "onslaught", 1, true)  -- Warrior T6
               or str_find(lowerLink, "gronnstalker", 1, true)  -- Hunter T6
               or str_find(lowerLink, "skyshatter", 1, true)  -- Shaman T6
               or str_find(lowerLink, "tempest", 1, true)  -- Mage T6
               or str_find(lowerLink, "sunwell", 1, true) then  -- Sunwell T6.5
                tierCounts.T6 = tierCounts.T6 + 1
            -- T5 Sets (SSC/TK)
            elseif str_find(lowerLink, "crystalforge", 1, true)  -- Paladin T5
               or str_find(lowerLink, "avatar", 1, true)  -- Priest T5
               or str_find(lowerLink, "nordrassil", 1, true)  -- Druid T5
               or str_find(lowerLink, "corruptor", 1, true)  -- Warlock T5
               or str_find(lowerLink, "destroyer", 1, true)  -- Warrior T5
               or str_find(lowerLink, "cataclysm", 1, true)  -- Shaman T5
               or str_find(lowerLink, "tirisfal", 1, true) then  -- Mage T5
                tierCounts.T5 = tierCounts.T5 + 1
            -- T4 Sets (Karazhan/Gruul/Mag)
            elseif str_find(lowerLink, "justicar", 1, true)  -- Paladin T4
               or str_find(lowerLink, "aldor", 1, true)  -- Priest T4
               or str_find(lowerLink, "deathmantle", 1, true)  -- Rogue T4
               or str_find(lowerLink, "incarnate", 1, true)  -- Druid T4
               or str_find(lowerLink, "malefic", 1, true)  -- Warlock T4
               or str_find(lowerLink, "warbringer", 1, true)  -- Warrior T4
               or str_find(lowerLink, "voidheart", 1, true)  -- Warlock T4 (alt name)
               or str_find(lowerLink, "rift stalker", 1, true)  -- Hunter T4
               or str_find(lowerLink, "cyclone", 1, true)  -- Shaman T4
               or str_find(lowerLink, "tidefury", 1, true)  -- Shaman T4 (alt name)
               or str_find(lowerLink, "magister's", 1, true) then  -- Mage T4
                tierCounts.T4 = tierCounts.T4 + 1
            end
        end
    end

    -- Determine highest tier with at least 2 pieces
    if tierCounts.T6 >= 2 then
        sources["T6"] = tierCounts.T6
    elseif tierCounts.T5 >= 2 then
        sources["T5"] = tierCounts.T5
    elseif tierCounts.T4 >= 2 then
        sources["T4"] = tierCounts.T4
    end

    if slotCount == 0 then return nil, nil end

    local avg = math_floor(totalIlvl / slotCount)
    local parts = {}
    for src, cnt in pairs(sources) do
        parts[#parts + 1] = str_format("%s(%d)", src, cnt)
    end
    local summary = #parts > 0 and table.concat(parts, " ") or "Mixed/Unknown"

    return avg, summary
end

----------------------------------------------------------------------
-- Read talent spec from inspect data.
-- Returns: specName, isHybrid, hybridDesc, trees
-- trees = { {name="Arms", pts=41}, {name="Fury", pts=20}, {name="Protection", pts=0} }
----------------------------------------------------------------------
function NS.ReadInspectSpec(inspectedClass)
    -- Resolve from globals at call time (Classic Anniversary 1.15.x).
    local GTT = GetTalentTabInfo
    if not GTT then
        if NS.DebugMsg then
            NS.DebugMsg("ReadInspectSpec: GetTalentTabInfo is nil — API not available")
        end
        return nil
    end
    -- Classic: GetNumTalentTabs() takes NO parameters.
    local GNT = GetNumTalentTabs
    local numTabs = (GNT and GNT()) or 3
    local trees = {}
    local totalPts = 0
    for i = 1, numTabs do
        -- GetTalentTabInfo(tab, isInspect, isPet) — true = inspected player
        local ok, tabName, _, pointsSpent = pcall(GTT, i, true, false)
        if ok and tabName then
            local pts = pointsSpent or 0
            trees[i] = { name = tabName, pts = pts }
            totalPts = totalPts + pts
        else
            trees[i] = { name = "Unknown", pts = 0 }
            if NS.DebugMsg then
                NS.DebugMsg("ReadInspectSpec: GetTalentTabInfo(" .. i .. ", true) FAILED")
            end
        end
    end
    -- If total points == 0, the inspect data wasn't actually loaded
    if totalPts == 0 then
        if NS.DebugMsg then
            NS.DebugMsg("ReadInspectSpec: all trees returned 0 points — inspect data not loaded")
        end
        return nil
    end

    -- Use hybrid-aware classification
    local specName, isHybrid, hybridDesc = NS.ClassifySpec(inspectedClass, trees)
    return specName, isHybrid, hybridDesc, trees
end

----------------------------------------------------------------------
-- Accessor for friendly spec data.
-- knownFriendlySpecs stores either a string (CLEU fallback) or a table
-- (inspect result with tree breakdown).  These helpers normalise access.
----------------------------------------------------------------------
function NS.GetFriendlySpec(name)
    local data = NS.knownFriendlySpecs[name]
    if not data then return nil end
    if type(data) == "string" then return data end
    if type(data) == "table" then return data.spec end
    return nil
end

function NS.GetFriendlySpecData(name)
    local data = NS.knownFriendlySpecs[name]
    if not data then return nil end
    if type(data) == "string" then return { spec = data, source = "cleu" } end
    return data
end

----------------------------------------------------------------------
function NS.TryInspectTarget()
    if not NS.db then return end
    local unit = "target"
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if NS.GetReaction(unit) ~= "hostile" then return end
    if not CheckInteractDistance(unit, 1) then return end

    local now = GetTime()
    if now - NS.INSPECT_COOLDOWN < 1.0 then return end

    local name = UnitName(unit)
    if not name then return end

    local info = NS.recentEnemies[name]
    if info and info.gearTime and (time() - info.gearTime) < 300 then return end

    NS.INSPECT_COOLDOWN = now
    NS.pendingInspect = name
    NS.pendingInspectType = "enemy"
    local _, eClass = UnitClass(unit)
    NS.pendingInspectClass = eClass
    NS.inspectExpiry  = now + 8
    NotifyInspect(unit)
end

----------------------------------------------------------------------
-- Resolve a GUID to a currently-valid unitId by scanning nameplates,
-- target, focus, party, and raid frames.  Handles nameplate recycling.
----------------------------------------------------------------------
local NAMEPLATE_UNITS = NS.NAMEPLATE_UNITS
local GetNumGroupMembers_local = GetNumGroupMembers

function NS.ResolveUnitByGUID(guid)
    if not guid then return nil end
    -- Nameplates (fastest, most common source for nearby players)
    for i = 1, 40 do
        local unit = NAMEPLATE_UNITS[i]
        if UnitExists(unit) and UnitGUID(unit) == guid then
            return unit
        end
    end
    -- Target / focus
    if UnitExists("target") and UnitGUID("target") == guid then return "target" end
    if UnitExists("focus")  and UnitGUID("focus")  == guid then return "focus"  end
    -- Party / raid
    local numGroup = GetNumGroupMembers_local() or 0
    if numGroup > 0 then
        local prefix = IsInRaid() and "raid" or "party"
        local cap = IsInRaid() and numGroup or (numGroup - 1)
        for i = 1, cap do
            local unit = prefix .. i
            if UnitExists(unit) and UnitGUID(unit) == guid then
                return unit
            end
        end
    end
    return nil
end

----------------------------------------------------------------------
-- Friendly inspection pipeline — optimised for speed.
--
-- Design: WoW only allows one NotifyInspect at a time.  We cannot
-- truly parallelise, but we eliminate every artificial delay:
--   • Zero cooldown after a successful INSPECT_READY (server is ready)
--   • 1.5 s timeout instead of 5 s (if no reply by then, move on)
--   • GUID-based unit re-resolution (handles nameplate recycling)
--   • Failed inspections re-queued at the back with a retry counter
--   • O(1) duplicate check via friendlyInspectSet
----------------------------------------------------------------------
local INSPECT_MIN_INTERVAL = 0.1   -- minimum seconds between NotifyInspect
local INSPECT_TIMEOUT      = 1.5   -- seconds before assuming inspect lost
local INSPECT_MAX_RETRIES  = 3     -- times to retry an out-of-range player
local INSPECT_EXPIRY       = 3.0   -- stale-data window

----------------------------------------------------------------------
-- Queue a friendly player for spec inspection
----------------------------------------------------------------------
function NS.QueueFriendlyInspect(unit)
    if not NS.db then return end
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if NS.IsEnemyPlayer and NS.IsEnemyPlayer(unit) then return end

    local name = UnitName(unit)
    if not name then return end

    -- Already know their spec this session
    if NS.GetFriendlySpec(name) then return end

    -- Already queued (O(1) lookup)
    if NS.friendlyInspectSet[name] then return end

    local _, qClass = UnitClass(unit)
    local guid = NS.UnitGUID(unit)
    NS.friendlyInspectQueue[#NS.friendlyInspectQueue + 1] = {
        unit = unit, name = name, guid = guid, class = qClass,
        retries = 0,
    }
    NS.friendlyInspectSet[name] = true
    NS.DrainFriendlyInspectQueue()
end

----------------------------------------------------------------------
-- Core pipeline: fire-and-advance as fast as the server allows.
-- @param immediate  If true, skip the inter-inspect cooldown (used
--                   right after the server responded via INSPECT_READY).
----------------------------------------------------------------------
function NS.DrainFriendlyInspectQueue(immediate)
    -- Abort if an inspection is already in flight
    if NS.friendlyInspectBusy then
        -- Safety: force-reset if the busy flag is stuck past expiry + 1s
        if NS.inspectExpiry and GetTime() > NS.inspectExpiry + 1 then
            NS.friendlyInspectBusy = false
            NS.pendingInspect = nil
            NS.pendingInspectType = nil
            NS.pendingInspectUnit = nil
            NS.pendingInspectClass = nil
            NS.pendingInspectGUID = nil
            pcall(ClearInspectPlayer)
        else
            return
        end
    end

    -- Don't stomp an enemy inspect (shared API resource)
    if NS.pendingInspect and NS.pendingInspectType == "enemy" then return end

    -- Pre-filter: strip entries that are already resolved or exhausted
    local idx = 1
    while idx <= #NS.friendlyInspectQueue do
        local q = NS.friendlyInspectQueue[idx]
        if NS.GetFriendlySpec(q.name) or q.retries >= INSPECT_MAX_RETRIES then
            NS.friendlyInspectSet[q.name] = nil
            table.remove(NS.friendlyInspectQueue, idx)
        else
            idx = idx + 1
        end
    end
    if #NS.friendlyInspectQueue == 0 then return end

    -- Honour minimum interval (skip when server just answered us)
    if not immediate then
        local now = GetTime()
        local elapsed = now - NS.INSPECT_COOLDOWN
        if elapsed < INSPECT_MIN_INTERVAL then
            C_Timer.After(INSPECT_MIN_INTERVAL - elapsed + 0.01,
                function() NS.DrainFriendlyInspectQueue() end)
            return
        end
    end

    -- Suppress "Target is too far away" UI spam once for the whole loop
    local oldHandler = UIErrorsFrame and UIErrorsFrame.AddMessage
    if UIErrorsFrame then UIErrorsFrame.AddMessage = function() end end

    -- Walk the queue, resolve units, fire the first viable inspect
    while #NS.friendlyInspectQueue > 0 do
        local q = NS.friendlyInspectQueue[1]

        -- Already resolved while waiting?
        if NS.GetFriendlySpec(q.name) then
            NS.friendlyInspectSet[q.name] = nil
            table.remove(NS.friendlyInspectQueue, 1)
        else
            -- Re-resolve unit token from GUID (handles nameplate recycling)
            local unit = q.unit
            if not UnitExists(unit) or UnitGUID(unit) ~= q.guid then
                unit = NS.ResolveUnitByGUID(q.guid)
                if unit then q.unit = unit end
            end

            local canDo = false
            if unit and UnitExists(unit) then
                -- Classic Anniversary: use CheckInteractDistance(unit, 1)
                -- where index 1 = inspect range (28 yd).  CanInspect may
                -- not exist in all Classic builds.
                if CanInspect then
                    local ok, result = pcall(CanInspect, unit)
                    canDo = ok and result
                elseif CheckInteractDistance then
                    local ok, result = pcall(CheckInteractDistance, unit, 1)
                    canDo = ok and result
                end
            end

            if canDo then
                -- Restore UI error handler before firing
                if UIErrorsFrame and oldHandler then UIErrorsFrame.AddMessage = oldHandler end

                local now = GetTime()
                NS.INSPECT_COOLDOWN    = now
                NS.pendingInspect      = q.name
                NS.pendingInspectType  = "friendly"
                NS.pendingInspectUnit  = q.unit
                NS.pendingInspectClass = q.class
                NS.pendingInspectGUID  = q.guid
                NS.inspectExpiry       = now + INSPECT_EXPIRY
                NS.friendlyInspectBusy = true

                local ok = pcall(NotifyInspect, unit)
                if ok then
                    -- Safety timer: force-advance if INSPECT_READY never fires
                    C_Timer.After(INSPECT_TIMEOUT, function()
                        if NS.friendlyInspectBusy and NS.pendingInspect == q.name then
                            if NS.DebugMsg then
                                NS.DebugMsg("Inspect TIMEOUT: " .. q.name
                                    .. " (retry " .. q.retries .. "/" .. INSPECT_MAX_RETRIES .. ")")
                            end
                            q.retries = q.retries + 1
                            NS.friendlyInspectBusy = false
                            NS.pendingInspect = nil
                            NS.pendingInspectType = nil
                            NS.pendingInspectUnit = nil
                            NS.pendingInspectClass = nil
                            NS.pendingInspectGUID = nil
                            pcall(ClearInspectPlayer)
                            -- Move to back of queue if retries remain
                            if q.retries < INSPECT_MAX_RETRIES then
                                table.remove(NS.friendlyInspectQueue, 1)
                                NS.friendlyInspectQueue[#NS.friendlyInspectQueue + 1] = q
                            else
                                NS.friendlyInspectSet[q.name] = nil
                                table.remove(NS.friendlyInspectQueue, 1)
                            end
                            -- Immediately try next (server timed out, no cooldown needed)
                            NS.DrainFriendlyInspectQueue(true)
                        end
                    end)
                    return  -- In flight; wait for INSPECT_READY or timeout
                else
                    -- pcall failed
                    NS.friendlyInspectBusy = false
                    NS.pendingInspect = nil
                    NS.pendingInspectClass = nil
                    NS.pendingInspectGUID = nil
                end
            else
                -- Can't inspect right now — push to back with a retry bump
                q.retries = q.retries + 1
                table.remove(NS.friendlyInspectQueue, 1)
                if q.retries < INSPECT_MAX_RETRIES then
                    NS.friendlyInspectQueue[#NS.friendlyInspectQueue + 1] = q
                else
                    NS.friendlyInspectSet[q.name] = nil
                end
                -- Don't spin the whole queue in one frame; schedule next tick
                if #NS.friendlyInspectQueue > 0 then
                    if UIErrorsFrame and oldHandler then UIErrorsFrame.AddMessage = oldHandler end
                    C_Timer.After(0.05, function() NS.DrainFriendlyInspectQueue() end)
                    return
                end
            end
        end
    end

    -- Restore UI error handler if we exited the loop without firing
    if UIErrorsFrame and oldHandler then UIErrorsFrame.AddMessage = oldHandler end
end

-- Backward-compat alias so any existing callers still work
NS.ProcessFriendlyInspectQueue = NS.DrainFriendlyInspectQueue

----------------------------------------------------------------------
-- INSPECT_READY handler — processes talent/gear data and immediately
-- advances the queue with zero delay (server just responded).
----------------------------------------------------------------------
function NS.OnInspectReady(inspectGUID)
    if not NS.pendingInspect then return end

    local now = GetTime()

    -- Reject stale data
    if NS.inspectExpiry and now > NS.inspectExpiry then
        NS.pendingInspect = nil
        NS.pendingInspectType = nil
        NS.pendingInspectUnit = nil
        NS.pendingInspectClass = nil
        NS.pendingInspectGUID = nil
        NS.friendlyInspectBusy = false
        pcall(ClearInspectPlayer)
        NS.DrainFriendlyInspectQueue(true)
        return
    end

    -- Validate GUID when available (Classic Anniversary passes it)
    if inspectGUID and NS.pendingInspectGUID
       and inspectGUID ~= NS.pendingInspectGUID then
        return  -- This response is for a different player; ignore
    end

    local inspType  = NS.pendingInspectType or "enemy"
    local name      = NS.pendingInspect
    local inspClass = NS.pendingInspectClass
    local unit

    if inspType == "friendly" then
        unit = NS.pendingInspectUnit
        if not inspClass and unit then
            local nameOk, uName = pcall(UnitName, unit)
            if nameOk and uName == name then
                local cOk, _, cls = pcall(UnitClass, unit)
                if cOk then inspClass = cls end
            end
        end
    else
        unit = "target"
        local nameOk, uName = pcall(UnitName, unit)
        if not nameOk or uName ~= name then
            unit = nil
        end
        if not inspClass and unit then
            local cOk, _, cls = pcall(UnitClass, unit)
            if cOk and cls then inspClass = cls end
        end
    end

    local spec, isHybrid, hybridDesc, trees = NS.ReadInspectSpec(inspClass)

    -- Build tree summary: "Arms(41)/Fury(20)/Prot(0)"
    local treeSummary = ""
    if trees then
        local parts = {}
        for _, t in ipairs(trees) do
            parts[#parts + 1] = t.name .. "(" .. t.pts .. ")"
        end
        treeSummary = table.concat(parts, "/")
    end

    if NS.DebugMsg then
        NS.DebugMsg("INSPECT_READY: type=" .. inspType .. " name=" .. (name or "?")
            .. " spec=" .. (spec or "nil") .. " hybrid=" .. tostring(isHybrid)
            .. " trees=" .. treeSummary)
    end

    if inspType == "enemy" then
        local avgIlvl, gearSummary
        if unit then
            avgIlvl, gearSummary = NS.ReadInspectGear(unit)
        end
        local info = NS.recentEnemies[name]
        if info then
            if avgIlvl then
                info.avgIlvl     = avgIlvl
                info.gearSummary = gearSummary
                info.gearTime    = time()
            end
            if spec then
                info.spec        = spec
                info.isHybrid    = isHybrid
                info.hybridDesc  = hybridDesc
                info.treeSummary = treeSummary
            end
        end
        if spec and NS.db and NS.db.knownPlayers then
            local kp = NS.db.knownPlayers[name]
            if not kp then kp = {}; NS.db.knownPlayers[name] = kp end
            kp.spec        = spec
            kp.isHybrid    = isHybrid
            kp.treeSummary = treeSummary
        end
        if NS.DebugMsg then
            NS.DebugMsg("ENEMY SPEC (Inspect): " .. name .. " = " .. (spec or "NONE")
                .. (isHybrid and " [HYBRID: " .. (hybridDesc or "") .. "]" or "")
                .. " iLvl=" .. tostring(avgIlvl or "?")
                .. " gear=" .. (gearSummary or "?"))
        end
    else
        -- Friendly player: store spec with full tree breakdown
        if spec then
            NS.knownFriendlySpecs[name] = {
                spec        = spec,
                isHybrid    = isHybrid,
                hybridDesc  = hybridDesc,
                treeSummary = treeSummary,
                trees       = trees,
                source      = "inspect",
            }
            -- Remove from queue tracking
            NS.friendlyInspectSet[name] = nil
            for i = #NS.friendlyInspectQueue, 1, -1 do
                if NS.friendlyInspectQueue[i].name == name then
                    table.remove(NS.friendlyInspectQueue, i)
                    break
                end
            end
            if NS.DebugMsg then
                NS.DebugMsg("FRIENDLY SPEC (Inspect): " .. name .. " = " .. spec
                    .. (isHybrid and " [HYBRID: " .. (hybridDesc or "") .. "]" or "")
                    .. " trees=" .. treeSummary)
            end
        else
            if NS.DebugMsg then
                NS.DebugMsg("FRIENDLY SPEC (Inspect): " .. name .. " = FAILED (no talent data)")
            end
        end
    end

    -- Clear state
    NS.pendingInspect      = nil
    NS.pendingInspectType  = nil
    NS.pendingInspectUnit  = nil
    NS.pendingInspectClass = nil
    NS.pendingInspectGUID  = nil
    NS.friendlyInspectBusy = false
    pcall(ClearInspectPlayer)

    -- Immediately advance — zero delay since server just responded
    NS.DrainFriendlyInspectQueue(true)
end
