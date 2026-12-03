--!strict
-- Boxes the plugin sizes itself (gauge values in table cells, SVG text) must
-- hold the text as Tern draws it in Geist, a proportional face: counting
-- characters either cuts wide text or wastes room beside narrow text.
local t = require("../../lib/test")
local Geist = require("../../../plugin/lib/render/geist")
local Table = require("../../../plugin/lib/panels/table")
local describe, it, expect = t.describe, t.it, t.expect

local function near(a: number, b: number)
	expect(math.abs(a - b) < 1e-9).toBe(true)
end

describe("Geist", function()
	-- Advances from GeistVariable's hmtx: "1" .384, "0" .663, "%" .802 at
	-- wght 400; "1" .406, "0" .673 at 500.
	it("measures each weight with its own advances", function()
		near(Geist.em("100%", Geist.REGULAR), 0.384 + 0.663 + 0.663 + 0.802)
		near(Geist.em("10", Geist.MEDIUM), 0.406 + 0.673)
		expect(Geist.em("Hostname", Geist.MEDIUM) > Geist.em("Hostname", Geist.REGULAR)).toBe(true)
	end)

	it("counts characters outside ASCII as a full em, never less", function()
		near(Geist.em("µs", Geist.REGULAR), 1 + 0.52)
		near(Geist.em("\255\254", Geist.REGULAR), 2)
	end)

	-- letter-spacing follows every character, so a multi-byte one adds it once.
	it("adds tracking per character", function()
		near(Geist.px("ab", Geist.REGULAR, 14, 0.3), (0.551 + 0.595) * 14 + 0.6)
		near(Geist.px("é", Geist.REGULAR, 14, 0.3), 14 + 0.3)
	end)
end)

describe("table cell text width", function()
	-- The monospace cells counted "1111" and "0000" alike; Geist draws "1"
	-- at 58% of "0"'s width.
	it("tells narrow digits from wide ones", function()
		expect(Table.textWidth("0000") - Table.textWidth("1111") > 14).toBe(true)
	end)
end)

return nil
