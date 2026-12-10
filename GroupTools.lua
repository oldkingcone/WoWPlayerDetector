----------------------------------------------------------------------
-- PlayerDetector v4.7.0 - group tools
--   * Group callouts (OFF by default): KOS / known ganker / stealther /
--     gank nearby, to party / raid chat or as an addon message only;
--     throttled per enemy (60 s) and overall (one per groupCalloutGap s).
--   * Nearby gank spotting (alert OFF by default): a friendly player near
--     you dies while enemy players were attacking / targeting them.
--   * Ally kill credit: a party / raid member lands the killing blow
--     (PARTY_KILL) on an enemy you track (PvP record or KOS): counted on the
--     record as allyKills and logged in allyKillLog - never mixed with your
--     own (solo) kills.
--   * Shared sightings (on, silent): enemy sightings go to the group as
--     addon messages (prefix PDSIGHT, throttled); received ones are
--     validated and only shown as last-known pins and in /pd sightings.
--     Remote data never writes KOS (or anything saved).
--   * Auto raid marker (OFF by default): skull on your target when it is on
--     your KOS list, out of combat only, guarded (needs a live check).
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before GroupTools.lua!") end

local GT = PD.groupTools or { callouts = 0, calloutDrops = 0, spots = {}, spotN = 0, allyKills = 0, sent = 0, received = 0,
    rejected = 0, marks = 0, markErrors = 0, sightings = {}, sightN = 0 }
PD.groupTools = GT
local SIGHT_PREFIX = "PDSIGHT"
GT.PREFIX = SIGHT_PREFIX

local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end
local function Usable(v) return v ~= nil and not IsSecret(v) end
local function UsableString(v) return Usable(v) and type(v) == "string" and v ~= "" end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) or IsSecret(c) or IsSecret(d) then return nil end
    return a, b, c, d
end
local function Setting(k) return PD.GetSetting and PD.GetSetting(k) end
local function Canon(g) return (UsableString(g) and PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(g)) or (UsableString(g) and g) or nil end

