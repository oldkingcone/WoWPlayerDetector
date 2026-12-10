----------------------------------------------------------------------
-- PlayerDetector v4.7.1 - in-game update check
--
-- Guild / group peers who also run PlayerDetector advertise a tiny version
-- payload (prefix PDVER, "V1:40701:4.7.1"). We advertise ours, and if at
-- least two distinct people report the same newer build we print one quiet
-- line telling you where to get it. Remote data is never executed, never
-- written to KOS or history, and is not stored beyond "we already told you
-- about this build" and this-session peer counts.
--
-- Custom numbered CHANNEL broadcasts are stubbed out until a live check
-- confirms Forever accepts SendAddonMessage there.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before UpdateCheck.lua!") end

local PREFIX = "PDVER"
PD.UPDATE_PREFIX = PREFIX
-- filled by the user when they have public pages
PD.UPDATE_URLS = PD.UPDATE_URLS or { curseforge = "", github = "" }

local THROTTLE = 300          -- seconds between sends on one channel (and per-peer replies)
local PEW_DELAY = 3           -- seconds after PLAYER_ENTERING_WORLD
local MAX_AHEAD = 10000       -- ignore a reported build more than this above ours
local MAX_LEN = 24
local MIN_REPORTERS = 2

local UC = PD.updateCheck or {
    sentAt = {}, pending = {}, replyAt = {}, byBuild = {},
    sent = 0, received = 0, rejected = 0, replies = 0,
    prefixRegistered = false, guildRosterSeen = false, wasGrouped = false,
    alertedSession = false, newest = nil, newestN = 0, newestVer = nil,
    delayedPew = false,
}
PD.updateCheck = UC
UC.chanScratch = UC.chanScratch or {}
UC.sentAt = UC.sentAt or {}
UC.pending = UC.pending or {}
UC.replyAt = UC.replyAt or {}
UC.byBuild = UC.byBuild or {}

local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end
local function Usable(v) return v ~= nil and not IsSecret(v) end
local function UsableString(v) return Usable(v) and type(v) == "string" and v ~= "" end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) or IsSecret(c) or IsSecret(d) then return nil end
    return a, b, c, d
end
local function SettingOn()
    return not (PD.GetSetting and PD.GetSetting("updateCheck") == false)
end

-- "4.7.1" -> 40701 (minor and patch each 0..99 so the number is unique)
function PD.VersionBuild(ver)
    if type(ver) ~= "string" then return nil end
    local a, b, c = ver:match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if not a or b > 99 or c > 99 then return nil end
    return a * 10000 + b * 100 + c
end

local function OurPayload()
    -- one interned string for the lifetime of the session (no per-send concat)
    local p = UC.payload
    if not p then
        p = string.format("V1:%d:%s", PD.BUILD or 0, PD.VERSION or "")
        UC.payload = p
        PD.UPDATE_PAYLOAD = p
    end
    return p
end
PD.UPDATE_PAYLOAD = OurPayload()

function PD.UpdateCheckParse(msg)
    if type(msg) ~= "string" then return nil, "type" end
    local n = #msg
    if n < 9 or n > MAX_LEN then return nil, "size" end
    local build, a, b, c = msg:match("^V1:(%d+):(%d+)%.(%d+)%.(%d+)$")
    if not build then return nil, "format" end
    build, a, b, c = tonumber(build), tonumber(a), tonumber(b), tonumber(c)
    if not build or build < 1 or a < 0 or b < 0 or c < 0 or b > 99 or c > 99 then return nil, "range" end
    if build ~= a * 10000 + b * 100 + c then return nil, "mismatch" end
    local ver = string.format("%d.%d.%d", a, b, c)
    local verIn = msg:match("^V1:%d+:(.+)$")
    if verIn ~= ver then return nil, "version" end            -- rejects leading zeros
    return { build = build, version = ver }
end

local function NormSender(s)
    if not UsableString(s) then return nil end
    local base = PD.SplitName and PD.SplitName(s) or s
    if type(base) ~= "string" or base == "" then return nil end
    return string.lower(base)
end

local function IsSelf(sender)
    if not UsableString(sender) then return false end
    local me, second = SV(UnitName, "player")
    if PD.JoinName then me = PD.JoinName(me, second) or me end
    if not UsableString(me) then return false end
    local a, b = NormSender(sender), NormSender(me)
    if a and b and a == b then return true end
    if PD.NamesMatch and PD.NamesMatch(sender, me) then return true end
    return false
end

