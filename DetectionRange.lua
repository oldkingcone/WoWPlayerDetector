----------------------------------------------------------------------
-- PlayerDetector v4.4.1 - detection range
--
-- Detection is nameplate-driven: an enemy the client draws in the world but
-- has no nameplate for is invisible to addons. Two fixes:
--  1. Range boost (setting detectionRangeBoost, default on): raises the
--     nameplate distance CVars (nameplateMaxDistance and, on Forever,
--     nameplatePlayerMaxDistance, which caps PLAYER plates at 40 yd by
--     default) and makes sure enemy plates are on. CVars are only written out
--     of combat (queued until PLAYER_REGEN_ENABLED); the user's original values
--     are saved once and restored when the boost is turned off. The client
--     clamps to its own limit, so the effective value is read back.
--     After a change every existing plate is re-processed (full resync).
--  2. Extra sighting sources that need no plate: mouseover, your target's
--     target, focus (+ its target), party/raid members' targets and arena
--     opponents. Event driven (no polling while idle); a 2 s refresh job runs
--     only while such a sighting is live. They feed RecordEnemy and the card
--     stack; boxes stay plate-only.
--  3. v4.5.8 targeted detection that does not depend on facing: the client
--     only gives a unit a nameplate token when it is in front of the camera,
--     so "X is targeting you" can no longer hang on plates alone. (a) the
--     CVar nameplateShowOffscreen (option offscreenPlates, default on, out of
--     combat only, original value restored) makes the client keep plates for
--     units in combat with you or your group even behind the camera; (b) the
--     target watch checks every token that can name an enemy without a plate
--     (target, focus, mouseover, soft enemy, targets of those, arena, party /
--     raid targets, plates) on UNIT_TARGET and on one shared-driver poll.
-- Secret-safe throughout: every unit value goes through the Safe* helpers.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before DetectionRange.lua!") end

local RANGE_MIN, RANGE_MAX = 20, 100     -- v4.5.8: requested ceiling (was 60); the client clamps, the value is read back
local RANGE_CVARS = { "nameplateMaxDistance", "nameplatePlayerMaxDistance" }
local SHOW_CVARS = { "nameplateShowEnemies", "nameplateShowAll" }
PD.RANGE_MIN, PD.RANGE_MAX = RANGE_MIN, RANGE_MAX

local DR = { pending = nil, applied = false, effective = {}, want = {}, sightN = 0, clientMax = {}, reasserts = 0,
             sights = {}, sightUnit = {}, stats = { sightings = 0, cards = 0 } }
PD.detectRange = DR

local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) == true end

local function CVarApi(member, legacy)   -- C_CVar when the client has it, else the old global
    local ns = rawget(_G, "C_CVar")
    local fn = type(ns) == "table" and ns[member]
    if type(fn) == "function" then return fn end
    return rawget(_G, legacy)
end
local function CGet(name)
    local fn = CVarApi("GetCVar", "GetCVar")
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, name)
    if not ok or IsSecret(v) or v == nil then return nil end
    return tostring(v)
end
local function CSet(name, value)
    local fn = CVarApi("SetCVar", "SetCVar")
    if type(fn) ~= "function" then return false end
    local ok = pcall(fn, name, tostring(value))
    return ok
end
PD.DetectionCVarGet = CGet
PD.DetectionCVarSet = CSet   -- v4.7.5: the 360 ring writes its CVars through the same path

local function InCombat()
    if type(InCombatLockdown) ~= "function" then return false end
    local ok, v = pcall(InCombatLockdown)
    return ok and not IsSecret(v) and v == true
end

local function Setting(key)
    if PD.GetSetting then return PD.GetSetting(key) end
    return PD.db and PD.db.settings and PD.db.settings[key]
end

