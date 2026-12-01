----------------------------------------------------------------------
-- PlayerDetector v4.0 - PvP Module
-- Healer and high-threat target callout system
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before PvP.lua!") end

-- PvP state tracking
PD.pvpCallouts = {}  -- [guid] = { name, class, spec, role, lastCallout, eliminated }
PD.healerCalloutCooldown = 15  -- Announce healers every 15 seconds
PD.lastBGCallout = 0

----------------------------------------------------------------------
-- Healer spec detection
----------------------------------------------------------------------
local HEALER_SPECS = {
    ["PALADIN:Holy"] = true,
    ["PALADIN:Holy/Prot"] = true,
    ["PRIEST:Discipline"] = true,
    ["PRIEST:Holy"] = true,
    ["PRIEST:Disc/Holy"] = true,
    ["SHAMAN:Restoration"] = true,
    ["SHAMAN:Ele/Resto"] = true,
    ["SHAMAN:Enh/Resto"] = true,
    ["DRUID:Restoration"] = true,
    ["DRUID:Restokin"] = true,
    ["DRUID:Dreamstate"] = true,
}

----------------------------------------------------------------------
-- Check if a unit is a healer
----------------------------------------------------------------------
function PD.IsHealer(class, spec)
    if not class then return false end
    local key = class .. ":" .. (spec or "Unknown")
    return HEALER_SPECS[key] == true
end

----------------------------------------------------------------------
-- Check if we're in a battleground or arena
----------------------------------------------------------------------
function PD.IsInPvPInstance()
    local inInstance, instanceType = IsInInstance()
    return inInstance and (instanceType == "pvp" or instanceType == "arena")
end

