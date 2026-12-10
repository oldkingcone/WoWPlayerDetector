----------------------------------------------------------------------
-- PlayerDetector v4.3.3 - Card focus: hover highlight + target card
--
-- 1. Hover: mousing over a card in the stack highlights that player in the
--    world: a pulsing glow, a thick class-coloured border and a chevron over
--    their highlight box (or nameplate), plus a thin tether line from the
--    card to the plate. No plate visible -> the card shows
--    "not in view - last seen 12s ago, Zone - Subzone" instead. No
--    edge-of-screen arrow: the direction to an enemy is not reliably
--    available, so it is not guessed.
-- 2. Target: when you target an enemy player, their card is shown beside
--    their highlight box (right by default, flips left / clamps near a screen
--    edge). The stack's card for that player gets a TARGET accent; if the
--    plate is not visible the stack card is the only (highlighted) copy.
--
-- Everything lives on PD.GetHighlightLayer() (a plain UIParent child), never
-- parented to a nameplate (see 4.3.2: children grow the nameplate stacking
-- bounds). Every update re-anchors with ClearAllPoints + SetPoint, so there
-- is nothing to accumulate.
--
-- v4.5.6: nothing here is ANCHORED to a box or a nameplate any more. The
-- client refuses a region (the tether Line) depending on a frame inside a
-- nameplate's dependency tree ("Line:SetEndPoint()(): Not allowed to depend
-- on Frame", 39x per hover in 4.5.5). The box / plate is only READ
-- (GetLeft/GetBottom/GetRight/GetTop x effective scale, secret-checked) and
-- the outline, the tether and the target card are placed relative to
-- UIParent. A shared-driver job ("card follow") re-places them every frame,
-- only while a card is hovered or the target card is shown, without garbage.
--
-- Nothing here is protected: no TargetUnit, no secure templates, no
-- attributes. Click-to-target lives in CardClick.lua (v4.6.0): a pool of
-- client secure buttons over the card slots, bound out of combat.
--
-- v4.6.0 hover marker: an arrow over the hovered enemy.
--   1. The card is resolved to its nameplate: by GUID (our box, then the
--      plate list), or for an identity-hidden card ("unit:nameplateN") by its
--      plate token (4.5.10 only matched GUIDs, so those cards always said
--      "not in view" while the enemy stood on screen).
--   2. Screen coordinates (plate, else box) are READ on the shared driver
--      and the arrow / outline / tether are placed relative to UIParent with
--      PD.GuardedAnchor (never anchored to a plate or box).
--   3. When the client hides those coordinates (GetLeft/GetTop/GetCenter are
--      SecretWhenAnchoringSecret; boxes are anchored to nameplates), 4.5.10
--      silently drew nothing. Now the arrow falls back to a texture OWNED by
--      the enemy's box (the box's own region, like its borders: nothing
--      depends on a nameplate-anchored frame from outside), and with no box
--      the card says "on screen - position hidden by the client" and the
--      radar locator points at them.
--   4. No plate: "not in view - last seen ..." on the card, and the radar
--      locator points to their last known direction.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before CardFocus.lua!") end

local GLOW = "Interface\\AddOns\\PlayerDetector\\Media\\HoverGlow"
local CHEVRON = "Interface\\AddOns\\PlayerDetector\\Media\\Chevron"
local WHITE = "Interface\\AddOns\\PlayerDetector\\Media\\White8"
local BORDER = 3
local TICK = 0.05
local TARGET_GAP = 8

