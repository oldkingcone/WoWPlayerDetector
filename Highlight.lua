----------------------------------------------------------------------
-- PlayerDetector v4.3.7 - Highlight
-- Nameplate highlighting and class/spec text display
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before Highlight.lua!") end

local TRAIL_MAX_SEGMENTS = 8
local TRAIL_INTERVAL = 0.12
local TRAIL_DURATION = 1.2
local TRAIL_MIN_MOVE = 4
local TARGET_LOCATOR_RADIUS = 120
local UnitFacingFn = rawget(_G, "UnitFacing")
local BOX_GAP = 5

-- v4.3.2: shared-KOS players get their own badge / card tag.
function PD.IsSharedKOSName(name)
    if not name or not PD.SharedKOSGet or not (PD.GetSetting and PD.GetSetting("receiveSharedKOS")) then return false end
    local ok, e, n = pcall(PD.SharedKOSGet, name)
    return ok and e ~= nil and (n or 0) > 0 or false
end

-- v4.3.2: sizes the badge art behind the priority label to fit its text.
function PD.SetHighlightBadge(frame, texture)
    local badge = frame and frame._priorityBadge
    if not badge then return end
    if not texture then badge:Hide(); return end
    badge:SetTexture(texture)
    local w = frame._priorityText and frame._priorityText.GetStringWidth and frame._priorityText:GetStringWidth() or 0
    if type(w) ~= "number" or w <= 0 then w = 80 end
    badge:SetSize(math.floor(w + 28), 24)
    badge:Show()
end

----------------------------------------------------------------------
-- v4.3.2: nameplate decorations live on one UIParent-level layer and are
-- only ANCHORED to their nameplate (not parented to it), so they never grow
-- the plate's bounds (the old plate-push / drift bug). Every show re-anchors
-- from scratch: ClearAllPoints + one fixed SetPoint.
--
-- v4.3.6 (live fix): on the Midnight-era client SetPoint() is a
-- "CheckAllowInheritForbiddenLayoutAspects" call. Blizzard's own comments
-- (Blizzard_SharedXMLBase/ForbiddenAspectTemplates.xml,
-- Blizzard_AuraContainer/Blizzard_CustomAuraContainer.lua) say a tainted
-- frame can NOT anchor to a region carrying the UntrustedLayoutScriptExecution
-- forbidden aspect unless it inherited DisableUntrustedLayoutScriptsTemplate
-- at creation ("we don't allow implicit inheritance of forbidden aspects
-- through SetParent / SetPoint calls"). The SetPoint error aborted
-- ShowHighlight before frame:Show(), silently with script errors off.
-- So: every overlay frame is created from that template when the client has
-- it, every SetPoint to a plate is pcall'd, and a refused anchor falls back to
-- parenting the box to the plate (the pre-4.3.2 way, which did draw).
----------------------------------------------------------------------
local LAYOUT_OPT_IN_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"
PD.boxStats = PD.boxStats or { anchorFailures = 0, plateFallbacks = 0, refused = 0 }

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) == true
end
local function Usable(v) return not IsSecret(v) and v ~= nil end
PD.IsUsableValue = Usable

-- true / false, or nil + "secret" | "error" | "missing" (never a secret, never throws)
function PD.SafeUnitBool(fn, ...)
    if type(fn) ~= "function" then return nil, "missing" end
    local ok, v = pcall(fn, ...)
    if not ok then return nil, "error" end
    if IsSecret(v) then return nil, "secret" end
    return v and true or false
end
local SafeBool = PD.SafeUnitBool

----------------------------------------------------------------------
-- v4.4.1: box animations are shared-driver jobs (Driver.lua) with the box frame as argument.
-- A job cancels itself when its box is hidden, exactly like the old per-box C_Timer tickers.
----------------------------------------------------------------------
local function CancelField(frame, field)
    local t = frame[field]
    if t then t:Cancel(); frame[field] = nil end
end
local function SetBorderAlpha(frame, alpha)
    local b = frame._borders
    b[1]:SetAlpha(alpha); b[2]:SetAlpha(alpha); b[3]:SetAlpha(alpha); b[4]:SetAlpha(alpha)
end
function PD.HighlightStealthPulseTick(frame)
    if not frame:IsShown() then CancelField(frame, "_stealthPulse"); return end
    frame._pulseState = (frame._pulseState or 0) + 0.1
    SetBorderAlpha(frame, 0.5 + 0.5 * math.sin(frame._pulseState * 3))
end
function PD.HighlightFlashTick(frame)
    if not frame:IsShown() then CancelField(frame, "_flashTicker"); return end
    frame._flashState = not frame._flashState
    SetBorderAlpha(frame, frame._flashState and 1 or 0.3)
end
function PD.HighlightSkullPulseTick(frame)
    if not frame._skullIcon:IsShown() then CancelField(frame, "_skullPulse"); return end
    frame._skullState = (frame._skullState or 0) + 0.15
    local scale = 1.0 + 0.2 * math.sin(frame._skullState * 4)
    frame._skullIcon:SetSize(24 * scale, 24 * scale)
end
function PD.HighlightGankFillTick(frame)
    if not frame:IsShown() then CancelField(frame, "_gankFlashTicker"); return end
    frame._gankFlash = not frame._gankFlash
    if frame._gankFlash then frame._fill:SetColorTexture(1, 0, 0, 0) else frame._fill:SetColorTexture(1, 1, 0, 0) end
end
function PD.HighlightDetectorPulseTick(frame)
    if not frame:IsShown() then return end
    frame:SetAlpha(0.45 + (0.45 * math.abs(math.sin(GetTime() * 6))))
end

-- Frame:IsForbidden() returns a real boolean; anything else (error, secret) is "not forbidden".
function PD.IsForbiddenFrame(f)
    if not f or type(f.IsForbidden) ~= "function" then return false end
    local ok, v = pcall(f.IsForbidden, f)
    return ok and v == true
end

function PD.GetOverlayTemplate()
    if PD._overlayTemplate == nil then
        local t = false
        if C_XMLUtil and C_XMLUtil.GetTemplateInfo then
            local ok, info = pcall(C_XMLUtil.GetTemplateInfo, LAYOUT_OPT_IN_TEMPLATE)
            if ok and info then t = LAYOUT_OPT_IN_TEMPLATE end
        end
        PD._overlayTemplate = t
    end
    return PD._overlayTemplate or nil
end

-- Frames that anchor to nameplates are created through here.
function PD.CreateOverlayFrame(parent, name, kind)
    local t = PD.GetOverlayTemplate()
    if t then
        local ok, f = pcall(CreateFrame, kind or "Frame", name, parent, t)
        if ok and f then
            f._pdLayoutOptIn = true
            return f
        end
        PD.boxStats.templateError = tostring(f)
    end
    return CreateFrame(kind or "Frame", name, parent)
end

function PD.GetHighlightLayer()
    local layer = PD.highlightLayer
    if not layer then
        layer = PD.CreateOverlayFrame(UIParent, "PDHighlightLayer")
        layer:SetAllPoints(UIParent)
        layer:SetFrameStrata("BACKGROUND")
        PD.highlightLayer = layer
    end
    if not layer:IsShown() then layer:Show() end
    if layer.GetAlpha and layer:GetAlpha() < 1 then layer:SetAlpha(1) end
    return layer
end

