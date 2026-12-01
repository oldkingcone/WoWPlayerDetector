----------------------------------------------------------------------
-- PlayerDetector v4.4.0 - radar, "who's on me" list, off-screen arrows
--
-- HONEST LIMITS: addons get no enemy world coordinates in PvP. The radar is
-- a SCREEN-SPACE approximation: each dot is where that enemy's nameplate is
-- on your screen relative to your own nameplate (personal resource display)
-- or, without one, the lower centre of the screen (roughly where your
-- character stands). Up on the radar = in front of the CAMERA. Distance is
-- screen distance (closer to you on screen = nearer the centre), not yards;
-- CheckInteractDistance (28 yd) only refines it out of combat, because it is
-- restricted for addons in combat. Enemies without a nameplate are not shown.
--
-- Off-screen arrows only use the LAST KNOWN screen position of a plate that
-- just left near a screen edge, for a few seconds, then fade. No tracking.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Radar.lua!") end

local SIZE = 140
local ARROW_LIFE, ARROW_FADE = 4.0, 1.5
local TICK = 0.2
-- v4.5.3: full literal paths (the asset audits match every texture to a file)
local TEX_RING = "Interface\\AddOns\\PlayerDetector\\Media\\RadarRing"
local TEX_DOT = "Interface\\AddOns\\PlayerDetector\\Media\\RadarDot"
local TEX_ARROW = "Interface\\AddOns\\PlayerDetector\\Media\\EdgeArrow"
local TEX_MARK = { KOSSkull = "Interface\\AddOns\\PlayerDetector\\Media\\KOSSkull", Kill = "Interface\\AddOns\\PlayerDetector\\Media\\Kill" }

local DEFAULTS = {
    radarEnabled = true,
    radarLocked = true,
    radarScale = 100,       -- percent
    offscreenArrows = true,
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end
PD.RADAR_DIMENSIONS = { size = SIZE }

local R = PD.radar or { dots = {}, arrows = {}, test = nil }
PD.radar = R

local function IsSecret(v) return issecretvalue and issecretvalue(v) and true or false end
local function Usable(v) return v ~= nil and not IsSecret(v) end
local function SB(fn, ...)
    if PD.SafeUnitBool then return (PD.SafeUnitBool(fn, ...)) end
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then return nil end
    return v
end

----------------------------------------------------------------------
-- Pure placement (tested by harness_v440): screen position of a plate and
-- the reference point -> radar offset (pixels) + normalized distance.
----------------------------------------------------------------------
function PD.RadarPlace(px, py, rx, ry, screenH, radius)
    local vx, vy = px - rx, py - ry
    local d = math.sqrt(vx * vx + vy * vy)
    local maxD = (screenH or 1080) * 0.55
    local norm = math.min(1, d / maxD)
    if d < 0.001 then return 0, 0, 0 end
    local r = norm * radius
    return vx / d * r, vy / d * r, norm
end

-- Reference point: own nameplate when it exists and its position is readable,
-- else lower centre of the screen.
function PD.RadarReference()
    local W, H = 1920, 1080
    if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
    local x, y = PD.LivePlateScreenPos and PD.LivePlateScreenPos("player")
    if x then return x, y, "own nameplate" end
    return W / 2, H * 0.38, "screen lower centre"
end

-- v4.5.0: the same threat colours as the boxes (Colors tab); "Radar dot" without a score
local function ThreatColor(score)
    score = tonumber(score)
    local c
    if not score then c = PD.GetColor and PD.GetColor("radarDot")
    else c = PD.ThreatColorRGBA and PD.ThreatColorRGBA(score) end
    if not c then return 1, 0.35, 0.35 end
    return c[1], c[2], c[3]
end

----------------------------------------------------------------------
-- Frame
----------------------------------------------------------------------
local function SavePosition(f)
    if not (PD.db and PD.db.settings) then return end
    local point, _, relPoint, x, y = f:GetPoint(1)
    PD.db.settings.radarPos = { point = point or "CENTER", relPoint = relPoint or "CENTER",
        x = math.floor((tonumber(x) or 0) + 0.5), y = math.floor((tonumber(y) or 0) + 0.5) }
end

local function ApplyPosition(f)
    local pos = PD.db and PD.db.settings and PD.db.settings.radarPos
    f:ClearAllPoints()
    if type(pos) == "table" and pos.point and (not PD.IsSanePosition or PD.IsSanePosition(pos)) then
        f:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, tonumber(pos.x) or 0, tonumber(pos.y) or 0)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 320, -170)   -- right of your character, clear of the action bars
    end
