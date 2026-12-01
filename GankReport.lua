----------------------------------------------------------------------
-- PlayerDetector v4.3 - Public gank reports (opt-in, default OFF)
-- Replaces Combat.lua's PD.ReportGank, whose channel sends were commented out
-- (it printed "Gank reported!" but never sent anything).
--
-- * Off by default. Toggle: /pd channels (alias /pd gankreport) or the options panel.
-- * Each report names every enemy player in the gank encounter (GankTracker.lua)
--   and calls out the initial ganker (first hit) and the killing blow.
-- * One report per gank encounter. An encounter lasts at most 15 minutes from
--   its first hit (GankTracker.lua); repeat deaths and new attackers inside that
--   window are merged, and the waiting report is refreshed to name everyone
--   involved until you send it. After the window closes the next attack starts
--   a fresh encounter and a fresh report. There is no separate cooldown.
-- * Sending: public channel messages need a hardware event (a key press or
--   click), so the addon never sends from a death event. It prepares the report
--   and you send it with the popup's Send button or by typing /pd report.
--   Target channel: LocalDefense if you are in it, otherwise General.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before GankReport.lua!") end

local IsSecretValue = issecretvalue
local CLOSE_GRACE = 2 * 60   -- an unsent report stays available this long after its encounter closes
local MAX_LEN = 250

local function Usable(v)
    return not (IsSecretValue and IsSecretValue(v)) and v ~= nil
end

