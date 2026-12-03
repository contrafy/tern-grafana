--!strict
-- The Zabbix datasource against what the dev stack recorded: every Zabbix API
-- request is answered from the capture of exactly that request
-- (scripts/fixtures/capture.sh capture_zabbix), so a request that differs
-- from the browser plugin's fails the spec that sent it.
--
-- A case is one Grafana and one Zabbix server: its fixtures are
-- grafana/<grafana>/zabbix<major><minor>_<name> (zabbix70_, zabbix80_), and
-- M.CASES lists every pair MANIFEST.tsv holds a recording of.
local Fixtures = require("./fixtures")
local Support = require("./support")
local Zabbix = require("../../plugin/lib/datasources/zabbix")
local ZabbixApi = require("../../plugin/lib/datasources/zabbix_api")
local json = require("./json")
local t = require("./test")
local expect = t.expect

local M = {}

local env = Support.env()
env.array = json.array
M.env = env
local mod: any = Zabbix

local API = ZabbixApi.path("zabbix")

export type Case = { grafana: string, zabbix: string, name: string }

-- "70" -> "7.0".
local function zabbixLabel(zabbix: string): string
	return string.sub(zabbix, 1, 1) .. "." .. string.sub(zabbix, 2)
end

local function case(grafana: string, zabbix: string): Case
	return { grafana = grafana, zabbix = zabbix, name = "Grafana " .. grafana .. ", Zabbix " .. zabbixLabel(zabbix) }
end

-- Every (Grafana, Zabbix) pair with a recorded apiinfo.version, Grafana then Zabbix ascending.
local CASES: { Case } = {}
for line in string.gmatch(Fixtures.read("MANIFEST.tsv"), "[^\n]+") do
	local grafana, zabbix = string.match(line, "^grafana/([^/]+)/zabbix(%d%d)_version%.json\t")
	if grafana and zabbix then
		table.insert(CASES, case(grafana, zabbix))
	end
end
table.sort(CASES, function(a: Case, b: Case): boolean
	if a.grafana ~= b.grafana then
		return a.grafana < b.grafana
	end
	return a.zabbix < b.zabbix
end)

-- The fixture path of a case's capture NAME (without extension).
local function fixture(c: Case, name: string): string
	return "grafana/" .. c.grafana .. "/zabbix" .. c.zabbix .. "_" .. name
end

-- JSON with sorted keys: equal requests compare equal whatever the key order.
local function canon(v: any): string
	if type(v) ~= "table" then
		return json.encode(v)
	end
	if getmetatable(v :: any) ~= nil or #v > 0 then
		local out = {}
		for i, x in v do
			out[i] = canon(x)
		end
		return "[" .. table.concat(out, ",") .. "]"
	end
	local keys: { string } = {}
	for k in v do
		table.insert(keys, k)
	end
	table.sort(keys)
	local out = {}
	for _, k in keys do
		table.insert(out, json.encode(k) .. ":" .. canon(v[k]))
	end
	return "{" .. table.concat(out, ",") .. "}"
end

-- The recorded Zabbix API exchanges of one case: request -> response path.
type Exchange = { path: string, status: number }
local recorded: { [string]: { [string]: Exchange } } = {}
local function exchanges(c: Case): { [string]: Exchange }
	local prefix = fixture(c, "")
	local cached = recorded[prefix]
	if cached then
		return cached
	end
	local out: { [string]: Exchange } = {}
	for line in string.gmatch(Fixtures.read("MANIFEST.tsv"), "[^\n]+") do
		local cols = string.split(line, "\t")
		local path, req = cols[1], cols[7]
		if string.find(path, prefix, 1, true) == 1 and cols[3] == API and req ~= nil and req ~= "-" then
			out[canon(json.decode(Fixtures.read(req)))] = { path = path, status = tonumber(cols[4]) :: number }
		end
	end
	recorded[prefix] = out
	return out
end

-- Dashboard tern-s4-zabbix as the case's Grafana answers it.
local function panel(c: Case, id: number): any
	local dashboard = json.decode(Fixtures.read("grafana/" .. c.grafana .. "/dashboard_tern_s4_zabbix.json")).dashboard
	for _, p in dashboard.panels do
		if p.id == id then
			return p
		end
	end
	error("no panel " .. id)
end

local DS = { uid = "zabbix", name = "Zabbix", type = Zabbix.types[1], is_default = false }

local function ctx(): any
	return {
		scope = {},
		from_ms = 1794250800000 - 6 * 3600000,
		to_ms = 1794250800000,
		interval_ms = 30000,
		max_points = 1000,
		now_ms = 1794250800000,
		datasources = { DS },
		ds = DS,
		grafana_major = 12,
	}
end

-- Runs the targets to their outcome against what case `c` recorded. `dsq`
-- is the name of the recorded /api/ds/query answer ("ds_query_1") or a
-- response for metrics targets; `over` answers chosen Zabbix API methods.
-- Returns the outcome and the methods called, round by round.
local function run(c: Case, targets: { any }, dsq: any?, over: { [string]: any }?): (any, { { string } })
	local rounds: { { string } } = {}
	local job, reqs, outcome = mod.step(mod.start(targets, ctx(), env), {}, env)
	while outcome == nil do
		assert(#rounds < 12, "too many rounds")
		assert(#reqs > 0, "a job without requests or outcome")
		local round: { string } = {}
		local answers: { [string]: any } = {}
		for _, r in reqs do
			local req = r.request
			if req.path == "/api/ds/query" then
				table.insert(round, "ds/query")
				answers[r.tag] = if type(dsq) == "string"
					then Support.response(fixture(c, dsq) .. ".json")
					else assert(dsq, "unexpected /api/ds/query")
			else
				expect(req.path).toBe(API)
				local body = json.decode(req.body)
				table.insert(round, body.method)
				local answer = over and over[body.method]
				if answer == nil then
					local ex = exchanges(c)[canon(body)]
					assert(ex, "not recorded on " .. c.name .. ": " .. req.body)
					answer = Support.response(ex.path, ex.status)
				end
				answers[r.tag] = answer
			end
		end
		table.insert(rounds, round)
		job, reqs, outcome = mod.step(job, answers, env)
	end
	return outcome, rounds
end

-- The event id the case's Zabbix gave the problem named `name` (event ids
-- depend on what the server did before; names come from the seed).
local function eventid(c: Case, name: string): string
	for _, p in json.decode(Fixtures.read(fixture(c, "problems_list_severities") .. ".json")).result do
		if p.name == name then
			return p.eventid
		end
	end
	error("no problem " .. name .. " on " .. c.name)
end

M.CASES = CASES
M.case = case
M.fixture = fixture
M.eventid = eventid
M.API = API
M.DS = DS
M.canon = canon
M.panel = panel
M.ctx = ctx
M.run = run

return M
