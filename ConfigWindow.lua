----------------------------------------------------------------------
-- PlayerDetector v4.5.0 - Appearance & Sounds window
--   /pd config (or /pd ui), minimap button right-click, the Addon
--   Compartment (right-click) or the button in the Settings panel.
--   Tabs: Sounds, Themes, Colors, Layout, Presets; a live preview on the right.
-- Nothing here exists until the window is first opened; each tab's controls
-- are built the first time that tab is shown and reused afterwards. Plain
-- frames only (no secure templates), so it opens in combat too. Dropdowns are
-- a small own flyout list (UIDropDownMenu taints and is heavy for 13 rows).
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before ConfigWindow.lua!") end

local W = { tabs = {}, pages = {}, refresh = {}, swatches = {} }
PD.configWindow = W
local WHITE = "Interface\\AddOns\\PlayerDetector\\Media\\White8"
local TAB_NAMES = { "Sounds", "Themes", "Colors", "Layout", "Presets" }
local WIN_W, WIN_H, LEFT_W = 780, 500, 500

local function Tex(parent, layer, r, g, b, a)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND")
    t:SetTexture(WHITE)
    t:SetVertexColor(r or 1, g or 1, b or 1, a or 1)
    return t
end
local function Text(parent, font, txt)
    local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    fs:SetJustifyH("LEFT")
    if txt then fs:SetText(txt) end
    return fs
end
local function Button(parent, label, w, h, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w or 90, h or 22)
    b:SetText(label)
    b:RegisterForClicks("LeftButtonUp")
    if onClick then b:SetScript("OnClick", onClick) end
    return b
end
local function Status(msg)
    if W.status then W.status:SetText(msg or "") end
end
local function RefreshAll()
    for i = 1, #W.refresh do pcall(W.refresh[i]) end
    if PD.ConfigPreviewRefresh then pcall(PD.ConfigPreviewRefresh) end
end
W.RefreshAll = RefreshAll

-- Checkbox: own label; state comes from get() (not GetChecked), so a click
-- always flips the saved value and the box follows it.
local function Check(parent, label, get, set)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb.label = Text(parent, "GameFontHighlight", label)
    cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    cb.Refresh = function() cb:SetChecked(get() and true or false) end
    cb:SetScript("OnClick", function()
        local v = not get()
        set(v)
        cb:SetChecked(v)
        RefreshAll()
    end)
    W.refresh[#W.refresh + 1] = cb.Refresh
    cb.Refresh()
    return cb
end

----------------------------------------------------------------------
-- Flyout dropdown (one shared list frame, pooled rows)
----------------------------------------------------------------------
-- v4.5.3: at most FLYOUT_MAX_ROWS visible rows (pooled, relabelled on scroll:
-- mouse wheel or the ^ / v buttons), header rows ({ header = "..." }) are not
-- clickable, and the list sits in FULLSCREEN_DIALOG above the DIALOG window
-- (Play buttons included) on an opaque background.
local flyout
local ROW_H, FLYOUT_MAX_ROWS = 18, 16
W.FLYOUT_MAX_ROWS = FLYOUT_MAX_ROWS
local FlyoutRender
local function FlyoutRow(i)
    local f = flyout
    local b = f.rows[i]
    if b then return b end
    b = CreateFrame("Button", nil, f)
    b:SetHeight(ROW_H)
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -4 - (i - 1) * ROW_H)   -- width set on open
    b.hl = Tex(b, "HIGHLIGHT", 1, 0.82, 0, 0.25)
    b.hl:SetAllPoints(b)
    b.text = Text(b, "GameFontHighlightSmall")
    b.text:SetPoint("LEFT", b, "LEFT", 4, 0)
    b:SetScript("OnClick", function(self)
        if self.isHeader then return end
        local pick, value = f.onPick, self.value
        f:Hide()
        if pick then pick(value) end
    end)
    f.rows[i] = b
    return b