local function Grouped()
    if PD.GroupChannel then return PD.GroupChannel() ~= nil end
    if IsInGroup and SV(IsInGroup) then return true end
    return false
end

-- Forever may not accept SendAddonMessage to a numbered CHANNEL (needs a live check).
function PD.UpdateCheckCustomChannel()
    return nil
end

local function WantedChannels()
    local list = UC.chanScratch
    for i = #list, 1, -1 do list[i] = nil end
    local g = PD.GroupChannel and PD.GroupChannel()
    if g then list[#list + 1] = g end
    if IsInGuild and SV(IsInGuild) then list[#list + 1] = "GUILD" end
    local custom = PD.UpdateCheckCustomChannel()
    if type(custom) == "string" and custom ~= "" then list[#list + 1] = custom end
    return list
end

local function SendBlocked()
    if InCombatLockdown and SV(InCombatLockdown) then return "combat" end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and SV(C_ChatInfo.InChatMessagingLockdown) then return "lockdown" end
    return nil
end

local function SendOK(res)
    return res == nil or res == 0 or res == true
end

-- reason is only for tests/debug; onlyChannel (optional) sends just that channel
function PD.UpdateCheckBroadcast(reason, onlyChannel)
    if not SettingOn() then return 0 end
    if not UC.prefixRegistered then return 0 end
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return 0 end
    local blocked = SendBlocked()
    if blocked then
        if onlyChannel then UC.pending[onlyChannel] = true else UC.pending["*"] = true end
        return 0
    end
    local payload = OurPayload()
    local now = GetTime()
    local n = 0
    local function try(ch)
        if type(ch) ~= "string" or ch == "" then return end
        if UC.sentAt[ch] and now - UC.sentAt[ch] < THROTTLE then return end
        local ok, res = pcall(C_ChatInfo.SendAddonMessage, PREFIX, payload, ch)
        if ok and SendOK(res) then
            UC.sentAt[ch] = now
            UC.sent = UC.sent + 1
            n = n + 1
        end
    end
    if onlyChannel then
        try(onlyChannel)
    else
        local list = WantedChannels()
        for i = 1, #list do try(list[i]) end
    end
    if onlyChannel then UC.pending[onlyChannel] = nil else UC.pending["*"] = nil end
    return n
end

local function URLSuffix()
    local urls = PD.UPDATE_URLS
    if type(urls) ~= "table" then return "" end
    local c, g = urls.curseforge, urls.github
    local parts, n = {}, 0
    if type(c) == "string" and c ~= "" then n = n + 1; parts[n] = c end
    if type(g) == "string" and g ~= "" then n = n + 1; parts[n] = g end
    if n == 0 then return "" end
    return " " .. table.concat(parts, "  ")
end

local function MaybeAlert()
    if UC.alertedSession or not SettingOn() then return false end
    local best, bestVer, bestN
    for build, t in pairs(UC.byBuild) do
        if t.n >= MIN_REPORTERS and (not best or build > best) then
            best, bestVer, bestN = build, t.version, t.n
        end
    end
    if not best then return false end
    local db = PD.db
    if type(db) ~= "table" then return false end
    local seen = db.updateAnnounced
    if type(seen) ~= "table" then seen = {}; db.updateAnnounced = seen end
    if seen[best] then return false end
    seen[best] = time()
    UC.alertedSession = true
    UC.alertedBuild = best
    local line = "PlayerDetector " .. tostring(bestVer) .. " is available (you have " .. tostring(PD.VERSION)
        .. "). Get it on CurseForge or GitHub (Oldkingcone)." .. URLSuffix()
    if PD.Print then PD.Print(line, "system") else print(line) end
    return true
end

function PD.UpdateCheckReceive(msg, channel, sender)
    if not SettingOn() then return false end
    if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" and channel ~= "GUILD" then
        UC.rejected = UC.rejected + 1
        return false
    end
    if IsSelf(sender) then return false end
    if not NormSender(sender) then UC.rejected = UC.rejected + 1 return false end
    local p, why = PD.UpdateCheckParse(msg)
    if not p then UC.rejected = UC.rejected + 1; UC.lastReject = why; return false end
    UC.received = UC.received + 1

    local who = NormSender(sender)
    if p.build > (PD.BUILD or 0) and p.build - (PD.BUILD or 0) <= MAX_AHEAD then
        local t = UC.byBuild[p.build]
        if not t then
            t = { n = 0, who = {}, version = p.version }
            UC.byBuild[p.build] = t
        end
        if not t.who[who] then
            t.who[who] = true
            t.n = t.n + 1
        end
        if not UC.newest or p.build > UC.newest then
            UC.newest, UC.newestVer, UC.newestN = p.build, p.version, t.n
        elseif p.build == UC.newest then
            UC.newestN = t.n
        end
        MaybeAlert()
    end

    if p.build < (PD.BUILD or 0) then
        local now = GetTime()
        if not UC.replyAt[who] or now - UC.replyAt[who] >= THROTTLE then
            UC.replyAt[who] = now
            UC.replies = UC.replies + 1
            PD.UpdateCheckBroadcast("reply", channel)
        end
    end
    return true
end

function PD.UpdateCheckFlush()
    if not SettingOn() then return 0 end
    if SendBlocked() then return 0 end
    local n = 0
    if UC.pending["*"] then n = n + PD.UpdateCheckBroadcast("queued") end
    for ch, flag in pairs(UC.pending) do
        if ch ~= "*" and flag then n = n + PD.UpdateCheckBroadcast("queued", ch) end
    end
    return n
end

local function SchedulePEW()
    if UC.delayedPew or not SettingOn() then return end
    UC.delayedPew = true
    local function go()
        UC.delayedPew = false
        if SettingOn() then PD.UpdateCheckBroadcast("pew") end
    end
    if PD.DriverAfter then
        PD.DriverAfter(PEW_DELAY, go)
    elseif C_Timer and C_Timer.After then
        pcall(C_Timer.After, PEW_DELAY, go)
    end
end

local function RegisterPrefix()
    if UC.prefixRegistered then return true end
    if not (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) then return false end
    local ok, r = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
    UC.prefixRegistered = ok and r ~= false
    return UC.prefixRegistered
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "CHAT_MSG_ADDON", "PLAYER_ENTERING_WORLD", "GROUP_ROSTER_UPDATE",
    "GUILD_ROSTER_UPDATE", "PLAYER_REGEN_ENABLED", "PLAYER_LOGIN" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event, a1, a2, a3, a4)
    if event == "CHAT_MSG_ADDON" then
        if a1 == PREFIX then
            local ok, err = pcall(PD.UpdateCheckReceive, a2, a3, a4)
            if not ok and PD.RecordAddonError then PD.RecordAddonError("update-check", err) end
        end
    elseif event == "PLAYER_LOGIN" then
        RegisterPrefix()
        UC.wasGrouped = Grouped()
    elseif event == "PLAYER_ENTERING_WORLD" then
        RegisterPrefix()
        SchedulePEW()
    elseif event == "GROUP_ROSTER_UPDATE" then
        local now = Grouped()
        local was = UC.wasGrouped
        UC.wasGrouped = now
        if now and not was then PD.UpdateCheckBroadcast("joined-group") end
    elseif event == "GUILD_ROSTER_UPDATE" then
        if not UC.guildRosterSeen then
            UC.guildRosterSeen = true
            if IsInGuild and SV(IsInGuild) then PD.UpdateCheckBroadcast("guild-roster", "GUILD") end
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        PD.UpdateCheckFlush()
    end
end)

function PD.UpdateCheckVersionLine()
    local urls = URLSuffix()
    local line = "PlayerDetector " .. tostring(PD.VERSION) .. " (build " .. tostring(PD.BUILD) .. ")."
        .. " Update check is " .. (SettingOn() and "on" or "off") .. "."
    if UC.newest then
        line = line .. " Newest seen: " .. tostring(UC.newestVer) .. " (build " .. tostring(UC.newest)
            .. ") from " .. tostring(UC.newestN) .. " player" .. (UC.newestN == 1 and "" or "s") .. "."
    else
        line = line .. " No newer version reported this session."
    end
    return line .. urls
end

PD.RegisterCommand("version", function()
    PD.Reply(PD.UpdateCheckVersionLine())
end, { "  /pd version          - This install's version and build, and the newest reported by peers" })

PD.RegisterCommand("update", function(args, msg)
    local rest = PD.SlashRest and PD.SlashRest(msg, 1) or (args and args[1]) or ""
    rest = type(rest) == "string" and rest:lower() or ""
    if rest == "on" or rest == "off" then
        if PD.SetSetting then PD.SetSetting("updateCheck", rest == "on") end
        PD.Reply("Update check " .. rest .. ".")
        return
    end
    PD.Reply("Update check is " .. (SettingOn() and "on" or "off") .. ". /pd update on|off  to change it.")
end, { "  /pd update on|off    - Ask group and guild peers for a newer PlayerDetector (on by default)" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("UpdateCheck.lua") end end