----------------------------------------------------------------------
-- Announce target in /s and /bg (throttled)
----------------------------------------------------------------------
function PD.AnnounceTarget(name, class, spec, role, isHealer, priority)
    if not name then
        PD.Debug("AnnounceTarget: no name provided")
        return
    end

    local now = time()
    local guid = PD.guidByName[name]
    if not guid then
        if PD.debugMode then PD.Debug("AnnounceTarget: no GUID for " .. name) end
        return
    end

    -- Check if already eliminated
    local callout = PD.pvpCallouts[guid]
    if callout and callout.eliminated then
        if PD.debugMode then PD.Debug("AnnounceTarget: " .. name .. " already eliminated") end
        return  -- Don't announce eliminated targets
    end

    -- Check cooldown
    if callout and callout.lastCallout then
        local elapsed = now - callout.lastCallout
        if elapsed < PD.healerCalloutCooldown then
            PD.Debug(string.format("AnnounceTarget: %s on cooldown (%.1fs left)", name, PD.healerCalloutCooldown - elapsed))
            return  -- Still on cooldown
        end
    end

    -- Build message
    local msg = ""
    if isHealer then
        msg = "HEALER: "
    elseif priority >= 8 then
        msg = "HIGH PRIORITY: "
    else
        msg = "Target: "
    end

    msg = msg .. name
    if spec and spec ~= "Unknown" then
        msg = msg .. " [" .. spec .. "]"
    elseif class then
        msg = msg .. " [" .. class .. "]"
    end

    -- Send to /say (protected - may fail in combat or if player hasn't spoken)
    local sayOk, sayErr = pcall(SendChatMessage, msg, "SAY")
    if not sayOk then
        if PD.debugMode then PD.Debug("Failed to send SAY: " .. tostring(sayErr)) end
    else
        if PD.debugMode then PD.Debug("Sent to /say: " .. msg) end
    end

    -- Send to /bg if in battleground
    if PD.IsInPvPInstance() then
        local bgThrottle = 5  -- Throttle BG chat more aggressively
        if now - PD.lastBGCallout >= bgThrottle then
            local bgOk, bgErr = pcall(SendChatMessage, msg, "INSTANCE_CHAT")
            if not bgOk then
                if PD.debugMode then PD.Debug("Failed to send INSTANCE_CHAT: " .. tostring(bgErr)) end
            else
                PD.lastBGCallout = now
                if PD.debugMode then PD.Debug("Sent to BG chat: " .. msg) end
            end
        else
            PD.Debug(string.format("BG chat on cooldown (%.1fs left)", bgThrottle - (now - PD.lastBGCallout)))
        end
    end

    -- Update tracking
    if not callout then
        callout = {
            name = name,
            class = class,
            spec = spec,
            role = role,
            lastCallout = now,
            eliminated = false
        }
        PD.pvpCallouts[guid] = callout
    else
        callout.lastCallout = now
    end

    -- Visual feedback
    local classColor = PD.GetClassColor(class or "UNKNOWN")
    PD.Print(PD.ColorText("PVP CALLOUT: ", 1, 0.5, 0) .. classColor .. name .. "|r" .. (spec and " [" .. spec .. "]" or ""))
    if PD.debugMode then PD.Debug("Announced " .. (isHealer and "HEALER" or "target") .. ": " .. name .. " (class=" .. tostring(class) .. " spec=" .. tostring(spec) .. ")") end
end


function PD.MarkEliminated(name, guid)
    if not guid then
        guid = PD.guidByName and PD.guidByName[name]
    end
    if not guid then return end

    local callout = PD.pvpCallouts and PD.pvpCallouts[guid]
    if not callout then
        -- If no callout exists, create a minimal one
        callout = callout or { name = name, class = nil, spec = nil, eliminated = false }
        if PD.pvpCallouts then PD.pvpCallouts[guid] = callout end
    end
    if not callout.eliminated then
        callout.eliminated = true

        -- Announce elimination (only for healers)
        if PD.IsHealer and PD.IsHealer(callout.class, callout.spec) then
            local msg = "HEALER DOWN: " .. name
            SendChatMessage(msg, "SAY")
            if PD.IsInPvPInstance and PD.IsInPvPInstance() then
                SendChatMessage(msg, "INSTANCE_CHAT")
                PD.lastBGCallout = time()
            end

            local classColor = PD.GetClassColor and PD.GetClassColor(callout.class or "UNKNOWN") or ""
            if PD.Print and PD.ColorText then
                PD.Print(PD.ColorText("HEALER DOWN: ", 0, 1, 0) .. classColor .. name .. "|r")
            end
        end
    end
end

-- Reset callout when target comes back to life
----------------------------------------------------------------------
function PD.ResetCallout(name, guid)
    if not guid then
        guid = PD.guidByName[name]
    end
    if not guid then return end

    local callout = PD.pvpCallouts[guid]
    if callout and callout.eliminated then
        callout.eliminated = false
        callout.lastCallout = 0  -- Allow immediate re-callout
    end
end

----------------------------------------------------------------------
-- Check if a player is currently visible on a nameplate
----------------------------------------------------------------------
function PD.IsOnNameplate(name)
    if not name then return false end

    for i = 1, 40 do
        local unit = "nameplate" .. i
        if UnitExists(unit) and UnitIsPlayer(unit) then
            local unitName = UnitName(unit)
            if unitName == name then
                return true, unit
            end
        end
    end

    return false, nil
end

----------------------------------------------------------------------
-- Auto-callout healers and high priority targets
----------------------------------------------------------------------
local CALLOUT_TOKENS = {}
for i = 1, 40 do CALLOUT_TOKENS[i] = "nameplate" .. i end
function PD.AutoCalloutTargets()
    -- Only in PvP environments
    if not PD.IsInPvPInstance() and not PD.IsInDangerZone() then
        PD.Debug("AutoCalloutTargets: Not in PvP environment")
        return
    end

    if PD.debugMode then PD.Debug("AutoCalloutTargets: Scanning for healers...") end

    local healerCount = 0

    -- Scan nameplates directly (only announce visible enemies)
    -- v4.4.1: precomputed tokens; secret-safe identity (a secret name/GUID
    -- must never become a table key); debug strings only in debug mode.
    local tokens = PD.PLATE_TOKENS or CALLOUT_TOKENS
    for i = 1, 40 do
        local unit = tokens[i]
        if UnitExists(unit) and PD.SafeUnitBool and PD.SafeUnitBool(UnitIsPlayer, unit) and PD.IsEnemyPlayer(unit) then
            local name = PD.SafeUnitName and PD.SafeUnitName(unit)
            local guid = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
            local enemy = (guid and PD.GetPlayerData(guid)) or (name and PD.GetPlayerData(name))

            if enemy and enemy.guid and enemy.class and enemy.spec then
                if PD.debugMode then PD.Debug(string.format("  Checking nameplate %s: class=%s, spec=%s",
                    tostring(name), tostring(enemy.class), tostring(enemy.spec))) end

                -- Check if healer (ONLY with confirmed spec)
                local isHealer = PD.IsHealer(enemy.class, enemy.spec)
                if PD.debugMode then PD.Debug(string.format("    IsHealer check: %s:%s = %s",
                    enemy.class, enemy.spec, tostring(isHealer))) end

                -- Get priority score
                local priority = 5
                if PD.GetTargetPriority then
                    priority = PD.GetTargetPriority(enemy.class, enemy.spec)
                end

                -- Call out ONLY healers with visible nameplates
                if isHealer then
                    healerCount = healerCount + 1
                    if PD.debugMode then PD.Debug("  HEALER FOUND ON NAMEPLATE: " .. name) end
                    PD.AnnounceTarget(name, enemy.class, enemy.spec, enemy.role, true, priority)
                end
            end
        end
    end

    if PD.debugMode then PD.Debug(string.format("AutoCalloutTargets: Found %d healers on nameplates", healerCount)) end
end

----------------------------------------------------------------------
-- Hook into combat log to detect kills
----------------------------------------------------------------------
local originalOnCombatLog = PD.OnCombatLog

function PD.OnCombatLog()
    -- Call original handler
    if originalOnCombatLog then
        originalOnCombatLog()
    end

    -- Check for unit deaths
    -- CombatLogGetCurrentEventInfo is absent on Forever; UNIT_DIED eliminations are
    -- handled by ForeverAttribution.lua instead.
    local combatLogFunc = rawget(_G, "CombatLogGetCurrentEventInfo")
    if not combatLogFunc then return end
    local _, event, _, sourceGUID, sourceName, _, _, destGUID, destName = combatLogFunc()

    if event == "UNIT_DIED" and destGUID and destName then
        -- Check if it's a player
        if destGUID:match("^Player") then
            -- Mark as eliminated
            PD.MarkEliminated(destName, destGUID)
        end
    end

    -- Check for resurrections or respawns
    if event == "SPELL_RESURRECT" or event == "SPELL_AURA_APPLIED" then
        if destGUID and destName and destGUID:match("^Player") then
            -- Reset callout status
            PD.ResetCallout(destName, destGUID)
        end
    end
end

----------------------------------------------------------------------
-- Start auto-callout ticker
----------------------------------------------------------------------
function PD.PvPCalloutTick()
    if PD.live and (PD.live.plateCount or 0) <= 0 then return PD.DRIVER_SLEEP end
    PD.AutoCalloutTargets()
end
function PD.InitPvPCallouts()
    if not PD.pvpCalloutTicker then
        -- v4.4.1: shared-driver job; sleeps with no nameplates (a new plate wakes it)
        PD.pvpCalloutTicker = PD.DriverEvery("pvp callouts", 2, PD.PvPCalloutTick)
        PD.Print("PvP module initialized - Auto-callouts enabled")
        PD.Debug("PvP ticker started (2s interval)")
    end
end

-- Initialize on load
C_Timer.After(2, function()
    if PD and PD.InitPvPCallouts then
        PD.InitPvPCallouts()
        if PD.Print then
            PD.Print("|cff00ff00[PvP Module]|r Loaded and initialized")
        end
    end
end)

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("PvP.lua") end end
