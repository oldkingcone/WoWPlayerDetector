----------------------------------------------------------------------
-- PlayerDetector v4.7.3 - focus-target enemy boxes
--
-- Every detected enemy player gets their normal on-screen box (KOS,
-- targeting-you, and so on). While you have an enemy PLAYER targeted,
-- only that player keeps a box; everyone else is hidden until you
-- deselect them or switch to a friend / NPC / nothing. Cards, radar,
-- alerts and the log are unchanged.
--
-- If the targeted enemy has no visible nameplate or box, the others
-- stay hidden for as long as you hold that target: only the target,
-- until you deselect.
--
-- Hovering a card still shows the arrow (and the radar pointer), never
-- a temporary box.
--
-- Applies in battlegrounds/arenas and in the open world (both default
-- ON). No combat gate and no post-combat tail. /pd boxes pvp|world off
-- restores the classic "all boxes always" behaviour in that place.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before BoxMode.lua!") end

local BM = PD.boxMode or {
    active = false,         -- focus-target boxes are enabled in this place
    where = nil,            -- "pvp" | "world" | nil
    instPvP = false,        -- cached: battleground / arena / epic BG
    hasEnemyTarget = false, -- cached: current target is an enemy player
    targetDirty = true,     -- refresh hasEnemyTarget before the next use
    updates = 0,
    changes = 0,
}
PD.boxMode = BM

local function IsSecret(v) return issecretvalue and issecretvalue(v) or false end
local function SV(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok or IsSecret(a) or IsSecret(b) or IsSecret(c) or IsSecret(d) then return nil end
    return a, b, c, d
end
local function Setting(k)
    return PD.GetSetting and PD.GetSetting(k)
end

-- C_PvP names that mean "a battleground, arena, or equivalent", not world PvP.
-- IsPVPMap / IsWarModeActive are intentionally omitted (open world).
local PVP_API = {
    "IsBattleground", "IsArena", "IsRatedBattleground", "IsRatedArena",
    "IsSoloRBG", "IsRatedSoloRBG", "IsBrawlSoloRBG", "IsInBrawl",
    "IsActiveBattlefield", "IsTrainingGroundsBG", "IsTrainingGroundsArena",
}

-- True in a battleground, arena, or Forever epic-BG equivalent. Cached by BoxModeUpdate.
function PD.IsBattlegroundOrArena()
    if PD.IsInPvPInstance then
        local ok, r = pcall(PD.IsInPvPInstance)
        if ok and r then return true end
    end
    if IsInInstance then
        local inside, kind = SV(IsInInstance)
        if inside and (kind == "pvp" or kind == "arena") then return true end
    end
    local api = rawget(_G, "C_PvP")
    if type(api) == "table" then
        for i = 1, #PVP_API do
            local fn = api[PVP_API[i]]
            if type(fn) == "function" then
                local r = SV(fn)
                if r == true then return true end
            end
        end
    end
    return false
end

-- Cached: is the current target an enemy player? Refreshed only when
-- targetDirty is set (target / zone / login, or at the start of FullResync),
-- never on the per-frame path, and no strings are built.
function PD.BoxModeRefreshTarget()
    BM.targetDirty = false
    local has = false
    if SV(UnitExists, "target") and PD.IsEnemyPlayer then
        has = PD.IsEnemyPlayer("target") and true or false
    end
    BM.hasEnemyTarget = has
    return has
end

-- Recompute the cached place flag. No tables, no strings, safe to call from events.
function PD.BoxModeUpdate()
    local inst = PD.IsBattlegroundOrArena()
    BM.instPvP = inst and true or false
    PD.BoxModeRefreshTarget()

    local active, where = false, nil
    if inst and Setting("pvpTargetOnlyBoxes") ~= false then
        active, where = true, "pvp"
    elseif (not inst) and Setting("worldPvpTargetOnlyBoxes") ~= false then
        active, where = true, "world"
    end

    BM.updates = (BM.updates or 0) + 1
    local changed = (BM.active ~= active) or (BM.where ~= where)
    BM.active, BM.where = active, where
    if changed then
        BM.changes = (BM.changes or 0) + 1
        if PD.FullResync then pcall(PD.FullResync, "box mode") end
    end
    return BM.active, BM.where
end

-- Should this unit get an on-screen enemy box right now?
-- (Cards, radar, alerts and logging do not consult this.)
-- When the mode is on and the current target is an enemy player, only
-- that unit is boxed. No target, a friendly target, or an NPC target
-- means every enemy keeps their box. A targeted enemy with no plate
-- still hides the others for as long as that target is held.
function PD.BoxShouldShow(unit)
    if not BM.active then return true end
    if BM.targetDirty then PD.BoxModeRefreshTarget() end
    if not BM.hasEnemyTarget then return true end
    if not unit then return false end
    if PD.IsUnitCurrentTarget then return PD.IsUnitCurrentTarget(unit) and true or false end
    return false
end
function PD.BoxModeActive() return BM.active, BM.where end

-- v4.7.3: 4.7.2 defaulted worldPvpTargetOnlyBoxes to false and wrote that
-- default into SavedVariables. We never recorded whether the user typed
-- /pd boxes world off, so an explicit off cannot be told from "never
-- touched". Nil or false is flipped to the new default, ON.
function PD.MigrateBoxModeSettings()
    local st = PD.db and PD.db.settings
    if type(st) ~= "table" then return false end
    if (st.pdBoxModeVersion or 0) >= 473 then return false end
    if st.worldPvpTargetOnlyBoxes ~= true then
        st.worldPvpTargetOnlyBoxes = true
    end
    st.pdBoxModeVersion = 473
    return true
end
PD.RegisterLoadHook("boxes-v473", PD.MigrateBoxModeSettings)

-- FullResync is defined in LiveCombat.lua, which loads after this file.
-- Wrapping it here (at ADDON_LOADED) means a target-change resync refreshes
-- the cached flag first, even if our event handler has not run yet.
PD.RegisterLoadHook("boxmode-wrap-resync", function()
    if BM._wrappedResync then return end
    if type(PD.FullResync) ~= "function" then return end
    BM._wrappedResync = true
    local orig = PD.FullResync
    function PD.FullResync(...)
        BM.targetDirty = true
        PD.BoxModeRefreshTarget()
        return orig(...)
    end
end)

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA",
    "PLAYER_LOGIN", "PLAYER_TARGET_CHANGED" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_TARGET_CHANGED" then
        BM.targetDirty = true
        PD.BoxModeRefreshTarget()
        -- Core already FullResyncs on this event; BoxShouldShow will see
        -- the refreshed flag even if that resync ran first (dirty bit).
        return
    end
    PD.BoxModeUpdate()
end)

