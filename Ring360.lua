----------------------------------------------------------------------
-- PlayerDetector v4.7.5 - 360 detection ring
--
-- Before 4.7.5 "Enemy spotted" hung on NAME_PLATE_UNIT_ADDED, and the client
-- only gives a nameplate (and so a unit token) to units in front of the
-- camera. The ring merges every camera-independent source this client
-- really has into one pipeline: one pooled record per enemy, one alert per
-- enemy (shared with the nameplate alert throttle), a pointer on the radar
-- rim when a direction is known and "direction unknown" when it is not.
--
-- Sources (all checked against the Forever runtime export, build 70790):
--   plate      NAME_PLATE_UNIT_ADDED, on screen (the old path; recorded for
--              the last-known bearing, its own alert stays in Highlight.lua)
--   behind     a plate the client keeps behind the camera / off screen
--              (nameplateShowOffscreen: units in combat with you or your
--              group; nameplateTargetRadialPosition 2 puts those on the
--              screen edge; C_NamePlateManager.IsNamePlateUnitBehindCamera)
--   token      target, focus, mouseover, target's / focus target,
--              party / raid members' targets (no facing needed)
--   softenemy  the soft enemy target (PLAYER_SOFT_ENEMY_CHANGED)
--   arena      arena1-5 (ARENA_OPPONENT_UPDATE)
--   targeting  any of the above targeting you (target watch; its own
--              "TARGETED" alert, the ring adds the bearing)
--   group      PDSIGHT sightings from group members (map position)
--   chat       CHAT_MSG_SAY / YELL / EMOTE / TEXT_EMOTE of an enemy-faction
--              player (GUID -> class / race). No direction. Skipped while
--              the client marks the payload secret (chat lockdown).
-- Not possible on Forever: combat log payload (COMBAT_LOG_EVENT* carry
-- none, CombatLogGetCurrentEventInfo and C_CombatLogSecure readers are not
-- in the runtime), minimap blips (no API), asking the client for plates of
-- units out of view (C_NamePlate has no such call), world positions of
-- non-group units (UnitPosition returns nothing for them).
--
-- Direction, best first: UnitPosition (only group / own units in practice),
-- the plate's screen point (edge-clamped plates included), a group member's
-- map position, the last bearing seen within RING_LAST s, else unknown.
--
-- CVars (ring360 on and detectionRangeBoost on; out of combat only, queued
-- until PLAYER_REGEN_ENABLED; the user's values saved once in db.ringSaved
-- and put back by /pd ring off and /pd range default; what the client keeps
-- is read back into db.ringProbe like db.rangeProbe).
-- Zero per-frame garbage: pooled records and textures, static strings;
-- chat text is only built for an alert or a command.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Ring360.lua!") end

local RING_MAX = 32       -- pooled records
local RING_FADE = 8.0     -- s: a bearing is drawn, fading, this long after it was seen
local RING_LAST = 30.0    -- s: a bearing this recent is reused when a source has none
local RING_KEEP = 15.0    -- s: a record stays listed (pointer or "direction unknown") this long
local RING_PTRS = 8
local PI = math.pi
local ATAN2 = math.atan2 or function(y, x) return math.atan(y, x) end

local RG = PD.ring or { recs = {}, byKey = {}, ptrs = {}, src = {}, alerts = 0, deduped = 0, notes = 0,
                        active = 0, unknown = 0, chatSecret = 0, chatSkipped = 0, cvar = {}, drawn = 0 }
PD.ring = RG

