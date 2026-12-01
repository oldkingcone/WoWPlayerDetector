----------------------------------------------------------------------
-- PlayerDetector v4.5.0 - appearance: colours, styles, layout, presets
--   PD.GetColor(key) -> {r, g, b, a}  (the saved table or the default; never
--   a new table, so it is safe in per-frame paths)
--   PD.SetColor / PD.ResetColor / PD.SetStyle / PD.SetLayout, then
--   PD.AppearanceChanged() re-applies everything that is on screen.
--   Presets: built-in (Default, High Contrast, Colorblind-friendly, Minimal)
--   plus user presets saved in SavedVariables; export/import as a plain text
--   string ("PD1;key=value;..."), parsed against a whitelist (no loadstring).
-- SavedVariables: settings.appearance = { colors = {}, presets = {} } plus
-- flat settings (boxStyle, cardStyle, bannerStyle, boxScale, boxAlpha, ...).
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Appearance.lua!") end

local DEFAULTS = {
    boxStyle = "standard",      -- standard (4 px) / thin (2 px) / bold (6 px) borders
    cardStyle = "dark",         -- dark / glass / clear card background
    bannerStyle = "standard",   -- standard / compact / minimal banner strip
    boxScale = 100,             -- percent, enemy boxes
    boxAlpha = 100,             -- percent
    cardAlpha = 100,
    bannerAlpha = 100,
    radarAlpha = 100,
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end
PD.APPEARANCE_STYLE_VALUES = {
    boxStyle = { "standard", "thin", "bold" },
    cardStyle = { "dark", "glass", "clear" },
    bannerStyle = { "standard", "compact", "minimal" },
}
local BORDER_WIDTH = { standard = 4, thin = 2, bold = 6 }
local CARD_BG_ALPHA = { dark = 1, glass = 0.5, clear = 0 }
PD.APPEARANCE_LAYOUT = {   -- key, label, min, max (percent)
    { key = "boxScale", label = "Enemy box size", min = 50, max = 200 },
    { key = "boxAlpha", label = "Enemy box opacity", min = 20, max = 100 },
    { key = "cardStackScale", label = "Card stack scale", min = 50, max = 200 },
    { key = "cardAlpha", label = "Card opacity", min = 20, max = 100 },
    { key = "targetCardScale", label = "Target card scale", min = 50, max = 200 },
    { key = "bannerScale", label = "Banner scale", min = 50, max = 200 },
    { key = "bannerAlpha", label = "Banner opacity", min = 20, max = 100 },
    { key = "radarScale", label = "Radar scale", min = 50, max = 200 },
    { key = "radarAlpha", label = "Radar opacity", min = 20, max = 100 },
}
PD.APPEARANCE_LOCKS = { { key = "bannerLocked", label = "Lock banner" }, { key = "cardStackLocked", label = "Lock card stack" },
    { key = "radarLocked", label = "Lock radar" } }

-- key, label, default {r,g,b,a}, group
PD.APPEARANCE_COLORS = {
    { key = "threatLow",     label = "Enemy box: low threat",      default = { 0, 1, 0, 1 },          group = "Enemy boxes" },
    { key = "threatMedium",  label = "Enemy box: medium threat",   default = { 1, 1, 0, 1 },          group = "Enemy boxes" },
    { key = "threatHigh",    label = "Enemy box: high threat",     default = { 1, 0.5, 0, 1 },        group = "Enemy boxes" },
    { key = "threatExtreme", label = "Enemy box: extreme threat",  default = { 1, 0, 0, 1 },          group = "Enemy boxes" },
    { key = "boxDefault",    label = "Enemy box: no threat score", default = { 1, 0, 0, 1 },          group = "Enemy boxes" },
    { key = "kos",           label = "Kill On Sight",              default = { 1, 0.13, 0.13, 1 },    group = "Enemy boxes" },
    { key = "ganker",        label = "Ganker (flashing box)",      default = { 1, 0.65, 0, 1 },       group = "Enemy boxes" },
    { key = "stealth",       label = "Stealthed enemy",            default = { 0.8, 0, 1, 1 },        group = "Enemy boxes" },
    { key = "target",        label = "Your target's outline",      default = { 1, 1, 1, 0.9 },        group = "Enemy boxes" },
    { key = "ally",          label = "Ally attacked / DEFENDING",  default = { 0.4, 0.8, 1, 1 },      group = "Alerts" },
    { key = "bannerBG",      label = "Banner background",          default = { 0.031, 0.031, 0.039, 1 }, group = "Alerts" },
    { key = "bannerText",    label = "Banner text",                default = { 1, 1, 1, 1 },          group = "Alerts" },
    { key = "radarDot",      label = "Radar dot (no threat score)", default = { 1, 0.35, 0.35, 1 },   group = "Radar" },
    { key = "radarMe",       label = "Radar: you",                 default = { 0.3, 0.8, 1, 1 },      group = "Radar" },
    { key = "pinDeath",      label = "Map pin: death marker",      default = { 0.86, 0.08, 0.10, 1 }, group = "Map pins" },
    { key = "pinKill",       label = "Map pin: kill",              default = { 1, 1, 1, 1 },          group = "Map pins" },
    { key = "pinGank",       label = "Map pin: gank start",        default = { 1, 0.6, 0.2, 1 },      group = "Map pins" },
}
local COLOR_DEF = {}
for i, c in ipairs(PD.APPEARANCE_COLORS) do c.index = i; COLOR_DEF[c.key] = c end
PD.APPEARANCE_COLOR_BY_KEY = COLOR_DEF

local function S() return PD.db and PD.db.settings end
local function Store()
    local s = S()
    if not s then return nil end
    local a = s.appearance
    if type(a) ~= "table" then a = {}; s.appearance = a end
    if type(a.colors) ~= "table" then a.colors = {} end
    if type(a.presets) ~= "table" then a.presets = {} end
    return a
end
PD.AppearanceStore = Store

PD.appearanceGen = PD.appearanceGen or 0

-- The legacy /pd color preset still sets the default box colours.
local legacyDefault = { boxDefault = "normal", ganker = "priority" }
function PD.GetColor(key)
    local s = S()
    local a = s and s.appearance
    local c = a and a.colors and a.colors[key]
    if type(c) == "table" and type(c[1]) == "number" then return c end
    local field = legacyDefault[key]
    if field and s and s.colorPreset and s.colorPreset ~= "default" and PD.COLOR_PRESETS then
        local p = (s.colorPreset == "custom" and s.customColors) or PD.COLOR_PRESETS[s.colorPreset]
        if p and type(p[field]) == "table" then return p[field] end
    end
    local d = COLOR_DEF[key]
    return d and d.default or COLOR_DEF.boxDefault.default
end
function PD.IsColorCustom(key)
    local s = S()
    local c = s and s.appearance and s.appearance.colors and s.appearance.colors[key]
    return type(c) == "table"
end
local function Clamp01(v) v = tonumber(v) or 0; if v < 0 then return 0 elseif v > 1 then return 1 end return v end
function PD.SetColor(key, r, g, b, a, quiet)
    if not COLOR_DEF[key] then return false end
    local st = Store()
    if not st then return false end
    local c = st.colors[key]
    if type(c) ~= "table" then c = {}; st.colors[key] = c end
    c[1], c[2], c[3], c[4] = Clamp01(r), Clamp01(g), Clamp01(b), Clamp01(a == nil and 1 or a)
    if not quiet then PD.AppearanceChanged("color") end
    return true
end
function PD.ResetColor(key, quiet)
    local st = Store()
    if not st or not COLOR_DEF[key] then return false end
    st.colors[key] = nil
    if not quiet then PD.AppearanceChanged("color") end
    return true
end

-- The box colour set Highlight.lua reads (normal / priority / threat), from the Colors tab.
local hl = {}
function PD.GetHighlightColors()
    hl.normal, hl.priority, hl.threat = PD.GetColor("boxDefault"), PD.GetColor("ganker"), PD.GetColor("threatMedium")
    return hl
end

-- "|cffRRGGBB" for a colour key, rebuilt only when the appearance changes.
local hexCache, hexGen = {}, -1
function PD.ColorHex(key)
    if hexGen ~= PD.appearanceGen then for k in pairs(hexCache) do hexCache[k] = nil end hexGen = PD.appearanceGen end
    local h = hexCache[key]
    if not h then
        local c = PD.GetColor(key)
        h = string.format("|cff%02x%02x%02x", math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5), math.floor(c[3] * 255 + 0.5))
        hexCache[key] = h
    end
    return h
