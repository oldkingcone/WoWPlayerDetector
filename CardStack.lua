----------------------------------------------------------------------
-- PlayerDetector v4.3.3 - Enemy info card stack
-- One movable container (default: left side of the screen) lists the enemy
-- players you can see as uniform cards, instead of one card glued beside each
-- nameplate (those overlapped each other and followed the nameplates around).
--
--   * Sorted by threat score (high first), then most recently updated.
--   * At most N cards (default 5, 1-10) plus a "+N more" line.
--   * Fixed width/height/spacing, so cards can never overlap.
--   * Class-coloured header (name, level, spec/class) + tags (KOS, GANKER Nx,
--     TARGETING YOU, STEALTH), gear line, threat + PvP record line.
--   * Cards fade out when the enemy leaves (nameplate removed) or goes stale.
--   * /pd cards unlock to drag it, lock to fix it; position and scale are saved.
-- The small class/spec/threat tag under each nameplate box stays as the
-- per-nameplate marker.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before CardStack.lua!") end

local CARD_W, CARD_H, CARD_GAP, PAD = 240, 50, 4, 6
local MORE_H = 16
local STALE_AFTER = 15      -- seconds without an update -> fade out
local FADE_TIME = 1.0
local TICK = 0.1

local DEFAULTS = {
    cardStackEnabled = true,
    cardStackMax = 5,
    cardStackLocked = true,
    cardStackScale = 100,       -- percent
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end
PD.CARD_STACK_DIMENSIONS = { width = CARD_W, height = CARD_H, gap = CARD_GAP, more = MORE_H }
PD.CARD_LOCKED_HINT = "|cffff9900click after combat|r |cffaaaaaa(the card list was busy when the fight began)|r"

local S = PD.cardStack or { cards = {}, rows = {}, ticking = false }
PD.cardStack = S

local function ClassColor(class)
    return (PD.GetClassColor and PD.GetClassColor(class or "UNKNOWN")) or "|cffffffff"
end

local function SavePosition(f)
    if not (PD.db and PD.db.settings) then return end
    local point, _, relPoint, x, y = f:GetPoint(1)
    PD.db.settings.cardStackPos = { point = point or "TOPLEFT", relPoint = relPoint or "TOPLEFT",
        x = math.floor((tonumber(x) or 0) + 0.5), y = math.floor((tonumber(y) or 0) + 0.5) }
end

local function ApplyPosition(f)
    local pos = PD.db and PD.db.settings and PD.db.settings.cardStackPos
    f:ClearAllPoints()
    if type(pos) == "table" and pos.point and (not PD.IsSanePosition or PD.IsSanePosition(pos)) then
        f:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, tonumber(pos.x) or 0, tonumber(pos.y) or 0)
    else
        f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 24, -220)   -- clear of the player/target frames
    end
end

local function Container()
    if S.frame then return S.frame end
    local f = CreateFrame("Frame", "PDCardStack", UIParent)
    f:SetSize(CARD_W, CARD_H)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) if not PD.GetSetting("cardStackLocked") then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SavePosition(self); if PD.CardClickPlace then PD.CardClickPlace() end end)
    f.handle = f:CreateTexture(nil, "BACKGROUND")
    f.handle:SetAllPoints(f)
    f.handle:SetColorTexture(0.2, 0.6, 1, 0.25)
    f.handleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.handleText:SetPoint("BOTTOM", f, "TOP", 0, 2)
    f.handleText:SetText("PlayerDetector cards - drag to move, /pd cards lock")
    f.more = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.more:SetJustifyH("LEFT")
    S.frame = f
    ApplyPosition(f)
    PD.CardStackApplyLock()
    PD.CardStackApplyScale()
    return f
end

