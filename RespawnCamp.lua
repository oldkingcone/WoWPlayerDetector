----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - respawn camping warning
-- When the same enemy kills you again within N minutes (default 5) of your
-- last death to them, you get a distinct "RESPAWN CAMPED" warning (chat
-- line, banner, the res-camped sound) and it is counted on their record
-- (rec.respawnCamps, shown in /pd profile).
-- After any PvP death the killer is watched: the first time they show up
-- again while you are alive (after you release / resurrect), you get an
-- immediate "KILLER BACK" (or "CAMPER BACK" after a respawn camp) alert.
-- Only attributed PvP deaths to eligible enemy players count (the v4.5.7
-- rules: no mobs, falls, duels, flagged friendly killers).
--   /pd respawn on|off | minutes <1-60> | status
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before RespawnCamp.lua!") end

if PD.ENHANCEMENT_DEFAULTS then
    if PD.ENHANCEMENT_DEFAULTS.respawnCampWarn == nil then PD.ENHANCEMENT_DEFAULTS.respawnCampWarn = true end
    if PD.ENHANCEMENT_DEFAULTS.respawnCampMinutes == nil then PD.ENHANCEMENT_DEFAULTS.respawnCampMinutes = 5 end
end

local RC = PD.respawnCamp or { watch = nil, stats = { camps = 0, back = 0 } }
PD.respawnCamp = RC

local CORPSE_RUN = 300   -- the watch also covers a corpse run / spirit healer wait

local function Usable(v) return v ~= nil and not (issecretvalue and issecretvalue(v)) end
local function UsableString(v) return Usable(v) and type(v) == "string" and v ~= "" end
local function Norm(g)
    if not UsableString(g) then return nil end
    return (PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(g)) or string.upper(g)
end
local function Same(g1, n1, g2, n2)
    local a, b = Norm(g1), Norm(g2)
    if a and b then return a == b end
    if not UsableString(n1) or not UsableString(n2) then return false end
    return PD.NamesMatch and PD.NamesMatch(n1, n2) or (n1 == n2)
end

function PD.RespawnCampMinutes()
    local m = tonumber(PD.GetSetting("respawnCampMinutes")) or 5
    if m < 1 then m = 1 elseif m > 60 then m = 60 end
    return m
end

local function Eligible(e)
    return type(e) == "table" and (e.kind == nil or e.kind == "pvp") and not e.flagged and UsableString(e.killer)
end

-- The previous counted death to the same killer inside the window, or nil.
function PD.RespawnCampPrevious(entry, now)
    local log = PD.db and PD.db.deathLog
    if not log or not Eligible(entry) then return nil end
    local window = PD.RespawnCampMinutes() * 60
    now = now or entry.time or time()
    for i = 1, #log do
        local d = log[i]
        if d ~= entry then
            local t = tonumber(d.time)
            if not t or (now - t) > window then break end   -- newest first
            if Eligible(d) and Same(d.guid, d.killer, entry.guid, entry.killer) then return d end
        end
    end
    return nil
end

local function OnDeath(entry)
    if not entry or not Eligible(entry) then return end
    if PD.GetSetting("respawnCampWarn") == false then RC.watch = nil return end
    local now = time()
    local window = PD.RespawnCampMinutes() * 60
    local prev = PD.RespawnCampPrevious(entry, now)
    local who = entry.killer
    if prev then
        RC.stats.camps = RC.stats.camps + 1
        entry.respawnCamped = true
        local rec = PD.FindPvPRecord and PD.FindPvPRecord(entry.killer, entry.guid)
        if rec then rec.respawnCamps = (rec.respawnCamps or 0) + 1; rec.lastRespawnCampAt = now end
        local gap = math.max(0, now - (tonumber(prev.time) or now))
        local gapText = gap < 60 and (gap .. "s") or (math.floor(gap / 60) .. "m " .. (gap % 60) .. "s")
        PD.ChatImportant(PD.ColorText("RESPAWN CAMPED:", 1, 0.2, 0.6) .. " " .. who .. " killed you again "
            .. gapText .. " after the last time. They will be watched for when you come back.")
        if PD.ShowBanner then
            PD.ShowBanner({ key = "respawn:" .. tostring(Norm(entry.guid) or who), cooldown = 20, tag = "RESPAWN CAMPED",
                text = who .. " killed you again (" .. gapText .. ")", color = { 1, 0.2, 0.6 }, duration = 5,
                sound = "rescamp", icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert })
        end
    end
    RC.watch = { name = who, guid = entry.guid, at = now, expires = now + window + CORPSE_RUN, camped = prev and true or false }
end

local function PlayerAlive()
    if not UnitIsDeadOrGhost then return true end
    local ok, dead = pcall(UnitIsDeadOrGhost, "player")
    if not ok or not Usable(dead) then return false end
    return not dead
end

local function OnEnemySeen(name, guid)
    local w = RC.watch
    if not w then return end
    local now = time()
    if now > w.expires then RC.watch = nil return end
    if not Same(w.guid, w.name, guid, name) then return end
    if not PlayerAlive() then return end
    RC.watch = nil
    RC.stats.back = RC.stats.back + 1
    local tag = w.camped and "CAMPER BACK" or "KILLER BACK"
    PD.ChatImportant(PD.ColorText(tag .. ":", 1, 0.2, 0.6) .. " " .. tostring(w.name) .. " (killed you "
        .. (PD.FormatAgo and PD.FormatAgo(w.at) or "") .. ") is nearby again.")
    if PD.ShowBanner then
        PD.ShowBanner({ key = "back:" .. tostring(Norm(guid) or name), cooldown = 30, tag = tag,
            text = tostring(w.name) .. " is back", color = { 1, 0.2, 0.6 }, duration = 4,
            sound = "rescamp", icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert })
    end
end
PD.RespawnCampOnEnemySeen = OnEnemySeen

PD.deathHandlers = PD.deathHandlers or {}
PD.deathHandlers[#PD.deathHandlers + 1] = OnDeath
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = OnEnemySeen

PD.RegisterCommand("respawn", function(args)
    local sub, v = args[2] or "", args[3]
    if sub == "on" or sub == "off" then
        PD.SetSetting("respawnCampWarn", sub == "on")
    elseif sub == "minutes" and tonumber(v) then
        local m = math.floor(tonumber(v))
        if m < 1 then m = 1 elseif m > 60 then m = 60 end
        PD.SetSetting("respawnCampMinutes", m)
    elseif sub ~= "" and sub ~= "status" then
        PD.Reply("Usage: /pd respawn on|off | minutes <1-60> | status")
        return
    end
    local w = RC.watch
    PD.Reply("Respawn camping warning " .. (PD.GetSetting("respawnCampWarn") == false and "OFF" or "ON")
        .. " - same killer within " .. PD.RespawnCampMinutes() .. " min. This session: " .. RC.stats.camps
        .. " respawn camps, " .. RC.stats.back .. " killer-back alerts."
        .. (w and (" Watching for " .. tostring(w.name) .. ".") or ""))
end, {
    "  /pd respawn on|off | minutes <1-60> - Warn when the same enemy kills you again soon after; alert when your killer is back",
})

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("RespawnCamp.lua") end end