end

-- Box colour for a threat score (no allocation).
function PD.ThreatColorRGBA(score)
    if type(score) ~= "number" then return PD.GetColor("boxDefault") end
    if score >= 8 then return PD.GetColor("threatExtreme") end
    if score >= 6 then return PD.GetColor("threatHigh") end
    if score >= 4 then return PD.GetColor("threatMedium") end
    return PD.GetColor("threatLow")
end

----------------------------------------------------------------------
-- Styles and layout
----------------------------------------------------------------------
local function Pct(key, lo, hi)
    local v = tonumber(PD.GetSetting(key)) or 100
    if v < lo then v = lo elseif v > hi then v = hi end
    return v / 100
end
function PD.BoxScale() return Pct("boxScale", 50, 200) end
function PD.BoxAlpha() return Pct("boxAlpha", 20, 100) end
function PD.CardBGAlpha() return (CARD_BG_ALPHA[PD.GetSetting("cardStyle")] or 1) end
function PD.AppearanceBorderWidth()
    local st = PD.GetSetting("boxStyle")
    local s = S()
    if (st == nil or st == "standard") and s and tonumber(s.borderWidth) then return tonumber(s.borderWidth) end   -- legacy option
    return BORDER_WIDTH[st] or 4
end
local function ValidStyle(key, v)
    for _, x in ipairs(PD.APPEARANCE_STYLE_VALUES[key] or {}) do if x == v then return true end end
    return false