local function GroupChannel()
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and SV(IsInGroup, LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    if IsInRaid and SV(IsInRaid) then return "RAID" end
    if IsInGroup and SV(IsInGroup) then return "PARTY" end
    return nil
end
PD.GroupChannel = GroupChannel

local function GroupUnits()
    local out = {}
    if IsInRaid and SV(IsInRaid) then
        local n = tonumber(SV(GetNumGroupMembers)) or 0
        for i = 1, math.min(40, n) do out[#out + 1] = "raid" .. i end
    else
        local n = tonumber(SV(GetNumSubgroupMembers)) or 0
        for i = 1, math.min(4, n) do out[#out + 1] = "party" .. i end
    end
    return out
end
local function GroupMemberByGUID(guid)
    if not UsableString(guid) then return nil end
    local c = Canon(guid)
    for _, u in ipairs(GroupUnits()) do
        local g = SV(UnitGUID, u)
        if UsableString(g) and (g == guid or Canon(g) == c) then return u end
    end
    return nil
end
local function GroupMemberByName(name)
    if not UsableString(name) then return nil end
    for _, u in ipairs(GroupUnits()) do
        local n, realm = SV(UnitName, u)
        if UsableString(n) then
            local full = PD.JoinName and PD.JoinName(n, realm) or n
            if (PD.NamesMatch and (PD.NamesMatch(full, name) or PD.NamesMatch(n, name))) or n == name then return u end
        end
    end
    return nil
end
PD.GroupMemberByName = GroupMemberByName

----------------------------------------------------------------------
-- 11. callouts
----------------------------------------------------------------------
GT.perKey = GT.perKey or {}
GT.lastAt = GT.lastAt or -1000
local function SendChat(text, channel)
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and SV(C_ChatInfo.InChatMessagingLockdown) then return false, "lockdown" end
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if type(send) ~= "function" then return false, "no api" end
    local ok, err = pcall(send, text, channel)
    return ok, err
end
local function SendAddon(msg, channel)
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return false end
    local ok, res = pcall(C_ChatInfo.SendAddonMessage, SIGHT_PREFIX, msg, channel)
    return ok and (res == nil or res == 0 or res == true)
end

-- returns true when the callout went out
function PD.GroupCallout(kind, key, text)
    if not Setting("groupCallouts") then return false end
    local channel = GroupChannel()
    if not channel or not UsableString(text) then return false end
    local now = GetTime()
    key = tostring(kind) .. ":" .. tostring(key or text)
    local gap = tonumber(Setting("groupCalloutGap")) or 10
    if gap < 3 then gap = 3 end
    if (GT.perKey[key] and now - GT.perKey[key] < 60) or now - GT.lastAt < gap then
        GT.calloutDrops = GT.calloutDrops + 1
        return false
    end
    local n = 0
    for k, t in pairs(GT.perKey) do if now - t >= 60 then GT.perKey[k] = nil else n = n + 1 end end
    GT.perKey[key] = now
    GT.lastAt = now
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", "")
    local ok
    if Setting("groupCalloutChannel") == "addon" then
        ok = SendAddon("C1;" .. text:gsub(";", ","):sub(1, 200), channel)
    else
        ok = SendChat("[PD] " .. text:sub(1, 230), channel)
    end
    if ok then GT.callouts = GT.callouts + 1 end
    GT.lastCallout = text
    return ok and true or false
end

local function Where()
    local z = GetSubZoneText and SV(GetSubZoneText)
    if not UsableString(z) then z = GetZoneText and SV(GetZoneText) end
    local mapID, x, y
    if PD.LastKnownPlayerPos then mapID, x, y = PD.LastKnownPlayerPos() end
    return (UsableString(z) and z or "?") .. ((x and y) and string.format(" %d,%d", math.floor(x * 100 + 0.5), math.floor(y * 100 + 0.5)) or "")
end

local function OnEnemySeenCallout(name, guid, class, level)
    if not Setting("groupCallouts") then return end
    local kos = PD.KOSGet and PD.KOSGet(name, guid)
    local key = Canon(guid) or name
    local lvl = (tonumber(level) and tonumber(level) > 0) and (" " .. level) or ""
    local cls = UsableString(class) and (" " .. class:sub(1, 1) .. class:sub(2):lower()) or ""
    if kos then
        PD.GroupCallout("kos", key, "KOS: " .. tostring(name) .. " (" .. cls:sub(2) .. lvl .. ") at " .. Where())
        return
    end
    local threat = PD.GankerThreat and PD.GankerThreat(name, guid) or 0
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, guid)
    local ku = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or tonumber(rec.killedUs) or 0) or 0
    if threat >= (tonumber(Setting("calloutThreatMin")) or 3) or ku >= 2 then
        PD.GroupCallout("ganker", key, "Ganker: " .. tostring(name) .. " (" .. cls:sub(2) .. lvl .. ", killed me " .. ku .. "x) at " .. Where())
    end
end

----------------------------------------------------------------------
-- 13. nearby gank spotting
----------------------------------------------------------------------
local PLATE_TARGET = {}
for i = 1, 40 do PLATE_TARGET["nameplate" .. i] = "nameplate" .. i .. "target" end
local SPOT_MAX = 20
function PD.GankSpotOnAllyDeath(unit, name, attackers)
    if not UsableString(unit) or unit == "player" then return false end
    if SV(UnitIsPlayer, unit) ~= true then return false end
    if PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit) then return false end
    if SV(UnitIsUnit, unit, "player") == true then return false end
    local killers, seen = {}, {}
    for _, d in ipairs(attackers or {}) do
        if type(d) == "table" and UsableString(d.enemyName) and not seen[d.enemyName] then
            seen[d.enemyName] = true
            killers[#killers + 1] = { name = d.enemyName, class = d.enemyClass }
        end
    end
    local P = PD.plates
    if P then
        for k = 1, P.n do
            local pu = P.list[k]
            if PD.IsEnemyPlayer and PD.IsEnemyPlayer(pu) and SV(UnitIsUnit, PLATE_TARGET[pu], unit) == true then
                local en = PD.SafeUnitName and PD.SafeUnitName(pu)
                if UsableString(en) and not seen[en] then
                    seen[en] = true
                    local _, cls = SV(UnitClass, pu)
                    killers[#killers + 1] = { name = en, class = cls }
                    local g = PD.SafeUnitGUID and PD.SafeUnitGUID(pu)
                    if g and PD.LastKnownNote then pcall(PD.LastKnownNote, Canon(g), en, cls) end
                end
            end
        end
    end
    if #killers == 0 then return false end
    if not UsableString(name) then name = PD.SafeUnitName and PD.SafeUnitName(unit) or "a friendly player" end
    GT.spotN = GT.spotN % SPOT_MAX + 1
    local s = GT.spots[GT.spotN] or {}
    GT.spots[GT.spotN] = s
    s.victim, s.at, s.zone = name, time(), Where()
    local names = {}
    for i, k in ipairs(killers) do names[i] = k.name end
    s.killers = table.concat(names, ", ")
    GT.lastSpot = s
    if Setting("gankSpotAlert") then
        if PD.ShowBanner then
            pcall(PD.ShowBanner, { key = "gankspot:" .. tostring(name), cooldown = 20, tag = "GANK NEARBY", sound = "ally",
                text = s.killers .. " |cffffffffkilled|r " .. tostring(name), color = { 1, 0.45, 0.1 }, duration = 4,
                icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert })
        end
        PD.Chat("info", "Gank nearby: " .. s.killers .. " killed " .. tostring(name))
    end
    PD.GroupCallout("gankspot", name, "Gank nearby: " .. s.killers .. " killed " .. tostring(name) .. " at " .. s.zone)
    return true
end

----------------------------------------------------------------------
-- 14. ally kill credit
----------------------------------------------------------------------
GT.dedup = GT.dedup or {}
function PD.AllyKillCredit(attackerGUID, targetGUID)
    if Setting("allyKillCredit") == false then return false end
    if not UsableString(attackerGUID) or not UsableString(targetGUID) then return false end
    if not tostring(targetGUID):upper():match("^PLAYER%-") then return false end
    local ally = GroupMemberByGUID(attackerGUID)
    if not ally then return false end
    local key = Canon(targetGUID)
    local data = key and PD.playersByGUID and PD.playersByGUID[key]
    local ok, _, cls, _, _, _, name, realm = pcall(GetPlayerInfoByGUID, targetGUID)
    if not ok or not UsableString(name) then name, cls = data and data.name, data and data.class end
    if UsableString(name) and PD.JoinName and UsableString(realm) then name = PD.JoinName(name, realm) end
    if not UsableString(name) then return false end
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, key)
    local kos = PD.KOSGet and PD.KOSGet(name, key)
    if not rec and not kos then return false end            -- only enemies you track
    local now = time()
    if GT.dedup[key] and now - GT.dedup[key] < 3 then return false end
    for k, t in pairs(GT.dedup) do if now - t > 30 then GT.dedup[k] = nil end end
    GT.dedup[key] = now
    local an, ar = SV(UnitName, ally)
    local allyName = UsableString(an) and (PD.JoinName and PD.JoinName(an, ar) or an) or "ally"
    if rec then
        rec.allyKills = (tonumber(rec.allyKills) or 0) + 1
        rec.lastAllyKillAt = now
    end
    local mapID, x, y
    if PD.LastKnownPlayerPos then mapID, x, y = PD.LastKnownPlayerPos() end
    local entry = { time = now, enemy = name, enemyGuid = key, enemyClass = UsableString(cls) and cls or (rec and rec.class),
        enemyLevel = data and data.level, eventType = "ally_killed_enemy", zone = GetZoneText and SV(GetZoneText) or nil,
        mapID = mapID, x = x, y = y, ally = allyName, allyGuid = Canon(attackerGUID) }
    PD.db.allyKillLog = PD.db.allyKillLog or {}
    local HS = PD.history
    if HS and HS.Compact and PD.db.historyVersion == HS.VERSION then entry = HS.Compact(entry, "kill") end
    table.insert(PD.db.allyKillLog, 1, entry)     -- kept forever, like every other history list
    if HS and HS.Bump then HS.Bump() end
    GT.allyKills = GT.allyKills + 1
    GT.lastAllyKill = { victim = name, ally = allyName, at = now }
    if PD.ReplayNote then PD.ReplayNote("Y", name) end
    PD.Chat("info", "Ally kill: " .. allyName .. " killed " .. name .. " (credited to your records as an ally kill)")
    return true
end
function PD.AllyKillsOf(name, guid)
    local n = 0
    local key = Canon(guid)
    for _, k in ipairs((PD.db and PD.db.allyKillLog) or {}) do
        if (key and k.enemyGuid == key) or (not key and UsableString(k.enemy) and PD.NamesMatch and PD.NamesMatch(k.enemy, name)) then n = n + 1 end
    end
    return n
end

----------------------------------------------------------------------
-- 16. shared sightings
----------------------------------------------------------------------
local CLASSES = { WARRIOR = true, PALADIN = true, HUNTER = true, ROGUE = true, PRIEST = true, SHAMAN = true, MAGE = true,
    WARLOCK = true, DRUID = true, DEATHKNIGHT = true, MONK = true, DEMONHUNTER = true, EVOKER = true }
GT.sentPer = GT.sentPer or {}
GT.sendAt = GT.sendAt or -1000
GT.rx = GT.rx or {}
local SEND_PER_PLAYER, SEND_GAP = 60, 3
local SIGHT_MAX = 64

local function Clean(s) return (tostring(s or ""):gsub("[;|\r\n\t]", " "):sub(1, 40)) end

function PD.SharedSightingMessage(name, class, level, mapID, x, y)
    return string.format("S1;%s;%s;%d;%d;%d;%d", Clean(name), CLASSES[class] and class or "", tonumber(level) or 0,
        tonumber(mapID) or 0, math.floor((x or 0) * 1000 + 0.5), math.floor((y or 0) * 1000 + 0.5))
end

local function OnEnemySeenShare(name, guid, class, level)
    if Setting("sharedSightings") == false or Setting("sharedSightingsSend") == false then return end
    local channel = GroupChannel()
    if not channel or not UsableString(name) then return end
    local now = GetTime()
    local key = Canon(guid) or name
    if (GT.sentPer[key] and now - GT.sentPer[key] < SEND_PER_PLAYER) or now - GT.sendAt < SEND_GAP then return end
    local mapID, x, y
    if PD.LastKnownPlayerPos then mapID, x, y = PD.LastKnownPlayerPos() end
    if not mapID then return end
    for k, t in pairs(GT.sentPer) do if now - t >= SEND_PER_PLAYER then GT.sentPer[k] = nil end end
    GT.sentPer[key], GT.sendAt = now, now
    if SendAddon(PD.SharedSightingMessage(name, class, level, mapID, x, y), channel) then GT.sent = GT.sent + 1 end
end

-- parse + validate one received message; returns a table or nil, reason
function PD.SharedSightingParse(msg)
    if type(msg) ~= "string" or #msg > 160 then return nil, "size" end
    local name, class, level, mapID, x, y = msg:match("^S1;([^;]+);(%u*);(%d+);(%d+);(%d+);(%d+)$")
    if not name then return nil, "format" end
    local base = PD.SplitName and PD.SplitName(name) or name
    if not (PD.IsPlausibleName and PD.IsPlausibleName(base)) then return nil, "name" end
    if class ~= "" and not CLASSES[class] then return nil, "class" end
    level, mapID, x, y = tonumber(level), tonumber(mapID), tonumber(x), tonumber(y)
    if level > 90 or mapID < 1 or mapID > 100000 or x < 1 or x > 999 or y < 1 or y > 999 then return nil, "range" end
    return { name = name, class = class ~= "" and class or nil, level = level > 0 and level or nil, mapID = mapID, x = x / 1000, y = y / 1000 }
end

function PD.SharedSightingReceive(msg, channel, sender)
    if Setting("sharedSightings") == false then return false end
    if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" then GT.rejected = GT.rejected + 1 return false end
    if not UsableString(sender) then GT.rejected = GT.rejected + 1 return false end
    local me = SV(UnitName, "player")
    local sb = PD.SplitName and PD.SplitName(sender) or sender
    if UsableString(me) and (sb == me or (PD.NamesMatch and PD.NamesMatch(sb, me))) then return false end
    if not GroupMemberByName(sb) then GT.rejected = GT.rejected + 1 return false end        -- only from your group
    local now = GetTime()
    local r = GT.rx[sb]
    if not r or now - r.at > 30 then r = { at = now, n = 0 }; GT.rx[sb] = r end
    r.n = r.n + 1
    if r.n > 10 then GT.rejected = GT.rejected + 1 return false end                       -- per-sender throttle
    local s, why = PD.SharedSightingParse(msg)
    if not s then GT.rejected = GT.rejected + 1; GT.lastReject = why return false end
    GT.received = GT.received + 1
    local key = string.lower(s.name)
    local rec = GT.sightings[key]
    if not rec then
        if GT.sightN >= SIGHT_MAX then
            local oldK, oldT
            for k, v in pairs(GT.sightings) do if not oldT or v.at < oldT then oldK, oldT = k, v.at end end
            if oldK then GT.sightings[oldK] = nil; GT.sightN = GT.sightN - 1 end
        end
        rec = {}
        GT.sightings[key] = rec
        GT.sightN = GT.sightN + 1
    end
    rec.name, rec.class, rec.level, rec.mapID, rec.x, rec.y, rec.at, rec.from = s.name, s.class, s.level, s.mapID, s.x, s.y, time(), sb
    if PD.LastKnownNote then pcall(PD.LastKnownNote, "shared:" .. key, s.name, s.class, s.mapID, s.x, s.y, "party") end
    -- v4.7.5: the 360 ring alerts once (bearing from the map position); with ring360 off it stays silent
    if PD.RingNoteShared then pcall(PD.RingNoteShared, s.name, s.class, s.level, s.mapID, s.x, s.y) end
    return true                                                   -- silent: no chat, no banner, nothing saved
end

----------------------------------------------------------------------
-- 17. auto raid marker
----------------------------------------------------------------------
GT.pendingMark = false
function PD.AutoMarkCheck()
    if not Setting("autoRaidMarker") then return false end
    if SV(UnitExists, "target") ~= true or SV(UnitIsPlayer, "target") ~= true then return false end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer("target")) then return false end
    local name = PD.SafeUnitName and PD.SafeUnitName("target")
    local guid = PD.SafeUnitGUID and PD.SafeUnitGUID("target")
    if not (PD.KOSGet and PD.KOSGet(name, guid)) then return false end
    if InCombatLockdown and SV(InCombatLockdown) then GT.pendingMark = true return false end
    if IsInRaid and SV(IsInRaid) and not (SV(UnitIsGroupLeader, "player") or SV(UnitIsGroupAssistant, "player")) then return false end
    if GetRaidTargetIndex and SV(GetRaidTargetIndex, "target") == 8 then return false end
    if type(SetRaidTarget) ~= "function" then return false end
    local ok = pcall(SetRaidTarget, "target", 8)
    if ok then GT.marks = GT.marks + 1 else GT.markErrors = GT.markErrors + 1 end
    GT.pendingMark = false
    return ok
