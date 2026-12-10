----------------------------------------------------------------------
-- PlayerDetector v4.3 - Rivals
-- Per-enemy rivalry profiles, lifetime revenge tracking, windowed camping
-- detection, player notes, session stats and tooltip history lines.
-- Builds on the existing GUID-keyed PD.db.pvpRecord / deathLog / pvpKillLog.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before Rivals.lua!") end

local IsSecretValue = issecretvalue

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function UsableString(v)
    return Usable(v) and type(v) == "string" and v ~= ""
end

local function Norm(guid)
    if not UsableString(guid) then return nil end
    return (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or string.upper(guid)
end

-- Canonical keys are upper-cased ("PLAYER-6065-..."); client APIs want "Player-6065-...".
function PD.RawPlayerGUID(guid)
    if not UsableString(guid) then return nil end
    if string.upper(guid):match("^PLAYER%-") then
        return "Player-" .. string.sub(guid, 8)
    end
    return guid
end

local function ShortName(name)   -- v4.5.10: the full "First Last" without a realm suffix
    if not UsableString(name) then return nil end
    return (PD.SplitName and PD.SplitName(name)) or string.match(name, "^[^-]+") or name
end

-- v4.5.10: two full names are the same player only when the whole "First Last" matches (shared first names
-- stay distinct). Records saved by 4.5.9 and older hold only a first name; that still matches the first word.
local function SameName(a, b)
    if not UsableString(a) or not UsableString(b) then return false end
    return PD.NamesMatch(a, b)
end

function PD.FormatAgo(ts)
    ts = tonumber(ts)
    if not ts then return "?" end
    local d = time() - ts
    if d < 60 then return d .. "s ago" end
    if d < 3600 then return math.floor(d / 60) .. "m ago" end
    if d < 86400 then return math.floor(d / 3600) .. "h ago" end
    return math.floor(d / 86400) .. "d ago"
end

----------------------------------------------------------------------
-- Settings (stored in PlayerDetectorDB.settings, defaults applied lazily)
----------------------------------------------------------------------
PD.ENHANCEMENT_DEFAULTS = {
    detectionRangeBoost = true, -- v4.4.1: raise the nameplate distance CVars (restored when turned off)
    detectionRange = "max",     -- v4.4.1: "max" or yards (/pd range)
    deathMarkerStyle = "tombstone", -- v4.4.4: tombstone / bloodx / skull (old; looked like RareNet's pins)
    deathMarkerColor = "crimson",   -- v4.4.4: crimson / white / pink (tombstone and blood drop)
    extraSightings = true,      -- v4.4.1: mouseover / target's target / focus / party+raid targets / arena
    offscreenPlates = true,     -- v4.5.8: nameplateShowOffscreen (plates of units behind the camera that fight you); out of combat, restored when off
    kosAlerts = true,          -- alert when a KOS player's nameplate appears
    kosSound = true,           -- play the special alert sound for KOS alerts
    kosAutoAdd = true,         -- v4.3: anyone who kills you is added to KOS (first death)
    kosPartyAnnounce = false,  -- opt-in: tell your party when a KOS player is spotted
    gankReportChannels = false, -- v4.3: public gank reports (General/LocalDefense), opt-in
    campWindowMin = 15,        -- camping window in minutes
    campThreshold = 3,         -- deaths to the same player inside the window = camped
    tooltipHistory = true,     -- add rivalry lines to enemy player tooltips
    mapPinSize = 100,          -- v4.3.2: world/mini map pin size (%), zoom-compensated
    mapPinHideAtMaxZoom = false, -- v4.3.2: hide our world map pins at full zoom
    -- v4.7.0
    historyCompact = true,      -- interned names, compact records, cold months packed (lossless, verified)
    adaptivePolling = true,     -- fast in combat / enemies near, slow when resting with nobody around
    cardSortThreat = false,     -- sort the enemy cards by ganker threat
    kosSortThreat = false,      -- sort /pd kos by ganker threat
    threatHalfLifeDays = 30,    -- ganker threat halves every N days
    fightReplay = true,         -- record a compact timeline per encounter (/pd replay)
    stealthRadar = true,        -- "stealther nearby" with the last bearing
    stealthRadarSeconds = 20,
    lastKnownPins = true,       -- last-known enemy positions on the world map
    lastKnownMinimap = true,    -- ... and on the minimap
    lastKnownMinutes = 5,       -- pins fade out over N minutes
    groupCallouts = false,      -- opt-in: call KOS / gankers / stealthers / ganks to your group
    groupCalloutChannel = "chat", -- "chat" (party/raid chat) or "addon" (addon message only)
    groupCalloutGap = 10,       -- seconds between callouts
    calloutThreatMin = 3,       -- threat needed for a ganker callout
    gankSpotAlert = false,      -- opt-in: alert when a friendly player near you is ganked
    allyKillCredit = true,      -- group members' killing blows on tracked enemies (kept apart from your kills)
    sharedSightings = true,     -- silent: enemy sightings shared with your group via addon messages
    sharedSightingsSend = true,
    autoRaidMarker = false,     -- opt-in: skull your KOS target out of combat (needs a live check)
    updateCheck = true,         -- v4.7.1: ask group/guild peers if a newer PlayerDetector is out
    pvpTargetOnlyBoxes = true,  -- v4.7.3: in BGs/arenas, only your target keeps a box while an enemy player is selected
    worldPvpTargetOnlyBoxes = true, -- v4.7.3: the same in the open world (default ON; no combat gate)
    ring360 = true,             -- v4.7.5: 360 detection ring (alerts / radar from every source, not only plates in view)
    boxesWithoutPlates = true,  -- v4.7.4: keep boxes when the user turns enemy nameplates off (hide Blizzard visuals, keep the plate for position)
}

function PD.GetSetting(key)
    local s = PD.db and PD.db.settings
    local v = s and s[key]
    if v == nil then
        return PD.ENHANCEMENT_DEFAULTS[key]
    end
    return v
end

-- Settings retired in v4.3 (revenge is lifetime; KOS auto-add is on the first death).
PD.RETIRED_SETTINGS = { "kosAutoDeaths", "kosAutoCamp", "revengeWindowMin" }

-- v4.3.7: SavedVariables from 4.1/4.2 have none of the newer keys. GetSetting
-- already falls back to these defaults; this also writes them into the saved
-- table (nil keys only) and repairs values of the wrong type, so code that
-- reads PD.db.settings directly sees the same thing.
function PD.MergeSettingDefaults()
    local st = PD.db and PD.db.settings
    if type(st) ~= "table" then return 0 end
    local added, fixed = 0, 0
    for k, v in pairs(PD.ENHANCEMENT_DEFAULTS) do
        if st[k] == nil then
            st[k] = v; added = added + 1
        elseif type(v) ~= "table" and type(st[k]) ~= type(v) then
            st[k] = v; fixed = fixed + 1
        end
    end
    PD._defaultsMerged = { added = added, fixed = fixed }
    return added + fixed
end

-- v4.3.7: a saved frame position must be finite and on screen, else it is
-- dropped (the frame then uses its default spot). NaN, inf, positions saved
-- at another UI scale or resolution, and unknown anchor points all reset.
local VALID_POINTS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true,
    RIGHT = true, BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }
PD.SAVED_POSITION_KEYS = { "bannerPos", "cardStackPos", "targetCardPos" }
function PD.IsSanePosition(pos)
    if type(pos) ~= "table" then return false end
    if not VALID_POINTS[tostring(pos.point)] then return false end
    if pos.relPoint ~= nil and not VALID_POINTS[tostring(pos.relPoint)] then return false end
    local x, y = tonumber(pos.x), tonumber(pos.y)
    if not x or not y or x ~= x or y ~= y then return false end
    local w = (UIParent and UIParent.GetWidth and tonumber(UIParent:GetWidth())) or 4000
    local h = (UIParent and UIParent.GetHeight and tonumber(UIParent:GetHeight())) or 3000
    if w ~= w or w <= 0 then w = 4000 end
    if h ~= h or h <= 0 then h = 3000 end
    return math.abs(x) <= w and math.abs(y) <= h
end
function PD.SanitizeSavedPositions()
    local st = PD.db and PD.db.settings
    if type(st) ~= "table" then return 0 end
    local n = 0
    for _, k in ipairs(PD.SAVED_POSITION_KEYS) do
        if st[k] ~= nil and not PD.IsSanePosition(st[k]) then st[k] = nil; n = n + 1 end
    end
    for _, k in ipairs({ "bannerScale", "cardStackScale", "targetCardScale" }) do
        local v = tonumber(st[k])
        if st[k] ~= nil and (not v or v ~= v or v < 50 or v > 200) then st[k] = nil; n = n + 1 end
    end
    PD._positionsReset = n
    return n
end

function PD.SetSetting(key, value)
    if not (PD.db and PD.db.settings) then return end
    PD.db.settings[key] = value
    PD.settingsGen = (PD.settingsGen or 0) + 1      -- v4.4.1: cached UI state re-reads settings
    if PD.DriverWake then PD.DriverWake() end        -- jobs gated on a setting re-check it
end

----------------------------------------------------------------------
-- Load hooks: run once from Core.lua's ADDON_LOADED after PD.db is set.
----------------------------------------------------------------------
PD.loadHooks = PD.loadHooks or {}

function PD.RegisterLoadHook(name, fn)
    PD.loadHooks[#PD.loadHooks + 1] = { name = name, fn = fn }
end

function PD.RunLoadHooks()
    for _, h in ipairs(PD.loadHooks) do
        local ok, err = pcall(h.fn)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("load-hook:" .. h.name, err) end
    end
end

-- v4.3 settings migration (runs once per SavedVariables).
PD.RegisterLoadHook("settings-v43", function()
    local st = PD.db and PD.db.settings
    if not st or st.pdSettingsVersion == 43 then return end
    for _, k in ipairs(PD.RETIRED_SETTINGS) do st[k] = nil end
    -- Older versions forced this to true but never actually sent anything
    -- (the channel sends were commented out). v4.3 makes it a real opt-in.
    st.gankReportChannels = false
    st.pdSettingsVersion = 43
end)

-- v4.3.1: special-role tooling was removed; drop its leftover SavedVariables keys.
PD.RegisterLoadHook("settings-v431", function()
    local db = PD.db
    if not db or not db.settings or (db.settings.pdCleanupVersion or 0) >= 431 then return end
    db.settings.creatorMode = nil
    db.censusExport = nil
    for _, info in pairs(db.addonUsers or {}) do
        if type(info) == "table" then info.creator, info.buildFlavor = nil, nil end
    end
    db.settings.pdCleanupVersion = 431
end)

----------------------------------------------------------------------
-- Command and help registries (dispatched from Commands.lua)
----------------------------------------------------------------------
PD.ExtraCommands = PD.ExtraCommands or {}
PD.ExtraHelp = PD.ExtraHelp or {}

function PD.RegisterCommand(name, handler, helpLines)
    PD.ExtraCommands[name] = handler
    for _, line in ipairs(helpLines or {}) do
        PD.ExtraHelp[#PD.ExtraHelp + 1] = line
    end
end

function PD.PrintEnhancementHelp()
    if #PD.ExtraHelp == 0 then return end
    PD.Print("|cffFFFF00Rivals, KOS, Gankers & Stats:|r")
    for _, line in ipairs(PD.ExtraHelp) do
        PD.Print(line)
    end
end

-- Raw text after the first n words of a slash command (keeps case and spaces).
function PD.SlashRest(msg, n)
    local s = tostring(msg or "")
    for _ = 1, n do
        s = s:gsub("^%s*%S+", "", 1)
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

----------------------------------------------------------------------
-- Session stats (not saved)
----------------------------------------------------------------------
PD.session = PD.session or {
    start = time(),
    kills = 0,
    deaths = 0,
    pvpDeaths = 0,
    revenges = 0,
    camps = 0,
    bestStreak = 0,
    kosSightings = 0,
    enemiesSeen = {},
    enemiesSeenCount = 0,
}

----------------------------------------------------------------------
-- Record lookup and stamping
----------------------------------------------------------------------
local function StampRecord(rec, name, guid, opts)
    if not rec then return end
    opts = opts or {}
    if UsableString(name) then
        rec.lastSeenName = rec.lastSeenName or name
        rec.name = name
    end
    if UsableString(opts.realm) then
        rec.realm = opts.realm
        rec.fullName = (UsableString(name) and name or rec.name or "?") .. "-" .. opts.realm
    end
    if UsableString(opts.class) then rec.class = opts.class end
    local lvl = tonumber(opts.level)
    if lvl and lvl > 0 then
        if rec.knownLevel ~= lvl then   -- v4.6.0: level history for /pd profile (written on change only)
            if type(rec.levelHistory) ~= "table" then rec.levelHistory = {} end
            rec.levelHistory[lvl] = time()
        end
        rec.knownLevel = lvl
    end

    -- Fill class/race/level from the client when the GUID is known.
    if (not rec.class or not rec.race) and UsableString(guid) and GetPlayerInfoByGUID then
        local ok, _, engClass, _, engRace, _, pName, pRealm, pLevel = pcall(GetPlayerInfoByGUID, PD.RawPlayerGUID(guid))
        if ok then
            if UsableString(engClass) then rec.class = rec.class or engClass end
            if UsableString(engRace) then rec.race = rec.race or engRace end
            if UsableString(pName) and PD.JoinName then pName, pRealm = PD.JoinName(pName, pRealm) end   -- v4.5.10: surname slot
            if UsableString(pName) and not rec.name then rec.name = pName end
            if UsableString(pRealm) and not rec.realm then rec.realm = pRealm end
            if Usable(pLevel) and tonumber(pLevel) and tonumber(pLevel) > 0 then rec.knownLevel = tonumber(pLevel) end
        end
    end
end
PD.StampPvPRecord = StampRecord

-- Find a pvpRecord by GUID or by any name we have ever stored for it.
function PD.FindPvPRecord(query, guid)
    if not (PD.db and PD.db.pvpRecord) then return nil, nil end
    local pvp = PD.db.pvpRecord
    local key = Norm(guid)
    if not key and UsableString(query) and string.upper(query):match("^PLAYER%-") then
        key = Norm(query)
    end
    if key and pvp[key] then return pvp[key], key end
    if not UsableString(query) then return nil, nil end

    if PD.FindSeenEnemyByName then
        local _, seenGuid = PD.FindSeenEnemyByName(query)
        local seenKey = Norm(seenGuid)
        if seenKey and pvp[seenKey] then return pvp[seenKey], seenKey end
    end
    for k, rec in pairs(pvp) do
        if type(rec) == "table" and (SameName(rec.fullName, query) or SameName(rec.name, query) or SameName(rec.lastSeenName, query)) then
            return rec, k
        end
    end
    if PD.GetPvPRecordKey then
        local nameKey = PD.GetPvPRecordKey(nil, query)
        if nameKey and pvp[nameKey] then return pvp[nameKey], nameKey end
    end
    return nil, nil
end

local function RecordDisplayName(rec, fallback)
    return (rec and (rec.fullName or rec.name or rec.lastSeenName)) or fallback or "Unknown"
end
PD.RecordDisplayName = RecordDisplayName

local function EntryMatches(entryGuid, entryName, guid, name)
    local a, b = Norm(entryGuid), Norm(guid)
    if a and b then return a == b end
    return SameName(entryName, name)
end

----------------------------------------------------------------------
-- Notes
----------------------------------------------------------------------
local function NoteKey(query)
    local _, key = PD.FindPvPRecord(query)
    if key then return key end
    return "NAME:" .. string.upper(ShortName(query) or query)
end

PD.NOTE_MAX_LEN = 2000  -- multi-line notes from the gankers dialog

function PD.GetPlayerNote(name, guid)
    local notes = PD.db and PD.db.playerNotes
    if not notes then return nil end
    local key = Norm(guid)
    if key and notes[key] then return notes[key].text end
    if UsableString(name) then
        local n = notes[NoteKey(name)] or notes["NAME:" .. string.upper(ShortName(name) or name)]
        if not n then   -- a note saved under a first name only (4.5.9 and older)
            local f = PD.NameWords(ShortName(name) or name)
            n = f and notes["NAME:" .. string.upper(f)]
        end
        return n and n.text
    end
    return nil
end

function PD.SetPlayerNote(name, text)
    if not PD.db then return false end
    PD.db.playerNotes = PD.db.playerNotes or {}
    local key = NoteKey(name)
    if not text or text == "" then
        PD.db.playerNotes[key] = nil
        return true, key
    end
    PD.db.playerNotes[key] = { name = name, text = string.sub(text, 1, PD.NOTE_MAX_LEN), time = time() }
    return true, key
end

----------------------------------------------------------------------
-- Revenge + camping, driven by kill and death events
----------------------------------------------------------------------
local lastCampAdvice = 0

local function OnKillRecorded(destGUID, destName, opts)
    local s = PD.session
    s.kills = s.kills + 1
    if (PD.killStreak or 0) > s.bestStreak then s.bestStreak = PD.killStreak end

    local rec = PD.FindPvPRecord(destName, destGUID)
    StampRecord(rec, destName, destGUID, opts)

    -- Revenge (v4.3): killing anyone who has EVER killed you counts. Lifetime
    -- history comes from pvpRecord.killedUs (all deaths) and the death log.
    local now = time()
    local diedTo = rec and (tonumber(rec.killedUs) or 0) or 0
    local lastDeath = nil
    for _, entry in ipairs((PD.db and PD.db.deathLog) or {}) do
        if EntryMatches(entry.guid, entry.killer, destGUID, destName) then
            lastDeath = lastDeath or entry
            if not entry.avenged then
                entry.avenged = now   -- marks the newest un-avenged death for display
                break
            end
        end
    end
    if diedTo == 0 and lastDeath then diedTo = 1 end
    if diedTo > 0 then
        s.revenges = s.revenges + 1
        if rec then
            rec.revenges = (rec.revenges or 0) + 1
            rec.lastRevengeAt = now
        end
        local since = lastDeath and lastDeath.time and (" (last killed you " .. PD.FormatAgo(lastDeath.time) .. ")") or ""
        PD.ChatImportant(PD.ColorText("REVENGE!", 0.2, 1, 0.2) .. " You killed " .. RecordDisplayName(rec, destName)
            .. ", who has killed you " .. diedTo .. "x" .. since .. ".")
        if PD.ShowTopAlert then
            PD.ShowTopAlert("revenge:" .. tostring(Norm(destGUID) or destName), "REVENGE",
                RecordDisplayName(rec, destName) .. " has been dealt with", { 0.2, 1, 0.3 }, 5, 3)
        end
        if PD.PlayAlertSound then PD.PlayAlertSound("kill", "revenge", 2, "Master") end
    end
end

local function CountRecentDeaths(guid, name, window, now)
    local byKiller, inZone, killers = 0, 0, {}
    local zone = GetZoneText and GetZoneText() or nil
    for _, entry in ipairs((PD.db and PD.db.deathLog) or {}) do
        if not entry.time or (now - entry.time) > window then break end
        if EntryMatches(entry.guid, entry.killer, guid, name) then
            byKiller = byKiller + 1
        end
        if zone and entry.zone == zone then
            inZone = inZone + 1
            killers[Norm(entry.guid) or tostring(entry.killer)] = true
        end
    end
    local distinct = 0
    for _ in pairs(killers) do distinct = distinct + 1 end
    return byKiller, inZone, distinct, zone
end

local function OnDeath(entry, killerName, source)
    local s = PD.session
    s.deaths = s.deaths + 1
    if not entry then return end
    if entry.kind and entry.kind ~= "pvp" then return end   -- v4.5.7
    s.pvpDeaths = s.pvpDeaths + 1

    local now = time()
    local rec = PD.FindPvPRecord(entry.killer, entry.guid)
    StampRecord(rec, entry.killer, entry.guid, { class = entry.killerClass })

    -- Did they take revenge? (v4.3: lifetime, mirrors our revenge rule)
    local weKilled = rec and (tonumber(rec.weKilled) or 0) or 0
    local lastKill = nil
    for _, k in ipairs((PD.db and PD.db.pvpKillLog) or {}) do
        if EntryMatches(k.enemyGuid, k.enemy, entry.guid, entry.killer) then lastKill = k; break end
    end
    if weKilled > 0 or lastKill then
        if rec then rec.theirRevenges = (rec.theirRevenges or 0) + 1 end
        PD.ChatImportant(PD.ColorText(RecordDisplayName(rec, entry.killer), 1, 0.4, 0.4) .. " took revenge"
            .. (lastKill and lastKill.time and (" (you last killed them " .. PD.FormatAgo(lastKill.time) .. ")") or "") .. ".")
    end

    -- Windowed camping detection (the old "camped" label is lifetime-based).
    local campWindow = (tonumber(PD.GetSetting("campWindowMin")) or 15) * 60
    local threshold = tonumber(PD.GetSetting("campThreshold")) or 3
    local byKiller, inZone, distinct, zone = CountRecentDeaths(entry.guid, entry.killer, campWindow, now)
    local who = RecordDisplayName(rec, entry.killer)
    local minutes = math.floor(campWindow / 60)
    if byKiller >= threshold then
        -- Count one camp event per episode; further deaths inside the window extend it.
        local newEpisode = not (rec and rec.lastCampAt and (now - rec.lastCampAt) <= campWindow)
        if newEpisode then
            s.camps = s.camps + 1
            if rec then rec.campEvents = (rec.campEvents or 0) + 1 end
        end
        if rec then rec.lastCampAt = now end
        entry.camped = true
        PD.ChatImportant(PD.ColorText("BEING CAMPED", 1, 0.1, 0.1) .. " by " .. who .. ": " .. byKiller
            .. " deaths in " .. minutes .. " min.")
        if PD.ShowTopAlert then
            PD.ShowTopAlert("camp:" .. tostring(Norm(entry.guid) or who), "BEING CAMPED",
                who .. " - " .. byKiller .. " deaths in " .. minutes .. " min", { 1, 0.15, 0.15 }, 30, 4)
        end
        if PD.PlayAlertSound then PD.PlayAlertSound("gank", "camp-detected", 30, "Master") end
    end
    if (byKiller >= threshold or (inZone > threshold and distinct >= 2)) and (now - lastCampAdvice) > 120 then
        lastCampAdvice = now
        PD.Print(PD.ColorText("Suggestion:", 1, 0.82, 0) .. " " .. inZone .. " PvP deaths in "
            .. tostring(zone or "this zone") .. " in the last " .. minutes
            .. " min. Consider waiting before you release or resurrect, switching zones, or regrouping.")
    end

    -- Auto-KOS (v4.3): anyone who kills you goes on the list on the first death.
    -- Structured PvP (battlegrounds/arenas) is excluded, like the ganker metrics.
    local inInstance, instanceType = false, nil
    if IsInInstance then inInstance, instanceType = IsInInstance() end
    local structured = inInstance and (instanceType == "pvp" or instanceType == "arena")
    if not structured and PD.GetSetting("kosAutoAdd") and PD.KOSAdd then
        local reason
        if entry.camped then
            reason = "camped you (" .. byKiller .. " deaths in " .. minutes .. " min)"
        else
            local d = rec and tonumber(rec.killedUs) or 1
            if d < 1 then d = 1 end
            reason = d == 1 and "killed you" or ("killed you " .. d .. " times")
        end
        PD.KOSAdd(entry.killer, entry.guid, reason, true)
    end
end

PD.deathHandlers = PD.deathHandlers or {}
PD.deathHandlers[#PD.deathHandlers + 1] = OnDeath

function PD.FireDeathHandlers(entry, killerName, source)
    for _, fn in ipairs(PD.deathHandlers) do
        local ok, err = pcall(fn, entry, killerName, source)
        if not ok and PD.RecordAddonError then PD.RecordAddonError("death-handler", err) end
    end
end

-- Wrap the shared kill recorder (Combat.lua) so every attributed kill flows here.
local OriginalRecordKill = PD.RecordEnemyPlayerKill
if OriginalRecordKill then
    function PD.RecordEnemyPlayerKill(destGUID, destName, event, opts)
        local recorded = OriginalRecordKill(destGUID, destName, event, opts)
        if recorded then
            if PD.ReplayNote then PD.ReplayNote("V", destName) end   -- v4.7.0 fight replay
            local ok, err = pcall(OnKillRecorded, destGUID, destName, opts or {})
            if not ok and PD.RecordAddonError then PD.RecordAddonError("kill-handler", err) end
        end
        return recorded
    end
end

-- Wrap RecordEnemy (nameplate scan / nameplate added / mouseover) for session
-- counts and the "enemy seen" handlers used by KOS.lua.
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
local OriginalRecordEnemy = PD.RecordEnemy
if OriginalRecordEnemy then
    function PD.RecordEnemy(name, guid, class, level, race, realm)
        OriginalRecordEnemy(name, guid, class, level, race, realm)
        if not UsableString(name) or not UsableString(guid) then return end
        local key = Norm(guid)
        local s = PD.session
        if key and not s.enemiesSeen[key] then
            s.enemiesSeen[key] = true
            s.enemiesSeenCount = s.enemiesSeenCount + 1
        end
        for _, fn in ipairs(PD.enemySeenHandlers) do
            local ok, err = pcall(fn, name, guid, class, level, race, realm)
            if not ok and PD.RecordAddonError then PD.RecordAddonError("enemy-seen-handler", err) end
        end
    end
end

----------------------------------------------------------------------
-- Rival profile and nemesis lists
----------------------------------------------------------------------
local function KD(rec)
    local k, d = tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0
    if d == 0 then return k > 0 and (k .. ".00") or "-" end
    return string.format("%.2f", k / d)
end
PD.FormatKD = KD

function PD.PrintRivalProfile(query)
    if not UsableString(query) then
        PD.Print("Usage: /pd rival <name>   (or target an enemy and type /pd rival)")
        return
    end
    local rec, key = PD.FindPvPRecord(query)
    if not rec then
        PD.Print("No history with " .. query .. ".")
        return
    end
    local name = RecordDisplayName(rec, query)
    local color = PD.GetClassColor(rec.class or "UNKNOWN")
    local header = color .. name .. "|r"
    if rec.knownLevel then header = header .. " lvl " .. rec.knownLevel end
    if rec.race then header = header .. " " .. rec.race end
    if rec.class then header = header .. " " .. rec.class end
    PD.Print("|cffFFD100Rivalry:|r " .. header)
    PD.Print(string.format("  You killed them %d | They killed you %d | K/D %s | Revenges %d | Camped you %d",
        tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0, KD(rec), rec.revenges or 0, rec.campEvents or 0))
    if rec.firstSeenAt then
        PD.Print("  First seen " .. PD.FormatAgo(rec.firstSeenAt) .. " in " .. tostring(rec.firstSeenZone or "?")
            .. (rec.lastSeenAt and (", last seen " .. PD.FormatAgo(rec.lastSeenAt)) or ""))
    end
    if rec.killsByZone and next(rec.killsByZone) then
        local parts = {}
        for zone, n in pairs(rec.killsByZone) do parts[#parts + 1] = zone .. " x" .. n end
        table.sort(parts)
        PD.Print("  Your kills by zone: " .. table.concat(parts, ", "))
    end
    local deathZones, lastDeath, shown = {}, nil, 0
    for _, e in ipairs((PD.db and PD.db.deathLog) or {}) do
        if EntryMatches(e.guid, e.killer, key, name) then
            deathZones[e.zone or "?"] = (deathZones[e.zone or "?"] or 0) + 1
            lastDeath = lastDeath or e
        end
    end
    if next(deathZones) then
        local parts = {}
        for zone, n in pairs(deathZones) do parts[#parts + 1] = zone .. " x" .. n end
        table.sort(parts)
        PD.Print("  Your deaths to them by zone: " .. table.concat(parts, ", "))
    end
    if lastDeath then
        PD.Print("  Last killed you " .. PD.FormatAgo(lastDeath.time) .. " in " .. tostring(lastDeath.zone or "?")
            .. (lastDeath.avenged and " (avenged)" or ""))
    end
    for _, k in ipairs((PD.db and PD.db.pvpKillLog) or {}) do
        if EntryMatches(k.enemyGuid, k.enemy, key, name) then
            PD.Print("  You last killed them " .. PD.FormatAgo(k.time) .. " in " .. tostring(k.zone or "?"))
            shown = shown + 1
            break
        end
    end
    local kos = PD.KOSGet and PD.KOSGet(name, key)
    if kos then
        PD.Print("  " .. PD.ColorText("KOS", 1, 0.2, 0.2) .. ": " .. tostring(kos.reason or "") .. (kos.auto and " (auto)" or ""))
    end
    local note = PD.GetPlayerNote(name, key)
    if note then PD.Print("  Note: " .. (note:gsub("\n", " / "))) end
    local enc = PD.CountEncountersFor and PD.CountEncountersFor(rec.name or query, key) or 0
    if enc > 0 then
        PD.Print("  Gank encounters: " .. enc .. " - /pd gankers " .. (ShortName(rec.name or query) or query) .. " for the map, details and notes")
    end
end

function PD.GetRivalList(mode, limit)
    local list = {}
    for key, rec in pairs((PD.db and PD.db.pvpRecord) or {}) do
        if type(rec) == "table" then
            local k, d = tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0
            local include = (mode == "victims" and k > 0) or (mode ~= "victims" and d > 0)
            if include then
                list[#list + 1] = { key = key, rec = rec, kills = k, deaths = d }
            end
        end
    end
    table.sort(list, function(a, b)
        if mode == "victims" then
            if a.kills ~= b.kills then return a.kills > b.kills end
            return a.deaths < b.deaths
        end
        if a.deaths ~= b.deaths then return a.deaths > b.deaths end
        return a.kills < b.kills
    end)
    local out = {}
    for i = 1, math.min(limit or 10, #list) do out[i] = list[i] end
    return out
end

function PD.PrintRivalList(mode, limit)
    local list = PD.GetRivalList(mode, limit)
    if #list == 0 then
        PD.Print(mode == "victims" and "No PvP kills recorded yet." or "Nobody has killed you yet.")
        return
    end
    PD.Print(mode == "victims" and "|cffFFD100Your top victims:|r" or "|cffFFD100Your nemeses:|r")
    for i, row in ipairs(list) do
        local rec = row.rec
        local color = PD.GetClassColor(rec.class or "UNKNOWN")
        local tags = ""
        if PD.KOSGet and PD.KOSGet(RecordDisplayName(rec), row.key) then tags = tags .. " |cffff3333[KOS]|r" end
        if (rec.campEvents or 0) > 0 then tags = tags .. " |cffff8800[camper]|r" end
        PD.Print(string.format("  %d. %s%s|r  %dk / %dd  K/D %s%s", i, color, RecordDisplayName(rec, "?"),
            row.kills, row.deaths, KD(rec), tags))
    end
end

----------------------------------------------------------------------
-- Tooltip lines (adds to Tooltip.lua's spec/threat/PvP lines)
----------------------------------------------------------------------
local function OnTooltipUnit(tooltip)
    if not PD.db or not PD.GetSetting("tooltipHistory") then return end
    if not tooltip or not tooltip.GetUnit then return end
    local _, unit = tooltip:GetUnit()
    if not UsableString(unit) or not UnitIsPlayer(unit) then return end
    if not (PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)) then return end
    local name = UnitName(unit)
    local guid = UnitGUID(unit)
    if not UsableString(name) then return end
    if not UsableString(guid) then guid = nil end  -- UnitGUID can be secret for enemy players in PvP

    local kos = PD.KOSGet and PD.KOSGet(name, guid)
    if kos then
        tooltip:AddLine("|cffff2020KILL ON SIGHT|r " .. (kos.reason and ("|cffff8888(" .. kos.reason .. ")|r") or ""), 1, 1, 1)
    end
    local rec = PD.FindPvPRecord(name, guid)
    if rec then
        local d = tonumber(rec.killedUs) or 0
        if d >= 3 then
            tooltip:AddLine("|cffff4040NEMESIS|r |cffcccccc(killed you " .. d .. "x, K/D " .. KD(rec) .. ")|r", 1, 1, 1)
        end
        if (rec.campEvents or 0) > 0 then
            tooltip:AddLine("|cffff8800Camped you " .. rec.campEvents .. "x|r", 1, 1, 1)
        end
        for _, e in ipairs(PD.db.deathLog or {}) do
            if EntryMatches(e.guid, e.killer, guid, name) then
                tooltip:AddLine("|cffccccccLast killed you " .. PD.FormatAgo(e.time) .. " in " .. tostring(e.zone or "?") .. "|r", 1, 1, 1)
                break
            end
        end
        if d > 0 then
            -- v4.3: lifetime revenge - anyone who has ever killed you is a revenge target.
            tooltip:AddLine("|cff40ff40Revenge target|r |cffcccccc(killed you " .. d .. "x, revenges " .. (rec.revenges or 0) .. ")|r", 1, 1, 1)
        end
        local enc = PD.CountEncountersFor and PD.CountEncountersFor(name, guid) or 0
        if enc > 0 then
            tooltip:AddLine("|cffccccccGank encounters: " .. enc .. " - /pd gankers " .. ShortName(name) .. "|r", 1, 1, 1)
        end
    end
    if PD.SharedKOSTooltipLine then
        local _, realm = UnitName(unit)
        local line = PD.SharedKOSTooltipLine(name, UsableString(realm) and realm or nil)
        if line then tooltip:AddLine(line, 1, 1, 1) end
    end
    local note = PD.GetPlayerNote(name, guid)
    if note then
        tooltip:AddLine("|cffffd100Note:|r " .. (string.match(note, "^[^\n]*") or note), 1, 1, 1, true)
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, function(tooltip)
        local ok, err = pcall(OnTooltipUnit, tooltip)
        if not ok and PD.Debug then PD.Debug("Rivals tooltip error: " .. tostring(err)) end
    end)
end

----------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------
local function TargetOrArg(msg)
    local rest = PD.SlashRest(msg, 1)
    if rest ~= "" then return PD.CleanName(rest) or rest end
    if UnitExists("target") and UnitIsPlayer("target") then
        local name = UnitName("target")
        if UsableString(name) then return name end
    end
    return nil
end

PD.RegisterCommand("rival", function(args, msg)
    PD.PrintRivalProfile(TargetOrArg(msg))
end, { "  /pd rival [name]     - Rivalry profile (kills, deaths, K/D, zones, revenge, note); uses target if no name" })

PD.RegisterCommand("nemesis", function(args)
    PD.PrintRivalList("nemesis", math.max(1, math.min(50, tonumber(args[2]) or 10)))
end, { "  /pd nemesis [n]      - Enemies who killed you most" })

PD.RegisterCommand("victims", function(args)
    PD.PrintRivalList("victims", math.max(1, math.min(50, tonumber(args[2]) or 10)))
end, { "  /pd victims [n]      - Enemies you killed most" })

PD.RegisterCommand("note", function(args, msg)
    local rest = PD.SlashRest(msg, 1)
    -- v4.5.10: "First Last" is one name; the note follows ' - ' or '|' (quotes optional)
    local name, realm, text, why = PD.ParseNameAndReason(rest)
    if not name then
        PD.Print("Usage: /pd note <First Last> - <text>   (no text clears the note)")
        return
    end
    if realm then name = name .. "-" .. realm end
    PD.SetPlayerNote(name, text)
    PD.Print((text ~= "" and "Note saved for " or "Note cleared for ") .. name)
end, { "  /pd note <name> [text] - Attach a note to an enemy (blank clears)" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Rivals.lua") end end
