--!strict
-- The table panel (public/app/plugins/panel/table/panelcfg.cue and the
-- grafana-ui TableNG cell renderers): columns are the transformed frame's
-- visible fields, cells go through the display processor, cellOptions pick
-- the cell renderer, sortBy orders rows, the footer reduces. Cell types are
-- checked on tern-cells (TestData CSV) against Grafana 13's own render of
-- the same panels.
local t = require("../../lib/test")
local S = require("./support")
local Frame = require("../../../plugin/lib/frame/types")
local Table = require("../../../plugin/lib/panels/table")
local Transform = require("../../../plugin/lib/panels/transform")
local TsGradient = require("../../../plugin/lib/render/ts_gradient")
local describe, it, expect = t.describe, t.it, t.expect

local env = S.env
local OPTS = { key = "t" }

-- Row order follows the series order of each prom_table capture: the `down`
-- target's row and a row of an up target.
local DOWN_ROW = { ["11.6.16"] = 3, ["12.4.12"] = 3, ["13.3.1"] = 1 }
local UP_ROW = { ["11.6.16"] = 1, ["12.4.12"] = 1, ["13.3.1"] = 2 }

local function build(panel: any, version: string): Table.Table
	return Table.build(panel, Transform.prepare(panel, S.frames(version, "prom_table"), env), env, OPTS)
end

local function heads(tbl: Table.Table): { string }
	local out: { string } = {}
	for _, c in tbl.columns do
		table.insert(out, c.head)
	end
	return out
end

local function column(tbl: Table.Table, head: string): { string }
	local idx = table.find(heads(tbl), head)
	assert(idx, "no column " .. head)
	local out: { string } = {}
	for _, row in tbl.rows do
		table.insert(out, row[idx].text)
	end
	return out
end

