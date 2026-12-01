----------------------------------------------------------------------
-- PlayerDetector v4.3.8 - Minimap button (self-contained; LibDBIcon is not
-- bundled) + Addon Compartment entry.
--   * Media\MinimapIcon on a standard tracking-border button.
--   * Drag it around the minimap edge; the angle is saved (minimapAngle).
--     Round, square, corner, side and tricorner minimaps are handled through
--     the GetMinimapShape() convention used by minimap addons (ROUND when the
--     function is absent, which is the stock round minimap).
--   * Left-click: toggle the PvP stats window.  Right-click: Appearance & Sounds window.
--   * Option "Show the minimap button" + /pd minimap [show|hide|toggle|reset].
--   * Addon Compartment: Forever's Blizzard_Minimap loads the Mainline
--     AddonCompartment.lua (RegisterAddons reads ## AddonCompartmentFunc from
--     the TOC) with the Camelot override, so the TOC registers the globals
--     below; the entry calls func(addonName, mouseButton).
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before MinimapButton.lua!") end

local DEFAULTS = {
    minimapButton = true,   -- show the minimap button
    minimapAngle = 225,     -- degrees, 0 = east (right), counter-clockwise
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local ICON = (PD.MEDIA and PD.MEDIA.minimapIcon) or "Interface\\AddOns\\PlayerDetector\\Media\\MinimapIcon"
local BORDER = "Interface\\Minimap\\MiniMap-TrackingBorder"          -- GroupLootFrame.xml / HelpPlate.xml
local BACKGROUND = "Interface\\Minimap\\UI-Minimap-Background"       -- Blizzard_WorldMapTemplates.xml
local HIGHLIGHT = "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight" -- CommunitiesFrame.xml

-- Which quadrants are round for each minimap shape (same table as LibDBIcon).
-- Quadrant index: 1 = right-bottom, 2 = left-bottom, 3 = right-top, 4 = left-top.
local SHAPES = {
    ["ROUND"] = { true, true, true, true },
    ["SQUARE"] = { false, false, false, false },
    ["CORNER-TOPLEFT"] = { false, false, false, true },
    ["CORNER-TOPRIGHT"] = { false, false, true, false },
    ["CORNER-BOTTOMLEFT"] = { false, true, false, false },
    ["CORNER-BOTTOMRIGHT"] = { true, false, false, false },
    ["SIDE-LEFT"] = { false, true, false, true },
    ["SIDE-RIGHT"] = { true, false, true, false },
    ["SIDE-TOP"] = { false, false, true, true },
    ["SIDE-BOTTOM"] = { true, true, false, false },
    ["TRICORNER-TOPLEFT"] = { false, true, true, true },
    ["TRICORNER-TOPRIGHT"] = { true, false, true, true },
    ["TRICORNER-BOTTOMLEFT"] = { true, true, false, true },
    ["TRICORNER-BOTTOMRIGHT"] = { true, true, true, false },
}
PD.MINIMAP_SHAPES = SHAPES

function PD.GetMinimapShapeSafe()
    local shape = "ROUND"
    local getShape = rawget(_G, "GetMinimapShape")   -- defined by minimap addons, absent on the stock UI
    if type(getShape) == "function" then
        local ok, s = pcall(getShape)
        if ok and type(s) == "string" and SHAPES[s] then shape = s end
    end
    return shape
end

-- Pure math: offset of the button centre from the minimap centre.
-- halfW/halfH = minimap half size plus the edge offset.
function PD.MinimapButtonOffset(angleDeg, halfW, halfH, shape)
    local rad = math.rad(angleDeg or 0)
    local x, y = math.cos(rad), math.sin(rad)
    local q = 1
    if x < 0 then q = q + 1 end
    if y > 0 then q = q + 2 end
    local quads = SHAPES[shape or "ROUND"] or SHAPES.ROUND
    if quads[q] then
        return x * halfW, y * halfH
    end
    -- Square corner: push out along the diagonal, then clamp to the square edge.
    local diagW = math.sqrt(2 * halfW * halfW) - 10
    local diagH = math.sqrt(2 * halfH * halfH) - 10
    x = math.max(-halfW, math.min(x * diagW, halfW))
    y = math.max(-halfH, math.min(y * diagH, halfH))
    return x, y
end

-- Pure math: the angle (degrees, 0..360) of a point relative to a centre.
function PD.MinimapAngleFromPoint(px, py, cx, cy)
    local a = math.deg(math.atan2(py - cy, px - cx))
    return a % 360
end

local button
local M = PD.minimapState or { mode = nil, reason = nil, places = 0, lastRadius = nil, errors = {} }
PD.minimapState = M

local MINIMAP_DEFAULT_SIZE = 198   -- Blizzard_Minimap/Mainline/Minimap.xml (loaded for camelot): <Size x="198" y="198"/>

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end
local function B(v) if Usable(v) and type(v) == "boolean" then return v end return nil end
local function Num(v) if Usable(v) and type(v) == "number" and v == v then return v end return nil end
local function Call(obj, method, ...)
    if not obj or type(obj[method]) ~= "function" then return nil end
    local ok, a, b, c, d, e = pcall(obj[method], obj, ...)
    if not ok then return nil end
    return a, b, c, d, e
end
local function Note(msg)
    M.errors[#M.errors + 1] = msg
    if #M.errors > 8 then table.remove(M.errors, 1) end
end

-- Minimap size for the radius. v4.3.7 used (GetWidth() or 140): a 0 width (minimap not
-- laid out yet) gave a 5 px radius and a secret width threw. Now: a usable size > 20,
-- else the stock 198.
function PD.MinimapSizeSafe()
    local w = Num(Call(Minimap, "GetWidth"))
    local h = Num(Call(Minimap, "GetHeight"))
    local src = "Minimap:GetWidth/GetHeight"
    if not w or w < 20 then w = MINIMAP_DEFAULT_SIZE; src = "default 198 (GetWidth unusable)" end
    if not h or h < 20 then h = w end
    return w, h, src
end

-- v4.4.4: minimap button collectors. Button bags (MinimapButtonBag / MBB, MinimapButtonButton,
-- Minimap Button Bag Reborn, Minimap Button Frame, HidingBar), minimap addons (SexyMap) and
-- broker bars (ButtonBin, Bazooka, Titan Panel, ChocolateBar) take minimap buttons into their
-- own frames or hide them. When that happens we leave the button where the bag put it.
PD.MINIMAP_BAG_ADDONS = {
    { "MBB", "MinimapButtonBag (MBB)" }, { "MinimapButtonBag", "MinimapButtonBag" },
    { "MinimapButtonBagReborn", "Minimap Button Bag Reborn" }, { "MinimapButtonButton", "MinimapButtonButton" },
    { "MinimapButtonFrame", "Minimap Button Frame" }, { "MBF", "Minimap Button Frame" },
    { "HidingBar", "HidingBar" }, { "SexyMap", "SexyMap" }, { "ButtonBin", "ButtonBin" },
    { "Bazooka", "Bazooka" }, { "Titan", "Titan Panel" }, { "TitanPanel", "Titan Panel" },
    { "ChocolateBar", "ChocolateBar" },
}
local function AddOnLoaded(name)
    local api = rawget(_G, "C_AddOns")
    local fn = (type(api) == "table" and api.IsAddOnLoaded) or rawget(_G, "IsAddOnLoaded")
    if type(fn) ~= "function" then return false end
    local ok, a, b = pcall(fn, name)
    if not ok then return false end
    return (B(a) == true) or (B(b) == true)
end
-- title, folder of the first loaded button-collector addon, or nil
function PD.MinimapBagAddon()
    for _, e in ipairs(PD.MINIMAP_BAG_ADDONS) do
        if AddOnLoaded(e[1]) then return e[2], e[1] end
    end
    return nil
end
local function FirstName(frame)
    local a, n = frame, 0
    while a and n < 20 do
        local nm = Call(a, "GetName")
        if Usable(nm) and type(nm) == "string" and nm ~= "" then return nm end
        a = Call(a, "GetParent"); n = n + 1
    end
    return "an unnamed frame"
end
local function HomeFrame(f)
    return f ~= nil and (f == M.parent or f == Minimap or f == UIParent or f == rawget(_G, "MinimapCluster"))
end
-- Name of the frame that took the button (and "parent" / "anchor"), or nil when it is
-- still ours: parented to Minimap (or UIParent in absolute mode) and anchored to it.
function PD.MinimapButtonCollectedBy(b)
    b = b or button
    if not b then return nil end
    local parent = Call(b, "GetParent")
    if parent ~= nil and parent ~= M.parent then return FirstName(parent), "parent" end
    if (Num(Call(b, "GetNumPoints")) or 0) > 0 then
        local _, rel = Call(b, "GetPoint", 1)
        if rel ~= nil and not HomeFrame(rel) then return FirstName(rel), "anchor" end
    end
    return nil
end

-- The frame the button is parented to (Minimap on the stock UI). Exposed for the selftest.
function PD.MinimapButtonExpectedParent()
    return M.parent
end

function PD.MinimapButtonPlace()
    if not button then return end
    -- v4.4.4: a button bag owns it now; never pull it back onto the minimap
    local by = PD.MinimapButtonCollectedBy(button)
    M.collectedBy = by
    if by then return end
    local angle = tonumber(PD.GetSetting("minimapAngle")) or DEFAULTS.minimapAngle
    local w, h = PD.MinimapSizeSafe()
    local halfW, halfH = w / 2 + 5, h / 2 + 5
    local shape = PD.GetMinimapShapeSafe()
    local x, y = PD.MinimapButtonOffset(angle, halfW, halfH, shape)
    M.lastRadius, M.lastAngle, M.lastShape, M.places = halfW, angle, shape, M.places + 1
    button:ClearAllPoints()
    local placed = false
    if M.mode ~= "absolute" and Minimap then
        local ok, err = pcall(button.SetPoint, button, "CENTER", Minimap, "CENTER", x, y)
        if ok then placed = true else Note("SetPoint to Minimap refused: " .. tostring(err)) end
    end
    if not placed then
        -- Absolute fallback: same offset from the minimap centre, in UIParent coordinates.
        M.mode = "absolute"
        local cx, cy = Call(Minimap, "GetCenter")
        cx, cy = Num(cx), Num(cy)
        local ms = Num(Call(Minimap, "GetEffectiveScale")) or 1
        local bs = Num(Call(button, "GetEffectiveScale")) or 1
        if cx and cy then
            button:SetPoint("CENTER", UIParent, "BOTTOMLEFT", (cx + x) * ms / bs, (cy + y) * ms / bs)
        else
            button:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -180, -200)
            Note("minimap centre unreadable; parked under the minimap corner")
        end
    end
    button._x, button._y = x, y
end

local function OnDragUpdate(self)
    local mx, my = Call(Minimap, "GetCenter")
    mx, my = Num(mx), Num(my)
    if not mx then return end
    local scale = Num(Call(Minimap, "GetEffectiveScale")) or 1
    local px, py = GetCursorPosition()
    px, py = px / scale, py / scale
    PD.SetSetting("minimapAngle", PD.MinimapAngleFromPoint(px, py, mx, my))
    PD.MinimapButtonPlace()
end

function PD.MinimapButtonTooltip(owner)
    local tip = GameTooltip
    if not tip then return end
    tip:SetOwner(owner, "ANCHOR_LEFT")
    tip:SetText("PlayerDetector " .. tostring(PD.ADDON_VERSION or ""), 1, 0.82, 0)
    local nearby = 0
    for _ in pairs((PD.cardStack and PD.cardStack.cards) or {}) do nearby = nearby + 1 end
    if nearby > 0 then tip:AddLine("Enemies nearby: " .. nearby, 1, 0.3, 0.3) end
    tip:AddLine("Left-click: PvP stats window", 1, 1, 1)
    tip:AddLine("Right-click: appearance & sounds (/pd config)", 1, 1, 1)
    tip:AddLine("Drag: move around the minimap", 0.7, 0.7, 0.7)
    tip:AddLine("/pd minimap hide - hide this button", 0.7, 0.7, 0.7)
    tip:Show()
end

function PD.MinimapButtonClick(mouseButton)
    if mouseButton == "RightButton" then   -- v4.5.0: the Appearance & Sounds window
        if PD.OpenConfig then PD.OpenConfig() elseif PD.OpenOptions then PD.OpenOptions() end
    else
        if PD.ShowStatsWindow then PD.ShowStatsWindow() end
    end
end

function PD.CreateMinimapButton()
    if button then return button end
    -- Parent: Minimap (global on Forever: Blizzard_Minimap/Mainline/Minimap.xml, loaded for
    -- the camelot game type). If that is missing or refused, UIParent with absolute placement.
    local b, parent
    if Minimap then
        local ok, res = pcall(CreateFrame, "Button", "PlayerDetectorMinimapButton", Minimap)
        if ok and res then b, parent, M.mode = res, Minimap, "minimap"
        else Note("CreateFrame on Minimap failed: " .. tostring(res)) end
    else
        Note("global Minimap is missing")
    end
    if not b then
        b = _G.PlayerDetectorMinimapButton or CreateFrame("Button", "PlayerDetectorMinimapButton", UIParent)
        parent, M.mode = UIParent, "absolute"
    end
    M.parent = parent
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel((Num(Call(parent, "GetFrameLevel")) or 1) + 8)
    b:SetClampedToScreen(true)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture(HIGHLIGHT)

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture(BACKGROUND)
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -5)
    b.background = bg

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(ICON)
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -6)
    b.icon = icon

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture(BORDER)
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)
    b.border = border

    b:SetScript("OnClick", function(self, mouseButton) PD.MinimapButtonClick(mouseButton) end)
    b:SetScript("OnEnter", function(self) if not self.dragging then PD.MinimapButtonTooltip(self) end end)
    b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    b:SetScript("OnDragStart", function(self)
        if PD.MinimapButtonCollectedBy(self) then return end   -- v4.4.4: the bag handles it
        self.dragging = true
        if GameTooltip then GameTooltip:Hide() end
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    b:SetScript("OnDragStop", function(self)
        self.dragging = nil
        self:SetScript("OnUpdate", nil)
        PD.MinimapButtonPlace()
    end)
    button = b
    PD.minimapButton = b
    PD.MinimapButtonPlace()
    return b
end

-- force = an explicit user action (/pd minimap show, the option). Without it, a button a
-- bag addon collected or hid is left alone (v4.4.4).
function PD.MinimapButtonUpdate(force)
    if PD.GetSetting("minimapButton") == false then
        if button then button:Hide() end
        return
    end
    if button and force ~= true then
        if PD.MinimapButtonCollectedBy(button) then return button end
        if B(Call(button, "IsShown")) == false and PD.MinimapBagAddon() then return button end
    end
    local b = PD.CreateMinimapButton()
    if b then
        PD.MinimapButtonPlace()
        b:SetAlpha(1)
        b:Show()
    end
end

PD.RegisterLoadHook("minimap-button", function() PD.MinimapButtonUpdate() end)

-- v4.3.8: re-place once the world (and the minimap layout) is up, and whenever the
-- minimap is resized; the ADDON_LOADED placement may run before the minimap is sized.
do
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("PLAYER_ENTERING_WORLD")
    ev:SetScript("OnEvent", function()
        if not button then return end
        local ok, err = pcall(PD.MinimapButtonUpdate)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("minimap-button", err) end
    end)
    if Minimap and Minimap.HookScript then
        pcall(Minimap.HookScript, Minimap, "OnSizeChanged", function()
            if button and M.mode == "minimap" then pcall(PD.MinimapButtonPlace) end
        end)
    end
end

-- Why isn't the button where it should be? Returns ok, list of problems, facts table.
function PD.MinimapButtonDiagnose()
    local f = { setting = PD.GetSetting("minimapButton") ~= false, mode = M.mode, places = M.places }
    f.bagAddon = PD.MinimapBagAddon()
    local problems = {}
    local b = _G.PlayerDetectorMinimapButton
    f.minimapExists = Minimap ~= nil
    if Minimap then
        f.minimapShown = B(Call(Minimap, "IsShown"))
        f.minimapVisible = B(Call(Minimap, "IsVisible"))
        f.minimapW, f.minimapH, f.sizeSource = PD.MinimapSizeSafe()
    end
    f.shape = PD.GetMinimapShapeSafe()
    f.getMinimapShape = type(rawget(_G, "GetMinimapShape")) == "function"
    f.radius, f.angle = M.lastRadius, tonumber(PD.GetSetting("minimapAngle")) or DEFAULTS.minimapAngle
    if not b then
        problems[#problems + 1] = "not created" .. (M.errors[1] and (" (" .. M.errors[#M.errors] .. ")") or "")
        return false, problems, f
    end
    local parent = Call(b, "GetParent")
    f.parent = parent and (Call(parent, "GetName") or tostring(parent)) or "nil"
    f.expectedParent = M.parent and (Call(M.parent, "GetName") or "?") or "nil"
    f.reparented = parent ~= M.parent
    f.collectedBy, f.collectedHow = PD.MinimapButtonCollectedBy(b)
    f.name = Call(b, "GetName")
    f.hasClick = type(Call(b, "GetScript", "OnClick")) == "function"
    f.hasIcon = b.icon ~= nil and Call(b.icon, "GetTexture") ~= nil
    f.shown, f.visible = B(Call(b, "IsShown")), B(Call(b, "IsVisible"))
    f.w, f.h = Num(Call(b, "GetWidth")), Num(Call(b, "GetHeight"))
    f.numPoints = Num(Call(b, "GetNumPoints")) or 0
    if f.numPoints > 0 then
        local p, rel, rp, x, y = Call(b, "GetPoint", 1)
        f.point = string.format("%s -> %s %s %.1f, %.1f", tostring(p), rel and (Call(rel, "GetName") or "?") or "nil",
            tostring(rp), Num(x) or 0, Num(y) or 0)
    end
    f.scale = Num(Call(b, "GetEffectiveScale"))
    f.uiScale = Num(Call(UIParent, "GetEffectiveScale"))
    f.strata, f.level = tostring(Call(b, "GetFrameStrata")), Num(Call(b, "GetFrameLevel"))
    if Minimap then f.minimapStrata, f.minimapLevel = Call(Minimap, "GetFrameStrata"), Num(Call(Minimap, "GetFrameLevel")) end
    f.alpha, f.effAlpha = Num(Call(b, "GetAlpha")), Num(Call(b, "GetEffectiveAlpha"))
    f.left, f.top = Num(Call(b, "GetLeft")), Num(Call(b, "GetTop"))
    f.hiddenAncestor = nil
    local a, n = parent, 0
    while a and n < 30 do
        if B(Call(a, "IsShown")) == false then f.hiddenAncestor = Call(a, "GetName") or tostring(a); break end
        a = Call(a, "GetParent"); n = n + 1
    end
    if not f.setting then problems[#problems + 1] = "turned off (/pd minimap show)" end
    if f.shown == false then problems[#problems + 1] = "button hidden (IsShown=false)" end
    if f.shown ~= false and f.visible == false then
        problems[#problems + 1] = "a parent is hidden: " .. tostring(f.hiddenAncestor or "?")
    end
    if f.numPoints == 0 then problems[#problems + 1] = "no anchor points (never placed)" end
    if not f.w or not f.h or f.w < 2 or f.h < 2 then problems[#problems + 1] = string.format("size %s x %s", tostring(f.w), tostring(f.h)) end
    if f.effAlpha and f.effAlpha < 0.05 then problems[#problems + 1] = string.format("effective alpha %.2f (own %.2f)", f.effAlpha, f.alpha or -1) end
    return #problems == 0, problems, f
end

function PD.MinimapDebugPrint()
    local ok, problems, f = PD.MinimapButtonDiagnose()
    local function S(v) if v == nil then return "nil" end if type(v) == "number" then return (v == math.floor(v)) and string.format("%d", v) or string.format("%.2f", v) end return tostring(v) end
    PD.Print("|cff00ccffMinimap button debug|r (" .. (ok and "|cff40ff40OK|r" or ("|cffff4040" .. table.concat(problems, "; ") .. "|r")) .. ")")
    PD.Print("  setting " .. S(f.setting) .. ", mode " .. S(f.mode) .. ", placed " .. S(f.places) .. "x")
    PD.Print("  Minimap: exists " .. S(f.minimapExists) .. ", shown " .. S(f.minimapShown) .. ", visible " .. S(f.minimapVisible)
        .. ", size " .. S(f.minimapW) .. " x " .. S(f.minimapH) .. " (" .. S(f.sizeSource) .. "), strata " .. S(f.minimapStrata) .. " level " .. S(f.minimapLevel))
    PD.Print("  shape " .. S(f.shape) .. (f.getMinimapShape and " (GetMinimapShape)" or " (no GetMinimapShape: ROUND)")
        .. ", radius " .. S(f.radius) .. ", angle " .. S(f.angle))
    if f.parent then
        PD.Print("  parent " .. S(f.parent) .. " (expected " .. S(f.expectedParent) .. (f.reparented and ", MOVED by another addon" or "") .. ")"
            .. ", shown " .. S(f.shown) .. ", visible " .. S(f.visible) .. (f.hiddenAncestor and (", hidden ancestor " .. f.hiddenAncestor) or ""))
        PD.Print("  size " .. S(f.w) .. " x " .. S(f.h) .. ", points " .. S(f.numPoints) .. (f.point and (": " .. f.point) or ""))
        PD.Print("  effective scale " .. S(f.scale) .. " (UIParent " .. S(f.uiScale) .. "), strata " .. S(f.strata) .. " level " .. S(f.level)
            .. ", alpha " .. S(f.alpha) .. " (effective " .. S(f.effAlpha) .. "), left " .. S(f.left) .. " top " .. S(f.top))
    end
    PD.Print("  button bag addon: " .. S(f.bagAddon or "none detected") .. "; collected by "
        .. (f.collectedBy and (f.collectedBy .. " (via " .. S(f.collectedHow) .. "; left where the bag put it)") or "nobody (on the minimap)")
        .. "; name " .. S(f.name) .. ", click handler " .. S(f.hasClick) .. ", icon " .. S(f.hasIcon))
    for _, e in ipairs(M.errors) do PD.Print("  note: " .. e) end
    return ok, problems, f
end

PD.RegisterCommand("minimap", function(args)
    local sub = args[2] or "toggle"
    if sub == "debug" then
        PD.MinimapDebugPrint()
        return
    elseif sub == "show" then
        PD.SetSetting("minimapButton", true)
    elseif sub == "hide" then
        PD.SetSetting("minimapButton", false)
    elseif sub == "reset" then
        if button and M.parent and PD.MinimapButtonCollectedBy(button) then   -- v4.4.4: take it back from a bag
            pcall(button.SetParent, button, M.parent)
            pcall(button.ClearAllPoints, button)
        end
        PD.SetSetting("minimapAngle", DEFAULTS.minimapAngle)
        PD.SetSetting("minimapButton", true)
    else
        PD.SetSetting("minimapButton", PD.GetSetting("minimapButton") == false)
    end
    PD.MinimapButtonUpdate(sub == "reset")   -- reset puts it back on the minimap even from a bag
    PD.Print("Minimap button " .. (PD.GetSetting("minimapButton") == false and "hidden" or "shown")
        .. " (angle " .. math.floor((tonumber(PD.GetSetting("minimapAngle")) or 0) + 0.5) .. ")")
end, { "  /pd minimap [show|hide|toggle|reset|debug] - Minimap button (drag it around the minimap edge)" })

-- Addon Compartment (## AddonCompartmentFunc / ...OnEnter / ...OnLeave in the TOC).
function PlayerDetector_OnAddonCompartmentClick(addonName, mouseButton)
    PD.MinimapButtonClick(mouseButton)
end

function PlayerDetector_OnAddonCompartmentEnter(addonName, menuButton)
    if menuButton then PD.MinimapButtonTooltip(menuButton) end
end

function PlayerDetector_OnAddonCompartmentLeave()
    if GameTooltip then GameTooltip:Hide() end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("MinimapButton.lua") end end
