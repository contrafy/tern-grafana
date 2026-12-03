--!strict
-- Window glue for alerts: the status segments (from the kv summaries the
-- host pollers write), toasts for newly firing alerts and watch transitions
-- (opt-in; decisions in lib/alerts/toasts.luau and lib/watches/toasts.luau),
-- and the "Grafana: Alerts" palette command, which is also what clicking the
-- segment runs. Tern keeps one status formatter per plugin, so this one also
-- shows the watches segment and the IRM segment (irm_poll_host's kv
-- summary). Segments only show where the user placed the widget bar's
-- "Plugin segments" widget.
--
-- A timer reads one kv key per tick and rebuilds the segments
-- (lib/alerts/status_cycle.luau); the formatter only returns them, so
-- neither call makes more than one or two native calls, which a busy
-- machine can each stall for hundreds of ms against the call's wall-time
-- cap. The segment stack loads in timer callbacks right after the window
-- entry, one group per tick, never with the entry (50 ms load budget) nor in
-- the formatter (4 ms budget): until it is loaded the formatter shows nothing
-- (docs/architecture.md).

local WatchesWindow = require("./watches_window")

local M = {}

M.COMMAND_ID = "alerts"
M.BLOCK = "tern-grafana.alerts"
-- lib/alerts/segment.luau ICON; a literal so the command needs no lib module.
M.ICON = "flame"

-- Minutes east of UTC here now (the IRM segment shows shift ends in local
-- time): the UTC wall fields read back as local time differ by the offset.
local function localOffsetMin(seconds: number): number
	local utc: any = os.date("!*t", seconds)
	utc.isdst = (os.date("*t", seconds) :: any).isdst
	return math.floor(os.difftime(seconds, os.time(utc)) / 60 + 0.5)
end

type Stack = {
	Cycle: any,
	Sources: any,
}

-- Nil until every group below is loaded.
local stack: Stack? = nil

-- Loading groups, one per timer tick; each stays far under the 50 ms budget.
local partial: { [string]: any } = {}
local GROUPS: { () -> () } = {
	function()
		partial.Segment = require("./lib/alerts/segment")
		partial.Summary = require("./lib/alerts/summary")
		partial.Toasts = require("./lib/alerts/toasts")
	end,
	function()
		partial.IrmSegment = require("./lib/irm/segment")
		partial.IrmSummary = require("./lib/irm/summary")
		partial.Cycle = require("./lib/alerts/status_cycle")
	end,
	function()
		local watches = WatchesWindow.load()
		partial.WatchSegment = watches.Segment
		partial.WatchPoll = watches.Poll
		partial.WatchToasts = watches.Toasts
		stack = { Cycle = partial.Cycle, Sources = partial }
	end,
}

-- The lib/alerts/status_cycle state; nil until the stack is loaded.
local cycle: any = nil

-- The alerts summary as the status cycle last read it from kv (nil before
-- the first read), for callers that must not call into Tern themselves
-- (Carly's 4 ms context provider).
function M.alertsSummary(): any
	return if cycle then cycle.raws.alerts else nil
end

function M.register(t: any)
	t.command({
		id = M.COMMAND_ID,
		title = "Grafana: Alerts",
		icon = M.ICON,
		group = "Tern Grafana",
		run = function(cx: any)
			cx:new_block(M.BLOCK, {})
		end,
	})

	t.chrome.status(function(_pane: any): { any }?
		return if cycle then cycle.segments else nil
	end)

	local function tick(cx: any)
		local s = stack :: Stack
		local ok, err = pcall(function()
			local Cycle = s.Cycle
			local _, key = Cycle.due(cycle, s.Sources)
			local okRaw, raw = pcall(t.kv.get, key)
			local seconds = os.time()
			local offset = if Cycle.needsOffset(cycle) then localOffsetMin(seconds) else nil
			local out = Cycle.advance(cycle, s.Sources, if okRaw then raw else nil, seconds * 1000, offset)
			if out.record_key then
				t.kv.set(out.record_key, out.record)
			end
			if cx then
				for _, toast in out.toasts do
					cx:toast(toast.level, toast.text, toast.sub)
				end
			end
			if out.changed then
				t.chrome.refresh()
			end
		end)
		if not ok then
			pcall(t.log.warn, "tern-grafana status segments failed", tostring(err))
		end
		t.timer(s.Cycle.delay(cycle), tick)
	end

	local function warm(i: number)
		t.timer(0, function(_cx: any)
			local ok, err = pcall(GROUPS[i] :: any)
			if not ok then
				pcall(t.log.warn, "tern-grafana status segments failed to load", tostring(err))
				return
			end
			if i < #GROUPS then
				warm(i + 1)
				return
			end
			cycle = (stack :: Stack).Cycle.new()
			t.timer(0, tick)
		end)
	end
	warm(1)
end

return M
