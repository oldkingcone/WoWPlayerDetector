----------------------------------------------------------------------
-- PlayerDetector v4.3 - Gank encounter tracker
-- Builds an "attacker set" per gank encounter, with the time each enemy player
-- was first seen, and works out the initial ganker (the first enemy to engage you).
-- An encounter opens on the first hit and lasts at most 15 minutes; repeat deaths
-- and new attackers inside that window join the same encounter. It closes early
-- once you have been alive, out of combat and unhit for 60 s. Encounters with at
-- least one PvP death are saved to PlayerDetectorDB.gankEncounters.
--
-- What Forever gives an addon (COMBAT_LOG_EVENT_UNFILTERED is restricted and
-- has no payload, so there is no per-hit source information while alive):
--   * UNIT_COMBAT on "player": you were hit (amount/type), but NOT by whom.
--   * Unit scanning: an enemy player whose nameplate/target/focus is
--     targeting you (UnitIsUnit(unit.."target", "player")) while you take hits.
--   * UNIT_TARGET / NAME_PLATE_UNIT_ADDED: an enemy turning to target you
--     shortly before the first hit, or a stealthed opener's nameplate appearing.
--   * C_DeathRecap.GetRecapEvents() after death: source names + timestamps of
--     the last few hits (newest first). Authoritative for who hit you inside
--     its window; the earliest recap hit is the initial ganker unless we saw
--     an attacker before the recap window started.
-- Threat APIs are not used: enemy players have no threat table against you.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before GankTracker.lua!") end

local IsSecretValue = issecretvalue

-- v4.4.1: no encounter cap - gank encounters are kept forever (retention policy)
local ENCOUNTER_MAX = 15 * 60  -- an encounter (and its report) lasts at most 15 minutes from the first hit
local SAFE_IDLE = 60           -- alive, out of combat and unhit this long = safe; the encounter closes early
local CHECK_INTERVAL = 5
local PRE_TARGET_WINDOW = 6    -- enemy targeting you up to N s before the first hit counts
local ACTIVE_WINDOW = 8        -- seconds after a hit during which new targeters are attackers
local SCAN_THROTTLE = 0.2
local RECAP_TOLERANCE = 1.0    -- seconds

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function UsableString(v)
    return Usable(v) and type(v) == "string" and v ~= ""
end

local function ShortName(name)   -- v4.5.10: the full "First Last" without a realm suffix
    if not UsableString(name) then return nil end
    return (PD.SplitName and PD.SplitName(name)) or string.match(name, "^[^-]+") or name
end

