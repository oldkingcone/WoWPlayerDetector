----------------------------------------------------------------------
-- PlayerDetector  v4.0
-- SpecCodex.lua — Forever talent-tree and spell codex for spec detection,
--                 spec icon paths, and threat-score matchup table.
----------------------------------------------------------------------

local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before SpecCodex.lua!") end

-- Spec detection cache
PD.detectedSpecs = {}

-- Forever keeps the original nine classes and three-tree structure, but its
-- talent assignments evolve independently from the TBC/WotLK client data.
-- Inspected tree names are therefore authoritative; spell evidence only
-- fills gaps when an inspected unit is no longer available.
PD.FOREVER_SPEC_CODEX = true
PD.FOREVER_SPEC_ALIASES = {
    ["DRUID:Feral Combat"] = "Feral",
    ["DRUID:Wild Combat"] = "Feral",
}
PD.FOREVER_SPELL_TO_SPEC = {
    ["Improved Whirlwind"] = { class = "WARRIOR", spec = "Fury" },
    ["Lacerating Strikes"] = { class = "HUNTER", spec = "Survival" },
    ["Fingers of Frost"] = { class = "MAGE", spec = "Frost" },
    ["Prayer of Mending"] = { class = "PRIEST", spec = "Holy" },
    ["Incinerate"] = { class = "WARLOCK", spec = "Destruction" },
    ["Unsealed Wrath"] = { class = "PALADIN", spec = "Retribution" },
    ["Primal Bite"] = { class = "DRUID", spec = "Feral" },
    ["Rage of the Farseer"] = { class = "SHAMAN", spec = "Enhancement" },
}

function PD.NormalizeForeverSpec(class, spec)
    if not spec then return nil end
    return PD.FOREVER_SPEC_ALIASES[(class or "") .. ":" .. spec] or spec
end

----------------------------------------------------------------------
-- Spec-specific auras (buffs that only specific specs can have)
-- These are NOT general buffs like Fort/Kings, but talent-specific auras
----------------------------------------------------------------------
PD.AURA_TO_SPEC = {
    -- WARRIOR
    ["Sweeping Strikes"] = { class = "WARRIOR", spec = "Arms" },
    ["Bloodthirst"] = { class = "WARRIOR", spec = "Fury" },  -- The buff itself
    ["Rampage"] = { class = "WARRIOR", spec = "Fury" },
    ["Shield Slam"] = { class = "WARRIOR", spec = "Protection" },

    -- PALADIN
    ["Holy Shock"] = { class = "PALADIN", spec = "Holy" },
    ["Divine Illumination"] = { class = "PALADIN", spec = "Holy" },
    ["Holy Shield"] = { class = "PALADIN", spec = "Protection" },
    ["Ardent Defender"] = { class = "PALADIN", spec = "Protection" },
    ["Sanctity Aura"] = { class = "PALADIN", spec = "Retribution" },

    -- HUNTER
    ["The Beast Within"] = { class = "HUNTER", spec = "Beast Mastery" },
    ["Bestial Wrath"] = { class = "HUNTER", spec = "Beast Mastery" },
    ["Trueshot Aura"] = { class = "HUNTER", spec = "Marksmanship" },

    -- ROGUE
    ["Cold Blood"] = { class = "ROGUE", spec = "Assassination" },
    ["Blade Flurry"] = { class = "ROGUE", spec = "Combat" },
    ["Adrenaline Rush"] = { class = "ROGUE", spec = "Combat" },
    ["Ghostly Strike"] = { class = "ROGUE", spec = "Combat" },
    ["Premeditation"] = { class = "ROGUE", spec = "Subtlety" },
    ["Preparation"] = { class = "ROGUE", spec = "Subtlety" },
    ["Cheat Death"] = { class = "ROGUE", spec = "Subtlety" },

    -- PRIEST
    ["Pain Suppression"] = { class = "PRIEST", spec = "Discipline" },
    ["Power Infusion"] = { class = "PRIEST", spec = "Discipline" },
    ["Shadowform"] = { class = "PRIEST", spec = "Shadow" },
    ["Vampiric Embrace"] = { class = "PRIEST", spec = "Shadow" },
    ["Spirit of Redemption"] = { class = "PRIEST", spec = "Holy" },

    -- SHAMAN
    ["Elemental Mastery"] = { class = "SHAMAN", spec = "Elemental" },
    ["Totem of Wrath"] = { class = "SHAMAN", spec = "Elemental" },
    ["Shamanistic Rage"] = { class = "SHAMAN", spec = "Enhancement" },
    ["Earth Shield"] = { class = "SHAMAN", spec = "Restoration" },
    ["Mana Tide Totem"] = { class = "SHAMAN", spec = "Restoration" },

    -- MAGE
    ["Presence of Mind"] = { class = "MAGE", spec = "Arcane" },
    ["Arcane Power"] = { class = "MAGE", spec = "Arcane" },
    ["Combustion"] = { class = "MAGE", spec = "Fire" },
    ["Ice Barrier"] = { class = "MAGE", spec = "Frost" },
    ["Icy Veins"] = { class = "MAGE", spec = "Frost" },
    ["Cold Snap"] = { class = "MAGE", spec = "Frost" },

    -- WARLOCK
    ["Unstable Affliction"] = { class = "WARLOCK", spec = "Affliction" },
    ["Siphon Life"] = { class = "WARLOCK", spec = "Affliction" },
    ["Soul Link"] = { class = "WARLOCK", spec = "Demonology" },
    ["Demonic Sacrifice"] = { class = "WARLOCK", spec = "Demonology" },

    -- DRUID
    ["Moonkin Form"] = { class = "DRUID", spec = "Balance" },
    ["Leader of the Pack"] = { class = "DRUID", spec = "Feral" },
    ["Tree of Life"] = { class = "DRUID", spec = "Restoration" },
    ["Lifebloom"] = { class = "DRUID", spec = "Restoration" },
}

-- Lower-bound level codex from talent-defining/class-defining spells.
-- Value means: enemy is at least this level when casting this spell.
PD.SPELL_LEVEL_CODEX = {
    -- Warrior
    ["Mortal Strike"] = 40,
    ["Bloodthirst"] = 40,
    ["Shield Slam"] = 40,
    ["Devastate"] = 50,

    -- Paladin
    ["Holy Shock"] = 40,
    ["Avenger's Shield"] = 40,
    ["Crusader Strike"] = 50,

    -- Hunter
    ["Bestial Wrath"] = 40,
    ["Silencing Shot"] = 50,
    ["Wyvern Sting"] = 40,

    -- Rogue
    ["Mutilate"] = 50,
    ["Shadowstep"] = 40,
    ["Preparation"] = 30,

    -- Priest
    ["Pain Suppression"] = 50,
    ["Circle of Healing"] = 50,
    ["Shadowform"] = 40,
    ["Vampiric Touch"] = 50,

    -- Shaman
    ["Stormstrike"] = 40,
    ["Elemental Mastery"] = 40,
    ["Earth Shield"] = 50,
    ["Shamanistic Rage"] = 50,

    -- Mage
    ["Ice Barrier"] = 40,
    ["Combustion"] = 40,
    ["Arcane Power"] = 40,
    ["Arcane Blast"] = 64,

    -- Warlock
    ["Unstable Affliction"] = 50,
    ["Summon Felguard"] = 50,
    ["Shadowfury"] = 50,

    -- Druid
    ["Moonkin Form"] = 40,
    ["Mangle"] = 50,
    ["Tree of Life"] = 50,
    ["Lifebloom"] = 64,
    ["Swiftmend"] = 40,
}