-- v4.3.3: shared card builder (stack rows and the target card beside the box).
function PD.CardStackBuildCard(parent)
    local r = CreateFrame("Frame", nil, parent)
    r:SetSize(CARD_W, CARD_H)
    r:EnableMouse(false)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints(r)
    r.bg:SetTexture("Interface\\AddOns\\PlayerDetector\\Media\\CardBG")   -- v4.3.2
    r.bg:SetAlpha(PD.CardBGAlpha and PD.CardBGAlpha() or 1)   -- v4.5.0: card style
    PD.cardsBuilt = PD.cardsBuilt or {}
    PD.cardsBuilt[#PD.cardsBuilt + 1] = r
    r.accent = r:CreateTexture(nil, "BORDER")
    r.accent:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
    r.accent:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0)
    r.accent:SetWidth(3)
    r.header = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    r.header:SetPoint("TOPLEFT", r, "TOPLEFT", PAD + 2, -PAD + 1)
    r.header:SetPoint("TOPRIGHT", r, "TOPRIGHT", -PAD, -PAD + 1)
    r.header:SetJustifyH("LEFT")
    r.header:SetWordWrap(false)
    r.line1 = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.line1:SetPoint("TOPLEFT", r.header, "BOTTOMLEFT", 0, -2)
    r.line1:SetPoint("TOPRIGHT", r.header, "BOTTOMRIGHT", 0, -2)
    r.line1:SetJustifyH("LEFT")
    r.line1:SetWordWrap(false)
    r.line2 = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.line2:SetPoint("TOPLEFT", r.line1, "BOTTOMLEFT", 0, -2)
    r.line2:SetPoint("TOPRIGHT", r.line1, "BOTTOMRIGHT", 0, -2)
    r.line2:SetJustifyH("LEFT")
    r.line2:SetWordWrap(false)
    return r
end

local function Row(i)
    local r = S.rows[i]
    if r then return r end
    r = PD.CardStackBuildCard(Container())
    -- v4.3.3: hover only. Motion events on, clicks pass straight through
    -- (to the drag area when unlocked, else to the world); no click action.
    r:EnableMouse(true)
    if r.SetMouseClickEnabled then r:SetMouseClickEnabled(false) end
    r:SetScript("OnEnter", function(self) if PD.CardHoverStart then PD.CardHoverStart(self.guid, self) end end)
    r:SetScript("OnLeave", function(self) if PD.CardHoverEnd then PD.CardHoverEnd(self.guid) end end)
    S.rows[i] = r
    return r
end

local TARGET_GOLD = { r = 1, g = 0.82, b = 0 }
function PD.CardStackApplyPosition() if S.frame then ApplyPosition(S.frame); if PD.CardClickPlace then PD.CardClickPlace() end end end   -- v4.3.7 (/pd reset ui)