RG.SOURCES = { "plate", "behind", "token", "softenemy", "arena", "targeting", "group", "chat" }
local SRC_LABEL = {
    plate = "nameplate on screen", behind = "nameplate behind the camera / off screen",
    token = "target, focus, mouseover, party/raid targets", softenemy = "soft enemy target",
    arena = "arena opponents", targeting = "enemy targeting you", group = "group sightings (PDSIGHT)",
    chat = "say / yell / emote nearby",
}
local VIA_TEXT = {
    plate = "nameplate", behind = "nameplate behind the camera", token = "seen via a target token",
    softenemy = "soft target", arena = "arena", targeting = "targeting you", group = "group sighting",
    chat = "heard nearby",
}
RG.SRC_LABEL, RG.VIA_TEXT = SRC_LABEL, VIA_TEXT
for _, k in ipairs(RG.SOURCES) do RG.src[k] = RG.src[k] or { hits = 0, last = nil } end

-- token -> source (static strings, no allocation)
local TOKEN_SRC = { softenemy = "softenemy" }
for i = 1, 5 do TOKEN_SRC["arena" .. i] = "arena" end

local RING_CVARS = {
    { name = "nameplateTargetRadialPosition", want = "2" },      -- off-screen in-combat plates on the screen edge
    { name = "nameplateTargetBehindMaxDistance", want = "40" },  -- target plate kept behind the camera (default 0.1)
}
RG.CVARS = RING_CVARS
local DEBUG_CVARS = { "nameplateShowEnemies", "nameplateShowAll", "nameplateMaxDistance", "nameplatePlayerMaxDistance",
    "nameplateShowOffscreen", "nameplateTargetRadialPosition", "nameplateTargetBehindMaxDistance",
    "nameplateTopInset", "nameplateBottomInset", "nameplateOccludedAlphaMult", "SoftTargetEnemy", "SoftTargetEnemyArc",
    "SoftTargetEnemyRange" }

local RACE_FACTION = {
    Human = "Alliance", Dwarf = "Alliance", NightElf = "Alliance", Gnome = "Alliance", Draenei = "Alliance",
    Worgen = "Alliance", VoidElf = "Alliance", LightforgedDraenei = "Alliance", DarkIronDwarf = "Alliance",
    KulTiran = "Alliance", Mechagnome = "Alliance",
    Orc = "Horde", Scourge = "Horde", Undead = "Horde", Tauren = "Horde", Troll = "Horde", BloodElf = "Horde",
    Goblin = "Horde", Nightborne = "Horde", HighmountainTauren = "Horde", MagharOrc = "Horde",
    ZandalariTroll = "Horde", Vulpera = "Horde",
}
RG.RACE_FACTION = RACE_FACTION

local PARTY, RAID = {}, {}
for i = 1, 4 do PARTY[i] = "party" .. i end
for i = 1, 40 do RAID[i] = "raid" .. i end

local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local function Usable(v) return v ~= nil and not IsSecret(v) end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) then return nil end
    return a, b
end
local function Setting(k) return PD.GetSetting and PD.GetSetting(k) end
local function CGet(name) return PD.DetectionCVarGet and PD.DetectionCVarGet(name) end
local function CSet(name, v) return PD.DetectionCVarSet and PD.DetectionCVarSet(name, v) end
local function InCombat()
    if type(InCombatLockdown) ~= "function" then return false end
    local ok, v = pcall(InCombatLockdown)
    return ok and not IsSecret(v) and v == true
end
local function Facing()
    local fn = rawget(_G, "GetPlayerFacing")
    if type(fn) ~= "function" then return nil end
    local ok, f = pcall(fn)
    if ok and Usable(f) and type(f) == "number" then return f end
    return nil
end
local function WakeRadar()
    local J = PD.radar and PD.radar.job
    if J and not J.active and not J:IsCancelled() then J:Resume() end
end

function PD.RingEnabled() return Setting("ring360") ~= false end

