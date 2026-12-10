----------------------------------------------------------------------
-- PlayerDetector v4.3 - Previous gankers dialog
-- /pd gankers [name], the stats window's "Previous gankers..." button, and the
-- tooltip hint. Left: every enemy who was part of a saved gank encounter.
-- Right: identity + stats, a small map of the selected encounter, the list of
-- encounters (when, where, who else, first hit or not) and an editable
-- multi-line note saved to PlayerDetectorDB.playerNotes.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
local UnitName = PD.UnitName   -- v4.5.10: name + surname folded into "First Last" (Forever); same return shape
if not PD then error("PlayerDetector core not loaded before GankersDialog.lua!") end

local ROW_H = 18
local ENC_ROW_H = 18
local W, H = 820, 590
local MAP_W, MAP_H = 330, 220

local function ClassHex(class)
    local c = PD.GetClassColor and PD.GetClassColor(class or "UNKNOWN")
    if type(c) == "table" and c.colorStr then return c.colorStr end
    if type(c) == "table" and c.r then
        return string.format("ff%02x%02x%02x", math.floor(c.r * 255), math.floor(c.g * 255), math.floor(c.b * 255))
    end
    return "ffffffff"
end

local function Titleize(s)
    if type(s) ~= "string" or s == "" then return nil end
    return string.upper(string.sub(s, 1, 1)) .. string.lower(string.sub(s, 2))
end

local function FormatWhen(t)
    if not t then return "?" end
    return date("%Y-%m-%d %H:%M", t)
end

local function FormatWhere(e)
    local w = tostring(e.zone or PD.GetMapName and PD.GetMapName(e.mapID) or "?")
    if e.subzone and e.subzone ~= "" and e.subzone ~= e.zone then w = w .. " - " .. e.subzone end
    return w
end

-- v4.4.1: virtualized lists. Only the rows that fit in the view (+1) are
-- frames; scrolling re-binds them to other items. With years of history
-- (thousands of gankers / encounters, all kept) the dialog no longer builds
-- one frame per entry.
local RenderVisible
local function MakeScrollList(parent, width, height)
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    scroll:SetSize(width, height)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(width, height)
    scroll:SetScrollChild(child)
    scroll.child = child
    scroll.rows = {}
    scroll.viewH = height
    scroll.items = {}
    if scroll.HookScript then
        scroll:HookScript("OnVerticalScroll", function(self) RenderVisible(self) end)
    end
    return scroll
end

local function GetRow(list, i, rowH, onClick)
    local row = list.rows[i]
    if not row then
        row = CreateFrame("Button", nil, list.child)
        row:SetSize(list:GetWidth(), rowH)
        row:SetPoint("TOPLEFT", list.child, "TOPLEFT", 0, -(i - 1) * rowH)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        row.sel = row:CreateTexture(nil, "BACKGROUND")
        row.sel:SetAllPoints(row)
        row.sel:SetColorTexture(1, 0.82, 0, 0.18)
        row.sel:Hide()
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", row, "LEFT", 4, 0)
        row.text:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row:RegisterForClicks("LeftButtonUp")
        row:SetScript("OnClick", function(self) onClick(self.index) end)
        list.rows[i] = row
    end
    row.index = i
    return row
end

RenderVisible = function(list)
    local items, rowH = list.items or {}, list.rowH or ROW_H
    local n = #items
    local off = tonumber(list.GetVerticalScroll and list:GetVerticalScroll()) or 0
    local first = math.max(1, math.floor(off / rowH) + 1)
    local vis = math.ceil((list.viewH or 100) / rowH) + 1
    if first > math.max(1, n - vis + 1) then first = math.max(1, n - vis + 1) end
    for k = 1, vis do
        local i = first + k - 1
        if i <= n then
            local row = GetRow(list, k, rowH, list.onClick)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", list.child, "TOPLEFT", 0, -(i - 1) * rowH)
            row.index = i
            list.fill(row, items[i], i)
            row.sel:SetShown(i == list.selected)
            row:Show()
        elseif list.rows[k] then
            list.rows[k]:Hide()
            list.rows[k].index = nil
        end
    end
    for k = vis + 1, #list.rows do list.rows[k]:Hide(); list.rows[k].index = nil end