function PD.DetectionRangeTarget()
    local v = Setting("detectionRange")
    local n = tonumber(v)
    if not n then return RANGE_MAX end
    if n < RANGE_MIN then n = RANGE_MIN elseif n > RANGE_MAX then n = RANGE_MAX end
    return math.floor(n + 0.5)
end

local frame = CreateFrame("Frame")

local function ResyncSoon(reason)
    -- plates for the new range appear over the next frames: resync twice
    if PD.DriverAfter and PD.FullResync then
        PD.DriverAfter(0.3, PD.FullResync, reason)
        PD.DriverAfter(1.5, PD.FullResync, reason)
    elseif PD.FullResync then
        pcall(PD.FullResync, reason)
    end
end

local function Defer(what)
    DR.pending = what
    frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    return "deferred"
end

function PD.DetectionRangeApply(reason)
    if not PD.db then return "no db" end
    if Setting("detectionRangeBoost") == false then return PD.DetectionRangeRestore(reason) end
    if InCombat() then return Defer("apply") end
    DR.pending = nil
    local saved = PD.db.rangeBoostSaved
    if type(saved) ~= "table" then
        saved = {}
        for _, c in ipairs(RANGE_CVARS) do local v = CGet(c); if v then saved[c] = v end end
        for _, c in ipairs(SHOW_CVARS) do local v = CGet(c); if v then saved[c] = v end end
        PD.db.rangeBoostSaved = saved
    end
    -- v4.7.4: remember whether the user wanted enemy plates visible, from
    -- the value saved before we ever forced the CVar on.
    if PD.HiddenPlatesInitIntent then pcall(PD.HiddenPlatesInitIntent) end
    local want = tostring(PD.DetectionRangeTarget())
    local changed = false
    DR.applying = true
    for _, c in ipairs(RANGE_CVARS) do
        local cur = CGet(c)
        if cur then   -- only CVars this client has
            if DR.want[c] ~= want or DR.effective[c] ~= cur then
                if tonumber(cur) ~= tonumber(want) then CSet(c, want); changed = true end
                DR.want[c] = want
                DR.effective[c] = CGet(c)
                -- v4.5.8: the read-back is what the client really accepts. Asking for
                -- more than it allows shows its limit (clientMax = the clamp).
                local got, asked = tonumber(DR.effective[c]), tonumber(want)
                if got and asked then
                    if got < asked then DR.clientMax[c] = got
                    elseif DR.clientMax[c] and got > DR.clientMax[c] then DR.clientMax[c] = nil end
                    if PD.db then
                        PD.db.rangeProbe = PD.db.rangeProbe or {}
                        PD.db.rangeProbe[c] = got
                        PD.db.rangeProbe[c .. "Asked"] = asked
                    end
                end
            end
        end
    end
    for _, c in ipairs(SHOW_CVARS) do
        local cur = CGet(c)
        if cur and cur ~= "1" then CSet(c, "1"); changed = true end
    end
    DR.applying = nil
    DR.applied = true
    if PD.HiddenPlatesUpdate then pcall(PD.HiddenPlatesUpdate) end
    if changed then ResyncSoon("range boost") end
    -- v4.7.5: 360 ring CVars (radial off-screen plates, target behind the camera)
    if PD.RingApplyCVars then pcall(PD.RingApplyCVars, reason) end
    return changed and "applied" or "unchanged"
end

