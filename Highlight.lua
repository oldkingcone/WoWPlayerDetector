----------------------------------------------------------------------
-- PlayerDetector v4.0 - Highlight
-- Nameplate highlighting and class/spec text display
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Highlight.lua!") end

local TRAIL_MAX_SEGMENTS = 8
local TRAIL_INTERVAL = 0.12
local TRAIL_DURATION = 1.2
local TRAIL_MIN_MOVE = 4
local TARGET_LOCATOR_RADIUS = 120
local UnitFacingFn = rawget(_G, "UnitFacing")

local function CalcAngle(dx, dy)
    if math.atan2 then
        return math.atan2(dy, dx)
    end
    if dx == 0 then
        if dy > 0 then return math.pi / 2 end
        if dy < 0 then return -math.pi / 2 end
        return 0
    end
    local angle = math.atan(dy / dx)
    if dx < 0 then
        angle = angle + math.pi
    end
    return angle
end

local function SetTextureRotationSafe(tex, angle)
    if not tex then return end
    if tex.SetRotation then
        tex:SetRotation(angle)
    end
end

local function GetFrameCenterSafe(frame)
    if not frame then return nil, nil end
    if frame.IsForbidden and frame:IsForbidden() then
        return nil, nil
    end

    local ok, x, y = pcall(frame.GetCenter, frame)
    if not ok then
        return nil, nil
    end
    return x, y
end

local function HideTrailSegment(segment)
    if not segment then return end
    segment:Hide()
    segment:ClearAllPoints()
end

local function EnsureTrailStorage(frame)
    if not frame._trailSegments then frame._trailSegments = {} end
    if not frame._trailPool then frame._trailPool = {} end
    if not frame._trailAges then frame._trailAges = {} end
end

local function AcquireTrailSegment(frame)
    EnsureTrailStorage(frame)

    local segment = table.remove(frame._trailPool)
    if segment then
        segment:Show()
        return segment
    end

    segment = frame:CreateTexture(nil, "OVERLAY")
    segment:SetTexture("Interface\\Buttons\\WHITE8X8")
    segment:SetBlendMode("ADD")
    segment:SetSize(10, 10)
    segment:Show()
    return segment
end

local function ReleaseTrailSegment(frame, index)
    local segment = frame._trailSegments and frame._trailSegments[index]
    if not segment then return end
    if frame._trailAges then
        frame._trailAges[segment] = nil
    end
    HideTrailSegment(segment)
    table.remove(frame._trailSegments, index)
    table.insert(frame._trailPool, segment)
end

local function ClearTrail(frame)
    if not frame then return end
    if frame._trailTicker then
        frame._trailTicker:Cancel()
        frame._trailTicker = nil
    end

    if not frame._trailSegments then return end
    for i = #frame._trailSegments, 1, -1 do
        local segment = frame._trailSegments[i]
        if frame._trailAges then
            frame._trailAges[segment] = nil
        end
        HideTrailSegment(segment)
        table.remove(frame._trailSegments, i)
        frame._trailPool = frame._trailPool or {}
        table.insert(frame._trailPool, segment)
    end
end

local function StartTrail(frame, unit)
    if not frame then return end
    if frame._trailTicker then return end
    if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then return end

    EnsureTrailStorage(frame)
    frame._trailUnit = unit
    frame._lastWorldX = nil
    frame._lastWorldY = nil

    frame._trailTicker = C_Timer.NewTicker(TRAIL_INTERVAL, function()
        if not frame:IsShown() then
            ClearTrail(frame)
            return
        end

        if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then
            ClearTrail(frame)
            return
        end

        local trailUnit = frame._trailUnit
        if not trailUnit or not UnitExists(trailUnit) then
            return
        end

        local wx, wy = UnitPosition(trailUnit)
        local facing = UnitFacingFn and UnitFacingFn(trailUnit)
        local shouldSpawn = false
        local dirX, dirY = 0, -1

        if wx and wy then
            if frame._lastWorldX and frame._lastWorldY then
                local dx = wx - frame._lastWorldX
                local dy = wy - frame._lastWorldY
                local distSq = (dx * dx) + (dy * dy)
                shouldSpawn = distSq > 0.0004
                if shouldSpawn then
                    local dist = math.sqrt(distSq)
                    dirX = dx / dist
                    dirY = dy / dist
                end
            end
            frame._lastWorldX = wx
            frame._lastWorldY = wy
        end

        if (not shouldSpawn) and facing then
            local speed = GetUnitSpeed and GetUnitSpeed(trailUnit) or 0
            if speed and speed > 0.1 then
                shouldSpawn = true
                dirX = math.cos(facing)
                dirY = math.sin(facing)
            end
        end

        if shouldSpawn then
            local seg = AcquireTrailSegment(frame)
            local c = frame._trailColor or {1, 0.2, 0.2}
            seg:SetVertexColor(c[1], c[2], c[3], 0.38)
            seg:ClearAllPoints()
            seg:SetPoint("CENTER", frame, "CENTER", -dirX * 14, -dirY * 14)
            frame._trailAges[seg] = 0
            table.insert(frame._trailSegments, seg)

            while #frame._trailSegments > TRAIL_MAX_SEGMENTS do
                ReleaseTrailSegment(frame, 1)
            end
        end

        for i = #frame._trailSegments, 1, -1 do
            local seg = frame._trailSegments[i]
            if seg then
                local age = (frame._trailAges[seg] or 0) + TRAIL_INTERVAL
                frame._trailAges[seg] = age
                local progress = age / TRAIL_DURATION
                if progress >= 1 then
                    ReleaseTrailSegment(frame, i)
                else
                    local c = frame._trailColor or {1, 0.2, 0.2}
                    seg:SetVertexColor(c[1], c[2], c[3], 0.38 * (1 - progress))
                    seg:SetScale(1 + (0.35 * progress))
                end
            end
        end
    end)
end

local function UpdateFacingIndicator(frame, unit)
    if not frame or not frame._facingArrow then return end
    if not unit or not UnitExists(unit) then
        frame._facingArrow:Hide()
        return
    end

    local isCurrentTarget = UnitIsUnit and UnitIsUnit(unit, "target")
    if not isCurrentTarget then
        frame._facingArrow:Hide()
        return
    end

    local facing = UnitFacingFn and UnitFacingFn(unit)
    if not facing then
        frame._facingArrow:Hide()
        return
    end

    frame._facingArrow:Show()
    -- Arrow texture points to the right at zero rotation.
    SetTextureRotationSafe(frame._facingArrow, facing)
end

local function UpdateTargetLocator(frame, unit, enemyName)
    if not frame or not frame._targetLocatorArrow or not frame._targetingYouText then return end
    if not unit or not UnitExists(unit) then
        frame._targetLocatorArrow:Hide()
        frame._targetingYouText:Hide()
        return
    end

    local isTargetingPlayer = UnitExists(unit .. "target") and UnitIsUnit(unit .. "target", "player")
    if not isTargetingPlayer then
        frame._targetLocatorArrow:Hide()
        frame._targetingYouText:Hide()
        return
    end

    local ex, ey = GetFrameCenterSafe(frame)
    local cx, cy = UIParent:GetCenter()
    if not ex or not ey or not cx or not cy then
        frame._targetLocatorArrow:Hide()
        frame._targetingYouText:Hide()
        return
    end

    local dx = ex - cx
    local dy = ey - cy
    local dist = math.sqrt((dx * dx) + (dy * dy))
    if dist < 1 then
        dist = 1
    end

    local nx = dx / dist
    local ny = dy / dist
    local arrowX = cx + (nx * TARGET_LOCATOR_RADIUS)
    local arrowY = cy + (ny * TARGET_LOCATOR_RADIUS)
    local angle = CalcAngle(dx, dy)

    frame._targetLocatorArrow:ClearAllPoints()
    frame._targetLocatorArrow:SetPoint("CENTER", UIParent, "BOTTOMLEFT", arrowX, arrowY)
    SetTextureRotationSafe(frame._targetLocatorArrow, angle)
    frame._targetLocatorArrow:Show()

    frame._targetingYouText:SetText("TARGETING YOU: " .. (enemyName or "Enemy"))
    frame._targetingYouText:ClearAllPoints()
    frame._targetingYouText:SetPoint("BOTTOM", frame._targetLocatorArrow, "TOP", 0, 4)
    frame._targetingYouText:Show()

    local pulse = 0.65 + (0.35 * math.abs(math.sin(GetTime() * 4)))
    frame._targetLocatorArrow:SetAlpha(pulse)
    frame._targetingYouText:SetAlpha(pulse)