local function ApplyEstimatedLevel(playerData, minLevel, spellName)
    if not playerData or playerData.isEnemy == false or not minLevel then return end

    local currentLevel = tonumber(playerData.level)
    local levelUnknown = (not currentLevel) or playerData.level == "??"

    if levelUnknown or currentLevel < minLevel then
        playerData.level = minLevel
        playerData.levelIsEstimate = true
    end

    local previousMin = tonumber(playerData.levelEstimateMin) or 0
    if minLevel > previousMin then
        playerData.levelEstimateMin = minLevel
        playerData.levelEstimatedBy = spellName
        playerData.levelEstimatedAt = time()
    end
end

function PD.EstimateEnemyLevelFromSpell(guid, name, spellName)
    if not spellName then return nil end

    local minLevel = PD.SPELL_LEVEL_CODEX[spellName]
    if not minLevel then return nil end

    local enemy = nil
    if guid and PD.playersByGUID then
        enemy = PD.playersByGUID[guid]
    end
    if (not enemy) and name and PD.recentEnemies then
        enemy = PD.recentEnemies[name]
    end

    if not enemy then return nil end

    ApplyEstimatedLevel(enemy, minLevel, spellName)
    return minLevel
end

----------------------------------------------------------------------
-- Detect spec from unit auras (buffs/debuffs) - OPTIMIZED
----------------------------------------------------------------------
local AURA_RESCAN = 10
function PD.DetectSpecFromAura(unit, name, guid)
    if not unit or not name or not UnitIsPlayer(unit) then return end

    -- Check if already detected
    local enemy = PD.recentEnemies[name]
    local friendly = PD.friendlyPlayers[name]
    local playerData = enemy or friendly
    if playerData and playerData.spec and playerData.spec ~= "Unknown" then
        return playerData.spec, playerData.class
    end
    -- v4.4.1: a player whose buffs showed no spec aura is re-scanned at most
    -- every AURA_RESCAN seconds (not on every 2 s scan); each aura read
    -- allocates a table in the client. Stamp lives on the session record.
    local nowT = GetTime()
    if playerData and playerData._auraScanAt and (nowT - playerData._auraScanAt) < AURA_RESCAN then return end
    if playerData then playerData._auraScanAt = nowT end

    -- Fast aura scan - only scan up to 20 buffs (most important buffs are first)
    for i = 1, 20 do
        -- UnitBuff does not exist on the Forever client (calling it threw on the first
        -- unknown-spec player and aborted the whole 2s nameplate scan). Use C_UnitAuras
        -- and skip secret aura names (restricted units in combat).
        local auraData = C_UnitAuras and C_UnitAuras.GetBuffDataByIndex and C_UnitAuras.GetBuffDataByIndex(unit, i)
        if not auraData or (issecretvalue and issecretvalue(auraData)) then break end
        local auraName = auraData.name
        if (issecretvalue and issecretvalue(auraName)) or auraName == nil then break end

        local specData = PD.AURA_TO_SPEC[auraName]
        if specData then
            local detected = specData.spec
            local auraClass = specData.class

            -- Update player data
            if enemy and (not enemy.spec or enemy.spec == "Unknown") then
                -- VALIDATE: Only update if class matches (prevent cross-class contamination)
                if enemy.class and enemy.class ~= auraClass then
                    if PD.debugMode then PD.Debug("Aura spec detection REJECTED: " .. name .. " is " .. enemy.class .. " but aura " .. auraName .. " is for " .. auraClass) end
                    -- Continue scanning other auras
                else
                    enemy.spec = detected
                    -- Only set class if it wasn't already set
                    if not enemy.class or enemy.class == "UNKNOWN" then
                        enemy.class = auraClass
                    end
                    enemy.specDetectedAt = time()  -- Track detection time
                    if PD.debugMode then PD.Debug("Spec from aura: " .. name .. " = " .. detected) end
                    if enemy.inRange then
                        PD.UpdateNameplateText(unit, true)
                        -- IMMEDIATELY refresh highlight with new spec
                        if PD.ShowHighlight then
                            PD.ShowHighlight(unit)
                        end
                    end
                    return detected, enemy.class
                end
            elseif friendly and (not friendly.spec or friendly.spec == "Unknown") then
                -- VALIDATE: Only update if class matches (prevent cross-class contamination)
                if friendly.class and friendly.class ~= auraClass then
                    if PD.debugMode then PD.Debug("Aura spec detection REJECTED: " .. name .. " is " .. friendly.class .. " but aura " .. auraName .. " is for " .. auraClass) end
                    -- Continue scanning other auras
                else
                    friendly.spec = detected
                    -- Only set class if it wasn't already set
                    if not friendly.class or friendly.class == "UNKNOWN" then
                        friendly.class = auraClass
                    end
                    friendly.specDetectedAt = time()  -- Track detection time
                    if PD.debugMode then PD.Debug("Friendly spec from aura: " .. name .. " = " .. detected) end
                    PD.UpdateNameplateText(unit, false)
                    return detected, friendly.class
                end
            end
        end
    end

    return nil, nil
end

----------------------------------------------------------------------
-- Detect spec from spell usage - OPTIMIZED
----------------------------------------------------------------------
function PD.DetectSpecFromSpell(guid, name, spellName)
    if not guid or not name or not spellName then return end

    -- Fast lookup - check if spec already known
    local enemy = (PD.playersByGUID and PD.playersByGUID[guid]) or PD.recentEnemies[name]
    local friendly = PD.friendlyPlayers[name]

    -- Estimate level only for unknown-level, first-time enemies.
    if enemy and enemy.isEnemy ~= false and PD.EstimateEnemyLevelFromSpell then
        local directLevelKnown = tonumber(enemy.level) and (enemy.levelIsEstimate ~= true)
        if not directLevelKnown then
            local rec = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, name)
            local seenBefore = false
            if rec then
                local firstSeenAt = tonumber(rec.firstSeenAt)
                if tonumber(rec.knownLevel) then
                    seenBefore = true
                elseif firstSeenAt and (time() - firstSeenAt) > 10 then
                    seenBefore = true
                end
            end
            if not seenBefore then
                pcall(PD.EstimateEnemyLevelFromSpell, guid, name, spellName)
            end
        end
    end

    if (enemy and enemy.spec and enemy.spec ~= "Unknown") or
       (friendly and friendly.spec and friendly.spec ~= "Unknown") then
        return  -- Already detected, skip
    end

    local specData = PD.FOREVER_SPELL_TO_SPEC[spellName] or PD.SPELL_TO_SPEC[spellName]
    if not specData then return end

    local detected = specData.spec
    local spellClass = specData.class

    -- Update enemy data
    if enemy and (not enemy.spec or enemy.spec == "Unknown") then
        -- VALIDATE: Only update if class matches (prevent cross-class contamination)
        if enemy.class and enemy.class ~= spellClass then
            if PD.debugMode then PD.Debug("Spec detection REJECTED: " .. name .. " is " .. enemy.class .. " but spell " .. spellName .. " is for " .. spellClass) end
            return
        end

        enemy.spec = detected
        -- Only set class if it wasn't already set
        if not enemy.class or enemy.class == "UNKNOWN" then
            enemy.class = spellClass
        end
        enemy.specDetectedAt = time()  -- Track detection time
        if PD.debugMode then PD.Debug("Spec from spell: " .. name .. " = " .. detected .. " (" .. spellName .. ")") end
        -- Update nameplate if in range
        if enemy.inRange then
            for i = 1, 40 do
                local unit = "nameplate" .. i
                if UnitExists(unit) and PD.SafeUnitName(unit) == name then
                    PD.UpdateNameplateText(unit, true)
                    PD.ShowHighlight(unit)  -- Refresh highlight with spec info
                    return
                end
            end
        end
    elseif not enemy then
        -- Cache for untracked players (sanctuary zones)
        if not PD.detectedSpecs[guid] then
            PD.detectedSpecs[guid] = { spec = detected, class = spellClass, time = time() }
            if PD.debugMode then PD.Debug("Spec cached: " .. name .. " = " .. detected) end
        end
    end

    -- Update friendly data
    if friendly and (not friendly.spec or friendly.spec == "Unknown") then
        -- VALIDATE: Only update if class matches (prevent cross-class contamination)
        if friendly.class and friendly.class ~= spellClass then
            if PD.debugMode then PD.Debug("Spec detection REJECTED: " .. name .. " is " .. friendly.class .. " but spell " .. spellName .. " is for " .. spellClass) end
            return
        end

        friendly.spec = detected
        -- Only set class if it wasn't already set
        if not friendly.class or friendly.class == "UNKNOWN" then
            friendly.class = spellClass
        end
        friendly.specDetectedAt = time()  -- Track detection time
        if PD.debugMode then PD.Debug("Friendly spec from spell: " .. name .. " = " .. detected) end
        for i = 1, 40 do
            local unit = "nameplate" .. i
            if UnitExists(unit) and PD.SafeUnitName(unit) == name then
                PD.UpdateNameplateText(unit, false)
                return
            end
        end
    end
