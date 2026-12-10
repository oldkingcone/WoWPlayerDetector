----------------------------------------------------------------------
-- PlayerDetector v4.4.0 - live combat robustness and awareness
--
--  A1  PD.FullResync(reason): re-evaluates EVERY nameplate in the same frame
--      (target change, entering world, combat start/end, revive, zone change)
--      plus a low-rate safety resync that re-draws any missing box.
--  A2  First-frame boxes: NAME_PLATE_UNIT_ADDED draws a plain box at once
--      (PD.LiveFastBox) and retries when unit info isn't ready yet
--      (C_Timer.After + UNIT_NAME_UPDATE / UNIT_FACTION / UNIT_FLAGS).
--      "STEALTH: <name> used <ability>" only on a seen stealth cast or a newly
--      added stealth aura of a real enemy player (v4.5.5); a ghost box for ~2 s
--      where its plate then vanishes. A plate vanishing alone never alerts.
--  A3  Player death -> ghost -> revive: resync everything, keep the 15-min
--      gank encounter, res-camp alert, "enemies near your corpse" banner.
--  A4  Enemy resurrection casts (ENEMY REZ banner, REZZING tag) and enemy
--      revive detection (REVIVED: name - rezzed by X / corpse run).
--  C2  Who's on me (ON YOU tag, "Second attacker!" banner).
--  C8  Ally under attack (Rogue -> Mike banner, DEFENDING tag).
-- All unit reads are secret-safe: a secret value is never compared,
-- truth-tested, used in math or used as a table key.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before LiveCombat.lua!") end

local DEFAULTS = {
    chatLevel = "important",       -- none | important | all   (Utils.lua PD.Chat)
    safetyResync = true,           -- low-rate self-heal of missing boxes
    ghostBoxes = true,             -- fading box where a plate vanished right after a seen stealth cast / aura
    stealthNearbyAlert = true,     -- "STEALTH: X used Vanish" on a seen stealth cast / new stealth aura (v4.5.5)
    corpseWarning = true,          -- "enemies near your corpse" on revive
    resCampAlert = true,           -- killed again soon after reviving
    resCampWindow = 90,            -- seconds
    bannerOnEnemyRez = true,       -- ENEMY REZ banner
    bannerOnEnemyRevive = true,    -- REVIVED banner
    whosOnMeBanner = true,         -- "Second attacker!" banner
    allyAlerts = true,             -- ally under attack
    allyAlertsFriendlyPlates = false, -- also friendly player nameplates (not only party/raid)
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local SAFETY_INTERVAL = 0.75
local RESYNC_MIN_GAP = 0.1         -- v4.4.1: UNIT_TARGET storms -> at most one resync per 0.1 s

-- v4.4.1: unit tokens are built once (no string concatenation in hot paths)
local PLATE, PLATE_TARGET, PARTY, RAID = {}, {}, {}, {}
for i = 1, 40 do PLATE[i] = "nameplate" .. i; PLATE_TARGET[i] = "nameplate" .. i .. "target"; RAID[i] = "raid" .. i end
for i = 1, 4 do PARTY[i] = "party" .. i end
PD.PLATE_TOKENS, PD.PLATE_TARGET_TOKENS = PLATE, PLATE_TARGET
local TARGET_OF = {}
for i = 1, 40 do TARGET_OF[PLATE[i]] = PLATE_TARGET[i] end
local function TargetOf(unit) return TARGET_OF[unit] or (unit .. "target") end
PD.UnitTargetToken = TargetOf
local GHOST_SECONDS = 2.0
local DEAD_RECORD_TTL = 600        -- forget "seen dead" after 10 min
local REZ_LINK_WINDOW = 10         -- a res success within 10 s labels a revive "rezzed by"
local RETRY_DELAYS = { 0, 0.1, 0.25, 0.5, 1.0, 2.0 }

PD.live = PD.live or {}
local L = PD.live
L.units = L.units or {}            -- [plate token] = { x, y, at, class, name, key }
L.retries = L.retries or {}
L.plateGen = L.plateGen or {}
L.dead = L.dead or {}              -- [key] = { at, name, source }
L.rez = L.rez or {}                -- [casterKey] = active res cast
L.rezByUnit = L.rezByUnit or {}    -- [unit] = casterKey
L.lastRezByUnit = L.lastRezByUnit or {}
L.rezDone = L.rezDone or {}        -- [targetKey] = { healer, at }
L.announcedCasts = L.announcedCasts or {}
L.onMeUnits = L.onMeUnits or {}
L.onMeList = L.onMeList or {}
L.onMeCount = L.onMeCount or 0
L.defendUnits = L.defendUnits or {}
L.allyPairs = L.allyPairs or {}
L.allyHealth = L.allyHealth or {}
L.allyDead = L.allyDead or {}
L.player = L.player or { dead = false, ghost = false, revives = 0 }
L.stats = L.stats or { resyncs = 0, healed = 0, fastBoxes = 0, retries = 0, resyncErrors = 0,
    rezCasts = 0, revives = 0, ghosts = 0, stealthAlerts = 0 }

----------------------------------------------------------------------
-- Secret-safe helpers
----------------------------------------------------------------------
local function IsSecret(v) return issecretvalue and issecretvalue(v) and true or false end
local function Usable(v) return v ~= nil and not IsSecret(v) end
local function SB(fn, ...)
    if PD.SafeUnitBool then return (PD.SafeUnitBool(fn, ...)) end
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then return nil end
    return v
end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, ...)
    if not ok then return nil end
    if IsSecret(a) then a = nil end
    if IsSecret(b) then b = nil end
    return a, b
end
local function Now() return GetTime() end
local function Shown(f)
    if not f then return false end
    local ok, v = pcall(f.IsShown, f)
    return ok and Usable(v) and v == true
end
local function Setting(k) return PD.GetSetting and PD.GetSetting(k) end
local function IsPlateToken(u)   -- v4.4.1: table lookup, no pattern match
    return type(u) == "string" and not (issecretvalue and issecretvalue(u)) and TARGET_OF[u] ~= nil
end
PD.LiveIsPlateToken = IsPlateToken
local function Note(unit, msg) if PD.BoxDebugNote then PD.BoxDebugNote(unit, msg) end end

local function ShortName(n)
    if type(n) ~= "string" then return nil end
    return (n:match("^([^%-]+)")) or n
end

local function UnitClassFile(unit)
    local _, cls = SV(UnitClass, unit)
    if type(cls) == "string" then return cls end
    return nil
end

local function ClassColored(text, class)
    local cc = PD.GetClassColor and class and PD.GetClassColor(class) or "|cffffffff"
    return cc .. tostring(text) .. "|r"
end

local classLabelCache = {}   -- v4.4.1: "ROGUE" -> "Rogue", built once per class
local function ClassLabel(class)
    if type(class) ~= "string" then return nil end
    local l = classLabelCache[class]
    if not l then
        l = class:sub(1, 1) .. class:sub(2):lower()
        classLabelCache[class] = l
    end
    return l
end

-- Card key used by Highlight.lua (canonical GUID, else "unit:<token>").
function PD.LiveCardKey(unit)
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    if box and box._cardKey and box._unit == unit then return box._cardKey end
    local g = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
    if g then return (PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(g)) or g end
    return "unit:" .. tostring(unit)
end

