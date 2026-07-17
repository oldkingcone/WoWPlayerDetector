----------------------------------------------------------------------
-- PlayerDetector v4.1 - Kill Notification
-- In-game notification when player gets a kill
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before KillNotification.lua!") end

----------------------------------------------------------------------
-- Kill Notification Frame
----------------------------------------------------------------------
PD.killNotificationFrame = nil
PD.killStreak = 0
PD.lastKillTime = 0
local STREAK_TIMEOUT = 30  -- 30 seconds between kills to maintain streak

----------------------------------------------------------------------
-- Create kill notification frame
----------------------------------------------------------------------
local function CreateKillNotificationFrame()
    if PD.killNotificationFrame then return PD.killNotificationFrame end

    local frame = CreateFrame("Frame", "PDKillNotification", UIParent)
    frame:SetSize(400, 150)
    frame:SetPoint("TOP", UIParent, "TOP", 0, -150)
    frame:SetFrameStrata("HIGH")
    frame:SetAlpha(0)
    frame:Hide()

    -- Background
    frame.bg = frame:CreateTexture(nil, "BACKGROUND")
    frame.bg:SetAllPoints()
    frame.bg:SetColorTexture(0, 0, 0, 0.8)

    -- Border
    frame.border = frame:CreateTexture(nil, "BORDER")
    frame.border:SetPoint("TOPLEFT", -2, 2)
    frame.border:SetPoint("BOTTOMRIGHT", 2, -2)
    frame.border:SetColorTexture(0, 1, 0, 1)

    -- Title
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    frame.title:SetPoint("TOP", 0, -10)
    frame.title:SetText("|cff00ff00ENEMY SLAIN|r")

    -- Enemy name
    frame.enemyName = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.enemyName:SetPoint("TOP", frame.title, "BOTTOM", 0, -5)

    -- Enemy info (class/spec/level)
    frame.enemyInfo = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.enemyInfo:SetPoint("TOP", frame.enemyName, "BOTTOM", 0, -3)

    -- Streak text
    frame.streakText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    frame.streakText:SetPoint("TOP", frame.enemyInfo, "BOTTOM", 0, -8)

    -- PvP stats
    frame.pvpStats = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.pvpStats:SetPoint("TOP", frame.streakText, "BOTTOM", 0, -5)

    -- Location
    frame.location = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    frame.location:SetPoint("BOTTOM", 0, 10)
    frame.location:SetTextColor(0.7, 0.7, 0.7)

    PD.killNotificationFrame = frame
    return frame
end

----------------------------------------------------------------------
-- Show kill notification
----------------------------------------------------------------------
function PD.ShowKillNotification(enemyName, enemyClass, enemySpec, enemyLevel, enemyGuid)
    local frame = CreateKillNotificationFrame()
    if not frame then return end

    -- Update kill streak
    local now = GetTime()
    if now - PD.lastKillTime <= STREAK_TIMEOUT then
        PD.killStreak = PD.killStreak + 1
    else
        PD.killStreak = 1
    end
    PD.lastKillTime = now

    -- Set enemy name with class color
    local classColor = "|cffffffff"
    if enemyClass then
        classColor = PD.GetClassColor(enemyClass)
    end
    frame.enemyName:SetText(classColor .. (enemyName or "Unknown") .. "|r")

    -- Set enemy info
    local infoText = ""
    if enemyLevel then
        infoText = "Level " .. enemyLevel .. " "
    end
    if enemyClass then
        infoText = infoText .. enemyClass
    end
    if enemySpec then
        infoText = infoText .. " (" .. enemySpec .. ")"
    end
    frame.enemyInfo:SetText(infoText)

    -- Streak display
    if PD.killStreak > 1 then
        local streakColor = "|cffffcc00"  -- Yellow
        if PD.killStreak >= 5 then
            streakColor = "|cffff0000"  -- Red for 5+
        elseif PD.killStreak >= 3 then
            streakColor = "|cffff8800"  -- Orange for 3+
        end

        local streakText = ""
        if PD.killStreak == 2 then
            streakText = "DOUBLE KILL"
        elseif PD.killStreak == 3 then
            streakText = "TRIPLE KILL"
        elseif PD.killStreak == 4 then
            streakText = "QUADRA KILL"
        elseif PD.killStreak >= 5 then
            streakText = "KILLING SPREE - " .. PD.killStreak .. " KILLS"
        end

        frame.streakText:SetText(streakColor .. streakText .. "|r")
        frame.streakText:Show()

        -- Extra glow for streaks
        frame.glow:SetAlpha(0.5)
        frame.border:SetColorTexture(1, 0.8, 0, 1)  -- Gold border
    else
        frame.streakText:Hide()
        frame.glow:SetAlpha(0)
        frame.border:SetColorTexture(0, 1, 0, 1)  -- Green border
    end

    -- PvP stats
    local pvpRecord = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(enemyGuid, enemyName)

    if pvpRecord then
        local kills = pvpRecord.weKilled or 0
        local deaths = pvpRecord.killedUs or 0
        local kd = deaths > 0 and string.format("%.2f", kills / deaths) or kills

        local kdColor = "|cff00ff00"  -- Green
        if kills < deaths then
            kdColor = "|cffff0000"  -- Red if losing
        elseif kills == deaths then
            kdColor = "|cffffcc00"  -- Yellow if even
        end

        frame.pvpStats:SetText(string.format(
            "|cffffff00Record vs %s:|r %d kills - %d deaths (K/D: %s%s|r)",
            enemyName,
            kills,
            deaths,
            kdColor,
            kd
        ))
        frame.pvpStats:Show()
    else
        frame.pvpStats:Hide()
    end

    -- Location
    local zone = GetZoneText() or "Unknown"
    local subzone = GetSubZoneText() or ""
    local locationText = zone
    if subzone ~= "" and subzone ~= zone then
        locationText = zone .. " (" .. subzone .. ")"
    end
    frame.location:SetText(locationText)

    -- Show animation
    frame:Show()
    UIFrameFadeIn(frame, 0.3, 0, 1)

    -- Pulse the border for streaks
    if PD.killStreak > 1 then
        local pulseCount = 0
        local pulseTimer
        pulseTimer = C_Timer.NewTicker(0.5, function()
            if not pulseTimer then return end
            pulseCount = pulseCount + 1
            if pulseCount >= 6 then
                pulseTimer:Cancel()
            end
        end)
    end

    -- Play sound
    if PD.killStreak == 1 then
        PlaySound(SOUNDKIT.UI_RAID_BOSS_BANNER_LOOT)
    elseif PD.killStreak == 2 then
        PlaySound(SOUNDKIT.RAID_WARNING)
    elseif PD.killStreak >= 3 then
        PlaySound(SOUNDKIT.ALARM_CLOCK_WARNING_3)
    end

    -- Hide after 5 seconds (longer for streaks)
    local displayTime = PD.killStreak >= 3 and 7 or 5
    C_Timer.After(displayTime, function()
        if frame then
            UIFrameFadeOut(frame, 0.5, 1, 0)
            C_Timer.After(0.5, function()
                if frame then
                    frame:Hide()
                end
            end)
        end
    end)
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

    PD.Print(message)
end