end

----------------------------------------------------------------------
-- Coroutine-based highlight data updater (parallel worker)
-- OPTIMIZED: Batch processing, early exit, zombie prevention
----------------------------------------------------------------------
local function HighlightDataUpdater(workerId)
    local cyclesWithoutWork = 0
    local MAX_IDLE_CYCLES = 50

    while true do
        local totalWorkers = PD.MAX_HIGHLIGHT_WORKERS or 12
        local workDone = false

        -- First pass: Sync data from database to GUID-indexed player tables (partitioned by worker)
        -- OPTIMIZED: Only process if db exists and has data
        if PD.db and PD.db.gearData and next(PD.db.gearData) then
            local count = 0
            local syncedCount = 0
            for gearKey, gearData in pairs(PD.db.gearData) do
                -- Partition work across worker pool
                count = count + 1
                if (count % totalWorkers) == (workerId - 1) then
                    -- Gear cache is GUID-keyed in current builds; keep name fallback for legacy data
                    local guid = nil
                    if PD.playersByGUID[gearKey] then
                        guid = gearKey
                    else
                        guid = PD.guidByName[gearKey]
                    end
                    if guid then
                        local playerData = PD.playersByGUID[guid]
                        if playerData then
                            -- Sync spec from gear data if changed
                            if gearData.spec and playerData.spec ~= gearData.spec then
                                playerData.spec = gearData.spec
                                playerData.specDetectedAt = gearData.inspectedAt or time()
                                syncedCount = syncedCount + 1
                                workDone = true
                            end

                            -- Sync gear info
                            if gearData.avgIlvl and playerData.avgIlvl ~= gearData.avgIlvl then
                                playerData.avgIlvl = gearData.avgIlvl
                                playerData.gearScore = gearData.totalScore
                                playerData.gearType = gearData.gearType
                                workDone = true
                            end
                        end
                    end
                    coroutine.yield()
                end
            end
        end

        -- Second pass: Refresh active highlights using GUID-based lookups (partitioned by worker)
        -- OPTIMIZED: Only process if there are active highlights
        if PD.highlightsByGUID and next(PD.highlightsByGUID) then
            local count = 0
            local refreshedCount = 0
            for guid, nameplate in pairs(PD.highlightsByGUID) do
                count = count + 1
                if (count % totalWorkers) == (workerId - 1) then
                    local frame = PD.highlightFrames[nameplate]
                    if frame and frame:IsShown() then
                        -- Find the unit for this nameplate
                        for i = 1, 40 do
                            local unit = "nameplate" .. i
                            if UnitExists(unit) and UnitGUID(unit) == guid then
                                -- Refresh highlight with latest data from database
                                PD.ShowHighlight(unit)
                                refreshedCount = refreshedCount + 1
                                -- workDone = true -- Don't count refresh as "work" to avoid keeping worker awake for just refreshes
                                break
                            end
                        end
                    end
                    -- Yield after each check to prevent blocking
                    coroutine.yield()
                end
            end
        end

        -- Zombie prevention: Pause if idle for too long
        if not workDone then
            cyclesWithoutWork = cyclesWithoutWork + 1
            if cyclesWithoutWork >= MAX_IDLE_CYCLES then
                PD.Debug("[HL Worker " .. workerId .. "] Idle for " .. MAX_IDLE_CYCLES .. " cycles - pausing briefly")
                cyclesWithoutWork = 0
            end
        else
            cyclesWithoutWork = 0
        end

        -- Yield after full cycle before starting again
        coroutine.yield()
    end
end

----------------------------------------------------------------------
-- Initialize highlight updater pool (20 workers)
----------------------------------------------------------------------
function PD.InitHighlightUpdaters()
    local workerCount = PD.MAX_HIGHLIGHT_WORKERS or 12
    for i = 1, workerCount do
        PD.highlightUpdaterCoroutines[i] = coroutine.create(function()
            HighlightDataUpdater(i)
        end)
    end
    PD.Debug("Initialized " .. workerCount .. " highlight updater workers")
end

----------------------------------------------------------------------
-- Resume the highlight updaters (called periodically - 40 parallel workers)
-- OPTIMIZED: Batch resume with error handling, dead worker tracking, performance mode
----------------------------------------------------------------------
function PD.UpdateHighlights()
    local startTime = debugprofilestop()

    -- Performance mode: Reduce worker count
    local workerCap = PD.MAX_HIGHLIGHT_WORKERS or 12
    local workerCount = workerCap
    if PD.db and PD.db.settings and PD.db.settings.performanceMode then
        workerCount = math.max(4, math.floor(workerCap / 2))
    end

    -- Scale workers by active highlights to reduce idle overhead
    local activeHighlights = 0
    if PD.highlightsByGUID then
        for _ in pairs(PD.highlightsByGUID) do
            activeHighlights = activeHighlights + 1
        end
    end
    if activeHighlights > 0 then
        workerCount = math.min(workerCount, math.max(2, math.ceil(activeHighlights / 4)))
    elseif not (PD.db and PD.db.gearData and next(PD.db.gearData)) then
        return
    else
        workerCount = 2
    end

    -- Initialize workers if not done yet
    if #PD.highlightUpdaterCoroutines == 0 then
        PD.InitHighlightUpdaters()
    end

    local deadWorkers = 0
    local resumeErrors = 0

    -- Resume workers in parallel - OPTIMIZED
    for i = 1, workerCount do
        local co = PD.highlightUpdaterCoroutines[i]
        if co then
            local status = coroutine.status(co)
            if status == "dead" then
                -- Recreate dead worker (zombie recovery)
                PD.Debug("[RECOVERY] Highlight worker " .. i .. " died - recreating")
                PD.highlightUpdaterCoroutines[i] = coroutine.create(function()
                    HighlightDataUpdater(i)
                end)
                co = PD.highlightUpdaterCoroutines[i]
                deadWorkers = deadWorkers + 1
            end

            if coroutine.status(co) == "suspended" then
                local ok, err = pcall(coroutine.resume, co)
                if not ok then
                    PD.Debug("[ERROR] Failed to resume highlight worker " .. i .. ": " .. tostring(err))
                    resumeErrors = resumeErrors + 1
                end
            end
        end
    end

    -- System health check
    if deadWorkers > 5 then
        PD.Debug("[WARNING] " .. deadWorkers .. " dead highlight workers recovered")
    end
    if resumeErrors > 0 then
        PD.Debug("[WARNING] " .. resumeErrors .. " highlight workers failed to resume")
    end

    -- Performance tracking
    local updateTime = (debugprofilestop() - startTime) / 1000
    PD.perfStats.highlightUpdates = PD.perfStats.highlightUpdates + 1
    PD.perfStats.highlightTime = PD.perfStats.highlightTime + updateTime
end