local DEFAULTS = {
    cardHoverHighlight = true,
    targetCardEnabled = true,
    targetCardSide = "auto",   -- auto | right | left
    targetCardScale = 100,     -- percent
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local S = PD.cardStack
local F = PD.cardFocus or {}
PD.cardFocus = F

local function Usable(v)
    return not (issecretvalue and issecretvalue(v)) and v ~= nil
end

-- Cards are keyed by the addon's normalized GUID (Highlight.lua).
local function Norm(g)
    if not Usable(g) then return nil end
    if PD.NormalizePlayerGUID then
        local ok, n = pcall(PD.NormalizePlayerGUID, g)
        if ok and n then return n end
    end
    return string.upper(tostring(g))
end

----------------------------------------------------------------------
-- Nameplate / box lookup by GUID
----------------------------------------------------------------------
local function IsSecretVal(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local function SafeShown(f)
    if not f or type(f.IsShown) ~= "function" then return false end
    local ok, v = pcall(f.IsShown, f)
    return ok and v == true
end
local function PlateUnit(plate)
    if not plate then return nil end
    return plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
end

-- Returns nameplate, box (our highlight frame for it, if shown).
function PD.FindNamePlateByGUID(guid)
    if not guid then return nil end
    -- Our own boxes already know their GUID (no secret-value comparisons).
    if PD.highlightFrames then
        for plate, box in pairs(PD.highlightFrames) do
            if box and box._guid == guid and box:IsShown() and plate.IsShown and plate:IsShown() then
                return plate, box
            end
        end
    end
    if not (C_NamePlate and C_NamePlate.GetNamePlates) then return nil end
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    if not ok or type(plates) ~= "table" then return nil end
    for _, plate in ipairs(plates) do
        local unit = PlateUnit(plate)
        if unit then
            local okG, g = pcall(UnitGUID, unit)
            if okG and Usable(g) and Norm(g) == guid then
                local box = PD.highlightFrames and PD.highlightFrames[plate]
                if box and not (box._guid == guid and box:IsShown()) then box = nil end
                return plate, box
            end
        end
    end
    return nil
end

-- v4.6.0: card key -> nameplate, box, unit token. Handles identity-hidden
-- cards ("unit:nameplateN"), which have no GUID to match.
function PD.CardResolvePlate(key)
    if type(key) ~= "string" then return nil end
    if key:find("^unit:") then
        local unit = key:sub(6)
        if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return nil end
        local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
        if not ok or not plate or IsSecretVal(plate) then return nil end
        if plate.IsShown and not SafeShown(plate) then return nil end
        local box = PD.boxByUnit and PD.boxByUnit[unit]
        if not (box and box._cardKey == key and box._unit == unit and SafeShown(box)) then box = nil end
        return plate, box, unit
    end
    local plate, box = PD.FindNamePlateByGUID(key)
    if not plate then return nil end
    local unit = PlateUnit(plate)
    if box == nil and PD.boxByUnit and unit and type(unit) == "string" then
        local b = PD.boxByUnit[unit]
        if b and b._cardKey == key and SafeShown(b) then box = b end
    end
    return plate, box, unit
end

----------------------------------------------------------------------
-- Hover highlight
----------------------------------------------------------------------
local function HoverFrame()
    if F.hover then return F.hover end
    local layer = PD.GetHighlightLayer()
    local h = PD.CreateOverlayFrame and PD.CreateOverlayFrame(layer, "PDCardHoverHighlight") or CreateFrame("Frame", "PDCardHoverHighlight", layer)
    h:SetFrameStrata("HIGH")
    h:EnableMouse(false)
    h.glow = h:CreateTexture(nil, "BACKGROUND")
    h.glow:SetTexture(GLOW)
    h.glow:SetBlendMode("ADD")
    h.glow:SetPoint("TOPLEFT", h, "TOPLEFT", -14, 14)
    h.glow:SetPoint("BOTTOMRIGHT", h, "BOTTOMRIGHT", 14, -14)
    h.edges = {}
    for i = 1, 4 do
        local t = h:CreateTexture(nil, "BORDER")
        t:SetTexture(WHITE)
        h.edges[i] = t
    end
    h.edges[1]:SetPoint("TOPLEFT", h, "TOPLEFT", -BORDER, BORDER)
    h.edges[1]:SetPoint("TOPRIGHT", h, "TOPRIGHT", BORDER, BORDER)
    h.edges[1]:SetHeight(BORDER)
    h.edges[2]:SetPoint("BOTTOMLEFT", h, "BOTTOMLEFT", -BORDER, -BORDER)
    h.edges[2]:SetPoint("BOTTOMRIGHT", h, "BOTTOMRIGHT", BORDER, -BORDER)
    h.edges[2]:SetHeight(BORDER)
    h.edges[3]:SetPoint("TOPLEFT", h, "TOPLEFT", -BORDER, BORDER)
    h.edges[3]:SetPoint("BOTTOMLEFT", h, "BOTTOMLEFT", -BORDER, -BORDER)
    h.edges[3]:SetWidth(BORDER)
    h.edges[4]:SetPoint("TOPRIGHT", h, "TOPRIGHT", BORDER, BORDER)
    h.edges[4]:SetPoint("BOTTOMRIGHT", h, "BOTTOMRIGHT", BORDER, -BORDER)
    h.edges[4]:SetWidth(BORDER)
    h.chevron = h:CreateTexture(nil, "OVERLAY")
    h.chevron:SetTexture(CHEVRON)
    h.chevron:SetSize(26, 26)
    h.chevron:SetPoint("BOTTOM", h, "TOP", 0, 10)
    if layer.CreateLine then
        h.tether = layer:CreateLine(nil, "OVERLAY")
        h.tether:SetTexture(WHITE)
        h.tether:SetThickness(2)
        h.tether:Hide()
    end
    h:Hide()
    F.hover = h
    return h
end

local function ClassRGB(class)
    local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class or ""]
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function FormatAgo(sec)
    sec = math.max(0, math.floor(sec + 0.5))
    if sec < 60 then return sec .. "s" end
    if sec < 3600 then return math.floor(sec / 60) .. "m" end
    return math.floor(sec / 3600) .. "h"
end

function PD.CardNotInViewHint(c)
    if not c then return nil end
    local ago = c.updatedAt and FormatAgo(GetTime() - c.updatedAt) or "?"
    -- Subzone if known (most specific, and fits the 240 px card), else zone.
    local where = (c.subzone and c.subzone ~= "" and c.subzone) or (c.zone and c.zone ~= "" and c.zone) or nil
    return "|cffaaaaaanot in view - last seen " .. ago .. " ago" .. (where and (", " .. where) or "") .. "|r"
end

-- v4.6.0: the arrow over the enemy (UIParent coordinates) and the box-owned fallback arrow
local MARKER_SIZE = 40
local function MarkerFrame()
    if F.marker then return F.marker end
    local layer = PD.GetHighlightLayer()
    local m = PD.CreateOverlayFrame and PD.CreateOverlayFrame(layer, "PDCardHoverMarker") or CreateFrame("Frame", "PDCardHoverMarker", layer)
    m:SetFrameStrata("HIGH")
    m:EnableMouse(false)
    m:SetSize(MARKER_SIZE, MARKER_SIZE)
    m.arrow = m:CreateTexture(nil, "OVERLAY")
    m.arrow:SetTexture(CHEVRON)
    m.arrow:SetAllPoints(m)
    m:Hide()
    F.marker = m
    return m
end
local function BoxArrow(box)
    local t = box._pdHoverArrow
    if not t then
        t = box:CreateTexture(nil, "OVERLAY")
        t:SetTexture(CHEVRON)
        t:SetSize(MARKER_SIZE, MARKER_SIZE)
        t:Hide()
        box._pdHoverArrow = t
    end
    return t
end
local function Bob() return 4 + 6 * math.abs(math.sin((GetTime() - (F.hoverStart or 0)) * 4)) end

local function HideHoverVisual()
    local h = F.hover
    if h then
        h:Hide()
        if h.tether then h.tether:Hide() end
    end
    if F.marker then F.marker:Hide() end
    if F.boxArrow then F.boxArrow:Hide(); F.boxArrow = nil end
    F.hoverMode = nil
end

----------------------------------------------------------------------
-- v4.5.6: screen-coordinate placement (read the box / plate, never point at it)
----------------------------------------------------------------------
local function IsSecretV(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local function Scale(f)
    if not f or type(f.GetEffectiveScale) ~= "function" then return 1 end
    local ok, s = pcall(f.GetEffectiveScale, f)
    if ok and not IsSecretV(s) and type(s) == "number" and s > 0 then return s end
    return 1
end
local function Edge(f, m)
    local fn = f[m]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, f)
    if not ok or IsSecretV(v) or type(v) ~= "number" then return nil end
    return v
end
-- screen pixels: left, bottom, right, top (nil when missing / secret / refused)
local function PixRect(f)
    if not f then return nil end
    local l, b, r, t = Edge(f, "GetLeft"), Edge(f, "GetBottom"), Edge(f, "GetRight"), Edge(f, "GetTop")
    if not (l and b and r and t) then return nil end
    local s = Scale(f)
    return l * s, b * s, r * s, t * s
end
PD.CardFocusPixRect = PixRect
-- cover a pixel rect with frame f (points relative to UIParent, offsets in f's scale)
local function CoverRect(f, l, b, r, t)
    local s = Scale(f)
    f:ClearAllPoints()
    if not PD.GuardedAnchor("hoverOutline", f, "SetPoint", "BOTTOMLEFT", UIParent, "BOTTOMLEFT", l / s, b / s) then return false end
    f:SetSize(math.max(1, (r - l) / s), math.max(1, (t - b) / s))
    return true
end
-- tether from the card's right edge to the top centre of the pixel rect
local function PlaceTether(line, row, l, r, t)
    local rl, rb, rr, rt = PixRect(row)
    if not rl then return false end
    local s = Scale(line)
    if not PD.GuardedAnchor("tether", line, "SetStartPoint", "BOTTOMLEFT", UIParent, rr / s, (rb + rt) / 2 / s) then return false end
    return PD.GuardedAnchor("tether", line, "SetEndPoint", "BOTTOMLEFT", UIParent, (l + r) / 2 / s, t / s)
end
local function PlaceTargetCard(f, side, l, b, r, t)
    local s = Scale(f)
    local my = (b + t) / 2 / s
    f:ClearAllPoints()
    if side == "left" then
        return PD.GuardedAnchor("targetCard", f, "SetPoint", "RIGHT", UIParent, "BOTTOMLEFT", l / s - TARGET_GAP, my)
    end
    -- "right" and "clamp" (SetClampedToScreen keeps it on screen)
    return PD.GuardedAnchor("targetCard", f, "SetPoint", "LEFT", UIParent, "BOTTOMLEFT", r / s + TARGET_GAP, my)
end
-- arrow bottom-centre at screen pixel (x, y)
local function PlaceMarker(m, x, y)
    local sc = Scale(m)
    m:ClearAllPoints()
    return PD.GuardedAnchor("hoverMarker", m, "SetPoint", "BOTTOM", UIParent, "BOTTOMLEFT", x / sc, y / sc)
end
-- the plate's top centre if readable, else the anchor's
local function ArrowPoint(plate, l, r, t)
    local pl, _, pr, pt = PixRect(plate)
    if pl then return (pl + pr) / 2, pt end
    return (l + r) / 2, t
end
local function FollowHover()
    if not F.hoverGuid then return false end
    if F.hoverMode == "box" then
        local t, box = F.boxArrow, F.hoverAnchor
        if t and box then
            t:ClearAllPoints()
            t:SetPoint("BOTTOM", box, "TOP", 0, 24 + Bob())   -- the box's own texture, on the box
        end
        return true
    end
    if F.hoverMode ~= "coords" then return false end
    local h, a = F.hover, F.hoverAnchor
    if not (h and a and h:IsShown()) then return false end
    local l, b, r, t = PixRect(a)
    if not l or not CoverRect(h, l, b, r, t) then
        -- the client stopped giving coordinates: switch to the box arrow / hint on the next update
        HideHoverVisual()
        if PD.CardHoverUpdate then PD.CardHoverUpdate() end
        return F.hoverMode ~= nil
    end
    if h.tether then
        if F.hoverRow and PlaceTether(h.tether, F.hoverRow, l, r, t) then h.tether:Show() else h.tether:Hide() end
    end
    local m = F.marker
    if m then
        local ax, ay = ArrowPoint(F.hoverPlate, l, r, t)
        if PlaceMarker(m, ax, ay + Bob()) then m:Show() else m:Hide() end
    end
    return true
end
local function FollowTarget()
    local f, a = F.targetCard, F.targetAnchor
    if not (f and a and F.targetShownFor and f:IsShown()) then return false end
    local l, b, r, t = PixRect(a)
    if not l or not PlaceTargetCard(f, F.targetSide, l, b, r, t) then f:Hide(); return false end
    return true
end
function PD.CardFollowTick()
    local busy = FollowHover()
    if FollowTarget() then busy = true end
    if not busy then return PD.DRIVER_SLEEP end
end
local function WakeFollow()
    local j = F.followJob
    if j and not j:IsCancelled() then j:Resume() else F.followJob = PD.DriverEvery("card follow", 0, PD.CardFollowTick) end
end
local function SleepFollowIfIdle()
    local j = F.followJob
    if j and not F.hoverGuid and not F.targetShownFor then j:Sleep() end
end

local function SetHint(hint)
    if S.hoverHint ~= hint then
        S.hoverHint = hint
        PD.CardStackRender()
    end
end

-- Place (or re-place) the hover visuals for the hovered card. Returns true
-- when something is drawn in the world (arrow / outline).
local HIDDEN_HINT = "|cffaaaaaaon screen - position hidden by the client|r"
local HIDDEN_HINT_LOC = HIDDEN_HINT .. " |cff88ccff(radar points at them)|r"
local function UpdateHover()
    -- The stack re-sorts; follow whoever is under the mouse now.
    if F.hoverRow and F.hoverRow.guid and F.hoverRow.guid ~= F.hoverGuid then
        F.hoverGuid = F.hoverRow.guid
        S.hoverGuid, S.hoverHint = F.hoverGuid, nil
        HideHoverVisual()
    end
    local guid = F.hoverGuid
    if not guid then HideHoverVisual(); return false end
    local c = S.cards[guid]
    local plate, box, unit = PD.CardResolvePlate(guid)
    if not plate then
        HideHoverVisual()
        F.hoverPlate, F.hoverAnchor = nil, nil
        local located = PD.LocatorHover and PD.LocatorHover(guid, nil, c) or false
        -- the hint text changes once a second at most: rebuild it only then (no garbage per tick)
        local ago = (c and c.updatedAt) and math.floor(GetTime() - c.updatedAt) or -1
        if F.hintFor ~= guid or F.hintAgo ~= ago or F.hintLoc ~= located or S.hoverHint == nil then
            local hint = PD.CardNotInViewHint(c) or "|cffaaaaaanot in view|r"
            if located then hint = hint .. " |cff88ccff(radar: last direction)|r" end
            F.hintFor, F.hintAgo, F.hintLoc = guid, ago, located
            SetHint(hint)
        end
        return false
    end
    local r, g, bl = ClassRGB(c and c.class)
    local anchor = box or plate
    -- 1. screen coordinates (read only; placed relative to UIParent)
    local l, b, rr, tt = PixRect(anchor)
    if l then
        local h = HoverFrame()
        if CoverRect(h, l, b, rr, tt) then
            SetHint(nil)
            if PD.LocatorHoverEnd then PD.LocatorHoverEnd() end
            if F.boxArrow then F.boxArrow:Hide(); F.boxArrow = nil end
            for _, t in ipairs(h.edges) do t:SetVertexColor(r, g, bl, 1) end
            h.glow:SetVertexColor(r, g, bl, 1)
            h.chevron:Hide()   -- v4.6.0: the bigger arrow (marker) replaces it
            local pulse = 0.55 + 0.45 * math.sin((GetTime() - (F.hoverStart or 0)) * 6)
            h.glow:SetAlpha(pulse)
            h:Show()
            if h.tether then
                if F.hoverRow and PlaceTether(h.tether, F.hoverRow, l, rr, tt) then
                    h.tether:SetVertexColor(r, g, bl, 0.6)
                    h.tether:Show()
                else
                    h.tether:Hide()
                end
            end
            local m = MarkerFrame()
            m.arrow:SetVertexColor(r, g, bl, 1)
            local ax, ay = ArrowPoint(plate, l, rr, tt)
            if PlaceMarker(m, ax, ay + Bob()) then m:Show() else m:Hide() end
            F.hoverPlate, F.hoverAnchor, F.hoverMode = plate, anchor, "coords"
            WakeFollow()
            return true
        end
    end
    -- 2. coordinates hidden by the client: an arrow owned by the enemy's box
    if F.hover then F.hover:Hide(); if F.hover.tether then F.hover.tether:Hide() end end
    if F.marker then F.marker:Hide() end
    if box then
        local t = BoxArrow(box)
        if F.boxArrow and F.boxArrow ~= t then F.boxArrow:Hide() end
        t:SetVertexColor(r, g, bl, 1)
        t:ClearAllPoints()
        t:SetPoint("BOTTOM", box, "TOP", 0, 24 + Bob())
        t:Show()
        F.boxArrow = t
        SetHint(nil)
        if PD.LocatorHoverEnd then PD.LocatorHoverEnd() end
        F.hoverPlate, F.hoverAnchor, F.hoverMode = plate, box, "box"
        WakeFollow()
        return true
    end
    -- 3. a plate but no box and no coordinates: say so, let the radar point
    F.hoverPlate, F.hoverAnchor, F.hoverMode = plate, nil, "hidden"
    local located = PD.LocatorHover and PD.LocatorHover(guid, unit, c) and true or false
    SetHint(located and HIDDEN_HINT_LOC or HIDDEN_HINT)   -- constant strings: no garbage per tick
    return false
end
PD.CardHoverUpdate = UpdateHover

function PD.CardHoverStart(guid, row)
    if not guid or not PD.GetSetting("cardHoverHighlight") then return end
    if F.hoverGuid and F.hoverGuid ~= guid then HideHoverVisual() end
    F.hoverGuid, F.hoverRow, F.hoverStart = guid, row, GetTime()
    S.hoverGuid = guid
    UpdateHover()
    if F.hoverTicker then F.hoverTicker:Cancel() end
    F.hoverTicker = PD.NewTicker(TICK, UpdateHover, nil, "card hover")
end

function PD.CardHoverEnd(guid)
    if guid and F.hoverGuid and guid ~= F.hoverGuid then return end
    if F.hoverTicker then F.hoverTicker:Cancel(); F.hoverTicker = nil end
    F.hoverGuid, F.hoverRow, F.hoverPlate, F.hoverAnchor = nil, nil, nil, nil
    local hadHint = S.hoverHint ~= nil
    S.hoverGuid, S.hoverHint = nil, nil
    HideHoverVisual()
    if PD.LocatorHoverEnd then PD.LocatorHoverEnd() end
    SleepFollowIfIdle()
    if hadHint then PD.CardStackRender() end
end

----------------------------------------------------------------------
-- Target card beside the box
----------------------------------------------------------------------
local function TargetCard()
    if F.targetCard then return F.targetCard end
    local layer = PD.GetHighlightLayer()
    local holder = PD.CreateOverlayFrame and PD.CreateOverlayFrame(layer, "PDTargetCard") or CreateFrame("Frame", "PDTargetCard", layer)
    holder:SetFrameStrata("MEDIUM")
    holder:SetClampedToScreen(true)
    holder:EnableMouse(false)
    local dims = PD.CARD_STACK_DIMENSIONS
    holder:SetSize(dims.width, dims.height)
    holder.card = PD.CardStackBuildCard(holder)
    holder.card:SetAllPoints(holder)
    holder:Hide()
    F.targetCard = holder
    PD.TargetCardApplyScale()
    return holder
end

function PD.TargetCardApplyScale()
    local f = F.targetCard
    if not f then return end
    local pct = math.max(50, math.min(200, tonumber(PD.GetSetting("targetCardScale")) or 100))
    f:SetScale(pct / 100)
end

-- Pure side choice in screen pixels. Returns "right", "left" or "clamp".
function PD.TargetCardChooseSide(anchorLeft, anchorRight, cardW, screenW, pref, gap)
    gap = gap or TARGET_GAP
    local fitsRight = anchorRight + gap + cardW <= screenW
    local fitsLeft = anchorLeft - gap - cardW >= 0
    if pref == "right" then return "right" end
    if pref == "left" then return "left" end
    if fitsRight then return "right" end
    if fitsLeft then return "left" end
    return "clamp"
end

local function Px(frame, method)
    if not frame or type(frame[method]) ~= "function" then return nil end
    local ok, v = pcall(frame[method], frame)
    if not ok or type(v) ~= "number" or (issecretvalue and issecretvalue(v)) then return nil end
    local okS, sc = pcall(frame.GetEffectiveScale, frame)
    return v * ((okS and type(sc) == "number") and sc or 1)
end

local function IsEnemyPlayerTarget()
    if not (UnitExists and UnitExists("target")) then return false end
    local okP, isPlayer = pcall(UnitIsPlayer, "target")
    local okA, canAttack = pcall(UnitCanAttack, "player", "target")
    return okP and okA and Usable(isPlayer) and Usable(canAttack) and isPlayer and canAttack or false
end

local function TargetRecord(guid)
    local c = S.cards[guid]
    if c then return c end
    local okN, name = pcall(UnitName, "target")
    local okC, _, class = pcall(UnitClass, "target")
    local okL, level = pcall(UnitLevel, "target")
    return { guid = guid, name = okN and Usable(name) and name or "?", class = okC and Usable(class) and class or nil,
        level = okL and Usable(level) and level or nil, gearLine = "", threatLine = "" }
end

local NO_OPTS = {}
local function HideTargetCard()
    if F.targetCard then F.targetCard:Hide(); F.targetCard._card = nil end
    F.targetShownFor, F.targetSide, F.targetAnchor = nil, nil, nil
    SleepFollowIfIdle()
end

-- v4.3.7 (/pd selftest): a demo target card beside an anchor frame.
function PD.TargetCardTest(anchor, seconds)
    local f = TargetCard()
    PD.CardStackFillCard(f.card, { guid = "TEST-TARGET", name = "Testtarget", class = "ROGUE", level = 60, spec = "Subtlety",
        threatLine = "|cffff8000Threat: High|r", gearLine = "iLvl: test card", tags = {} }, { target = true })
    -- v4.5.6: beside the anchor by its screen rect (never a point onto a box / plate)
    local l, b, r, t = PixRect(anchor)
    if not (l and PlaceTargetCard(f, "right", l, b, r, t)) then
        f:ClearAllPoints()
        f:SetPoint("CENTER", UIParent, "CENTER", 200, 120)
    end
    f:SetAlpha(1)
    f:Show()
    F.targetTestUntil = GetTime() + (seconds or 8)
    C_Timer.After(seconds or 8, function()
        F.targetTestUntil = nil
        if F.targetShownFor == nil and F.targetCard then F.targetCard:Hide() end
    end)
    return f
end

-- Re-evaluate the target card. Returns the side used, or nil if hidden.
function PD.TargetCardUpdate()
    if F.targetTestUntil and GetTime() < F.targetTestUntil then return nil end
    local guid = nil
    if IsEnemyPlayerTarget() then
        local okG, g = pcall(UnitGUID, "target")
        if okG and Usable(g) then guid = Norm(g) end
    end
    if S.targetGuid ~= guid then
        S.targetGuid = guid
        PD.CardStackRender()
    end
    if not guid or not PD.GetSetting("targetCardEnabled") then HideTargetCard(); return nil end
    local plate
    if C_NamePlate and C_NamePlate.GetNamePlateForUnit then
        local ok, p = pcall(C_NamePlate.GetNamePlateForUnit, "target")
        if ok then plate = p end
    end
    if not plate or (plate.IsShown and not plate:IsShown()) then
        HideTargetCard()   -- fallback: the TARGET accent on the stack card
        return nil
    end
    local box = PD.highlightFrames and PD.highlightFrames[plate]
    local anchor = (box and box._guid == guid and box:IsShown()) and box or plate
    local f = TargetCard()
    -- v4.4.1: refill only when the card changed (this runs 10x/s while targeting)
    local rec = TargetRecord(guid)
    local gen = PD.settingsGen or 0
    if f._card ~= rec or rec.ver == nil or f._ver ~= rec.ver or f._gen ~= gen then
        PD.CardStackFillCard(f.card, rec, NO_OPTS)
        f._card, f._ver, f._gen = rec, rec.ver, gen
    end
    local cardW = PD.CARD_STACK_DIMENSIONS.width * Scale(f)
    local screenW = Px(UIParent, "GetWidth") or 1920
    -- v4.5.6: the box / plate rect is read (screen pixels), the card is placed
    -- relative to UIParent; the "card follow" job keeps it beside the box
    local left, bottom, right, top = PixRect(anchor)
    if not left then HideTargetCard(); return nil end
    local pref = PD.GetSetting("targetCardSide")
    local side = PD.TargetCardChooseSide(left, right, cardW, screenW, pref, TARGET_GAP)
    if not PlaceTargetCard(f, side, left, bottom, right, top) then HideTargetCard(); return nil end
    f:SetAlpha(1)
    f:Show()
    F.targetShownFor, F.targetSide, F.targetAnchor = guid, side, anchor
    WakeFollow()
    return side
end

-- v4.4.1: shared-driver job (sleeps while no enemy is targeted)
function PD.TargetCardTick()
    if not S.targetGuid and not F.targetShownFor then
        if F.targetTicker then F.targetTicker:Cancel(); F.targetTicker = nil end
        return
    end
    PD.TargetCardUpdate()
end

function PD.TargetCardOnTargetChanged()
    PD.TargetCardUpdate()
    if S.targetGuid then
        if F.targetTicker and not F.targetTicker:IsCancelled() then
            F.targetTicker:Resume()
        else
            F.targetTicker = PD.DriverEvery("target card", 0.1, PD.TargetCardTick)
        end
    elseif F.targetTicker then
        F.targetTicker:Cancel(); F.targetTicker = nil
    end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_TARGET_CHANGED")
ev:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
ev:RegisterEvent("NAME_PLATE_UNIT_ADDED")
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_TARGET_CHANGED" then
        PD.TargetCardOnTargetChanged()
    elseif S.targetGuid or F.targetShownFor then
        PD.TargetCardUpdate()
    end
    if F.hoverGuid then UpdateHover() end
end)
PD._cardFocusEventFrame = ev

----------------------------------------------------------------------
-- Commands (/pd cards target ..., /pd cards hover ...)
----------------------------------------------------------------------
function PD.CardFocusCommand(args)
    local what, sub, val = args[2], args[3] or "", args[4]
    if what == "hover" then
        if sub == "on" or sub == "off" then
            PD.SetSetting("cardHoverHighlight", sub == "on")
            if sub == "off" then PD.CardHoverEnd() end
            PD.Print("Card hover highlight " .. (sub == "on" and "ON" or "OFF") .. ".")
        else
            PD.Print("Usage: /pd cards hover on|off")
        end
        return
    end
    if sub == "on" or sub == "off" then
        PD.SetSetting("targetCardEnabled", sub == "on")
        PD.TargetCardUpdate()
        PD.Print("Target card beside the box " .. (sub == "on" and "ON" or "OFF") .. ".")
    elseif sub == "side" and (val == "auto" or val == "left" or val == "right") then
        PD.SetSetting("targetCardSide", val)
        PD.TargetCardUpdate()
        PD.Print("Target card side: " .. val .. ".")
    elseif sub == "scale" and tonumber(val) then
        PD.SetSetting("targetCardScale", math.max(50, math.min(200, math.floor(tonumber(val)))))
        PD.TargetCardApplyScale()
        PD.TargetCardUpdate()
        PD.Print("Target card scale " .. PD.GetSetting("targetCardScale") .. "%.")
    else
        PD.Print("Usage: /pd cards target on|off|side auto|left|right|scale 50-200")
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("CardFocus.lua") end end