-- Returns true when the frame is placed; false + reason when the client
-- refused both the overlay anchor and the plate-parent fallback.
function PD.AnchorToNameplate(frame, nameplate, point, relPoint, x, y)
    frame:ClearAllPoints()
    local ok, err = pcall(frame.SetPoint, frame, point, nameplate, relPoint, x or 0, y or 0)
    if ok then
        frame._anchorPlate = nameplate
        frame._anchorMode = frame._anchorMode or "overlay"
        return true
    end
    PD.boxStats.anchorFailures = PD.boxStats.anchorFailures + 1
    PD.boxStats.lastAnchorError = tostring(err)
    -- Fallback: parent to the plate (children inherit its aspects by hierarchy).
    local ok2, err2 = pcall(frame.SetParent, frame, nameplate)
    if ok2 then
        frame:ClearAllPoints()
        ok2, err2 = pcall(frame.SetPoint, frame, point, nameplate, relPoint, x or 0, y or 0)
    end
    if ok2 then
        PD.boxStats.plateFallbacks = PD.boxStats.plateFallbacks + 1
        frame._anchorPlate = nameplate
        frame._anchorMode = "plate"
        return true
    end
    PD.boxStats.refused = PD.boxStats.refused + 1
    PD.boxStats.lastPlateError = tostring(err2)
    frame:Hide()
    return false, "anchor refused: " .. tostring(err2 or err)
end

-- /pd debug boxes: per-unit reasons (throttled per unit).
-- v4.4.1: both tables are transient and bounded (reasons can carry error text).
local lastBoxNote, lastBoxNoteN = {}, 0
local reasonN = 0
local REASON_MAX = 64
function PD.BoxDebugNote(unit, reason)
    PD.boxStats.lastReason = reason
    local reasons = PD.boxStats.reasons
    if not reasons then reasons = {}; PD.boxStats.reasons = reasons; reasonN = 0 end
    local c = reasons[reason]
    if c then
        reasons[reason] = c + 1
    elseif reasonN < REASON_MAX then
        reasons[reason] = 1
        reasonN = reasonN + 1
    else
        reasons["(other)"] = (reasons["(other)"] or 0) + 1
    end
    if not PD.debugBoxes then return end
    local key = tostring(unit) .. reason
    local now = GetTime and GetTime() or 0
    if lastBoxNote[key] and now - lastBoxNote[key] < 5 then return end
    if not lastBoxNote[key] then
        lastBoxNoteN = lastBoxNoteN + 1
        if lastBoxNoteN > 128 then wipe(lastBoxNote); lastBoxNoteN = 1 end
    end
    lastBoxNote[key] = now
    PD.Print("|cffffcc00boxes|r " .. tostring(unit) .. ": " .. reason)
end
local BoxNote = PD.BoxDebugNote

-- Minimal box (borders only) for enemies whose name/GUID are secret values:
-- the box is the core feature and needs no identity.
PD.plainBoxes = PD.plainBoxes or {}
PD.boxByUnit = PD.boxByUnit or {}
----------------------------------------------------------------------
-- v4.4.0: target emphasis (visual only) + live tags on a box
----------------------------------------------------------------------
function PD.IsUnitCurrentTarget(unit)
    if not unit then return false end
    if not SafeBool(UnitExists, "target") then return false end
    local same = SafeBool(UnitIsUnit, unit, "target")
    if same ~= nil then return same and true or false end
    local a = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
    local b = PD.SafeUnitGUID and PD.SafeUnitGUID("target")
    return (a and b and a == b) and true or false
end

PD.EMPHASIS_LEVEL = { normal = 10, target = 30 }
function PD.ApplyTargetEmphasis(frame, isTarget)
    if not frame or not frame._borders then return end
    isTarget = isTarget and true or false
    frame._isTarget = isTarget
    local bw = (PD.GetBorderWidth and PD.GetBorderWidth()) or 4
    local w = isTarget and (bw + 2) or bw
    local b = frame._borders
    if b[1] then b[1]:SetHeight(w) end
    if b[2] then b[2]:SetHeight(w) end
    if b[3] then b[3]:SetWidth(w) end
    if b[4] then b[4]:SetWidth(w) end
    frame:SetFrameLevel(isTarget and PD.EMPHASIS_LEVEL.target or PD.EMPHASIS_LEVEL.normal)
    -- brighter: a white outline just outside the box, only on the target
    if isTarget and not frame._emph then
        frame._emph = {}
        local specs = {
            { "BOTTOMLEFT", "TOPLEFT", "BOTTOMRIGHT", "TOPRIGHT", nil, 2 },
            { "TOPLEFT", "BOTTOMLEFT", "TOPRIGHT", "BOTTOMRIGHT", nil, 2 },
            { "TOPRIGHT", "TOPLEFT", "BOTTOMRIGHT", "BOTTOMLEFT", 2, nil },
            { "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT", 2, nil },
        }
        for i, sp in ipairs(specs) do
            local t = frame:CreateTexture(nil, "OVERLAY")
            t:SetPoint(sp[1], frame, sp[2], 0, 0)
            t:SetPoint(sp[3], frame, sp[4], 0, 0)
            if sp[5] then t:SetWidth(sp[5]) end
            if sp[6] then t:SetHeight(sp[6]) end
            frame._emph[i] = t
        end
    end
    if frame._emph then
        local tc = PD.GetColor and PD.GetColor("target")   -- v4.5.0: Colors tab
        for _, t in ipairs(frame._emph) do
            if isTarget then
                if tc then t:SetColorTexture(tc[1], tc[2], tc[3], tc[4] or 0.9) else t:SetColorTexture(1, 1, 1, 0.9) end
                t:Show()
            else
                t:Hide()
            end
        end
    end
end

-- Re-apply emphasis to the box of one unit (target change, resync).
function PD.ApplyBoxEmphasisForUnit(unit)
    local f = PD.boxByUnit and PD.boxByUnit[unit]
    if f then PD.ApplyTargetEmphasis(f, PD.IsUnitCurrentTarget(unit)) end
end

-- Small live tag line inside the top of a box ("ON YOU  DEFENDING  REZZING").
function PD.BoxSetLiveTags(frame, text)
    if not frame then return end
    if not frame._pdLiveTag then
        if not text or text == "" then return end
        local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("TOP", frame, "TOP", 0, -((frame._borderSize or 4) + 4))
        frame._pdLiveTag = fs
    end
    frame._pdLiveTag:SetText(text or "")
    if text and text ~= "" then frame._pdLiveTag:Show() else frame._pdLiveTag:Hide() end
end

-- Hide the on-screen box but leave the side card (and radar / alerts) alone.
-- Used when boxes are restricted to the current target.
function PD.HideBoxKeepCard(unit)
    if not unit then return end
    local byUnit = PD.boxByUnit and PD.boxByUnit[unit]
    local function hush(frame)
        if not frame then return end
        if frame._gankFlashTicker then frame._gankFlashTicker:Cancel(); frame._gankFlashTicker = nil end
        if frame._flashTicker then frame._flashTicker:Cancel(); frame._flashTicker = nil end
        if frame._stealthPulse then frame._stealthPulse:Cancel(); frame._stealthPulse = nil end
        if frame._targetLocatorArrow then frame._targetLocatorArrow:Hide() end
        if frame._targetingYouText then frame._targetingYouText:Hide() end
        if frame._facingArrow then frame._facingArrow:Hide() end
        if PD.HighlightClearTrail then PD.HighlightClearTrail(frame) end
        frame:Hide()
    end
    if byUnit then
        PD.boxByUnit[unit] = nil
        if byUnit._unit == unit then byUnit._unit = nil end
        hush(byUnit)
    end
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return end
    local okP, nameplate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not okP or not nameplate then return end
    local plain = PD.plainBoxes and PD.plainBoxes[nameplate]
    if plain and plain:IsShown() then hush(plain) end
    local frame = PD.highlightFrames and PD.highlightFrames[nameplate]
    if frame and frame:IsShown() then hush(frame) end
end

