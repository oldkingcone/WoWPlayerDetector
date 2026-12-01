----------------------------------------------------------------------
-- PlayerDetector - Forever attribution
-- "Who killed me" and "who did I kill" using only APIs that exist on the
-- WoW Forever 1.60.1 client (interface 16001).
--
-- Why this file exists:
--   * COMBAT_LOG_EVENT_UNFILTERED is a restricted callback event on Forever and
--     CombatLogGetCurrentEventInfo / C_CombatLog.GetCurrentEventInfo are not
--     present at runtime (only Blizzard's secure C_CombatLogSecure can read the
--     log). Combat.lua's PD.OnCombatLog therefore never sees an event, so
--     PD.lastDamageSource was never filled and no kill was ever recorded.
--   * Killer:  C_DeathRecap.GetRecapEvents() (the data behind the Death Recap
--     window) read right after PLAYER_DEAD. Fallback: the enemy players whose
--     nameplate was targeting you while UNIT_COMBAT reported hits on you.
--   * Kills:   PARTY_KILL(attackerGUID, targetGUID) + GetPlayerInfoByGUID.
--     Fallback when solo: CHAT_MSG_COMBAT_HONOR_GAIN honorable-kill text.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before ForeverAttribution.lua!") end

local IsSecretValue = issecretvalue

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function UsableString(v)
    return Usable(v) and type(v) == "string" and v ~= ""
end

local function IsPlayerGUID(guid)
    return UsableString(guid) and string.upper(guid):match("^PLAYER%-") ~= nil
end

local function Canonical(guid)
    if PD.GetCanonicalPlayerGUID then
        return PD.GetCanonicalPlayerGUID(guid)
    end
    return guid
end

local function Dbg(msg)
    if PD.Debug then
        if PD.debugMode then PD.Debug("[Attribution] " .. tostring(msg)) end
    end
end

PD.attribution = PD.attribution or {
    lastDeath = nil,   -- { time, killer, source, attackers }
    lastKill = nil,    -- { time, victim, source }
    secretKillEvents = 0,
}

----------------------------------------------------------------------
-- Probable attackers: enemy players targeting you while you take hits
----------------------------------------------------------------------
PD.probableAttackers = PD.probableAttackers or {}  -- [canonicalGuid] = { name, guid, rawGuid, realm, time }
PD.activeAttackers = PD.activeAttackers or {}
local ATTACKER_WINDOW = 10
local lastAttackerScan = 0

local function IsUnitTargetingPlayer(unit)
    local target = unit .. "target"
    if not UnitExists(target) then return false end
    local ok, same = pcall(UnitIsUnit, target, "player")
    if not ok or not Usable(same) then return false end
    return same == true
end

local function NoteAttacker(unit, now)
    if not UnitExists(unit) or not UnitIsPlayer(unit) then return end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then return end
    local name, realm = UnitName(unit)
    local rawGuid = UnitGUID(unit)
    if not UsableString(name) or not UsableString(rawGuid) then return end
    if not IsUnitTargetingPlayer(unit) then return end

    local key = Canonical(rawGuid)
    if not key then return end
    local entry = PD.probableAttackers[key] or {}
    entry.name = name
    entry.guid = key
    entry.rawGuid = rawGuid
    entry.realm = UsableString(realm) and realm or nil
    entry.time = now
    entry.isTarget = (unit == "target")
    PD.probableAttackers[key] = entry
    PD.activeAttackers[key] = { name = name, time = now }
end

