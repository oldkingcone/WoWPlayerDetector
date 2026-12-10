----------------------------------------------------------------------
-- PlayerDetector - KOSImport.lua (v4.5.8+)
-- Author: Oldkingcone
--
-- One-shot import of Kill On Sight lists into PD's KOS list (PD.db.kos):
--   * from other addons' SavedVariables, when that addon is installed and
--     enabled (its globals exist once it has loaded - see OptionalDeps in the TOC):
--       Spy / Spy Classic / Spy (Forever)   SpyPerCharDB, SpyDB
--       VanasKoS                            VanasKoSDB
--       Kill on Sight (Milestorme)          KillOnSightDB
--       True Spy                            TrueSpyDB
--       Forever Simple Spy ("ForeverSpy")   ForeverSpyDB
--       Social Score (Forever)              SocialScoreDB
--   * from pasted plain text (names separated by newlines, commas or semicolons,
--     optional reason after " - ", a tab or a colon), PD's own "PDKOS1|..." export
--     string and True Spy's "TSPYKOS1~~..." string.
--
-- Rules: add-only. Existing PD entries and their reasons are never overwritten,
-- renamed or deleted; the source reason and date are kept as a note on the new
-- entry; every imported entry carries .source. Nothing runs per frame (no
-- OnUpdate, no timers); every table is built when the import runs and dropped
-- afterwards. Chat gets exactly one summary line per import.
--
-- Commands (wraps the existing /pd kos handler; everything else falls through):
--   /pd kos import                       list the detected sources
--   /pd kos import <source|all> [allfactions] [allrealms] [shared]
--   /pd kos import paste [text]          open the paste dialog (or import the text)
--   /pd kos import PDKOS1|...            unchanged: PD's own export string
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before KOSImport.lua!") end

local IsSecretValue = issecretvalue

local function Usable(v)
    return v ~= nil and not (IsSecretValue and IsSecretValue(v))
end
local function IsStr(v)
    return Usable(v) and type(v) == "string"
end
-- Other addons' globals are read with rawget: no "undefined global" noise when
-- the addon is not installed, and no metatable surprises.
local function G(name)
    return rawget(_G, name)
end
local function Tbl(v)
    return Usable(v) and type(v) == "table" and v or nil
end

-- Every line here answers something the user asked for (a command or a button), so it
-- goes out as a "reply": shown at every chat level, never as detection chatter.
local function Say(msg) return PD.Print(msg, "reply") end

local function Trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

----------------------------------------------------------------------
-- Name normalization ("Name" / "First Last" / either with a "-Realm" suffix; the Spy spelling "First-Last" on Forever)
----------------------------------------------------------------------
-- PD keys a KOS entry by the part before the first "-" (KOS.lua NameKey) and shows
-- the name as typed. Normalized form: "Name", or "Name-Suffix" where Suffix is the
-- realm (Classic) or the surname (Forever, which hands the surname where Classic
-- had the realm). Spaces become "-" for "First Last"; realm spaces are dropped
-- (PD.CensusFullName does the same). Case is fixed only for plain ASCII names that
-- are all lower or all upper case.
local function CapPart(s)
    if s:find("[\128-\255]") then return s end
    if s == s:lower() or s == s:upper() then
        return s:sub(1, 1):upper() .. s:sub(2):lower()
    end
    return s
end

local function LocalRealmKey()
    local r
    if PD.CensusMyRealm then r = PD.CensusMyRealm() end
    if not (IsStr(r) and r ~= "") then
        local f = G("GetNormalizedRealmName")
        if f then local ok, v = pcall(f); if ok and IsStr(v) then r = v end end
    end
    if not (IsStr(r) and r ~= "") then
        local f = G("GetRealmName")
        if f then local ok, v = pcall(f); if ok and IsStr(v) then r = v end end
    end
    if IsStr(r) and r ~= "" then return (r:gsub("[%s%-]", ""):lower()) end
    return nil
end

-- Returns name, keyLower, realm  (or nil, reason).
-- v4.5.10: the name is the FULL player name: "First Last" (a space) or "Name". The key used to dedupe is the
-- whole lower-cased name, so two players who share a first name stay two entries. A realm suffix is returned
-- separately ("Name-Realm", "First Last-Realm"); on a surname client (Forever) a bare "First-Last" is the
-- Spy-style spelling of "First Last" (PD.SplitName decides). Case is fixed only for plain ASCII names that are
-- all lower or all upper case.
local function CapPart(s)
    if s:find("[\128-\255]") then return s end
    if s == s:lower() or s == s:upper() then
        return s:sub(1, 1):upper() .. s:sub(2):lower()
    end
    return s
end

local function LocalRealmKey()
    local r
    if PD.CensusMyRealm then r = PD.CensusMyRealm() end
    if not (IsStr(r) and r ~= "") then
        local f = G("GetNormalizedRealmName")
        if f then local ok, v = pcall(f); if ok and IsStr(v) then r = v end end
    end
    if not (IsStr(r) and r ~= "") then
        local f = G("GetRealmName")
        if f then local ok, v = pcall(f); if ok and IsStr(v) then r = v end end
    end
    if IsStr(r) and r ~= "" then return (r:gsub("[%s%-]", ""):lower()) end
    return nil
