local ADDON_NAME = "PlayerDetector"
local PD = {}
_G.PlayerDetector = PD

PD.db = nil
PD.playerGUID = nil
PD.playerClass = nil
PD.playerSpec = nil
PD.debugMode = false

PD.playersByGUID = {}
PD.guidByName = {}
PD.recentEnemies = {}
PD.friendlyPlayers = {}
PD.highlightFrames = {}
PD.highlightsByGUID = {}
PD.stealthMobHighlightFrames = {}
PD.stealthMobHighlightsByGUID = {}
PD.stealthMobAlertThrottle = {}
PD.detectingMobGuids = {}
PD.nameplateTextFrames = {}
PD.lastDamageSource = { name = nil, guid = nil, time = 0 }
PD.activeAttackers = {}
PD.gankAlertedAt = 0
PD.lastGankReport = {}
PD.nameplateSettingsChecked = false
PD.currentZone = nil
PD.currentZoneText = nil
PD.currentSubZone = nil
PD.currentRealZone = nil
PD.currentInspect = nil
PD.lastInspectAttempt = 0
PD.inspectCooldowns = {}
PD.inspectFailureBackoff = {}
PD.stealthAlertCooldown = {}
PD.stealthedEnemies = {}
PD.trapBaitWatch = {}
PD.trapBaitAlertThrottle = {}
PD.enemyAlertSoundThrottle = {}
PD.spellAlertThrottle = {}
PD.sessionThreatBoost = {}
PD.friendlyUnderAttackThrottle = {}
PD.enemyAttackingFriendly = {}
PD.rangedAlertThrottle = {}
PD.recentResAlertThrottle = {}
PD.recentKillTargets = {}
PD.highlightDecisionDebugThrottle = {}
PD.highlightUpdaterCoroutines = {}
PD.highlightUpdateTicker = nil
PD.MAX_HIGHLIGHT_WORKERS = 12
PD.combatLogDiscovery = {}

PD.spottedAlertThrottle = {}
PD.targetAlertThrottle = {}
PD.friendlySeen = {}
PD.alerted = {}

PD.SPOTTED_ALERT_COOLDOWN = 300
PD.ENEMY_DETECTED_SOUND_COOLDOWN = 600
PD.TARGET_ALERT_COOLDOWN = 60
PD.RANGED_ALERT_COOLDOWN = 12
PD.REZ_ALERT_WINDOW = 900
PD.FRIENDLY_THROTTLE = 30
PD.ENCOUNTER_REVISIT_WINDOW = 120
PD.TRAP_BAIT_LEVEL_DIFF = 10
PD.TRAP_BAIT_MAX_LEVEL = 45
PD.TRAP_BAIT_STATIONARY_SECONDS = 6
PD.TRAP_BAIT_MOVE_EPSILON = 1.5
PD.TRAP_BAIT_ALERT_COOLDOWN = 60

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

PD.COLOR_PRESETS = {
    default = {
        normal = {1, 0, 0, 1},
        priority = {1, 0.65, 0, 1},
        threat = {1, 1, 0, 1}
    },
    vibrant = {
        normal = {1, 0, 1, 1},
        priority = {1, 0.5, 0, 1},
        threat = {0, 1, 1, 1}
    },
    stealth = {
        normal = {0.5, 0, 0, 1},
        priority = {0.7, 0.4, 0, 1},
        threat = {0.5, 0.5, 0, 1}
    },
    neon = {
        normal = {0, 1, 0, 1},
        priority = {1, 0, 1, 1},
        threat = {0, 1, 1, 1}
    },
    classic = {
        normal = {0.8, 0, 0, 1},
        priority = {1, 0.8, 0, 1},
        threat = {1, 1, 1, 1}
    }
}

PD.EXCLUDED_ZONES = {
    ["Shattrath City"] = true,
    ["Dalaran"] = true,

    ["Orgrimmar"] = true,
    ["Thunder Bluff"] = true,
    ["Undercity"] = true,
    ["Silvermoon City"] = true,
}

