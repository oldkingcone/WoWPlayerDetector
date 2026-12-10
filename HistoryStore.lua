----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - history store (memory)
--
--  * Name interning: PD.db.historyIds is an array id -> string (names,
--    GUIDs, zones, classes, event types ...). Kills and encounters store the
--    small integer; a runtime reverse map is rebuilt at login. Ids are never
--    renumbered or removed, so a stored id always resolves.
--  * Positional records: kills, encounters, their deaths and attackers are
--    arrays with named index constants (PD.history.F.<kind>.<field>). A
--    metatable maps field names to slots and de-interns on read, so every
--    caller keeps writing e.time / a.name. Unknown keys stay in the hash
--    part; nothing is dropped.
--  * Cold history: encounters older than COLD_DAYS are packed per month into
--    one string (pure-Lua serializer below) with a small summary (who was in
--    it, per-ganker counts, death zones). They are unpacked lazily (weak
--    cache) for profiles, the gankers dialog, replay and flagging, and a
--    changed month is packed again.
--  * Safety: the first migration keeps a serialized copy of the original
--    lists in PD.db.historyBackup; the result is expanded and compared with
--    the originals before it is committed (any mismatch: nothing changes).
--    The copy is dropped at a later login once every record is found again.
--  * Aggregates (profiles, threat) are cached against PD.history.gen, which
--    is bumped by every write.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before HistoryStore.lua!") end

local type, pairs, ipairs, next, rawget, rawset, tostring, tonumber = type, pairs, ipairs, next, rawget, rawset, tostring, tonumber
local setmetatable, getmetatable, pcall = setmetatable, getmetatable, pcall
local strbyte, strsub, strfind, strformat, strlower, concat = string.byte, string.sub, string.find, string.format, string.lower, table.concat

local HS = PD.history or {}
PD.history = HS
HS.VERSION = 1
HS.COLD_DAYS = 90
HS.gen = HS.gen or 0
HS.stats = HS.stats or { unpacks = 0, packs = 0, cacheHits = 0, compacted = 0, migrations = 0, verifyFail = 0 }

local function Bump() HS.gen = HS.gen + 1 end
HS.Bump = Bump
function PD.HistoryGen() return HS.gen end

----------------------------------------------------------------------
-- Serializer (pure Lua, lossless for nil holes, booleans, numbers,
-- strings of any bytes and nested tables; no cycles, no functions).
--   _ nil   T true   F false   n<number>;   s<len>:<bytes>
--   { <array items 1..n> = <key value pairs> }
----------------------------------------------------------------------
local function NumText(v)
    if v ~= v then return "nan" end
    if v == math.huge then return "inf" elseif v == -math.huge then return "-inf" end
    if v == math.floor(v) and v > -1e15 and v < 1e15 then return strformat("%d", v) end
    local s = strformat("%.14g", v)
    if tonumber(s) ~= v then s = strformat("%.17g", v) end
    return s
end

local Ser
Ser = function(v, out, n)
    local t = type(v)
    if v == nil then n = n + 1; out[n] = "_"
    elseif t == "boolean" then n = n + 1; out[n] = v and "T" or "F"
    elseif t == "number" then n = n + 1; out[n] = "n" .. NumText(v) .. ";"
    elseif t == "string" then n = n + 1; out[n] = "s" .. #v .. ":" .. v
    elseif t == "table" then
        local maxn, ints = 0, 0
        for k in next, v do
            if type(k) == "number" and k > 0 and k == math.floor(k) then
                ints = ints + 1
                if k > maxn then maxn = k end
            end
        end
        if maxn > ints * 2 + 16 then maxn = 0 end           -- sparse: everything as pairs
        n = n + 1; out[n] = "{"
        for i = 1, maxn do n = Ser(rawget(v, i), out, n) end
        n = n + 1; out[n] = "="
        for k, x in next, v do
            local arr = type(k) == "number" and k > 0 and k <= maxn and k == math.floor(k)
            if not arr then n = Ser(k, out, n); n = Ser(x, out, n) end
        end
        n = n + 1; out[n] = "}"
    else
        error("history serializer: cannot store a " .. t)
    end
    return n
end

function HS.Serialize(v)
    local out = {}
    local n = Ser(v, out, 0)
    return concat(out, "", 1, n)
end

local B_US, B_T, B_F, B_N, B_S, B_O, B_EQ, B_C = strbyte("_TFns{=}", 1, 8)
local Des
Des = function(s, p)
    local c = strbyte(s, p)
    if c == B_US then return nil, p + 1
    elseif c == B_T then return true, p + 1
    elseif c == B_F then return false, p + 1
    elseif c == B_N then
        local e = strfind(s, ";", p + 1, true)
        if not e then error("history data: bad number at " .. p) end
        local txt = strsub(s, p + 1, e - 1)
        local v = tonumber(txt)
        if v == nil then
            if txt == "nan" then v = 0 / 0 elseif txt == "inf" then v = math.huge elseif txt == "-inf" then v = -math.huge
            else error("history data: bad number at " .. p) end
        end
        return v, e + 1
    elseif c == B_S then
        local e = strfind(s, ":", p + 1, true)
        if not e then error("history data: bad string at " .. p) end
        local len = tonumber(strsub(s, p + 1, e - 1))
        if not len then error("history data: bad string length at " .. p) end
        return strsub(s, e + 1, e + len), e + 1 + len
    elseif c == B_O then
        local t = {}
        p = p + 1
        local i = 0
        while true do
            c = strbyte(s, p)
            if c == B_EQ then p = p + 1 break end
            if c == nil then error("history data: truncated table") end
            i = i + 1
            local v
            v, p = Des(s, p)
            if v ~= nil then t[i] = v end
        end
        while true do
            c = strbyte(s, p)
            if c == B_C then return t, p + 1 end
            if c == nil then error("history data: truncated table") end
            local k, v
            k, p = Des(s, p)
            v, p = Des(s, p)
            if k ~= nil then t[k] = v end
        end
    end
    error("history data: unexpected byte " .. tostring(c) .. " at " .. tostring(p))
end

function HS.Deserialize(s)
    if type(s) ~= "string" or s == "" then return nil, "empty" end
    local ok, v, p = pcall(Des, s, 1)
    if not ok then return nil, v end
    if p ~= #s + 1 then return nil, "trailing data" end
    return v
end

