----------------------------------------------------------------------
-- PlayerDetector v4.3.2 - Slim top-of-screen alert banners
-- Replaces the 400x150 kill box and the 560x46 top alert with one banner
-- strip: centred under the top edge (clear of the minimap and buffs on the
-- right), 34 px lines, up to 3 visible at once (more are queued), each fading
-- out after a few seconds. Lines are click-through; only the small close (x)
-- takes the mouse. /pd banner unlock to drag it; position and scale are saved.
-- Used by: kills (ENEMY SLAIN / streaks), REVENGE, BEING CAMPED, KILL ON SIGHT,
-- SHARED KOS, trap/toxic/targeting alerts - everything that called
-- PD.ShowTopAlert or PD.ShowKillNotification.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Banner.lua!") end

local LINE_W, LINE_H, LINE_GAP, MAX_LINES = 460, 34, 3, 3
local QUEUE_MAX = 12
local FADE_IN, FADE_OUT = 0.2, 0.6
local TICK = 0.05

local DEFAULTS = {
    bannerLocked = true,
    bannerScale = 100,          -- percent
    bannerCloseButton = true,
    bannerOnSpotted = true,     -- v4.3.7: "ENEMY NEARBY" line for a new enemy (30 s throttle)
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end
PD.BANNER_DIMENSIONS = { width = LINE_W, height = LINE_H, gap = LINE_GAP, maxLines = MAX_LINES }

local B = PD.banner or { active = {}, queue = {}, lines = {}, throttle = {}, ticking = false }
PD.banner = B

local function SavePosition(f)
    if not (PD.db and PD.db.settings) then return end
    local point, _, relPoint, x, y = f:GetPoint(1)
    PD.db.settings.bannerPos = { point = point or "TOP", relPoint = relPoint or "TOP",
        x = math.floor((tonumber(x) or 0) + 0.5), y = math.floor((tonumber(y) or 0) + 0.5) }
end

local function ApplyPosition(f)
    local pos = PD.db and PD.db.settings and PD.db.settings.bannerPos
    f:ClearAllPoints()
    if type(pos) == "table" and pos.point and (not PD.IsSanePosition or PD.IsSanePosition(pos)) then
        f:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, tonumber(pos.x) or 0, tonumber(pos.y) or 0)
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -48)
    end
end

local function Anchor()
    if B.frame then return B.frame end
    local f = CreateFrame("Frame", "PDBannerAnchor", UIParent)
    f:SetSize(LINE_W, LINE_H)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) if not PD.GetSetting("bannerLocked") then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePosition(self) end)
    f.handle = f:CreateTexture(nil, "BACKGROUND")
    f.handle:SetAllPoints(f)
    f.handle:SetColorTexture(0.2, 0.6, 1, 0.3)
    f.handleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.handleText:SetPoint("CENTER", f, "CENTER", 0, 0)
    f.handleText:SetText("PlayerDetector alerts - drag to move, /pd banner lock")
    B.frame = f
    ApplyPosition(f)
    PD.BannerApplyLock()
    PD.BannerApplyScale()
    return f
end

function PD.BannerCloseClick(self)
    local l = self and self:GetParent()
    local a = l and l.alert
    if a then a.expiresAt = 0 end
end
local DEFAULT_COLOR = { 1, 0.25, 0.25 }

local function Line(i)
    local l = B.lines[i]
    if l then return l end
    local f = Anchor()
    l = CreateFrame("Frame", nil, f)
    l:SetSize(LINE_W, LINE_H)
    l:EnableMouse(false)                        -- click-through
    l.bg = l:CreateTexture(nil, "BACKGROUND")
    l.bg:SetAllPoints(l)
    -- v4.3.2: Media art (dark strip with soft side fades + glowing edge line).
    l.bg:SetTexture("Interface\\AddOns\\PlayerDetector\\Media\\BannerBG")
    l.accent = l:CreateTexture(nil, "BORDER")
    l.accent:SetTexture("Interface\\AddOns\\PlayerDetector\\Media\\BannerEdge")
    l.accent:SetPoint("BOTTOMLEFT", l, "BOTTOMLEFT", 0, -2)
    l.accent:SetPoint("BOTTOMRIGHT", l, "BOTTOMRIGHT", 0, -2)
    l.accent:SetHeight(6)
    l.icon = l:CreateTexture(nil, "ARTWORK")
    l.icon:SetSize(LINE_H - 8, LINE_H - 8)
    l.icon:SetPoint("LEFT", l, "LEFT", 5, 0)
    l.tag = l:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    l.tag:SetPoint("LEFT", l.icon, "RIGHT", 6, 0)
    l.text = l:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    l.text:SetPoint("LEFT", l.tag, "RIGHT", 8, 0)
    l.text:SetPoint("RIGHT", l, "RIGHT", -24, 0)
    l.text:SetJustifyH("LEFT")
    l.text:SetWordWrap(false)
    l.close = CreateFrame("Button", nil, l)
    l.close:SetSize(16, 16)
    l.close:SetPoint("RIGHT", l, "RIGHT", -4, 0)
    l.close.label = l.close:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    l.close.label:SetPoint("CENTER", l.close, "CENTER", 0, 0)
    l.close.label:SetText("|cff999999x|r")
    l.close:SetScript("OnClick", PD.BannerCloseClick)   -- v4.4.1: one static handler (no closure per render)
    B.lines[i] = l
    return l
