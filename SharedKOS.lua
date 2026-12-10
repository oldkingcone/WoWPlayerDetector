----------------------------------------------------------------------
-- PlayerDetector v4.3 - Shared KOS
-- Addon users share their KOS entries (never notes) over the census transport
-- (Census.lua). Received entries live in a SEPARATE "Shared KOS" list that is
-- attributed to each reporter and never merged into your own list unless you
-- click "Add to my KOS".
--
-- Wire format (inside the PDCENSUS prefix):
--   PDC1;K;Name-Realm~class~level~reason~count~ageHours,...   upserts (<=250 bytes per message)
--   PDC1;R;Name-Realm,...                                      removals
--   class  = numeric class id (0 unknown), reason = k (killed me) / c (camped me) / m (manual),
--   count  = times that enemy killed the reporter, ageHours = hours since last seen
--            (relative, so clock differences between clients do not matter).
-- Sync: a full list on login and when answering a census query (at most every
-- 30 min), otherwise deltas only (new/changed/removed entries), checked every
-- 10 minutes. Each user shares at most 50 entries (most recent first).
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before SharedKOS.lua!") end

local IsSecretValue = issecretvalue
local SHARE_MAX = 50              -- entries I send
local PER_SENDER_MAX = 50         -- entries accepted from one sender
local TOTAL_MAX = 2000            -- distinct enemies stored
local DELTA_INTERVAL = 10 * 60
local FULL_MIN_GAP = 30 * 60
local ALERT_COOLDOWN = 300
local MAX_MSG = 250

local DEFAULTS = {
    shareKOS = true,              -- send my KOS entries to other addon users
    receiveSharedKOS = true,      -- accept other users' KOS entries
    sharedKOSAlerts = true,       -- "Shared KOS: Name (reported by N)" proximity alerts
    sharedKOSMinReporters = 2,    -- reporters needed before alerts fire
    sharedKOSExpireDays = 14,     -- forget reports not refreshed for this many days
}
for k, v in pairs(DEFAULTS) do
    if PD.ENHANCEMENT_DEFAULTS[k] == nil then PD.ENHANCEMENT_DEFAULTS[k] = v end
end

local CLASS_IDS = { WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5, DEATHKNIGHT = 6, SHAMAN = 7,
    MAGE = 8, WARLOCK = 9, MONK = 10, DRUID = 11, DEMONHUNTER = 12, EVOKER = 13 }
local CLASS_FILES = {}
for k, v in pairs(CLASS_IDS) do CLASS_FILES[v] = k end
local REASON_TEXT = { k = "killed them", c = "camped them", m = "manual" }

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function UsableString(v)
    return Usable(v) and type(v) == "string" and v ~= ""
end

local function Store()
    if not PD.db then return nil end
    PD.db.sharedKOS = PD.db.sharedKOS or {}
    local s = PD.db.sharedKOS
    s.enemies = s.enemies or {}      -- [lower name-realm] = { name = "Name-Realm", class, level, reporters = { [sender] = {...} } }
    s.bySender = s.bySender or {}    -- [sender] = number of entries
    s.sent = s.sent or {}            -- [lower name-realm] = signature last sent (delta sync)
    s.sentNames = s.sentNames or {}  -- [lower name-realm] = "Name-Realm" as sent (for removals)
    return s
end
PD.SharedKOSStore = Store

----------------------------------------------------------------------
-- My shareable entries
----------------------------------------------------------------------
local function ReasonCode(e)
    if not e.auto then return "m" end
    if type(e.reason) == "string" and e.reason:find("^camped") then return "c" end
    return "k"
end