----------------------------------------------------------------------
-- Records
----------------------------------------------------------------------
local function Rec(key)
    local rec = RG.byKey[key]
    if rec then return rec end
    local recs = RG.recs
    local oldest
    for i = 1, #recs do
        local r = recs[i]
        if r.free then rec = r; break end
        if not oldest or (r.seenAt or 0) < (oldest.seenAt or 0) then oldest = r end
    end
    if not rec then
        if #recs < RING_MAX then
            rec = {}
            recs[#recs + 1] = rec
        else
            rec = oldest
            RG.byKey[rec.key] = nil
        end
    end
    rec.free, rec.key, rec.name, rec.class, rec.source = false, key, nil, nil, nil
    rec.seenAt, rec.bearAt, rec.angle, rec.wang, rec.bsrc, rec.alpha, rec.dir = nil, nil, nil, nil, nil, 0, nil
    RG.byKey[key] = rec
    return rec
end

-- radar angle of a record now (relative angles as stored; world / map ones turn with you)
local function RecAngle(rec, facing)
    if rec.wang and facing then return rec.wang - facing end
    return rec.angle
end
RG.RecAngle = RecAngle

-- "ahead" / "to your left" / "to your right" / "behind you" for a radar angle (static strings)
function PD.RingDirectionWord(ang)
    if type(ang) ~= "number" then return "direction unknown" end
    local d = ang - PI / 2
    while d > PI do d = d - 2 * PI end
    while d <= -PI do d = d + 2 * PI end
    local a = math.abs(d)
    if a <= PI / 4 then return "ahead" end
    if a >= 3 * PI / 4 then return "behind you" end
    if d > 0 then return "to your left" end
    return "to your right"
end

local function Alert(rec, key, level, race, ang)
    if PD.IsInExcludedZone and PD.IsInExcludedZone() then return false end
    if PD.IsInSanctuaryZone and PD.IsInSanctuaryZone() then return false end
    PD.spottedAlertThrottle = PD.spottedAlertThrottle or {}
    local now = time()
    local last = PD.spottedAlertThrottle[key]
    if last and (now - last) < (PD.SPOTTED_ALERT_COOLDOWN or 300) then
        RG.deduped = RG.deduped + 1
        return false
    end
    PD.spottedAlertThrottle[key] = now
    if PD.alerted then PD.alerted[key] = true end
    local cc = PD.GetClassColor and PD.GetClassColor(rec.class or "UNKNOWN") or ""
    local info = cc .. tostring(rec.name or "enemy player") .. "|r"
    if level or race or rec.class then
        info = info .. " (" .. (level and ("lvl " .. tostring(level) .. " ") or "") .. (race or "") .. ((race and rec.class) and " " or "") .. (rec.class or "") .. ")"
    end
    local msg = (PD.ColorText and PD.ColorText("Enemy spotted:", 1, 0, 0) or "Enemy spotted:") .. " " .. info
        .. " |cffaaaaaa- " .. (VIA_TEXT[rec.source] or "ring") .. ", " .. PD.RingDirectionWord(ang) .. "|r"
    RG.alerts = RG.alerts + 1
    RG.lastAlert = msg
    PD.Print(msg)
    if (not PD.ShouldPlayEnemyDetectedSound) or PD.ShouldPlayEnemyDetectedSound(key) then
        if PD.PlayEnemyDetectedSound then PD.PlayEnemyDetectedSound() end
    end
    return true
end

-- One detection from any source. ang: radar angle (radians, pi/2 = ahead) or
-- nil; bsrc: "world" / "screen" / "map"; world and map bearings are stored
-- against north (facing) so they stay right while you turn. quiet: the
-- source has its own alert (nameplate, TARGETED); the ring only records.
function PD.RingNote(source, key, name, class, level, race, ang, bsrc, facing, quiet)
    if Setting("ring360") == false then return false end
    if type(key) ~= "string" or IsSecret(key) then return false end
    local now = GetTime()
    local s = RG.src[source]
    if s then s.hits = s.hits + 1; s.last = now end
    RG.notes = RG.notes + 1
    local rec = Rec(key)
    if Usable(name) and type(name) == "string" then rec.name = name end
    if Usable(class) and type(class) == "string" then rec.class = class end
    rec.source = source
    rec.seenAt = now
    if type(ang) == "number" then
        rec.angle, rec.bsrc, rec.bearAt = ang, bsrc or "screen", now
        if (bsrc == "world" or bsrc == "map") and facing then rec.wang = ang + facing else rec.wang = nil end
    elseif rec.bearAt and now - rec.bearAt <= RING_LAST then
        rec.bsrc = "last"                      -- keep the last bearing
    end
    WakeRadar()
    if not quiet then
        local a = nil
        if rec.bearAt and now - rec.bearAt <= RING_LAST then a = RecAngle(rec, Facing()) end
        Alert(rec, key, level, race, a)
    end
    return true
end

-- a unit token (no plate needed); source from the token unless given
function PD.RingNoteUnit(unit, guid, name, class, level, race, source)
    if Setting("ring360") == false then return false end
    local src = source or TOKEN_SRC[unit] or "token"
    local ang, bsrc, facing
    if PD.LocatorUnitBearing then ang, bsrc, facing = PD.LocatorUnitBearing(unit) end
    return PD.RingNote(src, guid, name, class, level, race, ang, bsrc, facing, src == "targeting")
end

----------------------------------------------------------------------
-- Nameplates (on screen and behind the camera)
----------------------------------------------------------------------
local function BehindCamera(unit)
    local ns = rawget(_G, "C_NamePlateManager")
    local fn = type(ns) == "table" and ns.IsNamePlateUnitBehindCamera
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, unit)
    if not ok or IsSecret(v) then return nil end
    return v and true or false
