----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - guild watch
-- Any member of a watched guild alerts like a KOS player, labelled with the
-- guild: chat line, "GUILD WATCH" banner, the KOS alert sound, and a
-- "<Guild>" tag on their card.
--   /pd guild add <Guild Name>     /pd guild remove <Guild Name>
--   /pd guild list                 /pd guild   (opens the list window)
-- The guild comes from GetGuildInfo(unit) when the enemy's box is drawn
-- (a secret / missing value is ignored, never compared or concatenated).
-- Saved in PlayerDetectorDB.guildWatch (lower-case key -> { name, addedAt }).
-- Seen guilds are also written to the enemy's existing PvP record
-- (rec.guild, rec.guilds[guild] = last seen) for /pd profile.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before GuildWatch.lua!") end

if PD.ENHANCEMENT_DEFAULTS and PD.ENHANCEMENT_DEFAULTS.guildWatchAlerts == nil then PD.ENHANCEMENT_DEFAULTS.guildWatchAlerts = true end

local ALERT_COOLDOWN = 300   -- per player, like KOS
local GW = PD.guildWatchState or { throttle = {}, lowerCache = {}, lowerN = 0, byGuid = {} }
PD.guildWatchState = GW

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end
local function UsableString(v) return Usable(v) and type(v) == "string" and v ~= "" end
local function Say(m) return PD.Reply(m) end

local function List()
    if not PD.db then return nil end
    if type(PD.db.guildWatch) ~= "table" then PD.db.guildWatch = {} end
    return PD.db.guildWatch
end

