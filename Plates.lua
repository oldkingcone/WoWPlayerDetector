----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - live plate set + adaptive polling (speed)
--
--  * PD.plates keeps the nameplate tokens that exist right now, maintained
--    by NAME_PLATE_UNIT_ADDED / _REMOVED (dense array, swap-remove, no
--    allocation). The nameplate scan, the target watch and the other plate
--    loops walk only these instead of nameplate1..40. The safety resync
--    still checks all 40 tokens and heals the set (a missed event can not
--    hide a plate for longer than one resync).
--  * Pace: fast (in combat or enemies near), normal, slow (resting or in a
--    sanctuary / excluded zone with no enemies). Jobs still sleep when idle.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Plates.lua!") end

local pcall, type = pcall, type
local P = PD.plates or { list = {}, num = {}, pos = {}, n = 0, adds = 0, removes = 0, heals = 0, rebuilds = 0 }
PD.plates = P
local NUM, TOKENS = {}, {}
for i = 1, 40 do TOKENS[i] = "nameplate" .. i; NUM[TOKENS[i]] = i end
P.NUM = NUM

local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end

function PD.PlateAdd(unit)
    local i = NUM[unit]
    if not i or P.pos[unit] then return false end
    local n = P.n + 1
    P.n = n
    P.list[n], P.num[n], P.pos[unit] = unit, i, n
    P.adds = P.adds + 1
    return true
end

function PD.PlateRemove(unit)
    local k = P.pos[unit]
    if not k then return false end
    local last = P.n
    local lu = P.list[last]
    P.list[k], P.num[k] = lu, P.num[last]
    P.pos[lu] = k
    P.list[last], P.num[last] = nil, nil
    P.pos[unit] = nil
    P.n = last - 1
    P.removes = P.removes + 1
    return true
end

-- the resync saw a token exist (or not): keep the set in step
function PD.PlateHeal(unit, exists)
    if exists then
        if PD.PlateAdd(unit) then P.heals = P.heals + 1 end
    elseif P.pos[unit] then
        PD.PlateRemove(unit); P.heals = P.heals + 1
    end
end

local function Exists(unit)
    local ok, v = pcall(UnitExists, unit)
    if not ok or IsSecret(v) then return false end
    return v and true or false
end
function PD.PlateRebuild()
    P.rebuilds = P.rebuilds + 1
    for i = 1, 40 do
        local u = TOKENS[i]
        PD.PlateHeal(u, Exists(u))
    end
    return P.n
end
function PD.PlateCount() return P.n end
function PD.PlateActive(unit) return P.pos[unit] ~= nil end

----------------------------------------------------------------------
-- Pace
----------------------------------------------------------------------
local PACE = PD.pace or { mode = "normal", changes = 0 }
PD.pace = PACE
PD.PACE_INTERVALS = {
    ["nameplate scan"] = { fast = 1.0, normal = 2.0, slow = 4.0 },
    ["target watch"]   = { fast = 0.35, normal = 0.5, slow = 1.5 },
    ["safety resync"]  = { fast = 0.75, normal = 0.75, slow = 2.0 },
    ["pvp callouts"]   = { fast = 2, normal = 2, slow = 5 },
}
local function SB(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then return nil end
    return v
end
function PD.PaceMode()
    if PD.GetSetting and PD.GetSetting("adaptivePolling") == false then return "normal" end
    local L = PD.live
    local enemies = L and (((L.lastEnemyCount or 0) > 0) or ((L.onMeCount or 0) > 0)) or false
    if SB(InCombatLockdown) or SB(UnitAffectingCombat, "player") or enemies then return "fast" end
    local zone = C_PvP and C_PvP.GetZonePVPInfo and SB(C_PvP.GetZonePVPInfo)
    local excluded = PD.IsInExcludedZone and SB(PD.IsInExcludedZone)
    if SB(IsResting) or zone == "sanctuary" or excluded then return "slow" end
    return "normal"
end
local jobScratch = {}
function PD.PaceUpdate()
    local mode = PD.PaceMode()
    if mode ~= PACE.mode then PACE.mode = mode; PACE.changes = PACE.changes + 1 end
    local J = jobScratch
    J["nameplate scan"] = PD.ticker
    J["target watch"] = PD.targetWatch and PD.targetWatch.job
    J["safety resync"] = PD.live and PD.live.safetyTicker
    J["pvp callouts"] = PD.pvpCalloutTicker
    for name, iv in pairs(PD.PACE_INTERVALS) do
        local j = J[name]
        local want = iv[mode]
        if j and type(j) == "table" and j.SetInterval and want and j.interval ~= want then j:SetInterval(want) end
    end
    return mode
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED", "PLAYER_UPDATE_RESTING", "ZONE_CHANGED_NEW_AREA" }) do pcall(ev.RegisterEvent, ev, e) end
ev:SetScript("OnEvent", function(_, event, unit)
    if event == "NAME_PLATE_UNIT_ADDED" then PD.PlateAdd(unit)
    elseif event == "NAME_PLATE_UNIT_REMOVED" then PD.PlateRemove(unit)
    else
        if event == "PLAYER_ENTERING_WORLD" then pcall(PD.PlateRebuild) end
        pcall(PD.PaceUpdate)
    end
end)

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Plates.lua") end end
