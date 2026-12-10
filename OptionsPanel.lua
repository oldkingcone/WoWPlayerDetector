----------------------------------------------------------------------
-- PlayerDetector v4.3 - Options panel
-- Game Menu > Options > AddOns > PlayerDetector (Settings canvas category).
-- Covers the Rivals/KOS/camping settings; existing toggles keep their /pd commands.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before OptionsPanel.lua!") end

local CHECKBOXES = {
    { key = "kosAlerts", label = "Alert when a Kill On Sight player's nameplate appears" },
    { key = "kosSound", label = "Play the special alert sound for KOS alerts" },
    { key = "kosAutoAdd", label = "Add anyone who kills me to KOS (first death)" },
    { key = "kosPartyAnnounce", label = "Tell my party when a KOS player is spotted (party chat, off by default)" },
    { key = "gankReportChannels", label = "Public gank reports to LocalDefense/General (off by default; one report per gank encounter of up to 15 min, sent by clicking Send)" },
    { key = "tooltipHistory", label = "Show rivalry history (KOS, nemesis, revenge, notes) on enemy tooltips" },
    { key = "censusEnabled", label = "Census: share my stats with other PlayerDetector users (level, class, totals, zones; never notes)",
      onChange = function(v) if v then PD.CensusJoinChannel() else PD.CensusLeaveChannel() end end },
    { key = "censusChannel", label = "Census: also use the hidden PDCensus channel (reaches users outside guild/group)",
      onChange = function(v) if v then PD.CensusJoinChannel() else PD.CensusLeaveChannel() end end },
    { key = "shareKOS", label = "Shared KOS: share my KOS list with other addon users (names, class, level, reason only)" },
    { key = "receiveSharedKOS", label = "Shared KOS: receive other users' KOS lists (kept separate from mine)" },
    { key = "cardStackEnabled", label = "Enemy card stack: list nearby enemies as cards (/pd cards)",
      onChange = function() if PD.CardStackRender then PD.CardStackRender() end end },
    { key = "cardStackLocked", label = "Lock the card stack position (uncheck to drag it)",
      onChange = function() if PD.CardStackApplyLock then PD.CardStackRender(); PD.CardStackApplyLock() end end },
    { key = "cardHoverHighlight", label = "Mouse over a card to highlight that player in the world",
      onChange = function(v) if not v and PD.CardHoverEnd then PD.CardHoverEnd() end end },
    { key = "targetCardEnabled", label = "Show your enemy target's card beside their box (/pd cards target)",
      onChange = function() if PD.TargetCardUpdate then PD.TargetCardUpdate() end end },
    { key = "bannerLocked", label = "Lock the top alert banner position (uncheck to drag it)",
      onChange = function() if PD.BannerApplyLock then PD.ShowBanner({ tag = "ALERTS", text = "Banner position preview", duration = 2 }); PD.BannerApplyLock() end end },
    { key = "bannerCloseButton", label = "Show a small close (x) on alert banners" },
    { key = "bannerOnSpotted", label = "Top banner when a new enemy player appears (at most every 30 s)" },
    { key = "mapPinHideAtMaxZoom", label = "Hide my world map pins at full zoom (keeps quest icons clear)",
      onChange = function() if PD.MapMarkersRender then PD.MapMarkersRender() end end },
    { key = "minimapButton", label = "Show the minimap button (drag it around the minimap; /pd minimap)",
      onChange = function() if PD.MinimapButtonUpdate then PD.MinimapButtonUpdate(true) end end },
    { key = "sharedKOSAlerts", label = "Shared KOS: alert when a shared-KOS player is nearby (\"Shared KOS: Name (reported by N)\")" },
    -- v4.4.1
    { key = "detectionRangeBoost", label = "Detection range: raise the nameplate distance to the client maximum (out of combat; turning it off restores your values; /pd range)",
      onChange = function(v) if v then PD.DetectionRangeApply("options") else PD.DetectionRangeRestore("options") end end },
    { key = "offscreenPlates", label = "Targeted / attacker detection behind you: keep nameplates of enemies that fight you even when they are behind the camera (nameplateShowOffscreen; out of combat; turning it off restores your value; /pd range offscreen)",
      onChange = function() if PD.DetectionOffscreenApply then PD.DetectionOffscreenApply("options") end end },
    { key = "boxesWithoutPlates", label = "Keep enemy boxes when you turn nameplates off: Blizzard's enemy plate visuals are hidden, the boxes stay (V key / nameplateShowEnemies; /pd plates hidden)",
      onChange = function() if PD.HiddenPlatesUpdate then PD.HiddenPlatesUpdate() end end },
    { key = "ring360", label = "360 detection ring: alert and point the radar at enemies found by any source (party/raid targets, soft target, arena, group sightings, say/yell nearby, plates behind the camera), not only plates in view (/pd ring)",
      onChange = function(v) if v then PD.RingApplyCVars("options") else PD.RingRestoreCVars("options") end end },
    { key = "extraSightings", label = "Also detect enemies without a nameplate: mouseover, target's target, focus, party/raid targets (cards only)" },
    -- v4.4.0
    { key = "radarEnabled", label = "Radar: dot per visible enemy nameplate (screen-position approximation; /pd radar)",
      onChange = function() if PD.RadarRefresh then PD.RadarRefresh() end end },
    { key = "radarLocator", label = "Radar locator: rim pointers to enemies targeting you (red) and your target (gold); faded = last known (/pd radar locator)",
      onChange = function(v) if not v and PD.LocatorClear then PD.LocatorClear() end if PD.RadarRefresh then PD.RadarRefresh() end end },
    { key = "radarLocked", label = "Lock the radar position (uncheck to drag it)",
      onChange = function() if PD.RadarFrame then PD.RadarFrame(); PD.RadarApplyLock(); PD.RadarRefresh() end end },
    { key = "offscreenArrows", label = "Arrow at the screen edge for a few seconds when an enemy plate leaves the screen" },
    { key = "whosOnMeBanner", label = "Banner when more enemies target you (\"Second attacker!\"); ON YOU tag on cards and boxes" },
    { key = "allyAlerts", label = "Ally under attack: banner \"Rogue -> Mike\" when an enemy targets a party/raid member; DEFENDING tag" },
    { key = "allyAlertsFriendlyPlates", label = "Ally under attack: also watch friendly player nameplates (not only your group)" },
    { key = "bannerOnEnemyRez", label = "Banner when an enemy casts a resurrection (\"ENEMY REZ\"); REZZING tag" },
    { key = "bannerOnEnemyRevive", label = "Banner when an enemy you saw dead is alive again (\"REVIVED: name - rezzed by X / corpse run\")" },
    { key = "ghostBoxes", label = "Fading box for 2 s where an enemy's plate vanished right after a seen stealth ability" },
    { key = "stealthNearbyAlert", label = "Banner when a nearby enemy player is seen using a stealth ability (\"STEALTH: Name used Vanish\")" },
    { key = "resCampAlert", label = "Banner when you are killed again shortly after reviving (\"RES-CAMPED\")" },
    { key = "corpseWarning", label = "Banner on revive listing enemies near your corpse" },
    { key = "safetyResync", label = "Self-heal: re-check all nameplates every 0.75 s while enemies are around" },
    -- v4.6.0
    { key = "cardClickTarget", label = "Click an enemy card to target them (right-click: focus, shift-click: profile); in combat the cards keep their targets until combat ends (/pd cards click)",
      onChange = function() if PD.CardClickSync then PD.CardClickSync() end if PD.CardStackRender then PD.CardStackRender() end end },
    { key = "levelTint", label = "Level-gap tint: colour card borders, box bars and alert levels by level difference (?? = skull; /pd leveltint)",
      onChange = function() if PD.CardStackRender then PD.CardStackRender() end end },
    { key = "guildWatchAlerts", label = "Guild watch: members of watched guilds alert like KOS (\"GUILD WATCH\"; /pd guild add <Guild Name>)" },
    { key = "quietZones", label = "Quiet zones: softer alerts in cities, sanctuaries, instances and your listed zones (/pd quiet)" },
    { key = "quietCities", label = "Quiet zones: cities and inns (resting)" },
    { key = "quietSanctuary", label = "Quiet zones: sanctuaries" },
    { key = "quietInstances", label = "Quiet zones: battlegrounds, arenas, dungeons and raids" },
    { key = "quietKeepCritical", label = "Quiet zones: still play KOS / guild watch / targeting-you alerts" },
    { key = "respawnCampWarn", label = "Respawn camping: warn when the same enemy kills you again soon, and alert when your killer is back (/pd respawn)" },
    -- v4.7.0
    { key = "historyCompact", label = "Compact history: shared name table, compact records, encounters older than 90 days packed per month (lossless; /pd db stats)" },
    { key = "adaptivePolling", label = "Adaptive polling: scan faster in combat or with enemies near, slower when resting with nobody around (/pd perf)",
      onChange = function() if PD.PaceUpdate then PD.PaceUpdate(true) end end },
    { key = "cardSortThreat", label = "Sort the enemy cards by ganker threat (kills on you, first hits, attacks; fades over time)",
      onChange = function() if PD.CardStackRender then PD.CardStackRender() end end },
    { key = "kosSortThreat", label = "Sort /pd kos by ganker threat (/pd threat)" },
    { key = "fightReplay", label = "Fight replay: record a short timeline of each encounter (/pd replay last)" },
    { key = "stealthRadar", label = "Stealth radar: \"stealther nearby\" with the last bearing on the locator (/pd stealth)" },
    { key = "lastKnownPins", label = "Last-known pins: where enemies were last seen, on the world map (fading)",
      onChange = function() if PD.LastKnownWake then PD.LastKnownWake() end end },
    { key = "lastKnownMinimap", label = "Last-known pins on the minimap too",
      onChange = function() if PD.LastKnownWake then PD.LastKnownWake() end end },
    { key = "groupCallouts", label = "Group callouts: tell your party / raid about KOS, gankers, stealthers and ganks nearby (throttled; off by default)" },
    { key = "gankSpotAlert", label = "Gank nearby: alert when a friendly player near you is killed by enemy players" },
    { key = "allyKillCredit", label = "Ally kill credit: count your group's killing blows on enemies you track (kept apart from your own kills)" },
    { key = "sharedSightings", label = "Shared sightings: swap enemy sightings with group members who use PlayerDetector (silent; never adds to KOS)" },
    { key = "sharedSightingsSend", label = "Shared sightings: send yours too" },
    { key = "autoRaidMarker", label = "Auto skull: mark your target with a skull when it is on your KOS list (out of combat only)" },
    { key = "updateCheck", label = "Update check: when at least two group or guild members run a newer PlayerDetector, mention it once (/pd version, /pd update)" },
    { key = "pvpTargetOnlyBoxes", label = "Battlegrounds and arenas: all enemy boxes, except while you have an enemy player targeted (then only that player; /pd boxes pvp)",
      onChange = function() if PD.BoxModeUpdate then PD.BoxModeUpdate() end end },
    { key = "worldPvpTargetOnlyBoxes", label = "Open world: the same (on by default; /pd boxes world)",
      onChange = function() if PD.BoxModeUpdate then PD.BoxModeUpdate() end end },
}

