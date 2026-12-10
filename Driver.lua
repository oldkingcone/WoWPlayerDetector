----------------------------------------------------------------------
-- PlayerDetector v4.4.1 - shared driver (one OnUpdate for every short timer)
--
-- Every repeating job shorter than a few seconds (nameplate scan, safety
-- resync, radar / arrows, ghost boxes, box animations, highlight refresh,
-- inspect queue, map view, card focus, ...) and every short one-shot (box
-- retries, coalesced resyncs, revive resyncs) runs from ONE unparented frame:
--   * the frame is hidden - zero CPU - whenever no job is active and no
--     one-shot is pending (idle, nothing on screen, radar off);
--   * jobs are records + named functions taking an argument, so starting a
--     per-box animation creates no closure; one-shots use pooled records;
--   * a job function may return PD.DRIVER_SLEEP when it has nothing to do;
--     it is resumed by PD.DriverWake() (plate added, target change, death,
--     zone, settings) or by job:Resume();
--   * every run is pcall'd, so one failing job never stops the others;
--   * run counters feed /pd perf.
-- Long timers (memory cleanup, presence, census) stay on C_Timer: they cost
-- nothing per frame.
----------------------------------------------------------------------
local PD = _G.PlayerDetector
if not PD then error("PlayerDetector core not loaded before Driver.lua!") end

local pcall, type, next = pcall, type, next
local SLEEP = "sleep"
PD.DRIVER_SLEEP = SLEEP

local D = PD.driver or {}
PD.driver = D
D.jobs = D.jobs or {}          -- array of active / sleeping job records
D.shots = D.shots or {}        -- array of pending one-shot records
D.shotPool = D.shotPool or {}  -- recycled one-shot records
D.SHOT_POOL_MAX = 64
D.stats = D.stats or { frames = 0, runs = 0, shots = 0, errors = 0, since = 0, wakes = 0 }

local Job = {}
Job.__index = Job
D.JobMeta = Job

local frame
local function Frame()
    if frame then return frame end
    frame = CreateFrame("Frame")     -- no parent: keeps running with the UI hidden (Alt-Z)
    frame:Hide()
    frame:SetScript("OnUpdate", D.OnUpdate)
    D.frame = frame
    return frame
end

local function WakeFrame()
    local f = Frame()
    if not f:IsShown() then f:Show() end
end