local function ClassLabel(a)
    local parts = {}
    if a.level then parts[#parts + 1] = tostring(a.level) end
    if a.class then parts[#parts + 1] = string.sub(a.class, 1, 1) .. string.lower(string.sub(a.class, 2)) end
    return #parts > 0 and table.concat(parts, " ") or nil
end

-- Combat.lua still calls this after a PvP death; the encounter-based report
-- below supersedes it, so the legacy call only keeps its arguments for debugging.
function PD.ReportGank(killerName, enemyData, zone, x, y, deathCount, reason)
    PD.lastLegacyGankReportArgs = { killer = killerName, zone = zone, deaths = deathCount, reason = reason }
end


function PD.BuildGankReportText(enc)
    if not enc then return nil end
    local where = tostring(enc.zone or "?")
    if enc.subzone and enc.subzone ~= "" and enc.subzone ~= enc.zone then where = where .. " - " .. enc.subzone end
    if enc.x and enc.y then where = where .. string.format(" (%.1f, %.1f)", enc.x * 100, enc.y * 100) end
    local n = #(enc.attackers or {})
    local deaths = tonumber(enc.deathCount) or 1
    local head = "[PlayerDetector] Ganked at " .. where .. (deaths > 1 and (" (" .. deaths .. " deaths)") or "")
        .. " by " .. n .. " enem" .. (n == 1 and "y" or "ies") .. ": "
    local items = {}
    for _, a in ipairs(enc.attackers or {}) do
        local tags = {}
        if a.initial then tags[#tags + 1] = "first hit" end
        if a.killer then tags[#tags + 1] = "killing blow" end
        local cl = ClassLabel(a)
        if cl then tags[#tags + 1] = cl end
        items[#items + 1] = { initial = a.initial, text = tostring(a.name) .. (#tags > 0 and (" (" .. table.concat(tags, ", ") .. ")") or "") }
    end
    -- Initial ganker first, then everyone else in the order they joined (stable).
    local ordered = {}
    for _, it in ipairs(items) do if it.initial then ordered[#ordered + 1] = it end end
    for _, it in ipairs(items) do if not it.initial then ordered[#ordered + 1] = it end end
    items = ordered
    local msg = head
    for i, it in ipairs(items) do
        local piece = (i > 1 and ", " or "") .. it.text
        local remaining = #items - i
        local suffix = remaining > 0 and (", +" .. remaining .. " more") or ""
        if #msg + #piece + #suffix > MAX_LEN then
            -- Drop the class detail before dropping names.
            piece = (i > 1 and ", " or "") .. it.text:gsub(" %b()", "")
            if #msg + #piece + #suffix > MAX_LEN then
                msg = msg .. ", +" .. (#items - i + 1) .. " more"
                break
            end
        end
        msg = msg .. piece
    end
    return msg
end

----------------------------------------------------------------------
-- Popup with a Send button (the click is the hardware event)
----------------------------------------------------------------------
local popup = CreateFrame("Frame", "PDGankReportPopup", UIParent, "BasicFrameTemplateWithInset")
popup:SetSize(460, 130)
popup:SetPoint("TOP", UIParent, "TOP", 0, -170)
popup:SetFrameStrata("DIALOG")
popup:SetMovable(true)
popup:EnableMouse(true)
popup:RegisterForDrag("LeftButton")
popup:SetScript("OnDragStart", popup.StartMoving)
popup:SetScript("OnDragStop", popup.StopMovingOrSizing)
popup:Hide()

popup.title = popup:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
popup.title:SetPoint("TOP", popup, "TOP", 0, -5)
popup.title:SetText("PlayerDetector - send gank report?")

popup.text = popup:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
popup.text:SetPoint("TOPLEFT", popup, "TOPLEFT", 14, -32)
popup.text:SetPoint("TOPRIGHT", popup, "TOPRIGHT", -14, -32)
popup.text:SetJustifyH("LEFT")
popup.text:SetWordWrap(true)

popup.send = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
popup.send:SetSize(120, 22)
popup.send:SetPoint("BOTTOMRIGHT", popup, "BOTTOM", -6, 10)
popup.send:SetText("Send")

popup.dismiss = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
popup.dismiss:SetSize(120, 22)
popup.dismiss:SetPoint("BOTTOMLEFT", popup, "BOTTOM", 6, 10)
popup.dismiss:SetText("Dismiss")

local function ResolveChannel()
    if not GetChannelName then return nil end
    for _, name in ipairs({ "LocalDefense", "General" }) do
        local ok, id = pcall(GetChannelName, name)
        if ok and Usable(id) and type(id) == "number" and id > 0 then return id, name end
    end
    return nil
end

-- Must be called from a hardware event (button click or typed slash command).
function PD.SendPendingGankReport()
    local p = PD.pendingGankReport
    if not p then PD.Print("No gank report waiting.") return false end
    if p.expiresAt and time() > p.expiresAt then
        PD.pendingGankReport = nil
        popup:Hide()
        PD.Print("That gank report expired (its encounter closed).")
        return false
    end
    if p.encounter and p.encounter.reported then
        PD.pendingGankReport = nil
        popup:Hide()
        PD.Print("This gank encounter was already reported.")
        return false
    end
    if not PD.GetSetting("gankReportChannels") then
        PD.Print("Public gank reports are off. Turn them on with /pd channels.")
        return false
    end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        PD.Print("Chat is locked right now; try /pd report again in a moment.")
        return false
    end
    local id, channelName = ResolveChannel()
    if not id then
        PD.Print(PD.ColorText("Could not send gank report", 1, 0.5, 0) .. " - you are not in LocalDefense or General.")
        return false
    end
    if not (C_ChatInfo and C_ChatInfo.SendChatMessage) then return false end
    local ok, err = pcall(C_ChatInfo.SendChatMessage, p.text, "CHANNEL", nil, id)
    if not ok then
        PD.Print(PD.ColorText("Gank report failed:", 1, 0.3, 0.3) .. " " .. tostring(err))
        return false
    end
    PD.db.lastGankReportAt = time()
    if p.encounter then p.encounter.reported = time() end
    PD.pendingGankReport = nil
    popup:Hide()
    PD.Print(PD.ColorText("Gank reported", 1, 1, 0) .. " to " .. channelName .. ". The next report is for the next gank encounter.")
    return true
end

popup.send:SetScript("OnClick", function() PD.SendPendingGankReport() end)
popup.dismiss:SetScript("OnClick", function()
    PD.pendingGankReport = nil
    popup:Hide()
end)

local function IsStructuredPvP()
    if not IsInInstance then return false end
    local inInstance, instanceType = IsInInstance()
    return inInstance and (instanceType == "pvp" or instanceType == "arena")
end

-- Called by GankTracker.lua each time a death is added to an encounter.
function PD.OnGankEncounterUpdated(enc, isNew, joined)
    if not PD.GetSetting("gankReportChannels") then return end
    if IsStructuredPvP() then return end
    if enc.reported then
        if (joined or 0) > 0 then
            PD.Print("Gank report for this encounter was already sent; " .. joined .. " new attacker(s) recorded locally.")
        end
        return
    end
    local text = PD.BuildGankReportText(enc)
    if not text then return end
    local p = PD.pendingGankReport
    if p and p.encounter == enc then
        p.text = text      -- refresh: same encounter, more deaths / attackers
    else
        PD.pendingGankReport = { text = text, createdAt = time(), encounterId = enc.id, encounter = enc }
    end
    popup.text:SetText(text)
    popup:Show()
    PD.Print(PD.ColorText("Gank report ready:", 1, 1, 0) .. " click Send or type /pd report"
        .. (isNew and "" or " (updated with the whole encounter)") .. ".")
end

-- The report lives as long as its encounter (max 15 min) plus a short grace.
function PD.OnGankEncounterClosed(enc, reason)
    local p = PD.pendingGankReport
    if p and p.encounter == enc then
        p.expiresAt = time() + CLOSE_GRACE
        C_Timer.After(CLOSE_GRACE + 1, function()
            if PD.pendingGankReport == p then
                PD.pendingGankReport = nil
                popup:Hide()
            end
        end)
    end
end

PD.RegisterCommand("report", function(args)
    local sub = args[2] or ""
    if sub == "preview" then
        local enc = PD.db and PD.db.gankEncounters and PD.db.gankEncounters[1]
        PD.Print(enc and PD.BuildGankReportText(enc) or "No gank encounters recorded yet.")
        return
    end
    PD.SendPendingGankReport()
end, {
    "  /pd report [preview]  - Send the waiting gank report (or preview the last one)",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GankReport.lua") end end