local function ScanAttackers()
    local nowPrecise = GetTime()
    if (nowPrecise - lastAttackerScan) < 0.25 then return end
    lastAttackerScan = nowPrecise

    local now = time()
    pcall(NoteAttacker, "target", now)
    pcall(NoteAttacker, "focus", now)
    for i = 1, 40 do
        pcall(NoteAttacker, "nameplate" .. i, now)
    end

    -- Prune and count
    local names, count = {}, 0
    for key, e in pairs(PD.probableAttackers) do
        if (now - (e.time or 0)) > 15 then
            PD.probableAttackers[key] = nil
        elseif (now - e.time) <= ATTACKER_WINDOW then
            count = count + 1
            names[#names + 1] = e.name
        end
    end
    for key, e in pairs(PD.activeAttackers) do
        if (now - (e.time or 0)) > 15 then
            PD.activeAttackers[key] = nil
        end
    end

    -- Gank alert (replaces the combat-log based one in Combat.lua)
    if count >= 2 and (now - (PD.gankAlertedAt or 0)) > 30 then
        PD.gankAlertedAt = now
        PD.Print(PD.ColorText("GANK ALERT!", 1, 0, 0) .. " " .. count .. " enemies on you: " .. table.concat(names, ", "))
        if PD.PlayAlertSound then
            PD.PlayAlertSound("gank", "multi-attackers", 30, "Master")
        end
    end
end

local function PickProbableKiller(deathTime)
    local best = nil
    for _, e in pairs(PD.probableAttackers) do
        if e.time and (deathTime - e.time) <= 5 then
            if not best or e.time > best.time or (e.time == best.time and e.isTarget and not best.isTarget) then
                best = e
            end
        end
    end
    return best
end

----------------------------------------------------------------------
-- Death Recap reader
----------------------------------------------------------------------
local lastRecapSignature = nil

local function ReadField(e, ...)
    for i = 1, select("#", ...) do
        local key = select(i, ...)
        local v = e[key]
        if Usable(v) then
            return v
        end
    end
    return nil
end

local function ResolveKnownEnemy(name, guid)
    if IsPlayerGUID(guid) then
        local key = Canonical(guid)
        return key, PD.playersByGUID and PD.playersByGUID[key], true
    end
    if PD.FindSeenEnemyByName and UsableString(name) then
        local data, key = PD.FindSeenEnemyByName(name)
        if data and key and data.isEnemy then
            return key, data, true
        end
    end
    return nil, nil, false
end

local function ReadDeathRecap()
    if not (C_DeathRecap and C_DeathRecap.HasRecapEvents and C_DeathRecap.GetRecapEvents) then
        return nil, "no-api"
    end
    local okHas, has = pcall(C_DeathRecap.HasRecapEvents)
    if not okHas or not Usable(has) or not has then
        return nil, "empty"
    end
    local okEv, events = pcall(C_DeathRecap.GetRecapEvents)
    if not okEv or not Usable(events) or type(events) ~= "table" then
        return nil, "empty"
    end
    local first = events[1]
    if type(first) ~= "table" or not Usable(first) then
        return nil, "empty"
    end

    -- Freshness: recap timestamps use the combat-log clock (epoch seconds).
    local ts = ReadField(first, "timestamp")
    local signature = nil
    if type(ts) == "number" then
        signature = tostring(ts)
        if ts > 1000000000 and math.abs(time() - ts) > 30 then
            return nil, "stale"
        end
        if signature == lastRecapSignature then
            return nil, "stale"
        end
    end

    local result = { attackers = {}, signature = signature }
    local seen = {}
    for i, e in ipairs(events) do
        if type(e) == "table" and Usable(e) then
            local hidden = ReadField(e, "hideCaster")
            local name = ReadField(e, "sourceName", "casterName")
            local guid = ReadField(e, "sourceGUID", "sourceGuid", "casterGUID")
            if hidden ~= true and UsableString(name) then
                local key, _, isPlayer = ResolveKnownEnemy(name, guid)
                if i == 1 then
                    result.blowName = name
                    result.blowSpell = ReadField(e, "spellName")
                end
                if isPlayer then
                    if not result.killerName then
                        result.killerName = name
                        result.killerGuid = key
                        result.killerSpell = ReadField(e, "spellName")
                    end
                    local akey = key or ("NAME:" .. string.upper(name))
                    local ets = ReadField(e, "timestamp")
                    ets = type(ets) == "number" and ets or nil
                    local a = seen[akey]
                    if not a then
                        a = { name = name, guid = key, hits = 0 }
                        seen[akey] = a
                        result.attackers[#result.attackers + 1] = a
                    end
                    a.hits = a.hits + 1
                    -- Recap is newest-first; keep each attacker's earliest hit.
                    if ets and (not a.firstTs or ets < a.firstTs) then a.firstTs = ets end
                    if ets and (not a.lastTs or ets > a.lastTs) then a.lastTs = ets end
                end
            end
        end
    end
    -- Earliest enemy-player hit in the recap window (candidate initial ganker).
    for _, a in ipairs(result.attackers) do
        if a.firstTs and (not result.earliest or a.firstTs < result.earliest.firstTs) then
            result.earliest = a
        end
    end
    if not result.earliest then
        result.earliest = result.attackers[#result.attackers]  -- no timestamps: oldest listed
    end
    return result
end

----------------------------------------------------------------------
-- PLAYER_DEAD: fill PD.lastDamageSource, then run Combat.lua's handler
----------------------------------------------------------------------
local OriginalOnPlayerDead = PD.OnPlayerDead
local pendingDeath = false
local RECAP_RETRY_DELAYS = { 0.3, 0.7, 1.2, 2.0 }

local function FinishDeath(recap, deathTime)
    pendingDeath = false
    PD.lastDamageSource = PD.lastDamageSource or {}
    local src = PD.lastDamageSource
    local now = time()

    if recap and recap.signature then
        lastRecapSignature = recap.signature
    end

    if recap and recap.killerName then
        src.name, src.guid, src.time, src.source = recap.killerName, recap.killerGuid, now, "deathrecap"
        for _, a in ipairs(recap.attackers) do
            local key = a.guid or ("NAME:" .. string.upper(a.name))
            PD.activeAttackers[key] = { name = a.name, time = now }
        end
    elseif recap and recap.blowName then
        -- Killing blow from a non-player (NPC, guard, pet, ...): Combat.lua reports it as NPC.
        src.name, src.guid, src.time, src.source = recap.blowName, nil, now, "deathrecap"
    else
        local probable = PickProbableKiller(deathTime)
        if probable then
            src.name, src.guid, src.time, src.source = probable.name, probable.rawGuid or probable.guid, now, "probable"
        end
    end

    PD.attribution.lastRecap = recap   -- GankTracker.lua reconciles attackers with this
    PD.attribution.lastDeath = {
        time = deathTime,
        killer = src.name,
        source = src.source or "none",
        attackers = recap and #recap.attackers or 0,
    }
    local source = src.source
    local killerName = src.name
    Dbg("death: killer=" .. tostring(killerName) .. " source=" .. tostring(source))

    local previousTop = PD.db and PD.db.deathLog and PD.db.deathLog[1]
    if OriginalOnPlayerDead then
        local ok, err = pcall(OriginalOnPlayerDead)
        if not ok and PD.RecordAddonError then
            PD.RecordAddonError("player-dead", err)
        end
    end

    -- Let enhancement modules (Rivals.lua, KOS.lua) react. pvpEntry is the new
    -- death-log row when Combat.lua recorded a PvP death, nil for NPC/unknown deaths.
    local newTop = PD.db and PD.db.deathLog and PD.db.deathLog[1]
    local pvpEntry = (newTop ~= nil and newTop ~= previousTop) and newTop or nil
    if killerName and PD.PlayAlert then PD.PlayAlert("death") end   -- v4.5.0: killed by an enemy player
    if PD.FireDeathHandlers then
        PD.FireDeathHandlers(pvpEntry, killerName, source)
    end

    if source == "probable" and killerName then
        PD.ChatImportant(PD.ColorText("(killer inferred)", 0.7, 0.7, 0.7) .. " " .. killerName
            .. " was targeting you when you died; Death Recap had no data.")
    elseif not source then
        PD.Debug("[Attribution] no killer data (no Death Recap, no enemy targeting you)")
    end
end

function PD.OnPlayerDead()
    if pendingDeath then return end
    pendingDeath = true
    local deathTime = time()
    local attempt = 0
    local function Try()
        attempt = attempt + 1
        local recap, why = ReadDeathRecap()
        if recap or attempt >= #RECAP_RETRY_DELAYS then
            if not recap then Dbg("death recap unavailable: " .. tostring(why)) end
            FinishDeath(recap, deathTime)
        else
            C_Timer.After(RECAP_RETRY_DELAYS[attempt + 1] - RECAP_RETRY_DELAYS[attempt], Try)
        end
    end
    C_Timer.After(RECAP_RETRY_DELAYS[1], Try)
end

----------------------------------------------------------------------
-- Kills: PARTY_KILL (+ solo honorable-kill fallback)
----------------------------------------------------------------------
local function IsOurKillingBlow(attackerGUID)
    if not UsableString(attackerGUID) then return false end
    if attackerGUID == PD.playerGUID or attackerGUID == UnitGUID("player") then return true end
    local petGuid = UnitGUID("pet")
    return UsableString(petGuid) and attackerGUID == petGuid
end

local function MarkEliminated(guid, name)
    if not PD.MarkEliminated then return end
    local key = Canonical(guid)
    if not UsableString(name) then
        local data = key and PD.playersByGUID and PD.playersByGUID[key]
        name = data and data.name
    end
    if key and name then
        pcall(PD.MarkEliminated, name, key)
    end
end

local function OnPartyKill(attackerGUID, targetGUID)
    if not Usable(attackerGUID) or not Usable(targetGUID) then
        PD.attribution.secretKillEvents = (PD.attribution.secretKillEvents or 0) + 1
        Dbg("PARTY_KILL payload is secret (unit identity restricted); kill not attributable")
        return
    end
    if not IsPlayerGUID(targetGUID) then return end
    if not IsOurKillingBlow(attackerGUID) then
        MarkEliminated(targetGUID)
        return
    end

    local key = Canonical(targetGUID)
    local data = key and PD.playersByGUID and PD.playersByGUID[key]
    local ok, _, engClass, _, _, _, name, realm = pcall(GetPlayerInfoByGUID, targetGUID)
    if not ok then
        engClass, name, realm = nil, nil, nil
    end
    if not UsableString(name) then
        name = data and data.name
        realm = data and data.realm
    end
    if not UsableString(name) then
        Dbg("PARTY_KILL: no name for " .. tostring(targetGUID))
        return
    end

    local recorded = PD.RecordEnemyPlayerKill and PD.RecordEnemyPlayerKill(targetGUID, name, "PARTY_KILL", {
        class = UsableString(engClass) and engClass or (data and data.class),
        level = data and data.level,
        realm = UsableString(realm) and realm or (data and data.realm),
    })
    if recorded then
        PD.attribution.lastKill = { time = time(), victim = name, source = "PARTY_KILL" }
    end
    MarkEliminated(targetGUID, name)
end

local honorPatterns = nil
local function GetHonorPatterns()
    if honorPatterns then return honorPatterns end
    honorPatterns = {}
    local keys = { "COMBATLOG_HONORGAIN", "COMBATLOG_HONORGAIN_NO_RANK", "COMBATLOG_HONORGAIN_EXHAUSTION1" }
    for _, k in ipairs(keys) do
        local fmt = rawget(_G, k)
        if type(fmt) == "string" and fmt ~= "" then
            local pat = fmt:gsub("%%%d?%$?[sd]", "\001")
            pat = pat:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
            pat = pat:gsub("\001", "(.+)", 1):gsub("\001", ".-")
            honorPatterns[#honorPatterns + 1] = "^" .. pat
        end
    end
    honorPatterns[#honorPatterns + 1] = "^(.+) dies, honorable kill"
    return honorPatterns
end

local function OnHonorGain(text)
    if not UsableString(text) then return end
    -- In a group (or a battleground) an honorable kill is participation, not a killing blow.
    if IsInGroup and IsInGroup() then return end
    local victim = nil
    for _, pat in ipairs(GetHonorPatterns()) do
        victim = text:match(pat)
        if victim then break end
    end
    if not victim or victim == "" then return end

    local data, key = nil, nil
    if PD.FindSeenEnemyByName then
        data, key = PD.FindSeenEnemyByName(victim)
    end
    local recorded = PD.RecordEnemyPlayerKill and PD.RecordEnemyPlayerKill(key, (data and data.name) or victim, "HONOR_KILL", {
        class = data and data.class,
        level = data and data.level,
        realm = data and data.realm,
    })
    if recorded then
        PD.attribution.lastKill = { time = time(), victim = victim, source = "HONOR_KILL" }
    end
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local frame = CreateFrame("Frame")
local function SafeRegister(event, unit)
    local ok
    if unit then
        ok = pcall(frame.RegisterUnitEvent, frame, event, unit)
    else
        ok = pcall(frame.RegisterEvent, frame, event)
    end
    if not ok then
        Dbg("could not register " .. event)
    end
end
SafeRegister("PARTY_KILL")
SafeRegister("UNIT_DIED")
SafeRegister("CHAT_MSG_COMBAT_HONOR_GAIN")
SafeRegister("UNIT_COMBAT", "player")

frame:SetScript("OnEvent", function(self, event, ...)
    if event == "UNIT_COMBAT" then
        local _, action = ...
        if UsableString(action) and action ~= "HEAL" and action ~= "ENERGIZE" then
            ScanAttackers()
        end
    elseif event == "PARTY_KILL" then
        local attackerGUID, targetGUID = ...
        local ok, err = pcall(OnPartyKill, attackerGUID, targetGUID)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("party-kill", err) end
    elseif event == "UNIT_DIED" then
        local unitGUID = ...
        if IsPlayerGUID(unitGUID) and unitGUID ~= PD.playerGUID then
            MarkEliminated(unitGUID)
        end
    elseif event == "CHAT_MSG_COMBAT_HONOR_GAIN" then
        local text = ...
        local ok, err = pcall(OnHonorGain, text)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("honor-gain", err) end
    end
end)

----------------------------------------------------------------------
-- Status for /pd attribution
----------------------------------------------------------------------
function PD.PrintAttributionStatus()
    local hasRecap = C_DeathRecap and C_DeathRecap.GetRecapEvents and true or false
    local hasCLEU = rawget(_G, "CombatLogGetCurrentEventInfo") ~= nil
    PD.Print("Attribution: Death Recap API " .. (hasRecap and "|cff00ff00present|r" or "|cffff4444missing|r")
        .. ", CombatLogGetCurrentEventInfo " .. (hasCLEU and "present" or "absent (expected on Forever)"))
    local d = PD.attribution.lastDeath
    if d then
        PD.Print("  Last death: " .. tostring(d.killer or "unknown") .. " via " .. tostring(d.source)
            .. " (" .. tostring(d.attackers or 0) .. " player attackers in recap)")
    end
    local k = PD.attribution.lastKill
    if k then
        PD.Print("  Last kill: " .. tostring(k.victim) .. " via " .. tostring(k.source))
    end
    if (PD.attribution.secretKillEvents or 0) > 0 then
        PD.Print("  PARTY_KILL events with secret payload (not attributable): " .. PD.attribution.secretKillEvents)
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("ForeverAttribution.lua") end end