end
PD.RingBehindCamera = BehindCamera

function PD.RingOnPlate(unit)
    if Setting("ring360") == false then return false end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then return false end
    local raw = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
    local name = PD.SafeUnitName and PD.SafeUnitName(unit)
    if type(raw) ~= "string" then return false end
    local guid = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(raw) or raw
    if guid == PD.playerGUID then return false end
    local _, class = SV(UnitClass, unit)
    local _, race = SV(UnitRace, unit)
    local W, H = 1920, 1080
    if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
    local cx, cy = W / 2, H / 2
    local px, py
    if PD.LivePlateScreenPos then px, py = PD.LivePlateScreenPos(unit) end
    local behind = BehindCamera(unit)
    local off = px ~= nil and (px < 0 or px > W or py < 0 or py > H)
    local ang
    if px then
        local vx, vy = px - cx, py - cy
        if behind == true and vy > 0 then vy = -vy end          -- behind the camera: lower half of the ring
        if vx * vx + vy * vy < 4 then ang = PI / 2 else ang = ATAN2(vy, vx) end
    elseif behind == true then
        ang = -PI / 2
    end
    local src = (behind == true or off) and "behind" or "plate"
    -- on-screen plates keep their own alert (Highlight.lua); behind ones alert here (deduped)
    return PD.RingNote(src, guid, name, class, nil, race, ang, "screen", nil, src == "plate")
end

----------------------------------------------------------------------
-- Group sightings (PDSIGHT): bearing from map positions
----------------------------------------------------------------------
local SHARED_KEY = {}
function PD.RingNoteShared(name, class, level, mapID, x, y)
    if Setting("ring360") == false then return false end
    if type(name) ~= "string" then return false end
    local key = SHARED_KEY[name]
    if not key then
        key = "shared:" .. string.lower(name)
        SHARED_KEY[name] = key
    end
    local ang, facing
    local M = rawget(_G, "C_Map")
    facing = Facing()
    if type(M) == "table" and facing and type(x) == "number" and type(y) == "number" then
        local my = SV(M.GetBestMapForUnit, "player")
        if my == mapID then
            local okP, pos = pcall(M.GetPlayerMapPosition, mapID, "player")
            if okP and type(pos) == "table" and pos.GetXY then
                local okX, ppx, ppy = pcall(pos.GetXY, pos)
                if okX and Usable(ppx) and Usable(ppy) and type(ppx) == "number" then
                    local w, h = 1, 1
                    if type(M.GetMapWorldSize) == "function" then
                        local okW, ww, hh = pcall(M.GetMapWorldSize, mapID)
                        if okW and type(ww) == "number" and type(hh) == "number" and ww > 0 and hh > 0 then w, h = ww, hh end
                    end
                    local de, dn = (x - ppx) * w, -(y - ppy) * h
                    if de * de + dn * dn > 1e-8 then ang = ATAN2(dn, de) - facing end
                end
            end
        end
    end
    return PD.RingNote("group", key, name, class, level, nil, ang, "map", facing, false)
