----------------------------------------------------------------------
-- PlayerDetector v4.3 - In-game user census
-- Addon users share a small, versioned stats summary over addon messages
-- (never notes; KOS sharing is SharedKOS.lua's job and has its own toggle).
--
-- Transport (verified against the Forever 1.60.1 export / UI source):
--   * C_ChatInfo.RegisterAddonMessagePrefix(prefix) -> Enum.RegisterAddonMessagePrefixResult
--     (0 Success, 1 DuplicatePrefix, 2 InvalidPrefix, 3 MaxPrefixes).
--   * C_ChatInfo.SendAddonMessage(prefix, msg, chatType, target) -> Enum.SendAddonMessageResult
--     (0 Success, 3 AddonMessageThrottle, 5 NotInGroup, 7 InvalidChannel, 8 ChannelThrottle,
--      10 NotInGuild, 11 AddOnMessageLockdown, ...). SecretArguments = NotAllowed.
--   * CHAT_MSG_ADDON(prefix, text, channel, sender, target, ...).
--   * Distributions used: a hidden custom channel (CHANNEL + channel number, joined
--     with JoinTemporaryChannel and not added to any chat window), GUILD, and
--     PARTY / RAID / INSTANCE_CHAT. WHISPER is not used (no broadcast value).
--   * Pacing: one queued message every 1.5 s, back-off on throttle results, and
--     a pause while C_ChatInfo.InChatMessagingLockdown() is true or after an
--     AddOnMessageLockdown result (addon comms are blocked in some instances /
--     encounters in the Midnight-era client).
--   * Cadence: hello on login and then every 30 min; replies to queries at most
--     once per 2 min with a random delay.
--
-- Every user gets the same views (Users, Server); there is no privileged view.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Census.lua!") end

local IsSecretValue = issecretvalue
local PREFIX = "PDCENSUS"
local PROTO = "PDC1"
local CHANNEL_NAME = "PDCensus"
local HELLO_INTERVAL = 30 * 60
local REPLY_GAP = 120
local SEND_INTERVAL = 1.5
local QUEUE_MAX = 60
local RX_LIMIT, RX_WINDOW = 20, 60      -- per sender
local USER_EXPIRE = 14 * 86400
local MAX_USERS = 2000
local MAX_MSG = 250

PD.CENSUS_PREFIX, PD.CENSUS_PROTO, PD.CENSUS_CHANNEL = PREFIX, PROTO, CHANNEL_NAME

local DEFAULTS = {
    censusEnabled = true,        -- share my aggregate stats (name, level, class, totals, zones)
    censusChannel = true,        -- also use the hidden PDCensus channel (reaches users outside guild/group)
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function UsableString(v)
    return Usable(v) and type(v) == "string" and v ~= ""
end

local C = PD.census or {
    queue = {},
    pumping = false,
    pausedUntil = 0,
    rx = {},              -- [sender] = { count, windowStart }
    lastReplyAt = 0,
    lastHelloAt = 0,
    started = false,
    stats = { sent = 0, received = 0, sendResults = {}, dropped = {}, byKind = {}, queuedPeak = 0 },
}
PD.census = C

local function Drop(reason)
    C.stats.dropped[reason] = (C.stats.dropped[reason] or 0) + 1
    return nil, reason
end

----------------------------------------------------------------------
-- Field helpers (shared with SharedKOS.lua)
----------------------------------------------------------------------
function PD.CensusSanitize(s, maxLen)
    s = tostring(s or ""):gsub("[;,~|\r\n%c]", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return string.sub(s, 1, maxLen or 40)
end
local Sanitize = PD.CensusSanitize

-- "Name-Realm": name = letters (incl. UTF-8), 2..24 bytes; realm = letters,
-- digits, apostrophes or UTF-8, 2..40 bytes (normalized realm names have no spaces).
function PD.CensusValidNameRealm(s, allowSurname)
    if not UsableString(s) or #s > 64 then return false end
    local name, realm = s:match("^([^%-]+)%-([^%-]+)$")
    if not name then return false end
    -- v4.5.10: shared-KOS names may be two words ("First Last"): one inner space is part of the name.
    -- Chat senders keep the strict form (allowSurname = nil).
    local maxLen = allowSurname and 40 or 24
    local pattern = allowSurname and "^[%a\128-\255]+ ?[%a\128-\255]*$" or "^[%a\128-\255]+$"
    if #name < 2 or #name > maxLen or not name:match(pattern) then return false end
    if #realm < 2 or #realm > 40 or not realm:match("^[%w'\128-\255]+$") then return false end
    return true
end

function PD.CensusMyRealm()
    local r = GetNormalizedRealmName and GetNormalizedRealmName()
    if not UsableString(r) and GetRealmName then r = (GetRealmName() or ""):gsub("[%s%-]", "") end
    return UsableString(r) and r or nil
end

function PD.CensusFullName(name, realm)
    if not UsableString(name) then return nil end
    name = PD.CleanName and PD.CleanName(name) or name   -- v4.5.10: quotes dropped
    if not UsableString(name) then return nil end
    if name:find("-", 1, true) then return name end
    realm = UsableString(realm) and realm:gsub("[%s%-]", "") or PD.CensusMyRealm()
    return realm and (name .. "-" .. realm) or nil
end

function PD.CensusMyKey()
    local n = _G.UnitName("player")   -- unchanged on purpose: census identities are the client's Name-Realm sender strings
    return PD.CensusFullName(n)
end

local function Int(v, lo, hi)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    v = math.floor(v)
    if v < lo or v > hi then return nil end
    return v
end
PD.CensusInt = Int

function PD.CensusCompareVersions(a, b)
    local function parts(v)
        local t = {}
        for n in tostring(v or ""):gmatch("%d+") do t[#t + 1] = tonumber(n) end
        return t
    end
    local pa, pb = parts(a), parts(b)
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y and -1 or 1 end
    end
    return 0
end

----------------------------------------------------------------------
-- My stats
----------------------------------------------------------------------
local function TopKey(t)
    local best, n = nil, 0
    for k, v in pairs(t) do
        if v > n or (v == n and best and tostring(k) < tostring(best)) then best, n = k, v end
    end
    return best, n
end

function PD.CensusBuildStats()
    local db = PD.db or {}
    local kills, deaths, revenges, lvlSum, lvlN = 0, 0, 0, 0, 0
    local killZones, deathZones = {}, {}
    for _, rec in pairs(db.pvpRecord or {}) do
        if type(rec) == "table" then
            local k = tonumber(rec.weKilled) or 0
            kills = kills + k
            deaths = deaths + ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0))
            revenges = revenges + (tonumber(rec.revenges) or 0)
            local lvl = tonumber(rec.knownLevel)
            if k > 0 and lvl and lvl > 0 then lvlSum, lvlN = lvlSum + lvl * k, lvlN + k end
            if type(rec.killsByZone) == "table" then
                for z, n in pairs(rec.killsByZone) do
                    if type(z) == "string" then killZones[z] = (killZones[z] or 0) + (tonumber(n) or 0) end
                end
            end
        end
    end
    if not next(killZones) then
        for _, e in ipairs(db.pvpKillLog or {}) do
            if type(e.zone) == "string" then killZones[e.zone] = (killZones[e.zone] or 0) + 1 end
        end
    end
    if PD.HistoryDeathZones and db == PD.db then
        PD.HistoryDeathZones(deathZones)   -- v4.7.0: packed months too
    else
        for _, e in ipairs(db.gankEncounters or {}) do
            local n = tonumber(e.deathCount) or 1
            if type(e.zone) == "string" then deathZones[e.zone] = (deathZones[e.zone] or 0) + n end
        end
    end
    if not next(deathZones) then
        for _, e in ipairs(db.deathLog or {}) do
            if type(e.zone) == "string" then deathZones[e.zone] = (deathZones[e.zone] or 0) + 1 end
        end
    end
    local favZone, favN = TopKey(killZones)
    local deathZone, deathN = TopKey(deathZones)
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    local _, classFile = UnitClass("player")
    local kos = 0
    for _ in pairs(db.kos or {}) do kos = kos + 1 end
    return {
        version = PD.ADDON_VERSION or "?",
        faction = faction == "Alliance" and "A" or (faction == "Horde" and "H" or "N"),
        level = tonumber(UnitLevel("player")) or 0,
        class = classFile or "UNKNOWN",
        kills = kills, deaths = deaths, revenges = revenges,
        avgTargetLevel = lvlN > 0 and (lvlSum / lvlN) or nil,
        favZone = favZone, favN = favN or 0,
        deathZone = deathZone, deathN = deathN or 0,
        kosCount = kos,
    }
end

----------------------------------------------------------------------
-- Encode / decode
----------------------------------------------------------------------
-- PDC1;H;version;faction;level;class;kills;deaths;revenges;avgTL*10;favZone;favN;deathZone;deathN;kosN
function PD.CensusEncodeHello(st)
    local msg = table.concat({
        PROTO, "H",
        Sanitize(st.version, 12), st.faction or "N", tostring(Int(st.level, 0, 200) or 0),
        Sanitize(st.class, 14), tostring(Int(st.kills, 0, 9999999) or 0), tostring(Int(st.deaths, 0, 9999999) or 0),
        tostring(Int(st.revenges, 0, 9999999) or 0),
        tostring(st.avgTargetLevel and math.floor(st.avgTargetLevel * 10 + 0.5) or 0),
        Sanitize(st.favZone or "", 40), tostring(Int(st.favN, 0, 9999999) or 0),
        Sanitize(st.deathZone or "", 40), tostring(Int(st.deathN, 0, 9999999) or 0),
        tostring(Int(st.kosCount, 0, 99999) or 0),
    }, ";")
    return string.sub(msg, 1, MAX_MSG)
end

local function Split(s, sep)
    local out = {}
    for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
    return out
end
PD.CensusSplit = Split

local function DecodeHello(f)
    if #f ~= 15 then return Drop("bad-field-count") end
    local ver = f[3]
    if not ver:match("^[%w%.%-]+$") or #ver > 12 then return Drop("bad-version") end
    if f[4] ~= "A" and f[4] ~= "H" and f[4] ~= "N" then return Drop("bad-faction") end
    local level = Int(f[5], 0, 200)
    if not level then return Drop("bad-level") end
    if not f[6]:match("^[A-Z]+$") or #f[6] > 14 then return Drop("bad-class") end
    local kills, deaths, rev = Int(f[7], 0, 9999999), Int(f[8], 0, 9999999), Int(f[9], 0, 9999999)
    local atl = Int(f[10], 0, 2000)
    local favN, deathN, kosN = Int(f[12], 0, 9999999), Int(f[14], 0, 9999999), Int(f[15], 0, 99999)
    if not (kills and deaths and rev and atl and favN and deathN and kosN) then return Drop("bad-number") end
    if #f[11] > 40 or #f[13] > 40 then return Drop("bad-zone") end
    return {
        version = ver, faction = f[4], level = level, class = f[6],
        kills = kills, deaths = deaths, revenges = rev,
        avgTargetLevel = atl > 0 and atl / 10 or nil,
        favZone = f[11] ~= "" and f[11] or nil, favN = favN,
        deathZone = f[13] ~= "" and f[13] or nil, deathN = deathN,
        kosCount = kosN,
    }
end

-- Returns kind, data  or  nil, reason. Never raises (callers also pcall).
function PD.CensusDecode(msg)
    if not UsableString(msg) then return Drop("empty") end
    if #msg > 255 then return Drop("too-long") end
    local f = Split(msg, ";")
    if f[1] ~= PROTO then return Drop("bad-proto") end
    local kind = f[2]
    if kind == "H" then
        local d, why = DecodeHello(f)
        if not d then return nil, why end
        return "H", d
    elseif kind == "Q" then
        return "Q", {}
    elseif (kind == "K" or kind == "R") and PD.SharedKOSDecode then
        local d, why = PD.SharedKOSDecode(kind, f)
        if not d then return Drop(why or "bad-kos") end
        return kind, d
    end
    return Drop("unknown-kind")
end

----------------------------------------------------------------------
-- Transport
----------------------------------------------------------------------
local function Lockdown()
    return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() == true
end

function PD.CensusChannelID()
    if not GetChannelName then return nil end
    local ok, id = pcall(GetChannelName, CHANNEL_NAME)
    if ok and Usable(id) and type(id) == "number" and id > 0 then return id end
    return nil
end

local function Distributions()
    local out = {}
    if PD.GetSetting("censusChannel") then
        local id = PD.CensusChannelID()
        if id then out[#out + 1] = { "CHANNEL", tostring(id) } end
    end
    if IsInGuild and IsInGuild() then out[#out + 1] = { "GUILD" } end
    if IsInGroup and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        out[#out + 1] = { "INSTANCE_CHAT" }
    elseif IsInRaid and IsInRaid() then
        out[#out + 1] = { "RAID" }
    elseif IsInGroup and IsInGroup() then
        out[#out + 1] = { "PARTY" }
    end
    return out
end
PD.CensusDistributions = Distributions

local Pump
Pump = function()
    C.pumping = false
    if #C.queue == 0 then return end
    local now = GetTime()
    if now < C.pausedUntil or Lockdown() then
        C.pumping = true
        C_Timer.After(math.max(SEND_INTERVAL, C.pausedUntil - now), Pump)
        return
    end
    local item = table.remove(C.queue, 1)
    local ok, result = pcall(C_ChatInfo.SendAddonMessage, PREFIX, item.msg, item.chatType, item.target)
    local code = ok and tonumber(result) or -1
    if ok and result == nil then code = 0 end        -- older clients return nothing
    C.stats.sendResults[code] = (C.stats.sendResults[code] or 0) + 1
    if code == 0 then
        C.stats.sent = C.stats.sent + 1
    elseif code == 3 or code == 8 then               -- throttled: retry later
        table.insert(C.queue, 1, item)
        C.pausedUntil = GetTime() + 10
    elseif code == 11 then                           -- addon message lockdown (instance/encounter)
        table.insert(C.queue, 1, item)
        C.pausedUntil = GetTime() + 60
    end
    if #C.queue > 0 then
        C.pumping = true
        C_Timer.After(SEND_INTERVAL, Pump)
    end
end

-- Queue a message for every available distribution (or one given chatType).
function PD.CensusSend(msg, chatType, target)
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) or not UsableString(msg) then return 0 end
    local dists = chatType and { { chatType, target } } or Distributions()
    local n = 0
    for _, d in ipairs(dists) do
        if #C.queue >= QUEUE_MAX then Drop("queue-full") break end
        C.queue[#C.queue + 1] = { msg = msg, chatType = d[1], target = d[2] }
        n = n + 1
    end
    if #C.queue > C.stats.queuedPeak then C.stats.queuedPeak = #C.queue end
    if n > 0 and not C.pumping then
        C.pumping = true
        C_Timer.After(0.1, Pump)
    end
    return n
end

function PD.CensusSendHello(force)
    if not PD.GetSetting("censusEnabled") then return false end
    local now = time()
    if not force and (now - C.lastHelloAt) < REPLY_GAP then return false end
    C.lastHelloAt = now
    local st = PD.CensusBuildStats()
    PD.CensusStoreUser(PD.CensusMyKey(), st, "SELF")
    return PD.CensusSend(PD.CensusEncodeHello(st)) > 0
end

function PD.CensusJoinChannel()
    if not PD.GetSetting("censusEnabled") or not PD.GetSetting("censusChannel") then return end
    if PD.CensusChannelID() then return end
    if JoinTemporaryChannel then
        pcall(JoinTemporaryChannel, CHANNEL_NAME)   -- no frameID: not shown in any chat window
    end
end

function PD.CensusLeaveChannel()
    if PD.CensusChannelID() and LeaveChannelByName then pcall(LeaveChannelByName, CHANNEL_NAME) end
end

----------------------------------------------------------------------
-- Storage
----------------------------------------------------------------------
local function Store()
    if not PD.db then return nil end
    PD.db.census = PD.db.census or {}
    PD.db.census.users = PD.db.census.users or {}
    PD.db.census.blocked = PD.db.census.blocked or {}
    return PD.db.census
end
PD.CensusStore = Store

function PD.CensusIsBlocked(sender)
    local s = PD.db and PD.db.census and PD.db.census.blocked
    return s ~= nil and UsableString(sender) and s[string.lower(sender)] ~= nil
end

function PD.CensusStoreUser(key, data, via)
    local st = Store()
    if not st or not key then return end
    local u = st.users[key] or { firstSeen = time(), msgs = 0 }
    for k, v in pairs(data) do u[k] = v end
    u.lastSeen = time()
    u.via = via
    u.msgs = (u.msgs or 0) + 1
    st.users[key] = u
end

function PD.CensusExpire()
    local st = Store()
    if not st then return 0 end
    local now, n, list = time(), 0, {}
    for k, u in pairs(st.users) do
        if type(u) ~= "table" or (now - (tonumber(u.lastSeen) or 0)) > USER_EXPIRE then
            st.users[k] = nil
            n = n + 1
        else
            list[#list + 1] = { k = k, t = u.lastSeen }
        end
    end
    if #list > MAX_USERS then
        table.sort(list, function(a, b) return a.t > b.t end)
        for i = MAX_USERS + 1, #list do st.users[list[i].k] = nil; n = n + 1 end
    end
    return n
end

----------------------------------------------------------------------
-- Receive
----------------------------------------------------------------------
-- v4.4.1: the per-sender window records are reused, stale ones are dropped
-- once there are many senders (transient peer presence), and a global parse
-- budget caps how many addon messages are decoded per second in a busy city.
local RX_GLOBAL_LIMIT, RX_GLOBAL_WINDOW, RX_PRUNE_AT = 60, 1, 256
local function RateOK(sender)
    local now = GetTime()
    local g = C.rxGlobal
    if not g then g = { start = now, count = 0 }; C.rxGlobal = g end
    if (now - g.start) > RX_GLOBAL_WINDOW then g.start, g.count = now, 0 end
    g.count = g.count + 1
    if g.count > RX_GLOBAL_LIMIT then return false end
    local r = C.rx[sender]
    if not r then
        C.rxN = (C.rxN or 0) + 1
        if C.rxN > RX_PRUNE_AT then
            local n = 0
            for k, v in pairs(C.rx) do
                if (now - v.start) > RX_WINDOW then C.rx[k] = nil else n = n + 1 end
            end
            C.rxN = n + 1
        end
        r = { start = now, count = 0 }
        C.rx[sender] = r
    elseif (now - r.start) > RX_WINDOW then
        r.start, r.count = now, 0
    end
    r.count = r.count + 1
    return r.count <= RX_LIMIT
end
PD.CensusRateOK = RateOK

function PD.CensusHandleMessage(prefix, text, channel, sender)
    if prefix ~= PREFIX then return end
    if not (UsableString(text) and UsableString(sender) and Usable(channel)) then return Drop("secret-or-empty") end
    local key = PD.CensusFullName(sender)
    if not key or not PD.CensusValidNameRealm(key) then return Drop("bad-sender") end
    if key == PD.CensusMyKey() then return end
    C.stats.received = C.stats.received + 1
    if PD.CensusIsBlocked(key) then return Drop("blocked") end
    if not RateOK(key) then return Drop("rate-limited") end
    local ok, kind, data = pcall(PD.CensusDecode, text)
    if not ok then return Drop("parse-error") end
    if not kind then return end
    C.stats.byKind[kind] = (C.stats.byKind[kind] or 0) + 1
    if kind == "H" then
        PD.CensusStoreUser(key, data, channel)
    elseif kind == "Q" then
        -- Reply at most once per REPLY_GAP, after a random delay so replies spread out.
        if PD.GetSetting("censusEnabled") and (time() - C.lastReplyAt) >= REPLY_GAP then
            C.lastReplyAt = time()
            C_Timer.After(3 + math.random() * 7, function()
                PD.CensusSendHello(true)
                if PD.SharedKOSSendFull then PD.SharedKOSSendFull(false) end
            end)
        end
    elseif (kind == "K" or kind == "R") and PD.SharedKOSReceive then
        PD.SharedKOSReceive(key, kind, data)
    end
    return kind
end

----------------------------------------------------------------------
-- Aggregates and views
----------------------------------------------------------------------
function PD.CensusAggregate()
    local st = Store() or { users = {} }
    local agg = { users = 0, byFaction = {}, byVersion = {}, zones = {}, deathZones = {}, kills = 0, deaths = 0,
        tlSum = 0, tlWeight = 0 }
    for _, u in pairs(st.users) do
        agg.users = agg.users + 1
        agg.byFaction[u.faction or "N"] = (agg.byFaction[u.faction or "N"] or 0) + 1
        agg.byVersion[u.version or "?"] = (agg.byVersion[u.version or "?"] or 0) + 1
        agg.kills = agg.kills + (u.kills or 0)
        agg.deaths = agg.deaths + (u.deaths or 0)
        if u.favZone then agg.zones[u.favZone] = (agg.zones[u.favZone] or 0) + math.max(1, u.favN or 0) end
        if u.deathZone then agg.deathZones[u.deathZone] = (agg.deathZones[u.deathZone] or 0) + math.max(1, u.deathN or 0) end
        if u.avgTargetLevel and (u.kills or 0) > 0 then
            agg.tlSum = agg.tlSum + u.avgTargetLevel * u.kills
            agg.tlWeight = agg.tlWeight + u.kills
        end
    end
    agg.avgTargetLevel = agg.tlWeight > 0 and (agg.tlSum / agg.tlWeight) or nil
    return agg
end

local function Sorted(t, limit)
    local list = {}
    for k, v in pairs(t) do list[#list + 1] = { k = k, v = v } end
    table.sort(list, function(a, b) if a.v ~= b.v then return a.v > b.v end return tostring(a.k) < tostring(b.k) end)
    local out = {}
    for i = 1, math.min(limit or #list, #list) do out[i] = list[i] end
    return out
end
PD.CensusSorted = Sorted

local function KD(k, d)
    k, d = tonumber(k) or 0, tonumber(d) or 0
    if d == 0 then return k > 0 and string.format("%d.00", k) or "-" end
    return string.format("%.2f", k / d)
end

function PD.CensusUserLines()
    PD.CensusExpire()
    local st = Store() or { users = {} }
    local list = {}
    for key, u in pairs(st.users) do list[#list + 1] = { key = key, u = u } end
    table.sort(list, function(a, b) return (a.u.lastSeen or 0) > (b.u.lastSeen or 0) end)
    local lines = { "|cffffd100PlayerDetector users seen (" .. #list .. ", last 14 days)|r" }
    for _, item in ipairs(list) do
        local u = item.u
        lines[#lines + 1] = string.format("%s  |cffaaaaaa%d %s, v%s, %s|r", item.key, u.level or 0,
            tostring(u.class or "?"), tostring(u.version or "?"), item.key == PD.CensusMyKey() and "you" or PD.FormatAgo(u.lastSeen))
        lines[#lines + 1] = string.format("    K/D %s (%d/%d)  revenges %d  favorite gank zone: %s  avg target level: %s",
            KD(u.kills, u.deaths), u.kills or 0, u.deaths or 0, u.revenges or 0, tostring(u.favZone or "-"),
            u.avgTargetLevel and string.format("%.1f", u.avgTargetLevel) or "-")
    end
    return lines
end

function PD.CensusServerLines()
    local agg = PD.CensusAggregate()
    local lines = { "|cffffd100Server-wide (from " .. agg.users .. " addon users)|r" }
    local fac = {}
    for f, n in pairs(agg.byFaction) do fac[#fac + 1] = (f == "A" and "Alliance" or (f == "H" and "Horde" or "Other")) .. " " .. n end
    table.sort(fac)
    lines[#lines + 1] = "Users by faction: " .. (#fac > 0 and table.concat(fac, ", ") or "-")
    local ver = {}
    for _, v in ipairs(Sorted(agg.byVersion)) do ver[#ver + 1] = "v" .. v.k .. " " .. v.v end
    lines[#lines + 1] = "Users by version: " .. (#ver > 0 and table.concat(ver, ", ") or "-")
    local older = 0
    for v, n in pairs(agg.byVersion) do
        if PD.CensusCompareVersions(v, PD.ADDON_VERSION) < 0 then older = older + n end
    end
    lines[#lines + 1] = "On an older version than yours: " .. older .. " of " .. agg.users
    lines[#lines + 1] = "Overall average gank target level: " .. (agg.avgTargetLevel and string.format("%.1f", agg.avgTargetLevel) or "-")
    lines[#lines + 1] = string.format("Total kills %d, deaths %d (K/D %s)", agg.kills, agg.deaths, KD(agg.kills, agg.deaths))
    lines[#lines + 1] = "|cffffd100Most popular gank zones|r"
    for i, z in ipairs(Sorted(agg.zones, 8)) do lines[#lines + 1] = "  " .. i .. ". " .. z.k .. " (" .. z.v .. " kills)" end
    lines[#lines + 1] = "|cffffd100Most dangerous zones (deaths)|r"
    for i, z in ipairs(Sorted(agg.deathZones, 8)) do lines[#lines + 1] = "  " .. i .. ". " .. z.k .. " (" .. z.v .. ")" end
    if PD.SharedKOSStats then
        local ks = PD.SharedKOSStats()
        lines[#lines + 1] = "|cffffd100Most reported enemies (shared KOS)|r"
        for i = 1, math.min(5, #ks.mostReported) do
            local e = ks.mostReported[i]
            lines[#lines + 1] = "  " .. i .. ". " .. e.k .. " (" .. e.v .. " reporters)"
        end
    end
    return lines
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local win = nil
local function ShowTab(tab)
    if not win then return end
    win.tab = tab
    local lines
    if tab == "server" then lines = PD.CensusServerLines()
    else lines = PD.CensusUserLines() end
    win.body:SetText(table.concat(lines, "\n"))
    win.child:SetHeight(math.max(40, (tonumber(win.body:GetStringHeight()) or 0) + 10))
end
PD.CensusShowTab = ShowTab

function PD.ShowCensusWindow(tab)
    if not win then
        local f = CreateFrame("Frame", "PDCensusFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(640, 460)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.title:SetText("PlayerDetector - User Census")
        local tabs = { { "users", "Users" }, { "server", "Server" } }
        for i, t in ipairs(tabs) do
            local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
            b:SetSize(100, 22)
            b:SetPoint("TOPLEFT", f, "TOPLEFT", 14 + (i - 1) * 106, -30)
            b:SetText(t[2])
            b:SetScript("OnClick", function() ShowTab(t[1]) end)
        end
        local refresh = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        refresh:SetSize(100, 22)
        refresh:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -30)
        refresh:SetText("Refresh")
        refresh:SetScript("OnClick", function() ShowTab(f.tab or "users") end)
        local scroll = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -60)
        scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -34, 14)
        f.child = CreateFrame("Frame", nil, scroll)
        f.child:SetSize(580, 400)
        scroll:SetScrollChild(f.child)
        f.body = f.child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.body:SetPoint("TOPLEFT", f.child, "TOPLEFT", 0, 0)
        f.body:SetWidth(580)
        f.body:SetJustifyH("LEFT")
        f.body:SetJustifyV("TOP")
        f:Hide()
        win = f
        PD.censusWindow = f
    end
    win:Show()
    ShowTab(tab or win.tab or "users")
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------
local function HelloLoop()
    if PD.GetSetting("censusEnabled") then
        PD.CensusJoinChannel()
        PD.CensusSendHello(true)
    end
    C_Timer.After(HELLO_INTERVAL, HelloLoop)
end

function PD.CensusStart()
    if C.started then return end
    C.started = true
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        local ok, res = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
        C.prefixResult = ok and res or "error"
    end
    PD.CensusExpire()
    -- Wait for the default channels to join first so our channel number is stable.
    C_Timer.After(12, function()
        if PD.GetSetting("censusEnabled") then
            PD.CensusJoinChannel()
            C_Timer.After(3, function()
                PD.CensusSend(PROTO .. ";Q")       -- ask others for their hello (throttled replies)
                PD.CensusSendHello(true)
                if PD.SharedKOSSendFull then PD.SharedKOSSendFull(true) end
            end)
        end
        C_Timer.After(HELLO_INTERVAL, HelloLoop)
    end)
end

local frame = CreateFrame("Frame")
pcall(frame.RegisterEvent, frame, "CHAT_MSG_ADDON")
pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function(self, event, a1, a2, a3, a4)
    if event == "CHAT_MSG_ADDON" then
        if a1 == PREFIX then
            local ok, err = pcall(PD.CensusHandleMessage, a1, a2, a3, a4)
            if not ok and PD.RecordAddonError then PD.RecordAddonError("census-rx", err) end
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        if PD.db then PD.CensusStart() end
    end
end)

PD.RegisterCommand("census", function(args, msg)
    local sub = args[2] or ""
    if sub == "on" or sub == "off" then
        PD.SetSetting("censusEnabled", sub == "on")
        if sub == "off" then PD.CensusLeaveChannel() else PD.CensusJoinChannel() end
        PD.Print("Census sharing " .. (sub == "on" and "ON" or "OFF") .. " (you still see other users who share).")
    elseif sub == "block" or sub == "unblock" then
        local who = PD.CensusFullName(PD.SlashRest(msg, 2))
        if not who or not PD.CensusValidNameRealm(who, true) then PD.Print("Usage: /pd census " .. sub .. " Name-Realm") return end
        local st = Store()
        if sub == "block" then
            st.blocked[string.lower(who)] = time()
            st.users[who] = nil
            if PD.SharedKOSPurgeSender then PD.SharedKOSPurgeSender(who) end
            PD.Print("Blocked " .. who .. ": their census and shared KOS messages are ignored.")
        else
            st.blocked[string.lower(who)] = nil
            PD.Print("Unblocked " .. who .. ".")
        end
    elseif sub == "blocked" then
        local st, list = Store(), {}
        for k in pairs(st.blocked) do list[#list + 1] = k end
        table.sort(list)
        PD.Print("Blocked senders: " .. (#list > 0 and table.concat(list, ", ") or "none"))
    elseif sub == "ping" then
        PD.Print(PD.CensusSendHello(false) and "Census hello queued." or "Census: sharing is off or you pinged in the last 2 minutes.")
    elseif sub == "chat" then
        for _, l in ipairs(PD.CensusServerLines()) do PD.Print(l) end
    else
        PD.ShowCensusWindow(sub == "server" and "server" or "users")
    end
end, {
    "  /pd census [server] - Addon user census window (users, server-wide stats)",
    "  /pd census on|off | ping | block|unblock Name-Realm | blocked | chat",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Census.lua") end end