end

local ICONS = {   -- v4.3.2: addon Media art (see tools/gen_media.py)
    kill = "Interface\\AddOns\\PlayerDetector\\Media\\Kill",
    revenge = "Interface\\AddOns\\PlayerDetector\\Media\\Revenge",
    kos = "Interface\\AddOns\\PlayerDetector\\Media\\KOSSkull",
    sharedKOS = "Interface\\AddOns\\PlayerDetector\\Media\\PinKOS",
    camp = "Interface\\AddOns\\PlayerDetector\\Media\\Camping",
    alert = "Interface\\AddOns\\PlayerDetector\\Media\\Alert",
}
PD.BANNER_ICONS = ICONS
function PD.BannerApplyPosition() if B.frame then ApplyPosition(B.frame) end end   -- v4.3.7 (/pd reset ui)

----------------------------------------------------------------------
-- Queue
----------------------------------------------------------------------
local function Render()
    local f = Anchor()
    for i = 1, MAX_LINES do
        local a, l = B.active[i], nil
        if a then
            l = Line(i)
            l:ClearAllPoints()
            l:SetPoint("TOP", f, "TOP", 0, -(i - 1) * (LINE_H + LINE_GAP))
            local c = a.color or DEFAULT_COLOR
            l.alert = a
            l.accent:SetVertexColor(c[1], c[2], c[3], 0.95)
            -- v4.5.0: banner style and colours (Themes / Colors tabs)
            if l._appGen ~= PD.appearanceGen then
                l._appGen = PD.appearanceGen
                local style = PD.GetSetting("bannerStyle")
                local bg = PD.GetColor and PD.GetColor("bannerBG")
                local tx = PD.GetColor and PD.GetColor("bannerText")
                if bg then l.bg:SetVertexColor(bg[1], bg[2], bg[3], (bg[4] or 1) * (style == "compact" and 0.6 or 1)) end
                if style == "minimal" then l.bg:Hide(); l.accent:Hide() else l.bg:Show(); l.accent:Show() end
                if tx then l.text:SetTextColor(tx[1], tx[2], tx[3], tx[4] or 1) end
            end
            l.icon:SetTexture(a.icon or ICONS.alert)
            l.tag:SetText(a.tag or "")
            l.tag:SetTextColor(c[1], c[2], c[3])
            l.text:SetText(a.text or "")
            l:SetAlpha((a.alpha or 1) * (tonumber(PD.GetSetting("bannerAlpha")) or 100) / 100)
            if PD.GetSetting("bannerCloseButton") then
                l.close:Show()
            else
                l.close:Hide()
            end
            l:Show()
        elseif B.lines[i] then
            B.lines[i]:Hide()
            B.lines[i].alert = nil
        end
    end
    f:SetHeight(math.max(LINE_H, #B.active * (LINE_H + LINE_GAP) - LINE_GAP))
end
PD.BannerRender = Render

local function Pump()
    while #B.active < MAX_LINES and #B.queue > 0 do
        local a = table.remove(B.queue, 1)
        a.shownAt = GetTime()
        a.expiresAt = a.shownAt + (a.duration or 4)
        a.alpha = 0.3   -- v4.3.7: never start fully transparent (a stalled tick can't leave it invisible)
        B.active[#B.active + 1] = a
    end
end

local function SafeRender()
    local ok, err = pcall(Render)
    if not ok then
        B.lastError = tostring(err)
        if PD.RecordAddonError then pcall(PD.RecordAddonError, "banner render", err) end
    end
    return ok
end

local Tick
local TickBody
Tick = function()
    B.ticking = false
    local ok, err = pcall(TickBody)
    if not ok then
        B.lastError = tostring(err)
        if PD.RecordAddonError then pcall(PD.RecordAddonError, "banner tick", err) end
        for _, a in ipairs(B.active) do a.alpha = 1 end
    end
end
-- v4.4.1: the fade tick is a shared-driver job that sleeps once no line is
-- showing or queued (ShowBanner wakes it).
function PD.BannerTick()
    Tick()
    if #B.active == 0 and #B.queue == 0 then return PD.DRIVER_SLEEP end
    B.ticking = true
end
local function StartTicking()
    B.ticking = true
    if B.job and not B.job:IsCancelled() then
        B.job:Resume()
    elseif PD.DriverEvery then
        B.job = PD.DriverEvery("banner", TICK, PD.BannerTick)
    end
end
TickBody = function()
    local now = GetTime()
    for i = #B.active, 1, -1 do
        local a = B.active[i]
        if now >= a.expiresAt + FADE_OUT then
            table.remove(B.active, i)
        elseif now >= a.expiresAt then
            a.alpha = math.max(0, 1 - (now - a.expiresAt) / FADE_OUT)
        else
            a.alpha = math.min(1, (now - a.shownAt) / FADE_IN)
        end
    end
    Pump()
    SafeRender()
end

-- opts: key, cooldown, tag, text, icon, color {r,g,b}, duration
function PD.ShowBanner(opts)
    if type(opts) ~= "table" then return false end
    local quiet = PD.QuietBanner and PD.QuietBanner(opts)   -- v4.6.0: quiet zones
    if quiet == "drop" then return false end
    local now = time()
    if opts.key then
        local last = B.throttle[opts.key]
        if last and (now - last) < (opts.cooldown or 20) then return false end
        B.throttle[opts.key] = now
    end
    if opts.sound and PD.PlayAlert and quiet ~= "soft" then PD.PlayAlert(opts.sound) end   -- v4.5.0: the alert's sound
    if #B.queue >= QUEUE_MAX then table.remove(B.queue, 1) end   -- drop the oldest waiting alert
    B.queue[#B.queue + 1] = {
        tag = opts.tag, text = opts.text, icon = opts.icon, color = opts.color,
        duration = (quiet == "soft") and math.min(2, opts.duration or 4) or (opts.duration or 4),
    }
    Pump()
    StartTicking()
    return SafeRender()
end

-- Old API (Utils.lua): same call sites, now a banner line.
local TITLE_ICONS = { ["REVENGE"] = ICONS.revenge, ["KILL ON SIGHT"] = ICONS.kos, ["SHARED KOS"] = ICONS.sharedKOS,
    ["BEING CAMPED"] = ICONS.camp }
-- v4.5.0: titles whose callers do not already play a sound
local TITLE_SOUNDS = { ["SHARED KOS"] = "update" }
function PD.ShowTopAlert(key, title, subtitle, color, cooldown, duration)
    local t = tostring(title or "")
    return PD.ShowBanner({ key = key, cooldown = cooldown, tag = title, text = subtitle, color = color,
        duration = duration or 3, icon = TITLE_ICONS[t] or ICONS.alert, sound = TITLE_SOUNDS[t] })
end

function PD.BannerApplyLock()
    local f = B.frame
    if not f then return end
    local locked = PD.GetSetting("bannerLocked") and true or false
    f:EnableMouse(not locked)
    if locked then f.handle:Hide(); f.handleText:Hide() else f.handle:Show(); f.handleText:Show() end
end

function PD.BannerApplyStyle()   -- v4.5.0: re-render with the current style/colours
    for _, l in pairs(B.lines) do l._appGen = nil end
    if B.frame then pcall(Render) end
end

function PD.BannerApplyScale()
    local f = B.frame
    if not f then return end
    local pct = math.max(50, math.min(200, tonumber(PD.GetSetting("bannerScale")) or 100))
    f:SetScale(pct / 100)
end

PD.RegisterCommand("banner", function(args)
    local sub = args[2] or ""
    if sub == "lock" or sub == "unlock" then
        PD.SetSetting("bannerLocked", sub == "lock")
        Anchor()
        PD.BannerApplyLock()
        PD.Print("Alert banner " .. (sub == "lock" and "locked." or "unlocked: drag the blue strip, then /pd banner lock."))
    elseif sub == "reset" then
        if PD.db and PD.db.settings then PD.db.settings.bannerPos = nil end
        ApplyPosition(Anchor())
        PD.Print("Alert banner position reset (top centre).")
    elseif sub == "scale" and tonumber(args[3]) then
        PD.SetSetting("bannerScale", math.max(50, math.min(200, math.floor(tonumber(args[3])))))
        PD.BannerApplyScale()
        PD.Print("Alert banner scale " .. PD.GetSetting("bannerScale") .. "%.")
    elseif sub == "test" then
        PD.ShowBanner({ tag = "ENEMY SLAIN", text = "|cfffff569Sneaks|r  lvl 40 Rogue", icon = ICONS.kill, color = { 0.2, 1, 0.2 } })
        PD.ShowBanner({ tag = "REVENGE", text = "|cffc79c6eBrakka|r  killed you 2x", icon = ICONS.revenge, color = { 0.3, 1, 0.3 } })
        PD.ShowBanner({ tag = "KILL ON SIGHT", text = "|cffffffffMargot|r is nearby", icon = ICONS.kos, color = { 1, 0.1, 0.1 } })
        PD.ShowBanner({ tag = "SHARED KOS", text = "|cfffff569Jerm|r (reported by 3)", icon = ICONS.sharedKOS, color = { 1, 0.6, 0 } })
        PD.Print("Showing 4 demo alerts (3 at a time, the 4th queues).")
    else
        PD.Print("Usage: /pd banner lock|unlock|reset|scale 50-200|test")
    end
end, {
    "  /pd banner unlock|lock|reset - Move the top alert banner (position saved)",
    "  /pd banner scale P | test - Banner scale % (50-200), demo alerts",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Banner.lua") end end