-- Identity keys for records that must survive token changes.
local function KeysForIdentity(guid, name)
    local keys = {}
    if Usable(guid) and type(guid) == "string" then
        keys[#keys + 1] = (PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid)) or guid
    end
    if Usable(name) and type(name) == "string" and name ~= "" then
        keys[#keys + 1] = "N:" .. string.upper(ShortName(name))
    end
    return keys
end
local function KeysForUnit(unit)
    return KeysForIdentity(PD.SafeUnitGUID and PD.SafeUnitGUID(unit), PD.SafeUnitName and PD.SafeUnitName(unit))
end
-- v4.4.1: the same two keys as KeysForIdentity, as values (no table) for lookups
local function KeyPair(guid, name)
    local k1, k2
    if Usable(guid) and type(guid) == "string" then
        k1 = (PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(guid)) or guid
    end
    if Usable(name) and type(name) == "string" and name ~= "" then
        k2 = "N:" .. string.upper(ShortName(name))
    end
    return k1, k2
end
PD.LiveKeysForUnit = KeysForUnit

local function DisplayName(unit)
    local n = PD.SafeUnitName and PD.SafeUnitName(unit)
    if n then return n end
    local cls = UnitClassFile(unit)
    return cls and ("Enemy " .. ClassLabel(cls)) or "Enemy player"
end

local function IsHostilePlayer(unit)
    if not SB(UnitExists, unit) then return false end
    if not SB(UnitIsPlayer, unit) then return false end
    return PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit) and true or false
end
PD.LiveIsHostilePlayer = IsHostilePlayer

local function Banner(opts)
    if PD.ShowBanner then pcall(PD.ShowBanner, opts) end
end

----------------------------------------------------------------------
-- Screen position of a plate (UIParent coordinates), or nil
----------------------------------------------------------------------
function PD.LivePlateScreenPos(unit)
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return nil end
    local ok, np = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or not np then return nil end
    local okC, x, y = pcall(np.GetCenter, np)
    if not okC or not Usable(x) or not Usable(y) or type(x) ~= "number" or type(y) ~= "number" then return nil end
    local s = SV(np.GetEffectiveScale, np)
    local ui = SV(UIParent.GetEffectiveScale, UIParent)
    if type(s) ~= "number" or s <= 0 then s = 1 end
    if type(ui) ~= "number" or ui <= 0 then ui = 1 end
    return x * s / ui, y * s / ui
end

local function ScreenSize()
    local w = SV(UIParent.GetWidth, UIParent)
    local h = SV(UIParent.GetHeight, UIParent)
    if type(w) ~= "number" or w <= 0 then w = 1920 end
    if type(h) ~= "number" or h <= 0 then h = 1080 end
    return w, h
end
PD.LiveScreenSize = ScreenSize

local function SampleUnit(unit)
    local u = L.units[unit] or {}
    L.units[unit] = u
    local x, y = PD.LivePlateScreenPos(unit)
    if x then u.x, u.y, u.at = x, y, Now() end
    u.class = UnitClassFile(unit) or u.class
    u.name = (PD.SafeUnitName and PD.SafeUnitName(unit)) or u.name
    u.key = PD.LiveCardKey(unit)
    if x and u.key and PD.cardStack then   -- v4.6.0: last plate position on the card (radar points there on hover)
        local c = PD.cardStack.cards[u.key]
        if c then c.lastPx, c.lastPy = x, y end
    end
    return u
end

----------------------------------------------------------------------
-- A2: first-frame box + retries
----------------------------------------------------------------------
function PD.LiveFastBox(unit)
    if not IsPlateToken(unit) then return false end
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    if Shown(box) and box._unit == unit then return true end
    if not (PD.ShouldHighlightEnemyUnit and PD.ShouldHighlightEnemyUnit(unit)) then return false end
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then return false end   -- v4.7.2
    local ok, np = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or not np then return false end
    L.stats.fastBoxes = L.stats.fastBoxes + 1
    return PD.ShowPlainBox(unit, np, "first frame", true) and true or false
end

-- After the full ShowHighlight: whatever happened, an allowed enemy has a box.
function PD.LiveEnsureBox(unit)
    if not IsPlateToken(unit) then return false end
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    if Shown(box) and box._unit == unit then return true end
    if not (PD.ShouldHighlightEnemyUnit and PD.ShouldHighlightEnemyUnit(unit)) then return false end
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then return false end   -- v4.7.2
    local ok, np = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not ok or not np then return false end
    return PD.ShowPlainBox(unit, np, "fallback after full box failed") and true or false
end

function PD.LiveScheduleRetry(unit, why)
    if not IsPlateToken(unit) then return end
    local r = L.retries[unit] or { n = 0 }
    L.retries[unit] = r
    if r.pending or r.n >= #RETRY_DELAYS then return end
    r.n = r.n + 1
    r.pending = true
    r.why = why
    r.gen = L.plateGen[unit] or 0
    r.unit = unit
    if PD.boxDebug then Note(unit, "retry " .. r.n .. " scheduled (" .. tostring(why) .. ")") end
    -- v4.4.1: one scheduler (the shared driver), a reused record, no closure per retry
    if PD.DriverAfter then
        PD.DriverAfter(RETRY_DELAYS[r.n], PD.LiveRetryFire, r)
    else
        C_Timer.After(RETRY_DELAYS[r.n], function() PD.LiveRetryFire(r) end)
    end
end

function PD.LiveRetryFire(r)
    r.pending = false
    local unit = r.unit
    if L.retries[unit] ~= r or (L.plateGen[unit] or 0) ~= r.gen then return end   -- plate was removed meanwhile
    L.stats.retries = L.stats.retries + 1
    PD.LiveReevaluate(unit, "retry")
end

function PD.LiveReevaluate(unit, why)
    if not SB(UnitExists, unit) then return end
    -- A hidden box in focus-target mode is intentional, not a miss to heal.
    if PD.BoxShouldShow and not PD.BoxShouldShow(unit) then return end
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    if Shown(box) and box._unit == unit then return end
    if PD.boxDebug then Note(unit, "re-evaluate (" .. tostring(why) .. ")") end
    local ok, err = pcall(PD.OnNameplateAdded, unit)
    if not ok then Note(unit, "re-evaluate error: " .. tostring(err)) end
end

----------------------------------------------------------------------
-- Live tags on boxes and cards
----------------------------------------------------------------------
L.tagState = L.tagState or {}      -- [unit] = { key, rez, onMe, ally } last applied (v4.4.1)
function PD.LiveRefreshUnitTags(unit)
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    local key = (box and box._unit == unit and box._cardKey) or PD.LiveCardKey(unit)
    local onMe = L.onMeUnits[unit] and true or false
    local def = L.defendUnits[unit]
    local rezKey = L.rezByUnit[unit]
    local rez = rezKey and L.rez[rezKey]
    local st = L.tagState[unit]
    if not st then st = {}; L.tagState[unit] = st end
    local allyName = def and (def.allyName or "ally") or false
    local isRez = rez and true or false
    local card = key and PD.cardStack and PD.cardStack.cards and PD.cardStack.cards[key] or false
    if st.key == key and st.box == box and st.card == card and st.rez == isRez and st.onMe == onMe and st.ally == allyName
        and (not box or box._liveTagsSet == st.text) then
        return   -- nothing changed: no strings, no card refresh
    end
    st.key, st.box, st.card, st.rez, st.onMe, st.ally = key, box, card, isRez, onMe, allyName
    local parts = {}
    if rez then parts[#parts + 1] = "|cff40ff40REZZING|r" end
    if onMe then parts[#parts + 1] = "|cffff3030ON YOU|r" end
    if def then parts[#parts + 1] = "|cff66ccffDEFENDING " .. tostring(def.allyName or "ally") .. "|r" end
    st.text = table.concat(parts, " ")
    if box and box._unit == unit and PD.BoxSetLiveTags then PD.BoxSetLiveTags(box, st.text); box._liveTagsSet = st.text end
    if PD.CardSetLiveTag and key then
        PD.CardSetLiveTag(key, "REZZING", rez and true or false)
        PD.CardSetLiveTag(key, "ON YOU", onMe)
        PD.CardSetLiveTag(key, "DEFENDING", def and ("|cff66ccffDEFENDING " .. tostring(def.allyName or "ally") .. "|r") or false)
    end
end

----------------------------------------------------------------------
-- A4: enemy "seen dead" records and revive detection
----------------------------------------------------------------------
local function ExpireDead()
    local now = Now()
    for k, r in pairs(L.dead) do
        if now - (r.at or 0) > DEAD_RECORD_TTL then L.dead[k] = nil end
    end
    for k, r in pairs(L.rezDone) do
        if now - (r.at or 0) > 60 then L.rezDone[k] = nil end
    end
end

function PD.LiveMarkDead(guid, name, source, class)
    local keys = KeysForIdentity(guid, name)
    if #keys == 0 then return false end
    local rec = { at = Now(), name = Usable(name) and ShortName(name) or nil, source = source, class = class }
    for _, k in ipairs(keys) do L.dead[k] = rec end
    return true
end

local function MarkUnitDead(unit, source)
    if not IsHostilePlayer(unit) then return false end
    return PD.LiveMarkDead(PD.SafeUnitGUID and PD.SafeUnitGUID(unit), PD.SafeUnitName and PD.SafeUnitName(unit), source, UnitClassFile(unit))
end

-- Called whenever we see a hostile unit: dead -> record, alive + record -> REVIVED.
function PD.LiveCheckLife(unit, source)
    if not IsHostilePlayer(unit) then return nil end
    local dead = SB(UnitIsDeadOrGhost, unit)
    if dead == true then
        MarkUnitDead(unit, source)
        return "dead"
    elseif dead ~= false then
        return nil
    end
    if next(L.dead) == nil then return "alive" end   -- cheap path (UNIT_HEALTH is frequent)
    local k1, k2 = KeyPair(PD.SafeUnitGUID and PD.SafeUnitGUID(unit), PD.SafeUnitName and PD.SafeUnitName(unit))
    local rec = (k1 and L.dead[k1]) or (k2 and L.dead[k2])
    if not rec then return "alive" end
    local keys = KeysForUnit(unit)
    for _, k in ipairs(keys) do L.dead[k] = nil end
    if Now() - (rec.at or 0) > DEAD_RECORD_TTL then return "alive" end
    -- rezzed by whom?
    local how, healer = "corpse run", nil
    for _, k in ipairs(keys) do
        local d = L.rezDone[k]
        if d and Now() - d.at <= REZ_LINK_WINDOW then healer = d.healer break end
    end
    if healer then how = "rezzed by " .. healer end
    if not healer and L.rezDoneAny and Now() - L.rezDoneAny.at <= REZ_LINK_WINDOW then
        how = "rezzed by " .. tostring(L.rezDoneAny.healer) .. " (probably)"
    end
    L.stats.revives = L.stats.revives + 1
    local name = DisplayName(unit)
    L.lastRevive = { name = name, how = how, at = Now(), source = source }
    -- rebuild box + card at once
    if IsPlateToken(unit) then
        pcall(PD.ShowHighlight, unit)
        pcall(PD.LiveEnsureBox, unit)
        local key = PD.LiveCardKey(unit)
        if PD.CardStackTouch then PD.CardStackTouch(key) end
    end
    if Setting("bannerOnEnemyRevive") ~= false then
        Banner({ key = "revived:" .. tostring(keys[1]), cooldown = 10, tag = "REVIVED", sound = "revived",
            text = ClassColored(name, UnitClassFile(unit) or rec.class) .. "  |cffcccccc" .. how .. "|r",
            icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 1, 0.6, 0.1 }, duration = 4 })
    end
    PD.Chat("info", PD.ColorText("Enemy revived:", 1, 0.6, 0.1) .. " " .. name .. " (" .. how .. ")")
    return "revived"
end

----------------------------------------------------------------------
-- A4: enemy resurrection casts
----------------------------------------------------------------------
-- Spell IDs: classic ranks + current IDs (Forever loads Mainline files; the
-- tutorial data in wowsrc lists Resurrection as 2006). Names below are the
-- enUS fallback; localized names for the same IDs are added at load via
-- C_Spell.GetSpellName.
PD.RES_SPELL_IDS = {
    -- Priest: Resurrection
    [2006] = "Resurrection", [2010] = "Resurrection", [10880] = "Resurrection", [10881] = "Resurrection", [20770] = "Resurrection",
    -- Paladin: Redemption
    [7328] = "Redemption", [10322] = "Redemption", [10324] = "Redemption", [20772] = "Redemption", [20773] = "Redemption",
    -- Shaman: Ancestral Spirit
    [2008] = "Ancestral Spirit", [20609] = "Ancestral Spirit", [20610] = "Ancestral Spirit", [20776] = "Ancestral Spirit", [20777] = "Ancestral Spirit",
    -- Druid: Rebirth (battle res) + Revive
    [20484] = "Rebirth", [20739] = "Rebirth", [20742] = "Rebirth", [20747] = "Rebirth", [20748] = "Rebirth", [50769] = "Revive",
    -- Death Knight / Monk / Evoker / mass res
    [61999] = "Raise Ally", [115178] = "Resuscitate", [361227] = "Return", [212036] = "Mass Resurrection",
    [212040] = "Revitalize", [212048] = "Ancestral Vision", [212051] = "Reawaken", [212056] = "Absolution", [361178] = "Mass Return",
}
PD.RES_SPELL_NAMES = {}
for _, n in pairs(PD.RES_SPELL_IDS) do PD.RES_SPELL_NAMES[n:lower()] = n end
do  -- localized names of the same spells (client locale)
    if C_Spell and C_Spell.GetSpellName then
        for id, n in pairs(PD.RES_SPELL_IDS) do
            local okN, loc = pcall(C_Spell.GetSpellName, id)
            if okN and Usable(loc) and type(loc) == "string" and loc ~= "" then PD.RES_SPELL_NAMES[loc:lower()] = loc end
        end
    end
end

local REZ_UNITS = { target = true, focus = true, mouseover = true }

----------------------------------------------------------------------
-- v4.4.3: which ability took an enemy out of view
----------------------------------------------------------------------
-- v4.5.5: a STEALTH alert needs POSITIVE evidence that a real enemy player
-- entered stealth:
--   (a) UNIT_SPELLCAST_SUCCEEDED of a confirmed stealth ability, or
--   (b) a confirmed stealth aura in UNIT_AURA's addedAuras (newly applied).
-- A plate going away never alerts by itself (range, line of sight, death,
-- zoning, mounts, culling ...); it only places the ghost box for an (a)/(b)
-- event of the same unit within CONFIRM_WINDOW. No class / race guessing.
--
-- Spell IDs, all ranks. Verified in wowsrc-forever: Stealth 1784
-- (Blizzard_TutorialWatchers), Vanish 1856 and Shadowmeld 58984
-- (Blizzard_CooldownBroadcaster/TrackedCooldowns). The other IDs are the
-- Classic ranks / aura IDs of the same abilities (not in the Forever data).
-- Feign Death is NOT stealth (the hunter stays visible) and never alerts.
PD.STEALTH_SPELL_IDS = {
    [1784] = "Stealth", [1785] = "Stealth", [1786] = "Stealth", [1787] = "Stealth", [115191] = "Stealth",
    [1856] = "Vanish", [1857] = "Vanish", [11327] = "Vanish", [26889] = "Vanish",
    [5215] = "Prowl", [6783] = "Prowl", [9913] = "Prowl",
    [20580] = "Shadowmeld", [58984] = "Shadowmeld",
    [66] = "Invisibility", [32612] = "Invisibility", [110959] = "Greater Invisibility",
    [199483] = "Camouflage",
}
-- the class an ability needs (the caster's class must match; unknown class -> no alert)
local STEALTH_CLASS = { Stealth = "ROGUE", Vanish = "ROGUE", Prowl = "DRUID", Invisibility = "MAGE",
    ["Greater Invisibility"] = "MAGE", Camouflage = "HUNTER" }
-- the only names matched when a spell ID is not in the table (exact, case-insensitive)
local NAME_ALLOW = { stealth = true, vanish = true, prowl = true, shadowmeld = true }
local CONFIRM_WINDOW = 1.0         -- plate removal this soon after the evidence places the ghost box
local STEALTH_DEBOUNCE = 8         -- one alert per enemy per 8 s
local LOADING_GRACE = 2            -- seconds after a loading screen with no stealth alerts
local stealthNames = {}           -- lower-case name -> canonical (enUS) name
local stealthLoc = {}             -- spell ID -> display name (localized once)
local canonLoc = {}               -- canonical name -> display name
for id, n in pairs(PD.STEALTH_SPELL_IDS) do
    local loc = C_Spell and C_Spell.GetSpellName and SV(C_Spell.GetSpellName, id)
    if type(loc) == "string" and loc ~= "" then stealthLoc[id] = loc; canonLoc[n] = canonLoc[n] or loc end
    if NAME_ALLOW[n:lower()] then
        stealthNames[n:lower()] = n
        if type(loc) == "string" and loc ~= "" then stealthNames[loc:lower()] = n end
    end
end
local otherSpell, otherN = {}, 0  -- spell ID -> false / canonical name, so an ID is classified once

local function StealthName(name)   -- canonical name for an allow-listed name, or nil
    if not Usable(name) or type(name) ~= "string" then return nil end
    if PD.IsPetOnlyStealthName and PD.IsPetOnlyStealthName(name) then return nil end
    return stealthNames[name:lower()]
end
-- display name, spellID, canonical name for a confirmed stealth ability, or nil (secret -> nil)
local function StealthSpell(spellID)
    if not Usable(spellID) or type(spellID) ~= "number" then return nil end
    local n = PD.STEALTH_SPELL_IDS[spellID]
    if n then return stealthLoc[spellID] or n, spellID, n end
    if PD.IsPetStealthSpell and PD.IsPetStealthSpell(spellID) then return nil end
    local c = otherSpell[spellID]
    if c == nil then
        local nm = C_Spell and C_Spell.GetSpellName and SV(C_Spell.GetSpellName, spellID)
        c = StealthName(nm) or false
        if otherN >= 256 then for k in pairs(otherSpell) do otherSpell[k] = nil end otherN = 0 end
        otherSpell[spellID] = c
        otherN = otherN + 1
    end
    if c then return canonLoc[c] or c, spellID, c end
    return nil
end
local SSTATS = PD.stealthSourceStats or { pet = 0, other = 0, petSpell = 0 }
PD.stealthSourceStats = SSTATS
SSTATS.rejected = SSTATS.rejected or 0      -- v4.5.5: evidence refused (class / dead / offline / not visible / loading)
SSTATS.debounced = SSTATS.debounced or 0
local function Classify(unit)
    return PD.ClassifyStealthSource and PD.ClassifyStealthSource(unit) or (SB(UnitIsPlayer, unit) == true and "player" or "other")
end
local function Reject(src)
    if src == "pet" then SSTATS.pet = SSTATS.pet + 1 else SSTATS.other = SSTATS.other + 1 end
end
PD.LiveStealthSpell = StealthSpell

-- eight reused evidence slots (unit token + canonical GUID), read by the plate removal
local stealthSlots = {}
for i = 1, 8 do stealthSlots[i] = { at = -1000 } end
local stealthNext = 1
local function UnitKeyGUID(unit)
    local g = PD.SafeUnitGUID and PD.SafeUnitGUID(unit)
    return g and ((PD.GetCanonicalPlayerGUID and PD.GetCanonicalPlayerGUID(g)) or g) or nil
end
local function FindStealthEvidence(unit, g, now)
    for i = 1, 8 do
        local r = stealthSlots[i]
        if now - r.at <= CONFIRM_WINDOW then
            if g and r.guid then
                if r.guid == g then return r end
            elseif r.unit == unit then
                return r
            end
        end
    end
    return nil
end
-- per-enemy debounce (key -> time of the last alert); entries older than the
-- debounce are dropped when the table reaches 128 keys
local lastAlert, lastAlertN = {}, 0
local function Debounced(k, now)
    local t = lastAlert[k]
    if t and now - t < STEALTH_DEBOUNCE then return true end
    if not t then
        if lastAlertN >= 128 then
            lastAlertN = 0
            for kk, tt in pairs(lastAlert) do
                if now - tt >= STEALTH_DEBOUNCE then lastAlert[kk] = nil else lastAlertN = lastAlertN + 1 end
            end
        end
        lastAlertN = lastAlertN + 1
    end
    lastAlert[k] = now
    return false
end
local function Loading()
    return L.loading == true or Now() < (L.loadingUntil or 0)
end
PD.LiveStealthLoading = Loading
local function SpellIcon(id)
    if type(id) ~= "number" or not (C_Spell and C_Spell.GetSpellTexture) then return nil end
    local icon = SV(C_Spell.GetSpellTexture, id)
    if type(icon) == "number" or type(icon) == "string" then return icon end
    return nil
end
local STEALTH_COLOR = { 0.75, 0.35, 1 }

-- One piece of evidence (how = "cast" | "aura"). Returns true when an alert was raised.
local function StealthEvidence(unit, spell, id, canon, how)
    if Loading() then SSTATS.rejected = SSTATS.rejected + 1; return false end
    local src = Classify(unit)
    if src ~= "player" then Reject(src); return false end
    if not IsHostilePlayer(unit) then return false end
    local class = UnitClassFile(unit)
    local need = STEALTH_CLASS[canon]
    if need and class ~= need then SSTATS.rejected = SSTATS.rejected + 1; return false end
    -- SV: the raw answer (secret / missing -> nil, which does not block)
    if SV(UnitIsDeadOrGhost, unit) == true or SV(UnitIsConnected, unit) == false or SV(UnitIsVisible, unit) == false then
        SSTATS.rejected = SSTATS.rejected + 1; return false
    end
    local now = Now()
    local g = UnitKeyGUID(unit)
    -- remember it for the plate removal (ghost box placement)
    local slot
    for i = 1, 8 do
        local r = stealthSlots[i]
        if (g and r.guid == g) or (not g and r.unit == unit) then slot = r break end
    end
    if not slot then slot = stealthSlots[stealthNext]; stealthNext = stealthNext % 8 + 1 end
    slot.unit, slot.guid, slot.spell, slot.spellID, slot.at = unit, g, spell, id, now
    if PD.StealthRadarNote then   -- v4.7.0: stealther bearing on the radar (own setting)
        pcall(PD.StealthRadarNote, unit, PD.SafeUnitName and PD.SafeUnitName(unit), class, spell, how)
    end
    if Setting("stealthNearbyAlert") == false then return false end
    if CheckInteractDistance and not (InCombatLockdown and InCombatLockdown()) then
        if SB(CheckInteractDistance, unit, 4) == false then return false end   -- not within 28 yd
    end
    local name = PD.SafeUnitName and PD.SafeUnitName(unit)
    local dk = g or (Usable(name) and type(name) == "string" and name) or unit
    if Debounced(dk, now) then SSTATS.debounced = SSTATS.debounced + 1; return false end
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    local key = (box and box._unit == unit and box._cardKey) or (L.units[unit] and L.units[unit].key)
    local who = name or ("Enemy " .. (ClassLabel(class) or "player"))
    L.stats.stealthAlerts = L.stats.stealthAlerts + 1
    local la = L.lastStealthAlert or {}
    la.name, la.class, la.spell, la.spellID, la.likely, la.how, la.at = name, class, spell, id, false, how, now
    L.lastStealthAlert = la
    Banner({ key = "stealth:" .. tostring(dk), cooldown = STEALTH_DEBOUNCE, tag = "STEALTH", sound = "stealth",
        text = ClassColored(who, class) .. " used " .. spell,
        icon = SpellIcon(id) or (PD.BANNER_ICONS and PD.BANNER_ICONS.alert), color = STEALTH_COLOR, duration = 4 })
    if key and PD.CardSetLiveTag then pcall(PD.CardSetLiveTag, key, "STEALTH", "|cffcc66ffused " .. spell .. "|r") end
    PD.Chat("info", "Stealth: " .. who .. " used " .. spell)
    return true
end

-- (a) a cast. Returns true when the cast counted as evidence (alert or debounced).
function PD.LiveNoteStealthCast(unit, spellID)   -- caller checks the token (RezUnitOK)
    local spell, id, canon = StealthSpell(spellID)
    if not spell then
        if PD.IsPetStealthSpell and PD.IsPetStealthSpell(spellID) then SSTATS.petSpell = SSTATS.petSpell + 1 end
        return false
    end
    local d0 = SSTATS.debounced
    return StealthEvidence(unit, spell, id, canon, "cast") or SSTATS.debounced > d0
end
-- (b) newly added auras (UNIT_AURA updateInfo.addedAuras; a full update carries
-- no "new" information and never alerts). Reads only the client's tables.
function PD.LiveOnUnitAura(unit, info)
    if type(info) ~= "table" or IsSecret(info) then return false end
    local added = info.addedAuras
    if type(added) ~= "table" or IsSecret(added) then return false end
    for i = 1, #added do
        local a = added[i]
        if type(a) == "table" and not IsSecret(a) then
            local help = a.isHelpful
            if Usable(help) and help == true then
                local sid = a.spellId
                if PD.IsPetStealthSpell and PD.IsPetStealthSpell(sid) then
                    SSTATS.petSpell = SSTATS.petSpell + 1
                else
                    local spell, id, canon = StealthSpell(sid)
                    if not spell then
                        canon = StealthName(a.name)
                        spell = canon and (canonLoc[canon] or canon)
                    end
                    if spell then
                        -- a stealth aura applied by the unit's pet is not the owner's stealth
                        local su = a.sourceUnit
                        if Usable(su) and type(su) == "string" and SB(UnitIsUnit, su, unit) == false and Classify(su) == "pet" then
                            SSTATS.petSpell = SSTATS.petSpell + 1
                        else
                            return StealthEvidence(unit, spell, id, canon, "aura")
                        end
                    end
                end
            end
        end
    end
    return false
end
local function RezUnitOK(unit)
    return type(unit) == "string" and (IsPlateToken(unit) or REZ_UNITS[unit])
end

-- Returns the display name of a res spell, or nil.
function PD.LiveResSpellName(spellID, castName)
    if Usable(spellID) and type(spellID) == "number" and PD.RES_SPELL_IDS[spellID] then
        local loc = C_Spell and C_Spell.GetSpellName and SV(C_Spell.GetSpellName, spellID)
        return (type(loc) == "string" and loc ~= "" and loc) or PD.RES_SPELL_IDS[spellID]
    end
    local n = Usable(castName) and type(castName) == "string" and castName or nil
    if not n and Usable(spellID) and type(spellID) == "number" and C_Spell and C_Spell.GetSpellName then
        n = SV(C_Spell.GetSpellName, spellID)
    end
    if type(n) == "string" and PD.RES_SPELL_NAMES[n:lower()] then return n end
    return nil
end

function PD.LiveOnRezStart(unit, castGUID, spellID, castName)
    if not RezUnitOK(unit) or not IsHostilePlayer(unit) then return false end
    local spell = PD.LiveResSpellName(spellID, castName)
    if not spell then return false end
    local casterKey = PD.LiveCardKey(unit)
    local healer = DisplayName(unit)
    local tgt = unit .. "target"
    local targetName = SB(UnitExists, tgt) and (PD.SafeUnitName and PD.SafeUnitName(tgt)) or nil
    local targetKeys = targetName and KeysForIdentity(PD.SafeUnitGUID and PD.SafeUnitGUID(tgt), targetName) or {}
    local castKey = (Usable(castGUID) and type(castGUID) == "string" and castGUID) or (tostring(casterKey) .. ":" .. spell)
    local rez = { unit = unit, spell = spell, castKey = castKey, healer = healer, healerClass = UnitClassFile(unit),
        targetName = targetName, targetKeys = targetKeys, startedAt = Now() }
    L.rez[casterKey] = rez
    L.rezByUnit[unit] = casterKey
    L.lastRezByUnit[unit] = rez
    PD.LiveRefreshUnitTags(unit)
    if not L.announcedCasts[castKey] then
        L.announcedCasts[castKey] = Now()
        L.stats.rezCasts = L.stats.rezCasts + 1
        L.lastRezBanner = { healer = healer, spell = spell, target = targetName, at = Now() }
        if Setting("bannerOnEnemyRez") ~= false then
            Banner({ key = "rez:" .. castKey, cooldown = 4, tag = "ENEMY REZ", sound = "rez",
                text = ClassColored(healer, rez.healerClass) .. " casting " .. spell .. (targetName and (" on " .. targetName) or ""),
                icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 0.3, 1, 0.3 }, duration = 4 })
        end
        PD.Chat("info", PD.ColorText("Enemy rez:", 0.3, 1, 0.3) .. " " .. healer .. " casting " .. spell .. (targetName and (" on " .. targetName) or ""))
    end
    return true
end

function PD.LiveOnRezEnd(unit, castGUID, spellID, succeeded)
    local casterKey = L.rezByUnit[unit]
    local rez = (casterKey and L.rez[casterKey]) or L.lastRezByUnit[unit]
    if succeeded then
        local isRes = rez or PD.LiveResSpellName(spellID, nil)
        if isRes and rez then
            local rec = { healer = rez.healer, at = Now() }
            if rez.targetKeys and #rez.targetKeys > 0 then
                for _, k in ipairs(rez.targetKeys) do L.rezDone[k] = rec end
            else
                L.rezDoneAny = rec
            end
        end
    end
    if casterKey then
        L.rez[casterKey] = nil
        L.rezByUnit[unit] = nil
        PD.LiveRefreshUnitTags(unit)
    end
end

-- Poll a unit's current cast (plate just appeared, target changed).
function PD.LivePollCast(unit)
    if not RezUnitOK(unit) or not SB(UnitExists, unit) then return false end
    if UnitCastingInfo then
        local ok, name, _, _, _, _, _, castID, _, spellID = pcall(UnitCastingInfo, unit)
        if ok and Usable(name) and name then return PD.LiveOnRezStart(unit, castID, spellID, name) end
    end
    if UnitChannelInfo then
        local ok, name, _, _, _, _, _, _, spellID = pcall(UnitChannelInfo, unit)
        if ok and Usable(name) and name then return PD.LiveOnRezStart(unit, nil, spellID, name) end
    end
    return false
end

----------------------------------------------------------------------
-- C2 + C8: who's on me / ally under attack (recomputed per resync)
----------------------------------------------------------------------
local allyScratch = {}
local function AllyTokens(into)
    local list = into or {}
    for i = #list, 1, -1 do list[i] = nil end
    local inRaid = IsInRaid and SB(IsInRaid)
    if inRaid then
        local n = (GetNumGroupMembers and SV(GetNumGroupMembers)) or 0
        for i = 1, math.min(40, tonumber(n) or 0) do list[#list + 1] = RAID[i] end
    else
        local n = (GetNumSubgroupMembers and SV(GetNumSubgroupMembers)) or 0
        for i = 1, math.min(4, tonumber(n) or 0) do list[#list + 1] = PARTY[i] end
    end
    return list
end
PD.LiveAllyTokens = AllyTokens

local function SameUnit(a, b)
    local s = SB(UnitIsUnit, a, b)
    if s ~= nil then return s and true or false end
    local ga = PD.SafeUnitGUID and PD.SafeUnitGUID(a)
    local gb = PD.SafeUnitGUID and PD.SafeUnitGUID(b)
    return (ga and gb and ga == gb) and true or false
end

local function FindAllyTarget(unit, allies)
    local tgt = TargetOf(unit)
    if not SB(UnitExists, tgt) then return nil end
    if SameUnit(tgt, "player") then return nil end
    for _, a in ipairs(allies) do
        if SB(UnitExists, a) and SameUnit(tgt, a) then return a end
    end
    return nil
end

local function AllyHit(a)
    local h = L.allyHealth[a]
    return h and h.hitAt and (Now() - h.hitAt) <= 3
end

-- v4.4.1: FullResync fills the "next" buffers, ApplyThreats swaps them in; records are reused per
-- plate token and the scratch tables are wiped, so a resync with nothing new allocates nothing.
L.onMeNext = L.onMeNext or {}
L.defendNext = L.defendNext or {}
L.onMeRec = L.onMeRec or {}
L.defRec = L.defRec or {}
L.perAlly = L.perAlly or {}
L.allyMulti = L.allyMulti or {}
local touchedScratch = {}
local NO_ENTRIES = {}
local function Wipe(t) for k in pairs(t) do t[k] = nil end return t end
local function ByName(a, b) return tostring(a.name) < tostring(b.name) end

local function ApplyThreats(onMe, defending)
    -- who's on me
    local prevUnits = L.onMeUnits
    local list = L.onMeList
    for i = #list, 1, -1 do list[i] = nil end
    local count = 0
    for _, info in pairs(onMe) do count = count + 1; list[count] = info end
    if count > 1 then table.sort(list, ByName) end
    local prevCount = L.onMeCount or 0
    L.onMeUnits, L.onMeCount = onMe, count
    L.onMeNext = prevUnits
    if count > prevCount and count >= 2 and Setting("whosOnMeBanner") ~= false then
        local words = { [2] = "SECOND ATTACKER!", [3] = "THIRD ATTACKER!" }
        local names = {}
        for _, i in ipairs(list) do names[#names + 1] = ClassColored(i.name, i.class) end
        Banner({ key = "onme:" .. count, cooldown = 6, tag = words[count] or (count .. " ATTACKERS!"), sound = "onyou",
            text = count .. " enemies on you: " .. table.concat(names, ", "),
            icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 1, 0.15, 0.15 }, duration = 4 })
        L.lastOnMeBanner = { count = count, at = Now() }
    end
    -- ally under attack
    local prevDef = L.defendUnits
    L.defendUnits = defending
    L.defendNext = prevDef
    local perAlly = L.perAlly
    for _, arr in pairs(perAlly) do for i = #arr, 1, -1 do arr[i] = nil end end
    local now = Now()
    for unit, d in pairs(defending) do
        local arr = perAlly[d.ally]
        if not arr then arr = {}; perAlly[d.ally] = arr end
        arr[#arr + 1] = d
        if d._pkAlly ~= d.allyName or d._pkEnemy ~= d.enemyKey then
            d._pkAlly, d._pkEnemy = d.allyName, d.enemyKey
            d.pairKey = tostring(d.allyName) .. ">" .. tostring(d.enemyKey)
        end
        local pairKey = d.pairKey
        if not L.allyPairs[pairKey] and Setting("allyAlerts") ~= false then
            L.allyPairs[pairKey] = now
            Banner({ key = "ally:" .. pairKey, cooldown = 15, tag = "ALLY ATTACKED", sound = "ally",
                text = ClassColored(d.enemyName, d.enemyClass) .. " |cffffffff->|r " .. ClassColored(d.allyName, d.allyClass)
                    .. (AllyHit(d.ally) and "  |cffff6060(taking damage)|r" or ""),
                icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = PD.GetColor and PD.GetColor("ally") or { 0.4, 0.8, 1 }, duration = 4 })
            L.lastAllyBanner = { enemy = d.enemyName, ally = d.allyName, at = now }
            PD.Chat("info", "Ally under attack: " .. tostring(d.enemyName) .. " -> " .. tostring(d.allyName))
        end
    end
    for k, at in pairs(L.allyPairs) do if now - at > 30 then L.allyPairs[k] = nil end end
    for a, ds in pairs(perAlly) do
        local n = #ds
        if n >= 2 and n > (L.allyMulti[a] or 0) and Setting("allyAlerts") ~= false then
            Banner({ key = "allymulti:" .. tostring(ds[1].allyName) .. n, cooldown = 10, sound = "ally", tag = n .. " ON " .. string.upper(tostring(ds[1].allyName)),
                text = n .. " enemies attacking " .. ClassColored(ds[1].allyName, ds[1].allyClass) .. (AllyHit(a) and "  |cffff6060(taking damage)|r" or ""),
                icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 0.3, 0.6, 1 }, duration = 4 })
        end
        if n > 0 then L.allyMulti[a] = n else L.allyMulti[a] = nil end
    end
    for a in pairs(L.allyMulti) do if #(perAlly[a] or NO_ENTRIES) == 0 then L.allyMulti[a] = nil end end
    L.allyTargets = perAlly
    -- tag refresh for every unit whose state may have changed
    local touched = touchedScratch
    for u in pairs(prevUnits) do touched[u] = true end
    for u in pairs(onMe) do touched[u] = true end
    for u in pairs(prevDef) do touched[u] = true end
    for u in pairs(defending) do touched[u] = true end
    for u in pairs(touched) do
        touched[u] = nil
        pcall(PD.LiveRefreshUnitTags, u)
    end
end

----------------------------------------------------------------------
-- A1: full resync
----------------------------------------------------------------------
local resyncSeen, resyncGen = {}, 0
local allyList, orphanScratch = {}, {}
local RS = { reason = "manual", healed = 0, enemies = 0, plates = 0, onMe = nil, defending = nil }

local function ResyncPlate(unit)
    if not SB(UnitExists, unit) then return end
    resyncSeen[unit] = resyncGen
    RS.plates = RS.plates + 1
    if not IsHostilePlayer(unit) then return end
    RS.enemies = RS.enemies + 1
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    local shown = Shown(box) and box._unit == unit
    -- v4.7.2: a shown box that is no longer allowed (target-only mode) must go away now
    local allowBox = not (PD.BoxShouldShow and not PD.BoxShouldShow(unit))
    if shown and not allowBox then
        if PD.HideBoxKeepCard then pcall(PD.HideBoxKeepCard, unit) end
        shown = false
    end
    if not shown then
        if allowBox and PD.ShouldHighlightEnemyUnit and PD.ShouldHighlightEnemyUnit(unit) then
            Note(unit, "resync (" .. tostring(RS.reason) .. "): box missing -> drawn again")
            PD.LiveFastBox(unit)
            pcall(PD.ShowHighlight, unit)
            PD.LiveEnsureBox(unit)
            local nb = PD.boxByUnit and PD.boxByUnit[unit]
            if Shown(nb) then RS.healed = RS.healed + 1 end
        elseif not allowBox then
            -- keep the card; do not treat this as a missing box
            local key = (box and box._cardKey) or (PD.LiveCardKey and PD.LiveCardKey(unit))
            if key and PD.CardStackTouch then PD.CardStackTouch(key) end
        end
    else
        if PD.ApplyBoxEmphasisForUnit then PD.ApplyBoxEmphasisForUnit(unit) end
        if box._cardKey and PD.CardStackTouch then PD.CardStackTouch(box._cardKey) end
    end
    local u = SampleUnit(unit)
    PD.LiveCheckLife(unit, "resync")
    local tgt = TargetOf(unit)
    if SB(UnitExists, tgt) and SameUnit(tgt, "player") then
        local r = L.onMeRec[unit]
        if not r then r = {}; L.onMeRec[unit] = r end
        r.unit, r.name, r.class, r.key = unit, DisplayName(unit), u.class, u.key
        RS.onMe[unit] = r
    end
    if #allyList > 0 then
        local a = FindAllyTarget(unit, allyList)
        if a then
            local d = L.defRec[unit]
            if not d then d = {}; L.defRec[unit] = d end
            d.ally = a
            d.allyName = (PD.SafeUnitName and PD.SafeUnitName(a)) or a
            d.allyClass = UnitClassFile(a)
            d.enemyName, d.enemyClass, d.enemyKey = DisplayName(unit), u.class, u.key
            RS.defending[unit] = d
        end
    end
end

function PD.FullResync(reason)
    reason = reason or "manual"
    L.stats.resyncs = L.stats.resyncs + 1
    local lr = L.lastResync
    if not lr then lr = {}; L.lastResync = lr end
    lr.at, lr.reason = Now(), reason
    ExpireDead()
    if PD.IsInExcludedZone and PD.IsInExcludedZone() then return 0, 0 end
    resyncGen = resyncGen + 1
    RS.reason, RS.healed, RS.enemies, RS.plates = reason, 0, 0, 0
    local onMe, defending = Wipe(L.onMeNext), Wipe(L.defendNext)
    if onMe == L.onMeUnits then onMe = {} end            -- never fill the live table in place
    if defending == L.defendUnits then defending = {} end
    RS.onMe, RS.defending = onMe, defending
    AllyTokens(allyList)
    if Setting("allyAlertsFriendlyPlates") then
        for i = 1, 40 do
            local u = PLATE[i]
            if SB(UnitExists, u) and SB(UnitIsPlayer, u) and PD.IsFriendlyPlayer and PD.IsFriendlyPlayer(u)
                and not SameUnit(u, "player") then allyList[#allyList + 1] = u end
        end
    end
    for i = 1, 40 do
        local unit = PLATE[i]
        local ok, err = pcall(ResyncPlate, unit)
        if not ok then
            L.stats.resyncErrors = L.stats.resyncErrors + 1
            Note(unit, "resync error: " .. tostring(err))
        end
    end
    -- the client hands out nameplate1..40; the count of existing tokens is the plate count
    -- (C_NamePlate.GetNamePlates() would build a new table on every resync)
    L.lastPlateCount = RS.plates
    L.plateCount = RS.plates
    local set = L.plateSet
    for i = 1, 40 do
        local unit = PLATE[i]
        if resyncSeen[unit] == resyncGen then set[unit] = true else set[unit] = nil end
        if PD.PlateHeal then PD.PlateHeal(unit, resyncSeen[unit] == resyncGen) end   -- v4.7.0: heal the live plate set
    end
    -- orphans: boxes whose plate token is gone
    for unit in pairs(PD.boxByUnit or NO_ENTRIES) do
        if resyncSeen[unit] ~= resyncGen then orphanScratch[#orphanScratch + 1] = unit end
    end
    for i = #orphanScratch, 1, -1 do pcall(PD.HideHighlight, orphanScratch[i]); orphanScratch[i] = nil end
    for unit in pairs(L.units) do if resyncSeen[unit] ~= resyncGen then L.units[unit] = nil end end
    -- the target token itself (revive / rez poll even without a plate)
    if SB(UnitExists, "target") then pcall(PD.LiveCheckLife, "target", "target") end
    ApplyThreats(onMe, defending)
    L.stats.healed = L.stats.healed + RS.healed
    L.lastEnemyCount = RS.enemies
    if PD.RadarRefresh then pcall(PD.RadarRefresh) end
    if PD.TargetCardUpdate and reason == "target changed" then pcall(PD.TargetCardUpdate) end
    return RS.healed, RS.enemies
end

-- Coalesce bursts into one resync on the next frame (pooled driver one-shot, no closure).
-- UNIT_TARGET storms additionally keep RESYNC_MIN_GAP between their resyncs.
local function ResyncFire(reason)
    L.pendingResync = false
    if reason == "unit target" then L.lastTargetResyncAt = Now() end
    PD.FullResync(reason)
end
function PD.LiveRequestResync(reason)
    if L.pendingResync then return end
    L.pendingResync = true
    local wait = 0
    if reason == "unit target" and L.lastTargetResyncAt then
        local dt = Now() - L.lastTargetResyncAt
        if dt < RESYNC_MIN_GAP then wait = RESYNC_MIN_GAP - dt end
    end
    if PD.DriverAfter then
        PD.DriverAfter(wait, ResyncFire, reason)
    else
        C_Timer.After(wait, function() ResyncFire(reason) end)
    end
end

----------------------------------------------------------------------
-- Plate added / removed (called from Core.lua's handler)
----------------------------------------------------------------------
L.plateSet = L.plateSet or {}      -- [token] = true while the client has that plate (v4.4.1)
L.plateCount = L.plateCount or 0
function PD.LiveOnPlateAdded(unit)
    if not IsPlateToken(unit) then return end
    if not L.plateSet[unit] then L.plateSet[unit] = true; L.plateCount = (L.plateCount or 0) + 1 end
    SampleUnit(unit)
    if IsHostilePlayer(unit) then
        PD.LiveCheckLife(unit, "plate added")
        PD.LivePollCast(unit)
        if SB(UnitExists, TargetOf(unit)) and SameUnit(TargetOf(unit), "player") then PD.LiveRequestResync("plate added on me") end
    end
    if PD.DriverWake then PD.DriverWake() end   -- v4.4.1: scan / safety / radar jobs resume
end

local ghostPool = {}
function PD.LiveGhostBox(x, y, w, h)
    if not (x and y) then return nil end
    local f
    for _, g in ipairs(ghostPool) do if not g._active then f = g break end end
    if not f then
        f = PD.CreateOverlayFrame(PD.GetHighlightLayer())
        f:SetFrameStrata("BACKGROUND")
        f:SetFrameLevel(9)
        f._borders = {}
        local specs = {
            { "TOPLEFT", "TOPRIGHT", nil, 2 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 2 },
            { "TOPLEFT", "BOTTOMLEFT", 2, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 2, nil },
        }
        for i, sp in ipairs(specs) do
            local t = f:CreateTexture(nil, "ARTWORK")
            t:SetColorTexture(0.75, 0.35, 1, 1)
            t:SetPoint(sp[1], f, sp[1], 0, 0)
            t:SetPoint(sp[2], f, sp[2], 0, 0)
            if sp[3] then t:SetWidth(sp[3]) end
            if sp[4] then t:SetHeight(sp[4]) end
            f._borders[i] = t
        end
        f._label = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f._label:SetPoint("BOTTOM", f, "TOP", 0, 2)
        f._label:SetText("last seen")
        ghostPool[#ghostPool + 1] = f
    end
    f._active = true
    f:ClearAllPoints()
    f:SetPoint("TOP", UIParent, "BOTTOMLEFT", x, y - 20)
    f:SetSize(w or 60, h or 90)
    f:SetAlpha(0.9)
    f:Show()
    L.stats.ghosts = L.stats.ghosts + 1
    f._ghostStarted = Now()
    -- v4.4.1: one shared driver job fades every active ghost (no ticker + closure per ghost)
    if PD.DriverEvery then
        if not L.ghostJob then L.ghostJob = PD.DriverEvery("ghost boxes", 0.1, PD.LiveGhostTick, nil) else L.ghostJob:Resume() end
    else
        C_Timer.After(GHOST_SECONDS, function() f:Hide(); f._active = false end)
    end
    return f
end

function PD.LiveGhostTick()
    local now, any = Now(), false
    for i = 1, #ghostPool do
        local g = ghostPool[i]
        if g._active then
            local t = now - (g._ghostStarted or now)
            if t >= GHOST_SECONDS then
                g:Hide(); g._active = false
            else
                g:SetAlpha(0.9 * (1 - t / GHOST_SECONDS))
                any = true
            end
        end
    end
    if not any then return PD.DRIVER_SLEEP end
end
PD.liveGhostPool = ghostPool

function PD.LiveOnPlateRemoved(unit)
    if not IsPlateToken(unit) then return end
    if L.plateSet[unit] then L.plateSet[unit] = nil; L.plateCount = math.max(0, (L.plateCount or 1) - 1) end
    L.plateGen[unit] = (L.plateGen[unit] or 0) + 1
    L.retries[unit] = nil
    local box = PD.boxByUnit and PD.boxByUnit[unit]
    local hadBox = Shown(box) and box._unit == unit
    local u = L.units[unit] or {}
    local x, y = PD.LivePlateScreenPos(unit)
    if not x then x, y = u.x, u.y end
    local class = UnitClassFile(unit) or u.class
    local name = (PD.SafeUnitName and PD.SafeUnitName(unit)) or u.name
    local key = (box and box._cardKey) or u.key
    local dead = SB(UnitIsDeadOrGhost, unit)
    if dead == true then MarkUnitDead(unit, "plate removed dead") end
    if dead == true and PD.GankSpotOnAllyDeath and not hadBox then pcall(PD.GankSpotOnAllyDeath, unit, name) end   -- v4.7.0: friendly plate died
    -- v4.5.5: a plate going away is never evidence by itself. It only places the
    -- ghost box for a stealth cast / aura of this unit seen within CONFIRM_WINDOW.
    local ev
    if dead ~= true then
        ev = FindStealthEvidence(unit, UnitKeyGUID(unit), Now())
        if ev then ev.at = -1000 end   -- used once
    end
    -- clear live state for this token
    L.units[unit] = nil
    if L.onMeUnits[unit] or L.defendUnits[unit] or L.rezByUnit[unit] then
        L.onMeUnits[unit] = nil
        L.defendUnits[unit] = nil
        local ck = L.rezByUnit[unit]
        if ck then L.rez[ck] = nil; L.rezByUnit[unit] = nil end
        local n = 0
        local list = L.onMeList
        for i = #list, 1, -1 do list[i] = nil end
        for _, i in pairs(L.onMeUnits) do n = n + 1; list[n] = i end
        L.onMeCount = n
    end
    if L.tagState then L.tagState[unit] = nil end   -- v4.4.1: no references kept for a gone plate
    if dead == true then return end
    local W, H = ScreenSize()
    local nearEdge = x and (x < W * 0.12 or x > W * 0.88 or y < H * 0.12 or y > H * 0.88)
    if x and nearEdge then
        -- left the screen at its edge (not a stealth claim): direction hint only
        if hadBox and PD.RadarEdgeArrow and Setting("offscreenArrows") ~= false then pcall(PD.RadarEdgeArrow, x, y, class, name) end
        return
    end
    -- vanished mid-screen right after a confirmed stealth cast / aura: ghost box there
    if ev and x and Setting("ghostBoxes") ~= false then
        local okW, bw, okH, bh
        if box and box._unit == unit then
            okW, bw = pcall(box.GetWidth, box)
            okH, bh = pcall(box.GetHeight, box)
        end
        local g = PD.LiveGhostBox(x, y, (okW and Usable(bw)) and bw or nil, (okH and Usable(bh)) and bh or nil)
        if g and g._label then g._label:SetText(ev.spell) end
    end
end

----------------------------------------------------------------------
-- A3: player death / ghost / revive
----------------------------------------------------------------------
local function EnsureScanTicker()
    if PD.IsInExcludedZone and PD.IsInExcludedZone() then return end
    if PD.StartScanTicker then PD.StartScanTicker() end
end

function PD.LiveOnPlayerDead()
    local P = L.player
    local now = Now()
    P.dead, P.ghost = true, false
    P.diedAt = now
    P.onMeAtDeath = L.onMeCount or 0
    local sinceRevive = P.revivedAt and (now - P.revivedAt) or nil
    local prevKiller = P.lastKiller
    if sinceRevive and sinceRevive <= (tonumber(Setting("resCampWindow")) or 90) and Setting("resCampAlert") ~= false then
        -- the killer is known a moment later (death recap retries)
        C_Timer.After(1.5, function()
            local d = PD.attribution and PD.attribution.lastDeath
            local killer = d and d.killer
            local recorded = killer and PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(nil, killer)
            local same = killer and prevKiller and killer == prevKiller
            if killer or P.onMeAtDeath > 0 then
                if killer and not (same or recorded or P.onMeAtDeath > 0) then return end
                local secs = math.floor(sinceRevive + 0.5)
                local who = killer and (" by " .. killer .. (same and " again" or "")) or ""
                L.lastResCamp = { killer = killer, secs = secs, at = Now() }
                Banner({ key = "rescamp", cooldown = 20, tag = "RES-CAMPED", sound = "rescamp",
                    text = "Killed" .. who .. " " .. secs .. "s after reviving",
                    icon = PD.BANNER_ICONS and PD.BANNER_ICONS.camp, color = { 1, 0.1, 0.1 }, duration = 5 })
                PD.ChatImportant(PD.ColorText("RES-CAMPED", 1, 0.1, 0.1) .. ": killed" .. who .. " " .. secs .. "s after reviving.")
            end
        end)
    end
    C_Timer.After(2, function()
        local d = PD.attribution and PD.attribution.lastDeath
        if d and d.killer then P.lastKiller = d.killer end
    end)
end

function PD.LiveOnRevive(how)
    local P = L.player
    local wasDown = P.dead or P.ghost
    P.dead, P.ghost = false, false
    P.revivedAt = Now()
    P.revives = (P.revives or 0) + 1
    P.lastReviveHow = how
    -- 15-minute gank encounter: a revive inside the window continues it
    local G = PD.gank
    if G then
        if G.current then G.current.lastUnsafeAt = Now() end
        G.preTargets = {}
    end
    EnsureScanTicker()
    PD.FullResync("revive (" .. tostring(how) .. ")")
    if PD.DriverAfter then
        PD.DriverAfter(0.5, PD.FullResync, "revive +0.5s")
        PD.DriverAfter(2, PD.FullResync, "revive +2s")
    else
        C_Timer.After(0.5, function() PD.FullResync("revive +0.5s") end)
        C_Timer.After(2, function() PD.FullResync("revive +2s") end)
    end
    if PD.DriverWake then PD.DriverWake() end
    if PD.CardStackRender then pcall(PD.CardStackRender) end
    if PD.TargetCardUpdate then pcall(PD.TargetCardUpdate) end
    if wasDown and Setting("corpseWarning") ~= false then
        local names, gankers = {}, 0
        for i = 1, 40 do
            local u = "nameplate" .. i
            if IsHostilePlayer(u) and SB(UnitIsDeadOrGhost, u) ~= true then
                local n = DisplayName(u)
                local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(
                    PD.SafeUnitGUID and PD.SafeUnitGUID(u), PD.SafeUnitName and PD.SafeUnitName(u))
                local ganker = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (rec.killedUs or 0)) > 0
                if ganker then gankers = gankers + 1 end
                names[#names + 1] = ClassColored(n, UnitClassFile(u)) .. (ganker and "|cffff4040*|r" or "")
            end
        end
        if #names > 0 then
            L.lastCorpseWarning = { count = #names, gankers = gankers, at = Now() }
            Banner({ key = "corpse", cooldown = 10, tag = "ENEMIES NEAR YOUR CORPSE",
                text = #names .. ": " .. table.concat(names, ", ", 1, math.min(#names, 4)) .. (#names > 4 and " ..." or ""),
                icon = PD.BANNER_ICONS and PD.BANNER_ICONS.camp, color = { 1, 0.3, 0.1 }, duration = 5 })
        end
    end
end

----------------------------------------------------------------------
-- Ally health (corroboration) and ally deaths
----------------------------------------------------------------------
-- v4.4.1: ally tokens are a precomputed set (no pattern match per event).
-- UNIT_HEALTH for an ally is handled at once: the handler is O(1) and
-- allocation-free, and a throttle would drop the 5% "taking damage" step.
local ALLY_TOKENS = {}
for i = 1, 4 do ALLY_TOKENS["party" .. i] = true end
for i = 1, 40 do ALLY_TOKENS["raid" .. i] = true end
local function IsAllyToken(u)
    return type(u) == "string" and not (issecretvalue and issecretvalue(u)) and ALLY_TOKENS[u] == true
end

local function OnAllyHealth(unit)
    local h = L.allyHealth[unit]
    if not h then h = {}; L.allyHealth[unit] = h end
    local hp, maxHp = SV(UnitHealth, unit), SV(UnitHealthMax, unit)
    if type(hp) == "number" and type(maxHp) == "number" and maxHp > 0 then
        local pct = hp / maxHp
        if h.pct and (h.pct - pct) >= 0.05 then h.hitAt = Now() end
        h.pct = pct
    end
    local dead = SB(UnitIsDeadOrGhost, unit)
    if dead == true and not L.allyDead[unit] then
        L.allyDead[unit] = true
        local name = (PD.SafeUnitName and PD.SafeUnitName(unit)) or unit
        local attackers = L.allyTargets and L.allyTargets[unit]
        if PD.GankSpotOnAllyDeath then pcall(PD.GankSpotOnAllyDeath, unit, name, attackers) end   -- v4.7.0
        if Setting("allyAlerts") ~= false then
            PD.ChatImportant(PD.ColorText("Ally died:", 1, 0.3, 0.3) .. " " .. name
                .. (attackers and #attackers > 0 and (" (attacked by " .. tostring(attackers[1].enemyName) .. ")") or ""))
            L.lastAllyDeath = { name = name, at = Now() }
        end
    elseif dead == false then
        L.allyDead[unit] = nil
    end
end
PD.LiveOnAllyHealth = OnAllyHealth

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local ev = CreateFrame("Frame")
PD.liveEventFrame = ev
for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "PLAYER_DEAD",
    "PLAYER_ALIVE", "PLAYER_UNGHOST", "RESURRECT_REQUEST", "ZONE_CHANGED_NEW_AREA", "UNIT_NAME_UPDATE",
    "UNIT_FACTION", "UNIT_FLAGS", "UNIT_HEALTH", "UNIT_TARGET", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START",
    "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_SUCCEEDED",
    "UNIT_SPELLCAST_CHANNEL_STOP", "PARTY_KILL", "GROUP_ROSTER_UPDATE", "UNIT_AURA",
    "LOADING_SCREEN_ENABLED", "LOADING_SCREEN_DISABLED", "PLAYER_LEAVING_WORLD" }) do
    pcall(ev.RegisterEvent, ev, e)
end

local function Handle(event, a1, a2, a3)
    if event == "UNIT_AURA" then   -- v4.5.5: newly applied stealth auras (busy event: cheap early outs)
        if a2 ~= nil and RezUnitOK(a1) then PD.LiveOnUnitAura(a1, a2) end
        return
    end
    if event == "LOADING_SCREEN_ENABLED" or event == "PLAYER_LEAVING_WORLD" then
        L.loading = true
        return
    elseif event == "LOADING_SCREEN_DISABLED" then
        L.loading = false; L.loadingUntil = Now() + LOADING_GRACE
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        L.loading = false; L.loadingUntil = Now() + LOADING_GRACE
        L.player.dead = SB(UnitIsDeadOrGhost, "player") == true
        L.player.ghost = SB(UnitIsGhost, "player") == true
        if PD.DriverAfter then PD.DriverAfter(0, PD.FullResync, "entering world") else C_Timer.After(0, function() PD.FullResync("entering world") end) end
        if PD.DriverWake then PD.DriverWake() end
    elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_REGEN_DISABLED" then
        PD.FullResync(event == "PLAYER_REGEN_DISABLED" and "combat start" or "combat end")
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if PD.DriverAfter then PD.DriverAfter(0, PD.FullResync, "zone changed") else C_Timer.After(0, function() PD.FullResync("zone changed") end) end
        if PD.DriverWake then PD.DriverWake() end
    elseif event == "PLAYER_DEAD" then
        PD.LiveOnPlayerDead()
        if PD.DriverWake then PD.DriverWake() end   -- the safety job watches for the revive
    elseif event == "PLAYER_ALIVE" then
        if SB(UnitIsGhost, "player") == true then
            L.player.dead, L.player.ghost = false, true          -- released spirit
        else
            local by = L.player.resOfferBy
            PD.LiveOnRevive(by and ("resurrected by " .. by) or "resurrected")
            L.player.resOfferBy = nil
        end
    elseif event == "PLAYER_UNGHOST" then
        PD.LiveOnRevive("corpse run / spirit healer")
    elseif event == "RESURRECT_REQUEST" then
        L.player.resOfferBy = Usable(a1) and type(a1) == "string" and a1 or nil
    elseif event == "UNIT_NAME_UPDATE" or event == "UNIT_FACTION" or event == "UNIT_FLAGS" then
        if IsPlateToken(a1) then
            local box = PD.boxByUnit and PD.boxByUnit[a1]
            if not (Shown(box) and box._unit == a1) then
                PD.LiveReevaluate(a1, event)
            elseif event == "UNIT_FLAGS" then
                PD.LiveCheckLife(a1, event)
            end
        elseif a1 == "target" and event == "UNIT_FLAGS" then
            PD.LiveCheckLife(a1, event)
        end
    elseif event == "UNIT_HEALTH" then
        if IsPlateToken(a1) or a1 == "target" or a1 == "focus" then
            PD.LiveCheckLife(a1, event)
        elseif IsAllyToken(a1) then
            OnAllyHealth(a1)
        end
    elseif event == "UNIT_TARGET" then
        if IsPlateToken(a1) then PD.LiveRequestResync("unit target") end
    elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
        if RezUnitOK(a1) then PD.LiveOnRezStart(a1, a2, a3, nil) end   -- v4.5.5: stealth only on SUCCEEDED
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        if RezUnitOK(a1) then PD.LiveOnRezEnd(a1, a2, a3, true); PD.LiveNoteStealthCast(a1, a3) end
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED"
        or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        if RezUnitOK(a1) then PD.LiveOnRezEnd(a1, a2, a3, false) end
    elseif event == "PARTY_KILL" then
        -- attackerGUID, targetGUID (secret when identity is restricted)
        if Usable(a2) and type(a2) == "string" and a2:find("^Player") then
            local name
            if GetPlayerInfoByGUID then
                local okI, _, _, _, _, _, n, nSecond = pcall(GetPlayerInfoByGUID, a2)
                if okI and Usable(n) then name = (PD.JoinName and (PD.JoinName(n, nSecond))) or n end   -- v4.5.10: "First Last"
            end
            PD.LiveMarkDead(a2, name, "party kill")
        end
    elseif event == "GROUP_ROSTER_UPDATE" then
        L.allyHealth, L.allyDead = {}, {}
    end
end

ev:SetScript("OnEvent", function(_, event, a1, a2, a3)
    local ok, err = pcall(Handle, event, a1, a2, a3)
    if not ok and PD.RecordAddonError then pcall(PD.RecordAddonError, "live:" .. tostring(event), tostring(err)) end
end)

-- Our own kills mark the victim "seen dead" (revive tracking).
if PD.RecordEnemyPlayerKill and not PD._liveKillHooked then
    PD._liveKillHooked = true
    local orig = PD.RecordEnemyPlayerKill
    PD.RecordEnemyPlayerKill = function(destGUID, destName, event, opts)
        local r = orig(destGUID, destName, event, opts)
        if r then pcall(PD.LiveMarkDead, destGUID, destName, "our kill") end
        return r
    end
end

-- Low-rate safety resync: self-heals boxes while enemies are around, and
-- catches a missed revive event.
-- v4.4.1: a shared-driver job that sleeps while there is nothing to heal (no plates, alive);
-- plate added / death / zone / settings wake it.
function PD.LiveSafetyTick()
    local P = L.player
    if (P.dead or P.ghost) and SB(UnitIsDeadOrGhost, "player") == false then
        pcall(PD.LiveOnRevive, "detected alive")
        return
    end
    local down = P.dead or P.ghost
    if Setting("safetyResync") == false then
        if not down then return PD.DRIVER_SLEEP end
        return
    end
    local any = (L.lastEnemyCount or 0) > 0 or (PD.plates and PD.plates.n > 0)
    if not any then
        for i = 1, 40 do
            if SB(UnitExists, PLATE[i]) then any = true break end
        end
    end
    if any then
        pcall(PD.FullResync, "safety")
    elseif not down then
        return PD.DRIVER_SLEEP
    end
end
if PD.DriverEvery then
    L.safetyTicker = L.safetyTicker or PD.DriverEvery("safety resync", SAFETY_INTERVAL, PD.LiveSafetyTick, nil)
else
    L.safetyTicker = L.safetyTicker or C_Timer.NewTicker(SAFETY_INTERVAL, PD.LiveSafetyTick)
end

----------------------------------------------------------------------
-- /pd chat, /pd resync, /pd live
----------------------------------------------------------------------
PD.RegisterCommand("chat", function(args)
    local v = args[2]
    local map = { none = "none", off = "none", important = "important", default = "important", all = "all", everything = "all" }
    if v and map[v] then
        PD.SetSetting("chatLevel", map[v])
        PD.Reply("Chat messages: " .. map[v] .. (map[v] == "important" and " (kills, deaths, revenge, KOS sightings, gank summaries)" or
            (map[v] == "all" and " (everything, including detection lines)" or " (only errors and command replies)")))
    else
        PD.Reply("Chat messages: " .. PD.GetChatLevel() .. ".  Usage: /pd chat none|important|all")
    end
end, { "  /pd chat none|important|all - How much PlayerDetector prints to chat (default: important)" })

PD.RegisterCommand("resync", function()
    local healed, enemies = PD.FullResync("command")
    PD.Reply("Resync: " .. tostring(enemies) .. " enemy plate(s), " .. tostring(healed) .. " missing box(es) drawn again.")
end, { "  /pd resync           - Re-check every nameplate now (boxes, cards, tags)" })

PD.RegisterCommand("live", function()
    local s = L.stats
    PD.Reply(string.format("Live: resyncs %d (healed %d, errors %d), first-frame boxes %d, retries %d, ghost boxes %d, stealth alerts %d",
        s.resyncs, s.healed, s.resyncErrors, s.fastBoxes, s.retries, s.ghosts, s.stealthAlerts))
    PD.Reply(string.format("  enemy rez casts %d, enemy revives %d, on you now %d, player %s",
        s.rezCasts, s.revives, L.onMeCount or 0, L.player.ghost and "ghost" or (L.player.dead and "dead" or "alive")))
    PD.Reply(string.format("  stealth ignored (not a player): pets %d, other units %d, pet stealth spells %d; refused %d, repeats within 8 s %d",
        SSTATS.pet, SSTATS.other, SSTATS.petSpell, SSTATS.rejected or 0, SSTATS.debounced or 0))
    local off = PD.AnchorGuardSummary and PD.AnchorGuardSummary()
    PD.Reply("  refused anchors (switched off for this session): " .. (off or "none"))
    local r = PD.db and PD.db.attributionFriendlyFlagReport
    PD.Reply(string.format("  deaths: PvE %d, duel %d; flagged friendly-killer deaths %d (not counted as ganks)",
        (PD.attribution and PD.attribution.pveDeaths) or 0,
        (PD.attribution and PD.attribution.duelDeaths) or 0,
        r and (r.deaths or 0) or 0))
end, { "  /pd live             - Live-tracking counters (resync, retries, rez, revives)" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("LiveCombat.lua") end end
