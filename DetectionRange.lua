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
-- Secret-safe throughout: every unit value goes through the Safe* helpers.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before DetectionRange.lua!") end

local RANGE_MIN, RANGE_MAX = 20, 60      -- requested ceiling; the client clamps (read back)
local RANGE_CVARS = { "nameplateMaxDistance", "nameplatePlayerMaxDistance" }
local SHOW_CVARS = { "nameplateShowEnemies", "nameplateShowAll" }
PD.RANGE_MIN, PD.RANGE_MAX = RANGE_MIN, RANGE_MAX

local DR = { pending = nil, applied = false, effective = {}, want = {}, sightN = 0,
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
    local want = tostring(PD.DetectionRangeTarget())
    local changed = false
    for _, c in ipairs(RANGE_CVARS) do
        local cur = CGet(c)
        if cur then   -- only CVars this client has
            if DR.want[c] ~= want or DR.effective[c] ~= cur then
                if tonumber(cur) ~= tonumber(want) then CSet(c, want); changed = true end
                DR.want[c] = want
                DR.effective[c] = CGet(c)
            end
        end
    end
    for _, c in ipairs(SHOW_CVARS) do
        local cur = CGet(c)
        if cur and cur ~= "1" then CSet(c, "1"); changed = true end
    end
    DR.applied = true
    if changed then ResyncSoon("range boost") end
    return changed and "applied" or "unchanged"
end

function PD.DetectionRangeRestore(reason)
    if not PD.db then return "no db" end
    local saved = PD.db.rangeBoostSaved
    if type(saved) ~= "table" then DR.applied = false; DR.pending = nil; return "nothing to restore" end
    if InCombat() then return Defer("restore") end
    DR.pending = nil
    for c, v in pairs(saved) do
        if type(c) == "string" and type(v) == "string" then CSet(c, v) end
    end
    PD.db.rangeBoostSaved = nil
    DR.applied = false
    for k in pairs(DR.want) do DR.want[k] = nil end
    for _, c in ipairs(RANGE_CVARS) do DR.effective[c] = CGet(c) end
    ResyncSoon("range restored")
    return "restored"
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
    return "Detection range: " .. mode .. " | " .. (#parts > 0 and table.concat(parts, ", ") or "nameplate CVars unreadable") .. orig
        .. (DR.pending and (" | " .. DR.pending .. " queued until combat ends") or "")
        .. " | enemy plates " .. tostring(CGet("nameplateShowEnemies") or "?")
        .. " | plate-less sightings " .. DR.stats.sightings .. " (" .. DR.stats.cards .. " cards)"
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
              party = "PARTY TARGET", raid = "RAID TARGET", arena = "ARENA" }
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
        if type(rec) == "table" and ((tonumber(rec.killedUs) or 0) > 0 or (tonumber(rec.weKilled) or 0) > 0) then
            pvp = "|cffff6060killed you " .. (tonumber(rec.killedUs) or 0) .. "x|r  |cff60ff60you killed " .. (tonumber(rec.weKilled) or 0) .. "x|r"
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
-- Events
----------------------------------------------------------------------
local RANGE_CVAR_SET = { nameplateMaxDistance = true, nameplatePlayerMaxDistance = true, nameplateShowEnemies = true, nameplateShowAll = true }
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
frame:RegisterEvent("UNIT_TARGET")
frame:RegisterEvent("PLAYER_FOCUS_CHANGED")
frame:RegisterEvent("ARENA_OPPONENT_UPDATE")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("CVAR_UPDATE")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_ENTERING_WORLD" then
        pcall(PD.DetectionRangeApply, "login")
        -- plates the client already has at login / reload are processed once the boost settled
        if PD.DriverAfter and PD.FullResync then PD.DriverAfter(2.0, PD.FullResync, "login plates") end
    elseif event == "PLAYER_REGEN_ENABLED" then
        frame:UnregisterEvent("PLAYER_REGEN_ENABLED")
        local what = DR.pending
        DR.pending = nil
        if what == "restore" then pcall(PD.DetectionRangeRestore, "combat ended")
        elseif what == "apply" then pcall(PD.DetectionRangeApply, "combat ended") end
    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        pcall(SightUnit, "mouseover")
    elseif event == "UNIT_TARGET" then
        if IsSecret(arg1) or type(arg1) ~= "string" then return end
        local t = TARGET_OF[arg1]
        if t then pcall(SightUnit, t) end
    elseif event == "PLAYER_FOCUS_CHANGED" then
        pcall(SightUnit, "focus"); pcall(SightUnit, "focustarget")
    elseif event == "ARENA_OPPONENT_UPDATE" then
        if type(arg1) == "string" and not IsSecret(arg1) and VIA[arg1] == VIA.arena then pcall(SightUnit, arg1) end
    elseif event == "GROUP_ROSTER_UPDATE" then
        SightGroupTargets()
    elseif event == "CVAR_UPDATE" then
        -- someone (the user, another addon, the options panel) changed a plate CVar: re-read plates
        if type(arg1) == "string" and not IsSecret(arg1) and RANGE_CVAR_SET[arg1] and PD.LiveRequestResync then
            pcall(PD.LiveRequestResync, "cvar " .. arg1)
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
        if a == "max" then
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
    end, { "  /pd range [max|default|<yards>] - nameplate detection range (default restores your own values)" })
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("DetectionRange.lua") end end