function Job:Cancel()
    if self.cancelled then return end
    self.cancelled = true
    self.active = false
    local jobs = D.jobs
    for i = #jobs, 1, -1 do
        if jobs[i] == self then
            jobs[i] = jobs[#jobs]; jobs[#jobs] = nil
            break
        end
    end
end
function Job:IsCancelled() return self.cancelled == true end
function Job:Sleep() self.active = false end
function Job:Resume(runNow)
    if self.cancelled then return end
    if not self.active then
        self.active = true
        local now = GetTime()
        if runNow or (self.nextAt or 0) < now then self.nextAt = runNow and now or (now + self.interval) end
    end
    WakeFrame()
end
function Job:SetInterval(sec)
    if sec and sec > 0 and sec ~= self.interval then
        local now = GetTime()
        self.interval = sec
        if self.nextAt > now + sec then self.nextAt = now + sec end
    end
end

-- PD.DriverEvery(name, interval, fn, arg[, startSleeping]) -> job
-- fn(arg, job, now) runs every `interval` seconds; return PD.DRIVER_SLEEP to sleep.
function PD.DriverEvery(name, interval, fn, arg, startSleeping)
    local job = setmetatable({ name = name, interval = interval, fn = fn, arg = arg, runs = 0,
        nextAt = GetTime() + interval, active = not startSleeping, cancelled = false }, Job)
    local jobs = D.jobs
    jobs[#jobs + 1] = job
    if job.active then WakeFrame() end
    return job
end

-- C_Timer.NewTicker-shaped helper: PD.NewTicker(interval, fn, arg) -> handle with :Cancel()
function PD.NewTicker(interval, fn, arg, name)
    return PD.DriverEvery(name or "ticker", interval, fn, arg)
end

-- Long one-shots (>= LONG_DELAY) wait on the engine timer instead, so a
-- pending 1-2 s retry does not keep the OnUpdate frame running; their records
-- (each with one reusable callback) are pooled too.
D.LONG_DELAY = 0.5
D.longPool = D.longPool or {}
D.longPending = D.longPending or 0
local function FireLong(r)
    local fn, arg = r.fn, r.arg
    r.fn, r.arg = nil, nil
    D.longPending = math.max(0, D.longPending - 1)
    local pool = D.longPool
    if #pool < D.SHOT_POOL_MAX then pool[#pool + 1] = r end
    D.stats.shots = D.stats.shots + 1
    if fn then
        local ok, err = pcall(fn, arg)
        if not ok then
            D.stats.errors = D.stats.errors + 1
            if PD.RecordAddonError then pcall(PD.RecordAddonError, "driver:after", err) end
        end
    end
end

-- PD.DriverAfter(delay, fn, arg): pooled one-shot, fn(arg) runs once after `delay` (0 = next frame).
function PD.DriverAfter(delay, fn, arg)
    if delay and delay >= D.LONG_DELAY and C_Timer and C_Timer.After then
        local lp = D.longPool
        local r = lp[#lp]
        if r then
            lp[#lp] = nil
        else
            r = {}
            r.cb = function() FireLong(r) end
        end
        r.fn, r.arg = fn, arg
        D.longPending = D.longPending + 1
        C_Timer.After(delay, r.cb)
        return r
    end
    local pool = D.shotPool
    local r = pool[#pool]
    if r then pool[#pool] = nil else r = {} end
    r.at = GetTime() + (delay or 0); r.fn = fn; r.arg = arg
    local shots = D.shots
    shots[#shots + 1] = r
    WakeFrame()
    return r
end

-- Resume every sleeping job (each re-checks its own gate on its next run).
function PD.DriverWake()
    D.stats.wakes = D.stats.wakes + 1
    local any = false
    local now = GetTime()
    local jobs = D.jobs
    for i = 1, #jobs do
        local j = jobs[i]
        if not j.active and not j.cancelled then
            j.active = true
            if j.nextAt < now then j.nextAt = now end
        end
        any = true
    end
    if any or #D.shots > 0 then WakeFrame() end
end

local function ReportError(where, err)
    D.stats.errors = D.stats.errors + 1
    if PD.RecordAddonError then pcall(PD.RecordAddonError, "driver:" .. tostring(where), err) end
end

-- v4.7.0: per-job time (debugprofilestop, ms) for /pd perf; numbers only, no garbage
D.profile = (D.profile ~= false)
function D.OnUpdate(self)
    local now = GetTime()
    local clock = D.profile and debugprofilestop or nil
    local st = D.stats
    st.frames = st.frames + 1
    local busy = false
    -- one-shots (swap-remove; a shot may schedule more shots)
    local shots = D.shots
    local i = 1
    while i <= #shots do
        local r = shots[i]
        if r.at <= now then
            shots[i] = shots[#shots]; shots[#shots] = nil
            local fn, arg = r.fn, r.arg
            r.fn, r.arg = nil, nil
            local pool = D.shotPool
            if #pool < D.SHOT_POOL_MAX then pool[#pool + 1] = r end
            st.shots = st.shots + 1
            local ok, err = pcall(fn, arg)
            if not ok then ReportError("after", err) end
        else
            i = i + 1
        end
    end
    if #shots > 0 then busy = true end
    -- repeating jobs
    local jobs = D.jobs
    i = 1
    while i <= #jobs do
        local j = jobs[i]
        if j.active then
            if now >= j.nextAt then
                local nxt = j.nextAt + j.interval
                if nxt <= now then nxt = now + j.interval end   -- fell behind: no catch-up burst
                j.nextAt = nxt
                j.runs = j.runs + 1
                st.runs = st.runs + 1
                local t0 = clock and clock()
                local ok, res = pcall(j.fn, j.arg, j, now)
                if t0 then
                    local dt = clock() - t0
                    j.ms = (j.ms or 0) + dt
                    if dt > (j.maxMs or 0) then j.maxMs = dt end
                end
                if not ok then ReportError(j.name, res)
                elseif res == SLEEP then j.active = false end
            end
            if j.active then busy = true end
        end
        if jobs[i] == j then i = i + 1 end   -- the job may have cancelled itself
    end
    if not busy then self:Hide() end
end

function PD.DriverIsRunning() return frame ~= nil and frame:IsShown() end

-- counters for /pd perf: active jobs, sleeping jobs, pending one-shots, frames/runs since last call
function PD.DriverStats(reset)
    local active, sleeping = 0, 0
    for _, j in ipairs(D.jobs) do if j.active then active = active + 1 else sleeping = sleeping + 1 end end
    local st = D.stats
    local now = GetTime()
    local span = now - (st.since or now)
    local out = { active = active, sleeping = sleeping, shots = #D.shots + (D.longPending or 0), pool = #D.shotPool + #D.longPool,
        frames = st.frames, runs = st.runs, oneShots = st.shots, errors = st.errors, span = span,
        running = PD.DriverIsRunning() }
    if reset then st.frames, st.runs, st.shots, st.since = 0, 0, 0, now end
    return out
end

function PD.DriverJobList()
    local out = {}
    for _, j in ipairs(D.jobs) do out[#out + 1] = j end
    return out
end

----------------------------------------------------------------------
-- /pd perf report (v4.4.1). Builds its lines only when asked.
----------------------------------------------------------------------
local function Count(t)
    local n = 0
    if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
    return n
end
local function Len(t) return type(t) == "table" and #t or 0 end
PD.PerfCount = Count

function PD.PerfReportLines()
    local lines = {}
    local function add(s) lines[#lines + 1] = s end
    local memKB, memNote = PD.PerfAddonMemory()
    add(memKB and string.format("Memory: %.0f KB (%.2f MB)%s", memKB, memKB / 1024, memNote or "") or ("Memory: n/a (" .. tostring(memNote) .. ")"))
    local st = PD.DriverStats(true)
    local span = (st.span and st.span > 0) and st.span or 1
    add(string.format("Driver: %s | jobs awake %d, asleep %d | one-shots pending %d (pool %d) | %.1f frames/s, %.1f job runs/s, %.1f one-shots/s since last /pd perf | errors %d",
        st.running and "running" or "idle (OnUpdate off)", st.active, st.sleeping, st.shots, st.pool,
        st.frames / span, st.runs / span, st.oneShots / span, st.errors or 0))
    local awake = {}
    for _, j in ipairs(D.jobs) do
        if j.active then awake[#awake + 1] = string.format("%s %.0fHz", tostring(j.name), 1 / math.max(0.01, j.interval or 1)) end
    end
    if #awake > 0 then add("  awake: " .. table.concat(awake, ", ")) end
    add(PD.PerfJobTimeLine())
    if PD.pace then
        local P = PD.plates
        add(string.format("Pace: %s (%d changes) | live plates %d (added %d, removed %d, healed %d)", tostring(PD.pace.mode), PD.pace.changes or 0,
            P and P.n or 0, P and P.adds or 0, P and P.removes or 0, P and P.heals or 0))
    end
    local hl = Count(PD.highlightFrames)
    local trailSegs = 0
    for _, f in pairs(PD.highlightFrames or {}) do trailSegs = trailSegs + Len(f._trailSegments) + Len(f._trailPool) end
    local radar = PD.radar or {}
    local cs = PD.cardStack or {}
    add(string.format("Pooled frames: boxes %d, plain boxes %d, card rows %d, radar dots %d, edge arrows %d, trail segments %d",
        hl, Count(PD.plainBoxes), Len(cs.rows), Len(radar.dots), Len(radar.arrows), trailSegs))
    local L = PD.live or {}
    add(string.format("Runtime caches (bounded): players %d, recent enemies %d, name->guid %d, friendlies %d, stealthed %d, seen-dead %d, cards %d",
        Count(PD.playersByGUID), Count(PD.recentEnemies), Count(PD.guidByName), Count(PD.friendlyPlayers),
        Count(PD.stealthedEnemies), Count(L.dead), Count(cs.cards)))
    local db = PD.db or {}
    add(string.format("History (kept forever): PvP records %d, gank encounters %d, kills %d, deaths %d, KOS %d, gear %d, toxic %d, combat ledger %d",
        Count(db.pvpRecord), Len(db.gankEncounters), Len(db.pvpKillLog), Len(db.deathLog), Count(db.kos),
        Count(db.gearData), Count(db.toxicPlayers), Count(db.pvpCombatLedger)))
    if PD.DetectionRangeStatus then add(PD.DetectionRangeStatus()) end
    local bs = PD.boxStats or {}
    local fast, full = bs.fastPath or 0, bs.fullPath or 0
    add(string.format("Box refresh: %d unchanged (fast path), %d rebuilt (%.0f%% skipped)",
        fast, full, (fast + full) > 0 and (100 * fast / (fast + full)) or 0))
    return lines
end

-- v4.7.0: addon memory. UpdateAddOnMemoryUsage walks every addon's heap (slow,
-- and protected in some client states): only out of combat, at most every 10 s.
D.memAt, D.memKB = D.memAt or -1000, D.memKB
function PD.PerfAddonMemory()
    if not GetAddOnMemoryUsage then return nil, "GetAddOnMemoryUsage unavailable" end
    local get = GetAddOnMemoryUsage
    local upd = UpdateAddOnMemoryUsage
    local note
    local inCombat = InCombatLockdown and InCombatLockdown()
    local now = GetTime()
    if upd and not inCombat and now - D.memAt >= 10 then
        local okU = pcall(upd)
        if okU then D.memAt = now else note = " (refresh refused)" end
    elseif inCombat then
        note = " (not refreshed in combat)"
    end
    local ok, m = pcall(get, "PlayerDetector")
    if ok and type(m) == "number" and not (issecretvalue and issecretvalue(m)) then D.memKB = m return m, note end
    if D.memKB then return D.memKB, " (last reading)" end
    return nil, "no reading"
end

-- "Job time: radar 1.20 ms (0.02 avg, 0.30 max) ..." (top 6 by total, since the last /pd perf)
function PD.PerfJobTimeLine(reset)
    local list = {}
    for _, j in ipairs(D.jobs) do if (j.ms or 0) > 0 or (j.runs or 0) > 0 then list[#list + 1] = j end end
    table.sort(list, function(a, b) return (a.ms or 0) > (b.ms or 0) end)
    local parts, total = {}, 0
    for i, j in ipairs(list) do
        total = total + (j.ms or 0)
        if i <= 6 then
            local runs = math.max(1, (j.runs or 0) - (j.runsAtReport or 0))
            parts[#parts + 1] = string.format("%s %.2f ms (%.3f avg, %.2f max)", tostring(j.name), j.ms or 0, (j.ms or 0) / runs, j.maxMs or 0)
        end
    end
    local line = string.format("Job time since last /pd perf: %.2f ms total", total) .. (#parts > 0 and (" | " .. table.concat(parts, ", ")) or "")
    if reset ~= false then for _, j in ipairs(D.jobs) do j.ms, j.maxMs, j.runsAtReport = 0, 0, j.runs end end
    return line
end

function PD.PerfReport()
    for _, line in ipairs(PD.PerfReportLines()) do PD.Reply(line) end
end

do local pd = _G.PlayerDetector; if pd and pd.MarkFileLoaded then pd.MarkFileLoaded("Driver.lua") end end