-- Fill a card frame from a card record. opts.target = "stack" draws the
-- TARGET accent; opts.hint replaces the gear line (hover with no plate).
local NO_OPTS = {}
local tagScratch = {}   -- v4.4.1: reused (FillCard runs only when a card changed)
function PD.CardStackFillCard(r, c, opts)
    opts = opts or NO_OPTS
    local cc = ClassColor(c.class)
    local who = cc .. tostring(c.name or "?") .. "|r"
    local lvl = PD.LevelText and PD.LevelText(c.level) or (tonumber(c.level) and tostring(c.level) or "")   -- v4.6.0: coloured by level gap
    if lvl ~= "" then lvl = " " .. lvl .. "|cffcccccc" end
    local what = (c.spec and c.spec ~= "Unknown" and (c.spec .. " ") or "") .. tostring(c.class or "")
    local all = tagScratch
    for i = #all, 1, -1 do all[i] = nil end
    if c.tags then for _, t in ipairs(c.tags) do all[#all + 1] = t end end
    -- v4.4.0: live combat tags (REZZING / ON YOU / DEFENDING), set by LiveCombat.lua
    if c.liveTags then
        for _, t in ipairs(PD.LIVE_TAG_ORDER) do
            local v = c.liveTags[t]
            if v then all[#all + 1] = (type(v) == "string" and v) or PD.LIVE_TAG_TEXT[t] or t end
        end
    end
    local tags = (#all > 0) and ("  " .. table.concat(all, " ")) or ""
    for i = #all, 1, -1 do all[i] = nil end
    local prefix = opts.target and "|cffffd100TARGET|r " or ""
    r.header:SetText(prefix .. who .. "|cffcccccc" .. lvl .. " " .. what .. "|r" .. tags)
    r.line1:SetText(opts.hint or tostring(c.gearLine or ""))
    local l2 = tostring(c.threatLine or "")
    if c.pvpLine and c.pvpLine ~= "" then l2 = l2 .. (l2 ~= "" and "   " or "") .. c.pvpLine end
    if c.engageLine and c.engageLine ~= "" then l2 = l2 .. "   " .. c.engageLine end
    r.line2:SetText(l2)
    local col = (opts.target and TARGET_GOLD) or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[c.class or ""])
    if col then r.accent:SetColorTexture(col.r, col.g, col.b, 1) else r.accent:SetColorTexture(1, 1, 1, 1) end
    r.accent:SetWidth(opts.target and 6 or 3)
    if PD.LevelTintCard then PD.LevelTintCard(r, c) end   -- v4.6.0: border by level gap
    r.guid = c.guid
end

----------------------------------------------------------------------
-- Model
----------------------------------------------------------------------
function PD.CardStackUpdate(guid, data)
    if not guid or type(data) ~= "table" then return end
    local isNew = S.cards[guid] == nil
    local c = S.cards[guid] or { guid = guid, firstAt = GetTime() }
    for k, v in pairs(data) do c[k] = v end
    c.updatedAt = GetTime()
    if data.zone == nil then c.zone = GetRealZoneText and GetRealZoneText() or c.zone end
    if data.subzone == nil then c.subzone = GetSubZoneText and GetSubZoneText() or c.subzone end
    c.seq = (S.seq or 0) + 1
    S.seq = c.seq
    c.ver = (c.ver or 0) + 1   -- v4.4.1: row redraw only when the card changed
    c.leaving, c.alpha = nil, 1
    -- v4.7.0: ganker threat (decayed gank history), refreshed when the history changed
    local hg = PD.history and PD.history.gen or 0
    if PD.GankerThreat and (isNew or c._gtGen ~= hg) and type(c.name) == "string" then
        local okT, v = pcall(PD.GankerThreat, c.name, guid)
        c.gankerThreat, c._gtGen = okT and v or 0, hg
    end
    S.cards[guid] = c
    PD.CardStackRefresh()
    -- v4.3.7: a new enemy also gets a top banner line (throttled), so the
    -- banner is part of the everyday loop, not only kills/KOS/revenge.
    if isNew and PD.ShowBanner and PD.GetSetting("bannerOnSpotted") and not tostring(guid):find("^TEST") then
        local who = (type(data.name) == "string" and data.name) or "Enemy player"
        local lvl = tonumber(data.level)
        pcall(PD.ShowBanner, { key = "spotted", cooldown = 30, tag = "ENEMY NEARBY",
            text = who .. ((lvl and lvl ~= 0) and (" lvl " .. (PD.LevelText and PD.LevelText(lvl) or lvl)) or "") .. (data.anonymous and "  |cffaaaaaa(identity hidden)|r" or ""),
            icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 1, 0.35, 0.2 }, duration = 3 })
    end
end

function PD.CardStackRemove(guid)
    local c = guid and S.cards[guid]
    if c and not c.leaving then
        c.leaving = GetTime()
        PD.CardStackRefresh()
    end
end

-- v4.4.0: live tags on a card (key = card key, tag = "REZZING"|"ON YOU"|"DEFENDING").
PD.LIVE_TAG_ORDER = { "REZZING", "ON YOU", "DEFENDING", "STEALTH" }
PD.LIVE_TAG_TEXT = {
    ["STEALTH"] = "|cffcc66ffSTEALTH|r",   -- v4.4.3: usually a custom text ("used Vanish")
    ["REZZING"] = "|cff40ff40REZZING|r",
    ["ON YOU"] = "|cffff3030ON YOU|r",
    ["DEFENDING"] = "|cff66ccffDEFENDING|r",
}
-- v4.5.0: DEFENDING follows the Colors tab "Ally" colour
function PD.RefreshLiveTagColors()
    PD.LIVE_TAG_TEXT["DEFENDING"] = (PD.ColorHex and PD.ColorHex("ally") or "|cff66ccff") .. "DEFENDING|r"
end
function PD.CardSetLiveTag(key, tag, on)
    local c = key and S.cards[key]
    if not c then return false end
    c.liveTags = c.liveTags or {}
    local val = (type(on) == "string" and on) or (on and true) or nil   -- a string = custom tag text
    if c.liveTags[tag] == val then return false end
    c.liveTags[tag] = val
    c.ver = (c.ver or 0) + 1
    PD.CardStackRefresh()
    return true
end
function PD.CardHasLiveTag(key, tag)
    local c = key and S.cards[key]
    return c and c.liveTags and c.liveTags[tag] and true or false
end
-- v4.4.0: keep a visible enemy's card fresh (resync) without rebuilding it.
function PD.CardStackTouch(key)
    local c = key and S.cards[key]
    if c and not c.leaving then c.updatedAt = GetTime() end
end
-- v4.4.0: drop a card at once (anonymous "unit:" card replaced by the real one).
function PD.CardStackDrop(key)
    if key and S.cards[key] then S.cards[key] = nil; PD.CardStackRefresh() end
end
function PD.CardStackHas(key)   -- v4.4.1 (box fast path)
    local c = key and S.cards[key]
    return c ~= nil and not c.leaving
end

function PD.CardStackClear()
    for k in pairs(S.cards) do S.cards[k] = nil end
    PD.CardStackRefresh()
end

-- v4.4.1: the sort, the layout and the per-row state reuse their tables; a
-- row is refilled only when its card, target/hover state or settings changed;
-- the fade/stale tick is one driver job that sleeps with no cards.
local function CardLess(a, b)
    local la, lb = a.leaving and 1 or 0, b.leaving and 1 or 0
    if la ~= lb then return la < lb end                     -- leaving cards sink to the bottom
    local oa = (a.liveTags and a.liveTags["ON YOU"]) and 1 or 0
    local ob = (b.liveTags and b.liveTags["ON YOU"]) and 1 or 0
    if oa ~= ob then return oa > ob end                     -- v4.4.0: enemies on you first
    if S.sortThreat then                                    -- v4.7.0: optional ganker-threat order
        local ga, gb = a.gankerThreat or 0, b.gankerThreat or 0
        if ga ~= gb then return ga > gb end
    end
    if (a.threatScore or 0) ~= (b.threatScore or 0) then return (a.threatScore or 0) > (b.threatScore or 0) end
    return (a.seq or 0) > (b.seq or 0)                       -- then most recent
end
local sortScratch = {}
local function Sorted()
    local list = sortScratch
    for i = #list, 1, -1 do list[i] = nil end
    S.sortThreat = PD.GetSetting and PD.GetSetting("cardSortThreat") == true
    local n = 0
    for _, c in pairs(S.cards) do n = n + 1; list[n] = c end
    if n > 1 then table.sort(list, CardLess) end
    return list
end

-- Pure layout: { cards = { {card, y, h} ... }, more = n, moreY = y, height = total }
-- (v4.4.1: the returned table is reused by the next call)
local layoutOut = { cards = {}, more = 0 }
local slotPool = {}
local frozenUsed = {}
function PD.CardStackLayout()
    local list = Sorted()
    local maxN = math.max(1, math.min(10, tonumber(PD.GetSetting("cardStackMax")) or 5))
    local out = layoutOut
    local slots = out.cards
    for i = #slots, 1, -1 do slots[i] = nil end
    out.more, out.moreY = 0, nil
    local y, k = 0, 0
    -- v4.6.0: in combat the click buttons cannot be re-pointed, so every slot whose button is bound
    -- keeps showing the player that button targets (a ghost row if that card left); the other cards
    -- fill the free slots below and carry the "click after combat" hint (CardClick.lua).
    local frozen = PD.CardClickFrozenSlots and PD.CardClickFrozenSlots()
    if frozen then
        for kk in pairs(frozenUsed) do frozenUsed[kk] = nil end
        local nf = #frozen
        if nf > maxN then nf = maxN end
        for i = 1, nf do
            local key = frozen[i]
            local c = S.cards[key] or (PD.CardClickGhost and PD.CardClickGhost(i))
            if c then
                k = k + 1
                local slot = slotPool[k]
                if not slot then slot = {}; slotPool[k] = slot end
                slot.card, slot.y, slot.h, slot.w, slot.locked = c, -y, CARD_H, CARD_W, false
                slots[k] = slot
                y = y + CARD_H + CARD_GAP
                frozenUsed[c] = true
            end
        end
    end
    for i = 1, #list do
        local c = list[i]
        if frozen and frozenUsed[c] then
            -- already pinned to its bound slot
        elseif k < maxN then
            k = k + 1
            local slot = slotPool[k]
            if not slot then slot = {}; slotPool[k] = slot end
            slot.card, slot.y, slot.h, slot.w, slot.locked = c, -y, CARD_H, CARD_W, frozen and true or false
            slots[k] = slot
            y = y + CARD_H + CARD_GAP
        elseif not c.leaving then
            out.more = out.more + 1
        end
    end
    for i = #list, 1, -1 do list[i] = nil end
    if out.more > 0 then
        out.moreY = -y
        y = y + MORE_H
    end
    out.height = math.max(CARD_H, y - ((out.more > 0) and 0 or CARD_GAP))
    return out
end

function PD.CardStackTick(_, job)
    local now, any, changed = GetTime(), false, false
    for guid, c in pairs(S.cards) do
        if not c.leaving and (now - (c.updatedAt or now)) > STALE_AFTER then c.leaving = now; changed = true end
        if c.leaving then
            local a = 1 - (now - c.leaving) / FADE_TIME
            if a <= 0 then S.cards[guid] = nil else c.alpha = a end
            changed = true
        end
        any = true
    end
    if changed or S.dirty then PD.CardStackRender() end
    if not any then
        S.ticking = false
        return PD.DRIVER_SLEEP
    end
end

function PD.CardStackRefresh()
    PD.CardStackRender()
    if next(S.cards) then
        S.ticking = true
        if S.job and not S.job:IsCancelled() then
            S.job:Resume()
        elseif PD.DriverEvery then
            S.job = PD.DriverEvery("card stack", TICK, PD.CardStackTick)
        end
    end
end

local fillOpts = {}
function PD.CardStackRender()
    if not PD.db then return end
    local f = Container()
    local unlocked = not PD.GetSetting("cardStackLocked")
    if not PD.GetSetting("cardStackEnabled") then
        if not (PD.CardClickPinned and PD.CardClickPinned()) then   -- v4.6.0: bound buttons stay matched until combat ends
            f:Hide()
            if PD.CardClickAfterRender then PD.CardClickAfterRender(nil, f) end
            return
        end
    end
    S.dirty = false
    local gen = PD.settingsGen or 0
    local L = PD.CardStackLayout()
    local n = #L.cards
    for i = 1, n do
        local slot = L.cards[i]
        local r, c = Row(i), slot.card
        if r._y ~= slot.y then
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", f, "TOPLEFT", 0, slot.y)
            r._y = slot.y
        end
        local isTarget = (S.targetGuid ~= nil and c.guid == S.targetGuid)
        local hint = (S.hoverGuid ~= nil and c.guid == S.hoverGuid) and S.hoverHint or nil
        if hint == nil and slot.locked then hint = PD.CARD_LOCKED_HINT end   -- v4.6.0
        if r._card ~= c or r._ver ~= c.ver or r._isTarget ~= isTarget or r._hint ~= hint or r._gen ~= gen then
            fillOpts.target, fillOpts.hint = isTarget, hint
            PD.CardStackFillCard(r, c, fillOpts)
            fillOpts.target, fillOpts.hint = nil, nil
            r._card, r._ver, r._isTarget, r._hint, r._gen = c, c.ver, isTarget, hint, gen
        end
        local a = c.alpha or 1
        if r._alpha ~= a then r:SetAlpha(a); r._alpha = a end
        r:Show()
    end
    for i = n + 1, #S.rows do
        local r = S.rows[i]
        if r.guid ~= nil or r._card ~= nil then r:Hide(); r.guid = nil; r._card = nil end
    end
    if L.more > 0 then
        if S.moreN ~= L.more or S.moreY ~= L.moreY then
            f.more:ClearAllPoints()
            f.more:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, L.moreY - 2)
            f.more:SetText("|cffaaaaaa+" .. L.more .. " more|r")
            S.moreN, S.moreY = L.more, L.moreY
        end
        f.more:Show()
    elseif S.moreN ~= 0 then
        f.more:SetText("")
        f.more:Hide()
        S.moreN, S.moreY = 0, nil
    end
    if S.height ~= L.height then f:SetHeight(L.height); S.height = L.height end
    S.lastLayout = L
    local pinned = PD.CardClickPinned and PD.CardClickPinned()   -- v4.6.0: a bound button never floats over nothing
    if n > 0 or unlocked or pinned then f:Show() else f:Hide() end
    if PD.CardClickAfterRender then PD.CardClickAfterRender(L, f) end   -- v4.6.0: click buttons follow the rows