----------------------------------------------------------------------
-- Create or Update Class/Spec Text on Nameplate
----------------------------------------------------------------------
function PD.UpdateNameplateText(unit, isEnemy)
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then return end

    local name = UnitName(unit)
    if not name then return end
    local guid = UnitGUID(unit)

    -- Hide text in excluded zones (but still allow data collection)
    if PD.IsInExcludedZone() then
        PD.HideNameplateText(unit)
        return
    end

    -- Get player data
    local playerData = guid and PD.playersByGUID[guid]
    if not playerData then
        playerData = isEnemy and PD.recentEnemies[name] or PD.friendlyPlayers[name]
    end
    if not playerData then return end

    -- Get or create text frames
    local textFrames = PD.nameplateTextFrames[nameplate]
    if not textFrames then
        -- Create container frame
        local container = CreateFrame("Frame", nil, nameplate)
        container:SetFrameStrata("MEDIUM")
        container:SetFrameLevel(10)
        container:SetPoint("BOTTOM", nameplate, "TOP", 0, 5)
        container:SetWidth(150)
        container:SetHeight(30)

        -- Class text
        local classText = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        classText:SetPoint("TOP", container, "TOP", 0, 0)
        classText:SetJustifyH("CENTER")

        -- Spec text
        local specText = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        specText:SetPoint("TOP", classText, "BOTTOM", 0, -2)
        specText:SetJustifyH("CENTER")

        textFrames = {
            container = container,
            classText = classText,
            specText = specText
        }
        PD.nameplateTextFrames[nameplate] = textFrames
    end

    -- Update text content
    if playerData.class and playerData.class ~= "UNKNOWN" then
        local classColor = PD.GetClassColor(playerData.class)
        textFrames.classText:SetText(classColor .. (playerData.class or "") .. "|r")
    else
        textFrames.classText:SetText("")
    end

    if playerData.spec and playerData.spec ~= "Unknown" then
        textFrames.specText:SetText("|cffFFFFFF" .. playerData.spec .. "|r")
    else
        textFrames.specText:SetText("")
    end

    textFrames.container:Show()
end

----------------------------------------------------------------------
-- Hide Nameplate Text
----------------------------------------------------------------------
function PD.HideNameplateText(unit)
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then return end

    local textFrames = PD.nameplateTextFrames[nameplate]
    if textFrames then
        textFrames.container:Hide()
    end
end