-- raw deep equality (NaN equals NaN; metatables ignored)
local function DeepEq(a, b, depth)
    if a == b then return true end
    local ta, tb = type(a), type(b)
    if ta ~= tb then return false end
    if ta == "number" then return a ~= a and b ~= b end
    if ta ~= "table" then return false end
    depth = (depth or 0) + 1
    if depth > 40 then return false end
    for k, v in next, a do
        if not DeepEq(v, rawget(b, k), depth) then return false end
    end
    for k in next, b do
        if rawget(a, k) == nil then return false end
    end
    return true
end
HS.DeepEq = DeepEq

----------------------------------------------------------------------
-- Interning
----------------------------------------------------------------------
HS.names = HS.names or {}
HS.ids = HS.ids or {}
local function Intern(s)
    local id = HS.ids[s]
    if id then return id end
    local names = HS.names
    id = #names + 1
    names[id] = s
    HS.ids[s] = id
    return id
end
HS.Intern = Intern
function HS.Name(id) return HS.names[id] end
-- id of a string already in the table (no new id)
function HS.IdOf(s) return HS.ids[s] end

local function BindNames(db)
    if type(db.historyIds) ~= "table" then db.historyIds = {} end
    HS.names = db.historyIds
    local ids = {}
    for i, s in ipairs(HS.names) do if type(s) == "string" and ids[s] == nil then ids[s] = i end end
    HS.ids = ids
end
HS.BindNames = BindNames

----------------------------------------------------------------------
-- Schemas (slot 1 is always set on a compact record: false stands for nil)
----------------------------------------------------------------------
HS.SCHEMA = {
    kill = { "time", "enemy", "enemyGuid", "enemyClass", "enemySpec", "enemyLevel", "eventType", "zone", "subzone",
             "mapID", "x", "y", "streak", "deaths", "ally", "allyGuid" },
    enc = { "time", "id", "startedAt", "zone", "subzone", "mapID", "x", "y", "startMapID", "startX", "startY",
            "killer", "killerGuid", "attribution", "outcome", "deaths", "deathCount", "lastDeathAt", "duration",
            "hits", "initialName", "initialKey", "initialSource", "attackers", "flagged", "legacy", "closedAt",
            "closeReason", "tl" },
    att = { "key", "name", "realm", "guid", "class", "level", "race", "guild", "firstSeen", "offset", "sources",
            "initial", "killer", "kills" },
    death = { "time", "zone", "subzone", "mapID", "x", "y", "killer", "attribution" },
}
HS.INTERN = {}
for _, f in ipairs({ "enemy", "enemyGuid", "enemyClass", "enemySpec", "eventType", "zone", "subzone", "killer",
    "killerGuid", "attribution", "outcome", "initialName", "initialKey", "initialSource", "key", "name", "realm",
    "guid", "class", "race", "guild", "sources", "flagged", "closeReason", "ally", "allyGuid" }) do HS.INTERN[f] = true end
local INTERN = HS.INTERN

-- named index constants: PD.history.F.enc.time == 1 ...
HS.F = {}
HS.META = {}
local NAMES = HS.names
for kind, fields in pairs(HS.SCHEMA) do
    local idx = {}
    for i, f in ipairs(fields) do idx[f] = i end
    HS.F[kind] = idx
    local mt = { kind = kind, fields = fields, idx = idx }
    mt.__index = function(t, k)
        local i = idx[k]
        if i == nil then return nil end
        local v = rawget(t, i)
        if v == nil then return nil end
        if i == 1 and v == false then return nil end
        if INTERN[k] and type(v) == "number" then return HS.names[v] end
        return v
    end
    mt.__newindex = function(t, k, v)
        local i = idx[k]
        if i == nil then rawset(t, k, v) return end
        if INTERN[k] and v ~= nil then
            if type(v) == "string" then v = Intern(v)
            else
                rawset(t, k, v)                      -- a non-string in a name slot keeps its own key
                if i == 1 then rawset(t, 1, false) else rawset(t, i, nil) end
                return
            end
        end
        if v == nil and i == 1 then v = false end
        rawset(t, i, v)
        Bump()
    end
    HS.META[kind] = mt
end
local META = HS.META

local function IsCompact(t, kind)
    return type(t) == "table" and getmetatable(t) == META[kind]
end
HS.IsCompact = IsCompact

-- one plain (hash) record -> compact copy (unknown keys kept as they are)
local function Compact(t, kind)
    if type(t) ~= "table" then return t end
    if getmetatable(t) == META[kind] then return t end
    local mt = META[kind]
    local idx = mt.idx
    local c = {}
    for k, v in next, t do
        local i = type(k) == "string" and idx[k]
        if i then
            if kind == "enc" and (k == "deaths" or k == "attackers") and type(v) == "table" then
                local sub, sk = {}, (k == "deaths") and "death" or "att"
                for j, x in next, v do sub[j] = (type(j) == "number" and type(x) == "table") and Compact(x, sk) or x end
                v = sub
            end
            if INTERN[k] and type(v) == "string" then rawset(c, i, Intern(v))
            elseif INTERN[k] and v ~= nil and type(v) ~= "string" then rawset(c, k, v)
            else rawset(c, i, v) end
        else
            rawset(c, k, v)
        end
    end
    if rawget(c, 1) == nil then rawset(c, 1, false) end
    return setmetatable(c, mt)
end
HS.Compact = Compact

-- compact record -> plain hash copy (deep for deaths / attackers)
local function Expand(t, kind)
    if type(t) ~= "table" then return t end
    local mt = getmetatable(t)
    if mt ~= META[kind] then
        if kind == "enc" then   -- a plain encounter may still hold compact children
            local out = {}
            for k, v in next, t do out[k] = v end
            for _, f in ipairs({ "deaths", "attackers" }) do
                local sub = rawget(t, f)
                if type(sub) == "table" then
                    local cp, sk = {}, f == "deaths" and "death" or "att"
                    for j, x in next, sub do cp[j] = Expand(x, sk) end
                    out[f] = cp
                end
            end
            return out
        end
        return t
    end
    local out = {}
    local fields = mt.fields
    for k, v in next, t do
        if type(k) == "number" and fields[k] then
            local f = fields[k]
            if not (k == 1 and v == false) then
                if INTERN[f] and type(v) == "number" then v = HS.names[v] end
                if kind == "enc" and (f == "deaths" or f == "attackers") and type(v) == "table" then
                    local cp, sk = {}, f == "deaths" and "death" or "att"
                    for j, x in next, v do cp[j] = Expand(x, sk) end
                    v = cp
                end
                out[f] = v
            end
        else
            out[k] = v
        end
    end
    return out