PD.SANCTUARY_ZONES = {
    ["Shattrath City"] = true,
    ["Dalaran"] = true,
}

PD.DANGER_ZONES = {
    ["Hellfire Peninsula"] = true,
    ["Zangarmarsh"] = true,
    ["Terokkar Forest"] = true,
    ["Nagrand"] = true,
    ["Blade's Edge Mountains"] = true,
    ["Netherstorm"] = true,
    ["Shadowmoon Valley"] = true,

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
-- Memory management
----------------------------------------------------------------------
PD.memoryCleanupTimer = nil
PD.MEMORY_CLEANUP_INTERVAL = 300  -- 5 minutes
PD.MAX_RECENT_ENEMIES = 400  -- Limit stored enemies
PD.MAX_PVP_RECORDS = 1500  -- Limit PvP records
PD.MAX_DEATH_LOG = 100  -- Already set but enforce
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

        if #target.reasons > 0 then
            table.sort(target.reasons, function(a, b)
                return (a.time or 0) > (b.time or 0)
            end)
            while #target.reasons > 20 do
                table.remove(target.reasons)
            end
        end
    end

    for key, record in pairs(pvp) do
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
        PD.Debug("PvP migration merged " .. tostring(migrated) .. " legacy record(s) into GUID keys")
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

    local mergedCandidates = {}
    for _, entry in ipairs(dbLog) do
        mergedCandidates[#mergedCandidates + 1] = entry
    end
    if type(legacyLog) == "table" and legacyLog ~= dbLog then
        for _, entry in ipairs(legacyLog) do
            mergedCandidates[#mergedCandidates + 1] = entry
            importedLegacy = importedLegacy + 1
        end
    end

    local canonicalKillLog = {}
    local seen = {}
    for _, entry in ipairs(mergedCandidates) do
        local clean = SanitizeMappedEntry(entry)
        if clean then
            local key = BuildKey(clean)
            if key and not seen[key] then
                seen[key] = true
                table.insert(canonicalKillLog, clean)
            end
        else
            droppedKillEntries = droppedKillEntries + 1
        end
    end

    table.sort(canonicalKillLog, function(a, b)
        return (a.time or 0) > (b.time or 0)
    end)
    while #canonicalKillLog > 100 do
        table.remove(canonicalKillLog)
    end
    PD.db.pvpKillLog = canonicalKillLog

    local canonicalDeathLog = {}
    for _, entry in ipairs(PD.db.deathLog) do
        local clean = SanitizeMappedEntry(entry)
        if clean then
            table.insert(canonicalDeathLog, clean)
        else
            droppedDeathEntries = droppedDeathEntries + 1
        end
    end
    table.sort(canonicalDeathLog, function(a, b)
        return (a.time or 0) > (b.time or 0)
    end)
    while #canonicalDeathLog > PD.MAX_DEATH_LOG do
        table.remove(canonicalDeathLog)
    end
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
PD.frame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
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
        if not PlayerDetectorDB.settings then
            PlayerDetectorDB.settings = {}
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
            PlayerDetectorDB.settings.gankReportChannels = true  -- Broadcast to global channels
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
        if PlayerDetectorDB.settings.encounterWindowSeconds == nil then
            PlayerDetectorDB.settings.encounterWindowSeconds = PD.ENCOUNTER_REVISIT_WINDOW
        end
        if type(PlayerDetectorDB.settings.encounterWindowSeconds) ~= "number" then
            PlayerDetectorDB.settings.encounterWindowSeconds = PD.ENCOUNTER_REVISIT_WINDOW
        end
        PlayerDetectorDB.settings.encounterWindowSeconds = math.max(30, math.min(1800, math.floor(PlayerDetectorDB.settings.encounterWindowSeconds)))

        PD.db = PlayerDetectorDB

        -- One-time startup migration for legacy/name-keyed PvP records.
        PD.MigrateLegacyPvPRecords()
        PD.MigrateLegacyPvPKillLog()

        -- Perform initial cleanup of old data
        PD.CleanupOldData()

        -- Scan saved kill/death logs at startup so map pin data is ready
        -- even when the map is not currently open.
        if PD.EnsureMapPinsLoaded then
            PD.EnsureMapPinsLoaded()
        elseif PD.LoadMapPinsFromDB then
            PD.LoadMapPinsFromDB(true)
        end

        -- Show init message
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[PlayerDetector]|r v4.0 loaded. Type |cffff0000/pd|r for commands.")

        self:UnregisterEvent("ADDON_LOADED")

    elseif event == "PLAYER_ENTERING_WORLD" then
        PD.playerGUID = UnitGUID("player")
        PD.CachePlayerSpec()
        PD.UpdateCurrentZone()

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

        -- Start scanning ticker
        if not PD.ticker then
            PD.ticker = C_Timer.NewTicker(2, function()
                local ok, err = pcall(PD.ScanForEnemies)
                if not ok then
                    PD.Debug("ScanForEnemies error: " .. tostring(err))
                end
            end)
        end

        -- Start highlight data updater ticker (fast updates for real-time data)
        if not PD.highlightUpdateTicker then
            PD.highlightUpdateTicker = C_Timer.NewTicker(1.0, function()
                if PD.UpdateHighlights then
                    PD.UpdateHighlights()
                end
            end)
        end

        -- Start inspection queue processor ticker (continuously resume workers)
        if not PD.inspectQueueTicker then
            PD.inspectQueueTicker = C_Timer.NewTicker(0.2, function()
                if PD.ProcessInspectQueue then
                    local ok, err = pcall(PD.ProcessInspectQueue)
                    if not ok then
                        PD.Debug("ProcessInspectQueue error: " .. tostring(err))
                    end
                end
            end)
        end

        -- Start memory cleanup timer (every 5 minutes)
        if not PD.memoryCleanupTimer then
            PD.memoryCleanupTimer = C_Timer.NewTicker(PD.MEMORY_CLEANUP_INTERVAL, function()
                if PD.db and PD.db.settings and PD.db.settings.autoCleanup then
                    PD.CleanupOldData()
                end
            end)
        end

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
            -- Resume scanning when leaving excluded zone
            if not PD.ticker then
                PD.ticker = C_Timer.NewTicker(2, function()
                    local ok, err = pcall(PD.ScanForEnemies)
                    if not ok then
                        PD.Debug("ScanForEnemies error: " .. tostring(err))
                    end
                end)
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
        PD.OnNameplateAdded(unit)

        -- Immediate auto-inspect path on nameplate spawn (no mouseover required).
        if unit and UnitExists(unit) and UnitIsPlayer(unit) and PD.QueueInspect then
            local isEnemy = PD.IsEnemyPlayer and PD.IsEnemyPlayer(unit)
            local isFriendly = PD.IsFriendlyPlayer and PD.IsFriendlyPlayer(unit)
            if isEnemy or isFriendly then
                local name = UnitName(unit)
                local guid = UnitGUID(unit)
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
        -- Clear alert throttles when enemy leaves range (allows re-alert if they return)
        local guid = UnitGUID(unit)
        if guid then
            PD.spottedAlertThrottle[guid] = nil
            PD.targetAlertThrottle[guid] = nil
            PD.alerted[guid] = nil
        end
        PD.HideHighlight(unit)
        if PD.HideStealthDetectorMobHighlight then
            PD.HideStealthDetectorMobHighlight(unit)
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        PD.CheckTarget()

        -- Auto-inspect targeted enemy players for gear data
        if UnitExists("target") and UnitIsPlayer("target") and PD.IsEnemyPlayer("target") then
            local name = UnitName("target")
            local guid = UnitGUID("target")
            if name and guid and PD.QueueInspect then
                PD.QueueInspect(name, "target", false)  -- false = enemy
            end
        end

    elseif event == "INSPECT_READY" then
        local guid = ...
        local ok, err = pcall(PD.OnInspectReady, guid)
        if not ok then
            PD.Debug("INSPECT_READY handler error: " .. tostring(err))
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
        if UnitExists("mouseover") and UnitIsPlayer("mouseover") then
            local isEnemy = PD.IsEnemyPlayer("mouseover")
            local isFriendly = PD.IsFriendlyPlayer("mouseover")

            if isEnemy or isFriendly then
                local name = UnitName("mouseover")
                local guid = UnitGUID("mouseover")

                if name and guid then
                    -- Record player data
                    local _, class = UnitClass("mouseover")
                    local level = PD.DisplayLevel("mouseover")
                    local _, race = UnitRace("mouseover")

                    if isEnemy then
                        PD.RecordEnemy(name, guid, class, level, race)
                    else
                        PD.RecordFriendly(name, guid, class, level, race)
                    end

                    -- Check if in range and needs inspection (avoid protected call in combat)
                    if (not InCombatLockdown()) and CheckInteractDistance("mouseover", 1) and PD.QueueInspect then
                        local needsRescan = true
                        if PD.IsGearDataStale then
                            needsRescan = PD.IsGearDataStale(name, guid)
                        end

                        if needsRescan then
                            PD.Debug("[MOUSEOVER] Queueing inspection for " .. name)
                            PD.QueueInspect(name, "mouseover", not isEnemy)
                        end
                    end
                end
            end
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
    return PD.db.settings.borderWidth or 4
end

----------------------------------------------------------------------
-- Get race-specific box dimensions (width, height)
----------------------------------------------------------------------
function PD.GetRaceDimensions(race)
    -- Default dimensions
    local width, height = 80, 110

    -- Race-specific sizing to fit player models
    local raceDimensions = {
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

    local dims = raceDimensions[race]
    if dims then
        width, height = dims[1], dims[2]
    end

    return width, height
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

    local checked = {}
    local function Match(name)
        if not name or name == "" or checked[name] then return false end
        checked[name] = true
        return zoneSet[name] == true
    end

    return Match(PD.currentZone)
        or Match(PD.currentZoneText)
        or Match(PD.currentSubZone)
        or Match(PD.currentRealZone)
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

    local guid = UnitGUID(unit) or "unknown-guid"
    local key = tostring(guid) .. ":" .. tostring(reason or "unknown")
    local now = time()
    local last = PD.highlightDecisionDebugThrottle[key]
    if last and (now - last) < 2 then
        return
    end
    PD.highlightDecisionDebugThrottle[key] = now

    local name = UnitName(unit) or "Unknown"
    local zone = PD.currentZone or GetRealZoneText() or "Unknown"
    local pvpFlag = (UnitIsPVP and UnitIsPVP(unit)) and "Y" or "N"
    local ffaFlag = (UnitIsPVPFreeForAll and UnitIsPVPFreeForAll(unit)) and "Y" or "N"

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
    if not UnitExists(unit) or not UnitIsPlayer(unit) then
        DebugHighlightGate(unit, false, "not_player_or_missing")
        return false, "not_player_or_missing"
    end
    if UnitIsUnit(unit, "player") then
        DebugHighlightGate(unit, false, "self")
        return false, "self"
    end
    if PD.IsInExcludedZone and PD.IsInExcludedZone() then
        DebugHighlightGate(unit, false, "excluded_zone")
        return false, "excluded_zone"
    end

    -- Treat opposite-faction players as enemies even when PvP flag APIs report non-hostile.
    local isEnemy = false
    local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or nil
    local unitFaction = UnitFactionGroup and UnitFactionGroup(unit) or nil
    if playerFaction and unitFaction then
        isEnemy = (playerFaction ~= unitFaction)
    elseif PD.IsEnemyPlayer then
        isEnemy = PD.IsEnemyPlayer(unit)
    else
        isEnemy = UnitIsEnemy("player", unit)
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

    local flagged = (UnitIsPVP and UnitIsPVP(unit) and true) or false
    if (not flagged) and UnitIsPVPFreeForAll then
        flagged = UnitIsPVPFreeForAll(unit) and true or false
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
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[PlayerDetector]|r Nameplate Warning:")
        for _, msg in ipairs(warnings) do
            DEFAULT_CHAT_FRAME:AddMessage("  " .. msg)
        end
        DEFAULT_CHAT_FRAME:AddMessage("  |cffFFFF00Enable in Interface > Names > Nameplates|r")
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
        gearData = 0,
        deathLog = 0,
        players = 0,
        names = 0,
        transient = 0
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

    -- Clean up old gear data (> 30 days)
    if PD.db.gearData then
        for guid, data in pairs(PD.db.gearData) do
            if data.inspectedAt and (now - data.inspectedAt) > (PD.DATA_EXPIRY * 4) then
                PD.db.gearData[guid] = nil
                cleaned.gearData = cleaned.gearData + 1
            end
        end
    end

    -- Limit PvP records to most recent/active
    if PD.db.pvpRecord then
        local recordCount = 0
        for _ in pairs(PD.db.pvpRecord) do
            recordCount = recordCount + 1
        end

        if recordCount > PD.MAX_PVP_RECORDS then
            local sorted = {}
            for guid, data in pairs(PD.db.pvpRecord) do
                local lastActivity = 0
                if data.reasons and #data.reasons > 0 then
                    lastActivity = data.reasons[1].time or 0
                end
                table.insert(sorted, {guid = guid, lastActivity = lastActivity})
            end
            table.sort(sorted, function(a, b) return a.lastActivity < b.lastActivity end)

            for i = 1, recordCount - PD.MAX_PVP_RECORDS do
                if sorted[i] then
                    PD.db.pvpRecord[sorted[i].guid] = nil
                    cleaned.pvpRecords = cleaned.pvpRecords + 1
                end
            end
        end
    end

    -- Clean up death log (enforce limit)
    if PD.db.deathLog and #PD.db.deathLog > PD.MAX_DEATH_LOG then
        while #PD.db.deathLog > PD.MAX_DEATH_LOG do
            table.remove(PD.db.deathLog)
            cleaned.deathLog = cleaned.deathLog + 1
        end
    end

    -- Clean transient throttles/trackers
    for guid, ts in pairs(PD.spottedAlertThrottle) do
        if not ts or (now - ts) > (PD.SPOTTED_ALERT_COOLDOWN * 4) then
            PD.spottedAlertThrottle[guid] = nil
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

    -- Log cleanup if anything was removed
    local totalCleaned = cleaned.enemies + cleaned.pvpRecords + cleaned.gearData + cleaned.deathLog +
        cleaned.players + cleaned.names + cleaned.transient
    if totalCleaned > 0 and PD.debugMode then
        PD.Debug(string.format("Cleanup: enemies=%d players=%d names=%d pvp=%d gear=%d deaths=%d transient=%d",
            cleaned.enemies, cleaned.players, cleaned.names, cleaned.pvpRecords, cleaned.gearData, cleaned.deathLog, cleaned.transient))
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
        local deaths = rec and (rec.killedUs or 0) or 0

        local status = "(even)"
        if kills > deaths then
            status = "(winning)"
        elseif deaths > kills then
            status = "(losing)"
        end

        local ctx = context and (" [" .. context .. "]") or ""
        local msg = string.format("PvP Stats%s vs %s: %dk/%dd %s", ctx, name, kills, deaths, status)
        if PD.Print then
            PD.Print(msg)
        elseif DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[PD]|r " .. msg)
        end
    end
end

-- Ensure core helpers are always available after all modules are loaded
C_Timer.After(0, function()
    local NS = _G.PlayerDetectorHelpers or _G.PlayerDetector_NS or _G.NS
    if NS then
        if NS.RecordPvPKill then PD.RecordPvPKill = NS.RecordPvPKill end
        if NS.GetPvPStatsString then PD.GetPvPStatsString = NS.GetPvPStatsString end
        if NS.PrintPvPStats then PD.PrintPvPStats = NS.PrintPvPStats end
        if NS.NormalizePlayerGUID then PD.NormalizePlayerGUID = NS.NormalizePlayerGUID end
    end
end)
