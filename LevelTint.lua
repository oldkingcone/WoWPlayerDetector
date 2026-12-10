----------------------------------------------------------------------
-- PlayerDetector v4.6.0 - level-gap danger tint
-- Card borders, a thin bar under each enemy box and the level in alerts are
-- coloured by the enemy's level against yours, with the Colors tab's threat
-- colours (so a colour preset recolours them too):
--   skull / ??  (level hidden, -1)       -> extreme threat colour
--   5+ levels above you                  -> extreme threat colour
--   3-4 above                            -> high threat colour
--   2 below .. 2 above                   -> medium threat colour
--   further below, until grey            -> low threat colour
--   grey (Blizzard's grey range)         -> grey
-- Option: levelTint (on by default), /pd leveltint on|off.
-- No allocation per call (colour tables are the Colors tab's own).
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before LevelTint.lua!") end

if PD.ENHANCEMENT_DEFAULTS and PD.ENHANCEMENT_DEFAULTS.levelTint == nil then PD.ENHANCEMENT_DEFAULTS.levelTint = true end

local GREY = { 0.62, 0.62, 0.62, 1 }
local BAND_COLOR = { skull = "threatExtreme", red = "threatExtreme", orange = "threatHigh", yellow = "threatMedium", green = "threatLow" }

local function MyLevel()
    if not UnitLevel then return nil end
    local ok, l = pcall(UnitLevel, "player")
    if not ok or (issecretvalue and issecretvalue(l)) then return nil end
    l = tonumber(l)
    if l and l > 0 then return l end
    return nil
end

-- Blizzard's grey range (levels at or below myLevel - gap are grey)
function PD.LevelGreyGap(my)
    if my <= 5 then return 5 end
    if my <= 39 then return math.floor(my / 10) + 5 end
    if my <= 59 then return math.floor(my / 5) + 1 end
    return 9
end

-- "skull" | "red" | "orange" | "yellow" | "green" | "grey" | nil (unknown level)
function PD.LevelGapBand(level, myLevel)
    if level == "??" or level == -1 then return "skull" end
    if issecretvalue and issecretvalue(level) then return nil end
    local l = tonumber(level)
    if not l or l == 0 then return nil end
    if l < 0 then return "skull" end
    local my = tonumber(myLevel) or MyLevel()
    if not my then return nil end
    local d = l - my
    if d >= 5 then return "red" end
    if d >= 3 then return "orange" end
    if d >= -2 then return "yellow" end
    if l <= my - PD.LevelGreyGap(my) then return "grey" end
    return "green"
end

-- Colour table {r,g,b,a} for a level, or nil (option off / level unknown)
function PD.LevelGapColor(level, myLevel)
    if PD.GetSetting and PD.GetSetting("levelTint") == false then return nil end
    local band = PD.LevelGapBand(level, myLevel)
    if not band then return nil end
    if band == "grey" then return GREY, band end
    return PD.GetColor(BAND_COLOR[band]), band
end

local hexGrey = "|cff9e9e9e"
function PD.LevelGapHex(level, myLevel)
    local c, band = PD.LevelGapColor(level, myLevel)
    if not c then return nil end
    if band == "grey" then return hexGrey end
    return PD.ColorHex(BAND_COLOR[band])
end

-- " 54" / " ??" coloured by the gap (plain " 54" when the option is off)
function PD.LevelText(level)
    local l = tonumber(level)
    local txt = (level == "??" or (l and l < 0)) and "??" or (l and l > 0 and tostring(l)) or nil
    if not txt then return "" end
    local hex = PD.LevelGapHex(level)
    return hex and (hex .. txt .. "|r") or txt
end

-- Card border (4 thin edges on the card frame itself)
local EDGE = 1
function PD.LevelTintCard(r, c)
    local col = c and not c.ghost and PD.LevelGapColor(c.level)
    if not col then
        if r.lvlEdges then for i = 1, 4 do r.lvlEdges[i]:Hide() end end
        r._lvlBand = nil
        return
    end
    local e = r.lvlEdges
    if not e then
        e = {}
        for i = 1, 4 do e[i] = r:CreateTexture(nil, "BORDER") end
        e[1]:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0); e[1]:SetPoint("TOPRIGHT", r, "TOPRIGHT", 0, 0); e[1]:SetHeight(EDGE)
        e[2]:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0); e[2]:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0); e[2]:SetHeight(EDGE)
        e[3]:SetPoint("TOPRIGHT", r, "TOPRIGHT", 0, 0); e[3]:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0); e[3]:SetWidth(EDGE)
        e[4]:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0); e[4]:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0); e[4]:SetWidth(EDGE)
        r.lvlEdges = e
    end
    for i = 1, 4 do e[i]:SetColorTexture(col[1], col[2], col[3], 0.9); e[i]:Show() end
    r._lvlColor = col
end

-- A thin bar under an enemy box (a texture of the box itself)
function PD.LevelTintBox(box, level)
    if not box or type(box.CreateTexture) ~= "function" then return end
    local col = PD.LevelGapColor(level)
    local bar = box._pdLevelBar
    if not col then
        if bar then bar:Hide() end
        return
    end
    if not bar then
        bar = box:CreateTexture(nil, "OVERLAY")
        bar:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -1)
        bar:SetPoint("TOPRIGHT", box, "BOTTOMRIGHT", 0, -1)
        bar:SetHeight(3)
        box._pdLevelBar = bar
    end
    bar:SetColorTexture(col[1], col[2], col[3], 0.9)
    bar:Show()
end

PD.RegisterCommand("leveltint", function(args)
    local v = args[2]
    if v == "on" or v == "off" then
        PD.SetSetting("levelTint", v == "on")
        if PD.CardStackRender then PD.CardStackRender() end
        PD.Reply("Level-gap tint " .. (v == "on" and "ON" or "OFF") .. ".")
    else
        PD.Reply("Usage: /pd leveltint on|off  (now " .. (PD.GetSetting("levelTint") == false and "off" or "on")
            .. "): card borders, box bars and alert levels coloured by level difference; ?? = skull.")
    end
end, { "  /pd leveltint on|off - Colour cards, boxes and alert levels by level difference (?? = skull)" })

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("LevelTint.lua") end end
