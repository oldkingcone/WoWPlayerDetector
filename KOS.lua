----------------------------------------------------------------------
-- PlayerDetector v4.3 - Kill On Sight list
-- Manual + automatic KOS list (v4.3: anyone who kills you, on the first death),
-- proximity alert when
-- a KOS player's nameplate shows up, text export/import, and an opt-in
-- (default off) party announcement. Distinct from Toxic.lua's mob-stealing list.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before KOS.lua!") end

local IsSecretValue = issecretvalue
-- v4.4.1: no KOS size cap (retention policy: persisted lists are never truncated)
local KOS_ALERT_COOLDOWN = 120
local EXPORT_PREFIX = "PDKOS1"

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

-- v4.4.1: name -> key strings are cached (transient, wiped past 256 names)
local nameKeyCache, lowerCache, cacheN = {}, {}, 0
local function CacheRoom()
    cacheN = cacheN + 1
    if cacheN > 256 then
        for k in pairs(nameKeyCache) do nameKeyCache[k] = nil end
        for k in pairs(lowerCache) do lowerCache[k] = nil end
        cacheN = 1
    end
end
local function NameKey(name)
    local nk = nameKeyCache[name]
    if nk then return nk end
    local short = string.match(name, "^[^-]+") or name
    nk = "NAME:" .. string.upper(short)
    CacheRoom()
    nameKeyCache[name] = nk
    return nk
end
local function LowerShort(name)
    local l = lowerCache[name]
    if l then return l end
    l = string.lower(string.match(name, "^[^-]+") or name)
    CacheRoom()
    lowerCache[name] = l
    return l
end
function PD.KOSIndexDirty() PD.kosIndex = nil end
-- Additions do not throw the index away (a 20k-entry backfill was quadratic):
-- new keys are queued and folded into the index at the next lookup.
local pendingAdd, pendingN = {}, 0
local function IndexAdd(key)
    if not PD.kosIndex then return end
    if pendingN >= 4096 then PD.kosIndex = nil; wipe(pendingAdd); pendingN = 0; return end
    pendingN = pendingN + 1
    pendingAdd[pendingN] = key
end

local function KOSTable()
    if not PD.db then return nil end
    PD.db.kos = PD.db.kos or {}
    return PD.db.kos
end