----------------------------------------------------------------------
-- v4.5.8: nameplateShowOffscreen. "When enabled, the nameplate is always shown
-- if owner is in combat with player or player's group member." Without it the
-- client gives no plate (so no token) to a unit behind the camera. Own switch
-- (setting offscreenPlates, default on), own saved value (db.offscreenSaved):
-- written out of combat only, the user's value is put back when it is turned off.
----------------------------------------------------------------------
local OFFSCREEN_CVAR = "nameplateShowOffscreen"
function PD.DetectionOffscreenApply(reason)
    if not PD.db then return "no db" end
    local cur = CGet(OFFSCREEN_CVAR)
    if not cur then DR.offscreen = "unavailable"; return "unavailable" end
    local want = Setting("offscreenPlates") ~= false
    local changed = false
    if want then
        if cur ~= "1" then
            if InCombat() then DR.pendingOff = true; frame:RegisterEvent("PLAYER_REGEN_ENABLED"); return "deferred" end
            if PD.db.offscreenSaved == nil then PD.db.offscreenSaved = cur end
            CSet(OFFSCREEN_CVAR, "1")
            changed = true
        end
        DR.offscreen = "on"
    else
        local saved = PD.db.offscreenSaved
        if saved ~= nil then
            if InCombat() then DR.pendingOff = true; frame:RegisterEvent("PLAYER_REGEN_ENABLED"); return "deferred" end
            if type(saved) == "string" then CSet(OFFSCREEN_CVAR, saved) end
            PD.db.offscreenSaved = nil
            changed = true
        end
        DR.offscreen = "off"
    end
    DR.pendingOff = nil
    if changed then ResyncSoon("offscreen plates") end
    return changed and "applied" or "unchanged"
end

function PD.DetectionRangeRestore(reason)
    if not PD.db then return "no db" end
    -- v4.7.5: /pd range default also puts the 360 ring CVars back
    if PD.RingRestoreCVars then pcall(PD.RingRestoreCVars, reason) end
    local saved = PD.db.rangeBoostSaved
    if type(saved) ~= "table" then DR.applied = false; DR.pending = nil; return "nothing to restore" end
    if InCombat() then return Defer("restore") end
    DR.pending = nil
    for c, v in pairs(saved) do
        if type(c) == "string" and type(v) == "string" then CSet(c, v) end
    end
    PD.db.rangeBoostSaved = nil
    DR.applied = false
    -- v4.7.4: /pd range default also puts Blizzard plate visuals back.
    if PD.HiddenPlatesRestoreAll then pcall(PD.HiddenPlatesRestoreAll) end
    for k in pairs(DR.want) do DR.want[k] = nil end
    for _, c in ipairs(RANGE_CVARS) do DR.effective[c] = CGet(c) end
    ResyncSoon("range restored")
    return "restored"
end

-- v4.5.8: the distance the client really gives enemy PLAYER plates (read back
-- after the request): the player-plate CVar when the client has it, else the
-- general one. Returns yards, the requested value and whether it was clamped.
function PD.DetectionRangeAchievable()
    local c = CGet("nameplatePlayerMaxDistance") and "nameplatePlayerMaxDistance" or "nameplateMaxDistance"
    local got = tonumber(CGet(c))
    local general = tonumber(CGet("nameplateMaxDistance"))
    if got and general and c ~= "nameplateMaxDistance" and general < got then got = general end
    return got, tonumber(DR.want[c]), DR.clientMax[c] ~= nil
end

