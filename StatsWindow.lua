----------------------------------------------------------------------
-- PlayerDetector v4.3 - Stats window
-- Session + lifetime PvP summary: kills, deaths, K/D, revenges, camping,
-- top nemeses / victims, deadliest zones. /pd stats (window) or /pd stats chat.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before StatsWindow.lua!") end

local function Ratio(k, d)
    if d == 0 then return k > 0 and (k .. ".00") or "-" end
    return string.format("%.2f", k / d)
end

local function TopZones(log, limit)
    local counts = {}
    for _, e in ipairs(log or {}) do
        local z = e.zone or "Unknown"
        counts[z] = (counts[z] or 0) + 1
    end
    local rows = {}
    for z, n in pairs(counts) do rows[#rows + 1] = { zone = z, n = n } end
    table.sort(rows, function(a, b) return a.n > b.n end)
    local out = {}
    for i = 1, math.min(limit, #rows) do out[i] = rows[i].zone .. " (" .. rows[i].n .. ")" end
    return out
end

function PD.BuildStatsLines()
    local lines = {}
    local function add(s) lines[#lines + 1] = s end
    local s = PD.session or {}
    local mins = math.floor((time() - (s.start or time())) / 60)

    add("|cffFFD100This session|r (" .. mins .. " min)")
    add(string.format("  Kills %d   PvP deaths %d   K/D %s   Best streak %d",
        s.kills or 0, s.pvpDeaths or 0, Ratio(s.kills or 0, s.pvpDeaths or 0), s.bestStreak or 0))
    add(string.format("  Revenges %d   Camped %d   KOS sightings %d   Enemies seen %d   All deaths %d",
        s.revenges or 0, s.camps or 0, s.kosSightings or 0, s.enemiesSeenCount or 0, s.deaths or 0))

    local totalK, totalD, rivals, revenges, camps = 0, 0, 0, 0, 0
    for _, rec in pairs((PD.db and PD.db.pvpRecord) or {}) do
        if type(rec) == "table" then
            local k, d = tonumber(rec.weKilled) or 0, (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)
            totalK, totalD = totalK + k, totalD + d
            if k > 0 or d > 0 then rivals = rivals + 1 end
            revenges = revenges + (rec.revenges or 0)
            camps = camps + (rec.campEvents or 0)
        end
    end
    add(" ")
    add("|cffFFD100Lifetime|r")
    add(string.format("  Kills %d   Deaths %d   K/D %s   Rivals %d   Revenges %d   Camp events %d",
        totalK, totalD, Ratio(totalK, totalD), rivals, revenges, camps))
    local kosCount = 0
    for _ in pairs((PD.db and PD.db.kos) or {}) do kosCount = kosCount + 1 end
    add("  KOS list: " .. kosCount .. " players")

    if PD.GetRivalList then
        add(" ")
        add("|cffFF6060Top nemeses|r")
        local list = PD.GetRivalList("nemesis", 5)
        if #list == 0 then add("  none") end
        for i, row in ipairs(list) do
            add(string.format("  %d. %s  %dk/%dd", i, PD.RecordDisplayName(row.rec, "?"), row.kills, row.deaths))
        end
        add("|cff60FF60Top victims|r")
        list = PD.GetRivalList("victims", 5)
        if #list == 0 then add("  none") end
        for i, row in ipairs(list) do
            add(string.format("  %d. %s  %dk/%dd", i, PD.RecordDisplayName(row.rec, "?"), row.kills, row.deaths))
        end
    end

    local deadly = TopZones(PD.db and PD.db.deathLog, 3)
    local hunting = TopZones(PD.db and PD.db.pvpKillLog, 3)
    add(" ")
    add("|cffFFD100Deadliest zones:|r " .. (#deadly > 0 and table.concat(deadly, ", ") or "none"))
    add("|cffFFD100Best hunting zones:|r " .. (#hunting > 0 and table.concat(hunting, ", ") or "none"))
    return lines
end

local statsFrame = nil
function PD.ShowStatsWindow()
    if not statsFrame then
        local f = CreateFrame("Frame", "PDStatsFrame", UIParent, "BasicFrameTemplateWithInset")
        f:SetSize(460, 420)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        f.title:SetPoint("TOP", f, "TOP", 0, -5)
        f.title:SetText("PlayerDetector - PvP Stats")
        f.body = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.body:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -34)
        f.body:SetWidth(432)
        f.body:SetJustifyH("LEFT")
        f.body:SetJustifyV("TOP")
        f.refresh = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.refresh:SetSize(100, 22)
        f.refresh:SetPoint("BOTTOMRIGHT", f, "BOTTOM", -4, 12)
        f.refresh:SetText("Refresh")
        f.refresh:SetScript("OnClick", function() f.body:SetText(table.concat(PD.BuildStatsLines(), "\n")) end)
        f.gankers = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        f.gankers:SetSize(140, 22)
        f.gankers:SetPoint("BOTTOMLEFT", f, "BOTTOM", 4, 12)
        f.gankers:SetText("Previous gankers...")
        f.gankers:SetScript("OnClick", function() if PD.ShowGankersDialog then PD.ShowGankersDialog() end end)
        f:SetScript("OnShow", function() f.body:SetText(table.concat(PD.BuildStatsLines(), "\n")) end)
        f:Hide()
        statsFrame = f
    end
    if statsFrame:IsShown() then
        statsFrame:Hide()
    else
        statsFrame:Show()
        statsFrame.body:SetText(table.concat(PD.BuildStatsLines(), "\n"))
    end
end

PD.RegisterCommand("stats", function(args)
    if args[2] == "chat" then
        for _, line in ipairs(PD.BuildStatsLines()) do
            if line ~= " " then PD.Print(line) end
        end
    else
        PD.ShowStatsWindow()
    end
end, { "  /pd stats [chat]     - Session + lifetime PvP summary window (or print to chat)" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("StatsWindow.lua") end end