end
function PD.SetStyle(key, value)
    if not ValidStyle(key, value) then return false end
    PD.SetSetting(key, value)
    PD.AppearanceChanged("style")
    return true
end
local LAYOUT_DEF = {}
for _, l in ipairs(PD.APPEARANCE_LAYOUT) do LAYOUT_DEF[l.key] = l end
function PD.SetLayout(key, value)
    local l = LAYOUT_DEF[key]
    value = tonumber(value)
    if not l or not value then return false end
    value = math.floor(math.max(l.min, math.min(l.max, value)) + 0.5)
    PD.SetSetting(key, value)
    PD.AppearanceChanged("layout")
    return true
end

----------------------------------------------------------------------
-- Live apply
----------------------------------------------------------------------
local applying = false
function PD.AppearanceChanged(what)
    PD.appearanceGen = (PD.appearanceGen or 0) + 1
    PD.settingsGen = (PD.settingsGen or 0) + 1   -- boxes and cards rebuild on their next refresh
    if applying then return end
    applying = true
    local ok, err = pcall(PD.ApplyAppearance, what)
    applying = false
    if not ok and PD.RecordAddonError then PD.RecordAddonError("appearance", err) end
end

local function Each(t, fn)
    if type(t) ~= "table" then return end
    for _, f in pairs(t) do if type(f) == "table" then pcall(fn, f) end end
end
function PD.ApplyAppearance()
    -- enemy boxes: border width, target outline, opacity (colours on the next refresh)
    local alpha = PD.BoxAlpha()
    local function Box(f)
        if f._borders and PD.ApplyTargetEmphasis then PD.ApplyTargetEmphasis(f, f._isTarget) end
        if f.IsShown and f:IsShown() then f:SetAlpha(alpha) end
    end
    Each(PD.highlightFrames, Box)
    Each(PD.plainBoxes, Box)
    if PD.ResyncVisibleBoxes then pcall(PD.ResyncVisibleBoxes) end
    -- cards, banner, radar, map pins
    if PD.CardStackApplyStyle then pcall(PD.CardStackApplyStyle) end
    if PD.CardStackApplyScale then pcall(PD.CardStackApplyScale) end
    if PD.TargetCardApplyScale then pcall(PD.TargetCardApplyScale) end
    if PD.BannerApplyStyle then pcall(PD.BannerApplyStyle) end
    if PD.BannerApplyScale then pcall(PD.BannerApplyScale) end
    if PD.BannerApplyLock then pcall(PD.BannerApplyLock) end
    if PD.CardStackApplyLock then pcall(PD.CardStackApplyLock) end
    if PD.RadarApplyStyle then pcall(PD.RadarApplyStyle) end
    if PD.RadarApplyScale then pcall(PD.RadarApplyScale) end
    if PD.radar and PD.radar.frame and PD.RadarApplyLock then pcall(PD.RadarApplyLock) end
    if PD.RefreshLiveTagColors then pcall(PD.RefreshLiveTagColors) end
    if PD.MapMarkersRender then pcall(PD.MapMarkersRender) end
    if PD.ConfigPreviewRefresh then pcall(PD.ConfigPreviewRefresh) end