end

----------------------------------------------------------------------
-- Chat: an enemy-faction player saying / yelling / emoting near you
----------------------------------------------------------------------
local function InGroup(guid)
    local fn = rawget(_G, "IsGUIDInGroup")
    if type(fn) == "function" then
        local ok, v = pcall(fn, guid)
        if ok and not IsSecret(v) and v then return true end
    end
    for i = 1, 4 do if SV(UnitGUID, PARTY[i]) == guid then return true end end
    local n = (IsInRaid and SV(IsInRaid)) and (SV(GetNumGroupMembers) or 0) or 0
    if type(n) == "number" then
        if n > 40 then n = 40 end
        for i = 1, n do if SV(UnitGUID, RAID[i]) == guid then return true end end
    end
    return false
end

function PD.RingOnChat(event, author, guid)
    if Setting("ring360") == false then return false end
    if IsSecret(author) or IsSecret(guid) then RG.chatSecret = RG.chatSecret + 1; return false end
    if type(guid) ~= "string" or not guid:find("^Player%-") then return false end
    local cg = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid) or guid
    if not cg or cg == PD.playerGUID then return false end
    if InGroup(guid) then RG.chatSkipped = RG.chatSkipped + 1; return false end
    local fn = rawget(_G, "GetPlayerInfoByGUID")
    if type(fn) ~= "function" then return false end
    local ok, _, eClass, _, eRace, _, name, realm = pcall(fn, guid)
    if not ok or IsSecret(eClass) or IsSecret(eRace) or IsSecret(name) or IsSecret(realm) then
        RG.chatSecret = RG.chatSecret + 1
        return false
    end
    local fac = type(eRace) == "string" and RACE_FACTION[eRace]
    local mine = SV(UnitFactionGroup, "player")
    if not fac or not mine or fac == mine then RG.chatSkipped = RG.chatSkipped + 1; return false end
    if type(name) ~= "string" or name == "" then
        if type(author) ~= "string" then return false end
        name = PD.SplitName and PD.SplitName(author) or author
    end
    if PD.RecordEnemy then pcall(PD.RecordEnemy, name, cg, eClass, nil, eRace) end
    return PD.RingNote("chat", cg, name, eClass, nil, eRace, nil, nil, nil, false)
end

----------------------------------------------------------------------
-- Radar model + drawing (called from Radar.lua)
----------------------------------------------------------------------
-- returns pointers to draw, records with no direction
function PD.RingUpdate(now, facing)
    local LOC = PD.radarLocator
    local active, unknown = 0, 0
    if Setting("ring360") == false then
        for i = 1, #RG.recs do local r = RG.recs[i]; if not r.free then r.free = true; RG.byKey[r.key] = nil end end
        RG.active, RG.unknown = 0, 0
        return 0, 0
    end
    for i = 1, #RG.recs do
        local rec = RG.recs[i]
        if not rec.free then
            local age = now - (rec.seenAt or 0)
            rec.alpha, rec.dir = 0, nil
            if age > RING_KEEP then
                rec.free = true
                RG.byKey[rec.key] = nil
            elseif rec.source == "plate" or (LOC and LOC.byKey and LOC.byKey[rec.key]) then
                -- drawn by the radar dot / the locator already
            elseif rec.bearAt and now - rec.bearAt < RING_FADE then
                rec.dir = RecAngle(rec, facing)
                rec.alpha = 1 - 0.75 * ((now - rec.bearAt) / RING_FADE)
                active = active + 1
            else
                unknown = unknown + 1
            end
        end
    end
    RG.active, RG.unknown = active, unknown
    return active, unknown