-- "  The  Ashen   Blades " -> "The Ashen Blades"
local function CleanGuild(s)
    if not UsableString(s) then return nil end
    s = s:gsub("[\"\226\128\156\226\128\157<>]", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" or #s > 48 then return nil end
    return s
end
PD.GuildWatchClean = CleanGuild

local function Lower(g)
    local l = GW.lowerCache[g]
    if l then return l end
    l = string.lower(g)
    GW.lowerN = GW.lowerN + 1
    if GW.lowerN > 256 then for k in pairs(GW.lowerCache) do GW.lowerCache[k] = nil end GW.lowerN = 0 end
    GW.lowerCache[g] = l
    return l
end

function PD.GuildWatchAdd(raw)
    local g = CleanGuild(raw)
    local t = List()
    if not g or not t then return false, "give a guild name: /pd guild add <Guild Name>" end
    local k = Lower(g)
    if t[k] then return false, "already watched: " .. t[k].name end
    t[k] = { name = g, addedAt = time() }
    if PD.settingsGen then PD.settingsGen = PD.settingsGen + 1 end
    return true, g
end

function PD.GuildWatchRemove(raw)
    local g = CleanGuild(raw)
    local t = List()
    if not g or not t then return false, "give a guild name: /pd guild remove <Guild Name>" end
    local k = Lower(g)
    local e = t[k]
    if not e then return false, "not on the watch list: " .. g end
    t[k] = nil
    if PD.settingsGen then PD.settingsGen = PD.settingsGen + 1 end
    return true, e.name
end

function PD.GuildWatchIsWatched(guild)
    if not UsableString(guild) then return nil end
    local t = PD.db and PD.db.guildWatch
    if not t or next(t) == nil then return nil end
    local e = t[Lower(guild)]
    return e and e.name or nil
end

function PD.GuildWatchSorted()
    local out = {}
    for _, e in pairs(List() or {}) do out[#out + 1] = e end
    table.sort(out, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    return out
end

-- Remember a seen guild on the enemy's existing PvP record (never creates a record).
local function Remember(name, guid, guild)
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, guid)
    if not rec then return end
    rec.guild = guild
    local gs = rec.guilds
    if type(gs) ~= "table" then gs = {}; rec.guilds = gs end
    gs[guild] = time()
end

-- Called by Highlight.lua for every identified enemy box (unit known).
-- Returns the card tag for a watched guild member, or nil.
function PD.GuildWatchCheck(unit, name, guid, class, level)
    if not unit or not GetGuildInfo then return nil end
    local ok, guild = pcall(GetGuildInfo, unit)
    if not ok or not UsableString(guild) then return nil end
    local key = guid or name
    if key and GW.byGuid[key] ~= guild then
        GW.byGuid[key] = guild
        pcall(Remember, name, guid, guild)
    end
    local watched = PD.GuildWatchIsWatched(guild)
    if not watched then return nil end
    local tag = "|cffff8800<" .. watched .. ">|r"
    if PD.GetSetting("guildWatchAlerts") ~= false and UsableString(name) then
        local now = time()
        local tk = key or name
        local last = GW.throttle[tk]
        if not last or (now - last) >= ALERT_COOLDOWN then
            GW.throttle[tk] = now
            GW.alerts = (GW.alerts or 0) + 1
            local color = PD.GetClassColor and PD.GetClassColor(class or "UNKNOWN") or "|cffffffff"
            local lvl = level and (" lvl " .. (PD.LevelText and PD.LevelText(level) or tostring(level))) or ""
            PD.ChatImportant(PD.ColorText("GUILD WATCH:", 1, 0.55, 0) .. " " .. color .. name .. "|r" .. lvl .. " <" .. watched .. "> is nearby")
            if PD.ShowBanner then
                PD.ShowBanner({ key = "guild:" .. tostring(tk), cooldown = ALERT_COOLDOWN, tag = "GUILD WATCH",
                    text = name .. " <" .. watched .. ">" .. lvl, color = { 1, 0.55, 0 }, duration = 4,
                    icon = PD.BANNER_ICONS and PD.BANNER_ICONS.kos, critical = true })
            end
            if PD.PlayAlertSound then PD.PlayAlertSound("special", "kos:guild:" .. tostring(tk), 20, "Master") end
        end
    end
    return tag
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local win
local ROWS = 12
local function Refresh()
    if not win then return end
    local list = PD.GuildWatchSorted()
    for i = 1, ROWS do
        local row, e = win.rows[i], list[i]
        if e then
            row.text:SetText(e.name .. "  |cff888888added " .. (PD.FormatAgo and PD.FormatAgo(e.addedAt) or "") .. "|r")
            row.remove:SetScript("OnClick", function() PD.GuildWatchRemove(e.name); Refresh() end)
            row:Show()
        else
            row:Hide()
        end
    end
    win.count:SetText(#list == 0 and "No guilds watched yet." or (#list .. " watched guild" .. (#list == 1 and "" or "s")
        .. (#list > ROWS and (" (first " .. ROWS .. " shown; /pd guild list shows all)") or "")))
end
PD.GuildWatchRefresh = Refresh

function PD.GuildWatchOpen()
    if not win then
        local f = CreateFrame("Frame", "PDGuildWatchFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(380, 120 + ROWS * 22)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.title:SetText("Guild watch")
        f.edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
        f.edit:SetSize(230, 22)
        f.edit:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -32)
        f.edit:SetAutoFocus(false)
        f.edit:SetMaxLetters(48)
        local function DoAdd()
            local ok, msg = PD.GuildWatchAdd(f.edit:GetText())
            if ok then f.edit:SetText("") else Say("Guild watch: " .. tostring(msg)) end
            f.edit:ClearFocus()
            Refresh()
        end
        f.edit:SetScript("OnEnterPressed", DoAdd)
        f.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        f.add = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.add:SetSize(90, 22)
        f.add:SetPoint("LEFT", f.edit, "RIGHT", 10, 0)
        f.add:SetText("Watch")
        f.add:SetScript("OnClick", DoAdd)
        f.count = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f.count:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -62)
        f.rows = {}
        for i = 1, ROWS do
            local row = CreateFrame("Frame", nil, f)
            row:SetSize(344, 20)
            row:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -80 - (i - 1) * 22)
            row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            row.remove:SetSize(70, 18)
            row.remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            row.remove:SetText("Remove")
            row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
            row.text:SetPoint("RIGHT", row.remove, "LEFT", -6, 0)
            row.text:SetJustifyH("LEFT")
            row.text:SetWordWrap(false)
            f.rows[i] = row
        end
        f:Hide()
        win = f
        PD.guildWatchWindow = f
    end
    win:Show()
    Refresh()
end

PD.RegisterCommand("guild", function(args, msg)
    local sub = args[2] or ""
    if sub == "add" or sub == "remove" or sub == "del" or sub == "rm" then
        local raw = PD.SlashRest and PD.SlashRest(msg, 2) or ""
        local ok, res
        if sub == "add" then ok, res = PD.GuildWatchAdd(raw) else ok, res = PD.GuildWatchRemove(raw) end
        if ok then
            Say("Guild watch: " .. (sub == "add" and "watching <" or "stopped watching <") .. res .. ">.")
        else
            Say("Guild watch: " .. tostring(res))
        end
        Refresh()
    elseif sub == "list" then
        local list = PD.GuildWatchSorted()
        if #list == 0 then Say("Guild watch: no guilds. /pd guild add <Guild Name>") return end
        Say("Guild watch (" .. #list .. "):")
        for _, e in ipairs(list) do Say("  <" .. e.name .. ">  added " .. (PD.FormatAgo and PD.FormatAgo(e.addedAt) or "")) end
    elseif sub == "alerts" and (args[3] == "on" or args[3] == "off") then
        PD.SetSetting("guildWatchAlerts", args[3] == "on")
        Say("Guild watch alerts " .. (args[3] == "on" and "ON" or "OFF") .. " (the <Guild> card tag stays).")
    elseif sub == "" or sub == "ui" or sub == "window" then
        PD.GuildWatchOpen()
    else
        Say("Usage: /pd guild add|remove <Guild Name> | list | alerts on|off | (no argument: window)")
    end
end, {
    "  /pd guild add|remove <Guild Name> | list - Watch a guild: its members alert like KOS (\"GUILD WATCH\")",
    "  /pd guild - Guild watch window ; /pd guild alerts on|off",
})

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GuildWatch.lua") end end