end

----------------------------------------------------------------------
-- Presets
----------------------------------------------------------------------
local FLAT_KEYS = { "boxStyle", "cardStyle", "bannerStyle", "textureTheme",
    "boxScale", "boxAlpha", "cardStackScale", "cardAlpha", "targetCardScale", "bannerScale", "bannerAlpha", "radarScale", "radarAlpha",
    "soundEnabled", "soundChannel", "soundMuteResting", "soundThrottle", "deathMarkerStyle", "deathMarkerColor" }
local FLAT_OK = {}
for _, k in ipairs(FLAT_KEYS) do FLAT_OK[k] = true end
PD.APPEARANCE_PRESET_KEYS = FLAT_KEYS

local function OkabeIto(hex) return { tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, 1 } end
-- Built-in presets: a full description (anything missing = default).
PD.APPEARANCE_BUILTIN_PRESETS = {
    { name = "Default", desc = "PlayerDetector's own look", colors = {}, flat = {} },
    { name = "High Contrast", desc = "bold borders, saturated colours, solid strips",
      colors = { threatLow = { 0, 1, 0.25, 1 }, threatMedium = { 1, 1, 0, 1 }, threatHigh = { 1, 0.45, 0, 1 }, threatExtreme = { 1, 0, 0.3, 1 },
                 boxDefault = { 1, 0, 0.3, 1 }, kos = { 1, 0, 1, 1 }, ganker = { 1, 0.85, 0, 1 }, stealth = { 0.75, 0.35, 1, 1 },
                 target = { 1, 1, 1, 1 }, ally = { 0, 0.9, 1, 1 }, bannerBG = { 0, 0, 0, 1 }, bannerText = { 1, 1, 1, 1 },
                 radarDot = { 1, 1, 0, 1 }, pinDeath = { 1, 0, 0, 1 }, pinKill = { 0.3, 1, 0.3, 1 } },
      flat = { boxStyle = "bold", cardStyle = "dark", bannerStyle = "standard", boxAlpha = 100, cardAlpha = 100, bannerAlpha = 100 } },
    -- Okabe & Ito colour-universal palette: safe for deuteranopia/protanopia (no red/green pairs)
    { name = "Colorblind-friendly", desc = "Okabe-Ito palette, no red/green pairs (deuteranopia-safe)",
      colors = { threatLow = OkabeIto("56B4E9"), threatMedium = OkabeIto("F0E442"), threatHigh = OkabeIto("E69F00"), threatExtreme = OkabeIto("D55E00"),
                 boxDefault = OkabeIto("D55E00"), kos = OkabeIto("CC79A7"), ganker = OkabeIto("F0E442"), stealth = OkabeIto("0072B2"),
                 target = { 1, 1, 1, 0.95 }, ally = OkabeIto("009E73"), radarDot = OkabeIto("E69F00"), radarMe = OkabeIto("56B4E9"),
                 pinDeath = OkabeIto("D55E00"), pinKill = OkabeIto("009E73"), pinGank = OkabeIto("E69F00") },
      flat = { boxStyle = "bold" } },
    { name = "Minimal", desc = "thin boxes, see-through cards, no banner strip",
      colors = {}, flat = { boxStyle = "thin", cardStyle = "glass", bannerStyle = "minimal", boxAlpha = 75, cardAlpha = 85, radarAlpha = 70 } },
}
local BUILTIN = {}
for _, p in ipairs(PD.APPEARANCE_BUILTIN_PRESETS) do BUILTIN[p.name] = p end

