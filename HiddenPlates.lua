----------------------------------------------------------------------
-- PlayerDetector v4.7.4 - boxes while the user has enemy plates off
--
-- Detection still needs a nameplate token (the box is anchored to it).
-- When the user has turned enemy plates off (the V key, the interface
-- options, or the CVar was already 0 before PD forced it on) and the
-- option boxesWithoutPlates is on (the default), PD keeps the needed
-- CVars on so the client still creates plates, but makes Blizzard's
-- enemy-plate visuals invisible: UnitFrame alpha is set to 0.
--
-- All enemy plates are hidden, not only enemy players. The V key turns
-- off every enemy plate (mobs included); bringing those CVars back
-- without hiding NPC plates would put mob nameplates back on screen.
-- Friendly plates are left alone. We never SetAlpha on the plate root
-- (a box in the plate-parent fallback would inherit it); only UnitFrame.
-- Boxes themselves live on PD.highlightLayer and are only ANCHORED to
-- the plate, so they keep their own alpha.
--
-- Forbidden plates (GetNamePlateForUnit nil, or IsForbidden, typical in
-- some instances) are not touched. They are counted and skipped; the
-- existing box code already cannot attach to them.
--
-- CVars are never written in combat (DetectionRange queues until
-- PLAYER_REGEN_ENABLED). Alpha changes are not protected and may run
-- in combat, always under pcall. No hook of secure Blizzard nameplate
-- drivers: NAME_PLATE_UNIT_ADDED / REMOVED plus a one-time HookScript
-- OnShow on the UnitFrame we already have, and only SetAlpha.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before HiddenPlates.lua!") end

local HP = PD.hiddenPlates or {
    active = false,       -- hiding Blizzard visuals right now
    hidden = 0,           -- plates currently visually hidden
    forbidden = 0,        -- skipped because we cannot touch them
    applied = 0,          -- successful hides this session
    restores = 0,
    pending = false,      -- a CVar write is waiting for combat to end
}
PD.hiddenPlates = HP

local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) then return nil end
    return a, b
end
local function Setting(k)
    return PD.GetSetting and PD.GetSetting(k)
end
local function CGet(name)
    if PD.DetectionCVarGet then return PD.DetectionCVarGet(name) end
    local ns = rawget(_G, "C_CVar")
    local fn = (type(ns) == "table" and ns.GetCVar) or rawget(_G, "GetCVar")
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, name)
    if not ok or IsSecret(v) or v == nil then return nil end
    return tostring(v)
end

-- True when we should hide Blizzard's enemy-plate visuals.
function PD.HiddenPlatesWanted()
    if Setting("boxesWithoutPlates") == false then return false end
    local db = PD.db
    if not db or db.userWantsEnemyPlates ~= false then return false end
    return true
end

-- Capture the user's intent from a CVar value. Called before PD writes
-- CVars, and on CVAR_UPDATE when we are not the writer.
function PD.HiddenPlatesCaptureIntent(cvarValue, force)
    if not PD.db then return end
    if (not force) and PD.db.userWantsEnemyPlates ~= nil then
        -- already known, unless this is an outside CVAR_UPDATE (force)
    else
        if cvarValue == nil then return end
        PD.db.userWantsEnemyPlates = (tostring(cvarValue) == "1")
    end
end

-- First time: prefer the value saved before PD ever forced the CVar on.
function PD.HiddenPlatesInitIntent()
    if not PD.db or PD.db.userWantsEnemyPlates ~= nil then return PD.db and PD.db.userWantsEnemyPlates end
    local saved = PD.db.rangeBoostSaved
    local v = (type(saved) == "table" and saved.nameplateShowEnemies) or CGet("nameplateShowEnemies")
    if v ~= nil then
        PD.db.userWantsEnemyPlates = (tostring(v) == "1")
    end
    return PD.db.userWantsEnemyPlates
end

-- An outside CVAR_UPDATE for nameplateShowEnemies (PD is not applying).
function PD.HiddenPlatesOnOutsideCVar(name, value)
    if name ~= "nameplateShowEnemies" then return end
    if value == nil then return end
    if not PD.db then return end
    PD.db.userWantsEnemyPlates = (tostring(value) == "1")
end

