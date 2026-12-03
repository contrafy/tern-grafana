--!strict
-- The window's status segments (alerts, threshold watches, on-call) and the
-- toasts for newly firing alerts and watch transitions, from the kv records
-- the host pollers write. Tern caps each call's wall time, native calls and
-- waits for the CPU included (a window timer 500 ms; the status formatter
-- 40 ms on Tern 0.9.16, 400 ms on 0.9.33), and on a busy machine a single kv
-- read or `os.date` was measured waiting 180 to 350 ms
-- (docs/sdk-capability-matrix.md, "Tern 0.9.33 re-verification"). So the
-- window reads one kv key per timer tick, round robin, rebuilding the
-- segments from what the last reads returned, and the formatter returns the
-- segments the last tick built without calling into Tern at all.

export type Toast = { level: string, text: string, sub: string? }

-- The lib modules the cycle reads through; plugin/alerts_window.luau loads
-- them a group per tick (window load budget) and passes them in.
export type Sources = {
	Segment: any,
	Summary: any,
	Toasts: any,
	IrmSegment: any,
	IrmSummary: any,
	WatchSegment: any,
	WatchPoll: any,
	WatchToasts: any,
}

-- "alerts", "alerts_toasts", "irm", "watches" or "watches_toasts".
export type Step = string

export type Cycle = {
	-- Index into STEPS of the step the next tick runs.
	next: number,
	-- Ticks run so far.
	ticks: number,
	-- The summaries as last read (alerts, irm, watches).
	raws: { [string]: any },
	-- Minutes east of UTC, sampled on the irm step (shift ends show in local time).
	offset_min: number?,
	segments: { any }?,
	signature: string,
}

-- What a tick must do after `advance`: write `record` under `record_key`
-- (before toasting, so a second window finds it announced), then show `toasts`,
-- and refresh the chrome when `changed`.
export type Outcome = { changed: boolean, record_key: string?, record: any?, toasts: { Toast } }

local M = {}

local STEPS: { Step } = { "alerts", "alerts_toasts", "irm", "watches", "watches_toasts" }
M.STEPS = STEPS
-- One kv read per tick: every key is read again every #STEPS ticks (5 s).
M.TICK_MS = 1000

function M.new(): Cycle
	return { next = 1, ticks = 0, raws = {}, offset_min = nil, segments = nil, signature = "" }
end

local function keyOf(step: Step, s: Sources): string
	if step == "alerts" then
		return s.Summary.KEY
	elseif step == "alerts_toasts" then
		return s.Toasts.KEY
	elseif step == "irm" then
		return s.IrmSummary.KEY
	elseif step == "watches" then
		return s.WatchPoll.KEY
	end
	return s.WatchToasts.KEY
end

-- The step the next tick runs and the kv key it reads.
function M.due(c: Cycle, s: Sources): (Step, string)
	local step = STEPS[c.next]
	return step, keyOf(step, s)
end

-- Whether the next tick needs the local UTC offset (only the irm step does).
function M.needsOffset(c: Cycle): boolean
	return STEPS[c.next] == "irm"
end

-- The delay before the next tick: none until every key was read once (the
-- segments show right after the window opens), then TICK_MS.
function M.delay(c: Cycle): number
	return if c.ticks < #STEPS then 0 else M.TICK_MS
end

-- Folds in `raw`, the kv value the due step read (nil when unreadable), and
-- moves to the next step. The segments are rebuilt from every summary on each
-- tick, so staleness follows `now_ms` even for summaries read earlier.
function M.advance(c: Cycle, s: Sources, raw: any, now_ms: number, offset_min: number?): Outcome
	local step = STEPS[c.next]
	c.next = c.next % #STEPS + 1
	c.ticks += 1
	if offset_min ~= nil then
		c.offset_min = offset_min
	end
	local out: Outcome = { changed = false, record_key = nil, record = nil, toasts = {} }
	if step == "alerts_toasts" then
		local record, toasts = s.Toasts.check(c.raws.alerts, raw)
		if record ~= nil then
			out.record_key, out.record, out.toasts = s.Toasts.KEY, record, toasts
		end
	elseif step == "watches_toasts" then
		local record, toasts = s.WatchToasts.check(c.raws.watches, raw, now_ms)
		if record ~= nil then
			out.record_key, out.record, out.toasts = s.WatchToasts.KEY, record, toasts
		end
	else
		c.raws[step] = raw
	end
	local alerts = s.Segment.segments(c.raws.alerts, now_ms)
	local watches = s.WatchSegment.segments(c.raws.watches, now_ms)
	local irm = s.IrmSegment.segments(c.raws.irm, now_ms, c.offset_min)
	local segments = s.WatchSegment.append(s.WatchSegment.append(alerts, watches), irm)
	local signature = s.Segment.signature(segments)
	out.changed = signature ~= c.signature
	c.segments, c.signature = segments, signature
	return out
end

return M