local function ResolveFullName(e)
    local name = e.name
    if not UsableString(name) then return nil end
    if name:find("-", 1, true) then return PD.CensusValidNameRealm(name, true) and name or nil end
    local realm
    local surnameClient = PD.SecondNameIsSurname and PD.SecondNameIsSurname()
    if surnameClient then
        -- v4.5.10: on Forever the second return of GetPlayerInfoByGUID is the surname, not the realm
        realm = PD.CensusMyRealm()
    elseif UsableString(e.guid) and GetPlayerInfoByGUID then
        local ok, _, _, _, _, _, _, r = pcall(GetPlayerInfoByGUID, e.guid)
        if ok and Usable(r) and type(r) == "string" then realm = (r == "") and PD.CensusMyRealm() or r end
    end
    if not realm then
        local rec = PD.FindPvPRecord and PD.FindPvPRecord(name, e.guid)
        if rec and UsableString(rec.realm) then realm = rec.realm
        elseif UsableString(e.guid) then realm = PD.CensusMyRealm() end   -- seen with a GUID but no realm = our realm
    end
    if not realm then return nil end   -- name-only entries are ambiguous across realms; not shared
    local full = name .. "-" .. tostring(realm):gsub("[%s%-]", "")
    return PD.CensusValidNameRealm(full, true) and full or nil
end

function PD.SharedKOSBuildMine()
    local out = {}
    for _, e in pairs((PD.db and PD.db.kos) or {}) do
        if type(e) == "table" then
            local full = ResolveFullName(e)
            if full then
                local rec = PD.FindPvPRecord and PD.FindPvPRecord(e.name, e.guid)
                local class = (rec and rec.class) or e.class
                out[#out + 1] = {
                    name = full,
                    class = CLASS_IDS[class or ""] or 0,
                    level = math.max(0, math.min(200, tonumber(rec and rec.knownLevel) or 0)),
                    reason = ReasonCode(e),
                    count = math.max(0, math.min(999, (PD.CountedKilledUs and rec and PD.CountedKilledUs(rec)) or (tonumber(rec and rec.killedUs) or 0))),
                    seen = tonumber(e.lastSeenAt) or tonumber(e.addedAt) or time(),
                }
            end
        end
    end
    table.sort(out, function(a, b) return a.seen > b.seen end)
    for i = #out, SHARE_MAX + 1, -1 do out[i] = nil end
    return out
end

----------------------------------------------------------------------
-- Encode / decode
----------------------------------------------------------------------
local function EncodeEntry(e, now)
    local age = math.max(0, math.min(99999, math.floor(((now or time()) - (e.seen or now or time())) / 3600)))
    return table.concat({ e.name, e.class or 0, e.level or 0, e.reason or "m", e.count or 0, age }, "~")
end
PD.SharedKOSEncodeEntry = EncodeEntry