end

----------------------------------------------------------------------
-- events / hooks
----------------------------------------------------------------------
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = OnEnemySeenCallout
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = OnEnemySeenShare

local ev = CreateFrame("Frame")
for _, e in ipairs({ "CHAT_MSG_ADDON", "PLAYER_TARGET_CHANGED", "PLAYER_REGEN_ENABLED", "PLAYER_LOGIN" }) do pcall(ev.RegisterEvent, ev, e) end
ev:SetScript("OnEvent", function(_, event, a1, a2, a3, a4)
    if event == "CHAT_MSG_ADDON" then
        if a1 == SIGHT_PREFIX then
            if type(a2) == "string" and a2:sub(1, 3) == "S1;" then
                local ok, err = pcall(PD.SharedSightingReceive, a2, a3, a4)
                if not ok and PD.RecordAddonError then PD.RecordAddonError("shared-sighting", err) end
            end
        end
    elseif event == "PLAYER_TARGET_CHANGED" then
        pcall(PD.AutoMarkCheck)
    elseif event == "PLAYER_REGEN_ENABLED" then
        if GT.pendingMark then pcall(PD.AutoMarkCheck) end
    elseif event == "PLAYER_LOGIN" then
        if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
            local ok, r = pcall(C_ChatInfo.RegisterAddonMessagePrefix, SIGHT_PREFIX)
            GT.prefixRegistered = ok and r ~= false
        end
    end
end)

PD.RegisterCommand("sightings", function()
    local list = {}
    for _, s in pairs(GT.sightings) do list[#list + 1] = s end
    table.sort(list, function(a, b) return a.at > b.at end)
    PD.Reply("Shared sightings from your group: " .. #list .. " (sent " .. GT.sent .. ", received " .. GT.received .. ", refused " .. GT.rejected
        .. "). Never added to KOS automatically.")
    for i = 1, math.min(10, #list) do
        local s = list[i]
        PD.Reply(string.format("  %s%s - from %s, %d min ago", s.name, s.class and (" (" .. s.class .. ")") or "", tostring(s.from), math.floor((time() - s.at) / 60)))
    end
    if GT.lastSpot then PD.Reply("Last gank nearby: " .. GT.lastSpot.killers .. " killed " .. tostring(GT.lastSpot.victim) .. " (" .. GT.lastSpot.zone .. ")") end
end, { "  /pd sightings        - Enemy sightings shared by your group (one alert each with the 360 ring; silent with /pd ring off), last gank spotted nearby" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GroupTools.lua") end end
