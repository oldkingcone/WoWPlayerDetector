----------------------------------------------------------------------
-- PlayerDetector v4.3 - Kill On Sight list
-- Manual + automatic KOS list (v4.3: anyone who kills you, on the first death),
-- proximity alert when
-- a KOS player's nameplate shows up, text export/import, and an opt-in
-- (default off) party announcement. Distinct from Toxic.lua's mob-stealing list.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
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
-- v4.5.10: the key is the FULL name ("First Last"). A realm suffix is not part of it and a hyphen never
-- cuts a surname off. Quotes and extra spaces are ignored; case is ignored (upper-cased key).
local function BaseName(name)
    return (PD.SplitName and PD.SplitName(name)) or string.match(name, "^[^-]+") or name
end
local function NameKey(name)
    local nk = nameKeyCache[name]
    if nk then return nk end
    nk = "NAME:" .. string.upper(BaseName(name))
    CacheRoom()
    nameKeyCache[name] = nk
    return nk
end
local function LowerShort(name)
    local l = lowerCache[name]
    if l then return l end
    l = string.lower(BaseName(name))
    CacheRoom()
    lowerCache[name] = l
    return l
end
PD.KOSNameKey = NameKey
-- first word of a lower-cased full name, and whether there is a second word
local function FirstWord(lname)
    local f, rest = string.match(lname, "^(%S+)%s*(.-)$")
    return f, rest ~= nil and rest ~= ""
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
-- Index of the list: full lower-case name -> key, and (legacy) first-name-only entries by lower-case first name.
local function IndexEntry(idx, key, e)
    if type(e) ~= "table" or not UsableString(e.name) then return end
    local ln = string.lower(BaseName(e.name))
    if idx.names[ln] == nil then idx.names[ln] = key end
    local _, two = FirstWord(ln)
    if not two and idx.legacy[ln] == nil then idx.legacy[ln] = key end
end

-- strict = true: guid or the exact full name only (adds, removes, imports).
-- default (detection, tooltips): a first-name-only entry saved by an older version still matches the first
-- word of a full name, because the surname was never stored for it.
function PD.KOSGet(name, guid, strict)
    local kos = PD.db and PD.db.kos
    if not kos then return nil, nil end
    local key = Norm(guid)
    if key and kos[key] then return kos[key], key end
    if UsableString(name) then
        local nk = NameKey(name)
        if kos[nk] then return kos[nk], nk end
        -- v4.4.1: name index (rebuilt only after the list changed) instead of lowercasing
        -- every KOS name on each lookup.
        local idx = PD.kosIndex
        if not idx or idx.src ~= kos then
            idx = { src = kos, names = {}, legacy = {} }
            for k, e in pairs(kos) do IndexEntry(idx, k, e) end
            PD.kosIndex = idx
            for i = pendingN, 1, -1 do pendingAdd[i] = nil end
            pendingN = 0
        elseif pendingN > 0 then
            for i = 1, pendingN do
                local k = pendingAdd[i]
                IndexEntry(idx, k, kos[k])
                pendingAdd[i] = nil
            end
            pendingN = 0
        end
        local lname = LowerShort(name)
        local k = lname and idx.names[lname]
        local e = k and kos[k]
        if e then return e, k end
        if not strict and lname then
            local first, two = FirstWord(lname)
            if two then
                k = idx.legacy[first]
                e = k and kos[k]
                if e then return e, k, true end   -- third return: matched by first name only
            end
        end
    end
    return nil, nil
end