function PD.ShowPlainBox(unit, nameplate, why, noCard)
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then
        BoxNote(unit, "skipped: target-only boxes (" .. tostring(why) .. ")")
        return false
    end
    local f = PD.plainBoxes[nameplate]
    if not f then
        f = PD.CreateOverlayFrame(PD.GetHighlightLayer())
        f:SetFrameStrata("BACKGROUND")
        f:SetFrameLevel(10)
        f._borders = {}
        f._pdPlain = true   -- v4.4.1: the box refresh pass skips plain boxes
        local bw = PD.GetBorderWidth and PD.GetBorderWidth() or 3
        local specs = {
            { "TOPLEFT", "TOPRIGHT", nil, bw }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, bw },
            { "TOPLEFT", "BOTTOMLEFT", bw, nil }, { "TOPRIGHT", "BOTTOMRIGHT", bw, nil },
        }
        for i, sp in ipairs(specs) do
            local t = f:CreateTexture(nil, "ARTWORK")
            t:SetColorTexture(1, 0, 0, 1)
            t:SetPoint(sp[1], f, sp[1], 0, 0)
            t:SetPoint(sp[2], f, sp[2], 0, 0)
            if sp[3] then t:SetWidth(sp[3]) end
            if sp[4] then t:SetHeight(sp[4]) end
            f._borders[i] = t
        end
        PD.plainBoxes[nameplate] = f
    end
    local full = PD.highlightFrames and PD.highlightFrames[nameplate]
    if full and full ~= f then full:Hide() end
    local w, h = 80, 110
    if PD.GetRaceDimensions then w, h = PD.GetRaceDimensions("Unknown") end
    f:SetSize(w, h)
    local colors = PD.GetHighlightColors and PD.GetHighlightColors()
    local c = colors and colors.normal
    if type(c) == "table" and c[1] then
        for _, t in ipairs(f._borders) do t:SetColorTexture(c[1], c[2], c[3], c[4] or 1) end
    end
    local ok, err = PD.AnchorToNameplate(f, nameplate, "TOP", "BOTTOM", 0, -BOX_GAP)
    if not ok then BoxNote(unit, err); return false end
    f:Show()
    f:SetAlpha(PD.BoxAlpha and PD.BoxAlpha() or 1)
    f._unit = unit
    PD.boxByUnit[unit] = f
    f._cardKey = "unit:" .. tostring(unit)
    pcall(PD.ApplyTargetEmphasis, f, PD.IsUnitCurrentTarget(unit))
    if PD.LiveRefreshUnitTags then pcall(PD.LiveRefreshUnitTags, unit) end
    BoxNote(unit, "DRAWN plain box (" .. tostring(why) .. ", mode " .. tostring(f._anchorMode) .. ")")
    -- v4.3.7: the card stack gets an anonymous card too (it used to be fed
    -- only from the full, identity-based box path). v4.4.0: not for the fast
    -- first-frame box (noCard), which the full box replaces a moment later.
    if PD.CardStackUpdate and not noCard then
        local okL, lvl = pcall(UnitLevel, unit)
        if not okL or not Usable(lvl) then lvl = nil end
        pcall(PD.CardStackUpdate, "unit:" .. tostring(unit), {
            name = "Enemy player", level = lvl, anonymous = true, threatScore = 0,
            threatLine = "|cffaaaaaaidentity hidden by the client|r", gearLine = "", tags = {},
        })
    end
    return true
end

-- CheckInteractDistance is restricted for addons in combat; never let it throw
-- half-way through a highlight update.
local function InInspectRange(unit)
    if not unit or not CheckInteractDistance then return false end
    if InCombatLockdown and InCombatLockdown() then return false end
    local ok, near = pcall(CheckInteractDistance, unit, 1)
    return ok and near == true
end
PD.InInspectRange = InInspectRange

-- Honest gear-scan status instead of a perpetual "Scanning Gear...".
local function InspectStatusText(guid, unit, inspectAllowedHere)
    local cur = PD.currentInspect
    if cur and cur.guid == guid then return "iLvl: inspecting..." end
    local retryAt = PD.inspectFailureBackoff and PD.inspectFailureBackoff[guid]
    if retryAt and time() < retryAt then return "iLvl: n/a (inspect failed, will retry)" end
    if inspectAllowedHere == false then return "iLvl: not scanned in this zone" end
    if InCombatLockdown and InCombatLockdown() then return "iLvl: n/a (in combat)" end
    if CanInspect and unit then
        local ok, can = pcall(CanInspect, unit)
        if ok and can == false then return "iLvl: n/a (can't inspect)" end
    end
    if unit and not InInspectRange(unit) then return "iLvl: n/a (out of inspect range)" end
    return "iLvl: not scanned yet"
end
PD.InspectStatusText = InspectStatusText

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
    if PD.IsForbiddenFrame(frame) then
        return nil, nil
    end

    local ok, x, y = pcall(frame.GetCenter, frame)
    if not ok or IsSecret(x) or IsSecret(y) then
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
    segment:SetTexture("Interface\\AddOns\\PlayerDetector\\Media\\White8")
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

-- v4.4.1: all box trails share ONE driver job (sleeps when no box has a trail)
PD.trailFrames = PD.trailFrames or {}
local function ClearTrail(frame)
    if not frame then return end
    if frame._trailOn then
        frame._trailOn = nil
        PD.trailFrames[frame] = nil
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
PD.HighlightClearTrail = ClearTrail

local function StartTrail(frame, unit)
    if not frame then return end
    if frame._trailOn then return end
    if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then return end

    EnsureTrailStorage(frame)
    frame._trailUnit = unit
    frame._lastWorldX = nil
    frame._lastWorldY = nil

    frame._trailOn = true
    PD.trailFrames[frame] = true
    if PD.trailJob and not PD.trailJob:IsCancelled() then
        PD.trailJob:Resume()
    else
        PD.trailJob = PD.DriverEvery("box trails", TRAIL_INTERVAL, PD.HighlightTrailsTick)
    end
end
function PD.HighlightTrailsTick()
    local any = false
    for frame in pairs(PD.trailFrames) do
        any = true
        PD.HighlightTrailTick(frame)
    end
    if not any then return PD.DRIVER_SLEEP end
end
function PD.HighlightTrailCount()
    local n = 0
    for _ in pairs(PD.trailFrames) do n = n + 1 end
    return n
end

local DEFAULT_TRAIL_COLOR = { 1, 0.2, 0.2 }
local STEALTH_FALLBACK = { 0.8, 0, 1, 1 }
function PD.HighlightTrailTick(frame)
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
            local c = frame._trailColor or DEFAULT_TRAIL_COLOR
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
                    local c = frame._trailColor or DEFAULT_TRAIL_COLOR
                    seg:SetVertexColor(c[1], c[2], c[3], 0.38 * (1 - progress))
                    seg:SetScale(1 + (0.35 * progress))
                end
            end
        end
end

local function UpdateFacingIndicator(frame, unit)
    if not frame or not frame._facingArrow then return end
    if not unit or not UnitExists(unit) then
        frame._facingArrow:Hide()
        return
    end

    local isCurrentTarget = SafeBool(UnitIsUnit, unit, "target")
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

    local isTargetingPlayer = UnitExists(unit .. "target") and SafeBool(UnitIsUnit, unit .. "target", "player")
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
-- v4.4.1: box data refresh. The 12 coroutine workers (which also walked
-- every saved gear record each second) are replaced by one round-robin pass:
-- each call refreshes the shown boxes of the next few nameplate tokens, so a
-- full sweep of 40 tokens takes ~1 s at the driver's 0.1 s interval and no
-- frame does more than a handful of boxes. Gear/spec reach the session
-- player table when the inspect completes (Inspect_Simple.lua) or when the
-- player is first recorded (Utils.lua PD.RecordEnemy).
----------------------------------------------------------------------
PD.HIGHLIGHT_REFRESH_PER_TICK = 4
local refreshCursor = 0
local function RefreshUnitBox(unit)
    local frame = PD.boxByUnit and PD.boxByUnit[unit]
    if frame and frame._unit == unit and frame:IsShown() and frame._cardKey and not frame._pdPlain then
        local ok, err = pcall(PD.ShowHighlight, unit)
        if not ok and PD.BoxDebugNote then PD.BoxDebugNote(unit, "refresh error: " .. tostring(err)) end
        return true
    end
    return false
end

