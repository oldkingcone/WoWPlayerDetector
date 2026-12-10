----------------------------------------------------------------------
-- PlayerDetector v4.5.3 - alert sound router (the ONLY sound system)
--   PD.PlayAlert(event): one entry point for every alert sound.
--   * per-event choice: one of the addon's own generated sounds
--     (Sounds\Alerts\<Event>_<Chime|Alarm|Retro>.ogg, made by tools/gen_sounds.py),
--     a classic PlayerDetector sound (Sounds\Classic\<Pack>_<Name>.ogg: the pre-4.5
--     theme sounds that are genuinely distinct, see tools/migrate_legacy_assets.py),
--     a built-in game sound (SOUNDKIT, ids verified in Blizzard_SharedXML/
--     Mainline/SoundKitConstants.lua) or "none";
--   * master switch, per-event switch, output channel (Master / SFX / Dialog /
--     Ambience; WoW has no per-file volume, so the channel's volume slider is the
--     volume control), mute while resting / in sanctuaries;
--   * throttle: per event (soundThrottle s, default 2) and global (one sound per 0.3 s).
--   No tables or strings are built per call: paths are precomputed at load.
--   The old PD.PlayAlertSound(kind, key, cooldown) API routes here.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Sounds.lua!") end

local DEFAULTS = {
    soundEnabled = true,        -- master switch
    soundChannel = "Master",
    soundMuteResting = false,   -- mute while resting (cities, inns) and in sanctuaries
    soundThrottle = 2,          -- seconds between two sounds of the same event
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local ROOT = "Interface\\AddOns\\PlayerDetector\\Sounds\\Alerts\\"
PD.ALERT_SOUND_ROOT = ROOT
PD.ALERT_SOUND_EXT = ".ogg"
PD.ALERT_VARIANTS = { "chime", "alarm", "retro" }
local VARIANT_FILE = { chime = "Chime", alarm = "Alarm", retro = "Retro" }
PD.ALERT_VARIANT_LABEL = { chime = "Chime (soft)", alarm = "Alarm (sharp)", retro = "Retro (8-bit)" }

-- key, file stem, label, default choice, default on
PD.ALERT_EVENTS = {
    { key = "spotted",  file = "Spotted",   label = "Enemy spotted",            default = "chime", on = true },
    { key = "kos",      file = "KOS",       label = "Kill On Sight sighted",    default = "alarm", on = true },
    { key = "ganker",   file = "Ganker",    label = "Ganker sighted",           default = "alarm", on = true },
    { key = "stealth",  file = "Stealth",   label = "Stealth used nearby",      default = "chime", on = true },
    { key = "rez",      file = "EnemyRez",  label = "Enemy resurrecting",       default = "chime", on = true },
    { key = "revived",  file = "Revived",   label = "Enemy revived",            default = "chime", on = true },
    { key = "onyou",    file = "OnYou",     label = "Second attacker / on you", default = "alarm", on = true },
    { key = "ally",     file = "Ally",      label = "Ally under attack",        default = "chime", on = true },
    { key = "death",    file = "Death",     label = "Killed by an enemy",       default = "chime", on = true },
    { key = "kill",     file = "Kill",      label = "You killed an enemy",      default = "retro", on = true },
    { key = "revenge",  file = "Revenge",   label = "Revenge",                  default = "retro", on = true },
    { key = "rescamp",  file = "ResCamped", label = "Res-camped / being camped", default = "alarm", on = true },
    { key = "update",   file = "Update",    label = "Census / shared KOS update", default = "chime", on = false },
}
-- v4.5.1: the game sound used when an own sound file does not play (the client
-- only finds files that were in the addon folder when the game started)
local FALLBACK_KIT = {
    spotted = "kit:MAP_PING", kos = "kit:RAID_WARNING", ganker = "kit:RAID_WARNING", stealth = "kit:ALARM_CLOCK_WARNING_3",
    rez = "kit:READY_CHECK", revived = "kit:READY_CHECK", onyou = "kit:RAID_BOSS_EMOTE_WARNING", ally = "kit:ALARM_CLOCK_WARNING_2",
    death = "kit:RAID_BOSS_EMOTE_WARNING", kill = "kit:UI_EPICLOOT_TOAST", revenge = "kit:UI_EPICLOOT_TOAST",
    rescamp = "kit:ALARM_CLOCK_WARNING_1", update = "kit:TELL_MESSAGE",
}
for _, e in ipairs(PD.ALERT_EVENTS) do e.fallback = FALLBACK_KIT[e.key] end
local EVENTS = {}
for i, e in ipairs(PD.ALERT_EVENTS) do e.index = i; EVENTS[e.key] = e end
PD.ALERT_EVENT_BY_KEY = EVENTS

-- Built-in game sounds (SOUNDKIT name, verified id, label)
PD.ALERT_GAME_SOUNDS = {
    { key = "kit:RAID_WARNING",          kit = "RAID_WARNING",          id = 8959,  label = "Game: raid warning" },
    { key = "kit:READY_CHECK",           kit = "READY_CHECK",           id = 8960,  label = "Game: ready check" },
    { key = "kit:ALARM_CLOCK_WARNING_1", kit = "ALARM_CLOCK_WARNING_1", id = 18871, label = "Game: alarm clock 1" },
    { key = "kit:ALARM_CLOCK_WARNING_2", kit = "ALARM_CLOCK_WARNING_2", id = 12867, label = "Game: alarm clock 2" },
    { key = "kit:ALARM_CLOCK_WARNING_3", kit = "ALARM_CLOCK_WARNING_3", id = 12889, label = "Game: alarm clock 3" },
    { key = "kit:PVP_THROUGH_QUEUE",     kit = "PVP_THROUGH_QUEUE",     id = 8459,  label = "Game: PvP queue pop" },
    { key = "kit:RAID_BOSS_EMOTE_WARNING", kit = "RAID_BOSS_EMOTE_WARNING", id = 12197, label = "Game: boss emote" },
    { key = "kit:MAP_PING",              kit = "MAP_PING",              id = 3175,  label = "Game: map ping" },
    { key = "kit:TELL_MESSAGE",          kit = "TELL_MESSAGE",          id = 3081,  label = "Game: whisper" },
    { key = "kit:UI_EPICLOOT_TOAST",     kit = "UI_EPICLOOT_TOAST",     id = 31578, label = "Game: epic loot toast" },
}
local KITS = {}
for _, k in ipairs(PD.ALERT_GAME_SOUNDS) do KITS[k.key] = k end

-- BEGIN CLASSIC SOUNDS (generated by tools/migrate_legacy_assets.py - do not edit by hand)
-- The pre-4.5 sounds that are genuinely distinct (Sounds\Classic\<file>.ogg).
PD.CLASSIC_SOUNDS = {
    { key = "classic:Sirens_Gank", file = "Sirens_Gank", pack = "sirens", group = "gank", label = "Sirens: gank" },
    { key = "classic:Sirens_Detected", file = "Sirens_Detected", pack = "sirens", group = "detected", label = "Sirens: detected" },
    { key = "classic:Sirens_Threat", file = "Sirens_Threat", pack = "sirens", group = "threat", label = "Sirens: threat" },
    { key = "classic:Sirens_Special", file = "Sirens_Special", pack = "sirens", group = "special", label = "Sirens: special" },
    { key = "classic:Sirens_Death", file = "Sirens_Death", pack = "sirens", group = "death", label = "Sirens: death" },
    { key = "classic:Sirens_Resurrect", file = "Sirens_Resurrect", pack = "sirens", group = "resurrect", label = "Sirens: resurrect" },
    { key = "classic:Sirens_Trap", file = "Sirens_Trap", pack = "sirens", group = "trap", label = "Sirens: trap" },
    { key = "classic:Airhorns_Gank", file = "Airhorns_Gank", pack = "airhorns", group = "gank", label = "Airhorns: gank" },
    { key = "classic:Airhorns_Detected", file = "Airhorns_Detected", pack = "airhorns", group = "detected", label = "Airhorns: detected" },
    { key = "classic:Laughs_Gank", file = "Laughs_Gank", pack = "laughs", group = "gank", label = "Laughs: gank" },
    { key = "classic:Laughs_Threat", file = "Laughs_Threat", pack = "laughs", group = "threat", label = "Laughs: threat" },
    { key = "classic:Laughs_Kill", file = "Laughs_Kill", pack = "laughs", group = "kill", label = "Laughs: kill" },
    { key = "classic:Laughs_Resurrect", file = "Laughs_Resurrect", pack = "laughs", group = "resurrect", label = "Laughs: resurrect" },
    { key = "classic:Ominous_Gank", file = "Ominous_Gank", pack = "ominous", group = "gank", label = "Ominous: gank" },
    { key = "classic:Ominous_Detected", file = "Ominous_Detected", pack = "ominous", group = "detected", label = "Ominous: detected" },
    { key = "classic:Ominous_Threat", file = "Ominous_Threat", pack = "ominous", group = "threat", label = "Ominous: threat" },
    { key = "classic:Ominous_Death", file = "Ominous_Death", pack = "ominous", group = "death", label = "Ominous: death" },
    { key = "classic:Ominous_Resurrect", file = "Ominous_Resurrect", pack = "ominous", group = "resurrect", label = "Ominous: resurrect" },
    { key = "classic:Ominous_Trap", file = "Ominous_Trap", pack = "ominous", group = "trap", label = "Ominous: trap" },
    { key = "classic:Arcade_Gank", file = "Arcade_Gank", pack = "arcade", group = "gank", label = "Arcade: gank" },
    { key = "classic:Arcade_Detected", file = "Arcade_Detected", pack = "arcade", group = "detected", label = "Arcade: detected" },
    { key = "classic:Arcade_Targeted", file = "Arcade_Targeted", pack = "arcade", group = "targeted", label = "Arcade: targeted" },
    { key = "classic:Arcade_Threat", file = "Arcade_Threat", pack = "arcade", group = "threat", label = "Arcade: threat" },
    { key = "classic:Arcade_Special", file = "Arcade_Special", pack = "arcade", group = "special", label = "Arcade: special" },
    { key = "classic:Arcade_Kill", file = "Arcade_Kill", pack = "arcade", group = "kill", label = "Arcade: kill" },
    { key = "classic:Arcade_Death", file = "Arcade_Death", pack = "arcade", group = "death", label = "Arcade: death" },
    { key = "classic:Arcade_Resurrect", file = "Arcade_Resurrect", pack = "arcade", group = "resurrect", label = "Arcade: resurrect" },
    { key = "classic:Original_EnemyDetected", file = "Original_EnemyDetected", pack = "original", group = "detected", label = "Original: enemy detected" },
    { key = "classic:Original_Ganker", file = "Original_Ganker", pack = "original", group = "gank", label = "Original: ganker" },
    { key = "classic:Original_Targeted", file = "Original_Targeted", pack = "original", group = "targeted", label = "Original: targeted" },
    { key = "classic:Original_TargetedAlliance", file = "Original_TargetedAlliance", pack = "original", group = "targeted", label = "Original: targeted (alliance)" },
    { key = "classic:Original_ThreatPulse", file = "Original_ThreatPulse", pack = "original", group = "threat", label = "Original: threat pulse" },
}
-- Old theme file -> kept equivalent (exact / near duplicates that were dropped)
PD.CLASSIC_SOUND_TWINS = {
    ["sirens/targeted"] = "classic:Sirens_Gank",
    ["sirens/kill"] = "classic:Sirens_Detected",
    ["airhorns/targeted"] = "classic:Airhorns_Detected",
    ["airhorns/threat"] = "classic:Airhorns_Gank",
    ["airhorns/special"] = "classic:Airhorns_Detected",
    ["airhorns/kill"] = "classic:Airhorns_Gank",
    ["airhorns/death"] = "classic:Airhorns_Detected",
    ["airhorns/resurrect"] = "classic:Airhorns_Detected",
    ["airhorns/trap"] = "classic:Airhorns_Gank",
    ["laughs/detected"] = "classic:Laughs_Gank",
    ["laughs/targeted"] = "classic:Laughs_Gank",
    ["laughs/special"] = "classic:Laughs_Gank",
    ["laughs/death"] = "classic:Laughs_Gank",
    ["laughs/trap"] = "classic:Laughs_Threat",
    ["ominous/targeted"] = "classic:Ominous_Detected",
    ["ominous/special"] = "classic:Ominous_Gank",
    ["ominous/kill"] = "classic:Ominous_Detected",
    ["arcade/trap"] = "classic:Laughs_Threat",
}
-- END CLASSIC SOUNDS
local CLASSIC_ROOT = "Interface\\AddOns\\PlayerDetector\\Sounds\\Classic\\"
PD.CLASSIC_SOUND_ROOT = CLASSIC_ROOT
local CLASSIC = {}
local PACK_GROUP = {}   -- "sirens/gank" -> choice key (kept file or its kept twin)
PD.CLASSIC_SOUND_PACKS = {}
for _, c in ipairs(PD.CLASSIC_SOUNDS) do
    c.path = CLASSIC_ROOT .. c.file .. PD.ALERT_SOUND_EXT
    CLASSIC[c.key] = c
    if c.pack ~= "original" then
        PACK_GROUP[c.pack .. "/" .. c.group] = c.key
        PD.CLASSIC_SOUND_PACKS[c.pack] = true
    end
end
for k, v in pairs(PD.CLASSIC_SOUND_TWINS) do
    if not PACK_GROUP[k] and CLASSIC[v] then PACK_GROUP[k] = v end
end
PD.CLASSIC_SOUND_BY_KEY = CLASSIC
-- The classic choice that replaces old theme <pack> for old alert group <group>.
function PD.ClassicSoundFor(pack, group)
    if type(pack) ~= "string" or type(group) ~= "string" then return nil end
    return PACK_GROUP[pack:lower() .. "/" .. group]
end
-- Old alert group(s) each event used before 4.5 (first = the one it migrates from).
local LEGACY_GROUPS = {
    spotted = { "detected", "trap" }, kos = { "special" }, ganker = { "gank" }, stealth = { "special" },
    rez = { "resurrect" }, revived = { "resurrect" }, onyou = { "targeted", "threat" }, ally = { "threat" },
    death = { "death" }, kill = { "kill" }, revenge = { "kill" }, rescamp = { "gank" }, update = {},
}
PD.ALERT_EVENT_LEGACY_GROUPS = LEGACY_GROUPS
PD.ALERT_CHANNELS = { "Master", "SFX", "Dialog", "Ambience" }
local CHANNEL_OK = { Master = true, SFX = true, Dialog = true, Ambience = true }

-- precomputed file paths: PATHS[event][variant]
local PATHS = {}
for _, e in ipairs(PD.ALERT_EVENTS) do
    PATHS[e.key] = {}
    for _, v in ipairs(PD.ALERT_VARIANTS) do
        PATHS[e.key][v] = ROOT .. e.file .. "_" .. VARIANT_FILE[v] .. PD.ALERT_SOUND_EXT
    end
end
PD.ALERT_SOUND_PATHS = PATHS

-- Every valid choice (flat): own sounds, classic sounds, game sounds, none.
local CHOICE_LIST = {}
for _, v in ipairs(PD.ALERT_VARIANTS) do CHOICE_LIST[#CHOICE_LIST + 1] = { key = v, label = PD.ALERT_VARIANT_LABEL[v] } end
for _, c in ipairs(PD.CLASSIC_SOUNDS) do CHOICE_LIST[#CHOICE_LIST + 1] = { key = c.key, label = c.label } end
for _, k in ipairs(PD.ALERT_GAME_SOUNDS) do CHOICE_LIST[#CHOICE_LIST + 1] = { key = k.key, label = k.label } end
CHOICE_LIST[#CHOICE_LIST + 1] = { key = "none", label = "None (silent)" }
PD.ALERT_CHOICES = CHOICE_LIST
local CHOICE_OK = {}
for _, c in ipairs(CHOICE_LIST) do CHOICE_OK[c.key] = c.label end

-- v4.5.3: the grouped menu of one event (built once per event, then cached):
--   PlayerDetector (new): Chime / Alarm / Retro
--   Classic PD sounds:    the classic sounds made for this kind of alert
--   All addon sounds:     every other classic sound (any file works for any event)
--   Game sounds, then None. Header rows are { header = "..." } (no key).
PD.ALERT_MENU_HEADERS = { "PlayerDetector (new)", "Classic PD sounds", "All addon sounds", "Game sounds" }
local menus = {}
function PD.AlertChoiceMenu(event)
    if not EVENTS[event] then event = "spotted" end
    local m = menus[event]
    if m then return m end
    m = {}
    local H = PD.ALERT_MENU_HEADERS
    m[#m + 1] = { header = H[1] }
    for _, v in ipairs(PD.ALERT_VARIANTS) do m[#m + 1] = { key = v, label = PD.ALERT_VARIANT_LABEL[v] } end
    local mine, used = {}, {}
    for _, g in ipairs(LEGACY_GROUPS[event] or {}) do mine[g] = true end
    m[#m + 1] = { header = H[2] }
    for _, c in ipairs(PD.CLASSIC_SOUNDS) do
        if mine[c.group] then m[#m + 1] = { key = c.key, label = c.label }; used[c.key] = true end
    end
    m[#m + 1] = { header = H[3] }
    for _, c in ipairs(PD.CLASSIC_SOUNDS) do
        if not used[c.key] then m[#m + 1] = { key = c.key, label = c.label } end
    end
    m[#m + 1] = { header = H[4] }
    for _, k in ipairs(PD.ALERT_GAME_SOUNDS) do m[#m + 1] = { key = k.key, label = k.label } end
    m[#m + 1] = { key = "none", label = "None (silent)" }
    menus[event] = m
    return m
end

----------------------------------------------------------------------
-- Settings (SavedVariables: settings.alertSounds[event] = choice,
-- settings.alertSoundsOff[event] = true; nil = default)
----------------------------------------------------------------------
local function S() return PD.db and PD.db.settings end
function PD.AlertSoundChoice(event)
    local e = EVENTS[event]
    if not e then return nil end
    local s = S()
    local c = s and s.alertSounds and s.alertSounds[event]
    if c and CHOICE_OK[c] then return c end
    return e.default
end
function PD.AlertSoundEnabled(event)
    local e = EVENTS[event]
    if not e then return false end
    local s = S()
    local off = s and s.alertSoundsOff and s.alertSoundsOff[event]
    if off == nil then return e.on end
    return not off
end
function PD.SetAlertSound(event, choice)
    local e, s = EVENTS[event], S()
    if not e or not s or not CHOICE_OK[choice] then return false end
    s.alertSounds = s.alertSounds or {}
    s.alertSounds[event] = (choice ~= e.default) and choice or nil
    if PD.AppearanceChanged then PD.AppearanceChanged("sound") end
    return true
end
function PD.SetAlertSoundEnabled(event, on)
    local e, s = EVENTS[event], S()
    if not e or not s then return false end
    s.alertSoundsOff = s.alertSoundsOff or {}
    on = on and true or false
    if on == e.on then s.alertSoundsOff[event] = nil else s.alertSoundsOff[event] = not on end
    return true
end
function PD.AlertChoiceLabel(choice) return CHOICE_OK[choice] or tostring(choice) end
function PD.AlertSoundChannel()
    local c = PD.GetSetting("soundChannel")
    return CHANNEL_OK[c] and c or "Master"
end

-- What a choice plays: "file", path | "kit", id | "none"
function PD.AlertSoundTarget(event, choice)
    choice = choice or PD.AlertSoundChoice(event)
    if not choice or choice == "none" then return "none" end
    local p = PATHS[event] and PATHS[event][choice]
    if p then return "file", p end
    local c = CLASSIC[choice]
    if c then return "file", c.path end
    local k = KITS[choice]
    if k then
        local id = (SOUNDKIT and SOUNDKIT[k.kit]) or k.id
        if type(id) ~= "number" or (issecretvalue and issecretvalue(id)) then id = k.id end
        return "kit", id
    end
    return "none"
end

----------------------------------------------------------------------
-- Router
----------------------------------------------------------------------
local lastByEvent = {}
for _, e in ipairs(PD.ALERT_EVENTS) do lastByEvent[e.key] = -1000 end
local lastAny = -1000
local GLOBAL_GAP = 0.3
PD.alertSoundStats = { played = 0, throttled = 0, muted = 0, last = nil, lastEvent = nil }
local stats = PD.alertSoundStats

local function Resting()
    local r = IsResting and IsResting()
    if r == true and not (issecretvalue and issecretvalue(r)) then return true end
    return (PD.IsInSanctuaryZone and PD.IsInSanctuaryZone()) and true or false
end

-- v4.5.1: PlaySoundFile(path, channel) -> willPlay, soundHandle. A file the
-- client does not know (new files added without a full game restart, or a
-- wrong path) returns false / nothing and plays NOTHING, so only a true
-- willPlay counts as played (a secret willPlay is treated as played).
local function Started(ok, willPlay)
    if not ok then return false end
    if issecretvalue and issecretvalue(willPlay) then return true end
    return willPlay and true or false
end
local raw = { ok = nil, willPlay = nil, handle = nil, err = nil }   -- last call, for /pd alerts debug
PD.alertSoundRaw = raw
local function CallFile(path, channel)
    if not PlaySoundFile then raw.ok, raw.willPlay, raw.handle, raw.err = false, nil, nil, "PlaySoundFile missing"; return false end
    local ok, willPlay, handle = pcall(PlaySoundFile, path, channel)
    raw.ok, raw.willPlay, raw.handle, raw.err = ok, willPlay, handle, (not ok) and willPlay or nil
    return Started(ok, willPlay)
end
local function CallKit(id, channel)
    if not PlaySound or type(id) ~= "number" then raw.ok, raw.willPlay, raw.handle, raw.err = false, nil, nil, "PlaySound missing or bad id"; return false end
    local ok, willPlay, handle = pcall(PlaySound, id, channel)
    raw.ok, raw.willPlay, raw.handle, raw.err = ok, willPlay, handle, (not ok) and willPlay or nil
    -- PlaySound may return nothing on some clients: no error = started
    if not ok then return false end
    if willPlay == false then return false end
    return true
end
PD.CUSTOM_SOUND_RESTART_MSG = "Custom sound files not loaded yet \226\128\148 fully restart WoW (not /reload) after installing new sound files."
local restartWarned = false
PD.alertFilesFailed = 0
local function FileFailed()
    PD.alertFilesFailed = PD.alertFilesFailed + 1
    if not restartWarned then
        restartWarned = true
        if PD.Print then PD.Print("|cffffcc00" .. PD.CUSTOM_SOUND_RESTART_MSG .. "|r", "important") end
    end
end
-- Returns started, usedFallback
local function Play(kind, target, channel, event)
    if kind == "file" then
        if CallFile(target, channel) then return true, false end
        FileFailed()
        local e = EVENTS[event]
        local fk = e and e.fallback and KITS[e.fallback]
        if fk then
            local id = (SOUNDKIT and SOUNDKIT[fk.kit]) or fk.id
            if type(id) ~= "number" or (issecretvalue and issecretvalue(id)) then id = fk.id end
            if CallKit(id, channel) then return true, true end
        end
        return false, false
    elseif kind == "kit" then
        return CallKit(target, channel), false
    end
    return false, false
end

-- Returns true when a sound was started; false plus a reason otherwise.
function PD.PlayAlert(event, force)
    local e = EVENTS[event]
    if not e then return false, "unknown event" end
    if not force then
        if PD.GetSetting("soundEnabled") == false then stats.muted = stats.muted + 1; return false, "sounds off" end
        if not PD.AlertSoundEnabled(event) then stats.muted = stats.muted + 1; return false, "event off" end
        if PD.GetSetting("soundMuteResting") and Resting() then stats.muted = stats.muted + 1; return false, "resting" end
        if PD.QuietBlocksSound and PD.QuietBlocksSound(event) then stats.muted = stats.muted + 1; return false, "quiet zone" end   -- v4.6.0
    end
    local now = GetTime()
    if not force then
        if now - lastAny < GLOBAL_GAP then stats.throttled = stats.throttled + 1; return false, "global throttle" end
        local gap = tonumber(PD.GetSetting("soundThrottle")) or 2
        if now - lastByEvent[event] < gap then stats.throttled = stats.throttled + 1; return false, "event throttle" end
    end
    local kind, target = PD.AlertSoundTarget(event)
    if kind == "none" then return false, "none" end
    lastAny, lastByEvent[event] = now, now
    local ok = Play(kind, target, PD.AlertSoundChannel(), event)
    if ok then
        stats.played = stats.played + 1
        stats.last, stats.lastEvent = target, event
    end
    return ok, kind, target
end

-- v4.5.1: preview for the Play buttons, the dropdowns and /pd alerts test.
-- Ignores EVERY gate (master switch, per-event switch, throttles, resting,
-- banner cooldowns) and always plays on the Master channel so a muted SFX /
-- Dialog slider cannot hide it. PD.PreviewSound(event [, choice]) or
-- PD.PreviewSound(choice) (a choice alone previews it for "spotted").
-- Returns started, kind, target, usedFallback; PD.lastPreview keeps the result.
PD.lastPreview = {}
function PD.PreviewSound(what, choice)
    local event = what
    if not EVENTS[event] then
        if CHOICE_OK[what] then choice, event = what, "spotted" else event = "spotted" end
    end
    choice = choice or PD.AlertSoundChoice(event)
    local kind, target = PD.AlertSoundTarget(event, choice)
    local lp = PD.lastPreview
    lp.event, lp.choice, lp.kind, lp.target, lp.channel = event, choice, kind, target, "Master"
    if kind == "none" then
        lp.started, lp.fallback = false, false
        return false, "none"
    end
    local started, fb = Play(kind, target, "Master", event)
    lp.started, lp.fallback = started, fb
    lp.willPlay, lp.handle, lp.err = raw.willPlay, raw.handle, raw.err
    return started, kind, target, fb
end
PD.PreviewAlertSound = PD.PreviewSound   -- 4.5.0 name

----------------------------------------------------------------------
-- Old API: PD.PlayAlertSound(kind, key, cooldown, channel) keeps its own
-- per-key cooldown and now plays through the router.
----------------------------------------------------------------------
local KIND_EVENT = {
    detected = "spotted", trap = "spotted", kill = "kill", death = "death", gank = "ganker", ganker = "ganker",
    targeted = "onyou", targeted_alliance_pvp = "onyou", threat = "onyou", ranged = "onyou",
    special = "ganker", resurrect = "rez",
}
function PD.AlertEventForKind(kind, key)
    if type(key) == "string" then
        if key == "revenge" then return "revenge" end
        if key == "camp-detected" then return "rescamp" end
        if key:find("^kos:") then return "kos" end
        if key:find(":stealth$") then return "stealth" end
    end
    return KIND_EVENT[kind] or "spotted"
end

local legacyLast = {}
local legacyN = 0
function PD.PlayAlertSound(kind, key, cooldown, channel)
    local now = GetTime()
    local k1 = kind or "threat"
    local k2 = key or "global"
    local byKind = legacyLast[k1]
    if not byKind then byKind = {}; legacyLast[k1] = byKind end
    local last = byKind[k2]
    if last and (now - last) < (cooldown or 20) then return false end
    if last == nil then
        legacyN = legacyN + 1
        if legacyN > 512 then for kk in pairs(legacyLast) do legacyLast[kk] = nil end legacyN = 0; byKind = {}; legacyLast[k1] = byKind end
    end
    byKind[k2] = now
    return (PD.PlayAlert(PD.AlertEventForKind(k1, key)))
end
function PD.PlayThreatAlertSound(kind, key, cooldown) return PD.PlayAlertSound(kind, key, cooldown) end
function PD.PlayEnemyDetectedSound() return (PD.PlayAlert("spotted")) end
-- Old ungated call (alert group -> its event, played now on the given channel).
function PD.PlayAddonSound(kind, channel)
    local event = PD.AlertEventForKind(kind)
    local k, target = PD.AlertSoundTarget(event)
    if k == "none" then return false end
    return (Play(k, target, CHANNEL_OK[channel] and channel or PD.AlertSoundChannel(), event))
end

----------------------------------------------------------------------
-- v4.5.3: the old sound "themes" are classic packs applied per event.
-- /pd sound <pack>, /pd sound set <group> <pack>, /pd theme and /pd assets
-- keep working, but they now write per-event choices (settings.alertSounds);
-- nothing reads settings.soundTheme / soundThemeOverrides for playback.
----------------------------------------------------------------------
local function EventsOfGroup(group, firstOnly)
    local out = {}
    for _, e in ipairs(PD.ALERT_EVENTS) do
        local gs = LEGACY_GROUPS[e.key]
        if gs then
            for i, g in ipairs(gs) do
                if g == group and (i == 1 or not firstOnly) then out[#out + 1] = e.key; break end
            end
        end
    end
    return out
end
function PD.GetAvailableSoundThemes()
    local t = { "builtin" }
    for p in pairs(PD.CLASSIC_SOUND_PACKS) do t[#t + 1] = p end
    table.sort(t)
    return t
end
function PD.IsValidSoundTheme(theme)
    if type(theme) ~= "string" then return false end
    return theme == "builtin" or PD.CLASSIC_SOUND_PACKS[theme] == true
end
local function ResetEvent(s, ev)
    if s.alertSounds then s.alertSounds[ev] = nil end
end
-- Apply a classic pack (or "builtin" = the addon defaults) to every event.
function PD.SetSoundTheme(theme)
    local s = S()
    if not s or not PD.IsValidSoundTheme(theme) then return false end
    for _, e in ipairs(PD.ALERT_EVENTS) do
        local g = LEGACY_GROUPS[e.key] and LEGACY_GROUPS[e.key][1]
        if theme == "builtin" then ResetEvent(s, e.key)
        elseif g then
            local c = PD.ClassicSoundFor(theme, g)
            if c then PD.SetAlertSound(e.key, c) end
        end
    end
    s.soundTheme, s.soundThemeOverrides = "builtin", {}
    if PD.AppearanceChanged then PD.AppearanceChanged("sound") end
    return true
end
function PD.SetSoundThemeOverride(group, theme)
    local s = S()
    if not s or not (PD.IsValidSoundGroup and PD.IsValidSoundGroup(group)) or not PD.IsValidSoundTheme(theme) then return false end
    local canonical = PD.GetAlertSoundGroup and PD.GetAlertSoundGroup(group) or group
    for _, ev in ipairs(EventsOfGroup(canonical)) do
        if theme == "builtin" then ResetEvent(s, ev)
        else
            local c = PD.ClassicSoundFor(theme, canonical)
            if c then PD.SetAlertSound(ev, c) end
        end
    end
    return true, canonical
end
function PD.ClearSoundThemeOverride(group)
    return PD.SetSoundThemeOverride(group, "builtin")
end
function PD.ClearAllSoundThemeOverrides() return true end
-- The pack an old alert group currently plays ("builtin" when it is not a classic sound).
function PD.GetConfiguredSoundTheme(group)
    local canonical = PD.GetAlertSoundGroup and PD.GetAlertSoundGroup(group) or group
    local ev = EventsOfGroup(canonical, true)[1] or EventsOfGroup(canonical)[1]
    local c = ev and CLASSIC[PD.AlertSoundChoice(ev)]
    return (c and c.pack ~= "original") and c.pack or "builtin"
end

-- One-time migration of the old theme settings (lossless where it mattered):
-- before 4.5.3 a legacy theme only played while NO per-event sound was set; in
-- that case every event gets the classic sound its old group played (theme or
-- per-group override; dropped duplicates map to their kept twin). Events the
-- user already set are never touched. Returns the number of events written.
function PD.MigrateLegacySoundSettings(s)
    if type(s) ~= "table" or s.soundMigrated453 then return 0 end
    local n = 0
    local theme = s.soundTheme
    local ov = type(s.soundThemeOverrides) == "table" and s.soundThemeOverrides or nil
    local hasOwn = type(s.alertSounds) == "table" and next(s.alertSounds) ~= nil
    if not hasOwn then
        for _, e in ipairs(PD.ALERT_EVENTS) do
            local g = LEGACY_GROUPS[e.key] and LEGACY_GROUPS[e.key][1]
            local t = g and ((ov and ov[g]) or theme)
            if type(t) == "string" and t ~= "builtin" then
                local c = PD.ClassicSoundFor(t, g)
                if c and c ~= e.default then
                    s.alertSounds = s.alertSounds or {}
                    s.alertSounds[e.key] = c
                    n = n + 1
                end
            end
        end
    end
    if type(theme) == "string" and theme ~= "builtin" then s.legacySoundTheme = theme end
    s.soundTheme, s.soundThemeOverrides = "builtin", {}
    s.soundMigrated453 = true
    PD.soundMigrationCount = n
    return n
end
if PD.RegisterLoadHook then
    PD.RegisterLoadHook("sound-settings-453", function()
        local n = PD.MigrateLegacySoundSettings(S())
        if n > 0 and PD.Print then
            PD.Print("Sounds: your old sound theme now lives in /pd config sounds (" .. n .. " alerts use Classic PD sounds).", "important")
        end
    end)
end

----------------------------------------------------------------------
-- /pd alerts
----------------------------------------------------------------------
PD.RegisterCommand("alerts", function(args)
    local sub, a, b = args[2] or "list", args[3], args[4]
    if sub == "list" then
        PD.Print("|cff00ccffAlert sounds|r (" .. (PD.GetSetting("soundEnabled") == false and "|cffff4040OFF|r" or "on")
            .. ", channel " .. PD.AlertSoundChannel() .. ", throttle " .. tostring(PD.GetSetting("soundThrottle")) .. " s"
            .. (PD.GetSetting("soundMuteResting") and ", muted while resting" or "") .. ")")
        for _, e in ipairs(PD.ALERT_EVENTS) do
            PD.Print(string.format("  %-8s %-28s %s%s", e.key, e.label, PD.AlertChoiceLabel(PD.AlertSoundChoice(e.key)),
                PD.AlertSoundEnabled(e.key) and "" or " |cff888888(off)|r"))
        end
        PD.Print("  /pd alerts test <event> [sound] | debug [event] | set <event> <chime|alarm|retro|none|kit:NAME> | on|off [event] | channel <Master|SFX|Dialog|Ambience> | config")
    elseif sub == "test" then
        local ok, kind, target, fb = PD.PreviewSound(a or "spotted", b)
        PD.Print("Alert sound " .. tostring(a or "spotted") .. ": " .. (ok and ((fb and "file did not play, played the game sound instead for " or "played ") .. tostring(target))
            or ("not played (" .. tostring(kind == "none" and "None selected" or (tostring(target) .. ": PlaySoundFile/PlaySound refused")) .. ")")))
    elseif sub == "debug" then
        PD.AlertSoundDebug(a)
    elseif sub == "set" then
        local choice = b
        if choice and choice:find("^kit:") then choice = "kit:" .. choice:sub(5):upper() end
        if PD.SetAlertSound(a, choice) then PD.Print("Alert sound " .. a .. " = " .. PD.AlertChoiceLabel(choice))
        else PD.Print("Usage: /pd alerts set <event> <chime|alarm|retro|none|kit:RAID_WARNING>  (/pd alerts list)") end
    elseif sub == "on" or sub == "off" then
        if a and EVENTS[a] then PD.SetAlertSoundEnabled(a, sub == "on") else PD.SetSetting("soundEnabled", sub == "on") end
        PD.Print("Alert sounds " .. (a or "(all)") .. ": " .. sub)
    elseif sub == "channel" then
        for _, c in ipairs(PD.ALERT_CHANNELS) do
            if a and c:lower() == a:lower() then PD.SetSetting("soundChannel", c); PD.Print("Alert sound channel: " .. c); return end
        end
        PD.Print("Usage: /pd alerts channel <Master|SFX|Dialog|Ambience>")
    elseif sub == "config" then
        if PD.OpenConfig then PD.OpenConfig("sounds") end
    else
        PD.Print("Usage: /pd alerts [list|test|set|on|off|channel|config]")
    end
end, { "  /pd alerts [list|test <event>|debug [event]|set <event> <sound>|on|off|channel] - Alert sounds (menu: /pd config sounds)" })

-- /pd alerts debug [event]: what the preview resolves to and what the client
-- returned, plus a direct call per own-sound file of that event.
local function V(x)
    if issecretvalue and issecretvalue(x) then return "<secret>" end
    return tostring(x)
end
function PD.AlertSoundDebug(event)
    if not EVENTS[event] then event = "spotted" end
    local choice = PD.AlertSoundChoice(event)
    local kind, target = PD.AlertSoundTarget(event, choice)
    PD.Print("|cff00ccffAlert sound debug|r event=" .. event .. " choice=" .. tostring(choice) .. " kind=" .. tostring(kind))
    PD.Print("  resolved: " .. tostring(target))
    PD.Print("  channel setting: " .. PD.AlertSoundChannel() .. " (previews always use Master); master switch "
        .. (PD.GetSetting("soundEnabled") == false and "OFF" or "on") .. ", event " .. (PD.AlertSoundEnabled(event) and "on" or "OFF"))
    PD.Print("  PlaySoundFile: " .. type(PlaySoundFile) .. ", PlaySound: " .. type(PlaySound) .. ", files failed this session: " .. PD.alertFilesFailed)
    for _, v in ipairs(PD.ALERT_VARIANTS) do
        local path = PATHS[event][v]
        local ok, willPlay, handle = false, nil, nil
        if PlaySoundFile then ok, willPlay, handle = pcall(PlaySoundFile, path, "Master") end
        if ok and handle and StopSound and not (issecretvalue and issecretvalue(handle)) then pcall(StopSound, handle) end
        PD.Print(string.format("  PlaySoundFile(%s, Master) -> ok=%s willPlay=%s handle=%s", path, V(ok), V(willPlay), V(handle)))
    end
    local started, k2, t2, fb = PD.PreviewSound(event)
    PD.Print("  preview: started=" .. V(started) .. " kind=" .. tostring(k2) .. " target=" .. tostring(t2) .. " fallback=" .. tostring(fb)
        .. " willPlay=" .. V(raw.willPlay) .. " handle=" .. V(raw.handle) .. (raw.err and (" error=" .. tostring(raw.err)) or ""))
    if PD.alertFilesFailed > 0 or (started and fb) then PD.Print("  |cffffcc00" .. PD.CUSTOM_SOUND_RESTART_MSG .. "|r") end
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Sounds.lua") end end