local function Canonical(guid)
    if not UsableString(guid) or not string.upper(guid):match("^PLAYER%-") then return nil end
    return (PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid))
        or (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or string.upper(guid)
end

local function NameKey(name)
    return "NAME:" .. string.upper(ShortName(name) or name)
end

local function SafeCall(fn, ...)
    if not fn then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c, d
end

PD.gank = PD.gank or {
    current = nil,      -- live encounter (not saved until it ends in a death)
    preTargets = {},    -- [key] = { at, name, guid, unitInfo } enemies targeting you before the first hit
    deathAt = nil,      -- GetTime() at PLAYER_DEAD
    deathPos = nil,     -- { mapID, x, y } at PLAYER_DEAD
}
local G = PD.gank

----------------------------------------------------------------------
-- Player map position (uiMapID + normalized 0-1 x/y). x/y are nil in
-- instances or wherever C_Map.GetPlayerMapPosition returns nil.
----------------------------------------------------------------------
function PD.GetPlayerMapLocation()
    local loc = {
        zone = SafeCall(GetZoneText) or SafeCall(GetRealZoneText),
        subzone = SafeCall(GetSubZoneText),
    }
    if not UsableString(loc.zone) then loc.zone = "Unknown" end
    if not UsableString(loc.subzone) then loc.subzone = nil end
    if not (C_Map and C_Map.GetBestMapForUnit) then return loc end
    local mapID = SafeCall(C_Map.GetBestMapForUnit, "player")
    if not Usable(mapID) or type(mapID) ~= "number" then return loc end
    loc.mapID = mapID
    if C_Map.GetPlayerMapPosition then
        local pos = SafeCall(C_Map.GetPlayerMapPosition, mapID, "player")
        if pos and pos.GetXY then
            local x, y = SafeCall(pos.GetXY, pos)
            if Usable(x) and Usable(y) and type(x) == "number" and type(y) == "number" and x > 0 and y > 0 and x < 1 and y < 1 then
                loc.x = math.floor(x * 10000 + 0.5) / 10000
                loc.y = math.floor(y * 10000 + 0.5) / 10000
            end
        end
    end
    return loc
end

----------------------------------------------------------------------
-- Live encounter
----------------------------------------------------------------------
local function NewEncounter()
    local loc = PD.GetPlayerMapLocation()
    return {
        startEpoch = time(),
        startAt = GetTime(),
        lastHitAt = GetTime(),
        hits = 0,
        attackers = {},   -- [key] = attacker
        start = loc,
    }
end

local function UnitSnapshot(unit)
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return nil end
    if PD.IsEligibleKiller then
        if not PD.IsEligibleKiller(unit) then return nil end
    elseif not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then
        return nil
    end
    local name, realm = UnitName(unit)
    if not UsableString(name) then return nil end
    local guid = UnitGUID(unit)
    if not UsableString(guid) then guid = nil end   -- UnitGUID is PvP-restricted for addons
    local snap = {
        name = name,
        realm = UsableString(realm) and realm or nil,
        guid = Canonical(guid),
        key = Canonical(guid) or NameKey(name),
    }
    local classFile = SafeCall(UnitClassBase, unit)
    if UsableString(classFile) then snap.class = classFile end
    local level = SafeCall(UnitLevel, unit)
    if Usable(level) and type(level) == "number" and level > 0 then snap.level = level end
    local _, engRace = SafeCall(UnitRace, unit)
    if UsableString(engRace) then snap.race = engRace end
    local guild = SafeCall(GetGuildInfo, unit)
    if UsableString(guild) then snap.guild = guild end
    return snap
end

local function IsTargetingPlayer(unit)
    local target = unit .. "target"
    if not UnitExists(target) then return false end
    local ok, same = pcall(UnitIsUnit, target, "player")
    return ok and Usable(same) and same == true
end

local function AddAttacker(enc, snap, at, source)
    local a = enc.attackers[snap.key]
    if not a and snap.guid == nil then
        -- Merge a name-only sighting into a GUID entry with the same name.
        for _, other in pairs(enc.attackers) do
            if ShortName(other.name) and PD.NamesMatch(other.name, snap.name) then
                a = other
                break
            end
        end
    end
    if not a then
        a = { key = snap.key, name = snap.name, sources = {} }
        enc.attackers[snap.key] = a
        if PD.ReplayNote and enc == G.current then PD.ReplayNote("A", snap.name) end   -- v4.7.0 fight replay
    end
    for _, f in ipairs({ "realm", "guid", "class", "level", "race", "guild" }) do
        if snap[f] ~= nil then a[f] = snap[f] end
    end
    if snap.guid and a.key ~= snap.guid then
        enc.attackers[a.key] = nil
        a.key = snap.guid
        enc.attackers[a.key] = a
    end
    if not a.firstAt or at < a.firstAt then
        a.firstAt = at
        a.firstEpoch = time() - math.floor(GetTime() - at + 0.5)
    end
    a.lastAt = math.max(a.lastAt or at, at)
    a.sources[source] = true
    -- Keep guild/level/race on the long-term record when we learn them.
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(a.name, a.guid)
    if rec then
        if a.guild then rec.guild = a.guild end
        if a.race then rec.race = rec.race or a.race end
    end
    return a
end

local function InActiveFight()
    return G.current and (GetTime() - (G.current.lastHitAt or 0)) <= ACTIVE_WINDOW
end

local function NoteUnit(unit, source)
    if not IsTargetingPlayer(unit) then return end
    local snap = UnitSnapshot(unit)
    if not snap then return end
    local now = GetTime()
    if InActiveFight() then
        AddAttacker(G.current, snap, now, source)
    else
        local p = G.preTargets[snap.key]
        if not p or (now - p.at) > PRE_TARGET_WINDOW then
            G.preTargets[snap.key] = { at = now, snap = snap }
        end
    end
end

local function IsPlateToken(unit)
    return UsableString(unit) and unit:match("^nameplate%d+$") ~= nil
end

local lastScan = 0
local function ScanAll(source)
    local now = GetTime()
    if (now - lastScan) < SCAN_THROTTLE then return end
    lastScan = now
    pcall(NoteUnit, "target", "target")
    pcall(NoteUnit, "focus", "focus")
    pcall(NoteUnit, "mouseover", "mouseover")
    local PS = PD.plates   -- v4.7.0: live plates only
    if PS then
        for k = 1, PS.n do
            local unit = PS.list[k]
            if UnitExists(unit) then pcall(NoteUnit, unit, source or "nameplate") end
        end
    else
        for i = 1, 40 do
            local unit = "nameplate" .. i
            if UnitExists(unit) then pcall(NoteUnit, unit, source or "nameplate") end
        end
    end
end
PD.GankScanAll = ScanAll

local CheckEncounter   -- forward

local function IsExpired(enc)
    return enc and (GetTime() - enc.startAt) >= ENCOUNTER_MAX
end

-- Close the live encounter: after 15 minutes, or once you are safely out of combat.
local function CloseEncounter(reason)
    local enc = G.current
    if not enc then return end
    G.current = nil
    if enc.saved then
        if PD.ReplayEncode and enc.timeline then   -- v4.7.0: the timeline up to "safe" / expiry
            enc.timeline[#enc.timeline + 1] = { t = GetTime(), k = "S" }
            local okR, tl = pcall(PD.ReplayEncode, enc)
            if okR and tl then enc.saved.tl = tl end
        end
        enc.saved.closedAt = time()
        enc.saved.closeReason = reason
        if PD.OnGankEncounterClosed then
            local ok, err = pcall(PD.OnGankEncounterClosed, enc.saved, reason)
            if not ok and PD.RecordAddonError then PD.RecordAddonError("gank-close", err) end
        end
    end
    -- An encounter without a death is discarded (only ganks that killed you are saved).
end
PD.CloseGankEncounter = CloseEncounter

local function OpenEncounter()
    if G.current and IsExpired(G.current) then CloseEncounter("expired") end
    if G.current then return G.current end
    local enc = NewEncounter()
    G.current = enc
    if PD.ReplayOpen then pcall(PD.ReplayOpen, enc) end   -- v4.7.0: lead-up events
    C_Timer.After(CHECK_INTERVAL, CheckEncounter)
    return enc
end

CheckEncounter = function()
    local enc = G.current
    if not enc then return end
    local now = GetTime()
    if IsExpired(enc) then
        CloseEncounter("expired")
        return
    end
    if SafeCall(UnitIsDeadOrGhost, "player") == true then
        enc.lastUnsafeAt = now           -- dead/ghost/corpse run is never "safe"
    elseif SafeCall(UnitAffectingCombat, "player") ~= true
        and (now - math.max(enc.lastHitAt or 0, enc.lastUnsafeAt or 0)) >= SAFE_IDLE then
        CloseEncounter("safe")
        return
    end
    C_Timer.After(CHECK_INTERVAL, CheckEncounter)
end
PD.GankCheckEncounter = CheckEncounter

local function OnHit()
    if SafeCall(UnitIsDeadOrGhost, "player") == true then return end
    local enc = OpenEncounter()
    local now = GetTime()
    -- Enemies that turned to target you just before this hit (first hit, or a
    -- new attacker joining after you resurrected).
    for key, p in pairs(G.preTargets) do
        if (now - p.at) <= PRE_TARGET_WINDOW then
            AddAttacker(enc, p.snap, p.at, "pre-target")
        end
        G.preTargets[key] = nil
    end
    enc.lastHitAt = now
    enc.hits = enc.hits + 1
    if PD.ReplayNote then
        local hp, mx = SafeCall(UnitHealth, "player"), SafeCall(UnitHealthMax, "player")
        local pct = nil
        if Usable(hp) and Usable(mx) and type(hp) == "number" and type(mx) == "number" and mx > 0 then pct = math.floor(hp * 100 / mx + 0.5) end
        PD.ReplayNote("H", nil, pct)
    end
    lastScan = 0
    ScanAll("nameplate")
end

----------------------------------------------------------------------
-- Saved encounters
----------------------------------------------------------------------
local function EncounterTable()
    if not PD.db then return nil end
    PD.db.gankEncounters = PD.db.gankEncounters or {}
    return PD.db.gankEncounters
end

local function NextEncounterID()
    PD.db.gankEncounterSeq = (tonumber(PD.db.gankEncounterSeq) or 0) + 1
    return PD.db.gankEncounterSeq
end

local function SameAttacker(a, name, guid)
    local g = Canonical(guid)
    if g and a.guid then return a.guid == g end
    return UsableString(name) and UsableString(a.name) and PD.NamesMatch(a.name, name)
end

local function Store(rec)
    local list = EncounterTable()
    if not list then return end
    table.insert(list, 1, rec)   -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    if PD.history and PD.history.Bump then PD.history.Bump() end
end

local function SerializeAttackers(enc)
    local ordered = {}
    for _, a in pairs(enc.attackers) do ordered[#ordered + 1] = a end
    table.sort(ordered, function(x, y) return (x.firstAt or 0) < (y.firstAt or 0) end)
    local saved = {}
    for _, a in ipairs(ordered) do
        local srcs = {}
        for src in pairs(a.sources) do srcs[#srcs + 1] = src end
        table.sort(srcs)
        saved[#saved + 1] = {
            key = a.key, name = a.name, realm = a.realm, guid = a.guid,
            class = a.class, level = a.level, race = a.race, guild = a.guild,
            firstSeen = a.firstEpoch,
            offset = math.max(0, math.floor(((a.firstAt or enc.startAt) - enc.startAt) * 10 + 0.5) / 10),
            sources = table.concat(srcs, ","),
            initial = (a == enc.initial) or nil,
            killer = a.killer or nil,
            kills = a.kills,
        }
    end
    return saved
end

-- One encounter can hold several deaths (camping): every PvP death inside the
-- 15-minute window is added to it, and new attackers join its attacker set.
local function FinalizeOnDeath(entry, killerName, source)
    local deathAt = G.deathAt or GetTime()
    local deathPos = G.deathPos or PD.GetPlayerMapLocation()
    G.deathAt, G.deathPos = nil, nil
    if not entry then return end          -- NPC / unknown death: nothing to add
    if entry.kind and entry.kind ~= "pvp" then return end   -- v4.5.7: PvE / duel are not ganks
    local enc = G.current
    if enc and IsExpired(enc) then CloseEncounter("expired"); enc = nil end
    enc = enc or OpenEncounter()
    enc.lastUnsafeAt = GetTime()

    local recap = PD.attribution and PD.attribution.lastRecap
    local recapEarliest = nil
    if recap and recap.attackers and #recap.attackers > 0 then
        local maxTs = nil
        for _, a in ipairs(recap.attackers) do
            if a.lastTs and (not maxTs or a.lastTs > maxTs) then maxTs = a.lastTs end
        end
        for _, ra in ipairs(recap.attackers) do
            local at = deathAt
            if maxTs and ra.firstTs then at = deathAt - (maxTs - ra.firstTs) end
            local snap = { name = ra.name, guid = Canonical(ra.guid), key = Canonical(ra.guid) or NameKey(ra.name) }
            local seen = PD.FindSeenEnemyByName and PD.FindSeenEnemyByName(ra.name)
            if type(seen) == "table" then
                snap.class, snap.level, snap.race = seen.class, seen.level, seen.race
            end
            local a = AddAttacker(enc, snap, at, "deathrecap")
            a.recapHits = (a.recapHits or 0) + (ra.hits or 0)
            if recap.earliest == ra then recapEarliest = a end
        end
    end

    -- The killer is always part of the encounter.
    local killerAttacker = nil
    if UsableString(entry.killer) then
        for _, a in pairs(enc.attackers) do
            if SameAttacker(a, entry.killer, entry.guid) then killerAttacker = a break end
        end
        if not killerAttacker then
            killerAttacker = AddAttacker(enc, { name = entry.killer, guid = Canonical(entry.guid),
                key = Canonical(entry.guid) or NameKey(entry.killer), class = entry.killerClass }, deathAt, entry.attribution or "killer")
        end
        killerAttacker.killer = true
        killerAttacker.kills = (killerAttacker.kills or 0) + 1
    end

    -- Initial ganker (decided at the encounter's first death): earliest observed
    -- attacker vs the earliest Death Recap hit. The recap only keeps the last few
    -- hits, so an attacker we saw before its window started wins.
    if not enc.initial then
        local observed = nil
        for _, a in pairs(enc.attackers) do
            if (a.sources.nameplate or a.sources.target or a.sources.focus or a.sources.mouseover or a.sources["pre-target"])
                and (not observed or a.firstAt < observed.firstAt) then
                observed = a
            end
        end
        if recapEarliest and (not observed or recapEarliest.firstAt <= observed.firstAt + RECAP_TOLERANCE) then
            enc.initial, enc.initialSource = recapEarliest, "deathrecap"
        elseif observed then
            enc.initial, enc.initialSource = observed, "observed"
        else
            enc.initial, enc.initialSource = killerAttacker, "killer-only"
        end
    end

    local death = {
        time = entry.time or time(), zone = deathPos.zone or entry.zone, subzone = deathPos.subzone,
        mapID = deathPos.mapID or entry.mapID, x = deathPos.x, y = deathPos.y,
        killer = entry.killer, attribution = entry.attribution or source,
    }
    if death.x == nil and tonumber(entry.x) and tonumber(entry.x) > 0 and death.mapID == entry.mapID then
        death.x, death.y = entry.x, entry.y
    end

    if PD.ReplayNote then
        PD.ReplayNote("D")
        if UsableString(entry.killer) then PD.ReplayNote("K", entry.killer) end
    end
    local isNew = enc.saved == nil
    local rec = enc.saved
    if isNew then
        rec = {
            id = NextEncounterID(),
            time = death.time,                 -- first death
            startedAt = enc.startEpoch,
            zone = death.zone, subzone = death.subzone,
            mapID = death.mapID, x = death.x, y = death.y,
            startMapID = enc.start and enc.start.mapID, startX = enc.start and enc.start.x, startY = enc.start and enc.start.y,
            killer = entry.killer, killerGuid = Canonical(entry.guid),
            attribution = entry.attribution or source,
            outcome = "died",
            deaths = {},
        }
        enc.saved = rec
        Store(rec)
    end
    rec.deaths[#rec.deaths + 1] = death
    rec.deathCount = #rec.deaths
    rec.lastDeathAt = death.time
    rec.duration = math.max(0, math.floor(deathAt - enc.startAt + 0.5))
    rec.hits = enc.hits
    rec.initialName = enc.initial and enc.initial.name
    rec.initialKey = enc.initial and enc.initial.key
    rec.initialSource = enc.initialSource
    local before = rec.attackers and #rec.attackers or 0
    rec.attackers = SerializeAttackers(enc)
    local joined = #rec.attackers - before
    entry.gankEncounterId = rec.id
    if PD.ReplayEncode then local okR, tl = pcall(PD.ReplayEncode, enc); if okR and tl then rec.tl = tl end end
    entry.subzone = entry.subzone or death.subzone

    local others = {}
    for _, a in ipairs(rec.attackers) do
        if not a.initial then others[#others + 1] = a.name end
    end
    if isNew then
        PD.ChatImportant(PD.ColorText("Gank encounter:", 1, 0.5, 0.2) .. " " .. #rec.attackers .. " enem" .. (#rec.attackers == 1 and "y" or "ies")
            .. (rec.initialName and (" - first hit " .. rec.initialName .. " (" .. tostring(rec.initialSource) .. ")") or "")
            .. (#others > 0 and ("; also " .. table.concat(others, ", ")) or "") .. ". /pd gankers")
    else
        PD.ChatImportant(PD.ColorText("Gank encounter continues:", 1, 0.5, 0.2) .. " death " .. rec.deathCount .. ", "
            .. #rec.attackers .. " enem" .. (#rec.attackers == 1 and "y" or "ies") .. " so far"
            .. (joined > 0 and (" (" .. joined .. " new)") or "") .. ". Closes "
            .. math.max(0, math.ceil((ENCOUNTER_MAX - (GetTime() - enc.startAt)) / 60)) .. " min after it started.")
    end

    if PD.OnGankEncounterUpdated then
        local ok, err = pcall(PD.OnGankEncounterUpdated, rec, isNew, joined)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("gank-report", err) end
    end
    return rec
end
PD.FinalizeGankOnDeath = FinalizeOnDeath

PD.deathHandlers = PD.deathHandlers or {}
table.insert(PD.deathHandlers, 1, FinalizeOnDeath)   -- run first so other handlers can see entry.gankEncounterId

----------------------------------------------------------------------
-- Queries for the gankers dialog and tooltips
----------------------------------------------------------------------
local function AttackerMatches(a, name, guid)
    local g = Canonical(guid)
    if g and a.guid then return a.guid == g end
    if not UsableString(name) or not UsableString(a.name) then return false end
    return PD.NamesMatch(a.name, name)
end

function PD.GetEncountersFor(name, guid)
    if PD.HistoryEncountersFor then return PD.HistoryEncountersFor(name, guid) end   -- v4.7.0: hot + packed months
    local out = {}
    for _, e in ipairs((PD.db and PD.db.gankEncounters) or {}) do
        if not e.flagged then
            for _, a in ipairs(e.attackers or {}) do
                if AttackerMatches(a, name, guid) then
                    out[#out + 1] = { encounter = e, attacker = a }
                    break
                end
            end
        end
    end
    return out
end

function PD.CountEncountersFor(name, guid)
    if PD.HistoryCountEncountersFor then return PD.HistoryCountEncountersFor(name, guid) end
    return #PD.GetEncountersFor(name, guid)
end

-- One row per enemy who has been part of a saved gank encounter.
function PD.GetGankers(filter)
    if PD.HistoryGankers then return PD.HistoryGankers(filter) end   -- v4.7.0: hot + month summaries
    local byKey, list = {}, {}
    filter = UsableString(filter) and string.lower(filter) or nil
    for _, e in ipairs((PD.db and PD.db.gankEncounters) or {}) do
        if not e.flagged then
        for _, a in ipairs(e.attackers or {}) do
            local k = a.guid or NameKey(a.name or "?")
            local g = byKey[k]
            if not g and not a.guid then
                for _, other in ipairs(list) do
                    if AttackerMatches(other, a.name, nil) then g = other break end
                end
            end
            if not g then
                g = { key = k, name = a.name, guid = a.guid, class = a.class, encounters = 0, initial = 0, kills = 0, lastAt = 0 }
                byKey[k] = g
                list[#list + 1] = g
            end
            g.guid = g.guid or a.guid
            g.class = g.class or a.class
            g.encounters = g.encounters + 1
            if a.initial then g.initial = g.initial + 1 end
            if a.killer then g.kills = g.kills + 1 end
            if (e.time or 0) > g.lastAt then g.lastAt = e.time or 0 end
        end
        end
    end
    local out = {}
    for _, g in ipairs(list) do
        if not filter or string.find(string.lower(g.name or ""), filter, 1, true) then out[#out + 1] = g end
    end
    table.sort(out, function(x, y) return x.lastAt > y.lastAt end)
    return out
end

----------------------------------------------------------------------
-- Migration: older deaths (deathLog rows and per-player reasons) become
-- encounters so the dialog shows full history. Map IDs only exist where
-- the old death log stored them; others fall back to zone text + coords.
----------------------------------------------------------------------
function PD.MigrateGankEncounters()
    if not PD.db then return 0 end
    local list = EncounterTable()
    if PD.db.gankEncountersVersion == 1 then return 0 end
    local have = {}
    for _, e in ipairs(list) do have[tostring(e.time) .. ":" .. string.lower(tostring(e.killer))] = true end
    local added = 0
    local function Add(t, killer, guid, zone, mapID, x, y, names, source, class)
        if not t or not UsableString(killer) then return end
        local sig = tostring(t) .. ":" .. string.lower(killer)
        for d = -3, 3 do
            if have[tostring(t + d) .. ":" .. string.lower(killer)] then return end
        end
        have[sig] = true
        x, y = tonumber(x), tonumber(y)
        if x and x > 1 then x, y = x / 100, (y or 0) / 100 end   -- very old saves stored percent
        if not (x and y and x > 0 and y > 0 and x < 1 and y < 1) then x, y = nil, nil end
        mapID = tonumber(mapID)
        if not mapID and UsableString(zone) and PD.ResolveMapIDFromZoneName then
            mapID = PD.ResolveMapIDFromZoneName(zone)   -- zone name -> uiMapID (MapMarkers.lua codex)
        end
        local attackers = { { key = Canonical(guid) or NameKey(killer), name = killer, guid = Canonical(guid), class = class, killer = true, sources = "legacy" } }
        for _, n in ipairs(names or {}) do
            if UsableString(n) and not PD.NamesMatch(n, killer) then
                attackers[#attackers + 1] = { key = NameKey(n), name = n, sources = "legacy" }
            end
        end
        list[#list + 1] = {
            id = NextEncounterID(), time = t, zone = zone, mapID = mapID, x = x, y = y,
            killer = killer, killerGuid = Canonical(guid), attribution = source or "legacy",
            initialSource = "unknown", attackers = attackers, outcome = "died", legacy = true,
        }
        added = added + 1
    end
    for _, d in ipairs(PD.db.deathLog or {}) do
        if not d.gankEncounterId then
            Add(d.time, d.killer, d.guid, d.zone, d.mapID, d.x, d.y, d.attackerNames, d.attribution, d.killerClass)
        end
    end
    for key, r in pairs(PD.db.pvpRecord or {}) do
        if type(r) == "table" and type(r.reasons) == "table" then
            local name = r.name or r.lastSeenName or r.fullName
            local guid = string.upper(tostring(key)):match("^PLAYER%-") and key or nil
            for _, reason in ipairs(r.reasons) do
                if type(reason) == "table" and (reason.eventType or ""):match("you$") then
                    Add(reason.time, name, guid, reason.zone, reason.mapID, reason.x, reason.y, nil, "legacy", r.class)
                end
            end
        end
    end
    table.sort(list, function(a, b) return (a.time or 0) > (b.time or 0) end)
    -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    PD.db.gankEncountersVersion = 1
    return added
end

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("gank-encounters-v1", function()
        local n = PD.MigrateGankEncounters()
        if n > 0 then PD.Print("Gank history: imported " .. n .. " earlier deaths into /pd gankers.") end
    end)
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local frame = CreateFrame("Frame")
local function SafeRegister(event, unit)
    if unit then
        pcall(frame.RegisterUnitEvent, frame, event, unit)
    else
        pcall(frame.RegisterEvent, frame, event)
    end
end
SafeRegister("UNIT_COMBAT", "player")
SafeRegister("UNIT_TARGET")
SafeRegister("PLAYER_TARGET_CHANGED")
SafeRegister("NAME_PLATE_UNIT_ADDED")
SafeRegister("PLAYER_DEAD")

frame:SetScript("OnEvent", function(self, event, arg1, arg2)
    if event == "UNIT_COMBAT" then
        if arg1 == "player" and UsableString(arg2) and arg2 ~= "HEAL" and arg2 ~= "ENERGIZE" then
            OnHit()
        end
    elseif event == "UNIT_TARGET" then
        if IsPlateToken(arg1) or arg1 == "target" or arg1 == "focus" then
            pcall(NoteUnit, arg1, arg1 == "target" and "target" or (arg1 == "focus" and "focus" or "nameplate"))
        end
    elseif event == "PLAYER_TARGET_CHANGED" then
        pcall(NoteUnit, "target", "target")
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        if IsPlateToken(arg1) then
            pcall(NoteUnit, arg1, "nameplate")   -- e.g. a rogue's plate appearing after a stealth opener
        end
    elseif event == "PLAYER_DEAD" then
        G.deathAt = GetTime()
        G.deathPos = PD.GetPlayerMapLocation()
        if G.current then
            G.current.lastUnsafeAt = GetTime()
            lastScan = 0
            ScanAll("nameplate")
        end
    end
end)

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GankTracker.lua") end end