----------------------------------------------------------------------
-- Show highlight box below nameplate (ENHANCED VERSION)
-- OPTIMIZED: Early exits, frame pooling, reduced API calls
----------------------------------------------------------------------
function PD.ShowHighlight(unit)
    -- Early exit checks (cheapest first)
    if not unit then return end

    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then
        return
    end

    -- ONLY show boxes for enemy players that pass current zone filters.
    local allowHighlight, gateReason
    if PD.ShouldHighlightEnemyUnit then
        allowHighlight, gateReason = PD.ShouldHighlightEnemyUnit(unit)
    else
        allowHighlight, gateReason = true, "no_gate_function"
    end
    if not allowHighlight then
        if PD.debugMode then
            PD.Debug("ShowHighlight BLOCKED: " .. tostring(UnitName(unit) or unit) .. " | reason=" .. tostring(gateReason or "unknown"))
        end
        PD.HideHighlight(unit)
        return
    end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then
        PD.Debug("No nameplate found for unit: " .. tostring(unit))
        return
    end

    local name = UnitName(unit)
    local guid = UnitGUID(unit)
    PD.Debug("ShowHighlight called for: " .. tostring(name) .. " (GUID: " .. tostring(guid) .. ")")

    if not guid then
        PD.Debug("No GUID available for unit")
        return
    end

    -- Get player data via GUID (primary lookup)
    -- If no data exists yet, create minimal entry so highlight can be shown
    local playerData = PD.playersByGUID[guid]
    if not playerData then
        PD.Debug("No player data found for GUID: " .. guid .. " - creating minimal entry")
        local _, class = UnitClass(unit)
        local level = PD.DisplayLevel(unit)
        local _, race = UnitRace(unit)
        PD.RecordEnemy(name, guid, class, level, race)
        playerData = PD.playersByGUID[guid]
        if not playerData then
            PD.Debug("ERROR: Failed to create player data for GUID: " .. guid)
            return
        end
    elseif not playerData.class or playerData.class == "UNKNOWN" then
        -- Ensure class is populated if it was missing
        local _, class = UnitClass(unit)
        if class then
            playerData.class = class
            PD.Debug("Updated missing class for " .. name .. ": " .. class)
        end
    end

    local normalizedGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid

    -- Clutter control: when we have an enemy targeted, only show boxes for
    -- that target or enemies currently targeting us.
    local hasEnemyTarget = UnitExists("target") and UnitIsPlayer("target") and PD.IsEnemyPlayer("target")
    local currentTargetGUID = hasEnemyTarget and UnitGUID("target") or nil
    local isCurrentTarget = currentTargetGUID and (guid == currentTargetGUID)
    local isTargetingPlayer = UnitExists(unit .. "target") and UnitIsUnit(unit .. "target", "player")

    if hasEnemyTarget and (not isCurrentTarget) and (not isTargetingPlayer) then
        local existing = PD.highlightFrames[nameplate]
        if existing then
            ClearTrail(existing)
            if existing._targetLocatorArrow then existing._targetLocatorArrow:Hide() end
            if existing._targetingYouText then existing._targetingYouText:Hide() end
            if existing._facingArrow then existing._facingArrow:Hide() end
            existing:Hide()
        end
        if guid and PD.highlightsByGUID then
            PD.highlightsByGUID[guid] = nil
        end
        return
    end

    -- Check if this is a priority target (ganker/killer)
    local isPriority = false
    local pvpRecord = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
    if pvpRecord and pvpRecord.killedUs and pvpRecord.killedUs > 0 then
        isPriority = true
    end

    -- Check if this is a toxic player (griefer)
    local isToxic = false
    local toxicRecord = nil
    if PD.db and PD.db.toxicPlayers then
        toxicRecord = PD.db.toxicPlayers[normalizedGuid] or PD.db.toxicPlayers[name]
        if toxicRecord and toxicRecord.count and toxicRecord.count > 0 then
            isToxic = true
        end
    end

    -- Get threat/spec info
    local threatScore, threatLabel = nil, nil
    local isStealthed = false
    local partiallyVisible = false

    if playerData.class and PD.GetThreatScore then
        local ok, score, label = pcall(PD.GetThreatScore, playerData.class, playerData.spec, name, playerData.level)
        if ok then
            threatScore, threatLabel = score, label
        else
            threatScore, threatLabel = nil, nil
        end
        isStealthed = playerData.isStealthed or false
    end

    -- Check if partially visible stealth
    local stealthEntry = PD.stealthedEnemies[guid] or PD.stealthedEnemies[name]
    if stealthEntry then
        partiallyVisible = stealthEntry.partiallyVisible or false
    end

    -- Get race-specific dimensions for box sizing
    local race = playerData.race or "Unknown"
    local boxWidth, boxHeight = PD.GetRaceDimensions(race)

    local frame = PD.highlightFrames[nameplate]
    if not frame then
        -- ================================================================
        -- MAIN FRAME - RED BOX positioned BELOW nameplate, CENTERED
        -- ================================================================
        frame = CreateFrame("Frame", nil, nameplate)
        frame:SetFrameStrata("BACKGROUND")
        frame:SetFrameLevel(10)  -- Higher level to ensure visibility
        frame:SetPoint("TOP", nameplate, "BOTTOM", 0, -5)  -- CENTERED below nameplate, 5px gap
        frame:SetWidth(boxWidth)
        frame:SetHeight(boxHeight)

        -- ================================================================
        -- RED BOX FILL (Removed to match request - no fill)
        -- ================================================================
        local fill = frame:CreateTexture(nil, "BACKGROUND")
        fill:SetColorTexture(1, 0, 0, 0)  -- Alpha set to 0 (no fill)
        fill:SetAllPoints(frame)
        frame._fill = fill

        -- ================================================================
        -- RED BOX BORDERS
        -- ================================================================
        local borderSize = PD.GetBorderWidth()

        local top = frame:CreateTexture(nil, "ARTWORK")
        top:SetHeight(borderSize)
        top:SetColorTexture(1, 0, 0, 1)  -- Red border
        top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)

        local bottom = frame:CreateTexture(nil, "ARTWORK")
        bottom:SetHeight(borderSize)
        bottom:SetColorTexture(1, 0, 0, 1)  -- Red border
        bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

        local left = frame:CreateTexture(nil, "ARTWORK")
        left:SetWidth(borderSize)
        left:SetColorTexture(1, 0, 0, 1)  -- Red border
        left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)

        local right = frame:CreateTexture(nil, "ARTWORK")
        right:SetWidth(borderSize)
        right:SetColorTexture(1, 0, 0, 1)  -- Red border
        right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)

        frame._borders = { top, bottom, left, right }
        frame._borderSize = borderSize

        -- ================================================================
        -- INFO BOX (Left side - to the left of the red box)
        -- ================================================================
        local infoBox = CreateFrame("Frame", nil, frame)
        infoBox:SetPoint("TOPRIGHT", frame, "TOPLEFT", -5, 0)  -- 5px gap from red box, aligned to top
        -- Initial size - will be adjusted dynamically after text is populated
        infoBox:SetWidth(100)  -- Starting width, will auto-adjust
        infoBox:SetHeight(98)  -- Height for iLvl/quality/gear/threat/pvp/friendly-engage lines
        infoBox:SetFrameLevel(frame:GetFrameLevel() + 1)

        -- Info box background (SEMI-TRANSPARENT - visible but not overwhelming)
        local infoBoxBg = infoBox:CreateTexture(nil, "BACKGROUND")
        infoBoxBg:SetColorTexture(0, 0, 0, 0.6)  -- 60% opacity instead of 85%
        infoBoxBg:SetAllPoints(infoBox)

        -- Info box border (threat-colored)
        local infoBoxBorderTop = infoBox:CreateTexture(nil, "BORDER")
        infoBoxBorderTop:SetHeight(2)
        infoBoxBorderTop:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 0, 2)
        infoBoxBorderTop:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", 0, 2)

        local infoBoxBorderBottom = infoBox:CreateTexture(nil, "BORDER")
        infoBoxBorderBottom:SetHeight(2)
        infoBoxBorderBottom:SetPoint("BOTTOMLEFT", infoBox, "BOTTOMLEFT", 0, -2)
        infoBoxBorderBottom:SetPoint("BOTTOMRIGHT", infoBox, "BOTTOMRIGHT", 0, -2)

        local infoBoxBorderLeft = infoBox:CreateTexture(nil, "BORDER")
        infoBoxBorderLeft:SetWidth(2)
        infoBoxBorderLeft:SetPoint("TOPLEFT", infoBox, "TOPLEFT", -2, 0)
        infoBoxBorderLeft:SetPoint("BOTTOMLEFT", infoBox, "BOTTOMLEFT", -2, 0)

        local infoBoxBorderRight = infoBox:CreateTexture(nil, "BORDER")
        infoBoxBorderRight:SetWidth(2)
        infoBoxBorderRight:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", 2, 0)
        infoBoxBorderRight:SetPoint("BOTTOMRIGHT", infoBox, "BOTTOMRIGHT", 2, 0)

        frame._infoBox = infoBox
        frame._infoBoxBg = infoBoxBg
        frame._infoBoxBorders = {infoBoxBorderTop, infoBoxBorderBottom, infoBoxBorderLeft, infoBoxBorderRight}

        -- ================================================================
        -- INFO BOX CONTENT - All text inside the info box
        -- Use fixed single-line rows to prevent overlap when text gets long.
        -- ================================================================
        local yOffset = -6  -- Compact top padding
        local lineGapLarge = 14
        local lineGapSmall = 12

        -- LINE 1: Average Item Level (BRIGHT and prominent)
        local ilvlText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        ilvlText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        ilvlText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        ilvlText:SetJustifyH("LEFT")
        ilvlText:SetWordWrap(false)
        ilvlText:SetNonSpaceWrap(false)
        ilvlText:SetMaxLines(1)
        ilvlText:SetTextColor(1, 1, 0, 1)  -- Bright yellow - highly visible
        ilvlText:SetShadowOffset(1, -1)
        ilvlText:SetShadowColor(0, 0, 0, 1)
        yOffset = yOffset - lineGapLarge

        -- LINE 2: Quality Breakdown (Epic/Legendary/etc)
        local qualityText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        qualityText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        qualityText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        qualityText:SetJustifyH("LEFT")
        qualityText:SetWordWrap(false)
        qualityText:SetNonSpaceWrap(false)
        qualityText:SetMaxLines(1)
        qualityText:SetTextColor(1, 1, 1, 1)  -- Pure white - easily readable
        qualityText:SetShadowOffset(1, -1)
        qualityText:SetShadowColor(0, 0, 0, 1)
        yOffset = yOffset - lineGapSmall

        -- LINE 3: Gear Type (T6, S4, Mix, etc)
        local gearTypeText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        gearTypeText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        gearTypeText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        gearTypeText:SetJustifyH("LEFT")
        gearTypeText:SetWordWrap(false)
        gearTypeText:SetNonSpaceWrap(false)
        gearTypeText:SetMaxLines(1)
        gearTypeText:SetTextColor(0.4, 1, 0.4, 1)  -- Bright green - highly visible
        gearTypeText:SetShadowOffset(1, -1)
        gearTypeText:SetShadowColor(0, 0, 0, 1)
        yOffset = yOffset - lineGapLarge

        -- LINE 4: Threat Score (compact placement)
        local threatText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        threatText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        threatText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        threatText:SetJustifyH("LEFT")
        threatText:SetWordWrap(false)
        threatText:SetNonSpaceWrap(false)
        threatText:SetMaxLines(1)
        threatText:SetShadowOffset(1, -1)
        threatText:SetShadowColor(0, 0, 0, 1)
        yOffset = yOffset - lineGapSmall

        -- LINE 5: PvP Record (per enemy GUID)
        local pvpText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        pvpText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        pvpText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        pvpText:SetJustifyH("LEFT")
        pvpText:SetWordWrap(false)
        pvpText:SetNonSpaceWrap(false)
        pvpText:SetMaxLines(1)
        pvpText:SetTextColor(0.8, 0.8, 1, 1)
        pvpText:SetShadowOffset(1, -1)
        pvpText:SetShadowColor(0, 0, 0, 1)
        yOffset = yOffset - lineGapSmall

        -- LINE 6: Enemy engaging friendly indicator
        local friendlyEngageText = infoBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        friendlyEngageText:SetPoint("TOPLEFT", infoBox, "TOPLEFT", 6, yOffset)
        friendlyEngageText:SetPoint("TOPRIGHT", infoBox, "TOPRIGHT", -6, yOffset)
        friendlyEngageText:SetJustifyH("LEFT")
        friendlyEngageText:SetWordWrap(false)
        friendlyEngageText:SetNonSpaceWrap(false)
        friendlyEngageText:SetMaxLines(1)
        friendlyEngageText:SetTextColor(1, 0.75, 0.2, 1)
        friendlyEngageText:SetShadowOffset(1, -1)
        friendlyEngageText:SetShadowColor(0, 0, 0, 1)

        -- Removed gear source line to keep box compact

        -- Store all info box text elements
        frame._ilvlText = ilvlText
        frame._qualityText = qualityText
        frame._gearTypeText = gearTypeText
        frame._threatText = threatText
        frame._pvpText = pvpText
        frame._friendlyEngageText = friendlyEngageText
        frame._infoBox = infoBox
        frame._infoBoxBg = infoBoxBg

        -- Priority/Stealth indicators (above red box)
        local priorityText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        priorityText:SetPoint("BOTTOM", frame, "TOP", 0, 5)
        priorityText:SetJustifyH("CENTER")

        local stealthText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        stealthText:SetPoint("TOP", priorityText, "BOTTOM", 0, -2)
        stealthText:SetJustifyH("CENTER")

        -- Toxic skull icon (top right of red box)
        local skullIcon = frame:CreateTexture(nil, "OVERLAY")
        skullIcon:SetTexture("Interface\\TargetingFrame\\UI-TargetingFrame-Skull")
        skullIcon:SetSize(24, 24)
        skullIcon:SetPoint("BOTTOMLEFT", frame, "TOPRIGHT", 3, 3)
        skullIcon:SetVertexColor(1, 0, 0, 1)
        skullIcon:Hide()

        -- Facing arrow for currently targeted enemy (points where enemy is facing).
        local facingArrow = frame:CreateTexture(nil, "OVERLAY")
        facingArrow:SetTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up")
        facingArrow:SetSize(18, 18)
        facingArrow:SetPoint("BOTTOM", frame, "TOP", 0, 18)
        facingArrow:SetVertexColor(1, 0.9, 0.2, 0.95)
        facingArrow:Hide()

        -- Center-screen locator for enemies that currently have us targeted.
        local targetLocatorArrow = frame:CreateTexture(nil, "OVERLAY")
        targetLocatorArrow:SetTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up")
        targetLocatorArrow:SetBlendMode("ADD")
        targetLocatorArrow:SetSize(22, 22)
        targetLocatorArrow:SetVertexColor(1, 0.2, 0.2, 0.9)
        targetLocatorArrow:Hide()

        local targetingYouText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        targetingYouText:SetJustifyH("CENTER")
        targetingYouText:SetTextColor(1, 0.3, 0.3, 1)
        targetingYouText:SetShadowOffset(1, -1)
        targetingYouText:SetShadowColor(0, 0, 0, 1)
        targetingYouText:Hide()

        -- ================================================================
        -- CLASS/SPEC/THREAT INFO (BOTTOM of red box, OUTSIDE, CENTER-ALIGNED)
        -- Stacked vertically: Class Icon -> Spec Text -> Threat Score
        -- ================================================================

        -- CLASS ICON (bottom center, outside red box)
        local classIcon = frame:CreateTexture(nil, "OVERLAY")
        classIcon:SetSize(24, 24)
        classIcon:SetPoint("TOP", frame, "BOTTOM", 0, -5)  -- Centered below red box

        -- SPEC ICON (below class icon, center)
        local specIcon = frame:CreateTexture(nil, "OVERLAY")
        specIcon:SetSize(24, 24)
        specIcon:SetPoint("TOP", classIcon, "BOTTOM", 0, -3)
        specIcon:Hide()

        -- Icon background
        local classIconBg = frame:CreateTexture(nil, "BACKGROUND")
        classIconBg:SetColorTexture(0, 0, 0, 0.7)
        classIconBg:SetSize(28, 28)
        classIconBg:SetPoint("CENTER", classIcon, "CENTER", 0, 0)

        -- SPEC TEXT (below spec icon, centered)
        local specText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        specText:SetPoint("TOP", specIcon, "BOTTOM", 0, -3)
        specText:SetJustifyH("CENTER")
        specText:SetShadowOffset(1, -1)
        specText:SetShadowColor(0, 0, 0, 1)
        specText:SetText("")  -- Start empty

        -- Spec text background (auto-sized) - starts hidden
        local specTextBg = frame:CreateTexture(nil, "BACKGROUND")
        specTextBg:SetColorTexture(0, 0, 0, 0.7)
        specTextBg:SetPoint("TOPLEFT", specText, "TOPLEFT", -3, 3)
        specTextBg:SetPoint("BOTTOMRIGHT", specText, "BOTTOMRIGHT", 3, -3)
        specTextBg:Hide()  -- Start hidden

        -- THREAT SCORE TEXT (below spec, centered)
        local threatScoreText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        threatScoreText:SetPoint("TOP", specText, "BOTTOM", 0, -3)
        threatScoreText:SetJustifyH("CENTER")
        threatScoreText:SetShadowOffset(1, -1)
        threatScoreText:SetShadowColor(0, 0, 0, 1)
        threatScoreText:SetText("")  -- Start empty

        -- Threat score background (auto-sized) - starts hidden
        local threatScoreBg = frame:CreateTexture(nil, "BACKGROUND")
        threatScoreBg:SetColorTexture(0, 0, 0, 0.7)
        threatScoreBg:SetPoint("TOPLEFT", threatScoreText, "TOPLEFT", -3, 3)
        threatScoreBg:SetPoint("BOTTOMRIGHT", threatScoreText, "BOTTOMRIGHT", 3, -3)
        threatScoreBg:Hide()  -- Start hidden

        -- Store frame references
        frame._priorityText = priorityText
        frame._stealthText = stealthText
        frame._skullIcon = skullIcon
        frame._facingArrow = facingArrow
        frame._targetLocatorArrow = targetLocatorArrow
        frame._targetingYouText = targetingYouText
        frame._classIcon = classIcon
        frame._classIconBg = classIconBg
        frame._specIcon = specIcon
        frame._specText = specText
        frame._specTextBg = specTextBg
        frame._threatScoreText = threatScoreText
        frame._threatScoreBg = threatScoreBg

        PD.highlightFrames[nameplate] = frame
        PD.Debug("Created new highlight frame for: " .. tostring(name) .. " with info box visible")
    else
        -- Update existing frame size based on race
        frame:SetWidth(boxWidth)
        frame:SetHeight(boxHeight)
    end


    -- Store GUID reference in frame for fast lookups
    if not guid then
        PD.Debug("ERROR: ShowHighlight called with nil guid for nameplate: " .. tostring(name))
        return
    end
    frame._guid = guid
    PD.highlightsByGUID[guid] = nameplate

    -- Get current color settings
    local colors = PD.GetHighlightColors()

    -- Update border color and style based on stealth/priority
    if isStealthed then
        -- STEALTH: Purple pulsing border for stealthed enemies
        local stealthColor = partiallyVisible and {0.8, 0, 1, 1} or {0.5, 0, 0.8, 1}  -- Bright purple if spotted, dark if hidden
        frame._trailColor = { stealthColor[1], stealthColor[2], stealthColor[3] }
        frame._borders[1]:SetColorTexture(stealthColor[1], stealthColor[2], stealthColor[3], stealthColor[4])
        frame._borders[2]:SetColorTexture(stealthColor[1], stealthColor[2], stealthColor[3], stealthColor[4])
        frame._borders[3]:SetColorTexture(stealthColor[1], stealthColor[2], stealthColor[3], stealthColor[4])
        frame._borders[4]:SetColorTexture(stealthColor[1], stealthColor[2], stealthColor[3], stealthColor[4])

        -- Pulsing animation for stealth
        if not frame._stealthPulse then
            local pulseState = 0
            frame._stealthPulse = C_Timer.NewTicker(0.1, function()
                if not frame:IsShown() then
                    if frame._stealthPulse then
                        frame._stealthPulse:Cancel()
                        frame._stealthPulse = nil
                    end
                    return
                end
                pulseState = pulseState + 0.1
                local alpha = 0.5 + 0.5 * math.sin(pulseState * 3)
                frame._borders[1]:SetAlpha(alpha)
                frame._borders[2]:SetAlpha(alpha)
                frame._borders[3]:SetAlpha(alpha)
                frame._borders[4]:SetAlpha(alpha)
            end)
        end

        -- Stop other animations
        if frame._flashTicker then
            frame._flashTicker:Cancel()
            frame._flashTicker = nil
        end

    elseif isPriority then
        -- PRIORITY: Flashing for gankers (use priority color)
        local c = colors.priority
        frame._trailColor = { c[1], c[2], c[3] }
        frame._borders[1]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[2]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[3]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[4]:SetColorTexture(c[1], c[2], c[3], c[4])

        -- Start flashing animation if not already running
        if not frame._flashTicker then
            local flashState = false
            frame._flashTicker = C_Timer.NewTicker(0.5, function()
                if not frame:IsShown() then
                    if frame._flashTicker then
                        frame._flashTicker:Cancel()
                        frame._flashTicker = nil
                    end
                    return
                end
                flashState = not flashState
                local alpha = flashState and 1 or 0.3
                frame._borders[1]:SetAlpha(alpha)
                frame._borders[2]:SetAlpha(alpha)
                frame._borders[3]:SetAlpha(alpha)
                frame._borders[4]:SetAlpha(alpha)
            end)
        end
    else
        -- Normal enemy: Use THREAT SCORE to determine color
        local c = colors.normal  -- Default

        -- Threat-based color gradient
        if threatScore then
            if threatScore >= 8 then
                -- Extreme threat: RED
                c = {1, 0, 0, 1}
            elseif threatScore >= 6 then
                -- High threat: ORANGE
                c = {1, 0.5, 0, 1}
            elseif threatScore >= 4 then
                -- Medium threat: YELLOW
                c = {1, 1, 0, 1}
            else
                -- Low threat: GREEN
                c = {0, 1, 0, 1}
            end
        end

        -- Set all 4 border textures to the same color
        frame._trailColor = { c[1], c[2], c[3] }
        frame._borders[1]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[2]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[3]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[4]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[1]:SetAlpha(1)
        frame._borders[2]:SetAlpha(1)
        frame._borders[3]:SetAlpha(1)
        frame._borders[4]:SetAlpha(1)

        -- Stop flashing if it was running
        if frame._flashTicker then
            frame._flashTicker:Cancel()
            frame._flashTicker = nil
        end

        -- Stop stealth pulse if it was running
        if frame._stealthPulse then
            frame._stealthPulse:Cancel()
            frame._stealthPulse = nil
        end
    end

    -- ==========================================
    -- UPDATE PRIORITY LABEL (Top)
    -- ==========================================
    if isPriority then
        local kills = 0
        if normalizedGuid then
            local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(normalizedGuid, name)
            kills = rec and rec.killedUs or 0
        end
        frame._priorityText:SetText("|cffFF0000⚔ GANKER " .. kills .. "x ⚔|r")
    elseif threatScore and threatScore >= 8 then
        local color = PD.GetThreatColor(threatScore)
        frame._priorityText:SetText(color .. "⚠ HIGH THREAT ⚠|r")
    else
        frame._priorityText:SetText("")
    end

    -- ==========================================
    -- UPDATE STEALTH INDICATOR (Below priority)
    -- ==========================================
    if isStealthed then
        if partiallyVisible then
            frame._stealthText:SetText("|cffFF00FF⚠ SPOTTED|r")
            --PD.
        else
            frame._stealthText:SetText("|cffAA00AA🗨 STEALTH|r")
        end
    else
        frame._stealthText:SetText("")
    end

    -- ==========================================
    -- UPDATE THREAT SCORE (Bottom of info box)
    -- ==========================================
    if frame._threatText then
        frame._threatText:Show() -- Ensure it's shown if the reference exists
        if threatScore and threatLabel then
            local color = PD.GetThreatColor(threatScore)
            frame._threatText:SetText(color .. "Threat: " .. threatLabel .. "|r")
        else
            frame._threatText:SetText("|cff00ff00Threat: Low|r") -- Default fallback
        end
    end

    -- ==========================================
    -- UPDATE TOXIC SKULL ICON (Top right corner, outside)
    -- ==========================================
    if isToxic and toxicRecord then
        frame._skullIcon:Show()
        -- Pulsing animation for toxic players
        if not frame._skullPulse then
            local pulseState = 0
            frame._skullPulse = C_Timer.NewTicker(0.15, function()
                if not frame._skullIcon:IsShown() then
                    if frame._skullPulse then
                        frame._skullPulse:Cancel()
                        frame._skullPulse = nil
                    end
                    return
                end
                pulseState = pulseState + 0.15
                local scale = 1.0 + 0.2 * math.sin(pulseState * 4)
                frame._skullIcon:SetSize(24 * scale, 24 * scale)
            end)
        end
    else
        frame._skullIcon:Hide()
        if frame._skullPulse then
            frame._skullPulse:Cancel()
            frame._skullPulse = nil
        end
    end

    -- ==========================================
    -- UPDATE GEAR INFO (Top left corner, outside) - Multi-line
    -- ==========================================
    -- Use the GUID we already have (passed as parameter to this function)
    local gearData = nil
    if PD.GetGearData then
        local ok, result = pcall(PD.GetGearData, name, guid)
        if ok then
            gearData = result
        end
    end

    -- Debug output and trigger inspection when missing/stale
    local gearIsStale = not gearData
    if PD.IsGearDataStale then
        gearIsStale = PD.IsGearDataStale(name, guid)
    end

    if gearIsStale then
        PD.Debug("ShowHighlight: Missing/stale gear data for " .. name .. " (GUID: " .. tostring(guid) .. ") - triggering inspection")

        -- REAL-TIME: Immediately queue for inspection if we're in a zone where inspection is allowed
        local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
        local inPvP = (PD.IsInPvPInstance and PD.IsInPvPInstance()) or (PD.IsInDangerZone and PD.IsInDangerZone())

        if (inSanctuary or inPvP) and PD.QueueInspect then
            -- Check if unit still exists and is visible
            if UnitExists(unit) and CheckInteractDistance(unit, 1) then
                PD.Debug("  -> Queueing HIGH PRIORITY inspection for " .. name .. " (visible and in range)")
                PD.QueueInspect(name, unit, false)  -- false = enemy
            else
                PD.Debug("  -> Cannot inspect " .. name .. " - out of range or not visible")
            end
        end
    elseif not tonumber(gearData.avgIlvl) then
        PD.Debug("ShowHighlight: Gear data exists but no avgIlvl for " .. name)
    else
        PD.Debug("ShowHighlight: Found gear data for " .. name .. " - ilvl: " .. tostring(gearData.avgIlvl))
    end

    -- ==========================================
    -- UPDATE INFO BOX (ALWAYS SHOW, fallback if no gear data)
    -- ==========================================
    local hasRealData = gearData and gearData.avgIlvl and gearData.avgIlvl > 0
    local gearSpec = gearData and gearData.spec
    
    -- Sync gear data to player data for real-time consistency if we have it
    if hasRealData and playerData then
        playerData.avgIlvl = gearData.avgIlvl
        playerData.gearScore = gearData.totalScore or 0
        playerData.gearType = gearData.gearType or "Mix"
        if gearSpec and gearSpec ~= "Unknown" then
            playerData.spec = gearSpec
        end
    end
    if frame._infoBox then
        frame._infoBox:Show()
        -- Ensure info box text is visible
        if frame._ilvlText then frame._ilvlText:Show() end
        if frame._qualityText then frame._qualityText:Show() end
        if frame._gearTypeText then frame._gearTypeText:Show() end
        if frame._threatText then frame._threatText:Show() end
        if frame._pvpText then frame._pvpText:Show() end
        if frame._friendlyEngageText then frame._friendlyEngageText:Show() end
    end
    if frame._ilvlText and frame._qualityText and frame._gearTypeText then
        if hasRealData then
            local avgIlvl = tonumber(gearData.avgIlvl) or 0
            local qualityCounts = gearData.qualityCounts or {}
            local gearType = gearData.gearType or "Mix"

            -- Line 1: Average iLvl (bright yellow)
            frame._ilvlText:SetText("iLvl: " .. avgIlvl)
            -- Line 2: Quality breakdown (counts format: "8E 2L 4B")
            local qualityText = ""
            local qualityParts = {}
            if qualityCounts[5] and qualityCounts[5] > 0 then
                table.insert(qualityParts, qualityCounts[5] .. "L")  -- Legendary
            end
            if qualityCounts[4] and qualityCounts[4] > 0 then
                table.insert(qualityParts, qualityCounts[4] .. "E")  -- Epic
            end
            if qualityCounts[3] and qualityCounts[3] > 0 then
                table.insert(qualityParts, qualityCounts[3] .. "B")  -- Blue (Rare)
            end
            if qualityCounts[2] and qualityCounts[2] > 0 then
                table.insert(qualityParts, qualityCounts[2] .. "G")  -- Green (Uncommon)
            end
            if #qualityParts > 0 then
                qualityText = table.concat(qualityParts, " ")
            end
            if qualityText == "" then qualityText = "Mixed Items" end
            frame._qualityText:SetText(qualityText)
            -- Line 3: Gear type (T1-T6, S1-S8, Honor, Mix) - bright green
            frame._gearTypeText:SetText("Gear: " .. gearType)
        else
            -- Fallbacks if no gear data
            frame._ilvlText:SetText("iLvl: ?")
            frame._qualityText:SetText("Scanning Gear...")
            local classText = (playerData and playerData.class) or "Unknown"
            local playerLevel = playerData and playerData.level
            
            -- Try to get best available level from cache or PvP record
            if playerLevel == "??" then
                -- Check PvP record for last observed level
                local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
                if rec and rec.reasons and #rec.reasons > 0 then
                    for _, entry in ipairs(rec.reasons) do
                        if entry.level and entry.level ~= "??" then
                            playerLevel = entry.level
                            break
                        end
                    end
                end
            end
            
            if playerLevel == "??" then
                classText = "Lvl ?? " .. classText
            else
                local numericLevel = tonumber(playerLevel)
                if numericLevel and numericLevel > 0 then
                    classText = "Lvl " .. numericLevel .. " " .. classText
                end
            end
            frame._gearTypeText:SetText(classText)
        end

        -- Line 5: PvP record for this specific enemy GUID
        if frame._pvpText then
            local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
            local kills = rec and (rec.weKilled or 0) or 0
            local deaths = rec and (rec.killedUs or 0) or 0
            local status = "even"
            if kills > deaths then
                status = "win"
            elseif deaths > kills then
                status = "loss"
            end
            frame._pvpText:SetText(string.format("PvP: %dk/%dd [%s]", kills, deaths, status))
        end

        -- Line 6: Enemy currently attacking a friendly in render range
        if frame._friendlyEngageText then
            local engage = PD.enemyAttackingFriendly and PD.enemyAttackingFriendly[guid]
            if engage and engage.lastSeen and (time() - engage.lastSeen) <= 20 then
                local friendlyName = engage.friendlyName or "Friendly"
                frame._friendlyEngageText:SetText("F-ENGAGE: " .. friendlyName)
            else
                frame._friendlyEngageText:SetText("")
            end
        end

        -- DYNAMIC INFO BOX SIZING - Auto-adjust to widest text element
        local padding = 12  -- 6px on each side
        local maxWidth = 0
        local textElements = {
            frame._ilvlText,
            frame._qualityText,
            frame._gearTypeText,
            frame._threatText,
            frame._pvpText,
            frame._friendlyEngageText
        }
        for _, textElement in ipairs(textElements) do
            if textElement and textElement:GetText() and textElement:GetText() ~= "" then
                local width = textElement:GetStringWidth()
                if width > maxWidth then
                    maxWidth = width
                end
            end
        end
        local newWidth = math.max(80, maxWidth + padding)  -- Minimum 80px (increased from 60)
        frame._infoBox:SetWidth(newWidth)
        frame._infoBox:SetHeight(98)
        if frame._infoBoxBg then
            frame._infoBoxBg:SetAllPoints(frame._infoBox)
        end
    end
    -- Auto-trigger inspection if no data yet
    if not hasRealData then
        local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
        local inPvP = (PD.IsInPvPInstance and PD.IsInPvPInstance()) or (PD.IsInDangerZone and PD.IsInDangerZone())
        if (inSanctuary or inPvP) and PD.QueueInspect then
            if UnitExists(unit) and CheckInteractDistance(unit, 1) then
                PD.QueueInspect(name, unit, false)  -- false = enemy
            end
        end
    end

    -- ==========================================
    -- UPDATE CLASS/SPEC/THREAT INFO (BOTTOM of red box, OUTSIDE)
    -- ==========================================
    -- Use latest spec from database if available, to ensure real-time accuracy
    if gearData and gearData.spec and gearData.spec ~= "Unknown" and playerData then
        playerData.spec = gearData.spec
    end
    -- CLASS ICON
    if frame._classIcon then
        if playerData and playerData.class then
            local iconPath = "Interface\\Icons\\ClassIcon_" .. playerData.class
            frame._classIcon:SetTexture(iconPath)
            frame._classIcon:Show()
            if frame._classIconBg then
                frame._classIconBg:Show()
            end
        else
            frame._classIcon:Hide()
            if frame._classIconBg then
                frame._classIconBg:Hide()
            end
        end
    end
    -- SPEC ICON
    if frame._specIcon then
        if playerData and playerData.class and playerData.spec and playerData.spec ~= "Unknown" then
            local specIconPath = PD.GetSpecIcon and PD.GetSpecIcon(playerData.class, playerData.spec)
            if specIconPath then
                frame._specIcon:SetTexture(specIconPath)
                frame._specIcon:Show()
            else
                frame._specIcon:Hide()
            end
        else
            frame._specIcon:Hide()
        end
    end
    -- SPEC TEXT
    if frame._specText then
        frame._specText:Show() -- Ensure it's shown if the reference exists
        if playerData and playerData.spec and playerData.spec ~= "Unknown" then
            local classColor = PD.GetClassColor(playerData.class or "UNKNOWN")
            frame._specText:SetText(classColor .. playerData.spec .. "|r")
            if frame._specTextBg then
                frame._specTextBg:Show()
            end
        elseif playerData and playerData.class then
            -- Fallback: Show class if spec is unknown
            local classColor = PD.GetClassColor(playerData.class)
            frame._specText:SetText(classColor .. playerData.class .. "|r")
            if frame._specTextBg then
                frame._specTextBg:Show()
            end
        else
            frame._specText:SetText("|cffffffffUnknown|r") -- Last resort fallback
            if frame._specTextBg then
                frame._specTextBg:Show()
            end
        end
    end
    -- THREAT SCORE TEXT
    if frame._threatScoreText then
        frame._threatScoreText:Show() -- Ensure it's shown if the reference exists
        if threatScore and threatLabel then
            local color = PD.GetThreatColor(threatScore)
            frame._threatScoreText:SetText(color .. threatLabel .. "|r")
            if frame._threatScoreBg then
                frame._threatScoreBg:Show()
            end
        else
            frame._threatScoreText:SetText("|cff00ff00Low Threat|r") -- Default fallback
            if frame._threatScoreBg then
                frame._threatScoreBg:Show()
            end
        end
    end

    UpdateFacingIndicator(frame, unit)
    UpdateTargetLocator(frame, unit, name)

    -- FILL COLOR BASED ON THREAT SCORE (and flash for gankers)
    if frame._fill then
        if isPriority then
            -- Ganker: flash red/yellow
            if not frame._gankFlashTicker then
                local flash = false
                frame._gankFlashTicker = C_Timer.NewTicker(0.4, function()
                    if not frame:IsShown() then
                        if frame._gankFlashTicker then frame._gankFlashTicker:Cancel() frame._gankFlashTicker = nil end
                        return
                    end
                    flash = not flash
                    if flash then
                        frame._fill:SetColorTexture(1, 0, 0, 0)
                    else
                        frame._fill:SetColorTexture(1, 1, 0, 0)
                    end
                end)
            end
        else
            if frame._gankFlashTicker then frame._gankFlashTicker:Cancel() frame._gankFlashTicker = nil end
            if threatScore then
                if threatScore >= 8 then
                    frame._fill:SetColorTexture(1, 0, 0, 0)
                elseif threatScore >= 6 then
                    frame._fill:SetColorTexture(1, 0.5, 0, 0)
                elseif threatScore >= 4 then
                    frame._fill:SetColorTexture(1, 1, 0, 0)
                else
                    frame._fill:SetColorTexture(0, 1, 0, 0)
                end
            else
                frame._fill:SetColorTexture(1, 0, 0, 0)
            end
        end
    end
    frame:Show()
    if PD.debugMode then
        PD.Debug("ShowHighlight DRAWN: " .. tostring(name) .. " | reason=" .. tostring(gateReason or "allow"))
    end
    if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then
        ClearTrail(frame)
    else
        StartTrail(frame, unit)
    end
    PD.Debug("Highlight frame shown for: " .. tostring(name) .. (isPriority and " (PRIORITY)" or ""))