local NUMBERS = {
    { key = "campWindowMin", label = "Camping window (minutes)", min = 1, max = 120 },
    { key = "campThreshold", label = "Deaths to one player inside the window that count as camping", min = 2, max = 20 },
    { key = "cardStackMax", label = "Enemy cards shown before \"+N more\"", min = 1, max = 10 },
    { key = "cardStackScale", label = "Card stack scale (%)", min = 50, max = 200,
      onChange = function() if PD.CardStackApplyScale then PD.CardStackApplyScale() end end },
    { key = "targetCardScale", label = "Target card scale (%)", min = 50, max = 200,
      onChange = function() if PD.TargetCardApplyScale then PD.TargetCardApplyScale(); PD.TargetCardUpdate() end end },
    { key = "bannerScale", label = "Alert banner scale (%)", min = 50, max = 200,
      onChange = function() if PD.BannerApplyScale then PD.BannerApplyScale() end end },
    { key = "mapPinSize", label = "Map pin size (%), pins shrink as you zoom in", min = 50, max = 200,
      onChange = function() if PD.MapMarkersRender then PD.MapMarkersRender() end end },
    { key = "sharedKOSMinReporters", label = "Shared KOS: reporters needed before an alert", min = 1, max = 20 },
    { key = "sharedKOSExpireDays", label = "Shared KOS: forget reports older than (days)", min = 1, max = 90 },
    { key = "radarScale", label = "Radar scale (%)", min = 50, max = 200,
      onChange = function() if PD.RadarApplyScale then PD.RadarApplyScale() end end },
    { key = "resCampWindow", label = "Res-camped: killed again within (seconds) of reviving", min = 10, max = 600 },
    { key = "respawnCampMinutes", label = "Respawn camping: same killer again within (minutes)", min = 1, max = 60 },
    -- v4.7.0
    { key = "threatHalfLifeDays", label = "Ganker threat: halves every (days)", min = 1, max = 365 },
    { key = "stealthRadarSeconds", label = "Stealth radar: keep the bearing for (seconds)", min = 5, max = 120 },
    { key = "lastKnownMinutes", label = "Last-known pins: fade out over (minutes)", min = 1, max = 60 },
    { key = "groupCalloutGap", label = "Group callouts: at most one every (seconds)", min = 3, max = 300 },
    { key = "calloutThreatMin", label = "Group callouts: ganker threat needed", min = 1, max = 100 },
}