local function ToHex(c)
    return string.format("%02x%02x%02x%02x", math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5),
        math.floor(c[3] * 255 + 0.5), math.floor((c[4] or 1) * 255 + 0.5))
end
local function FromHex(h)
    if type(h) ~= "string" or not h:match("^%x%x%x%x%x%x%x?%x?$") then return nil end
    local a = (#h == 8) and tonumber(h:sub(7, 8), 16) / 255 or 1
    return tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255, a
end

-- The current appearance + sounds as an export string.
function PD.ExportAppearance()
    local parts = { "PD1" }
    for _, c in ipairs(PD.APPEARANCE_COLORS) do
        if PD.IsColorCustom(c.key) then parts[#parts + 1] = "c." .. c.key .. "=" .. ToHex(PD.GetColor(c.key)) end
    end
    local s = S() or {}
    for _, k in ipairs(FLAT_KEYS) do
        local v = s[k]
        if v ~= nil and type(v) ~= "table" then parts[#parts + 1] = k .. "=" .. tostring(v) end
    end
    for _, e in ipairs(PD.ALERT_EVENTS or {}) do
        local ch = s.alertSounds and s.alertSounds[e.key]
        if ch then parts[#parts + 1] = "s." .. e.key .. "=" .. ch end
        local off = s.alertSoundsOff and s.alertSoundsOff[e.key]
        if off ~= nil then parts[#parts + 1] = "o." .. e.key .. "=" .. (off and "1" or "0") end
    end
    return table.concat(parts, ";")
end

local function ParseValue(k, v)
    local cur = PD.ENHANCEMENT_DEFAULTS[k]
    if k == "textureTheme" then return (PD.IsValidTextureTheme and PD.IsValidTextureTheme(v)) and v or nil end
    if PD.APPEARANCE_STYLE_VALUES[k] then return ValidStyle(k, v) and v or nil end
    if k == "soundChannel" then
        for _, c in ipairs(PD.ALERT_CHANNELS or {}) do if c == v then return v end end
        return nil
    end
    if k == "deathMarkerStyle" then return (PD.DEATH_MARKER_STYLES and PD.DEATH_MARKER_STYLES[v]) and v or nil end
    if k == "deathMarkerColor" then return (PD.DEATH_MARKER_COLORS and PD.DEATH_MARKER_COLORS[v]) and v or nil end
    if type(cur) == "boolean" then if v == "true" then return true elseif v == "false" then return false end return nil end
    local n = tonumber(v)
    if n and LAYOUT_DEF[k] then return math.max(LAYOUT_DEF[k].min, math.min(LAYOUT_DEF[k].max, n)) end
    if n and k == "soundThrottle" then return math.max(0, math.min(60, n)) end
    return nil
end

-- Parse an export string into a preset table; nil, error on bad input.
function PD.ParseAppearanceString(str)
    if type(str) ~= "string" then return nil, "not a string" end
    str = str:gsub("^%s+", ""):gsub("%s+$", "")
    if #str > 4000 then return nil, "too long" end
    if str:sub(1, 4) ~= "PD1;" and str ~= "PD1" then return nil, "not a PlayerDetector preset (must start with PD1;)" end
    local p = { colors = {}, flat = {}, sounds = {}, soundsOff = {} }
    local n, skipped = 0, 0   -- unknown keys (e.g. from a newer version) are skipped, bad values refused
    for item in str:gmatch("[^;]+") do
        if item ~= "PD1" then
            local k, v = item:match("^([%w%._]+)=(.*)$")
            if not k then return nil, "bad entry: " .. item end
            local kind, rest = k:match("^(%a)%.(%w+)$")
            if kind == "c" then
                local r, g, b, a = FromHex(v)
                if not r then return nil, "bad colour: " .. item end
                if COLOR_DEF[rest] then p.colors[rest] = { r, g, b, a } else skipped = skipped + 1 end
            elseif kind == "s" then
                if not (PD.ALERT_EVENT_BY_KEY and PD.ALERT_EVENT_BY_KEY[rest]) then skipped = skipped + 1; rest = nil end
                local okChoice = rest == nil
                for _, c in ipairs(PD.ALERT_CHOICES or {}) do if c.key == v then okChoice = true end end
                if not okChoice then return nil, "unknown sound: " .. v end
                if rest then p.sounds[rest] = v end
            elseif kind == "o" then
                if PD.ALERT_EVENT_BY_KEY and PD.ALERT_EVENT_BY_KEY[rest] then p.soundsOff[rest] = (v == "1") else skipped = skipped + 1 end
            elseif FLAT_OK[k] then
                local val = ParseValue(k, v)
                if val == nil then return nil, "bad value: " .. item end
                p.flat[k] = val
            else
                skipped = skipped + 1
            end
            n = n + 1
        end
    end
    p.skipped = skipped
    return p, n
end

-- Apply a preset table (built-in or parsed). Missing values go back to default.
function PD.ApplyAppearancePreset(p)
    local s, st = S(), Store()
    if not s or not st or type(p) ~= "table" then return false end
    for k in pairs(st.colors) do st.colors[k] = nil end
    for k, c in pairs(p.colors or {}) do
        if COLOR_DEF[k] then st.colors[k] = { c[1], c[2], c[3], c[4] or 1 } end
    end
    for _, k in ipairs(FLAT_KEYS) do s[k] = nil end
    for k, v in pairs(p.flat or {}) do if FLAT_OK[k] then s[k] = v end end
    if p.sounds then s.alertSounds = {}; for k, v in pairs(p.sounds) do s.alertSounds[k] = v end end
    if p.soundsOff then s.alertSoundsOff = {}; for k, v in pairs(p.soundsOff) do s.alertSoundsOff[k] = v end end
    PD.AppearanceChanged("preset")
    return true
end

function PD.AppearancePresetNames()
    local out = {}
    for _, p in ipairs(PD.APPEARANCE_BUILTIN_PRESETS) do out[#out + 1] = p.name end
    local st = Store()
    local user = {}
    for name in pairs(st and st.presets or {}) do user[#user + 1] = name end
    table.sort(user)
    for _, n in ipairs(user) do out[#out + 1] = n end
    return out, #PD.APPEARANCE_BUILTIN_PRESETS
end
function PD.IsBuiltinPreset(name) return BUILTIN[name] ~= nil end

function PD.LoadAppearancePreset(name)
    if BUILTIN[name] then return PD.ApplyAppearancePreset(BUILTIN[name]) end
    local st = Store()
    local str = st and st.presets[name]
    if not str then return false, "no preset named " .. tostring(name) end
    local p, err = PD.ParseAppearanceString(str)
    if not p then return false, err end
    return PD.ApplyAppearancePreset(p)
end
function PD.SaveAppearancePreset(name)
    if type(name) ~= "string" then return false, "name needed" end
    name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[;=|]", "")
    if name == "" or #name > 32 then return false, "name must be 1-32 characters" end
    if BUILTIN[name] then return false, "that is a built-in preset name" end
    local st = Store()
    if not st then return false, "not loaded" end
    st.presets[name] = PD.ExportAppearance()
    return true, name
end
function PD.DeleteAppearancePreset(name)
    local st = Store()
    if not st or BUILTIN[name] or not st.presets[name] then return false end
    st.presets[name] = nil
    return true
end
function PD.ImportAppearance(str, saveAs)
    local p, err = PD.ParseAppearanceString(str)
    if not p then return false, err end
    PD.ApplyAppearancePreset(p)
    if saveAs then PD.SaveAppearancePreset(saveAs) end
    return true, (p.skipped or 0) > 0 and (p.skipped .. " unknown entries skipped") or nil
end

-- Everything on these tabs back to default (sound choices included).
function PD.ResetAppearance()
    return PD.ApplyAppearancePreset({ colors = {}, flat = {}, sounds = {}, soundsOff = {} })
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Appearance.lua") end end