end
HS.Expand = Expand

-- attach metatables to compact records loaded from SavedVariables / unpacked
local function Attach(t, kind)
    if type(t) ~= "table" or getmetatable(t) ~= nil then return end
    if rawget(t, 1) == nil then return end          -- a plain hash record
    setmetatable(t, META[kind])
    if kind == "enc" then
        local d = rawget(t, HS.F.enc.deaths)
        if type(d) == "table" then for _, x in ipairs(d) do Attach(x, "death") end end
        local a = rawget(t, HS.F.enc.attackers)
        if type(a) == "table" then for _, x in ipairs(a) do Attach(x, "att") end end
    end
end
HS.Attach = Attach

----------------------------------------------------------------------
-- Months, cold packing
----------------------------------------------------------------------
local function MonthKey(t)
    t = tonumber(t)
    if not t or t <= 0 then return nil end
    return date("%Y-%m", t)
end
HS.MonthKey = MonthKey

local function Lower(s) return type(s) == "string" and strlower(s) or nil end
local function NameKey(name) return "NAME:" .. string.upper(tostring(name or "?")) end
HS.NameKey = NameKey

local function AttMatches(a, name, guid)
    local g = guid
    if type(g) == "string" and PD.GetCanonicalPlayerGUID then g = PD.GetCanonicalPlayerGUID(g) or g end
    if type(g) == "string" and a.guid then return a.guid == g end
    if type(name) ~= "string" or type(a.name) ~= "string" then return false end
    return PD.NamesMatch and PD.NamesMatch(a.name, name) or (strlower(a.name) == strlower(name))
end
HS.AttMatches = AttMatches

-- gankers aggregation step (same rules as PD.GetGankers: GUID key first, a
-- name-only attacker joins the earliest row whose name matches by NamesMatch).
-- v4.7.0: the name match uses an index (full name / first word / one-word
-- names) instead of scanning every row, so large histories stay linear.
local function NewAgg() return { byKey = {}, list = {}, full = {}, first = {}, single = {} } end
HS.NewAgg = NewAgg
local function BaseLower(name)
    if type(name) ~= "string" then return nil end
    local b = PD.SplitName and PD.SplitName(name) or name
    return type(b) == "string" and strlower(b) or nil
end
local function Earliest(a, b) if not a then return b end if not b then return a end return (a.idx < b.idx) and a or b end
local function AggFindByName(agg, name)
    local lb = BaseLower(name)
    if not lb then return nil end
    local fw, rest = string.match(lb, "^(%S+)%s*(.-)$")
    local g = agg.full[lb]
    if fw then
        if rest == "" then g = Earliest(g, agg.first[fw])          -- one word: any full name with that first word
        else g = Earliest(g, agg.single[fw]) end                     -- full name: a one-word row with that first word
    end
    return g
end
local function AggIndex(agg, g)
    local lb = BaseLower(g.name)
    if not lb then return end
    if not agg.full[lb] then agg.full[lb] = g end
    local fw, rest = string.match(lb, "^(%S+)%s*(.-)$")
    if fw then
        if rest == "" then if not agg.single[fw] then agg.single[fw] = g end
        elseif not agg.first[fw] then agg.first[fw] = g end
    end
