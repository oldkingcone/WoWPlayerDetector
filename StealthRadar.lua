----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - stealth radar
--
-- Evidence (no combat-log payload on Forever):
--   * the stealth casts / newly added stealth auras LiveCombat already
--     confirms (UNIT_SPELLCAST_SUCCEEDED, UNIT_AURA addedAuras), and
--   * an aura scan of the visible enemy units (live plates, target, focus,
--     mouseover) for a stealth aura, by spell name through
--     C_UnitAuras.GetAuraDataBySpellName (one call per name; a table only
--     when found), run with the nameplate scan.
-- The radar then shows "stealther nearby" with the last bearing: from the
-- unit's world position when the client gives one (the pointer follows as
-- you move and turn), else the screen bearing of its plate. It fades over
-- stealthRadarSeconds (default 20). No guessing from plates disappearing.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before StealthRadar.lua!") end

local SR = PD.stealthRadar or { active = false, notes = 0, scans = 0, scanHits = 0 }
PD.stealthRadar = SR

local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) or IsSecret(c) or IsSecret(d) then return nil end
    return a, b, c, d
end
local function Seconds()
    local s = tonumber(PD.GetSetting and PD.GetSetting("stealthRadarSeconds")) or 20
    if s < 5 then s = 5 elseif s > 120 then s = 120 end
    return s
end

-- the bearing source for unit U right now (world position, else screen angle)
local function Capture(unit)
    local ua, ub, _, um = SV(UnitPosition, unit)
    if type(ua) == "number" and type(ub) == "number" then return "world", ua, ub, um end
    local px, py
    if PD.LivePlateScreenPos then px, py = PD.LivePlateScreenPos(unit) end
    if type(px) == "number" and type(py) == "number" then
        local W, H = 1920, 1080
        if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
        return "screen", PD.LocatorScreenAngle and PD.LocatorScreenAngle(px, py, W / 2, H / 2) or nil
    end
    return nil
end

-- one confirmed piece of stealth evidence for an enemy player
function PD.StealthRadarNote(unit, name, class, spell, how)
    if PD.GetSetting and PD.GetSetting("stealthRadar") == false then return false end
    SR.notes = SR.notes + 1
    local src, a, b, m = Capture(unit)
    SR.active = true
    SR.name = (type(name) == "string" and not IsSecret(name)) and name or nil
    SR.class, SR.spell, SR.how, SR.at = class, spell, how, GetTime()
    SR.src = src
    if src == "world" then SR.ua, SR.ub, SR.um, SR.angle = a, b, m, nil
    else SR.ua, SR.ub, SR.um, SR.angle = nil, nil, nil, a end
    if PD.ReplayNote then PD.ReplayNote("X", SR.name) end
    if PD.GroupCallout and SR.name then PD.GroupCallout("stealth", SR.name, "Stealther nearby: " .. SR.name .. ((type(SR.class) == "string" and not IsSecret(SR.class)) and (" (" .. SR.class .. ")") or "")) end
    local job = PD.radar and PD.radar.job
    if job and not job.active and not job:IsCancelled() then job:Resume() end
    return true
end

-- angle (radians, radar convention) and alpha of the stealther pointer, or nil
function PD.StealthRadarBearing(pa, pb, pm, facing)
    if not SR.active then return nil end
    local age = GetTime() - (SR.at or 0)
    local life = Seconds()
    if age >= life then SR.active = false return nil end
    local alpha = 1 - age / life
    if SR.src == "world" and pa and facing and (pm == nil or SR.um == nil or pm == SR.um) and PD.LocatorWorldAngle then
        local ang = PD.LocatorWorldAngle(pa, pb, SR.ua, SR.ub, facing)
        if ang then SR.angle = ang end
    end
    return SR.angle, alpha
end

-- "Stealther nearby: Name (Vanish, 6 s ago)" or nil
function PD.StealthRadarText()
    if not SR.active then return nil end
    local age = math.floor(GetTime() - (SR.at or 0))
    return "Stealther nearby: " .. (SR.name or "enemy") .. " (" .. tostring(SR.spell or "stealth") .. ", " .. age .. " s ago"
        .. (SR.angle and "" or ", direction unknown") .. ")"
end
function PD.StealthRadarActive()
    if SR.active and GetTime() - (SR.at or 0) >= Seconds() then SR.active = false end
    return SR.active
end
function PD.StealthRadarClear() SR.active = false end

----------------------------------------------------------------------
-- aura scan of visible enemy units (run with the nameplate scan)
----------------------------------------------------------------------
local AURA_NAMES = { "Stealth", "Prowl", "Shadowmeld", "Invisibility", "Vanish" }
local auraLocal = {}
local FIXED = { "target", "focus", "mouseover" }
local lastHit = {}      -- unit token -> GetTime() of the last aura hit (static keys)
local function AuraName(n)
    local loc = auraLocal[n]
    if loc == nil then
        loc = n
        local ids = { Stealth = 1784, Prowl = 5215, Shadowmeld = 58984, Invisibility = 66, Vanish = 1856 }
        local nm = C_Spell and C_Spell.GetSpellName and SV(C_Spell.GetSpellName, ids[n])
        if type(nm) == "string" and nm ~= "" then loc = nm end
        auraLocal[n] = loc
    end
    return loc
end
local function ScanUnit(unit, now)
    if SV(UnitExists, unit) ~= true or SV(UnitIsPlayer, unit) ~= true then return false end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then return false end
    local get = C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName
    if type(get) ~= "function" then return false end
    for i = 1, #AURA_NAMES do
        local nm = AuraName(AURA_NAMES[i])
        local data = SV(get, unit, nm, "HELPFUL")
        if type(data) == "table" then
            if lastHit[unit] and now - lastHit[unit] < 8 then return true end
            lastHit[unit] = now
            SR.scanHits = SR.scanHits + 1
            local name = PD.SafeUnitName and PD.SafeUnitName(unit)
            local _, class = SV(UnitClass, unit)
            PD.StealthRadarNote(unit, name, class, nm, "aura scan")
            return true
        end
    end
    return false
end
function PD.StealthRadarScan()
    if PD.GetSetting and PD.GetSetting("stealthRadar") == false then return 0 end
    SR.scans = SR.scans + 1
    local now = GetTime()
    local hits = 0
    for i = 1, #FIXED do if ScanUnit(FIXED[i], now) then hits = hits + 1 end end
    local P = PD.plates
    if P then for k = 1, P.n do if ScanUnit(P.list[k], now) then hits = hits + 1 end end end
    return hits
end

PD.RegisterCommand("stealth", function()
    PD.Reply(PD.StealthRadarText() or ("Stealth radar: nothing in the last " .. Seconds() .. " s ("
        .. SR.notes .. " sightings, " .. SR.scanHits .. " from aura scans this session)."))
end, { "  /pd stealth          - Stealth radar: last stealther seen nearby and its bearing" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("StealthRadar.lua") end end
