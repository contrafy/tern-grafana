--!strict
-- Window glue for threshold watches: the "Grafana: Watches" palette command,
-- which is also what clicking the watches status segment runs: it opens the
-- most urgent watch's query. The segments and the transition toasts are
-- alerts_window's (Tern keeps one status formatter per plugin;
-- lib/alerts/status_cycle.luau reads the kv summary watches_poll_host writes).
--
-- The watches stack loads through `load`, which alerts_window's warm-up
-- timer calls, or on the first command; never with the window entry (50 ms
-- load budget, docs/architecture.md).

local M = {}

M.COMMAND_ID = "watches"
M.QUERY_BLOCK = "tern-grafana.query"
-- lib/watches/segment.luau ICON; a literal so the command needs no lib module.
M.ICON = "eye"
export type Stack = { Poll: any, Segment: any, Toasts: any }

local stack: Stack? = nil

-- Loads the watches stack (once).
function M.load(): Stack
	if stack == nil then
		stack = {
			Poll = require("./lib/watches/poll"),
			Segment = require("./lib/watches/segment"),
			Toasts = require("./lib/watches/toasts"),
		}
	end
	return stack :: Stack
end

local function summary(t: any, s: Stack): any
	local ok, raw = pcall(t.kv.get, s.Poll.KEY)
	return if ok then raw else nil
end

local function open(t: any, cx: any)
	local s = M.load()
	local raw = summary(t, s)
	local entry = s.Segment.focus(raw)
	if entry == nil then
		local payload = s.Poll.read(raw)
		if payload == nil or #payload.watches == 0 then
			cx:toast("info", "No watches configured", "Add a `watches` list to the tern-grafana config")
		else
			cx:toast("info", string.format("All %d watches are ok", #payload.watches))
		end
		return
	end
	local Scheme = require("./lib/links/scheme")
	cx:new_block(M.QUERY_BLOCK, { Scheme.encode(s.Segment.link(entry) :: any) }, "beside")
end

function M.register(t: any)
	t.command({
		id = M.COMMAND_ID,
		title = "Grafana: Watches",
		icon = M.ICON,
		group = "Tern Grafana",
		run = function(cx: any)
			local ok, err = pcall(function()
				open(t, cx)
			end)
			if not ok then
				cx:toast("error", "Tern Grafana could not open the watch", tostring(err))
			end
		end,
	})
end

return M