end

local function Frame()
    if R.frame then return R.frame end
    local f = CreateFrame("Frame", "PDRadar", UIParent)
    f:SetSize(SIZE, SIZE)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) if not PD.GetSetting("radarLocked") then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePosition(self) end)
    f.ring = f:CreateTexture(nil, "BACKGROUND")
    f.ring:SetAllPoints(f)
    f.ring:SetTexture(TEX_RING)
    f.me = f:CreateTexture(nil, "ARTWORK")
    f.me:SetTexture(TEX_DOT)
    f.me:SetSize(8, 8)
    f.me:SetPoint("CENTER", f, "CENTER", 0, 0)
    local me = PD.GetColor and PD.GetColor("radarMe")
    if me then f.me:SetVertexColor(me[1], me[2], me[3], me[4] or 1) else f.me:SetVertexColor(0.3, 0.8, 1, 1) end
    f.handle = f:CreateTexture(nil, "BORDER")
    f.handle:SetAllPoints(f)
    f.handle:SetColorTexture(0.2, 0.6, 1, 0.25)
    f.handleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.handleText:SetPoint("BOTTOM", f, "TOP", 0, 2)
    f.handleText:SetText("PlayerDetector radar - drag, then /pd radar lock")
    -- "who's on me" list under the ring
    f.onMe = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.onMe:SetPoint("TOP", f, "BOTTOM", 0, -2)
    f.onMe:SetJustifyH("CENTER")
    R.frame = f
    ApplyPosition(f)
    PD.RadarApplyLock()
    PD.RadarApplyScale()
    return f
end
PD.RadarFrame = Frame

function PD.RadarApplyPosition() if R.frame then ApplyPosition(R.frame) end end
function PD.RadarApplyLock()
    local f = R.frame
    if not f then return end
    local locked = PD.GetSetting("radarLocked") and true or false
    f:EnableMouse(not locked)
    if locked then f.handle:Hide(); f.handleText:Hide() else f.handle:Show(); f.handleText:Show() end
end
function PD.RadarApplyScale()
    local f = R.frame
    if not f then return end
    local s = tonumber(PD.GetSetting("radarScale")) or 100
    f:SetScale(math.max(0.5, math.min(2, s / 100)))
    f:SetAlpha(math.max(20, math.min(100, tonumber(PD.GetSetting("radarAlpha")) or 100)) / 100)   -- v4.5.0
end
function PD.RadarApplyStyle()   -- v4.5.0: "you" dot colour; enemy dots recolour on the next refresh
    local f = R.frame
    if not f then return end
    local me = PD.GetColor and PD.GetColor("radarMe")
    if me then f.me:SetVertexColor(me[1], me[2], me[3], me[4] or 1) end
    if PD.RadarRefresh then pcall(PD.RadarRefresh) end
end

local function Dot(i)
    local d = R.dots[i]
    if d then return d end
    local f = Frame()
    d = { tex = f:CreateTexture(nil, "OVERLAY"), mark = f:CreateTexture(nil, "OVERLAY") }
    d.tex:SetTexture(TEX_DOT)
    d.mark:SetSize(10, 10)
    R.dots[i] = d
    return d
end