function PD.DetectionRangeStatus()
    local parts = {}
    for _, c in ipairs(RANGE_CVARS) do
        local v = CGet(c)
        if v then parts[#parts + 1] = c .. " " .. string.format("%.0f", tonumber(v) or 0) end
    end
    local saved = PD.db and PD.db.rangeBoostSaved
    local orig = ""
    if type(saved) == "table" and saved.nameplateMaxDistance then
        orig = ", your original " .. string.format("%.0f", tonumber(saved.nameplateMaxDistance) or 0)
            .. (saved.nameplatePlayerMaxDistance and ("/" .. string.format("%.0f", tonumber(saved.nameplatePlayerMaxDistance) or 0)) or "")
    end
    local mode = Setting("detectionRangeBoost") == false and "off (client values)"
        or ("on, requested " .. PD.DetectionRangeTarget() .. " yd")
    local ach, asked, clamped = PD.DetectionRangeAchievable()
    local reach = ""
    if ach and Setting("detectionRangeBoost") ~= false then
        reach = " | enemy players detected from " .. string.format("%.0f", ach) .. " yd"
            .. (clamped and asked and (" (client limit; asked " .. string.format("%.0f", asked) .. ")") or "")
    end
    return "Detection range: " .. mode .. reach .. " | " .. (#parts > 0 and table.concat(parts, ", ") or "nameplate CVars unreadable") .. orig
        .. (DR.pending and (" | " .. DR.pending .. " queued until combat ends") or "")
        .. " | enemy plates " .. tostring(CGet("nameplateShowEnemies") or "?")
        .. " | off-screen plates " .. tostring(CGet(OFFSCREEN_CVAR) or "n/a") .. (DR.pendingOff and " (queued until combat ends)" or "")
        .. " | plate-less sightings " .. DR.stats.sightings .. " (" .. DR.stats.cards .. " cards)"
        .. (DR.reasserts > 0 and (" | plate CVars put back " .. DR.reasserts .. "x after an outside change") or "")
end

----------------------------------------------------------------------
-- Plate-less sightings
----------------------------------------------------------------------
local PARTY_TARGET, RAID_TARGET, ARENA = {}, {}, {}
for i = 1, 4 do PARTY_TARGET[i] = "party" .. i .. "target" end
for i = 1, 40 do RAID_TARGET[i] = "raid" .. i .. "target" end
for i = 1, 5 do ARENA[i] = "arena" .. i end
local TARGET_OF = {}   -- unit -> its target token, for UNIT_TARGET
for i = 1, 4 do TARGET_OF["party" .. i] = PARTY_TARGET[i] end
for i = 1, 40 do TARGET_OF["raid" .. i] = RAID_TARGET[i] end
TARGET_OF.target = "targettarget"
TARGET_OF.focus = "focustarget"
local VIA = { mouseover = "MOUSEOVER", targettarget = "TARGET'S TARGET", focus = "FOCUS", focustarget = "FOCUS TARGET",
              party = "PARTY TARGET", raid = "RAID TARGET", arena = "ARENA", softenemy = "SOFT TARGET" }
for i = 1, 4 do VIA[PARTY_TARGET[i]] = VIA.party end
for i = 1, 40 do VIA[RAID_TARGET[i]] = VIA.raid end
for i = 1, 5 do VIA[ARENA[i]] = VIA.arena end
local SIGHT_MAX = 64

local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) then return nil end
    return a, b
end

local refreshJob
local function SightUnit(unit)
    if Setting("extraSightings") == false then return false end
    if not PD.IsEnemyPlayer or not PD.IsEnemyPlayer(unit) then return false end
    local name = PD.SafeUnitName and PD.SafeUnitName(unit)
    local raw = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
    if type(name) ~= "string" or type(raw) ~= "string" then return false end
    local guid = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(raw) or raw
    if not guid or guid == PD.playerGUID then return false end
    local _, class = SV(UnitClass, unit)
    local _, race = SV(UnitRace, unit)
    local level = PD.DisplayLevel and SV(PD.DisplayLevel, unit)
    DR.stats.sightings = DR.stats.sightings + 1
    if PD.RecordEnemy then pcall(PD.RecordEnemy, name, guid, class, level, race) end
    if PD.RingNoteUnit then pcall(PD.RingNoteUnit, unit, guid, name, class, level, race) end   -- v4.7.5 360 ring
    if DR.sights[guid] == nil then
        if DR.sightN >= SIGHT_MAX then return true end
        DR.sightN = DR.sightN + 1
    end
    DR.sights[guid] = unit       -- token strings are static (no allocation)
    if PD.CardStackHas and PD.CardStackHas(guid) then
        PD.CardStackTouch(guid)   -- a plate (or an earlier sighting) owns the card
    elseif PD.CardStackUpdate and Setting("cardStackEnabled") ~= false then
        local pd = PD.playersByGUID and PD.playersByGUID[guid]
        local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
        local pvp = ""
        if type(rec) == "table" then
            local ku = (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)
            if ku > 0 or (tonumber(rec.weKilled) or 0) > 0 then
                pvp = "|cffff6060killed you " .. ku .. "x|r  |cff60ff60you killed " .. (tonumber(rec.weKilled) or 0) .. "x|r"
            end
        end
        pcall(PD.CardStackUpdate, guid, {
            name = name, class = class or (pd and pd.class), level = level or (pd and pd.level), spec = pd and pd.spec,
            threatScore = (pd and tonumber(pd.threatScore)) or 0,
            threatLine = "", gearLine = "", pvpLine = pvp, engageLine = "",
            tags = { "|cff99ccffSEEN VIA " .. (VIA[unit] or "UNIT") .. " (no nameplate)|r" },
            via = unit,
        })
        DR.stats.cards = DR.stats.cards + 1
    end
    if refreshJob then refreshJob:Resume()
    elseif PD.DriverEvery then refreshJob = PD.DriverEvery("plate-less sightings", 2.0, PD.DetectionSightTick) end
    return true
end
PD.DetectionSightUnit = SightUnit

-- keeps live plate-less cards fresh while the unit still points at that enemy
function PD.DetectionSightTick()
    for guid, unit in pairs(DR.sights) do
        local raw = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
        local cur = type(raw) == "string" and PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(raw)
        if cur == guid and PD.CardStackHas and PD.CardStackHas(guid) then
            PD.CardStackTouch(guid)
        else
            DR.sights[guid] = nil
            DR.sightN = DR.sightN - 1
        end
    end
    if DR.sightN <= 0 then DR.sightN = 0; return PD.DRIVER_SLEEP end
end

local function SightGroupTargets()
    local nRaid = (IsInRaid and SV(IsInRaid)) and (SV(GetNumGroupMembers) or 0) or 0
    if type(nRaid) == "number" and nRaid > 0 then
        for i = 1, math.min(40, nRaid) do pcall(SightUnit, RAID_TARGET[i]) end
    else
        for i = 1, 4 do pcall(SightUnit, PARTY_TARGET[i]) end
    end
end

----------------------------------------------------------------------
-- v4.5.8 target watch: "X is targeting you" for every token that can name an
-- enemy player, whether or not the client gave that enemy a nameplate (it
-- only does for units in front of the camera). Token strings and the
-- "<token>target" strings are built once; checks allocate nothing (alerts
-- themselves are throttled per player by PD.AlertTargeting).
----------------------------------------------------------------------
local TW = { tokens = {}, n = 0, targetOf = {}, watched = {}, child = {}, checks = 0, alerts = 0, polls = 0 }
PD.targetWatch = TW
local function WatchAdd(tok)
    if TW.watched[tok] then return end
    TW.n = TW.n + 1
    TW.tokens[TW.n] = tok
    TW.targetOf[tok] = tok .. "target"
    TW.watched[tok] = true
end
for _, t in ipairs({ "target", "focus", "mouseover", "softenemy", "targettarget", "focustarget" }) do WatchAdd(t) end
for i = 1, 5 do WatchAdd(ARENA[i]) end
for i = 1, 4 do WatchAdd(PARTY_TARGET[i]); TW.child["party" .. i] = PARTY_TARGET[i] end
TW.fixedN = TW.n          -- v4.7.0: the poll walks these, raid targets up to the raid size, and the live plates
for i = 1, 40 do WatchAdd(RAID_TARGET[i]); TW.child["raid" .. i] = RAID_TARGET[i] end
for i = 1, 40 do WatchAdd("nameplate" .. i) end
TW.child.target, TW.child.focus = "targettarget", "focustarget"

local function SB(fn, ...)   -- true / false / nil (nil = secret, error or unknown: never eligible)
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then return nil end
    return v and true or false
end

-- returns true when the token exists (the poll sleeps when nothing exists)
local function CheckToken(T)
    if SB(UnitExists, T) ~= true then return false end
    local tt = TW.targetOf[T]
    if not tt then return true end
    if SB(UnitExists, tt) ~= true then return true end
    if SB(UnitIsUnit, tt, "player") ~= true then return true end      -- secret answer: not counted
    if SB(UnitIsPlayer, T) ~= true then return true end
    if SB(UnitIsDeadOrGhost, T) == true then return true end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(T)) then return true end  -- friends, party / raid, same faction
    local name = PD.SafeUnitName and PD.SafeUnitName(T)
    local raw = PD.SafeUnitGUID and PD.SafeUnitGUID(T)
    if type(name) ~= "string" or type(raw) ~= "string" then return true end
    local guid = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(raw) or raw
    if not guid or guid == PD.playerGUID then return true end
    TW.checks = TW.checks + 1
    local RJ = PD.radar and PD.radar.job                          -- v4.5.8: the locator draws this one
    if RJ and not RJ.active and not RJ:IsCancelled() then RJ:Resume() end
    local _, class = SV(UnitClass, T)
    local _, race = SV(UnitRace, T)
    local level = PD.DisplayLevel and SV(PD.DisplayLevel, T)
    if PD.RecordEnemy then pcall(PD.RecordEnemy, name, guid, class, level, race) end
    if PD.NoteKillerCandidate then pcall(PD.NoteKillerCandidate, T, guid, name) end
    if PD.RingNoteUnit then pcall(PD.RingNoteUnit, T, guid, name, class, level, race, "targeting") end   -- v4.7.5 360 ring
    local zt = PD.GetZoneThreatLevel and PD.GetZoneThreatLevel()
    if PD.AlertTargeting and PD.AlertTargeting(T, name, class, level, race, zt) then
        TW.alerts = TW.alerts + 1
        if PD.ReplayNote then PD.ReplayNote("T", name) end   -- v4.7.0 fight replay
    end
    return true
