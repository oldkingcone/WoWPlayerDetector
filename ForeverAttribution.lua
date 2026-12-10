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
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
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
    -- v4.5.7: only an eligible enemy player (not a party member, not a friendly)
    if PD.IsEligibleKiller then
        if not PD.IsEligibleKiller(unit) then return end
    elseif not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then
        return
    end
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
    entry.eligible = true
    PD.probableAttackers[key] = entry
    PD.activeAttackers[key] = { name = name, time = now }
    if PD.NoteKillerCandidate then PD.NoteKillerCandidate(unit, rawGuid, name) end
end

local function ScanAttackers()
    local nowPrecise = GetTime()
    if (nowPrecise - lastAttackerScan) < 0.25 then return end
    lastAttackerScan = nowPrecise

    local now = time()
    pcall(NoteAttacker, "target", now)
    pcall(NoteAttacker, "focus", now)
    local PS = PD.plates   -- v4.7.0: live plates only (no per-call token strings)
    if PS then
        for k = 1, PS.n do pcall(NoteAttacker, PS.list[k], now) end
    else
        for i = 1, 40 do pcall(NoteAttacker, "nameplate" .. i, now) end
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
    -- v4.5.7: a Player- GUID is not enough. Party members, friendlies and
    -- same-faction (non-FFA) players must not count as killers.
    if IsPlayerGUID(guid) then
        local key = Canonical(guid)
        local ok = true
        if PD.IsEligibleKiller then
            local unit = PD.FindUnitTokenForGUID and PD.FindUnitTokenForGUID(guid) or nil
            ok = PD.IsEligibleKiller(unit, guid, name) == true
        end
        if ok then
            return key, PD.playersByGUID and PD.playersByGUID[key], true
        end
        return key, PD.playersByGUID and PD.playersByGUID[key], false
    end
    if PD.FindSeenEnemyByName and UsableString(name) then
        local data, key = PD.FindSeenEnemyByName(name)
        if data and key and data.isEnemy then
            local unit = PD.FindUnitTokenForGUID and PD.FindUnitTokenForGUID(key) or nil
            if PD.IsEligibleKiller and PD.IsEligibleKiller(unit, key, name) ~= true then
                return key, data, false
            end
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
            local evName = ReadField(e, "event")
            local isHeal = type(evName) == "string" and evName:find("HEAL", 1, true) ~= nil
            local isDamage = (type(evName) == "string" and evName:find("DAMAGE", 1, true) ~= nil) or (not evName and not isHeal)
            if hidden ~= true and UsableString(name) then
                local key, _, isPlayer = ResolveKnownEnemy(name, guid)
                local npcGuid = UsableString(guid) and (string.upper(guid):find("^CREATURE%-") or string.upper(guid):find("^VEHICLE%-") or string.upper(guid):find("^PET%-"))
                -- The killing blow is the newest damage event (or one marked deadly), never a heal.
                if (isDamage and not isHeal) and (e.deadly == true or not result.blowName) then
                    result.blowName = name
                    result.blowSpell = ReadField(e, "spellName")
                    result.blowGuid = guid
                    if isPlayer then
                        result.blowIsPlayer = true
                    elseif IsPlayerGUID(guid) then
                        local why
                        if PD.IsEligibleKiller then
                            local unit = PD.FindUnitTokenForGUID and PD.FindUnitTokenForGUID(guid) or nil
                            _, why = PD.IsEligibleKiller(unit, guid, name)
                        end
                        result.blowIneligible = true
                        result.blowWhy = why
                    else
                        result.blowIsNpc = true
                    end
                end
                -- v4.5.7: only an eligible enemy player's DAMAGE can be the killer.
                -- Heals (a party member topping you up) never count. A player
                -- appearing later in the recap does not override an NPC killing blow.
                if isPlayer and isDamage and not isHeal then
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

    -- v4.5.7: the killing blow decides. An NPC (or pet) last hit is a PvE
    -- death even if a player -- including a healer in your party -- appears
    -- earlier in the recap or was targeting you. Targeting-only guesses are
    -- no longer used: UNIT_COMBAT does not name the source on Forever, so a
    -- mob hit plus a friend or nearby enemy looking at you used to be blamed
    -- on that player.
    if recap and recap.blowIsNpc then
        src.name, src.guid, src.time, src.source = recap.blowName, nil, now, "deathrecap"
        src.kind, src.eligible = "pve", false
        src.npcName = recap.blowName
    elseif recap and recap.blowIneligible then
        src.name, src.guid, src.time, src.source = recap.blowName, recap.blowGuid, now, "deathrecap"
        src.kind = (recap.blowWhy == "duel") and "duel" or "pve"
        src.eligible = false
    elseif recap and recap.blowIsPlayer and recap.killerName then
        src.name, src.guid, src.time, src.source = recap.killerName, recap.killerGuid, now, "deathrecap"
        src.kind, src.eligible = "pvp", true
        for _, a in ipairs(recap.attackers) do
            local key = a.guid or ("NAME:" .. string.upper(a.name))
            PD.activeAttackers[key] = { name = a.name, time = now }
        end
    elseif recap and recap.killerName and not recap.blowName then
        -- Recap listed eligible enemy damage but no killing-blow row we could classify
        src.name, src.guid, src.time, src.source = recap.killerName, recap.killerGuid, now, "deathrecap"
        src.kind, src.eligible = "pvp", true
        for _, a in ipairs(recap.attackers) do
            local key = a.guid or ("NAME:" .. string.upper(a.name))
            PD.activeAttackers[key] = { name = a.name, time = now }
        end
    elseif recap and recap.blowName then
        src.name, src.guid, src.time, src.source = recap.blowName, nil, now, "deathrecap"
        src.kind, src.eligible = "pve", false
        src.npcName = recap.blowName
    else
        -- No recap: do not guess from who was targeting you (healers, nearby
        -- enemies, friends). Record an unattributed / PvE death.
        src.name, src.guid, src.time, src.source = nil, nil, now, nil
        src.kind, src.eligible = "pve", false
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

    local deathKind = src.kind
    local previousTop = PD.db and PD.db.deathLog and PD.db.deathLog[1]
    if OriginalOnPlayerDead then
        local ok, err = pcall(OriginalOnPlayerDead)
        if not ok and PD.RecordAddonError then
            PD.RecordAddonError("player-dead", err)
        end
    end

    -- Let enhancement modules (Rivals.lua, KOS.lua) react. pvpEntry is the new
    -- death-log row only for an attributed PvP death (v4.5.7: PvE / duel rows
    -- are not a gank and must not auto-KOS).
    local newTop = PD.db and PD.db.deathLog and PD.db.deathLog[1]
    local pvpEntry = (newTop ~= nil and newTop ~= previousTop) and newTop or nil
    if pvpEntry and pvpEntry.kind and pvpEntry.kind ~= "pvp" then
        pvpEntry = nil
    end
    if deathKind == "pvp" and killerName and PD.PlayAlert then PD.PlayAlert("death") end
    if PD.FireDeathHandlers then
        PD.FireDeathHandlers(pvpEntry, deathKind == "pvp" and killerName or nil, source)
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
        if PD.AllyKillCredit then pcall(PD.AllyKillCredit, attackerGUID, targetGUID) end   -- v4.7.0
        MarkEliminated(targetGUID)
        return
    end

    local key = Canonical(targetGUID)
    local data = key and PD.playersByGUID and PD.playersByGUID[key]
    local ok, _, engClass, _, _, _, name, realm = pcall(GetPlayerInfoByGUID, targetGUID)
    if not ok then
        engClass, name, realm = nil, nil, nil
    end
    if UsableString(name) and PD.JoinName then name, realm = PD.JoinName(name, realm) end   -- v4.5.10: surname slot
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
SafeRegister("GROUP_ROSTER_UPDATE")
SafeRegister("PLAYER_ENTERING_WORLD")
SafeRegister("DUEL_FINISHED")