end

----------------------------------------------------------------------
-- Hide highlight
----------------------------------------------------------------------
function PD.HideHighlight(unit)
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then return end

    local frame = PD.highlightFrames[nameplate]
    if frame then
        ClearTrail(frame)
        if frame._targetLocatorArrow then frame._targetLocatorArrow:Hide() end
        if frame._targetingYouText then frame._targetingYouText:Hide() end
        if frame._facingArrow then frame._facingArrow:Hide() end
        frame:Hide()

        -- Clear the nameplate reference so it can be recreated when player returns
        PD.highlightFrames[nameplate] = nil

        -- Also clear GUID reference if available
        if frame._guid then
            PD.highlightsByGUID[frame._guid] = nil
        end

        PD.Debug("Highlight hidden and cleared for: " .. tostring(UnitName(unit)))
    end

    -- Also hide text frames
    PD.HideNameplateText(unit)
end

----------------------------------------------------------------------
-- Show stealth-detector mob patrol marker (Alliance capitals)
----------------------------------------------------------------------
local function UpdateStealthDetectorMobFrameSize(frame)
    if not frame or not frame._text then return end

    local textWidth = math.ceil((frame._text:GetStringWidth() or 0) + 0.5)
    local textHeight = math.ceil((frame._text:GetStringHeight() or 0) + 0.5)

    local paddingX = 22
    local paddingY = 10
    local minWidth = 180
    local maxWidth = 360
    local minHeight = 34
    local maxHeight = 44

    local width = math.max(minWidth, math.min(maxWidth, textWidth + paddingX))
    local height = math.max(minHeight, math.min(maxHeight, textHeight + paddingY))

    frame:SetSize(width, height)
