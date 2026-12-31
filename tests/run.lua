-- Offline tests for Industry Worker Bus. Run from anywhere:
--   luajit tests/run.lua
-- The game is a fake: a small world of tables read through the reader
-- pick.lua asks (fakeReader), a fake builder (fakeBuilder) and, for the
-- files that call api directly (game_build.lineFor, the CSS, the remote
-- probe's commands), a stub api with only what they touch.

local root = (arg and arg[0] or "tests/run.lua"):match("^(.*)/tests/[^/]*$") or "."

-- The game's GUI Lua ("Lua 5.2", measured 2026-12-08) gives the
-- whole table from table.unpack(t, i, j), i and j ignored, and has no global
-- unpack. luajit's unpack is right, so a ranged unpack in the mod passed here
-- and failed in the game. With --tf3-unpack the whole run is made under that
-- game's table.unpack; the plain run starts that run too (at the end).
local realUnpack = table.unpack or unpack
local TF3_UNPACK = arg and arg[1] == "--tf3-unpack"
if TF3_UNPACK then
	table.unpack = function(t) return realUnpack(t, 1, #t) end
	unpack = nil
	print("(run with the game's table.unpack: i and j ignored, no global unpack)")
end

local loaders = package.loaders or package.searchers
table.insert(loaders, 2, function(name)
	local rel = name:match("^hummer_industry_worker_bus::/(.*)$")
	if rel then return assert(loadfile(root .. "/content/" .. rel)) end
end)

local failures, passes = 0, 0
local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		passes = passes + 1
		print("PASS " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. "\n     " .. tostring(err))
	end
end
local function eq(a, b, msg)
	if a ~= b then error((msg or "values differ") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2) end
end
local function truthy(v, msg)
	if not v then error(msg or "expected a true value", 2) end
end

local P = "hummer_industry_worker_bus::/gui/industry_worker_bus/"
local pick = require(P .. "pick.lua")
local session = require(P .. "session.lua")
local store = require(P .. "store.lua")
local text = require(P .. "text.lua")
local consist = require(P .. "consist.lua")

------------------------------------------------------------------------
-- the fake world
------------------------------------------------------------------------

local RES = 0 -- LandUseType.RESIDENTIAL in the fake enum (a value, not a number to rely on)

-- A world: one industry 100 (construction 101, its station 110 in group
-- 120 that buses stop at, 20 workplaces) at (0, 0), one town 1. Stops are
-- added with stop(); lines with line().
local function newWorld()
	local W = {
		industries = { [100] = { con = 101, x = 0, y = 0 } },
		-- subs: the construction's subconstructions (the industry and its
		-- station, as base's ConstructionWindow makes its tabs of)
		cons = { [101] = { stations = { 110 }, subs = { 100, 110 } } },
		-- station -> its construction (getConstructionEntityForStation); a
		-- town's street stop has none
		stationCon = { [110] = 101 },
		stationGroup = { [110] = 120 },
		groups = { [120] = { stations = { 110 }, bus = true, terms = { { { passengers = true, modes = { [3] = true, [4] = true } } } },
			x = 0, y = 0, z = 0, name = "Clay pit stop" } },
		pcs = { [100] = { type = 2, capacity = 20 } },
		towns = { 1 },
		townStations = { [1] = {} },
		catch = {},
		res = {},
		lines = {},
		player = {},
		buses = {},
		busModels = {},
		modelNames = {},
		noroad = {},
		unknownPath = {},
		-- a stop's way to the industry's stop (road) and from it (roadBack), in
		-- m: the straight distance between the two when not given. unread:
		-- "there", "back" or "both", the ways whose length is not read; noback,
		-- unknownBack: as noroad and unknownPath, from the industry only
		road = {},
		roadBack = {},
		unread = {},
		-- nothere: as noroad, to the industry only
		noback = {},
		nothere = {},
		unknownBack = {},
		-- the search from the industry's stop to many stops at once: anyUnread,
		-- its answer is not read (a number: from the search after that many
		-- on); first(stops) picks the one it ends at (nil:
		-- the shortest way back)
		anyUnread = false,
		first = nil,
		canFindPath = true,
		ages = {},
		-- the depot the game answers with (nil: none), and every depot that
		-- stands: where (nil x: not read), its construction, their names
		depot = 900,
		depots = { [900] = { x = 0, y = 100, con = 901 } },
		names = {},
		residentialEnum = RES,
		paths = 0,
		anyPaths = 0,
	}
	return W
end

local nextId = 1000
-- A town stop: group g at distance d along x from the industry, with homes
-- of n residents in its reach (homes = {n, ...}). opts: street (default
-- true), rail, cargoOnly, bus (default true), town (default 1).
local function stop(W, d, homes, opts)
	opts = opts or {}
	nextId = nextId + 10
	local st, g = nextId, nextId + 1
	W.stationGroup[st] = g
	W.groups[g] = { stations = { st }, bus = opts.bus ~= false, x = d, y = 0, z = 5, name = opts.name or ("Stop " .. g),
		kind = { street = opts.street ~= false, rail = opts.rail == true, cargoOnly = opts.cargoOnly == true },
		terms = { { { passengers = true, modes = { [3] = true } } } } }
	local town = opts.town or 1
	table.insert(W.townStations[town], st)
	W.catch[st] = {}
	for _, n in ipairs(homes or {}) do
		nextId = nextId + 1
		local home = nextId
		W.pcs[home] = { type = opts.homeType or RES, capacity = n }
		W.res[home] = n
		table.insert(W.catch[st], home)
	end
	return g, st
end

-- A line of the player (unless opts.foreign) stopping at the groups, with
-- vehicles { {models = {...}, purchase, first} }.
local function line(W, id, groups, vehicles, opts)
	opts = opts or {}
	local vs = {}
	for _, v in ipairs(vehicles or {}) do
		nextId = nextId + 1
		vs[#vs + 1] = { entity = v.entity or nextId, models = v.models, purchase = v.purchase, first = v.first or v.purchase }
	end
	W.lines[id] = { groups = groups, vehicles = vs, name = opts.name or ("Line " .. id) }
	if not opts.foreign then W.player[#W.player + 1] = id end
	return vs
end

local function contains(list, x)
	for _, y in ipairs(list or {}) do
		if y == x then return true end
	end
	return false
end

local function fakeReader(W)
	local R = {}
	function R.constructionOf(ind) return W.industries[ind] and W.industries[ind].con or nil end
	function R.constructionStations(con) return W.cons[con] and W.cons[con].stations or {} end
	function R.stationGroup(st) return W.stationGroup[st] end
	function R.groupStations(g) return W.groups[g] and W.groups[g].stations or {} end
	function R.takesBuses(g) return W.groups[g] and W.groups[g].bus == true end
	function R.groupTerminals(g) return W.groups[g] and W.groups[g].terms or nil end
	function R.personCapacity(e) return W.pcs[e] end
	function R.residentialType() return W.residentialEnum end
	function R.towns() return W.towns end
	function R.townStations(t) return W.townStations[t] or {} end
	function R.stopKind(g) return W.groups[g].kind or { street = true } end
	function R.catchables(st) return W.catch[st] or {} end
	function R.residents()
		if W.resUnread then return nil, "not read" end
		return W.res
	end
	function R.industryPos(ind) return W.industries[ind].x, W.industries[ind].y end
	function R.groupPos(g) return W.groups[g].x, W.groups[g].y, W.groups[g].z end
	function R.stopPos(g) return W.groups[g].x, W.groups[g].y end
	function R.name(e)
		if W.groups[e] then return W.groups[e].name end
		if W.industries[e] then return "Clay pit" end
		return W.names[e] or "?"
	end
	function R.stopNodes(g) return { g * 10 } end
	function R.canFindPath() return W.canFindPath end
	function R.findPath(from, to)
		W.paths = W.paths + 1
		local a, b = from[1] / 10, to[1] / 10
		if W.noroad[a] or W.noroad[b] then return false end
		if W.unknownPath[a] or W.unknownPath[b] then return nil end
		local g, dir = a, "there"
		if a == 120 then g, dir = b, "back" end
		if dir == "back" and W.noback[g] then return false end
		if dir == "there" and W.nothere[g] then return false end
		if dir == "back" and W.unknownBack[g] then return nil end
		if W.unread[g] == dir or W.unread[g] == "both" then return true end
		local road = (dir == "there" and W.road or W.roadBack)[g]
		local p, own = W.groups[g], W.groups[120]
		if road == nil and p.x and own.x then road = math.sqrt((p.x - own.x) ^ 2 + (p.y - own.y) ^ 2) end
		return true, nil, road
	end
	function R.findPathToAny(from, tos)
		W.paths, W.anyPaths = W.paths + 1, W.anyPaths + 1
		eq(from[1], 1200, "from the industry's stop")
		if W.anyUnread and W.anyPaths > (tonumber(W.anyUnread) or 0) then return nil end
		local out, unknown = {}, false
		for i, nodes in ipairs(tos) do
			local g = nodes[1] / 10
			if W.unknownPath[g] or W.unknownBack[g] then unknown = true
			elseif not (W.noroad[g] or W.noback[g]) then
				out[#out + 1] = { i = i, group = g, road = W.roadBack[g] or math.abs((W.groups[g].x or 0) - (W.groups[120].x or 0)) }
			end
		end
		if #out == 0 then
			if unknown then return nil end
			return false
		end
		if W.first then return true, W.first(out).i end
		table.sort(out, function(a, b) return a.road < b.road or (a.road == b.road and a.i < b.i) end)
		return true, out[1].i
	end
	function R.buses() return W.buses end
	function R.modelIsBus(m) return W.busModels[m] == true end
	function R.modelName(m) return W.modelNames[m] end
	function R.playerLines() return W.player end
	function R.linesAt(g)
		local out = {}
		for id, l in pairs(W.lines) do
			if contains(l.groups, g) then out[#out + 1] = id end
		end
		table.sort(out)
		return out
	end
	function R.lineVehicles(l) return W.lines[l] and W.lines[l].vehicles or {} end
	function R.isLine(e) return W.lines[e] ~= nil end
	function R.lineName(l) return W.lines[l] and W.lines[l].name end
	function R.lineStopGroups(l) return W.lines[l] and W.lines[l].groups or {} end
	function R.age(v)
		local a = W.ages[v]
		if a == "error" then error("no age") end
		return a
	end
	function R.depotFor() return W.depot end
	function R.isDepot(e) return W.depots[e] ~= nil end
	function R.depotCenter(e)
		local p = W.depots[e]
		if p then return p.x, p.y, p.con end
	end
	function R.lineStopPoints(l)
		local out, missing = {}, 0
		for _, g in ipairs(W.lines[l] and W.lines[l].groups or {}) do
			local G = W.groups[g]
			if G.x then out[#out + 1] = { x = G.x, y = G.y } else missing = missing + 1 end
		end
		return out, missing
	end
	function R.constructionOfStation(st) return W.stationCon[st] end
	function R.constructionSubs(con) return W.cons[con] and W.cons[con].subs or {} end
	function R.isIndustry(e) return W.industries[e] ~= nil end
	function R.isMapEditor() return W.editor == true end
	return R
end

-- buses on sale: { {id, name, capacity, from, noise} }, sorted as read.buses
local function onSale(W, list)
	for _, b in ipairs(list) do
		W.buses[#W.buses + 1] = b
		W.busModels[b.id] = true
		W.modelNames[b.id] = b.name
	end
	table.sort(W.buses, function(a, b)
		if a.capacity ~= b.capacity then return a.capacity > b.capacity end
		if a.from ~= b.from then return a.from > b.from end
		return a.id < b.id
	end)
end

-- A builder that records what is sent. answers: { create = line or false,
-- buys = { true, true, "refused" ... } (one per buy; true when missing),
-- replaces = { true, false ... } }. defer: callbacks wait in B.queue until
-- B.flush().
local function fakeBuilder(W, answers, defer)
	answers = answers or {}
	local B = { sent = {}, queue = {} }
	local function later(fn)
		if defer then B.queue[#B.queue + 1] = fn else fn() end
	end
	function B.flush()
		while #B.queue > 0 do
			local fn = table.remove(B.queue, 1)
			fn()
		end
	end
	function B.lineFor(groups)
		B.sent[#B.sent + 1] = { op = "lineFor", groups = groups }
		return { stops = groups }, answers.terminals ~= false
	end
	function B.createLine(name, lineObj, done)
		B.sent[#B.sent + 1] = { op = "create", name = name, groups = lineObj.stops }
		later(function()
			if answers.create == false then return done(nil, "refused") end
			local id = answers.create or 700
			W.lines[id] = { groups = lineObj.stops, vehicles = {}, name = name }
			W.player[#W.player + 1] = id
			done(id)
		end)
	end
	local buys = 0
	function B.buyBus(l, model, depot, done)
		buys = buys + 1
		B.sent[#B.sent + 1] = { op = "buy", line = l, model = model, depot = depot }
		local a = answers.buys and answers.buys[buys]
		later(function()
			if a == nil or a == true then
				if W.depots[depot] == nil then return done(false, "nodepot", {}) end
				nextId = nextId + 1
				table.insert(W.lines[l].vehicles, { entity = nextId, models = { model }, purchase = 100 + buys, first = 100 + buys })
				if W.bought then W.bought(buys) end
				return done(true, nil, { vehicle = nextId })
			end
			done(false, a, { error = a })
		end)
	end
	local reps = 0
	function B.replaceBus(v, model, done)
		reps = reps + 1
		B.sent[#B.sent + 1] = { op = "replace", vehicle = v, model = model }
		local a = answers.replaces and answers.replaces[reps]
		later(function()
			if a == false then return done(false, "refused", { error = "no" }) end
			done(true, nil, {})
		end)
	end
	function B.count(op)
		local n = 0
		for _, s in ipairs(B.sent) do
			if s.op == op then n = n + 1 end
		end
		return n
	end
	return B
end

-- the save data in a table
local saveData = {}
store.env = {
	getData = function(key) return saveData[key] end,
	setData = function(key, value)
		saveData[key] = value
		return true
	end,
}

local function deps(W, B, extra)
	local d = { R = fakeReader(W), B = B or fakeBuilder(W), store = store, T = function(key, values) return text.format(key, values) end }
	for k, v in pairs(extra or {}) do d[k] = v end
	return d
end

local function fresh()
	session._reset()
	for k in pairs(saveData) do saveData[k] = nil end
	return newWorld()
end

-- a world with one stop of residents and two buses on sale
local function basic()
	local W = fresh()
	local g = stop(W, 300, { 10, 5 })
	onSale(W, { { id = 11, name = "Bus A", capacity = 30, from = 1940, noise = 40 },
		{ id = 12, name = "Bus B", capacity = 20, from = 1930, noise = 20 } })
	return W, g
end

-- the probe's ctx, as remote_modext hands it (what the ext uses)
local function probeCtx()
	local ctx = { timeout = 20, sent = 0 }
	function ctx.array(t) return t end
	function ctx.appTime() return 0 end
	function ctx.defer() return function(res, err) ctx.deferred = { res, err } end end
	function ctx.sendCommand() ctx.sent = ctx.sent + 1 return false end
	return ctx
end

local function loadExt(W)
	package.loaded["hummer_industry_worker_bus::/remote_probe_ext.lua"] = nil
	local ext = require("hummer_industry_worker_bus::/remote_probe_ext.lua")
	local writes = {}
	ext._test.env.getData = function(key) return saveData[key] end
	ext._test.env.setData = function(key, value)
		writes[#writes + 1] = key
		saveData[key] = value
		return true
	end
	ext._test.env.reader = function() return fakeReader(W) end
	ext._test.env.camera = function() return nil end
	return ext, writes
end

------------------------------------------------------------------------
-- 3 the button
------------------------------------------------------------------------

test("test_button_hidden_without_bus_terminal", function()
	local W = fresh()
	-- a fishery: its group takes ships, not buses
	W.groups[120].bus = false
	local b = pick.button(100, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "nobus")
	-- a group buses stop at but with no passenger terminal
	W = fresh()
	W.groups[120].terms = { { { passengers = false, modes = { [4] = true } } } }
	b = pick.button(100, fakeReader(W), false)
	eq(b.why, "nobus")
	-- the land industry: shown
	W = fresh()
	b = pick.button(100, fakeReader(W), false)
	eq(b.shown, true)
	eq(b.why, nil)
end)

test("test_button_hidden_in_editor", function()
	local W = fresh()
	local b = pick.button(100, fakeReader(W), true)
	eq(b.shown, false)
	eq(b.why, "editor")
end)

test("test_button_hidden_without_workplaces", function()
	local W = fresh()
	W.pcs[100] = nil
	local b = pick.button(100, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "noworkplace")
	-- capacity 0 is no workplace either (base's addWorkplaces)
	W.pcs[100] = { type = 2, capacity = 0 }
	eq(pick.button(100, fakeReader(W), false).why, "noworkplace")
	-- and nothing else is decided then
	local ev = pick.evaluate(100, fakeReader(W), {})
	eq(ev.mode, nil)
	eq(ev.busChoice, nil)
end)

test("test_open_again_keeps_one_dialog", function()
	local W = basic()
	W.industries[200] = { con = 201, x = 50, y = 0 }
	W.cons[201] = { stations = { 210 } }
	W.stationGroup[210] = 220
	W.groups[220] = { stations = { 210 }, bus = true, terms = { { { passengers = true, modes = { [3] = true } } } }, x = 50, y = 0, z = 0, name = "Mill stop" }
	W.pcs[200] = { type = 2, capacity = 20 }
	local cleared = 0
	local d = deps(W, nil, { view = { show = function() return {} end, clear = function() cleared = cleared + 1 end } })
	local a = session.open(100, d)
	local b = session.open(200, d)
	eq(session.count(), 1)
	eq(session.current().industry, 200)
	truthy(a.closed, "the first dialog is closed")
	eq(b.closed, nil)
	eq(cleared, 1, "the first dialog's mark is cleared")
end)

------------------------------------------------------------------------
-- 4 the dialog
------------------------------------------------------------------------

test("test_count_default_is_1_and_not_kept", function()
	local W = basic()
	local d = deps(W)
	local s = session.open(100, d)
	eq(s.count, 1)
	truthy(session.choose(s, nil, 3))
	eq(s.count, 3)
	-- out of range: unchanged
	eq(session.choose(s, nil, 5), false)
	eq(s.count, 3)
	session.close(d)
	s = session.open(100, d)
	eq(s.count, 1, "not kept")
	-- the bus is not kept either
	local first = s.model
	session.choose(s, first == 11 and 12 or 11, nil)
	session.close(d)
	s = session.open(100, d)
	eq(s.model, first)
	eq(session.report(s).count, 1)
end)

test("test_existing_line_prefers_saved", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	line(W, 60, { g, 120 }, { { models = { 12 }, purchase = 6 } })
	local R = fakeReader(W)
	eq(pick.existingLine(120, R, nil).line, 50, "the smallest id without a record")
	local ex = pick.existingLine(120, R, 60)
	eq(ex.line, 60)
	eq(ex.saved, true)
	eq(#ex.all, 2)
end)

test("test_existing_line_rows_by_model", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 12 }, purchase = 5 }, { models = { 11 }, purchase = 6 }, { models = { 12 }, purchase = 7 },
		{ models = { 11 }, purchase = 8 }, { models = { 12 }, purchase = 9 } })
	W.modelNames[13] = "Bus C"
	W.busModels[13] = true
	table.insert(W.lines[50].vehicles, { entity = 4242, models = { 13 }, purchase = 1 })
	local ex = pick.existingLine(120, fakeReader(W), nil)
	eq(#ex.models, 3)
	eq(ex.models[1].model, 12)
	eq(ex.models[1].n, 3)
	eq(ex.models[2].name, "Bus A", "same count: by name")
	eq(ex.models[2].n, 2)
	eq(ex.models[3].name, "Bus C")
	eq(ex.models[3].n, 1)
	eq(ex.name, "Line 50")
	eq(ex.stopGroup, g, "the town's stop: the first that is not the industry's")
end)

test("test_oldest_age_hidden_without_buses", function()
	local W, g = basic()
	local vs = line(W, 50, { g, 120 }, { { models = { 11 }, first = 30, purchase = 30 }, { models = { 11 }, first = 10, purchase = 40 } })
	W.ages[vs[2].entity] = { age = "3 years", purchaseTime = 10 }
	local ex = pick.existingLine(120, fakeReader(W), nil)
	eq(ex.oldest.vehicle, vs[2].entity, "the least purchase time")
	eq(ex.oldest.age, "3 years")
	-- the age not read: no row
	W.ages[vs[2].entity] = "error"
	eq(pick.existingLine(120, fakeReader(W), nil).oldest, nil)
	-- a saved line with no bus: no row
	W = basic()
	line(W, 70, { g, 120 }, {})
	ex = pick.existingLine(120, fakeReader(W), 70)
	eq(ex.line, 70)
	eq(ex.oldest, nil)
	eq(#ex.models, 0)
end)

test("test_existing_line_ignores_trucks_and_empty_hand_lines", function()
	local W, g = basic()
	-- a truck model (not a bus) on a line at the industry, and a line drawn
	-- by hand with no vehicle
	W.modelNames[90] = "Truck"
	line(W, 50, { g, 120 }, { { models = { 90 }, purchase = 5 } })
	line(W, 51, { g, 120 }, {})
	-- a bus line of another company
	line(W, 52, { g, 120 }, { { models = { 11 }, purchase = 5 } }, { foreign = true })
	local R = fakeReader(W)
	eq(pick.existingLine(120, R, nil), nil)
	local ev = pick.evaluate(100, R, {})
	eq(ev.existingLine, nil)
	eq(ev.mode, "new")
end)

test("test_existing_line_keeps_saved_empty_line", function()
	local W, g = basic()
	line(W, 51, { g, 120 }, {})
	local ex = pick.existingLine(120, fakeReader(W), 51)
	eq(ex.line, 51)
	eq(ex.saved, true)
	eq(#ex.all, 1)
	eq(#ex.buses, 0)
	-- through the session: the store keeps it
	store.save(100, 51)
	local s = session.open(100, deps(W))
	eq(s.ev.mode, "existing")
	eq(s.ev.existingLine.saved, true)
	eq(session.buttons(s).replace.enabled, false)
	eq(session.buttons(s).replace.why, "nothing")
	eq(session.buttons(s).add.enabled, true)
end)

------------------------------------------------------------------------
-- 5 the home stop
------------------------------------------------------------------------

-- The home stop of the world W, as the dialog finds it.
local function homeOf(W, errors)
	return pick.homeStop(100, 120, fakeReader(W), W.res, errors or {})
end

-- A stop of the town, d m straight from the industry's stop, whose way there
-- is road m long (and back: roadBack, the same when not given).
local function roadStop(W, town, d, n, road, roadBack)
	W.townStations[town] = W.townStations[town] or {}
	if not contains(W.towns, town) then W.towns[#W.towns + 1] = town end
	local g = stop(W, d, { n }, { town = town })
	W.road[g], W.roadBack[g] = road, roadBack or road
	return g
end

local function candOf(cands, g)
	for i, c in ipairs(cands) do
		if c.group == g then return c, i end
	end
	error("no candidate " .. tostring(g), 2)
end

test("test_pick_town_by_road", function()
	-- measured in the game: a logging camp across the water from the bigger
	-- town, whose stops are the nearest in a straight line
	local W = fresh()
	local a2 = roadStop(W, 1, 2134, 679, 6635, 6654)
	local a5 = roadStop(W, 1, 1898, 300, 6745, 6757)
	local c1 = roadStop(W, 2, 2332, 259, 2702, 2735)
	local c4 = roadStop(W, 2, 2432, 324, 3028, 2968)
	local c3 = roadStop(W, 2, 2529, 138, 2869, 2897)
	local c2 = roadStop(W, 2, 2092, 49, 2429, 2457)
	local home, cands, checked, capped = homeOf(W)
	eq(home.group, c1, "the best stop of the town with the shortest way")
	eq(home.town, 2)
	eq(home.road, 2702)
	eq(home.residents, 259)
	eq(home.path, "ok")
	eq(home.score, 259 / (2702 * 2702))
	eq(checked, 5)
	eq(capped, false)
	-- the scores of the chosen town only
	eq(candOf(cands, c4).score, 324 / (3028 * 3028))
	eq(candOf(cands, c2).score, 49 / (2429 * 2429))
	-- (not looked at: 138 / 2429^2 at the very best is less than what c1 has)
	eq(candOf(cands, c3).excluded, "far")
	eq(candOf(cands, a2).score, nil)
	eq(candOf(cands, a5).score, nil)
	-- looked at and not taken: the road, and no reason
	eq(candOf(cands, a2).road, 6635)
	eq(candOf(cands, a2).excluded, nil)
end)

test("test_pick_road_beats_straight", function()
	local W = fresh()
	local across = roadStop(W, 1, 2200, 500, 37000)
	local round = roadStop(W, 2, 2700, 40, 3000)
	local home, cands = homeOf(W)
	eq(home.group, round)
	eq(cands[1].group, round, "the one the buses reach is looked at first")
	eq(cands[2].group, across, "then the nearest in a straight line")
end)

test("test_pick_town_has_no_resident_minimum", function()
	local W = fresh()
	roadStop(W, 1, 900, 1, 1000)
	local best = roadStop(W, 1, 950, 20, 1100)
	roadStop(W, 1, 1000, 7, 1200)
	roadStop(W, 2, 1300, 1000, 1400)
	eq(homeOf(W).group, best, "a small town that is nearer, not the big one a little farther")
end)

test("test_pick_stop_in_town_by_residents", function()
	-- a town measured in the game: the nearest stop is in the shopping
	-- streets and has few residents
	local W = fresh()
	roadStop(W, 1, 1551, 19, 1551)
	local s1 = roadStop(W, 1, 1673, 141, 1673)
	roadStop(W, 1, 1751, 130, 1751)
	roadStop(W, 1, 1846, 41, 1846)
	local home = homeOf(W)
	eq(home.group, s1)
	truthy(math.abs(home.score * 1e6 - 50.4) < 0.05, "score " .. home.score * 1e6)
end)

test("test_pick_stops_searching_when_no_better", function()
	local W = fresh()
	local near = roadStop(W, 1, 1000, 10, 1050) -- 9.07e-6
	local longer = roadStop(W, 2, 1100, 90, 1300)
	-- floor 1100 (straight - 100) is past the shortest road from here on
	local few = roadStop(W, 1, 1200, 5, 1200) -- 4.1e-6 at the very best
	local crowd = roadStop(W, 1, 1300, 300, 1500) -- 133e-6
	local other = roadStop(W, 2, 1250, 9999, 1250)
	local home, cands, checked, capped = homeOf(W)
	eq(home.group, crowd)
	eq(checked, 3)
	eq(capped, false)
	-- two from the industry to all that can win; near both ways; longer there
	-- only (it is not better); crowd both ways
	eq(W.paths, 7)
	-- in the order they were looked at, then the rest, nearest first
	for i, g in ipairs({ near, longer, crowd, few, other }) do eq(cands[i].group, g, "place " .. i) end
	eq(cands[2].road, 1300)
	eq(cands[2].excluded, nil)
	eq(cands[3].excluded, nil, "the first step's mark goes when the second looks at it")
	eq(cands[4].excluded, "far")
	eq(cands[4].road, nil)
	eq(cands[4].score, nil)
	eq(cands[5].excluded, "far")
	-- a floor just as long as the shortest road is still looked at
	W = fresh()
	roadStop(W, 1, 1000, 1, 1000)
	local same = roadStop(W, 2, 1100, 2, 1000)
	eq(homeOf(W).group, same)
	-- nor is a stop of the town left out whose best possible score only equals
	-- the best one's: the shorter road wins the tie (400 / 200^2 = 1600 / 400^2)
	W = fresh()
	roadStop(W, 1, 50, 1, 60)
	local long = roadStop(W, 1, 300, 1600, 400)
	local short = roadStop(W, 1, 300, 400, 200)
	home, cands = homeOf(W)
	eq(candOf(cands, long).score, candOf(cands, short).score)
	eq(home.group, short)
	W = fresh()
	roadStop(W, 1, 1000, 1, 1000)
	roadStop(W, 2, 1100.5, 2, 1000.5)
	home, cands, checked = homeOf(W)
	eq(checked, 1)
end)

test("test_pick_stop_no_way_back_in_town", function()
	local W = fresh()
	local near = roadStop(W, 1, 1000, 10, 1050)
	local oneway = roadStop(W, 1, 1300, 300, 1500)
	local second = roadStop(W, 1, 1400, 100, 1500)
	W.noback[oneway] = true
	local home, cands = homeOf(W)
	eq(home.group, second)
	eq(candOf(cands, oneway).excluded, "noroad")
	eq(candOf(cands, oneway).road, nil)
	eq(candOf(cands, oneway).score, nil)
	eq(candOf(cands, near).excluded, nil)
	-- looked at in the first step (there only, as it was longer), the best of
	-- the town in the second: its way back is asked then
	W = fresh()
	near = roadStop(W, 1, 1000, 10, 1050)
	oneway = roadStop(W, 1, 1100, 300, 1200)
	W.noback[oneway] = true
	-- (the common search not read: it would leave the one with no way back out)
	W.anyUnread = true
	home, cands = homeOf(W)
	eq(home.group, near)
	eq(candOf(cands, oneway).excluded, "noroad")
	eq(W.paths, 5)
	W.anyUnread, W.paths = false, 0
	home, cands = homeOf(W)
	eq(home.group, near)
	eq(candOf(cands, oneway).excluded, "noroad")
	eq(W.paths, 5, "of the best one's town: looked at in the second step only")
end)

test("test_pick_no_way_back", function()
	-- the first step: the town with the shortest way there has none back
	local W = fresh()
	local oneway = roadStop(W, 1, 500, 100, 600)
	local ok = roadStop(W, 2, 900, 10, 1000)
	W.noback[oneway] = true
	local home, cands = homeOf(W)
	eq(home.group, ok)
	eq(candOf(cands, oneway).excluded, "noroad")
	-- nor does a one-way stop end the search
	W = fresh()
	oneway = roadStop(W, 1, 500, 100, 600)
	W.noback[oneway] = true
	home = homeOf(W)
	eq(home, nil)
end)

test("test_pick_ties", function()
	-- the towns: the same road, the more residents
	local W = fresh()
	local few = roadStop(W, 1, 300, 3, 500)
	local many = roadStop(W, 2, 350, 9, 500)
	eq(homeOf(W).group, many)
	-- (its way back is asked like any better one's)
	W.noback[many] = true
	eq(homeOf(W).group, few)
	-- the same residents too: the smaller group, whatever the towns' order
	W = fresh()
	local a = roadStop(W, 1, 350, 7, 500)
	roadStop(W, 2, 300, 7, 500)
	eq(homeOf(W).group, a)
	W.towns = { 2, 1 }
	eq(homeOf(W).group, a)
	-- the stops of a town: the same score, the shorter road (4 / 200^2 = 1 / 100^2)
	W = fresh()
	local far = roadStop(W, 1, 200, 4, 200)
	local near = roadStop(W, 1, 100, 1, 100)
	local home, cands = homeOf(W)
	eq(home.group, near)
	eq(candOf(cands, far).score, home.score, "the scores are the same")
	-- the same road too: the smaller group, whatever the town's order
	W = fresh()
	a = roadStop(W, 1, 300, 7, 300)
	roadStop(W, 1, -300, 7, 300)
	W.townStations[1][1], W.townStations[1][2] = W.townStations[1][2], W.townStations[1][1]
	eq(homeOf(W).group, a)
	-- under 1 m counts as 1 m: a stop on the industry's place has a finite score
	W = fresh()
	local here = roadStop(W, 1, 0, 2, 0)
	local half = roadStop(W, 1, 0.5, 3, 0.5)
	home, cands = homeOf(W)
	eq(home.group, half)
	eq(home.score, 3)
	eq(candOf(cands, here).score, 2)
	eq(home.straight, 1)
end)

test("test_pick_goes_on_until_a_road_is_found", function()
	for _, n in ipairs({ 10, 30 }) do
		local W = fresh()
		for i = 1, n do W.noroad[roadStop(W, i, i * 10, 50, 1)] = true end
		local linked = roadStop(W, 99, 4000, 1, 5000)
		local home, cands, checked, capped = homeOf(W)
		eq(home and home.group, linked, n .. " with no road before it")
		eq(cands[1].group, linked, "the one the buses reach is looked at first")
		eq(checked, 1, "those with no road are not looked at one by one")
		eq(capped, false)
		eq(cands[2].excluded, "noroad")
		-- all of them are in the note's count when none is linked
		W.noroad[linked] = true
		local notes = pick.notes(pick.evaluate(100, fakeReader(W), {}))
		eq(notes[1].key, "IWB_NO_ROAD")
		eq(notes[1].values.n, n + 1)
	end
end)

test("test_pick_cut_off_industry_one_search", function()
	local W = fresh()
	for i = 1, 300 do W.noroad[roadStop(W, i % 7 + 1, i * 10, 1 + i % 50, 1)] = true end
	local home, cands, checked, capped = homeOf(W)
	eq(home, nil)
	eq(W.paths, 1, "one search for all of them")
	eq(checked, 0, "none looked at by itself")
	eq(capped, false)
	eq(#cands, 300)
	for _, c in ipairs(cands) do eq(c.excluded, "noroad") end
	local notes = pick.notes(pick.evaluate(100, fakeReader(W), {}))
	eq(notes[1].key, "IWB_NO_ROAD")
	eq(notes[1].values.n, 300)
	-- one with no node to look for was not in that search: not known to have
	-- no road
	local R = fakeReader(W)
	local dark = roadStop(W, 1, 5000, 5, 1)
	local nodes = R.stopNodes
	R.stopNodes = function(g) if g == dark then return {} end return nodes(g) end
	home = pick.homeStop(100, 120, R, W.res, {})
	eq(home.group, dark)
	eq(home.path, "unknown")
	-- nor is anything asked when no stop has a node
	W.paths = 0
	R.stopNodes = function(g) return g == 120 and nodes(g) or {} end
	pick.homeStop(100, 120, R, W.res, {})
	eq(W.paths, 0)
end)

test("test_pick_many_unlinked_nearer", function()
	-- also when the common search ends far away first, stops with no road
	-- nearer than the best do not use up the limit
	local W = fresh()
	for i = 1, 100 do W.noroad[roadStop(W, 1, i * 8, 50, 1)] = true end
	local far = roadStop(W, 2, 9000, 500, 12800)
	local near = roadStop(W, 3, 900, 5, 1000)
	W.first = function(stops)
		for _, o in ipairs(stops) do if o.group == far then return o end end
		return stops[1]
	end
	local home, cands, checked, capped = homeOf(W)
	eq(home.group, near)
	eq(capped, false)
	eq(cands[1].group, far)
	eq(cands[2].group, near)
	eq(checked, 2)
	eq(W.anyPaths, 3, "the last one tells that the rest has no road")
	eq(cands[3].excluded, "noroad")
end)

test("test_pick_town_once_for_the_town", function()
	-- 3 towns nearby with 30 stops each, all linked: to choose the town, one
	-- stop of each is enough most of the time
	for _, land in ipairs({ "shortest", "far first" }) do
		local W = fresh()
		local all = {}
		for t = 1, 3 do
			for i = 1, 30 do
				local d = 600 + t * 150 + i * 12
				local o = { town = t, n = 1 + (i * 37 + t * 11) % 90, road = d + (i * 53 + t * 29) % 200 }
				o.g = roadStop(W, t, d, o.n, o.road)
				all[#all + 1] = o
			end
		end
		if land == "far first" then
			W.first = function(stops)
				table.sort(stops, function(a, b) return a.road < b.road end)
				return stops[W.anyPaths == 1 and #stops or 1]
			end
		end
		local near, want = nil, nil
		for _, o in ipairs(all) do
			if near == nil or o.road < near.road then near = o end
		end
		for _, o in ipairs(all) do
			if o.town == near.town and (want == nil or o.n * want.road ^ 2 > want.n * o.road ^ 2) then want = o end
		end
		local home, cands, _, capped = homeOf(W)
		eq(home.group, want.g, land)
		eq(capped, false, land)
		-- each search but the last ends at one stop that is looked at
		truthy(W.anyPaths <= 5, land .. ": " .. W.anyPaths .. " searches for the town")
	end
end)

test("test_pick_other_town_then_back", function()
	-- a stop of the best town is passed over only while that town is the best:
	-- town 1's nearer stop still counts once town 2 has taken the lead
	for _, unread in ipairs({ false, 1, 0 }) do
		local W = fresh()
		W.anyUnread = unread
		local a1 = roadStop(W, 1, 300, 5, 1000)
		local b1 = roadStop(W, 2, 350, 5, 800)
		local a2 = roadStop(W, 1, 400, 5, 500)
		W.first = function(stops)
			for _, g in ipairs({ a1, b1, a2 }) do
				for _, o in ipairs(stops) do if o.group == g then return o end end
			end
		end
		local home, cands, checked, capped = homeOf(W)
		eq(home.group, a2, tostring(unread))
		eq(home.town, 1)
		eq(cands[1].group, a1)
		eq(cands[2].group, b1)
		eq(checked, 3)
		eq(capped, false)
	end
	-- not read from the start on, one town: its other stops are for the second
	-- step, however many (none past the limit of the first)
	local W = fresh()
	W.anyUnread = true
	local gs = {}
	for i = 1, 30 do gs[i] = roadStop(W, 1, 1000 + i, i == 15 and 900 or 1, 1100 + i) end
	local far = roadStop(W, 2, 1015, 900, 900)
	local home, cands, checked, capped = homeOf(W)
	eq(home.group, far)
	eq(cands[1].group, gs[1])
	eq(cands[2].group, far, "the next one looked at is of the other town")
	eq(checked, 2)
	eq(capped, false)
	for i = 2, 30 do eq(candOf(cands, gs[i]).excluded, "far") end
end)

test("test_pick_first_is_the_one_reached", function()
	local W = fresh()
	for i = 1, 5 do W.noroad[roadStop(W, 1, i * 10, 50, 1)] = true end
	local a = roadStop(W, 2, 900, 5, 1000)
	local b = roadStop(W, 3, 1000, 5, 1100)
	W.first = function(stops) return stops[#stops] end
	local home, cands = homeOf(W)
	eq(cands[1].group, b)
	eq(cands[1].road, 1100)
	eq(home.group, a, "where it ends does not change the pick")
	-- one past the reach of the best road is not looked at
	W = fresh()
	a = roadStop(W, 1, 100, 5, 150)
	b = roadStop(W, 1, 5000, 5, 6000)
	home, cands = homeOf(W)
	eq(home.group, a)
	eq(candOf(cands, b).excluded, "far")
	eq(W.anyPaths, 1, "nor searched for")
end)

test("test_pick_reached_but_no_way_there", function()
	local W = fresh()
	for i = 1, 4 do W.nothere[roadStop(W, 1, i * 10, 50, i)] = true end
	local cut = roadStop(W, 1, 60, 50, 1)
	W.noroad[cut] = true
	local ok = roadStop(W, 2, 900, 5, 1000)
	local home, cands, checked, capped = homeOf(W)
	eq(home.group, ok)
	eq(cands[4].excluded, "noroad")
	eq(cands[5].group, ok)
	eq(candOf(cands, cut).excluded, "noroad")
	eq(W.anyPaths, 6)
	eq(checked, 5)
	eq(capped, false)
	-- the rest has no way either: known after one more search
	W.noroad[ok] = true
	W.paths, W.anyPaths = 0, 0
	home, cands, checked = homeOf(W)
	eq(home, nil)
	eq(W.anyPaths, 5)
	eq(checked, 4)
	for _, c in ipairs(cands) do eq(c.excluded, "noroad") end
	-- 20 at most
	for _, n in ipairs({ 19, 25 }) do
		W = fresh()
		local gs = {}
		for i = 1, n do
			gs[i] = roadStop(W, 1, i * 10, 50, i)
			W.nothere[gs[i]] = true
		end
		ok = roadStop(W, 2, 900, 5, 1000)
		home, cands, checked, capped = homeOf(W)
		eq(checked, 20)
		eq(capped, n > 19)
		eq(home.group, n > 19 and gs[21] or ok)
		eq(home.path, n > 19 and "unknown" or "ok")
		eq(home.excluded, nil)
	end
end)

test("test_pick_reached_not_read", function()
	-- the common search's answer not read: nearest first, 20 at most
	for _, n in ipairs({ 17, 19, 20, 60 }) do
		local W = fresh()
		W.anyUnread = true
		local gs = {}
		for i = 1, n do
			gs[i] = roadStop(W, 1, i * 10, 50, 1)
			W.noroad[gs[i]] = true
		end
		local near = roadStop(W, 2, 4000, 1, 5000)
		local crowd = roadStop(W, 2, 4100, 90, 5100)
		roadStop(W, 3, 4050, 900, 5200)
		local errors = {}
		local home, cands, checked, capped = homeOf(W, errors)
		eq(W.anyPaths, 1)
		eq(home.group, n < 60 and crowd or gs[21])
		if n < 20 then
			eq(home.road, 5100)
			eq(checked, n == 17 and 20 or 21)
			eq(capped, n == 19, "the third of them is past the limit")
			eq(#errors, 0)
		else
			-- none found within the limit: not told to have no road; the
			-- nearest town of those not looked at, by the straight distance
			eq(checked, 20)
			eq(capped, true)
			eq(home.town, n == 20 and 2 or 1)
			eq(home.path, "unknown")
			eq(home.road, nil)
			eq(home.score, nil)
			eq(home.excluded, nil)
			eq(#errors, 1)
			eq(candOf(cands, near).excluded, "notchecked")
			local ev = pick.evaluate(100, fakeReader(W), {})
			eq(ev.mode, "new")
			eq(ev.capped, true)
			for _, note in ipairs(pick.notes(ev)) do
				truthy(note.key ~= "IWB_NO_ROAD" and note.key ~= "IWB_NO_ROAD_ONE", "no note of no road")
			end
		end
	end
	-- not read from the second or a later one on: what was found stays, the
	-- rest nearest first, 20 in all
	for k = 1, 3 do
		local W = fresh()
		W.anyUnread = k
		local gs = {}
		for i = 1, 30 do gs[i] = roadStop(W, i, 1000 + i, 5, 9000 - i) end
		local home, cands, checked, capped = homeOf(W)
		eq(W.anyPaths, k + 1)
		eq(home.group, gs[30])
		eq(cands[k + 1].group, gs[1])
		eq(checked, 20)
		eq(capped, true)
	end
	-- a road, but where it ends is not told: the same
	local W = fresh()
	W.noroad[roadStop(W, 1, 10, 50, 1)] = true
	local ok = roadStop(W, 2, 900, 5, 1000)
	for _, i in ipairs({ false, 0, 3, "x" }) do
		local R = fakeReader(W)
		R.findPathToAny = function() return true, i or nil end
		local home, _, checked = pick.homeStop(100, 120, R, W.res, {})
		eq(home.group, ok)
		eq(checked, 2)
	end
end)

test("test_pick_near_ones_all_long_detours", function()
	local W = fresh()
	for i = 1, 10 do roadStop(W, 1, 1000 + i, 500, 40000 + i) end
	local over = roadStop(W, 2, 3000, 5, 3100)
	eq(homeOf(W).group, over)
end)

test("test_pick_capped", function()
	eq(pick.MAX_PATH_CHECKS, 20)
	-- the towns: 20
	local W = fresh()
	local gs = {}
	for i = 1, 25 do gs[i] = roadStop(W, i, i * 10, 5, 50000 - i) end
	local home, cands, checked, capped = homeOf(W)
	eq(checked, 20)
	eq(capped, true)
	eq(home.group, gs[25], "the shortest of those looked at")
	for i = 1, 5 do
		eq(candOf(cands, gs[i]).excluded, "notchecked")
		eq(candOf(cands, gs[i]).road, nil)
	end
	-- the common search not read: the 20 nearest
	W.anyUnread = true
	home, cands, checked, capped = homeOf(W)
	eq(checked, 20)
	eq(capped, true)
	eq(home.group, gs[20])
	eq(cands[21].group, gs[21])
	eq(cands[21].excluded, "notchecked")
	-- 20 stops are within the limit, however many more have no road
	W = fresh()
	for i = 1, 20 do gs[i] = roadStop(W, i, i * 10, 5, 50000 - i) end
	for i = 1, 100 do W.noroad[roadStop(W, 100 + i, i, 5, 1)] = true end
	home, cands, checked, capped = homeOf(W)
	eq(checked, 20)
	eq(capped, false)
	eq(home.group, gs[20])
	eq(cands[21].excluded, "noroad")
	-- the stops of the town: 20 of its own
	W = fresh()
	local first = roadStop(W, 1, 100, 1, 100)
	for i = 1, 25 do gs[i] = roadStop(W, 1, 300 + i, 1000, 90000) end
	home, cands, checked, capped = homeOf(W)
	eq(home.group, first)
	eq(checked, 21)
	eq(capped, true)
	eq(candOf(cands, gs[20]).road, 90000)
	eq(candOf(cands, gs[21]).excluded, "notchecked")
	-- told by the state command
	local ext = loadExt(W)
	local res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.capped, true)
	eq(res.checked, 21)
end)

test("test_pick_road_shorter_than_straight", function()
	-- the industry's stop lies on the town's side of its middle, from where
	-- dist is measured
	local W = fresh()
	W.groups[120].x = 100
	roadStop(W, 1, 480, 10, 440)
	local short = roadStop(W, 2, 510, 10, 430)
	local home = homeOf(W)
	eq(home.group, short)
	eq(home.dist, 510)
	eq(home.straight, 410)
	-- a big industry: far past any margin on dist
	W = fresh()
	W.groups[120].x = 400
	roadStop(W, 1, 800, 10, 600)
	short = roadStop(W, 2, 900, 10, 520)
	eq(homeOf(W).group, short)
	-- the industry's stop not read: from its middle, with a wider margin
	W = fresh()
	W.groups[120].x = nil
	roadStop(W, 1, 800, 10, 600)
	short = roadStop(W, 2, 850, 10, 590)
	local errors = {}
	home = homeOf(W, errors)
	eq(home.group, short)
	eq(home.straight, 850)
	eq(#errors, 1)
	truthy(errors[1]:match("the industry's stop has no place"))
end)

test("test_pick_road_unread", function()
	-- some: a stop whose road is not read is not taken while one is read
	local W = fresh()
	local dark = roadStop(W, 1, 100, 500, 100)
	local read = roadStop(W, 2, 3000, 1, 3500)
	W.unknownPath[dark] = true
	local home, cands = homeOf(W)
	eq(home.group, read)
	eq(candOf(cands, dark).road, nil)
	eq(candOf(cands, dark).excluded, nil)
	-- the length alone not read, both ways: the same
	W.unknownPath[dark] = nil
	W.unread[dark] = "both"
	eq(homeOf(W).group, read)
	-- all: the town of the nearest, its stop by residents over the straight
	-- distance squared; no score
	for _, how in ipairs({ "path", "length", "search" }) do
		W = fresh()
		local near = roadStop(W, 1, 1000, 10, 1)
		local crowd = roadStop(W, 1, 1500, 100, 1)
		local cut = roadStop(W, 1, 1200, 900, 1)
		local other = roadStop(W, 2, 1100, 9999, 1)
		for _, g in ipairs({ near, crowd, cut, other }) do
			if how == "path" then W.unknownPath[g] = true elseif how == "length" then W.unread[g] = "both" end
		end
		if how == "search" then W.canFindPath = false else W.noroad[cut] = true end
		local errors = {}
		home, cands = homeOf(W, errors)
		eq(home.group, how == "search" and cut or crowd, how)
		eq(home.path, how == "length" and "ok" or "unknown", how)
		eq(home.road, nil)
		eq(home.score, nil)
		eq(#errors, 1, "that it was picked another way is told")
		truthy(errors[1]:match("no road's length read"))
	end
	-- there not read, no way back: out
	W = fresh()
	local out = roadStop(W, 1, 100, 500, 100)
	W.unread[out], W.noback[out] = "there", true
	read = roadStop(W, 2, 3000, 1, 3500)
	home, cands = homeOf(W)
	eq(home.group, read)
	eq(candOf(cands, out).excluded, "noroad")
	W.noback[read] = true
	eq(homeOf(W), nil)
	-- there not read: the length back
	W = fresh()
	local g = roadStop(W, 1, 100, 500, 150, 170)
	W.unread[g] = "there"
	eq(homeOf(W).road, 170)
	-- back only not read: linked, the length there
	W.unread[g] = "back"
	eq(homeOf(W).road, 150)
	W.unread[g] = nil
	W.unknownBack[g] = true
	home = homeOf(W)
	eq(home.road, 150)
	eq(home.path, "unknown")
end)

test("test_pick_no_straight_distance", function()
	-- a stop whose place is not read: last, and not looked at once a road is found
	local W = fresh()
	local few = roadStop(W, 1, 100, 20, 120)
	local many = roadStop(W, 1, 100, 900, 130)
	W.groups[few].x, W.groups[many].x = nil, nil
	local placed = roadStop(W, 1, 9000, 1, 9500)
	local home, cands, checked = homeOf(W)
	eq(home.group, placed)
	eq(checked, 1)
	eq(cands[2].group, many)
	eq(cands[2].excluded, "notchecked")
	eq(cands[2].dist, nil)
	eq(cands[2].straight, nil)
	eq(cands[3].group, few)
	-- looked at, most residents first, when no other is linked; the first
	-- with a road ends the search
	W.noroad[placed] = true
	home, cands, checked = homeOf(W)
	eq(home.group, many)
	eq(checked, 1)
	eq(candOf(cands, placed).excluded, "noroad")
	eq(candOf(cands, few).excluded, "notchecked")
	-- no place read at all: by the road alone, every one looked at
	local function noPlaces()
		W = fresh()
		W.industries[100].x, W.groups[120].x = nil, nil
		roadStop(W, 1, 100, 500, 5000)
		roadStop(W, 1, 100, 400, 6000)
		few = roadStop(W, 2, 100, 5, 900)
		many = roadStop(W, 2, 100, 80, 1000)
	end
	noPlaces()
	local errors = {}
	home, cands, checked = homeOf(W, errors)
	eq(home.group, many)
	eq(home.town, 2)
	eq(checked, 4)
	eq(home.score, 80 / (1000 * 1000))
	eq(home.straight, nil)
	eq(#errors, 1)
	truthy(errors[1]:match("the industry's position not read"))
	-- nor any road: the most residents, then the smaller group
	noPlaces()
	W.canFindPath = false
	local first = W.stationGroup[W.townStations[1][1]]
	eq(homeOf(W).group, first)
	W.res[W.catch[W.townStations[1][2]][1]] = 500
	eq(homeOf(W).group, first)
end)

test("test_pick_random_matches_brute_force", function()
	-- The answer by looking at every stop, in whole numbers, so that nothing
	-- of pick's own formula, order or limits is used.
	local seed = 20270101
	local function rnd(n) -- 0 .. n - 1, the same on every Lua
		seed = seed * 16807 % 2147483647
		return seed % n
	end
	-- another row of numbers for the common search (where it ends, whether it
	-- is read, which ways are missing): none of it may change the answer
	local seed2 = 7
	local function rnd2(n)
		seed2 = seed2 * 16807 % 2147483647
		return seed2 % n
	end
	local seen = { found = 0, none = 0, blind = 0, saved = 0, notNearest = 0, notShortest = 0, notMost = 0, shorter = 0 }
	for round = 1, 500 do
		local W = fresh()
		local ox, oy = rnd(1001) - 500, rnd(1001) - 500
		W.groups[120].x, W.groups[120].y = ox, oy
		W.anyUnread = rnd2(3) == 0 and rnd2(6)
		W.first = function(stops) return stops[rnd2(#stops) + 1] end
		local all = {}
		local cut = ({ 0, 30, 95 })[rnd(3) + 1] -- of 100 ways, how many are none
		local dark = ({ 0, 20, 100 })[rnd(3) + 1] -- of 100 lengths, how many are not read
		local spread = ({ 300, 6000 })[rnd(2) + 1]
		for _ = 1, 1 + rnd(20) do
			local x, y = rnd(8001) - 4000, rnd(8001) - 4000
			local n = rnd(4) == 0 and 0 or 1 + rnd(300)
			local d2 = (x - ox) * (x - ox) + (y - oy) * (y - oy)
			local function road() return math.max(1, math.ceil(math.sqrt(d2)) - 100) + rnd(spread) end
			local o = { n = n, d2 = d2, town = 1 + rnd(3), there = road(), back = road() }
			o.g = roadStop(W, o.town, x, n, o.there, o.back)
			W.groups[o.g].y = y
			local linked = true
			if rnd(100) < cut then
				linked = false
				if rnd(2) == 0 then W[rnd2(2) == 0 and "noroad" or "nothere"][o.g] = true else W.noback[o.g] = true end
			end
			o.road = o.there
			if rnd(100) < dark then
				local how = ({ "both", "both", "there", "back" })[rnd(4) + 1]
				W.unread[o.g] = how
				if how == "both" then o.road = nil elseif how == "there" then o.road = o.back end
			end
			if o.road and o.road * o.road < x * x + y * y then seen.shorter = seen.shorter + 1 end
			if n > 0 and linked then all[#all + 1] = o end
		end
		local function best(list, better)
			local b = nil
			for _, o in ipairs(list) do
				if b == nil or better(o, b) then b = o end
			end
			return b
		end
		local function of(list, keep)
			local out = {}
			for _, o in ipairs(list) do
				if keep(o) then out[#out + 1] = o end
			end
			return out
		end
		local roads = of(all, function(o) return o.road ~= nil end)
		local near = best(roads, function(a, b)
			if a.road ~= b.road then return a.road < b.road end
			if a.n ~= b.n then return a.n > b.n end
			return a.g < b.g
		end)
		local want
		if near then
			want = best(of(roads, function(o) return o.town == near.town end), function(a, b)
				local l, r = a.n * b.road * b.road, b.n * a.road * a.road
				if l ~= r then return l > r end
				if a.road ~= b.road then return a.road < b.road end
				return a.g < b.g
			end)
		else
			local first = best(all, function(a, b)
				if a.d2 ~= b.d2 then return a.d2 < b.d2 end
				if a.n ~= b.n then return a.n > b.n end
				return a.g < b.g
			end)
			want = first and best(of(all, function(o) return o.town == first.town end), function(a, b)
				local l, r = a.n * b.d2, b.n * a.d2
				if l ~= r then return l > r end
				if a.d2 ~= b.d2 then return a.d2 < b.d2 end
				return a.g < b.g
			end)
		end
		local home, cands, checked, capped = homeOf(W)
		eq(home and home.group, want and want.g, "round " .. round)
		eq(home and home.road, want and want.road, "the road in round " .. round)
		eq(capped, false)
		if not want then seen.none = seen.none + 1
		elseif not near then seen.blind = seen.blind + 1
		else
			seen.found = seen.found + 1
			local straight = best(all, function(a, b) return a.d2 < b.d2 end)
			local most = best(all, function(a, b) return a.n > b.n end)
			if straight.town ~= want.town then seen.notNearest = seen.notNearest + 1 end
			if near ~= want then seen.notShortest = seen.notShortest + 1 end
			if most.town ~= want.town then seen.notMost = seen.notMost + 1 end
			for _, c in ipairs(cands) do
				if c.excluded == "far" then seen.saved = seen.saved + 1 end
			end
		end
	end
	-- the rounds did go through each case
	for k, n in pairs(seen) do truthy(n >= 10, k .. " only " .. n .. " times") end
end)

test("test_pick_odd_values", function()
	-- a read that gives nothing, or something else than asked, is no error
	local loop = {}
	loop[1], loop.x = loop, loop
	local odd = { false, {}, loop, io.stdout, "x", 0 / 0, -1, math.huge }
	local function world()
		local W = fresh()
		roadStop(W, 1, 100, 5, 120)
		roadStop(W, 2, 300, 9, 320)
		return W
	end
	for _, name in ipairs({ "findPath", "findPathToAny", "canFindPath", "stopNodes", "stopPos", "groupPos", "industryPos", "towns", "townStations",
		"stationGroup", "groupStations", "stopKind", "takesBuses", "catchables", "personCapacity", "residentialType", "residents",
		"name" }) do
		for i = 0, #odd do
			local v = odd[i] or nil
			local R = fakeReader(world())
			R[name] = function() return v, v, v end
			pick.homeStop(100, 120, R, { }, {})
			pick.evaluate(100, R, {})
			R[name] = nil
			pick.evaluate(100, R, {})
		end
	end
	-- a length that is no length is a length not read
	for i = 2, #odd do
		local R = fakeReader(world())
		R.findPath = function() return true, true, odd[i] end
		local home = pick.evaluate(100, R, {}).homeStop
		eq(home.road, nil)
		eq(home.path, "ok")
	end
end)

test("test_pick_skips_zero_residents", function()
	local W = fresh()
	local empty = stop(W, 100, {})
	-- a commercial building only: no home
	local shops = stop(W, 150, { 40 }, { homeType = 1 })
	local homes = stop(W, 500, { 1 })
	local home, cands = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, homes)
	eq(cands[1].group, homes)
	-- the empty ones last, nearest first, with the reason and no score
	eq(cands[2].group, empty)
	eq(cands[2].excluded, "noresidents")
	eq(cands[2].residents, 0)
	eq(cands[2].score, nil)
	eq(cands[3].group, shops)
	eq(cands[3].excluded, "noresidents")
	eq(W.paths, 3, "no path looked for to a stop with no residents")
end)

test("test_pick_skips_noroad", function()
	local W = fresh()
	local cut = stop(W, 100, { 10 })
	local ok = stop(W, 300, { 10 })
	W.noroad[cut] = true
	local home, cands = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, ok)
	eq(candOf(cands, cut).excluded, "noroad")
	-- the town's best score has no road: the second best, not the nearest
	W = fresh()
	local near = stop(W, 500, { 2 }) -- 8e-6
	local second = stop(W, 1000, { 50 }) -- 50e-6
	local best = stop(W, 1200, { 200 }) -- 139e-6
	W.noroad[best] = true
	local checked
	home, cands, checked = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, second)
	eq(checked, 3)
	eq(cands[1].group, near)
	eq(cands[1].excluded, nil)
	eq(cands[2].group, best)
	eq(cands[2].excluded, "noroad")
end)

test("test_pick_path_unknown_counts_as_connected", function()
	local W = fresh()
	local g = stop(W, 100, { 10 })
	W.unknownPath[g] = true
	local home = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, g)
	eq(home.path, "unknown")
	-- no path search at all
	W = fresh()
	g = stop(W, 100, { 10 })
	W.canFindPath = false
	home = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, g)
	eq(home.path, "unknown")
	eq(W.paths, 0)
end)

test("test_pick_excludes_industry_own_stop", function()
	local W = fresh()
	-- the industry's own station listed with the town's, with homes in reach
	table.insert(W.townStations[1], 110)
	W.catch[110] = {}
	W.groups[120].kind = { street = false }
	local g = stop(W, 300, { 4 })
	local home, cands = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home.group, g)
	for _, c in ipairs(cands) do truthy(c.group ~= 120, "the industry's own group is no candidate") end
	-- candidates: rail and cargo-only stops are not taken; a non-bus group neither
	W = fresh()
	stop(W, 50, { 9 }, { street = false, rail = true })
	stop(W, 60, { 9 }, { cargoOnly = true })
	stop(W, 70, { 9 }, { bus = false })
	local station = stop(W, 80, { 9 }, { street = false })
	local _, c2 = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(#c2, 1)
	eq(c2[1].group, station, "a bus station (no rail) is a candidate")
end)

test("test_pick_none_when_no_residents", function()
	local W = fresh()
	stop(W, 100, {})
	stop(W, 200, { 0 })
	local home, cands = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home, nil)
	eq(cands[1].excluded, "noresidents")
	eq(cands[2].excluded, "noresidents")
	-- no stop at all
	W = fresh()
	home, cands = pick.homeStop(100, 120, fakeReader(W), W.res, {})
	eq(home, nil)
	eq(#cands, 0)
end)

------------------------------------------------------------------------
-- 6 the bus at open
------------------------------------------------------------------------

test("test_bus_step1_stop_line", function()
	local W, g = basic()
	local vs = line(W, 50, { g, 999 }, { { models = { 12 }, purchase = 5 }, { models = { 11 }, purchase = 3 } })
	-- a newer bus elsewhere does not count in step 1
	line(W, 51, { 998 }, { { models = { 11 }, purchase = 99 } })
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 1)
	eq(c.model, 12, "the newest bought at the stop")
	eq(c.from, vs[1].entity)
	eq(#c.skipped, 0)
end)

test("test_bus_step1_ignores_trucks_at_mixed_stop", function()
	local W, g = basic()
	-- a truck (not a bus model, not on sale as a bus) newer than the bus
	W.modelNames[90] = "Truck"
	line(W, 50, { g, 999 }, { { models = { 90 }, purchase = 50 } })
	line(W, 51, { g, 998 }, { { models = { 12 }, purchase = 5 } })
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 1)
	eq(c.model, 12)
end)

test("test_bus_step2_last_bought", function()
	local W, g = basic()
	line(W, 51, { 998 }, { { models = { 12 }, purchase = 5 }, { models = { 11 }, purchase = 9 } })
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 2)
	eq(c.model, 11)
	eq(c.skipped[1].step, 1)
	eq(c.skipped[1].why, "none")
	-- purchase times equal: the larger entity
	W, g = basic()
	line(W, 51, { 998 }, { { entity = 5001, models = { 12 }, purchase = 5 }, { entity = 5000, models = { 11 }, purchase = 5 } })
	eq(pick.busChoice(g, fakeReader(W)).model, 12)
end)

test("test_bus_step3_quietest", function()
	local W, g = basic()
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 3)
	eq(c.model, 12, "noise 20 before 40")
	eq(c.from, 20)
	eq(#c.skipped, 2)
	eq(#c.list, 2)
	eq(c.list[1].model, 11, "the list as read.buses sorts it (most seats first)")
end)

test("test_bus_step3_ties", function()
	local W = fresh()
	onSale(W, { { id = 21, name = "A", capacity = 20, from = 1930, noise = 10 },
		{ id = 22, name = "B", capacity = 30, from = 1920, noise = 10 },
		{ id = 23, name = "C", capacity = 30, from = 1935, noise = 10 },
		{ id = 20, name = "D", capacity = 30, from = 1935, noise = 10 } })
	eq(pick.quietest(W.buses).id, 20, "most seats, newest, smallest id")
	eq(pick.busChoice(nil, fakeReader(W)).model, 20)
end)

test("test_bus_negative_score_last", function()
	local W = fresh()
	onSale(W, { { id = 31, name = "A", capacity = 20, from = 1930, noise = -1 },
		{ id = 32, name = "B", capacity = 10, from = 1920, noise = 90 },
		{ id = 33, name = "C", capacity = 10, from = 1920, noise = nil } })
	eq(pick.quietest(W.buses).id, 32)
	-- only negatives: still one is chosen
	W = fresh()
	onSale(W, { { id = 31, name = "A", capacity = 20, from = 1930, noise = -1 } })
	eq(pick.quietest(W.buses).id, 31)
end)

test("test_bus_skips_not_on_sale", function()
	local W, g = basic()
	-- an old bus model (a bus, not on sale now) at the stop and elsewhere
	W.busModels[5] = true
	line(W, 50, { g, 999 }, { { models = { 5 }, purchase = 90 } })
	line(W, 51, { 998 }, { { models = { 5 }, purchase = 95 } })
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 3)
	eq(c.skipped[1].why, "notonsale")
	eq(c.skipped[2].why, "notonsale")
	-- a vehicle of two models is no choice either
	W, g = basic()
	line(W, 50, { g, 999 }, { { models = { 11, 12 }, purchase = 90 } })
	c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 3)
end)

test("test_bus_empty_list", function()
	local W = fresh()
	local g = stop(W, 300, { 10 })
	local c = pick.busChoice(g, fakeReader(W))
	eq(c.step, 0)
	eq(c.model, nil)
	eq(#c.list, 0)
	local s = session.open(100, deps(W))
	local b = session.buttons(s)
	eq(b.create.enabled, false)
	eq(b.create.why, "nobus")
	local found = false
	for _, n in ipairs(s.notes) do
		if n.key == "IWB_NO_BUS_MODEL" then
			found = true
			eq(n.color, "grey")
		end
	end
	truthy(found, "the grey note")
	eq(session.press(s, "create", deps(W)).sent, false)
end)

------------------------------------------------------------------------
-- 7 the line and the buses
------------------------------------------------------------------------

-- a stub api for game_build.lineFor (only what it touches)
local function stubLineApi(assignment)
	local Stop = {}
	Stop.new = function() return { stopConfig = {} } end
	_G.api = {
		type = {
			Line = { new = function() return {} end, Stop = Stop, LoadMode = { LOAD_IF_AVAILABLE = 1 } },
			StationTerminal = { new = function(s, t) return { station = s, terminal = t } end },
			enum = { TransportMode = { BUS = 3 } },
			ComponentType = {},
		},
		res = { cargoTypeRep = { getPassengerCargoTypeId = function() return 0 end, getAll = function() return { [0] = true } end } },
		engine = {
			getComponent = function() return nil end,
			system = { lineSystem = { getBestLineAssignment = function(entity, l, b)
				return assignment
			end } },
		},
	}
end

test("test_line_two_stops_town_then_industry", function()
	-- the session asks for the town's stop first, then the industry's
	local W, g = basic()
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "create", d)
	eq(B.sent[1].op, "lineFor")
	eq(#B.sent[1].groups, 2)
	eq(B.sent[1].groups[1], g)
	eq(B.sent[1].groups[2], 120)
	eq(B.sent[2].op, "create")
	eq(B.sent[2].name, "IWB_LINE_NAME")
	-- game_build.lineFor: two stops in that order, each with its terminal
	stubLineApi({ { station = 0, terminal = 1 }, { station = 0, terminal = 0 } })
	package.loaded[P .. "game_build.lua"] = nil
	package.loaded[P .. "game_read.lua"] = nil
	local build = require(P .. "game_build.lua")
	local l, ok = build.lineFor({ g, 120 })
	eq(ok, true)
	eq(#l.stops, 2)
	eq(l.stops[1].stationGroup, g)
	eq(l.stops[2].stationGroup, 120)
	eq(l.stops[1].terminal, 1)
	eq(l.stops[1].stopConfig.load[1], true, "passengers loaded")
	_G.api = nil
end)

test("test_line_not_sent_without_terminal", function()
	-- game_build: a stop the game gave no terminal: not ok
	stubLineApi({ { station = 0, terminal = 0 }, { station = -1, terminal = -1 } })
	package.loaded[P .. "game_build.lua"] = nil
	package.loaded[P .. "game_read.lua"] = nil
	local build = require(P .. "game_build.lua")
	local _, ok = build.lineFor({ 1, 2 })
	eq(ok, false)
	stubLineApi(nil)
	_, ok = build.lineFor({ 1, 2 })
	eq(ok, false, "no assignment at all")
	_G.api = nil
	eq(build.terminalsSet({ { station = 0, terminal = 0 } }, 2), false, "one stop short")
	eq(build.terminalsSet({ { station = 0, terminal = 0 }, { station = 1, terminal = 2 } }, 2), true)
	-- the session sends nothing then
	local W = basic()
	local B = fakeBuilder(W, { terminals = false })
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "create", d)
	eq(B.count("create"), 0)
	eq(B.count("buy"), 0)
	eq(s.lastResult.why, "noterminal")
	eq(s.result.key, "IWB_WHY_NOTERMINAL")
	eq(s.busy, false)
end)

test("test_add_buys_count", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	eq(s.ev.mode, "existing")
	session.choose(s, nil, 3)
	eq(session.press(s, "add", d).sent, true)
	eq(B.count("buy"), 3)
	eq(s.lastResult.bought, 3)
	eq(#W.lines[50].vehicles, 4)
	eq(s.result.key, "IWB_DID_ADD")
	-- the dialog shows the line again with 4 buses, the count kept
	eq(s.ev.existingLine.models[1].n, 4)
	eq(s.count, 3)
end)

test("test_add_stops_on_first_failure", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local B = fakeBuilder(W, { buys = { true, "refused", true, true } })
	local d = deps(W, B)
	local s = session.open(100, d)
	session.choose(s, nil, 4)
	session.press(s, "add", d)
	eq(B.count("buy"), 2, "no buy after the refused one")
	eq(s.lastResult.bought, 1)
	eq(s.lastResult.why, "refused")
	eq(s.result.key, "IWB_WHY_REFUSED")
	eq(s.result.values.n, 3, "not bought: 4 - 1")
end)

test("test_replace_all_including_same_model", function()
	local W, g = basic()
	local vs = line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 12 }, purchase = 6 }, { models = { 11 }, purchase = 7 } })
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	session.choose(s, 11, nil)
	local r = session.press(s, "replace", d)
	eq(r.asked, true, "asks first")
	eq(B.count("replace"), 0)
	eq(s.confirm.n, 3)
	eq(s.confirm.model, 11)
	eq(s.confirm.text, "IWB_REPLACE_ASK")
	eq(session.report(s).confirm.n, 3)
	session.confirmReplace(s, d)
	eq(B.count("replace"), 3, "the two of the same model too")
	for i, v in ipairs(vs) do eq(B.sent[#B.sent - 3 + i].vehicle, v.entity) end
	eq(s.lastResult.replaced, 3)
	eq(s.result.key, "IWB_DID_REPLACE")
	eq(s.confirm, nil)
end)

test("test_replace_ignores_count", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 12 }, purchase = 6 } })
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	session.choose(s, 12, 4)
	session.press(s, "replace", d)
	eq(s.confirm.n, 2)
	session.confirmReplace(s, d)
	eq(B.count("replace"), 2)
	eq(B.count("buy"), 0)
end)

test("test_replace_continues_after_refusal", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 11 }, purchase = 6 }, { models = { 11 }, purchase = 7 } })
	local B = fakeBuilder(W, { replaces = { true, false, true } })
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "replace", d)
	session.confirmReplace(s, d)
	eq(B.count("replace"), 3)
	eq(s.lastResult.replaced, 2)
	eq(s.lastResult.refused, 1)
	eq(s.lastResult.why, "replace")
	eq(s.result.key, "IWB_WHY_REPLACE_ONE", "1 refused: the singular text")
	eq(s.result.values.n, 1)
	eq(s.result.color, "grey")
end)

test("test_saved_after_create", function()
	local W = basic()
	local B = fakeBuilder(W, { create = 777 })
	local d = deps(W, B)
	local s = session.open(100, d)
	eq(s.ev.mode, "new")
	session.choose(s, nil, 2)
	session.press(s, "create", d)
	eq(store.all()[100], 777)
	eq(s.lastResult.line, 777)
	eq(s.lastResult.bought, 2)
	eq(s.lastResult.why, nil)
	eq(s.result.key, "IWB_DID_CREATE")
	-- made again as the line's dialog
	eq(s.ev.mode, "existing")
	eq(s.ev.existingLine.line, 777)
	eq(s.ev.existingLine.saved, true)
	-- the stored keys are strings
	truthy(saveData[store.KEY].lines["100"] == 777)
end)

test("test_second_press_before_answer_sends_nothing", function()
	local W = basic()
	local B = fakeBuilder(W, nil, true)
	local d = deps(W, B)
	local s = session.open(100, d)
	eq(session.press(s, "create", d).sent, true)
	eq(s.busy, true)
	local b = session.buttons(s)
	eq(b.create.enabled, false)
	eq(b.create.why, "busy")
	local r = session.press(s, "create", d)
	eq(r.sent, false)
	eq(r.why, "busy")
	eq(B.count("create"), 1)
	eq(session.report(s).busy, true)
	B.flush()
	eq(s.busy, false)
	eq(B.count("create"), 1)
	eq(B.count("buy"), 1)
end)

test("test_saved_ignores_non_line_id", function()
	local W, g = basic()
	store.save(100, 4444) -- an id that is no line now
	local R = fakeReader(W)
	eq(store.lineOf(100, R.isLine), nil)
	eq(store.lineOf(100), 4444, "without the check the record is there")
	local s = session.open(100, deps(W))
	eq(s.ev.mode, "new")
	-- a record that is a line but not at the industry: not taken either
	line(W, 51, { g }, {})
	store.save(100, 51)
	s = session.open(100, deps(W))
	eq(s.ev.mode, "new")
	-- junk in the save data
	saveData[store.KEY] = { lines = { ["x"] = 3, ["7"] = "y", ["8"] = -1 } }
	eq(next(store.all()), nil)
end)

------------------------------------------------------------------------
-- 8 the warnings
------------------------------------------------------------------------

test("test_nostop_message_and_no_build", function()
	local W = fresh()
	stop(W, 100, {})
	onSale(W, { { id = 11, name = "Bus A", capacity = 30, from = 1940, noise = 40 } })
	local B = fakeBuilder(W)
	local cam = 0
	local d = deps(W, B, { view = { show = function() cam = cam + 1 return {} end, clear = function() end } })
	local s = session.open(100, d)
	eq(s.ev.mode, "nostop")
	eq(s.ev.homeStop, nil)
	eq(s.notes[1].key, "IWB_NO_HOMESTOP")
	eq(s.notes[1].color, "yellow")
	eq(#s.notes, 1)
	eq(cam, 0, "the camera is not moved")
	local b = session.buttons(s)
	eq(b.create.shown, false)
	eq(session.press(s, "create", d).sent, false)
	eq(#B.sent, 0)
	eq(session.report(s).mode, "nostop")
	eq(session.report(s).notes[1], "IWB_NO_HOMESTOP")
end)

test("test_noroad_message", function()
	local W = fresh()
	local a = stop(W, 100, { 5 })
	local b = stop(W, 200, { 5 })
	stop(W, 50, {})
	W.noroad[a], W.noroad[b] = true, true
	local ev = pick.evaluate(100, fakeReader(W), {})
	local notes = pick.notes(ev)
	eq(#notes, 1)
	eq(notes[1].key, "IWB_NO_ROAD")
	eq(notes[1].values.n, 2)
	eq(notes[1].color, "yellow")
end)

test("test_nodepot_line_kept_no_bus", function()
	local W = basic()
	W.depot = nil
	local B = fakeBuilder(W, { create = 800 })
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "create", d)
	eq(s.lastResult.line, 800)
	eq(s.lastResult.bought, 0)
	eq(s.lastResult.why, "nodepot")
	eq(s.result.key, "IWB_WHY_NODEPOT")
	eq(store.all()[100], 800, "the line is kept")
	-- the dialog is the line's now, with the yellow note on the depot
	eq(s.ev.mode, "existing")
	eq(s.ev.existingLine.line, 800)
	eq(s.ev.existingLine.depot, nil)
	eq(s.notes[1].key, "IWB_NODEPOT")
	eq(session.buttons(s).add.enabled, true, "add stays pressable")
end)

test("test_refused_counts_bought", function()
	local W = basic()
	local B = fakeBuilder(W, { buys = { true, true, "refused" } })
	local d = deps(W, B)
	local s = session.open(100, d)
	session.choose(s, nil, 4)
	session.press(s, "create", d)
	eq(s.lastResult.bought, 2)
	eq(s.lastResult.why, "refused")
	eq(#s.lastResult.vehicles, 2)
	eq(s.result.values.n, 2)
	eq(s.result.color, "yellow")
end)

------------------------------------------------------------------------
-- 11 the read port
------------------------------------------------------------------------

test("test_ext_state_without_dialog", function()
	local W, g = basic()
	local ext, writes = loadExt(W)
	local ctx = probeCtx()
	local res, err = ext.commands.state.run({ industry = 100 }, ctx)
	eq(err, nil)
	truthy(res, "an answer at once")
	eq(res.button.shown, true)
	eq(res.homeStop.group, g)
	eq(res.homeStop.residents, 15)
	eq(res.homeStop.path, "ok")
	eq(res.candidates[1].group, g)
	eq(res.candidates[1].residents, 15)
	eq(res.candidates[1].score, 15 / (300 * 300))
	eq(res.checked, 1)
	eq(res.capped, false)
	eq(res.busChoice.step, 3)
	eq(res.busChoice.model, 12)
	eq(res.industryStop.group, 120)
	eq(res.industryStop.stations[1], 110, "the station the stop tab opens by")
	eq(res.buttons.create.enabled, true)
	eq(res.dialog.open, false)
	eq(res.dialogs, 0)
	eq(#writes, 0, "nothing written")
	eq(ctx.sent, 0, "no command sent")
	-- not an industry
	local r2, e2 = ext.commands.state.run({ industry = 4242 }, ctx)
	eq(r2, nil)
	truthy(e2)
	-- a bad argument
	local r3, e3 = ext.commands.state.run({ town = 1 }, ctx)
	eq(r3, nil)
	truthy(e3:match("takes no argument"))
end)

test("test_state_road", function()
	local W, other = basic()
	W.groups[other].x = 600
	W.groups[120].x = 50
	local g = roadStop(W, 2, 250, 40, 260, 280)
	local ext = loadExt(W)
	local function state() return (ext.commands.state.run({ industry = 100 }, probeCtx())) end
	local res = state()
	local h = res.homeStop
	eq(h.group, g)
	eq(h.road, 260)
	eq(h.town, 2)
	eq(h.dist, 250, "from the industry's middle, as before")
	eq(h.straight, 200, "from the industry's stop")
	local c = res.candidates[1]
	eq(c.group, g)
	eq(c.road, 260)
	eq(c.town, 2)
	eq(c.straight, 200)
	eq(c.score, 40 / (260 * 260))
	eq(res.candidates[2].town, 1)
	eq(res.candidates[2].score, nil, "another town's stop has no score")
	-- the dialog's report: what it shows
	local s = session.open(100, deps(W))
	eq(session.report(s).road, 260)
	eq(session.report(s).dist, 250)
	-- a line that is there: its stop's road, the way back's when the one
	-- there is not read
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	h = state().homeStop
	eq(h.fromLine, true)
	eq(h.road, 260)
	eq(h.straight, 200)
	W.unread[g] = "there"
	eq(state().homeStop.road, 280)
	W.unread[g] = "both"
	h = state().homeStop
	eq(h.road, nil)
	eq(h.dist, 250)
end)

test("test_ext_readonly_commands_listed", function()
	local W = basic()
	local ext = loadExt(W)
	for _, n in ipairs({ "state", "saved", "errors", "result" }) do
		truthy(ext.commands[n], n .. " is listed")
		eq(ext.commands[n].tag, "reads", n)
		truthy(type(ext.commands[n].description) == "string" and #ext.commands[n].description > 0)
	end
	for _, n in ipairs({ "open", "choose", "press", "close" }) do
		truthy(ext.commands[n], n .. " is listed")
		eq(ext.commands[n].tag, "changes", n)
	end
	eq(ext.api, 1)
	-- saved reads the record
	store.save(100, 51)
	local res = ext.commands.saved.run({}, probeCtx())
	eq(res.lines["100"], 51)
end)

test("test_grey_messages_class", function()
	for _, k in ipairs({ "IWB_WHY_NOTIME", "IWB_WHY_NOTERMINAL", "IWB_WHY_LINECREATE", "IWB_WHY_REPLACE", "IWB_NO_BUS_MODEL" }) do
		eq(text.classOf(k), "iwb-grey", k)
		truthy(text.classOf(k) ~= text.CLASS.yellow, k .. " not yellow")
	end
	for _, k in ipairs({ "IWB_NO_HOMESTOP", "IWB_NO_ROAD", "IWB_NODEPOT", "IWB_WHY_NODEPOT", "IWB_WHY_REFUSED", "IWB_WHY_SETLINE" }) do
		eq(text.classOf(k), "iwb-warn", k)
	end
	-- the CSS gives the grey class NeutralLight and the yellow one #daa520
	local rules = {}
	package.preload["::/gui/main/stylesheetutil.lua"] = function()
		return { makeAdder = function(result) return function(sel, props) rules[sel] = props end end }
	end
	local chunk = assert(loadfile(root .. "/content/gui/industry_worker_bus/iwb.css.lua"))
	chunk()
	data()
	local grey = rules["TextView!iwb-grey"]
	truthy(grey, "a rule for the grey class")
	eq(grey.color[1], 0.702)
	local warn = rules["TextView!iwb-warn"]
	truthy(warn, "a rule for the yellow class")
	eq(warn.color[1], 0.855)
	-- no "_" in a selector (TF3's CSS reads names as [%a%d%-]+)
	for sel in pairs(rules) do truthy(not sel:find("_"), "no _ in " .. sel) end
	data = nil
end)

test("test_residential_by_enum_only", function()
	local W, g = basic()
	-- the enum not read: no home counted, the reason kept
	W.residentialEnum = nil
	local errors = {}
	eq(pick.residentsOf(g, fakeReader(W), W.res, errors), 0)
	truthy(errors[1] and errors[1]:match("RESIDENTIAL"), "errors say why")
	local ev = pick.evaluate(100, fakeReader(W), {})
	eq(ev.mode, "nostop")
	truthy(#ev.errors >= 1)
	-- every stop is counted: the reason is still kept once
	for i = 1, 20 do stop(W, 400 + i, { 5 }) end
	ev = pick.evaluate(100, fakeReader(W), {})
	eq(#ev.candidates, 21)
	eq(#ev.errors, 1, "one error, not one a stop")
	-- a home whose type is 1 (a number BHP's fallback would take for a home) is not counted
	W = fresh()
	local g2 = stop(W, 100, { 7 }, { homeType = 1 })
	eq(pick.residentsOf(g2, fakeReader(W), W.res, {}), 0)
	-- the same home counted once when two stations reach it
	W = fresh()
	local g3, st = stop(W, 100, { 7 })
	local st2 = 99999
	W.groups[g3].stations = { st, st2 }
	W.catch[st2] = { W.catch[st][1] }
	eq(pick.residentsOf(g3, fakeReader(W), W.res, {}), 7)
end)

test("test_residents_nil_counts_none", function()
	local W = basic()
	W.resUnread = true
	local ev = pick.evaluate(100, fakeReader(W), {})
	eq(ev.mode, "nostop")
	eq(ev.homeStop, nil)
	eq(ev.candidates[1].residents, 0)
	local found = false
	for _, e in ipairs(ev.errors) do
		if e:match("residents not read") then found = true end
	end
	truthy(found, "errors say the residents were not read")
	for i = 1, 20 do stop(W, 400 + i, { 5 }) end
	eq(#pick.evaluate(100, fakeReader(W), {}).errors, 1, "one error, not one a stop")
	eq(pick.notes(ev)[1].key, "IWB_NO_HOMESTOP")
end)

------------------------------------------------------------------------
-- more: the strings and the report
------------------------------------------------------------------------

test("strings.json: every key in ja and en, the keys the code uses are there", function()
	local f = assert(io.open(root .. "/strings.json"))
	local s = f:read("*a")
	f:close()
	local keys = {}
	for k in s:gmatch('"(IWB_[%u_]+)"%s*:') do keys[k] = (keys[k] or 0) + 1 end
	for k, n in pairs(keys) do eq(n, 2, k .. " in both languages") end
	for k in pairs(text.COLOR) do truthy(keys[k], k .. " in strings.json") end
	for _, k in ipairs({ "IWB_CARD_TITLE", "IWB_OPEN", "IWB_TITLE", "IWB_STOP", "IWB_BUS", "IWB_COUNT", "IWB_COUNT_ADD",
		"IWB_CREATE", "IWB_ADD", "IWB_REPLACE", "IWB_LINE", "IWB_LINE_MODEL", "IWB_LINE_OLDEST", "IWB_LINE_NAME",
		"IWB_REPLACE_ASK", "IWB_REPLACE_OK", "IWB_REPLACE_CANCEL", "IWB_TIP_NOTHING", "IWB_BUS_ITEM" }) do
		truthy(keys[k], k .. " in strings.json")
	end
end)

test("session.report: the values decided at open", function()
	local W, g = basic()
	local s = session.open(100, deps(W))
	local r = session.report(s)
	eq(r.open, true)
	eq(r.industry, 100)
	eq(r.mode, "new")
	eq(r.stopGroup, g)
	eq(r.residents, 15)
	eq(r.dist, 300)
	eq(r.busStep, 3)
	eq(r.count, 1)
	session.close(deps(W))
	eq(session.report(s).open, false)
	eq(session.count(), 0)
end)

test("the camera moves at open only, not after a press", function()
	local W = basic()
	local shown = {}
	local d = deps(W, nil, { view = { show = function(x, y) shown[#shown + 1] = { x, y } return { camera = { x = x, y = y } } end,
		clear = function() end } })
	local s = session.open(100, d)
	eq(#shown, 1)
	eq(shown[1][1], 300)
	session.press(s, "create", d)
	eq(#shown, 1, "not moved again")
end)

------------------------------------------------------------------------
-- the replace question, requests and answers that come late, the clock
------------------------------------------------------------------------

-- base's DialogWindow calls onClose before a choice's onClick
-- (dialog_react_util.tl 89-94): "置き換え" must still replace
test("replace dialog: a click runs onClose first, and 置き換え still replaces", function()
	local REC = {}
	_G.ug_require = function(name)
		if name == "::/gui/menu/dialog_react_util.tl" then return { DialogWindow = REC } end
		error("no " .. name)
	end
	package.loaded[P .. "replace_dialog.lua"] = nil
	local rd = require(P .. "replace_dialog.lua")
	local shown = nil
	local windows = { addWindow = function(r, key, params) shown = params end, removeWindow = function() shown = nil end }
	local function click(i)
		local params = shown
		params.onClose()
		if params.choices[i].onClick then params.choices[i].onClick() end
	end
	-- through the session, as dialog.lua wires it
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 11 }, purchase = 6 } })
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "replace", d)
	-- as dialog.lua: the question kept when asked, handed to confirmReplace
	local function openIt()
		local asked = s.confirm
		return rd.open(windows, { title = "t", text = s.confirm.text, ok = "ok", cancel = "cancel" },
			function() session.confirmReplace(s, d, nil, asked) end, function() session.cancelReplace(s) end)
	end
	truthy(openIt())
	click(1)
	eq(B.count("replace"), 2, "replaced after the click order of base's dialog")
	-- "やめる": nothing replaced, the question gone
	session.press(s, "replace", d)
	truthy(openIt())
	click(2)
	eq(B.count("replace"), 2)
	eq(s.confirm, nil)
	-- a click outside: onClose alone, nothing replaced
	session.press(s, "replace", d)
	truthy(openIt())
	shown.onClose()
	eq(B.count("replace"), 2)
	eq(s.confirm, nil, "the question does not stay after a click outside")
	eq(session.report(s).confirm, nil)
	-- the probe's confirm takes the window down, then replaces
	session.press(s, "replace", d)
	truthy(openIt())
	truthy(rd.confirm())
	eq(shown, nil, "the question is not left on the screen")
	eq(B.count("replace"), 4)
	_G.ug_require = nil
end)

test("bridge: a request an earlier Lua state ran is not run again", function()
	package.loaded[P .. "bridge.lua"] = nil
	local bridge = require(P .. "bridge.lua")
	local proto = require(P .. "proto.lua")
	local data = {}
	bridge.env = { getData = function(k) return data[k] end, setData = function(k, v) data[k] = v return true end,
		wallTime = function() return 1000 end }
	data[proto.REQ_KEY] = { requests = { { seq = 5, op = "press", args = { button = "create" }, wall = 990 },
		{ seq = 6, op = "press", args = { button = "add" }, wall = 995 } } }
	data[proto.REP_KEY] = { reports = { { seq = 5, op = "press", result = { sent = true } } } }
	local pressed = {}
	bridge.setController({ press = function(b) pressed[#pressed + 1] = b return { sent = true } end,
		snapshot = function() return { dialogs = 0 } end })
	bridge.poll(nil)
	bridge.poll(nil)
	eq(#pressed, 1)
	eq(pressed[1], "add", "only the request not reported yet")
	truthy(proto.findReport(data[proto.REP_KEY], 5), "the earlier report kept")
	truthy(proto.findReport(data[proto.REP_KEY], 6))
	-- a request from a clock far ahead is stale too
	eq(proto.stale({ wall = 5000 }, 1000), true)
	eq(proto.stale({ wall = 1100 }, 1000), false)
end)

test("closing and opening again while the answer waits stays busy", function()
	local W = basic()
	local B = fakeBuilder(W, nil, true)
	local d = deps(W, B)
	local s = session.open(100, d)
	session.press(s, "create", d)
	session.close(d)
	local s2 = session.open(100, d)
	eq(s2.busy, true)
	eq(session.press(s2, "create", d).why, "busy")
	B.flush()
	eq(B.count("create"), 1)
	eq(s2.busy, false)
	eq(s2.lastResult.line, 700, "the open dialog shows the result")
	eq(s2.ev.mode, "existing")
	-- another industry is not held up
	session._reset()
end)

test("game_read.clockMs times on one clock", function()
	local now = 0
	_G.api = { type = { Clock = { new = function()
		local made = now
		return { getTime = function() return now - made end }
	end } } }
	package.loaded[P .. "game_read.lua"] = nil
	local read = require(P .. "game_read.lua")
	now = 5000
	local t0 = read.clockMs()
	now = 125000
	local t1 = read.clockMs()
	eq(t1 - t0, 120, "120 ms between the readings (µs / 1000)")
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
end)

------------------------------------------------------------------------
-- the map editor, a line just made, reads that fail
------------------------------------------------------------------------

test("the map editor is asked of the game (R.isMapEditor), also by the state command", function()
	local W = basic()
	local R = fakeReader(W)
	R.isMapEditor = function() return true end
	eq(pick.button(100, R).why, "editor")
	eq(pick.evaluate(100, R, {}).button.why, "editor")
	eq(pick.button(100, R, false).shown, true, "a value given is taken")
	R.isMapEditor = function() error("no api") end
	eq(pick.button(100, R).shown, true, "not read: not the editor")
	-- the state command passes it
	local ext = loadExt(W)
	ext._test.env.reader = function()
		local r = fakeReader(W)
		r.isMapEditor = function() return true end
		return r
	end
	local res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.button.why, "editor")
	eq(res.mode, nil)
end)

test("a line just made but not yet listed at the industry's group is the existing line", function()
	local W, g = basic()
	-- the line is a line with the industry's stop, but linesAt does not list it
	line(W, 700, { g, 120 }, {})
	local R = fakeReader(W)
	R.linesAt = function() return {} end
	R.playerLines = function() return {} end
	local ex = pick.existingLine(120, R, 700)
	truthy(ex, "found by its own stops")
	eq(ex.line, 700)
	eq(ex.saved, true)
	eq(ex.stopGroup, g)
	-- without the record it is not found
	eq(pick.existingLine(120, R, nil), nil)
	-- a saved line that no longer stops at the industry is not taken
	W.lines[700].groups = { g }
	eq(pick.existingLine(120, R, 700), nil)
	-- through the session: after "路線を作る" (the depot missing) the dialog
	-- is the line's even when the group's list lags, and create is not offered
	W = basic()
	W.depot = nil
	local B = fakeBuilder(W, { create = 701 })
	local d = deps(W, B)
	d.R.linesAt = function() return {} end
	local s = session.open(100, d)
	session.press(s, "create", d)
	eq(s.ev.mode, "existing")
	eq(session.buttons(s).create.shown, false)
	eq(session.press(s, "create", d).sent, false)
	eq(B.count("create"), 1)
end)

test("the age not read leaves one line in errors", function()
	local W, g = basic()
	local vs = line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	W.ages[vs[1].entity] = "error"
	local ev = pick.evaluate(100, fakeReader(W), {})
	eq(ev.existingLine.oldest, nil)
	local found = false
	for _, e in ipairs(ev.errors) do
		if e:match("^age of vehicle") then found = true end
	end
	truthy(found)
end)

test("the stop tab section's condition: another company's stop only is left out", function()
	eq(pick.stopSectionCondition({ ownershipState = "Foreign" }), false)
	eq(pick.stopSectionCondition({ ownershipState = "Player" }), true)
	eq(pick.stopSectionCondition({ ownershipState = "None" }), true, "an industry's stop may be None: not on record")
	eq(pick.stopSectionCondition({}), true, "not given: decided in the join")
	eq(pick.stopSectionCondition(nil), true)
	eq(pick.sectionCondition, nil, "the industry tab's condition is gone")
	-- the card's condition is this one
	local f = assert(io.open(root .. "/content/gui/iwb_stop_card.script.lua"))
	local src = f:read("*a")
	f:close()
	truthy(src:find("return pick.stopSectionCondition(params)", 1, true), "the card calls it")
end)

-- a stub api for game_read.findPath: nodes {entity, index}; edges by entity
local function stubPathApi(path, conns)
	_G.api = {
		type = { enum = { TransportMode = { BUS = 3 } }, ComponentType = { TRANSPORT_NETWORK = 9 },
			Clock = { new = function() return { getTime = function() return 0 end } end } },
		engine = {
			getComponent = function(e, t)
				if t == 9 and conns[e] then return { edges = { { conns = conns[e] } } } end
				return nil
			end,
			util = { pathfinding = { findPathNodeToNode = function() return path end } },
		},
	}
	package.loaded[P .. "game_read.lua"] = nil
	return require(P .. "game_read.lua")
end

test("findPath: an empty path is no way; true only when the last edge is seen to end at one of to", function()
	local from, to = { { entity = 1, index = 0 } }, { { entity = 9, index = 1 } }
	local read = stubPathApi({}, {})
	eq(read.findPath(from, to), false, "an empty path is not true")
	read = stubPathApi(nil, {})
	eq(read.findPath(from, to), false)
	-- the last edge (entity 50, index 0) ends at node 9.1: true, arrives true
	read = stubPathApi({ { edgeId = { entity = 40, index = 0 } }, { edgeId = { entity = 50, index = 0 } } },
		{ [50] = { { entity = 8, index = 0 }, { entity = 9, index = 1 } } })
	local r, arrives = read.findPath(from, to)
	eq(r, true)
	eq(arrives, true)
	-- it is seen to end elsewhere: not read (nil), not no way; arrives false kept
	read = stubPathApi({ { edgeId = { entity = 50, index = 0 } } }, { [50] = { { entity = 8, index = 0 }, { entity = 7, index = 2 } } })
	r, arrives = read.findPath(from, to)
	eq(r, nil, "an end not seen at to is unknown, not false")
	eq(arrives, false, "what was seen is kept for the e2e")
	-- the edge not read: nil, arrives nil
	read = stubPathApi({ { edgeId = { entity = 51, index = 0 } } }, {})
	r, arrives = read.findPath(from, to)
	eq(r, nil)
	eq(arrives, nil)
	-- no node of to read (want empty): nil, even with the edge read
	read = stubPathApi({ { edgeId = { entity = 50, index = 0 } } }, { [50] = { { entity = 8, index = 0 }, { entity = 7, index = 2 } } })
	eq(read.pathArrives({ edgeId = { entity = 50, index = 0 } }, { {} }), nil, "to with no node read")
	r, arrives = read.findPath(from, { {} })
	eq(r, nil)
	eq(arrives, nil)
	-- the edge read but its conns give no node (no entity): nil, not false
	read = stubPathApi({ { edgeId = { entity = 50, index = 0 } } }, { [50] = {} })
	eq(read.pathArrives({ edgeId = { entity = 50, index = 0 } }, to), nil, "conns {}")
	r, arrives = read.findPath(from, to)
	eq(r, nil)
	eq(arrives, nil)
	read = stubPathApi({ { edgeId = { entity = 50, index = 0 } } }, { [50] = { {}, {} } })
	eq(read.pathArrives({ edgeId = { entity = 50, index = 0 } }, to), nil, "conns with no entity")
	-- one end read, not one of to: false
	read = stubPathApi({ { edgeId = { entity = 50, index = 0 } } }, { [50] = { {}, { entity = 7, index = 2 } } })
	eq(read.pathArrives({ edgeId = { entity = 50, index = 0 } }, to), false)
	-- the [1] form of a step
	read = stubPathApi({ { { entity = 50, index = 0 }, true } }, { [50] = { { entity = 9, index = 1 }, { entity = 8, index = 0 } } })
	eq(read.findPath(from, to), true)
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
end)

test("findPath: the road's length is the sum of its steps' lengths, nil when one is not read", function()
	local from, to = { { entity = 1, index = 0 } }, { { entity = 9, index = 1 } }
	local function edge(len) return { conns = { { entity = 8, index = 0 }, { entity = 9, index = 1 } }, geometry = { length = len } } end
	local nets = { [40] = { edges = { edge(1000), edge(20.5) } }, [50] = { edges = { edge(3) } } }
	local path = { { edgeId = { entity = 40, index = 1 } }, { { entity = 40, index = 0 }, true }, { edgeId = { entity = 50, index = 0 } } }
	local read = stubPathApi(path, {})
	_G.api.engine.getComponent = function(e, t) return t == 9 and nets[e] or nil end
	local realPrint, logged = print, 0
	print = function() logged = logged + 1 end
	local ok, err = pcall(function()
		local r, arrives, road = read.findPath(from, to)
		eq(r, true)
		eq(arrives, true)
		eq(road, 1023.5)
		-- its end not seen at to: the way is not known to be linked, but its
		-- length is still told
		r, arrives, road = read.findPath(from, { { entity = 7, index = 0 } })
		eq(r, nil)
		eq(arrives, false)
		eq(road, 1023.5)
		eq(logged, 0)
		for _, bad in ipairs({ "x", 0 / 0, -1, math.huge, {} }) do
			nets[40].edges[1].geometry.length = bad
			r, arrives, road = read.findPath(from, to)
			eq(r, true, "the way itself is read")
			eq(road, nil)
		end
		nets[40].edges[1].geometry = nil
		eq((select(3, read.findPath(from, to))), nil)
		nets[40].edges[1] = nil
		eq((select(3, read.findPath(from, to))), nil)
		eq(logged, 1, "told once")
	end)
	print = realPrint
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
	if not ok then error(err, 0) end
end)

test("findPathToAny: one search to every stop's nodes, and which stop it ends at", function()
	local function node(e) return { entity = e, index = 0 } end
	local from = { node(1) }
	-- 3 stops of 32 nodes, the last one's last is where the path ends
	local tos = { {}, {}, {} }
	for i = 1, 3 do
		for k = 1, 32 do tos[i][k] = node(1000 * i + k) end
	end
	local path = { { edgeId = { entity = 50, index = 0 } } }
	local read = stubPathApi(path, { [50] = { node(8), node(3032) } })
	local asked, calls = nil, 0
	_G.api.engine.util.pathfinding.findPathNodeToNode = function(_, to)
		asked, calls = #to, calls + 1
		return path
	end
	local linked, i = read.findPathToAny(from, tos)
	eq(linked, true)
	eq(i, 3)
	eq(calls, 1)
	eq(asked, 96, "no stop is left out for the number of nodes")
	-- either end of the last edge
	read = stubPathApi(path, { [50] = { node(2001), node(8) } })
	eq((select(2, read.findPathToAny(from, tos))), 2)
	-- the end elsewhere, or not read: a way, not known where to
	read = stubPathApi(path, { [50] = { node(8), node(7) } })
	linked, i = read.findPathToAny(from, tos)
	eq(linked, true)
	eq(i, nil)
	read = stubPathApi(path, {})
	linked, i = read.findPathToAny(from, tos)
	eq(linked, true)
	eq(i, nil)
	-- no way; no node to ask for; the call fails
	read = stubPathApi({}, {})
	eq(read.findPathToAny(from, tos), false)
	read = stubPathApi(nil, {})
	eq(read.findPathToAny(from, tos), false)
	eq(read.findPathToAny(from, {}), nil)
	eq(read.findPathToAny(from, { {}, {} }), nil)
	eq(read.findPathToAny({}, tos), nil)
	eq(read.findPathToAny(nil, nil), nil)
	local realPrint = print
	print = function() end
	_G.api.engine.util.pathfinding.findPathNodeToNode = function() error("no") end
	local ok, r = pcall(read.findPathToAny, from, tos)
	print = realPrint
	eq(ok, true)
	eq(r, nil)
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
end)

-- an api whose components are gone at the next read, as in the game after many
-- of them: what was read out of one before (a list, a node's id) then gives
-- other values, with no error. comps[type][entity] = the component.
local function goneApi(comps, path)
	local now, api = 0, nil
	local function wrap(v, at)
		if type(v) ~= "table" then return v end
		local u = newproxy(true)
		local mt = getmetatable(u)
		mt.__index = function(_, k)
			local x = v[k]
			if at ~= now and type(x) == "number" then return 0 end
			if at ~= now and type(x) == "boolean" then return nil end
			return wrap(x, at)
		end
		mt.__len = function() return #v end
		return u
	end
	local function read(v)
		now = now + 1
		return wrap(v, now)
	end
	api = {
		type = { enum = { TransportMode = { BUS = 3 } },
			ComponentType = { STATION = "STATION", STATION_GROUP = "STATION_GROUP", TRANSPORT_NETWORK = "TRANSPORT_NETWORK", LINE = "LINE" },
			NodeId = { new = function(e, i)
				if type(e) ~= "number" or type(i) ~= "number" then error("NodeId.new: no number") end
				return { entity = e, index = i }
			end } },
		engine = {
			getComponent = function(e, t) return read(comps[t] and comps[t][e]) end,
			system = { stationGroupSystem = { getCarriers = function() return read({ {}, { 3 } }) end } },
			util = { pathfinding = { findPathNodeToNode = function() return read(path) end } },
		},
	}
	_G.api = api
	package.loaded[P .. "game_read.lua"] = nil
	return require(P .. "game_read.lua")
end

local function withGoneApi(comps, path, fn)
	local realPrint, logged = print, 0
	print = function() logged = logged + 1 end
	local ok, err = pcall(function() fn(goneApi(comps, path), function() return logged end) end)
	print = realPrint
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
	if not ok then error(err, 0) end
end

test("stopNodes: the nodes are copies, not what the component holds", function()
	local comps = { STATION_GROUP = { [120] = { stations = { 110, 111 } } },
		STATION = { [110] = { terminals = { { vehicleNodeId = { entity = 50, index = 4 } }, {}, { vehicleNodeId = { entity = 50, index = 5 } } } },
			[111] = { terminals = { { vehicleNodeId = { entity = 51, index = 0 } } } } } }
	withGoneApi(comps, nil, function(read, logged)
		local nodes = read.stopNodes(120)
		for _ = 1, 3 do read.comp(110, "STATION") end
		eq(#nodes, 3)
		eq(read.nodeKey(nodes[1]), "50.4")
		eq(read.nodeKey(nodes[2]), "50.5")
		eq(read.nodeKey(nodes[3]), "51.0")
		eq(logged(), 0, "a terminal with no node is nothing to tell")
		-- one whose entity or index is not read is left out
		for _, bad in ipairs({ {}, { entity = 50 }, { index = 1 }, { entity = "x", index = {} } }) do
			comps.STATION[110].terminals[1].vehicleNodeId = bad
			nodes = read.stopNodes(120)
			eq(#nodes, 2)
			eq(read.nodeKey(nodes[1]), "50.5")
		end
		-- no way to copy: not read, never handed on as they are
		for _, how in ipairs({ "new", "NodeId" }) do
			if how == "new" then api.type.NodeId = {} else api.type.NodeId = nil end
			eq(#read.stopNodes(120), 0)
		end
		eq(logged(), 1, "told once")
	end)
end)

test("no value of a component is kept over another read (a line's stops, terminals, a path's steps)", function()
	local function node(e, i) return { entity = e, index = i } end
	local function edge(len, a, b) return { conns = { a, b }, geometry = { length = len } } end
	local function area(x, y) return { position = { x = x, y = y, z = 1 } } end
	local comps = {
		LINE = { [7] = { stops = { { stationGroup = 120, station = 0 }, { stationGroup = 121, station = 1 }, { stationGroup = 120, station = 1 } } } },
		STATION_GROUP = { [120] = { stations = { 110, 111 } }, [121] = { stations = { 112, 113 } } },
		STATION = {
			[110] = { catchmentAreas = { area(1, 2) }, terminals = { { passengersLoad = true }, { passengersUnload = true }, { passengersLoad = false } } },
			[111] = { catchmentAreas = { area(3, 4) }, terminals = { { passengersLoad = true } } },
			[112] = { catchmentAreas = { area(5, 6) } }, [113] = { catchmentAreas = { area(7, 8) } } },
		TRANSPORT_NETWORK = { [40] = { edges = { edge(10, node(1, 0), node(2, 0)), edge(5, node(2, 0), node(3, 0)) } },
			[50] = { edges = { edge(2.5, node(3, 0), node(9, 1)) } } },
	}
	local path = { { edgeId = node(40, 0) }, { node(40, 1), true }, { edgeId = node(50, 0) } }
	withGoneApi(comps, path, function(read, logged)
		local pts, missing = read.lineStopPoints(7)
		eq(missing, 0)
		eq(#pts, 3)
		eq(pts[1].x, 1)
		eq(pts[2].x, 7)
		eq(pts[3].y, 4)
		local st = read.groupTerminals(120)
		eq(#st[1], 3)
		eq(st[1][1].passengers, true)
		eq(st[1][2].passengers, true)
		eq(st[1][3].passengers, false)
		eq(st[1][2].modes[3], true)
		eq(st[2][1].passengers, true)
		local linked, arrives, road = read.findPath({ node(1, 0) }, { node(9, 1) })
		eq(linked, true)
		eq(arrives, true)
		eq(road, 17.5)
		local i
		linked, i = read.findPathToAny({ node(1, 0) }, { { node(8, 0) }, { node(9, 1) } })
		eq(linked, true)
		eq(i, 2)
		eq(logged(), 0)
	end)
end)

test("the path's ends are kept on the home stop (arrives) and in the state command", function()
	local W, g = basic()
	local R = fakeReader(W)
	R.findPath = function(from, to)
		if from[1] == g * 10 then return nil, false end
		return true, true
	end
	local ev = pick.evaluate(100, R, {})
	eq(ev.mode, "new")
	eq(ev.homeStop.path, "unknown", "an end seen elsewhere counts as linked")
	eq(ev.homeStop.arrives.there, false)
	eq(ev.homeStop.arrives.back, true)
	-- the probe's state hands it out
	local ext = loadExt(W)
	ext._test.env.reader = function() return R end
	local res, err = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(err, nil)
	eq(res.homeStop.path, "unknown")
	eq(res.homeStop.arrives.there, false)
	eq(res.homeStop.arrives.back, true)
	-- both ends not read: no arrives table, in the decision or the state
	R.findPath = function() return true, nil end
	ev = pick.evaluate(100, R, {})
	eq(ev.homeStop.path, "ok")
	eq(ev.homeStop.arrives, nil, "no table when there and back are nil")
	res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.homeStop.path, "ok")
	eq(res.homeStop.arrives, nil, "the state hands out no empty arrives")
	-- one end read: the table, the other nil
	R.findPath = function(from) if from[1] == g * 10 then return nil, false end return true, nil end
	ev = pick.evaluate(100, R, {})
	eq(ev.homeStop.arrives.there, false)
	eq(ev.homeStop.arrives.back, nil)
end)

test("replace dialog: onClick then onClose (not the game's order) still replaces once, to be safe", function()
	local REC = {}
	_G.ug_require = function(name)
		if name == "::/gui/menu/dialog_react_util.tl" then return { DialogWindow = REC } end
		error("no " .. name)
	end
	package.loaded[P .. "replace_dialog.lua"] = nil
	local rd = require(P .. "replace_dialog.lua")
	local shown = nil
	local windows = { addWindow = function(r, key, params) shown = params end, removeWindow = function() end }
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 11 }, purchase = 6 } })
	local B = fakeBuilder(W)
	local d = deps(W, B)
	local s = session.open(100, d)
	local function openIt()
		session.press(s, "replace", d)
		local asked = s.confirm
		truthy(rd.open(windows, { title = "t", text = s.confirm.text, ok = "ok", cancel = "cancel" },
			function() session.confirmReplace(s, d, nil, asked) end, function() session.cancelReplace(s) end))
		return shown
	end
	-- "置き換え": onClick, then onClose (the game does not call them in this
	-- order; kept to be safe)
	local p = openIt()
	p.choices[1].onClick()
	p.onClose()
	eq(B.count("replace"), 2, "replaced once, the later onClose does not undo or repeat it")
	eq(s.confirm, nil)
	-- "やめる" the same way: nothing replaced, the question gone
	p = openIt()
	p.choices[2].onClick()
	p.onClose()
	eq(B.count("replace"), 2)
	eq(s.confirm, nil)
	_G.ug_require = nil
end)

test("dialog.lua: the note and result rows keep font-scale-body", function()
	local f = assert(io.open(root .. "/content/gui/industry_worker_bus/dialog.lua"))
	local src = f:read("*a")
	f:close()
	truthy(src:find('textLine(T(n.key, n.values), text.classOf(n.key))', 1, true), "note rows")
	truthy(src:find('textLine(T(s.result.key, s.result.values), text.classOf(s.result.key))', 1, true), "result row")
	truthy(src:find('", iwb-wrap, font-scale-body"', 1, true), "the lines' class")
end)

test("the age read as nil and why puts the why in errors", function()
	local W, g = basic()
	local vs = line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local R = fakeReader(W)
	R.age = function() return nil, "no PURCHASE_TIME" end
	local ev = pick.evaluate(100, R, {})
	eq(ev.existingLine.oldest, nil)
	local found = false
	for _, e in ipairs(ev.errors) do
		if e == "age of vehicle " .. tostring(vs[1].entity) .. " not read: no PURCHASE_TIME" then found = true end
	end
	truthy(found, "the why is in errors")
end)

test("the card's join asks read.isMapEditor", function()
	local f = assert(io.open(root .. "/content/gui/iwb_stop_card.script.lua"))
	local src = f:read("*a")
	f:close()
	truthy(src:find("pick.stopButton(group, read, read.isMapEditor())", 1, true))
end)

-- a stub api for game_build's commands: what is sent, and the answers
local function stubBuildApi(answers)
	local sent = {}
	local function cmd(name) return function(...) local c = { name = name, args = { ... } } sent[#sent + 1] = c return c end end
	_G.api = {
		type = {
			enum = { TransportMode = { BUS = 3 }, Carrier = { ROAD = 1 } },
			ComponentType = { GAME_TIME = 7, VEHICLE_DEPOT = 8 },
			Vec3f = { new = function(x, y, z) return { x = x, y = y, z = z } end },
			LoadConfig = { new = function() return {} end },
			TransportVehiclePart = { new = function() return { part = {} } end },
			TransportVehicleConfig = { new = function() return {} end },
			Clock = { new = function() return { getTime = function() return 0 end } end },
		},
		res = { modelRep = { get = function() return { metadata = { transportVehicle = { compartments = { {} } } } } end } },
		engine = {
			getComponent = function(e, t)
				if t == 7 then return { gameTime = 123456 } end
				if t == 8 and e == answers.depot then return {} end
			end,
			entityExists = function(e) return e == answers.depot or e == 901 end,
			-- (no vehicle.findBestDepotForLine: buyBus must not ask again)
			util = { getWorld = function() return 1 end, getPlayer = function() return 42 end },
		},
		cmd = {
			makeLineCreateCmd = cmd("create"), makeVehicleBuyCmd = cmd("buy"),
			makeVehicleSetLineCmd = cmd("setline"), makeVehicleReplaceCmd = cmd("replace"),
			sendCommand = function(c, cb)
				local a = answers[c.name]
				cb(a and a.res, a and a.ok, a and a.entities)
			end,
		},
	}
	package.loaded[P .. "game_build.lua"] = nil
	package.loaded[P .. "game_read.lua"] = nil
	return require(P .. "game_build.lua"), sent
end

test("game_build: the answers are read as BHP reads them (entities[1][1], resultVehicleEntity, setline sent)", function()
	-- createLine: entities[1][1], else res.resultEntity
	local build = stubBuildApi({ create = { ok = true, entities = { { 555 } } } })
	local got
	build.createLine("n", {}, function(l) got = l end, 100)
	eq(got, 555)
	build = stubBuildApi({ create = { ok = true, res = { resultEntity = 556 } } })
	build.createLine("n", {}, function(l) got = l end, 100)
	eq(got, 556)
	build = stubBuildApi({ create = { ok = false, entities = { { 557 } } } })
	build.createLine("n", {}, function(l, err) got = { l, err } end, 100)
	eq(got[1], nil, "not ok: no line")
	-- buyBus: the vehicle from resultVehicleEntity, then setline to it on the line
	local sent
	build, sent = stubBuildApi({ depot = 900, buy = { ok = true, res = { resultVehicleEntity = 77 } }, setline = { ok = true } })
	local r
	build.buyBus(700, 11, 900, function(ok, why, info) r = { ok, why, info } end)
	eq(r[1], true)
	eq(r[3].vehicle, 77)
	eq(sent[1].name, "buy")
	eq(sent[1].args[1], 42, "the player")
	eq(sent[1].args[2], 900, "the depot")
	eq(sent[1].args[3].vehicles[1].purchaseTime, 123456, "bought at the game time")
	eq(sent[1].args[3].vehicles[1].part.modelId, 11)
	eq(sent[2].name, "setline")
	eq(sent[2].args[1], 77)
	eq(sent[2].args[2], 700)
	eq(sent[2].args[3], 0)
	-- setline refused: "setline"
	build = stubBuildApi({ depot = 900, buy = { ok = true, res = { resultVehicleEntity = 77 } }, setline = { ok = false } })
	build.buyBus(700, 11, 900, function(ok, why) r = { ok, why } end)
	eq(r[2], "setline")
	-- no vehicle in the answer: "refused", no setline sent
	build, sent = stubBuildApi({ depot = 900, buy = { ok = true, res = {} } })
	build.buyBus(700, 11, 900, function(ok, why) r = { ok, why } end)
	eq(r[2], "refused")
	eq(#sent, 1)
	-- the depot is gone, or its id is another thing's now: nothing sent
	build, sent = stubBuildApi({})
	build.buyBus(700, 11, 900, function(ok, why) r = { ok, why } end)
	eq(r[2], "nodepot")
	build.buyBus(700, 11, 901, function(ok, why) r = { ok, why } end)
	eq(r[2], "nodepot")
	eq(#sent, 0)
	-- replaceBus: makeVehicleReplaceCmd on the vehicle
	build, sent = stubBuildApi({ replace = { ok = true } })
	build.replaceBus(77, 12, function(ok) r = ok end)
	eq(r, true)
	eq(sent[1].name, "replace")
	eq(sent[1].args[1], 77)
	_G.api = nil
	package.loaded[P .. "game_build.lua"] = nil
	package.loaded[P .. "game_read.lua"] = nil
end)

test("pick's guarded reads give the read's values, not pcall's true", function()
	-- the industry's stop is found (it was nil, "nocon" with the game's
	-- table.unpack: constructionOf answered true)
	local W, g = basic()
	local ev = pick.evaluate(100, fakeReader(W), {})
	eq(ev.button.shown, true, "not nobus")
	eq(ev.industryStop.group, 120)
	eq(ev.homeStop.group, g)
end)

test("guard.call and guard.wrap keep the values and their count, nils included", function()
	local guard = require(P .. "guard.lua")
	local emitted = 0
	local emit = guard.env.emit
	guard.env.emit = function() emitted = emitted + 1 end
	guard.reset()
	local function pack(...) return { n = select("#", ...), ... } end
	-- call: true and the results
	local got = pack(guard.call("t", function(a, b, c) return c, b, a end, 1, nil, 3))
	eq(got.n, 4, "true and three values")
	eq(got[1], true)
	eq(got[2], 3)
	eq(got[3], nil)
	eq(got[4], 1)
	-- the arguments keep their count, nils in the middle and at the end
	got = pack(guard.call("t", function(...) return select("#", ...) end, nil, 2, nil))
	eq(got[2], 3, "three arguments passed")
	-- wrap: the results without the true
	local w = guard.wrap("t", function(a) return a, nil, "z" end, "fb")
	got = pack(w(7))
	eq(got.n, 3)
	eq(got[1], 7)
	eq(got[2], nil)
	eq(got[3], "z")
	got = pack(guard.wrap("t", function() end, "fb")())
	eq(got.n, 0, "nothing returned gives nothing")
	-- an error: false and the message from call, the fallback from wrap
	local ok, msg = guard.call("t", function() error("boom") end)
	eq(ok, false)
	truthy(tostring(msg):find("boom", 1, true))
	eq(guard.wrap("t2", function() error("boom") end, "fb")(), "fb")
	truthy(emitted >= 1, "the error was logged")
	guard.env.emit = emit
	guard.reset()
end)

------------------------------------------------------------------------
-- the dialog drawn: its buttons, open after close, the mark, the singular note
------------------------------------------------------------------------

-- the dialog.lua module on a fake builtin and react: each widget is its
-- table with _w = its name; useState hands the state the test chose
local function fakeDialog()
	local F = { old = 0, expiredOld = 0, windows = { added = 0 }, events = {}, calls = {} }
	-- only what game_read touches before its pcalls (read.name)
	_G.api = { engine = { util = {} }, gui = { game = {} } }
	local builtin = { type = { Orientation = { Vertical = "V", Horizontal = "H" } } }
	-- builtin.X(params) or builtin.X(react.ref(r), params), as the game's
	setmetatable(builtin, { __index = function(_, k)
		return function(a, b)
			local t = b or a or {}
			if b ~= nil then t._ref = a end
			t._w = k
			return t
		end
	end })
	-- the node refs: the body's useRef (the ComboBox), the wrapper's useRef
	-- (put on the builtin.Window), the body's useSelfRef (the content); get()
	-- gives F.node[ref] (nil: not attached). F.selfAsked counts useSelfRef by
	-- the recipe drawing (the wrapper's read 0 in the game)
	F.node = {}
	F.selfAsked = {}
	local function fakeRef(name)
		local r = { name = name }
		function r:get() return F.node[self] end
		return r
	end
	F.busRef, F.winRef, F.contentRef = fakeRef("bus"), fakeRef("window"), fakeRef("content")
	function F.newState()
		local st = { v = 0, expired = false }
		function st:old()
			if self.expired then F.expiredOld = F.expiredOld + 1; error("state expired") end
			F.old = F.old + 1
			return self.v
		end
		function st:set(v) self.v = v end
		function st:hasExpired() return self.expired end
		return st
	end
	F.state = F.newState()
	-- a recipe's fn with F.drawing set to its name while it runs (which
	-- recipe asked a hook)
	local function drawing(name, fn)
		return function(...)
			local prev = F.drawing
			F.drawing = name
			local a, b = fn(...)
			F.drawing = prev
			return a, b
		end
	end
	local react = {
		RegisterRecipe = function(name, fn) F[name] = drawing(name, fn); return F[name] end,
		RegisterWrapperRecipe = function(name, b, fn) F[name] = drawing(name, fn); return { recipe = name } end,
		useState = function() return F.state end,
		useRef = function() return F.drawing == "IwbDialog" and F.winRef or F.busRef end,
		useSelfRef = function()
			local k = F.drawing or "?"
			F.selfAsked[k] = (F.selfAsked[k] or 0) + 1
			return F.contentRef
		end,
		ref = function(r) return { is_react_ref_info = true, data = r } end,
		onStepTimer = function() end, enqueueJoin = function() end,
		fireEvent = function(target, name, param)
			if F.eventError then error(F.eventError) end
			F.events[#F.events + 1] = { target = target, name = name, param = param }
			F.calls[#F.calls + 1] = "event"
		end,
	}
	_G.ug_require = function(name)
		if name == "::/gui/main/builtin.lua" then return builtin end
		if name == "::/gui/main/react.lua" then return react end
		error("no " .. name)
	end
	local w = F.windows
	function w.removeAllWindows() F.calls[#F.calls + 1] = "remove" end
	function w.addSingletonWindow() w.added = w.added + 1 end
	function w.moveSingletonWindowToFront() end
	function w.removeWindow() end
	F.gameCtx = { windowContainer = { get = function() return { getApi = function() return w end } end } }
	package.loaded[P .. "dialog.lua"] = nil
	F.module = require(P .. "dialog.lua").get()
	-- the body's draw: the children of its BoxLayout
	function F.render() return F.IwbDialogBody({}) end
	function F.buttons()
		local out = {}
		local function walk(n)
			if type(n) ~= "table" then return end
			if n._w == "Button" then out[#out + 1] = n.content.text end
			for _, k in ipairs({ "children", "layout", "content" }) do
				local c = n[k]
				if type(c) == "table" then
					if c._w then walk(c) else for _, x in ipairs(c) do walk(x) end end
				end
			end
		end
		walk(F.render())
		return out
	end
	-- presses the drawn button whose text is key (its onClick, as a click)
	function F.click(key)
		local hit = nil
		local function walk(n)
			if type(n) ~= "table" then return end
			if n._w == "Button" and n.content and n.content.text == key then hit = n end
			for _, k in ipairs({ "children", "layout", "content" }) do
				local c = n[k]
				if type(c) == "table" then
					if c._w then walk(c) else for _, x in ipairs(c) do walk(x) end end
				end
			end
		end
		walk(F.render())
		if not hit then error("no button " .. key) end
		hit.onClick()
	end
	function F.done()
		_G.ug_require = nil
		_G.api = nil
		package.loaded[P .. "dialog.lua"] = nil
		require(P .. "bridge.lua")._reset()
		session._reset()
	end
	return F
end

-- the game's deps swapped for the fakes (dialog.lua hands its deps table out)
local function useWorld(F, W, B)
	local d = deps(W, B or fakeBuilder(W), { view = { show = function() return {} end, clear = function() end } })
	for k, v in pairs(d) do F.module.deps[k] = v end
	F.module.deps.isEditor = nil
	return F.module.deps
end

test("a line's dialog shows バスを追加 and 置き換え, a new one 路線を作る only", function()
	local W = basic()
	local s = session.open(100, deps(W))
	eq(s.ev.mode, "new")
	local row = session.buttonRow(s)
	eq(#row, 1)
	eq(row[1].which, "create")
	eq(row[1].key, "IWB_CREATE")
	eq(row[1].enabled, true)
	-- made: the dialog is the line's now
	local d = deps(W)
	s = session.open(100, d)
	session.press(s, "create", d)
	s = session.current()
	eq(s.ev.mode, "existing")
	row = session.buttonRow(s)
	eq(#row, 2, "add and replace, though create (the first) is hidden")
	eq(row[1].which, "add")
	eq(row[1].class, "primary")
	eq(row[2].which, "replace")
	eq(row[2].class, "secondary")
	eq(row[2].enabled, true)
	-- nostop: no button at all
	local W2 = fresh()
	local a = stop(W2, 100, { 5 })
	W2.noroad[a] = true
	eq(#session.buttonRow(session.open(100, deps(W2))), 0)
	eq(#session.buttonRow(nil), 0)
end)

test("the dialog's body draws the line's two buttons (dialog.lua)", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		local W = basic()
		local d = useWorld(F, W)
		F.module.open(F.gameCtx, 100)
		local b = F.buttons()
		eq(#b, 1)
		eq(b[1], "IWB_CREATE")
		session.press(session.current(), "create", d)
		eq(session.current().ev.mode, "existing")
		b = F.buttons()
		eq(#b, 2, "the line's buttons are drawn")
		eq(b[1], "IWB_ADD")
		eq(b[2], "IWB_REPLACE")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("open after close does not call old() on the closed body's state", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		local W = basic()
		useWorld(F, W)
		F.module.open(F.gameCtx, 100)
		F.render()
		local before = F.state
		F.module.close()
		-- the window is gone: the game expires its body's state
		before.expired = true
		F.state = F.newState()
		F.module.open(F.gameCtx, 100)
		eq(F.expiredOld, 0, "old() on the closed body's state (the game logs a stack traceback)")
		-- the new body redraws again once drawn
		F.render()
		local n = F.old
		F.module.close()
		truthy(F.old > n, "close still redraws the open body")
		-- an expired state is skipped even when its redraw is still set: the
		-- title's × may take the window (and its state) before onClose runs
		F.module.open(F.gameCtx, 100)
		F.render()
		F.state.expired = true
		F.module.close()
		eq(F.expiredOld, 0, "old() on an expired state at close")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("no table literal with calls is handed to ipairs in the mod's Lua", function()
	local p = assert(io.popen("find '" .. root .. "/content' -name '*.lua'"))
	local bad = {}
	for path in p:lines() do
		-- the whole file without comments: the literal may span lines (as
		-- dialog.lua's did)
		local lines = {}
		for line in io.lines(path) do lines[#lines + 1] = (line:gsub("%-%-.*$", "")) end
		local code = table.concat(lines, "\n")
		for args in code:gmatch("ipairs%s*%(%s*(%b{})") do
			if args:find("%(") then bad[#bad + 1] = path:sub(#root + 2) .. ": " .. args:sub(1, 60) end
		end
	end
	p:close()
	eq(#bad, 0, "ipairs over a literal that may hold nil at " .. table.concat(bad, ", "))
end)

test("the mark: a dot on the stop and a ring that follows the camera's distance", function()
	local mark = require(P .. "mark.lua")
	local pts, r = mark.points(100, 200, 5, 1800)
	eq(pts[1].x, 100)
	eq(pts[1].y, 200)
	eq(pts[1].z, 5 + mark.LIFT)
	truthy(math.abs(r - 27) < 1e-9, "1800 -> 27 m")
	truthy(#pts > 50 and #pts <= mark.MAX_POINTS, "a ring of points: " .. #pts)
	-- the ring's points are r (or r + SPACING) from the stop, no gap wider than about SPACING
	for i = 2, #pts do
		local dd = math.sqrt((pts[i].x - 100) ^ 2 + (pts[i].y - 200) ^ 2)
		truthy(math.abs(dd - r) < 1e-6 or math.abs(dd - r - mark.SPACING) < 1e-6, "on a ring: " .. dd)
	end
	truthy(math.abs(pts[2].x - pts[3].x) + math.abs(pts[2].y - pts[3].y) <= mark.SPACING * 1.5, "close together")
	-- near and far: clamped, never over MAX_POINTS
	local _, rNear = mark.points(0, 0, 0, 100)
	eq(rNear, mark.RADIUS_MIN)
	local far, rFar = mark.points(0, 0, 0, 100000)
	eq(rFar, mark.RADIUS_MAX)
	truthy(#far <= mark.MAX_POINTS, "at most MAX_POINTS: " .. #far)
	-- no distance (the camera not read), no position
	local _, rNil = mark.points(0, 0, nil, nil)
	eq(rNil, mark.RADIUS_MIN)
	local nan = 0 / 0
	local _, rNan = mark.points(0, 0, 0, nan)
	eq(rNan, mark.RADIUS_MIN)
	eq(#mark.points(nil, 0, 0, 1800), 0)
end)

-- view.show / view.clear with a stub api that records the calls
local function viewApi(distance)
	local A = { zones = {}, removed = {}, points = 0, cleared = {} }
	local function vec(...) return { ... } end
	_G.api = {
		engine = { util = {} },
		type = { Vec2f = { new = vec }, Vec3f = { new = vec }, Vec4f = { new = vec }, Vec5f = { new = vec } },
		gui = {
			game = {},
			camera = {
				getCameraData = function() return { x = 0, y = 0, z = distance, w = 0, q = 0.9 } end,
				setCameraData = function() end,
			},
			mission = {
				setZoneCircle = function(key, c, r, draw, color, prohibit, anim)
					A.zones[#A.zones + 1] = { key = key, c = c, r = r, draw = draw, color = color, prohibit = prohibit, anim = anim }
				end,
				removeZone = function(key) A.removed[#A.removed + 1] = key end,
			},
		},
		util = { debug = { draw = {
			point = function() A.points = A.points + 1 end,
			clear = function(l) A.cleared[#A.cleared + 1] = l end,
		} } },
	}
	return A
end

test("the mark: one zone circle at the stop, its own key, removed at close", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		eq(F.module.mark.how, "zone", "the zone circle first")
		local A = viewApi(1800)
		local out = F.module.view.show(-941.68, 578.2, 1.19)
		eq(#A.zones, 1, "one circle")
		local z = A.zones[1]
		eq(z.key, "hummer_iwb_mark")
		truthy(z.key ~= "hummer_bhp_hover", "not BHP's key")
		eq(z.c[1], -941.68)
		eq(z.c[2], 578.2)
		truthy(math.abs(z.r - 72) < 1e-9, "1800 -> 72 m: " .. tostring(z.r))
		eq(z.draw, true)
		eq(z.prohibit, false, "building is not prohibited")
		eq(z.anim, false)
		eq(#z.color, 4)
		eq(A.points, 0, "no debug point")
		-- the read port
		eq(out.mark.how, "zone")
		eq(out.mark.drawn, true)
		eq(out.mark.key, "hummer_iwb_mark")
		eq(out.mark.center.x, -941.68)
		eq(out.mark.radius, z.r)
		F.module.view.clear()
		eq(A.removed[1], "hummer_iwb_mark")
		eq(#A.cleared, 0)
		-- near, far, no camera: clamped
		A = viewApi(100)
		eq(F.module.view.show(0, 0, 0).mark.radius, 25)
		A = viewApi(1e6)
		eq(F.module.view.show(0, 0, 0).mark.radius, 200)
		A = viewApi(nil)
		eq(F.module.view.show(0, 0, 0).mark.radius, 25)
		-- the game refuses: drawn false, the why kept, nothing thrown
		A = viewApi(1800)
		_G.api.gui.mission.setZoneCircle = function() error("no zone here") end
		local o = F.module.view.show(0, 0, 0)
		eq(o.mark.drawn, false)
		truthy(tostring(o.mark.why):find("no zone here", 1, true))
		-- through the dialog: close removes the circle
		local W = basic()
		useWorld(F, W)
		F.module.deps.view = F.module.view
		A = viewApi(1800)
		F.module.open(F.gameCtx, 100)
		eq(#A.zones, 1, "open draws the circle")
		eq(session.current().view.mark.how, "zone")
		F.module.close()
		eq(A.removed[#A.removed], "hummer_iwb_mark", "close removes it")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("the mark: MARK.how = points draws mark.lua's ring instead", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		F.module.mark.how = "points"
		local A = viewApi(1800)
		local out = F.module.view.show(10, 20, 5)
		local mark = require(P .. "mark.lua")
		local pts = mark.points(10, 20, 5, 1800)
		eq(A.points, #pts)
		eq(#A.zones, 0, "no zone")
		eq(out.mark.how, "points")
		eq(out.mark.points, #pts)
		eq(out.mark.layer, 1)
		F.module.view.clear()
		eq(A.cleared[1], 1)
		eq(#A.removed, 0)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("a count of 1 takes the _ONE text (en singular), others the plain one", function()
	eq(text.countKey("IWB_DID_ADD", 1), "IWB_DID_ADD_ONE")
	eq(text.countKey("IWB_DID_ADD", 2), "IWB_DID_ADD")
	eq(text.countKey("IWB_DID_ADD", 0), "IWB_DID_ADD")
	eq(text.countKey("IWB_DID_ADD", nil), "IWB_DID_ADD")
	-- through the session: made with 1 bus, then add 1, then replace 1
	local W = basic()
	local d = deps(W)
	local s = session.open(100, d)
	eq(s.count, 1)
	session.press(s, "create", d)
	s = session.current()
	eq(s.result.key, "IWB_DID_CREATE_ONE")
	eq(s.result.values.n, 1)
	eq(text.classOf(s.result.key), "iwb-plain")
	session.press(s, "add", d)
	eq(s.result.key, "IWB_DID_ADD_ONE")
	session.choose(s, nil, 2)
	session.press(s, "add", d)
	eq(s.result.key, "IWB_DID_ADD", "2 buses: the plural text")
	-- strings.json: every _ONE key in en and ja, the en one singular with no
	-- {n}, the ja one the plain key's text
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	local function value(lang, key)
		local block = js:match('"' .. lang .. '"%s*:%s*(%b{})')
		return block and block:match('"' .. key .. '"%s*:%s*"(.-[^\\])"')
	end
	for _, k in ipairs({ "IWB_DID_ADD", "IWB_DID_CREATE", "IWB_DID_REPLACE", "IWB_REPLACE_ASK",
		"IWB_WHY_REFUSED", "IWB_WHY_REPLACE", "IWB_NO_ROAD" }) do
		local en1, ja1, ja = value("en", k .. "_ONE"), value("ja", k .. "_ONE"), value("ja", k)
		truthy(en1, k .. "_ONE in en")
		truthy(not en1:find("{n}", 1, true), k .. "_ONE (en) has no {n}")
		truthy(not en1:find("buses", 1, true) and not en1:find("stops", 1, true), k .. "_ONE (en) singular: " .. en1)
		truthy(ja1, k .. "_ONE in ja")
		if k ~= "IWB_NO_ROAD" then eq(ja1, ja, k .. "_ONE (ja) the same as " .. k) end
		eq(text.classOf(k .. "_ONE"), text.classOf(k), k .. "_ONE's colour")
	end
end)

test("the replace's question takes the _ONE text for 1 bus", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	store.save(100, 50)
	local d = deps(W)
	local s = session.open(100, d)
	eq(s.ev.mode, "existing")
	session.press(s, "replace", d)
	eq(s.confirm.n, 1)
	eq(s.confirm.text, "IWB_REPLACE_ASK_ONE")
end)

test("1 bus replaced, 1 bus not bought: the _ONE texts through the session", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local d = deps(W, fakeBuilder(W))
	local s = session.open(100, d)
	session.press(s, "replace", d)
	session.confirmReplace(s, d)
	eq(s.lastResult.replaced, 1)
	eq(s.result.key, "IWB_DID_REPLACE_ONE")
	-- 2 wanted, 1 bought: 1 not bought
	local B = fakeBuilder(W, { buys = { true, "refused" } })
	d = deps(W, B)
	s = session.open(100, d)
	session.choose(s, nil, 2)
	session.press(s, "add", d)
	eq(s.lastResult.bought, 1)
	eq(s.result.key, "IWB_WHY_REFUSED_ONE")
	eq(s.result.values.n, 1)
	eq(text.classOf(s.result.key), "iwb-warn")
end)

test("the dialog opens right of the middle, off the industry window (iwb.css.lua)", function()
	local rules = {}
	package.preload["::/gui/main/stylesheetutil.lua"] = function()
		return { makeAdder = function(result) return function(sel, props) rules[sel] = props end end }
	end
	package.loaded["::/gui/main/stylesheetutil.lua"] = nil
	local chunk = assert(loadfile(root .. "/content/gui/industry_worker_bus/iwb.css.lua"))
	chunk()
	data()
	local w = rules["Window!iwb-window"]
	eq(w.anchorPoint[1], 1)
	eq(w.anchorPoint[2], 0.5)
	eq(w.margin[2], 30 + 450 + 15, "the entity window's margin and width, and a gap")
	local f = assert(io.open(root .. "/content/gui/industry_worker_bus/dialog.lua"))
	local src = f:read("*a")
	f:close()
	truthy(src:find("initialX = 1, initialY = 0.5", 1, true), "opened at the right edge, middle height")
end)

test("IWB_NO_ROAD: one stop has its own (singular) text", function()
	local W = fresh()
	local a = stop(W, 100, { 5 })
	W.noroad[a] = true
	local notes = pick.notes(pick.evaluate(100, fakeReader(W), {}))
	eq(notes[1].key, "IWB_NO_ROAD_ONE")
	eq(notes[1].values.n, 1)
	eq(text.classOf("IWB_NO_ROAD_ONE"), "iwb-warn")
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	truthy(js:find('"IWB_NO_ROAD_ONE": "Checked 1 bus stop with residents. It is not linked to the industry by road."', 1, true), "en singular")
	truthy(js:find('"IWB_NO_ROAD_ONE": "住人のいるバス停を 1 か所調べましたが、産業まで道路でつながっていません。"', 1, true), "ja, one")
	truthy(js:find('"IWB_NO_ROAD": "Checked {n} bus stops with residents. None is linked to the industry by road."', 1, true), "en")
	truthy(js:find('"IWB_NO_ROAD": "住人のいるバス停を {n} か所調べましたが、産業まで道路でつながっていません。"', 1, true), "ja")
	local n = 0
	for _ in js:gmatch('"IWB_NO_ROAD_ONE"') do n = n + 1 end
	eq(n, 2, "in ja and en")
end)

------------------------------------------------------------------------
-- the section in the stop tab, and what follows "路線を作る"
------------------------------------------------------------------------

test("test_stop_section_shown_for_industry_stop", function()
	local W = basic()
	local b = pick.stopButton(120, fakeReader(W), false)
	eq(b.shown, true)
	eq(b.industry, 100)
	eq(b.why, nil)
	eq(pick.industryOfGroup(120, fakeReader(W)), 100)
end)

test("test_stop_section_hidden_for_town_stop", function()
	local W, g = basic()
	-- a street stop: its station belongs to no construction
	local b = pick.stopButton(g, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "nocon")
	eq(b.industry, nil)
	-- a town's bus station: a construction with no industry in it
	local g2, st2 = stop(W, 500, { 3 })
	W.stationCon[st2] = 600
	W.cons[600] = { stations = { st2 }, subs = { st2 } }
	b = pick.stopButton(g2, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "noindustry")
	eq(b.industry, nil)
end)

test("test_stop_section_only_the_industry_own_stop", function()
	-- a second group of the industry's construction (a truck stop): the
	-- dialog uses group 120, so the section shows in that tab only
	local W = basic()
	W.cons[101].stations = { 110, 111 }
	W.cons[101].subs = { 100, 110, 111 }
	W.stationGroup[111] = 121
	W.stationCon[111] = 101
	W.groups[121] = { stations = { 111 }, bus = false, terms = { { { passengers = false, modes = {} } } }, x = 0, y = 0, z = 0 }
	local b = pick.stopButton(121, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "otherstop")
	eq(pick.stopButton(120, fakeReader(W), false).shown, true)
end)

test("test_stop_section_follows_button_conditions", function()
	local W = basic()
	-- the map editor
	eq(pick.stopButton(120, fakeReader(W), true).why, "editor")
	W.editor = true
	eq(pick.stopButton(120, fakeReader(W)).why, "editor", "asked of the reader when not given")
	W.editor = nil
	-- no workplaces: the industry known, not shown
	W.pcs[100] = { type = 2, capacity = 0 }
	local b = pick.stopButton(120, fakeReader(W), false)
	eq(b.shown, false)
	eq(b.why, "noworkplace")
	eq(b.industry, 100)
end)

test("test_stop_section_not_shown_when_unread", function()
	local W = basic()
	local R = fakeReader(W)
	-- nil, empty, userdata, a negative id
	local ud = newproxy and newproxy() or io.stdout
	for _, g in ipairs({ -1 }) do eq(pick.stopButton(g, R, false).why, "nogroup") end
	eq(pick.stopButton(nil, R, false).why, "nogroup")
	eq(pick.stopButton({}, R, false).why, "nogroup")
	eq(pick.stopButton(ud, R, false).why, "nogroup")
	eq(pick.stopButton(9999, R, false).why, "nogroup", "a group with no station read")
	-- the reads raise or hand back what is not a list
	local bad = fakeReader(W)
	bad.groupStations = function() error("no group") end
	eq(pick.stopButton(120, bad, false).shown, false)
	bad = fakeReader(W)
	bad.groupStations = function() return ud end
	eq(pick.stopButton(120, bad, false).why, "nogroup")
	bad = fakeReader(W)
	bad.constructionOfStation = function() error("no con") end
	eq(pick.stopButton(120, bad, false).why, "nocon")
	bad = fakeReader(W)
	bad.constructionOfStation = nil
	eq(pick.stopButton(120, bad, false).why, "nocon", "the read missing")
	bad = fakeReader(W)
	bad.constructionSubs = function() return ud end
	eq(pick.stopButton(120, bad, false).why, "noindustry")
	bad = fakeReader(W)
	bad.constructionSubs = function() return {} end
	eq(pick.stopButton(120, bad, false).why, "noindustry", "no subconstruction")
	bad = fakeReader(W)
	bad.isIndustry = function() error("no comp") end
	eq(pick.stopButton(120, bad, false).why, "noindustry")
	-- a construction listed twice: looked at once
	W.cons[101].stations = { 110, 110 }
	W.groups[120].stations = { 110, 110 }
	eq(pick.stopButton(120, fakeReader(W), false).industry, 100)
end)

test("test_ext_state_by_group", function()
	local W, g = basic()
	local ext, writes = loadExt(W)
	local ctx = probeCtx()
	local res, err = ext.commands.state.run({ group = 120 }, ctx)
	eq(err, nil)
	eq(res.stopSection.shown, true)
	eq(res.stopSection.industry, 100)
	eq(res.stopSection.group, 120)
	eq(res.industry, 100)
	eq(res.homeStop.group, g, "the industry's decisions as by industry")
	-- a town stop: what the tab decided, no industry's decisions
	res, err = ext.commands.state.run({ group = g }, ctx)
	eq(err, nil)
	eq(res.stopSection.shown, false)
	eq(res.stopSection.why, "nocon")
	eq(res.homeStop, nil)
	eq(res.dialog.open, false)
	-- by industry: no stopSection
	res = ext.commands.state.run({ industry = 100 }, ctx)
	eq(res.stopSection, nil)
	-- both, or neither
	local r2, e2 = ext.commands.state.run({ industry = 100, group = 120 }, ctx)
	eq(r2, nil)
	truthy(e2:find("one of them", 1, true))
	r2, e2 = ext.commands.state.run({}, ctx)
	eq(r2, nil)
	truthy(e2:find("one of them", 1, true))
	eq(#writes, 0, "nothing written")
	eq(ctx.sent, 0)
end)

test("the stop card sits at StationGroupEowExtensionPoint, order 40, the industry tab's is gone", function()
	local chunk = assert(loadfile(root .. "/content/gui/iwb_stop_card.res.lua"))
	chunk()
	local d = data()
	eq(d.type, "react-plugin ::StationGroupEowExtensionPoint")
	eq(d.data.order, 40)
	truthy(d.data.order < 50, "above IPD's card (50)")
	eq(d.data.filePath, "hummer_industry_worker_bus::/gui/iwb_stop_card.script@Plugin")
	eq(d.data.condition, "hummer_industry_worker_bus::/gui/iwb_stop_card.script@condition")
	eq(io.open(root .. "/content/gui/iwb_industry_card.res.lua"), nil, "no section in the industry tab")
	local f = assert(io.open(root .. "/content/gui/iwb_stop_card.script.lua"))
	local src = f:read("*a")
	f:close()
	truthy(src:find("station_group_eow.StationGroupEowExtensionPoint", 1, true))
	-- the button opens the dialog for the industry found, not the group
	truthy(src:find("entityId = entity, gameCtx", 1, true))
	truthy(src:find("local entity = d.industry", 1, true))
end)

test("closesAfter: only a create with the line and every bus", function()
	eq(session.closesAfter({ action = "create", line = 700, bought = 2, wanted = 2 }), true)
	eq(session.closesAfter({ action = "create", line = 0, bought = 1, wanted = 1 }), true)
	eq(session.closesAfter({ action = "create", line = 700, bought = 1, wanted = 2 }), false, "fewer buses")
	eq(session.closesAfter({ action = "create", line = 700, bought = 0, wanted = 1, why = "nodepot" }), false)
	eq(session.closesAfter({ action = "create", why = "linecreate", bought = 0, wanted = 1 }), false)
	eq(session.closesAfter({ action = "create", bought = 1, wanted = 1 }), false, "no line")
	eq(session.closesAfter({ action = "add", line = 700, bought = 1, wanted = 1 }), false)
	eq(session.closesAfter({ action = "replace", line = 700, replaced = 1 }), false)
	eq(session.closesAfter(nil), false)
	eq(session.closesAfter({}), false)
	eq(session.closesAfter(newproxy and newproxy() or io.stdout), false)
end)

-- the dialog on a fake builtin and react, the bridge's writes caught
local function dialogWith(W, B)
	local F = fakeDialog()
	useWorld(F, W, B)
	local bridge = require(P .. "bridge.lua")
	F.rep = nil
	F.savedEnv = bridge.env.setData
	bridge.env.setData = function(key, value)
		if key == require(P .. "proto.lua").REP_KEY then F.rep = value end
		return true
	end
	local done = F.done
	function F.done()
		bridge.env.setData = F.savedEnv
		done()
	end
	return F
end

test("test_create_closes_dialog_and_opens_line_window", function()
	local W = basic()
	local F = dialogWith(W)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		F.calls = {}
		F.click("IWB_CREATE")
		eq(session.current(), nil, "the dialog closed")
		eq(session.count(), 0)
		eq(#F.events, 1, "one event")
		eq(F.events[1].target, nil)
		eq(F.events[1].name, "selectEntity")
		eq(F.events[1].param.entity, 700)
		eq(F.events[1].param.stack, true, "the industry window stays")
		eq(F.calls[1], "remove", "closed first")
		eq(F.calls[#F.calls], "event", "then the line's window")
		-- the read port: lastResult kept after the close
		local r = session.lastResult()
		eq(r.line, 700)
		eq(r.bought, 1)
		eq(r.industry, 100)
		eq(r.closed, true)
		eq(r.lineWindow.sent, true)
		truthy(F.rep, "the bridge wrote")
		eq(F.rep.dialog.open, false)
		eq(F.rep.dialogs, 0)
		eq(F.rep.lastResult.line, 700)
		eq(F.rep.lastResult.lineWindow.sent, true)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("test_create_failure_keeps_dialog", function()
	local cases = {
		{ name = "linecreate", B = function(W) return fakeBuilder(W, { create = false }) end, why = "linecreate" },
		{ name = "noterminal", B = function(W) return fakeBuilder(W, { terminals = false }) end, why = "noterminal" },
		{ name = "refused", B = function(W) return fakeBuilder(W, { buys = { "refused" } }) end, why = "refused" },
		{ name = "nodepot", B = function(W) W.depot = nil return fakeBuilder(W) end, why = "nodepot" },
		{ name = "notime", B = function(W) return fakeBuilder(W, { buys = { "notime" } }) end, why = "notime" },
		{ name = "fewer", count = 2, B = function(W) return fakeBuilder(W, { buys = { true, "refused" } }) end, why = "refused",
			bought = 1 },
	}
	for _, c in ipairs(cases) do
		local W = basic()
		local F = dialogWith(W, c.B(W))
		local ok, err = pcall(function()
			F.module.open(F.gameCtx, 100)
			if c.count then session.choose(session.current(), nil, c.count) end
			F.click("IWB_CREATE")
			local s = session.current()
			truthy(s, c.name .. ": the dialog stays")
			eq(#F.events, 0, c.name .. ": no window opened")
			eq(s.lastResult.why, c.why, c.name)
			truthy(s.result, c.name .. ": the reason shown")
			eq(s.openLine, nil, c.name)
			eq(session.lastResult().why, c.why, c.name)
			if c.bought then eq(session.lastResult().bought, c.bought, c.name) end
			eq(F.rep.dialog.open, true, c.name)
		end)
		F.done()
		if not ok then error(err, 0) end
	end
end)

test("test_add_and_replace_keep_dialog", function()
	local W, g = basic()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	store.save(100, 50)
	local F = dialogWith(W)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		eq(session.current().ev.mode, "existing")
		F.click("IWB_ADD")
		truthy(session.current(), "add keeps the dialog")
		eq(session.lastResult().action, "add")
		eq(#F.events, 0)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("test_last_result_readable_after_close", function()
	-- an answer that comes after the player closed the dialog: no window
	-- opened, the result still read
	local W = basic()
	local B = fakeBuilder(W, nil, true)
	local F = dialogWith(W, B)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		F.click("IWB_CREATE")
		F.module.close()
		B.flush()
		eq(#F.events, 0, "the player closed it: no line window")
		eq(session.lastResult().line, 700)
		eq(session.lastResult().closed, nil)
		-- the snapshot (what the bridge writes) without a dialog
		F.module.close()
		eq(F.rep.lastResult.line, 700)
		eq(F.rep.dialog.open, false)
		-- a later dialog for another industry: the last result keeps its industry
		eq(session.lastResult().industry, 100)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("test_line_window_event_refused_is_reported", function()
	local W = basic()
	local F = dialogWith(W)
	local ok, err = pcall(function()
		F.eventError = "no react here"
		F.module.open(F.gameCtx, 100)
		F.click("IWB_CREATE")
		eq(session.current(), nil, "closed all the same")
		local r = session.lastResult()
		eq(r.lineWindow.sent, false)
		truthy(tostring(r.lineWindow.why):find("no react here", 1, true))
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("an answer that comes later, the dialog open: closed, the line's window opened", function()
	local W = basic()
	local B = fakeBuilder(W, nil, true)
	local F = dialogWith(W, B)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		F.click("IWB_CREATE")
		truthy(session.current(), "open while the answer waits")
		eq(#F.events, 0)
		B.flush()
		eq(session.current(), nil, "closed when the answer came")
		eq(#F.events, 1)
		eq(F.events[1].param.entity, 700)
		eq(session.lastResult().closed, true)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("closed, opened again for the same industry: that dialog closes and the line opens", function()
	local W = basic()
	local B = fakeBuilder(W, nil, true)
	local F = dialogWith(W, B)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		F.click("IWB_CREATE")
		F.module.close()
		F.module.open(F.gameCtx, 100)
		truthy(session.current().busy, "busy until the answer")
		B.flush()
		eq(session.current(), nil, "the dialog shown (opened again) closes")
		eq(#F.events, 1)
		eq(F.events[1].param.entity, 700)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("closed, another industry's dialog open: it stays, no line window", function()
	local W = basic()
	W.industries[200] = { con = 201, x = 50, y = 0 }
	W.cons[201] = { stations = { 210 }, subs = { 200, 210 } }
	W.stationGroup[210] = 220
	W.stationCon[210] = 201
	W.groups[220] = { stations = { 210 }, bus = true, terms = { { { passengers = true, modes = { [3] = true } } } },
		x = 50, y = 0, z = 0, name = "Other stop" }
	W.pcs[200] = { type = 2, capacity = 20 }
	local B = fakeBuilder(W, nil, true)
	local F = dialogWith(W, B)
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		F.click("IWB_CREATE")
		F.module.open(F.gameCtx, 200)
		B.flush()
		truthy(session.current(), "the other industry's dialog stays")
		eq(session.current().industry, 200)
		eq(#F.events, 0)
		eq(session.lastResult().industry, 100)
		eq(session.lastResult().closed, nil)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

-- iwb_stop_card.script.lua on a fake react: the joins run at once, the
-- plugin's states kept across draws
local function fakeStopCard(W)
	local C = { joins = 0 }
	_G.api = { engine = { util = {} }, gui = { game = {} } }
	local builtin = { type = { Orientation = { Vertical = "V", Horizontal = "H" } } }
	setmetatable(builtin, { __index = function(_, k)
		return function(t) t = t or {}; t._w = k; return t end
	end })
	local slots, i = {}, 0
	local function slot(init)
		i = i + 1
		if not slots[i] then slots[i] = { v = init } end
		return slots[i]
	end
	local react = {
		RegisterRecipe = function(name, fn) C[name] = fn; return fn end,
		RegisterWrapperRecipe = function(name, b, fn) return { recipe = name } end,
		RegisterPluginRecipe = function(ep, name, fn) C.ep = ep; C[name] = fn; return fn end,
		useState = function(init)
			local st = slot(init)
			return { old = function() return st.v end, set = function(_, v) st.v = v end, hasExpired = function() return false end }
		end,
		useRef = function(init)
			local st = slot(init)
			return { get = function() return st.v end, set = function(_, v) st.v = v end }
		end,
		enqueueJoin = function(fn) C.joins = C.joins + 1; fn() end,
		onStepTimer = function() end,
		fireEvent = function() end,
	}
	_G.ug_require = function(name)
		if name == "::/gui/main/builtin.lua" then return builtin end
		if name == "::/gui/main/react.lua" then return react end
		if name == "::/gui/main/content_card.tl" then
			return { ContentCard = function(t) t._w = "ContentCard"; return t end,
				makeRecipeAndParam = function(r, p) return { recipe = r, param = p } end }
		end
		if name == "::/gui/entity_window/station_group/station_group_eow.script.tl" then
			return { StationGroupEowExtensionPoint = "SGEP" }
		end
		error("no " .. name)
	end
	local R = fakeReader(W)
	R.log = function() end
	package.loaded[P .. "game_read.lua"] = R
	package.loaded[P .. "dialog.lua"] = nil
	local chunk = assert(loadfile(root .. "/content/gui/iwb_stop_card.script.lua"))
	chunk()
	C.module = data()
	-- one draw of the plugin for a station group (the states kept)
	function C.draw(group)
		i = 0
		return C.IwbStopCard({ entityId = group, gameCtx = {}, ownershipState = "Player" })
	end
	function C.done()
		_G.ug_require = nil
		_G.api = nil
		_G.data = nil
		package.loaded[P .. "game_read.lua"] = nil
		package.loaded[P .. "dialog.lua"] = nil
		require(P .. "bridge.lua")._reset()
		session._reset()
	end
	return C
end

test("the stop card draws the section for the industry's stop only, after its join", function()
	local W, g = basic()
	local C = fakeStopCard(W)
	local ok, err = pcall(function()
		eq(C.ep, "SGEP", "at StationGroupEowExtensionPoint")
		-- first draw: asked in a join, nothing drawn yet
		local out = C.draw(120)
		eq(out._w, "BoxLayout")
		eq(#out.children, 0, "empty until decided")
		eq(C.joins, 1)
		-- next draw: decided, the section for industry 100
		out = C.draw(120)
		eq(out.child._w, "ContentCard")
		eq(out.child.recipeAndParamPermanent.param.entityId, 100, "the dialog opens for the industry, not the group")
		eq(C.joins, 1, "asked once")
		-- a town stop: nothing (not the last group's section), asked once
		out = C.draw(g)
		eq(out.child, nil, "the industry's section is not drawn for another group")
		out = C.draw(g)
		eq(out.child, nil)
		eq(#out.children, 0)
		eq(C.joins, 2)
		-- back to the industry's stop: asked again for that group
		C.draw(120)
		out = C.draw(120)
		eq(out.child.recipeAndParamPermanent.param.entityId, 100)
		-- the condition
		eq(C.module.condition({ ownershipState = "Foreign" }), false)
		eq(C.module.condition({ ownershipState = "None" }), true)
	end)
	C.done()
	if not ok then error(err, 0) end
end)

test("no 足す or 置く in the texts (with 置か・置け・置こ・足さ・足せ)", function()
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	-- "置き換え" is base's word for Replace, not the colloquial 置く: it is
	-- taken out before the search
	local rest = js:gsub("置き換え", "")
	for _, w in ipairs({ "足す", "足し", "足さ", "足せ", "置く", "置い", "置き", "置か", "置け", "置こ" }) do
		eq(rest:find(w, 1, true), nil, w .. " in strings.json")
	end
	truthy(js:find('"IWB_ADD": "バスを追加"', 1, true))
	truthy(js:find('"IWB_ADD": "Add buses"', 1, true))
end)

-- the ja button texts follow base's noun form (base translates Replace as
-- 置き換え, like the dialog's バスを追加), and base's words for the road depot
test("ja texts: 置き換え buttons, 道路車庫, no 入れ替・道路の車庫・建て", function()
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	local ja = assert(js:match('"ja"%s*:%s*(%b{})'), "ja block")
	for _, w in ipairs({ "入れ替", "道路の車庫", "建て" }) do
		eq(ja:find(w, 1, true), nil, w .. " in ja")
	end
	local function val(k)
		return assert(ja:match('"' .. k .. '"%s*:%s*"(.-)",?\n'), k)
	end
	eq(val("IWB_REPLACE"), "置き換え")
	eq(val("IWB_REPLACE_OK"), "置き換え")
	truthy(val("IWB_NODEPOT"):find("道路車庫", 1, true))
	truthy(val("IWB_WHY_NODEPOT"):find("道路車庫", 1, true))
	truthy(val("IWB_WHY_NODEPOT"):find("車庫を設置してから", 1, true))
end)

test("game_read: the stop's construction, its subconstructions, an industry", function()
	-- the engine's vector: a userdata with # and [i]
	local vec = newproxy(true)
	getmetatable(vec).__len = function() return 2 end
	getmetatable(vec).__index = function(_, i) return ({ 100, 110 })[i] end
	_G.api = {
		type = { ComponentType = { CONSTRUCTION = 1, INDUSTRY = 2 } },
		engine = {
			getComponent = function(e, t)
				if t == 1 and e == 101 then return { subconstructions = vec } end
				if t == 2 and e == 100 then return {} end
				return nil
			end,
			system = { streetConnectorSystem = { getConstructionEntityForStation = function(st)
				if st == 110 then return 101 end
				if st == 666 then error("no station") end
				return -1
			end } },
		},
	}
	package.loaded[P .. "game_read.lua"] = nil
	local read = require(P .. "game_read.lua")
	eq(read.constructionOfStation(110), 101)
	eq(read.constructionOfStation(5), nil, "-1: none")
	eq(read.constructionOfStation(666), nil, "an error: none")
	local subs = read.constructionSubs(101)
	eq(#subs, 2)
	eq(subs[1], 100)
	eq(#read.constructionSubs(5), 0)
	eq(read.isIndustry(100), true)
	eq(read.isIndustry(110), false)
	eq(read.isIndustry(nil), false)
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
end)

------------------------------------------------------------------------
-- the dialog's width follows its content (440-600),
-- the ComboBox has a widest size, the title without the industry, and the
-- read port's layout
------------------------------------------------------------------------

local function cssRules()
	local rules = {}
	package.preload["::/gui/main/stylesheetutil.lua"] = function()
		return { makeAdder = function(result) return function(sel, props) rules[sel] = props end end }
	end
	package.loaded["::/gui/main/stylesheetutil.lua"] = nil
	local chunk = assert(loadfile(root .. "/content/gui/industry_worker_bus/iwb.css.lua"))
	chunk()
	data()
	data = nil
	return rules
end

test("the dialog is 440 to 600 wide, the ComboBox at most what 600 has beside the label (iwb.css.lua)", function()
	local rules = cssRules()
	local w = rules["Window!iwb-window"]
	eq(w.minSize[1], 440, "least width")
	eq(w.maxSize[1], 600, "widest: the content may widen it")
	eq(w.minSize[2], -1)
	eq(w.maxSize[2], -1, "the height as the content asks")
	-- still placed by its right edge, so it grows to the left only
	eq(w.anchorPoint[1], 1)
	eq(w.margin[2], 495)
	local pad = rules["Window!iwb-window Window::Content"].padding
	local label = rules["TextView!iwb-label"].minSize[1]
	local bus = rules["ComboBox!iwb-bus"]
	truthy(bus.maxSize, "the ComboBox has a widest size (a long bus name ran past the dialog)")
	eq(bus.maxSize[1], 600 - 8 * 2 - 90 - 10)
	eq(bus.maxSize[2], -1)
	truthy(bus.maxSize[1] + label + pad[2] + pad[4] < w.maxSize[1], "the label, the ComboBox and the padding fit in 600")
	eq(bus.minSize[1], 300, "the least width kept")
	truthy(bus.maxSize[1] >= bus.minSize[1])
end)

test("a line's widest is the content of the widest dialog, from sizes.lua (iwb.css.lua)", function()
	local rules = cssRules()
	local sizes = require(P .. "sizes.lua")
	local wrap = rules["TextView!iwb-wrap"]
	truthy(wrap and wrap.maxSize, "a widest size (a long result ran past the dialog on one line)")
	local pad = rules["Window!iwb-window Window::Content"].padding
	local row = rules["R::Component!iwb-row"].margin
	local inner = rules["Window!iwb-window"].maxSize[1] - pad[2] - pad[4] - row[2] - row[4]
	eq(wrap.maxSize[1], inner)
	eq(wrap.maxSize[1], sizes.TEXT_MAX)
	eq(wrap.maxSize[2], -1, "as high as its lines")
	eq(wrap.minSize, nil, "a short line does not widen the dialog")
	eq(wrap.size, nil)
	-- the classes also on the parts beside a label, the items and the
	-- buttons: they wrap, and none has a widest size
	for _, c in ipairs({ "iwb-text", "iwb-warn", "iwb-grey", "iwb-plain" }) do
		eq(rules["TextView!" .. c].textAutoWrap, true, c)
		eq(rules["TextView!" .. c].maxSize, nil, c)
	end
	eq(rules["TextView!iwb-label"].maxSize, nil)
end)

test("the title is the mod's name only; the industry is the body's first line (ja and en)", function()
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	truthy(js:find('"IWB_TITLE": "Worker bus",', 1, true), "en title")
	truthy(js:find('"IWB_TITLE": "通勤バス",', 1, true), "ja title")
	truthy(js:find('"IWB_INDUSTRY": "Industry: {industry}",', 1, true), "en industry line")
	truthy(js:find('"IWB_INDUSTRY": "産業: {industry}",', 1, true), "ja industry line")
	local F = fakeDialog()
	local savedT = _G._
	_G._ = function(k)
		return ({ IWB_TITLE = "Worker bus", IWB_INDUSTRY = "Industry: {industry}" })[k] or k
	end
	local ok, err = pcall(function()
		local W = basic()
		useWorld(F, W)
		_G.api.engine.util.getEntityName = function(e) return e == 100 and "Whitchurch Cement Plant" or nil end
		F.module.open(F.gameCtx, 100)
		local win = F.IwbDialog({})
		eq(win.title, "Worker bus", "no industry in the title")
		local body = F.render()
		local first = body.children[1]
		eq(first.layout.children[1].text, "Industry: Whitchurch Cement Plant", "the first line names the industry")
		-- nostop: the line is there too (the title no longer names it)
		local W2 = fresh()
		local a = stop(W2, 100, { 5 })
		W2.noroad[a] = true
		useWorld(F, W2)
		F.module.open(F.gameCtx, 100)
		eq(session.current().ev.mode, "nostop")
		eq(F.render().children[1].layout.children[1].text, "Industry: Whitchurch Cement Plant")
	end)
	_G._ = savedT
	F.done()
	if not ok then error(err, 0) end
end)

test("test_dialog_shows_road", function()
	local F = fakeDialog()
	local savedT = _G._
	_G._ = function(k) return k == "IWB_STOP" and "{n} residents, {d} m" or k end
	local ok, err = pcall(function()
		local W = fresh()
		onSale(W, { { id = 11, name = "Bus A", capacity = 30, from = 1940, noise = 40 } })
		local g = roadStop(W, 1, 1234, 15, 2706, 2944)
		useWorld(F, W)
		local function shown()
			F.module.open(F.gameCtx, 100)
			for _, row in ipairs(F.render().children) do
				local t = row.layout and row.layout.children[1].text
				if t and t:match("residents") then return t end
			end
		end
		eq(shown(), "15 residents, 2710 m")
		W.unread[g] = "there"
		eq(shown(), "15 residents, 2940 m")
		-- not read either way: the straight distance
		W.unread[g] = "both"
		eq(shown(), "15 residents, 1230 m")
		-- a line that is there
		line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
		eq(shown(), "15 residents, 1230 m")
		W.unread[g] = "there"
		eq(shown(), "15 residents, 2940 m")
		W.unread[g] = nil
		eq(shown(), "15 residents, 2710 m")
		eq(session.current().ev.mode, "existing")
	end)
	_G._ = savedT
	F.done()
	if not ok then error(err, 0) end
end)

test("the ComboBox carries the body's node ref (the read port's layout)", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		useWorld(F, basic())
		F.module.open(F.gameCtx, 100)
		local combo = nil
		local function walk(n)
			if type(n) ~= "table" then return end
			if n._w == "ComboBox" then combo = n end
			for _, k in ipairs({ "children", "layout", "content" }) do
				local c = n[k]
				if type(c) == "table" then
					if c._w then walk(c) else for _, x in ipairs(c) do walk(x) end end
				end
			end
		end
		walk(F.render())
		truthy(combo, "a ComboBox drawn")
		truthy(combo._ref and combo._ref.is_react_ref_info, "made with react.ref")
		eq(combo._ref.data, F.busRef)
		eq(combo.meta.class, "iwb-bus")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("layout.report: fractions times the viewport, the ComboBox inside or over", function()
	local layout = require(P .. "layout.lua")
	-- fractions (getPosition's unit in other mods' reads): times 4096 x 2048
	-- (fractions exact in binary). The window from 2048 to 4318 with its
	-- right margin (990 at UI scale 2), the content 16 right of its left
	local r = layout.report({ viewport = { w = 4096, h = 2048 },
		window = { x0 = 0.5, y0 = 0.25, x1 = 4318 / 4096, y1 = 0.5 },
		content = { x0 = 2064 / 4096, y0 = 0.26, x1 = 0.75, y1 = 0.49 }, bus = { x0 = 0.55, y0 = 0.3, x1 = 0.7, y1 = 0.32 },
		windowSizeRaw = { x = 0.25, y = 0.25 }, title = "Worker bus", industryLine = "Industry: X" })
	eq(r.unit, "fraction")
	eq(r.content.x0, 2064)
	eq(r.window.x0, 2048)
	eq(r.window.w, 2270)
	eq(r.window.h, 512)
	eq(r.scale, 2, "16 screen px of padding over 8 UI px")
	eq(r.visible.x0, 2048)
	eq(r.visible.x1, 3328, "the window's right edge less its margin x 2")
	eq(r.visible.w, 1280)
	eq(r.windowSizeRaw.x, 0.25, "byId.getSize handed on as the game gave it (unit not known)")
	eq(r.insideOf, "visible")
	eq(r.bus.x1, 0.7 * 4096)
	eq(r.busInside, true)
	eq(r.busOver, 0)
	eq(r.title, "Worker bus")
	eq(r.industryLine, "Industry: X")
	eq(#r.missing, 0)
	-- px as they are; the ComboBox 80 px past the inside of the right edge
	-- (window 3870 - 990 margin - 16 padding = 2864)
	r = layout.report({ viewport = { w = 5120, h = 2160 }, window = { x0 = 2000, y0 = 584, x1 = 3870, y1 = 1216 },
		content = { x0 = 2016, y0 = 600, x1 = 2864, y1 = 1200 }, bus = { x0 = 2300, y0 = 700, x1 = 2944, y1 = 760 } })
	eq(r.unit, "px")
	eq(r.content.w, 848)
	eq(r.busOver, 80)
	eq(r.busInside, false)
	-- within SLACK_PX still inside (the rounding of fractions)
	r = layout.report({ window = { x0 = 2000, y0 = 584, x1 = 3870, y1 = 1216 },
		content = { x0 = 2016, y0 = 600, x1 = 2864, y1 = 1200 }, bus = { x0 = 2300, y0 = 700, x1 = 2864.5, y1 = 760 } })
	eq(r.busInside, true)
	eq(r.busOver, 0.5)
	-- missing parts: no verdict, said which
	r = layout.report({ viewport = { w = 100, h = 100 }, content = { x0 = 0.1, y0 = 0.1, x1 = 0.5, y1 = 0.5 } })
	eq(r.busInside, nil)
	truthy(contains(r.missing, "bus"), "bus missing")
	truthy(not contains(r.missing, "windowSize"), "byId.getSize is no part of the verdict")
	-- fractions without a viewport cannot be made px
	r = layout.report({ content = { x0 = 0.1, y0 = 0.1, x1 = 0.5, y1 = 0.5 } })
	eq(r.content, nil)
	truthy(contains(r.missing, "viewport"))
	-- nothing, nil, NaN: no error
	r = layout.report(nil)
	eq(r.unit, "none")
	r = layout.report({ content = { x0 = 0 / 0, y0 = 0, x1 = 1, y1 = 1 } })
	eq(r.content, nil)
	-- same: within half a px, and the texts
	local a = layout.report({ window = { x0 = 10, y0 = 10, x1 = 890, y1 = 500 }, title = "T" })
	local b = layout.report({ window = { x0 = 10.3, y0 = 10, x1 = 890, y1 = 500 }, title = "T" })
	eq(layout.same(a, b), true)
	b = layout.report({ window = { x0 = 10, y0 = 10, x1 = 1210, y1 = 500 }, title = "T" })
	eq(layout.same(a, b), false, "the window grew")
	b = layout.report({ window = { x0 = 10, y0 = 10, x1 = 890, y1 = 500 }, title = "U" })
	eq(layout.same(a, b), false, "the title changed")
	eq(layout.same(nil, nil), true)
	eq(layout.same(a, nil), false)
end)

test("the read port's layout: measured on the bridge's poll, written only when it changes", function()
	local F = dialogWith(basic())
	local ok, err = pcall(function()
		local bridge = require(P .. "bridge.lua")
		local savedGet = bridge.env.getData
		bridge.env.getData = function() return nil end
		F.module.open(F.gameCtx, 100)
		F.IwbDialog({})
		F.render()
		-- the game: the viewport, the window's size by id, the two nodes
		local sizeAsked = nil
		_G.api.gui.camera = { getSize = function() return { x = 5120, y = 2160 } end }
		_G.api.gui.byId = { getSize = function(id) sizeAsked = id return { x = 0.12, y = 0.2 } end }
		local function node(x0, y0, x1, y1)
			return { getPosition = function(_, gx, gy)
				return { x = gx == 0 and x0 or x1, y = gy == 0 and y0 or y1 }
			end }
		end
		-- the dialog drawn 1984..2896 (scale 2: its inside ends at 2880),
		-- the window's rect 990 past it (the right margin)
		F.node[F.winRef] = node(1984, 584, 2896 + 990, 1216)
		F.node[F.contentRef] = node(2000, 600, 2880, 1200)
		F.node[F.busRef] = node(2300, 700, 2960, 760)
		local writes = 0
		local set = bridge.env.setData
		bridge.env.setData = function(k, v) writes = writes + 1 return set(k, v) end
		bridge.poll(F.gameCtx)
		eq(writes, 1, "the first measure is written")
		eq(sizeAsked, "iwb-dialog")
		local L = F.rep.layout
		truthy(L, "layout in the report")
		eq(L.content.w, 880)
		eq(L.bus.x1, 2960)
		eq(L.busInside, false)
		eq(L.busOver, 80)
		eq(L.windowSizeRaw.x, 0.12, "byId.getSize raw")
		eq(L.insideOf, "visible")
		eq(L.scale, 2)
		eq(L.visible.w, 912)
		eq(L.title, "IWB_TITLE")
		bridge.poll(F.gameCtx)
		bridge.poll(F.gameCtx)
		eq(writes, 1, "nothing changed: no write")
		-- the dialog widened to the left (it grows that way): written again
		F.node[F.winRef] = node(1904, 584, 2976 + 990, 1216)
		F.node[F.contentRef] = node(1920, 600, 2960, 1200)
		bridge.poll(F.gameCtx)
		eq(writes, 2)
		eq(F.rep.layout.busInside, true)
		eq(F.rep.layout.content.w, 1040)
		eq(F.rep.layout.visible.w, 1072)
		-- a node that errors: no error out of the poll, the part missing
		F.node[F.busRef] = { getPosition = function() error("expired") end }
		bridge.poll(F.gameCtx)
		eq(writes, 3)
		truthy(contains(F.rep.layout.missing, "bus"))
		eq(F.rep.layout.busInside, nil)
		-- closed: the layout goes from the report
		F.module.close()
		eq(F.rep.layout, nil, "no layout once closed")
		eq(F.module.measure(), false, "nothing to write after the close")
		bridge.env.getData = savedGet
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("test_ext_state_passes_the_layout", function()
	local W = basic()
	local ext = loadExt(W)
	local proto = require(P .. "proto.lua")
	saveData[proto.REP_KEY] = { dialog = { open = true, industry = 100 }, dialogs = 1,
		layout = { unit = "px", window = { x0 = 1, y0 = 2, x1 = 881, y1 = 500, w = 880, h = 498 }, busInside = true,
			busOver = 0, title = "Worker bus", missing = {}, zero = {} } }
	local res = ext.commands.state.run({ industry = 100 }, probeCtx())
	truthy(res.layout, "layout in state")
	eq(res.layout.window.w, 880)
	eq(res.layout.busInside, true)
	eq(res.layout.title, "Worker bus")
	-- the lists marked as arrays (an empty one is [] in the JSON, not {})
	local ctx = probeCtx()
	local marked = {}
	function ctx.array(t) marked[t] = true return t end
	res = ext.commands.state.run({ industry = 100 }, ctx)
	truthy(marked[res.layout.missing], "missing as an array")
	truthy(marked[res.layout.zero], "zero as an array")
	saveData[proto.REP_KEY] = { dialog = { open = false }, dialogs = 0 }
	res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.layout, nil, "none without a dialog")
	saveData[proto.REP_KEY] = nil
	truthy(proto.COMMANDS.state.description:find("layout", 1, true), "the command's description names it")
end)

test("the layout: an open over an open drops the old nodes, an expired ref is not read, a move writes nothing", function()
	local F = dialogWith(basic())
	local ok, err = pcall(function()
		local bridge = require(P .. "bridge.lua")
		local savedGet = bridge.env.getData
		bridge.env.getData = function() return nil end
		_G.api.gui.camera = { getSize = function() return { x = 5120, y = 2160 } end }
		_G.api.gui.byId = { getSize = function() return { x = 0.12, y = 0.2 } end }
		local reads = 0
		local function node(x0, y0, x1, y1)
			return { getPosition = function(_, gx, gy)
				reads = reads + 1
				return { x = gx == 0 and x0 or x1, y = gy == 0 and y0 or y1 }
			end }
		end
		F.module.open(F.gameCtx, 100)
		F.IwbDialog({})
		F.render()
		F.node[F.winRef] = node(2000, 600, 2880, 1200)
		F.node[F.busRef] = node(2300, 700, 2800, 760)
		local writes = 0
		local set = bridge.env.setData
		bridge.env.setData = function(k, v) writes = writes + 1 return set(k, v) end
		bridge.poll(F.gameCtx)
		eq(writes, 1)
		-- dragged 100 px to the left: same sizes, no write
		F.node[F.winRef] = node(1900, 600, 2780, 1200)
		F.node[F.busRef] = node(2200, 700, 2700, 760)
		bridge.poll(F.gameCtx)
		eq(writes, 1, "a move is not written")
		-- opened again over the open dialog: before the new body is drawn the
		-- old nodes are not read
		F.module.open(F.gameCtx, 100)
		reads = 0
		bridge.poll(F.gameCtx)
		eq(reads, 0, "the old window's nodes not read")
		truthy(contains(F.rep.layout.missing, "bus"), "nothing measured yet")
		-- drawn again: read again; an expired ref is skipped
		F.IwbDialog({})
		F.render()
		F.busRef.hasExpired = function() return true end
		reads = 0
		bridge.poll(F.gameCtx)
		eq(reads, 2, "the window read (2 corners), the expired ComboBox ref not")
		truthy(contains(F.rep.layout.missing, "bus"))
		F.busRef.hasExpired = nil
		bridge.env.getData = savedGet
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("the layout without a ComboBox (no stop): bus missing, no verdict", function()
	local W = fresh()
	local a = stop(W, 100, { 5 })
	W.noroad[a] = true
	local F = dialogWith(W)
	local ok, err = pcall(function()
		local bridge = require(P .. "bridge.lua")
		local savedGet = bridge.env.getData
		bridge.env.getData = function() return nil end
		_G.api.gui.camera = { getSize = function() return { x = 5120, y = 2160 } end }
		F.module.open(F.gameCtx, 100)
		eq(session.current().ev.mode, "nostop")
		F.IwbDialog({})
		F.render()
		F.node[F.winRef] = { getPosition = function(_, gx, gy) return { x = gx == 0 and 2000 or 2880, y = gy == 0 and 600 or 900 } end }
		bridge.poll(F.gameCtx)
		local L = F.rep.layout
		eq(L.window.w, 880)
		truthy(contains(L.missing, "bus"))
		eq(L.busInside, nil)
		bridge.env.getData = savedGet
	end)
	F.done()
	if not ok then error(err, 0) end
end)

------------------------------------------------------------------------
-- the window's rect once came as 0 at all four corners in the game
-- (the wrapper recipe's useSelfRef), went into the verdict, and
-- busInside was false in every case; byId.getSize was about twice the
-- drawn width
------------------------------------------------------------------------

test("a rect with no area is missing (and zero), never in the verdict", function()
	local layout = require(P .. "layout.lua")
	-- the game's read: the window all 0, the ComboBox read right
	local r = layout.report({ viewport = { w = 5120, h = 2160 }, window = { x0 = 0, y0 = 0, x1 = 0, y1 = 0 },
		bus = { x0 = 0.6, y0 = 0.4, x1 = 0.66, y1 = 0.42 }, windowSizeRaw = { x = 0.365, y = 0.222 } })
	eq(r.window, nil, "a 0 rect is no window")
	truthy(contains(r.missing, "window"), "the 0 window in missing")
	truthy(contains(r.zero, "window"), "and named as read with no area")
	eq(r.busInside, nil, "no verdict without the content")
	eq(r.busOver, nil)
	eq(r.insideOf, nil)
	eq(r.unit, "fraction", "the unit from the read rects only")
	eq(r.bus.x1, 0.66 * 5120)
	-- a line (no width) or a flipped rect is no rect either
	eq(select(2, layout.rect({ x0 = 5, y0 = 1, x1 = 5, y1 = 9 })), "zero")
	eq(select(2, layout.rect({ x0 = 9, y0 = 1, x1 = 5, y1 = 9 })), "zero")
	eq(select(2, layout.rect({ x0 = 1, y0 = 9, x1 = 5, y1 = 9 })), "zero")
	eq(select(2, layout.rect(nil)), "unread")
	-- the content when the window is 0: no scale, no visible dialog, no
	-- verdict (the content is no measure of the dialog's inside)
	r = layout.report({ viewport = { w = 5120, h = 2160 }, window = { x0 = 0, y0 = 0, x1 = 0, y1 = 0 },
		content = { x0 = 2000, y0 = 600, x1 = 2860, y1 = 1100 }, bus = { x0 = 2300, y0 = 700, x1 = 2900, y1 = 760 } })
	eq(r.insideOf, nil)
	eq(r.busInside, nil)
	eq(r.busOver, nil)
	eq(r.scale, nil)
	eq(r.visible, nil)
	truthy(contains(r.missing, "scale"), "the scale named missing")
	-- the window's rect holds its right margin (495 UI px, 990 screen px):
	-- the verdict against the window less it, a ComboBox past the inside
	-- stays past however wide the window reads
	r = layout.report({ window = { x0 = 1984, y0 = 584, x1 = 2876 + 990, y1 = 1116 },
		content = { x0 = 2000, y0 = 600, x1 = 2860, y1 = 1100 }, bus = { x0 = 2300, y0 = 700, x1 = 2900, y1 = 760 } })
	eq(r.insideOf, "visible")
	eq(r.busInside, false)
	eq(r.busOver, 40)
	eq(r.window.w, 1882)
	eq(r.visible.x1, 2876)
	eq(#r.zero, 0)
	-- the window read but no content: no verdict
	r = layout.report({ window = { x0 = 1980, y0 = 560, x1 = 3850, y1 = 1120 },
		bus = { x0 = 2300, y0 = 700, x1 = 2900, y1 = 760 } })
	eq(r.busInside, nil, "no verdict from the window alone")
	eq(r.insideOf, nil)
	-- a 0 rect and an unread one differ in zero, so a change is written
	local a = layout.report({ window = { x0 = 0, y0 = 0, x1 = 0, y1 = 0 } })
	local b = layout.report({})
	eq(layout.same(a, b), false, "0 and unread are told apart")
end)

test("nil and userdata in any part give no error and no verdict", function()
	local layout = require(P .. "layout.lua")
	local ud = newproxy and newproxy(true) or io.stdout
	for _, raw in ipairs({ ud, false, 7, "x", { window = ud, content = ud, bus = ud, viewport = ud, windowSizeRaw = ud },
		{ window = { x0 = ud, y0 = 0, x1 = 1, y1 = 1 }, bus = { x0 = 0, y0 = 0, x1 = ud, y1 = 1 },
			viewport = { w = ud, h = 2 }, windowSizeRaw = { x = ud, y = 1 } },
		{ window = { x0 = nil, y0 = 0, x1 = 1, y1 = 1 }, content = {}, bus = { x0 = 1 / 0, y0 = 0, x1 = 2, y1 = 1 } } }) do
		local ok, r = pcall(layout.report, raw)
		truthy(ok, "no error for " .. tostring(raw) .. ": " .. tostring(r))
		eq(r.busInside, nil)
		eq(r.window, nil)
		eq(r.bus, nil)
		eq(r.windowSizeRaw, nil)
		truthy(contains(r.missing, "window") and contains(r.missing, "bus"))
		truthy(layout.same(r, layout.report(raw)), "same with itself")
	end
end)

test("the window's ref is on the builtin.Window, the content's is the body's useSelfRef", function()
	local F = fakeDialog()
	local ok, err = pcall(function()
		useWorld(F, basic())
		F.module.open(F.gameCtx, 100)
		local win = F.IwbDialog({})
		eq(win._w, "Window")
		truthy(win._ref and win._ref.is_react_ref_info, "the Window made with react.ref")
		eq(win._ref.data, F.winRef)
		eq(win.id, "iwb-dialog")
		eq(win.meta.class, "iwb-window")
		eq(F.selfAsked.IwbDialog, nil, "no useSelfRef in the wrapper (it read 0 in the game)")
		F.render()
		truthy((F.selfAsked.IwbDialogBody or 0) >= 1, "the body's own node")
		eq(F.module.nodes().window, F.winRef)
		eq(F.module.nodes().content, F.contentRef)
		eq(F.module.nodes().bus, F.busRef)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("the game's 0 window on the poll: missing; the verdict against the content only", function()
	local F = dialogWith(basic())
	local ok, err = pcall(function()
		local bridge = require(P .. "bridge.lua")
		local savedGet = bridge.env.getData
		bridge.env.getData = function() return nil end
		_G.api.gui.camera = { getSize = function() return { x = 5120, y = 2160 } end }
		_G.api.gui.byId = { getSize = function() return { x = 0.365, y = 0.222 } end }
		local function node(x0, y0, x1, y1)
			return { getPosition = function(_, gx, gy)
				return { x = gx == 0 and x0 or x1, y = gy == 0 and y0 or y1 }
			end }
		end
		F.module.open(F.gameCtx, 100)
		F.IwbDialog({})
		F.render()
		F.node[F.winRef] = node(0, 0, 0, 0)
		F.node[F.busRef] = node(2300, 700, 2900, 760)
		bridge.poll(F.gameCtx)
		local L = F.rep.layout
		truthy(contains(L.missing, "window"), "the 0 window missing")
		truthy(contains(L.zero, "window"))
		eq(L.busInside, nil, "no false from a 0 window")
		eq(L.busOver, nil)
		eq(L.windowSizeRaw.x, 0.365)
		-- the content read, the window still 0: no scale, still no verdict
		F.node[F.contentRef] = node(2000, 600, 2960, 1100)
		bridge.poll(F.gameCtx)
		L = F.rep.layout
		eq(L.insideOf, nil)
		eq(L.busInside, nil)
		eq(L.content.w, 960)
		-- the window read with its right margin (990 screen px past the
		-- drawn edge): the verdict against the drawn edge less the padding
		F.node[F.winRef] = node(1984, 584, 2976 + 990, 1116)
		F.node[F.busRef] = node(2300, 700, 2980, 760)
		bridge.poll(F.gameCtx)
		L = F.rep.layout
		eq(L.insideOf, "visible")
		eq(L.busInside, false, "past the drawn inside, though inside the window's rect")
		eq(L.busOver, 20)
		eq(L.window.w, 1982)
		eq(#L.zero, 0)
		-- getPosition giving userdata-like values without x: no error, missing
		F.node[F.winRef] = { getPosition = function() return newproxy and newproxy() or io.stdout end }
		F.node[F.contentRef] = nil
		local okP = pcall(bridge.poll, F.gameCtx)
		truthy(okP)
		L = F.rep.layout
		truthy(contains(L.missing, "window"))
		eq(L.busInside, nil)
		bridge.env.getData = savedGet
	end)
	F.done()
	if not ok then error(err, 0) end
end)

------------------------------------------------------------------------
-- measured in the game: the content is as wide as its
-- widest child, not as the dialog (SMALL font: content.x1 = bus.x1, so a
-- verdict against it was always "inside"); judged against the window's rect
-- less its right margin instead
------------------------------------------------------------------------

-- the four cases' reads (screen px, 5120 x 2160, UI scale 2), handed to
-- layout.report as the game gave them: fractions of the viewport
local IWB_LAYOUT_CASES = {
	{ name = "ja SMALL", win = { 3250, 5120, 480 }, content = { 3266, 4046, 352 }, bus = { { 3446, 4046 }, { 3446, 4046 } }, drawn = 876 },
	{ name = "ja LARGE", win = { 3090, 5120, 562 }, content = { 3106, 4114, 421 }, bus = { { 3286, 3987 }, { 3286, 3886 } }, drawn = 1037 },
	{ name = "en LARGE", win = { 3185, 5120, 523 }, content = { 3201, 4114, 391 }, bus = { { 3381, 4043 }, { 3381, 3981 } }, drawn = 941 },
	{ name = "en SMALL", win = { 3250, 5120, 446 }, content = { 3266, 4046, 326 }, bus = { { 3446, 4046 }, { 3446, 4046 } }, drawn = 876 },
}
local function iwbLayoutRaw(c, busX0, busX1)
	local VW, VH = 5120, 2160
	local y0 = 1080 - c.win[3] / 2
	local wy1 = y0 + c.win[3]
	local cy1 = wy1 - 16
	local function fr(x0, ya, x1, yb) return { x0 = x0 / VW, y0 = ya / VH, x1 = x1 / VW, y1 = yb / VH } end
	return { viewport = { w = VW, h = VH },
		window = fr(c.win[1], y0, c.win[2], wy1),
		content = fr(c.content[1], cy1 - c.content[3], c.content[2], cy1),
		bus = fr(busX0, cy1 - 60, busX1, cy1 - 20) }
end
local function near(a, b, tol) return type(a) == "number" and math.abs(a - b) <= (tol or 1e-6) end

test("the four cases measured in the game (8 reads): all inside, judged against the drawn dialog", function()
	local layout = require(P .. "layout.lua")
	for _, c in ipairs(IWB_LAYOUT_CASES) do
		for i, b in ipairs(c.bus) do
			local r = layout.report(iwbLayoutRaw(c, b[1], b[2]))
			local what = c.name .. " bus " .. i
			eq(r.unit, "fraction", what)
			truthy(near(r.scale, 2), what .. ": UI scale 2 from the padding, got " .. tostring(r.scale))
			eq(r.insideOf, "visible", what)
			truthy(near(r.visible.x0, c.win[1], 1e-6), what .. ": the drawn left is the window's")
			truthy(near(r.visible.x1, 4130, 1e-6), what .. ": the drawn right, 5120 - 990 (measured 4128 on the frame)")
			-- the drawn width as the frame read it, within the frame's +-3 px
			-- at each edge
			truthy(math.abs(r.visible.w - c.drawn) <= 6, what .. ": drawn width " .. r.visible.w .. " vs frame " .. c.drawn)
			eq(r.busInside, true, what)
			eq(r.busOver, 0, what)
			eq(#r.missing, 0, what)
			truthy(near(r.content.x1, c.content[2], 1e-6), what .. ": the content kept as a record")
		end
	end
end)

test("a ComboBox run past the drawn dialog is over, though the content follows it (SMALL)", function()
	local layout = require(P .. "layout.lua")
	local c = IWB_LAYOUT_CASES[1]
	-- the inside's right edge: 4130 - 16 = 4114. Just inside, then past by
	-- 2 and by 86 with the content grown along (its widest child the bus)
	local r = layout.report(iwbLayoutRaw(c, 3446, 4114))
	eq(r.busInside, true, "at the inside's edge")
	local wide = { name = c.name, win = c.win, content = { c.content[1], 4116, c.content[3] } }
	r = layout.report(iwbLayoutRaw(wide, 3446, 4116))
	eq(r.busInside, false, "2 px past the inside")
	truthy(near(r.busOver, 2, 1e-6), "busOver " .. tostring(r.busOver))
	wide.content[2] = 4200
	r = layout.report(iwbLayoutRaw(wide, 3446, 4200))
	eq(r.busInside, false, "past the drawn dialog, the content as wide as the bus")
	truthy(near(r.busOver, 86, 1e-6))
	truthy(near(r.content.x1, r.bus.x1, 1e-6), "the content no help: it ends where the bus does")
	-- the frame's right edge (4128) is past the inside too
	r = layout.report(iwbLayoutRaw(wide, 3446, 4128))
	eq(r.busInside, false)
end)

test("the margin and padding are the stylesheet's (sizes.lua, one place); an odd scale gives no verdict", function()
	local layout = require(P .. "layout.lua")
	local sizes = require(P .. "sizes.lua")
	local rules = cssRules()
	local w = rules["Window!iwb-window"]
	for i = 1, 4 do eq(w.margin[i], sizes.MARGIN[i], "margin " .. i) end
	eq(w.margin[2], 495)
	local pad = rules["Window!iwb-window Window::Content"].padding
	for i = 1, 4 do eq(pad[i], sizes.PAD) end
	eq(w.minSize[1], sizes.WIN_MIN)
	eq(w.maxSize[1], sizes.WIN_MAX)
	-- the numbers are written once: neither the stylesheet nor layout.lua
	-- holds 495, 8 or 440 of the dialog
	for _, f in ipairs({ "iwb.css.lua", "layout.lua" }) do
		local h = assert(io.open(root .. "/content/gui/industry_worker_bus/" .. f))
		local code = h:read("*a"):gsub("%-%-[^\n]*", "")
		h:close()
		for _, n in ipairs({ "495", "440", "600", "450" }) do
			truthy(not code:find("%f[%d]" .. n .. "%f[%D]"), f .. " holds " .. n)
		end
	end
	-- UI scale 1 and 1.5: the same dialog, the same verdict
	for _, k in ipairs({ 1, 1.5 }) do
		local x0, inner = 1000, 1000 + 440 * k - 8 * k
		local win = { x0 = x0, y0 = 100, x1 = x0 + 440 * k + 495 * k, y1 = 400 }
		local content = { x0 = x0 + 8 * k, y0 = 110, x1 = x0 + 400 * k, y1 = 390 }
		local r = layout.report({ window = win, content = content, bus = { x0 = 1100, y0 = 200, x1 = inner, y1 = 230 } })
		eq(r.scale, k)
		eq(r.busInside, true, "scale " .. k)
		r = layout.report({ window = win, content = content, bus = { x0 = 1100, y0 = 200, x1 = inner + 2, y1 = 230 } })
		eq(r.busInside, false, "scale " .. k)
	end
	-- the content not right of the window, or far right: no scale, no verdict
	for _, dx in ipairs({ 0, -5, 200 }) do
		local r = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 3870, y1 = 400 },
			content = { x0 = 2000 + dx, y0 = 110, x1 = 2800, y1 = 390 }, bus = { x0 = 2100, y0 = 200, x1 = 2200, y1 = 230 } })
		eq(r.scale, nil, "dx " .. dx)
		eq(r.busInside, nil, "dx " .. dx)
		truthy(contains(r.missing, "scale"))
	end
	-- a window narrower than its margins: no visible dialog, no verdict
	local r = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 2900, y1 = 400 },
		content = { x0 = 2016, y0 = 110, x1 = 2800, y1 = 390 }, bus = { x0 = 2100, y0 = 200, x1 = 2200, y1 = 230 } })
	eq(r.visible, nil)
	eq(r.busInside, nil)
	-- same: the visible width and the scale count
	local a = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 3870, y1 = 400 },
		content = { x0 = 2016, y0 = 110, x1 = 2800, y1 = 390 } })
	local b = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 3870, y1 = 400 },
		content = { x0 = 2016, y0 = 110, x1 = 2800, y1 = 390 } })
	eq(layout.same(a, b), true)
	eq(a.visible.w, 880)
	-- the dialog wider by its left edge: the visible width differs (the
	-- content's left moves along, so the scale does not)
	b = layout.report({ window = { x0 = 1900, y0 = 100, x1 = 3870, y1 = 400 },
		content = { x0 = 1916, y0 = 110, x1 = 2800, y1 = 390 } })
	b.window.w, b.window.h = a.window.w, a.window.h
	eq(layout.same(a, b), false, "the visible width is compared")
	-- the scale alone changed (the content's left moved): written again
	b = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 3870, y1 = 400 },
		content = { x0 = 2024, y0 = 110, x1 = 2808, y1 = 390 } })
	b.visible.w = a.visible.w
	eq(layout.same(a, b), false, "the scale is compared")
	-- no visible dialog with a scale: named in missing
	r = layout.report({ window = { x0 = 2000, y0 = 100, x1 = 2900, y1 = 400 },
		content = { x0 = 2016, y0 = 110, x1 = 2800, y1 = 390 } })
	truthy(contains(r.missing, "visible"), "the window narrower than its margins named")
end)

test("iwb.css.lua: sizes.lua not read: the sizes' rules left out, the rest still made", function()
	local savedSizes = package.loaded[P .. "sizes.lua"]
	package.loaded[P .. "sizes.lua"] = nil
	package.preload[P .. "sizes.lua"] = function() error("no require here") end
	local savedPrint = print
	local printed = nil
	print = function(s) printed = s end
	local ok, rules = pcall(cssRules)
	print = savedPrint
	package.preload[P .. "sizes.lua"] = nil
	package.loaded[P .. "sizes.lua"] = savedSizes
	truthy(ok, "no error out of data(): " .. tostring(rules))
	eq(rules["Window!iwb-window"], nil)
	eq(rules["ComboBox!iwb-bus"], nil)
	eq(rules["TextView!iwb-wrap"], nil)
	truthy(rules["TextView!iwb-warn"], "the colours still made")
	truthy(printed and printed:find("sizes.lua not read", 1, true), "said in the log")
end)

test("the replace confirmation's title is the dialog's title (no industry)", function()
	local savedRd = package.loaded[P .. "replace_dialog.lua"]
	local asked = nil
	package.loaded[P .. "replace_dialog.lua"] = {
		open = function(windows, d) asked = d return true end,
		close = function() end, confirm = function() end, shown = function() return false end,
	}
	local F = fakeDialog()
	local savedT = _G._
	_G._ = function(k) return ({ IWB_TITLE = "Worker bus" })[k] or k end
	local ok, err = pcall(function()
		local W = basic()
		local d = useWorld(F, W)
		F.module.open(F.gameCtx, 100)
		session.press(session.current(), "create", d)
		eq(session.current().ev.mode, "existing")
		F.click("IWB_REPLACE")
		truthy(asked, "the confirmation was asked")
		eq(asked.title, "Worker bus")
	end)
	_G._ = savedT
	F.done()
	package.loaded[P .. "replace_dialog.lua"] = savedRd
	if not ok then error(err, 0) end
end)

------------------------------------------------------------------------
-- a depot far from the line
------------------------------------------------------------------------

-- basic() with the game's depot 900 so far (m) from the town's stop, on
-- the side away from the industry (the stop at x = 300, the industry at 0)
local function farWorld(m)
	local W, g = basic()
	W.depots[900] = { x = 300 + (m or 2700), y = 0, con = 901 }
	W.names[900] = "Mill Depot"
	return W, g
end

local function keysOf(s)
	local out = {}
	for _, n in ipairs(s.notes) do out[#out + 1] = n.key end
	return table.concat(out, ",")
end

-- deps with a log and a camera that keep what they are given
local function farDeps(W, B)
	local d = deps(W, B)
	d.logs, d.shown, d.looked, d.cleared = {}, 0, {}, 0
	d.log = function(key, msg) d.logs[#d.logs + 1] = key .. " " .. msg end
	d.view = { show = function() d.shown = d.shown + 1 return { mark = { drawn = true } } end,
		clear = function() d.cleared = d.cleared + 1 end,
		look = function(x, y)
			d.looked[#d.looked + 1] = { x = x, y = y }
			return { sent = { x = x, y = y }, read = { x = x, y = y } }
		end }
	return d
end

test("test_far_depot_from_2000_m_to_the_nearest_stop", function()
	local W, g = farWorld(1999)
	line(W, 50, { g, 120 })
	local function check() return pick.depotCheck(50, 300, 0, fakeReader(W)) end
	eq(check().far, false, "1999 m")
	eq(check().m, 1999)
	W.depots[900].x = 300 + 2000
	eq(check().far, true, "2000 m")
	eq(check().m, 2000)
	eq(check().depot, 900)
	-- just under: told as it is judged, not by the rounded number
	W.depots[900].x = 300 + 1999.9
	eq(check().far, false)
	-- far from the town's stop, near the industry's
	W.depots[900].x = -1900
	eq(check().far, false, "the industry's stop is 1900 m away")
	-- the third stop is the near one
	local g3 = stop(W, 9000, { 1 })
	line(W, 51, { g, 120, g3 })
	W.depots[900].x = 9500
	eq(check().far, true)
	eq(pick.depotCheck(51, 300, 0, fakeReader(W)).far, false, "near the third stop")
	-- none
	W.depot = nil
	eq(check().far, false)
	eq(check().depot, nil)
end)

test("test_far_depot_place_not_read_buys_without_a_note", function()
	local function unread(change)
		local W, g = farWorld()
		line(W, 50, { g, 120 }, nil)
		store.save(100, 50)
		change(W, g)
		local B = fakeBuilder(W)
		local d = farDeps(W, B)
		local s = session.open(100, d)
		eq(keysOf(s), "", "no note")
		truthy(table.concat(s.ev.errors, "\n"):find("depot 900", 1, true), "the read port has it")
		session.press(s, "add", d)
		eq(B.count("buy"), 1, "bought")
		eq(s.lastResult.why, nil)
		eq(#d.logs, 1, "one line in the log")
		truthy(d.logs[1]:find("900", 1, true))
	end
	unread(function(W) W.depots[900].x = nil end)
	unread(function(W, g) W.groups[g].x, W.groups[120].x = nil, nil end)
	-- one stop not read: it may be the near one, so the rest do not make it far
	unread(function(W) W.groups[120].x = nil end)
end)

test("test_far_depot_name", function()
	local W, g = farWorld(2349)
	line(W, 50, { g, 120 })
	store.save(100, 50)
	local s = session.open(100, deps(W))
	eq(keysOf(s), "IWB_FARDEPOT")
	eq(s.notes[1].values.depot, "Mill Depot")
	eq(s.notes[1].values.km, "2.3")
	eq(s.ev.existingLine.farDepot.m, 2349)
	eq(s.ev.existingLine.farDepot.name, "Mill Depot")
	eq(s.ev.existingLine.farDepot.depot, 900)
	eq(session.report(s).notes[1], "IWB_FARDEPOT")
	for _, bad in ipairs({ "?", "", "  " }) do
		W.names[900], W.names[901] = bad, "Road Depot"
		s = session.open(100, deps(W))
		eq(s.notes[1].values.depot, "Road Depot", "the building's name for '" .. bad .. "'")
		W.names[901] = bad
		s = session.open(100, deps(W))
		eq(keysOf(s), "IWB_FARDEPOT_NONAME", "'" .. bad .. "'")
		eq(s.notes[1].values.km, "2.3")
		eq(s.ev.existingLine.farDepot.name, nil)
	end
	eq(text.COLOR.IWB_FARDEPOT, "yellow")
	eq(text.COLOR.IWB_FARDEPOT_NONAME, "yellow")
	-- no depot: today's note alone
	W.depot = nil
	eq(keysOf(session.open(100, deps(W))), "IWB_NODEPOT")
end)

test("test_far_depot_line_there_add_buys_at_once", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local B = fakeBuilder(W)
	local d = farDeps(W, B)
	local s = session.open(100, d)
	eq(keysOf(s), "IWB_FARDEPOT", "told at open")
	eq(session.buttons(s).add.enabled, true)
	session.choose(s, nil, 3)
	session.press(s, "add", d)
	eq(B.count("buy"), 3, "one press buys them all")
	eq(s.lastResult.bought, 3)
	eq(s.lastResult.why, nil)
	eq(#d.logs, 0)
end)

test("test_far_depot_create_keeps_line_buys_nothing_then_add", function()
	local W = farWorld()
	local B = fakeBuilder(W)
	local F = dialogWith(W, B)
	local logs = 0
	F.module.deps.log = function() logs = logs + 1 end
	local ok, err = pcall(function()
		F.module.open(F.gameCtx, 100)
		session.choose(session.current(), nil, 2)
		F.click("IWB_CREATE")
		local s = session.current()
		truthy(s, "the dialog stays")
		eq(B.count("create"), 1)
		eq(B.count("buy"), 0)
		eq(#F.events, 0, "no line window")
		eq(logs, 0, "not a failure: no line in the log")
		eq(keysOf(s), "IWB_FARDEPOT")
		eq(s.result.key, "IWB_WHY_FARDEPOT")
		eq(s.result.values.line, W.lines[700].name)
		eq(s.result.color, "yellow")
		eq(F.rep.lastResult.why, "fardepot")
		eq(F.rep.lastResult.farDepot.depot, 900)
		eq(F.rep.lastResult.farDepot.m, 2700)
		eq(F.rep.lastResult.bought, 0)
		local b = F.buttons()
		eq(table.concat(b, ","), "IWB_FARDEPOT_SHOW,IWB_ADD,IWB_REPLACE", "the show button under the note")
		F.click("IWB_ADD")
		eq(B.count("buy"), 2)
		eq(B.count("create"), 1, "one line")
		eq(session.current().result.key, "IWB_DID_ADD")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

-- a second industry 200 with its own stop 220 at x = 50
local function secondIndustry(W)
	W.industries[200] = { con = 201, x = 50, y = 0 }
	W.cons[201] = { stations = { 210 }, subs = { 200, 210 } }
	W.stationGroup[210] = 220
	W.stationCon[210] = 201
	W.groups[220] = { stations = { 210 }, bus = true, terms = { { { passengers = true, modes = { [3] = true } } } },
		x = 50, y = 0, z = 0, name = "Other stop" }
	W.pcs[200] = { type = 2, capacity = 20 }
end

test("test_far_depot_other_industrys_note_is_no_yes", function()
	local W, g = farWorld()
	secondIndustry(W)
	line(W, 60, { g, 220 })
	store.save(200, 60)
	local B = fakeBuilder(W, nil, true)
	local d = farDeps(W, B)
	local a = session.open(100, d)
	session.press(a, "create", d)
	local b = session.open(200, d)
	eq(b.ev.existingLine.farDepot.depot, 900, "the same depot's note is on the other dialog")
	local ev = b.ev
	B.flush()
	eq(B.count("buy"), 0)
	eq(session.lastResult().why, "fardepot")
	eq(session.lastResult().industry, 100)
	eq(session.current(), b)
	eq(b.ev, ev, "the other dialog is as it was")
	eq(b.result, nil)
	eq(b.lastResult, nil)
	eq(b.busy, false)
end)

test("test_far_depot_closed_before_the_answer", function()
	local W = farWorld()
	local B = fakeBuilder(W, nil, true)
	local d = farDeps(W, B)
	session.press(session.open(100, d), "create", d)
	session.close(d)
	B.flush()
	eq(B.count("buy"), 0)
	truthy(W.lines[700], "the line stays")
	local s = session.open(100, d)
	eq(keysOf(s), "IWB_FARDEPOT")
	session.choose(s, nil, 2)
	session.press(s, "add", d)
	B.flush()
	eq(B.count("buy"), 2)
	eq(#W.lines[700].vehicles, 2, "not twice")
	-- opened again before the answer: that dialog has no yes either
	W = farWorld()
	B = fakeBuilder(W, nil, true)
	d = farDeps(W, B)
	session.press(session.open(100, d), "create", d)
	s = session.open(100, d)
	B.flush()
	eq(B.count("buy"), 0)
	eq(s.result.key, "IWB_WHY_FARDEPOT")
	eq(keysOf(s), "IWB_FARDEPOT")
end)

test("test_far_depot_changed_after_open", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	W.depots[950] = { x = 9000, y = 0 }
	-- near at open, then far; and one far depot at open, then another
	for _, first in ipairs({ 940, 900 }) do
		W.depots[940] = { x = 0, y = 0 }
		W.depot = first
		local B = fakeBuilder(W)
		local d = farDeps(W, B)
		local s = session.open(100, d)
		W.depot = 950
		session.press(s, "add", d)
		eq(B.count("buy"), 0, "the first press does not buy")
		eq(s.result.key, "IWB_WHY_FARDEPOT_ADD")
		eq(s.lastResult.farDepot.depot, 950)
		eq(s.ev.existingLine.farDepot.depot, 950, "the note is the new one's")
		session.press(s, "add", d)
		eq(B.count("buy"), 1, "the second does")
		eq(B.sent[#B.sent].depot, 950)
	end
end)

test("test_far_depot_every_bus_at_the_depot_first_decided", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	W.depots[950] = { x = 0, y = 0 }
	W.bought = function() W.depot = 950 end
	local B = fakeBuilder(W)
	local d = farDeps(W, B)
	local s = session.open(100, d)
	session.choose(s, nil, 3)
	session.press(s, "add", d)
	eq(B.count("buy"), 3)
	for _, c in ipairs(B.sent) do eq(c.depot, 900) end
	-- pulled down after the first: the rest are not bought elsewhere
	W.depot = 900
	W.bought = function() W.depot, W.depots[900] = 950, nil end
	B = fakeBuilder(W)
	d = farDeps(W, B)
	s = session.open(100, d)
	session.choose(s, nil, 3)
	session.press(s, "add", d)
	eq(s.lastResult.bought, 1)
	eq(s.lastResult.why, "nodepot")
	eq(s.result.key, "IWB_WHY_NODEPOT")
end)

test("test_far_depot_replace_is_not_asked", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 }, { models = { 11 }, purchase = 6 } })
	local B = fakeBuilder(W)
	local d = farDeps(W, B)
	local s = session.open(100, d)
	session.press(s, "replace", d)
	session.confirmReplace(s, d)
	eq(B.count("replace"), 2)
	eq(s.lastResult.why, nil)
end)

test("test_show_depot_moves_the_camera_only", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local d = farDeps(W, fakeBuilder(W, nil, true))
	local s = session.open(100, d)
	session.choose(s, 12, 3)
	local ev = s.ev
	-- also while a purchase runs
	session.press(s, "add", d)
	eq(s.busy, true)
	eq(session.showDepot(s, d).sent, true)
	eq(#d.looked, 1)
	eq(d.looked[1].x, 3000)
	eq(d.looked[1].y, 0)
	eq(s.view.depot.depot, 900)
	eq(s.view.depot.sent.x, 3000)
	eq(s.view.depot.read.x, 3000)
	eq(s.view.mark.drawn, true, "the mark's record stays")
	eq(d.shown, 1, "the mark is not drawn again")
	eq(d.cleared, 0)
	eq(s.model, 12)
	eq(s.count, 3)
	eq(s.ev, ev, "nothing decided again")
	eq(session.current(), s)
end)

test("test_show_depot_gone_decides_again", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local d = farDeps(W)
	local s = session.open(100, d)
	session.choose(s, 12, 3)
	W.depots[900], W.depot = nil, nil
	local r = session.showDepot(s, d)
	eq(r.sent, false)
	eq(r.why, "gone")
	eq(#d.looked, 0)
	eq(keysOf(s), "IWB_NODEPOT")
	eq(s.model, 12)
	eq(s.count, 3)
	-- no note, no button: nothing to press
	eq(session.showDepot(s, d).why, "nobutton")
	eq(session.showDepot(nil, d).why, "closed")
	-- its place does not read, or the camera refuses: kept and logged
	W.depot, W.depots[900] = 900, { x = 3000, y = 0 }
	s = session.open(100, d)
	W.depots[900].x = nil
	eq(session.showDepot(s, d).why, "noplace")
	eq(#d.logs, 1)
	W.depots[900].x = 3000
	d.view.look = function() return { error = "no camera" } end
	eq(session.showDepot(s, d).sent, false)
	eq(s.view.depot.error, "no camera")
	eq(#d.logs, 2)
end)

test("test_show_depot_gone_takes_the_far_result_line_away", function()
	-- after "路線を作る" stopped at the far depot
	local W, g = farWorld()
	local d = farDeps(W)
	local s = session.open(100, d)
	session.press(s, "create", d)
	eq(s.result.key, "IWB_WHY_FARDEPOT")
	-- the depot still there: the line stays
	eq(session.showDepot(s, d).sent, true)
	eq(s.result.key, "IWB_WHY_FARDEPOT")
	W.depots[900], W.depot = nil, nil
	eq(session.showDepot(s, d).why, "gone")
	eq(keysOf(s), "IWB_NODEPOT")
	eq(s.result, nil, "it spoke of the depot that is gone")
	eq(s.lastResult.why, "fardepot", "the read port keeps what happened")
	eq(session.lastResult().why, "fardepot")
	-- after "バスを追加" stopped at one
	W, g = farWorld()
	line(W, 50, { g, 120 })
	store.save(100, 50)
	W.depots[950] = { x = 9000, y = 0 }
	d = farDeps(W)
	s = session.open(100, d)
	W.depot = 950
	session.press(s, "add", d)
	eq(s.result.key, "IWB_WHY_FARDEPOT_ADD")
	W.depots[950], W.depot = nil, 900
	eq(session.showDepot(s, d).why, "gone")
	eq(s.result, nil)
	eq(keysOf(s), "IWB_FARDEPOT", "the other far depot's note")
	-- another result stays
	session.press(s, "add", d)
	eq(s.result.key, "IWB_DID_ADD_ONE")
	W.depots[900], W.depot = nil, nil
	eq(session.showDepot(s, d).why, "gone")
	eq(s.result.key, "IWB_DID_ADD_ONE")
end)

test("test_show_depot_gone_while_buying_keeps_the_coming_result", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local B = fakeBuilder(W, nil, true)
	local d = farDeps(W, B)
	local s = session.open(100, d)
	session.press(s, "add", d)
	W.depots[900], W.depot = nil, nil
	eq(session.showDepot(s, d).why, "gone")
	eq(s.busy, true, "the answer is still awaited")
	B.flush()
	eq(s.busy, false)
	eq(s.result.key, "IWB_WHY_NODEPOT")
end)

test("the depot's button on the camera (dialog.lua): x and y alone, the probe's showdepot", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local F = dialogWith(W)
	local ok, err = pcall(function()
		local A = viewApi(1800)
		local sent = {}
		_G.api.gui.camera.setCameraData = function(v) sent[#sent + 1] = v end
		F.module.deps.view = F.module.view
		F.module.open(F.gameCtx, 100)
		sent = {}
		F.click("IWB_FARDEPOT_SHOW")
		eq(#sent, 1, "one move")
		eq(sent[1][1], 3000)
		eq(sent[1][2], 0)
		eq(sent[1][3], 1800, "the distance as it was")
		eq(sent[1][5], 0.9)
		eq(#A.zones, 1, "the stop's mark as it was")
		eq(#A.removed, 0)
		eq(F.rep.view.depot.sent.x, 3000, "written for the read port")
		-- the probe's press runs the same
		local proto = require(P .. "proto.lua")
		eq(proto.check("press", { button = "showdepot" }).button, "showdepot")
		local key = proto.REQ_KEY
		local bridge = require(P .. "bridge.lua")
		local get = bridge.env.getData
		bridge.env.getData = function(k)
			if k == key then return { requests = { { seq = 1, op = "press", args = { button = "showdepot" } } } } end
		end
		bridge.poll(F.gameCtx)
		bridge.env.getData = get
		eq(#sent, 2)
		eq(F.rep.reports[1].result.sent, true)
		eq(F.rep.dialog.open, true)
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("test_ext_state_far_depot", function()
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { models = { 11 }, purchase = 5 } })
	local ext = loadExt(W)
	local res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.existingLine.depot, 900)
	eq(res.existingLine.farDepot.depot, 900)
	eq(res.existingLine.farDepot.m, 2700)
	eq(res.existingLine.farDepot.name, "Mill Depot")
	eq(res.notes[1], "IWB_FARDEPOT")
	W.depots[900].x = 0
	res = ext.commands.state.run({ industry = 100 }, probeCtx())
	eq(res.existingLine.farDepot, nil)
	eq(#res.notes, 0)
end)

test("game_read: where the depot and a line's stops are", function()
	local asked = false
	local function box(x, y) return { bbox = { min = { x = x - 10, y = y - 10 }, max = { x = x + 10, y = y + 10 } } } end
	local comps = {
		[1] = { [900] = {} }, -- VEHICLE_DEPOT
		[2] = { [901] = box(500, 600), [910] = box(70, 80), [31] = box(1, 2), [902] = box(5, 5) }, -- BOUNDING_VOLUME
		[3] = { [50] = { stops = { { stationGroup = 20, station = 1 }, { stationGroup = 21, station = 0 },
			{ stationGroup = 22, station = 0 }, { stationGroup = 23, station = 0 }, { stationGroup = 20, station = -1 } } } }, -- LINE
		[4] = { [20] = { stations = { 29, 30 } }, [21] = { stations = { 31 } }, [22] = { stations = { 32 } },
			[23] = { stations = { 33 } } }, -- STATION_GROUP
		-- 31 to 33: an industry's stations have no catchment area
		[5] = { [29] = { catchmentAreas = { { position = { x = 0, y = 0, z = 0 } } } },
			[30] = { catchmentAreas = { { position = { x = 300, y = 40, z = 0 } } } },
			[31] = { catchmentAreas = {} }, [32] = { catchmentAreas = {} } }, -- STATION
		[6] = { [101] = { transf = { getTransl = function() return { x = 7, y = 8 } end } } }, -- CONSTRUCTION
	}
	_G.api = {
		type = { ComponentType = { VEHICLE_DEPOT = 1, BOUNDING_VOLUME = 2, LINE = 3, STATION_GROUP = 4, STATION = 5,
			CONSTRUCTION = 6 } },
		engine = {
			getComponent = function(e, t) return comps[t][e] end,
			entityExists = function(e) return e == 900 or e == 902 end,
			system = { streetConnectorSystem = {
				getConstructionEntityForDepot = function(d) return d == 900 and 901 or -1 end,
				getConstructionEntityForStation = function(st)
					if st == nil then asked = true end
					return st == 32 and 101 or -1
				end } },
		},
	}
	package.loaded[P .. "game_read.lua"] = nil
	local read = require(P .. "game_read.lua")
	local ok, err = pcall(function()
		eq(read.isDepot(900), true)
		eq(read.isDepot(902), false, "another thing")
		eq(read.isDepot(5), false, "gone")
		eq(read.isDepot(nil), false)
		local x, y, con = read.depotCenter(900)
		eq(x, 500)
		eq(y, 600)
		eq(con, 901)
		eq((read.depotCenter(910)), 70, "no construction: its own box")
		eq((read.depotCenter(5)), nil)
		local p, missing = read.lineStopPoints(50)
		eq(#p, 3)
		eq(p[1].x, 300, "the stop's own station, not the group's first")
		eq(p[1].y, 40)
		eq(p[2].x, 1, "the station's box")
		eq(p[3].x, 7, "its construction's place")
		eq(missing, 2, "a station with no place, a stop with no station")
		eq(asked, false, "the engine is not asked about no station")
		eq(#read.lineStopPoints(5), 0)
		-- a group's place as its stations': the first that has one
		eq((read.stopPos(20)), 0)
		eq((read.stopPos(21)), 1, "the station's box")
		eq((read.stopPos(22)), 7, "its construction's place")
		eq((read.stopPos(23)), nil)
		eq((read.stopPos(5)), nil)
		-- a build without the call: the depot's own box, no error
		_G.api.engine.system.streetConnectorSystem.getConstructionEntityForDepot = nil
		eq((read.depotCenter(910)), 70)
	end)
	_G.api = nil
	package.loaded[P .. "game_read.lua"] = nil
	if not ok then error(err, 0) end
end)

test("every line of the dialog has the widest size; labels, items and buttons have not (dialog.lua)", function()
	-- every TextView drawn, by whether it is a line of its own (the only
	-- part of a row, or straight under the body)
	local function texts(body)
		local lines, parts = {}, {}
		local function part(n)
			if type(n) ~= "table" then return end
			if n._w == "TextView" then parts[#parts + 1] = n return end
			for _, k in ipairs({ "children", "layout", "content", "items", "buttons" }) do
				local c = n[k]
				if type(c) == "table" then
					if c._w then part(c) else for _, x in ipairs(c) do part(x) end end
				end
			end
		end
		for _, row in ipairs(body.children) do
			local cs = row._w == "TextView" and { row } or row.layout.children
			if #cs == 1 and cs[1]._w == "TextView" then lines[#lines + 1] = cs[1] else for _, c in ipairs(cs) do part(c) end end
		end
		return lines, parts
	end
	local function classes(n)
		local out = {}
		for c in n.meta.class:gmatch("[^,%s]+") do out[c] = true end
		return out
	end
	local W, g = farWorld()
	line(W, 50, { g, 120 }, { { entity = 77, models = { 11 }, purchase = 5 } })
	W.ages[77] = { age = "3 years", purchaseTime = 5 }
	local F = dialogWith(W)
	local ok, err = pcall(function()
		_G.api.engine.util.getEntityName = function(e) return e == 100 and "Whitchurch Cement Plant" or nil end
		F.module.open(F.gameCtx, 100)
		local s = session.current()
		local function check(what)
			local lines, parts = texts(F.render())
			local seen = {}
			for _, n in ipairs(lines) do
				local c = classes(n)
				eq(c["iwb-wrap"], true, what .. ": " .. n.text)
				eq(c["font-scale-body"], true, what .. ": " .. n.text)
				seen[n.text] = c
			end
			for _, n in ipairs(parts) do eq(classes(n)["iwb-wrap"], nil, what .. ": " .. n.text) end
			return seen, #parts
		end
		local seen, parts = check("a line's dialog")
		for _, k in ipairs({ "IWB_INDUSTRY", "IWB_STOP", "IWB_LINE", "IWB_LINE_MODEL", "IWB_LINE_OLDEST", "IWB_FARDEPOT" }) do
			truthy(seen[k], k .. " is a line")
			if k ~= "IWB_FARDEPOT" then eq(seen[k]["iwb-text"], true, k) end
		end
		-- 2 labels, 2 buses, 4 counts, the depot's button, the 2 buttons
		eq(parts, 11, "the parts were looked at")
		-- each text of the notes and the results, as either
		local n = 0
		for key, color in pairs(text.COLOR) do
			n = n + 1
			s.notes = { { key = key } }
			s.result = nil
			local note = check("note")
			-- (this one stands beside the label while a bus can be chosen)
			if key ~= "IWB_NO_BUS_MODEL" then eq(note[key][text.CLASS[color]], true, key) end
			s.notes = {}
			s.result = { key = key }
			eq(check("result")[key][text.CLASS[color]], true, key)
		end
		truthy(n > 20)
		-- no bus on sale: grey beside the label as before; a line of its own
		-- when there is no stop
		s.notes, s.result, s.ev.busChoice = { { key = "IWB_NO_BUS_MODEL" } }, nil, { list = {} }
		eq(check("no bus")["IWB_NO_BUS_MODEL"], nil)
		s.ev.mode = "nostop"
		eq(check("no bus, no stop")["IWB_NO_BUS_MODEL"]["iwb-grey"], true)
		-- the dialog's own error can be long too
		s.notes = 5
		local body = F.render()
		truthy(classes(body.children[1])["iwb-wrap"], "the error's line")
	end)
	F.done()
	if not ok then error(err, 0) end
end)

test("the far depot's texts, ja and en", function()
	local f = assert(io.open(root .. "/strings.json"))
	local js = f:read("*a")
	f:close()
	for _, t in ipairs({
		'"IWB_FARDEPOT": "車庫「{depot}」まで約 {km} km あります。近くに車庫を設置し忘れていませんか？"',
		'"IWB_FARDEPOT_NONAME": "車庫まで約 {km} km あります。近くに車庫を設置し忘れていませんか？"',
		'"IWB_FARDEPOT_SHOW": "車庫を見る"',
		'"IWB_FARDEPOT": "The depot \\"{depot}\\" is about {km} km away. Did you forget to build one nearby?"',
		'"IWB_FARDEPOT_NONAME": "The depot is about {km} km away. Did you forget to build one nearby?"',
		'"IWB_FARDEPOT_SHOW": "Show depot"',
	}) do truthy(js:find(t, 1, true), t) end
	-- a name with a pattern's characters goes in as it is
	eq(text.format("「{depot}」{km}", { depot = "50% {km}", km = "2.0" }), "「50% {km}」2.0")
end)

test("no ranged unpack call is left in the mod's Lua", function()
	local p = assert(io.popen("find '" .. root .. "/content' -name '*.lua'"))
	local files = {}
	for line in p:lines() do files[#files + 1] = line end
	p:close()
	truthy(#files > 5, "the mod's files were found")
	local bad = {}
	for _, path in ipairs(files) do
		local n = 0
		for line in io.lines(path) do
			n = n + 1
			local code = " " .. line:gsub("%-%-.*$", "")
			for args in code:gmatch("[^%w_]unpack%s*(%b())") do
				if args:find(",", 1, true) then bad[#bad + 1] = path:sub(#root + 2) .. ":" .. n end
			end
		end
	end
	eq(#bad, 0, "ranged unpack at " .. table.concat(bad, ", "))
end)

test("the whole run passes with the game's table.unpack", function()
	if TF3_UNPACK then return end
	local function sh(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
	local lua = arg[-1] or "luajit"
	print("\n--- the same tests under the game's table.unpack ---")
	io.stdout:flush()
	local r = os.execute(sh(lua) .. " " .. sh(arg[0]) .. " --tf3-unpack")
	print("--- end of that run ---\n")
	truthy(r == 0 or r == true, "a test failed under the game's table.unpack (see the run above)")
end)

print(string.format("\n%d passed, %d failed", passes, failures))
if failures > 0 then os.exit(1) end