-- v4.3.3: cycling choice buttons.
local CHOICES = {
    { key = "targetCardSide", label = "Target card side", values = { "auto", "right", "left" },
      onChange = function() if PD.TargetCardUpdate then PD.TargetCardUpdate() end end },
    { key = "deathMarkerStyle", label = "Death marker on the maps (skull = the old icon)", values = { "tombstone", "bloodx", "skull" },
      onChange = function() if PD.MapMarkersRender then PD.MapMarkersRender() end end },
    { key = "deathMarkerColor", label = "Death marker colour", values = { "crimson", "white", "pink" },
      onChange = function() if PD.MapMarkersRender then PD.MapMarkersRender() end end },
    { key = "quietMode", label = "Quiet zones: soften = brief silent banners; mute = no banners or sounds", values = { "soften", "mute" } },
    { key = "groupCalloutChannel", label = "Group callouts go out as: chat = party/raid chat, addon = addon message only", values = { "chat", "addon" } },
    { key = "chatLevel", label = "Chat messages: important = kills, deaths, revenge, KOS, gank summary; all = old behaviour", values = { "important", "all", "none" } },
}

local panel = CreateFrame("Frame", "PDOptionsPanel", UIParent)
panel:Hide()
panel.controls = {}

local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
title:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, -16)
title:SetText("PlayerDetector")