end

function PD.ShowStealthDetectorMobHighlight(unit, reasonLabel)
    if not unit then return end
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end
    if UnitIsPlayer(unit) then return end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then return end

    local guid = UnitGUID(unit)
    if not guid then return end

    local frame = PD.stealthMobHighlightFrames[nameplate]
    if not frame then
        frame = CreateFrame("Frame", nil, nameplate)
        frame:SetFrameStrata("DIALOG")
        frame:SetFrameLevel(25)
        frame:SetPoint("BOTTOM", nameplate, "TOP", 0, 16)

        local bg = frame:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(frame)
        bg:SetColorTexture(0.05, 0.2, 0.25, 0.45)
        frame._bg = bg

        local border = {}
        local top = frame:CreateTexture(nil, "ARTWORK")
        top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        top:SetHeight(2)
        top:SetColorTexture(0.2, 1, 1, 1)
        border[#border + 1] = top

        local bottom = frame:CreateTexture(nil, "ARTWORK")
        bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        bottom:SetHeight(2)
        bottom:SetColorTexture(0.2, 1, 1, 1)
        border[#border + 1] = bottom

        local left = frame:CreateTexture(nil, "ARTWORK")
        left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        left:SetWidth(2)
        left:SetColorTexture(0.2, 1, 1, 1)
        border[#border + 1] = left

        local right = frame:CreateTexture(nil, "ARTWORK")
        right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        right:SetWidth(2)
        right:SetColorTexture(0.2, 1, 1, 1)
        border[#border + 1] = right

        frame._border = border

        local text = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        text:SetPoint("LEFT", frame, "LEFT", 8, 0)
        text:SetPoint("RIGHT", frame, "RIGHT", -8, 0)
        text:SetJustifyH("CENTER")
        text:SetWordWrap(false)
        text:SetNonSpaceWrap(false)
        text:SetMaxLines(1)
        text:SetTextColor(0.35, 1, 1, 1)
        text:SetShadowOffset(1, -1)
        text:SetShadowColor(0, 0, 0, 1)
        frame._text = text

        PD.stealthMobHighlightFrames[nameplate] = frame
    end

    local name = UnitName(unit) or "Stealth Detector"
    local label = reasonLabel and tostring(reasonLabel) or "Patrol"
    if frame._text then
        frame._text:SetText("DETECTOR: " .. name .. " [" .. label .. "]")
    end

    UpdateStealthDetectorMobFrameSize(frame)

    frame._guid = guid
    frame._unit = unit
    PD.stealthMobHighlightsByGUID[guid] = nameplate

    if not frame._pulseTicker then
        frame._pulseTicker = C_Timer.NewTicker(0.08, function()
            if not frame:IsShown() then return end
            local pulse = 0.45 + (0.45 * math.abs(math.sin(GetTime() * 6)))
            frame:SetAlpha(pulse)
        end)
    end

    frame:Show()
end

----------------------------------------------------------------------
-- Hide stealth-detector mob patrol marker
----------------------------------------------------------------------
function PD.HideStealthDetectorMobHighlight(unit)
    if not unit then return end
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then return end

    local frame = PD.stealthMobHighlightFrames[nameplate]
    if not frame then return end

    if frame._pulseTicker then
        frame._pulseTicker:Cancel()
        frame._pulseTicker = nil
    end
    frame:Hide()

    if frame._guid and PD.stealthMobHighlightsByGUID then
        PD.stealthMobHighlightsByGUID[frame._guid] = nil
    end
    PD.stealthMobHighlightFrames[nameplate] = nil
end

function PD.HideAllStealthDetectorMobHighlights()
    for nameplate, frame in pairs(PD.stealthMobHighlightFrames) do
        if frame then
            if frame._pulseTicker then
                frame._pulseTicker:Cancel()
                frame._pulseTicker = nil
            end
            frame:Hide()
        end
        PD.stealthMobHighlightFrames[nameplate] = nil
    end
    PD.stealthMobHighlightsByGUID = {}
end

----------------------------------------------------------------------
-- Handle nameplate added
----------------------------------------------------------------------
function PD.OnNameplateAdded(unit)
    if not UnitIsPlayer(unit) then return end

    if PD.IsEnemyPlayer(unit) then
        local name = UnitName(unit)
        local guid = UnitGUID(unit)
        local _, class = UnitClass(unit)
        local level = PD.DisplayLevel(unit)
        local _, race = UnitRace(unit)

        -- Record enemy
        PD.RecordEnemy(name, guid, class, level, race)

        -- PRIORITY: Queue for inspection immediately if in range (event-driven)
        local inSanctuary = PD.IsInSanctuaryZone()
        local inPvP = PD.IsInPvPInstance() or PD.IsInDangerZone()

        if (inSanctuary or inPvP) and PD.QueueInspect and CheckInteractDistance(unit, 1) then
            local needsInspection = true
            if PD.IsGearDataStale then
                needsInspection = PD.IsGearDataStale(name, guid)
            end

            if needsInspection then
                PD.Debug("[NAMEPLATE] High-priority inspection queued for " .. name .. " (in range)")
                PD.QueueInspect(name, unit, false)  -- false = enemy
            end
        end

        -- Show highlight IMMEDIATELY (with default values if no gear data yet)
        PD.ShowHighlight(unit)

        -- Update nameplate text
        PD.UpdateNameplateText(unit, true)

        -- Alert enemy spotted (throttled per-GUID)
        local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
        if guid and not PD.IsInExcludedZone() and not inSanctuary then
            local now = time()
            local lastSpotted = PD.spottedAlertThrottle[guid]
            if not lastSpotted or (now - lastSpotted) >= PD.SPOTTED_ALERT_COOLDOWN then
                PD.spottedAlertThrottle[guid] = now
                PD.alerted[guid] = true

                local classColor = PD.GetClassColor(class or "UNKNOWN")
                local info = classColor .. name .. "|r (lvl " .. tostring(level) .. " " .. (race or "") .. " " .. (class or "") .. ")"

                PD.Print(PD.ColorText("Enemy spotted:", 1, 0, 0) .. " " .. info)
                if PD.PrintPvPStats then
                    PD.PrintPvPStats(name, guid, "detected")
                end
                if (not PD.ShouldPlayEnemyDetectedSound) or PD.ShouldPlayEnemyDetectedSound(guid) then
                    PlaySound(SOUNDKIT.RAID_WARNING or 8959)
                end
            end
        end

        -- Check if targeting us (CRITICAL in excluded zones)
        if UnitExists(unit .. "target") and UnitIsUnit(unit .. "target", "player") then
            PD.AlertTargeting(unit, name, class, level, race)

            -- Extra alert in excluded zones
            if PD.IsInExcludedZone() then
                local classColor = PD.GetClassColor(class or "UNKNOWN")
                PD.Print(PD.ColorText("!! TARGETED IN SAFE ZONE !!", 1, 0, 0) .. " by " .. (classColor .. name .. "|r"))
            end
        end
    elseif PD.IsFriendlyPlayer(unit) then
        local name = UnitName(unit)
        local guid = UnitGUID(unit)
        local _, class = UnitClass(unit)
        local level = PD.DisplayLevel(unit)
        local _, race = UnitRace(unit)

        -- Record friendly
        PD.RecordFriendly(name, guid, class, level, race)

        -- Queue for inspection (friendlies inspected everywhere)
        if PD.QueueInspect then
            PD.QueueInspect(name, unit, true)  -- true = friendly
        end

        -- Update nameplate text for friendly
        PD.UpdateNameplateText(unit, false)
    end
end