end
local function AggAdd(agg, k, name, guid, class, enc, init, kills, lastAt)
    local byKey, list = agg.byKey, agg.list
    local g = byKey[k]
    if not g and not guid then g = AggFindByName(agg, name) end
    if not g then
        g = { key = k, name = name, guid = guid, class = class, encounters = 0, initial = 0, kills = 0, lastAt = 0, idx = #list + 1 }
        byKey[k] = g
        list[#list + 1] = g
        AggIndex(agg, g)
    end
    g.guid = g.guid or guid
    g.class = g.class or class
    g.encounters = g.encounters + enc
    g.initial = g.initial + init
    g.kills = g.kills + kills
    if (lastAt or 0) > g.lastAt then g.lastAt = lastAt or 0 end
    return g
end
HS.AggAdd = AggAdd

local function AggEncounter(agg, e)
    if e.flagged then return end
    local atts = e.attackers
    if type(atts) ~= "table" then return end
    for _, a in ipairs(atts) do
        if type(a) == "table" then
            AggAdd(agg, a.guid or NameKey(a.name or "?"), a.name, a.guid, a.class, 1,
                a.initial and 1 or 0, a.killer and 1 or 0, e.time or 0)
        end
    end
end
HS.AggEncounter = AggEncounter

-- summary of one month's encounters (proxies)
local function Summarize(list)
    local who, seen = {}, {}
    local function W(s) if s and not seen[s] then seen[s] = true; who[#who + 1] = s end end
    local agg = NewAgg()
    local zones = {}
    local first, last = nil, nil
    for _, e in ipairs(list) do
        local t = tonumber(e.time)
        if t then
            if not first or t < first then first = t end
            if not last or t > last then last = t end
        end
        if type(e.zone) == "string" then zones[e.zone] = (zones[e.zone] or 0) + (tonumber(e.deathCount) or 1) end
        if type(e.attackers) == "table" then
            for _, a in ipairs(e.attackers) do
                if type(a) == "table" then
                    local ln = Lower(PD.SplitName and PD.SplitName(a.name) or a.name)
                    W(ln)
                    if ln then W((string.match(ln, "^(%S+)"))) end
                    W(Lower(a.guid))
                end
            end
        end
        if type(e.killer) == "string" then
            local ln = Lower(PD.SplitName and PD.SplitName(e.killer) or e.killer)
            W(ln); if ln then W((string.match(ln, "^(%S+)"))) end
        end
        W(Lower(e.killerGuid))
        AggEncounter(agg, e)
    end
    local rows = agg.list
    local packedRows = {}
    for i, g in ipairs(rows) do
        packedRows[i] = { g.key, g.name, g.guid or false, g.class or false, g.encounters, g.initial, g.kills, g.lastAt }
    end
    return {
        who = "\n" .. concat(who, "\n") .. "\n",
        sum = HS.Serialize({ rows = packedRows, zones = zones }),
        first = first, last = last,
    }
end

HS.cache = HS.cache or setmetatable({}, { __mode = "v" })    -- month -> unpacked list (weak)
HS.sumCache = HS.sumCache or setmetatable({}, { __mode = "v" })

local function ColdTable()
    local db = PD.db
    if not db then return nil end
    if type(db.historyCold) ~= "table" then db.historyCold = {} end
    return db.historyCold
end

-- pack a list of compact encounters (newest first) for month `key`
local function PackMonth(key, list, cold)
    cold = cold or ColdTable()
    local data = HS.Serialize(list)
    local back, err = HS.Deserialize(data)
    if not back or not DeepEq(back, list) then
        HS.stats.verifyFail = HS.stats.verifyFail + 1
        return false, "verify failed (" .. tostring(err or "mismatch") .. ")"
    end
    local s = Summarize(list)
    cold[key] = { v = HS.VERSION, n = #list, data = data, who = s.who, sum = s.sum, first = s.first, last = s.last }
    HS.cache[key] = nil
    HS.sumCache[key] = nil
    HS.stats.packs = HS.stats.packs + 1
    return true
end
HS.PackMonth = PackMonth

-- month -> list of compact encounters (cached weakly; nil if unreadable)
local function UnpackMonth(key, cold)
    local c = HS.cache[key]
    if c then HS.stats.cacheHits = HS.stats.cacheHits + 1 return c end
    cold = cold or ColdTable()
    local m = cold and cold[key]
    if type(m) ~= "table" then return nil end
    local list, err = HS.Deserialize(m.data)
    if type(list) ~= "table" then
        HS.badMonths = HS.badMonths or {}
        HS.badMonths[key] = tostring(err)
        return nil
    end
    for _, e in ipairs(list) do Attach(e, "enc") end
    HS.cache[key] = list
    HS.stats.unpacks = HS.stats.unpacks + 1
    return list
end
HS.UnpackMonth = UnpackMonth

local function MonthSummary(key)
    local s = HS.sumCache[key]
    if s then return s end
    local cold = ColdTable()
    local m = cold and cold[key]
    if type(m) ~= "table" then return nil end
    s = HS.Deserialize(m.sum)
    if type(s) ~= "table" then
        local list = UnpackMonth(key)
        if not list then return nil end
        s = HS.Deserialize(Summarize(list).sum)
        if type(s) ~= "table" then return nil end
    end
    HS.sumCache[key] = s
    return s
end
HS.MonthSummary = MonthSummary

-- months newest first
local function Months(cold)
    cold = cold or ColdTable()
    local out = {}
    if not cold then return out end
    for k in pairs(cold) do out[#out + 1] = k end
    table.sort(out, function(a, b) return a > b end)
    return out
end
HS.Months = Months

local function MonthMayHave(m, name, guid)
    local who = type(m) == "table" and m.who
    if type(who) ~= "string" then return true end
    if type(guid) == "string" then
        local g = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid) or guid
        if strfind(who, "\n" .. strlower(g) .. "\n", 1, true) then return true end
    end
    if type(name) == "string" then
        local ln = strlower(PD.SplitName and PD.SplitName(name) or name)
        if strfind(who, "\n" .. ln .. "\n", 1, true) then return true end
        local fw = string.match(ln, "^(%S+)")
        if fw and strfind(who, "\n" .. fw .. "\n", 1, true) then return true end
    end
    return false
end
HS.MonthMayHave = MonthMayHave

-- Change cold encounters: fn(e) returns true when it changed e; changed months are packed again.
function HS.ModifyCold(fn, name, guid)
    local cold = ColdTable()
    if not cold then return 0 end
    local changed = 0
    for _, key in ipairs(Months(cold)) do
        if not (name or guid) or MonthMayHave(cold[key], name, guid) then
            local list = UnpackMonth(key, cold)
            if list then
                local any = false
                for _, e in ipairs(list) do
                    local ok, res = pcall(fn, e)
                    if ok and res then any = true; changed = changed + 1 end
                end
                if any then
                    local ok = PackMonth(key, list, cold)
                    if not ok then HS.cache[key] = nil end   -- keep the stored string as it was
                end
            end
        end
    end
    if changed > 0 then Bump() end
    return changed
end

----------------------------------------------------------------------
-- Iteration helpers (hot list first, then cold months newest first)
----------------------------------------------------------------------
-- fn(e, where) returns true to stop. name/guid limit the cold months read.
function PD.HistoryEachEncounter(fn, name, guid)
    local db = PD.db
    if not db then return end
    for _, e in ipairs(db.gankEncounters or {}) do
        if type(e) == "table" and fn(e, "hot") then return true end
    end
    local cold = db.historyCold
    if type(cold) ~= "table" or next(cold) == nil then return end
    for _, key in ipairs(Months(cold)) do
        if not (name or guid) or MonthMayHave(cold[key], name, guid) then
            local list = UnpackMonth(key, cold)
            if list then
                for _, e in ipairs(list) do
                    if fn(e, key) then return true end
                end
            end
        end
    end
end

function PD.HistoryEncounterCount()
    local db = PD.db or {}
    local hot = type(db.gankEncounters) == "table" and #db.gankEncounters or 0
    local cold = 0
    for _, m in pairs(db.historyCold or {}) do if type(m) == "table" then cold = cold + (tonumber(m.n) or 0) end end
    return hot + cold, hot, cold
end

-- every encounter as a plain table (tests, export); hot first, then cold newest month first
function PD.HistoryExpandedEncounters(db)
    db = db or PD.db
    local out = {}
    local saved = PD.db
    PD.db = db
    PD.HistoryEachEncounter(function(e) out[#out + 1] = Expand(e, "enc") end)
    PD.db = saved
    return out
end
function PD.HistoryExpandedKills(db, field)
    db = db or PD.db
    local out = {}
    for i, k in ipairs((db and db[field or "pvpKillLog"]) or {}) do out[i] = Expand(k, "kill") end
    return out
end

-- encounters of one enemy: { {encounter = e, attacker = a}, ... }
function PD.HistoryEncountersFor(name, guid)
    local out = {}
    PD.HistoryEachEncounter(function(e)
        if not e.flagged and type(e.attackers) == "table" then
            for _, a in ipairs(e.attackers) do
                if type(a) == "table" and AttMatches(a, name, guid) then
                    out[#out + 1] = { encounter = e, attacker = a }
                    break
                end
            end
        end
    end, name, guid)
    return out
end

HS.countCache = HS.countCache or {}
function PD.HistoryCountEncountersFor(name, guid)
    local cc = HS.countCache
    if cc.gen ~= HS.gen then for k in pairs(cc) do cc[k] = nil end cc.gen = HS.gen; cc.n = 0 end
    local key = tostring(guid) .. "\1" .. tostring(name)
    local v = cc[key]
    if v then return v end
    v = #PD.HistoryEncountersFor(name, guid)
    if cc.n >= 512 then for k in pairs(cc) do cc[k] = nil end cc.gen = HS.gen; cc.n = 0 end
    cc[key] = v
    cc.n = cc.n + 1
    return v
end

-- gankers list over hot encounters + cold month summaries
function PD.HistoryGankers(filter)
    local agg = NewAgg()
    filter = type(filter) == "string" and filter ~= "" and strlower(filter) or nil
    for _, e in ipairs((PD.db and PD.db.gankEncounters) or {}) do
        if type(e) == "table" then AggEncounter(agg, e) end
    end
    for _, key in ipairs(Months()) do
        local s = MonthSummary(key)
        if s and type(s.rows) == "table" then
            for _, r in ipairs(s.rows) do
                AggAdd(agg, r[1], r[2], r[3] or nil, r[4] or nil, r[5] or 0, r[6] or 0, r[7] or 0, r[8] or 0)
            end
        end
    end
    local out = {}
    for _, g in ipairs(agg.list) do
        g.idx = nil
        if not filter or strfind(strlower(g.name or ""), filter, 1, true) then out[#out + 1] = g end
    end
    table.sort(out, function(x, y) return x.lastAt > y.lastAt end)
    return out
end

-- zone -> deaths over every encounter (Census)
function PD.HistoryDeathZones(into)
    local zones = into or {}
    for _, e in ipairs((PD.db and PD.db.gankEncounters) or {}) do
        if type(e) == "table" and type(e.zone) == "string" then
            zones[e.zone] = (zones[e.zone] or 0) + (tonumber(e.deathCount) or 1)
        end
    end
    for _, key in ipairs(Months()) do
        local s = MonthSummary(key)
        if s and type(s.zones) == "table" then
            for z, n in pairs(s.zones) do zones[z] = (zones[z] or 0) + (tonumber(n) or 0) end
        end
    end
    return zones
end

----------------------------------------------------------------------
-- Compaction / migration
----------------------------------------------------------------------
local function SigEnc(e) return "E" .. tostring(rawget(e, "id") or e.id) end
local function SigKill(k)
    return "K" .. tostring(k.time) .. ":" .. tostring(k.enemy) .. ":" .. tostring(k.enemyGuid) .. ":" .. tostring(k.eventType)
end

-- Attach metatables to every stored compact record (runs before the other migrations).
function PD.HistoryAttach(db)
    db = db or PD.db
    if type(db) ~= "table" then return 0 end
    BindNames(db)
    local n = 0
    for _, f in ipairs({ "pvpKillLog", "allyKillLog" }) do
        if type(db[f]) == "table" then
            for _, k in ipairs(db[f]) do if type(k) == "table" and getmetatable(k) == nil and rawget(k, 1) ~= nil then Attach(k, "kill"); n = n + 1 end end
        end
    end
    if type(db.gankEncounters) == "table" then
        for _, e in ipairs(db.gankEncounters) do
            if type(e) == "table" then
                if getmetatable(e) == nil and rawget(e, 1) ~= nil then Attach(e, "enc"); n = n + 1
                elseif getmetatable(e) == nil then   -- plain encounter with compact children
                    for _, f in ipairs({ "deaths", "attackers" }) do
                        local sub = rawget(e, f)
                        if type(sub) == "table" then for _, x in ipairs(sub) do Attach(x, f == "deaths" and "death" or "att") end end
                    end
                end
            end
        end
    end
    HS.cache = setmetatable({}, { __mode = "v" })
    HS.sumCache = setmetatable({}, { __mode = "v" })
    Bump()
    return n
end

-- compact the plain records of a list in place; each copy is checked against its original
local function CompactList(list, kind)
    local n = 0
    for i = 1, #list do
        local r = list[i]
        if type(r) == "table" and getmetatable(r) == nil then
            local c = Compact(r, kind)
            if DeepEq(Expand(c, kind), r) then list[i] = c; n = n + 1
            else HS.stats.verifyFail = HS.stats.verifyFail + 1 end
        elseif type(r) == "table" and kind == "enc" and getmetatable(r) == META.enc then
            -- children appended this session (attackers list rebuilt as plain tables)
            for _, f in ipairs({ "deaths", "attackers" }) do
                local sub = rawget(r, HS.F.enc[f])
                if type(sub) == "table" then
                    local sk = f == "deaths" and "death" or "att"
                    for j = 1, #sub do
                        local x = sub[j]
                        if type(x) == "table" and getmetatable(x) == nil then
                            local c = Compact(x, sk)
                            if DeepEq(Expand(c, sk), x) then sub[j] = c end
                        end
                    end
                end
            end
        end
    end
    return n
end
HS.CompactList = CompactList

-- move encounters older than the cutoff into their months (verified per month)
local function PackCold(db, now)
    local list = db.gankEncounters
    if type(list) ~= "table" then return 0 end
    local cutoff = (now or time()) - HS.COLD_DAYS * 86400
    local byMonth, order = {}, {}
    for i = 1, #list do
        local e = list[i]
        local t = type(e) == "table" and getmetatable(e) == META.enc and tonumber(e.time)
        if t and t < cutoff and e.id ~= nil and MonthKey(t) then
            local mk = MonthKey(t)
            if not byMonth[mk] then byMonth[mk] = {}; order[#order + 1] = mk end
            local b = byMonth[mk]
            b[#b + 1] = i
        end
    end
    if #order == 0 then return 0 end
    if type(db.historyCold) ~= "table" then db.historyCold = {} end
    local cold = db.historyCold
    local moved = {}
    local count = 0
    for _, mk in ipairs(order) do
        local existing = cold[mk] and UnpackMonth(mk, cold)
        if cold[mk] and not existing then
            -- unreadable month: leave these encounters hot, never overwrite stored data
        else
            local merged = {}
            for _, i in ipairs(byMonth[mk]) do merged[#merged + 1] = list[i] end
            for _, e in ipairs(existing or {}) do merged[#merged + 1] = e end
            table.sort(merged, function(a, b)
                local ta, tb = tonumber(a.time) or 0, tonumber(b.time) or 0
                if ta ~= tb then return ta > tb end
                return (tonumber(a.id) or 0) > (tonumber(b.id) or 0)
            end)
            local ok = PackMonth(mk, merged, cold)
            if ok then
                for _, i in ipairs(byMonth[mk]) do moved[i] = true; count = count + 1 end
            end
        end
    end
    if count > 0 then
        local j = 0
        local n = #list
        for i = 1, n do
            local e = list[i]
            list[i] = nil
            if not moved[i] then j = j + 1; list[j] = e end
        end
        for i = j + 1, n do list[i] = nil end
    end
    return count
end
HS.PackCold = PackCold

-- Whole-DB compaction. First run (historyVersion ~= 1): safety copy, build,
-- verify against the originals, commit. Later runs: compact this session's
-- plain records and pack newly cold months (each step verified).
function PD.HistoryCompactDB(db, now)
    db = db or PD.db
    if type(db) ~= "table" then return nil, "no db" end
    now = now or time()
    BindNames(db)
    db.gankEncounters = type(db.gankEncounters) == "table" and db.gankEncounters or {}
    db.pvpKillLog = type(db.pvpKillLog) == "table" and db.pvpKillLog or {}
    local report = { migrated = false, compacted = 0, packed = 0 }
    if db.historyVersion ~= HS.VERSION then
        -- 1. safety copy of the originals (verified readable)
        local orig = { enc = {}, kills = {}, ally = {} }
        for i, e in ipairs(db.gankEncounters) do orig.enc[i] = Expand(e, "enc") end
        for i, k in ipairs(db.pvpKillLog) do orig.kills[i] = Expand(k, "kill") end
        for i, k in ipairs(db.allyKillLog or {}) do orig.ally[i] = Expand(k, "kill") end
        local okS, backup = pcall(HS.Serialize, orig)
        if not okS then return nil, "backup failed: " .. tostring(backup) end
        local check = HS.Deserialize(backup)
        if not DeepEq(check, orig) then HS.stats.verifyFail = HS.stats.verifyFail + 1 return nil, "backup did not verify" end
        -- 2. build in new lists
        local idsBefore = #HS.names
        local encs, kills, ally = {}, {}, {}
        for i, e in ipairs(db.gankEncounters) do encs[i] = Compact(e, "enc") end
        for i, k in ipairs(db.pvpKillLog) do kills[i] = Compact(k, "kill") end
        for i, k in ipairs(db.allyKillLog or {}) do ally[i] = Compact(k, "kill") end
        local tmp = { gankEncounters = encs, historyCold = {} }
        for k, v in pairs(type(db.historyCold) == "table" and db.historyCold or {}) do tmp.historyCold[k] = v end
        local savedDB = PD.db
        PD.db = tmp
        local okP, packed = pcall(PackCold, tmp, now)
        -- 3. verify: every original encounter / kill is found again, field for field
        local good = okP
        if good then
            local buckets, total = {}, 0
            PD.HistoryEachEncounter(function(e)
                local x = Expand(e, "enc")
                local s = tostring(x.id) .. ":" .. tostring(x.time)
                local b = buckets[s]
                if not b then b = {}; buckets[s] = b end
                b[#b + 1] = x
                total = total + 1
            end)
            if total ~= #orig.enc then good = false end
            for _, e in ipairs(orig.enc) do
                if not good then break end
                local b = buckets[tostring(e.id) .. ":" .. tostring(e.time)]
                local hit = false
                for j = 1, b and #b or 0 do
                    if b[j] and DeepEq(b[j], e) then b[j] = false; hit = true break end
                end
                if not hit then good = false end
            end
            if #kills ~= #orig.kills or #ally ~= #orig.ally then good = false end
            for i, k in ipairs(orig.kills) do if good and not DeepEq(Expand(kills[i], "kill"), k) then good = false end end
            for i, k in ipairs(orig.ally) do if good and not DeepEq(Expand(ally[i], "kill"), k) then good = false end end
        end
        PD.db = savedDB
        HS.cache = setmetatable({}, { __mode = "v" })
        HS.sumCache = setmetatable({}, { __mode = "v" })
        if not good then
            for i = #HS.names, idsBefore + 1, -1 do HS.ids[HS.names[i]] = nil; HS.names[i] = nil end
            HS.stats.verifyFail = HS.stats.verifyFail + 1
            HS.lastError = okP and "verification mismatch" or tostring(packed)
            return nil, "migration did not verify; saved data left unchanged"
        end
        -- 4. commit (same list tables, refilled in place)
        local function Refill(list, from)
            local n = #list
            for i = 1, #from do list[i] = from[i] end
            for i = #from + 1, n do list[i] = nil end
        end
        Refill(db.gankEncounters, tmp.gankEncounters)
        Refill(db.pvpKillLog, kills)
        if db.allyKillLog then Refill(db.allyKillLog, ally) end
        db.historyCold = tmp.historyCold
        db.historyBackup = { at = now, version = HS.VERSION, data = backup,
            encounters = #orig.enc, kills = #orig.kills, ally = #orig.ally, verified = false }
        db.historyVersion = HS.VERSION
        report.migrated = true
        report.compacted = #encs + #kills + #ally
        report.packed = packed or 0
        HS.stats.migrations = HS.stats.migrations + 1
        Bump()
        return report
    end
    -- later logins / logout
    report.compacted = CompactList(db.gankEncounters, "enc") + CompactList(db.pvpKillLog, "kill")
        + (type(db.allyKillLog) == "table" and CompactList(db.allyKillLog, "kill") or 0)
    local savedDB = PD.db
    PD.db = db
    local okP, packed = pcall(PackCold, db, now)
    PD.db = savedDB
    report.packed = okP and packed or 0
    if not okP then HS.lastError = tostring(packed) end
    if report.compacted > 0 or report.packed > 0 then Bump() end
    return report
end

-- A later login: every record of the safety copy must be found again before it is dropped.
function PD.HistoryVerifyBackup(db)
    db = db or PD.db
    local b = type(db) == "table" and db.historyBackup
    if type(b) ~= "table" then return true, "none" end
    local orig = HS.Deserialize(b.data)
    if type(orig) ~= "table" then return false, "backup unreadable (kept)" end
    local saved = PD.db
    PD.db = db
    local have = {}
    PD.HistoryEachEncounter(function(e) have[SigEnc(e)] = (have[SigEnc(e)] or 0) + 1 end)
    PD.db = saved
    local need = {}
    for _, e in ipairs(orig.enc or {}) do
        local s = "E" .. tostring(e.id)
        need[s] = (need[s] or 0) + 1
    end
    for s, n in pairs(need) do if (have[s] or 0) < n then return false, "encounter " .. s .. " missing (backup kept)" end end
    local function KillSet(list)
        local t = {}
        for _, k in ipairs(list or {}) do local s = SigKill(k); t[s] = (t[s] or 0) + 1 end
        return t
    end
    for _, pair in ipairs({ { orig.kills, db.pvpKillLog }, { orig.ally, db.allyKillLog } }) do
        local cur = KillSet(pair[2])
        for s, n in pairs(KillSet(pair[1])) do if (cur[s] or 0) < n then return false, "kill missing (backup kept)" end end
    end
    db.historyBackup = nil
    return true, "verified and removed"
end

function PD.HistoryRestoreBackup(db)
    db = db or PD.db
    local b = type(db) == "table" and db.historyBackup
    if type(b) ~= "table" then return false, "no backup" end
    local orig = HS.Deserialize(b.data)
    if type(orig) ~= "table" then return false, "backup unreadable" end
    -- keep anything newer than the copy: compare by signature
    local saved = PD.db
    PD.db = db
    local cur = {}
    PD.HistoryEachEncounter(function(e) cur[#cur + 1] = Expand(e, "enc") end)
    PD.db = saved
    local have = {}
    for _, e in ipairs(orig.enc) do have["E" .. tostring(e.id)] = true end
    local list = {}
    for _, e in ipairs(cur) do if not have["E" .. tostring(e.id)] then list[#list + 1] = e end end
    for _, e in ipairs(orig.enc) do list[#list + 1] = e end
    table.sort(list, function(a, c) return (tonumber(a.time) or 0) > (tonumber(c.time) or 0) end)
    db.gankEncounters = list
    db.historyCold = {}
    local kh = {}
    for _, k in ipairs(orig.kills) do kh[SigKill(k)] = true end
    local kills = {}
    for _, k in ipairs(db.pvpKillLog or {}) do local x = Expand(k, "kill"); if not kh[SigKill(x)] then kills[#kills + 1] = x end end
    for _, k in ipairs(orig.kills) do kills[#kills + 1] = k end
    table.sort(kills, function(a, c) return (tonumber(a.time) or 0) > (tonumber(c.time) or 0) end)
    db.pvpKillLog = kills
    db.historyVersion = nil
    Bump()
    return true, #list .. " encounters, " .. #kills .. " kills restored as plain records"
end

----------------------------------------------------------------------
-- /pd db stats: counts, estimated size, integrity scan (repairs safe issues, deletes nothing)
----------------------------------------------------------------------
local function SizeOf(v)
    local ok, s = pcall(HS.Serialize, v)
    return ok and #s or 0
end

function PD.HistoryIntegrity(repair)
    local db = PD.db
    local r = { issues = {}, repaired = {} }
    if type(db) ~= "table" then r.issues[1] = "no saved data" return r end
    local function Issue(s) r.issues[#r.issues + 1] = s end
    local function Fixed(s) r.repaired[#r.repaired + 1] = s end
    BindNames(db)
    local nNames = #HS.names
    local function CheckIds(t, kind, where)
        local mt = META[kind]
        for i, f in ipairs(mt.fields) do
            local v = rawget(t, i)
            if INTERN[f] and type(v) == "number" and (v < 1 or v > nNames or v ~= math.floor(v)) then
                Issue(where .. ": " .. f .. " refers to unknown name id " .. tostring(v) .. " (kept)")
            end
        end
    end
    -- kills
    for _, lf in ipairs({ "pvpKillLog", "allyKillLog" }) do
        for i, k in ipairs(db[lf] or {}) do
            if type(k) ~= "table" then Issue(lf .. "[" .. i .. "] is not a record (kept)")
            else
                if getmetatable(k) == nil and rawget(k, 1) ~= nil then
                    if repair then Attach(k, "kill"); Fixed(lf .. "[" .. i .. "] re-attached") else Issue(lf .. "[" .. i .. "] compact record without its reader") end
                end
                if getmetatable(k) == META.kill then CheckIds(k, "kill", lf .. "[" .. i .. "]") end
            end
        end
    end
    -- encounters (hot)
    local seen, maxId = {}, tonumber(db.gankEncounterSeq) or 0
    local hiId = 0
    local function CheckEnc(e, where, mutable)
        if type(e) ~= "table" then Issue(where .. " is not a record (kept)") return false end
        local changed = false
        if getmetatable(e) == nil and rawget(e, 1) ~= nil then
            if repair and mutable then Attach(e, "enc"); Fixed(where .. " re-attached") else Issue(where .. " compact record without its reader") end
        end
        if getmetatable(e) == META.enc then CheckIds(e, "enc", where) end
        local id = tonumber(e.id)
        if not id then
            if repair and mutable then
                db.gankEncounterSeq = (tonumber(db.gankEncounterSeq) or 0) + 1
                e.id = db.gankEncounterSeq
                Fixed(where .. " had no id: gave it " .. e.id); changed = true
            else Issue(where .. " has no id") end
        else
            if seen[id] then Issue("encounter id " .. id .. " is used twice (kept both)") end
            seen[id] = true
            if id > hiId then hiId = id end
        end
        if type(e.deaths) == "table" and e.deathCount ~= nil and tonumber(e.deathCount) ~= #e.deaths and #e.deaths > 0 then
            if repair and mutable then e.deathCount = #e.deaths; Fixed(where .. " death count corrected to " .. #e.deaths); changed = true
            else Issue(where .. " death count " .. tostring(e.deathCount) .. " but " .. #e.deaths .. " deaths listed") end
        end
        if e.attackers ~= nil and type(e.attackers) ~= "table" then Issue(where .. " attackers field is not a list (kept)") end
        return changed
    end
    for i, e in ipairs(db.gankEncounters or {}) do CheckEnc(e, "encounter #" .. i, true) end
    -- cold months
    local cold = type(db.historyCold) == "table" and db.historyCold or {}
    for _, key in ipairs(Months(cold)) do
        local m = cold[key]
        if type(m) ~= "table" or type(m.data) ~= "string" then Issue("cold month " .. key .. " has no data (kept)")
        else
            HS.cache[key] = nil
            local list = UnpackMonth(key, cold)
            if not list then Issue("cold month " .. key .. " cannot be read: " .. tostring(HS.badMonths and HS.badMonths[key]) .. " (kept as is)")
            else
                local changed = false
                for j, e in ipairs(list) do if CheckEnc(e, key .. " #" .. j, true) then changed = true end end
                if tonumber(m.n) ~= #list then
                    if repair then m.n = #list; Fixed("cold month " .. key .. " count corrected to " .. #list) else Issue("cold month " .. key .. " count is wrong") end
                end
                if changed and repair then PackMonth(key, list, cold) end
            end
        end
    end
    if hiId > maxId then
        if repair then db.gankEncounterSeq = hiId; Fixed("encounter counter raised to " .. hiId) else Issue("encounter counter " .. maxId .. " is below the highest id " .. hiId) end
    end
    if type(db.historyBackup) == "table" then
        r.backup = "pre-migration copy kept (" .. tostring(db.historyBackup.encounters) .. " encounters, "
            .. tostring(db.historyBackup.kills) .. " kills) until a later login confirms every record"
    end
    if repair and #r.repaired > 0 then Bump() end
    return r
end

function PD.HistoryStats(withSize)
    local db = PD.db or {}
    local total, hot, cold = PD.HistoryEncounterCount()
    local months = 0
    for _ in pairs(type(db.historyCold) == "table" and db.historyCold or {}) do months = months + 1 end
    local s = {
        players = PD.PerfCount and PD.PerfCount(db.pvpRecord) or 0,
        encounters = total, hot = hot, cold = cold, months = months,
        kills = type(db.pvpKillLog) == "table" and #db.pvpKillLog or 0,
        allyKills = type(db.allyKillLog) == "table" and #db.allyKillLog or 0,
        deaths = type(db.deathLog) == "table" and #db.deathLog or 0,
        kos = PD.PerfCount and PD.PerfCount(db.kos) or 0,
        names = type(db.historyIds) == "table" and #db.historyIds or 0,
        version = db.historyVersion,
    }
    if withSize then
        s.bytes = {}
        local tot = 0
        for _, k in ipairs({ "pvpRecord", "gankEncounters", "historyCold", "pvpKillLog", "allyKillLog", "deathLog", "kos", "historyIds", "historyBackup", "gearData" }) do
            local n = db[k] ~= nil and SizeOf(db[k]) or 0
            s.bytes[k] = n
            tot = tot + n
        end
        s.bytes.total = SizeOf(db)
    end
    return s
end

local function KB(n) return strformat("%.1f KB", (n or 0) / 1024) end
function PD.HistoryDBStatsLines(repair)
    local lines = {}
    local s = PD.HistoryStats(true)
    lines[#lines + 1] = strformat("Saved data: %d players, %d gank encounters (%d recent, %d packed in %d months), %d kills, %d ally kills, %d deaths, %d KOS, %d interned names",
        s.players, s.encounters, s.hot, s.cold, s.months, s.kills, s.allyKills, s.deaths, s.kos, s.names)
    local b = s.bytes
    lines[#lines + 1] = "Estimated size: " .. KB(b.total) .. " (records " .. KB(b.pvpRecord) .. ", encounters " .. KB(b.gankEncounters)
        .. ", packed " .. KB(b.historyCold) .. ", kills " .. KB(b.pvpKillLog) .. ", deaths " .. KB(b.deathLog) .. ", names " .. KB(b.historyIds)
        .. (b.historyBackup > 0 and (", safety copy " .. KB(b.historyBackup)) or "") .. ")"
    local r = PD.HistoryIntegrity(repair ~= false)
    if #r.issues == 0 and #r.repaired == 0 then
        lines[#lines + 1] = "Integrity: OK (nothing to repair; nothing is ever deleted)"
    else
        lines[#lines + 1] = "Integrity: " .. #r.issues .. " issue(s) reported, " .. #r.repaired .. " repaired (nothing deleted)"
        for i = 1, math.min(8, #r.repaired) do lines[#lines + 1] = "  repaired: " .. r.repaired[i] end
        for i = 1, math.min(8, #r.issues) do lines[#lines + 1] = "  issue: " .. r.issues[i] end
        if #r.issues > 8 then lines[#lines + 1] = "  ... " .. (#r.issues - 8) .. " more" end
    end
    if r.backup then lines[#lines + 1] = "Safety copy: " .. r.backup end
    return lines, r, s
end

----------------------------------------------------------------------
-- Load / logout
----------------------------------------------------------------------
function PD.HistoryOnLoad()
    if not PD.db then return end
    if PD.GetSetting and PD.GetSetting("historyCompact") == false then return end
    if PD.db.historyVersion == HS.VERSION and type(PD.db.historyBackup) == "table" then
        local ok, why = PD.HistoryVerifyBackup(PD.db)
        HS.backupStatus = why
    end
    local rep, err = PD.HistoryCompactDB(PD.db, time())
    HS.lastLoad = rep or { error = err }
    if not rep and PD.RecordAddonError then PD.RecordAddonError("history-compact", tostring(err)) end
end
if PD.RegisterLoadHook then PD.RegisterLoadHook("history-store", PD.HistoryOnLoad) end

local ev = CreateFrame("Frame")
pcall(ev.RegisterEvent, ev, "PLAYER_LOGOUT")
ev:SetScript("OnEvent", function()
    if not PD.db or PD.db.historyVersion ~= HS.VERSION then return end
    if PD.GetSetting and PD.GetSetting("historyCompact") == false then return end
    pcall(CompactList, PD.db.gankEncounters or {}, "enc")
    pcall(CompactList, PD.db.pvpKillLog or {}, "kill")
    if PD.db.allyKillLog then pcall(CompactList, PD.db.allyKillLog, "kill") end
end)

PD.RegisterCommand("db", function(args, msg)
    local sub = args[2] or "stats"
    if sub == "stats" or sub == "check" then
        local lines = PD.HistoryDBStatsLines(true)
        for _, l in ipairs(lines) do PD.Reply(l) end
    elseif sub == "scan" then
        local lines = PD.HistoryDBStatsLines(false)
        for _, l in ipairs(lines) do PD.Reply(l) end
    else
        PD.Reply("Usage: /pd db stats  (counts, size, integrity scan + safe repairs)  |  /pd db scan  (report only)")
    end
end, { "  /pd db stats         - Saved-data counts, estimated size, integrity scan (safe repairs, never deletes)" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("HistoryStore.lua") end end
