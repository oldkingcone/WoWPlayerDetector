----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - fight replay
--
-- While a gank encounter is open, events are kept in order (enemy seen,
-- targeting you, attacker joined, hits with your health, stealth, deaths,
-- killer, your kills, safe again). The 20 s before the encounter opened
-- come from a small reused ring (32 slots, no allocation per event). When
-- the encounter is saved, the timeline is stored compactly on it as one
-- string in the "tl" field:  v1;<tenths>,<kind>,<name id>,<number>;...
-- (names are ids in the interned name table, so the string stays short).
--   /pd replay            the last encounter
--   /pd replay First Last the last encounter with that enemy
-- Encounters saved before 4.7.0 get a timeline rebuilt from what they hold
-- (attacker offsets, death times, killer).
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Replay.lua!") end

local RP = PD.replay or { ring = {}, head = 0, notes = 0, encoded = 0 }
PD.replay = RP
local RING = 32
for i = 1, RING do RP.ring[i] = RP.ring[i] or { t = -1e9 } end
local LEAD = 20              -- seconds of lead-up copied into a new encounter
local HIT_GAP = 1.0          -- at most one "hit" event per second ...
local HIT_STEP = 0.10        -- ... and only for a 10% health change

PD.REPLAY_KINDS = {
    E = "spotted", T = "is targeting you", A = "joined the attack", H = "hit you", X = "used stealth",
    D = "you died", K = "killed you", V = "you killed", Y = "was killed by your group", R = "you revived", S = "fight over", F = "opened the fight",
}

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end