-- auto = true for entries added by the camping / repeat-killer rules.
function PD.KOSAdd(name, guid, reason, auto)
    local kos = KOSTable()
    if not kos or not UsableString(name) then return false, "no name" end
    -- v4.5.10: the whole "First Last" is the name; quotes are dropped; a realm suffix is kept apart
    local realm
    name, realm = PD.SplitName(name)
    if not UsableString(name) then return false, "no name" end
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

    local existing, existingKey = PD.KOSGet(name, guid, true)
    if existing then
        -- a first-name-only entry found again by its GUID learns the full name
        if UsableString(existing.name) and name ~= existing.name then
            local ef, etwo = FirstWord(string.lower(BaseName(existing.name)))
            local nf, ntwo = FirstWord(string.lower(name))
            if not etwo and ntwo and ef == nf then existing.name = name; PD.kosIndex = nil end
        end
        if auto then
            -- Keep the newest automatic reason (e.g. "killed you" -> "camped you").
            if existing.auto and UsableString(reason) then existing.reason = CleanText(reason, 80) end
            return false, "already listed"
        end
        -- v4.5.10: a plain re-add ("manual") no longer replaces a real reason
        local newReason = CleanText(reason, 80)
        if newReason ~= "" and not (newReason == "manual" and UsableString(existing.reason)) then existing.reason = newReason end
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
        realm = UsableString(realm) and realm or nil,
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
    if not UsableString(name) then return false end
    if ig[NameKey(name)] then return true end
    -- markers saved by 4.5.9 and older were keyed by the first name only
    local first, two = FirstWord(LowerShort(name))
    if two and first and ig["NAME:" .. string.upper(first)] then return true end
    return false
end

-- Case-insensitive, quotes ignored. The exact full name wins; a bare first name ("Fetto") removes the one
-- entry that starts with it when there is exactly one. Returns removed?, the entry's name.
function PD.KOSRemove(name, keepIgnore)
    local kos = KOSTable()
    if not kos then return false end
    local e, key = PD.KOSGet(name, nil, true)
    if not e and UsableString(name) then
        local base = BaseName(name)
        local want = base and string.lower(base)
        if want and not string.find(want, " ", 1, true) then
            local hitE, hitK, n = nil, nil, 0
            for k, v in pairs(kos) do
                if type(v) == "table" and UsableString(v.name) then
                    local f = FirstWord(string.lower(BaseName(v.name)))
                    if f == want then n = n + 1; hitE, hitK = v, k end
                end
            end
            if n == 1 then e, key = hitE, hitK end
        end
    end
    if not e then return false end
    kos[key] = nil
    PD.kosIndex = nil
    if not keepIgnore then
        local ig = IgnoreTable()
        ig[NameKey(e.name or name)] = time()
        if e.guid then ig[e.guid] = time() end
    end
    return true, e.name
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
    local entry, key, byFirstName = PD.KOSGet(name, guid)
    if not entry then return end

    local normGuid = Norm(guid)
    if byFirstName then
        -- v4.5.10: an entry saved with only a first name (4.5.9 and older). It still alerts, but it is
        -- never bound to this player (it cannot be told which "Fetto" was meant). The full names seen are
        -- remembered so /pd kos review can offer them.
        local seen = entry.seenAs
        if type(seen) ~= "table" then seen = {}; entry.seenAs = seen end
        local have = false
        for i = 1, #seen do if seen[i] == name then have = true break end end
        if not have and #seen < 5 then seen[#seen + 1] = name end
    else
        -- Upgrade name-only entries to the GUID now that we have one.
        if normGuid and key ~= normGuid then
            PD.db.kos[key] = nil
            PD.kosIndex = nil
            PD.db.kos[normGuid] = entry
            PD.kosIndex = nil
            entry.guid = normGuid
            key = normGuid
        end
        -- Learn the full name (and the real capitalisation) from the unit itself.
        if UsableString(name) and entry.name ~= name then
            local seenBase = BaseName(name)
            local le, ln = string.lower(BaseName(entry.name or "")), string.lower(seenBase)
            local ef, etwo = FirstWord(le)
            local nf, ntwo = FirstWord(ln)
            if le == ln or (entry.guid and entry.guid == normGuid and not etwo and ntwo and ef == nf) then
                entry.name = seenBase
                PD.kosIndex = nil
            end
        end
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
    if byFirstName then display = display .. " (first name only: " .. tostring(entry.name) .. ")" end
    PD.ChatImportant(PD.ColorText("KOS NEARBY:", 1, 0.1, 0.1) .. " " .. color .. display .. "|r"
        .. (level and (" lvl " .. (PD.LevelText and PD.LevelText(level) or tostring(level))) or "") .. " - " .. tostring(entry.reason or "") .. record)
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
-- v4.6.0: PDKOS2 carries name (First Last[-Realm]), class, date added and reason.
-- Never notes (KOS import notes, /pd note text): those stay private.
--   PDKOS2;First Last~CLASS~1733400000~reason;Other Name-Realm~~~;...
-- ";" separates entries (a "|" inside an edit box can be read as a UI escape
-- such as |T or |c by the client); PDKOS1 strings still import.
local EXPORT2_PREFIX = "PDKOS2"
PD.KOS_EXPORT_PREFIX = EXPORT2_PREFIX
local function Clean2(s, maxLen) return (CleanText(s, maxLen):gsub(";", ",")) end
local function ExportClass(e)
    local c = e.class
    if not UsableString(c) and PD.FindPvPRecord then
        local rec = PD.FindPvPRecord(e.name, e.guid)
        c = rec and rec.class
    end
    if UsableString(c) and c:upper():match("^%u+$") and #c <= 20 then return c:upper() end
    return ""