end

function PD.CardStackApplyLock()
    local f = S.frame
    if not f then return end
    local locked = PD.GetSetting("cardStackLocked") and true or false
    f:EnableMouse(not locked)
    if locked then f.handle:Hide(); f.handleText:Hide() else f.handle:Show(); f.handleText:Show() end
    if PD.CardClickSync then PD.CardClickSync() end   -- v4.6.0: buttons step aside while you drag
end

function PD.CardStackApplyScale()
    local f = S.frame
    if not f then return end
    local pct = math.max(50, math.min(200, tonumber(PD.GetSetting("cardStackScale")) or 100))
    f:SetScale(pct / 100)
    f:SetAlpha(math.max(20, math.min(100, tonumber(PD.GetSetting("cardAlpha")) or 100)) / 100)   -- v4.5.0
    if PD.CardClickPlace then PD.CardClickPlace() end   -- v4.6.0
end

-- v4.5.0: card style (background opacity) on every card built so far (stack + target card)
function PD.CardStackApplyStyle()
    local a = PD.CardBGAlpha and PD.CardBGAlpha() or 1
    for _, r in ipairs(PD.cardsBuilt or {}) do if r.bg then r.bg:SetAlpha(a) end end
    if PD.CardStackRefresh then PD.CardStackRefresh() end