end

-- true while a record is live; expired ones are freed here too, so the radar
-- job can sleep even when it does not render (radar off, UI hidden)
function PD.RingBusy()
    local now = GetTime()
    local busy = false
    for i = 1, #RG.recs do
        local rec = RG.recs[i]
        if not rec.free then
            if now - (rec.seenAt or 0) > RING_KEEP then
                rec.free = true
                RG.byKey[rec.key] = nil
            elseif rec.source ~= "plate" then
                busy = true          -- on-screen plate records are drawn as radar dots, not by the ring
            end
        end
    end
    if not busy then RG.active, RG.unknown = 0, 0 end
    return busy
end

function PD.RingClearDraw()
    for i = 1, #RG.ptrs do RG.ptrs[i]:Hide() end
    RG.drawn = 0
end

function PD.RingDraw(f, radius, t, tex)
    local n = 0
    for i = 1, #RG.recs do
        local rec = RG.recs[i]
        if not rec.free and rec.dir and (rec.alpha or 0) > 0 and n < RING_PTRS then
            n = n + 1
            local p = RG.ptrs[n]
            if not p then
                p = f:CreateTexture(nil, "OVERLAY")
                p:SetTexture(tex)
                p:SetSize(14, 14)
                RG.ptrs[n] = p
            end
            local x, y = math.cos(rec.dir) * radius, math.sin(rec.dir) * radius
            p:ClearAllPoints()
            if PD.GuardedAnchor then PD.GuardedAnchor("radar ring", p, "SetPoint", "CENTER", f, "CENTER", x, y)
            else p:SetPoint("CENTER", f, "CENTER", x, y) end
            p:SetRotation(rec.dir - PI / 2)
            p:SetVertexColor(0.2, 0.95, 0.85, rec.alpha)
            p:Show()
            rec.drawX, rec.drawY = x, y
        end
    end
    for i = n + 1, #RG.ptrs do RG.ptrs[i]:Hide() end
    RG.drawn = n
    return n
end

----------------------------------------------------------------------
-- CVars: most permissive values the client keeps (out of combat only)
----------------------------------------------------------------------
local frame = CreateFrame("Frame")
RG.frame = frame

local function Queue(what)
    RG.pending = what
    frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    return "deferred"
end

function PD.RingRestoreCVars(reason)
    if not PD.db then return "no db" end
    local saved = PD.db.ringSaved
    if type(saved) ~= "table" then RG.applied = false; if RG.pending == "apply" then RG.pending = nil end; return "nothing to restore" end
    if InCombat() then return Queue("restore") end
    RG.pending = nil
    RG.applying = true
    for c, v in pairs(saved) do
        if type(c) == "string" and type(v) == "string" then CSet(c, v) end
    end
    RG.applying = nil
    PD.db.ringSaved = nil
    RG.applied = false
    if PD.LiveRequestResync then pcall(PD.LiveRequestResync, "ring cvars restored") end
    return "restored"
end

function PD.RingApplyCVars(reason)
    if not PD.db then return "no db" end
    if Setting("ring360") == false or Setting("detectionRangeBoost") == false then return PD.RingRestoreCVars(reason) end
    if InCombat() then return Queue("apply") end
    RG.pending = nil
    local saved = PD.db.ringSaved
    if type(saved) ~= "table" then
        saved = {}
        for _, c in ipairs(RING_CVARS) do local v = CGet(c.name); if v then saved[c.name] = v end end
        PD.db.ringSaved = saved
    end
    PD.db.ringProbe = PD.db.ringProbe or {}
    local changed = false
    RG.applying = true
    for _, c in ipairs(RING_CVARS) do
        local cur = CGet(c.name)
        if cur == nil then
            RG.cvar[c.name] = "unavailable"
        else
            if tonumber(cur) ~= tonumber(c.want) then CSet(c.name, c.want); changed = true end
            local got = CGet(c.name)
            PD.db.ringProbe[c.name] = tonumber(got) or got
            PD.db.ringProbe[c.name .. "Asked"] = tonumber(c.want)
            RG.cvar[c.name] = (tonumber(got) ~= nil and tonumber(got) == tonumber(c.want)) and "kept" or ("client keeps " .. tostring(got))
        end
    end
    RG.applying = nil
    RG.applied = true
    if changed and PD.LiveRequestResync then pcall(PD.LiveRequestResync, "ring cvars") end
    return changed and "applied" or "unchanged"
