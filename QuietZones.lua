----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - quiet zones
-- Mute or soften alerts where PvP alerts are noise: cities (resting),
-- sanctuaries, battlegrounds / arenas / dungeons / raids, and any zone or
-- subzone on your own list.
--   soften = no alert sounds, banners shown briefly (2 s)
--   mute   = no alert sounds, no banners
-- The critical alerts (a KOS player / a watched guild nearby, an enemy
-- targeting you) still play when "keep critical alerts" is on (default).
-- Detection, cards, boxes, chat lines and every history record are
-- unchanged: only sounds and banners are filtered.
--   /pd quiet on|off | mode soften|mute | critical on|off
--   /pd quiet cities|sanctuary|instances on|off
--   /pd quiet add [zone] | remove [zone] | list     (no zone = where you are)
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before QuietZones.lua!") end

local DEFAULTS = {
    quietZones = false,         -- master switch (off: nothing changes)
    quietMode = "soften",       -- soften | mute
    quietKeepCritical = true,
    quietCities = true,
    quietSanctuary = true,
    quietInstances = true,
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS and PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local Q = PD.quietState or { stats = { sounds = 0, banners = 0, softened = 0 } }
PD.quietState = Q

local CRITICAL_EVENTS = { kos = true, onyou = true }
local CRITICAL_KEYS = { "^kos:", "^guild:", "^onme:" }

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end
local function Str(fn)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn)
    if ok and Usable(v) and type(v) == "string" and v ~= "" then return v end
    return nil
end

local function List()
    if not PD.db then return nil end
    if type(PD.db.quietZoneList) ~= "table" then PD.db.quietZoneList = {} end
    return PD.db.quietZoneList
end

-- Why this place is quiet ("city", "sanctuary", "instance", "list: Zone") or nil
function PD.QuietReason()
    if PD.GetSetting("quietZones") ~= true then return nil end
    if PD.GetSetting("quietInstances") ~= false and IsInInstance then
        local ok, inside, kind = pcall(IsInInstance)
        if ok and inside == true and Usable(kind) and kind ~= "none" then return "instance" end
    end
    local zoneInfo = C_PvP and C_PvP.GetZonePVPInfo   -- the client's API (Minimap.lua / ZoneText.lua use it)
    if PD.GetSetting("quietSanctuary") ~= false and zoneInfo then
        local ok, pvpType = pcall(zoneInfo)
        if ok and Usable(pvpType) and pvpType == "sanctuary" then return "sanctuary" end
    end
    if PD.GetSetting("quietCities") ~= false and IsResting then
        local ok, r = pcall(IsResting)
        if ok and r == true then return "city" end
    end
    local t = PD.db and PD.db.quietZoneList
    if t and next(t) then
        local sub, zone = Str(GetSubZoneText), Str(GetRealZoneText) or Str(GetZoneText)
        if sub and t[string.lower(sub)] then return "list: " .. t[string.lower(sub)] end
        if zone and t[string.lower(zone)] then return "list: " .. t[string.lower(zone)] end
    end
    return nil
end

local function Critical(event, key)
    if PD.GetSetting("quietKeepCritical") == false then return false end
    if event and CRITICAL_EVENTS[event] then return true end
    if type(key) == "string" then
        for i = 1, #CRITICAL_KEYS do if key:find(CRITICAL_KEYS[i]) then return true end end
    end
    return false
end

-- Sounds.lua PD.PlayAlert: true = drop this sound
function PD.QuietBlocksSound(event)
    if PD.GetSetting("quietZones") ~= true then return false end
    if Critical(event, nil) then return false end
    if not PD.QuietReason() then return false end
    Q.stats.sounds = Q.stats.sounds + 1
    return true
end

-- Banner.lua PD.ShowBanner: nil = unchanged, "soft" = short and silent, "drop" = not shown
function PD.QuietBanner(opts)
    if PD.GetSetting("quietZones") ~= true then return nil end
    if opts.critical or Critical(opts.sound, opts.key) then return nil end
    if not PD.QuietReason() then return nil end
    if PD.GetSetting("quietMode") == "mute" then
        Q.stats.banners = Q.stats.banners + 1
        return "drop"
    end
    Q.stats.softened = Q.stats.softened + 1
    return "soft"