for _, version in S.VERSIONS do
	describe("table on tern-panels, Grafana " .. version, function()
		-- Panel 9 "Targets": `up` as a table, organize hides Time/__name__,
		-- renames Value to up; the up override maps 0/1 to DOWN/UP on a
		-- colored background.
		it("shows the organized columns with mapped, colored up cells", function()
			local tbl = build(S.panel(version, 9), version)
			expect(heads(tbl)).toEqual({ "instance", "job", "env", "up" })
			expect(#tbl.rows).toBe(6)
			local ups = { "UP", "UP", "UP", "UP", "UP", "UP" }
			ups[DOWN_ROW[version]] = "DOWN"
			expect(column(tbl, "up")).toEqual(ups)
			expect(column(tbl, "job")[DOWN_ROW[version]]).toBe("down")
			local down = tbl.rows[DOWN_ROW[version]][4]
			expect(down.kind).toBe("color-background")
			expect(down.tone).toBe("error")
			expect(tbl.rows[UP_ROW[version]][4].tone).toBe("success")
			expect(tbl.rows[UP_ROW[version]][1].kind).toBe("auto")
			expect(tbl.columns[4].numeric).toBe(true)
			expect(tbl.columns[1].numeric).toBe(false)
		end)

		-- color-background without a mode is Grafana's gradient fill.
		it("renders a grid with filled background cells", function()
			local panel = S.panel(version, 9)
			local node = Table.view(panel, Transform.prepare(panel, S.frames(version, "prom_table"), env), env, OPTS)
			local tinted = S.findAll(node, function(n)
				return n.p and n.p.class == "tgp-cbg tgp-error tgp-cbg-grad"
			end)
			expect(#tinted).toBe(1)
			expect(S.text(tinted[1])).toBe("DOWN")
		end)

		it("sorts rows by options.sortBy", function()
			local panel = S.clone(S.panel(version, 9))
			panel.options.sortBy = { { displayName = "instance", desc = true } }
			local tbl = build(panel, version)
			expect(column(tbl, "instance")[1]).toBe("tempo:3200")
			expect(column(tbl, "instance")[6]).toBe("alertmanager:9093")
		end)

		it("adds a footer row reduced by options.footer", function()
			local panel = S.clone(S.panel(version, 9))
			panel.options.footer.show = true
			local tbl = build(panel, version)
			assert(tbl.footer, "footer")
			expect(tbl.footer).toEqual({ "", "", "", "5" })
		end)

		it("hides columns with custom.hidden and draws gauge and color-text cells", function()
			local panel = S.clone(S.panel(version, 9))
			table.insert(panel.fieldConfig.overrides, {
				matcher = { id = "byName", options = "env" },
				properties = { { id = "custom.hidden", value = true } },
			})
			panel.fieldConfig.overrides[1].properties[1].value = { type = "gauge", mode = "lcd" }
			local tbl = build(panel, version)
			expect(heads(tbl)).toEqual({ "instance", "job", "up" })
			local cell = tbl.rows[1][3]
			expect(cell.kind).toBe("gauge")
			expect(cell.gauge_mode).toBe("lcd")
			local node = Table.view(panel, Transform.prepare(panel, S.frames(version, "prom_table"), env), env, OPTS)
			local meters = S.findAll(node, function(n)
				return n.k == "meter"
			end)
			expect(#meters).toBe(6)
			expect(meters[1].p.style).toBe("blocks")
			-- LCD cells light up in their threshold band's color.
			expect(type(meters[1].p.parts)).toBe("table")
			panel.fieldConfig.overrides[1].properties[1].value = { type = "color-text" }
			local text = Table.view(panel, Transform.prepare(panel, S.frames(version, "prom_table"), env), env, OPTS)
			local up = S.find(text, function(n)
				return n.k == "text" and n.p.spans[1].t == "DOWN"
			end)
			expect(up.p.spans[1].s).toBe("error")
		end)

		-- Without format=table each series is its own frame; Grafana's
		-- TablePanel shows one (options.frameIndex, else the first) with a
		-- frame Select under it naming every frame.
		it("shows one frame with a selector naming every frame", function()
			local panel = S.clone(S.panel(version, 9))
			panel.targets[1].format = "time_series"
			panel.transformations = {}
			local frames = Transform.prepare(panel, S.frames(version, "prom_table"), env)
			local tbl = Table.build(panel, frames, env, OPTS)
			expect(tbl.frame).toBe(1)
			expect(#(tbl.frame_names :: { string })).toBe(6)
			expect(#tbl.rows).toBe(1)
			panel.options.frameIndex = 2
			expect(Table.build(panel, frames, env, OPTS).frame).toBe(3)
			local picked = S.clone(OPTS)
			picked.frame = 5
			expect(Table.build(panel, frames, env, picked).frame).toBe(5)
			local node = Table.view(panel, frames, env, picked)
			local next = S.find(node, function(n)
				return n.p ~= nil and n.p.key == "fnext"
			end)
			expect(next.p.actions.click).toBe("tframe=6:" .. OPTS.key)
			local cur = S.find(node, function(n)
				return n.p ~= nil and n.p.key == "cur"
			end)
			expect(cur.p.text).toBe((tbl.frame_names :: { string })[5])
			expect(S.find(node, function(n)
				return n.p ~= nil and n.p.key == "more"
			end)).toBe(nil)
		end)
	end)
end

local function cellsPanel(version: string, id: number): any
	for _, p in S.decode("grafana/" .. version .. "/dashboard_tern_cells.json").dashboard.panels do
		if p.id == id then
			return p
		end
	end
	error("no panel " .. id)
end

local function cells(version: string, id: number): (any, { any })
	local panel = cellsPanel(version, id)
	return panel, Transform.prepare(panel, S.frames(version, "cells_" .. id), env)
end

local function col(tbl: Table.Table, head: string): number
	local idx = table.find(heads(tbl), head)
	assert(idx, "no column " .. head)
	return idx
end

-- A gradient cell's runs as "from>to@width%".
local function runs(segments: any): { string }
	local out: { string } = {}
	for _, s in segments do
		table.insert(out, string.format("%s>%s@%d", s.from, s.to, math.floor(s.width * 100 + 0.5)))
	end
	return out
end

local function stop(color: string): string
	return TsGradient.stopClass(color, nil)
end

-- The gauge cells of a view (their wrappers), row by row.
local function gaugeCells(node: any): { any }
	return S.findAll(node, function(n)
		return n.p and n.p.class == "tgp-gc"
	end)
end

for _, version in S.VERSIONS do
	describe("table cells on tern-cells, Grafana " .. version, function()
		-- Panel 1 reproduces the battery tables of the user's dashboards:
		-- Charge (percentunit, 0..1, gradient gauge with red/orange/green
		-- thresholds) and Load (basic gauge) by override, Health and AC lost
		-- color-background by mapping. Grafana draws a bar and the value
		-- after it; Tern drew "..." because the meter had no width and the
		-- value hid in its label.
		it("draws gauge cells as a bar with the value after it", function()
			local panel, frames = cells(version, 1)
			local tbl = Table.build(panel, frames, env, OPTS)
			local charge = col(tbl, "Charge")
			expect(column(tbl, "Charge")).toEqual({ "100%", "83%", "52%", "21%", "5%" })
			local c = tbl.rows[2][charge]
			expect(c.kind).toBe("gauge")
			expect(c.gauge_mode).toBe("gradient")
			expect(c.value_mode).toBe("text")
			-- getBarGradient up to 83% of 0..1: red until halfway to the
			-- orange step (0.15 of the bar), fading into orange by halfway to
			-- the green step (0.5), then into green at the bar's end; offsets
			-- are of the full bar, the runs of the filled 83%.
			local red, orange, green = stop("red"), stop("orange"), stop("green")
			expect(runs(c.segments)).toEqual({
				red .. ">" .. red .. "@18",
				red .. ">" .. orange .. "@42",
				orange .. ">" .. green .. "@40",
			})
			-- 21% has not reached the orange step: plain red.
			expect(runs(tbl.rows[4][charge].segments)).toEqual({ red .. ">" .. red .. "@100" })
			local load = tbl.rows[1][col(tbl, "Load")]
			expect(load.gauge_mode).toBe("basic")
			expect(load.parts).toBeNil()
			expect(load.tone).toBe("success")
			local node = Table.view(panel, frames, env, OPTS)
			local gauges = gaugeCells(node)
			expect(#gauges).toBe(10)
			local bar = gauges[1].c[1]
			expect(bar.p.class).toBe("tgp-gbar")
			expect(bar.c[1].p.class).toBe("tgp-gfill tgp-w-100")
			local meter = gauges[2].c[1]
			expect(meter.k).toBe("meter")
			expect(meter.p.label).toBeNil()
			-- valueDisplayMode text: the value in the plain text color.
			local value = gauges[1].c[2]
			expect(value.p.class).toBe("tgp-gc-v tgp-gw-10")
			expect(value.c[1].p.spans[1]).toEqual({ t = "100%" })
		end)

		-- getAlignmentFactor: every value box of a gauge column is as wide as
		-- the column's longest value as the cell font draws it ("100%" is
		-- 36.4 px and "58.0%" 42.0 px in Geist 14 px tracked 0.3 px: 10 and
		-- 11 steps of 4 px), and the column's cells claim that room plus the
		-- bar's minimum, so a narrow pane squeezes the text columns instead of
		-- cutting the value to "10".
		it("reserves the column's longest value in gauge cells", function()
			local panel, frames = cells(version, 1)
			local tbl = Table.build(panel, frames, env, OPTS)
			expect(tbl.columns[col(tbl, "Charge")].value_width).toBe(10)
			expect(tbl.columns[col(tbl, "Load")].value_width).toBe(11)
			expect(tbl.columns[col(tbl, "Device")].value_width).toBeNil()
			local node = Table.view(panel, frames, env, OPTS)
			local load = S.findAll(node, function(n)
				return n.p and n.p.class == "tgp-gc-v tgp-gw-11"
			end)
			expect(#load).toBe(5)
		end)

		-- Panel 4 is the user's MDU table: the gauge column sits between
		-- long text columns.
		it("reserves the value between long text columns", function()
			local panel, frames = cells(version, 4)
			local tbl = Table.build(panel, frames, env, OPTS)
			expect(heads(tbl)).toEqual({ "device_id", "Device", "Site", "Charge", "Device 2", "AC lost" })
			local charge = tbl.columns[col(tbl, "Charge")]
			expect(charge.value_width).toBe(10)
			expect(column(tbl, "Charge")).toEqual({ "100%", "83%", "52%", "21%", "5%" })
		end)

		it("fills color-background cells by mode", function()
			local panel, frames = cells(version, 1)
			local tbl = Table.build(panel, frames, env, OPTS)
			local health = tbl.rows[4][col(tbl, "Health")]
			expect(health.text).toBe("Bad")
			expect(health.bg_tone).toBe("error")
			expect(health.bg_mode).toBe("gradient")
			local ac = tbl.rows[3][col(tbl, "AC lost")]
			expect(ac.text).toBe("LOST")
			expect(ac.bg_mode).toBe("basic")
			local node = Table.view(panel, frames, env, OPTS)
			local solid = S.findAll(node, function(n)
				return n.p and n.p.class == "tgp-cbg tgp-error"
			end)
			expect(#solid).toBe(2)
		end)

		-- Panel 2: gauge defaults with valueDisplayMode color, overrides for
		-- lcd/text, hidden and a continuous-GrYlRd MTTR, no max (the range
		-- spans every number field, so 92 groups is a sliver of 5400).
		it("follows valueDisplayMode and the field range", function()
			local panel, frames = cells(version, 2)
			local tbl = Table.build(panel, frames, env, OPTS)
			local groups = tbl.rows[1][col(tbl, "Groups")]
			expect(groups.value_mode).toBe("color")
			expect(groups.tone).toBe("error")
			expect(math.abs(groups.percent - 92 / 5400) < 1e-12).toBe(true)
			expect(tbl.rows[1][col(tbl, "LCD")].gauge_mode).toBe("lcd")
			local mttr = tbl.rows[1][col(tbl, "MTTR")]
			expect(mttr.text).toBe("2 hours")
			-- continuous-GrYlRd spans the whole bar: the runs end at the
			-- scheme's color at the value.
			local mttrRuns = mttr.segments :: { any }
			expect(mttrRuns[1].from).toBe(stop(TsGradient.schemeColor("continuous-GrYlRd", 0) :: string))
			expect(mttrRuns[#mttrRuns].to).toBe(
				stop(TsGradient.schemeColor("continuous-GrYlRd", math.clamp(mttr.percent, 0, 1)) :: string)
			)
			local node = Table.view(panel, frames, env, OPTS)
			local gauges = gaugeCells(node)
			-- Four gauge columns, four rows; hidden draws no value.
			expect(#gauges).toBe(16)
			local first = gauges[1]
			expect(first.c[2].c[1].p.spans[1]).toEqual({ t = "92", s = "error" })
			expect(gauges[2].c[1].p.style).toBe("blocks")
			expect(gauges[3].c[2]).toBeNil()
			-- valueDisplayMode hidden reserves no value room.
			expect(tbl.columns[col(tbl, "Hidden")].value_width).toBe(0)
			expect(tbl.columns[col(tbl, "MTTR")].value_width).toBe(14)
		end)

		-- Panel 3: pill tags, markdown notes, a json-view payload, color-text
		-- errors and Load as color-background with applyToRow.
		it("draws pill, markdown and json-view cells", function()
			local panel, frames = cells(version, 3)
			local tbl = Table.build(panel, frames, env, OPTS)
			local tags = tbl.rows[1][col(tbl, "Tags")]
			expect(tags.kind).toBe("pill")
			-- getColorByStringHash over classicColors, as Grafana colored
			-- them: prod #F29191, eu #1F78C1, web #052B51.
			expect(tags.pills).toEqual({
				{ text = "prod", class = "tgp-pill-20" },
				{ text = "eu", class = "tgp-pill-5" },
				{ text = "web", class = "tgp-pill-45" },
			})
			expect(tbl.rows[3][col(tbl, "Tags")].pills).toEqual({ { text = "dev", class = "tgp-pill-26" } })
			expect(column(tbl, "Payload")).toEqual({ '{ "v": 1 }', "[ 1, 2 ]", "{}" })
			local node = Table.view(panel, frames, env, OPTS)
			local md = S.find(node, function(n)
				return n.k == "md"
			end)
			expect(md.p.text).toBe("**hot** path")
		end)

		-- applyToRow fills every cell of the row in Load's color except
		-- pills (Grafana's PillCell keeps its own background); color-text
		-- keeps its own text color on it.
		it("fills rows by an applyToRow column", function()
			local panel, frames = cells(version, 3)
			local tbl = Table.build(panel, frames, env, OPTS)
			local row = tbl.rows[2]
			for _, head in { "Service", "Notes", "Payload", "Errors", "Usage" } do
				expect(row[col(tbl, head)].bg_tone).toBe("error")
				expect(row[col(tbl, head)].bg_mode).toBe("gradient")
			end
			expect(row[col(tbl, "Tags")].bg_tone).toBeNil()
			expect(tbl.rows[1][col(tbl, "Service")].bg_tone).toBe("success")
			local node = Table.view(panel, frames, env, OPTS)
			local errors = S.find(node, function(n)
				return n.k == "text" and n.p.spans[1].t == "91"
			end)
			expect(errors.p.spans[1].s).toBe("error")
		end)

		-- Panels 5 and 6: filterByValue leaves the frame its fields and no
		-- rows. Grafana 13 keeps the header and centers its
		-- EmptyTablePlaceholder under it, the field defaults' noValue when
		-- set; Tern said "No data" with no header, which reads as a broken
		-- query. Without any frame it is still PanelDataErrorView.
		it("keeps the header over 'No rows' when a filter leaves no rows", function()
			for id, text in { [5] = "No rows", [6] = "No label over 100" } do
				local panel, frames = cells(version, id)
				expect(#frames[1].fields).toBe(2)
				local node = Table.view(panel, frames, env, OPTS)
				local headers = S.findAll(node, function(n)
					return n.p and type(n.p.class) == "string" and string.find(n.p.class, "^tg%-h") ~= nil
				end)
				expect(#headers).toBe(2)
				expect(headers[1].p.text).toBe("Label")
				local empty = S.find(node, function(n)
					return n.p and n.p.key == "empty"
				end)
				expect(empty.p.text).toBe(text)
			end
			expect(S.text(Table.view(cellsPanel(version, 5), {}, env, OPTS))).toBe("No data")
		end)
	end)
end

describe("table cell options", function()
	local function panelWith(defaults: any, overrides: any?): any
		return {
			type = "table",
			fieldConfig = { defaults = { custom = defaults }, overrides = overrides or {} },
		}
	end

	-- Cell types whose text fallback would misrepresent the cell ladder
	-- with their name, from defaults, overrides or a legacy displayMode.
	it("ladders the cell types it does not draw", function()
		for _, kind in { "sparkline", "image", "data-links", "actions", "custom" } do
			expect(Table.unsupported(panelWith({ cellOptions = { type = kind } }), env)).toBe(
				"table cell type " .. kind .. " is not supported"
			)
		end
		local override = panelWith({}, {
			{
				matcher = { id = "byName", options = "url" },
				properties = { { id = "custom.displayMode", value = "image" } },
			},
		})
		expect(Table.unsupported(override, env)).toBe("table cell type image is not supported")
		for _, kind in { "auto", "color-text", "color-background", "gauge", "pill", "markdown", "json-view" } do
			expect(Table.unsupported(panelWith({ cellOptions = { type = kind } }), env)).toBeNil()
		end
	end)

	-- getCellOptions: a legacy displayMode wins and migrates; pill and
	-- markdown only draw string fields.
	it("migrates legacy display modes and falls back like getCellRenderer", function()
		local panel, frames = cells(S.VERSIONS[#S.VERSIONS], 1)
		panel = S.clone(panel)
		panel.fieldConfig.defaults.custom.displayMode = "lcd-gauge"
		local tbl = Table.build(panel, frames, env, OPTS)
		expect(tbl.rows[1][col(tbl, "Device")].kind).toBe("gauge")
		expect(tbl.rows[1][col(tbl, "Charge")].gauge_mode).toBe("lcd")
		panel.fieldConfig.defaults.custom.displayMode = "color-background-solid"
		tbl = Table.build(panel, frames, env, OPTS)
		expect(tbl.rows[1][col(tbl, "Device")].bg_mode).toBe("basic")
		panel.fieldConfig.defaults.custom.displayMode = nil
		panel.fieldConfig.defaults.custom.cellOptions = { type = "pill" }
		tbl = Table.build(panel, frames, env, OPTS)
		expect(tbl.rows[1][col(tbl, "Device")].kind).toBe("pill")
		expect(tbl.rows[1][col(tbl, "Remaining")].kind).toBe("auto")
	end)

	-- tern-legacy panel 4: the Up column (colorMode cell, base red) has no
	-- value on the scrape_duration rows; Grafana still fills the whole cell
	-- with the base color instead of a padding-high strip.
	it("fills an empty color-background cell to the row's height", function()
		local panel = S.json([[{"type": "table", "fieldConfig": {"defaults": {
			"custom": {"cellOptions": {"type": "color-background", "mode": "basic"}},
			"thresholds": {"mode": "absolute", "steps": [{"color": "red", "value": null}, {"color": "green", "value": 1}]}
		}, "overrides": []}}]])
		local frames = {
			{
				refId = "A",
				fields = { Frame.field("up", "number", { 1, Frame.NULL }) },
			},
		}
		local tbl = Table.build(panel, frames, env, OPTS)
		expect(tbl.rows[2][1].text).toBe("")
		expect(tbl.rows[2][1].bg_tone).toBe("error")
		local fills = S.findAll(Table.view(panel, frames, env, OPTS), function(n)
			return n.p and n.p.class == "tgp-cbg tgp-error"
		end)
		expect(#fills).toBe(1)
		expect(S.text(fills[1])).toBe("\194\160")
	end)

	-- TableNG sizes columns by the server's table.autoColumnWidths flag
	-- (useColWidths). On (Grafana Cloud), computeContentAwareColWidths: every
	-- auto column starts at its content width (tgp-aw-N) and takes a share of
	-- any leftover width (tgp-g-N), a table wider than the panel scrolls
	-- (panels.css tgp-fit: flex rows); the incident list (custom.width 300
	-- Title, 170 dates, dev dashboard tern-v08-pietable panel 2) squeezed its
	-- auto columns to 'Resol...' and 'Criti...' instead, and its gauge columns
	-- took 228px where Grafana gives the graphical default (150px) or the
	-- header ("Time to discovery" and its sort icon: 179px). custom.minWidth
	-- floors a column (Labels: 300). Off (Grafana's default),
	-- computeColWidths: the auto columns share the width at least 150px or
	-- custom.minWidth each (tgp-even).
	describe("column widths", function()
		local panels: { [number]: any } = {}
		for _, p in S.decode("grafana/13.3.1/dashboard_tern_v08_pietable.json").dashboard.panels do
			panels[p.id] = p
		end
		local function view(id: number, aware: boolean): any
			local frames = Transform.prepare(panels[id], S.frames("13.3.1", "v08_pietable_" .. id), env)
			local opts = table.clone(OPTS)
			opts.features = { ["table.autoColumnWidths"] = aware }
			return Table.view(panels[id], frames, env, opts)
		end
		local function wrapper(node: any): string
			return S.find(node, function(n)
				return n.p and type(n.p.class) == "string" and string.find(n.p.class, "tgp-table", 1, true) ~= nil
			end).p.class
		end
		local function headClass(node: any, text: string): string
			return S.find(node, function(n)
				return n.p and n.p.text == text
			end).p.class
		end

		it("sizes columns to content with a share of the leftover width with the flag on", function()
			local list = view(2, true)
			expect(wrapper(list)).toBe("tgp-table tgp-fit")
			expect(headClass(list, "Title")).toBe("tg-h tgp-cw-30 tgp-wfix")
			expect(headClass(list, "Start date")).toBe("tg-h tgp-cw-17 tgp-wfix")
			-- growthWeight x sqrt(width) in tenths: a string column 1 x
			-- sqrt(103), a number column 0.35 x sqrt(179).
			expect(headClass(list, "Status")).toBe("tg-h tgp-aw-104 tgp-g-101")
			expect(headClass(list, "Time to discovery")).toBe("tg-h tgp-aw-180 tgp-g-47")
			expect(headClass(list, "Labels")).toBe("tg-h tgp-aw-300 tgp-g-173")
		end)

		-- Grafana 13's render of tern-cells' Battery status at 1438px (1421px
		-- of columns): Device 280, Site 326, Charge 206, Load 206, Remaining
		-- 155, Health 121, AC lost 128. Tern grew every column by the same
		-- amount (Charge and Load 227, Health 160); flexbox hands each column
		-- leftover x grow / total grows, which from these classes lands
		-- within 3px of Grafana's.
		it("shares the leftover width as Grafana does", function()
			local panel, frames = cells("13.3.1", 1)
			local opts = table.clone(OPTS)
			opts.features = { ["table.autoColumnWidths"] = true }
			local node = Table.view(panel, frames, env, opts)
			local want = { 280, 326, 206, 206, 155, 121, 128 }
			local base, grow = {}, {}
			for i, head in { "Device", "Site", "Charge", "Load", "Remaining", "Health", "AC lost" } do
				local class = headClass(node, head)
				base[i] = tonumber(string.match(class, "tgp%-aw%-(%d+)")) :: number
				grow[i] = tonumber(string.match(class, "tgp%-g%-(%d+)")) :: number
			end
			local used, shares = 0, 0
			for i in want do
				used += base[i]
				shares += grow[i]
			end
			for i, w in want do
				local got = base[i] + (1421 - used) * grow[i] / shares
				expect(math.abs(got - w) <= 3).toBe(true)
			end
		end)

		-- Grafana 13's render of public dashboard 11074's Server Resource
		-- Overview (dev stack, 1248px): a column is its longest value's
		-- length times Inter's average advance, plus chrome and slack for
		-- strings and times, or its header with the sort icon. Measured
		-- columns: Time 159, domainname 123, env 60, job 57, machine 94,
		-- Hostname 108, release 138, sysname 97. Sized to the real text
		-- instead, Tern fit the whole version column Grafana cuts.
		it("estimates content widths as TableNG does", function()
			local function width(head: string, value: string, fieldType: string): number
				local content = Table.cellWidth("auto", fieldType, { value }) :: number
				return math.max(content, Table.headerWidth(head, {}, false), Table.MIN_WIDTH)
			end
			local function near(got: number, want: number)
				expect(math.abs(got - want) <= 2).toBe(true)
			end
			near(width("Time", "2026-12-03 04:18:36", "time"), 159)
			near(width("domainname", "(none)", "string"), 123)
			near(width("env", "dev", "string"), 60)
			near(width("job", "node", "string"), 57)
			near(width("machine", "aarch64", "string"), 94)
			near(width("Hostname", "4a88fb7fd26c", "string"), 108)
			near(width("release", "6.12.76-linuxkit", "string"), 138)
			near(width("sysname", "Linux", "string"), 97)
		end)

		it("samples at most `size` rows, first and last included", function()
			expect(Table.sampleIndices(5, 20)).toEqual({ 1, 2, 3, 4, 5 })
			expect(Table.sampleIndices(9, 3)).toEqual({ 1, 5, 9 })
			expect(Table.sampleIndices(1, 20)).toEqual({ 1 })
		end)

		it("shares the width with a 150px floor per auto column with the flag off", function()
			local list = view(2, false)
			expect(wrapper(list)).toBe("tgp-table tgp-even")
			expect(headClass(list, "Title")).toBe("tg-h tgp-cw-30 tgp-wfix")
			expect(headClass(list, "Status")).toBe("tg-h tgp-cmin-15")
			expect(headClass(list, "Time to discovery")).toBe("tg-h tgp-cmin-15")
			expect(headClass(list, "Labels")).toBe("tg-h tgp-cmin-30")
			expect(wrapper(view(3, false))).toBe("tgp-table tgp-even")
		end)
	end)
end)

return nil
