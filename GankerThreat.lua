----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - threat score per ganker (time decay)
--
-- score = sum over the gank encounters an enemy was part of of
--   1 (attacker) + 2 (opened the fight) + 3 per kill on you,
-- each weighted by 0.5 ^ (age / half-life). Half-life: Options
-- (threatHalfLifeDays, default 30 days). Recent encounters use their exact
-- time; packed months use the month summary (per-ganker counts + last time).
-- The table is built once and cached until the history changes (or after
-- 10 minutes, so the decay moves on). Flagged (friendly-killer) encounters
-- never count. Optional sort of the enemy cards and the KOS list by it.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before GankerThreat.lua!") end

local T = PD.gankerThreat or { gen = -1, at = 0, byGuid = {}, byName = {}, builds = 0 }
PD.gankerThreat = T
local W_ATTACKER, W_INITIAL, W_KILL = 1, 2, 3
T.W = { attacker = W_ATTACKER, initial = W_INITIAL, kill = W_KILL }

local function HalfLife()
    local d = tonumber(PD.GetSetting and PD.GetSetting("threatHalfLifeDays")) or 30
    if d < 1 then d = 1 elseif d > 365 then d = 365 end
    return d * 86400
end
local function NameKey(name)
    if type(name) ~= "string" then return nil end
    local b = PD.SplitName and PD.SplitName(name) or name
    return type(b) == "string" and string.lower(b) or nil
end
local function Decay(age, half)
    if age <= 0 then return 1 end
    return 0.5 ^ (age / half)
end

function PD.GankerThreatRebuild(now)
    now = now or time()
    local half = HalfLife()
    local byGuid, byName, display = {}, {}, {}
    local function Add(guid, name, v)
        if v <= 0 then return end
        if type(guid) == "string" then byGuid[guid] = (byGuid[guid] or 0) + v end
        local nk = NameKey(name)
        if nk then
            byName[nk] = (byName[nk] or 0) + v
            if not display[nk] then display[nk] = PD.SplitName and PD.SplitName(name) or name end
        end
    end
    for _, e in ipairs((PD.db and PD.db.gankEncounters) or {}) do
        if type(e) == "table" and not e.flagged and type(e.attackers) == "table" then
            local f = Decay(now - (tonumber(e.time) or now), half)
            for _, a in ipairs(e.attackers) do
                if type(a) == "table" then
                    Add(a.guid, a.name, f * (W_ATTACKER + (a.initial and W_INITIAL or 0) + (a.killer and W_KILL * (tonumber(a.kills) or 1) or 0)))
                end
            end
        end
    end
    local HS = PD.history
    if HS and HS.Months and HS.MonthSummary then
        for _, key in ipairs(HS.Months()) do
            local s = HS.MonthSummary(key)
            if s and type(s.rows) == "table" then
                for _, r in ipairs(s.rows) do
                    local f = Decay(now - (tonumber(r[8]) or now), half)
                    Add(r[3] or nil, r[2], f * (W_ATTACKER * (r[5] or 0) + W_INITIAL * (r[6] or 0) + W_KILL * (r[7] or 0)))
                end
            end
        end
    end
    T.byGuid, T.byName, T.display = byGuid, byName, display
    T.gen = HS and HS.gen or 0
    T.at = now
    T.builds = T.builds + 1
end

local function Fresh()
    local gen = PD.history and PD.history.gen or 0
    local now = time()
    if T.gen ~= gen or now - T.at > 600 or T.half ~= HalfLife() then
        T.half = HalfLife()
        PD.GankerThreatRebuild(now)
    end
end

-- threat score of one enemy (0 when never part of a gank), one decimal
function PD.GankerThreat(name, guid)
    Fresh()
    local g = type(guid) == "string" and (PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid) or guid) or nil
    local v = g and T.byGuid[g]
    if not v then
        local nk = NameKey(name)
        v = nk and T.byName[nk]
    end
    v = v or 0
    return math.floor(v * 10 + 0.5) / 10
end

function PD.GankerThreatTop(n)
    Fresh()
    local list = {}
    for k, v in pairs(T.byName) do list[#list + 1] = { name = (T.display and T.display[k]) or k, score = math.floor(v * 10 + 0.5) / 10 } end
    table.sort(list, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.name:lower() < b.name:lower() end)
    local out = {}
    for i = 1, math.min(n or 10, #list) do out[i] = list[i] end
    return out
end

-- KOS rows (entries): newest first, or by threat score when kosSortThreat is on
function PD.KOSSortRows(rows)
    if PD.GetSetting and PD.GetSetting("kosSortThreat") then
        local score = {}
        for _, e in ipairs(rows) do score[e] = (type(e) == "table" and PD.GankerThreat(e.name, e.guid)) or 0 end
        table.sort(rows, function(a, b)
            if score[a] ~= score[b] then return score[a] > score[b] end
            return (a.addedAt or 0) > (b.addedAt or 0)
        end)
    else
        table.sort(rows, function(a, b) return (a.addedAt or 0) > (b.addedAt or 0) end)
    end
    return rows
end

PD.RegisterCommand("threat", function(args, msg)
    local who = PD.SlashRest and PD.SlashRest(msg, 1)
    if who and who ~= "" then
        local name = PD.CleanName and PD.CleanName(who) or who
        local rec, key = PD.FindPvPRecord and PD.FindPvPRecord(name)
        PD.Reply(string.format("Threat score for %s: %.1f (half-life %d days)", name, PD.GankerThreat(name, key), HalfLife() / 86400))
        return
    end
    local top = PD.GankerThreatTop(10)
    if #top == 0 then PD.Reply("Threat scores: no gank history yet.") return end
    local parts = {}
    for i, r in ipairs(top) do parts[i] = r.name .. " " .. r.score end
    PD.Reply("Top threat (decays with a " .. (HalfLife() / 86400) .. "-day half-life): " .. table.concat(parts, ", "))
end, { "  /pd threat [First Last] - Ganker threat score (decays over time); no name: top 10" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GankerThreat.lua") end end
