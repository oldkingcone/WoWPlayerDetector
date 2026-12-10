----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - ganker profiles
-- A read-only panel per enemy player, built from what is already saved:
-- the PvP record, KOS entry, death log, kill log, gank encounters and the
-- guild / level sightings. Nothing is written, nothing is trimmed: every
-- related history entry is listed (scroll with the mouse wheel).
-- Built on demand when the panel opens (no per-frame work, no timers).
--   /pd profile First Last     (no name: your current target)
-- Also: shift-click an enemy card, the Profile button in the KOS window
-- and in the previous-gankers window.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Profiles.lua!") end

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end
local function UsableString(v) return Usable(v) and type(v) == "string" and v ~= "" end
local function Norm(g)
    if not UsableString(g) or not string.upper(g):match("^PLAYER%-") then return nil end
    return (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(g)) or string.upper(g)
end
local function Match(g1, n1, key, name)
    local a, b = Norm(g1), Norm(key)
    if a and b then return a == b end
    if not UsableString(n1) or not UsableString(name) then return false end
    return PD.NamesMatch and PD.NamesMatch(n1, name) or (n1 == name)
end

local BUCKETS = { "night (0-6h)", "morning (6-12h)", "afternoon (12-18h)", "evening (18-24h)" }
local function Bucket(t)
    if not t or not date then return nil end
    local ok, h = pcall(date, "%H", t)
    h = ok and tonumber(h) or nil
    if not h then return nil end
    return math.floor(h / 6) + 1
end
local function When(t)
    if not t then return "?" end
    local ok, s = pcall(date, "%Y-%m-%d %H:%M", t)
    return ok and s or tostring(t)
end
local function Add(t, k, n) if k ~= nil then t[k] = (t[k] or 0) + (n or 1) end end
local function Last(t, k, at) if k ~= nil and at then if not t[k] or at > t[k] then t[k] = at end end end
local function Sorted(t, fmt)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if t[a] ~= t[b] then return t[a] > t[b] end
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = fmt(k, t[k]) end
    return parts
end

-- Everything we know about one enemy. Pure read.
-- v4.7.0: cached in a weak table; a cached profile is used only while the
-- history generation and the record / log sizes it was built from are unchanged.
local profileCache = setmetatable({}, { __mode = "v" })
PD.profileCache = profileCache
local function ProfileSig(name, key)
    local db = PD.db or {}
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, key)
    local kos = PD.KOSGet and PD.KOSGet(name, key)
    return tostring(PD.history and PD.history.gen or 0) .. ":" .. #(db.deathLog or {}) .. ":" .. #(db.pvpKillLog or {})
        .. ":" .. (rec and (tostring(rec.killedUs) .. "/" .. tostring(rec.weKilled) .. "/" .. tostring(rec.lastSeenAt) .. "/" .. tostring(rec.knownLevel) .. "/" .. tostring(rec.guild)) or "-")
        .. ":" .. (kos and (tostring(kos.addedAt) .. tostring(kos.reason)) or "-")
end
PD.profileStats = PD.profileStats or { built = 0, cached = 0 }
function PD.ProfileBuild(name, key)
    if not PD.db then return nil end
    local ck = tostring(name) .. "\1" .. tostring(key)
    local sig = ProfileSig(name, key)
    local p = profileCache[ck]
    if p and p._sig == sig then PD.profileStats.cached = PD.profileStats.cached + 1 return p end
    p = PD.ProfileBuildRaw(name, key)
    if p then p._sig = sig; profileCache[ck] = p; PD.profileStats.built = PD.profileStats.built + 1 end
    return p