end

----------------------------------------------------------------------
-- Status / debug
----------------------------------------------------------------------
local function Ago(t)
    if not t then return "never" end
    return string.format("%.0fs ago", GetTime() - t)
end

local function SourceActive(k)
    if k == "behind" then
        local v = CGet("nameplateShowOffscreen")
        if v == nil then return false, "nameplateShowOffscreen not on this client" end
        if v ~= "1" then return false, "off (nameplateShowOffscreen 0; /pd range offscreen on)" end
        return true, "only units in combat with you or your group"
    elseif k == "token" then
        if Setting("extraSightings") == false then return false, "off (extraSightings)" end
        return true
    elseif k == "softenemy" then
        local v = CGet("SoftTargetEnemy")
        if v == "0" then return false, "off (SoftTargetEnemy 0)" end
        return true, v and ("SoftTargetEnemy " .. v .. ", tab-target area only") or nil
    elseif k == "arena" then
        return true, "arenas only"
    elseif k == "group" then
        if Setting("sharedSightings") == false then return false, "off (sharedSightings)" end
        return true, "needs PlayerDetector in your group"
    elseif k == "chat" then
        return true, "no direction; skipped while chat is locked down"
    end
    return true
end

function PD.RingStatusLines()
    local lines = {}
    lines[1] = "360 ring: " .. (Setting("ring360") == false and "off" or "on") .. " | tracked " .. (RG.active + RG.unknown)
        .. " (" .. RG.active .. " with a direction, " .. RG.unknown .. " direction unknown) | alerts " .. RG.alerts
        .. ", duplicates skipped " .. RG.deduped
    for _, k in ipairs(RG.SOURCES) do
        local on, why = SourceActive(k)
        local s = RG.src[k]
        lines[#lines + 1] = "  " .. SRC_LABEL[k] .. ": " .. (on and "active" or "inactive") .. (why and (" (" .. why .. ")") or "")
            .. " - " .. s.hits .. " hits, last " .. Ago(s.last)
    end
    lines[#lines + 1] = "  not possible on this client: combat log payload, minimap blips, plates for enemies out of view, enemy world positions"
    return lines
end

function PD.RingDebugLines()
    local lines = { "360 ring debug (CVars read now):" }
    local parts = {}
    for _, c in ipairs(DEBUG_CVARS) do parts[#parts + 1] = c .. "=" .. tostring(CGet(c) or "n/a") end
    lines[#lines + 1] = "  " .. table.concat(parts, ", ")
    local pr = PD.db and PD.db.ringProbe
    local pp = {}
    for _, c in ipairs(RING_CVARS) do
        pp[#pp + 1] = c.name .. " asked " .. c.want .. " -> " .. tostring(pr and pr[c.name] or "not probed") .. " (" .. tostring(RG.cvar[c.name] or "not applied") .. ")"
    end
    lines[#lines + 1] = "  probe: " .. table.concat(pp, "; ")
        .. (type(PD.db and PD.db.ringSaved) == "table" and " | your values saved" or " | nothing saved")
    local ns = rawget(_G, "C_NamePlateManager")
    lines[#lines + 1] = "  APIs: IsNamePlateUnitBehindCamera " .. ((type(ns) == "table" and type(ns.IsNamePlateUnitBehindCamera) == "function") and "yes" or "no")
        .. ", CombatLogGetCurrentEventInfo " .. (type(rawget(_G, "CombatLogGetCurrentEventInfo")) == "function" and "yes" or "no")
        .. ", GetPlayerFacing " .. (Facing() and "yes" or "no")
        .. ", UnitPosition(player) " .. ((SV(UnitPosition, "player")) and "yes" or "no")
    local hp = {}
    for _, k in ipairs(RG.SOURCES) do hp[#hp + 1] = k .. " " .. RG.src[k].hits end
    lines[#lines + 1] = "  hits: " .. table.concat(hp, ", ") .. " | notes " .. RG.notes .. ", alerts " .. RG.alerts
        .. ", deduped " .. RG.deduped .. ", chat secret " .. RG.chatSecret .. ", chat skipped " .. RG.chatSkipped
    return lines
end

local function PrintLines(lines) for i = 1, #lines do PD.Reply(lines[i]) end end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local CHAT_EVENTS = { "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_EMOTE", "CHAT_MSG_TEXT_EMOTE" }
local function Reg(ev) pcall(frame.RegisterEvent, frame, ev) end
Reg("NAME_PLATE_UNIT_ADDED")
Reg("PLAYER_SOFT_ENEMY_CHANGED")
for _, ev in ipairs(CHAT_EVENTS) do Reg(ev) end
frame:SetScript("OnEvent", function(_, event, a1, a2, ...)
    if event == "NAME_PLATE_UNIT_ADDED" then
        if type(a1) == "string" and not IsSecret(a1) then pcall(PD.RingOnPlate, a1) end
    elseif event == "PLAYER_SOFT_ENEMY_CHANGED" then
        if PD.DetectionSightUnit then pcall(PD.DetectionSightUnit, "softenemy") end
        local TW = PD.targetWatch
        if TW and TW.CheckToken then pcall(TW.CheckToken, "softenemy") end
        if TW and TW.job and not TW.job:IsCancelled() then TW.job:Resume() end
    elseif event == "PLAYER_REGEN_ENABLED" then
        frame:UnregisterEvent("PLAYER_REGEN_ENABLED")
        local what = RG.pending
        RG.pending = nil
        if what == "apply" then pcall(PD.RingApplyCVars, "combat ended")
        elseif what == "restore" then pcall(PD.RingRestoreCVars, "combat ended") end
        if RG.debugQueued then RG.debugQueued = false; PrintLines(PD.RingDebugLines()) end
    else -- chat: text, author, language, ..., guid (12th)
        local guid = select(10, ...)
        pcall(PD.RingOnChat, event, a2, guid)
    end
end)

----------------------------------------------------------------------
-- /pd ring [on|off|debug]
----------------------------------------------------------------------
if PD.RegisterCommand then
    PD.RegisterCommand("ring", function(args)
        local a = args[2]
        local st = PD.db and PD.db.settings
        if not st then return end
        if a == "on" or a == "off" then
            st.ring360 = (a == "on")
            local r = (a == "on") and PD.RingApplyCVars("command") or PD.RingRestoreCVars("command")
            if a == "off" then PD.RingUpdate(GetTime(), nil); PD.RingClearDraw() end
            PD.Reply("360 ring " .. a .. (r == "deferred" and " (nameplate CVars change when combat ends)" or ""))
            return
        elseif a == "debug" then
            if InCombat() then
                RG.debugQueued = true
                frame:RegisterEvent("PLAYER_REGEN_ENABLED")
                PD.Reply("In combat: the ring debug prints when combat ends.")
                return
            end
            PrintLines(PD.RingDebugLines())
            return
        elseif a and a ~= "" then
            PD.Reply("Usage: /pd ring [on|off|debug]")
            return
        end
        PrintLines(PD.RingStatusLines())
    end, { "  /pd ring [on|off] - 360 detection ring: alerts and radar pointers for enemies from every source, not only nameplates in view",
      "  /pd ring debug - nameplate CVars, what the client kept, and hits per source (out of combat)" })
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Ring360.lua") end end