local function CleanText(s, maxLen)
    s = tostring(s or ""):gsub("[|~\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return string.sub(s, 1, maxLen or 80)
end

----------------------------------------------------------------------
-- List management
----------------------------------------------------------------------
function PD.KOSGet(name, guid)
    local kos = PD.db and PD.db.kos
    if not kos then return nil, nil end
    local key = Norm(guid)
    if key and kos[key] then return kos[key], key end
    if UsableString(name) then
        local nk = NameKey(name)
        if kos[nk] then return kos[nk], nk end
        -- v4.4.1: short-name index (rebuilt only after the list changed) instead
        -- of lowercasing every KOS name on each lookup.
        local idx = PD.kosIndex
        if not idx or idx.src ~= kos then
            idx = { src = kos, names = {} }
            for k, e in pairs(kos) do
                local en = type(e) == "table" and UsableString(e.name) and string.lower(string.match(e.name, "^[^-]+") or e.name)
                if en and idx.names[en] == nil then idx.names[en] = k end
            end
            PD.kosIndex = idx
            for i = pendingN, 1, -1 do pendingAdd[i] = nil end
            pendingN = 0
        elseif pendingN > 0 then
            for i = 1, pendingN do
                local k = pendingAdd[i]
                local e = kos[k]
                local en = type(e) == "table" and UsableString(e.name) and string.lower(string.match(e.name, "^[^-]+") or e.name)
                if en and idx.names[en] == nil then idx.names[en] = k end
                pendingAdd[i] = nil
            end
            pendingN = 0
        end
        local lname = LowerShort(name)
        local k = lname and idx.names[lname]
        local e = k and kos[k]
        if e then return e, k end
    end
    return nil, nil
end


-- auto = true for entries added by the camping / repeat-killer rules.
function PD.KOSAdd(name, guid, reason, auto)
    local kos = KOSTable()
    if not kos or not UsableString(name) then return false, "no name" end
    name = CleanText(name, 64)

    -- Resolve a GUID from what we have seen if the caller only has a name.
    if not UsableString(guid) and PD.FindPvPRecord then
        local _, recKey = PD.FindPvPRecord(name)
        if UsableString(recKey) and string.upper(recKey):match("^PLAYER%-") then
            guid = recKey
        end
    end
    if not UsableString(guid) and PD.FindSeenEnemyByName then
        local _, seenGuid = PD.FindSeenEnemyByName(name)
        guid = seenGuid
    end

    -- Players you removed by hand are not re-added automatically.
    if auto and PD.KOSIsIgnored(name, guid) then return false, "ignored" end

    local existing, existingKey = PD.KOSGet(name, guid)
    if existing then
        if auto then
            -- Keep the newest automatic reason (e.g. "killed you" -> "camped you").
            if existing.auto and UsableString(reason) then existing.reason = CleanText(reason, 80) end
            return false, "already listed"
        end
        existing.reason = CleanText(reason, 80) ~= "" and CleanText(reason, 80) or existing.reason
        existing.auto = false
        -- Upgrade a name-only entry to a GUID key once we know it.
        local key = Norm(guid)
        if key and existingKey ~= key then
            kos[existingKey] = nil
            PD.kosIndex = nil
            kos[key] = existing
            PD.kosIndex = nil
            existing.guid = key
        end
        return true, "updated"
    end
    if not auto and PD.db.kosIgnore then
        PD.db.kosIgnore[NameKey(name)] = nil
        if Norm(guid) then PD.db.kosIgnore[Norm(guid)] = nil end
    end


    local key = Norm(guid) or NameKey(name)
    IndexAdd(key)
    kos[key] = {
        name = name,
        guid = Norm(guid),
        reason = CleanText(reason, 80),
        addedAt = time(),
        auto = auto and true or false,
        sightings = 0,
    }
    if auto then
        PD.Print(PD.ColorText("KOS:", 1, 0.2, 0.2) .. " added " .. name .. " (" .. tostring(reason) .. "). /pd kos remove "
            .. name .. " to undo.")
    end
    return true, "added"
end

-- Manual removals are remembered so the auto-add rule does not undo them.
local function IgnoreTable()
    if not PD.db then return nil end
    PD.db.kosIgnore = PD.db.kosIgnore or {}
    return PD.db.kosIgnore
end

function PD.KOSIsIgnored(name, guid)
    local ig = PD.db and PD.db.kosIgnore
    if not ig then return false end
    local key = Norm(guid)
    if key and ig[key] then return true end
    return UsableString(name) and ig[NameKey(name)] and true or false
end

function PD.KOSRemove(name, keepIgnore)
    local kos = KOSTable()
    if not kos then return false end
    local e, key = PD.KOSGet(name)
    if not e then return false end
    kos[key] = nil
    PD.kosIndex = nil
    if not keepIgnore then
        local ig = IgnoreTable()
        ig[NameKey(e.name or name)] = time()
        if e.guid then ig[e.guid] = time() end
    end
    return true
end

-- v4.3 one-time backfill: everyone who has ever killed you joins the list.
-- Most recent killers first, so the 500 cap keeps the relevant ones.
function PD.KOSBackfillKillers()
    local kos = KOSTable()
    if not kos or not (PD.db and PD.db.pvpRecord) then return 0 end
    local list = {}
    for key, rec in pairs(PD.db.pvpRecord) do
        if type(rec) == "table" and (tonumber(rec.killedUs) or 0) > 0 then
            local name = rec.name or rec.lastSeenName or rec.fullName
            if UsableString(name) then
                list[#list + 1] = { key = key, rec = rec, name = name, t = tonumber(rec.lastSeenAt) or 0 }
            end
        end
    end
    table.sort(list, function(a, b) return a.t > b.t end)
    local added = 0
    for _, item in ipairs(list) do
        local guid = string.upper(tostring(item.key)):match("^PLAYER%-") and item.key or nil
        if not PD.KOSGet(item.name, guid) and not PD.KOSIsIgnored(item.name, guid) then
            local d = tonumber(item.rec.killedUs) or 1
            local k = Norm(guid) or NameKey(item.name)
            IndexAdd(k)
            kos[k] = {
                name = item.name, guid = Norm(guid),
                reason = d == 1 and "killed you" or ("killed you " .. d .. " times"),
                addedAt = time(), auto = true, sightings = 0,
            }
            added = added + 1
        end
    end
    return added
end

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("kos-backfill-v43", function()
        if not PD.db or PD.db.kosBackfillV43 then return end
        local n = PD.KOSBackfillKillers()
        PD.db.kosBackfillV43 = true
        if n > 0 then
            PD.Print(PD.ColorText("KOS:", 1, 0.2, 0.2) .. " added " .. n .. " players who have killed you before (v4.3 rule). /pd kos to review.")
        end
    end)
end

----------------------------------------------------------------------
-- Proximity alert (fed by RecordEnemy via Rivals.lua's enemySeenHandlers)
----------------------------------------------------------------------
PD.kosAlertThrottle = PD.kosAlertThrottle or {}
local partyThrottle = {}

local function MaybeAnnounceToParty(text, key)
    if not PD.GetSetting("kosPartyAnnounce") then return end
    if not (IsInGroup and IsInGroup()) or (IsInRaid and IsInRaid()) then return end
    if InCombatLockdown and InCombatLockdown() then return end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then return end
    if not (C_ChatInfo and C_ChatInfo.SendChatMessage) then return end
    local now = time()
    if partyThrottle[key] and (now - partyThrottle[key]) < 300 then return end
    partyThrottle[key] = now
    local ok, err = pcall(C_ChatInfo.SendChatMessage, text, "PARTY")
    if not ok and PD.Debug then PD.Debug("KOS party announce blocked: " .. tostring(err)) end
end

local function OnEnemySeen(name, guid, class, level, race, realm)
    if not PD.GetSetting("kosAlerts") then return end
    local entry, key = PD.KOSGet(name, guid)
    if not entry then return end

    -- Upgrade name-only entries to the GUID now that we have one.
    local normGuid = Norm(guid)
    if normGuid and key ~= normGuid then
        PD.db.kos[key] = nil
        PD.kosIndex = nil
        PD.db.kos[normGuid] = entry
        PD.kosIndex = nil
        entry.guid = normGuid
        key = normGuid
    end

    local now = time()
    entry.lastSeenAt = now
    entry.lastSeenZone = GetZoneText and GetZoneText() or nil
    local last = PD.kosAlertThrottle[key]
    if last and (now - last) < KOS_ALERT_COOLDOWN then return end
    PD.kosAlertThrottle[key] = now
    entry.sightings = (entry.sightings or 0) + 1
    PD.session.kosSightings = (PD.session.kosSightings or 0) + 1

    local display = (UsableString(realm) and (name .. "-" .. realm)) or name
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, guid)
    local record = rec and string.format(" | you %dk / %dd", tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0) or ""
    local color = PD.GetClassColor(class or (rec and rec.class) or "UNKNOWN")
    PD.ChatImportant(PD.ColorText("KOS NEARBY:", 1, 0.1, 0.1) .. " " .. color .. display .. "|r"
        .. (level and (" lvl " .. tostring(level)) or "") .. " - " .. tostring(entry.reason or "") .. record)
    if PD.ShowTopAlert then
        PD.ShowTopAlert("kos:" .. key, "KILL ON SIGHT", display .. " is nearby" .. record, { 1, 0.1, 0.1 }, KOS_ALERT_COOLDOWN, 4)
    end
    if PD.GetSetting("kosSound") and PD.PlayAlertSound then
        PD.PlayAlertSound("special", "kos:" .. key, 20, "Master")
    end
    MaybeAnnounceToParty("[PlayerDetector] KOS spotted: " .. display .. " (" .. tostring(entry.lastSeenZone or "?") .. ")", key)
end

PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = OnEnemySeen

----------------------------------------------------------------------
-- Export / import (plain text, one line)
----------------------------------------------------------------------
function PD.KOSExportString()
    local kos = KOSTable() or {}
    local parts = { EXPORT_PREFIX }
    local rows = {}
    for _, e in pairs(kos) do rows[#rows + 1] = e end
    table.sort(rows, function(a, b) return (a.name or "") < (b.name or "") end)
    for _, e in ipairs(rows) do
        parts[#parts + 1] = CleanText(e.name, 64) .. "~" .. CleanText(e.reason, 80)
    end
    return table.concat(parts, "|")
end

function PD.KOSImportString(text)
    text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if string.sub(text, 1, #EXPORT_PREFIX) ~= EXPORT_PREFIX then
        return 0, "not a PlayerDetector KOS string (should start with " .. EXPORT_PREFIX .. ")"
    end
    local added, first = 0, true
    for chunk in (text .. "|"):gmatch("([^|]*)|") do
        if first then
            first = false
        elseif chunk ~= "" then
            local name, reason = chunk:match("^([^~]+)~?(.*)$")
            if name and name:match("%S") then
                local ok, status = PD.KOSAdd(name, nil, reason ~= "" and reason or "imported", false)
                if ok and status == "added" then added = added + 1 end
            end
        end
    end
    return added
end

local textFrame = nil
local function ShowTextWindow(title, text, onAccept)
    if not textFrame then
        local f = CreateFrame("Frame", "PDKOSTextFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(520, 220)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f.hint:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -32)
        f.hint:SetWidth(490)
        f.hint:SetJustifyH("LEFT")
        f.edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
        f.edit:SetSize(480, 24)
        f.edit:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -80)
        f.edit:SetAutoFocus(false)
        f.edit:SetMaxLetters(0)
        f.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() f:Hide() end)
        f.accept = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.accept:SetSize(120, 24)
        f.accept:SetPoint("BOTTOM", f, "BOTTOM", 0, 16)
        f:Hide()
        textFrame = f
    end
    local f = textFrame
    f.title:SetText(title)
    f.edit:SetText(text or "")
    if onAccept then
        f.hint:SetText("Paste a " .. EXPORT_PREFIX .. " string below, then click Import.")
        f.accept:SetText("Import")
        f.accept:SetScript("OnClick", function()
            onAccept(f.edit:GetText())
            f:Hide()
        end)
        f.accept:Show()
    else
        f.hint:SetText("Press Ctrl+C to copy. Share it with friends; they import it with /pd kos import.")
        f.accept:Hide()
    end
    f:Show()
    f.edit:SetFocus()
    f.edit:HighlightText()
end

----------------------------------------------------------------------
-- /pd kos
----------------------------------------------------------------------
local function PrintKOSList()
    local kos = KOSTable() or {}
    local rows = {}
    for _, e in pairs(kos) do rows[#rows + 1] = e end
    if #rows == 0 then
        PD.Print("KOS list is empty. /pd kos add <name> [reason]")
        return
    end
    table.sort(rows, function(a, b) return (a.addedAt or 0) > (b.addedAt or 0) end)
    PD.Print("|cffff3333Kill On Sight|r (" .. #rows .. "):")
    for _, e in ipairs(rows) do
        local rec = PD.FindPvPRecord and PD.FindPvPRecord(e.name, e.guid)
        local stats = rec and string.format(" %dk/%dd", tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0) or ""
        local seen = e.lastSeenAt and (" | seen " .. PD.FormatAgo(e.lastSeenAt)) or ""
        PD.Print("  " .. tostring(e.name) .. stats .. " - " .. tostring(e.reason or "") .. (e.auto and " |cff888888(auto)|r" or "") .. seen)
    end
end

PD.RegisterCommand("kos", function(args, msg)
    local sub = args[2] or "list"
    if sub == "add" then
        local rest = PD.SlashRest(msg, 2)
        local name, reason = rest:match("^(%S+)%s*(.*)$")
        if not name and UnitExists("target") and UnitIsPlayer("target") then
            name = UnitName("target")
            reason = ""
        end
        if not UsableString(name) then
            PD.Print("Usage: /pd kos add <name> [reason]   (or target the player)")
            return
        end
        local guid = UnitExists("target") and PD.SafeUnitName("target") == name and UnitGUID("target") or nil
        local ok, status = PD.KOSAdd(name, guid, reason ~= "" and reason or "manual", false)
        PD.Print(ok and ("KOS " .. status .. ": " .. name) or ("KOS: " .. tostring(status)))
    elseif sub == "remove" or sub == "del" then
        local name = PD.SlashRest(msg, 2)
        if name == "" then PD.Print("Usage: /pd kos remove <name>") return end
        PD.Print(PD.KOSRemove(name) and ("Removed " .. name .. " from KOS (won't be auto-added again; /pd kos add re-lists them)") or (name .. " is not on the KOS list"))
    elseif sub == "clear" then
        if args[3] ~= "confirm" then
            PD.Print("This removes every KOS entry. Type /pd kos clear confirm")
            return
        end
        PD.db.kos = {}
        PD.kosIndex = nil
        PD.Print("KOS list cleared")
    elseif sub == "clearauto" then
        local n = 0
        for k, e in pairs(KOSTable() or {}) do
            if e.auto then PD.db.kos[k] = nil n = n + 1; PD.kosIndex = nil end
        end
        PD.Print("Removed " .. n .. " auto-added KOS entries")
    elseif sub == "export" then
        ShowTextWindow("Export KOS list", PD.KOSExportString(), nil)
    elseif sub == "import" then
        local inline = PD.SlashRest(msg, 2)
        local function DoImport(text)
            local added, err = PD.KOSImportString(text)
            PD.Print(err and ("Import failed: " .. err) or ("Imported " .. added .. " KOS entries"))
        end
        if inline ~= "" then DoImport(inline) else ShowTextWindow("Import KOS list", "", DoImport) end
    elseif sub == "alerts" then
        PD.SetSetting("kosAlerts", not PD.GetSetting("kosAlerts"))
        PD.Print("KOS proximity alerts " .. (PD.GetSetting("kosAlerts") and "ON" or "OFF"))
    elseif sub == "party" then
        PD.SetSetting("kosPartyAnnounce", not PD.GetSetting("kosPartyAnnounce"))
        PD.Print("KOS party announcements " .. (PD.GetSetting("kosPartyAnnounce") and "ON (party chat only, 5 min per player)" or "OFF"))
    elseif sub == "window" or sub == "ui" then
        if PD.ShowKOSWindow then PD.ShowKOSWindow("mine") end
    elseif sub == "shared" then
        local arg = args[3]
        if arg == "on" or arg == "off" then
            PD.SetSetting("shareKOS", arg == "on")
            PD.Print("Sharing your KOS list with other addon users " .. (arg == "on" and "ON" or "OFF") .. " (notes are never shared).")
        elseif arg == "receive" then
            PD.SetSetting("receiveSharedKOS", not PD.GetSetting("receiveSharedKOS"))
            PD.Print("Receiving shared KOS " .. (PD.GetSetting("receiveSharedKOS") and "ON" or "OFF"))
        elseif arg == "alerts" then
            PD.SetSetting("sharedKOSAlerts", not PD.GetSetting("sharedKOSAlerts"))
            PD.Print("Shared KOS alerts " .. (PD.GetSetting("sharedKOSAlerts") and "ON" or "OFF"))
        elseif arg == "min" and tonumber(args[4]) then
            PD.SetSetting("sharedKOSMinReporters", math.max(1, math.min(20, math.floor(tonumber(args[4])))))
            PD.Print("Shared KOS alerts need " .. PD.GetSetting("sharedKOSMinReporters") .. " reporter(s).")
        elseif arg == "add" and args[4] and PD.SharedKOSAddToMine then
            local ok, status = PD.SharedKOSAddToMine(args[4])
            PD.Print(ok and ("Added " .. args[4] .. " to your KOS list.") or ("KOS: " .. tostring(status)))
        elseif PD.ShowKOSWindow then
            PD.ShowKOSWindow("shared")
        end
    else
        PrintKOSList()
    end
end, {
    "  /pd kos [list]       - Show Kill On Sight list",
    "  /pd kos add <name> [reason] / remove <name> - Edit the list (anyone who kills you is added automatically; removed players stay off)",
    "  /pd kos export | import [string] - Copy or paste the list as text",
    "  /pd kos alerts | party | clearauto | clear confirm - Toggles and cleanup",
    "  /pd kos window - KOS window (My KOS / Shared KOS tabs, Add to my KOS)",
    "  /pd kos shared [on|off|receive|alerts|min N|add Name-Realm] - Shared KOS from other addon users",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("KOS.lua") end end