end
local function FlyoutScroll(delta)
    local f = flyout
    if not f or not f.items then return end
    local maxOff = math.max(0, #f.items - f.visible)
    local o = f.offset - delta
    if o < 0 then o = 0 elseif o > maxOff then o = maxOff end
    if o ~= f.offset then f.offset = o; FlyoutRender() end
end
W.FlyoutScroll = FlyoutScroll
local function ArrowButton(label, delta)
    local b = CreateFrame("Button", nil, flyout)
    b:SetSize(14, 14)
    b.bg = Tex(b, "BACKGROUND", 0.25, 0.25, 0.3, 1)
    b.bg:SetAllPoints(b)
    b.text = Text(b, "GameFontHighlightSmall", label)
    b.text:SetPoint("CENTER", b, "CENTER", 0, 0)
    b:SetScript("OnClick", function() FlyoutScroll(delta * (flyout.visible - 1)) end)
    return b
end
FlyoutRender = function()
    local f = flyout
    local items, off, vis, current = f.items, f.offset, f.visible, f.current
    for i = 1, vis do
        local b = FlyoutRow(i)
        local it = items[off + i]
        if it.header then
            b.isHeader, b.value = true, nil
            b.text:SetText("|cffffd100" .. it.header .. "|r")
            b.hl:SetAlpha(0)
        else
            b.isHeader, b.value = false, it.key
            b.text:SetText((it.key == current and "|cff40ff40>|r " or "   ") .. it.label)
            b.hl:SetAlpha(1)
        end
        b:Show()
    end
    for i = vis + 1, #f.rows do f.rows[i]:Hide() end
    local scroll = #items > vis
    if scroll then
        f.up:Show(); f.down:Show(); f.track:Show(); f.thumb:Show()
        local trackH = vis * ROW_H - 28
        local th = math.max(10, math.floor(trackH * vis / #items))
        local maxOff = #items - vis
        f.thumb:SetHeight(th)
        f.thumb:ClearAllPoints()
        f.thumb:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -18 - math.floor((trackH - th) * off / maxOff))
    else
        f.up:Hide(); f.down:Hide(); f.track:Hide(); f.thumb:Hide()
    end
end
local function OpenFlyout(owner, items, current, onPick)
    if not flyout then
        flyout = CreateFrame("Frame", "PlayerDetectorConfigFlyout", W.frame)
        flyout:SetFrameStrata("FULLSCREEN_DIALOG")
        flyout:SetToplevel(true)
        flyout:SetClampedToScreen(true)
        flyout:EnableMouse(true)
        flyout:EnableMouseWheel(true)
        flyout:SetScript("OnMouseWheel", function(_, delta) FlyoutScroll(delta * 3) end)
        flyout.edge = Tex(flyout, "BACKGROUND", 0.75, 0.6, 0.2, 1)   -- 1 px frame around a dark list
        flyout.edge:SetAllPoints(flyout)
        flyout.bg = Tex(flyout, "BORDER", 0.08, 0.08, 0.1, 1)          -- opaque: nothing shows through
        flyout.bg:SetPoint("TOPLEFT", flyout, "TOPLEFT", 1, -1)
        flyout.bg:SetPoint("BOTTOMRIGHT", flyout, "BOTTOMRIGHT", -1, 1)
        flyout.rows = {}
        flyout.up = ArrowButton("^", 1)
        flyout.up:SetPoint("TOPRIGHT", flyout, "TOPRIGHT", -3, -3)
        flyout.down = ArrowButton("v", -1)
        flyout.down:SetPoint("BOTTOMRIGHT", flyout, "BOTTOMRIGHT", -3, 3)
        flyout.track = Tex(flyout, "ARTWORK", 0.2, 0.2, 0.24, 1)
        flyout.track:SetWidth(8)
        flyout.track:SetPoint("TOP", flyout.up, "BOTTOM", 0, -1)
        flyout.track:SetPoint("BOTTOM", flyout.down, "TOP", 0, 1)
        flyout.thumb = Tex(flyout, "OVERLAY", 0.75, 0.6, 0.2, 1)
        flyout.thumb:SetWidth(8)
        W.flyout = flyout
    end
    local n = #items
    local vis = math.min(n, FLYOUT_MAX_ROWS)
    flyout.items, flyout.visible, flyout.current = items, vis, current
    -- start with the current choice in view
    local idx = 1
    for i = 1, n do if items[i].key ~= nil and items[i].key == current then idx = i; break end end
    local off = idx - math.floor(vis / 2)
    if off > n - vis then off = n - vis end
    if off < 0 then off = 0 end
    flyout.offset = off
    flyout.onPick, flyout.owner = onPick, owner
    flyout:ClearAllPoints()
    flyout:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
    local fw = math.max(owner:GetWidth(), (n > vis) and 214 or 170)
    flyout:SetSize(fw, vis * ROW_H + 8)
    -- always above the window and everything on it (same strata, higher level as a backstop)
    flyout:SetFrameLevel(((W.frame and W.frame:GetFrameLevel()) or 1) + 50)
    local rowW = fw - 8 - ((n > vis) and 14 or 0)
    for i = 1, vis do FlyoutRow(i):SetWidth(rowW) end
    FlyoutRender()
    flyout:Show()
end
local function LabelOf(items, v)
    for i = 1, #items do if items[i].key ~= nil and items[i].key == v then return items[i].label end end
    return PD.AlertChoiceLabel and PD.AlertChoiceLabel(v) or tostring(v)
end
-- items: list of {key, label} or a function returning one
local function Dropdown(parent, w, items, get, set)
    local b = Button(parent, "", w, 22)
    local function List() return type(items) == "function" and items() or items end
    b.Refresh = function() b:SetText(LabelOf(List(), get()) .. "  |cffaaaaaav|r") end
    b:SetScript("OnClick", function(self)
        if flyout and flyout:IsShown() and flyout.owner == self then flyout:Hide(); return end
        OpenFlyout(self, List(), get(), function(v) set(v); RefreshAll() end)
    end)
    W.refresh[#W.refresh + 1] = b.Refresh
    b.Refresh()
    return b
end
W.Dropdown, W.OpenFlyout = Dropdown, OpenFlyout

local function KeyList(values, labels)
    local out = {}
    for i, v in ipairs(values) do out[i] = { key = v, label = (labels and labels[v]) or (v:gsub("^%l", string.upper)) } end
    return out
end

----------------------------------------------------------------------
-- Sounds tab
----------------------------------------------------------------------
local THROTTLES = { { key = 0, label = "No limit" }, { key = 1, label = "1 s" }, { key = 2, label = "2 s" },
    { key = 3, label = "3 s" }, { key = 5, label = "5 s" }, { key = 10, label = "10 s" } }
-- v4.5.1: Play buttons and dropdown picks preview through PD.PreviewSound
-- (no gates, Master channel) and say what happened.
function W.Preview(ev, choice)
    local ok, kind, target, fb = PD.PreviewSound(ev, choice)
    local label = PD.AlertChoiceLabel(choice or PD.AlertSoundChoice(ev))
    if kind == "none" then Status(label .. ": nothing to play.")
    elseif ok and fb then Status("|cffffcc00Sound file not loaded: played the game sound instead. Fully restart WoW (not /reload).|r")
    elseif ok then Status("Playing: " .. label)
    else Status("|cffff6060Not played: " .. label .. " (/pd alerts debug " .. tostring(ev) .. ")|r") end
    return ok
end
local function BuildSounds(p)
    local master = Check(p, "Play alert sounds", function() return PD.GetSetting("soundEnabled") ~= false end,
        function(v) PD.SetSetting("soundEnabled", v) end)
    master:SetPoint("TOPLEFT", p, "TOPLEFT", 4, -4)
    local rest = Check(p, "Mute in cities / inns", function() return PD.GetSetting("soundMuteResting") == true end,
        function(v) PD.SetSetting("soundMuteResting", v) end)
    rest:SetPoint("TOPLEFT", p, "TOPLEFT", 250, -4)
    local cl = Text(p, "GameFontNormalSmall", "Channel")
    cl:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -38)
    local ch = Dropdown(p, 110, KeyList(PD.ALERT_CHANNELS or { "Master" }), PD.AlertSoundChannel,
        function(v) PD.SetSetting("soundChannel", v) end)
    ch:SetPoint("TOPLEFT", p, "TOPLEFT", 64, -33)
    local tl = Text(p, "GameFontNormalSmall", "Repeat limit")
    tl:SetPoint("TOPLEFT", p, "TOPLEFT", 196, -38)
    local th = Dropdown(p, 90, THROTTLES, function() return tonumber(PD.GetSetting("soundThrottle")) or 2 end,
        function(v) PD.SetSetting("soundThrottle", v) end)
    th:SetPoint("TOPLEFT", p, "TOPLEFT", 276, -33)
    local note = Text(p, "GameFontDisableSmall", "WoW has no per-sound volume: use the channel's slider in Sound settings.")
    note:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -60)
    local y = -80
    for _, e in ipairs(PD.ALERT_EVENTS or {}) do
        local ev = e.key
        local on = Check(p, e.label, function() return PD.AlertSoundEnabled(ev) end,
            function(v) PD.SetAlertSoundEnabled(ev, v) end)
        on:SetPoint("TOPLEFT", p, "TOPLEFT", 4, y)
        local dd = Dropdown(p, 170, function() return PD.AlertChoiceMenu(ev) end, function() return PD.AlertSoundChoice(ev) end,
            function(v) PD.SetAlertSound(ev, v); W.Preview(ev, v) end)
        dd:SetPoint("TOPLEFT", p, "TOPLEFT", 220, y - 1)
        local pv = Button(p, "Play", 54, 22, function() W.Preview(ev) end)
        pv:SetPoint("LEFT", dd, "RIGHT", 6, 0)
        W.soundRows = W.soundRows or {}
        W.soundRows[ev] = { check = on, dropdown = dd, preview = pv }
        y = y - 26
    end
end

----------------------------------------------------------------------
-- Themes tab
----------------------------------------------------------------------
local STYLE_LABELS = {
    boxStyle = { standard = "Standard (4 px)", thin = "Thin (2 px)", bold = "Bold (6 px)" },
    cardStyle = { dark = "Dark", glass = "Glass (see-through)", clear = "Clear (text only)" },
    bannerStyle = { standard = "Standard", compact = "Compact (lighter)", minimal = "Minimal (text only)" },
}
local function BuildThemes(p)
    local y = -8
    local function Row(label, w, items, get, set)
        local l = Text(p, "GameFontNormal", label)
        l:SetPoint("TOPLEFT", p, "TOPLEFT", 8, y - 4)
        local dd = Dropdown(p, w or 200, items, get, set)
        dd:SetPoint("TOPLEFT", p, "TOPLEFT", 190, y)
        y = y - 34
        return dd
    end
    W.themeDropdowns = {}
    W.themeDropdowns.textureTheme = Row("Texture theme", 200, function()
        local out = {}
        for i, t in ipairs(PD.GetAvailableTextureThemes and PD.GetAvailableTextureThemes() or { "builtin" }) do
            out[i] = { key = t, label = t == "builtin" and "Built-in (PlayerDetector)" or (t:gsub("^%l", string.upper)) }
        end
        return out
    end, function() return PD.GetConfiguredTextureTheme and PD.GetConfiguredTextureTheme() or "builtin" end,
        function(v) if PD.SetTextureTheme and PD.SetTextureTheme(v) then PD.AppearanceChanged("theme") end end)
    for _, key in ipairs({ "boxStyle", "cardStyle", "bannerStyle" }) do
        local k = key
        local label = (k == "boxStyle" and "Enemy box border") or (k == "cardStyle" and "Card background") or "Banner style"
        W.themeDropdowns[k] = Row(label, 200, KeyList(PD.APPEARANCE_STYLE_VALUES[k], STYLE_LABELS[k]),
            function() return PD.GetSetting(k) end, function(v) PD.SetStyle(k, v) end)
    end
    W.themeDropdowns.deathMarkerStyle = Row("Death marker", 200,
        { { key = "tombstone", label = "Tombstone" }, { key = "bloodx", label = "Red drop with X" }, { key = "skull", label = "Skull (old)" } },
        function() return PD.GetSetting("deathMarkerStyle") or "tombstone" end,
        function(v) PD.SetSetting("deathMarkerStyle", v); PD.AppearanceChanged("theme") end)
    W.themeDropdowns.deathMarkerColor = Row("Death marker colour", 200,
        { { key = "crimson", label = "Crimson" }, { key = "white", label = "White" }, { key = "pink", label = "Pink" } },
        function() return PD.GetSetting("deathMarkerColor") or "crimson" end,
        function(v) PD.SetSetting("deathMarkerColor", v); PD.AppearanceChanged("theme") end)
    local hint = Text(p, "GameFontDisableSmall", "Changes apply at once to boxes, cards, the banner, radar and map pins.\nThe preview on the right shows the result.")
    hint:SetPoint("TOPLEFT", p, "TOPLEFT", 8, y - 6)
end

----------------------------------------------------------------------
-- Colors tab (ColorPickerFrame; Blizzard_ColorPickerFrame is always loaded)
----------------------------------------------------------------------
function PD.ConfigPickColor(key)
    local cpf = rawget(_G, "ColorPickerFrame")
    local c = PD.GetColor(key)
    if not c then return false end
    if not (cpf and cpf.SetupColorPickerAndShow) then
        PD.Print("The colour picker is not available; use a preset or /pd config later.")
        return false
    end
    local r0, g0, b0, a0 = c[1], c[2], c[3], c[4] or 1
    local function Apply()
        local r, g, b = cpf:GetColorRGB()
        local a = cpf.GetColorAlpha and cpf:GetColorAlpha() or a0
        PD.SetColor(key, r, g, b, a)
        RefreshAll()
    end
    cpf:SetupColorPickerAndShow({
        r = r0, g = g0, b = b0, opacity = a0, hasOpacity = true,
        swatchFunc = Apply, opacityFunc = Apply,
        cancelFunc = function(prev)
            if type(prev) == "table" and prev.r then PD.SetColor(key, prev.r, prev.g, prev.b, prev.a or a0)
            else PD.SetColor(key, r0, g0, b0, a0) end
            RefreshAll()
        end,
    })
    return true
end
local function BuildColors(p)
    local list = PD.APPEARANCE_COLORS or {}
    local half = math.ceil(#list / 2)
    for i, def in ipairs(list) do
        local key = def.key
        local col = (i <= half) and 0 or 1
        local row = (i <= half) and (i - 1) or (i - half - 1)
        local x, y = 4 + col * 250, -6 - row * 44
        local sw = CreateFrame("Button", nil, p)
        sw:SetSize(22, 22)
        sw:SetPoint("TOPLEFT", p, "TOPLEFT", x, y)
        sw.edge = Tex(sw, "BACKGROUND", 0.6, 0.6, 0.6, 1)
        sw.edge:SetAllPoints(sw)
        sw.fill = Tex(sw, "ARTWORK", 1, 1, 1, 1)
        sw.fill:SetPoint("TOPLEFT", sw, "TOPLEFT", 2, -2)
        sw.fill:SetPoint("BOTTOMRIGHT", sw, "BOTTOMRIGHT", -2, 2)
        sw:SetScript("OnClick", function() PD.ConfigPickColor(key) end)
        sw.label = Text(p, "GameFontHighlightSmall", def.label)
        sw.label:SetPoint("LEFT", sw, "RIGHT", 6, 0)
        sw.label:SetWidth(170)
        local rs = Button(p, "Reset", 52, 18, function() PD.ResetColor(key); RefreshAll() end)
        rs:SetPoint("TOPLEFT", sw, "BOTTOMLEFT", 28, -1)
        sw.reset = rs
        sw.Refresh = function()
            local c = PD.GetColor(key)
            sw.fill:SetVertexColor(c[1], c[2], c[3], c[4] or 1)
            if PD.IsColorCustom(key) then rs:Enable() else rs:Disable() end
        end
        W.refresh[#W.refresh + 1] = sw.Refresh
        W.swatches[key] = sw
        sw.Refresh()
    end
end

----------------------------------------------------------------------
-- Layout tab (- / + steppers; sliders behave differently between clients)
----------------------------------------------------------------------
local function BuildLayout(p)
    W.layoutRows = {}
    local y = -6
    for _, l in ipairs(PD.APPEARANCE_LAYOUT or {}) do
        local def = l
        local label = Text(p, "GameFontHighlight", def.label)
        label:SetPoint("TOPLEFT", p, "TOPLEFT", 8, y - 4)
        local val = Text(p, "GameFontNormal")
        local function Get() return tonumber(PD.GetSetting(def.key)) or 100 end
        local minus = Button(p, "-", 26, 22, function() PD.SetLayout(def.key, Get() - 5); RefreshAll() end)
        minus:SetPoint("TOPLEFT", p, "TOPLEFT", 220, y)
        val:SetPoint("LEFT", minus, "RIGHT", 8, 0)
        val:SetWidth(46)
        local plus = Button(p, "+", 26, 22, function() PD.SetLayout(def.key, Get() + 5); RefreshAll() end)
        plus:SetPoint("LEFT", minus, "RIGHT", 60, 0)
        local reset = Button(p, "Default", 64, 22, function()
            PD.SetLayout(def.key, (PD.ENHANCEMENT_DEFAULTS and tonumber(PD.ENHANCEMENT_DEFAULTS[def.key])) or 100); RefreshAll()
        end)
        reset:SetPoint("LEFT", plus, "RIGHT", 8, 0)
        local Refresh = function() val:SetText(Get() .. "%") end
        W.refresh[#W.refresh + 1] = Refresh
        Refresh()
        W.layoutRows[def.key] = { minus = minus, plus = plus, value = val }
        y = y - 28
    end
    y = y - 6
    for i, lk in ipairs(PD.APPEARANCE_LOCKS or {}) do
        local key = lk.key
        local cb = Check(p, lk.label, function() return PD.GetSetting(key) == true end,
            function(v) PD.SetSetting(key, v); PD.AppearanceChanged("lock") end)
        cb:SetPoint("TOPLEFT", p, "TOPLEFT", 4 + (i - 1) * 160, y)
    end
    local rp = Button(p, "Reset positions", 130, 22, function()
        if PD.ResetUI then pcall(PD.ResetUI) end
        Status("Banner, cards and radar moved back to their default places.")
    end)
    rp:SetPoint("TOPLEFT", p, "TOPLEFT", 8, y - 34)
end

----------------------------------------------------------------------
-- Presets tab
----------------------------------------------------------------------
local function BuildPresets(p)
    W.presetRows = {}
    local head = Text(p, "GameFontNormal", "Presets")
    head:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -6)
    local function Row(i)
        local b = W.presetRows[i]
        if b then return b end
        b = CreateFrame("Button", nil, p)
        b:SetSize(200, 20)
        b:SetPoint("TOPLEFT", p, "TOPLEFT", 8, -26 - (i - 1) * 21)
        b.bg = Tex(b, "BACKGROUND", 1, 1, 1, 0.06)
        b.bg:SetAllPoints(b)
        b.sel = Tex(b, "BORDER", 1, 0.82, 0, 0.3)
        b.sel:SetAllPoints(b)
        b.hl = Tex(b, "HIGHLIGHT", 1, 1, 1, 0.12)
        b.hl:SetAllPoints(b)
        b.text = Text(b, "GameFontHighlightSmall")
        b.text:SetPoint("LEFT", b, "LEFT", 6, 0)
        b:SetScript("OnClick", function(self) W.selectedPreset = self.name; RefreshAll() end)
        W.presetRows[i] = b
        return b
    end
    local function RefreshList()
        local names, nBuiltin = PD.AppearancePresetNames()
        for i = 1, math.min(#names, 14) do
            local b = Row(i)
            b.name = names[i]
            b.text:SetText(names[i] .. (i <= nBuiltin and "  |cff888888(built-in)|r" or ""))
            if b.name == W.selectedPreset then b.sel:Show() else b.sel:Hide() end
            b:Show()
        end
        for i = #names + 1, #W.presetRows do W.presetRows[i]:Hide() end
        if W.deleteBtn then
            if W.selectedPreset and not PD.IsBuiltinPreset(W.selectedPreset) then W.deleteBtn:Enable() else W.deleteBtn:Disable() end
        end
    end
    W.refresh[#W.refresh + 1] = RefreshList
    local x = 230
    local load = Button(p, "Load", 80, 22, function()
        if not W.selectedPreset then Status("Pick a preset first."); return end
        local ok, err = PD.LoadAppearancePreset(W.selectedPreset)
        Status(ok and ("Loaded preset " .. W.selectedPreset) or ("Could not load: " .. tostring(err)))
        RefreshAll()
    end)
    load:SetPoint("TOPLEFT", p, "TOPLEFT", x, -26)
    W.deleteBtn = Button(p, "Delete", 80, 22, function()
        local n = W.selectedPreset
        if n and PD.DeleteAppearancePreset(n) then W.selectedPreset = nil; Status("Deleted preset " .. n) end
        RefreshAll()
    end)
    W.deleteBtn:SetPoint("LEFT", load, "RIGHT", 6, 0)
    local nl = Text(p, "GameFontNormalSmall", "Save current look as:")
    nl:SetPoint("TOPLEFT", p, "TOPLEFT", x, -62)
    local name = CreateFrame("EditBox", nil, p, "InputBoxTemplate")
    name:SetSize(150, 20)
    name:SetAutoFocus(false)
    name:SetMaxLetters(32)
    name:SetPoint("TOPLEFT", p, "TOPLEFT", x + 6, -80)
    name:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    W.presetName = name
    local save = Button(p, "Save", 70, 22, function()
        local ok, res = PD.SaveAppearancePreset(name:GetText())
        if ok then W.selectedPreset = res; name:SetText(""); name:ClearFocus() end
        Status(ok and ("Saved preset " .. res) or ("Not saved: " .. tostring(res)))
        RefreshAll()
    end)
    save:SetPoint("LEFT", name, "RIGHT", 6, 0)
    name:SetScript("OnEnterPressed", function() save:GetScript("OnClick")(save) end)
    local el = Text(p, "GameFontNormalSmall", "Share: export string / paste one to import")
    el:SetPoint("TOPLEFT", p, "TOPLEFT", x, -118)
    local box = CreateFrame("EditBox", nil, p, "InputBoxTemplate")
    box:SetSize(250, 20)
    box:SetAutoFocus(false)
    box:SetMaxLetters(4000)
    box:SetPoint("TOPLEFT", p, "TOPLEFT", x + 6, -136)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    W.exportBox = box
    local exp = Button(p, "Export", 80, 22, function()
        box:SetText(PD.ExportAppearance())
        box:SetFocus()
        box:HighlightText()
        Status("Copy the string with Ctrl+C.")
    end)
    exp:SetPoint("TOPLEFT", p, "TOPLEFT", x, -162)
    local imp = Button(p, "Import", 80, 22, function()
        local ok, err = PD.ImportAppearance(box:GetText())
        Status(ok and ("Imported." .. (err and (" (" .. err .. ")") or "")) or ("Import failed: " .. tostring(err)))
        box:ClearFocus()
        RefreshAll()
    end)
    imp:SetPoint("LEFT", exp, "RIGHT", 6, 0)
    local reset = Button(p, "Reset all appearance", 170, 22, function()
        PD.ResetAppearance()
        Status("Colours, styles, layout and sounds are back to default.")
        RefreshAll()
    end)
    reset:SetPoint("TOPLEFT", p, "TOPLEFT", x, -210)
    local note = Text(p, "GameFontDisableSmall", "Presets cover colours, styles, layout, texture theme and\nsound choices. Positions and detection settings are not touched.")
    note:SetPoint("TOPLEFT", p, "TOPLEFT", x, -242)
    RefreshList()
end

local BUILDERS = { Sounds = BuildSounds, Themes = BuildThemes, Colors = BuildColors, Layout = BuildLayout, Presets = BuildPresets }

----------------------------------------------------------------------
-- Live preview (right column)
----------------------------------------------------------------------
local function BuildPreview(f)
    local pv = CreateFrame("Frame", nil, f)
    pv:SetPoint("TOPLEFT", f, "TOPLEFT", LEFT_W + 24, -64)
    pv:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 44)
    pv.bg = Tex(pv, "BACKGROUND", 0.16, 0.2, 0.16, 1)   -- a grassy "world" backdrop
    pv.bg:SetAllPoints(pv)
    local head = Text(pv, "GameFontNormal", "Preview")
    head:SetPoint("TOPLEFT", pv, "TOPLEFT", 6, -6)
    -- three enemy boxes: threat, KOS, stealth
    pv.boxes = {}
    local keys = { "threatHigh", "kos", "stealth" }
    local labels = { "Threat 7", "KOS", "Stealth" }
    for i = 1, 3 do
        local b = CreateFrame("Frame", nil, pv)
        b:SetSize(52, 74)
        b:SetPoint("TOPLEFT", pv, "TOPLEFT", 10 + (i - 1) * 78, -30)
        b.border = {}
        for j = 1, 4 do b.border[j] = Tex(b, "ARTWORK") end
        b.label = Text(pv, "GameFontHighlightSmall", labels[i])
        b.label:SetPoint("TOP", b, "BOTTOM", 0, -2)
        b.key = keys[i]
        pv.boxes[i] = b
    end
    pv.target = CreateFrame("Frame", nil, pv.boxes[1])
    pv.target:SetPoint("TOPLEFT", pv.boxes[1], "TOPLEFT", -3, 3)
    pv.target:SetPoint("BOTTOMRIGHT", pv.boxes[1], "BOTTOMRIGHT", 3, -3)
    pv.target.t = {}
    for j = 1, 4 do pv.target.t[j] = Tex(pv.target, "OVERLAY") end
    -- card
    pv.card = CreateFrame("Frame", nil, pv)
    pv.card:SetSize(220, 44)
    pv.card:SetPoint("TOPLEFT", pv, "TOPLEFT", 10, -128)
    pv.card.bg = pv.card:CreateTexture(nil, "BACKGROUND")
    pv.card.bg:SetTexture((PD.MEDIA and PD.MEDIA.cardBG) or WHITE)
    pv.card.bg:SetAllPoints(pv.card)
    pv.card.name = Text(pv.card, "GameFontNormal")
    pv.card.name:SetPoint("TOPLEFT", pv.card, "TOPLEFT", 8, -6)
    pv.card.sub = Text(pv.card, "GameFontHighlightSmall")
    pv.card.sub:SetPoint("TOPLEFT", pv.card, "TOPLEFT", 8, -24)
    -- banner
    pv.banner = CreateFrame("Frame", nil, pv)
    pv.banner:SetSize(220, 30)
    pv.banner:SetPoint("TOPLEFT", pv, "TOPLEFT", 10, -184)
    pv.banner.bg = pv.banner:CreateTexture(nil, "BACKGROUND")
    pv.banner.bg:SetTexture((PD.MEDIA and PD.MEDIA.bannerBG) or WHITE)
    pv.banner.bg:SetAllPoints(pv.banner)
    pv.banner.accent = Tex(pv.banner, "BORDER")
    pv.banner.accent:SetPoint("TOPLEFT", pv.banner, "TOPLEFT", 0, 0)
    pv.banner.accent:SetPoint("BOTTOMLEFT", pv.banner, "BOTTOMLEFT", 0, 0)
    pv.banner.accent:SetWidth(4)
    pv.banner.text = Text(pv.banner, "GameFontHighlight")
    pv.banner.text:SetPoint("LEFT", pv.banner, "LEFT", 12, 0)
    -- radar + pins
    pv.radar = CreateFrame("Frame", nil, pv)
    pv.radar:SetSize(80, 80)
    pv.radar:SetPoint("TOPLEFT", pv, "TOPLEFT", 10, -226)
    pv.radar.bg = Tex(pv.radar, "BACKGROUND", 0, 0, 0, 0.55)
    pv.radar.bg:SetAllPoints(pv.radar)
    pv.radar.me = Tex(pv.radar, "OVERLAY")
    pv.radar.me:SetSize(6, 6)
    pv.radar.me:SetPoint("CENTER", pv.radar, "CENTER", 0, 0)
    pv.radar.dots = {}
    local dp = { { -22, 18 }, { 20, 24 }, { 14, -20 } }
    for i = 1, 3 do
        local d = Tex(pv.radar, "ARTWORK")
        d:SetSize(6, 6)
        d:SetPoint("CENTER", pv.radar, "CENTER", dp[i][1], dp[i][2])
        pv.radar.dots[i] = d
    end
    pv.pins = {}
    for i = 1, 3 do
        local t = pv:CreateTexture(nil, "ARTWORK")
        t:SetSize(26, 26)
        t:SetPoint("TOPLEFT", pv, "TOPLEFT", 112 + (i - 1) * 40, -240)
        pv.pins[i] = t
        local l = Text(pv, "GameFontHighlightSmall", i == 1 and "Death" or (i == 2 and "Kill" or "Gank"))
        l:SetPoint("TOP", t, "BOTTOM", 0, -2)
    end
    W.preview = pv
end
local function C(key) return PD.GetColor(key) end
function PD.ConfigPreviewRefresh()
    local pv = W.preview
    if not pv or not W.frame or not W.frame:IsShown() then return end
    local bw = PD.AppearanceBorderWidth and PD.AppearanceBorderWidth() or 4
    local alpha = PD.BoxAlpha and PD.BoxAlpha() or 1
    for _, b in ipairs(pv.boxes) do
        local c = C(b.key)
        local t = b.border
        t[1]:ClearAllPoints(); t[1]:SetPoint("TOPLEFT", b, "TOPLEFT"); t[1]:SetPoint("TOPRIGHT", b, "TOPRIGHT"); t[1]:SetHeight(bw)
        t[2]:ClearAllPoints(); t[2]:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT"); t[2]:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT"); t[2]:SetHeight(bw)
        t[3]:ClearAllPoints(); t[3]:SetPoint("TOPLEFT", b, "TOPLEFT"); t[3]:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT"); t[3]:SetWidth(bw)
        t[4]:ClearAllPoints(); t[4]:SetPoint("TOPRIGHT", b, "TOPRIGHT"); t[4]:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT"); t[4]:SetWidth(bw)
        for j = 1, 4 do t[j]:SetVertexColor(c[1], c[2], c[3], c[4] or 1) end
        b:SetAlpha(alpha)
    end
    local tc = C("target")
    local tt = pv.target.t
    tt[1]:ClearAllPoints(); tt[1]:SetPoint("TOPLEFT", pv.target, "TOPLEFT"); tt[1]:SetPoint("TOPRIGHT", pv.target, "TOPRIGHT"); tt[1]:SetHeight(1)
    tt[2]:ClearAllPoints(); tt[2]:SetPoint("BOTTOMLEFT", pv.target, "BOTTOMLEFT"); tt[2]:SetPoint("BOTTOMRIGHT", pv.target, "BOTTOMRIGHT"); tt[2]:SetHeight(1)
    tt[3]:ClearAllPoints(); tt[3]:SetPoint("TOPLEFT", pv.target, "TOPLEFT"); tt[3]:SetPoint("BOTTOMLEFT", pv.target, "BOTTOMLEFT"); tt[3]:SetWidth(1)
    tt[4]:ClearAllPoints(); tt[4]:SetPoint("TOPRIGHT", pv.target, "TOPRIGHT"); tt[4]:SetPoint("BOTTOMRIGHT", pv.target, "BOTTOMRIGHT"); tt[4]:SetWidth(1)
    for j = 1, 4 do tt[j]:SetVertexColor(tc[1], tc[2], tc[3], tc[4] or 1) end
    pv.card.bg:SetAlpha(PD.CardBGAlpha and PD.CardBGAlpha() or 1)
    pv.card:SetAlpha((tonumber(PD.GetSetting("cardAlpha")) or 100) / 100)
    pv.card.name:SetText(PD.ColorHex("ganker") .. "Stabbyrogue|r  60 Rogue  " .. PD.ColorHex("kos") .. "KOS|r")
    pv.card.sub:SetText(PD.ColorHex("ally") .. "DEFENDING|r  " .. PD.ColorHex("stealth") .. "STEALTH|r  12 yd")
    local style = PD.GetSetting("bannerStyle")
    local bg, tx = C("bannerBG"), C("bannerText")
    pv.banner.bg:SetVertexColor(bg[1], bg[2], bg[3], (bg[4] or 1) * (style == "compact" and 0.6 or 1))
    if style == "minimal" then pv.banner.bg:Hide(); pv.banner.accent:Hide() else pv.banner.bg:Show(); pv.banner.accent:Show() end
    local kc = C("kos")
    pv.banner.accent:SetVertexColor(kc[1], kc[2], kc[3], 0.95)
    pv.banner.text:SetText("KILL ON SIGHT  Stabbyrogue")
    pv.banner.text:SetTextColor(tx[1], tx[2], tx[3], tx[4] or 1)
    pv.banner:SetAlpha((tonumber(PD.GetSetting("bannerAlpha")) or 100) / 100)
    local me = C("radarMe")
    pv.radar.me:SetVertexColor(me[1], me[2], me[3], me[4] or 1)
    local scores = { 2, 7, nil }
    for i = 1, 3 do
        local c = scores[i] and PD.ThreatColorRGBA(scores[i]) or C("radarDot")
        pv.radar.dots[i]:SetVertexColor(c[1], c[2], c[3], 1)
    end
    pv.radar:SetAlpha((tonumber(PD.GetSetting("radarAlpha")) or 100) / 100)
    local tex, r, g, b = PD.DeathMarkerStyle()
    pv.pins[1]:SetTexture(tex); pv.pins[1]:SetVertexColor(r, g, b, 1)
    for i, k in ipairs({ "pinKill", "pinGank" }) do
        local pinType = (k == "pinKill") and "PLAYER_KILL" or "GANK"
        local t2, r2, g2, b2
        if PD.MapPinArt then t2, r2, g2, b2 = PD.MapPinArt(pinType) end
        local c = C(k)
        pv.pins[i + 1]:SetTexture(t2 or (k == "pinKill" and PD.MEDIA.pinKill or PD.MEDIA.pinGankStart))
        pv.pins[i + 1]:SetVertexColor(r2 or c[1], g2 or c[2], b2 or c[3], 1)
    end
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local function ShowTab(name)
    if not BUILDERS[name] then name = "Sounds" end
    local f = W.frame
    if flyout then flyout:Hide() end
    if not W.pages[name] then
        local p = CreateFrame("Frame", nil, f)
        p:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -64)
        p:SetSize(LEFT_W, WIN_H - 64 - 44)
        W.pages[name] = p
        local ok, err = pcall(BUILDERS[name], p)
        if not ok then
            if PD.RecordAddonError then PD.RecordAddonError("config:" .. name, err) end
            Status("Could not build the " .. name .. " tab: " .. tostring(err))
        end
    end
    for n, p in pairs(W.pages) do if n == name then p:Show() else p:Hide() end end
    for _, t in ipairs(W.tabs) do
        if t.name == name then t.sel:Show(); t:LockHighlight() else t.sel:Hide(); t:UnlockHighlight() end
    end
    W.current = name
    RefreshAll()
end
W.ShowTab = ShowTab

local function Build()
    if W.frame then return W.frame end
    local f = CreateFrame("Frame", "PlayerDetectorConfigWindow", UIParent)
    W.frame = f
    f:SetSize(WIN_W, WIN_H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:SetScript("OnHide", function() if flyout then flyout:Hide() end end)
    f.bg = Tex(f, "BACKGROUND", 0.06, 0.06, 0.08, 0.96)
    f.bg:SetAllPoints(f)
    f.top = Tex(f, "BORDER", 1, 0.82, 0, 0.8)
    f.top:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.top:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    f.top:SetHeight(2)
    f.title = Text(f, "GameFontNormalLarge", "PlayerDetector - Appearance & Sounds")
    f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -10)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function() f:Hide() end)
    f.close = close
    for i, name in ipairs(TAB_NAMES) do
        local t = Button(f, name, 92, 24)
        t.name = name
        t:SetPoint("TOPLEFT", f, "TOPLEFT", 14 + (i - 1) * 96, -32)
        t.sel = Tex(t, "OVERLAY", 1, 0.82, 0, 0.9)
        t.sel:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", 4, -3)
        t.sel:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -4, -3)
        t.sel:SetHeight(2)
        t:SetScript("OnClick", function() ShowTab(name) end)
        W.tabs[i] = t
    end
    local line = Tex(f, "BORDER", 1, 1, 1, 0.12)
    line:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -60)
    line:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -60)
    line:SetHeight(1)
    BuildPreview(f)
    W.status = Text(f, "GameFontHighlightSmall", "")
    W.status:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 16)
    W.status:SetWidth(420)
    local opts = Button(f, "Settings panel", 120, 22, function()
        f:Hide()
        if PD.OpenOptions then PD.OpenOptions() end
    end)
    opts:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 12)
    local reset = Button(f, "Reset all appearance", 160, 22, function()
        PD.ResetAppearance()
        Status("Colours, styles, layout and sounds are back to default.")
        RefreshAll()
    end)
    reset:SetPoint("RIGHT", opts, "LEFT", -8, 0)
    W.resetAll = reset
    local special = rawget(_G, "UISpecialFrames")
    if type(special) == "table" then table.insert(special, "PlayerDetectorConfigWindow") end   -- Esc closes it
    return f
end

function PD.OpenConfig(tab)
    local f = Build()
    f:Show()
    if f.Raise then f:Raise() end
    ShowTab(tab or W.current or "Sounds")
    return f
end
function PD.ToggleConfig(tab)
    if W.frame and W.frame:IsShown() and (not tab or tab == W.current) then W.frame:Hide(); return end
    return PD.OpenConfig(tab)
end

local TAB_ALIASES = { sound = "Sounds", sounds = "Sounds", theme = "Themes", themes = "Themes", color = "Colors",
    colors = "Colors", colour = "Colors", colours = "Colors", layout = "Layout", preset = "Presets", presets = "Presets" }
local function Cmd(args)
    local a = (args and args[2] and tostring(args[2]):lower()) or ""   -- args[1] is "config" / "ui"
    PD.OpenConfig(TAB_ALIASES[a])
end
if PD.RegisterCommand then
    PD.RegisterCommand("config", Cmd, { "  /pd config [sounds|themes|colors|layout|presets] - Appearance & Sounds window (also /pd ui)" })
    PD.RegisterCommand("ui", Cmd)
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("ConfigWindow.lua") end end
