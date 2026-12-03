--!strict
-- The window's status segments must never cost a timer or the formatter its
-- budget: each tick reads one kv key (a busy machine stalls every native call
-- for hundreds of ms against the call's wall-time cap), yet every summary is
-- re-read every cycle, the segments go on showing every source together,
-- follow the clock between reads (a stopped poller must not look current),
-- refresh the chrome only when they change, and toasts stay announced once.
local Cycle = require("../../../plugin/lib/alerts/status_cycle")
local Fixtures = require("../../lib/fixtures")
local IrmSegment = require("../../../plugin/lib/irm/segment")
local IrmSummary = require("../../../plugin/lib/irm/summary")
local Normalize = require("../../../plugin/lib/alerts/normalize")
local Segment = require("../../../plugin/lib/alerts/segment")
local Summary = require("../../../plugin/lib/alerts/summary")
local Toasts = require("../../../plugin/lib/alerts/toasts")
local WatchPoll = require("../../../plugin/lib/watches/poll")
local WatchSegment = require("../../../plugin/lib/watches/segment")
local WatchToasts = require("../../../plugin/lib/watches/toasts")
local json = require("../../lib/json")
local t = require("../../lib/test")
local describe, it, expect = t.describe, t.it, t.expect

local NOW = 1791577860000

local S: Cycle.Sources = {
	Segment = Segment,
	Summary = Summary,
	Toasts = Toasts,
	IrmSegment = IrmSegment,
	IrmSummary = IrmSummary,
	WatchSegment = WatchSegment,
	WatchPoll = WatchPoll,
	WatchToasts = WatchToasts,
}

-- kv values as another VM wrote them.
local function stored(v: any): any
	return json.decode(json.encode(v))
end

local function alertsFiring(firing: number, at: number): any
	local s = Summary.empty(at)
	s.firing = firing
	s.worst = "critical"
	return stored(Summary.payload({ lab = s }, at, 60))
end

local function watchFiring(at: number): any
	return stored({
		v = 1,
		updated_ms = at,
		watches = {
			{
				name = "down",
				context = "lab",
				expr = 'up{job="down"}',
				op = "<",
				threshold = 1,
				severity = "warning",
				status = "firing",
				since_ms = at,
				eval_ms = at,
				interval_ms = 60000,
				def = "d1",
				series = 1,
				matching = 1,
				value = 0,
				no_data = false,
			},
		},
	})
end

local function irmGroups(at: number): any
	return stored({
		v = 1,
		updated_ms = at,
		poll_s = 60,
		contexts = { lab = { firing = 2, severities = {}, incidents_more = false } },
	})
end

-- One window tick as plugin/alerts_window.luau runs it, against `store` (kv).
local function tick(c: Cycle.Cycle, store: { [string]: any }, now: number): (string, Cycle.Outcome)
	local _, key = Cycle.due(c, S)
	local offset = if Cycle.needsOffset(c) then 0 else nil
	local out = Cycle.advance(c, S, store[key], now, offset)
	if out.record_key then
		store[out.record_key :: string] = stored(out.record)
	end
	return key, out
end

local function cycle(c: Cycle.Cycle, store: { [string]: any }, now: number): { Cycle.Outcome }
	local outs: { Cycle.Outcome } = {}
	for _ = 1, #Cycle.STEPS do
		local _, out = tick(c, store, now)
		table.insert(outs, out)
	end
	return outs
end

local function texts(c: Cycle.Cycle): { string }
	local out: { string } = {}
	local segments: { any } = c.segments or {}
	for _, s in segments do
		table.insert(out, s.text)
	end
	return out
end

describe("status cycle", function()
	it("reads one kv key per tick and every key once per cycle", function()
		local c = Cycle.new()
		local keys: { string } = {}
		for _ = 1, #Cycle.STEPS + 1 do
			local key = tick(c, {}, NOW)
			table.insert(keys, key)
		end
		expect(keys).toEqual({
			Summary.KEY,
			Toasts.KEY,
			IrmSummary.KEY,
			WatchPoll.KEY,
			WatchToasts.KEY,
			Summary.KEY,
		})
	end)

	it("shows alerts, watches and on-call segments together, in that order", function()
		local c = Cycle.new()
		local store = {
			[Summary.KEY] = alertsFiring(2, NOW),
			[WatchPoll.KEY] = watchFiring(NOW),
			[IrmSummary.KEY] = irmGroups(NOW),
		}
		cycle(c, store, NOW)
		expect(texts(c)).toEqual({ "2 firing", "watch down", "IRM: 2 alert groups" })
	end)

	it("shows nothing until a poller wrote a summary", function()
		local c = Cycle.new()
		cycle(c, {}, NOW)
		expect(c.segments).toBeNil()
	end)

	it("refreshes the chrome only when the segments change", function()
		local c = Cycle.new()
		local store = { [Summary.KEY] = alertsFiring(2, NOW) }
		local first = cycle(c, store, NOW)
		expect(first[1].changed).toBe(true)
		for _, out in cycle(c, store, NOW + 1000) do
			expect(out.changed).toBe(false)
		end
		store[Summary.KEY] = alertsFiring(3, NOW + 2000)
		local _, out = tick(c, store, NOW + 2000)
		expect(out.changed).toBe(true)
		expect(texts(c)).toEqual({ "3 firing" })
	end)

	it("marks a summary stale as time passes, without reading it again", function()
		local c = Cycle.new()
		local store = { [Summary.KEY] = alertsFiring(2, NOW) }
		cycle(c, store, NOW)
		tick(c, store, NOW)
		-- The next ticks read other keys; the poller stopped long ago.
		local later = NOW + 60 * 60 * 1000
		local _, out = tick(c, store, later)
		expect(out.changed).toBe(true)
		expect(texts(c)).toEqual({ "2 firing ?" })
		expect((c.segments :: any)[1].tone).toBe("muted")
	end)

	it("drops only the segment whose key could not be read", function()
		local c = Cycle.new()
		local store = { [Summary.KEY] = alertsFiring(2, NOW), [WatchPoll.KEY] = watchFiring(NOW) }
		cycle(c, store, NOW)
		store[Summary.KEY] = nil
		tick(c, store, NOW)
		expect(texts(c)).toEqual({ "watch down" })
	end)

	it("toasts newly firing alerts once, recording them first, from the summary read earlier", function()
		local env: any = { now_ms = NOW, decode = json.decode, encode = json.encode, null = json.null }
		local function alerts(path: string): { any }
			local parsed: any = Normalize.parseAlertmanager(env, Fixtures.read(path), "lab", "alertmanager")
			assert(parsed.ok, parsed.error)
			return parsed.items
		end
		local function payload(list: { any }, at: number): any
			return stored(Summary.payload({ lab = Summary.summarize(list, at) }, at, 60, { "critical" }))
		end
		local c = Cycle.new()
		local store = { [Summary.KEY] = payload(alerts("alertmanager/0.34.1/alerts_with_silenced.json"), NOW) }
		-- The first poll seeds the record without a toast.
		local seed = cycle(c, store, NOW)
		expect(seed[2].record_key).toBe(Toasts.KEY)
		expect(seed[2].toasts).toEqual({})
		store[Summary.KEY] = payload(alerts("alertmanager/0.34.1/alerts.json"), NOW + 60000)
		local outs = cycle(c, store, NOW + 61000)
		expect(outs[2].record_key).toBe(Toasts.KEY)
		expect(#outs[2].toasts).toBe(1)
		expect(outs[2].toasts[1].text).toBe("lab: 1 alert started firing")
		for i, out in outs do
			if i ~= 2 then
				expect(#out.toasts).toBe(0)
			end
		end
		-- A second window (or the next cycle) finds the poll announced.
		for _, out in cycle(Cycle.new(), store, NOW + 62000) do
			expect(#out.toasts).toBe(0)
		end
		for _, out in cycle(c, store, NOW + 63000) do
			expect(out.record_key).toBeNil()
		end
	end)

	it("shows the segments right after the window opens, then ticks once a second", function()
		local c = Cycle.new()
		local delays: { number } = {}
		for _ = 1, #Cycle.STEPS + 2 do
			tick(c, {}, NOW)
			table.insert(delays, Cycle.delay(c))
		end
		expect(delays).toEqual({ 0, 0, 0, 0, Cycle.TICK_MS, Cycle.TICK_MS, Cycle.TICK_MS })
	end)
end)

return nil