local function IsEnemyUnit(unit)
    if not unit then return false end
    if SV(UnitIsUnit, unit, "player") then return false end
    if PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit) then return true end
    if PD.IsGroupMember and PD.IsGroupMember(unit) then return false end
    if UnitCanAttack and SV(UnitCanAttack, "player", unit) == true then return true end
    if UnitIsEnemy and SV(UnitIsEnemy, unit, "player") == true then return true end
    local reaction = UnitReaction and SV(UnitReaction, unit, "player")
    if type(reaction) == "number" and reaction <= 2 then return true end
    return false
end

-- Resolve a nameplate we are allowed to touch. Returns plate or nil, reason.
function PD.HiddenPlatesGetFrame(unit)
    if not unit or not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then
        return nil, "no api"
    end
    local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if ok and plate then
        if PD.IsForbiddenFrame and PD.IsForbiddenFrame(plate) then
            return nil, "forbidden"
        end
        return plate, nil
    end
    local ok2, plate2 = pcall(C_NamePlate.GetNamePlateForUnit, unit, true)
    if ok2 and plate2 then
        return nil, "forbidden"
    end
    return nil, "none"
end

local function UnitFrameOf(plate)
    if not plate then return nil end
    local uf = plate.UnitFrame
    if type(uf) ~= "table" then return nil end
    if PD.IsForbiddenFrame and PD.IsForbiddenFrame(uf) then return nil end
    return uf
end

-- Shared OnShow hook (one function, never a per-plate closure).
function PD.HiddenPlatesOnUnitFrameShow(uf)
    if not uf or not uf._pdVisualHidden then return end
    if PD.HiddenPlatesWanted() then
        pcall(uf.SetAlpha, uf, 0)
    end
end

local function HideUnitFrame(uf)
    if not uf then return false end
    if uf._pdHiddenAlpha == nil then
        local ok, a = pcall(function() return uf:GetAlpha() end)
        uf._pdHiddenAlpha = (ok and type(a) == "number" and a) or 1
    end
    local ok = pcall(uf.SetAlpha, uf, 0)
    if not ok then return false end
    uf._pdVisualHidden = true
    if not uf._pdHiddenHooked and uf.HookScript then
        -- HookScript, not a hook of a secure nameplate driver.
        local hooked = pcall(uf.HookScript, uf, "OnShow", PD.HiddenPlatesOnUnitFrameShow)
        if hooked then uf._pdHiddenHooked = true end
    end
    return true
end

local function RestoreUnitFrame(uf)
    if not uf or not uf._pdVisualHidden then return false end
    local a = uf._pdHiddenAlpha
    if type(a) ~= "number" then a = 1 end
    local ok = pcall(uf.SetAlpha, uf, a)
    uf._pdVisualHidden = nil
    uf._pdHiddenAlpha = nil
    if ok then HP.restores = (HP.restores or 0) + 1 end
    return ok and true or false
end

function PD.HiddenPlatesApplyUnit(unit)
    if not unit then return "no unit" end
    local plate, why = PD.HiddenPlatesGetFrame(unit)
    if not plate then
        if why == "forbidden" then
            HP.forbidden = (HP.forbidden or 0) + 1
            HP.lastForbidden = unit
        end
        return why or "none"
    end
    if not IsEnemyUnit(unit) then
        local uf = UnitFrameOf(plate)
        if uf then RestoreUnitFrame(uf) end
        return "friendly"
    end
    local uf = UnitFrameOf(plate)
    if not uf then
        -- No UnitFrame we can touch: do not SetAlpha on the plate root
        -- (our box may be parented to it in the fallback path).
        HP.noUnitFrame = (HP.noUnitFrame or 0) + 1
        return "no UnitFrame"
    end
    if HideUnitFrame(uf) then
        if not uf._pdHiddenCounted then
            uf._pdHiddenCounted = true
            HP.hidden = (HP.hidden or 0) + 1
            HP.applied = (HP.applied or 0) + 1
        end
        return "hidden"
    end
    return "failed"
end

function PD.HiddenPlatesRestoreUnit(unit)
    local plate, why = PD.HiddenPlatesGetFrame(unit)
    if not plate then return why or "none" end
    local uf = UnitFrameOf(plate)
    if uf and uf._pdHiddenCounted then
        uf._pdHiddenCounted = nil
        if (HP.hidden or 0) > 0 then HP.hidden = HP.hidden - 1 end
    end
    if uf then RestoreUnitFrame(uf) end
    return "restored"
end

