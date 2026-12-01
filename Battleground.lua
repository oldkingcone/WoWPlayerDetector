----------------------------------------------------------------------
-- PlayerDetector  v2.0
-- Battleground.lua — BG-specific idle-player callout.
----------------------------------------------------------------------

local _, NS = ...

local time          = NS.time
local str_format    = NS.str_format
local tostring      = NS.tostring
local UnitExists    = NS.UnitExists
local UnitIsPlayer  = NS.UnitIsPlayer
local UnitGUID      = NS.UnitGUID
local UnitName      = NS.UnitName
local GetSubZoneText = NS.GetSubZoneText
local GetZoneText   = NS.GetZoneText
local SendChatMessage = NS.SendChatMessage

----------------------------------------------------------------------
function NS.CalloutBGIdle(enemyName, enemyClass, enemyLevel)
    if not NS.inBattleground then return end
    local now = time()
    if (now - NS.bgIdleCalloutAt) < NS.BG_IDLE_COOLDOWN then return end

    local idleNames = {}
    local atkCount  = 0

    for i = 1, 40 do
        local unit = NS.NAMEPLATE_UNITS[i]
        if UnitExists(unit) and UnitIsPlayer(unit) then
            local guid = UnitGUID(unit)
            if guid and guid ~= NS.playerGUID then
                local reaction = NS.GetReaction(unit)
                if reaction == "friendly" then
                    local theirTarget = unit .. "target"
                    local engaging = false
                    if UnitExists(theirTarget) then
                        local ttReaction = NS.GetReaction(theirTarget)
                        if ttReaction == "hostile" then
                            engaging = true
                            atkCount = atkCount + 1
                        end
                    end
                    if not engaging then
                        local fname = UnitName(unit)
                        if fname then
                            idleNames[#idleNames + 1] = fname
                        end
                    end
                end
            end
        end
    end

    if #idleNames == 0 then return end

    NS.bgIdleCalloutAt = now
    local zone = GetSubZoneText() or GetZoneText() or "here"
    local listStr = table.concat(idleNames, ", ")
    local msg = str_format(
        "Enemy %s (lvl %s %s) at %s — %d friendly idle nearby not engaging: %s",
        enemyName, tostring(enemyLevel), enemyClass or "", zone, #idleNames, listStr
    )
    SendChatMessage(msg, "INSTANCE_CHAT")
    NS.PrintMsg(NS.ColorText("BG callout sent", 0.4, 0.8, 1) .. " — " .. #idleNames .. " idle player(s) near " .. enemyName)
end
