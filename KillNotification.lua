----------------------------------------------------------------------
-- PlayerDetector v4.3.2 - Kill Notification
-- In-game notification when player gets a kill
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before KillNotification.lua!") end

----------------------------------------------------------------------
-- Kill banner (v4.3.2): a slim line in the top alert banner (Banner.lua)
-- instead of the old 400x150 box in the middle of the screen.
----------------------------------------------------------------------
PD.killNotificationFrame = nil
PD.killStreak = 0
PD.lastKillTime = 0
local STREAK_TIMEOUT = 30  -- 30 seconds between kills to maintain streak

local STREAK_NAMES = { [2] = "DOUBLE KILL", [3] = "TRIPLE KILL", [4] = "QUADRA KILL" }

-- Builds the banner line; returned for tests.
function PD.BuildKillBanner(enemyName, enemyClass, enemySpec, enemyLevel, enemyGuid, streak)
    local classColor = enemyClass and PD.GetClassColor(enemyClass) or "|cffffffff"
    local parts = { classColor .. tostring(enemyName or "Unknown") .. "|r" }
    local info = {}
    if enemyLevel then info[#info + 1] = "lvl " .. tostring(enemyLevel) end
    if enemySpec and enemySpec ~= "Unknown" then info[#info + 1] = enemySpec end
    if enemyClass then info[#info + 1] = string.upper(string.sub(enemyClass, 1, 1)) .. string.lower(string.sub(enemyClass, 2)) end
    if #info > 0 then parts[#parts + 1] = "|cffcccccc" .. table.concat(info, " ") .. "|r" end
    local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(enemyGuid, enemyName)
    local tags = {}
    if rec and ((PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0)) > 0 then tags[#tags + 1] = "|cff40ff40REVENGE|r" end
    if PD.KOSGet and PD.KOSGet(enemyName, enemyGuid) then tags[#tags + 1] = "|cffff2020KOS|r" end
    if #tags > 0 then parts[#parts + 1] = table.concat(tags, " ") end
    if rec then
        parts[#parts + 1] = string.format("|cffaaaaaa%dk/%dd|r", tonumber(rec.weKilled) or 0, (PD.CountedKilledUs and PD.CountedKilledUs(rec)) or (tonumber(rec.killedUs) or 0))
    end
    local tag, color = "ENEMY SLAIN", { 0.2, 1, 0.2 }
    streak = streak or 1
    if streak >= 5 then
        tag, color = "KILLING SPREE x" .. streak, { 1, 0.1, 0.1 }
    elseif streak > 1 then
        tag, color = STREAK_NAMES[streak], streak >= 3 and { 1, 0.55, 0 } or { 1, 0.85, 0 }
    end
    return tag, table.concat(parts, "  "), color
end

function PD.ShowKillNotification(enemyName, enemyClass, enemySpec, enemyLevel, enemyGuid)
    local now = GetTime()
    if now - PD.lastKillTime <= STREAK_TIMEOUT then
        PD.killStreak = PD.killStreak + 1
    else
        PD.killStreak = 1
    end
    PD.lastKillTime = now

    local tag, text, color = PD.BuildKillBanner(enemyName, enemyClass, enemySpec, enemyLevel, enemyGuid, PD.killStreak)
    if PD.ShowBanner then
        PD.ShowBanner({
            tag = tag, text = text, color = color,
            icon = PD.BANNER_ICONS and PD.BANNER_ICONS.kill,
            duration = PD.killStreak >= 3 and 6 or 4,
        })
    end

    if PD.PlayAlertSound then
        PD.PlayAlertSound("kill", tostring(enemyGuid or enemyName or "kill") .. ":" .. tostring(PD.killStreak), 0.2, "Master")
    end
end

----------------------------------------------------------------------
-- Chat announcement
----------------------------------------------------------------------
function PD.AnnouncePvPKill(enemyName, enemyClass, enemySpec)
    if not enemyName then return end

    local classColor = enemyClass and PD.GetClassColor(enemyClass) or "|cffffffff"
    local specText = enemySpec and (" " .. enemySpec) or ""

    local message = string.format(
        "|cff00ff00[PD]|r You killed %s%s%s|r%s",
        classColor,
        enemyName,
        specText,
        specText
    )

    -- Add streak info
    if PD.killStreak > 1 then
        local streakColor = "|cffffcc00"
        if PD.killStreak >= 5 then
            streakColor = "|cffff0000"
        elseif PD.killStreak >= 3 then
            streakColor = "|cffff8800"
        end
        message = message .. " " .. streakColor .. "[" .. PD.killStreak .. " kill streak!]|r"
    end

    PD.ChatImportant(message)
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("KillNotification.lua") end end
