

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before Utils.lua!") end

local IsSecretValue = issecretvalue

local function IsUsableIdentity(value)
    return not (IsSecretValue and IsSecretValue(value)) and value ~= nil
end

local function GetItemInfoCompat(item)
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    if type(getItemInfo) ~= "function" then
        return nil
    end
    return getItemInfo(item)
end

local function CanonicalPlayerGUID(guid)
    if not IsUsableIdentity(guid) then return nil end
    return (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or string.upper(guid)
end

function PD.GetCanonicalPlayerGUID(guid)
    return CanonicalPlayerGUID(guid)
end

-- Helper to display level or ?? if unit is too high
function PD.DisplayLevel(unit)
    local lvl = UnitLevel(unit)
    if lvl == -1 then
        return "??"
    end
    return lvl
end

----------------------------------------------------------------------
-- GUID-based player data access (PRIMARY SYSTEM)
----------------------------------------------------------------------

-- Get player data by GUID (preferred) or name (fallback)
function PD.GetPlayerData(nameOrGuid)
    if not IsUsableIdentity(nameOrGuid) then return nil end

    -- Try as GUID first
    local guid = CanonicalPlayerGUID(nameOrGuid)
    if guid and PD.playersByGUID[guid] then
        return PD.playersByGUID[guid], guid
    end

    -- Try as name, convert to GUID
    guid = PD.guidByName[nameOrGuid]
    if guid and PD.playersByGUID[guid] then
        return PD.playersByGUID[guid], guid
    end

    -- Legacy fallback
    if PD.recentEnemies[nameOrGuid] then
        return PD.recentEnemies[nameOrGuid], PD.recentEnemies[nameOrGuid].guid
    end
    if PD.friendlyPlayers[nameOrGuid] then
        return PD.friendlyPlayers[nameOrGuid], PD.friendlyPlayers[nameOrGuid].guid
    end

    return nil, nil
end

-- Get GUID from name
function PD.GetGuidFromName(name)
    if not IsUsableIdentity(name) then return nil end
    return CanonicalPlayerGUID(PD.guidByName[name])
end

-- Get name from GUID
function PD.GetNameFromGuid(guid)
    local data = PD.playersByGUID[CanonicalPlayerGUID(guid)]
    return data and data.name or nil
end

----------------------------------------------------------------------
-- Print functions
----------------------------------------------------------------------
----------------------------------------------------------------------
-- v4.4.0: ONE categorized chat router. Every addon chat line goes through
-- PD.Chat(category, msg). Categories:
--   "error"     always printed (errors, failures)
--   "reply"     always printed (answers to a /pd command the user typed)
--   "system"    always printed (login line)
--   "important" printed at chat level Important (default) and Everything:
--               kills, deaths, revenge, KOS sighting, gank encounter summary
--   "info"      printed only at chat level Everything (detection spam:
--               spotted / targeted / threat / scan lines)
-- Setting "chatLevel" = "none" | "important" (default) | "all".
----------------------------------------------------------------------
PD.CHAT_LEVELS = { none = 0, important = 1, all = 2 }
PD.CHAT_CATEGORY_MIN = { error = -1, reply = -1, system = -1, important = 1, info = 2 }
PD._inCommand = PD._inCommand or 0
PD.chatStats = PD.chatStats or { shown = 0, suppressed = 0, byCategory = {} }

function PD.GetChatLevel()
    local lvl = PD.GetSetting and PD.GetSetting("chatLevel")
    if type(lvl) ~= "string" or not PD.CHAT_LEVELS[lvl] then lvl = "important" end
    return lvl
end

-- Default category for a bare PD.Print(): a reply while a /pd command runs,
-- an error when the text says so, otherwise detection/info chatter.
function PD.ChatDefaultCategory(msg)
    if (PD._inCommand or 0) > 0 then return "reply" end
    local s = type(msg) == "string" and msg:lower() or ""
    if s:find("error", 1, true) or s:find("failed", 1, true) then return "error" end
    return "info"
end

function PD.ChatAllows(category)
    local need = PD.CHAT_CATEGORY_MIN[category]
    if need == nil then need = 2 end
    if need < 0 then return true end
    return (PD.CHAT_LEVELS[PD.GetChatLevel()] or 1) >= need
end

function PD.Chat(category, msg, prefix)
    category = category or PD.ChatDefaultCategory(msg)
    local st = PD.chatStats
    st.byCategory[category] = (st.byCategory[category] or 0) + 1
    if not PD.ChatAllows(category) then
        st.suppressed = st.suppressed + 1
        return false
    end
    st.shown = st.shown + 1
    local line = (prefix or "|cff00ff00[PD]|r ") .. tostring(msg)
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(line)
    elseif print then
        print(line)
    end
    return true
end

function PD.Print(msg, category)
    return PD.Chat(category or PD.ChatDefaultCategory(msg), msg)
end
-- (through PD.Print, so anything that wraps PD.Print sees every line)
function PD.ChatImportant(msg) return PD.Print(msg, "important") end
function PD.ChatError(msg) return PD.Print(msg, "error") end
function PD.Reply(msg) return PD.Print(msg, "reply") end

-- Run fn as a command: every bare PD.Print inside counts as a reply.
function PD.RunAsCommand(fn, ...)
    PD._inCommand = (PD._inCommand or 0) + 1
    local ok, err = pcall(fn, ...)
    PD._inCommand = math.max(0, (PD._inCommand or 1) - 1)
    if not ok then error(err, 0) end
end

function PD.Debug(msg)
    if PD.debugMode then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff8800[PD-DEBUG]|r " .. tostring(msg))
    end
end

----------------------------------------------------------------------
-- Name normalization / alias helpers
----------------------------------------------------------------------
function PD.NormalizePlayerName(name)
    if not name then return nil end
    local s = tostring(name):gsub("^%s+", ""):gsub("%s+$", "")
    if PD.CleanName then s = PD.CleanName(s) or "" end   -- v4.5.10: quotes dropped, spaces collapsed
    if s == "" then return nil end
    return s
end

function PD.GetPlayerNameAliases(name)
    local n = PD.NormalizePlayerName(name)
    if not n then return nil end
    local short = (PD.SplitName and PD.SplitName(n)) or n:match("^[^-]+") or n   -- v4.5.10: full name, no realm suffix
    local aliases = {
        n,
        short,
        string.lower(n),
        string.lower(short),
    }
    return aliases
end

local function BuildAliasSet(name)
    local set = {}
    local aliases = PD.GetPlayerNameAliases(name)
    if not aliases then return set end
    for _, a in ipairs(aliases) do
        set[a] = true
    end
    return set
end

-- v4.4.1: the direct hit (the hot path, e.g. KOS lookups per plate) allocates nothing; the alias
-- set is only built when the direct lookups miss.
local function IsEnemyRecord(rec)
    return type(rec) == "table" and rec.isEnemy == true
end
function PD.FindSeenEnemyByName(name)
    if name == nil or (issecretvalue and issecretvalue(name)) then return nil, nil end
    local direct = PD.recentEnemies and PD.recentEnemies[name]
    if IsEnemyRecord(direct) then
        return direct, direct.guid
    end
    local g = PD.guidByName and PD.guidByName[name]
    if g and PD.playersByGUID and IsEnemyRecord(PD.playersByGUID[g]) then
        return PD.playersByGUID[g], g
    end

    local aliasSet = BuildAliasSet(name)
    if not next(aliasSet) then return nil, nil end

    -- Try exact and short names through guidByName.
    if PD.guidByName then
        for alias, _ in pairs(aliasSet) do
            local guid = PD.guidByName[alias]
            if guid and PD.playersByGUID and PD.playersByGUID[guid] then
                return PD.playersByGUID[guid], guid
            end
        end
    end

    -- Fallback: case-insensitive alias match across seen enemies.
    if PD.recentEnemies then
        for enemyName, enemy in pairs(PD.recentEnemies) do
            local n = enemyName and tostring(enemyName)
            local short = n and (n:match("^[^-]+") or n) or nil
            if IsEnemyRecord(enemy) and ((n and aliasSet[n]) or (short and aliasSet[short])
                or (n and aliasSet[string.lower(n)]) or (short and aliasSet[string.lower(short)])) then
                return enemy, enemy.guid
            end
        end
    end

    -- Fallback: match against playersByGUID names (enemies only: this table also holds friendlies).
    if PD.playersByGUID then
        for guid, enemy in pairs(PD.playersByGUID) do
            local n = enemy and enemy.name
            local short = n and (n:match("^[^-]+") or n) or nil
            if IsEnemyRecord(enemy) and ((n and aliasSet[n]) or (short and aliasSet[short])
                or (n and aliasSet[string.lower(n)]) or (short and aliasSet[string.lower(short)])) then
                return enemy, guid
            end
        end
    end

    return nil, nil
end

----------------------------------------------------------------------
-- Non-blocking top-screen alert modal
----------------------------------------------------------------------
PD.topAlertQueue = PD.topAlertQueue or {}
PD.topAlertActive = PD.topAlertActive or false
PD.topAlertThrottle = PD.topAlertThrottle or {}
PD.threatSoundThrottle = PD.threatSoundThrottle or {}

local SOUND_GROUP_ORDER = {
    "detected", "kill", "death", "gank", "targeted", "threat", "special", "trap", "resurrect"
}

function PD.GetAlertSoundGroup(kind)
    local groups = PD.ALERT_SOUND_GROUPS or {}
    return groups[kind] or "threat"
end

function PD.IsValidSoundGroup(group)
    if not group then return false end
    if PD.DEFAULT_SOUND_GROUP_STYLES and PD.DEFAULT_SOUND_GROUP_STYLES[group] then
        return true
    end
    local groups = PD.ALERT_SOUND_GROUPS or {}
    return groups[group] ~= nil
end

function PD.GetSoundGroupOrder()
    return SOUND_GROUP_ORDER
end

function PD.GetAvailableTextureThemes()
    local themes = { "builtin" }
    for themeName in pairs(PD.TEXTURE_THEME_FOLDERS or {}) do
        themes[#themes + 1] = themeName
    end
    table.sort(themes)
    return themes
end

function PD.IsValidTextureTheme(theme)
    if not theme then return false end
    if theme == "builtin" then return true end
    return PD.TEXTURE_THEME_FOLDERS and PD.TEXTURE_THEME_FOLDERS[theme] ~= nil
end

function PD.GetConfiguredTextureTheme()
    local settings = PD.db and PD.db.settings
    if settings and settings.textureTheme then
        return settings.textureTheme
    end
    return PD.DEFAULT_TEXTURE_THEME or "builtin"
end

function PD.SetTextureTheme(theme)
    if not PD.IsValidTextureTheme or not PD.IsValidTextureTheme(theme) then
        return false
    end
    PD.db.settings = PD.db.settings or {}
    PD.db.settings.textureTheme = theme
    return true
end

-- Sound side: the classic packs from Sounds.lua (PD.IsValidSoundTheme).
function PD.GetAvailableUnifiedThemes()
    local out = { "builtin" }
    local textureThemes = PD.TEXTURE_THEME_FOLDERS or {}
    for themeName in pairs(textureThemes) do
        if PD.IsValidSoundTheme and PD.IsValidSoundTheme(themeName) then
            out[#out + 1] = themeName
        end
    end
    table.sort(out)
    return out
end

function PD.IsValidUnifiedTheme(theme)
    if theme == "builtin" then return true end
    return (PD.IsValidTextureTheme and PD.IsValidTextureTheme(theme))
        and (PD.IsValidSoundTheme and PD.IsValidSoundTheme(theme))
end

function PD.SetUnifiedTheme(theme, clearOverrides)
    if not PD.IsValidUnifiedTheme or not PD.IsValidUnifiedTheme(theme) then
        return false
    end
    if PD.SetTextureTheme then
        PD.SetTextureTheme(theme)
    end
    if PD.SetSoundTheme then
        PD.SetSoundTheme(theme)
    end
    if clearOverrides and PD.ClearAllSoundThemeOverrides then
        PD.ClearAllSoundThemeOverrides()
    end
    return true
end

function PD.ResolveTexturePath(textureKey, builtinPath)
    local theme = PD.GetConfiguredTextureTheme and PD.GetConfiguredTextureTheme() or "builtin"
    if theme ~= "builtin" then
        local folder = PD.TEXTURE_THEME_FOLDERS and PD.TEXTURE_THEME_FOLDERS[theme]
        local fileName = PD.ALERT_TEXTURE_FILES and PD.ALERT_TEXTURE_FILES[textureKey]
        if folder and fileName then
            return folder .. "\\" .. fileName
        end
    end
    return builtinPath or ((PD.BUILTIN_TEXTURES and PD.BUILTIN_TEXTURES[textureKey]) or nil)
end

local function EnsureTopAlertFrame()
    if PD.topAlertFrame then
        return PD.topAlertFrame
    end

    local f = CreateFrame("Frame", "PlayerDetectorTopAlertFrame", UIParent)
    f:SetSize(560, 46)
    f:SetPoint("TOP", UIParent, "TOP", 0, -70)
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel(800)
    f:SetClampedToScreen(true)
    f:EnableMouse(false)
    f:Hide()

    -- Background fill works on all clients without BackdropTemplate support.
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.bg:SetColorTexture(0.02, 0.02, 0.02, 0.82)

    -- Accent bars approximate a border without relying on SetBackdrop.
    f.topBar = f:CreateTexture(nil, "BORDER")
    f.topBar:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.topBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    f.topBar:SetHeight(2)

    f.bottomBar = f:CreateTexture(nil, "BORDER")
    f.bottomBar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)
    f.bottomBar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    f.bottomBar:SetHeight(2)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.title:SetPoint("TOP", f, "TOP", 0, -8)

    f.subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.subtitle:SetPoint("TOP", f.title, "BOTTOM", 0, -4)

    PD.topAlertFrame = f
    return f
end

local function PumpTopAlertQueue()
    if PD.topAlertActive then return end
    if #PD.topAlertQueue == 0 then return end

    local nextAlert = table.remove(PD.topAlertQueue, 1)
    if not nextAlert then return end

    local frame = EnsureTopAlertFrame()
    local color = nextAlert.color or { 1, 0.25, 0.25 }
    if frame.topBar then frame.topBar:SetColorTexture(color[1], color[2], color[3], 0.95) end
    if frame.bottomBar then frame.bottomBar:SetColorTexture(color[1], color[2], color[3], 0.95) end
    frame.title:SetText(nextAlert.title or "Enemy Alert")
    frame.title:SetTextColor(color[1], color[2], color[3])
    frame.subtitle:SetText(nextAlert.subtitle or "")
    frame.subtitle:SetTextColor(1, 1, 1)
    frame:SetAlpha(1)
    frame:Show()

    PD.topAlertActive = true
    C_Timer.After(nextAlert.duration or 3.0, function()
        if frame then frame:Hide() end
        PD.topAlertActive = false
        PumpTopAlertQueue()
    end)
end

function PD.ShowTopAlert(key, title, subtitle, color, cooldown, duration)
    local now = time()
    if key then
        local last = PD.topAlertThrottle[key]
        if last and (now - last) < (cooldown or 20) then
            return
        end
        PD.topAlertThrottle[key] = now
    end

    table.insert(PD.topAlertQueue, {
        title = title,
        subtitle = subtitle,
        color = color,
        duration = duration or 3.0,
    })
    if PD.debugMode then PD.Debug("TopAlert queued: " .. tostring(title) .. " | " .. tostring(subtitle)) end
    PumpTopAlertQueue()
end

----------------------------------------------------------------------
-- Toxic/special-alert matching helpers
----------------------------------------------------------------------
local function BuildToxicLookupNames(name)
    local names = {}
    local aliases = PD.GetPlayerNameAliases(name)
    if aliases then
        for _, a in ipairs(aliases) do
            names[a] = true
        end
    end
    -- v4.5.10: entries saved by 4.5.9 and older hold the first name only
    local base = PD.SplitName and PD.SplitName(name)
    local first = base and string.match(base, "^(%S+)%s+%S")
    if first then names[first] = true; names[string.lower(first)] = true end
    return names
end

function PD.GetToxicRecord(name, guid)
    if not PD.db or not PD.db.toxicPlayers then
        return nil, nil
    end

    local toxicPlayers = PD.db.toxicPlayers
    local normalizedGuid = guid and ((PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or guid) or nil

    if normalizedGuid and toxicPlayers[normalizedGuid] then
        return toxicPlayers[normalizedGuid], normalizedGuid
    end
    if guid and toxicPlayers[guid] then
        return toxicPlayers[guid], guid
    end

    -- v4.4.1: a name already known NOT to be on the list (for this list
    -- version) skips the alias scan. Transient cache, wiped past 256 names.
    local miss = PD.toxicMissCache
    if not miss or miss.src ~= toxicPlayers or miss.gen ~= (PD.toxicGen or 0) then
        miss = { src = toxicPlayers, gen = PD.toxicGen or 0, n = 0, names = {} }
        PD.toxicMissCache = miss
    end
    local cacheable = guid ~= nil and type(name) == "string" and not (issecretvalue and issecretvalue(name))
    if cacheable and miss.names[name] then return nil, nil end
    local found, foundKey = PD.GetToxicRecordSlow(toxicPlayers, name)
    if found then return found, foundKey end
    if cacheable then
        if miss.n >= 256 then miss.names = {}; miss.n = 0 end
        miss.names[name] = true
        miss.n = miss.n + 1
    end
    return nil, nil
end

function PD.GetToxicRecordSlow(toxicPlayers, name)
    local lookup = BuildToxicLookupNames(name)
    for k, rec in pairs(toxicPlayers) do
        if type(k) == "string" and lookup[k] then
            return rec, k
        end
        if rec and rec.name and lookup[rec.name] then
            return rec, k
        end
        if rec and rec.aliases then
            for alias, _ in pairs(rec.aliases) do
                if lookup[alias] then
                    return rec, k
                end
            end
        end
    end

    -- Last fallback: try resolving seen enemy by name and match by GUID key.
    local _, seenGuid = PD.FindSeenEnemyByName(name)
    local seenNorm = seenGuid and ((PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(seenGuid)) or seenGuid) or nil
    if seenNorm and toxicPlayers[seenNorm] then
        return toxicPlayers[seenNorm], seenNorm
    end

    return nil, nil
end

----------------------------------------------------------------------
-- Color helper
----------------------------------------------------------------------
function PD.ColorText(text, r, g, b)
    return string.format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, text)
end

----------------------------------------------------------------------
-- Class color
----------------------------------------------------------------------
local classColorCache = {}
function PD.GetClassColor(class)
    if class == nil then return "|cffffffff" end
    local s = classColorCache[class]
    if s then return s end
    local colors = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if colors then
        s = string.format("|cff%02x%02x%02x", colors.r * 255, colors.g * 255, colors.b * 255)
        if type(class) == "string" and #class < 24 then classColorCache[class] = s end   -- bounded: class tokens only
        return s
    end
    return "|cffffffff"
end

----------------------------------------------------------------------
-- Threat color based on score
----------------------------------------------------------------------
function PD.GetThreatColor(score)
    if score >= 8 then
        return "|cffFF0000"  -- Red (Extreme)
    elseif score >= 6 then
        return "|cffFF8800"  -- Orange (High)
    elseif score >= 4 then
        return "|cffFFFF00"  -- Yellow (Medium)
    else
        return "|cff00FF00"  -- Green (Low)
    end
end

----------------------------------------------------------------------
-- Check if unit is enemy player (opposite faction)
----------------------------------------------------------------------
-- v4.3.6: every unit query here is secret-safe (UnitIsUnit can be a secret
-- when unit comparison is restricted; a secret/failed answer is "unknown").
local function SafeBool(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or (IsSecretValue and IsSecretValue(v)) then return nil end
    return v and true or false
end
local function SafeValue(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or (IsSecretValue and IsSecretValue(v)) or v == nil then return nil end
    return v
end

function PD.IsEnemyPlayer(unit)
    if not SafeBool(UnitExists, unit) then return false end
    if not SafeBool(UnitIsPlayer, unit) then return false end

    -- Never consider ourselves an enemy
    if SafeBool(UnitIsUnit, unit, "player") then return false end
    -- v4.5.7: party / raid members are never enemies (cross-faction groups included)
    if PD.IsGroupMember and PD.IsGroupMember(unit) then return false end

    local playerFaction = SafeValue(UnitFactionGroup, "player")
    local unitFaction = SafeValue(UnitFactionGroup, unit)

    -- Opposite-faction players can read as neutral in sanctuary/capital contexts.
    if playerFaction and unitFaction then
        return playerFaction ~= unitFaction
    end

    -- Fallback: reaction 1-2 = hostile, 3-4 = neutral, 5+ = friendly.
    local reaction = SafeValue(UnitReaction, unit, "player")
    if type(reaction) == "number" then
        return reaction <= 2
    end

    if SafeBool(UnitCanAttack, "player", unit) then return true end
    return SafeBool(UnitIsEnemy, unit, "player") or false
end

----------------------------------------------------------------------
-- Check if unit is friendly player (same faction)
----------------------------------------------------------------------
function PD.IsFriendlyPlayer(unit)
    if not SafeBool(UnitExists, unit) then return false end
    if not SafeBool(UnitIsPlayer, unit) then return false end

    -- Skip ourselves
    if SafeBool(UnitIsUnit, unit, "player") then return false end
    if PD.IsGroupMember and PD.IsGroupMember(unit) then return true end

    local playerFaction = SafeValue(UnitFactionGroup, "player")
    local unitFaction = SafeValue(UnitFactionGroup, unit)
    if playerFaction and unitFaction then
        return playerFaction == unitFaction
    end

    local reaction = SafeValue(UnitReaction, unit, "player")
    if type(reaction) == "number" then
        return reaction >= 5
    end

    return not (SafeBool(UnitIsEnemy, unit, "player") or false)
end

----------------------------------------------------------------------
-- v4.5.7: who may be recorded as having killed us
-- A killer must be an enemy player: a real player, hostile, not us, not a
-- party/raid member, not a same-faction player outside FFA (duels are not
-- ganks). Unknown (secret) hostility is never eligible.
----------------------------------------------------------------------
PD.groupMembers = PD.groupMembers or { byGuid = {}, byName = {} }
local GROUP_UNITS = {}
for i = 1, 4 do GROUP_UNITS[#GROUP_UNITS + 1] = "party" .. i end
for i = 1, 40 do GROUP_UNITS[#GROUP_UNITS + 1] = "raid" .. i end
local NAMEPLATE_UNITS = {}
for i = 1, 40 do NAMEPLATE_UNITS[#NAMEPLATE_UNITS + 1] = "nameplate" .. i end

local function CanonicalGuid(guid)
    if type(guid) ~= "string" or guid == "" then return nil end
    if IsSecretValue and IsSecretValue(guid) then return nil end
    if PD.GetCanonicalPlayerGUID then
        return PD.GetCanonicalPlayerGUID(guid)
    end
    return string.upper(guid)
end

function PD.RefreshGroupRoster()
    local byGuid, byName = {}, {}
    local function note(unit)
        if not SafeBool(UnitExists, unit) then return end
        local g = SafeValue(UnitGUID, unit)
        local key = CanonicalGuid(g)
        if key then byGuid[key] = unit end
        local n = SafeValue(UnitName, unit)
        if type(n) == "string" and n ~= "" then
            local short = string.match(n, "^[^-]+") or n
            byName[string.lower(n)] = unit
            byName[string.lower(short)] = unit
        end
    end
    note("player")
    for i = 1, #GROUP_UNITS do note(GROUP_UNITS[i]) end
    PD.groupMembers.byGuid = byGuid
    PD.groupMembers.byName = byName
    PD.groupMembers.at = GetTime and GetTime() or 0
end

-- unit, guid and/or name. Secret / missing answers do not count as "in the group".
function PD.IsGroupMember(unit, guid, name)
    if type(unit) == "string" then
        if SafeBool(UnitInParty, unit) == true then return true end
        if UnitInRaid and SafeValue(UnitInRaid, unit) ~= nil then
            -- UnitInRaid returns a raid index (number) or nil; a number means in the raid
            local idx = SafeValue(UnitInRaid, unit)
            if type(idx) == "number" or idx == true then return true end
        end
        -- Compare against roster tokens without building a table
        if SafeBool(UnitExists, unit) then
            for i = 1, #GROUP_UNITS do
                if SafeBool(UnitIsUnit, unit, GROUP_UNITS[i]) == true then return true end
            end
        end
    end
    local key = CanonicalGuid(guid)
    if key then
        if IsGUIDInGroup and SafeBool(IsGUIDInGroup, guid) == true then return true end
        local gm = PD.groupMembers
        if gm and gm.byGuid and gm.byGuid[key] then return true end
        if PD.playerGUID and key == CanonicalGuid(PD.playerGUID) then return true end
    end
    -- Name lookup only when we have no GUID (the GUID roster is authoritative).
    -- string.lower / string.match allocate, so this is not on the RecordEnemy path.
    if (not key) and type(name) == "string" and name ~= "" and not (IsSecretValue and IsSecretValue(name)) then
        local gm = PD.groupMembers
        if gm and gm.byName then
            local short = string.match(name, "^[^-]+") or name
            if gm.byName[string.lower(name)] or gm.byName[string.lower(short)] then return true end
        end
    end
    return false
end

function PD.FindUnitTokenForGUID(guid)
    local key = CanonicalGuid(guid)
    if not key then return nil end
    local function same(unit)
        if SafeBool(UnitExists, unit) ~= true then return false end
        local g = CanonicalGuid(SafeValue(UnitGUID, unit))
        return g == key
    end
    if same("target") then return "target" end
    if same("focus") then return "focus" end
    if same("mouseover") then return "mouseover" end
    for i = 1, #GROUP_UNITS do
        if same(GROUP_UNITS[i]) then return GROUP_UNITS[i] end
    end
    local plates = PD.PLATE_TOKENS or NAMEPLATE_UNITS
    for i = 1, #plates do if same(plates[i]) then return plates[i] end end
    return nil
end

-- reason is a short tag for tests / debug (never shown as a player-facing error).
-- snap is the flags to store on a candidate at sighting time (no new tables on the
-- ineligible path except the returned false).
function PD.IsEligibleKiller(unit, guid, name)
    local key = CanonicalGuid(guid)
    if (not key) and type(unit) == "string" then
        key = CanonicalGuid(SafeValue(UnitGUID, unit))
    end
    if (not name or name == "") and type(unit) == "string" then
        name = SafeValue(UnitName, unit)
    end

    -- GUID kind: only a Player- GUID can be a killer. Pet / Creature / Vehicle never.
    if key then
        -- key is already canonical (upper-case); do not string.upper again
        if string.find(key, "^PET%-") or string.find(key, "^CREATURE%-") or string.find(key, "^VEHICLE%-") then
            return false, "npc-guid"
        end
        if not string.find(key, "^PLAYER%-") then
            return false, "not-player-guid"
        end
    end

    -- Us
    if key and PD.playerGUID and key == CanonicalGuid(PD.playerGUID) then
        return false, "self"
    end
    if type(unit) == "string" and SafeBool(UnitIsUnit, unit, "player") == true then
        return false, "self"
    end

    -- Party / raid (live unit, GUID in the roster, or name in the roster)
    if PD.IsGroupMember(unit, key or guid, name) then
        return false, "group"
    end

    -- Known friendly (recorded earlier, including same-faction scans)
    if key and PD.playersByGUID and PD.playersByGUID[key] and PD.playersByGUID[key].isEnemy == false then
        return false, "known-friendly"
    end
    if type(name) == "string" and PD.friendlyPlayers and PD.friendlyPlayers[name] then
        return false, "known-friendly"
    end

    -- Callers that only have a GUID (Death Recap) should pass
    -- PD.FindUnitTokenForGUID(guid) as unit so a duel opponent still on
    -- target is classified correctly. This function does not search plates
    -- itself: RecordEnemy / NoteKillerCandidate run on the hot path.
    local exists = type(unit) == "string" and SafeBool(UnitExists, unit) == true
    if exists then
        if SafeBool(UnitIsPlayer, unit) ~= true then
            return false, "not-player"
        end
        if SafeBool(UnitIsFriend, "player", unit) == true then
            return false, "friend"
        end
        local canAttack = SafeBool(UnitCanAttack, "player", unit)
        local isEnemy = SafeBool(UnitIsEnemy, "player", unit)
        -- v4.5.7: a secret or missing hostility answer is not eligible, even
        -- when we know the factions differ. We only accept a definite hostile.
        if canAttack ~= true and isEnemy ~= true then
            return false, "hostility-unknown"
        end
        local pf, uf = SafeValue(UnitFactionGroup, "player"), SafeValue(UnitFactionGroup, unit)
        local ffa = SafeBool(UnitIsPVPFreeForAll, "player") == true or SafeBool(UnitIsPVPFreeForAll, unit) == true
        if pf and uf and pf == uf and not ffa then
            -- Same faction and we can attack them: a duel, not a gank.
            if canAttack == true or isEnemy == true then
                return false, "duel"
            end
            return false, "same-faction"
        end
        return true, "ok"
    end

    -- No living unit (the nameplate is often gone at death): use stored flags.
    if key and PD.playersByGUID and PD.playersByGUID[key] then
        local rec = PD.playersByGUID[key]
        if rec.isEnemy == false then return false, "known-friendly" end
        if rec.eligibleKiller == false then return false, rec.eligibleReason or "stored-ineligible" end
        if rec.eligibleKiller == true then return true, "stored" end
        if rec.isEnemy == true then return true, "stored-enemy" end
    end
    if key and PD.killerCandidates and PD.killerCandidates[key] then
        local c = PD.killerCandidates[key]
        if c.eligible == false then return false, c.reason or "stored-ineligible" end
        if c.eligible == true then return true, "stored-candidate" end
    end

    -- Never seen this Player- GUID: eligible only when it is not us, not in
    -- the group and not a known friendly (a stealth ganker we never plated).
    if key then
        return true, "unseen-player"
    end
    return false, "unknown"
end

-- Stamp the flags we will need when the unit is gone. No extra tables per
-- ineligible call: we write onto the existing player record when we have one,
-- and reuse a slot in the candidate ring otherwise.
PD.killerCandidates = PD.killerCandidates or {}
function PD.NoteKillerCandidate(unit, guid, name)
    local ok, reason = PD.IsEligibleKiller(unit, guid, name)
    local key = CanonicalGuid(guid)
    if (not key) and type(unit) == "string" then key = CanonicalGuid(SafeValue(UnitGUID, unit)) end
    if not key then return ok, reason end
    local rec = PD.playersByGUID and PD.playersByGUID[key]
    if rec then
        rec.eligibleKiller = ok and true or false
        rec.eligibleReason = reason
        rec.faction = rec.faction or (unit and SafeValue(UnitFactionGroup, unit))
        rec.hostilityAt = (time and time()) or rec.hostilityAt or 0
        -- Do not also keep a killerCandidates row: that map would grow with
        -- every new enemy (the 2-hour session) and is redundant when we have rec.
        return ok, reason
    end
    -- Unrecorded GUID (e.g. a recap-only sighting): reuse one of 32 slots.
    local c = PD.killerCandidates[key]
    if not c then
        local list = PD.killerCandidateList
        if not list then list = {}; PD.killerCandidateList = list end
        if #list >= 32 then
            c = list[1]
            for i = 1, 31 do list[i] = list[i + 1] end
            list[32] = c
            if c.guid and c.guid ~= key then PD.killerCandidates[c.guid] = nil end
            c.guid, c.name, c.eligible, c.reason, c.faction, c.at = key, nil, nil, nil, nil, nil
        else
            c = { guid = key }
            list[#list + 1] = c
        end
        PD.killerCandidates[key] = c
    end
    c.name = (type(name) == "string" and name) or c.name
    c.eligible, c.reason, c.at = ok and true or false, reason, time and time() or 0
    c.faction = (unit and SafeValue(UnitFactionGroup, unit)) or c.faction
    return ok, reason
end

function PD.CountedKilledUs(rec)
    if type(rec) ~= "table" then return 0 end
    local n = tonumber(rec.killedUs) or 0
    local flagged = tonumber(rec.killedUsFlagged) or 0
    if flagged > n then return 0 end
    return n - flagged
end


----------------------------------------------------------------------
-- Record enemy player with all available info
----------------------------------------------------------------------
local function GetHistoricalFirstSeen(guid, name)
    if not (PD and PD.GetPvPRecordByGuidOrName) then return nil, nil end
    local rec = PD.GetPvPRecordByGuidOrName(guid, name)
    if not rec then return nil, nil end
    return tonumber(rec.firstSeenAt), rec.firstSeenZone
end

local function GetHistoricalKnownLevel(guid, name)
    if not (PD and PD.GetPvPRecordByGuidOrName) then return nil end
    local rec = PD.GetPvPRecordByGuidOrName(guid, name)
    if not rec then return nil end
    local knownLevel = tonumber(rec.knownLevel)
    if knownLevel and knownLevel > 0 then
        return knownLevel
    end
    return nil
end

-- v4.4.1: closure-free (RecordEnemy runs per visible enemy per scan)
local function ConsiderFirstSeen(firstSeen, firstSeenZone, ts, zone)
    ts = tonumber(ts)
    if not ts then return firstSeen, firstSeenZone end
    if (not firstSeen) or ts < firstSeen then
        return ts, zone or firstSeenZone
    elseif (not firstSeenZone) and zone then
        return firstSeen, zone
    end
    return firstSeen, firstSeenZone
end
local function ResolveFirstSeenData(existing, previousByGuid, previousByName, historicalFirstSeen, historicalFirstZone, now, currentZone)
    local firstSeen = existing and tonumber(existing.firstSeen) or nil
    local firstSeenZone = existing and existing.firstSeenZone or nil

    firstSeen, firstSeenZone = ConsiderFirstSeen(firstSeen, firstSeenZone, previousByGuid and previousByGuid.firstSeen, previousByGuid and previousByGuid.firstSeenZone)
    firstSeen, firstSeenZone = ConsiderFirstSeen(firstSeen, firstSeenZone, previousByName and previousByName.firstSeen, previousByName and previousByName.firstSeenZone)
    firstSeen, firstSeenZone = ConsiderFirstSeen(firstSeen, firstSeenZone, historicalFirstSeen, historicalFirstZone)

    if not firstSeen then
        firstSeen = now
    end
    if not firstSeenZone then
        firstSeenZone = currentZone
    end

    return firstSeen, firstSeenZone
end

local function CountEncounterIfNew(canonical, now, currentZone)
    local settingsWindow = PD and PD.db and PD.db.settings and tonumber(PD.db.settings.encounterWindowSeconds) or nil
    local defaultWindow = (PD and PD.ENCOUNTER_REVISIT_WINDOW) or 120
    local encounterWindow = settingsWindow or defaultWindow
    if encounterWindow < 30 then encounterWindow = 30 end

    local seenCount = tonumber(canonical.seenCount) or 0
    local lastEncounterAt = tonumber(canonical.lastEncounterAt)
    local lastEncounterZone = canonical.lastEncounterZone
    local shouldCount = false

    if seenCount <= 0 or not lastEncounterAt then
        shouldCount = true
    elseif (now - lastEncounterAt) >= encounterWindow then
        shouldCount = true
    elseif currentZone and lastEncounterZone and currentZone ~= lastEncounterZone and (now - lastEncounterAt) >= 30 then
        shouldCount = true
    end

    if shouldCount then
        canonical.seenCount = seenCount + 1
        canonical.lastEncounterAt = now
        canonical.lastEncounterZone = currentZone
    else
        canonical.seenCount = seenCount
    end

    return shouldCount
end

function PD.RecordEnemy(name, guid, class, level, race, realm)
    if not IsUsableIdentity(name) or not IsUsableIdentity(guid) then
        PD.Debug("RecordEnemy skipped because the player identity is unavailable")
        return
    end

    guid = CanonicalPlayerGUID(guid)
    local now = time()
    local currentZone = PD.currentZone or GetRealZoneText() or "Unknown"
    local previousGuid = PD.guidByName and PD.guidByName[name]
    local previousByGuid = nil
    if previousGuid and previousGuid ~= guid and PD.playersByGUID then
        previousByGuid = PD.playersByGUID[previousGuid]
    end
    local previousByName = PD.recentEnemies and PD.recentEnemies[name]
    local historicalFirstSeen, historicalFirstZone = GetHistoricalFirstSeen(guid, name)
    local historicalKnownLevel = GetHistoricalKnownLevel(guid, name)

    -- Prefer previously stored direct level when current encounter cannot read level.
    local parsedLevel = tonumber(level)
    local levelUnknown = (level == nil) or (level == "??") or (not parsedLevel)
    if levelUnknown and historicalKnownLevel then
        level = historicalKnownLevel
        parsedLevel = historicalKnownLevel
    end

    -- GUID-based indexing (primary)
    local existing = PD.playersByGUID[guid]
    local firstSeen, firstSeenZone = ResolveFirstSeenData(existing, previousByGuid, previousByName, historicalFirstSeen, historicalFirstZone, now, currentZone)
    if existing then
        existing.lastSeen = now
        existing.lastSeenZone = currentZone
        existing.firstSeen = firstSeen
        existing.firstSeenZone = firstSeenZone
        existing.name = name  -- Update name in case it changed
        if class then existing.class = class end
        if level then
            existing.level = level
            existing.levelIsEstimate = false
        end
        if race then existing.race = race end
    else
        PD.playersByGUID[guid] = {
            name = name,
            guid = guid,
            class = class or "UNKNOWN",
            level = level or "??",
            race = race or "Unknown",
            firstSeen = firstSeen,
            firstSeenZone = firstSeenZone,
            lastSeen = now,
            lastSeenZone = currentZone,
            isEnemy = true,
            levelIsEstimate = false,
            specDetectedAt = nil,
            -- Default gear values (will be replaced when inspection completes)
            avgIlvl = 0,  -- 0 indicates unknown/default
            gearScore = 0,
            gearType = "Unknown",
            qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
        }

        -- v4.4.1: saved gear/spec reach the session record here (the old 1 s worker pass walked
        -- every saved gear record each second to do this)
        local gd = PD.db and PD.db.gearData and PD.db.gearData[guid]
        if type(gd) == "table" then
            local rec = PD.playersByGUID[guid]
            if gd.spec then rec.spec = gd.spec; rec.specDetectedAt = gd.inspectedAt end
            if gd.avgIlvl then rec.avgIlvl = gd.avgIlvl; rec.gearScore = gd.totalScore; rec.gearType = gd.gearType end
        end

        -- Check if we have cached spec detection
        if PD.detectedSpecs[guid] then
            PD.playersByGUID[guid].spec = PD.detectedSpecs[guid].spec
            PD.playersByGUID[guid].class = PD.detectedSpecs[guid].class
            PD.playersByGUID[guid].specDetectedAt = PD.detectedSpecs[guid].time
            if PD.debugMode then PD.Debug("New enemy: " .. name .. " with cached spec: " .. PD.detectedSpecs[guid].spec) end
        else
            if PD.debugMode then PD.Debug("New enemy: " .. name .. " (" .. (race or "?") .. " " .. (class or "?") .. " lvl " .. (level or "?") .. ") - gear data defaults set") end
        end
    end

    -- Cross-realm players: UnitName returns the realm separately. Keep it on the record
    -- and index the realm-qualified name too, so "Name-Realm" strings (death recap,
    -- honor messages, slash commands) resolve to the same GUID.
    local record = PD.playersByGUID[guid]
    if IsUsableIdentity(realm) and realm ~= "" then
        record.realm = realm
        record.fullName = name .. "-" .. realm
        PD.guidByName[record.fullName] = guid
    elseif not record.fullName then
        record.fullName = name
    end

    -- Update name->GUID lookup
    PD.guidByName[name] = guid

    -- Keep PvP stats persistent per enemy by canonicalizing records to normalized GUID.
    if PD.db and PD.db.pvpRecord then
        local normalizedGuid = (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(guid)) or tostring(guid)
        local pvp = PD.db.pvpRecord
        local canonical = pvp[normalizedGuid]
        local aliasRecord = nil
        local aliasKey = nil

        if PD.GetPvPRecordByGuidOrName then
            aliasRecord, aliasKey = PD.GetPvPRecordByGuidOrName(guid, name)
        else
            aliasRecord = pvp[name]
            aliasKey = name
        end

        if not canonical and aliasRecord then
            canonical = aliasRecord
            if aliasKey and aliasKey ~= normalizedGuid then
                pvp[aliasKey] = nil
            end
        end

        if not canonical then
            canonical = { killedUs = 0, weKilled = 0, reasons = {}, guid = normalizedGuid }
        end

        canonical.killedUs = tonumber(canonical.killedUs) or 0
        canonical.weKilled = tonumber(canonical.weKilled) or 0
        canonical.reasons = canonical.reasons or {}
        canonical.guid = normalizedGuid
        canonical.lastSeenAt = now
        canonical.lastSeenName = name

        if parsedLevel and parsedLevel > 0 then
            canonical.knownLevel = parsedLevel
            canonical.knownLevelAt = now
        end

        if (not canonical.firstSeenAt) and firstSeen then
            canonical.firstSeenAt = firstSeen
        elseif firstSeen and tonumber(canonical.firstSeenAt) and firstSeen < tonumber(canonical.firstSeenAt) then
            canonical.firstSeenAt = firstSeen
        end
        if (not canonical.firstSeenZone) and firstSeenZone then
            canonical.firstSeenZone = firstSeenZone
        end

        CountEncounterIfNew(canonical, now, currentZone)

        pvp[normalizedGuid] = canonical
    end

    -- Legacy compatibility - maintain name-based index
    PD.recentEnemies[name] = PD.playersByGUID[guid]
    -- v4.5.7: hostility at sighting time (the unit may be gone when we die)
    if PD.NoteKillerCandidate then PD.NoteKillerCandidate(nil, guid, name) end
end

----------------------------------------------------------------------
-- Record friendly player with all available info
----------------------------------------------------------------------
function PD.RecordFriendly(name, guid, class, level, race)
    if not IsUsableIdentity(name) or not IsUsableIdentity(guid) then
        PD.Debug("RecordFriendly skipped because the player identity is unavailable")
        return
    end

    guid = CanonicalPlayerGUID(guid)
    local now = time()
    local currentZone = PD.currentZone or GetRealZoneText() or "Unknown"
    local previousGuid = PD.guidByName and PD.guidByName[name]
    local previousByGuid = nil
    if previousGuid and previousGuid ~= guid and PD.playersByGUID then
        previousByGuid = PD.playersByGUID[previousGuid]
    end
    local previousByName = PD.friendlyPlayers and PD.friendlyPlayers[name]

    -- GUID-based indexing (primary)
    local existing = PD.playersByGUID[guid]
    if existing then
        existing.lastSeen = now
        existing.lastSeenZone = currentZone
        if not existing.firstSeen then
            existing.firstSeen = (previousByGuid and previousByGuid.firstSeen) or (previousByName and previousByName.firstSeen) or now
        end
        if not existing.firstSeenZone then
            existing.firstSeenZone = (previousByGuid and previousByGuid.firstSeenZone) or (previousByName and previousByName.firstSeenZone) or currentZone
        end
        existing.name = name  -- Update name in case it changed
        if class then existing.class = class end
        if level then existing.level = level end
        if race then existing.race = race end
    else
        PD.playersByGUID[guid] = {
            name = name,
            guid = guid,
            class = class or "UNKNOWN",
            level = level or "??",
            race = race or "Unknown",
            firstSeen = (previousByGuid and previousByGuid.firstSeen) or (previousByName and previousByName.firstSeen) or now,
            firstSeenZone = (previousByGuid and previousByGuid.firstSeenZone) or (previousByName and previousByName.firstSeenZone) or currentZone,
            lastSeen = now,
            lastSeenZone = currentZone,
            isEnemy = false,
            spec = nil,
            specDetectedAt = nil,
            -- Default gear values (will be replaced when inspection completes)
            avgIlvl = 0,  -- 0 indicates unknown/default
            gearScore = 0,
            gearType = "Unknown",
            qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
        }
        if PD.debugMode then PD.Debug("New friendly: " .. name .. " (" .. (race or "?") .. " " .. (class or "?") .. " lvl " .. (level or "?") .. ") - gear data defaults set") end
    end

    -- Update name->GUID lookup
    PD.guidByName[name] = guid

    -- Legacy compatibility - maintain name-based index
    PD.friendlyPlayers[name] = PD.playersByGUID[guid]
end

----------------------------------------------------------------------
-- v4.5.4: who is the source of a stealth?
-- PD.ClassifyStealthSource(unit [, guid]) -> "player" | "pet" | "other".
-- Only "player" may feed stealth alerts, banners, sounds, chat, card tags,
-- ghost-box labels and stealth memory (cast slots, stealthedEnemies).
-- Pets, guardians, totems, companions and NPCs never do; they are only
-- counted in PD.stealthSourceStats (numbers, no tables, no history).
-- Order: unit token "*pet" / "*petN" -> pet; GUID type (Pet- -> pet,
-- Creature- / Vehicle- -> pet when player-controlled, else other; any other
-- non-Player- type -> other); a Player- GUID still needs UnitIsPlayer ~= false;
-- with a secret / missing GUID: UnitIsOtherPlayersPet -> pet, UnitIsPlayer
-- true -> player, anything unknown -> other. Never errors on secret values.
-- GUID prefixes are matched with string.find (no strsplit: no garbage) and
-- case-insensitively (canonical GUIDs are upper-case).
----------------------------------------------------------------------
----------------------------------------------------------------------
-- v4.5.6: guarded anchoring. A point onto a frame we do not fully own (a
-- nameplate, or a box anchored to one) can be refused by the client
-- ("Line:SetEndPoint()(): Not allowed to depend on Frame"). Such calls go
-- through PD.GuardedAnchor(feature, region, method, ...): tried with pcall;
-- the first refusal switches that feature off for the session (noted once in
-- /pd errors, listed in /pd live), so a refusal can never repeat every frame.
----------------------------------------------------------------------
PD.anchorGuard = PD.anchorGuard or { disabled = {}, refusals = 0 }
function PD.GuardedAnchor(feature, region, method, ...)
    local G = PD.anchorGuard
    if G.disabled[feature] then return false end
    local fn = region and region[method]
    if type(fn) ~= "function" then return false end
    local ok, err = pcall(fn, region, ...)
    if ok then return true end
    G.disabled[feature] = tostring(err)
    G.refusals = G.refusals + 1
    if PD.RecordAddonError then pcall(PD.RecordAddonError, "anchor:" .. tostring(feature), "switched off for this session: " .. tostring(err)) end
    return false
end
function PD.AnchorGuardSummary()   -- for /pd live (built only on request)
    local G, s = PD.anchorGuard, nil
    for k in pairs(G.disabled) do s = s and (s .. ", " .. k) or k end
    return s
end

PD.stealthSourceStats = PD.stealthSourceStats or { pet = 0, other = 0, petSpell = 0 }
local SSTATS = PD.stealthSourceStats
local function SafeB(fn, ...)   -- true / false / nil (missing, error or secret)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or (IsSecretValue and IsSecretValue(v)) then return nil end
    return v and true or false
end
local function GuidKind(g)
    if g == nil or (IsSecretValue and IsSecretValue(g)) or type(g) ~= "string" then return nil end
    if string.find(g, "^[Pp][Ll][Aa][Yy][Ee][Rr]%-") then return "player" end
    if string.find(g, "^[Pp][Ee][Tt]%-") then return "pet" end
    if string.find(g, "^[Cc][Rr][Ee][Aa][Tt][Uu][Rr][Ee]%-") or string.find(g, "^[Vv][Ee][Hh][Ii][Cc][Ll][Ee]%-") then return "npc" end
    return "otherguid"
end
PD.StealthGuidKind = GuidKind
local function Controlled(unit)
    return SafeB(UnitIsOtherPlayersPet, unit) == true or SafeB(UnitPlayerControlled, unit) == true
end
function PD.ClassifyStealthSource(unit, guid)
    local hasUnit = type(unit) == "string" and not (IsSecretValue and IsSecretValue(unit))
    if hasUnit and string.find(unit, "pet%d*$") then return "pet" end
    if guid == nil and hasUnit and type(UnitGUID) == "function" then
        local ok, g = pcall(UnitGUID, unit)
        if ok then guid = g end
    end
    local kind = GuidKind(guid)
    if kind == "pet" then return "pet" end
    if kind == "npc" then return (hasUnit and Controlled(unit)) and "pet" or "other" end
    if kind == "otherguid" then return "other" end
    if not hasUnit then return kind == "player" and "player" or "other" end
    local isPlayer = SafeB(UnitIsPlayer, unit)
    if isPlayer == false then return Controlled(unit) and "pet" or "other" end
    if kind == "player" then return "player" end          -- Player- GUID, UnitIsPlayer true or unknown
    if SafeB(UnitIsOtherPlayersPet, unit) == true then return "pet" end
    if isPlayer == true then return "player" end
    return "other"
end
-- count a rejected stealth source (debug only)
function PD.NoteNonPlayerStealth(src)
    if src == "pet" then SSTATS.pet = SSTATS.pet + 1 else SSTATS.other = SSTATS.other + 1 end
end

-- Pet abilities that hide the PET (never a player stealth). IDs are standard
-- WoW spell IDs; Forever's client data (wowsrc-forever, forever-api.json) has
-- no spell table to confirm them, so the pet-only NAMES are matched as well.
-- "Prowl" is shared with the druid ability: it is excluded by pet IDs only and
-- otherwise gated by the caster being a player.
PD.PET_STEALTH_SPELL_IDS = {
    [7870] = "Lesser Invisibility",   -- Warlock succubus
    [24450] = "Prowl", [24452] = "Prowl", [24453] = "Prowl",   -- Hunter pet (cat) ranks 1-3
    [90328] = "Spirit Walk",          -- Hunter spirit beast
    [4511] = "Phase Shift",           -- Warlock imp
}
PD.PET_STEALTH_NAMES = { ["lesser invisibility"] = true, ["spirit walk"] = true, ["phase shift"] = true }
do
    local getName = C_Spell and C_Spell.GetSpellName
    for id, n in pairs(PD.PET_STEALTH_SPELL_IDS) do
        if PD.PET_STEALTH_NAMES[n:lower()] and type(getName) == "function" then
            local ok, loc = pcall(getName, id)
            if ok and type(loc) == "string" and not (IsSecretValue and IsSecretValue(loc)) and loc ~= "" then
                PD.PET_STEALTH_NAMES[loc:lower()] = true
            end
        end
    end
end
function PD.IsPetStealthSpell(spellID)
    if spellID == nil or (IsSecretValue and IsSecretValue(spellID)) then return false end
    return PD.PET_STEALTH_SPELL_IDS[spellID] ~= nil
end
function PD.IsPetOnlyStealthName(name)
    if type(name) ~= "string" or (IsSecretValue and IsSecretValue(name)) then return false end
    return PD.PET_STEALTH_NAMES[name:lower()] == true
end

----------------------------------------------------------------------
-- Check if unit is stealthed (UnitBuff path; UnitBuff is absent on Forever,
-- where the live path in LiveCombat.lua does this job)
----------------------------------------------------------------------
local STEALTH_SPELLS = {
    [1784] = true,   -- Stealth (Rogue)
    [5215] = true,   -- Prowl (Druid)
    [66] = true,     -- Invisibility (Mage)
    [32612] = true,  -- Invisibility (Mage - greater)
    [58984] = true,  -- Shadowmeld (Night Elf racial)
}
function PD.IsUnitStealthed(unit)
    if not UnitExists(unit) then return false end
    local unitBuff = rawget(_G, "UnitBuff")
    if not unitBuff then return false end
    if PD.ClassifyStealthSource(unit) ~= "player" then return false end   -- v4.5.4: players only
    for i = 1, 40 do
        local name, _, _, _, _, _, caster, _, _, spellId = unitBuff(unit, i)
        if not name then break end
        if spellId ~= nil and not (issecretvalue and issecretvalue(spellId)) and STEALTH_SPELLS[spellId] then
            -- an aura applied by the unit's pet is not the unit's own stealth
            local fromPet = type(caster) == "string" and not (issecretvalue and issecretvalue(caster))
                and SafeB(UnitIsUnit, caster, unit) == false and PD.ClassifyStealthSource(caster) == "pet"
            if not fromPet then return true, name end
        end
    end
    return false
end

----------------------------------------------------------------------
-- Detect stealth state change
----------------------------------------------------------------------
function PD.CheckStealthState(unit, name, guid)
    if not name or not guid then return end
    local src = PD.ClassifyStealthSource(unit)   -- v4.5.4: pets / NPCs never enter stealth memory
    if src ~= "player" then PD.NoteNonPlayerStealth(src); return end

    local enemy = PD.recentEnemies[name]
    if not enemy then return end

    local isStealthed, stealthName = PD.IsUnitStealthed(unit)
    local wasStealthed = enemy.isStealthed
    -- v4.5.5: the first look only sets the baseline (an aura already there is
    -- not "entering stealth"); only a later change alerts
    if not enemy.stealthBaselined then
        enemy.stealthBaselined = true
        enemy.isStealthed = isStealthed and true or false
        enemy.stealthSpell = isStealthed and stealthName or nil
        return
    end

    -- State changed: not stealthed -> stealthed
    if isStealthed and not wasStealthed then
        enemy.isStealthed = true
        enemy.stealthSpell = stealthName
        PD.stealthedEnemies[guid] = { guid = guid, name = name, lastSeen = time(), partiallyVisible = false }

        -- Alert user (with cooldown to prevent spam)
        local lastAlert = PD.stealthAlertCooldown[guid] or PD.stealthAlertCooldown[name]
        if not lastAlert or (time() - lastAlert) > 10 then
            PD.stealthAlertCooldown[guid] = time()
            PD.stealthAlertCooldown[name] = nil

            local classColor = PD.GetClassColor(enemy.class or "UNKNOWN")
            local msg = PD.ColorText("STEALTH ", 1, 0.5, 0) .. classColor .. name .. "|r"
            if enemy.class then
                msg = msg .. " (" .. enemy.class
                if enemy.spec then
                    msg = msg .. " " .. enemy.spec
                end
                msg = msg .. ")"
            end

            PD.Print(msg)
            if PD.PlayAlert then PD.PlayAlert("stealth") end   -- v4.5.0: alert sound router
        end

    -- State changed: stealthed -> not stealthed
    elseif not isStealthed and wasStealthed then
        enemy.isStealthed = false
        enemy.stealthSpell = nil
        PD.stealthedEnemies[guid] = nil
        PD.stealthedEnemies[name] = nil

        if PD.debugMode then PD.Debug("Destealthed: " .. name) end
    end
end

----------------------------------------------------------------------
-- Check for partial stealth detection (spotted but still hidden)
----------------------------------------------------------------------
function PD.DetectPartialStealth(unit, name, guid)
    if not name or not guid then return end
    if not UnitExists(unit) then return end
    -- v4.5.4: PD.IsUnitStealthed only answers true for a player source

    -- If we can see the nameplate but unit is not fully visible, they're partially spotted
    local isStealthed = PD.IsUnitStealthed(unit)

    if isStealthed then
        local stealthEntry = PD.stealthedEnemies[guid] or PD.stealthedEnemies[name]
        if stealthEntry and not stealthEntry.partiallyVisible then
            stealthEntry.partiallyVisible = true
            stealthEntry.lastSeen = time()

            -- Alert about partial detection
            local enemy = PD.recentEnemies[name]
            local classColor = enemy and PD.GetClassColor(enemy.class or "UNKNOWN") or "|cffffffff"

            PD.Print(PD.ColorText("SPOTTED ", 1, 1, 0) .. classColor .. name .. "|r" .. " (partially visible)")
            if PD.PlayAlert then PD.PlayAlert("stealth") end   -- v4.5.0: alert sound router
        end
    end
end

----------------------------------------------------------------------
-- Get player's average item level
----------------------------------------------------------------------
PD.playerIlvlCache = nil
PD.playerIlvlCacheTime = 0
-- v4.4.1: equipment slot / gear keyword lists are built once (not per call)
PD.ILVL_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }
local GEAR_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17 }
local GEAR_PVP_KEYWORDS, GEAR_TIER_KEYWORDS, GEAR_DUNGEON_KEYWORDS
local function LowerAll(t) for i = 1, #t do t[i] = string.lower(t[i]) end return t end
GEAR_PVP_KEYWORDS = LowerAll({"Gladiator", "Vindicator", "Merciless", "Vengeful", "Brutal", "Guardian's", "Deadly", "Furious", "Relentless", "Wrathful"})
GEAR_TIER_KEYWORDS = LowerAll({
    -- T4/T5/T6
    "justicar", "aldor", "incarnate", "cyclone", "warbringer", "demon stalker", "voidheart", "netherblade", "deathmantle",
    "crystalforge", "avatar", "nordrassil", "cataclysm", "destroyer", "riftstalker", "rift stalker", "corruptor", "tirisfal",
    "lightbringer", "absolution", "slayer's", "thunderheart", "onslaught", "gronnstalker", "skyshatter", "tempest",
    -- T7/T8/T9/T10
    "heroes'", "valorous", "redemption", "earthshatter", "dreamwalker", "bonescythe", "frostfire", "plagueheart", "dreadnaught", "cryptstalker", "scourgeborne",
    "conqueror's aegis", "conqueror's worldbreaker", "conqueror's nightsong", "conqueror's terrorblade", "conqueror's kirin tor", "conqueror's deathbringer", "conqueror's siegebreaker", "conqueror's sanctification", "conqueror's scourgestalker", "conqueror's darkruned",
    "hellscream's", "wrynn's", "thrall's", "khadgar's", "kel'thuzad's", "malfurion's", "nobundo's", "runetotem's", "garona's", "mekkatorque's", "sunstrider's", "velen's", "zabra's", "morgraine's", "thassarian's", "koltira's", "turalyon's", "liadrin's",
    "sanctified", "lightsworn", "dark coven", "bloodmage", "scourgelord", "frost witch", "ymirjar", "ahn'kahar", "lasherweave", "shadowblade",
})
GEAR_DUNGEON_KEYWORDS = LowerAll({"Hallowed", "Incanter's", "Wastewalker", "Assassin's", "Doomplate", "Mana-Etched", "Moonchild", "Ebon Blade", "Overcaster", "Savage", "Undying", "Frostborne", "Runecaster", "Bloodsoul", "Runic"})

function PD.GetPlayerAverageIlvl()
    local now = time()

    -- Cache for 60 seconds to avoid repeated scans
    if PD.playerIlvlCache and (now - PD.playerIlvlCacheTime) < 60 then
        return PD.playerIlvlCache
    end

    if PD.playerIlvlCache == false and (now - (PD.playerIlvlCacheTime or 0)) < 60 then return nil end   -- v4.4.1: negative cache

    local totalIlvl = 0
    local slotCount = 0

    for _, slotId in ipairs(PD.ILVL_SLOTS) do
        local itemLink = GetInventoryItemLink("player", slotId)
        if itemLink then
            local ilvl = nil


            local _, _, _, itemLevel = GetItemInfoCompat(itemLink)
            if itemLevel and itemLevel > 0 then
                totalIlvl = totalIlvl + itemLevel
                slotCount = slotCount + 1
            end
        end
    end

    if slotCount == 0 then
        PD.playerIlvlCache = false
        PD.playerIlvlCacheTime = now
        return nil
    end

    local avgIlvl = math.floor(totalIlvl / slotCount)

    -- Update cache
    PD.playerIlvlCache = avgIlvl
    PD.playerIlvlCacheTime = now

    if PD.debugMode then PD.Debug("Player average ilvl: " .. avgIlvl .. " (" .. slotCount .. " slots)") end

    return avgIlvl
end

----------------------------------------------------------------------
-- Get player's gear breakdown (PvP/PvE, quality counts)
----------------------------------------------------------------------
function PD.GetPlayerGearBreakdown()
    -- Cache for 30 seconds
    local now = time()
    if PD.playerGearCache and PD.playerGearCacheTime and (now - PD.playerGearCacheTime) < 30 then
        return PD.playerGearCache
    end

    if PD.playerGearCache == false and PD.playerGearCacheTime and (now - PD.playerGearCacheTime) < 30 then return nil end
    local pvpGearCount = 0
    local tierGearCount = 0
    local totalItems = 0
    local qualityCounts = {[0]=0, [1]=0, [2]=0, [3]=0, [4]=0, [5]=0}
    local totalIlvl = 0
    local pvpKeywords, tierKeywords, dungeonKeywords = GEAR_PVP_KEYWORDS, GEAR_TIER_KEYWORDS, GEAR_DUNGEON_KEYWORDS

    for _, slotId in ipairs(GEAR_SLOTS) do
        local itemLink = GetInventoryItemLink("player", slotId)
        if itemLink then
            totalItems = totalItems + 1

            -- Get item quality
            local quality = GetInventoryItemQuality("player", slotId)
            if quality then
                qualityCounts[quality] = qualityCounts[quality] + 1
            end

            local _, _, _, itemLevel = GetItemInfoCompat(itemLink)
            if itemLevel and itemLevel > 0 then
                totalIlvl = totalIlvl + itemLevel
            end

            -- Check for PvP gear
            local itemID = tonumber(itemLink:match("item:(%d+)"))
            if itemID then
                local itemName = GetItemInfoCompat(itemID)
                if itemName then
                    local lowerName = itemName:lower()

                    for _, keyword in ipairs(pvpKeywords) do
                        if lowerName:find(keyword, 1, true) then
                            pvpGearCount = pvpGearCount + 1
                            break
                        end
                    end

                    -- Check for tier gear (EXCLUDE dungeon sets first)
                    local isDungeonSet = false
                    for _, dungeonKeyword in ipairs(dungeonKeywords) do
                        if lowerName:find(dungeonKeyword, 1, true) then
                            isDungeonSet = true
                            break
                        end
                    end

                    -- Only count as tier if NOT a dungeon set
                    if not isDungeonSet then
                        for _, keyword in ipairs(tierKeywords) do
                            if lowerName:find(keyword, 1, true) then
                                tierGearCount = tierGearCount + 1
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    if totalItems == 0 then
        PD.playerGearCache = false
        PD.playerGearCacheTime = now
        return nil
    end

    local avgIlvl = math.floor(totalIlvl / totalItems)
    local pvpPercentage = math.floor((pvpGearCount / totalItems) * 100)
    local tierPercentage = math.floor((tierGearCount / totalItems) * 100)

    -- Determine gear type
    local isPvPGeared = pvpPercentage >= 30
    local hasTierSet = tierGearCount >= 2

    local gearType = "Mixed"
    if isPvPGeared and tierPercentage < 20 then
        gearType = "PvP"
    elseif hasTierSet and pvpPercentage < 20 then
        gearType = "PvE"
    elseif isPvPGeared and hasTierSet then
        gearType = "Hybrid"
    end

    local breakdown = {
        avgIlvl = avgIlvl,
        totalItems = totalItems,
        pvpGearCount = pvpGearCount,
        pvpPercentage = pvpPercentage,
        isPvPGeared = isPvPGeared,
        tierGearCount = tierGearCount,
        tierPercentage = tierPercentage,
        hasTierSet = hasTierSet,
        gearType = gearType,
        qualityCounts = qualityCounts
    }

    -- Update cache
    PD.playerGearCache = breakdown
    PD.playerGearCacheTime = now

    PD.Debug(string.format("Player gear: %d ilvl, %s type, %d%% PvP, %d%% tier",
        avgIlvl, gearType, pvpPercentage, tierPercentage))

    return breakdown
end

----------------------------------------------------------------------
-- Calculate gear advantage/disadvantage modifier for threat
-- Returns adjustment value: negative = we have advantage, positive = they have advantage
----------------------------------------------------------------------
function PD.CalculateGearAdvantage(enemyName)
    if not enemyName then return 0 end

    -- Get player's gear breakdown
    local myGear = PD.GetPlayerGearBreakdown()
    if not myGear then return 0 end

    -- Get enemy's gear data (by GUID if available)
    local enemyData = PD.recentEnemies[enemyName]
    local enemyGuid = enemyData and enemyData.guid
    local enemyGear = PD.GetGearData and PD.GetGearData(enemyName, enemyGuid)

    -- CRITICAL: Only use gear data if it's been actually inspected (not default values)
    -- avgIlvl = 0 means default/uninspected, avgIlvl > 0 means real data
    if not enemyGear or not enemyGear.avgIlvl or enemyGear.avgIlvl == 0 then
        if PD.debugMode then PD.Debug("CalculateGearAdvantage: No valid gear data for " .. enemyName .. " (not inspected yet)") end
        return 0
    end

    local gearAdj = 0

    -- GEAR TYPE CLASSIFICATION (New simplified system)
    -- Types: Mix, T4-T10 (PvE tier), Honor/S1-S8 (PvP seasons)
    local myType = myGear.gearType
    local enemyType = enemyGear.gearType

    -- Helper: Determine if gear type is PvP
    local function isPvPGear(gearType)
        if not gearType then return false end
        return gearType == "Honor" or (type(gearType) == "string" and gearType:match("^S%d+$"))
    end

    -- Helper: Determine if gear type is Tier
    local function isTierGear(gearType)
        if not gearType then return false end
        return type(gearType) == "string" and gearType:match("^T%d+$")
    end

    -- Helper: Get tier/season number for progression comparison
    local function getProgression(gearType)
        if not gearType or type(gearType) ~= "string" then return nil end
        if gearType:match("^T(%d+)$") then
            return tonumber(gearType:match("^T(%d+)$"))
        elseif gearType:match("^S(%d+)$") then
            return tonumber(gearType:match("^S(%d+)$"))
        elseif gearType == "Honor" then
            return 0  -- Pre-season
        end
        return nil
    end

    local myIsPvP = isPvPGear(myType)
    local enemyIsPvP = isPvPGear(enemyType)
    local myIsTier = isTierGear(myType)
    local enemyIsTier = isTierGear(enemyType)

    -- PVP vs PVE MATCHUP (Resilience matters!)
    if myIsPvP and enemyIsTier then
        -- We have PvP gear (resilience) vs their PvE tier gear
        gearAdj = gearAdj - 1.5
        PD.Debug(string.format("Gear matchup: %s (PvP) vs %s (Tier) = -1.5 threat", myType, enemyType))
    elseif myIsTier and enemyIsPvP then
        -- We have PvE tier gear vs their PvP gear (they have resilience)
        gearAdj = gearAdj + 1.5
        PD.Debug(string.format("Gear matchup: %s (Tier) vs %s (PvP) = +1.5 threat", myType, enemyType))
    elseif myType == "Mix" and (enemyIsPvP or enemyIsTier) then
        -- We have mixed gear vs their complete set
        gearAdj = gearAdj + 1.0
        PD.Debug(string.format("Gear matchup: Mix vs %s (complete set) = +1.0 threat", enemyType))
    elseif (myIsPvP or myIsTier) and enemyType == "Mix" then
        -- We have complete set vs their mixed gear
        gearAdj = gearAdj - 1.0
        PD.Debug(string.format("Gear matchup: %s (complete set) vs Mix = -1.0 threat", myType))
    end

    -- GEAR PROGRESSION COMPARISON (T6 > T5 > T4, S4 > S3 > S2 > S1 > Honor)
    local myProgression = getProgression(myType)
    local enemyProgression = getProgression(enemyType)

    if myProgression and enemyProgression then
        -- Both have tier/season gear - compare progression
        local progressionDiff = myProgression - enemyProgression

        if math.abs(progressionDiff) >= 1 then
            -- Each tier/season difference = 0.5 threat adjustment
            local progressionAdj = -(progressionDiff * 0.5)
            progressionAdj = math.max(-2.0, math.min(2.0, progressionAdj))
            gearAdj = gearAdj + progressionAdj
            PD.Debug(string.format("Progression: %s vs %s, diff=%d, adj=%.1f",
                myType, enemyType, progressionDiff, progressionAdj))
        end
    end

    -- ILVL-BASED ADJUSTMENT (already handled in GetThreatScore, but add small bonus for gear sets)
    local myIlvl = myGear.avgIlvl or 0
    local enemyIlvl = enemyGear.avgIlvl or 0
    local ilvlDiff = myIlvl - enemyIlvl

    -- Set bonus: Players with complete sets get a small advantage
    if (myIsPvP or myIsTier) and enemyType == "Mix" and ilvlDiff >= -10 then
        gearAdj = gearAdj - 0.5
        PD.Debug("Set bonus: Complete set with similar ilvl = -0.5 threat")
    elseif (enemyIsPvP or enemyIsTier) and myType == "Mix" and ilvlDiff <= 10 then
        gearAdj = gearAdj + 0.5
        PD.Debug("Set bonus (enemy): Their complete set with similar ilvl = +0.5 threat")
    end

    -- Cap adjustment to reasonable bounds
    gearAdj = math.max(-4, math.min(4, gearAdj))

    if gearAdj ~= 0 then
        PD.Debug(string.format("Total gear advantage adjustment: %.1f (negative = our advantage)", gearAdj))
    end

    return gearAdj
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Utils.lua") end end