-- Packs entries into as few <=250 byte messages as possible.
function PD.SharedKOSEncode(kind, entries, now)
    local msgs, cur = {}, nil
    local head = PD.CENSUS_PROTO .. ";" .. kind .. ";"
    for _, e in ipairs(entries) do
        local piece = (kind == "K") and EncodeEntry(e, now) or e.name
        if cur and #cur + 1 + #piece > MAX_MSG then msgs[#msgs + 1] = cur; cur = nil end
        cur = cur and (cur .. "," .. piece) or (head .. piece)
    end
    if cur then msgs[#msgs + 1] = cur end
    return msgs
end

-- f = fields split on ";" by PD.CensusDecode. Returns list or nil, reason.
function PD.SharedKOSDecode(kind, f)
    if #f ~= 3 or f[3] == "" then return nil, "kos-field-count" end
    local out = {}
    for piece in (f[3] .. ","):gmatch("([^,]*),") do
        if #out >= 20 then return nil, "kos-too-many" end
        if kind == "R" then
            if not PD.CensusValidNameRealm(piece, true) then return nil, "kos-bad-name" end
            out[#out + 1] = { name = piece }
        else
            local name, class, level, reason, count, age = piece:match("^([^~]+)~(%d+)~(%d+)~([kcm])~(%d+)~(%d+)$")
            if not name or not PD.CensusValidNameRealm(name, true) then return nil, "kos-bad-entry" end
            class, level, count, age = PD.CensusInt(class, 0, 13), PD.CensusInt(level, 0, 200), PD.CensusInt(count, 0, 999), PD.CensusInt(age, 0, 99999)
            if not (class and level and count and age) then return nil, "kos-bad-number" end
            out[#out + 1] = { name = name, class = class, level = level, reason = reason, count = count, age = age }
        end
    end
    return out
end

----------------------------------------------------------------------
-- Sending (full + delta)
----------------------------------------------------------------------
local lastFullAt = 0

local function Signature(e) return table.concat({ e.class, e.level, e.reason, e.count }, ":") end

function PD.SharedKOSSendFull(force)
    if not PD.GetSetting("shareKOS") or not PD.GetSetting("censusEnabled") then return 0 end
    if not force and (time() - lastFullAt) < FULL_MIN_GAP then return 0 end
    lastFullAt = time()
    local st = Store()
    local mine = PD.SharedKOSBuildMine()
    st.sent, st.sentNames = {}, {}
    for _, e in ipairs(mine) do
        st.sent[string.lower(e.name)] = Signature(e)
        st.sentNames[string.lower(e.name)] = e.name
    end
    local n = 0
    for _, m in ipairs(PD.SharedKOSEncode("K", mine)) do n = n + (PD.CensusSend(m) > 0 and 1 or 0) end
    return n
end

-- Only new/changed entries and removals since the last send.
function PD.SharedKOSComputeDelta()
    local st = Store()
    local mine = PD.SharedKOSBuildMine()
    local changed, removed, current = {}, {}, {}
    for _, e in ipairs(mine) do
        local k = string.lower(e.name)
        current[k] = true
        if st.sent[k] ~= Signature(e) then changed[#changed + 1] = e end
    end
    for k in pairs(st.sent) do
        if not current[k] then removed[#removed + 1] = k end
    end
    return changed, removed, mine
end

function PD.SharedKOSSendDelta()
    if not PD.GetSetting("shareKOS") or not PD.GetSetting("censusEnabled") then return 0 end
    local st = Store()
    local changed, removed, mine = PD.SharedKOSComputeDelta()
    local n = 0
    for _, m in ipairs(PD.SharedKOSEncode("K", changed)) do n = n + (PD.CensusSend(m) > 0 and 1 or 0) end
    local rem = {}
    for _, k in ipairs(removed) do
        rem[#rem + 1] = { name = st.sentNames[k] or k }
        st.sent[k], st.sentNames[k] = nil, nil
    end
    for _, m in ipairs(PD.SharedKOSEncode("R", rem)) do n = n + (PD.CensusSend(m) > 0 and 1 or 0) end
    for _, e in ipairs(changed) do
        st.sent[string.lower(e.name)] = Signature(e)
        st.sentNames[string.lower(e.name)] = e.name
    end
    return n
end

----------------------------------------------------------------------
-- Receiving
----------------------------------------------------------------------
function PD.SharedKOSPurgeSender(sender)
    local st = Store()
    if not st then return end
    for k, e in pairs(st.enemies) do
        if e.reporters[sender] then
            e.reporters[sender] = nil
            if not next(e.reporters) then st.enemies[k] = nil end
        end
    end
    st.bySender[sender] = nil
end

local function CountEnemies(st)
    local n = 0
    for _ in pairs(st.enemies) do n = n + 1 end
    return n
end

function PD.SharedKOSReceive(sender, kind, list)
    if not PD.GetSetting("receiveSharedKOS") then return 0 end
    if PD.CensusIsBlocked(sender) then return 0 end
    local st = Store()
    local now, accepted = time(), 0
    local total = CountEnemies(st)
    for _, item in ipairs(list) do
        local k = string.lower(item.name)
        local e = st.enemies[k]
        if kind == "R" then
            if e and e.reporters[sender] then
                e.reporters[sender] = nil
                st.bySender[sender] = math.max(0, (st.bySender[sender] or 1) - 1)
                if not next(e.reporters) then st.enemies[k] = nil; total = total - 1 end
                accepted = accepted + 1
            end
        elseif k ~= string.lower(PD.CensusMyKey() or "") then
            local isNewForSender = not (e and e.reporters[sender])
            if isNewForSender and (st.bySender[sender] or 0) >= PER_SENDER_MAX then
                PD.census.stats.dropped["kos-sender-cap"] = (PD.census.stats.dropped["kos-sender-cap"] or 0) + 1
            elseif not e and total >= TOTAL_MAX then
                PD.census.stats.dropped["kos-total-cap"] = (PD.census.stats.dropped["kos-total-cap"] or 0) + 1
            else
                if not e then
                    e = { name = item.name, reporters = {} }
                    st.enemies[k] = e
                    total = total + 1
                end
                if item.class > 0 then e.class = CLASS_FILES[item.class] end
                if item.level > 0 then e.level = item.level end
                if isNewForSender then st.bySender[sender] = (st.bySender[sender] or 0) + 1 end
                e.reporters[sender] = { reason = item.reason, count = item.count, seen = now - item.age * 3600, rx = now }
                accepted = accepted + 1
            end
        end
    end
    return accepted
end

function PD.SharedKOSExpire()
    local st = Store()
    if not st then return 0 end
    local maxAge = (tonumber(PD.GetSetting("sharedKOSExpireDays")) or 14) * 86400
    local now, n = time(), 0
    for k, e in pairs(st.enemies) do
        for sender, r in pairs(e.reporters) do
            if (now - (r.rx or 0)) > maxAge then
                e.reporters[sender] = nil
                st.bySender[sender] = math.max(0, (st.bySender[sender] or 1) - 1)
                n = n + 1
            end
        end
        if not next(e.reporters) then st.enemies[k] = nil end
    end
    for sender, c in pairs(st.bySender) do if c <= 0 then st.bySender[sender] = nil end end
    return n
end

----------------------------------------------------------------------
-- Queries
----------------------------------------------------------------------
local function ReporterList(e)
    local list = {}
    for sender, r in pairs(e.reporters) do
        if not PD.CensusIsBlocked(sender) then list[#list + 1] = { sender = sender, r = r } end
    end
    table.sort(list, function(a, b) return (a.r.rx or 0) > (b.r.rx or 0) end)
    return list
end

local sharedKeyCache, sharedKeyN = {}, 0
-- name may be "Name-Realm" or a bare name (+ realm or our realm).
function PD.SharedKOSGet(name, realm)
    local st = PD.db and PD.db.sharedKOS
    if not st or not st.enemies or not UsableString(name) then return nil, 0 end
    -- v4.4.1: name -> lookup key cached for bare names (transient, wiped past 256)
    local key
    if realm == nil then key = sharedKeyCache[name] end
    if key == nil then
        local full = PD.CensusFullName(name, realm)
        key = full and string.lower(full) or false
        if realm == nil then
            if sharedKeyN >= 256 then sharedKeyCache = {}; sharedKeyN = 0 end
            sharedKeyCache[name] = key
            sharedKeyN = sharedKeyN + 1
        end
    end
    local e = key and st.enemies[key]
    if not e then return nil, 0 end
    return e, #ReporterList(e)
end

function PD.SharedKOSTooltipLine(name, realm)
    if not PD.GetSetting("receiveSharedKOS") then return nil end
    local e, n = PD.SharedKOSGet(name, realm)
    if not e or n == 0 then return nil end
    return "|cffff9900Shared KOS|r |cffcccccc(reported by " .. n .. ")|r"
end

function PD.SharedKOSList()
    PD.SharedKOSExpire()
    local st = Store()
    local list = {}
    for _, e in pairs(st.enemies) do
        local reps = ReporterList(e)
        if #reps > 0 then
            local reasons, count, last = {}, 0, 0
            for _, r in ipairs(reps) do
                reasons[r.r.reason] = (reasons[r.r.reason] or 0) + 1
                count = math.max(count, r.r.count or 0)
                last = math.max(last, r.r.seen or 0)
            end
            list[#list + 1] = { entry = e, name = e.name, reporters = reps, n = #reps, reasons = reasons, count = count, lastSeen = last }
        end
    end
    table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.lastSeen > b.lastSeen end)
    return list
end

-- Most-reported enemies (shown to everyone on the census Server tab).
function PD.SharedKOSStats()
    local st = Store() or { enemies = {} }
    local reported, enemies = {}, 0
    for _, e in pairs(st.enemies) do
        enemies = enemies + 1
        local c = 0
        for sender in pairs(e.reporters) do
            if not PD.CensusIsBlocked(sender) then c = c + 1 end
        end
        if c > 0 then reported[e.name] = c end
    end
    return { enemies = enemies, mostReported = PD.CensusSorted(reported, 10) }
end

function PD.SharedKOSAddToMine(fullName)
    local e = PD.SharedKOSGet(fullName)
    if not e then return false, "not on the shared list" end
    local n = #ReporterList(e)
    return PD.KOSAdd(e.name, nil, "shared KOS (" .. n .. " reporters)", false)
end

----------------------------------------------------------------------
-- Proximity alert
----------------------------------------------------------------------
local alertThrottle = {}
local function OnEnemySeen(name, guid, class, level, race, realm)
    if not PD.GetSetting("receiveSharedKOS") or not PD.GetSetting("sharedKOSAlerts") then return end
    if PD.KOSGet and PD.KOSGet(name, guid) then return end      -- your own KOS alert already fires
    local e, n = PD.SharedKOSGet(name, realm)
    if not e or n < (tonumber(PD.GetSetting("sharedKOSMinReporters")) or 2) then return end
    local key = string.lower(e.name)
    local now = time()
    if alertThrottle[key] and (now - alertThrottle[key]) < ALERT_COOLDOWN then return end
    alertThrottle[key] = now
    local color = PD.GetClassColor and PD.GetClassColor(class or e.class or "UNKNOWN") or ""
    PD.ChatImportant(PD.ColorText("Shared KOS:", 1, 0.6, 0) .. " " .. color .. e.name .. "|r (reported by " .. n .. ")"
        .. (level and (" lvl " .. tostring(level)) or ""))
    if PD.ShowTopAlert then
        PD.ShowTopAlert("skos:" .. key, "SHARED KOS", e.name .. " (reported by " .. n .. ")", { 1, 0.6, 0 }, ALERT_COOLDOWN, 3)
    end
end
PD.SharedKOSOnEnemySeen = OnEnemySeen
PD.enemySeenHandlers = PD.enemySeenHandlers or {}
PD.enemySeenHandlers[#PD.enemySeenHandlers + 1] = OnEnemySeen

----------------------------------------------------------------------
-- KOS window: "Mine" and "Shared" tabs
----------------------------------------------------------------------
local ROWS = 14
local win

local function MineRows()
    local list = {}
    for key, e in pairs((PD.db and PD.db.kos) or {}) do
        list[#list + 1] = { key = key, e = e }
    end
    if PD.KOSSortRows then   -- v4.7.0: optional threat order
        local rows, back = {}, {}
        for i, x in ipairs(list) do rows[i] = x.e; back[x.e] = x end
        PD.KOSSortRows(rows)
        for i, e in ipairs(rows) do list[i] = back[e] end
    else
        table.sort(list, function(a, b) return (a.e.addedAt or 0) > (b.e.addedAt or 0) end)
    end
    return list
end

local function RefreshWindow()
    if not win then return end
    local rows = (win.tab == "shared") and PD.SharedKOSList() or MineRows()
    win.data = rows
    local offset = win.offset or 0
    for i = 1, ROWS do
        local row, item = win.rows[i], rows[i + offset]
        if item then
            if win.tab == "shared" then
                local why = {}
                for code, n in pairs(item.reasons) do why[#why + 1] = (REASON_TEXT[code] or code) .. " " .. n end
                table.sort(why)
                local names = {}
                for j = 1, math.min(3, #item.reporters) do names[j] = item.reporters[j].sender end
                row.text:SetText(string.format("%s  |cffff9900reported by %d|r  |cffaaaaaa%s; killed reporters up to %dx; seen %s; by %s%s|r",
                    item.name, item.n, table.concat(why, ", "), item.count, PD.FormatAgo(item.lastSeen),
                    table.concat(names, ", "), #item.reporters > 3 and ", ..." or ""))
                row.button:SetText(PD.KOSGet(item.name) and "On my KOS" or "Add to my KOS")
                row.button:SetScript("OnClick", function()
                    local ok, status = PD.SharedKOSAddToMine(item.name)
                    PD.Print(ok and ("Added " .. item.name .. " to your KOS list.") or ("KOS: " .. tostring(status)))
                    RefreshWindow()
                end)
            else
                local e = item.e
                row.text:SetText(string.format("%s  |cffaaaaaa%s%s; added %s|r", tostring(e.name),
                    tostring(e.reason or ""), e.auto and " (auto)" or "", PD.FormatAgo(e.addedAt)))
                row.button:SetText("Remove")
                row.button:SetScript("OnClick", function()
                    PD.KOSRemove(e.name)
                    RefreshWindow()
                end)
            end
            if row.profile then
                local pname = (win.tab == "shared") and item.name or (item.e and item.e.name)
                local pkey = (win.tab ~= "shared") and item.e and item.e.guid or nil
                row.profile:SetScript("OnClick", function() if PD.ProfileOpen then PD.ProfileOpen(pname, pkey) end end)
            end
            row:Show()
        else
            row:Hide()
        end
    end
    win.count:SetText(#rows .. (win.tab == "shared" and " shared entries" or " on your KOS list")
        .. (#rows > ROWS and (" (" .. (offset + 1) .. "-" .. math.min(#rows, offset + ROWS) .. ", scroll)") or ""))
end
PD.RefreshKOSWindow = RefreshWindow

function PD.ShowKOSWindow(tab)
    if not win then
        local f = CreateFrame("Frame", "PDKOSWindow", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(720, 440)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:EnableMouseWheel(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f:SetScript("OnMouseWheel", function(self, delta)
            local maxOff = math.max(0, #(self.data or {}) - ROWS)
            self.offset = math.max(0, math.min(maxOff, (self.offset or 0) - delta * 3))
            RefreshWindow()
        end)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.title:SetText("PlayerDetector - Kill On Sight")
        for i, t in ipairs({ { "mine", "My KOS" }, { "shared", "Shared KOS" } }) do
            local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
            b:SetSize(110, 22)
            b:SetPoint("TOPLEFT", f, "TOPLEFT", 14 + (i - 1) * 116, -30)
            b:SetText(t[2])
            b:SetScript("OnClick", function() f.tab = t[1]; f.offset = 0; RefreshWindow() end)
        end
        f.count = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f.count:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, -36)
        f.rows = {}
        for i = 1, ROWS do
            local row = CreateFrame("Frame", nil, f)
            row:SetSize(690, 24)
            row:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -60 - (i - 1) * 26)
            row.button = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            row.button:SetSize(110, 20)
            row.button:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
            -- v4.6.0: Profile button (read-only ganker profile)
            row.profile = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            row.profile:SetSize(64, 20)
            row.profile:SetPoint("RIGHT", row.button, "LEFT", -4, 0)
            row.profile:SetText("Profile")
            row.text:SetPoint("RIGHT", row.profile, "LEFT", -6, 0)
            row.text:SetJustifyH("LEFT")
            f.rows[i] = row
        end
        f.tab = "mine"
        f:Hide()
        win = f
        PD.kosWindow = f
    end
    if tab then win.tab = tab; win.offset = 0 end
    win:Show()
    RefreshWindow()
end

----------------------------------------------------------------------
-- Lifecycle: periodic delta + expiry
----------------------------------------------------------------------
local function DeltaLoop()
    if PD.db then
        PD.SharedKOSExpire()
        PD.SharedKOSSendDelta()
    end
    C_Timer.After(DELTA_INTERVAL, DeltaLoop)
end

if PD.RegisterLoadHook then
    PD.RegisterLoadHook("shared-kos", function()
        PD.SharedKOSExpire()
        C_Timer.After(DELTA_INTERVAL, DeltaLoop)
    end)
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("SharedKOS.lua") end end