-- one event: kind letter, optional name, optional number (health %, count ...)
function PD.ReplayNote(kind, name, num)
    if PD.GetSetting and PD.GetSetting("fightReplay") == false then return end
    if not Usable(name) or type(name) ~= "string" then name = nil end
    if not Usable(num) or type(num) ~= "number" then num = nil end
    local now = GetTime()
    RP.notes = RP.notes + 1
    local G = PD.gank
    local enc = G and G.current
    if enc then
        if kind == "H" then
            local last = enc._lastHit
            if last and now - last.t < HIT_GAP and (not num or not last.n or math.abs(num - last.n) < HIT_STEP * 100) then return end
        end
        local tl = enc.timeline
        if not tl then tl = {}; enc.timeline = tl end
        local ev = { t = now, k = kind, name = name, n = num }
        tl[#tl + 1] = ev
        if kind == "H" then enc._lastHit = ev end
        return
    end
    -- lead-up ring (reused slots)
    if kind == "H" then return end
    RP.head = RP.head % RING + 1
    local r = RP.ring[RP.head]
    r.t, r.k, r.name, r.n = now, kind, name, num
end

-- called by GankTracker when an encounter opens: copy the lead-up in
function PD.ReplayOpen(enc)
    if not enc or enc.timeline then return end
    local tl = {}
    local now = GetTime()
    for i = 1, RING do
        local r = RP.ring[(RP.head + i - 1) % RING + 1]
        if r.t and now - r.t <= LEAD and r.k then tl[#tl + 1] = { t = r.t, k = r.k, name = r.name, n = r.n } end
    end
    table.sort(tl, function(a, b) return a.t < b.t end)
    enc.timeline = tl
end

-- live encounter timeline -> compact string (times relative to the encounter start)
function PD.ReplayEncode(enc)
    if type(enc) ~= "table" or type(enc.timeline) ~= "table" or #enc.timeline == 0 then return nil end
    local start = enc.startAt or enc.timeline[1].t
    local HS = PD.history
    local parts = { "v1" }
    for _, ev in ipairs(enc.timeline) do
        local id = 0
        if ev.name then id = (HS and HS.Intern) and HS.Intern(ev.name) or 0 end
        parts[#parts + 1] = string.format("%d,%s,%d,%s", math.floor((ev.t - start) * 10 + 0.5), ev.k,
            id, ev.n and tostring(math.floor(ev.n + 0.5)) or "")
    end
    RP.encoded = RP.encoded + 1
    return table.concat(parts, ";")
end

-- stored string -> { {dt = seconds, k = kind, name = string|nil, n = number|nil}, ... }
function PD.ReplayDecode(s)
    if type(s) ~= "string" or s:sub(1, 3) ~= "v1;" then return nil end
    local out = {}
    local HS = PD.history
    for dt, k, id, n in s:gmatch("(%-?%d+),(%a),(%d+),(%-?%d*)") do
        id = tonumber(id)
        out[#out + 1] = { dt = tonumber(dt) / 10, k = k, name = (id and id > 0 and HS and HS.names[id]) or nil, n = tonumber(n) }
    end
    return out
end

local function When(t)
    if not t then return "?" end
    local ok, s = pcall(date, "%Y-%m-%d %H:%M:%S", t)
    return ok and s or tostring(t)
end

-- timeline for a saved encounter: the stored one, or rebuilt from its fields (older saves)
function PD.ReplayTimeline(e)
    if type(e) ~= "table" then return {}, false end
    local tl = PD.ReplayDecode(e.tl)
    if tl and #tl > 0 then return tl, true end
    tl = {}
    local start = tonumber(e.startedAt) or tonumber(e.time) or 0
    if type(e.attackers) == "table" then
        for _, a in ipairs(e.attackers) do
            if type(a) == "table" then
                local dt = tonumber(a.offset) or ((tonumber(a.firstSeen) and start > 0) and (a.firstSeen - start)) or 0
                tl[#tl + 1] = { dt = dt, k = a.initial and "F" or "A", name = a.name, src = a.sources }
            end
        end
    end
    if type(e.deaths) == "table" then
        for _, d in ipairs(e.deaths) do
            if type(d) == "table" then
                local dt = (tonumber(d.time) and start > 0) and (d.time - start) or tonumber(e.duration) or 0
                tl[#tl + 1] = { dt = dt, k = "D" }
                if d.killer then tl[#tl + 1] = { dt = dt, k = "K", name = d.killer } end
            end
        end
    elseif e.killer then
        tl[#tl + 1] = { dt = tonumber(e.duration) or 0, k = "K", name = e.killer }
    end
    table.sort(tl, function(a, b) return a.dt < b.dt end)
    return tl, false
end

function PD.ReplayLines(e)
    local lines = {}
    if type(e) ~= "table" then return lines end
    local tl, recorded = PD.ReplayTimeline(e)
    local nAtt = type(e.attackers) == "table" and #e.attackers or 0
    lines[1] = string.format("%s  %s%s - %d attacker%s, %d death%s%s", When(tonumber(e.startedAt) or e.time), tostring(e.zone or "?"),
        (type(e.subzone) == "string" and e.subzone ~= "") and (" (" .. e.subzone .. ")") or "",
        nAtt, nAtt == 1 and "" or "s", tonumber(e.deathCount) or (type(e.deaths) == "table" and #e.deaths) or 1,
        (tonumber(e.deathCount) or 1) == 1 and "" or "s",
        e.duration and (", " .. e.duration .. " s") or "")
    lines[2] = recorded and "Recorded timeline:" or "Timeline rebuilt from the saved encounter (recorded timelines start with 4.7.0):"
    for _, ev in ipairs(tl) do
        local what = PD.REPLAY_KINDS[ev.k] or ev.k
        local who = ev.name and (ev.name .. " ") or ""
        local extra = ""
        if ev.k == "H" and ev.n then extra = " (health " .. ev.n .. "%)" end
        if ev.k == "D" or ev.k == "V" or ev.k == "R" or ev.k == "S" then who = "" end
        if ev.k == "V" and ev.name then what = "you killed " .. ev.name end
        if ev.src and ev.src ~= "" then extra = extra .. " [" .. tostring(ev.src) .. "]" end
        lines[#lines + 1] = string.format("  %+7.1f s  %s%s%s", ev.dt, who, what, extra)
    end
    if #tl == 0 then lines[#lines + 1] = "  (no events stored for this encounter)" end
    return lines
end

-- the encounter to show: "last" / "" or an enemy name
function PD.ReplayFind(query)
    if type(query) ~= "string" or query == "" or query:lower() == "last" then
        local list = PD.db and PD.db.gankEncounters
        local best
        if PD.HistoryEachEncounter then
            PD.HistoryEachEncounter(function(e)
                if not best or (tonumber(e.time) or 0) > (tonumber(best.time) or 0) then best = e end
                return true   -- the newest is first in the recent list (or the newest month)
            end)
        elseif type(list) == "table" then best = list[1] end
        return best
    end
    local name = PD.CleanName and PD.CleanName(query) or query
    local _, key = nil, nil
    if PD.FindPvPRecord then _, key = PD.FindPvPRecord(name) end
    local found = PD.GetEncountersFor and PD.GetEncountersFor(name, key) or {}
    local best
    for _, r in ipairs(found) do
        if not best or (tonumber(r.encounter.time) or 0) > (tonumber(best.time) or 0) then best = r.encounter end
    end
    return best
end

----------------------------------------------------------------------
-- window (read-only, mouse wheel scrolls)
----------------------------------------------------------------------
local ROWS = 24
local frame
local function Fill()
    local f = frame
    local off = f.offset or 0
    local lines = f.lines or {}
    if off > math.max(0, #lines - ROWS) then off = math.max(0, #lines - ROWS); f.offset = off end
    for i = 1, ROWS do f.rows[i]:SetText(lines[off + i] or "") end
end
local function Make()
    local f = CreateFrame("Frame", "PDReplayFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(560, 440)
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
        Fill()
    end)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.title:SetPoint("TOP", f, "TOP", 0, -5)
    f.title:SetText("PlayerDetector - Fight replay")
    f.rows = {}
    for i = 1, ROWS do
        local r = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -32 - (i - 1) * 16)
        r:SetWidth(528)
        r:SetJustifyH("LEFT")
        f.rows[i] = r
    end
    f:Hide()
    PD.replayFrame = f
    return f
end

function PD.ReplayOpenWindow(query)
    local e = PD.ReplayFind(query)
    if not e then
        PD.Reply("Replay: no saved gank encounter" .. ((query and query ~= "" and query:lower() ~= "last") and (" with " .. query) or "") .. ".")
        return false
    end
    frame = frame or Make()
    frame.encounter = e
    frame.lines = PD.ReplayLines(e)
    frame.offset = 0
    Fill()
    frame:Show()
    return true
end

PD.RegisterCommand("replay", function(args, msg)
    PD.ReplayOpenWindow(PD.SlashRest(msg, 1))
end, { "  /pd replay [last|First Last] - Fight replay: the timeline of your last gank (or the last one with that enemy)" })

-- "E" (spotted): once a minute per enemy, from the enemy-seen handlers
local spottedAt = {}
local spottedN = 0
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = function(name, guid)
    if PD.GetSetting and PD.GetSetting("fightReplay") == false then return end
    if type(name) ~= "string" or not Usable(name) then return end
    local now = GetTime()
    local k = (type(guid) == "string" and Usable(guid)) and guid or name
    local last = spottedAt[k]
    if last and now - last < 60 then return end
    if not last then
        spottedN = spottedN + 1
        if spottedN > 256 then
            for kk, t in pairs(spottedAt) do if now - t >= 60 then spottedAt[kk] = nil; spottedN = spottedN - 1 end end
        end
    end
    spottedAt[k] = now
    PD.ReplayNote("E", name)
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Replay.lua") end end