-- Refresh up to `count` boxes, continuing where the previous call stopped.
function PD.HighlightRefreshSome(count)
    local tokens = PD.PLATE_TOKENS
    if not tokens then return 0 end
    local done = 0
    for _ = 1, (count or PD.HIGHLIGHT_REFRESH_PER_TICK) do
        refreshCursor = refreshCursor % 40 + 1
        if RefreshUnitBox(tokens[refreshCursor]) then done = done + 1 end
    end
    return done
end

function PD.InitHighlightUpdaters() end   -- kept for older callers (no workers any more)

-- Refresh every shown box now (kept API; the driver job uses PD.HighlightRefreshSome).
function PD.UpdateHighlights()
    local startTime = debugprofilestop()
    local tokens = PD.PLATE_TOKENS
    local PS = PD.plates   -- v4.7.0: live plates only
    if PS then
        for k = 1, PS.n do RefreshUnitBox(PS.list[k]) end
    elseif tokens then
        for i = 1, 40 do RefreshUnitBox(tokens[i]) end
    end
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
    if not Usable(name) then return end
    local guid = PD.GetCanonicalPlayerGUID(UnitGUID(unit))

    -- Hide text in excluded zones (but still allow data collection)
    if PD.IsInExcludedZone() then
        PD.HideNameplateText(unit)
        return
    end

    -- Get player data
    local playerData = PD.GetPlayerData(guid) or PD.GetPlayerData(name)
    if not playerData then return end

    -- Get or create text frames
    local textFrames = PD.nameplateTextFrames[nameplate]
    if not textFrames then
        -- Create container frame
        local container = PD.CreateOverlayFrame(PD.GetHighlightLayer())
        container:SetFrameStrata("MEDIUM")
        container:SetFrameLevel(10)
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

    -- Update text content (v4.7.0: dirty flags - strings are built and set only when class / spec changed,
    -- and the container is re-anchored only when it is not already shown on this plate)
    local cls = (playerData.class and playerData.class ~= "UNKNOWN") and playerData.class or false
    local spec = (playerData.spec and playerData.spec ~= "Unknown") and playerData.spec or false
    PD.textStats = PD.textStats or { set = 0, skipped = 0 }
    if textFrames._cls ~= cls or textFrames._spec ~= spec then
        textFrames._cls, textFrames._spec = cls, spec
        if cls then
            local classColor = PD.GetClassColor(cls)
            textFrames.classText:SetText(classColor .. cls .. "|r")
        else
            textFrames.classText:SetText("")
        end
        if spec then
            textFrames.specText:SetText("|cffFFFFFF" .. spec .. "|r")
        else
            textFrames.specText:SetText("")
        end
        PD.textStats.set = PD.textStats.set + 1
    else
        PD.textStats.skipped = PD.textStats.skipped + 1
    end

    if textFrames._plate == nameplate and textFrames.container:IsShown() then return end
    if PD.AnchorToNameplate(textFrames.container, nameplate, "BOTTOM", "TOP", 0, 5) then
        textFrames._plate = nameplate
        textFrames.container:Show()
    end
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
        textFrames._plate = nil
    end
end

----------------------------------------------------------------------
-- Show highlight box below nameplate (ENHANCED VERSION)
-- OPTIMIZED: Early exits, frame pooling, reduced API calls
----------------------------------------------------------------------
----------------------------------------------------------------------
-- v4.4.1: box fast path. ShowHighlight runs for every visible enemy about
-- once a second (refresh) and on every resync; when none of the inputs that
-- shape the box and its card changed, the full rebuild (dozens of strings and
-- tables) is skipped. The signature lives in a reused table on the frame.
----------------------------------------------------------------------
-- v4.5.0: box colours come from the Colors tab (PD.GetColor / PD.ThreatColorRGBA)
local function EngageName(guid)
    local engage = PD.enemyAttackingFriendly and PD.enemyAttackingFriendly[guid]
    if engage and engage.lastSeen and (time() - engage.lastSeen) <= 20 then
        return engage.friendlyName or "Friendly"
    end
    return false
end

local SIG_N = 0
local function BoxSig(frame, write, unit, nameplate, guid, name, pd, threatScore, threatLabel,
                      isPriority, pvpRecord, isToxic, isStealthed, partiallyVisible, isTargetingPlayer, emphasize)
    local sig = frame._sig
    if not sig then
        if not write then return false end
        sig = {}
        frame._sig = sig
    end
    local gd = PD.GetGearData and PD.GetGearData(name, guid) or nil
    local real = gd and tonumber(gd.avgIlvl) and gd.avgIlvl > 0 or false
    local status = false
    if not real then
        local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
        local inPvP = (PD.IsInPvPInstance and PD.IsInPvPInstance()) or (PD.IsInDangerZone and PD.IsInDangerZone())
        status = InspectStatusText(guid, unit, (inSanctuary or inPvP) and true or false)
    end
    local i = 0
    local same = true
    -- inline "push": compare (or store) each value in order
    local v
    v = unit;                               i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = nameplate;                          i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = guid;                               i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = name;                               i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pd.class or false;                  i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pd.spec or false;                   i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pd.level or false;                  i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pd.race or false;                   i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = threatScore or false;               i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = threatLabel or false;               i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = isPriority and true or false;       i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pvpRecord and ((PD.CountedKilledUs and PD.CountedKilledUs(pvpRecord)) or pvpRecord.killedUs) or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = pvpRecord and pvpRecord.weKilled or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = isToxic and true or false;          i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = isStealthed and true or false;      i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = partiallyVisible and true or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = isTargetingPlayer and true or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = emphasize and true or false;        i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = gd or false;                        i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = gd and gd.avgIlvl or false;         i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = gd and gd.gearType or false;        i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = gd and gd.spec or false;            i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = gd and gd.inspectedAt or false;     i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = status;                             i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = EngageName(guid);                   i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = (PD.KOSGet and PD.KOSGet(name, guid)) and true or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = PD.IsSharedKOSName(name) and true or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = PD.settingsGen or 0;                i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = (PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()) and true or false; i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    v = PD.boxGen or 0;                     i = i + 1; if sig[i] ~= v then same = false; if write then sig[i] = v end end
    SIG_N = i
    return same, real
end
PD.HighlightBoxSig = BoxSig

-- Everything the full path would still have to do for an unchanged box.
local function FastPathOK(frame, unit, nameplate, guid)
    if not (frame and frame:IsShown() and frame._sig) then return false end
    if frame._unit ~= unit or frame._guid ~= guid or frame._cardKey ~= guid then return false end
    if frame._anchorPlate ~= nameplate or PD.highlightsByGUID[guid] ~= nameplate then return false end
    if PD.boxByUnit[unit] ~= frame then return false end
    local plain = PD.plainBoxes[nameplate]
    if plain and plain ~= frame and plain:IsShown() then return false end
    if PD.CardStackHas and not PD.CardStackHas(guid) then return false end
    return true