end

----------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------
PD.RegisterCommand("cards", function(args)
    local sub = args[2] or ""
    if sub == "lock" or sub == "unlock" then
        PD.SetSetting("cardStackLocked", sub == "lock")
        Container()
        PD.CardStackApplyLock()
        PD.CardStackRender()
        PD.Print("Card stack " .. (sub == "lock" and "locked." or "unlocked: drag the blue area, then /pd cards lock."))
    elseif sub == "reset" then
        if PD.db and PD.db.settings then PD.db.settings.cardStackPos = nil end
        ApplyPosition(Container())
        if PD.CardClickPlace then PD.CardClickPlace() end
        PD.Print("Card stack position reset.")
    elseif sub == "max" and tonumber(args[3]) then
        PD.SetSetting("cardStackMax", math.max(1, math.min(10, math.floor(tonumber(args[3])))))
        PD.CardStackRender()
        PD.Print("Card stack shows up to " .. PD.GetSetting("cardStackMax") .. " cards.")
    elseif sub == "scale" and tonumber(args[3]) then
        PD.SetSetting("cardStackScale", math.max(50, math.min(200, math.floor(tonumber(args[3])))))
        PD.CardStackApplyScale()
        PD.Print("Card stack scale " .. PD.GetSetting("cardStackScale") .. "%.")
    elseif sub == "on" or sub == "off" then
        PD.SetSetting("cardStackEnabled", sub == "on")
        PD.CardStackRender()
        PD.Print("Enemy card stack " .. (sub == "on" and "ON" or "OFF") .. ".")
    elseif sub == "click" and PD.CardClickCommand then
        PD.CardClickCommand(args)
    elseif (sub == "target" or sub == "hover") and PD.CardFocusCommand then
        PD.CardFocusCommand(args)
    elseif sub == "test" then
        local demo = {
            { "Margot", "PRIEST", 54, "Shadow", 8, "|cffff8000Threat: High|r" },
            { "Jerm", "ROGUE", 51, "Subtlety", 7, "|cffffff00Threat: Medium|r", { "|cffff4040GANKER 1x|r" } },
            { "Brakka", "WARRIOR", 54, nil, 3, "|cff00ff00Threat: Low|r" },
            { "Leafy", "DRUID", 50, "Feral", 3, "|cff00ff00Threat: Low|r" },
            { "Sneaks", "ROGUE", 40, nil, 1, "|cff888888Threat: Trivial|r" },
            { "Extra", "MAGE", 60, "Frost", 2, "|cff00ff00Threat: Low|r" },
        }
        for i, d in ipairs(demo) do
            PD.CardStackUpdate("TEST-" .. i, { name = d[1], class = d[2], level = d[3], spec = d[4], threatScore = d[5],
                threatLine = d[6], tags = d[7] or {}, gearLine = "iLvl: n/a (out of inspect range)", pvpLine = "PvP: 0k/0d [even]" })
        end
        PD.Print("Showing demo cards (they fade after " .. STALE_AFTER .. "s).")
    else
        PD.Print("Usage: /pd cards lock|unlock|reset|max N|scale 50-200|on|off|test")
        PD.Print("       /pd cards target on|off|side auto|left|right|scale 50-200 ; /pd cards hover on|off ; /pd cards click on|off")
    end
end, {
    "  /pd cards unlock|lock|reset - Move the enemy card stack (position saved)",
    "  /pd cards max N | scale P | on|off | test - Card count (1-10), scale %, toggle, demo",
    "  /pd cards target on|off|side auto|left|right|scale P - Card beside your target's box",
    "  /pd cards hover on|off - Mouse over a card: arrow over that player in the world (radar points when off screen)",
    "  /pd cards click on|off - Click a card: left = target, right = focus, shift = profile (set out of combat)",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("CardStack.lua") end end