end
TW.CheckToken = CheckToken

local function TickWatch()
    TW.polls = TW.polls + 1
    local seen = false
    local tokens = TW.tokens
    local PS = PD.plates
    if not PS then
        for i = 1, TW.n do
            local ok, exists = pcall(CheckToken, tokens[i])
            if ok and exists then seen = true end
        end
        TW.walked = (TW.walked or 0) + TW.n
        if not seen then return PD.DRIVER_SLEEP end
        return
    end
    -- v4.7.0: fixed tokens, raid targets of the raid members that exist, live plates
    local walked = TW.fixedN
    for i = 1, TW.fixedN do
        local ok, exists = pcall(CheckToken, tokens[i])
        if ok and exists then seen = true end
    end
    local nRaid = (IsInRaid and SV(IsInRaid)) and (SV(GetNumGroupMembers) or 0) or 0
    if type(nRaid) ~= "number" then nRaid = 0 end
    if nRaid > 40 then nRaid = 40 end
    for i = 1, nRaid do
        local ok, exists = pcall(CheckToken, RAID_TARGET[i])
        if ok and exists then seen = true end
    end
    for k = 1, PS.n do
        local ok, exists = pcall(CheckToken, PS.list[k])
        if ok and exists then seen = true end
    end
    TW.walked = (TW.walked or 0) + walked + nRaid + PS.n
    if not seen then return PD.DRIVER_SLEEP end