local function EachPlateUnit(fn)
    local PS = PD.plates
    if PS and type(PS.n) == "number" and type(PS.list) == "table" then
        for k = 1, PS.n do
            local unit = PS.list[k]
            if unit then fn(unit) end
        end
        return
    end
    -- Fallback: walk the usual tokens (static strings, no allocation).
    local tokens = PD.PLATE_TOKENS
    if type(tokens) == "table" then
        for i = 1, 40 do
            local unit = tokens[i]
            if unit then fn(unit) end
        end
    end
end

function PD.HiddenPlatesUpdate()
    PD.HiddenPlatesInitIntent()
    local want = PD.HiddenPlatesWanted()
    HP.active = want and true or false
    EachPlateUnit(function(unit)
        if want then
            PD.HiddenPlatesApplyUnit(unit)
        else
            PD.HiddenPlatesRestoreUnit(unit)
        end
    end)
    return HP.active
end

function PD.HiddenPlatesRestoreAll()
    EachPlateUnit(function(unit) PD.HiddenPlatesRestoreUnit(unit) end)
    HP.active = false
    HP.hidden = 0
end

function PD.HiddenPlatesStatusLine()
    local wantUser = PD.db and PD.db.userWantsEnemyPlates
    local opt = Setting("boxesWithoutPlates") ~= false
    local vis
    if not opt then
        vis = "Blizzard plates (option off)"
    elseif wantUser == false then
        vis = HP.active and "hidden (you have enemy plates off; boxes still use them)" or "will hide when plates exist"
    else
        vis = "visible (you have enemy plates on)"
    end
    return "Enemy plate visuals: " .. vis
        .. " | nameplateShowEnemies " .. tostring(CGet("nameplateShowEnemies") or "?")
        .. " | hidden " .. tostring(HP.hidden or 0)
        .. ((HP.forbidden or 0) > 0 and (" | forbidden skipped " .. HP.forbidden) or "")
        .. (HP.pending and " | CVar change queued until combat ends" or "")
        .. " (/pd plates hidden " .. (opt and "off" or "on") .. ")."
end

-- Events: apply/restore on add/remove so reused plates do not stay hidden.
local ev = CreateFrame("Frame")
pcall(ev.RegisterEvent, ev, "NAME_PLATE_UNIT_ADDED")
pcall(ev.RegisterEvent, ev, "NAME_PLATE_UNIT_REMOVED")
pcall(ev.RegisterEvent, ev, "PLAYER_ENTERING_WORLD")
pcall(ev.RegisterEvent, ev, "PLAYER_LOGIN")
ev:SetScript("OnEvent", function(_, event, unit)
    if event == "NAME_PLATE_UNIT_ADDED" then
        if type(unit) == "string" and not IsSecret(unit) then
            if PD.HiddenPlatesWanted() then
                PD.HiddenPlatesApplyUnit(unit)
            else
                PD.HiddenPlatesRestoreUnit(unit)
            end
        end
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        if type(unit) == "string" and not IsSecret(unit) then
            PD.HiddenPlatesRestoreUnit(unit)
        end
    else
        PD.HiddenPlatesInitIntent()
        PD.HiddenPlatesUpdate()
    end
end)

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("hidden-plates-intent", function()
        PD.HiddenPlatesInitIntent()
    end)
end

if PD.RegisterCommand then
    PD.RegisterCommand("plates", function(args, msg)
        local rest = PD.SlashRest and PD.SlashRest(msg, 1) or ""
        rest = type(rest) == "string" and rest:lower() or ""
        local what, flag = rest:match("^(%S+)%s+(%S+)$")
        if what == "hidden" and (flag == "on" or flag == "off") then
            if PD.SetSetting then PD.SetSetting("boxesWithoutPlates", flag == "on") end
            PD.HiddenPlatesUpdate()
            PD.Reply(flag == "on"
                and "Boxes stay up when you turn enemy nameplates off: Blizzard's plate visuals are hidden, the boxes keep their position."
                or "Hidden-plate mode off: Blizzard enemy nameplates are left visible when they are on.")
            return
        end
        PD.Reply(PD.HiddenPlatesStatusLine())
    end, {
        "  /pd plates              - Whether Blizzard enemy plates are hidden so boxes can still show",
        "  /pd plates hidden on|off - Keep boxes when you turn enemy nameplates off (on by default)",
    })
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("HiddenPlates.lua") end end