frame:SetScript("OnEvent", function(self, event, ...)
    if event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        if PD.RefreshGroupRoster then pcall(PD.RefreshGroupRoster) end
        return
    elseif event == "DUEL_FINISHED" then
        PD.attribution.duelUntil = (GetTime and GetTime() or 0) + 8
        return
    end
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
    PD.Print("  PvE deaths recorded: " .. tostring(PD.attribution.pveDeaths or 0)
        .. ", duel losses: " .. tostring(PD.attribution.duelDeaths or 0))
    local r = PD.db and PD.db.attributionFriendlyFlagReport
    if r then
        PD.Print("  Friendly-killer migration: " .. tostring(r.deaths) .. " death(s) flagged, "
            .. tostring(r.kosRemoved) .. " auto-KOS removed. /pd attribution review")
    end
end

----------------------------------------------------------------------
-- v4.5.7: one-time migration. Flag (never delete) history whose "killer"
-- was a known friendly or party member, so those rows drop out of KOS and
-- gank counts. Records with no stored faction / hostility are left alone.
----------------------------------------------------------------------
local function MyFaction()
    local f = UnitFactionGroup and select(1, UnitFactionGroup("player"))
    if UsableString(f) then return f end
    return nil
end

local function IsKnownFriendlyKiller(guid, name)
    if PD.IsGroupMember and PD.IsGroupMember(nil, guid, name) then return true, "group" end
    local key = Canonical(guid)
    if key and PD.playersByGUID and PD.playersByGUID[key] and PD.playersByGUID[key].isEnemy == false then
        return true, "known-friendly"
    end
    if UsableString(name) and PD.friendlyPlayers and PD.friendlyPlayers[name] then
        return true, "known-friendly"
    end
    local rec
    if PD.GetPvPRecordByGuidOrName then rec = PD.GetPvPRecordByGuidOrName(guid, name) end
    rec = rec or (key and PD.playersByGUID and PD.playersByGUID[key])
    local mine = MyFaction()
    local theirs = rec and rec.faction
    if mine and UsableString(theirs) and theirs == mine then
        return true, "same-faction"
    end
    return false
end

function PD.MigrateFriendlyKillers()
    local report = { deaths = 0, records = 0, encounters = 0, kosRemoved = 0, skipped = 0 }
    if not PD.db then return report end
    if PD.RefreshGroupRoster then PD.RefreshGroupRoster() end

    -- Death log: flag, do not delete
    for _, d in ipairs(PD.db.deathLog or {}) do
        if type(d) == "table" and not d.flagged and d.kind ~= "pve" and d.kind ~= "duel" and UsableString(d.killer) then
            local bad, why = IsKnownFriendlyKiller(d.guid, d.killer)
            if bad then
                d.flagged = "friendly-killer"
                d.flagReason = why
                report.deaths = report.deaths + 1
            elseif not (d.guid or d.killer) then
                report.skipped = report.skipped + 1
            end
        end
    end

    -- PvP records: count flagged deaths against each record, never change killedUs
    for key, rec in pairs(PD.db.pvpRecord or {}) do
        if type(rec) == "table" then
            local name = rec.name or rec.lastSeenName or rec.fullName
            local guid = rec.guid or (UsableString(key) and key:upper():match("^PLAYER%-") and key)
            local flagged = 0
            for _, d in ipairs(PD.db.deathLog or {}) do
                if type(d) == "table" and d.flagged == "friendly-killer" then
                    local same = false
                    if guid and d.guid and Canonical(d.guid) == Canonical(guid) then same = true end
                    if not same and UsableString(name) and UsableString(d.killer)
                        and string.lower(d.killer) == string.lower(name) then same = true end
                    if same then flagged = flagged + 1 end
                end
            end
            local badRec = IsKnownFriendlyKiller(guid, name)
            if badRec and (tonumber(rec.killedUs) or 0) > flagged then
                flagged = tonumber(rec.killedUs) or flagged
            end
            if flagged > 0 then
                rec.killedUsFlagged = math.max(tonumber(rec.killedUsFlagged) or 0, flagged)
                rec.flagged = rec.flagged or "friendly-killer"
                report.records = report.records + 1
            end
        end
    end

    -- Gank encounters: flag, do not delete
    for _, e in ipairs(PD.db.gankEncounters or {}) do
        if type(e) == "table" and not e.flagged then
            local bad = IsKnownFriendlyKiller(e.killerGuid, e.killer)
            if not bad then
                for _, a in ipairs(e.attackers or {}) do
                    if a and a.killer and IsKnownFriendlyKiller(a.guid, a.name) then bad = true; break end
                end
            end
            if bad then
                e.flagged = "friendly-killer"
                report.encounters = report.encounters + 1
            end
        end
    end
    -- v4.7.0: packed (cold) months too; a changed month is packed again
    if PD.history and PD.history.ModifyCold then
        report.encounters = report.encounters + PD.history.ModifyCold(function(e)
            if e.flagged then return false end
            local bad = IsKnownFriendlyKiller(e.killerGuid, e.killer)
            if not bad then
                for _, a in ipairs(e.attackers or {}) do
                    if a and a.killer and IsKnownFriendlyKiller(a.guid, a.name) then bad = true; break end
                end
            end
            if bad then e.flagged = "friendly-killer"; return true end
            return false
        end)
    end

    -- Auto-KOS added only because of such deaths, with no other reason
    if PD.db.kos and PD.KOSGet and PD.KOSRemove then
        local remove = {}
        for key, e in pairs(PD.db.kos) do
            if type(e) == "table" and e.auto then
                local rec = PD.FindPvPRecord and PD.FindPvPRecord(e.name, e.guid)
                local remaining = PD.CountedKilledUs and PD.CountedKilledUs(rec) or 0
                local weKilled = rec and (tonumber(rec.weKilled) or 0) or 0
                if remaining <= 0 and weKilled <= 0 then
                    remove[#remove + 1] = { name = e.name, guid = e.guid }
                end
            end
        end
        for _, item in ipairs(remove) do
            if PD.KOSRemove(item.name, true) then   -- keepIgnore=true: do not block a later manual add
                report.kosRemoved = report.kosRemoved + 1
            end
        end
    end
    return report
end

function PD.ReviewFlaggedKillers()
    local n = 0
    PD.Print("Flagged deaths (not counted as ganks; history is kept):")
    for _, d in ipairs((PD.db and PD.db.deathLog) or {}) do
        if type(d) == "table" and d.flagged then
            n = n + 1
            if n <= 20 then
                PD.Print("  " .. tostring(d.killer or "?") .. " (" .. tostring(d.flagReason or d.flagged) .. ")"
                    .. (d.time and (" - " .. date("%Y-%m-%d %H:%M", d.time)) or ""))
            end
        end
    end
    if n == 0 then
        PD.Print("  none. Deaths whose killer has no stored faction were left alone.")
        PD.Print("  If you spot one that was a friend, /pd attribution flag <name> to mark it.")
    else
        PD.Print("  " .. n .. " flagged. /pd attribution unflag <name> to count them as ganks again.")
    end
end

function PD.UnflagKiller(name)
    name = PD.CleanName(name)   -- v4.5.10: quotes dropped; "First Last" is one name
    if not UsableString(name) or not PD.db then return 0 end
    local n = 0
    local function same(v) return PD.NamesMatch(v, name) end
    for _, d in ipairs(PD.db.deathLog or {}) do
        if type(d) == "table" and d.flagged and UsableString(d.killer) and same(d.killer) then
            d.flagged, d.flagReason = nil, nil
            n = n + 1
        end
    end
    for key, rec in pairs(PD.db.pvpRecord or {}) do
        if type(rec) == "table" then
            local rn = rec.name or rec.lastSeenName or rec.fullName
            if UsableString(rn) and same(rn) then
                rec.killedUsFlagged, rec.flagged = nil, nil
            end
        end
    end
    for _, e in ipairs(PD.db.gankEncounters or {}) do
        if type(e) == "table" and e.flagged and UsableString(e.killer) and same(e.killer) then
            e.flagged = nil
        end
    end
    if PD.history and PD.history.ModifyCold then   -- v4.7.0: packed months
        PD.history.ModifyCold(function(e)
            if e.flagged and UsableString(e.killer) and same(e.killer) then e.flagged = nil; return true end
            return false
        end, name)
    end
    PD.Print("Unflagged " .. n .. " death(s) for " .. name .. ".")
    return n
end

function PD.FlagKiller(name)
    name = PD.CleanName(name)
    if not UsableString(name) or not PD.db then return 0 end
    local n = 0
    local function same(v) return PD.NamesMatch(v, name) end
    for _, d in ipairs(PD.db.deathLog or {}) do
        if type(d) == "table" and not d.flagged and d.kind ~= "pve" and UsableString(d.killer) and same(d.killer) then
            d.flagged, d.flagReason = "friendly-killer", "manual"
            n = n + 1
        end
    end
    if PD.MigrateFriendlyKillers then
        -- recount flagged totals on pvp records without resetting the one-time hook
        for key, rec in pairs(PD.db.pvpRecord or {}) do
            if type(rec) == "table" then
                local rn = rec.name or rec.lastSeenName or rec.fullName
                if UsableString(rn) and same(rn) then
                    rec.killedUsFlagged = n
                    rec.flagged = "friendly-killer"
                end
            end
        end
    end
    PD.Print("Flagged " .. n .. " death(s) for " .. name .. " (kept, not counted as ganks).")
    return n
end

function PD.ReportFriendlyKillerMigration(report, silent)
    if not report then return end
    if report.deaths == 0 and report.records == 0 and report.encounters == 0 and report.kosRemoved == 0 then
        if not silent then
            PD.Print("Attribution: no stored deaths looked like a friendly or party member as the killer.")
        end
        return
    end
    PD.Print(PD.ColorText("Attribution fix:", 1, 0.7, 0.2) .. " flagged " .. report.deaths
        .. " death(s) whose killer was a known friendly or party member (history kept, not counted as ganks)."
        .. " " .. report.records .. " PvP record(s), " .. report.encounters .. " encounter(s)."
        .. (report.kosRemoved > 0 and (" Removed " .. report.kosRemoved .. " auto-KOS entr" .. (report.kosRemoved == 1 and "y" or "ies") .. " that had no other reason.") or "")
        .. " /pd attribution review")
end

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("attribution-v457-flag-friendly-killers", function()
        if not PD.db or PD.db.attributionFriendlyFlagV457 then
            if PD.db and PD.db.attributionFriendlyFlagReport and not PD.db.attributionFriendlyFlagTold then
                -- already migrated on a previous load; don't re-announce
            end
            return
        end
        local report = PD.MigrateFriendlyKillers()
        PD.db.attributionFriendlyFlagV457 = true
        PD.db.attributionFriendlyFlagReport = report
        PD.ReportFriendlyKillerMigration(report)
        PD.db.attributionFriendlyFlagTold = true
    end)
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("ForeverAttribution.lua") end end