end
local function SetListItems(list, items, rowH, onClick, fill)
    list.items, list.rowH, list.onClick, list.fill = items, rowH, onClick, fill
    list.child:SetHeight(math.max(1, #items * rowH))
    if list.SetVerticalScroll then pcall(list.SetVerticalScroll, list, 0) end
    RenderVisible(list)
end
local function SetListSelected(list, i)
    list.selected = i
    for _, row in ipairs(list.rows) do row.sel:SetShown(row.index ~= nil and row.index == i and row:IsShown()) end
end

local dlg = nil
local state = { gankers = {}, selected = nil, encounters = {}, encSel = 1, filter = nil, noteDirty = false }

local function SaveNote()
    local g = state.selected
    if not (dlg and g and state.noteDirty) then return end
    local text = dlg.note:GetText() or ""
    PD.SetPlayerNote(g.name, text)
    state.noteDirty = false
    dlg.noteStatus:SetText("|cff40ff40saved|r")
end

local function ShowEncounter(i)
    local item = state.encounters[i]
    state.encSel = i
    SetListSelected(dlg.encList, i)
    if not item then
        dlg.map:SetLocation(nil)
        dlg.encDetail:SetText("No encounters recorded.")
        return
    end
    local e, me = item.encounter, item.attacker
    dlg.map:SetLocation({
        mapID = e.mapID, x = e.x, y = e.y,
        startMapID = e.startMapID, startX = e.startX, startY = e.startY,
        zone = e.zone, subzone = e.subzone, deaths = e.deaths,
    })
    local lines = {
        "|cffffd100" .. FormatWhen(e.time) .. "|r" .. (e.legacy and " |cff888888(imported)|r" or ""),
        FormatWhere(e),
    }
    if e.duration then lines[#lines + 1] = "Encounter length: " .. e.duration .. "s, hits taken: " .. tostring(e.hits or "?") end
    if (e.deathCount or 1) > 1 then
        local times = {}
        for _, d in ipairs(e.deaths or {}) do times[#times + 1] = date("%H:%M", d.time) .. " " .. tostring(d.killer or "?") end
        lines[#lines + 1] = "|cffff8080" .. e.deathCount .. " deaths:|r " .. table.concat(times, ", ")
    end
    if me.initial then
        lines[#lines + 1] = "|cffff6040Initial ganker (first hit)|r via " .. tostring(e.initialSource)
    elseif e.initialSource == "unknown" then
        lines[#lines + 1] = "|cff888888First hit unknown (older record)|r"
    else
        lines[#lines + 1] = "First hit: " .. tostring(e.initialName or "?")
    end
    if me.killer then lines[#lines + 1] = "|cffff4040Killing blow|r" end
    lines[#lines + 1] = " "
    lines[#lines + 1] = "|cffffd100Enemies involved:|r"
    for _, a in ipairs(e.attackers or {}) do
        local tags = {}
        if a.initial then tags[#tags + 1] = "first hit" end
        if a.killer then tags[#tags + 1] = "killing blow" end
        if a.offset and a.offset > 0 then tags[#tags + 1] = "+" .. a.offset .. "s" end
        local cls = Titleize(a.class)
        lines[#lines + 1] = "  |c" .. ClassHex(a.class) .. tostring(a.name) .. "|r"
            .. (a.level and (" " .. a.level) or "") .. (cls and (" " .. cls) or "")
            .. (#tags > 0 and (" |cffaaaaaa(" .. table.concat(tags, ", ") .. ")|r") or "")
    end
    dlg.encDetail:SetText(table.concat(lines, "\n"))
end

local function FillEncounterRow(row, item)
    local e, me = item.encounter, item.attacker
    local others = {}
    for _, a in ipairs(e.attackers or {}) do
        if a ~= me then others[#others + 1] = a.name end
    end
    row.text:SetText(FormatWhen(e.time) .. "  " .. FormatWhere(e)
        .. ((e.deathCount or 1) > 1 and ("  |cffff8080x" .. e.deathCount .. " deaths|r") or "")
        .. (#others > 0 and ("  |cffaaaaaawith " .. table.concat(others, ", ") .. "|r") or "  |cffaaaaaasolo|r")
        .. (me.initial and "  |cffff6040[FIRST HIT]|r" or "") .. (me.killer and "  |cffff4040[KB]|r" or ""))
end

local function FillGankerRow(row, g)
    row.text:SetText("|c" .. ClassHex(g.class) .. tostring(g.name) .. "|r  |cffaaaaaa" .. g.encounters .. "x"
        .. (g.initial > 0 and (", " .. g.initial .. " first") or "") .. " - " .. PD.FormatAgo(g.lastAt) .. "|r")
end

local function RefreshEncounters()
    local g = state.selected
    state.encounters = g and PD.GetEncountersFor(g.name, g.guid) or {}
    dlg.encList.selected = 1
    SetListItems(dlg.encList, state.encounters, ENC_ROW_H, ShowEncounter, FillEncounterRow)
    ShowEncounter(1)
end

local function RefreshDetails()
    local g = state.selected
    if not g then
        dlg.name:SetText("No gankers recorded yet")
        dlg.ident:SetText("Deaths to enemy players are recorded here, with a map of where each one happened.")
        dlg.stats:SetText("")
        dlg.note:SetText("")
        dlg.note:Disable()
        RefreshEncounters()
        return
    end
    dlg.note:Enable()
    local rec = PD.FindPvPRecord and PD.FindPvPRecord(g.name, g.guid)
    local enc1 = PD.GetEncountersFor(g.name, g.guid)
    local level, race, class, guild = nil, nil, g.class, nil
    for _, item in ipairs(enc1) do
        local a = item.attacker
        level = level or a.level; race = race or a.race; class = class or a.class; guild = guild or a.guild
    end
    if rec then
        level = rec.knownLevel or level; race = rec.race or race; class = rec.class or class; guild = rec.guild or guild
    end
    local kos = PD.KOSGet and PD.KOSGet(g.name, g.guid)
    dlg.name:SetText("|c" .. ClassHex(class) .. tostring(rec and PD.RecordDisplayName(rec, g.name) or g.name) .. "|r"
        .. (kos and "  |cffff2020[KOS]|r" or ""))
    local ident = {}
    if level then ident[#ident + 1] = "Level " .. level end
    if race then ident[#ident + 1] = Titleize(race) end
    if class then ident[#ident + 1] = Titleize(class) end
    dlg.ident:SetText((#ident > 0 and table.concat(ident, " ") or "Level/race/class unknown")
        .. (guild and ("  <" .. guild .. ">") or "  |cff888888(guild unknown)|r"))
    local killedUs = rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)) or 0
    local weKilled = rec and tonumber(rec.weKilled) or 0
    local firstSeen = rec and (rec.firstSeenAt or rec.firstSeen)
    local lastSeen = rec and rec.lastSeenAt
    local oldest = enc1[#enc1] and enc1[#enc1].encounter.time
    local newest = enc1[1] and enc1[1].encounter.time
    dlg.stats:SetText(string.format("Killed you %d  |  You killed %d  |  K/D %s  |  Revenges %d  |  Camped you %d\n"
        .. "Gank encounters %d (first hit in %d)  |  First seen %s  |  Last seen %s",
        killedUs, weKilled, rec and PD.FormatKD(rec) or "-", rec and rec.revenges or 0, rec and rec.campEvents or 0,
        g.encounters or #enc1, g.initial or 0,
        (firstSeen or oldest) and FormatWhen(tonumber(firstSeen) or oldest) or "?",
        (lastSeen or newest) and PD.FormatAgo(tonumber(lastSeen) or newest) or "?"))
    dlg.kosButton:SetText(kos and "Remove from KOS" or "Add to KOS")
    dlg.note:SetText(PD.GetPlayerNote(g.name, g.guid) or "")
    state.noteDirty = false
    dlg.noteStatus:SetText("")
    RefreshEncounters()
end

local function SelectGanker(i)
    SaveNote()
    state.selected = state.gankers[i]
    SetListSelected(dlg.list, i)
    RefreshDetails()
end

local function RefreshList(selectName)
    state.gankers = PD.GetGankers(state.filter)
    local list = dlg.list
    local pick = 1
    if selectName then
        for i, g in ipairs(state.gankers) do
            if g.name and PD.NamesMatch(g.name, selectName) then pick = i break end   -- v4.5.10: full "First Last"
        end
    end
    list.selected = pick
    SetListItems(list, state.gankers, ROW_H, SelectGanker, FillGankerRow)
    -- bring the picked ganker into view
    if pick > 1 and list.SetVerticalScroll then
        local maxOff = math.max(0, #state.gankers * ROW_H - (list.viewH or 0))
        pcall(list.SetVerticalScroll, list, math.min(maxOff, (pick - 1) * ROW_H))
        RenderVisible(list)
    end
    dlg.count:SetText(#state.gankers .. " ganker" .. (#state.gankers == 1 and "" or "s"))
    SelectGanker(state.gankers[pick] and pick or nil)
end

local function Build()
    local f = CreateFrame("Frame", "PDGankersFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetSize(W, H)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetScript("OnHide", SaveNote)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.title:SetPoint("TOP", f, "TOP", 0, -5)
    f.title:SetText("PlayerDetector - Previous Gankers")

    -- Left: search + list
    f.search = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    f.search:SetSize(150, 20)
    f.search:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -32)
    f.search:SetAutoFocus(false)
    f.search:SetScript("OnTextChanged", function(self, user)
        if not user then return end
        local t = self:GetText()
        state.filter = (t and t ~= "") and t or nil
        RefreshList()
    end)
    f.search:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    f.count = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.count:SetPoint("LEFT", f.search, "RIGHT", 8, 0)

    f.list = MakeScrollList(f, 200, H - 80)
    f.list:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -58)

    -- Right: identity + stats
    local RX = 250
    f.name = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.name:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -32)
    f.ident = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.ident:SetPoint("TOPLEFT", f.name, "BOTTOMLEFT", 0, -4)
    f.stats = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.stats:SetPoint("TOPLEFT", f.ident, "BOTTOMLEFT", 0, -6)
    f.stats:SetWidth(W - RX - 20)
    f.stats:SetJustifyH("LEFT")

    f.kosButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    f.kosButton:SetSize(130, 20)
    f.kosButton:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -30)
    f.kosButton:SetScript("OnClick", function()
        local g = state.selected
        if not g then return end
        if PD.KOSGet(g.name, g.guid) then PD.KOSRemove(g.name) else PD.KOSAdd(g.name, g.guid, "ganked you", false) end
        RefreshDetails()
    end)
    -- v4.6.0: read-only ganker profile for the selected player
    f.profileButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    f.profileButton:SetSize(70, 20)
    f.profileButton:SetPoint("RIGHT", f.kosButton, "LEFT", -4, 0)
    f.profileButton:SetText("Profile")
    f.profileButton:SetScript("OnClick", function()
        local g = state.selected
        if g and PD.ProfileOpen then PD.ProfileOpen(g.name, g.guid) end
    end)

    -- Map of the selected encounter + its details
    f.map = PD.CreateGankMap(f, MAP_W, MAP_H)
    f.map:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -112)
    f.encDetail = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.encDetail:SetPoint("TOPLEFT", f, "TOPLEFT", RX + MAP_W + 12, -112)
    f.encDetail:SetWidth(W - RX - MAP_W - 30)
    f.encDetail:SetJustifyH("LEFT")
    f.encDetail:SetJustifyV("TOP")

    -- Encounter list
    local encLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    encLabel:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -356)
    encLabel:SetText("Encounters (click one to show it on the map)")
    f.encList = MakeScrollList(f, W - RX - 40, 100)
    f.encList:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -374)

    -- Notes
    local noteLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    noteLabel:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -482)
    noteLabel:SetText("Notes")
    f.noteStatus = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    f.noteStatus:SetPoint("LEFT", noteLabel, "RIGHT", 8, 0)

    local noteBg = CreateFrame("Frame", nil, f)
    noteBg:SetPoint("TOPLEFT", f, "TOPLEFT", RX, -498)
    noteBg:SetSize(W - RX - 140, 78)
    local nbt = noteBg:CreateTexture(nil, "BACKGROUND")
    nbt:SetAllPoints(noteBg)
    nbt:SetColorTexture(0, 0, 0, 0.45)
    local noteScroll = CreateFrame("ScrollFrame", nil, noteBg, "UIPanelScrollFrameTemplate")
    noteScroll:SetPoint("TOPLEFT", noteBg, "TOPLEFT", 4, -4)
    noteScroll:SetPoint("BOTTOMRIGHT", noteBg, "BOTTOMRIGHT", -24, 4)
    f.note = CreateFrame("EditBox", nil, noteScroll)
    f.note:SetMultiLine(true)
    f.note:SetAutoFocus(false)
    f.note:SetFontObject("ChatFontNormal")
    f.note:SetWidth(W - RX - 172)
    f.note:SetMaxLetters(PD.NOTE_MAX_LEN or 2000)
    noteScroll:SetScrollChild(f.note)
    f.note:SetScript("OnTextChanged", function(_, user)
        if user then
            state.noteDirty = true
            f.noteStatus:SetText("|cffffd100unsaved|r")
        end
    end)
    f.note:SetScript("OnEditFocusLost", SaveNote)
    f.note:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    noteBg:EnableMouse(true)
    noteBg:SetScript("OnMouseDown", function() f.note:SetFocus() end)

    f.saveNote = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    f.saveNote:SetSize(100, 22)
    f.saveNote:SetPoint("TOPLEFT", noteBg, "TOPRIGHT", 10, 0)
    f.saveNote:SetText("Save note")
    f.saveNote:SetScript("OnClick", function()
        state.noteDirty = true
        SaveNote()
        f.note:ClearFocus()
    end)

    f:Hide()
    return f
end

function PD.ShowGankersDialog(name)
    if not PD.db then return end
    if not dlg then dlg = Build() end
    dlg:Show()
    RefreshList(name)
    PD.gankersDialog = dlg
end

PD.RegisterCommand("gankers", function(args, msg)
    local name = PD.SlashRest(msg, 1)
    if name == "" and UnitExists("target") and UnitIsPlayer("target") then
        local n = UnitName("target")
        if type(n) == "string" and not (issecretvalue and issecretvalue(n)) then name = n end
    end
    PD.ShowGankersDialog(name ~= "" and name or nil)
end, {
    "  /pd gankers [name]   - Previous gankers: encounters, map of each spot, stats, notes",
})

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("GankersDialog.lua") end end