----------------------------------------------------------------------
-- Model: one entry per visible enemy plate (or the selftest demo)
----------------------------------------------------------------------
-- v4.4.1: the list and its entry records are reused (one record per slot);
-- the KOS/ganker flags of an entry are re-read every FLAG_TTL seconds or when
-- the slot holds another player.
local FLAG_TTL = 2
R.list = R.list or {}
R.entries = R.entries or {}
local PLATE_UNITS = {}
for i = 1, 40 do PLATE_UNITS[i] = "nameplate" .. i end
function PD.RadarCollect()
    local list = R.list
    for i = #list, 1, -1 do list[i] = nil end
    if R.test and GetTime() < R.test.untilAt then
        for _, e in ipairs(R.test.entries) do list[#list + 1] = e end
        return list, "test"
    end
    local rx, ry, refKind = PD.RadarReference()
    local W, H = 1920, 1080
    if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
    local radius = SIZE / 2 - 8
    local L = PD.live or R
    local now = GetTime()
    local n = 0
    for i = 1, 40 do
        local unit = PLATE_UNITS[i]
        if PD.LiveIsHostilePlayer and PD.LiveIsHostilePlayer(unit) then
            local px, py = PD.LivePlateScreenPos(unit)
            if px then
                local dx, dy, norm = PD.RadarPlace(px, py, rx, ry, H, radius)
                local key = PD.LiveCardKey and PD.LiveCardKey(unit)
                local card = key and PD.cardStack and PD.cardStack.cards and PD.cardStack.cards[key]
                local name = PD.SafeUnitName and PD.SafeUnitName(unit)
                local guid = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
                local near
                if CheckInteractDistance and not (InCombatLockdown and InCombatLockdown()) then near = SB(CheckInteractDistance, unit, 4) end
                n = n + 1
                local e = R.entries[n]
                if not e then e = {}; R.entries[n] = e end
                local who = guid or name
                if who == nil then
                    e.who, e.kos, e.ganker = nil, false, false
                elseif e.who ~= who or (now - (e.flagsAt or 0)) >= FLAG_TTL then
                    local kos = name and PD.KOSGet and PD.KOSGet(name, guid)
                    local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
                    e.who, e.flagsAt = who, now
                    e.kos = kos and true or false
                    e.ganker = rec and (rec.killedUs or 0) > 0 or false
                end
                e.unit, e.dx, e.dy, e.norm, e.near = unit, dx, dy, norm, near == true
                e.threat = card and card.threatScore
                e.onMe = L.onMeUnits and L.onMeUnits[unit] and true or false
                list[n] = e
            end
        end
    end
    R.lastRef = refKind
    return list, refKind
end

function PD.RadarRender()
    if PD.GetSetting("radarEnabled") == false and not R.test then
        if R.frame then R.frame:Hide() end
        R.lastShown = 0
        return
    end
    local list = PD.RadarCollect()
    local unlocked = not PD.GetSetting("radarLocked")
    local L = PD.live or R
    local testing = R.test and GetTime() < R.test.untilAt
    local onMeCount = testing and R.test.onMe or (L.onMeCount or 0)
    if #list == 0 and not unlocked and onMeCount == 0 then
        -- v4.4.1: the radar frame is built the first time there is something to show
        if R.frame and (R.frame:IsShown() or (R.lastShown or 0) > 0) then
            R.frame:Hide()
            for _, d in ipairs(R.dots) do d.tex:Hide(); d.mark:Hide(); d.entry = nil end
        end
        R.lastShown = 0
        return
    end
    local f = Frame()
    f:Show()
    local t = GetTime()
    for i, e in ipairs(list) do
        local d = Dot(i)
        local size = 7 + 6 * (1 - (e.norm or 1)) + (e.near and 2 or 0)
        local r, g, b = ThreatColor(e.threat)
        local a = 1
        if e.onMe then
            size = size + 3
            a = 0.55 + 0.45 * math.abs(math.sin(t * 6))   -- pulse: this enemy targets you
        end
        d.tex:ClearAllPoints()
        d.tex:SetPoint("CENTER", f, "CENTER", e.dx, e.dy)
        d.tex:SetSize(size, size)
        d.tex:SetVertexColor(r, g, b, a)
        d.tex:Show()
        if e.kos or e.ganker then
            local mark = e.kos and "KOSSkull" or "Kill"
            if d.markKind ~= mark then
                d.mark:SetTexture(TEX_MARK[mark])
                d.mark:ClearAllPoints()
                d.mark:SetPoint("BOTTOM", d.tex, "TOP", 0, 0)
                d.markKind = mark
            end
            d.mark:Show()
        else
            d.mark:Hide()
        end
        d.entry = e
    end
    for i = #list + 1, #R.dots do R.dots[i].tex:Hide(); R.dots[i].mark:Hide(); R.dots[i].entry = nil end
    R.lastShown = #list
    -- who's on me (v4.4.1: the text is rebuilt only when the list changed)
    local src = testing and R.test.onMeList or L.onMeList or R.list
    local shownN = onMeCount > 0 and math.min(3, #src) or 0
    local same = R.onMeTextCount == onMeCount and R.onMeTextN == shownN
    if same then
        local cache = R.onMeTextKeys
        for i = 1, shownN do
            local e = src[i]
            if cache[i * 2 - 1] ~= e.name or cache[i * 2] ~= e.class then same = false break end
        end
    end
    if not same then
        local cache = R.onMeTextKeys or {}
        R.onMeTextKeys = cache
        local lines = R.onMeLines or {}
        R.onMeLines = lines
        for i = #lines, 1, -1 do lines[i] = nil end
        if onMeCount > 0 then
            lines[1] = "|cffff3030ON YOU: " .. onMeCount .. "|r"
            for i = 1, shownN do
                local e = src[i]
                local cc = PD.GetClassColor and PD.GetClassColor(e.class or "UNKNOWN") or ""
                lines[#lines + 1] = cc .. tostring(e.name) .. "|r " .. (e.class and ("|cffaaaaaa" .. e.class:sub(1, 1) .. e.class:sub(2):lower() .. "|r") or "")
                cache[i * 2 - 1], cache[i * 2] = e.name, e.class
            end
        end
        R.onMeTextCount, R.onMeTextN = onMeCount, shownN
        f.onMe:SetText(table.concat(lines, "\n"))
        for i = #lines, 1, -1 do lines[i] = nil end
    end
end

function PD.RadarRefresh()
    if R.job and not R.job.active and not R.job:IsCancelled() then R.job:Resume() end
    local ok, err = pcall(PD.RadarRender)
    if not ok and PD.RecordAddonError then pcall(PD.RecordAddonError, "radar", tostring(err)) end
end

----------------------------------------------------------------------
-- Off-screen edge arrows (last known position, then fade)
----------------------------------------------------------------------
local ARROW_POOL_MAX = 12   -- v4.4.1: pool cap; the oldest arrow is reused past it
local function Arrow()
    local oldest
    for _, a in ipairs(R.arrows) do
        if not a.active then return a end
        if not oldest or a.bornAt < oldest.bornAt then oldest = a end
    end
    if oldest and #R.arrows >= ARROW_POOL_MAX then return oldest end
    local a = { frame = CreateFrame("Frame", nil, UIParent) }
    a.frame:SetSize(28, 28)
    a.frame:SetFrameStrata("HIGH")
    a.tex = a.frame:CreateTexture(nil, "OVERLAY")
    a.tex:SetAllPoints(a.frame)
    a.tex:SetTexture(TEX_ARROW)
    a.label = a.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    a.label:SetPoint("TOP", a.frame, "BOTTOM", 0, -1)
    R.arrows[#R.arrows + 1] = a
    return a
end

-- Pure: clamp the ray from the screen centre to (x, y) inside the screen.
function PD.RadarEdgePoint(x, y, W, H, margin)
    margin = margin or 40
    local cx, cy = W / 2, H / 2
    local vx, vy = x - cx, y - cy
    if math.abs(vx) < 0.001 and math.abs(vy) < 0.001 then vy = 1 end
    local sx = (math.abs(vx) > 0.001) and ((W / 2 - margin) / math.abs(vx)) or math.huge
    local sy = (math.abs(vy) > 0.001) and ((H / 2 - margin) / math.abs(vy)) or math.huge
    local s = math.min(sx, sy, 1)
    local ang = (math.atan2 and math.atan2(vy, vx)) or math.atan(vy, vx)
    return cx + vx * s, cy + vy * s, ang
end

function PD.RadarEdgeArrow(x, y, class, name)
    if PD.GetSetting("offscreenArrows") == false then return nil end
    local W, H = 1920, 1080
    if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
    local ex, ey, ang = PD.RadarEdgePoint(x, y, W, H, 40)
    local a = Arrow()
    a.active = true
    a.bornAt = GetTime()
    a.name = name
    a.frame:ClearAllPoints()
    a.frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", ex, ey)
    a.tex:SetRotation(ang - math.pi / 2)    -- the art points up
    local col = RAID_CLASS_COLORS and class and RAID_CLASS_COLORS[class]
    if col then a.tex:SetVertexColor(col.r, col.g, col.b, 1) else a.tex:SetVertexColor(1, 0.25, 0.25, 1) end
    a.label:SetText(name or "")
    a.frame:SetAlpha(1)
    a.frame:Show()
    R.arrowCount = (R.arrowCount or 0) + 1
    if R.job and not R.job:IsCancelled() then R.job:Resume() end
    return a
end

function PD.RadarArrowsActive()
    local n = 0
    for _, a in ipairs(R.arrows) do if a.active then n = n + 1 end end
    return n
end

local function TickArrows()
    local now = GetTime()
    local active = 0
    for _, a in ipairs(R.arrows) do
        if a.active then
            active = active + 1
            local age = now - a.bornAt
            if age >= ARROW_LIFE then
                a.active = false
                a.frame:Hide()
            elseif age > ARROW_LIFE - ARROW_FADE then
                a.frame:SetAlpha((ARROW_LIFE - age) / ARROW_FADE)
            end
        end
    end
    return active
end

-- v4.4.1: one driver job (adaptive 10 Hz in combat / with arrows or an ON YOU
-- list, 5 Hz otherwise) that sleeps when there is nothing to draw; woken by a
-- new plate, an arrow, a setting change, the demo or a resync.
function PD.RadarTick(_, job)
    local arrows = TickArrows()
    local live = PD.live
    local enemies = live and ((live.lastEnemyCount or 0) > 0 or (live.plateCount or 0) > 0) or false
    local testing = R.test ~= nil
    if R.frame or enemies or testing then
        local ok, err = pcall(PD.RadarRender)
        if not ok and PD.RecordAddonError then pcall(PD.RecordAddonError, "radar", tostring(err)) end
    end
    local onMe = live and (live.onMeCount or 0) > 0
    if arrows == 0 and not testing and not enemies and not onMe and (R.lastShown or 0) == 0
        and not (R.frame and R.frame:IsShown()) then
        return PD.DRIVER_SLEEP
    end
    local want = (arrows > 0 or onMe or (InCombatLockdown and InCombatLockdown())) and 0.1 or TICK
    if job.interval ~= want then job:SetInterval(want) end
end
if R.ticker and R.ticker.Cancel then R.ticker:Cancel() end
R.ticker = nil
R.job = R.job or PD.DriverEvery("radar", TICK, PD.RadarTick)

----------------------------------------------------------------------
-- Selftest demo + /pd radar
----------------------------------------------------------------------
function PD.RadarTestEnd()
    if R.test and GetTime() >= R.test.untilAt then R.test = nil end
    PD.RadarRefresh()
end
function PD.RadarTest(seconds)
    seconds = seconds or 10
    R.test = { untilAt = GetTime() + seconds, onMe = 2,
        onMeList = { { name = "Testrogue", class = "ROGUE" }, { name = "Testmage", class = "MAGE" } },
        entries = {
            { dx = 0, dy = 40, norm = 0.6, threat = 8, onMe = true, kos = true },
            { dx = -35, dy = -10, norm = 0.4, threat = 5, onMe = true },
            { dx = 45, dy = 20, norm = 0.8, threat = 2, ganker = true },
        } }
    PD.RadarRefresh()
    PD.DriverAfter(seconds + 0.1, PD.RadarTestEnd)
    return R.frame
end

PD.RegisterCommand("radar", function(args)
    local sub = args[2] or ""
    if sub == "on" or sub == "off" then
        PD.SetSetting("radarEnabled", sub == "on")
        if sub == "off" then R.test = nil end
        PD.RadarRefresh()
        PD.Reply("Radar " .. (sub == "on" and "ON" or "OFF") .. ".")
    elseif sub == "lock" or sub == "unlock" then
        PD.SetSetting("radarLocked", sub == "lock")
        Frame(); PD.RadarApplyLock(); PD.RadarRefresh()
        PD.Reply("Radar " .. (sub == "lock" and "locked." or "unlocked: drag the blue square, then /pd radar lock."))
    elseif sub == "scale" and tonumber(args[3]) then
        PD.SetSetting("radarScale", math.max(50, math.min(200, math.floor(tonumber(args[3])))))
        Frame(); PD.RadarApplyScale()
        PD.Reply("Radar scale " .. PD.GetSetting("radarScale") .. "%.")
    elseif sub == "reset" then
        if PD.db and PD.db.settings then PD.db.settings.radarPos = nil end
        PD.RadarApplyPosition()
        PD.Reply("Radar position reset.")
    elseif sub == "test" then
        PD.RadarTest(10)
        PD.Reply("Radar demo: 3 dots and an ON YOU list for 10 s.")
    elseif sub == "arrows" and (args[3] == "on" or args[3] == "off") then
        PD.SetSetting("offscreenArrows", args[3] == "on")
        PD.Reply("Off-screen arrows " .. string.upper(args[3]) .. ".")
    else
        local en = PD.GetSetting("radarEnabled") ~= false
        if sub == "" then
            PD.SetSetting("radarEnabled", not en)
            PD.RadarRefresh()
            PD.Reply("Radar " .. ((not en) and "ON" or "OFF") .. ". (/pd radar on|off|lock|unlock|scale 50-200|reset|test|arrows on|off)")
        else
            PD.Reply("Usage: /pd radar on|off|lock|unlock|scale 50-200|reset|test|arrows on|off")
        end
    end
end, { "  /pd radar [on|off|lock|unlock|scale N|reset|test|arrows on|off] - Enemy radar (screen-position approximation)" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Radar.lua") end end
