local ADDON_NAME = "PlayerDetector"
local PD = {}
_G.PlayerDetector = PD

local IsSecretValue = issecretvalue

-- v4.3.6: secret-safe unit queries (defined first: used by event handlers below).
local function SafeBool(fn, ...)
    if PD.SafeUnitBool then return PD.SafeUnitBool(fn, ...) end
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or (issecretvalue and issecretvalue(v)) then return nil end
    return v and true or false
end
local function SafeValue(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or (issecretvalue and issecretvalue(v)) or v == nil then return nil end
    return v
end
-- v4.3.7: secret-safe identity reads for comparisons (a secret compared with == errors in the client)
function PD.SafeUnitGUID(unit) return SafeValue(UnitGUID, unit) end

----------------------------------------------------------------------
-- v4.5.10: player names on WoW Forever are "First Last".
--   * UnitName(unit) / GetPlayerInfoByGUID return TWO values on Forever: the first name and the
--     SURNAME (Blizzard_FrameXMLUtil/Camelot/NameUtil.lua: FormatUnitNameForDisplay does
--     name .. CHARACTERNAME_SURNAME_SEPARATOR .. surname, a space). Classic puts the REALM in
--     that second slot. Every PlayerDetector call that kept only the first return stored
--     "Fetto" for "Fetto Vandike" (4.5.9 and older).
--   * The canonical name inside PlayerDetector is "First Last" (a space). A hyphen is only ever
--     the realm separator ("First Last-Realm", "Name-Realm"); the Spy-style "First-Last" is
--     understood on a surname client and turned into "First Last".
-- PD.UnitName(unit) is a drop-in for UnitName: same return shape (name, realm), but on a
-- surname client the surname is folded into the name and the second return is nil.
----------------------------------------------------------------------
local nameJoinCache, nameJoinCount = {}, 0
local function SecondIsSurname()
    local f = rawget(_G, "RegionalUniqueNamesEnabled")
    if type(f) == "function" then
        local ok, v = pcall(f)
        if ok and v == true then return true end
    end
    local nu = rawget(_G, "C_NameUtil")
    return type(nu) == "table" and nu.ReplaceSurnameSeparatorWithLinkSeparator ~= nil
end
PD.SecondNameIsSurname = SecondIsSurname

-- name, second -> "First Last" on a surname client (cached: no string garbage per call once warm)
function PD.JoinName(name, second)
    if name == nil then return nil, second end
    if IsSecretValue and (IsSecretValue(name) or IsSecretValue(second)) then return name, second end
    if type(name) ~= "string" or type(second) ~= "string" or second == "" then return name, second end
    if not SecondIsSurname() then return name, second end
    if string.find(name, " ", 1, true) then return name, nil end   -- already "First Last"
    local bucket = nameJoinCache[name]
    if not bucket then
        if nameJoinCount > 4096 then
            for k in pairs(nameJoinCache) do nameJoinCache[k] = nil end
            nameJoinCount = 0
        end
        bucket = {}
        nameJoinCache[name] = bucket
    end
    local full = bucket[second]
    if not full then
        full = name .. " " .. second
        bucket[second] = full
        nameJoinCount = nameJoinCount + 1
    end
    return full, nil
end
function PD.UnitName(unit)
    local a, b = _G.UnitName(unit)   -- looked up at call time (nothing captured)
    return PD.JoinName(a, b)
end
local UnitName = PD.UnitName

-- Name text helpers (typed commands, saved data, strings from other addons).
-- CleanName: strips straight/curly quotes and extra spaces ("\"Fetto  Vandike\"" -> "Fetto Vandike").
function PD.CleanName(s)
    if type(s) ~= "string" or (IsSecretValue and IsSecretValue(s)) then return nil end
    s = s:gsub('["`]', ""):gsub("\226\128[\152\153\156\157\158\159]", ""):gsub("\194[\171\187]", "")
    s = s:gsub("^'+", ""):gsub("'+$", ""):gsub("'%s", " "):gsub("%s'", " ")
    s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if s == "" then return nil end
    return s
end
-- SplitName: "First Last-Realm" -> "First Last", "Realm"; "Name-Realm" -> "Name", "Realm"; "First-Last"
-- (Spy form) -> "First Last" on a surname client. The hyphen never belongs to the player name itself.
function PD.SplitName(raw)
    local s = PD.CleanName(raw)
    if not s then return nil, nil end
    if string.find(s, " ", 1, true) then
        local b, r = string.match(s, "^(.-)%-([^%-%s]+)$")
        if b and b ~= "" then return b, r end
        return s, nil
    end
    local b, r = string.match(s, "^([^%-]+)%-([^%-]+)$")
    if b then
        if SecondIsSurname() then return b .. " " .. r, nil end
        return b, r
    end
    return s, nil
end
function PD.NameWords(base)
    local first, rest = string.match(base or "", "^(%S+)%s*(.-)$")
    return first, (rest ~= "" and rest or nil)
end
-- a first name alone (a legacy one-word entry) matches the first word of a full name
function PD.NamesMatch(a, b)
    local ba, bb = PD.SplitName(a), PD.SplitName(b)
    if not ba or not bb then return false end
    local la, lb = string.lower(ba), string.lower(bb)
    if la == lb then return true end
    local fa, ra = PD.NameWords(la)
    local fb, rb = PD.NameWords(lb)
    if (not ra) and rb and fa == fb then return true end
    if (not rb) and ra and fa == fb then return true end
    return false
end
-- Title-case names typed in one case ("fetto vandike" -> "Fetto Vandike"); mixed case is kept.
function PD.TidyName(base)
    if type(base) ~= "string" then return base end
    if string.find(base, "%l") and string.find(base, "%u") then return base end
    return (base:gsub("(%a)([%a']*)", function(a, b) return string.upper(a) .. string.lower(b) end))
end
-- one or two plain words made of letters; nothing else is a player name
function PD.IsPlausibleName(base)
    if type(base) ~= "string" or base == "" or #base > 40 then return false end
    local first, rest = PD.NameWords(base)
    if not first then return false end
    local function word(w) return #w >= 2 and #w <= 20 and string.match(w, "^[%a\128-\255']+$") ~= nil end
    if not word(first) then return false end
    if rest and (string.find(rest, " ", 1, true) or not word(rest)) then return false end
    return true
end
-- "First Last - reason", "First Last|reason", "\"First Last\" reason", "First Last" ->
--   name ("First Last", realm-less), realm, reason.  nil, nil, nil, why   when it is not a name.
-- Separators between the name and a reason: " - " (also en/em dash) or "|". The name is everything before.
function PD.ParseNameAndReason(rest)
    if type(rest) ~= "string" then return nil, nil, nil, "empty" end
    rest = rest:gsub("^%s+", ""):gsub("%s+$", "")
    if rest == "" then return nil, nil, nil, "empty" end
    local rawName, reason
    local open = string.match(rest, '^(["`]+)') or string.match(rest, "^(\226\128[\152\156\158])") or string.match(rest, "^(\194\171)")
    if open then
        local after = string.sub(rest, #open + 1)
        local close = string.find(after, '["`]') or string.find(after, "\226\128[\153\157]") or string.find(after, "\194\187")
        if close then
            rawName = string.sub(after, 1, close - 1)
            reason = string.sub(after, close):gsub('^["`]+', ""):gsub("^\226\128[\153\157]", ""):gsub("^\194\187", "")
        end
    end
    if not rawName then
        local a = string.find(rest, "|", 1, true)
        local b, be = string.find(rest, "%s[%-\226\128\147\148]+%s")
        local d, de = string.find(rest, "%s\226\128[\147\148]%s")
        local cut, cutEnd = nil, nil
        for _, p in ipairs({ a and { a, a } or false, b and { b, be } or false, d and { d, de } or false }) do
            if p and (not cut or p[1] < cut) then cut, cutEnd = p[1], p[2] end
        end
        if cut then
            rawName, reason = string.sub(rest, 1, cut - 1), string.sub(rest, cutEnd + 1)
        elseif SecondIsSurname() then
            -- Forever: the name is one or two words. More words need a separator, so a name is never guessed.
            local n = 0
            for _ in string.gmatch(rest, "%S+") do n = n + 1 end
            if n > 2 and not string.find(rest, "%-%a") then
                return nil, nil, nil, "put ' - ' (or |) between the name and the reason"
            end
            rawName, reason = rest, ""
        else
            -- Classic-style one-word names: the first word is the name, the rest is the reason (as before)
            rawName, reason = string.match(rest, "^(%S+)%s*(.*)$")
        end
    end
    reason = (reason or ""):gsub("^[%s%-|:]+", ""):gsub("%s+$", "")
    local base, realm = PD.SplitName(rawName)
    if not base then return nil, nil, nil, "empty" end
    if not PD.IsPlausibleName(base) then return nil, nil, nil, "not a player name: " .. string.sub(base, 1, 40) end
    return PD.TidyName(base), realm, reason
end
function PD.SafeUnitName(unit) return SafeValue(UnitName, unit) end

-- Global GetAddOnMetadata is absent on Forever; the C_AddOns version is the live one.
local GetAddOnMetadataCompat = (C_AddOns and C_AddOns.GetAddOnMetadata) or rawget(_G, "GetAddOnMetadata")
PD.ADDON_VERSION = GetAddOnMetadataCompat and (GetAddOnMetadataCompat(ADDON_NAME, "Version") or "unknown") or "unknown"
PD.VERSION = "4.7.5"
PD.CODE_VERSION = PD.VERSION   -- must equal the TOC Version; /pd selftest flags a mixed install
PD.BUILD = 40705               -- unique number for the in-game update check (major*10000+minor*100+patch)
PD.UPDATE_URLS = { curseforge = "", github = "" }
PD.ADDON_MSG_PREFIX = "PD4SYNC"
PD.ADDON_PROTO_VERSION = "1"

PD.db = nil
PD.playerGUID = nil
PD.playerClass = nil
PD.playerSpec = nil
PD.debugMode = false
PD.errorLog = {}
PD.errorNoticeThrottle = 0
PD.lastAddonPresenceAt = 0

PD.playersByGUID = {}  -- [guid] = { name, class, level, lastSeen, isEnemy, spec, ... }
PD.guidByName = {}  -- [name] = guid (quick name->GUID lookup)
PD.recentEnemies = {}  -- [name] = { class, level, lastSeen, guid, isStealthed, ... }
PD.friendlyPlayers = {}  -- [name] = { class, level, spec, lastSeen, guid, ... }
PD.highlightFrames = {}  -- [nameplate] = frame
PD.highlightsByGUID = {}  -- [guid] = nameplate (for fast GUID->highlight lookup)
PD.stealthMobHighlightFrames = {}  -- [nameplate] = frame for stealth-detector NPC markers
PD.stealthMobHighlightsByGUID = {}  -- [guid] = nameplate
PD.stealthMobAlertThrottle = {}  -- [guid] = timestamp of last alarm
PD.detectingMobGuids = {}  -- [guid] = { lastSeen, spellName, name }
PD.nameplateTextFrames = {}  -- [nameplate] = { classText, specText }
PD.lastDamageSource = { name = nil, guid = nil, time = 0 }
PD.activeAttackers = {}  -- [guid] = { name, time } -- enemies currently attacking us
PD.gankAlertedAt = 0  -- last time we alerted about gank
PD.lastGankReport = {}  -- [killerName] = { time, deathCount } -- track gank reports to avoid spam
PD.nameplateSettingsChecked = false  -- track if we've alerted about nameplate settings
PD.currentZone = nil  -- current zone name
PD.currentZoneText = nil  -- GetZoneText() snapshot
PD.currentSubZone = nil  -- GetSubZoneText() snapshot
PD.currentRealZone = nil  -- GetRealZoneText() snapshot
-- Direct FIFO inspection system (no queues, no coroutines)
PD.currentInspect = nil  -- Currently inspecting player (set by Inspect_Simple.lua)
PD.lastInspectAttempt = 0  -- Global throttle for inspect attempts
PD.inspectCooldowns = {}  -- [guid] = timestamp of last successful inspect
PD.inspectFailureBackoff = {}  -- [guid] = timestamp when inspect retries are allowed again
PD.stealthAlertCooldown = {}  -- [name] = timestamp of last stealth alert
PD.stealthedEnemies = {}  -- [name] = { guid, lastSeen, partiallyVisible }
PD.trapBaitWatch = {}  -- [guid] = trap/bait watch state
PD.trapBaitAlertThrottle = {}  -- [guid] = timestamp of last trap alert
PD.enemyAlertSoundThrottle = {}  -- [guid] = timestamp of last enemy-detected sound
PD.spellAlertThrottle = {}  -- [guid:spellID:phase] = timestamp
PD.sessionThreatBoost = {}  -- [guid] = { boost, lastEvent, expires }
PD.friendlyUnderAttackThrottle = {}  -- [enemyGuid:friendlyGuid] = timestamp
PD.enemyAttackingFriendly = {}  -- [enemyGuid] = { lastSeen, friendlyGuid, friendlyName, spellName }
PD.rangedAlertThrottle = {}  -- [enemyGuid] = timestamp of last ranged-attack alert
PD.recentResAlertThrottle = {}  -- [enemyGuid] = timestamp of last resurrection alert
PD.recentKillTargets = {}  -- [enemyGuid or shortName] = time we killed them
PD.highlightDecisionDebugThrottle = {}  -- [guid:reason] = timestamp of last gate debug line
PD.highlightUpdaterCoroutines = {}  -- Pool of 20 coroutines for highlight updates
PD.highlightUpdateTicker = nil  -- Ticker for running highlight updater coroutine
PD.MAX_HIGHLIGHT_WORKERS = 12  -- Hard cap for highlight updater workers
PD.combatLogDiscovery = {}  -- [guid] = timestamp of last combat-log-only detection
PD.pvpCombatOutcomeDedup = {}  -- [guid:outcome] = timestamp of last recorded combat-log outcome

-- Alert throttling (per-GUID tracking)
PD.spottedAlertThrottle = {}  -- [guid] = timestamp of last "spotted" alert
PD.targetAlertThrottle = {}  -- [guid] = timestamp of last "target" alert
PD.friendlySeen = {}  -- [guid] = true if friendly already announced this session
PD.alerted = {}  -- [guid] = true if enemy already alerted this session

-- Alert cooldown constants (seconds)
PD.SPOTTED_ALERT_COOLDOWN = 300  -- 5 minutes between spotted chat alerts
PD.ANON_SPOTTED_COOLDOWN = 15    -- v4.5.8: spotted alerts for plates whose name/GUID the client hides (shared)
PD.ENEMY_DETECTED_SOUND_COOLDOWN = 600  -- 10 minutes between detected-enemy sounds per GUID
PD.TARGET_ALERT_COOLDOWN = 60  -- 1 minute between target alerts
PD.RANGED_ALERT_COOLDOWN = 12  -- seconds between ranged attack alerts per enemy
PD.REZ_ALERT_WINDOW = 900  -- seconds after our kill to treat enemy resurrection as relevant
PD.FRIENDLY_THROTTLE = 30  -- 30 seconds between friendly batch messages
PD.ENCOUNTER_REVISIT_WINDOW = 120  -- seconds before a sighting counts as a new encounter
PD.TRAP_BAIT_LEVEL_DIFF = 10  -- minimum level gap vs player to consider bait/trap
PD.TRAP_BAIT_MAX_LEVEL = 45  -- only flag lower-level bait candidates
PD.TRAP_BAIT_STATIONARY_SECONDS = 6  -- must remain still this long after flagging
PD.TRAP_BAIT_MOVE_EPSILON = 1.5  -- yard movement threshold to count as stationary
PD.TRAP_BAIT_ALERT_COOLDOWN = 60  -- seconds between trap alerts per GUID

PD.ASSET_ROOT = "Interface\\AddOns\\PlayerDetector"
PD.DEFAULT_TEXTURE_THEME = "builtin"
PD.DEFAULT_CUSTOM_TEXTURE_THEME = "sirens"
-- v4.5.3: ONE texture tree. Map-pin themes live in Media\Themes\<Theme>\
-- with the same names as the built-in pins (PinKill / PinDeath / PinGank / AlertGlow).
PD.TEXTURE_THEME_FOLDERS = {
    sirens = PD.ASSET_ROOT .. "\\Media\\Themes\\Sirens",
    airhorns = PD.ASSET_ROOT .. "\\Media\\Themes\\Airhorns",
    laughs = PD.ASSET_ROOT .. "\\Media\\Themes\\Laughs",
    ominous = PD.ASSET_ROOT .. "\\Media\\Themes\\Ominous",
    arcade = PD.ASSET_ROOT .. "\\Media\\Themes\\Arcade",
}
PD.ALERT_TEXTURE_FILES = {
    mapKill = "PinKill.tga",
    mapDeath = "PinDeath.tga",
    mapGank = "PinGank.tga",
    mapGlow = "AlertGlow.tga",
}
-- v4.5.3: ONE sound system (Sounds.lua). The old sound themes are now the
-- "Classic PD sounds" (Sounds\Classic\); settings.soundTheme is only read once
-- by the 4.5.3 settings migration.
PD.DEFAULT_SOUND_THEME = "builtin"
PD.DEFAULT_CUSTOM_SOUND_THEME = "sirens"
PD.ALERT_SOUND_GROUPS = {
    detected = "detected",
    kill = "kill",
    death = "death",
    gank = "gank",
    ganker = "gank",
    targeted = "targeted",
    targeted_alliance_pvp = "targeted",
    threat = "threat",
    ranged = "threat",
    special = "special",
    trap = "trap",
    resurrect = "resurrect",
}
-- v4.3.2: addon-shipped art in Media/ (32-bit TGA, generated by
-- tools/gen_media.py). Every texture path the addon uses is either one of
-- these or a Blizzard path verified against the client UI source; see
-- tests/harness_v432_layout.lua (texture audit).
PD.MEDIA_PATH = "Interface\\AddOns\\PlayerDetector\\Media\\"
PD.MEDIA = {
    white = "Interface\\AddOns\\PlayerDetector\\Media\\White8",
    trailDot = "Interface\\AddOns\\PlayerDetector\\Media\\TrailDot",
    gankerBadge = "Interface\\AddOns\\PlayerDetector\\Media\\GankerBadge",
    threatBadge = "Interface\\AddOns\\PlayerDetector\\Media\\ThreatBadge",
    sharedKOSBadge = "Interface\\AddOns\\PlayerDetector\\Media\\SharedKOSBadge",
    kosSkull = "Interface\\AddOns\\PlayerDetector\\Media\\KOSSkull",
    revenge = "Interface\\AddOns\\PlayerDetector\\Media\\Revenge",
    camping = "Interface\\AddOns\\PlayerDetector\\Media\\Camping",
    kill = "Interface\\AddOns\\PlayerDetector\\Media\\Kill",
    alert = "Interface\\AddOns\\PlayerDetector\\Media\\Alert",
    minimapIcon = "Interface\\AddOns\\PlayerDetector\\Media\\MinimapIcon",
    pinDeath = "Interface\\AddOns\\PlayerDetector\\Media\\PinDeath",            -- legacy skull (option "skull")
    pinDeathStone = "Interface\\AddOns\\PlayerDetector\\Media\\PinDeathStone",  -- v4.4.4 default death marker
    pinDeathDrop = "Interface\\AddOns\\PlayerDetector\\Media\\PinDeathDrop",    -- v4.4.4 blood drop with an X
    pinGankStart = "Interface\\AddOns\\PlayerDetector\\Media\\PinGankStart",
    pinKOS = "Interface\\AddOns\\PlayerDetector\\Media\\PinKOS",
    pinKill = "Interface\\AddOns\\PlayerDetector\\Media\\PinKill",
    pinGlow = "Interface\\AddOns\\PlayerDetector\\Media\\PinGlow",
    bannerBG = "Interface\\AddOns\\PlayerDetector\\Media\\BannerBG",
    bannerEdge = "Interface\\AddOns\\PlayerDetector\\Media\\BannerEdge",
    cardBG = "Interface\\AddOns\\PlayerDetector\\Media\\CardBG",
    hoverGlow = "Interface\\AddOns\\PlayerDetector\\Media\\HoverGlow",
    chevron = "Interface\\AddOns\\PlayerDetector\\Media\\Chevron",
}
PD.BUILTIN_TEXTURES = {
    mapKill = PD.MEDIA.pinKill,
    mapDeath = PD.MEDIA.pinDeathStone,
    mapGank = PD.MEDIA.pinGankStart,
    mapKOS = PD.MEDIA.pinKOS,
    mapGlow = PD.MEDIA.pinGlow,
}

-- v4.4.4: death marker art. The old skull on a dark disc looked like RareNet's
-- rare pins (dark disc, white skull, coloured ring), so the default is now a
-- tinted tombstone; the art is light grey and takes the colour from SetVertexColor.
PD.DEATH_MARKER_STYLES = { tombstone = PD.MEDIA.pinDeathStone, bloodx = PD.MEDIA.pinDeathDrop, skull = PD.MEDIA.pinDeath }
PD.DEATH_MARKER_WORDS = { tombstone = "tombstone", bloodx = "red drop", skull = "skull" }
PD.DEATH_MARKER_COLORS = { crimson = { 0.86, 0.08, 0.10 }, white = { 1, 1, 1 }, pink = { 1, 0.42, 0.62 } }
-- texture, r, g, b, word for the death marker (no tables built)
function PD.DeathMarkerStyle()
    local s = PD.GetSetting and PD.GetSetting("deathMarkerStyle")
    local tex = PD.DEATH_MARKER_STYLES[s]
    if not tex then s = "tombstone"; tex = PD.DEATH_MARKER_STYLES.tombstone end
    if s == "skull" then return tex, 1, 1, 1, PD.DEATH_MARKER_WORDS.skull end
    if PD.IsColorCustom and PD.IsColorCustom("pinDeath") then   -- v4.5.0: Colors tab wins
        local cc = PD.GetColor("pinDeath")
        return tex, cc[1], cc[2], cc[3], PD.DEATH_MARKER_WORDS[s]
    end
    local c = PD.DEATH_MARKER_COLORS[PD.GetSetting and PD.GetSetting("deathMarkerColor")] or PD.DEATH_MARKER_COLORS.crimson
    return tex, c[1], c[2], c[3], PD.DEATH_MARKER_WORDS[s]
end

function PD.ShouldPlayEnemyDetectedSound(guid)
    if not guid then return false end
    PD.enemyAlertSoundThrottle = PD.enemyAlertSoundThrottle or {}
    local now = time()
    local last = PD.enemyAlertSoundThrottle[guid]
    if last and (now - last) < (PD.ENEMY_DETECTED_SOUND_COOLDOWN or 600) then
        return false
    end
    PD.enemyAlertSoundThrottle[guid] = now
    return true
end

function PD.GetPresenceStats()
    local stats = {
        totalKills = 0,
        totalDeaths = 0,
        uniqueVictims = 0,
        favoriteZone = "Unknown",
        favoriteZoneKills = 0,
        netScore = 0,
    }

    if not PD.db then return stats end

    local zones = {}
    local unique = {}

    if PD.db.pvpRecord then
        for guid, rec in pairs(PD.db.pvpRecord) do
            local weKilled = tonumber(rec and rec.weKilled) or 0
            local killedUs = (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec and rec.killedUs) or 0)
            stats.totalKills = stats.totalKills + weKilled
            stats.totalDeaths = stats.totalDeaths + killedUs
            if weKilled > 0 then
                unique[guid] = true
            end
            if rec and rec.killsByZone then
                for zone, count in pairs(rec.killsByZone) do
                    local c = tonumber(count) or 0
                    zones[zone] = (zones[zone] or 0) + c
                end
            end
        end
    end

    if next(zones) == nil and PD.db.pvpKillLog then
        for _, entry in ipairs(PD.db.pvpKillLog) do
            local zone = entry and entry.zone
            if zone and zone ~= "" then
                zones[zone] = (zones[zone] or 0) + 1
            end
        end
    end

    for _ in pairs(unique) do
        stats.uniqueVictims = stats.uniqueVictims + 1
    end

    local bestZone = "Unknown"
    local bestCount = 0
    for zone, count in pairs(zones) do
        if count > bestCount then
            bestCount = count
            bestZone = zone
        end
    end

    stats.favoriteZone = bestZone
    stats.favoriteZoneKills = bestCount
    stats.netScore = stats.totalKills - stats.totalDeaths
    return stats
end

function PD.RecordAddonError(source, err)
    local msg = tostring(err or "unknown error")
    local src = tostring(source or "runtime")

    PD.errorLog = PD.errorLog or {}
    if not PD.db and PD.loadErrors then
        PD.loadErrors[#PD.loadErrors + 1] = { time = time and time() or 0, source = src, error = msg }
    end
    table.insert(PD.errorLog, 1, {
        time = time(),
        source = src,
        error = msg,
    })

    while #PD.errorLog > 50 do
        table.remove(PD.errorLog)
    end

    if PD.db and PD.db.errorLog ~= PD.errorLog then   -- v4.3.7: same table after load; don't log twice
        PD.db.errorLog = PD.db.errorLog or {}
        table.insert(PD.db.errorLog, 1, {
            time = time(),
            source = src,
            error = msg,
        })
        while #PD.db.errorLog > 50 do
            table.remove(PD.db.errorLog)
        end
    end

    local now = time()
    local canNotify = (not PD.errorNoticeThrottle) or ((now - PD.errorNoticeThrottle) > 5)
    if canNotify then
        PD.errorNoticeThrottle = now
        local short = msg
        if string.len(short) > 180 then
            short = string.sub(short, 1, 177) .. "..."
        end
        PD.Print("|cffff4444Error captured|r [" .. src .. "]: " .. short)
    end
end

function PD.GetRecentAddonErrors(maxCount)
    local n = tonumber(maxCount) or 10
    local source = (PD.db and PD.db.errorLog) or PD.errorLog or {}
    local out = {}
    for i = 1, math.min(n, #source) do
        out[#out + 1] = source[i]
    end
    return out
end

function PD.ClearAddonErrors()
    PD.errorLog = {}
    if PD.db then
        PD.db.errorLog = {}
    end
end

function PD.SetupErrorCapture()
    if PD._errorCaptureInstalled then return end
    if not seterrorhandler then return end

    local previous = geterrorhandler and geterrorhandler() or nil
    PD._errorCaptureInstalled = true
    PD._previousErrorHandler = previous

    seterrorhandler(function(err)
        local msg = tostring(err or "")
        if string.find(msg, "PlayerDetector", 1, true) or string.find(msg, "AddOns\\PlayerDetector", 1, true) then
            PD.RecordAddonError(PD.db and "lua" or "load", msg)
        end
        if previous then
            local ok = pcall(previous, err)
            if not ok then
                -- Avoid recursive error loops if another addon handler faults.
            end
        end
    end)
end

----------------------------------------------------------------------
-- v4.3.7: load diagnostics. The error capture is installed while the files
-- load (not only at ADDON_LOADED), so a file-scope error in any later file is
-- kept; every TOC file marks itself loaded on its last line, so a file that
-- died half-way shows up in /pd selftest.
----------------------------------------------------------------------
PD.loadErrors = PD.loadErrors or {}
PD.filesLoaded = PD.filesLoaded or {}
PD.initSteps = PD.initSteps or {}
function PD.MarkFileLoaded(name)
    PD.filesLoaded[name] = (GetTime and GetTime()) or true
end
pcall(PD.SetupErrorCapture)

-- Runs one init step; an error is recorded and the next steps still run.
function PD.RunInitStep(name, fn, ...)
    if type(fn) ~= "function" then
        PD.initSteps[name] = "missing"
        return false
    end
    local ok, err = pcall(fn, ...)
    PD.initSteps[name] = ok and "ok" or ("ERROR: " .. tostring(err))
    if not ok and PD.RecordAddonError then PD.RecordAddonError("init:" .. name, err) end
    return ok
end

local function SanitizeAddonField(v)
    local s = tostring(v or "")
    s = s:gsub(";", ",")
    s = s:gsub("[\r\n\t]", " ")
    return s
end

local function ParsePresenceMessage(message)
    local fields = {}
    for token in tostring(message or ""):gmatch("[^;]+") do
        fields[#fields + 1] = token
    end
    if #fields < 11 then return nil end
    if fields[1] ~= "HELLO" or fields[2] ~= PD.ADDON_PROTO_VERSION then
        return nil
    end

    return {
        version = fields[3],
        guid = fields[4],
        name = fields[5],
        class = fields[6],
        spec = fields[7],
        zone = fields[8],
        totalKills = tonumber(fields[9]) or 0,
        favoriteZone = fields[10],
        -- fields[11] (and [12] from 4.2 clients) are ignored: every user is equal.
    }
end

function PD.RecordAddonUser(data, sender, channel)
    if not PD.db then return end
    PD.db.addonUsers = PD.db.addonUsers or {}

    local senderName = sender and (sender:match("^[^-]+") or sender) or "Unknown"
    local key = data and data.guid or string.lower(senderName)
    if not key then return end

    PD.db.addonUsers[key] = {
        guid = data and data.guid,
        name = data and data.name or senderName,
        class = data and data.class,
        spec = data and data.spec,
        zone = data and data.zone,
        version = data and data.version or "unknown",
        totalKills = data and data.totalKills or 0,
        favoriteZone = data and data.favoriteZone or "Unknown",
        channel = channel,
        lastSeen = time(),
    }
end

function PD.RecordLocalAddonPresence()
    local playerName = UnitName("player")
    if not playerName then return end
    local _, class = UnitClass("player")
    local stats = PD.GetPresenceStats()

    PD.RecordAddonUser({
        guid = PD.playerGUID or UnitGUID("player"),
        name = playerName,
        class = class or "UNKNOWN",
        spec = PD.playerSpec or "Unknown",
        zone = PD.currentZone or GetRealZoneText() or "Unknown",
        version = PD.ADDON_VERSION,
        totalKills = stats.totalKills or 0,
        favoriteZone = stats.favoriteZone or "Unknown",
    }, playerName, "SELF")
end

function PD.GetActiveAddonUsers(activeWindowSeconds)
    local out = {}
    if not PD.db or not PD.db.addonUsers then return out end

    local window = tonumber(activeWindowSeconds) or 900
    local now = time()
    for _, info in pairs(PD.db.addonUsers) do
        if info and info.lastSeen and (now - info.lastSeen) <= window then
            out[#out + 1] = info
        end
    end
    table.sort(out, function(a, b)
        return (a.lastSeen or 0) > (b.lastSeen or 0)
    end)
    return out
end

local function GetAddonBroadcastChannel()
    if IsInGroup and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        return "INSTANCE_CHAT"
    end
    if IsInRaid and IsInRaid() then
        return "RAID"
    end
    if IsInGroup and IsInGroup() then
        return "PARTY"
    end
    if IsInGuild and IsInGuild() then
        return "GUILD"
    end
    return nil
end

function PD.BuildPresenceMessage()
    local playerName = UnitName("player") or "Unknown"
    local _, class = UnitClass("player")
    local stats = PD.GetPresenceStats()
    local parts = {
        "HELLO",
        PD.ADDON_PROTO_VERSION,
        SanitizeAddonField(PD.ADDON_VERSION),
        SanitizeAddonField(PD.playerGUID or UnitGUID("player") or ""),
        SanitizeAddonField(playerName),
        SanitizeAddonField(class or "UNKNOWN"),
        SanitizeAddonField(PD.playerSpec or "Unknown"),
        SanitizeAddonField(PD.currentZone or GetRealZoneText() or "Unknown"),
        tostring(stats.totalKills or 0),
        SanitizeAddonField(stats.favoriteZone or "Unknown"),
        "0",  -- reserved; keeps the 11-field layout that 4.2 clients require
    }
    return table.concat(parts, ";")
end

function PD.BroadcastAddonPresence(force)
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
    if not PD._addonPrefixRegistered then return end

    local now = time()
    if not force and PD.lastAddonPresenceAt and (now - PD.lastAddonPresenceAt) < 60 then
        return
    end

    PD.RecordLocalAddonPresence()

    local channel = GetAddonBroadcastChannel()
    if not channel then
        return
    end

    local payload = PD.BuildPresenceMessage()
    local ok, err = pcall(C_ChatInfo.SendAddonMessage, PD.ADDON_MSG_PREFIX, payload, channel)
    if not ok then
        PD.RecordAddonError("addon-message-send", err)
        return
    end

    PD.lastAddonPresenceAt = now
end

function PD.HandleAddonMessage(prefix, message, channel, sender)
    if prefix ~= PD.ADDON_MSG_PREFIX then return end
    local playerName = UnitName("player")
    local senderShort = sender and (sender:match("^[^-]+") or sender) or ""
    if playerName and (senderShort == playerName or (sender and PD.NamesMatch(sender, playerName))) then   -- v4.5.10: "First Last"
        return
    end

    local data = ParsePresenceMessage(message)
    if not data then return end
    PD.RecordAddonUser(data, sender, channel)
end

----------------------------------------------------------------------
-- Color Presets
----------------------------------------------------------------------
PD.COLOR_PRESETS = {
    default = {
        normal = {1, 0, 0, 1},      -- Red
        priority = {1, 0.65, 0, 1}, -- Orange
        threat = {1, 1, 0, 1}       -- Yellow
    },
    vibrant = {
        normal = {1, 0, 1, 1},      -- Magenta
        priority = {1, 0.5, 0, 1},  -- Bright Orange
        threat = {0, 1, 1, 1}       -- Cyan
    },
    stealth = {
        normal = {0.5, 0, 0, 1},    -- Dark Red
        priority = {0.7, 0.4, 0, 1},-- Dark Orange
        threat = {0.5, 0.5, 0, 1}   -- Dark Yellow
    },
    neon = {
        normal = {0, 1, 0, 1},      -- Lime Green
        priority = {1, 0, 1, 1},    -- Magenta
        threat = {0, 1, 1, 1}       -- Cyan
    },
    classic = {
        normal = {0.8, 0, 0, 1},    -- Classic Red
        priority = {1, 0.8, 0, 1},  -- Gold
        threat = {1, 1, 1, 1}       -- White
    }
}

----------------------------------------------------------------------
-- Zone Exclusions (no highlights in these zones)
----------------------------------------------------------------------
PD.EXCLUDED_ZONES = {
    -- Sanctuary Zones
    ["Shattrath City"] = true,
    ["Dalaran"] = true,

    -- Horde Capital Cities (safe zones)
    ["Orgrimmar"] = true,
    ["Thunder Bluff"] = true,
    ["Undercity"] = true,
    ["Silvermoon City"] = true,
}

-- Sanctuary zones where inspect is allowed
PD.SANCTUARY_ZONES = {
    ["Shattrath City"] = true,
    ["Dalaran"] = true,
}

-- High-danger contested zones (extra alerts for Horde on PvP servers)
PD.DANGER_ZONES = {
    -- TBC contested leveling zones
    ["Hellfire Peninsula"] = true,
    ["Zangarmarsh"] = true,
    ["Terokkar Forest"] = true,
    ["Nagrand"] = true,
    ["Blade's Edge Mountains"] = true,
    ["Netherstorm"] = true,
    ["Shadowmoon Valley"] = true,

    -- Classic contested zones
    ["Stranglethorn Vale"] = true,
    ["Hillsbrad Foothills"] = true,
    ["Alterac Mountains"] = true,
    ["Arathi Highlands"] = true,
    ["Tanaris"] = true,
    ["Un'Goro Crater"] = true,
    ["Silithus"] = true,
    ["Winterspring"] = true,
    ["Eastern Plaguelands"] = true,
    ["Western Plaguelands"] = true,
    ["Felwood"] = true,
}

-- Alliance territory (high risk for Horde)
PD.ALLIANCE_ZONES = {
    ["Elwynn Forest"] = true,
    ["Westfall"] = true,
    ["Redridge Mountains"] = true,
    ["Duskwood"] = true,
    ["Wetlands"] = true,
    ["Loch Modan"] = true,
    ["Dun Morogh"] = true,
    ["Teldrassil"] = true,
    ["Darkshore"] = true,
    ["Ashenvale"] = true,
    ["Azuremyst Isle"] = true,
    ["Bloodmyst Isle"] = true,

    -- Alliance Capital Cities
    ["Stormwind City"] = true,
    ["City of Ironforge"] = true,
    ["Darnassus"] = true,
    ["The Exodar"] = true,
    ["Deeprun Tram"] = true,
}

-- Alliance capitals (subset used for stealth-detector mob alarms/highlights)
PD.ALLIANCE_CAPITAL_ZONES = {
    ["Stormwind City"] = true,
    ["Ironforge"] = true,
    ["Darnassus"] = true,
    ["The Exodar"] = true,
    ["Deeprun Tram"] = true,
}

PD.STEALTH_DETECTOR_MOB_NAMES = {
    ["7th Legion Marksman"] = true,
    ["Abyssal Watcher"] = true,
    ["Alliance Guard"] = true,
    ["Amani'shi Savage"] = true,
    ["Amirdrassil Sentinel"] = true,
    ["Ancient Core Hound"] = true,
    ["Ancient Guardian"] = true,
    ["Ancient Sentinel"] = true,
    ["Animated Corpsehound"] = true,
    ["Aqir Goliath"] = true,
    ["Aqir Titanus"] = true,
    ["Aqueous Lord"] = true,
    ["Arboretum Defender"] = true,
    ["Arcane Guardian"] = true,
    ["Arcane Protector"] = true,
    ["Arcane Turret"] = true,
    ["Arcane Watchman"] = true,
    ["Ashvane Jailer"] = true,
    ["Ashvane Officer"] = true,
    ["Ashvane Overseer"] = true,
    ["Ayeleth's Torturer"] = true,
    ["Stalker Azibo"] = true,
    ["Azure Magus"] = true,
    ["Azure Warder"] = true,
    ["Azurewing Keeper"] = true,
    ["Deathguard Bartrand"] = true,
    ["Blackrock Drake Rider"] = true,
    ["Blackrock Guard"] = true,
    ["Blackrock Necromancer"] = true,
    ["Blood Crawg"] = true,
    ["Bloodhound Mastiff"] = true,
    ["Bloodseeker Bat"] = true,
    ["Bog Overlord"] = true,
    ["Peon Bolgar"] = true,
    ["Bracken Warscourge"] = true,
    ["Callus"] = true,
    ["Caza'rez"] = true,
    ["Celestial Guard"] = true,
    ["Chained Dusksavage"] = true,
    ["Chosen Blood Matron"] = true,
    ["Colossian"] = true,
    ["Constable"] = true,
    ["Containment Apparatus"] = true,
    ["Greela \"The Grunt\" Crankchain"] = true,
    ["Crawg Spawnling"] = true,
    ["Patrician Cromwell"] = true,
    ["Crystalline Paingolem"] = true,
    ["Custodial Protector"] = true,
    ["Cutwater Sharpeye"] = true,
    ["Imperator Dara"] = true,
    ["Commander Dardosh"] = true,
    ["Dark Ranger"] = true,
    ["Deathguard Elite"] = true,
    ["Deathroot Ancient"] = true,
    ["Deathshadow Hound"] = true,
    ["Deathspeaker"] = true,
    ["Decrepit Oculus"] = true,
    ["Demented Knife-Twister"] = true,
    ["Discordant Sentry"] = true,
    ["Dreadlord Commander"] = true,
    ["Drust Mindreaver"] = true,
    ["Drust Subjugator"] = true,
    ["Commander Duffy"] = true,
    ["Duskwatch Astralite"] = true,
    ["Duskwatch Moonmage"] = true,
    ["Duskwatch Orbitist"] = true,
    ["Duskwatch Scryer"] = true,
    ["Duskwatch Shroud"] = true,
    ["Duskwatch Warpcaster"] = true,
    ["Enchanted Oculus"] = true,
    ["Evolved Twilight Zealot"] = true,
    ["Expedition Defender"] = true,
    ["Eye of Antorus"] = true,
    ["Eye of the Depths"] = true,
    ["Eye of Vyraz"] = true,
    ["Faceless Destroyer"] = true,
    ["Faceless Shadowcaller"] = true,
    ["Faceless Willbreaker"] = true,
    ["Officer Fairbanks"] = true,
    ["Faithful Bloodhound"] = true,
    ["Faithless Watcher"] = true,
    ["Fallen Hero"] = true,
    ["Fallen Riftwalker"] = true,
    ["Mixie Farshot"] = true,
    ["Feasting Soul Eater"] = true,
    ["Felborne Collaborator"] = true,
    ["Felborne Energist"] = true,
    ["Felborne Enforcer"] = true,
    ["Felborne Magus"] = true,
    ["Felborne Sorcerer"] = true,
    ["Flameforge Enforcer"] = true,
    ["Flesh Horror"] = true,
    ["Flesh Hunter"] = true,
    ["Forsaken Bonechewer"] = true,
    ["Forsaken Delegation Deathguard"] = true,
    ["Watcher Fraizer"] = true,
    ["Frostwall Sharpshooter"] = true,
    ["Galerek's Remorse Deckhand"] = true,
    ["Gargantuan Seeker"] = true,
    ["Garion"] = true,
    ["Stalker Gilta"] = true,
    ["Glacial Proto-Dragon"] = true,
    ["The Grand Malleare"] = true,
    ["Greasemonkey Muscle"] = true,
    ["Greater Fleshbeast"] = true,
    ["Greater Void Elemental"] = true,
    ["Grek's Riding Wolf"] = true,
    ["Guardian Construct"] = true,
    ["Guardian Elemental"] = true,
    ["Gurthan Iron Maw"] = true,
    ["Watcher Hartin"] = true,
    ["Helsworn Soulseeker"] = true,
    ["Captain Huan"] = true,
    ["Hunter"] = true,
    ["Huntress"] = true,
    ["Forge-Guard Hurrul"] = true,
    ["Illidari Enforcer"] = true,
    ["Injured Thrallmar Grunt"] = true,
    ["Iron Reaper Deckhand"] = true,
    ["Ironforge Rifleman"] = true,
    ["Irontorch Commander"] = true,
    ["Watcher Jan"] = true,
    ["Jesh'ra"] = true,
    ["Watcher Jordan"] = true,
    ["Watcher Keefer"] = true,
    ["Khateph"] = true,
    ["High Priestess Kilnara"] = true,
    ["Korthian Protector"] = true,
    ["Krrprripripkraak"] = true,
    ["Arch-Suppressor Laguas"] = true,
    ["Overseer Lahar"] = true,
    ["Laughing Skull Warden"] = true,
    ["Deathguard Lawrence"] = true,
    ["Leleyna"] = true,
    ["Living Current"] = true,
    ["Lord of Locks"] = true,
    ["Lord of Torment"] = true,
    ["Lord of Woe"] = true,
    ["Watcher M'barios"] = true,
    ["Mage Slayer"] = true,
    ["Mangled Cadaver"] = true,
    ["Mawsworn Allseer"] = true,
    ["Mawsworn Commander"] = true,
    ["Mawsworn Outrider"] = true,
    ["Mawsworn Seeker"] = true,
    ["Minion of Doubt"] = true,
    ["Mobile Alert System"] = true,
    ["Watcher Mocarski"] = true,
    ["Stalker Mojica"] = true,
    ["Moontouched Owlbeast"] = true,
    ["Commander Mortimer"] = true,
    ["Moult"] = true,
    ["Nascent Shade"] = true,
    ["Nathrian Tracker"] = true,
    ["Night Watch Guard"] = true,
    ["Night Watch Mariner"] = true,
    ["Nightfallen Construct"] = true,
    ["Obolos"] = true,
    ["Officer"] = true,
    ["Deathguard Oliver"] = true,
    ["Overlord's Guard"] = true,
    ["Paw'don Defender"] = true,
    ["Phantom Valet"] = true,
    ["Commander Louis Philips"] = true,
    ["Deathguard Phillip"] = true,
    ["Plague Ghoul"] = true,
    ["Qalashi Lavabearer"] = true,
    ["Qalashi Warden"] = true,
    ["Rabid Warhound"] = true,
    ["Deathguard Randolph"] = true,
    ["Rangari Scout"] = true,
    ["Ravaged Cadaver"] = true,
    ["Reliquary Overseer"] = true,
    ["Risen Bloodhound"] = true,
    ["Sky Admiral Rogers"] = true,
    ["Deathguard Royann"] = true,
    ["Runecarved Colossus"] = true,
    ["Rustbolt Defender"] = true,
    ["Infuser Sariya"] = true,
    ["Sath'zuul"] = true,
    ["Savage Worg"] = true,
    ["Scarlet Sentinel"] = true,
    ["Scavenging Dunerunner"] = true,
    ["Scout"] = true,
    ["Scraphound"] = true,
    ["Seeker"] = true,
    ["Sentry Worg"] = true,
    ["Sha'tari Warden"] = true,
    ["Shado-Pan Warden"] = true,
    ["Shadowguard Voidcaster"] = true,
    ["Shadowmoon Riding Hound"] = true,
    ["Shadowmoon War Hound"] = true,
    ["Shattered Hand Champion"] = true,
    ["Shattered Hand Warhound"] = true,
    ["Shattered Hand Zealot"] = true,
    ["Shieldbearer of Zul"] = true,
    ["Decimator Shiq'voth"] = true,
    ["Shock Turret"] = true,
    ["Shredtooth Frenzy"] = true,
    ["Shrieking Whelp"] = true,
    ["Shrine Templar"] = true,
    ["Skrog Wavecrasher"] = true,
    ["Runecarver Sorn"] = true,
    ["Stalker"] = true,
    ["Stone Guard Stok'ton"] = true,
    ["Stone Legion Security"] = true,
    ["Stonebreaker Peon"] = true,
    ["Stoneskin Gargoyle"] = true,
    ["Stormshield Guard"] = true,
    ["Stormshield Sentinel"] = true,
    ["Scout Stronghand"] = true,
    ["Stygian Bounty Deckhand"] = true,
    ["Sunblade Scout"] = true,
    ["Deathguard Swallon"] = true,
    ["Darkweaver Syth"] = true,
    ["Taintheart Befouler"] = true,
    ["Deathguard Terrence"] = true,
    ["Thief Catcher"] = true,
    ["Thrallmar Grunt"] = true,
    ["Thrallmar Invader"] = true,
    ["Thrallmar Peon"] = true,
    ["Orux Thrice-Damned"] = true,
    ["Thunderlord Dire Wolf"] = true,
    ["Tidesage Enforcer"] = true,
    ["Tirisfal Deathguard"] = true,
    ["Titanium Vanguard"] = true,
    ["Tower Sentinel"] = true,
    ["Trained Sabertusk"] = true,
    ["Twisted Worldeater"] = true,
    ["Tyrhold Bulwark"] = true,
    ["Umbral Seer"] = true,
    ["Soulstalker V'lara"] = true,
    ["Venture Co. Mastermind"] = true,
    ["Vicious Hyena"] = true,
    ["Vicious Observer"] = true,
    ["Voidcrazed Hulk"] = true,
    ["Warspear Bruiser"] = true,
    ["Warspear Grunt"] = true,
    ["Warstitched Hound"] = true,
    ["Wary Sentry"] = true,
    ["Watchers of Death"] = true,
    ["Winterskorn Worg"] = true,
    ["Wrathfin Sentry"] = true,
    ["Suppressor Xelors"] = true,
    ["Observer Zelgar"] = true,
    ["Arch-Tyrant Zerios"] = true,

    -- -- Confirmed city examples
    -- ["Officer "] = true,
    -- ["Thief Catcher "] = true,
}

-- Keep empty to avoid matching unrelated city guards by broad keyword.
PD.STEALTH_DETECTOR_MOB_KEYWORDS = {}

PD.STEALTH_DETECTION_AURA_KEYWORDS = {
    "detect invis",
    "stealth detection",
    "paranoia",
    "catseye",
}

-- Upvalues for performance
PD.time = time
PD.UnitExists = UnitExists
PD.UnitName = UnitName
PD.UnitGUID = UnitGUID
PD.UnitIsPlayer = UnitIsPlayer
PD.UnitClass = UnitClass
PD.UnitLevel = UnitLevel
PD.UnitIsEnemy = UnitIsEnemy

----------------------------------------------------------------------
-- Performance tracking
----------------------------------------------------------------------
PD.perfStats = {
    scanCount = 0,
    scanTime = 0,
    highlightUpdates = 0,
    highlightTime = 0,
    inspections = 0,
    inspectionTime = 0,
    lastReset = time()
}

----------------------------------------------------------------------
-- v4.4.1: periodic jobs on the shared driver (Driver.lua)
----------------------------------------------------------------------
-- Nameplate scan every 2 s while any plate exists (or we have a target); sleeps otherwise and is
-- woken by NAME_PLATE_UNIT_ADDED / target change / zone change.
function PD.ScanTick()
    local ok, err = pcall(PD.ScanForEnemies)
    if not ok and PD.debugMode then PD.Debug("ScanForEnemies error: " .. tostring(err)) end
    if PD.PaceUpdate then pcall(PD.PaceUpdate) end   -- v4.7.0: fast / normal / slow polling
    local L = PD.live
    if L and (L.plateCount or 0) <= 0 and not (UnitExists and UnitExists("target")) then
        return PD.DRIVER_SLEEP
    end
end
function PD.StartScanTicker()
    if PD.ticker and not PD.ticker.cancelled then PD.ticker:Resume(); return PD.ticker end
    PD.ticker = PD.DriverEvery("nameplate scan", 2, PD.ScanTick, nil)
    return PD.ticker
end
-- Box data refresh (gear / spec / threat text): 4 plate tokens per 0.1 s = every box once a
-- second, spread over frames; sleeps while no box is shown.
function PD.HighlightRefreshTick()
    if not (PD.highlightsByGUID and next(PD.highlightsByGUID)) then return PD.DRIVER_SLEEP end
    if PD.HighlightRefreshSome then PD.HighlightRefreshSome() end
end
-- Inspect queue at 5 Hz, only while something is queued or in flight.
function PD.InspectQueueTick()
    if PD.InspectQueueIdle and PD.InspectQueueIdle() then return PD.DRIVER_SLEEP end
    if PD.ProcessInspectQueue then
        local ok, err = pcall(PD.ProcessInspectQueue)
        if not ok and PD.debugMode then PD.Debug("ProcessInspectQueue error: " .. tostring(err)) end
    end
end

----------------------------------------------------------------------
-- Memory management
----------------------------------------------------------------------
PD.memoryCleanupTimer = nil
PD.MEMORY_CLEANUP_INTERVAL = 300  -- 5 minutes
PD.MAX_RECENT_ENEMIES = 400  -- Limit stored enemies
PD.MAX_SESSION_PLAYERS = 600  -- v4.4.1: session player cache (runtime) count cap
-- v4.4.1: MAX_PVP_RECORDS / MAX_PVP_COMBAT_LEDGER / MAX_DEATH_LOG removed:
-- persisted history (PvP records, combat ledger, deaths, kills, encounters,
-- KOS, gear) is never capped, pruned or aged out.
PD.MAX_MAP_PINS = 150  -- Soft cap for in-memory map pin frames
PD.DATA_EXPIRY = 604800  -- 7 days in seconds

----------------------------------------------------------------------
-- Startup migration: normalize PvP records to GUID keys
----------------------------------------------------------------------
function PD.MigrateLegacyPvPRecords()
    if not PD.db or not PD.db.pvpRecord then return end

    local pvp = PD.db.pvpRecord
    local migrated = 0

    local function IsPlayerGuid(value)
        if not value then return false end
        return tostring(value):match("^Player%-") ~= nil
    end

    local function NormalizeGuid(value)
        if not value then return nil end
        if PD.NormalizePlayerGUID then
            return PD.NormalizePlayerGUID(value)
        end
        return tostring(value):upper()
    end

    local function MergeRecords(target, source)
        target.killedUs = (tonumber(target.killedUs) or 0) + (tonumber(source.killedUs) or 0)
        target.killedUsFlagged = (tonumber(target.killedUsFlagged) or 0) + (tonumber(source.killedUsFlagged) or 0)
        target.weKilled = (tonumber(target.weKilled) or 0) + (tonumber(source.weKilled) or 0)

        target.reasons = target.reasons or {}
        if source.reasons and type(source.reasons) == "table" then
            for _, entry in ipairs(source.reasons) do
                table.insert(target.reasons, entry)
            end
        end

        if source.lastKillTime and ((not target.lastKillTime) or source.lastKillTime > target.lastKillTime) then
            target.lastKillTime = source.lastKillTime
        end
        if source.lastSeenAt and ((not target.lastSeenAt) or source.lastSeenAt > target.lastSeenAt) then
            target.lastSeenAt = source.lastSeenAt
        end
        if source.lastSeenName then
            target.lastSeenName = source.lastSeenName
        end
        if source.lastKilledName then
            target.lastKilledName = source.lastKilledName
        end
        target.seenCount = (tonumber(target.seenCount) or 0) + (tonumber(source.seenCount) or 0)

        local sourceFirstSeen = tonumber(source.firstSeenAt)
        local targetFirstSeen = tonumber(target.firstSeenAt)
        if sourceFirstSeen and ((not targetFirstSeen) or sourceFirstSeen < targetFirstSeen) then
            target.firstSeenAt = sourceFirstSeen
            if source.firstSeenZone then
                target.firstSeenZone = source.firstSeenZone
            end
        elseif (not target.firstSeenZone) and source.firstSeenZone then
            target.firstSeenZone = source.firstSeenZone
        end

        -- v4.4.1: keep every other field of the merged record (first value wins;
        -- per-zone kill counts are summed) so the merge is lossless
        for k, v in pairs(source) do
            if k == "killsByZone" and type(v) == "table" then
                target.killsByZone = target.killsByZone or {}
                for z, n in pairs(v) do target.killsByZone[z] = (tonumber(target.killsByZone[z]) or 0) + (tonumber(n) or 0) end
            elseif target[k] == nil then
                target[k] = v
            end
        end

        if #target.reasons > 0 then
            table.sort(target.reasons, function(a, b)
                return (a.time or 0) > (b.time or 0)
            end)
            -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
        end
    end

    -- v4.4.1: snapshot the keys first. Assigning new keys while pairs() walks
    -- the table is undefined in Lua 5.1 and can skip records on a rehash.
    local keys = {}
    for key in pairs(pvp) do keys[#keys + 1] = key end
    for _, key in ipairs(keys) do
        local record = pvp[key]
        if type(record) == "table" then
            local canonicalGuid = nil

            if IsPlayerGuid(key) then
                canonicalGuid = NormalizeGuid(key)
            elseif IsPlayerGuid(record.guid) then
                canonicalGuid = NormalizeGuid(record.guid)
            end

            if canonicalGuid then
                local canonicalRecord = pvp[canonicalGuid]
                if not canonicalRecord then
                    canonicalRecord = {
                        killedUs = 0,
                        weKilled = 0,
                        reasons = {},
                        guid = canonicalGuid,
                    }
                    pvp[canonicalGuid] = canonicalRecord
                end

                if key ~= canonicalGuid then
                    MergeRecords(canonicalRecord, record)
                    pvp[key] = nil
                    migrated = migrated + 1
                elseif record.guid ~= canonicalGuid then
                    record.guid = canonicalGuid
                    record.killedUs = tonumber(record.killedUs) or 0
                    record.weKilled = tonumber(record.weKilled) or 0
                    record.reasons = record.reasons or {}
                end
            end
        end
    end

    if migrated > 0 and PD.debugMode then
        if PD.debugMode then PD.Debug("PvP migration merged " .. tostring(migrated) .. " legacy record(s) into GUID keys") end
    end
end

----------------------------------------------------------------------
-- Startup migration: ensure PvP kill log persists in PlayerDetectorDB
----------------------------------------------------------------------
function PD.MigrateLegacyPvPKillLog()
    if not PD.db then return end

    PD.db.pvpKillLog = PD.db.pvpKillLog or {}
    PD.db.deathLog = PD.db.deathLog or {}

    local dbLog = PD.db.pvpKillLog
    local legacyLog = rawget(_G, "pvpKillLog")

    local importedLegacy = 0
    local droppedKillEntries = 0
    local droppedDeathEntries = 0

    local function NormalizeCoords(x, y)
        x = tonumber(x)
        y = tonumber(y)
        if not x or not y then return nil, nil end

        -- Legacy records may store coordinates in 0-100 space.
        if x > 1 or y > 1 then
            x = x / 100
            y = y / 100
        end

        -- 0,0 and out-of-range coordinates are invalid and dropped.
        if x <= 0 or y <= 0 or x > 1 or y > 1 then
            return nil, nil
        end

        -- Keep canonical precision to reduce duplicate drift.
        x = math.floor(x * 1000) / 1000
        y = math.floor(y * 1000) / 1000
        return x, y
    end

    local function BuildKey(entry)
        if type(entry) ~= "table" then return nil end
        local t = tonumber(entry.time) or 0
        local guid = tostring(entry.enemyGuid or entry.guid or "")
        local enemy = tostring(entry.enemy or entry.killer or "")
        local mapID = tostring(entry.mapID or "")
        local x = tostring(entry.x or "")
        local y = tostring(entry.y or "")
        local eventType = tostring(entry.eventType or "")
        return t .. "|" .. guid .. "|" .. enemy .. "|" .. mapID .. "|" .. x .. "|" .. y .. "|" .. eventType
    end

    local function SanitizeMappedEntry(entry)
        if type(entry) ~= "table" then return nil end

        local mapID = tonumber(entry.mapID)
        local x, y = NormalizeCoords(entry.x, entry.y)
        if not mapID or mapID <= 0 or not x or not y then
            return nil
        end

        entry.mapID = mapID
        entry.x = x
        entry.y = y
        entry.time = tonumber(entry.time) or 0
        return entry
    end

    local function KeepUnmapped(entry)
        if type(entry) ~= "table" then return nil end
        if entry.time ~= nil and tonumber(entry.time) then entry.time = tonumber(entry.time) end
        return entry
    end

    -- v4.4.1: an entry without a usable map position is still a kill: it is
    -- kept (only its map pin is skipped). Every saved entry is kept, even two
    -- kills in the same second; only legacy global-log entries that exactly
    -- duplicate a saved entry are merged.
    local canonicalKillLog = {}
    local hasLegacy = type(legacyLog) == "table" and legacyLog ~= dbLog
    local seen = hasLegacy and {} or nil
    for _, entry in ipairs(dbLog) do
        local clean = SanitizeMappedEntry(entry) or KeepUnmapped(entry)
        if clean then
            canonicalKillLog[#canonicalKillLog + 1] = clean
            if seen then seen[BuildKey(clean)] = true end
        else
            droppedKillEntries = droppedKillEntries + 1   -- not a table: nothing to keep
        end
    end
    if hasLegacy then
        for _, entry in ipairs(legacyLog) do
            local clean = SanitizeMappedEntry(entry) or KeepUnmapped(entry)
            if clean then
                local key = BuildKey(clean)
                if not seen[key] then
                    seen[key] = true
                    canonicalKillLog[#canonicalKillLog + 1] = clean
                    importedLegacy = importedLegacy + 1
                end
            else
                droppedKillEntries = droppedKillEntries + 1
            end
        end
    end

    table.sort(canonicalKillLog, function(a, b)
        return (a.time or 0) > (b.time or 0)
    end)
    -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    PD.db.pvpKillLog = canonicalKillLog

    local canonicalDeathLog = {}
    for _, entry in ipairs(PD.db.deathLog) do
        local clean = SanitizeMappedEntry(entry) or KeepUnmapped(entry)
        if clean then
            table.insert(canonicalDeathLog, clean)
        else
            droppedDeathEntries = droppedDeathEntries + 1   -- not a table: nothing to keep
        end
    end
    table.sort(canonicalDeathLog, function(a, b)
        return (a.time or 0) > (b.time or 0)
    end)
    -- v4.4.1 retention policy: persisted history is never capped, pruned or aged out.
    PD.db.deathLog = canonicalDeathLog

    -- Drop legacy table after one-way migration.
    _G.pvpKillLog = nil

    if PD.debugMode then
        PD.Debug("Kill/death migration complete: importedLegacy=" .. tostring(importedLegacy)
            .. ", killsDropped=" .. tostring(droppedKillEntries)
            .. ", deathsDropped=" .. tostring(droppedDeathEntries)
            .. ", killsKept=" .. tostring(#PD.db.pvpKillLog)
            .. ", deathsKept=" .. tostring(#PD.db.deathLog))
    end
end

----------------------------------------------------------------------
-- Event Frame
----------------------------------------------------------------------
PD.frame = CreateFrame("Frame")
PD.frame:RegisterEvent("ADDON_LOADED")
PD.frame:RegisterEvent("PLAYER_ENTERING_WORLD")
PD.frame:RegisterEvent("PLAYER_DEAD")
PD.frame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
PD.frame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
PD.frame:RegisterEvent("PLAYER_TARGET_CHANGED")
PD.frame:RegisterEvent("PLAYER_TALENT_UPDATE")
PD.frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
PD.frame:RegisterEvent("ZONE_CHANGED")
PD.frame:RegisterEvent("ZONE_CHANGED_INDOORS")
PD.frame:RegisterEvent("INSPECT_READY")
PD.frame:RegisterEvent("UPDATE_MOUSEOVER_UNIT")  -- Event-driven mouseover inspection
PD.frame:RegisterEvent("CHAT_MSG_ADDON")

----------------------------------------------------------------------
-- Event Handler
----------------------------------------------------------------------
PD.frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local addon = ...
        if addon ~= ADDON_NAME then return end

        -- Initialize DB
        if not PlayerDetectorDB then
            PlayerDetectorDB = {}
        end
        if not PlayerDetectorDB.pvpRecord then
            PlayerDetectorDB.pvpRecord = {}
        end
        if not PlayerDetectorDB.toxicPlayers then
            PD.toxicGen = (PD.toxicGen or 0) + 1
            PlayerDetectorDB.toxicPlayers = {}
        end
        if not PlayerDetectorDB.deathLog then
            PlayerDetectorDB.deathLog = {}
        end
        if not PlayerDetectorDB.gearData then
            PlayerDetectorDB.gearData = {}
        end

        if not PlayerDetectorDB.pvpKillLog then
            PlayerDetectorDB.pvpKillLog = {}
        end
        if not PlayerDetectorDB.pvpCombatLedger then
            PlayerDetectorDB.pvpCombatLedger = {}
        end
        if not PlayerDetectorDB.settings then
            PlayerDetectorDB.settings = {}
        end
        if type(PlayerDetectorDB.errorLog) ~= "table" then
            PlayerDetectorDB.errorLog = {}
        end
        if type(PlayerDetectorDB.addonUsers) ~= "table" then
            PlayerDetectorDB.addonUsers = {}
        end

        -- Initialize settings with defaults
        if PlayerDetectorDB.settings.borderWidth == nil then
            PlayerDetectorDB.settings.borderWidth = 4  -- Default 4px
        end
        if not PlayerDetectorDB.settings.colorPreset then
            PlayerDetectorDB.settings.colorPreset = "default"
        end
        if not PlayerDetectorDB.settings.customColors then
            PlayerDetectorDB.settings.customColors = {
                normal = {1, 0, 0, 1},      -- Red
                priority = {1, 0.65, 0, 1}, -- Orange
                threat = {1, 1, 0, 1}       -- Yellow
            }
        end
        if PlayerDetectorDB.settings.gankReportChannels == nil then
            PlayerDetectorDB.settings.gankReportChannels = false  -- v4.3: public gank reports are opt-in
        end
        if PlayerDetectorDB.settings.performanceMode == nil then
            PlayerDetectorDB.settings.performanceMode = false  -- Off by default
        end
        if PlayerDetectorDB.settings.maxTrackedEnemies == nil then
            PlayerDetectorDB.settings.maxTrackedEnemies = 100  -- Default limit
        end
        if PlayerDetectorDB.settings.autoCleanup == nil then
            PlayerDetectorDB.settings.autoCleanup = true  -- Auto cleanup old data
        end
        if PlayerDetectorDB.settings.inspectRescanDays == nil then
            PlayerDetectorDB.settings.inspectRescanDays = 7  -- Minimum weekly rescan window
        end
        if type(PlayerDetectorDB.settings.inspectRescanDays) ~= "number" or PlayerDetectorDB.settings.inspectRescanDays < 7 then
            PlayerDetectorDB.settings.inspectRescanDays = 7
        end
        if PlayerDetectorDB.settings.enemyTerritoryPvPOnly == nil then
            PlayerDetectorDB.settings.enemyTerritoryPvPOnly = true
        end
        if PlayerDetectorDB.settings.errorAnnouncements == nil then
            PlayerDetectorDB.settings.errorAnnouncements = true
        end
        if PlayerDetectorDB.settings.textureTheme == nil then
            PlayerDetectorDB.settings.textureTheme = PD.DEFAULT_TEXTURE_THEME
        end
        if PlayerDetectorDB.settings.soundTheme == nil then
            PlayerDetectorDB.settings.soundTheme = PD.DEFAULT_SOUND_THEME
        end
        if type(PlayerDetectorDB.settings.soundThemeOverrides) ~= "table" then
            PlayerDetectorDB.settings.soundThemeOverrides = {}
        end
        if PlayerDetectorDB.settings.encounterWindowSeconds == nil then
            PlayerDetectorDB.settings.encounterWindowSeconds = PD.ENCOUNTER_REVISIT_WINDOW
        end
        if type(PlayerDetectorDB.settings.encounterWindowSeconds) ~= "number" then
            PlayerDetectorDB.settings.encounterWindowSeconds = PD.ENCOUNTER_REVISIT_WINDOW
        end
        PlayerDetectorDB.settings.encounterWindowSeconds = math.max(30, math.min(1800, math.floor(PlayerDetectorDB.settings.encounterWindowSeconds)))

        PD.db = PlayerDetectorDB
        PD.SetupErrorCapture()
        PD.errorLog = PD.db.errorLog or {}
        -- v4.3.7: keep errors raised while the files loaded
        for i = #PD.loadErrors, 1, -1 do
            local e = PD.loadErrors[i]
            table.insert(PD.db.errorLog, 1, { time = e.time, source = e.source, error = e.error })
        end
        -- v4.3.7: settings written by 4.1/4.2 lack every newer key: merge defaults in
        PD.RunInitStep("settings-defaults", PD.MergeSettingDefaults)

        if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
            local ok, registered = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PD.ADDON_MSG_PREFIX)
            PD._addonPrefixRegistered = ok and registered
            if not ok then
                PD.RecordAddonError("addon-prefix-register", registered)
            end
        end

        -- v4.3.7: every step isolated - one failing migration on old saved
        -- data no longer stops the rest (the enhancement load hooks used to
        -- run last and were skipped by any earlier error).
        -- v4.7.0: compact history records need their readers before any migration reads them
        if PD.HistoryAttach then PD.RunInitStep("history-attach", PD.HistoryAttach) end
        PD.RunInitStep("migrate-pvp-records", PD.MigrateLegacyPvPRecords)
        PD.RunInitStep("migrate-kill-log", PD.MigrateLegacyPvPKillLog)
        PD.RunInitStep("cleanup-old-data", PD.CleanupOldData)
        PD.RunInitStep("map-pins", PD.EnsureMapPinsLoaded or PD.LoadMapPinsFromDB, true)
        PD.RunInitStep("ui-positions", PD.SanitizeSavedPositions)
        PD.RunInitStep("load-hooks", PD.RunLoadHooks)
        PD.initialized = true

        -- Show init message (version from the TOC that actually loaded)
        local nLoadErr = #PD.loadErrors
        PD.Chat("system", "v" .. tostring(PD.ADDON_VERSION) .. " loaded. Type |cffff0000/pd|r for commands, |cffff0000/pd selftest|r to check the install."
            .. (nLoadErr > 0 and ("  |cffff4040" .. nLoadErr .. " load error(s): /pd errors|r") or ""), "|cff00ff00[PlayerDetector]|r ")

        self:UnregisterEvent("ADDON_LOADED")

    elseif event == "PLAYER_ENTERING_WORLD" then
        PD.playerGUID = UnitGUID("player")
        if PD.PlateRebuild then pcall(PD.PlateRebuild) end   -- v4.7.0: plates that exist at zone-in
        PD.CachePlayerSpec()
        PD.UpdateCurrentZone()
        PD.RecordLocalAddonPresence()

        -- Initialize tooltip hooks
        PD.InitTooltipHooks()

        -- Re-attempt map pin loading now that the player is in world.
        -- Reset attempt counter so retries are not exhausted from the ADDON_LOADED phase.
        C_Timer.After(3, function()
            PD._mapPinsLoadAttempts = 0
            if PD.EnsureMapPinsLoaded then
                PD.EnsureMapPinsLoaded()
            end
        end)

        -- Check nameplate settings (delayed to ensure CVars are loaded)
        C_Timer.After(2, function()
            PD.CheckNameplateSettings()
        end)

        -- v4.4.1: scan, highlight refresh and inspect queue are shared-driver jobs that sleep
        -- while there is nothing to do (no nameplates / boxes / queued inspects).
        PD.StartScanTicker()
        if not PD.highlightUpdateTicker then
            PD.highlightUpdateTicker = PD.DriverEvery("highlight refresh", 0.1, PD.HighlightRefreshTick, nil)
        end
        if not PD.inspectQueueTicker then
            PD.inspectQueueTicker = PD.DriverEvery("inspect queue", 0.2, PD.InspectQueueTick, nil)
        end

        -- Start memory cleanup timer (every 5 minutes)
        if not PD.memoryCleanupTimer then
            PD.memoryCleanupTimer = C_Timer.NewTicker(PD.MEMORY_CLEANUP_INTERVAL, function()
                if PD.db and PD.db.settings and PD.db.settings.autoCleanup then
                    PD.CleanupOldData()
                end
            end)
        end

        if not PD.addonPresenceTicker then
            PD.addonPresenceTicker = C_Timer.NewTicker(120, function()
                local ok, err = pcall(PD.BroadcastAddonPresence)
                if not ok then
                    PD.RecordAddonError("presence-ticker", err)
                end
            end)
        end

        PD.BroadcastAddonPresence(true)

    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" then
        PD.UpdateCurrentZone()

        -- Manage scanning based on zone
        if PD.IsInExcludedZone() then
            -- Pause scanning in excluded zones
            if PD.ticker then
                PD.ticker:Cancel()
                PD.ticker = nil
                PD.Debug("Scanning paused (excluded zone)")
            end
            PD.HideAllHighlights()
        else
            if PD.FullResync then pcall(PD.FullResync, "zone changed") end   -- v4.4.0
            -- Resume scanning when leaving excluded zone
            if not PD.ticker then
                PD.StartScanTicker()
                PD.Debug("Scanning resumed")
            end
        end

    elseif event == "PLAYER_TALENT_UPDATE" then
        PD.CachePlayerSpec()

    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        PD.OnCombatLog()

    elseif event == "PLAYER_DEAD" then
        PD.OnPlayerDead()

    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        if PD.PlateAdd then PD.PlateAdd(unit) end   -- v4.7.0: live plate set
        local okAdd, errAdd = pcall(PD.OnNameplateAdded, unit)
        if not okAdd and PD.RecordAddonError then pcall(PD.RecordAddonError, "nameplate-added", tostring(errAdd)) end
        if PD.LiveOnPlateAdded then pcall(PD.LiveOnPlateAdded, unit) end   -- v4.4.0: rez poll, revive check

        -- Immediate auto-inspect path on nameplate spawn (no mouseover required).
        if unit and SafeBool(UnitExists, unit) and SafeBool(UnitIsPlayer, unit) and PD.QueueInspect then
            local isEnemy = PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)
            local isFriendly = PD.IsFriendlyPlayer and PD.IsFriendlyPlayer(unit)
            if isEnemy or isFriendly then
                local name = SafeValue(UnitName, unit)
                local guid = SafeValue(UnitGUID, unit)
                if name and guid then
                    local needsRescan = true
                    if PD.IsGearDataStale then
                        needsRescan = PD.IsGearDataStale(name, guid)
                    end

                    if needsRescan then
                        PD.QueueInspect(name, unit, not isEnemy)
                    end
                end
            end
        end

    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        local unit = ...
        if PD.PlateRemove then PD.PlateRemove(unit) end   -- v4.7.0: live plate set
        -- Clear alert throttles when enemy leaves range (allows re-alert if they return)
        -- v4.4.0: secret check BEFORE any truth test of the GUID
        local guid = SafeValue(UnitGUID, unit)
        if guid then
            PD.spottedAlertThrottle[guid] = nil
            PD.targetAlertThrottle[guid] = nil
            PD.alerted[guid] = nil
            -- v4.4.1: the throttles are keyed by the canonical GUID; clear that
            -- form too (the raw client GUID never matched, so entries leaked).
            local cg = PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid)
            if cg and cg ~= guid then
                PD.spottedAlertThrottle[cg] = nil
                PD.targetAlertThrottle[cg] = nil
                PD.alerted[cg] = nil
            end
        end
        if PD.LiveOnPlateRemoved then pcall(PD.LiveOnPlateRemoved, unit) end   -- v4.4.0: ghost box / edge arrow / stealth
        pcall(PD.HideHighlight, unit)
        if PD.HideStealthDetectorMobHighlight then
            PD.HideStealthDetectorMobHighlight(unit)
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        -- v4.4.0: re-evaluate EVERY plate in this same frame (emphasis moves,
        -- no box is ever hidden because of the target)
        if PD.FullResync then pcall(PD.FullResync, "target changed") end
        pcall(PD.CheckTarget)

        -- Auto-inspect targeted enemy players for gear data
        if UnitExists("target") and SafeBool(UnitIsPlayer, "target") and PD.IsEnemyPlayer("target") then
            local name = SafeValue(UnitName, "target")
            local guid = SafeValue(UnitGUID, "target")
            if name and guid and PD.QueueInspect then
                PD.QueueInspect(name, "target", false)  -- false = enemy
            end
        end

    elseif event == "INSPECT_READY" then
        local guid = ...
        local ok, err = pcall(PD.OnInspectReady, guid)
        if not ok then
            if PD.debugMode then PD.Debug("INSPECT_READY handler error: " .. tostring(err)) end
            if PD.currentInspect and PD.currentInspect.guid and PD.inspectFailureBackoff then
                PD.inspectFailureBackoff[PD.currentInspect.guid] = time() + 5
            end
            PD.currentInspect = nil
            if ClearInspectPlayer then
                pcall(ClearInspectPlayer)
            end
        end

    elseif event == "UPDATE_MOUSEOVER_UNIT" then
        -- Trigger inspection on mouseover (event-driven, no polling)
        -- v4.4.1: secret-safe (enemies also become plate-less sightings in DetectionRange.lua)
        if PD.SafeUnitBool(UnitExists, "mouseover") and PD.SafeUnitBool(UnitIsPlayer, "mouseover") then
            local isEnemy = PD.IsEnemyPlayer("mouseover")
            local isFriendly = PD.IsFriendlyPlayer("mouseover")

            if isEnemy or isFriendly then
                local name = PD.SafeUnitName("mouseover")
                local guid = PD.SafeUnitGUID("mouseover")

                if name and guid then
                    -- Record player data
                    local _, class = UnitClass("mouseover")
                    local level = PD.DisplayLevel("mouseover")
                    local _, race = UnitRace("mouseover")
                    if issecretvalue and issecretvalue(class) then class = nil end
                    if issecretvalue and issecretvalue(race) then race = nil end
                    if issecretvalue and issecretvalue(level) then level = nil end

                    if isEnemy then
                        PD.RecordEnemy(name, guid, class, level, race)
                        if PD.NoteKillerCandidate then PD.NoteKillerCandidate("mouseover", guid, name) end
                    else
                        PD.RecordFriendly(name, guid, class, level, race)
                    end

                    -- Check if in range and needs inspection (avoid protected call in combat)
                    if (not InCombatLockdown()) and PD.SafeUnitBool(CheckInteractDistance, "mouseover", 1) and PD.QueueInspect then
                        local needsRescan = true
                        if PD.IsGearDataStale then
                            needsRescan = PD.IsGearDataStale(name, guid)
                        end

                        if needsRescan then
                            if PD.debugMode then PD.Debug("[MOUSEOVER] Queueing inspection for " .. name) end
                            PD.QueueInspect(name, "mouseover", not isEnemy)
                        end
                    end
                end
            end
        end

    elseif event == "CHAT_MSG_ADDON" then
        local prefix, message, channel, sender = ...
        local ok, err = pcall(PD.HandleAddonMessage, prefix, message, channel, sender)
        if not ok then
            PD.RecordAddonError("chat-msg-addon", err)
        end
    end
end)

----------------------------------------------------------------------
-- Get Current Color Settings
----------------------------------------------------------------------
function PD.GetHighlightColors()
    if not PD.db or not PD.db.settings then
        return PD.COLOR_PRESETS.default
    end

    local preset = PD.db.settings.colorPreset or "default"

    -- Use custom colors if available
    if preset == "custom" and PD.db.settings.customColors then
        return PD.db.settings.customColors
    end

    -- Use preset
    return PD.COLOR_PRESETS[preset] or PD.COLOR_PRESETS.default
end

function PD.GetBorderWidth()
    if not PD.db or not PD.db.settings then
        return 4
    end
    if PD.AppearanceBorderWidth then return PD.AppearanceBorderWidth() end   -- v4.5.0: box style
    return PD.db.settings.borderWidth or 4
end

----------------------------------------------------------------------
-- Get race-specific box dimensions (width, height)
----------------------------------------------------------------------
local RACE_DIMENSIONS   -- v4.4.1: built once (was rebuilt on every call)
function PD.GetRaceDimensions(race)
    -- Default dimensions
    local width, height = 80, 110
    local dims = RACE_DIMENSIONS[race]
    if dims then
        width, height = dims[1], dims[2]
    end
    local s = PD.BoxScale and PD.BoxScale() or 1   -- v4.5.0: "Enemy box size" (Layout tab)
    if s ~= 1 then width, height = width * s, height * s end
    return width, height
end

do
    -- Race-specific sizing to fit player models
    RACE_DIMENSIONS = {
        -- Alliance races
        ["Human"] = {80, 110},
        ["Night Elf"] = {75, 130},  -- Tall
        ["Dwarf"] = {90, 95},       -- Short and wide
        ["Gnome"] = {70, 75},       -- Very small
        ["Draenei"] = {85, 125},    -- Tall

        -- Horde races
        ["Orc"] = {95, 115},        -- Wide
        ["Undead"] = {80, 115},
        ["Tauren"] = {110, 140},    -- Largest
        ["Troll"] = {80, 130},      -- Tall and thin
        ["Blood Elf"] = {75, 115},

        -- Unknown/default
        ["Unknown"] = {80, 110},
    }
end

----------------------------------------------------------------------
-- Zone Management
----------------------------------------------------------------------
function PD.UpdateCurrentZone()
    local realZone = GetRealZoneText()
    local zoneText = GetZoneText()
    local subZone = GetSubZoneText()

    PD.currentRealZone = realZone
    PD.currentZoneText = zoneText
    PD.currentSubZone = subZone
    PD.currentZone = realZone or zoneText or subZone

    if PD.debugMode then
        PD.Debug("Zone updated: " .. tostring(PD.currentZone) .. " (zone=" .. tostring(zoneText) .. ", sub=" .. tostring(subZone) .. ")")
    end
end

local function ZoneMatches(zoneSet)
    if not zoneSet then return false end
    if not (PD.currentZone or PD.currentZoneText or PD.currentSubZone or PD.currentRealZone) then
        PD.UpdateCurrentZone()
    end

    -- v4.4.1: no closure / scratch table per call (this runs for every scan and box)
    local z = PD.currentZone
    if z and zoneSet[z] == true then return true end
    z = PD.currentZoneText
    if z and zoneSet[z] == true then return true end
    z = PD.currentSubZone
    if z and zoneSet[z] == true then return true end
    z = PD.currentRealZone
    return (z and zoneSet[z] == true) or false
end

function PD.IsInExcludedZone()
    return ZoneMatches(PD.EXCLUDED_ZONES)
end

function PD.IsInSanctuaryZone()
    return ZoneMatches(PD.SANCTUARY_ZONES)
end

function PD.IsInDangerZone()
    return ZoneMatches(PD.DANGER_ZONES)
end

function PD.IsInAllianceTerritory()
    return ZoneMatches(PD.ALLIANCE_ZONES)
end

function PD.IsInAllianceCapital()
    return ZoneMatches(PD.ALLIANCE_CAPITAL_ZONES)
end

local function DebugHighlightGate(unit, allowed, reason, details)
    if not PD.debugMode then return end

    local guid = SafeValue(UnitGUID, unit) or ("unit:" .. tostring(unit))
    local key = tostring(guid) .. ":" .. tostring(reason or "unknown")
    local now = time()
    local last = PD.highlightDecisionDebugThrottle[key]
    if last and (now - last) < 2 then
        return
    end
    PD.highlightDecisionDebugThrottle[key] = now

    local name = SafeValue(UnitName, unit) or ("<secret> " .. tostring(unit))
    local zone = PD.currentZone or GetRealZoneText() or "Unknown"
    local pvpFlag = SafeBool(UnitIsPVP, unit) and "Y" or "N"
    local ffaFlag = SafeBool(UnitIsPVPFreeForAll, unit) and "Y" or "N"

    PD.Debug(
        "HL Gate " .. (allowed and "ALLOW" or "BLOCK") ..
        " | " .. tostring(name) ..
        " | reason=" .. tostring(reason or "none") ..
        " | zone=" .. tostring(zone) ..
        " | pvp=" .. pvpFlag ..
        " | ffa=" .. ffaFlag ..
        (details and (" | " .. tostring(details)) or "")
    )
end

function PD.ShouldHighlightEnemyUnit(unit)
    if not unit then return false, "missing_unit" end
    if not SafeBool(UnitExists, unit) or not SafeBool(UnitIsPlayer, unit) then
        DebugHighlightGate(unit, false, "not_player_or_missing")
        return false, "not_player_or_missing"
    end
    -- v4.3.6: UnitIsUnit is SecretWhenUnitComparisonRestricted; a secret here is never "self"
    if SafeBool(UnitIsUnit, unit, "player") then
        DebugHighlightGate(unit, false, "self")
        return false, "self"
    end
    if PD.IsInExcludedZone and PD.IsInExcludedZone() then
        DebugHighlightGate(unit, false, "excluded_zone")
        return false, "excluded_zone"
    end

    -- Treat opposite-faction players as enemies even when PvP flag APIs report non-hostile.
    local isEnemy = false
    local playerFaction = SafeValue(UnitFactionGroup, "player")
    local unitFaction = SafeValue(UnitFactionGroup, unit)
    if playerFaction and unitFaction then
        isEnemy = (playerFaction ~= unitFaction)
    elseif PD.IsEnemyPlayer then
        isEnemy = PD.IsEnemyPlayer(unit)
    else
        isEnemy = SafeBool(UnitIsEnemy, "player", unit) or false
    end
    if not isEnemy then
        DebugHighlightGate(unit, false, "not_enemy", "playerFaction=" .. tostring(playerFaction) .. " unitFaction=" .. tostring(unitFaction))
        return false, "not_enemy"
    end

    -- Default behavior: draw boxes for all enemies in range.
    -- Only in Alliance territory can highlights be gated by PvP flag.
    local inEnemyTerritory = (PD.IsInAllianceTerritory and PD.IsInAllianceTerritory()) or false
    local mustBePvPFlagged = inEnemyTerritory and not (PD.db and PD.db.settings and PD.db.settings.enemyTerritoryPvPOnly == false)

    if not inEnemyTerritory then
        DebugHighlightGate(unit, true, "allow_non_alliance_territory")
        return true, "allow_non_alliance_territory"
    end

    if not mustBePvPFlagged then
        DebugHighlightGate(unit, true, "allow_alliance_no_gate")
        return true, "allow_alliance_no_gate"
    end

    -- UnitIsPVP is SecretWhenUnitIdentityRestricted: unknown counts as flagged (show the box)
    local pvp = SafeBool(UnitIsPVP, unit)
    local flagged = (pvp == nil) or pvp
    if (not flagged) and UnitIsPVPFreeForAll then
        flagged = SafeBool(UnitIsPVPFreeForAll, unit) and true or false
    end

    if flagged then
        DebugHighlightGate(unit, true, "allow_alliance_pvp_flagged")
        return true, "allow_alliance_pvp_flagged"
    end

    DebugHighlightGate(unit, false, "block_alliance_not_pvp_flagged")
    return false, "block_alliance_not_pvp_flagged"
end

function PD.GetZoneThreatLevel()
    if PD.IsInExcludedZone() then
        return 0, "Safe"
    elseif PD.IsInAllianceTerritory() then
        return 3, "Enemy Territory"
    elseif PD.IsInDangerZone() then
        return 2, "Contested"
    else
        return 1, "Horde Territory"
    end
end

----------------------------------------------------------------------
-- Hide All Highlights (when entering excluded zone)
----------------------------------------------------------------------
function PD.HideAllHighlights()
    for nameplate, frame in pairs(PD.highlightFrames) do
        if frame then
            frame:Hide()
        end
    end
    if PD.HideAllStealthDetectorMobHighlights then
        PD.HideAllStealthDetectorMobHighlights()
    end
    for nameplate, textFrames in pairs(PD.nameplateTextFrames) do
        if textFrames and textFrames.container then
            textFrames.container:Hide()
        end
    end
    if PD.debugMode then
        PD.Debug("All highlights hidden (excluded zone)")
    end
end

----------------------------------------------------------------------
-- Check Nameplate Settings
----------------------------------------------------------------------
function PD.CheckNameplateSettings()
    if PD.nameplateSettingsChecked then return end
    PD.nameplateSettingsChecked = true

    local warnings = {}

    -- Check if enemy nameplates are enabled
    local showEnemies = GetCVar("nameplateShowEnemies")
    if showEnemies == "0" then
        table.insert(warnings, "|cffff0000Enemy nameplates are DISABLED|r")
    end

    -- Check if friendly nameplates are enabled
    local showFriendly = GetCVar("nameplateShowFriends")
    if showFriendly == "0" then
        table.insert(warnings, "|cffff0000Friendly nameplates are DISABLED|r")
    end

    if #warnings > 0 then
        PD.Chat("system", "Nameplate Warning:", "|cff00ff00[PlayerDetector]|r ")
        for _, msg in ipairs(warnings) do
            PD.Chat("system", "  " .. msg, "")
        end
        PD.Chat("system", "  |cffFFFF00Enable in Interface > Names > Nameplates|r", "")
    end
end

----------------------------------------------------------------------
-- Cache player spec from talents
----------------------------------------------------------------------
function PD.CachePlayerSpec()
    local _, class = UnitClass("player")
    PD.playerClass = class
    PD.playerGUID = UnitGUID("player")


        local GetTalentTabInfo = rawget(_G, "GetTalentTabInfo")
        if type(GetTalentTabInfo) ~= "function" then
            PD.playerSpec = "Unknown"
            PD.playerSpecUpdatedAt = time()
            return
        end

    local trees = {}
    for i = 1, 3 do
        local name, _, points = GetTalentTabInfo(i, false, false)
        trees[i] = { name = name or "Unknown", points = tonumber(points) or 0 }
    end

    -- Find highest point tree
    local maxPoints = 0
    local maxTree = 1
    for i = 1, 3 do
        if trees[i].points > maxPoints then
            maxPoints = trees[i].points
            maxTree = i
        end
    end

    local CLASS_TREE_SPECS = {
        WARRIOR = { "Arms", "Fury", "Protection" },
        PALADIN = { "Holy", "Protection", "Retribution" },
        HUNTER = { "Beast Mastery", "Marksmanship", "Survival" },
        ROGUE = { "Assassination", "Combat", "Subtlety" },
        PRIEST = { "Discipline", "Holy", "Shadow" },
        SHAMAN = { "Elemental", "Enhancement", "Restoration" },
        MAGE = { "Arcane", "Fire", "Frost" },
        WARLOCK = { "Affliction", "Demonology", "Destruction" },
        DRUID = { "Balance", "Feral", "Restoration" },
    }

    local specName = nil
    if PD.ClassifySpec then
        specName = select(1, PD.ClassifySpec(class, trees))
    end

    -- Prefer canonical tree names for single-tree specs so scoring keys stay stable
    -- across locale/settings and always match the threat tables.
    if not specName then
        local classSpecs = CLASS_TREE_SPECS[class]
        if classSpecs and maxPoints > 0 then
            specName = classSpecs[maxTree]
        end
    end

    PD.playerSpec = specName or "Unknown"
    PD.playerSpecUpdatedAt = time()

    if PD.debugMode then
        PD.Print("Detected spec: " .. PD.playerClass .. " / " .. PD.playerSpec)
    end
end

----------------------------------------------------------------------
-- Memory Management and Cleanup
----------------------------------------------------------------------
function PD.CleanupOldData()
    if not PD.db then return end

    local now = time()
    local enemyLimit = PD.MAX_RECENT_ENEMIES
    if PD.db and PD.db.settings and PD.db.settings.maxTrackedEnemies and PD.db.settings.maxTrackedEnemies > 0 then
        enemyLimit = math.max(100, math.min(1000, PD.db.settings.maxTrackedEnemies))
    end

    local cleaned = {
        enemies = 0,
        pvpRecords = 0,
        pvpCombatLedger = 0,
        gearData = 0,
        deathLog = 0,
        players = 0,
        names = 0,
        transient = 0,
        addonUsers = 0,
        errors = 0,
    }

    -- Clean up old session enemies (not seen in 1 hour)
    local enemyCount = 0
    for name, data in pairs(PD.recentEnemies) do
        enemyCount = enemyCount + 1
    end

    if enemyCount > enemyLimit then
        -- Sort by lastSeen and remove oldest
        local sorted = {}
        for name, data in pairs(PD.recentEnemies) do
            table.insert(sorted, {name = name, lastSeen = data.lastSeen or 0})
        end
        table.sort(sorted, function(a, b) return a.lastSeen < b.lastSeen end)

        -- Remove oldest entries beyond limit
        for i = 1, enemyCount - enemyLimit do
            if sorted[i] then
                PD.recentEnemies[sorted[i].name] = nil
                cleaned.enemies = cleaned.enemies + 1
            end
        end
    end

    -- Purge stale in-memory player objects (session cache only)
    for guid, data in pairs(PD.playersByGUID) do
        if guid ~= PD.playerGUID then
            local lastSeen = data and data.lastSeen or 0
            local activeHighlight = PD.highlightsByGUID and PD.highlightsByGUID[guid]
            if not activeHighlight and (not lastSeen or (now - lastSeen) > 7200) then
                PD.playersByGUID[guid] = nil
                cleaned.players = cleaned.players + 1
            end
        end
    end

    -- v4.4.1: count cap on the session player cache (runtime only; history
    -- lives in PD.db and is never touched here). Oldest-seen go first; a
    -- player with a box on screen is never evicted.
    local playerCap = PD.MAX_SESSION_PLAYERS or 600
    local playerCount = 0
    for _ in pairs(PD.playersByGUID) do playerCount = playerCount + 1 end
    if playerCount > playerCap then
        local sorted = {}
        for guid, data in pairs(PD.playersByGUID) do
            if guid ~= PD.playerGUID and not (PD.highlightsByGUID and PD.highlightsByGUID[guid]) then
                sorted[#sorted + 1] = { guid = guid, lastSeen = (type(data) == "table" and tonumber(data.lastSeen)) or 0 }
            end
        end
        table.sort(sorted, function(a, b) return a.lastSeen < b.lastSeen end)
        for i = 1, math.min(#sorted, playerCount - playerCap) do
            PD.playersByGUID[sorted[i].guid] = nil
            cleaned.players = cleaned.players + 1
        end
    end

    -- Remove stale name->guid mappings
    for name, guid in pairs(PD.guidByName) do
        if not guid or not PD.playersByGUID[guid] then
            PD.guidByName[name] = nil
            cleaned.names = cleaned.names + 1
        end
    end

    -- Keep legacy name indexes in sync with GUID cache
    for name, data in pairs(PD.recentEnemies) do
        local guid = data and data.guid
        if not guid or not PD.playersByGUID[guid] then
            PD.recentEnemies[name] = nil
            cleaned.enemies = cleaned.enemies + 1
        end
    end
    for name, data in pairs(PD.friendlyPlayers) do
        local guid = data and data.guid
        if not guid or not PD.playersByGUID[guid] then
            PD.friendlyPlayers[name] = nil
            cleaned.names = cleaned.names + 1
        end
    end

    -- v4.4.1 retention policy: gear data, PvP records, the combat ledger and
    -- the death log are persisted history and are never aged out or capped
    -- here any more (they used to be: 30-day gear expiry, 1500 records, 100
    -- deaths). Only the runtime caches and throttles below are trimmed.

    -- Clean transient throttles/trackers
    for guid, ts in pairs(PD.spottedAlertThrottle) do
        if not ts or (now - ts) > (PD.SPOTTED_ALERT_COOLDOWN * 4) then
            PD.spottedAlertThrottle[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid in pairs(PD.alerted) do   -- v4.4.1: session flag, kept only while throttled
        if not PD.spottedAlertThrottle[guid] then PD.alerted[guid] = nil end
    end
    for key, ts in pairs(PD.pvpCombatOutcomeDedup) do
        if not ts or (now - ts) > 10 then
            PD.pvpCombatOutcomeDedup[key] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.targetAlertThrottle) do
        if not ts or (now - ts) > (PD.TARGET_ALERT_COOLDOWN * 10) then
            PD.targetAlertThrottle[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, data in pairs(PD.stealthedEnemies) do
        local lastSeen = data and data.lastSeen or 0
        if not lastSeen or (now - lastSeen) > 180 then
            PD.stealthedEnemies[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, data in pairs(PD.activeAttackers) do
        local lastSeen = data and data.time or 0
        if not lastSeen or (now - lastSeen) > 30 then
            PD.activeAttackers[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.inspectCooldowns) do
        if not ts or (now - ts) > PD.DATA_EXPIRY then
            PD.inspectCooldowns[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.combatLogDiscovery or {}) do
        if not ts or (now - ts) > 900 then
            PD.combatLogDiscovery[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.enemyAlertSoundThrottle or {}) do
        if not ts or (now - ts) > (PD.ENEMY_DETECTED_SOUND_COOLDOWN or 600) * 2 then
            PD.enemyAlertSoundThrottle[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for key, ts in pairs(PD.spellAlertThrottle or {}) do
        if not ts or (now - ts) > 120 then
            PD.spellAlertThrottle[key] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for key, ts in pairs(PD.friendlyUnderAttackThrottle or {}) do
        if not ts or (now - ts) > 120 then
            PD.friendlyUnderAttackThrottle[key] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.rangedAlertThrottle or {}) do
        if not ts or (now - ts) > ((PD.RANGED_ALERT_COOLDOWN or 12) * 8) then
            PD.rangedAlertThrottle[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, ts in pairs(PD.recentResAlertThrottle or {}) do
        if not ts or (now - ts) > 300 then
            PD.recentResAlertThrottle[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for key, ts in pairs(PD.recentKillTargets or {}) do
        if not ts or (now - ts) > ((PD.REZ_ALERT_WINDOW or 900) * 2) then
            PD.recentKillTargets[key] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, data in pairs(PD.enemyAttackingFriendly or {}) do
        local lastSeen = data and data.lastSeen or 0
        if not lastSeen or (now - lastSeen) > 20 then
            PD.enemyAttackingFriendly[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end
    for guid, data in pairs(PD.sessionThreatBoost or {}) do
        local expires = data and data.expires or 0
        if not expires or expires < now then
            PD.sessionThreatBoost[guid] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end

    -- Trim pooled map pins to avoid frame pool growth over long sessions
    if PD.mapPinPool and #PD.mapPinPool > (PD.MAX_MAP_PINS or 150) then
        for i = #PD.mapPinPool, (PD.MAX_MAP_PINS or 150) + 1, -1 do
            PD.mapPinPool[i] = nil
            cleaned.transient = cleaned.transient + 1
        end
    end

    if PD.db.addonUsers then
        for key, info in pairs(PD.db.addonUsers) do
            local lastSeen = info and info.lastSeen or 0
            if not lastSeen or (now - lastSeen) > (7 * 24 * 3600) then
                PD.db.addonUsers[key] = nil
                cleaned.addonUsers = cleaned.addonUsers + 1
            end
        end
    end

    if PD.db.errorLog and #PD.db.errorLog > 50 then
        while #PD.db.errorLog > 50 do
            table.remove(PD.db.errorLog)
            cleaned.errors = cleaned.errors + 1
        end
    end

    -- Log cleanup if anything was removed
    local totalCleaned = cleaned.enemies + cleaned.pvpRecords + cleaned.pvpCombatLedger + cleaned.gearData + cleaned.deathLog +
        cleaned.players + cleaned.names + cleaned.transient + cleaned.addonUsers + cleaned.errors
    if totalCleaned > 0 and PD.debugMode then
        PD.Debug(string.format("Cleanup: enemies=%d players=%d names=%d pvp=%d combat=%d gear=%d deaths=%d transient=%d users=%d errors=%d",
            cleaned.enemies, cleaned.players, cleaned.names, cleaned.pvpRecords, cleaned.pvpCombatLedger, cleaned.gearData, cleaned.deathLog, cleaned.transient, cleaned.addonUsers, cleaned.errors))
    end
end

----------------------------------------------------------------------
-- Performance Stats
----------------------------------------------------------------------
function PD.GetPerformanceStats()
    if not PD.perfStats then return "No stats available" end

    local elapsed = time() - PD.perfStats.lastReset
    local hours = math.floor(elapsed / 3600)
    local minutes = math.floor((elapsed % 3600) / 60)

    local avgScanTime = PD.perfStats.scanCount > 0 and (PD.perfStats.scanTime / PD.perfStats.scanCount) or 0
    local avgHighlightTime = PD.perfStats.highlightUpdates > 0 and (PD.perfStats.highlightTime / PD.perfStats.highlightUpdates) or 0
    local avgInspectTime = PD.perfStats.inspections > 0 and (PD.perfStats.inspectionTime / PD.perfStats.inspections) or 0

    return string.format(
        "Performance Stats (%dh %dm):\n" ..
        "  Scans: %d (avg %.2fms)\n" ..
        "  Highlight Updates: %d (avg %.2fms)\n" ..
        "  Inspections: %d (avg %.2fms)",
        hours, minutes,
        PD.perfStats.scanCount, avgScanTime * 1000,
        PD.perfStats.highlightUpdates, avgHighlightTime * 1000,
        PD.perfStats.inspections, avgInspectTime * 1000
    )
end

function PD.ResetPerformanceStats()
    PD.perfStats = {
        scanCount = 0,
        scanTime = 0,
        highlightUpdates = 0,
        highlightTime = 0,
        inspections = 0,
        inspectionTime = 0,
        lastReset = time()
    }
    PD.Print("Performance stats reset")
end

-- Guaranteed fallback PvP stats printer (used if helper wiring is unavailable)
if not PD.PrintPvPStats then
    function PD.PrintPvPStats(name, guid, context)
        if not name then return end
        local db = PD.db
        local pvp = db and db.pvpRecord
        local norm = nil
        local shortName = name and (string.match(name, "^[^-]+") or name) or nil
        local upperName = name and string.upper(name) or nil
        local upperShort = shortName and string.upper(shortName) or nil
        local lowerName = name and string.lower(name) or nil
        local lowerShort = shortName and string.lower(shortName) or nil
        if guid then
            if PD.NormalizePlayerGUID then
                norm = PD.NormalizePlayerGUID(guid)
            else
                norm = tostring(guid):upper()
            end
        end

        local rec = nil
        if pvp then
            rec = (norm and pvp[norm])
                or (guid and pvp[guid])
                or pvp[name]
                or (shortName and pvp[shortName])
                or (upperName and pvp[upperName])
                or (upperShort and pvp[upperShort])
                or (lowerName and pvp[lowerName])
                or (lowerShort and pvp[lowerShort])
        end

        local kills = rec and (rec.weKilled or 0) or 0
        local deaths = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)) or 0

        local status = "(even)"
        if kills > deaths then
            status = "(winning)"
        elseif deaths > kills then
            status = "(losing)"
        end

        local ctx = context and (" [" .. context .. "]") or ""
        local msg = string.format("PvP Stats%s vs %s: %dk/%dd %s", ctx, name, kills, deaths, status)
        PD.Print(msg)
    end
end

-- Ensure core helpers are always available after all modules are loaded
C_Timer.After(0, function()
    local NS = _G.PlayerDetectorHelpers or _G.PlayerDetector_NS or _G.NS
    if NS then
        if NS.RecordPvPKill then PD.RecordPvPKill = NS.RecordPvPKill end
        if NS.GetPvPStatsString then PD.GetPvPStatsString = NS.GetPvPStatsString end
        if NS.PrintPvPStats then PD.PrintPvPStats = NS.PrintPvPStats end
        if NS.GetPvPRecordKey then PD.GetPvPRecordKey = NS.GetPvPRecordKey end
        if NS.NormalizePlayerGUID then PD.NormalizePlayerGUID = NS.NormalizePlayerGUID end
    end
end)

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Core.lua") end end