end

----------------------------------------------------------------------
-- Spec-detection codex: maps TBC spell names → { class, spec }.
-- Only talent-tree abilities available in Burning Crusade (2.4.3).
-- No WotLK / Death Knight abilities.
----------------------------------------------------------------------
PD.SPELL_TO_SPEC = {
    -- WARRIOR --------------------------------------------------------
    -- Arms (41-point: Mortal Strike)
    ["Mortal Strike"]       = { class = "WARRIOR", spec = "Arms" },
    ["Sweeping Strikes"]    = { class = "WARRIOR", spec = "Arms" },
    ["Endless Rage"]        = { class = "WARRIOR", spec = "Arms" },
    ["Second Wind"]         = { class = "WARRIOR", spec = "Arms" },
    ["Sword Specialization"]= { class = "WARRIOR", spec = "Arms" },
    ["Mace Specialization"] = { class = "WARRIOR", spec = "Arms" },
    -- Fury (41-point: Bloodthirst)
    ["Bloodthirst"]         = { class = "WARRIOR", spec = "Fury" },
    ["Rampage"]             = { class = "WARRIOR", spec = "Fury" },
    ["Death Wish"]          = { class = "WARRIOR", spec = "Fury" },
    ["Flurry"]              = { class = "WARRIOR", spec = "Fury" },
    -- Protection (41-point: Devastate)
    ["Shield Slam"]         = { class = "WARRIOR", spec = "Protection" },
    ["Devastate"]           = { class = "WARRIOR", spec = "Protection" },

    -- PALADIN --------------------------------------------------------
    -- Holy (41-point: Holy Shock)
    ["Holy Shock"]          = { class = "PALADIN", spec = "Holy" },
    ["Holy Light"]          = { class = "PALADIN", spec = "Holy" },
    ["Illumination"]        = { class = "PALADIN", spec = "Holy" },
    ["Divine Illumination"] = { class = "PALADIN", spec = "Holy" },
    ["Light's Grace"]       = { class = "PALADIN", spec = "Holy" },
    -- Protection (41-point: Avenger's Shield)
    ["Avenger's Shield"]    = { class = "PALADIN", spec = "Protection" },
    ["Holy Shield"]         = { class = "PALADIN", spec = "Protection" },
    ["Ardent Defender"]     = { class = "PALADIN", spec = "Protection" },
    -- Retribution (41-point: Crusader Strike)
    ["Crusader Strike"]     = { class = "PALADIN", spec = "Retribution" },
    ["Repentance"]          = { class = "PALADIN", spec = "Retribution" },
    ["Sanctity Aura"]       = { class = "PALADIN", spec = "Retribution" },

    -- HUNTER ---------------------------------------------------------
    -- Beast Mastery (41-point: Bestial Wrath)
    ["Bestial Wrath"]       = { class = "HUNTER", spec = "Beast Mastery" },
    ["The Beast Within"]    = { class = "HUNTER", spec = "Beast Mastery" },
    ["Intimidation"]        = { class = "HUNTER", spec = "Beast Mastery" },
    ["Serpent's Swiftness"] = { class = "HUNTER", spec = "Beast Mastery" },
    -- Marksmanship (41-point: Silencing Shot)
    ["Aimed Shot"]          = { class = "HUNTER", spec = "Marksmanship" },
    ["Trueshot Aura"]       = { class = "HUNTER", spec = "Marksmanship" },
    ["Silencing Shot"]      = { class = "HUNTER", spec = "Marksmanship" },
    ["Scatter Shot"]        = { class = "HUNTER", spec = "Marksmanship" },
    ["Readiness"]           = { class = "HUNTER", spec = "Marksmanship" },
    -- Survival (41-point: Readiness is also deep surv; Wyvern Sting)
    ["Wyvern Sting"]        = { class = "HUNTER", spec = "Survival" },
    ["Counterattack"]       = { class = "HUNTER", spec = "Survival" },
    ["Expose Weakness"]     = { class = "HUNTER", spec = "Survival" },

    -- ROGUE ----------------------------------------------------------
    -- Assassination (41-point: Mutilate)
    ["Mutilate"]            = { class = "ROGUE", spec = "Assassination" },
    ["Envenom"]             = { class = "ROGUE", spec = "Assassination" },
    ["Cold Blood"]          = { class = "ROGUE", spec = "Assassination" },
    ["Seal Fate"]           = { class = "ROGUE", spec = "Assassination" },
    ["Find Weakness"]       = { class = "ROGUE", spec = "Assassination" },
    -- Combat (41-point: Surprise Attacks)
    ["Blade Flurry"]        = { class = "ROGUE", spec = "Combat" },
    ["Adrenaline Rush"]     = { class = "ROGUE", spec = "Combat" },
    ["Ghostly Strike"]      = { class = "ROGUE", spec = "Combat" },
    ["Surprise Attacks"]    = { class = "ROGUE", spec = "Combat" },
    -- Subtlety (41-point: Shadowstep)
    ["Hemorrhage"]          = { class = "ROGUE", spec = "Subtlety" },
    ["Premeditation"]       = { class = "ROGUE", spec = "Subtlety" },
    ["Preparation"]         = { class = "ROGUE", spec = "Subtlety" },
    ["Shadowstep"]          = { class = "ROGUE", spec = "Subtlety" },
    ["Cheat Death"]         = { class = "ROGUE", spec = "Subtlety" },

    -- PRIEST ---------------------------------------------------------
    -- Discipline (41-point: Pain Suppression)
    ["Pain Suppression"]    = { class = "PRIEST", spec = "Discipline" },
    ["Power Infusion"]      = { class = "PRIEST", spec = "Discipline" },
    ["Reflective Shield"]   = { class = "PRIEST", spec = "Discipline" },
    -- Holy (41-point: Circle of Healing)
    ["Circle of Healing"]   = { class = "PRIEST", spec = "Holy" },
    ["Lightwell"]           = { class = "PRIEST", spec = "Holy" },
    ["Spirit of Redemption"]= { class = "PRIEST", spec = "Holy" },
    -- Shadow (41-point: Vampiric Touch)
    ["Mind Flay"]           = { class = "PRIEST", spec = "Shadow" },
    ["Vampiric Touch"]      = { class = "PRIEST", spec = "Shadow" },
    ["Vampiric Embrace"]    = { class = "PRIEST", spec = "Shadow" },
    ["Shadowform"]          = { class = "PRIEST", spec = "Shadow" },
    ["Silence"]             = { class = "PRIEST", spec = "Shadow" },
    ["Mind Blast"]          = { class = "PRIEST", spec = "Shadow" },

    -- SHAMAN ---------------------------------------------------------
    -- Elemental (41-point: Totem of Wrath)
    ["Elemental Mastery"]   = { class = "SHAMAN", spec = "Elemental" },
    ["Totem of Wrath"]      = { class = "SHAMAN", spec = "Elemental" },
    ["Lightning Overload"]  = { class = "SHAMAN", spec = "Elemental" },
    -- Enhancement (41-point: Shamanistic Rage)
    ["Stormstrike"]         = { class = "SHAMAN", spec = "Enhancement" },
    ["Shamanistic Rage"]    = { class = "SHAMAN", spec = "Enhancement" },
    ["Dual Wield"]          = { class = "SHAMAN", spec = "Enhancement" },
    -- Restoration (41-point: Earth Shield)
    ["Earth Shield"]        = { class = "SHAMAN", spec = "Restoration" },
    ["Mana Tide Totem"]     = { class = "SHAMAN", spec = "Restoration" },

    -- MAGE -----------------------------------------------------------
    -- Arcane (41-point: Slow)
    ["Arcane Blast"]        = { class = "MAGE", spec = "Arcane" },
    ["Slow"]                = { class = "MAGE", spec = "Arcane" },
    ["Presence of Mind"]    = { class = "MAGE", spec = "Arcane" },
    ["Arcane Power"]        = { class = "MAGE", spec = "Arcane" },
    ["Spell Power"]         = { class = "MAGE", spec = "Arcane" },
    -- Fire (41-point: Dragon's Breath)
    ["Pyroblast"]           = { class = "MAGE", spec = "Fire" },
    ["Combustion"]          = { class = "MAGE", spec = "Fire" },
    ["Blast Wave"]          = { class = "MAGE", spec = "Fire" },
    ["Dragon's Breath"]     = { class = "MAGE", spec = "Fire" },
    -- Frost (41-point: Summon Water Elemental)
    ["Ice Barrier"]         = { class = "MAGE", spec = "Frost" },
    ["Summon Water Elemental"] = { class = "MAGE", spec = "Frost" },
    ["Cold Snap"]           = { class = "MAGE", spec = "Frost" },
    ["Ice Lance"]           = { class = "MAGE", spec = "Frost" },
    ["Icy Veins"]           = { class = "MAGE", spec = "Frost" },
    ["Shatter"]             = { class = "MAGE", spec = "Frost" },

    -- WARLOCK --------------------------------------------------------
    -- Affliction (41-point: Unstable Affliction)
    ["Unstable Affliction"] = { class = "WARLOCK", spec = "Affliction" },
    ["Siphon Life"]         = { class = "WARLOCK", spec = "Affliction" },
    ["Dark Pact"]           = { class = "WARLOCK", spec = "Affliction" },
    ["Drain Soul"]          = { class = "WARLOCK", spec = "Affliction" },
    -- Demonology (41-point: Summon Felguard)
    ["Summon Felguard"]     = { class = "WARLOCK", spec = "Demonology" },
    ["Demonic Knowledge"]   = { class = "WARLOCK", spec = "Demonology" },
    ["Soul Link"]           = { class = "WARLOCK", spec = "Demonology" },
    ["Demonic Sacrifice"]   = { class = "WARLOCK", spec = "Demonology" },
    -- Destruction (41-point: Shadowfury)
    ["Conflagrate"]         = { class = "WARLOCK", spec = "Destruction" },
    ["Shadowfury"]          = { class = "WARLOCK", spec = "Destruction" },
    ["Shadowburn"]          = { class = "WARLOCK", spec = "Destruction" },
    ["Ruin"]                = { class = "WARLOCK", spec = "Destruction" },

    -- DRUID ----------------------------------------------------------
    -- Balance (41-point: Force of Nature)
    ["Moonkin Form"]        = { class = "DRUID", spec = "Balance" },
    ["Force of Nature"]     = { class = "DRUID", spec = "Balance" },
    ["Insect Swarm"]        = { class = "DRUID", spec = "Balance" },
    ["Wrath of Cenarius"]   = { class = "DRUID", spec = "Balance" },
    -- Feral Combat (41-point: Mangle)
    ["Mangle"]              = { class = "DRUID", spec = "Feral" },
    ["Mangle (Bear)"]       = { class = "DRUID", spec = "Feral" },
    ["Mangle (Cat)"]        = { class = "DRUID", spec = "Feral" },
    ["Leader of the Pack"]  = { class = "DRUID", spec = "Feral" },
    -- Restoration (41-point: Swiftmend)
    ["Swiftmend"]           = { class = "DRUID", spec = "Restoration" },
    ["Tree of Life"]        = { class = "DRUID", spec = "Restoration" },
    ["Lifebloom"]           = { class = "DRUID", spec = "Restoration" },
}

----------------------------------------------------------------------
-- Hybrid spec codex — well-known TBC hybrid talent builds.
-- Each entry: { min points per tree required, display name, role, pvpPower }
-- Trees are ordered as they appear in-game (tab1, tab2, tab3).
----------------------------------------------------------------------
PD.HYBRID_SPECS = {
    -- WARRIOR (Arms / Fury / Protection)
    -- 33/28/0 or similar Arms-Fury hybrids
    ["WARRIOR"] = {
        { check = function(t) return t[1] >= 28 and t[2] >= 20 end,
          name = "Arms/Fury", role = "melee", pvp = 7, desc = "Hybrid melee DPS — MS + Flurry" },
        { check = function(t) return t[2] >= 20 and t[3] >= 15 end,
          name = "Fury/Prot", role = "tank", pvp = 4, desc = "Off-tank with Fury DPS talents" },
    },

    -- PALADIN (Holy / Protection / Retribution)
    ["PALADIN"] = {
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Shockadin", role = "caster", pvp = 5, desc = "Holy Shock burst DPS + healing" },
        { check = function(t) return t[1] >= 20 and t[2] >= 20 end,
          name = "Holy/Prot", role = "healer", pvp = 6, desc = "Tanky healer with survivability" },
    },

    -- HUNTER (BM / MM / Survival)
    ["HUNTER"] = {
        { check = function(t) return t[1] >= 20 and t[2] >= 20 end,
          name = "BM/MM", role = "ranged", pvp = 7, desc = "Pet + Aimed Shot hybrid" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "MM/Surv", role = "ranged", pvp = 7, desc = "Ranged DPS with Survival utility" },
    },

    -- ROGUE (Assassination / Combat / Subtlety)
    ["ROGUE"] = {
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Assassin/Sub", role = "melee", pvp = 8, desc = "Opener burst + Shadowstep/Prep" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "Combat/Sub", role = "melee", pvp = 6, desc = "Sustained DPS + utility" },
    },

    -- PRIEST (Discipline / Holy / Shadow)
    ["PRIEST"] = {
        { check = function(t) return t[1] >= 20 and t[2] >= 20 end,
          name = "Disc/Holy", role = "healer", pvp = 7, desc = "Durable PvP healer" },
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Disc/Shadow", role = "caster", pvp = 7, desc = "Shadow with PI or survivability" },
    },

    -- SHAMAN (Elemental / Enhancement / Restoration)
    ["SHAMAN"] = {
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Ele/Resto", role = "caster", pvp = 7, desc = "Burst caster with healing" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "Enh/Resto", role = "melee", pvp = 6, desc = "Melee with off-heals" },
    },

    -- MAGE (Arcane / Fire / Frost)
    ["MAGE"] = {
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Arcane/Frost", role = "caster", pvp = 7, desc = "PoM-Frost or shatter combo" },
        { check = function(t) return t[1] >= 20 and t[2] >= 20 end,
          name = "Arcane/Fire", role = "caster", pvp = 7, desc = "PoM-Pyro burst" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "Fire/Frost", role = "caster", pvp = 6, desc = "Elementalist hybrid" },
    },

    -- WARLOCK (Affliction / Demonology / Destruction)
    ["WARLOCK"] = {
        { check = function(t) return t[1] >= 20 and t[2] >= 20 end,
          name = "SL/SL", role = "caster", pvp = 9, desc = "Siphon Life + Soul Link — extreme durability" },
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Affli/Destro", role = "caster", pvp = 7, desc = "DoTs + burst finisher" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "Demo/Destro", role = "caster", pvp = 7, desc = "Felguard + Shadowfury burst" },
    },

    -- DRUID (Balance / Feral / Restoration)
    ["DRUID"] = {
        { check = function(t) return t[1] >= 20 and t[3] >= 20 end,
          name = "Restokin", role = "healer", pvp = 7, desc = "Moonkin + healing hybrid" },
        { check = function(t) return t[1] >= 24 and t[3] >= 11 end,
          name = "Dreamstate", role = "healer", pvp = 6, desc = "Balance mana regen + healing" },
        { check = function(t) return t[2] >= 20 and t[3] >= 20 end,
          name = "Feral/Resto", role = "melee", pvp = 7, desc = "Feral DPS with healing shift" },
    },
}

----------------------------------------------------------------------
-- Classify a spec from talent point distribution.
-- trees = { {name, pts}, {name, pts}, {name, pts} }
-- Returns: specName (string), isHybrid (bool), hybridDesc (string|nil)
----------------------------------------------------------------------
function PD.ClassifySpec(class, trees)
    if not class or not trees or #trees < 1 then return nil, false, nil end

    -- Build point array for hybrid checks
    local pts = {}
    for i = 1, 3 do
        pts[i] = trees[i] and trees[i].pts or 0
    end
    local totalPts = pts[1] + pts[2] + pts[3]
    if totalPts == 0 then return nil, false, nil end

    if PD.FOREVER_SPEC_CODEX then
        local bestIdx, bestPts = 1, 0
        for i = 1, 3 do
            if pts[i] > bestPts then
                bestIdx = i
                bestPts = pts[i]
            end
        end
        local specName = trees[bestIdx] and PD.NormalizeForeverSpec(class, trees[bestIdx].name) or nil
        return specName, false, nil
    end

    -- Check hybrid codex first
    local hybrids = PD.HYBRID_SPECS[class]
    if hybrids then
        for _, h in ipairs(hybrids) do
            if h.check(pts) then
                return h.name, true, h.desc
            end
        end
    end

    -- Fall back to dominant tree
    local bestIdx, bestPts = 1, 0
    for i = 1, 3 do
        if pts[i] > bestPts then
            bestIdx = i
            bestPts = pts[i]
        end
    end
    local specName = trees[bestIdx] and trees[bestIdx].name or nil
    return specName, false, nil
end

----------------------------------------------------------------------
-- Spec icons (v4.3.2).
-- The old table hard-coded Icons/* paths, most of which are not
-- referenced anywhere in the client UI source, so they could not be verified
-- and risked drawing the missing-texture placeholder. The icon now comes from
-- the client itself: GetSpecializationInfoForClassID(classID, i) returns the
-- spec's icon fileID. Unknown specs return nil and the spec icon is hidden
-- (the class icon and spec text still show).
----------------------------------------------------------------------
PD.CLASS_IDS = {
    WARRIOR = 1, PALADIN = 2, HUNTER = 3, ROGUE = 4, PRIEST = 5, DEATHKNIGHT = 6,
    SHAMAN = 7, MAGE = 8, WARLOCK = 9, MONK = 10, DRUID = 11, DEMONHUNTER = 12, EVOKER = 13,
}
-- Talent-tree names that differ from the client's spec names.
PD.SPEC_NAME_ALIASES = {
    ["Combat"] = "Outlaw", ["Feral Combat"] = "Feral", ["Feral"] = "Feral",
    ["Beast Mastery"] = "Beast Mastery",
}

local specIconCache = {}

function PD.GetSpecIcon(class, spec)
    if not class or not spec or spec == "Unknown" then return nil end
    local key = class .. ":" .. spec
    local cached = specIconCache[key]
    if cached ~= nil then return cached or nil end
    local icon = false
    local classID = PD.CLASS_IDS[class]
    local getInfo = rawget(_G, "GetSpecializationInfoForClassID")
    if classID and type(getInfo) == "function" then
        local want = string.lower(spec)
        local alias = PD.SPEC_NAME_ALIASES[spec] and string.lower(PD.SPEC_NAME_ALIASES[spec])
        for i = 1, 5 do
            local ok, _, name, _, fileID = pcall(getInfo, classID, i)
            if not ok or not name then break end
            local n = string.lower(tostring(name))
            if (n == want or n == alias) and fileID then
                icon = fileID
                break
            end
        end
    end
    specIconCache[key] = icon
    return icon or nil
end

----------------------------------------------------------------------
-- TWO INDEPENDENT SCORING SYSTEMS
----------------------------------------------------------------------
-- 1. THREAT SCORE - Personal danger assessment (1v1 context)
--    "How dangerous is this enemy to ME personally?"
--    Based on: matchup, counters, spec vs spec
--    Example: Frost Mage vs Warrior = HIGH THREAT (can kite forever)
--
-- 2. TARGET PRIORITY - Tactical kill order (team fight context)
--    "Who should I kill FIRST in group PvP?"
--    Based on: role, team value, strategic importance
--    Example: Resto Druid vs Warrior = LOW THREAT but MAX PRIORITY
--
-- These are COMPLETELY INDEPENDENT metrics!
----------------------------------------------------------------------

----------------------------------------------------------------------
-- Threat score system (Personal 1v1 danger)
-- Rates how dangerous an enemy spec is vs the player's own spec.
-- Score 1-10:  1 = trivial,  5 = even,  10 = extreme threat.
-- Falls back to a class-based estimate when spec is unknown.
----------------------------------------------------------------------

-- Role mapping for each spec
local SPEC_ROLE = {
    -- Melee DPS
    ["WARRIOR:Arms"]            = "melee",
    ["WARRIOR:Fury"]            = "melee",
    ["WARRIOR:Arms/Fury"]       = "melee",
    ["WARRIOR:Fury/Prot"]       = "tank",
    ["PALADIN:Retribution"]     = "melee",
    ["PALADIN:Shockadin"]       = "caster",
    ["PALADIN:Holy/Prot"]       = "healer",
    ["ROGUE:Assassination"]     = "melee",
    ["ROGUE:Combat"]            = "melee",
    ["ROGUE:Subtlety"]          = "melee",
    ["ROGUE:Assassin/Sub"]      = "melee",
    ["ROGUE:Combat/Sub"]        = "melee",
    ["SHAMAN:Enhancement"]      = "melee",
    ["SHAMAN:Enh/Resto"]        = "melee",
    ["DRUID:Feral"]             = "melee",
    ["DRUID:Feral/Resto"]       = "melee",
    -- Ranged DPS
    ["HUNTER:Beast Mastery"]    = "ranged",
    ["HUNTER:Marksmanship"]     = "ranged",
    ["HUNTER:Survival"]         = "ranged",
    ["HUNTER:BM/MM"]            = "ranged",
    ["HUNTER:MM/Surv"]          = "ranged",
    ["MAGE:Arcane"]             = "caster",
    ["MAGE:Fire"]               = "caster",
    ["MAGE:Frost"]              = "caster",
    ["MAGE:Arcane/Frost"]       = "caster",
    ["MAGE:Arcane/Fire"]        = "caster",
    ["MAGE:Fire/Frost"]         = "caster",
    ["WARLOCK:Affliction"]      = "caster",
    ["WARLOCK:Demonology"]      = "caster",
    ["WARLOCK:Destruction"]     = "caster",
    ["WARLOCK:SL/SL"]           = "caster",
    ["WARLOCK:Affli/Destro"]    = "caster",
    ["WARLOCK:Demo/Destro"]     = "caster",
    ["PRIEST:Shadow"]           = "caster",
    ["PRIEST:Disc/Shadow"]      = "caster",
    ["SHAMAN:Elemental"]        = "caster",
    ["SHAMAN:Ele/Resto"]        = "caster",
    ["DRUID:Balance"]           = "caster",
    ["DRUID:Restokin"]          = "healer",
    ["DRUID:Dreamstate"]        = "healer",
    -- Healers
    ["PALADIN:Holy"]            = "healer",
    ["PRIEST:Discipline"]       = "healer",
    ["PRIEST:Holy"]             = "healer",
    ["PRIEST:Disc/Holy"]        = "healer",
    ["SHAMAN:Restoration"]      = "healer",
    ["DRUID:Restoration"]       = "healer",
    -- Tanks
    ["WARRIOR:Protection"]      = "tank",
    ["PALADIN:Protection"]      = "tank",
}

-- Base PvP power rating per spec (higher = stronger in 1v1 PvP).
-- Scale 1-10 relative to TBC arena/world PvP meta.
local SPEC_PVP_POWER = {
    ["WARRIOR:Arms"]            = 8,
    ["WARRIOR:Fury"]            = 5,
    ["WARRIOR:Protection"]      = 3,
    ["WARRIOR:Arms/Fury"]       = 7,
    ["WARRIOR:Fury/Prot"]       = 4,
    ["PALADIN:Holy"]            = 7,
    ["PALADIN:Protection"]      = 4,
    ["PALADIN:Retribution"]     = 6,
    ["PALADIN:Shockadin"]       = 5,
    ["PALADIN:Holy/Prot"]       = 6,
    ["HUNTER:Beast Mastery"]    = 7,
    ["HUNTER:Marksmanship"]     = 7,
    ["HUNTER:Survival"]         = 6,
    ["HUNTER:BM/MM"]            = 7,
    ["HUNTER:MM/Surv"]          = 7,
    ["ROGUE:Assassination"]     = 6,
    ["ROGUE:Combat"]            = 5,
    ["ROGUE:Subtlety"]          = 8,
    ["ROGUE:Assassin/Sub"]      = 8,
    ["ROGUE:Combat/Sub"]        = 6,
    ["PRIEST:Discipline"]       = 7,
    ["PRIEST:Holy"]             = 5,
    ["PRIEST:Shadow"]           = 8,
    ["PRIEST:Disc/Holy"]        = 7,
    ["PRIEST:Disc/Shadow"]      = 7,
    ["SHAMAN:Elemental"]        = 6,
    ["SHAMAN:Enhancement"]      = 6,
    ["SHAMAN:Restoration"]      = 7,
    ["SHAMAN:Ele/Resto"]        = 7,
    ["SHAMAN:Enh/Resto"]        = 6,
    ["MAGE:Arcane"]             = 6,
    ["MAGE:Fire"]               = 6,
    ["MAGE:Frost"]              = 8,
    ["MAGE:Arcane/Frost"]       = 7,
    ["MAGE:Arcane/Fire"]        = 7,
    ["MAGE:Fire/Frost"]         = 6,
    ["WARLOCK:Affliction"]      = 8,
    ["WARLOCK:Demonology"]      = 7,
    ["WARLOCK:Destruction"]     = 7,
    ["WARLOCK:SL/SL"]           = 9,
    ["WARLOCK:Affli/Destro"]    = 7,
    ["WARLOCK:Demo/Destro"]     = 7,
    ["DRUID:Balance"]           = 5,
    ["DRUID:Feral"]             = 7,
    ["DRUID:Restoration"]       = 8,
    ["DRUID:Restokin"]          = 7,
    ["DRUID:Dreamstate"]        = 6,
    ["DRUID:Feral/Resto"]       = 7,
}

-- Role-based edge matrix: ROLE_ADVANTAGE[myRole][theirRole] = modifier (-2 to +2)
-- Positive = I have advantage, negative = they do.
local ROLE_ADVANTAGE = {
    melee  = { melee =  0, ranged = -1, caster = -1, healer =  1, tank =  1 },
    ranged = { melee =  1, ranged =  0, caster =  0, healer =  1, tank =  1 },
    caster = { melee =  1, ranged =  0, caster =  0, healer =  0, tank =  1 },
    healer = { melee = -1, ranged = -1, caster =  0, healer =  0, tank =  0 },
    tank   = { melee = -1, ranged = -1, caster = -1, healer =  0, tank =  0 },
}

-- Specific hard-counter overrides (my_key → their_key → extra modifier)
local COUNTER_MAP = {
    ["WARRIOR:Arms"]        = {
        ["DRUID:Restoration"] = 2, ["PRIEST:Shadow"] = -1, ["MAGE:Frost"] = -2, ["HUNTER:Beast Mastery"] = -1, ["PALADIN:Holy"] = -1
    },
    ["WARRIOR:Fury"]        = {
        ["ROGUE:Subtlety"] = -1, ["HUNTER:Marksmanship"] = -1
    },
    ["WARRIOR:Protection"]  = {
        ["DRUID:Feral"] = -1, ["ROGUE:Combat"] = -1
    },
    ["ROGUE:Subtlety"]      = {
        ["MAGE:Frost"] = -2, ["PRIEST:Shadow"] = 1, ["WARLOCK:Affliction"] = -1, ["DRUID:Restoration"] = 1, ["HUNTER:Beast Mastery"] = -1
    },
    ["ROGUE:Assassination"] = {
        ["MAGE:Frost"] = -2, ["WARLOCK:Affliction"] = -1, ["PRIEST:Discipline"] = 1
    },
    ["ROGUE:Combat"]        = {
        ["MAGE:Fire"] = -2, ["DRUID:Feral"] = 1
    },
    ["MAGE:Frost"]          = {
        ["WARRIOR:Arms"] = 2, ["ROGUE:Subtlety"] = 2, ["HUNTER:Beast Mastery"] = -1, ["PRIEST:Shadow"] = 1
    },
    ["MAGE:Fire"]           = {
        ["ROGUE:Combat"] = 2, ["WARLOCK:Destruction"] = -1
    },
    ["MAGE:Arcane"]         = {
        ["PRIEST:Shadow"] = -1
    },
    ["WARLOCK:Affliction"]  = {
        ["ROGUE:Subtlety"] = 1, ["PALADIN:Holy"] = -1, ["HUNTER:Beast Mastery"] = -1
    },
    ["WARLOCK:Demonology"]  = {
        ["PRIEST:Discipline"] = -1, ["HUNTER:Marksmanship"] = -1
    },
    ["WARLOCK:Destruction"] = {
        ["MAGE:Fire"] = 1, ["SHAMAN:Elemental"] = -1
    },
    ["HUNTER:Beast Mastery"] = {
        ["WARRIOR:Arms"] = 1, ["ROGUE:Subtlety"] = 1, ["WARLOCK:Affliction"] = 1, ["DRUID:Feral"] = 1
    },
    ["HUNTER:Marksmanship"]  = {
        ["WARRIOR:Arms"] = 1, ["DRUID:Feral"] = 1, ["SHAMAN:Enhancement"] = 1
    },
    ["HUNTER:Survival"]      = {
        ["MAGE:Arcane"] = 1
    },
    ["PRIEST:Shadow"]       = {
        ["WARRIOR:Arms"] = 1, ["PALADIN:Holy"] = -1, ["MAGE:Frost"] = -1
    },
    ["PRIEST:Discipline"]   = {
        ["ROGUE:Assassination"] = -1, ["DRUID:Feral"] = 1
    },
    ["PRIEST:Holy"]         = {
        ["DRUID:Feral"] = -1
    },
    ["SHAMAN:Elemental"]    = {
        ["WARRIOR:Arms"] = 1, ["ROGUE:Subtlety"] = -1, ["WARLOCK:Destruction"] = 1
    },
    ["SHAMAN:Enhancement"]  = {
        ["HUNTER:Marksmanship"] = -1, ["DRUID:Restoration"] = 1
    },
    ["SHAMAN:Restoration"]  = {
        ["DRUID:Feral"] = -1
    },
    ["DRUID:Restoration"]   = {
        ["WARRIOR:Arms"] = -2, ["ROGUE:Subtlety"] = -1, ["SHAMAN:Enhancement"] = -1
    },
    ["DRUID:Feral"]         = {
        ["PRIEST:Discipline"] = -1, ["HUNTER:Beast Mastery"] = -1, ["ROGUE:Combat"] = -1
    },
    ["DRUID:Balance"]       = {
        ["SHAMAN:Elemental"] = -1
    },
    ["PALADIN:Holy"]        = {
        ["WARRIOR:Arms"] = -1, ["PRIEST:Shadow"] = 1
    },
    ["PALADIN:Retribution"] = {
        ["SHAMAN:Restoration"] = 1
    },
    ["PALADIN:Protection"]  = {
        ["DRUID:Feral"] = -1
    },
}

----------------------------------------------------------------------
-- Calculate threat score: how dangerous is this enemy to ME?
-- Returns score (1-10) and a label string.
----------------------------------------------------------------------
-- v4.4.1: "CLASS:Spec" keys are built once per pair (GetThreatScore runs per
-- visible enemy per refresh)
local specKeyCache = {}
local function ClassSpecKey(class, spec)
    spec = spec or "Unknown"
    local byClass = specKeyCache[class]
    local key = byClass and byClass[spec]
    if key then return key end
    key = class .. ":" .. spec
    if type(class) == "string" and type(spec) == "string" then
        if not byClass then byClass = {}; specKeyCache[class] = byClass end
        byClass[spec] = key
    end
    return key
end

function PD.GetThreatScore(enemyClass, enemySpec, enemyName, enemyLevel)
    if not enemyClass then return 5, "Unknown" end

    -- Ensure we score from the current character/spec context.
    -- Refresh only when cache is missing/stale to avoid per-call talent scans.
    local currentGuid = UnitGUID and UnitGUID("player") or nil
    local needsRefresh = (not PD.playerClass) or (not PD.playerSpec) or (PD.playerSpec == "Unknown")
    if not needsRefresh and currentGuid and PD.playerGUID and currentGuid ~= PD.playerGUID then
        needsRefresh = true
    end
    if needsRefresh and PD.CachePlayerSpec then
        PD.CachePlayerSpec()
    end

    local myClass = PD.playerClass
    local mySpec  = PD.playerSpec
    if not myClass then return 5, "Unknown" end

    local myKey    = ClassSpecKey(myClass, mySpec)
    local theirKey = ClassSpecKey(enemyClass, enemySpec)

    -- Start from enemy's base PvP power rating
    local base = SPEC_PVP_POWER[theirKey] or 5

    -- Apply role advantage modifier
    local myRole    = SPEC_ROLE[myKey] or "melee"
    local theirRole = SPEC_ROLE[theirKey] or "melee"
    local roleAdv   = ROLE_ADVANTAGE[myRole] and ROLE_ADVANTAGE[myRole][theirRole] or 0

    -- Apply hard-counter overrides
    local counterAdj = 0
    if COUNTER_MAP[myKey] and COUNTER_MAP[myKey][theirKey] then
        counterAdj = COUNTER_MAP[myKey][theirKey]
    end

    -- LEVEL DIFFERENCE ADJUSTMENT & ?? LEVEL HANDLING
    local levelAdj = 0
    local isUnknownLevel = false
    if enemyLevel == "??" then
        -- ?? means enemy is much higher level, treat as max threat
        isUnknownLevel = true
    elseif enemyLevel then
        local myLevel = UnitLevel("player") or 70
        if type(enemyLevel) ~= "number" then
            local parsed = tonumber(enemyLevel)
            if parsed then enemyLevel = parsed else enemyLevel = myLevel end
        end
        local levelDiff = enemyLevel - myLevel
        -- Each level above us increases threat by 0.5
        -- Each level below us decreases threat by 0.3
        if levelDiff > 0 then
            levelAdj = levelDiff * 0.5  -- They're higher level = more dangerous
        elseif levelDiff < 0 then
            levelAdj = levelDiff * 0.3  -- They're lower level = less dangerous
        end
    end

    -- ILVL DIFFERENCE ADJUSTMENT (skip for ?? level)
    local ilvlAdj = 0
    if not isUnknownLevel and enemyName and PD.recentEnemies[enemyName] then
        local enemy = PD.recentEnemies[enemyName]
        local enemyIlvl = enemy.avgIlvl
        if enemyIlvl then
            -- Get player's average ilvl
            local myIlvl = PD.GetPlayerAverageIlvl()
            if myIlvl and myIlvl > 0 then
                local ilvlDiff = enemyIlvl - myIlvl
                -- Each 10 ilvl difference = ~0.5 threat adjustment
                -- Cap at ±3 to avoid overwhelming other factors
                if ilvlDiff > 0 then
                    ilvlAdj = math.min((ilvlDiff / 10) * 0.5, 3)  -- They outgear us
                else
                    ilvlAdj = math.max((ilvlDiff / 10) * 0.5, -3)  -- We outgear them
                end
                PD.Debug(string.format("iLvl adjustment: enemy=%d, mine=%d, diff=%d, adj=%.1f",
                    enemyIlvl, myIlvl, ilvlDiff, ilvlAdj))
            end
        end
    end

    -- SKILL ASSESSMENT based on PvP record
    local skillAdj = 0
    local guid = nil
    if enemyName then
        local rawGuid = (PD.guidByName and PD.guidByName[enemyName]) or enemyName
        guid = PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(rawGuid) or rawGuid
    end
    local record = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, enemyName)
    if record then
        local weKilled = record.weKilled or 0
        local theyKilled = (PD.CountedKilledUs and PD.CountedKilledUs(record)) or (record.killedUs or 0)
        -- Only adjust if we have meaningful data (at least 3 encounters)
        if (weKilled + theyKilled) >= 3 then
            if weKilled > theyKilled then
                local ratio = weKilled / math.max(theyKilled, 1)
                if ratio >= 3 then
                    skillAdj = -2
                elseif ratio >= 2 then
                    skillAdj = -1
                else
                    skillAdj = -0.5
                end
            elseif theyKilled > weKilled then
                local ratio = theyKilled / math.max(weKilled, 1)
                if ratio >= 3 then
                    skillAdj = 2
                elseif ratio >= 2 then
                    skillAdj = 1
                else
                    skillAdj = 0.5
                end
            end
        end
    end

    -- GEAR MATCHUP (PvP vs PvE gear type and quality)
    local gearAdj = 0
    if not isUnknownLevel and enemyName and PD.CalculateGearAdvantage then
        gearAdj = PD.CalculateGearAdvantage(enemyName)
        -- gearAdj is negative when we have advantage, positive when they do
    end

    -- Special handling for ?? level: always max threat, but reduce for repeated kills
    if isUnknownLevel then
        local score = 10
        local label = "Extreme"
        -- Reduce threat if user has killed this player multiple times on current class
        local guid = nil
        if enemyName then
            local rawGuid = (PD.guidByName and PD.guidByName[enemyName]) or enemyName
            guid = PD.NormalizePlayerGUID and PD.NormalizePlayerGUID(rawGuid) or rawGuid
        end
        local record = PD.GetPvPRecordByGuidOrName and PD.GetPvPRecordByGuidOrName(guid, enemyName)
        if record then
            local myClass = PD.playerClass
            local classKills = 0
            if record.classKills and myClass and record.classKills[myClass] then
                classKills = record.classKills[myClass]
            end
            -- Each kill on this class reduces threat by 1, min 6
            if classKills and classKills > 0 then
                score = math.max(6, 10 - classKills)
                if score >= 9 then      label = "Extreme"
                elseif score >= 7 then  label = "High"
                elseif score >= 5 then  label = "Medium"
                elseif score >= 3 then  label = "Low"
                else                    label = "Trivial"
                end
            end
        end
        PD.Debug(string.format("Threat for %s: ?? level, score=%d, label=%s", enemyName or "?", score, label))
        return score, label
    end

    -- Final score: base threat shifted by how well I match up
    -- roleAdv and counterAdj are from MY perspective (positive = I have edge)
    -- so we SUBTRACT them to get threat-to-me
    -- gearAdj is already from threat perspective (positive = more threat)
    local sessionSpellAdj = 0
    if guid and PD.sessionThreatBoost and PD.sessionThreatBoost[guid] then
        local boostEntry = PD.sessionThreatBoost[guid]
        if boostEntry and boostEntry.expires and boostEntry.expires > time() then
            sessionSpellAdj = boostEntry.boost or 0
        else
            PD.sessionThreatBoost[guid] = nil
        end
    end

    local score = base - roleAdv - counterAdj + levelAdj + ilvlAdj + skillAdj + gearAdj + sessionSpellAdj

    -- Clamp 1-10
    if score < 1 then score = 1 end
    if score > 10 then score = 10 end

    local label
    if score >= 9 then      label = "Extreme"
    elseif score >= 7 then  label = "High"
    elseif score >= 5 then  label = "Medium"
    elseif score >= 3 then  label = "Low"
    else                    label = "Trivial"
    end

    -- Debug output showing all threat factors
    if gearAdj ~= 0 or ilvlAdj ~= 0 or skillAdj ~= 0 or sessionSpellAdj ~= 0 then
        PD.Debug(string.format("Threat for %s: base=%.1f, role=%.1f, counter=%.1f, level=%.1f, ilvl=%.1f, gear=%.1f, skill=%.1f, spell=%.1f -> %s (%.1f)",
            enemyName or "?", base, roleAdv, counterAdj, levelAdj, ilvlAdj, gearAdj, skillAdj, sessionSpellAdj, label, score))
    end

    return score, label
end

----------------------------------------------------------------------
-- Color a threat label for display
----------------------------------------------------------------------
function PD.ColorThreat(score, label)
    if score >= 9 then
        return PD.ColorText(label .. " (" .. score .. ")", 1, 0.1, 0.1)
    elseif score >= 7 then
        return PD.ColorText(label .. " (" .. score .. ")", 1, 0.5, 0.1)
    elseif score >= 5 then
        return PD.ColorText(label .. " (" .. score .. ")", 1, 1, 0.3)
    elseif score >= 3 then
        return PD.ColorText(label .. " (" .. score .. ")", 0.3, 1, 0.3)
    else
        return PD.ColorText(label .. " (" .. score .. ")", 0.5, 0.5, 0.5)
    end
end

----------------------------------------------------------------------
-- TARGET PRIORITY SYSTEM (COMPLETELY INDEPENDENT FROM THREAT)
--
-- This metric answers: "Who should I kill FIRST in group PvP?"
--
-- KEY DIFFERENCES:
-- - THREAT = How dangerous they are to YOU personally (1v1 context)
-- - PRIORITY = Who to focus in team fights (tactical value)
--
-- Example: A resto druid may have low threat to a warrior (can't kill you),
-- but has MAXIMUM priority (keeping their team alive).
--
-- Returns priority (1-10, higher = kill first) and label.
----------------------------------------------------------------------
function PD.GetTargetPriority(enemyClass, enemySpec)
    if not enemyClass then return 5, "Medium" end

    local key = enemyClass .. ":" .. (enemySpec or "Unknown")
    local role = SPEC_ROLE[key] or "melee"

    -- TACTICAL PRIORITY BY ROLE (what wins team fights)
    local priority = 5

    if role == "healer" then
        -- HEALERS ALWAYS #1 PRIORITY - they multiply enemy team effectiveness
        -- Kill healers first or you cannot win
        priority = 10
    elseif role == "caster" then
        -- Ranged DPS - high priority (AoE damage, kiting, CC)
        -- Can be killed relatively easily compared to melee
        priority = 7
    elseif role == "ranged" then
        -- Hunters - high priority (consistent damage, traps, CC)
        -- Squishy and high value target
        priority = 7
    elseif role == "melee" then
        -- Melee DPS - medium priority
        -- Kill after healers/casters, can be kited
        priority = 6
    elseif role == "tank" then
        -- Tanks - LOWEST priority (waste of time)
        -- Hard to kill, low damage, ignore in team fights
        priority = 3
    end

    -- SPEC-SPECIFIC TACTICAL ADJUSTMENTS
    -- (These are based on strategic value, NOT personal threat)

    -- === HEALERS (Priority 10) - ALWAYS KILL FIRST ===
    if key == "DRUID:Restoration" then
        priority = 10  -- Mobile, HoTs, hard to peel - but MUST die first
    end

    if key == "PALADIN:Holy" then
        priority = 10  -- Bubble makes them hard to kill, but CRITICAL target
    end

    if key == "PRIEST:Discipline" or key == "PRIEST:Holy" or key == "PRIEST:Disc/Holy" then
        priority = 10  -- Squishy but powerful heals - easiest healer to kill
    end

    if key == "SHAMAN:Restoration" then
        priority = 10  -- Chain heals win team fights - top priority
    end

    -- === HYBRID HEALERS (Priority 9) ===
    if key == "DRUID:Restokin" or key == "DRUID:Dreamstate" or
       key == "SHAMAN:Ele/Resto" or key == "SHAMAN:Enh/Resto" then
        priority = 9  -- Can heal AND damage - very high priority
    end

    -- === HIGH VALUE DPS (Priority 8) ===
    if key == "PRIEST:Shadow" then
        priority = 8  -- Mana drain kills healer effectiveness - high priority
    end

    if key == "ROGUE:Subtlety" or key == "ROGUE:Assassin/Sub" then
        priority = 8  -- Can 100-0 your healer - shut them down fast
    end

    if key == "MAGE:Frost" or key == "MAGE:Arcane/Frost" then
        priority = 8  -- CC chains, sheep, kiting - high tactical value
    end

    if key == "WARLOCK:SL/SL" then
        priority = 8  -- Extremely tanky but high value - kill when isolated
    end

    -- Clamp to 1-10
    if priority < 1 then priority = 1 end
    if priority > 10 then priority = 10 end

    local label
    if priority >= 10 then     label = "KILL FIRST"
    elseif priority >= 8 then  label = "High"
    elseif priority >= 6 then  label = "Medium"
    elseif priority >= 4 then  label = "Low"
    else                       label = "Last"
    end

    return priority, label
end

----------------------------------------------------------------------
-- Color a priority label for display
----------------------------------------------------------------------
function PD.ColorPriority(priority, label)
    if priority >= 10 then
        return PD.ColorText(label .. " (" .. priority .. ")", 1, 0, 0)  -- Bright red
    elseif priority >= 8 then
        return PD.ColorText(label .. " (" .. priority .. ")", 1, 0.5, 0)  -- Orange
    elseif priority >= 6 then
        return PD.ColorText(label .. " (" .. priority .. ")", 1, 1, 0)  -- Yellow
    elseif priority >= 4 then
        return PD.ColorText(label .. " (" .. priority .. ")", 0.7, 0.7, 0.7)  -- Gray
    else
        return PD.ColorText(label .. " (" .. priority .. ")", 0.4, 0.4, 0.4)  -- Dark gray
    end
end

-- v4.3.7: load marker (last line; missing in /pd selftest = this file stopped with an error)
do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("SpecCodex.lua") end end