end

function PD.QuietAddZone(raw)
    local t = List()
    if not t then return false, "still loading" end
    local z = raw and raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[\"]", "") or ""
    if z == "" then z = Str(GetSubZoneText) or Str(GetRealZoneText) or Str(GetZoneText) or "" end
    if z == "" then return false, "no zone name (and the client did not say where you are)" end
    local k = string.lower(z)
    if t[k] then return false, "already quiet: " .. t[k] end
    t[k] = z
    return true, z
end

function PD.QuietRemoveZone(raw)
    local t = List()
    if not t then return false, "still loading" end
    local z = raw and raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[\"]", "") or ""
    if z == "" then z = Str(GetSubZoneText) or Str(GetRealZoneText) or "" end
    local k = string.lower(z)
    local e = t[k]
    if not e then
        local zone = Str(GetRealZoneText)
        if raw == nil or raw:match("^%s*$") then
            if zone and t[string.lower(zone)] then k, e = string.lower(zone), t[string.lower(zone)] end
        end
    end
    if not e then return false, "not on the quiet list: " .. z end
    t[k] = nil
    return true, e
end

local function Status()
    local why = PD.QuietReason()
    return string.format("quiet zones %s (%s; critical alerts %s; cities %s, sanctuaries %s, instances %s)%s",
        PD.GetSetting("quietZones") == true and "ON" or "OFF", tostring(PD.GetSetting("quietMode") or "soften"),
        PD.GetSetting("quietKeepCritical") == false and "muted too" or "kept",
        PD.GetSetting("quietCities") == false and "off" or "on", PD.GetSetting("quietSanctuary") == false and "off" or "on",
        PD.GetSetting("quietInstances") == false and "off" or "on",
        why and (" - quiet here: " .. why) or "")
end
PD.QuietStatus = Status

PD.RegisterCommand("quiet", function(args, msg)
    local sub, v = args[2] or "", args[3]
    local Say = PD.Reply
    if sub == "on" or sub == "off" then
        PD.SetSetting("quietZones", sub == "on")
        Say(Status())
    elseif sub == "mode" and (v == "soften" or v == "mute") then
        PD.SetSetting("quietMode", v)
        Say(Status())
    elseif sub == "critical" and (v == "on" or v == "off") then
        PD.SetSetting("quietKeepCritical", v == "on")
        Say(Status())
    elseif (sub == "cities" or sub == "sanctuary" or sub == "instances") and (v == "on" or v == "off") then
        local key = (sub == "cities" and "quietCities") or (sub == "sanctuary" and "quietSanctuary") or "quietInstances"
        PD.SetSetting(key, v == "on")
        Say(Status())
    elseif sub == "add" or sub == "remove" or sub == "rm" then
        local raw = PD.SlashRest and PD.SlashRest(msg, 2) or ""
        local ok, res
        if sub == "add" then ok, res = PD.QuietAddZone(raw) else ok, res = PD.QuietRemoveZone(raw) end
        Say("Quiet zones: " .. (ok and ((sub == "add" and "added " or "removed ") .. res) or tostring(res))
            .. (ok and sub == "add" and PD.GetSetting("quietZones") ~= true and " (quiet zones are OFF: /pd quiet on)" or ""))
    elseif sub == "list" then
        local names = {}
        for _, z in pairs(List() or {}) do names[#names + 1] = z end
        table.sort(names)
        Say("Quiet zone list (" .. #names .. "): " .. (#names > 0 and table.concat(names, ", ") or "empty - /pd quiet add [zone]"))
        Say(Status())
    else
        Say(Status())
        Say("Usage: /pd quiet on|off | mode soften|mute | critical on|off | cities|sanctuary|instances on|off | add|remove [zone] | list")
    end
end, {
    "  /pd quiet on|off | mode soften|mute | critical on|off - Quieter alerts in cities, sanctuaries, instances, listed zones",
    "  /pd quiet cities|sanctuary|instances on|off | add|remove [zone] | list - What counts as quiet (no zone = where you are)",
})

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("QuietZones.lua") end end