local sub = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
sub:SetText("Rivals, Kill On Sight, gank reports, census and shared KOS. Revenge = killing anyone who ever killed you. /pd for commands.")

-- v4.3.2: the option list outgrew the Settings canvas; scroll it.
local scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -56)
scroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -28, 8)
panel.scroll = scroll

-- v4.4.1: the ~50 controls are built the first time the panel is shown (or
-- refreshed), not at login; the Settings category itself registers at load.
local function BuildControls()
if panel.content then return end
-- v4.5.0: sounds, themes, colours, layout and presets live in their own window
local cfgBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
cfgBtn:SetSize(190, 22)
cfgBtn:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -36, -14)
cfgBtn:SetText("Appearance & Sounds...")
cfgBtn:SetScript("OnClick", function() if PD.OpenConfig then PD.OpenConfig() end end)
panel.configButton = cfgBtn
local content = CreateFrame("Frame", nil, scroll)
content:SetSize(620, 20 + 22 * #CHECKBOXES + 10 + 24 * #NUMBERS + 10 + 26 * #CHOICES + 16)
scroll:SetScrollChild(content)
panel.content = content

local y = -8
for _, def in ipairs(CHECKBOXES) do
    local cb = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", content, "TOPLEFT", 16, y)
    local label = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    label:SetText(def.label)
    cb:SetScript("OnClick", function(self)
        local v = self:GetChecked() and true or false
        PD.SetSetting(def.key, v)
        if def.onChange then pcall(def.onChange, v) end
    end)
    panel.controls[#panel.controls + 1] = { kind = "check", def = def, widget = cb }
    y = y - 22
end

y = y - 10
for _, def in ipairs(NUMBERS) do
    local box = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    box:SetSize(50, 20)
    box:SetPoint("TOPLEFT", content, "TOPLEFT", 26, y)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(3)
    local label = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("LEFT", box, "RIGHT", 10, 0)
    label:SetText(def.label .. " (" .. def.min .. "-" .. def.max .. ")")
    local function Commit(self)
        local v = tonumber(self:GetText())
        if v then
            v = math.max(def.min, math.min(def.max, math.floor(v)))
            PD.SetSetting(def.key, v)
            if def.onChange then pcall(def.onChange, v) end
        end
        self:SetText(tostring(PD.GetSetting(def.key)))
        self:ClearFocus()
    end
    box:SetScript("OnEnterPressed", Commit)
    box:SetScript("OnEditFocusLost", Commit)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText(tostring(PD.GetSetting(def.key)))
        self:ClearFocus()
    end)
    panel.controls[#panel.controls + 1] = { kind = "number", def = def, widget = box }
    y = y - 24
end

y = y - 10
for _, def in ipairs(CHOICES) do
    local btn = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    btn:SetSize(80, 22)
    btn:SetPoint("TOPLEFT", content, "TOPLEFT", 26, y)
    local label = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("LEFT", btn, "RIGHT", 10, 0)
    label:SetText(def.label .. " (" .. table.concat(def.values, " / ") .. ")")
    btn:SetScript("OnClick", function(self)
        local cur, idx = PD.GetSetting(def.key), 1
        for i, v in ipairs(def.values) do if v == cur then idx = i end end
        local nextV = def.values[idx % #def.values + 1]
        PD.SetSetting(def.key, nextV)
        self:SetText(nextV)
        if def.onChange then pcall(def.onChange, nextV) end
    end)
    panel.controls[#panel.controls + 1] = { kind = "choice", def = def, widget = btn }
    y = y - 26
end
end
PD.OptionsBuildControls = BuildControls

function PD.RefreshOptionsPanel()
    BuildControls()
    for _, c in ipairs(panel.controls) do
        if c.kind == "check" then
            c.widget:SetChecked(PD.GetSetting(c.def.key) and true or false)
        elseif c.kind == "choice" then
            c.widget:SetText(tostring(PD.GetSetting(c.def.key) or c.def.values[1]))
        else
            c.widget:SetText(tostring(PD.GetSetting(c.def.key)))
        end
    end
end
panel:SetScript("OnShow", PD.RefreshOptionsPanel)

if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
    local ok, category = pcall(Settings.RegisterCanvasLayoutCategory, panel, "PlayerDetector")
    if ok and category then
        pcall(Settings.RegisterAddOnCategory, category)
        PD.optionsCategory = category
    end
end

function PD.OpenOptions()
    if InCombatLockdown and InCombatLockdown() then
        PD.Print("Options can't be opened in combat.")
        return
    end
    local category = PD.optionsCategory
    local id = category and ((category.GetID and category:GetID()) or category.ID)
    if id and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(id)
    else
        PD.Print("Settings panel unavailable; current values:")
        for _, def in ipairs(CHECKBOXES) do PD.Print("  " .. def.key .. " = " .. tostring(PD.GetSetting(def.key))) end
        for _, def in ipairs(NUMBERS) do PD.Print("  " .. def.key .. " = " .. tostring(PD.GetSetting(def.key))) end
    end
end

PD.RegisterCommand("options", function() PD.OpenOptions() end, { "  /pd options          - Open the Rivals/KOS/gank report settings panel" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("OptionsPanel.lua") end end