function PD.BoxModeStatusLine()
    local pvp = Setting("pvpTargetOnlyBoxes") ~= false
    local world = Setting("worldPvpTargetOnlyBoxes") ~= false
    local now = "everyone always"
    if BM.active then
        if BM.hasEnemyTarget or BM.targetDirty and PD.BoxModeRefreshTarget() then
            now = "your target only"
        else
            now = "everyone (only your target while an enemy player is selected)"
        end
        if BM.where == "pvp" then
            now = now .. " (battleground or arena)"
        else
            now = now .. " (open world)"
        end
    end
    return "Enemy boxes: " .. now .. ". Battlegrounds/arenas: "
        .. (pvp and "only your target while one is selected" or "everyone always")
        .. " (/pd boxes pvp " .. (pvp and "off" or "on") .. "). Open world: "
        .. (world and "only your target while one is selected" or "everyone always")
        .. " (/pd boxes world " .. (world and "off" or "on") .. ")."
end

PD.RegisterCommand("boxes", function(args, msg)
    local rest = PD.SlashRest and PD.SlashRest(msg, 1) or ""
    rest = type(rest) == "string" and rest:lower() or ""
    local what, flag = rest:match("^(%S+)%s+(%S+)$")
    if (what == "pvp" or what == "world") and (flag == "on" or flag == "off") then
        local key = (what == "pvp") and "pvpTargetOnlyBoxes" or "worldPvpTargetOnlyBoxes"
        if PD.SetSetting then PD.SetSetting(key, flag == "on") end
        PD.BoxModeUpdate()
        local phrase = (flag == "on")
            and "only your target, until you deselect them"
            or "every enemy always"
        PD.Reply((what == "pvp")
            and ("Battleground/arena boxes: " .. phrase .. ".")
            or ("Open-world boxes: " .. phrase .. "."))
        return
    end
    PD.Reply(PD.BoxModeStatusLine())
end, {
    "  /pd boxes            - Who gets an on-screen enemy box (all enemies, or only your target while one is selected; on by default in BGs and the open world)",
    "  /pd boxes pvp on|off - Battlegrounds and arenas (on by default)",
    "  /pd boxes world on|off - Open world (on by default)",
})

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("BoxMode.lua") end end