end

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
        BoxNote(unit, "skipped: " .. tostring(gateReason or "gate"))
        PD.HideHighlight(unit)
        return
    end

    local okPlate, nameplate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not okPlate or not nameplate then
        BoxNote(unit, "skipped: no nameplate frame (forbidden plate, e.g. in an instance, or plate not created yet)")
        return
    end
    if PD.IsForbiddenFrame(nameplate) then
        BoxNote(unit, "skipped: nameplate is forbidden")
        return
    end

    -- v4.3.6: UnitName / UnitGUID are SecretWhenUnitIdentityRestricted
    -- (UnitDocumentation.lua; UnitGUID's unit is UnitTokenPvPRestrictedForAddOns).
    -- A secret identity used to end here ("No GUID available") with no box.
    local rawName, rawGuid = UnitName(unit), UnitGUID(unit)
    if not Usable(rawName) or not Usable(rawGuid) then
        PD.ShowPlainBox(unit, nameplate, "name/GUID are secret values")
        return
    end
    local name = rawName
    local guid = PD.GetCanonicalPlayerGUID(rawGuid)
    if PD.debugMode then PD.Debug("ShowHighlight called for: " .. tostring(name) .. " (GUID: " .. tostring(guid) .. ")") end

    if not guid then
        PD.ShowPlainBox(unit, nameplate, "no usable GUID")
        return
    end
    -- v4.7.3: in focus-target mode, a unit that should not have a box and
    -- already does not: keep the card and skip the rest (the nameplate scan
    -- would otherwise rebuild card tables every tick).
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then
        local existing = PD.boxByUnit and PD.boxByUnit[unit]
        local shown = existing and existing._unit == unit and existing:IsShown()
        local hasCard = (PD.CardStackHas and PD.CardStackHas(guid))
            or (PD.cardStack and PD.cardStack.cards and PD.cardStack.cards[guid])
        if (not shown) and hasCard then
            if PD.CardStackTouch then pcall(PD.CardStackTouch, guid) end
            return
        end
        -- First time, or the box is still up: fall through so the card is
        -- created/updated and HideBoxKeepCard runs at the end.
    end
    -- v4.4.0: the plain (first-frame) box stays up until the full box is
    -- shown at the end of this function, so an early return never leaves
    -- the enemy without a box.

    -- Get player data via GUID (primary lookup)
    -- If no data exists yet, create minimal entry so highlight can be shown
    local playerData = PD.GetPlayerData(guid)
    if not playerData then
        if PD.debugMode then PD.Debug("No player data found for GUID: " .. guid .. " - creating minimal entry") end
        local _, class = UnitClass(unit)
        local level = PD.DisplayLevel(unit)
        local _, race = UnitRace(unit)
        PD.RecordEnemy(name, guid, class, level, race)
        if PD.NoteKillerCandidate then PD.NoteKillerCandidate(unit, guid, name) end
        playerData = PD.GetPlayerData(guid)
        if not playerData then
            if PD.debugMode then PD.Debug("ERROR: Failed to create player data for GUID: " .. guid) end
            return
        end
    elseif not playerData.class or playerData.class == "UNKNOWN" then
        -- Ensure class is populated if it was missing
        local _, class = UnitClass(unit)
        if class then
            playerData.class = class
            if PD.debugMode then PD.Debug("Updated missing class for " .. name .. ": " .. class) end
        end
    end

    local normalizedGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid

    -- v4.4.0: target emphasis is PURELY VISUAL. The old "clutter control"
    -- hid every other enemy box while an enemy was targeted, and nothing
    -- re-drew them until each plate was removed and re-added (the live
    -- "boxes collapse until enemies leave view" bug). Other boxes now stay;
    -- the target's box is drawn brighter, thicker and on top
    -- (PD.ApplyTargetEmphasis).
    local hasEnemyTarget = UnitExists("target") and SafeBool(UnitIsPlayer, "target") and PD.IsEnemyPlayer("target")
    local targetGUIDRaw = hasEnemyTarget and UnitGUID("target") or nil
    local currentTargetGUID = Usable(targetGUIDRaw) and PD.GetCanonicalPlayerGUID(targetGUIDRaw) or nil
    local isCurrentTarget = currentTargetGUID and (guid == currentTargetGUID)
    if hasEnemyTarget and not currentTargetGUID then
        isCurrentTarget = SafeBool(UnitIsUnit, unit, "target")   -- target identity secret: compare tokens
        if isCurrentTarget == nil then hasEnemyTarget = false end -- can't tell: don't hide boxes
    end
    local isTargetingPlayer = UnitExists(unit .. "target") and SafeBool(UnitIsUnit, unit .. "target", "player") or false

    local emphasizeAsTarget = (hasEnemyTarget and isCurrentTarget) and true or false

    -- Check if this is a priority target (ganker/killer)
    local isPriority = false
    local pvpRecord = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
    if pvpRecord and ((PD.CountedKilledUs and PD.CountedKilledUs(pvpRecord)) or (tonumber(pvpRecord.killedUs) or 0)) > 0 then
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
    if FastPathOK(frame, unit, nameplate, guid) and not (PD.BoxShouldShow and not PD.BoxShouldShow(unit)) then
        local same, real = BoxSig(frame, false, unit, nameplate, guid, name, playerData, threatScore, threatLabel,
            isPriority, pvpRecord, isToxic, isStealthed, partiallyVisible, isTargetingPlayer, emphasizeAsTarget)
        if same then
            PD.boxStats.fastPath = (PD.boxStats.fastPath or 0) + 1
            if PD.CardStackTouch then PD.CardStackTouch(guid) end
            if not real then
                -- same inspect trigger as the full path (QueueInspect de-duplicates)
                local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
                local inPvP = (PD.IsInPvPInstance and PD.IsInPvPInstance()) or (PD.IsInDangerZone and PD.IsInDangerZone())
                if (inSanctuary or inPvP) and PD.QueueInspect and UnitExists(unit) and InInspectRange(unit) then
                    PD.QueueInspect(name, unit, false)
                end
            end
            if PD.LiveRefreshUnitTags then pcall(PD.LiveRefreshUnitTags, unit) end
            return
        end
    end
    PD.boxStats.fullPath = (PD.boxStats.fullPath or 0) + 1
    if not frame then
        -- ================================================================
        -- MAIN FRAME - RED BOX positioned BELOW nameplate, CENTERED
        -- ================================================================
        frame = PD.CreateOverlayFrame(PD.GetHighlightLayer())
        frame:SetFrameStrata("BACKGROUND")
        frame:SetFrameLevel(10)  -- Higher level to ensure visibility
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

        -- v4.3.2: badge art behind the label. The label used to carry
        -- Unicode glyphs (crossed swords / warning sign / speech bubble) that
        -- WoW's fonts do not contain, which drew as missing-glyph boxes.
        local priorityBadge = frame:CreateTexture(nil, "ARTWORK")
        priorityBadge:SetPoint("CENTER", priorityText, "CENTER", 0, 0)
        priorityBadge:SetSize(110, 24)
        priorityBadge:Hide()
        frame._priorityBadge = priorityBadge

        local stealthText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        stealthText:SetPoint("TOP", priorityText, "BOTTOM", 0, -4)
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
        if PD.debugMode then PD.Debug("Created new highlight frame for: " .. tostring(name) .. " with info box visible") end
    else
        -- Update existing frame size based on race
        frame:SetWidth(boxWidth)
        frame:SetHeight(boxHeight)
    end


    -- Fixed offset from THIS nameplate, recomputed on every show (recycled plates too).
    local anchored, anchorWhy = PD.AnchorToNameplate(frame, nameplate, "TOP", "BOTTOM", 0, -BOX_GAP)
    if not anchored then
        BoxNote(unit, anchorWhy)
        return
    end

    -- Store GUID reference in frame for fast lookups
    if not guid then
        if PD.debugMode then PD.Debug("ERROR: ShowHighlight called with nil guid for nameplate: " .. tostring(name)) end
        return
    end
    frame._guid = guid
    PD.highlightsByGUID[guid] = nameplate

    -- Get current color settings
    local colors = PD.GetHighlightColors()

    -- Update border color and style based on stealth/priority
    if isStealthed then
        -- STEALTH: Purple pulsing border for stealthed enemies
        -- v4.5.0: Colors tab "Stealthed enemy"; darker while hidden (no table per call)
        local sc = PD.GetColor and PD.GetColor("stealth") or STEALTH_FALLBACK
        local k = partiallyVisible and 1 or 0.62
        local sr, sg, sb, sa = sc[1] * k, sc[2] * k, sc[3] * k, sc[4] or 1
        local tc = frame._trailColor
        if not tc or tc == DEFAULT_TRAIL_COLOR then tc = {}; frame._trailColor = tc end
        tc[1], tc[2], tc[3] = sr, sg, sb
        frame._borders[1]:SetColorTexture(sr, sg, sb, sa)
        frame._borders[2]:SetColorTexture(sr, sg, sb, sa)
        frame._borders[3]:SetColorTexture(sr, sg, sb, sa)
        frame._borders[4]:SetColorTexture(sr, sg, sb, sa)

        -- Pulsing animation for stealth (v4.4.1: driver job, state on the frame)
        if not frame._stealthPulse then
            frame._pulseState = 0
            frame._stealthPulse = PD.NewTicker(0.1, PD.HighlightStealthPulseTick, frame, "box stealth pulse")
        end

        -- Stop other animations
        if frame._flashTicker then
            frame._flashTicker:Cancel()
            frame._flashTicker = nil
        end

    elseif isPriority then
        -- PRIORITY: Flashing for gankers (use priority color)
        local c = colors.priority
        local tc = frame._trailColor
        if not tc or tc == DEFAULT_TRAIL_COLOR then tc = {}; frame._trailColor = tc end
        tc[1], tc[2], tc[3] = c[1], c[2], c[3]
        frame._borders[1]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[2]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[3]:SetColorTexture(c[1], c[2], c[3], c[4])
        frame._borders[4]:SetColorTexture(c[1], c[2], c[3], c[4])

        -- Start flashing animation if not already running
        if not frame._flashTicker then
            frame._flashState = false
            frame._flashTicker = PD.NewTicker(0.5, PD.HighlightFlashTick, frame, "box ganker flash")
        end
    else
        -- Normal enemy: Use THREAT SCORE to determine color
        local c = colors.normal  -- Default

        -- Threat-based color gradient (v4.5.0: colours from the Colors tab; KOS has its own)
        if PD.KOSGet and PD.KOSGet(name, guid) and PD.GetColor then
            c = PD.GetColor("kos")
        elseif type(threatScore) == "number" and PD.ThreatColorRGBA then
            c = PD.ThreatColorRGBA(threatScore)
        end

        -- Set all 4 border textures to the same color (v4.4.1: trail colour table reused)
        local tc = frame._trailColor
        if not tc or tc == DEFAULT_TRAIL_COLOR then tc = {}; frame._trailColor = tc end
        tc[1], tc[2], tc[3] = c[1], c[2], c[3]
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
            kills = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or rec.killedUs) or 0
        end
        frame._priorityText:SetText("|cffFFE0E0GANKER " .. kills .. "x|r")
        PD.SetHighlightBadge(frame, "Interface\\AddOns\\PlayerDetector\\Media\\GankerBadge")
    elseif threatScore and threatScore >= 8 then
        local color = PD.GetThreatColor(threatScore)
        frame._priorityText:SetText(color .. "HIGH THREAT|r")
        PD.SetHighlightBadge(frame, "Interface\\AddOns\\PlayerDetector\\Media\\ThreatBadge")
    elseif PD.IsSharedKOSName(name) then
        frame._priorityText:SetText("|cffFFD9A0SHARED KOS|r")
        PD.SetHighlightBadge(frame, "Interface\\AddOns\\PlayerDetector\\Media\\SharedKOSBadge")
    else
        frame._priorityText:SetText("")
        PD.SetHighlightBadge(frame, nil)
    end

    -- ==========================================
    -- UPDATE STEALTH INDICATOR (Below priority)
    -- ==========================================
    if isStealthed then
        if partiallyVisible then
            frame._stealthText:SetText("|cffFF00FFSPOTTED|r")
            --PD.
        else
            frame._stealthText:SetText("|cffCC66FFSTEALTH|r")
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
            frame._skullState = 0
            frame._skullPulse = PD.NewTicker(0.15, PD.HighlightSkullPulseTick, frame, "box toxic skull")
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

    local inspectAllowedHere = nil
    if gearIsStale then
        if PD.debugMode then PD.Debug("ShowHighlight: Missing/stale gear data for " .. name .. " (GUID: " .. tostring(guid) .. ") - triggering inspection") end

        -- REAL-TIME: Immediately queue for inspection if we're in a zone where inspection is allowed
        local inSanctuary = PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()
        local inPvP = (PD.IsInPvPInstance and PD.IsInPvPInstance()) or (PD.IsInDangerZone and PD.IsInDangerZone())

        inspectAllowedHere = (inSanctuary or inPvP) and true or false
        if (inSanctuary or inPvP) and PD.QueueInspect then
            -- Check if unit still exists and is visible
            if UnitExists(unit) and InInspectRange(unit) then
                if PD.debugMode then PD.Debug("  -> Queueing HIGH PRIORITY inspection for " .. name .. " (visible and in range)") end
                PD.QueueInspect(name, unit, false)  -- false = enemy
            else
                if PD.debugMode then PD.Debug("  -> Cannot inspect " .. name .. " - out of range or not visible") end
            end
        end
    elseif not tonumber(gearData.avgIlvl) then
        if PD.debugMode then PD.Debug("ShowHighlight: Gear data exists but no avgIlvl for " .. name) end
    else
        if PD.debugMode then PD.Debug("ShowHighlight: Found gear data for " .. name .. " - ilvl: " .. tostring(gearData.avgIlvl)) end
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
        -- v4.3.2: the info card moved to the card stack (CardStack.lua).
        frame._infoBox:Hide()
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
            frame._ilvlText:SetText(InspectStatusText(guid, unit, inspectAllowedHere))
            frame._qualityText:SetText("")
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
            local deaths = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)) or 0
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
            if UnitExists(unit) and InInspectRange(unit) then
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
                frame._gankFlash = false
                frame._gankFlashTicker = PD.NewTicker(0.4, PD.HighlightGankFillTick, frame, "box ganker fill")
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
    if PD.CardStackUpdate then
        local rec = pvpRecord or (PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name))
        local tags = {}
        if PD.KOSGet and PD.KOSGet(name, guid) then tags[#tags + 1] = "|TInterface\\AddOns\\PlayerDetector\\Media\\KOSSkull:12:12|t" .. (PD.ColorHex and PD.ColorHex("kos") or "|cffff2020") .. "KOS|r" end
        if isPriority then tags[#tags + 1] = "|TInterface\\AddOns\\PlayerDetector\\Media\\Kill:12:12|t|cffff4040GANKER " .. tostring(rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or rec.killedUs or 0) or 0) .. "x|r" end
        if PD.IsSharedKOSName(name) then tags[#tags + 1] = "|TInterface\\AddOns\\PlayerDetector\\Media\\PinKOS:12:12|t|cffff9900SHARED KOS|r" end
        if PD.GuildWatchCheck then   -- v4.6.0: watched guild -> "<Guild>" tag + KOS-like alert
            local okG, gtag = pcall(PD.GuildWatchCheck, unit, name, guid, playerData.class, playerData.level)
            if okG and gtag then tags[#tags + 1] = gtag end
        end
        if isTargetingPlayer then tags[#tags + 1] = "|cffff8080TARGETING YOU|r" end
        if isStealthed then tags[#tags + 1] = "|cffcc66ffSTEALTH|r" end
        if isToxic then tags[#tags + 1] = "|cffaa00ffTOXIC|r" end
        local gearLine = frame._ilvlText and frame._ilvlText:GetText() or ""
        if hasRealData then
            local q = frame._qualityText and frame._qualityText:GetText() or ""
            local g = frame._gearTypeText and frame._gearTypeText:GetText() or ""
            gearLine = gearLine .. (q ~= "" and ("  " .. q) or "") .. (g ~= "" and ("  " .. g) or "")
        end
        pcall(PD.CardStackUpdate, guid, {
            name = name,
            class = playerData.class,
            level = playerData.level,
            spec = playerData.spec,
            threatScore = tonumber(threatScore) or 0,
            threatLine = frame._threatText and frame._threatText:GetText() or "",
            gearLine = gearLine,
            pvpLine = frame._pvpText and frame._pvpText:GetText() or "",
            engageLine = frame._friendlyEngageText and frame._friendlyEngageText:GetText() or "",
            tags = tags,
        })
    end
    -- v4.7.3: while an enemy player is targeted, only that unit keeps its
    -- on-screen box; the card above was still updated.
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then
        if PD.HideBoxKeepCard then PD.HideBoxKeepCard(unit) end
        frame:Hide()
        if frame._gankFlashTicker then frame._gankFlashTicker:Cancel(); frame._gankFlashTicker = nil end
        if frame._flashTicker then frame._flashTicker:Cancel(); frame._flashTicker = nil end
        if frame._stealthPulse then frame._stealthPulse:Cancel(); frame._stealthPulse = nil end
        if frame._targetLocatorArrow then frame._targetLocatorArrow:Hide() end
        if frame._targetingYouText then frame._targetingYouText:Hide() end
        if frame._facingArrow then frame._facingArrow:Hide() end
        ClearTrail(frame)
        if PD.boxByUnit then PD.boxByUnit[unit] = nil end
        BoxNote(unit, "card only (target-only boxes)")
        return
    end
    frame:Show()
    frame:SetAlpha(PD.BoxAlpha and PD.BoxAlpha() or 1)   -- v4.5.0: Layout tab opacity
    if PD.LevelTintBox then PD.LevelTintBox(frame, playerData and playerData.level) end   -- v4.6.0
    frame._unit = unit
    PD.boxByUnit[unit] = frame
    -- v4.4.0: the fast plain box (drawn synchronously on NAME_PLATE_UNIT_ADDED)
    -- and its anonymous card are replaced by the full box / real card.
    local plain = PD.plainBoxes[nameplate]
    if plain and plain ~= frame then plain:Hide() end
    if PD.CardStackDrop then pcall(PD.CardStackDrop, "unit:" .. tostring(unit)) end
    frame._cardKey = guid
    pcall(PD.ApplyTargetEmphasis, frame, emphasizeAsTarget)
    if PD.LiveRefreshUnitTags then pcall(PD.LiveRefreshUnitTags, unit) end
    BoxSig(frame, true, unit, nameplate, guid, name, playerData, threatScore, threatLabel,
        isPriority, pvpRecord, isToxic, isStealthed, partiallyVisible, isTargetingPlayer, emphasizeAsTarget)
    BoxNote(unit, "DRAWN (" .. tostring(frame._anchorMode) .. " mode)")
    if PD.debugMode then
        PD.Debug("ShowHighlight DRAWN: " .. tostring(name) .. " | reason=" .. tostring(gateReason or "allow"))
    end
    if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then
        ClearTrail(frame)
    else
        StartTrail(frame, unit)
    end
    if PD.debugMode then PD.Debug("Highlight frame shown for: " .. tostring(name) .. (isPriority and " (PRIORITY)" or "")) end
end

----------------------------------------------------------------------
-- Hide highlight
----------------------------------------------------------------------
function PD.HideHighlight(unit)
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then return end

    local byUnit = unit and PD.boxByUnit and PD.boxByUnit[unit]
    if byUnit then
        PD.boxByUnit[unit] = nil
        if byUnit._unit == unit then byUnit:Hide() end
    end
    if PD.CardStackRemove and unit then pcall(PD.CardStackRemove, "unit:" .. tostring(unit)) end
    local okP, nameplate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not okP or not nameplate then return end
    local plain = PD.plainBoxes and PD.plainBoxes[nameplate]
    if plain then plain:Hide() end

    local frame = PD.highlightFrames[nameplate]
    if frame then
        ClearTrail(frame)
        if frame._targetLocatorArrow then frame._targetLocatorArrow:Hide() end
        if frame._targetingYouText then frame._targetingYouText:Hide() end
        if frame._facingArrow then frame._facingArrow:Hide() end
        frame:Hide()
        if frame._flashTicker then frame._flashTicker:Cancel(); frame._flashTicker = nil end
        if frame._stealthPulse then frame._stealthPulse:Cancel(); frame._stealthPulse = nil end
        -- v4.3.2: keep the frame keyed by its nameplate and reuse it (re-anchored
        -- on the next show) instead of orphaning a new frame per recycle.

        -- Also clear GUID reference if available
        if frame._guid then
            PD.highlightsByGUID[frame._guid] = nil
            if PD.CardStackRemove then pcall(PD.CardStackRemove, frame._guid) end
        end

        PD.Debug("Highlight hidden and cleared")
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
        frame = PD.CreateOverlayFrame(PD.GetHighlightLayer())
        frame:SetFrameStrata("DIALOG")
        frame:SetFrameLevel(25)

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
    if not PD.AnchorToNameplate(frame, nameplate, "BOTTOM", "TOP", 0, 16) then return end

    frame._guid = guid
    frame._unit = unit
    PD.stealthMobHighlightsByGUID[guid] = nameplate

    if not frame._pulseTicker then
        frame._pulseTicker = PD.NewTicker(0.08, PD.HighlightDetectorPulseTick, frame, "detector pulse")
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
    if PD.stealthMobHighlightsByGUID then
        for k in pairs(PD.stealthMobHighlightsByGUID) do PD.stealthMobHighlightsByGUID[k] = nil end
    else
        PD.stealthMobHighlightsByGUID = {}
    end
end

----------------------------------------------------------------------
-- Handle nameplate added
----------------------------------------------------------------------
function PD.OnNameplateAdded(unit)
    local isPlayer, why = SafeBool(UnitIsPlayer, unit)
    if not isPlayer then
        BoxNote(unit, "skipped: not a player (" .. tostring(why or "UnitIsPlayer=false") .. ")")
        -- v4.4.0: unit info is often not ready on the first frame (stealth
        -- openers): retry next frame and on UNIT_NAME_UPDATE/FACTION/FLAGS.
        if isPlayer == nil and PD.LiveScheduleRetry then PD.LiveScheduleRetry(unit, "isPlayer unknown") end
        return
    end

    if PD.IsEnemyPlayer(unit) then
        -- v4.4.0: a cheap plain box SYNCHRONOUSLY first (no inspect, class,
        -- threat or throttle in the way); the full box replaces it below.
        if PD.LiveFastBox then pcall(PD.LiveFastBox, unit) end
        -- v4.3.6: the box first, and nothing below can stop it.
        local okShow, errShow = pcall(PD.ShowHighlight, unit)
        if not okShow then
            BoxNote(unit, "ShowHighlight error: " .. tostring(errShow))
            if PD.RecordAddonError then pcall(PD.RecordAddonError, "boxes", tostring(errShow)) end
        end
        if PD.LiveEnsureBox then pcall(PD.LiveEnsureBox, unit) end

        local name, realm = UnitName(unit)
        local rawGuid = UnitGUID(unit)
        if not Usable(name) or not Usable(rawGuid) then
            -- identity is secret here: box only, no records / alerts by name.
            -- v4.5.8: but still an (anonymous) spotted alert, so every enemy player
            -- plate alerts as soon as it appears; one shared cooldown (no GUID to key on).
            local now = GetTime()
            if not PD.IsInExcludedZone() and not (PD.IsInSanctuaryZone and PD.IsInSanctuaryZone())
                and (now - (PD.anonSpottedAt or -1e9)) >= (PD.ANON_SPOTTED_COOLDOWN or 15) then
                PD.anonSpottedAt = now
                PD.anonSpottedCount = (PD.anonSpottedCount or 0) + 1
                PD.Print(PD.ColorText("Enemy spotted:", 1, 0, 0) .. " enemy player (name hidden by the client)")
                if PD.PlayEnemyDetectedSound then PD.PlayEnemyDetectedSound() end
            end
            return
        end
        if not Usable(realm) then realm = nil end
        local guid = PD.GetCanonicalPlayerGUID(rawGuid)
        local _, class = UnitClass(unit)
        local level = PD.DisplayLevel(unit)
        local _, race = UnitRace(unit)
        if not Usable(class) then class = nil end
        if not Usable(race) then race = nil end
        if not Usable(level) then level = "??" end

        -- Record enemy
        PD.RecordEnemy(name, guid, class, level, race, realm)
        if PD.NoteKillerCandidate then PD.NoteKillerCandidate(unit, guid, name) end

        -- PRIORITY: Queue for inspection immediately if in range (event-driven)
        if PD.QueueInspect and InInspectRange(unit) then
            local needsInspection = true
            if PD.IsGearDataStale then
                needsInspection = PD.IsGearDataStale(name, guid)
            end

            if needsInspection then
                if PD.debugMode then PD.Debug("[NAMEPLATE] High-priority inspection queued for " .. name .. " (in range)") end
                PD.QueueInspect(name, unit, false)  -- false = enemy
            end
        end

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
                    if PD.PlayEnemyDetectedSound then
                        PD.PlayEnemyDetectedSound()
                    else
                        PlaySound(SOUNDKIT.RAID_WARNING or 8959)
                    end
                end
            end
        end

        -- Check if targeting us (CRITICAL in excluded zones)
        if UnitExists(unit .. "target") and SafeBool(UnitIsUnit, unit .. "target", "player") then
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
        if not Usable(name) or not Usable(guid) then return end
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
    else
        -- v4.4.0: a player that is neither enemy nor friend yet = faction not
        -- known on this frame (common right after a stealth break): retry.
        if PD.LiveScheduleRetry then PD.LiveScheduleRetry(unit, "faction unknown") end
    end
end

----------------------------------------------------------------------
-- v4.3.6: /pd debug boxes - why each plate did or didn't get a box, and a
-- test box at screen centre that proves the overlay layer renders.
----------------------------------------------------------------------
local function Fmt(v)
    if IsSecret(v) then return "<secret>" end
    if type(v) == "number" then return string.format("%.3f", v) end
    return tostring(v)
end

function PD.DiagnoseBoxUnit(unit)
    local r = {}
    if not SafeBool(UnitExists, unit) then return nil end
    local isPlayer, why = SafeBool(UnitIsPlayer, unit)
    r[#r + 1] = "player=" .. (isPlayer == nil and tostring(why) or tostring(isPlayer))
    if not isPlayer then return table.concat(r, " ") .. " -> SKIP (not a player)" end
    local enemy = PD.IsEnemyPlayer(unit)
    r[#r + 1] = "enemy=" .. tostring(enemy)
    local idSecret = C_Secrets and C_Secrets.ShouldUnitIdentityBeSecret and SafeBool(C_Secrets.ShouldUnitIdentityBeSecret, unit)
    r[#r + 1] = "identitySecret=" .. tostring(idSecret) .. " name=" .. (Usable(UnitName(unit)) and "ok" or "secret") .. " guid=" .. (Usable(UnitGUID(unit)) and "ok" or "secret")
    local allow, reason = true, "no gate"
    if PD.ShouldHighlightEnemyUnit then
        local ok, a, b = pcall(PD.ShouldHighlightEnemyUnit, unit)
        if ok then allow, reason = a, b else allow, reason = false, "gate error: " .. tostring(a) end
    end
    r[#r + 1] = "gate=" .. tostring(allow) .. "(" .. tostring(reason) .. ")"
    local okP, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not okP or not plate then
        r[#r + 1] = "plate=none (forbidden or not created)"
    else
        local forb = PD.IsForbiddenFrame(plate)
        r[#r + 1] = "plate=ok forbidden=" .. tostring(forb)
        local box = (PD.boxByUnit[unit]) or PD.highlightFrames[plate] or PD.plainBoxes[plate]
        if box then
            local w, h = box:GetWidth(), box:GetHeight()
            r[#r + 1] = string.format("box shown=%s visible=%s mode=%s size=%sx%s alpha=%s",
                tostring(box:IsShown()), tostring(box.IsVisible and box:IsVisible()), tostring(box._anchorMode),
                Fmt(w), Fmt(h), Fmt(box.GetEffectiveAlpha and box:GetEffectiveAlpha() or box:GetAlpha()))
        else
            r[#r + 1] = "box=none"
        end
    end
    return table.concat(r, " ")
end

function PD.ShowBoxTestBox(seconds)
    local layer = PD.GetHighlightLayer()
    local t = PD._boxTestFrame
    if not t then
        t = PD.CreateOverlayFrame(layer)
        t:SetSize(160, 70)
        t:SetFrameStrata("BACKGROUND")
        t:SetFrameLevel(20)
        local function edge(p1, p2, w, h)
            local e = t:CreateTexture(nil, "ARTWORK")
            e:SetColorTexture(0, 1, 0, 1)
            e:SetPoint(p1, t, p1, 0, 0); e:SetPoint(p2, t, p2, 0, 0)
            if w then e:SetWidth(w) end
            if h then e:SetHeight(h) end
        end
        edge("TOPLEFT", "TOPRIGHT", nil, 3); edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 3)
        edge("TOPLEFT", "BOTTOMLEFT", 3, nil); edge("TOPRIGHT", "BOTTOMRIGHT", 3, nil)
        local fs = t:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        fs:SetPoint("CENTER")
        fs:SetText("PlayerDetector\ntest box")
        PD._boxTestFrame = t
    end
    t:ClearAllPoints()
    t:SetPoint("CENTER", layer, "CENTER", 0, 120)
    t:Show()
    C_Timer.After(seconds or 8, function() if PD._boxTestFrame then PD._boxTestFrame:Hide() end end)
    return t
end

function PD.BoxDebugCommand(args)
    local sub = args and args[3] or ""
    if sub == "off" then
        PD.debugBoxes = false
        PD.Print("Box debug OFF")
        return
    end
    PD.debugBoxes = true
    local out = PD.Print
    local layer = PD.GetHighlightLayer()
    local ue = UIParent:GetEffectiveScale()
    out(string.format("boxes: overlay PDHighlightLayer shown=%s visible=%s strata=%s level=%s alpha=%s eff scale=%s (UIParent %s) size=%sx%s",
        tostring(layer:IsShown()), tostring(layer:IsVisible()), tostring(layer:GetFrameStrata()), tostring(layer:GetFrameLevel()),
        Fmt(layer:GetAlpha()), Fmt(layer:GetEffectiveScale()), Fmt(ue), Fmt(layer:GetWidth()), Fmt(layer:GetHeight())))
    out("boxes: layout opt-in template " .. (PD.GetOverlayTemplate() and (PD.GetOverlayTemplate() .. " used") or "not available on this client")
        .. (PD.boxStats.templateError and (" (error: " .. PD.boxStats.templateError .. ")") or ""))
    out(string.format("boxes: anchors refused %d, plate-parent fallbacks %d, both refused %d%s",
        PD.boxStats.anchorFailures, PD.boxStats.plateFallbacks, PD.boxStats.refused,
        PD.boxStats.lastAnchorError and (" | last: " .. PD.boxStats.lastAnchorError) or ""))
    local secrets = C_Secrets and C_Secrets.HasSecretRestrictions and SafeBool(C_Secrets.HasSecretRestrictions)
    out("boxes: client secret restrictions=" .. tostring(secrets) .. ", excluded zone=" .. tostring(PD.IsInExcludedZone and PD.IsInExcludedZone()))
    local n = 0
    for i = 1, 40 do
        local unit = "nameplate" .. i
        local d = PD.DiagnoseBoxUnit(unit)
        if d then n = n + 1; out("  " .. unit .. ": " .. d) end
    end
    if n == 0 then out("boxes: no nameplate units right now (enemy nameplates must be enabled: Interface > Names > Enemy Players / Shift+V)") end
    if PD.boxStats.reasons then
        local parts = {}
        for k, v in pairs(PD.boxStats.reasons) do parts[#parts + 1] = k .. " x" .. v end
        table.sort(parts)
        out("boxes: decisions so far: " .. table.concat(parts, "; "))
    end
    PD.ShowBoxTestBox(8)
    out("boxes: a green TEST BOX is shown above screen centre for 8 s. If you can't see it, the overlay layer itself isn't rendering.")
    out("boxes: debug ON - each plate's skip reason now prints as it happens (/pd debug boxes off).")
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Highlight.lua") end end