end

function PD.KOSExportString()
    local kos = KOSTable() or {}
    local parts = { EXPORT2_PREFIX }
    local rows = {}
    for _, e in pairs(kos) do if type(e) == "table" and UsableString(e.name) then rows[#rows + 1] = e end end
    table.sort(rows, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
    for _, e in ipairs(rows) do
        local who = e.name .. (UsableString(e.realm) and ("-" .. e.realm) or "")
        local added = tonumber(e.srcAddedAt) or tonumber(e.addedAt)
        parts[#parts + 1] = Clean2(who, 80) .. "~" .. ExportClass(e) .. "~" .. (added and tostring(math.floor(added)) or "")
            .. "~" .. Clean2(e.reason, 80)
    end
    return table.concat(parts, ";"), #rows
end

-- text -> list of { name, class, added, reason } for PDKOS1 / PDKOS2, or nil, error
function PD.KOSParseExport(text)
    text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local head = string.upper(string.sub(text, 1, 6))
    local out = {}
    if head == EXPORT2_PREFIX then
        local body = string.sub(text, 7)
        for chunk in (body .. ";"):gmatch("([^;|]*)[;|]") do
            if chunk ~= "" then
                local name, class, added, reason = chunk:match("^([^~]*)~?([^~]*)~?([^~]*)~?(.*)$")
                if name and name:match("%S") then
                    class = class and class:upper():match("^%u+$") or nil
                    added = tonumber(added)
                    if added and (added < 946684800 or added > 4102444800) then added = nil end
                    out[#out + 1] = { name = name:gsub("^%s+", ""):gsub("%s+$", ""), class = class,
                        added = added and math.floor(added) or nil, reason = reason ~= "" and reason or nil }
                end
            end
        end
        return out
    elseif head == EXPORT_PREFIX then
        for chunk in (string.sub(text, 7) .. "|"):gmatch("([^|]*)|") do
            if chunk ~= "" then
                local name, reason = chunk:match("^([^~]+)~?(.*)$")
                if name and name:match("%S") then out[#out + 1] = { name = name, reason = reason ~= "" and reason or nil } end
            end
        end
        return out
    end
    return nil, "not a PlayerDetector KOS string (should start with " .. EXPORT2_PREFIX .. " or " .. EXPORT_PREFIX .. ")"
end

function PD.KOSImportString(text)
    local list, err = PD.KOSParseExport(text)
    if not list then return 0, err end
    local added = 0
    for _, it in ipairs(list) do
        local ok, status = PD.KOSAdd(it.name, nil, it.reason or "imported", false)
        if ok and status == "added" then
            added = added + 1
            local e = PD.KOSGet(it.name, nil, true)
            if e then
                if it.class and not e.class then e.class = it.class end
                if it.added then e.srcAddedAt = it.added end
            end
        end
    end
    return added
end

-- /pd kos export and the KOS window's Export... button
function PD.KOSExportOpen()
    local s, n = PD.KOSExportString()
    if PD.KOSShowTextWindow then PD.KOSShowTextWindow("Export KOS list (" .. tostring(n) .. ")", s, nil) end
    return s, n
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
        f.hint:SetText("Paste a " .. EXPORT2_PREFIX .. " (or " .. EXPORT_PREFIX .. ") string below, then click Import.")
        f.accept:SetText("Import")
        f.accept:SetScript("OnClick", function()
            onAccept(f.edit:GetText())
            f:Hide()
        end)
        f.accept:Show()
    else
        f.hint:SetText("Press Ctrl+C to copy. Name, class, date added and reason only (never your notes). Friends paste it with "
            .. "/pd kos import, or in the KOS window's Import... box.")
        f.accept:Hide()
    end
    f:Show()
    f.edit:SetFocus()
    f.edit:HighlightText()
end
PD.KOSShowTextWindow = ShowTextWindow

----------------------------------------------------------------------
-- /pd kos
----------------------------------------------------------------------
local IsFirstNameOnly
local function PrintKOSList()
    local kos = KOSTable() or {}
    local rows = {}
    for _, e in pairs(kos) do rows[#rows + 1] = e end
    if #rows == 0 then
        PD.Print("KOS list is empty. /pd kos add <name> [reason]")
        return
    end
    if PD.KOSSortRows then PD.KOSSortRows(rows) else table.sort(rows, function(a, b) return (a.addedAt or 0) > (b.addedAt or 0) end) end
    PD.Print("|cffff3333Kill On Sight|r (" .. #rows .. "):" .. ((PD.GetSetting("kosSortThreat") and PD.GankerThreat) and " (by threat)" or ""))
    for _, e in ipairs(rows) do
        local rec = PD.FindPvPRecord and PD.FindPvPRecord(e.name, e.guid)
        local stats = rec and string.format(" %dk/%dd", tonumber(rec.weKilled) or 0, tonumber(rec.killedUs) or 0) or ""
        local seen = e.lastSeenAt and (" | seen " .. PD.FormatAgo(e.lastSeenAt)) or ""
        local who = tostring(e.name) .. (UsableString(e.realm) and ("-" .. e.realm) or "")
        local flag = IsFirstNameOnly(e) and " |cffffaa00(first name only: /pd kos review)|r" or ""
        PD.Print("  " .. who .. stats .. " - " .. tostring(e.reason or "") .. (e.auto and " |cff888888(auto)|r" or "") .. flag .. seen)
    end
end

-- Entries saved without a surname by 4.5.9 and older (only meaningful where names are "First Last").
function IsFirstNameOnly(e)
    if type(e) ~= "table" or not UsableString(e.name) then return false end
    if not (PD.SecondNameIsSurname and PD.SecondNameIsSurname()) then return false end
    local _, two = FirstWord(string.lower(BaseName(e.name)))
    return not two
end
function PD.KOSReviewList()
    local out = {}
    for k, e in pairs(KOSTable() or {}) do
        if IsFirstNameOnly(e) then out[#out + 1] = { key = k, entry = e } end
    end
    table.sort(out, function(x, y) return string.lower(x.entry.name) < string.lower(y.entry.name) end)
    return out
end

-- merge src into dst (both are KOS entries): every reason and note is kept, the earliest date wins
function PD.KOSMergeEntries(dst, src)
    if dst == src or type(dst) ~= "table" or type(src) ~= "table" then return dst end
    local function join(a, b, sep)
        if not UsableString(b) then return a end
        if not UsableString(a) then return b end
        if b == "manual" then return a end            -- the placeholder reason is not worth keeping next to a real one
        if a == "manual" and sep == "; " then return b end
        if a == b or string.find(a, b, 1, true) then return a end
        return a .. sep .. b
    end
    local a1, a2 = tonumber(dst.addedAt), tonumber(src.addedAt)
    if a2 and (not a1 or a2 < a1) then   -- the older entry's text comes first (deterministic whichever table was visited first)
        dst.reason = join(src.reason, dst.reason, "; ")
        dst.note = join(src.note, dst.note, " | ")
    else
        dst.reason = join(dst.reason, src.reason, "; ")
        dst.note = join(dst.note, src.note, " | ")
    end
    if a2 and (not a1 or a2 < a1) then dst.addedAt = a2 end
    local l1, l2 = tonumber(dst.lastSeenAt), tonumber(src.lastSeenAt)
    if l2 and (not l1 or l2 > l1) then dst.lastSeenAt = l2; dst.lastSeenZone = src.lastSeenZone or dst.lastSeenZone end
    dst.sightings = (tonumber(dst.sightings) or 0) + (tonumber(src.sightings) or 0)
    if src.auto == false then dst.auto = false end
    dst.guid = dst.guid or src.guid
    dst.source = dst.source or src.source
    dst.realm = dst.realm or src.realm
    dst.srcAddedAt = dst.srcAddedAt or src.srcAddedAt
    dst.class = dst.class or src.class
    dst.level = dst.level or src.level
    return dst
end

local function KOSUsage(why)
    PD.Print("Usage: /pd kos add <First Last> [- reason]   (or target the player). The whole name goes before the dash or |; quotes are optional."
        .. (why and (" (" .. why .. ")") or ""))
end

PD.RegisterCommand("kos", function(args, msg)
    local sub = args[2] or "list"
    if sub == "add" then
        local rest = PD.SlashRest(msg, 2)
        local name, realm, reason, why
        if rest == "" then
            if UnitExists("target") and UnitIsPlayer("target") then
                name, reason = UnitName("target"), ""
            end
        else
            name, realm, reason, why = PD.ParseNameAndReason(rest)
        end
        if not UsableString(name) then KOSUsage(why) return end
        local guid
        if UnitExists("target") and UnitIsPlayer("target") then
            local tn = PD.SafeUnitName("target")
            if UsableString(tn) and string.lower(tn) == string.lower(name) then guid = UnitGUID("target") end
        end
        local full = realm and (name .. "-" .. realm) or name
        local ok, status = PD.KOSAdd(full, guid, (reason and reason ~= "") and reason or "manual", false)
        PD.Print(ok and ("KOS " .. status .. ": " .. name .. ((reason and reason ~= "") and (" - " .. reason) or "")) or ("KOS: " .. tostring(status)))
    elseif sub == "remove" or sub == "del" or sub == "rm" then
        local rest = PD.SlashRest(msg, 2)
        if rest == "" then PD.Print("Usage: /pd kos remove <First Last>   (quotes optional, not case sensitive)") return end
        local name = PD.ParseNameAndReason(rest) or PD.CleanName(rest) or rest
        local ok, removed = PD.KOSRemove(name)
        if ok then
            PD.Print("Removed " .. tostring(removed or name) .. " from KOS (won't be auto-added again; /pd kos add re-lists them)")
        else
            local hint = ""
            local f = FirstWord(string.lower(BaseName(name)))
            local one = f and PD.KOSGet(f, nil, true)
            if one then hint = " A first-name-only entry '" .. tostring(one.name) .. "' exists: /pd kos remove " .. tostring(one.name) end
            PD.Print(name .. " is not on the KOS list." .. hint)
        end
    elseif sub == "review" then
        local list = PD.KOSReviewList()
        if #list == 0 then PD.Print("KOS review: every entry has a full name.") return end
        PD.Print("|cffff3333KOS review|r: " .. #list .. " first-name-only entries (saved before 4.5.10; the surname was never stored). They still alert on that first name.")
        PD.Print("  Fix one: /pd kos fix <First> = <First Last>     Remove: /pd kos remove <First>")
        for i = 1, math.min(#list, 25) do
            local e = list[i].entry
            local hint = ""
            if type(e.seenAs) == "table" and #e.seenAs > 0 then hint = " | seen as: " .. table.concat(e.seenAs, ", ") end
            local r = type(e.reason) == "string" and e.reason or ""
            if r:match("^%u[%l']+$") then hint = hint .. " | reason '" .. r .. "' may be the surname" end
            PD.Print("  " .. e.name .. (r ~= "" and (" - " .. r) or "") .. hint)
        end
        if #list > 25 then PD.Print("  ...and " .. (#list - 25) .. " more (/pd kos window).") end
    elseif sub == "fix" or sub == "rename" then
        local rest = PD.SlashRest(msg, 2)
        local a, b = rest:match("^(.-)%s*=%s*(.-)$")
        local oldName = a and PD.CleanName(a)
        local newName = b and PD.SplitName(b)
        if not oldName or not newName or not PD.IsPlausibleName(newName) then
            PD.Print("Usage: /pd kos fix <First> = <First Last>   (gives a first-name-only entry its full name)")
            return
        end
        local kos = KOSTable()
        local e, key = PD.KOSGet(oldName, nil, true)
        if not e then PD.Print(oldName .. " is not on the KOS list.") return end
        local of = FirstWord(string.lower(BaseName(e.name)))
        local nf = FirstWord(string.lower(newName))
        if of ~= nf then PD.Print("The full name has to start with " .. tostring(e.name) .. ".") return end
        newName = PD.TidyName(newName)
        local target, tkey = PD.KOSGet(newName, nil, true)
        if target and target ~= e then
            PD.KOSMergeEntries(target, e)
            kos[key] = nil
        else
            e.name = newName
            e.seenAs = nil
            if not e.guid then
                kos[key] = nil
                kos[NameKey(newName)] = e
            end
        end
        PD.kosIndex = nil
        PD.Print("KOS: " .. oldName .. " is now " .. newName)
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
        PD.KOSExportOpen()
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
            local who = PD.CleanName(PD.SlashRest(msg, 3)) or args[4]
            local ok, status = PD.SharedKOSAddToMine(who)
            PD.Print(ok and ("Added " .. who .. " to your KOS list.") or ("KOS: " .. tostring(status)))
        elseif PD.ShowKOSWindow then
            PD.ShowKOSWindow("shared")
        end
    else
        PrintKOSList()
    end
end, {
    "  /pd kos [list]       - Show Kill On Sight list",
    "  /pd kos add <First Last> [- reason] | remove <First Last> - Edit the list. The whole name is the player; a reason follows ' - ' or '|'; quotes optional; remove ignores case (anyone who kills you is added automatically; removed players stay off)",
    "  /pd kos review | fix <First> = <First Last> - Entries saved with a first name only (older versions) and how to fix them",
    "  /pd kos export | import [string] - Copy or paste the list as a PDKOS2 string (name, class, date, reason; never notes)",
    "  /pd kos alerts | party | clearauto | clear confirm - Toggles and cleanup",
    "  /pd kos window - KOS window (My KOS / Shared KOS tabs, Add to my KOS)",
    "  /pd kos shared [on|off|receive|alerts|min N|add First Last] - Shared KOS from other addon users",
})

----------------------------------------------------------------------
-- v4.5.10 migration: names saved as "\"First", the first word only, or First-Last by an import
-- Nothing is deleted. Duplicates are merged (all reasons and notes kept, earliest date wins).
----------------------------------------------------------------------
local function UnquoteRepair(name, reason)
    -- 4.5.9: /pd kos add "First Last" ganked me   ->  name = "\"First", reason = "Last\" ganked me"
    if type(name) ~= "string" or not name:match('^["`\226]') then return nil end
    if name:find('["`]', 2) or name:find("\226\128[\153\157]") then return nil end   -- the name carries its own closing quote
    if type(reason) ~= "string" then return nil end
    local before, after = reason:match('^(.-)["`](.*)$')
    if not before then
        before, after = reason:match("^(.-)\226\128[\153\157](.*)$")
    end
    if not before then return nil end
    local full = PD.CleanName(name .. " " .. before)
    if not full then return nil end
    after = after:gsub("^[%s%-|:]+", ""):gsub("%s+$", "")
    return full, after
end

local function ResolveFromClient(e)
    -- a first-name-only entry with a GUID: ask the client (or what PD saw) for the surname
    local first = FirstWord(string.lower(BaseName(e.name)))
    if not (first and UsableString(e.guid)) then return nil end
    if GetPlayerInfoByGUID and PD.RawPlayerGUID then
        local ok, _, _, _, _, _, n, second = pcall(GetPlayerInfoByGUID, PD.RawPlayerGUID(e.guid))
        if ok and UsableString(n) then
            local full = PD.JoinName and PD.JoinName(n, second) or n
            local ff, fTwo = FirstWord(string.lower(BaseName(full)))
            if fTwo and ff == first then return (PD.SplitName(full)) end
        end
    end
    local rec = PD.db and PD.db.pvpRecord and PD.db.pvpRecord[e.guid]
    if type(rec) == "table" then
        for _, cand in ipairs({ rec.fullName, rec.name, rec.lastSeenName }) do
            if UsableString(cand) then
                local base = PD.SplitName(cand)
                local ff, fTwo = FirstWord(string.lower(base or ""))
                if base and fTwo and ff == first then return base end
            end
        end
    end
    return nil
end

function PD.KOSMigrateNames()
    local db = PD.db
    if not db then return nil end
    local stats = { cleaned = 0, repaired = 0, resolved = 0, merged = 0, review = 0, ignoreFixed = 0, notesFixed = 0 }
    local kos = db.kos
    if type(kos) == "table" then
        local moves = {}   -- { oldKey, newKey, entry }
        for key, e in pairs(kos) do
            if type(e) == "table" and UsableString(e.name) then
                local name, changed = e.name, false
                local fixName, fixReason = UnquoteRepair(name, e.reason)
                if fixName then
                    name = fixName
                    e.reason = (fixReason and fixReason ~= "") and fixReason or "manual"
                    stats.repaired = stats.repaired + 1
                    changed = true
                end
                local base, realm = PD.SplitName(name)
                if e.source and base and not base:find(" ", 1, true) and PD.SecondNameIsSurname and PD.SecondNameIsSurname() then
                    -- KOSImport 4.5.9 stored "First-Last" (hyphen) for Forever names
                    local f, l = tostring(e.name):match("^([^%-%s]+)%-([^%-%s]+)$")
                    if f then base, realm = f .. " " .. l, nil end
                end
                if base and (base ~= e.name or (realm and realm ~= e.realm)) then
                    if not changed then stats.cleaned = stats.cleaned + 1 end
                    changed = true
                end
                if base then
                    e.name = base
                    if realm and not UsableString(e.realm) then e.realm = realm end
                    local _, two = FirstWord(string.lower(base))
                    if not two then
                        local full = ResolveFromClient(e)
                        if full then e.name = full; stats.resolved = stats.resolved + 1 end
                    end
                    local newKey = e.guid and key or NameKey(e.name)
                    if newKey ~= key then moves[#moves + 1] = { key, newKey, e } end
                end
            end
        end
        for i = 1, #moves do kos[moves[i][1]] = nil end
        for i = 1, #moves do
            local m = moves[i]
            local dst = kos[m[2]]
            if dst and dst ~= m[3] then
                PD.KOSMergeEntries(dst, m[3])
                stats.merged = stats.merged + 1
            else
                kos[m[2]] = m[3]
            end
        end
        -- a name-only entry for a player who also has a GUID entry of the same full name: merge it in
        local byName, nameOnly = {}, {}
        for k, e in pairs(kos) do
            if type(e) == "table" and UsableString(e.name) then
                local ln = string.lower(BaseName(e.name))
                if e.guid and k == Norm(e.guid) then
                    byName[ln] = (byName[ln] == nil) and k or false   -- false = ambiguous
                elseif not e.guid then
                    nameOnly[#nameOnly + 1] = { k, ln }
                end
            end
        end
        for i = 1, #nameOnly do
            local k, ln = nameOnly[i][1], nameOnly[i][2]
            local gk = byName[ln]
            if gk and kos[gk] and kos[k] then
                PD.KOSMergeEntries(kos[gk], kos[k])
                kos[k] = nil
                stats.merged = stats.merged + 1
            end
        end
        PD.kosIndex = nil
        stats.review = #PD.KOSReviewList()
    end
    -- removal markers: strip quotes from the keys, keep every value
    local ig = db.kosIgnore
    if type(ig) == "table" then
        local fix = {}
        for k, v in pairs(ig) do
            if type(k) == "string" and k:sub(1, 5) == "NAME:" and k:find('["`\226]') then fix[#fix + 1] = { k, v } end
        end
        for i = 1, #fix do
            local k, v = fix[i][1], fix[i][2]
            ig[k] = nil
            local nk = "NAME:" .. string.upper(PD.CleanName(k:sub(6)) or k:sub(6))
            if ig[nk] == nil then ig[nk] = v end
            stats.ignoreFixed = stats.ignoreFixed + 1
        end
    end
    -- notes: same repair for "\"First" + text
    local notes = db.playerNotes
    if type(notes) == "table" then
        local fix = {}
        for k, n in pairs(notes) do
            if type(k) == "string" and k:sub(1, 5) == "NAME:" and type(n) == "table" and k:find('["`\226]') then fix[#fix + 1] = k end
        end
        for i = 1, #fix do
            local k = fix[i]
            local n = notes[k]
            local full, rest = UnquoteRepair(n.name, n.text)
            local clean = PD.CleanName(full or n.name or k:sub(6)) or k:sub(6)
            if full then n.text = (rest ~= "" and rest or n.text) end
            n.name = clean
            notes[k] = nil
            local nk = "NAME:" .. string.upper(clean)
            local dst = notes[nk]
            if dst and dst ~= n then
                if type(dst.text) == "string" and type(n.text) == "string" and dst.text ~= n.text then dst.text = dst.text .. "\n" .. n.text end
                if tonumber(n.time) and (not tonumber(dst.time) or n.time < dst.time) then dst.time = n.time end
            else
                notes[nk] = n
            end
            stats.notesFixed = stats.notesFixed + 1
        end
    end
    return stats
end

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("kos-names-v4510", function()
        if not PD.db or (tonumber(PD.db.kosNameV) or 0) >= 1 then return end
        local st = PD.KOSMigrateNames()
        PD.db.kosNameV = 1
        if not st then return end
        local touched = st.cleaned + st.repaired + st.resolved + st.merged + st.ignoreFixed + st.notesFixed
        if touched > 0 or st.review > 0 then
            PD.Print(PD.ColorText("KOS:", 1, 0.2, 0.2) .. " names fixed for two-word players: " .. st.cleaned .. " cleaned, "
                .. st.repaired .. " repaired, " .. st.resolved .. " completed, " .. st.merged .. " merged."
                .. (st.review > 0 and (" " .. st.review .. " first-name-only entries need a look: /pd kos review") or ""), "important")
        end
    end)
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("KOS.lua") end end