end
TW.Tick = TickWatch
if PD.DriverEvery then TW.job = PD.DriverEvery("target watch", 0.5, TickWatch, nil, true) end
local function WatchWake() if TW.job then TW.job:Resume() end end
-- one unit's target changed: that unit (if watched) and the token it now points at
local function WatchOnUnitTarget(x)
    if TW.watched[x] then pcall(CheckToken, x) end
    local c = TW.child[x]
    if c then pcall(CheckToken, c) end
    WatchWake()
end
function PD.TargetWatchStatus()
    return "target watch: " .. TW.n .. " tokens, " .. TW.alerts .. " alerts, " .. TW.polls .. " polls"
        .. (TW.job and (TW.job.active and ", polling" or ", asleep") or ", no driver")
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local RANGE_REASSERT = { nameplateMaxDistance = true, nameplatePlayerMaxDistance = true, nameplateShowEnemies = true, nameplateShowAll = true }
local RANGE_CVAR_SET = { nameplateMaxDistance = true, nameplatePlayerMaxDistance = true, nameplateShowEnemies = true, nameplateShowAll = true, nameplateShowOffscreen = true }
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:RegisterEvent("UNIT_TARGET")
frame:RegisterEvent("PLAYER_TARGET_CHANGED")
frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
frame:RegisterEvent("PLAYER_FOCUS_CHANGED")
frame:RegisterEvent("ARENA_OPPONENT_UPDATE")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("CVAR_UPDATE")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_ENTERING_WORLD" then
        pcall(PD.DetectionRangeApply, "login")
        pcall(PD.DetectionOffscreenApply, "login")
        WatchWake()
        -- plates the client already has at login / reload are processed once the boost settled
        if PD.DriverAfter and PD.FullResync then PD.DriverAfter(2.0, PD.FullResync, "login plates") end
    elseif event == "PLAYER_REGEN_ENABLED" then
        frame:UnregisterEvent("PLAYER_REGEN_ENABLED")
        local what = DR.pending
        DR.pending = nil
        if what == "restore" then pcall(PD.DetectionRangeRestore, "combat ended")
        elseif what == "apply" then pcall(PD.DetectionRangeApply, "combat ended") end
        if DR.pendingOff then pcall(PD.DetectionOffscreenApply, "combat ended") end
        if PD.hiddenPlates then PD.hiddenPlates.pending = nil end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        pcall(SightUnit, "mouseover")
        pcall(CheckToken, "mouseover"); WatchWake()
    elseif event == "UNIT_TARGET" then
        if IsSecret(arg1) or type(arg1) ~= "string" then return end
        local t = TARGET_OF[arg1]
        if t then pcall(SightUnit, t) end
        WatchOnUnitTarget(arg1)
    elseif event == "PLAYER_TARGET_CHANGED" then
        WatchOnUnitTarget("target")
        if PD.radar and PD.radar.job and not PD.radar.job:IsCancelled() then PD.radar.job:Resume() end   -- v4.5.8 locator
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        if type(arg1) == "string" and not IsSecret(arg1) and TW.watched[arg1] then pcall(CheckToken, arg1) end
        WatchWake()
    elseif event == "PLAYER_FOCUS_CHANGED" then
        pcall(SightUnit, "focus"); pcall(SightUnit, "focustarget")
        WatchOnUnitTarget("focus")
    elseif event == "ARENA_OPPONENT_UPDATE" then
        if type(arg1) == "string" and not IsSecret(arg1) and VIA[arg1] == VIA.arena then pcall(SightUnit, arg1); pcall(CheckToken, arg1) end
        WatchWake()
    elseif event == "GROUP_ROSTER_UPDATE" then
        SightGroupTargets()
        WatchWake()
    elseif event == "CVAR_UPDATE" then
        -- someone (the user, another addon, the options panel) changed a plate CVar: re-read plates
        if type(arg1) == "string" and not IsSecret(arg1) and RANGE_CVAR_SET[arg1] and PD.LiveRequestResync then
            pcall(PD.LiveRequestResync, "cvar " .. arg1)
        end
        -- v4.7.4: if the user (not PD) toggled nameplateShowEnemies, remember
        -- that intent. Hidden-plate mode uses it; we still keep the CVar on
        -- so boxes have a plate to anchor to.
        if type(arg1) == "string" and not IsSecret(arg1) and arg1 == "nameplateShowEnemies" and not DR.applying then
            local cur = CGet(arg1)
            if PD.HiddenPlatesOnOutsideCVar then pcall(PD.HiddenPlatesOnOutsideCVar, arg1, cur) end
        end
        -- v4.5.8: while the boost is on, enemy plates switched off (the V key, the
        -- options panel, another addon) or a distance lowered from outside is put
        -- back: out of combat at once, else queued until combat ends.
        if type(arg1) == "string" and not IsSecret(arg1) and RANGE_REASSERT[arg1] and not DR.applying
            and Setting("detectionRangeBoost") ~= false and DR.applied then
            local cur = CGet(arg1)
            local off
            if arg1 == "nameplateShowEnemies" or arg1 == "nameplateShowAll" then off = cur ~= nil and cur ~= "1"
            else off = cur ~= nil and DR.effective[arg1] ~= nil and tonumber(cur) ~= nil and tonumber(DR.effective[arg1]) ~= nil
                and tonumber(cur) < tonumber(DR.effective[arg1]) end
            if off then
                DR.reasserts = DR.reasserts + 1
                -- v4.7.4: when hidden-plate mode will absorb this, stay quiet
                -- (the CVar is still put back so boxes work).
                local quiet = PD.HiddenPlatesWanted and PD.HiddenPlatesWanted()
                if DR.reasserts == 1 and PD.ChatImportant and not quiet then
                    PD.ChatImportant("Enemy nameplates / range were changed outside PlayerDetector; switched back so enemy players are detected early (/pd range default to stop).")
                end
                if InCombat() then
                    Defer("apply")
                    if PD.hiddenPlates then PD.hiddenPlates.pending = true end
                else
                    pcall(PD.DetectionRangeApply, "reassert")
                end
            elseif arg1 == "nameplateShowEnemies" and PD.HiddenPlatesUpdate then
                -- user turned plates back on: show Blizzard visuals again
                pcall(PD.HiddenPlatesUpdate)
            end
        end
    end