end
function PD.ProfileBuildRaw(name, key)
    if not PD.db then return nil end
    if UsableString(key) and key:match("^unit:") then key = nil end
    local rec, recKey = PD.FindPvPRecord and PD.FindPvPRecord(name, key)
    key = Norm(key) or Norm(recKey)
    local display = (rec and PD.RecordDisplayName and PD.RecordDisplayName(rec, name)) or name
    if not UsableString(display) then return nil end
    local kos = PD.KOSGet and PD.KOSGet(display, key)
    local p = {
        name = display, key = key, rec = rec, kos = kos,
        killedUs = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or tonumber(rec.killedUs) or 0) or 0,
        weKilled = rec and tonumber(rec.weKilled) or 0,
        firstSeen = rec and tonumber(rec.firstSeenAt or rec.firstSeen), firstZone = rec and rec.firstSeenZone,
        lastSeen = rec and tonumber(rec.lastSeenAt),
        deathZones = {}, killZones = {}, seenZones = {}, times = { 0, 0, 0, 0 },
        classes = {}, levels = {}, guilds = {}, races = {},
        entries = {},
    }
    local deaths, kills, encs = 0, 0, 0
    -- deaths to them (attributed PvP; flagged friendly-killer rows excluded)
    for _, d in ipairs(PD.db.deathLog or {}) do
        if type(d) == "table" and (d.kind == nil or d.kind == "pvp") and not d.flagged and Match(d.guid, d.killer, key, display) then
            deaths = deaths + 1
            Add(p.deathZones, d.zone or "?")
            local b = Bucket(d.time); if b then p.times[b] = p.times[b] + 1 end
            Last(p.classes, d.killerClass, d.time)
            p.entries[#p.entries + 1] = { t = d.time, text = "|cffff6666Killed you|r in " .. tostring(d.zone or "?")
                .. (d.reason and d.reason ~= "" and (" (" .. tostring(d.reason) .. ")") or "")
                .. ((tonumber(d.attackerCount) or 0) > 1 and (", " .. d.attackerCount .. " attackers") or "")
                .. (d.respawnCamped and ", respawn camp" or "") .. (d.avenged and ", avenged" or "") }
        end
    end
    -- our kills of them
    for _, k in ipairs(PD.db.pvpKillLog or {}) do
        if type(k) == "table" and Match(k.enemyGuid, k.enemy, key, display) then
            kills = kills + 1
            Add(p.killZones, k.zone or "?")
            local b = Bucket(k.time); if b then p.times[b] = p.times[b] + 1 end
            Last(p.classes, k.enemyClass, k.time)
            if tonumber(k.enemyLevel) and tonumber(k.enemyLevel) ~= 0 then Last(p.levels, tonumber(k.enemyLevel), k.time) end
            p.entries[#p.entries + 1] = { t = k.time, text = "|cff66ff66You killed them|r in " .. tostring(k.zone or "?")
                .. (tonumber(k.enemyLevel) and (" (lvl " .. (PD.LevelText and PD.LevelText(k.enemyLevel) or k.enemyLevel) .. "|r)") or "") }
        end
    end
    -- gank encounters they were part of
    local function EachEnc(fn)   -- v4.7.0: recent + packed months (only months that name them are read)
        if PD.HistoryEachEncounter then return PD.HistoryEachEncounter(fn, display, key) end
        for _, e in ipairs(PD.db.gankEncounters or {}) do fn(e) end
    end
    EachEnc(function(e)
        if type(e) == "table" and not e.flagged then
            for _, a in ipairs(e.attackers or {}) do
                if type(a) == "table" and Match(a.guid, a.name, key, display) then
                    encs = encs + 1
                    local at = tonumber(e.startedAt) or tonumber(e.time)
                    Add(p.seenZones, e.zone or "?")
                    Last(p.classes, a.class, at)
                    if tonumber(a.level) and tonumber(a.level) ~= 0 then Last(p.levels, tonumber(a.level), at) end
                    Last(p.guilds, UsableString(a.guild) and a.guild or nil, at)
                    Last(p.races, UsableString(a.race) and a.race or nil, at)
                    p.entries[#p.entries + 1] = { t = at, text = "|cffffaa33Gank encounter|r in " .. tostring(e.zone or "?")
                        .. (e.deathCount and (" - " .. e.deathCount .. " death" .. (e.deathCount == 1 and "" or "s")) or "")
                        .. (e.attackers and #e.attackers > 1 and (", " .. #e.attackers .. " attackers") or "") }
                    break
                end
            end
        end
    end)
    if rec then
        Last(p.classes, UsableString(rec.class) and rec.class or nil, p.lastSeen or 0)
        Last(p.races, UsableString(rec.race) and rec.race or nil, p.lastSeen or 0)
        if tonumber(rec.knownLevel) then Last(p.levels, tonumber(rec.knownLevel), p.lastSeen or 0) end
        if type(rec.levelHistory) == "table" then for l, t in pairs(rec.levelHistory) do Last(p.levels, tonumber(l), t) end end
        if type(rec.guilds) == "table" then for g, t in pairs(rec.guilds) do Last(p.guilds, g, t) end end
        if UsableString(rec.guild) then Last(p.guilds, rec.guild, p.lastSeen or 0) end
        if type(rec.killsByZone) == "table" and kills == 0 then
            for z, n in pairs(rec.killsByZone) do Add(p.killZones, z, tonumber(n) or 0) end
        end
        if p.firstZone then Add(p.seenZones, p.firstZone, 0) end
    end
    if kos then
        if UsableString(kos.class) then Last(p.classes, kos.class, kos.addedAt) end
        if UsableString(kos.guild) then Last(p.guilds, kos.guild, kos.addedAt) end
        p.entries[#p.entries + 1] = { t = kos.addedAt, text = "|cffff3333Added to KOS|r: " .. tostring(kos.reason or "")
            .. (kos.auto and " (auto)" or "") }
    end
    p.deaths, p.kills, p.encounters = deaths, kills, encs
    if p.killedUs < deaths then p.killedUs = deaths end
    table.sort(p.entries, function(a, b) return (a.t or 0) > (b.t or 0) end)
    if not p.firstSeen then
        local oldest = p.entries[#p.entries]
        p.firstSeen = oldest and oldest.t
    end
    if not p.lastSeen then p.lastSeen = p.entries[1] and p.entries[1].t end
    return p
end

-- Text block for the panel (and the harness)
function PD.ProfileText(p)
    local lines = {}
    local rec = p.rec
    lines[#lines + 1] = string.format("Killed you |cffff6666%d|r   You killed them |cff66ff66%d|r   K/D %s   Revenges %d   Camped you %d   Respawn camps %d   Gank encounters %d",
        p.killedUs, p.weKilled, rec and PD.FormatKD and PD.FormatKD(rec) or "-", rec and tonumber(rec.revenges) or 0,
        rec and tonumber(rec.campEvents) or 0, rec and tonumber(rec.respawnCamps) or 0, p.encounters)
    lines[#lines + 1] = "First seen " .. When(p.firstSeen) .. (p.firstZone and (" in " .. p.firstZone) or "")
        .. "   Last seen " .. (p.lastSeen and (PD.FormatAgo and PD.FormatAgo(p.lastSeen) or When(p.lastSeen)) or "?")
    local function zl(t) return table.concat(Sorted(t, function(k, n) return n > 0 and (k .. " x" .. n) or k end), ", ") end
    if next(p.deathZones) then lines[#lines + 1] = "Where they killed you: " .. zl(p.deathZones) end
    if next(p.killZones) then lines[#lines + 1] = "Where you killed them: " .. zl(p.killZones) end
    if next(p.seenZones) then lines[#lines + 1] = "Seen / ganked in: " .. zl(p.seenZones) end
    local tparts = {}
    for i = 1, 4 do if p.times[i] > 0 then tparts[#tparts + 1] = BUCKETS[i] .. " " .. p.times[i] end end
    if #tparts > 0 then lines[#lines + 1] = "Times of day: " .. table.concat(tparts, ", ") end
    local function hist(t, label, fmt)
        if next(t) then lines[#lines + 1] = label .. table.concat(Sorted(t, function(k, at)
            return fmt(k) .. ((at and at > 0) and (" (" .. (PD.FormatAgo and PD.FormatAgo(at) or When(at)) .. ")") or "") end), ", ") end
    end
    hist(p.classes, "Class: ", function(k) return tostring(k) end)
    hist(p.races, "Race: ", function(k) return tostring(k) end)
    hist(p.levels, "Levels: ", function(k) return (PD.LevelText and PD.LevelText(k) or tostring(k)) .. "|r" end)
    hist(p.guilds, "Guilds: ", function(k) return "<" .. tostring(k) .. ">" .. (PD.GuildWatchIsWatched and PD.GuildWatchIsWatched(k) and " (watched)" or "") end)
    if p.kos then lines[#lines + 1] = "|cffff3333KOS|r: " .. tostring(p.kos.reason or "") .. (p.kos.auto and " (auto)" or "") end
    return table.concat(lines, "\n")
end

----------------------------------------------------------------------
-- Panel
----------------------------------------------------------------------
local frame
local ROWS = 12
local function FillRows()
    local f = frame
    local list = f.profile and f.profile.entries or {}
    local maxOff = math.max(0, #list - ROWS)
    if (f.offset or 0) > maxOff then f.offset = maxOff end
    local off = f.offset or 0
    for i = 1, ROWS do
        local row, e = f.rows[i], list[i + off]
        if e then row:SetText("|cffaaaaaa" .. When(e.t) .. "|r  " .. e.text); row:Show() else row:Hide() end
    end
    f.listCount:SetText(#list == 0 and "No history entries yet."
        or ("History: " .. #list .. " entr" .. (#list == 1 and "y" or "ies") .. (#list > ROWS and ("  (" .. (off + 1) .. "-"
            .. math.min(#list, off + ROWS) .. ", mouse wheel to scroll)") or "")))
end

local function Make()
    local f = CreateFrame("Frame", "PDProfileFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(600, 520)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetScript("OnMouseWheel", function(self, delta)
        self.offset = math.max(0, (self.offset or 0) - delta * 3)
        FillRows()
    end)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.title:SetPoint("TOP", f, "TOP", 0, -5)
    f.title:SetText("PlayerDetector - Ganker profile")
    f.name = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.name:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -32)
    f.name:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    f.name:SetJustifyH("LEFT")
    f.body = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.body:SetPoint("TOPLEFT", f.name, "BOTTOMLEFT", 0, -8)
    f.body:SetWidth(568)
    f.body:SetJustifyH("LEFT")
    f.body:SetJustifyV("TOP")
    f.body:SetSpacing(2)
    f.listCount = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.listCount:SetPoint("TOPLEFT", f.body, "BOTTOMLEFT", 0, -10)
    f.rows = {}
    for i = 1, ROWS do
        local r = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r:SetPoint("TOPLEFT", f.listCount, "BOTTOMLEFT", 0, -4 - (i - 1) * 16)
        r:SetWidth(568)
        r:SetJustifyH("LEFT")
        f.rows[i] = r
    end
    f:Hide()
    PD.profileFrame = f
    return f
end

function PD.ProfileOpen(name, key)
    if not UsableString(name) and not UsableString(key) then return false end
    local p = PD.ProfileBuild(name, key)
    if not p then PD.Reply("Profile: nothing known about " .. tostring(name or "?") .. ".") return false end
    frame = frame or Make()
    frame.profile = p
    frame.offset = 0
    local rec = p.rec
    local class = rec and rec.class or (p.kos and p.kos.class)
    local color = PD.GetClassColor and PD.GetClassColor(class or "UNKNOWN") or "|cffffffff"
    local lvl = rec and rec.knownLevel
    local guild = rec and rec.guild
    frame.name:SetText(color .. p.name .. "|r" .. (lvl and ("  lvl " .. (PD.LevelText and PD.LevelText(lvl) or lvl) .. "|r") or "")
        .. (rec and rec.race and ("  " .. rec.race) or "") .. (class and ("  " .. class) or "")
        .. (UsableString(guild) and ("  <" .. guild .. ">") or "") .. (p.kos and "  |cffff3333KOS|r" or ""))
    frame.body:SetText(PD.ProfileText(p))
    FillRows()
    frame:Show()
    return true
end

local function TargetName()
    if not UnitName then return nil end
    local ok, n, second = pcall(UnitName, "target")
    if not ok or not UsableString(n) then return nil end
    if PD.JoinName then n = PD.JoinName(n, Usable(second) and second or nil) end
    local okg, g = pcall(UnitGUID, "target")
    return n, (okg and UsableString(g)) and g or nil
end

PD.RegisterCommand("profile", function(args, msg)
    local q = PD.SlashRest(msg, 1)
    local key
    if q == "" then q, key = TargetName() end
    if not UsableString(q) then
        PD.Reply("Usage: /pd profile First Last   (or target an enemy and type /pd profile)")
        return
    end
    PD.ProfileOpen(q, key)
end, {
    "  /pd profile First Last - Ganker profile: kills both ways, first/last seen, zones, times of day, class/level/guild history, every related entry",
})

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Profiles.lua") end end
