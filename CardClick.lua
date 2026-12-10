----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - click a card in the enemy card stack
--
--   left click   = target that player     (/targetexact First Last, first name as fallback)
--   right click  = focus that player      (same, then /focus and back to your target)
--   shift + left = open their profile      (/pd profile)
--
-- Targeting is a protected action, so every card slot gets one button from
-- the client's SecureActionButtonTemplate. The client only lets addon code
-- change such a button (its macro, position, visibility) OUT of combat:
--   * a fixed pool of 10 buttons (one per possible card slot) is created out
--     of combat, parented to UIParent and placed over the slot rectangles by
--     screen coordinates (never anchored to the card frames, so the card
--     stack itself stays a plain frame that may move, hide and re-sort);
--   * out of combat each slot's button is pointed at the player its card
--     shows, whenever the stack changes;
--   * in combat nothing protected is touched: every slot whose button is
--     bound keeps showing the player that button targets (the stack does not
--     re-sort those slots; a card that leaves stays as a dim "gone" row), new
--     enemies fill the free slots below with a "click after combat" hint, and
--     everything is re-bound at PLAYER_REGEN_ENABLED.
-- Identity-hidden cards ("unit:nameplateN") target their plate token instead
-- of a name. Hover still works on every card (the buttons forward OnEnter /
-- OnLeave to the card hover in CardFocus.lua).
-- There is no way to re-point a button in combat from addon code (see
-- CHANGES.md 4.6.0: restricted snippets cannot read unprotected frames in
-- combat, and addon code cannot write a protected frame's attributes then).
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before CardClick.lua!") end

local POOL = 10
local TEMPLATE = "SecureActionButtonTemplate"

if PD.ENHANCEMENT_DEFAULTS and PD.ENHANCEMENT_DEFAULTS.cardClickTarget == nil then
    PD.ENHANCEMENT_DEFAULTS.cardClickTarget = true
end

local S = PD.cardStack
local C = PD.cardClick or { buttons = {}, frozen = {}, ghosts = {}, pending = false, stats = { binds = 0, queued = 0, applied = 0, clicks = 0 } }
PD.cardClick = C

local function Locked() return InCombatLockdown and InCombatLockdown() and true or false end
local function Enabled() return PD.GetSetting and PD.GetSetting("cardClickTarget") ~= false end
local function IsSecretV(v) return issecretvalue ~= nil and issecretvalue(v) == true end

-- A name we can put into /targetexact: a plain string, no macro syntax.
local nameCache = {}
local nameCacheN = 0
local function MacroName(name)
    if type(name) ~= "string" or IsSecretV(name) or name == "" then return nil end
    local hit = nameCache[name]
    if hit ~= nil then return hit or nil end
    local clean = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("[%[%];\r\n/]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" or #clean > 60 or clean == "Enemy player" or clean == "?" then clean = false end
    nameCacheN = nameCacheN + 1
    if nameCacheN > 512 then for k in pairs(nameCache) do nameCache[k] = nil end nameCacheN = 0 end
    nameCache[name] = clean
    return clean or nil
end
PD.CardClickMacroName = MacroName

-- The macro for a name. One word: "/targetexact Name". Two words ("First Last", Forever):
-- /targetexact keeps the space (SecureCmdOptionParse -> TargetUnit(name, true)), but whether
-- the client matches the full name is not documented, so the first name is the fallback,
-- and your previous target comes back when neither is found:
--   /cleartarget  /targetexact First Last  /targetexact [noexists] First  /targetlasttarget [noexists]
-- focus = the same, then "/focus [exists] target" (a bare "[exists]" would hand FocusUnit an
-- empty string) and /targetlasttarget (your target is kept).
function PD.CardClickMacro(name, focus)
    local first = name:match("^(%S+)%s+%S")
    local m
    if first then
        m = "/cleartarget\n/targetexact " .. name .. "\n/targetexact [noexists] " .. first
    else
        m = "/targetexact " .. name
    end
    if focus then
        return m .. (first and "\n/focus [exists] target\n/targetlasttarget" or "\n/focus\n/targetlasttarget")
    end
    return first and (m .. "\n/targetlasttarget [noexists]") or m
end

-- What a card's button should do: kind ("name" | "unit"), value
local function Want(c)
    if not c or c.ghost then return nil end
    local key = c.guid
    if type(key) == "string" and key:find("^unit:") then
        local unit = key:sub(6)
        if unit:find("^nameplate%d+$") then return "unit", unit end
        return nil
    end
    if c.anonymous then return nil end
    local n = MacroName(c.name)
    if n then return "name", n end
    return nil
end

----------------------------------------------------------------------
-- Pool (created once, out of combat)
----------------------------------------------------------------------
local function OnEnter(self)
    local r = S.rows and S.rows[self.slot]
    if r and r:IsShown() and r.guid and PD.CardHoverStart then PD.CardHoverStart(r.guid, r) end
end
local function OnLeave(self)
    local r = S.rows and S.rows[self.slot]
    if PD.CardHoverEnd then PD.CardHoverEnd(r and r.guid) end
end
-- shift-click: custom action type, an ordinary (insecure) function on the button
local function OpenProfile(self)
    C.stats.clicks = C.stats.clicks + 1
    local key = self.boundKey
    local c = key and S.cards[key]
    local name = (c and c.name) or self.boundName
    if PD.ProfileOpen and name then PD.ProfileOpen(name, key) end
end

local function MakeButton(i)
    local ok, b = pcall(CreateFrame, "Button", "PDCardClick" .. i, UIParent, TEMPLATE)
    if not ok or not b then
        C.failed = tostring(b)
        return nil
    end
    b.slot = i
    b:SetFrameStrata("MEDIUM")
    if b.RegisterForClicks then b:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
    b:SetAttribute("useOnKeyDown", false)       -- act on the mouse-up of a real click (see SecureActionButton_OnClick)
    b:SetAttribute("shift-type1", "pdprofile")  -- custom type -> rawget(button, "pdprofile")
    b.pdprofile = OpenProfile
    b:SetScript("OnEnter", OnEnter)
    b:SetScript("OnLeave", OnLeave)
    b:Hide()
    return b
end

local function EnsurePool()
    if C.pooled then return true end
    if Locked() then return false end
    for i = 1, POOL do
        local b = MakeButton(i)
        if not b then return false end
        C.buttons[i] = b
    end
    C.pooled = true
    return true
end

----------------------------------------------------------------------
-- Placement: over slot i of the stack, by screen coordinates (out of combat)
----------------------------------------------------------------------
local function Num(f, m)
    local fn = f and f[m]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, f)
    if not ok or IsSecretV(v) or type(v) ~= "number" then return nil end
    return v
end

function PD.CardClickPlace()
    if not C.pooled then return false end
    if Locked() then C.pending = true; C.placePending = true; return false end
    local f = S.frame
    if not f then return false end
    local fl, ft, fs = Num(f, "GetLeft"), Num(f, "GetTop"), Num(f, "GetEffectiveScale")
    local us = Num(UIParent, "GetEffectiveScale") or 1
    if not (fl and ft and fs and fs > 0) then C.placed = false; return false end
    local dims = PD.CARD_STACK_DIMENSIONS
    local step = dims.height + dims.gap
    local rel = fs / us
    for i = 1, POOL do
        local b = C.buttons[i]
        b:SetScale(rel)
        b:SetSize(dims.width, dims.height)
        b:ClearAllPoints()
        -- container top-left in screen px, minus i-1 slots; offsets in the button's own scale
        -- (the button's effective scale equals the stack's, so stack units are the button's units)
        b:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", fl, ft - (i - 1) * step)
        local lvl = Num(f, "GetFrameLevel")
        if lvl then b:SetFrameLevel(lvl + 20) end
    end
    C.placed, C.placePending = true, false
    return true
end

----------------------------------------------------------------------
-- Binding (out of combat)
----------------------------------------------------------------------
local function Unbind(b)
    if b.boundKind == nil and not b:IsShown() then return end
    b:SetAttribute("type1", nil)
    b:SetAttribute("type2", nil)
    b:SetAttribute("unit", nil)
    b:SetAttribute("macrotext1", nil)
    b:SetAttribute("macrotext2", nil)
    b.boundKind, b.boundValue, b.boundKey, b.boundName = nil, nil, nil, nil
    b:Hide()
end

local function Bind(b, c, kind, value)
    if b.boundKind ~= kind or b.boundValue ~= value then
        if kind == "name" then
            b:SetAttribute("unit", nil)
            b:SetAttribute("type1", "macro")
            b:SetAttribute("macrotext1", PD.CardClickMacro(value, false))
            b:SetAttribute("type2", "macro")
            b:SetAttribute("macrotext2", PD.CardClickMacro(value, true))
        else
            b:SetAttribute("macrotext1", nil)
            b:SetAttribute("macrotext2", nil)
            b:SetAttribute("type1", "target")
            b:SetAttribute("type2", "focus")
            b:SetAttribute("unit", value)
        end
        b.boundKind, b.boundValue = kind, value
        C.stats.binds = C.stats.binds + 1
    end
    b.boundKey = c.guid
    b.boundName = (kind == "name") and value or nil
    b.boundClass, b.boundLevel = c.class, c.level
    if not b:IsShown() then b:Show() end
end

-- Point every slot's button at the card shown there (or hide it). Out of combat only.
function PD.CardClickSync()
    if not (S and S.frame) then return false end
    if Locked() then C.pending = true; C.stats.queued = C.stats.queued + 1; return false end
    local wantAny = Enabled() and PD.GetSetting("cardStackEnabled") ~= false and PD.GetSetting("cardStackLocked") ~= false
    local L = S.lastLayout
    if wantAny and L and #L.cards > 0 then
        if not EnsurePool() then return false end
        if not C.placed or C.placePending then PD.CardClickPlace() end
    end
    if not C.pooled then C.pending = false; return true end
    local n = (wantAny and C.placed and L and S.frame:IsShown()) and #L.cards or 0
    for i = 1, POOL do
        local b = C.buttons[i]
        local slot = (i <= n) and L.cards[i] or nil
        local c = slot and slot.card
        local kind, value = Want(c)
        if kind then Bind(b, c, kind, value) else Unbind(b) end
    end
    C.pending = false
    C.stats.applied = C.stats.applied + 1
    return true
end

----------------------------------------------------------------------
-- Combat: frozen slots (read by PD.CardStackLayout) and ghost rows
----------------------------------------------------------------------
-- Keys of slots 1..n whose buttons are bound, while in combat; nil otherwise (no allocation).
function PD.CardClickFrozenSlots()
    if not (C.pooled and Locked()) then return nil end
    local fz = C.frozen
    local n = 0
    for i = 1, POOL do
        local b = C.buttons[i]
        if b.boundKind and b:IsShown() then n = n + 1; fz[n] = b.boundKey else break end
    end
    for i = #fz, n + 1, -1 do fz[i] = nil end
    if n == 0 then return nil end
    return fz
end

function PD.CardClickPinned()
    if not (C.pooled and Locked()) then return false end
    local b = C.buttons[1]
    return (b and b.boundKind and b:IsShown()) and true or false
end

-- A bound slot whose card has left: a dim row that still says who a click targets.
local EMPTY = {}
function PD.CardClickGhost(i)
    local b = C.buttons[i]
    if not (b and b.boundKind) then return nil end
    local g = C.ghosts[i]
    if not g then g = { ghost = true, tags = EMPTY, threatLine = "" }; C.ghosts[i] = g end
    if g.guid ~= b.boundKey then
        g.guid = b.boundKey
        g.name = b.boundName or "Enemy player"
        g.class, g.level = b.boundClass, b.boundLevel
        g.gearLine = "|cff888888gone - a click still targets them if they are near (re-sorted after combat)|r"
        g.ver = (g.ver or 0) + 1
        g.alpha = 0.55
    end
    return g
end

-- Called at the end of every PD.CardStackRender. Returns true when the stack must stay shown
-- because a bound button would otherwise float over nothing (combat only).
function PD.CardClickAfterRender(L, f)
    if not C.pooled and (L == nil or #L.cards == 0) then return false end
    if Locked() then
        -- anything that changed is applied at PLAYER_REGEN_ENABLED
        if L then
            for i = 1, #L.cards do
                local b = C.buttons[i]
                local c = L.cards[i].card
                if C.pooled and b and not L.cards[i].locked then
                    local kind, value = Want(c)
                    if (kind or nil) ~= b.boundKind or (kind and value ~= b.boundValue) then C.pending = true end
                elseif L.cards[i].locked then
                    C.pending = true
                end
            end
        end
        return PD.CardClickPinned()
    end
    PD.CardClickSync()
    return false
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" then
        -- the last moment before the lockdown: bind what is on screen now
        if not Locked() and S and S.frame then PD.CardClickSync() end
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        for i = 1, #C.ghosts do C.ghosts[i].guid = nil end
        if C.placePending then PD.CardClickPlace() end
        if PD.CardStackRender then PD.CardStackRender() end   -- re-sort, then CardClickSync binds
        return
    end
    if C.pooled then PD.CardClickPlace() end
end)
PD._cardClickEventFrame = ev

----------------------------------------------------------------------
-- /pd cards click on|off ; status for /pd live
----------------------------------------------------------------------
function PD.CardClickStatus()
    local bound = 0
    for i = 1, POOL do local b = C.buttons[i]; if b and b.boundKind then bound = bound + 1 end end
    return string.format("card clicks: %s, %d bound%s%s", Enabled() and "on" or "off", bound,
        C.pending and ", waiting for combat to end" or "", C.failed and (", unavailable: " .. C.failed) or "")
end

function PD.CardClickCommand(args)
    local v = args[3]
    if v == "on" or v == "off" then
        PD.SetSetting("cardClickTarget", v == "on")
        PD.CardClickSync()
        PD.Reply("Card clicks " .. (v == "on" and "ON" or "OFF") .. (Locked() and " (applies when combat ends)." or ".")
            .. " Left = target, right = focus, shift-click = profile.")
    else
        PD.Reply("Usage: /pd cards click on|off  (" .. PD.CardClickStatus() .. ")")
    end
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("CardClick.lua") end end