end)

----------------------------------------------------------------------
-- /pd range [max|default|<yards>]
----------------------------------------------------------------------
if PD.RegisterCommand then
    PD.RegisterCommand("range", function(args)
        local a = args[2]
        local st = PD.db and PD.db.settings
        if not st then return end
        local result
        if a == "offscreen" then
            local b = args[3]
            if b == "on" or b == "off" then
                st.offscreenPlates = (b == "on")
                local r = PD.DetectionOffscreenApply("command")
                if r == "deferred" then PD.Reply("In combat: the off-screen plate setting changes when combat ends.") end
            end
            PD.Reply("Off-screen plates (targeted / attackers behind the camera): " .. (st.offscreenPlates == false and "off" or "on")
                .. " | nameplateShowOffscreen " .. tostring(CGet(OFFSCREEN_CVAR) or "n/a") .. " | " .. PD.TargetWatchStatus())
            return
        elseif a == "max" then
            st.detectionRangeBoost, st.detectionRange = true, "max"
            result = PD.DetectionRangeApply("command")
        elseif a == "default" or a == "off" then
            st.detectionRangeBoost = false
            result = PD.DetectionRangeRestore("command")
        elseif tonumber(a) then
            st.detectionRangeBoost, st.detectionRange = true, tonumber(a)
            result = PD.DetectionRangeApply("command")
        elseif a and a ~= "" then
            PD.Reply("Usage: /pd range [max|default|<" .. RANGE_MIN .. "-" .. RANGE_MAX .. ">]")
            return
        end
        if result == "deferred" then PD.Reply("In combat: the nameplate range changes when combat ends.") end
        PD.Reply(PD.DetectionRangeStatus())
    end, { "  /pd range [max|default|<yards>] - nameplate detection range (default restores your own values)",
      "  /pd range offscreen [on|off] - keep nameplates of units behind the camera that fight you (targeted / ON YOU alerts)" })
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("DetectionRange.lua") end end
