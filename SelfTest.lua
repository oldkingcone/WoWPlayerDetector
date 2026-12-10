----------------------------------------------------------------------
-- PlayerDetector v4.3.8 - /pd selftest and /pd reset ui
-- /pd selftest: install + load report (version from the TOC that loaded,
-- every file's load marker, init steps, load errors, templates, settings),
-- then shows a test banner, 3 demo cards, a demo target card and the green
-- test box, and 0.6 s later checks each one is really on screen (shown,
-- visible through its parents, alpha, size, inside the screen).
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before SelfTest.lua!") end

-- Must match PlayerDetector.toc (the harness checks it).
PD.EXPECTED_FILES = {
    "Core.lua", "Helpers.lua", "Utils.lua", "Driver.lua", "Plates.lua", "SpecCodex.lua", "Highlight.lua", "Tooltip.lua", "Inspect_Simple.lua",
    "Combat.lua", "Detection.lua", "Toxic.lua", "PvP.lua", "MapMarkers.lua", "KillNotification.lua",
    "ForeverAttribution.lua", "Rivals.lua", "Sounds.lua", "Appearance.lua", "Banner.lua", "CardStack.lua", "CardFocus.lua", "CardClick.lua", "LevelTint.lua", "KOS.lua",
    "GankTracker.lua", "HistoryStore.lua", "GankReport.lua", "GankMap.lua", "GankersDialog.lua", "Census.lua", "SharedKOS.lua", "KOSImport.lua",
    "GuildWatch.lua", "QuietZones.lua", "RespawnCamp.lua", "Profiles.lua",
    "GankerThreat.lua", "Replay.lua", "StealthRadar.lua", "LastKnown.lua", "GroupTools.lua", "UpdateCheck.lua", "BoxMode.lua",
    "StatsWindow.lua", "OptionsPanel.lua", "ConfigWindow.lua", "MinimapButton.lua", "LiveCombat.lua", "Radar.lua",
    "DetectionRange.lua", "HiddenPlates.lua", "Ring360.lua", "SelfTest.lua", "Commands.lua",
}

local function Out(ok, label, detail)
    local tag = (ok == true and "|cff40ff40PASS|r") or (ok == false and "|cffff4040FAIL|r") or "|cffffcc00INFO|r"
    PD.Reply("selftest " .. tag .. " " .. label .. (detail and (": " .. detail) or ""))
    return ok
end

local function Num(v)
    if v == nil or (issecretvalue and issecretvalue(v)) or type(v) ~= "number" or v ~= v then return nil end
    return v
end

-- Is this frame really drawn on screen? Returns ok, detail. v4.3.8: every FAIL names the
-- property that failed and its actual value(s).
local function Name(f) local ok, n = pcall(f.GetName, f); return (ok and type(n) == "string" and n) or tostring(f) end
local function Bool(v) if v == nil or (issecretvalue and issecretvalue(v)) then return nil end return v end
function PD.SelfTestFrameVisible(f)
    if not f then return false, "not created (frame is nil)" end
    local shown = Bool(f:IsShown())
    if shown == nil then return false, "IsShown() returned a secret value" end
    if not shown then return false, "IsShown()=false (hidden by Hide()/SetShown(false))" end
    local vis = f.IsVisible and Bool(f:IsVisible())
    if vis == false then
        local p, n, hidden = f:GetParent(), 0, nil
        while p and n < 30 do if Bool(p:IsShown()) == false then hidden = p break end p = p:GetParent(); n = n + 1 end
        return false, "IsVisible()=false: ancestor " .. (hidden and Name(hidden) or "?") .. " is hidden (IsShown=false)"
    end
    local np = f.GetNumPoints and Num(f:GetNumPoints())
    if np == 0 then return false, "GetNumPoints()=0 (never anchored, not drawn)" end
    local a = Num(f.GetEffectiveAlpha and f:GetEffectiveAlpha() or f:GetAlpha())
    if a and a < 0.05 then
        local p, n, who = f, 0, nil
        while p and n < 30 do local pa = Num(p:GetAlpha()); if pa and pa < 0.05 then who = p break end p = p:GetParent(); n = n + 1 end
        return false, string.format("GetEffectiveAlpha()=%.2f (alpha %.2f on %s)", a, who and Num(who:GetAlpha()) or -1, who and Name(who) or "?")
    end
    a = a or 1
    local rw, rh = f:GetWidth(), f:GetHeight()
    local w, h = Num(rw), Num(rh)
    if not w or not h then return false, "GetWidth/GetHeight unreadable (" .. ((issecretvalue and (issecretvalue(rw) or issecretvalue(rh))) and "secret" or tostring(rw) .. " x " .. tostring(rh)) .. ")" end
    if w < 2 or h < 2 then return false, string.format("size %.1f x %.1f", w, h) end
    local fe = Num(f.GetEffectiveScale and f:GetEffectiveScale()) or 1
    local ue = Num(UIParent:GetEffectiveScale()) or 1
    local l, t = Num(f:GetLeft()), Num(f:GetTop())
    local sw, sh = (Num(UIParent:GetWidth()) or 0) * ue, (Num(UIParent:GetHeight()) or 0) * ue
    if l and t and sw > 0 then
        local px, py = l * fe, t * fe
        if px + w * fe < 0 or px > sw or py < 0 or py - h * fe > sh then
            return false, string.format("off screen: left %.0f top %.0f, size %.0fx%.0f, effective scale %.2f; screen %.0fx%.0f (UI units at scale 1)",
                px, py, w * fe, h * fe, fe, sw, sh)
        end
        return true, string.format("%.0fx%.0f at left %.0f, top %.0f (UI units), strata %s, alpha %.2f", w * fe / ue, h * fe / ue, px / ue, py / ue,
            tostring(f.GetFrameStrata and f:GetFrameStrata()), a)
    end
    return true, string.format("%.0fx%.0f, alpha %.2f (position not resolved yet)", w, h, a)
end

-- The minimap button check: the button follows the minimap, so a hidden minimap or a
-- button moved into another addon's button bag is reported (INFO), not failed; a real
-- failure is repaired once (re-create/re-place/show) and re-checked.
-- v4.4.4: the button object itself is intact (name, click handler, icon), wherever it is.
local function MinimapButtonIntact(b)
    if not b then return false, "button object missing (PlayerDetectorMinimapButton is nil)" end
    local okS, click = pcall(b.GetScript, b, "OnClick")
    if not okS or type(click) ~= "function" then return false, "button has no OnClick handler" end
    local okT, tex = false, nil
    if b.icon and b.icon.GetTexture then okT, tex = pcall(b.icon.GetTexture, b.icon) end
    if not okT or tex == nil then return false, "button icon texture missing" end
    return true
end
PD.SelfTestMinimapButtonIntact = MinimapButtonIntact

function PD.SelfTestMinimapButton()
    local b = _G.PlayerDetectorMinimapButton
    -- v4.4.4: a button bag / minimap addon collected or hid it: PASS (named), after checking
    -- the button object; never re-place it.
    local by, how
    if b and PD.MinimapButtonCollectedBy then by, how = PD.MinimapButtonCollectedBy(b) end
    local bag = PD.MinimapBagAddon and PD.MinimapBagAddon()
    if b and (by or bag) then
        local okV, detail = PD.SelfTestFrameVisible(b)
        if by or not okV then
            local who = (bag and by and (bag .. " (frame " .. by .. ")")) or (by and ("frame " .. by)) or bag
            local intact, why = MinimapButtonIntact(b)
            if not intact then return false, "collected by " .. who .. ", but " .. why end
            return true, "Minimap button collected by " .. who .. (how and (" (" .. how .. ")") or "")
                .. (okV and (": " .. detail) or ": inside the bag (open the bag to see it); click handler and icon OK")
        end
    end
    if Minimap and Bool(Minimap:IsVisible()) == false then
        return nil, "the minimap itself is hidden (Minimap:IsVisible()=false) - the button follows it; use the Addon Compartment"
    end
    local ok, detail = PD.SelfTestFrameVisible(b)
    if ok then
        local intact, why = MinimapButtonIntact(b)
        if not intact then return false, why end
        return true, detail
    end
    local before = detail
    if PD.GetSetting("minimapButton") ~= false and PD.MinimapButtonUpdate then pcall(PD.MinimapButtonUpdate) end
    local ok2, detail2 = PD.SelfTestFrameVisible(_G.PlayerDetectorMinimapButton)
    if ok2 then return true, "REPAIRED (was: " .. before .. ") -> " .. detail2 .. " - please report this line" end
    return false, detail2 .. " (/pd minimap debug for every value)"
end

local function TemplateInfo(name)
    if not (C_XMLUtil and C_XMLUtil.GetTemplateInfo) then return "C_XMLUtil missing" end
    local ok, info = pcall(C_XMLUtil.GetTemplateInfo, name)
    return (ok and info) and "present" or "MISSING"
end

function PD.SelfTestReport()
    local results = { pass = 0, fail = 0 }
    local function R(ok, label, detail)
        Out(ok, label, detail)
        if ok == true then results.pass = results.pass + 1 elseif ok == false then results.fail = results.fail + 1 end
    end
    PD.Print("|cff00ccff==== PlayerDetector self-test ====|r")
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("PlayerDetector", "Version")
    R(meta == PD.CODE_VERSION, "version", "TOC says " .. tostring(meta) .. ", code is " .. tostring(PD.CODE_VERSION)
        .. (meta ~= PD.CODE_VERSION and " -> MIXED/OLD INSTALL: delete Interface\\AddOns\\PlayerDetector and unzip again" or ""))
    local built = PD.VersionBuild and PD.VersionBuild(PD.VERSION)
    R(PD.BUILD ~= nil and built ~= nil and PD.BUILD == built and PD.VERSION == meta, "build",
        "BUILD " .. tostring(PD.BUILD) .. " must equal VersionBuild(" .. tostring(PD.VERSION) .. ") = " .. tostring(built)
            .. " and the TOC Version")
    local iface = C_AddOns and C_AddOns.GetAddOnInterfaceVersion and select(2, pcall(C_AddOns.GetAddOnInterfaceVersion, "PlayerDetector"))
    local build = GetBuildInfo and select(4, GetBuildInfo())
    Out(nil, "interface", "TOC " .. tostring(iface) .. ", client " .. tostring(build))
    local missing = {}
    for _, f in ipairs(PD.EXPECTED_FILES) do if not PD.filesLoaded[f] then missing[#missing + 1] = f end end
    R(#missing == 0, "files loaded", #missing == 0 and (#PD.EXPECTED_FILES .. "/" .. #PD.EXPECTED_FILES)
        or ("NOT LOADED or stopped by an error: " .. table.concat(missing, ", ")))
    local bad = {}
    for k, v in pairs(PD.initSteps or {}) do if v ~= "ok" then bad[#bad + 1] = k .. " = " .. tostring(v) end end
    table.sort(bad)
    R(PD.initialized == true and #bad == 0, "initialization", PD.initialized and (#bad == 0 and "all steps ok" or table.concat(bad, "; "))
        or "ADDON_LOADED never completed")
    local le = PD.loadErrors or {}
    R(#le == 0, "load errors", #le == 0 and "none" or (#le .. " - first: " .. tostring(le[1].error)))
    local el = (PD.db and PD.db.errorLog) or {}
    Out(nil, "captured errors", #el .. " total (/pd errors)" .. (el[1] and (" - latest: " .. tostring(el[1].error):sub(1, 160)) or ""))
    if PD._defaultsMerged then
        Out(nil, "settings", "defaults added " .. PD._defaultsMerged.added .. ", repaired " .. PD._defaultsMerged.fixed
            .. ", bad positions reset " .. tostring(PD._positionsReset or 0))
    end
    Out(nil, "toggles", "cards " .. tostring(PD.GetSetting("cardStackEnabled")) .. ", target card " .. tostring(PD.GetSetting("targetCardEnabled"))
        .. ", minimap button " .. tostring(PD.GetSetting("minimapButton") ~= false))
    R(TemplateInfo("DisableUntrustedLayoutScriptsTemplate") == "present", "template DisableUntrustedLayoutScriptsTemplate", TemplateInfo("DisableUntrustedLayoutScriptsTemplate"))
    R(TemplateInfo("PlayerDetectorMapPinTemplate") == "present", "MapPinTemplates.xml", TemplateInfo("PlayerDetectorMapPinTemplate"))
    local hs = C_Secrets and C_Secrets.HasSecretRestrictions and select(2, pcall(C_Secrets.HasSecretRestrictions))
    local ts = UnitExists and UnitExists("target") and C_Secrets and C_Secrets.ShouldUnitIdentityBeSecret
        and select(2, pcall(C_Secrets.ShouldUnitIdentityBeSecret, "target"))
    Out(nil, "secrets", "restrictions active " .. tostring(hs) .. (ts ~= nil and (", target identity secret " .. tostring(ts)) or ""))
    if PD.DetectionRangeStatus then Out(nil, "detection range", PD.DetectionRangeStatus()) end
    R(PD.optionsCategory ~= nil, "options panel registered", PD.optionsCategory and "Esc > Options > AddOns > PlayerDetector" or "Settings API refused")
    return results
end

function PD.SelfTestVisuals(done)
    -- banner
    if PD.banner then PD.banner.throttle = {} end
    PD.ShowBanner({ tag = "SELFTEST", text = "PlayerDetector banner works", icon = PD.BANNER_ICONS and PD.BANNER_ICONS.alert, color = { 0.2, 0.8, 1 }, duration = 8 })
    PD.ShowBanner({ tag = "ENEMY SLAIN", text = "|cfffff569Testrogue|r  lvl 60 Rogue (test)", icon = PD.BANNER_ICONS and PD.BANNER_ICONS.kill, color = { 0.2, 1, 0.2 }, duration = 8 })
    -- card stack: 3 demo cards
    local demo = { { "Testpriest", "PRIEST", 60, "Shadow", 8, "|cffff8000Threat: High|r" },
        { "Testrogue", "ROGUE", 60, "Subtlety", 6, "|cffffff00Threat: Medium|r" },
        { "Testwarrior", "WARRIOR", 58, nil, 2, "|cff00ff00Threat: Low|r" } }
    for i, d in ipairs(demo) do
        PD.CardStackUpdate("TEST-" .. i, { name = d[1], class = d[2], level = d[3], spec = d[4], threatScore = d[5],
            threatLine = d[6], tags = {}, gearLine = "selftest card", pvpLine = "" })
    end
    -- green test box at screen centre + target card beside it
    local box = PD.ShowBoxTestBox and PD.ShowBoxTestBox(10)
    if PD.TargetCardTest then PD.TargetCardTest(box, 10) end
    -- v4.4.0: radar demo (with the who's-on-me list), an off-screen arrow,
    -- and the live ON YOU tag on demo card 1
    local radar = PD.RadarTest and PD.RadarTest(10)
    local W, H = 1920, 1080
    if PD.LiveScreenSize then W, H = PD.LiveScreenSize() end
    local arrow = PD.RadarEdgeArrow and PD.RadarEdgeArrow(W - 5, H / 2, "ROGUE", "Selftest arrow")
    if PD.CardSetLiveTag then PD.CardSetLiveTag("TEST-1", "ON YOU", true) end
    C_Timer.After(0.6, function()
        local res = { pass = 0, fail = 0 }
        local function V(label, f, extra)
            local ok, detail = PD.SelfTestFrameVisible(f)
            if extra and ok then detail = detail .. extra end
            Out(ok, label, detail)
            if ok then res.pass = res.pass + 1 else res.fail = res.fail + 1 end
        end
        V("banner line", PD.banner and PD.banner.lines and PD.banner.lines[1])
        if PD.GetSetting("cardStackEnabled") then
            V("card stack", PD.cardStack and PD.cardStack.frame)
            V("card 1", PD.cardStack and PD.cardStack.rows and PD.cardStack.rows[1])
        else
            Out(nil, "card stack", "turned off (/pd cards on)")
        end
        V("target card", _G.PDTargetCard)
        V("test box (nameplate overlay layer)", box)
        -- v4.4.0
        V("radar", radar)
        local onMeText = radar and radar.onMe and radar.onMe:GetText()
        Out(type(onMeText) == "string" and onMeText:find("ON YOU", 1, true) ~= nil, "who's-on-me list",
            type(onMeText) == "string" and onMeText ~= "" and "shows the ON YOU count" or "empty")
        if type(onMeText) == "string" and onMeText:find("ON YOU", 1, true) then res.pass = res.pass + 1 else res.fail = res.fail + 1 end
        if PD.GetSetting("offscreenArrows") ~= false then
            V("off-screen arrow", arrow and arrow.frame)
        else
            Out(nil, "off-screen arrow", "turned off (/pd radar arrows on)")
        end
        local tagOk = PD.CardHasLiveTag and PD.CardHasLiveTag("TEST-1", "ON YOU")
        Out(tagOk and true or false, "live card tag (ON YOU)", tagOk and "set on demo card 1" or "not set")
        if tagOk then res.pass = res.pass + 1 else res.fail = res.fail + 1 end
        if PD.GetSetting("minimapButton") ~= false then
            local ok, detail = PD.SelfTestMinimapButton()
            Out(ok, "minimap button", detail)
            if ok == true then res.pass = res.pass + 1 elseif ok == false then res.fail = res.fail + 1 end
        else
            Out(nil, "minimap button", "turned off (/pd minimap show)")
        end
        PD.Reply(string.format("|cff00ccff==== visuals: %d ok, %d failed. You should now see: 2 banner lines at the top, 3 cards (left, the first tagged ON YOU), a green box near the centre with a card beside it, the radar with 3 dots and an ON YOU list, and an arrow at the right screen edge. They clear in ~10-15 s.|r", res.pass, res.fail))
        if done then done(res) end
    end)
end

function PD.SelfTest(done)
    local r = PD.SelfTestReport()
    PD.Print(string.format("|cff00ccff==== load/install: %d ok, %d failed ====|r", r.pass, r.fail))
    local ok, err = pcall(PD.SelfTestVisuals, done)
    if not ok then Out(false, "visual test", tostring(err)) end
end

-- /pd reset ui: every frame position, scale and lock back to defaults.
function PD.ResetUI()
    local st = PD.db and PD.db.settings
    if st then
        for _, k in ipairs({ "bannerPos", "cardStackPos", "targetCardPos", "bannerScale", "cardStackScale", "targetCardScale",
            "minimapAngle", "bannerLocked", "cardStackLocked", "radarPos", "radarScale", "radarLocked" }) do st[k] = nil end
        st.minimapButton = true
    end
    for _, fn in ipairs({ "BannerApplyPosition", "BannerApplyScale", "BannerApplyLock", "CardStackApplyPosition", "CardStackApplyScale",
        "CardStackApplyLock", "TargetCardApplyScale", "MinimapButtonUpdate", "RadarApplyPosition", "RadarApplyScale",
        "RadarApplyLock", "RadarRefresh" }) do
        if PD[fn] then pcall(PD[fn]) end
    end
    if PD.CardStackRender then pcall(PD.CardStackRender) end
    PD.Print("UI reset: banner, card stack, target card, radar and minimap button are back at their default positions, scales and locks.")
end

PD.RegisterCommand("selftest", function() PD.SelfTest() end,
    { "  /pd selftest         - Check the install and show a test banner, cards, target card and box" })
PD.RegisterCommand("reset", function(args)
    if args[2] == "ui" then PD.ResetUI() else PD.Print("Usage: /pd reset ui   (frame positions/scales back to defaults)") end
end, { "  /pd reset ui         - Reset all PlayerDetector frame positions and scales" })

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("SelfTest.lua") end end