end

function PD.KOSImportNormalizeName(raw, realmHint)
    if not IsStr(raw) then return nil, "not a name" end
    local s = raw:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("[%c|~]", " ")
    s = s:gsub("\226\128[\147\148]", "-")           -- en/em dash
    s = Trim(s):gsub("%s+", " "):gsub("%s*%-%s*", "-")
    if PD.CleanName then s = PD.CleanName(s) or "" end   -- quotes and extra spaces
    if s == "" then return nil, "empty" end
    do   -- everything after the hyphen is the realm: its spaces are not part of a name ("Name-Azjol Nerub")
        local l, r = s:match("^(.-)%-([^%-]+)$")
        if l and l ~= "" then s = l .. "-" .. r:gsub("%s+", "") end
    end
    local base, realm
    if PD.SplitName then base, realm = PD.SplitName(s) else base, realm = s, nil end
    if not base then return nil, "empty" end
    local first, second = base:match("^(%S+) (%S+)$")
    if not first then
        if base:find(" ", 1, true) then return nil, "not a player name" end
        first = base
    end
    if second and not second:match("^[%a\128-\255]+$") then return nil, "not a player name" end
    if second and #second > 24 then return nil, "not a player name" end
    if realm then realm = realm:gsub("%s+", "") end
    if (not realm or realm == "") and IsStr(realmHint) and realmHint ~= "" and not (PD.SecondNameIsSurname and PD.SecondNameIsSurname()) then
        local hint = realmHint:gsub("[%s%-]", "")
        local mine = LocalRealmKey()
        if hint ~= "" and mine and hint:lower() ~= mine then realm = hint end
    end
    if realm == "" then realm = nil end
    if #first < 2 or #first > 24 or not first:match("^[%a\128-\255]+$") then return nil, "not a player name" end
    if realm and (#realm > 40 or not realm:match("^[%w'\128-\255%-]+$")) then return nil, "bad realm" end
    first = CapPart(first)
    local name = second and (first .. " " .. CapPart(second)) or first
    if #name > 64 then return nil, "too long" end
    return name, name:lower(), realm and CapPart(realm) or nil
end
local Normalize = PD.KOSImportNormalizeName

local function CleanReason(s, maxLen)
    if not IsStr(s) then return "" end
    s = s:gsub("[|~%c]", " ")
    s = Trim(s):gsub("%s+", " ")
    return s:sub(1, maxLen or 80)
end

local function ValidClass(c)
    if not IsStr(c) then return nil end
    c = c:upper()
    if c:match("^%u+$") and #c <= 20 then return c end
    return nil
end
local function ValidLevel(l)
    l = tonumber(l)
    if l and l >= 1 and l <= 100 and l == math.floor(l) then return l end
    return nil
end
local function ValidTime(t)
    t = tonumber(t)
    if t and t > 946684800 and t < 4102444800 then return math.floor(t) end -- 2000..2100
    return nil
end

----------------------------------------------------------------------
-- Candidate collection
-- emit(rawName, info) with info = { reason, added, class, level, guild, realm }
----------------------------------------------------------------------
local function PlayerFaction()
    local f = G("UnitFactionGroup")
    if not f then return nil end
    local ok, v = pcall(f, "player")
    if ok and IsStr(v) and v ~= "" then return v:lower() end
    return nil
end

local function RealmNames()
    local list = {}
    local spy = Tbl(G("Spy"))
    if spy then
        if IsStr(spy.StoreRealm) then list[#list + 1] = spy.StoreRealm end
        if IsStr(spy.RealmName) then list[#list + 1] = spy.RealmName end
    end
    for _, fn in ipairs({ "GetRealmName", "GetNormalizedRealmName" }) do
        local f = G(fn)
        if f then
            local ok, v = pcall(f)
            if ok and IsStr(v) and v ~= "" then list[#list + 1] = v end
        end
    end
    return list
end

-- Keys of `tbl` (realm-keyed) to read: the ones that match this realm; all of them
-- when none match (Forever does not reliably report a realm) or opts.allrealms.
local function PickRealmKeys(tbl, opts)
    local keys, all = {}, {}
    for k, v in pairs(tbl) do
        if type(k) == "string" and Tbl(v) then all[#all + 1] = k end
    end
    table.sort(all)
    if opts and opts.allrealms then return all end
    local mine = {}
    for _, r in ipairs(RealmNames()) do mine[r:lower():gsub("[%s%-]", "")] = true end
    for _, k in ipairs(all) do
        if mine[(k:lower():gsub("[%s%-]", ""))] then keys[#keys + 1] = k end
    end
    if #keys == 0 then return all end
    return keys
end

local function FactionOK(key, opts)
    if opts and opts.allfactions then return true end
    local mine = PlayerFaction()
    if not mine then return true end
    return type(key) == "string" and key:lower() == mine
end

local function SortedKeys(t)
    local keys = {}
    for k in pairs(t) do if type(k) == "string" then keys[#keys + 1] = k end end
    table.sort(keys)
    return keys
end

-- Spy: reason = { ["Attacked me for no reason"] = true, ["Enter your own reason..."] = "text" }
local function SpyReasonText(r)
    if IsStr(r) then return r end
    r = Tbl(r)
    if not r then return nil end
    local parts = {}
    for k, v in pairs(r) do
        if IsStr(v) and v ~= "" then
            parts[#parts + 1] = v
        elseif v == true and IsStr(k) and k ~= "" then
            parts[#parts + 1] = k
        end
    end
    if #parts == 0 then return nil end
    table.sort(parts)
    return table.concat(parts, ", ")
end

local function SpyInfo(pdata, added)
    local info = { added = ValidTime(added) }
    pdata = Tbl(pdata)
    if pdata then
        info.reason = SpyReasonText(pdata.reason)
        info.class = ValidClass(pdata.class)
        info.level = ValidLevel(pdata.level)
        if IsStr(pdata.guild) then info.guild = CleanReason(pdata.guild, 48) end
        if not info.added then info.added = ValidTime(pdata.added) end
    end
    return info
end

local function CollectSpy(opts, emit, skip)
    local perChar, shared = Tbl(G("SpyPerCharDB")), Tbl(G("SpyDB"))
    -- This character's list: SpyPerCharDB.KOSData[name] = time added
    local kos = perChar and Tbl(perChar.KOSData)
    if kos then
        local players = Tbl(perChar.PlayerData)
        for _, name in ipairs(SortedKeys(kos)) do
            emit(name, SpyInfo(players and players[name], kos[name]))
        end
    end
    -- Account store: SpyDB.kosData[realm][faction][character][name] = playerData + .added
    -- (other characters' lists); SpyDB.removeKOSData[realm][faction][name] = time removed
    local kd = shared and Tbl(shared.kosData)
    if kd then
        local rem = Tbl(shared.removeKOSData)
        for _, realm in ipairs(PickRealmKeys(kd, opts)) do
            local byFaction = kd[realm]
            for _, faction in ipairs(SortedKeys(byFaction)) do
                if FactionOK(faction, opts) and Tbl(byFaction[faction]) then
                    local tomb = rem and Tbl(rem[realm]) and Tbl(rem[realm][faction]) or nil
                    for _, char in ipairs(SortedKeys(byFaction[faction])) do
                        local list = Tbl(byFaction[faction][char])
                        if list then
                            for _, name in ipairs(SortedKeys(list)) do
                                if tomb and tomb[name] then
                                    skip("removed on another character")
                                else
                                    local p = list[name]
                                    emit(name, SpyInfo(p, type(p) == "table" and p.added or nil))
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

-- VanasKoS (AceDB): VanasKoSDB.namespaces.DefaultLists.faction[Faction].koslist.players[key]
--   = { name, realm, reason, created, owner, ... }   (key = "name-realm", lower case;
--   owner ~= nil marks entries received by sync from somebody else).
-- Pre-5.0 layout: ...DefaultLists.factionrealm["Faction - Realm"].koslist.players[Name]
local function VanasEntry(name, e, emit, opts)
    e = Tbl(e)
    if not e then return false end
    if e.owner ~= nil and not (opts and opts.shared) then return "synced from another player" end
    local raw = IsStr(e.name) and e.name or name
    emit(raw, { reason = IsStr(e.reason) and e.reason or nil, added = ValidTime(e.created),
        realm = IsStr(e.realm) and e.realm or nil })
    return true
end

local function CollectVanas(opts, emit, skip)
    local db = Tbl(G("VanasKoSDB"))
    local ns = db and Tbl(db.namespaces)
    local dl = ns and Tbl(ns.DefaultLists)
    if not dl then return end
    local fac = Tbl(dl.faction)
    if fac then
        for _, faction in ipairs(SortedKeys(fac)) do
            local kl = Tbl(fac[faction]) and Tbl(fac[faction].koslist)
            local players = kl and Tbl(kl.players)
            if players and FactionOK(faction, opts) then
                for _, key in ipairs(SortedKeys(players)) do
                    local r = VanasEntry(key, players[key], emit, opts)
                    if r ~= true then skip(r or "bad entry") end
                end
            end
        end
    end
    local old = Tbl(dl.factionrealm)
    if old then
        for _, fr in ipairs(SortedKeys(old)) do
            local faction = fr:match("^(.-) %- ") or fr
            local kl = Tbl(old[fr]) and Tbl(old[fr].koslist)
            local players = kl and Tbl(kl.players)
            if players and FactionOK(faction, opts) then
                for _, key in ipairs(SortedKeys(players)) do
                    local r = VanasEntry(key, players[key], emit, opts)
                    if r ~= true then skip(r or "bad entry") end
                end
            end
        end
    end
end

-- Kill on Sight (Milestorme): KillOnSightDB.global.data.players[lowerName]
--   = { name, class, type = "KoS", reason, addedBy, addedAt, modifiedAt, lastSeenAt, lastSeenZone }
-- Older builds: KillOnSightDB.realms[realm].data.players
local function KosPlayers(players, emit, skip)
    for _, key in ipairs(SortedKeys(players)) do
        local e = Tbl(players[key])
        if not e then
            skip("bad entry")
        else
            local t = IsStr(e.type) and e.type:lower() or nil
            if t == "honor" or t == "honour" or t == "bounty" then
                skip("not a KoS entry (" .. t .. ")")
            else
                emit(IsStr(e.name) and e.name or key, { reason = IsStr(e.reason) and e.reason or nil,
                    added = ValidTime(e.addedAt), class = ValidClass(e.class) })
            end
        end
    end
end
local function CollectKillOnSight(opts, emit, skip)
    local db = Tbl(G("KillOnSightDB"))
    if not db then return end
    local gl = Tbl(db.global)
    local data = gl and Tbl(gl.data)
    if data and Tbl(data.players) then KosPlayers(data.players, emit, skip) end
    local realms = Tbl(db.realms)
    if realms then
        for _, r in ipairs(SortedKeys(realms)) do
            local d = Tbl(realms[r]) and Tbl(realms[r].data)
            if d and Tbl(d.players) then KosPlayers(d.players, emit, skip) end
        end
    end
end

-- True Spy: TrueSpyDB.realms[realm].kos[name] = { reason, added }
--           TrueSpyDB.realms[realm].history[name] = { class, level, ... }
local function CollectTrueSpy(opts, emit, skip)
    local db = Tbl(G("TrueSpyDB"))
    local realms = db and Tbl(db.realms)
    if not realms then return end
    for _, r in ipairs(PickRealmKeys(realms, opts)) do
        local kos = Tbl(realms[r].kos)
        local hist = Tbl(realms[r].history)
        if kos then
            for _, name in ipairs(SortedKeys(kos)) do
                local e = kos[name]
                local info = {}
                if type(e) == "table" then
                    info.reason = IsStr(e.reason) and e.reason or nil
                    info.added = ValidTime(e.added)
                elseif ValidTime(e) then
                    info.added = ValidTime(e)
                end
                local h = hist and Tbl(hist[name])
                if h then info.class, info.level = ValidClass(h.class), ValidLevel(h.level) end
                emit(name, info)
            end
        end
    end
end

-- Forever Simple Spy: ForeverSpyDB.realms[realm][name] = { name, kos = true, ignore, note,
--   class, level, guild, lastSeen, kills, deaths, ... }   (history record per player)
-- Guild marks are separate (ForeverSpyDB.kosGuilds) and are not imported.
local function CollectForeverSpy(opts, emit, skip)
    local db = Tbl(G("ForeverSpyDB"))
    local realms = db and Tbl(db.realms)
    if not realms then return end
    for _, r in ipairs(SortedKeys(realms)) do
        local hist = Tbl(realms[r])
        if hist then
            for _, key in ipairs(SortedKeys(hist)) do
                local rec = Tbl(hist[key])
                if rec and rec.kos == true then
                    if rec.ignore then
                        skip("also on ignore list")
                    else
                        emit(IsStr(rec.name) and rec.name or key, {
                            reason = IsStr(rec.note) and rec.note or nil,
                            class = ValidClass(rec.class), level = ValidLevel(rec.level),
                            guild = IsStr(rec.guild) and CleanReason(rec.guild, 48) or nil,
                            lastSeen = ValidTime(rec.lastSeen) })
                    end
                end
            end
        end
    end
end

-- Social Score (Forever): SocialScoreDB.kos[key] = { name = "First Last", realm = "", note, added,
--   lastSeen, lastAlerted, sightings, lastZone, ... }   (realmless two-word names; guild KOS is
--   SocialScoreDB.kosGuilds and is not imported)
local function CollectSocialScore(opts, emit, skip)
    local db = Tbl(G("SocialScoreDB"))
    local kos = db and Tbl(db.kos)
    if not kos then return end
    for _, key in ipairs(SortedKeys(kos)) do
        local rec = Tbl(kos[key])
        if not rec then
            skip("bad entry")
        else
            emit(IsStr(rec.name) and rec.name ~= "" and rec.name or key, {
                reason = IsStr(rec.note) and rec.note or nil, added = ValidTime(rec.added),
                lastSeen = ValidTime(rec.lastSeen) })
        end
    end
end

local SOURCES = {
    { id = "spy", label = "Spy", addons = { "Spy" }, vars = "SpyPerCharDB, SpyDB", collect = CollectSpy,
      present = function() return Tbl(G("SpyPerCharDB")) or Tbl(G("SpyDB")) end },
    { id = "vanaskos", label = "VanasKoS", addons = { "VanasKoS" }, vars = "VanasKoSDB", collect = CollectVanas,
      present = function() return Tbl(G("VanasKoSDB")) end },
    { id = "killonsight", label = "Kill on Sight", addons = { "KillOnSight" }, vars = "KillOnSightDB", collect = CollectKillOnSight,
      present = function() return Tbl(G("KillOnSightDB")) end },
    { id = "truespy", label = "True Spy", addons = { "TrueSpy" }, vars = "TrueSpyDB", collect = CollectTrueSpy,
      present = function() return Tbl(G("TrueSpyDB")) end },
    { id = "foreverspy", label = "Forever Simple Spy", addons = { "ForeverSpy" }, vars = "ForeverSpyDB", collect = CollectForeverSpy,
      present = function() return Tbl(G("ForeverSpyDB")) end },
    { id = "socialscore", label = "Social Score", addons = { "SocialScoreForever" }, vars = "SocialScoreDB", collect = CollectSocialScore,
      present = function() return Tbl(G("SocialScoreDB")) end },
}
local SOURCE_BY_ID, ALIAS = {}, {
    spyclassic = "spy", spyforever = "spy", vanas = "vanaskos", kos = "killonsight", kill = "killonsight",
    ["kill-on-sight"] = "killonsight", tspy = "truespy", fspy = "foreverspy", foreverspy = "foreverspy",
    foreversimplespy = "foreverspy", simplespy = "foreverspy", ss = "socialscore", socialscoreforever = "socialscore",
}
for _, s in ipairs(SOURCES) do SOURCE_BY_ID[s.id] = s end
PD.KOSImportSources = SOURCES

local function AddonKnown(names)
    for _, n in ipairs(names) do
        local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or G("IsAddOnLoaded")
        if loaded then
            local ok, v = pcall(loaded, n)
            if ok and v then return "loaded" end
        end
    end
    for _, n in ipairs(names) do
        local info = (C_AddOns and C_AddOns.GetAddOnInfo) or G("GetAddOnInfo")
        if info then
            local ok, v = pcall(info, n)
            if ok and IsStr(v) and v ~= "" then return "installed" end
        end
    end
    return nil
end

----------------------------------------------------------------------
-- Collect -> normalized, merged candidate list
----------------------------------------------------------------------
-- Returns list (sorted by name), skipped count, skipped-reason counts.
local function Collect(source, opts)
    local byShort, list, skipped, why = {}, {}, 0, {}
    local function skip(reason)
        skipped = skipped + 1
        reason = tostring(reason or "skipped")
        why[reason] = (why[reason] or 0) + 1
    end
    local function emit(raw, info)
        local name, short, realm = Normalize(raw, info and info.realm)
        if not name then skip("invalid name"); return end
        local c = byShort[short]
        if c then
            -- same player listed twice by the source (character list + account store): merge
            if (not c.reason or c.reason == "") and info.reason then c.reason = info.reason end
            if info.added and (not c.added or info.added < c.added) then c.added = info.added end
            c.class = c.class or info.class
            c.level = c.level or info.level
            c.guild = c.guild or info.guild
            c.lastSeen = c.lastSeen or info.lastSeen
            c.realm = c.realm or realm
            return
        end
        c = { name = name, realm = realm, reason = info.reason, added = info.added, class = info.class, level = info.level,
            guild = info.guild, lastSeen = info.lastSeen }
        byShort[short] = c
        list[#list + 1] = c
    end
    local ok, err = pcall(source.collect, opts or {}, emit, skip)
    if not ok and PD.RecordAddonError then PD.RecordAddonError("kos-import:" .. source.id, err) end
    table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
    return list, skipped, why
end

----------------------------------------------------------------------
-- Apply candidates (add-only)
----------------------------------------------------------------------
local function DateText(t)
    if not t or not G("date") then return nil end
    local ok, s = pcall(date, "%Y-%m-%d", t)
    return ok and s or nil
end

local function BuildNote(label, c)
    local reason = CleanReason(c.reason, 160)
    local parts = { label .. ": " .. (reason ~= "" and reason or "no reason given") }
    local d = DateText(c.added)
    if d then parts[#parts + 1] = "added " .. d
    elseif c.lastSeen and DateText(c.lastSeen) then parts[#parts + 1] = "last seen " .. DateText(c.lastSeen) end
    return table.concat(parts, "; "):sub(1, 240)
end

local function NewResult()
    return { added = 0, present = 0, skipped = 0, sources = {}, why = {} }
end

local function Apply(label, cands, skipped, why, res, batch)
    local kos = PD.db.kos
    local now = time()
    local sub = { label = label, found = #cands + skipped, added = 0, present = 0, skipped = skipped }
    for _, c in ipairs(cands) do
        local short = c.name:lower()   -- v4.5.10: the whole "First Last"
        if batch[short] or PD.KOSGet(c.name, nil, true) then
            sub.present = sub.present + 1
        else
            local key = PD.KOSNameKey(c.name)
            if kos[key] ~= nil then
                sub.present = sub.present + 1 -- never replace whatever sits on that key
            else
                local reason = CleanReason(c.reason, 80)
                if reason == "" then reason = "imported from " .. label end
                kos[key] = {
                    name = c.name, realm = c.realm, guid = nil, reason = reason, addedAt = now, auto = false, sightings = 0,
                    source = label, importedAt = now, srcAddedAt = c.added, note = BuildNote(label, c),
                    class = c.class, level = c.level, guild = c.guild,
                }
                batch[short] = true
                sub.added = sub.added + 1
                -- an explicit import re-lists a name that was once removed by hand
                if PD.db.kosIgnore then PD.db.kosIgnore[key] = nil end
            end
        end
    end
    res.added = res.added + sub.added
    res.present = res.present + sub.present
    res.skipped = res.skipped + sub.skipped
    res.sources[#res.sources + 1] = sub
    for k, n in pairs(why or {}) do res.why[k] = (res.why[k] or 0) + n end
end

local function Finish(res, what)
    if res.added > 0 then
        PD.KOSIndexDirty()
        if PD.RefreshKOSWindow then PD.RefreshKOSWindow() end
    end
    PD.db.kosImportLog = PD.db.kosImportLog or {}
    local log = PD.db.kosImportLog
    log[#log + 1] = { at = time(), what = what, added = res.added, present = res.present, skipped = res.skipped }
    local line = string.format("%s: %d added, %d already present, %d skipped.", "KOS import (" .. what .. ")",
        res.added, res.present, res.skipped)
    if #res.sources > 1 then
        local parts = {}
        for _, s in ipairs(res.sources) do
            parts[#parts + 1] = string.format("%s %d/%d/%d", s.label, s.added, s.present, s.skipped)
        end
        line = line .. " (" .. table.concat(parts, "; ") .. ")"
    end
    local prefix = PD.ColorText and (PD.ColorText("KOS:", 1, 0.2, 0.2) .. " ") or "KOS: "
    Say(prefix .. line)
    return res
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------
-- Detected sources: array of { id, label, vars, count, new, skipped, state }
function PD.KOSImportDetect(opts)
    local out = {}
    for _, s in ipairs(SOURCES) do
        local present = s.present()
        local row = { id = s.id, label = s.label, vars = s.vars, state = "missing", count = 0, new = 0, skipped = 0 }
        if present then
            local cands, skipped = Collect(s, opts)
            row.state, row.count, row.skipped = "ready", #cands, skipped
            if PD.db then
                for _, c in ipairs(cands) do if not PD.KOSGet(c.name, nil, true) then row.new = row.new + 1 end end
            end
        else
            local k = AddonKnown(s.addons)
            row.state = k == "loaded" and "empty" or (k == "installed" and "disabled" or "missing")
        end
        out[#out + 1] = row
    end
    return out
end

-- ids: array of source ids, or "all" (every source that has data)
function PD.KOSImportFromAddons(ids, opts)
    if not (PD.db) then return nil, "PlayerDetector is still loading" end
    PD.db.kos = PD.db.kos or {}
    local list = {}
    if ids == "all" then
        for _, s in ipairs(SOURCES) do if s.present() then list[#list + 1] = s end end
    else
        for _, id in ipairs(ids) do
            local s = SOURCE_BY_ID[ALIAS[id] or id]
            if s then list[#list + 1] = s end
        end
    end
    if #list == 0 then return nil, "no KOS source found" end
    local res, batch, labels = NewResult(), {}, {}
    for _, s in ipairs(list) do
        if s.present() then
            local cands, skipped, why = Collect(s, opts)
            Apply(s.label, cands, skipped, why, res, batch)
        else
            res.sources[#res.sources + 1] = { label = s.label, found = 0, added = 0, present = 0, skipped = 0, notLoaded = true }
        end
        labels[#labels + 1] = s.label
    end
    return Finish(res, table.concat(labels, "+"))
end

----------------------------------------------------------------------
-- Paste parser
----------------------------------------------------------------------
-- text -> array of { name = raw, reason = string|nil }
function PD.KOSImportParseText(text)
    local out = {}
    if not IsStr(text) then return out end
    text = text:gsub("^\239\187\191", "")
    text = text:gsub("\226\128[\147\148]", "-")
    local trimmed = Trim(text)
    if trimmed:sub(1, 6):upper() == "PDKOS2" and PD.KOSParseExport then   -- v4.6.0: name~class~date~reason
        local list = PD.KOSParseExport(trimmed)
        for _, e in ipairs(list or {}) do
            out[#out + 1] = { name = e.name, reason = e.reason, class = e.class, added = e.added }
        end
        return out
    end
    if trimmed:sub(1, 6) == "PDKOS1" then
        local body = trimmed:sub(7):gsub("^|", "")
        for chunk in (body .. "|"):gmatch("([^|]*)|") do
            local name, reason = chunk:match("^([^~]*)~?(.*)$")
            if name and name:match("%S") then out[#out + 1] = { name = name, reason = reason ~= "" and reason or nil } end
        end
        return out
    end
    if trimmed:sub(1, 8) == "TSPYKOS1" then
        for entry in trimmed:gmatch("~~([^~]+)") do
            local name, reason = entry:match("^([^|]+)|?(.*)$")
            if name and name:match("%S") then out[#out + 1] = { name = name, reason = reason ~= "" and reason or nil } end
        end
        return out
    end
    for line in (text .. "\n"):gmatch("([^\r\n]*)[\r\n]") do
        line = Trim(line)
        if line ~= "" and line:sub(1, 1) ~= "#" and line:sub(1, 2) ~= "//" then
            line = line:gsub("^[%-%*\226]+%s+", ""):gsub("^%d+[%.%)]%s+", "")
            for seg in (line .. ";"):gmatch("([^;]*);") do
                seg = Trim(seg)
                if seg ~= "" then
                    local n, r = seg:match("^([^\t]+)\t+(.*)$")
                    if not n then n, r = seg:match("^(.-)%s+%-+%s+(.*)$") end
                    if not n then n, r = seg:match("^([^:]+):%s*(.*)$") end
                    if n and n:match("%S") then
                        r = Trim(r:gsub("\t+", " "))
                        out[#out + 1] = { name = n, reason = r ~= "" and r or nil }
                    else
                        for part in (seg .. ","):gmatch("([^,]*),") do
                            part = Trim(part)
                            if part ~= "" then out[#out + 1] = { name = part } end
                        end
                    end
                end
            end
        end
    end
    return out
end

-- Returns the result table (see Finish) or nil, error
function PD.KOSImportFromText(text)
    if not PD.db then return nil, "PlayerDetector is still loading" end
    PD.db.kos = PD.db.kos or {}
    local entries = PD.KOSImportParseText(text)
    if #entries == 0 then return nil, "nothing to import (no names found)" end
    local source = { id = "paste", collect = function(_, emit)
        for _, e in ipairs(entries) do emit(e.name, { reason = e.reason, class = e.class, added = e.added }) end
    end }
    local cands, skipped, why = Collect(source, nil)
    local res = NewResult()
    Apply("pasted list", cands, skipped, why, res, {})
    return Finish(res, "pasted list")
end

----------------------------------------------------------------------
-- Paste dialog
----------------------------------------------------------------------
local dialog

local function RefreshDialogButtons()
    if not dialog then return end
    local n = 0
    for _, row in ipairs(PD.KOSImportDetect()) do if row.state == "ready" then n = n + row.new end end
    dialog.addons:SetText(n > 0 and ("Import from addons (" .. n .. " new)") or "Import from addons")
end

function PD.KOSImportOpen()
    if not dialog then
        local f = CreateFrame("Frame", "PDKOSImportFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(520, 330)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.title:SetText("Import KOS list")
        f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f.hint:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -30)
        f.hint:SetWidth(490)
        f.hint:SetJustifyH("LEFT")
        f.hint:SetText("Paste names separated by new lines, commas or semicolons. Add a reason after \" - \", a tab or a colon "
            .. "(e.g. Stabbyrogue - ganked me at the farm). PlayerDetector (PDKOS2 / PDKOS1) and True Spy export strings work too. "
            .. "Existing entries are never changed.")
        local bg = CreateFrame("Frame", nil, f)
        bg:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -82)
        bg:SetSize(490, 190)
        local t = bg:CreateTexture(nil, "BACKGROUND")
        t:SetAllPoints(bg)
        t:SetColorTexture(0, 0, 0, 0.45)
        local scroll = CreateFrame("ScrollFrame", nil, bg, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", bg, "TOPLEFT", 4, -4)
        scroll:SetPoint("BOTTOMRIGHT", bg, "BOTTOMRIGHT", -24, 4)
        f.edit = CreateFrame("EditBox", nil, scroll)
        f.edit:SetMultiLine(true)
        f.edit:SetAutoFocus(false)
        f.edit:SetFontObject("ChatFontNormal")
        f.edit:SetWidth(455)
        f.edit:SetMaxLetters(0)
        scroll:SetScrollChild(f.edit)
        f.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus(); f:Hide() end)
        bg:EnableMouse(true)
        bg:SetScript("OnMouseDown", function() f.edit:SetFocus() end)
        f.accept = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.accept:SetSize(100, 24)
        f.accept:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 14)
        f.accept:SetText("Import")
        f.accept:SetScript("OnClick", function()
            local text = f.edit:GetText()
            local res, err = PD.KOSImportFromText(text)
            if not res then Say("KOS import: " .. tostring(err)) return end
            f.edit:SetText("")
            f.edit:ClearFocus()
            f:Hide()
        end)
        f.addons = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.addons:SetSize(190, 24)
        f.addons:SetPoint("LEFT", f.accept, "RIGHT", 8, 0)
        f.addons:SetText("Import from addons")
        f.addons:SetScript("OnClick", function()
            local res, err = PD.KOSImportFromAddons("all")
            if not res then
                Say("KOS import: no Spy, VanasKoS, Kill on Sight, True Spy, Forever Simple Spy or Social Score data found. "
                    .. "Enable the addon and /reload (or paste names here).")
                return
            end
            f:Hide()
        end)
        f.cancel = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.cancel:SetSize(100, 24)
        f.cancel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 14)
        f.cancel:SetText("Cancel")
        f.cancel:SetScript("OnClick", function() f.edit:ClearFocus(); f:Hide() end)
        f:Hide()
        dialog = f
        PD.kosImportDialog = f
    end
    dialog:Show()
    RefreshDialogButtons()
end

----------------------------------------------------------------------
-- Commands: wrap the existing /pd kos handler (KOS.lua); only "import ..." is ours.
----------------------------------------------------------------------
local STATE_TEXT = {
    ready = "ready", empty = "loaded, but no KOS data yet",
    disabled = "installed but not loaded: enable it and /reload", missing = "not installed",
}

local function ListSources()
    Say("KOS import sources (/pd kos import <source|all>, /pd kos import paste):")
    for _, row in ipairs(PD.KOSImportDetect()) do
        local extra = row.state == "ready" and string.format(": %d found, %d new%s", row.count, row.new,
            row.skipped > 0 and (", " .. row.skipped .. " skipped") or "") or ""
        Say(string.format("  %s (%s) - %s%s", row.id, row.label, STATE_TEXT[row.state] or row.state, extra))
    end
    Say("  Options after a source: allfactions, allrealms, shared (VanasKoS entries synced from others).")
end

local function HandleImport(args, msg)
    local a3 = args[3]
    if not a3 then ListSources() return true end
    local head = a3:upper():sub(1, 6)
    if head == "PDKOS1" or head == "PDKOS2" then return false end -- PD's own export string: KOS.lua handler
    if a3 == "paste" then
        local rest = PD.SlashRest and PD.SlashRest(msg, 3) or ""
        if rest ~= "" then
            local res, err = PD.KOSImportFromText(rest)
            if not res then Say("KOS import: " .. tostring(err)) end
        else
            PD.KOSImportOpen()
        end
        return true
    end
    local opts, ids = {}, {}
    for i = 3, #args do
        local w = args[i]
        if w == "allfactions" or w == "allrealms" or w == "shared" then
            opts[w] = true
        elseif w == "all" then
            ids = "all"
        elseif ids ~= "all" then
            ids[#ids + 1] = w
        end
    end
    if ids ~= "all" then
        for _, w in ipairs(ids) do
            if not SOURCE_BY_ID[ALIAS[w] or w] then
                Say("KOS import: unknown source '" .. w .. "'. /pd kos import lists the sources.")
                return true
            end
        end
    end
    local res, err = PD.KOSImportFromAddons(ids, opts)
    if not res then
        Say("KOS import: " .. tostring(err) .. ". /pd kos import lists what is available.")
    else
        local missing = {}
        for _, s in ipairs(res.sources) do if s.notLoaded then missing[#missing + 1] = s.label end end
        if #missing > 0 then
            Say("KOS import: " .. table.concat(missing, ", ") .. " has no saved data loaded (enable the addon, /reload).")
        end
    end
    return true
end

do
    local orig = PD.ExtraCommands and PD.ExtraCommands.kos
    if orig then
        PD.ExtraCommands.kos = function(args, msg)
            if args and args[2] == "import" and HandleImport(args, msg) then return end
            return orig(args, msg)
        end
        PD.ExtraHelp[#PD.ExtraHelp + 1] =
            "  /pd kos import - List detected sources (Spy, VanasKoS, Kill on Sight, True Spy, Forever Simple Spy, Social Score); /pd kos import <source|all> | paste"
    end
end

-- "Import..." button on the KOS window (created with the window, added once).
do
    local origShow = PD.ShowKOSWindow
    if origShow then
        PD.ShowKOSWindow = function(tab)
            origShow(tab)
            local win = PD.kosWindow
            if win and not win.importButton then
                local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
                b:SetSize(100, 22)
                b:SetPoint("TOPLEFT", win, "TOPLEFT", 14 + 2 * 116, -30)
                b:SetText("Import...")
                b:SetScript("OnClick", function() PD.KOSImportOpen() end)
                win.importButton = b
                -- v4.6.0: Export... (PDKOS2 string: name, class, date, reason; never notes)
                local x = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
                x:SetSize(100, 22)
                x:SetPoint("TOPLEFT", win, "TOPLEFT", 14 + 2 * 116 + 106, -30)
                x:SetText("Export...")
                x:SetScript("OnClick", function() if PD.KOSExportOpen then PD.KOSExportOpen() end end)
                win.exportButton = x
                if win.count then
                    win.count:ClearAllPoints()
                    win.count:SetPoint("LEFT", x, "RIGHT", 10, 0)
                    win.count:SetPoint("RIGHT", win, "RIGHT", -16, 0)
                    win.count:SetJustifyH("RIGHT")
                    if win.count.SetWordWrap then win.count:SetWordWrap(false) end
                end
            end
        end
    end
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("KOSImport.lua") end end
