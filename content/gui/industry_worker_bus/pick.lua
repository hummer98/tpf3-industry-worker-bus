-- Industry Worker Bus: what the dialog decides when it opens, in pure Lua.
-- Every game read goes through a reader R (game_read.lua in the game, a fake
-- in tests/run.lua), so the same code runs in the dialog (react's Lua state),
-- in the remote probe's read-only state command (the GUI script's state) and
-- in the unit tests.
--
-- The reader R (each call may give nil when the game does not answer):
--   R.constructionOf(industry) -> construction       R.constructionStations(con) -> {station}
--   R.stationGroup(station) -> group                   R.groupStations(group) -> {station}
--   R.takesBuses(group) -> bool                        R.groupTerminals(group) -> stations[i][j] = {passengers, modes}
--   R.personCapacity(entity) -> {type, capacity}       R.residentialType() -> LandUseType.RESIDENTIAL
--   R.towns() -> {town}                                R.townStations(town) -> {station}
--   R.stopKind(group, station) -> {street, rail, cargoOnly}
--   R.catchables(station) -> {entity}                  R.residents() -> {[home] = n} | nil, why
--   R.industryPos(industry) -> x, y                    R.groupPos(group) -> x, y, z
--   R.stopPos(group) -> x, y (the industry's own stop)
--   R.name(entity) -> string                           R.stopNodes(group) -> {node}
--   R.canFindPath() -> bool                            R.findPath(from, to) -> true | false | nil, arrives, road (m)
--   R.findPathToAny(from, {{node}}) -> true | false | nil, which of them it ends at
--   R.buses() -> {{id, name, capacity, from, noise}}   R.modelIsBus(model) -> bool
--   R.playerLines() -> {line}                          R.linesAt(group) -> {line}
--   R.lineVehicles(line) -> {{entity, models, purchase, first}}
--   R.isLine(entity) -> bool                           R.lineName(line) -> string
--   R.modelName(model) -> string
--   R.lineStopGroups(line) -> {group}                  R.age(vehicle) -> {age, purchaseTime}
--   R.depotFor(line, x, y) -> depot                    R.clockMs() -> ms (optional)
--   R.constructionOfStation(station) -> construction   R.constructionSubs(con) -> {entity}
--   R.isIndustry(entity) -> bool                       R.isDepot(entity) -> bool (session.lua's)
--   R.depotCenter(depot) -> x, y, construction         R.lineStopPoints(line) -> {{x, y}}, how many not read
local consist = require "hummer_industry_worker_bus::/gui/industry_worker_bus/consist.lua"

local pick = {}

-- How many candidates are looked at by road for the town, and how many more
-- for the stop in it (a provisional value, to be set again from the state
-- command's ms). Only a limit on the time: the search mostly ends well before
-- it.
pick.MAX_PATH_CHECKS = 20
-- How much shorter (m) than the straight distance a road may be read: from
-- the industry's stop, and from the industry's middle (its stop not read).
-- Provisional values.
pick.STOP_SPARE = 100
pick.MIDDLE_SPARE = 300
-- A depot this far (m, straight) from the line's nearest stop is far: the
-- player may have forgotten to build one nearby. The game takes any depot the
-- line can be reached from, however far. A provisional value, the same as
-- BHP's.
pick.DEPOT_FAR = 2000
-- A decision slower than this (ms) is logged once.
pick.SLOW_MS = 300

-- t[i] .. t[j], nils included. Not table.unpack(t, i, j): in the game's
-- GUI Lua ("Lua 5.2") it gives the whole table, i and j ignored, and the
-- global unpack is nil (measured 2026-12-08).
local function unpackRange(t, i, j)
	if i > j then return end
	return t[i], unpackRange(t, i + 1, j)
end

-- R[name](...), guarded: nil when R has no such read or it raised an error
-- (a read that fails is a read that gives nothing, as BHP's game_read).
local function call(R, name, ...)
	local f = R[name]
	if type(f) ~= "function" then return nil end
	local packed = { n = 0 }
	local function keep(...)
		packed = { n = select("#", ...), ... }
	end
	keep(pcall(f, ...))
	if not packed[1] then return nil end
	return unpackRange(packed, 2, packed.n)
end

local function list(v)
	return type(v) == "table" and v or {}
end

local function addError(errors, msg)
	for _, e in ipairs(errors) do
		if e == msg then return end
	end
	errors[#errors + 1] = msg
end

------------------------------------------------------------------------
-- 5.1 the industry's own stop
------------------------------------------------------------------------

-- The terminals of a group as a flat list: { station, terminal (0-based, as
-- a line stop has them), passengers, modes (sorted numbers) }.
local function terminalList(terms)
	local out = {}
	for i, st in ipairs(list(terms)) do
		for j, t in ipairs(list(st)) do
			local modes = {}
			for m, on in pairs(type(t) == "table" and type(t.modes) == "table" and t.modes or {}) do
				if on then modes[#modes + 1] = m end
			end
			table.sort(modes)
			out[#out + 1] = { station = i - 1, terminal = j - 1, passengers = type(t) == "table" and t.passengers == true,
				modes = modes }
		end
	end
	return out
end

-- The industry's own stop: the first station group of the industry's
-- construction that buses stop at and that has a terminal for passengers.
-- Returns { group, terminals } or nil and why ("nocon": the construction not
-- read, "nobus": no such group).
function pick.industryStop(industry, R)
	local con = call(R, "constructionOf", industry)
	if type(con) ~= "number" or con < 0 then return nil, "nocon" end
	local seen = {}
	for _, st in ipairs(list(call(R, "constructionStations", con))) do
		local g = call(R, "stationGroup", st)
		if type(g) == "number" and g >= 0 and not seen[g] then
			seen[g] = true
			if call(R, "takesBuses", g) == true then
				local terms = call(R, "groupTerminals", g)
				local flat = terminalList(terms)
				for _, t in ipairs(flat) do
					-- stations: the group's, for the e2e's window --entity
					-- (the stop tab opens by a station, docs/e2e.md)
					if t.passengers then return { group = g, terminals = flat, stations = list(call(R, "groupStations", g)) } end
				end
			end
		end
	end
	return nil, "nobus"
end

------------------------------------------------------------------------
-- 3 the button
------------------------------------------------------------------------

-- Whether the section shows for the industry (the stop tab asks through
-- pick.stopButton): not in the map editor, the industry has a stop buses can
-- use, and it has workplaces (PERSON_CAPACITY). { shown, why = "editor" |
-- "nobus" |
-- "noworkplace" }, and the stop found (nil when none).
function pick.button(industry, R, isEditor)
	-- not given: asked of the game (R.isMapEditor)
	if isEditor == nil then isEditor = call(R, "isMapEditor") == true end
	if isEditor then return { shown = false, why = "editor" }, nil end
	local stop = pick.industryStop(industry, R)
	if not stop then return { shown = false, why = "nobus" }, nil end
	-- workplaces as base's industry window counts them: a PERSON_CAPACITY
	-- with capacity above 0 (industry.tl 177-180, state.addWorkplaces)
	local pc = call(R, "personCapacity", industry)
	if type(pc) ~= "table" or not ((tonumber(pc.capacity) or 0) > 0) then
		return { shown = false, why = "noworkplace" }, stop
	end
	return { shown = true }, stop
end

-- The industry whose own stop (pick.industryStop) is this station group,
-- the other way round from pick.industryStop: the group's stations, the
-- construction of each (streetConnectorSystem.getConstructionEntityForStation,
-- as base's station window asks, station_group.tl 1321 [ソース]), and of its
-- subconstructions the one that is an INDUSTRY. Only an industry whose own
-- stop is this very group counts (an industry with two groups shows the
-- section in one stop tab only, the one its dialog uses). Returns the
-- industry, or nil and why: "nogroup" (no station read), "nocon" (no
-- station of the group belongs to a construction: a town's street stop),
-- "noindustry" (the constructions hold no industry: a town's bus station),
-- "otherstop" (an industry, whose own stop is another group).
function pick.industryOfGroup(group, R)
	local stations = list(call(R, "groupStations", group))
	if #stations == 0 then return nil, "nogroup" end
	local why = "nocon"
	local seenCon, seenInd = {}, {}
	for _, st in ipairs(stations) do
		local con = call(R, "constructionOfStation", st)
		if type(con) == "number" and con >= 0 and not seenCon[con] then
			seenCon[con] = true
			if why == "nocon" then why = "noindustry" end
			for _, sub in ipairs(list(call(R, "constructionSubs", con))) do
				if not seenInd[sub] and call(R, "isIndustry", sub) == true then
					seenInd[sub] = true
					local own = pick.industryStop(sub, R)
					if own and own.group == group then return sub end
					why = "otherstop"
				end
			end
		end
	end
	return nil, why
end

-- Whether the stop tab (the station window's content, also the industry
-- window's stop tab) shows the section for this station group: not in the map
-- editor, the group is an industry's own stop (pick.industryOfGroup), and
-- pick.button's conditions for that industry.
-- { shown, why = "editor" | "nogroup" | "nocon" | "noindustry" |
-- "otherstop" | pick.button's, industry (when found) }.
function pick.stopButton(group, R, isEditor)
	if isEditor == nil then isEditor = call(R, "isMapEditor") == true end
	if isEditor then return { shown = false, why = "editor" } end
	if type(group) ~= "number" or group < 0 then return { shown = false, why = "nogroup" } end
	local industry, why = pick.industryOfGroup(group, R)
	if not industry then return { shown = false, why = why } end
	local b = pick.button(industry, R, false)
	return { shown = b.shown == true, why = b.why, industry = industry }
end

-- The stop tab section's condition (iwb_stop_card.res.lua): what the
-- extension point's params tell without a game call (the condition runs in
-- a recipe body, maybe a worker thread). Not another company's stop
-- (ownershipState "Foreign"; base's useOwnershipStepState gives "Player",
-- "None" or "Foreign", eow_extension_util.tl 5-17 [ソース]). Whether an
-- industry's own stop is "Player" or "None" is not on record, so both
-- pass. The rest is decided in the join (pick.stopButton).
function pick.stopSectionCondition(params)
	if type(params) ~= "table" then return true end
	if params.ownershipState == "Foreign" then return false end
	return true
end

------------------------------------------------------------------------
-- 5.3 the residents of a stop
------------------------------------------------------------------------

-- The people living in the homes a stop's group reaches: the game's
-- getStationCatchables of each station, the ones whose PERSON_CAPACITY
-- type is LandUseType.RESIDENTIAL (nothing else counts as a home: no
-- number fallback), each home once, with its people from the residents map res
-- ({ [home] = n }). res nil (not read) or the enum not read: 0, and the reason
-- in errors.
function pick.residentsOf(group, R, res, errors)
	local RES = call(R, "residentialType")
	if RES == nil then
		addError(errors, "LandUseType.RESIDENTIAL not read: no home counted")
		return 0
	end
	if type(res) ~= "table" then return 0 end
	local seen, n = {}, 0
	for _, st in ipairs(list(call(R, "groupStations", group))) do
		for _, e in ipairs(list(call(R, "catchables", st))) do
			if not seen[e] then
				seen[e] = true
				local pc = call(R, "personCapacity", e)
				if type(pc) == "table" and pc.type ~= nil and pc.type == RES then
					local k = tonumber(res[e]) or 0
					n = n + k
				end
			end
		end
	end
	return n
end

------------------------------------------------------------------------
-- 5.2-5.4 the candidates and the home stop
------------------------------------------------------------------------

local function number(v)
	if type(v) == "number" and v == v and v > -math.huge and v < math.huge then return v end
	return nil
end

local function dist(ax, ay, bx, by)
	if not (number(ax) and number(ay) and number(bx) and number(by)) then return nil end
	local dx, dy = bx - ax, by - ay
	return math.sqrt(dx * dx + dy * dy)
end

-- Where a stop's straight distance to the industry is measured from: { x, y,
-- spare }: the industry's stop, else the industry's middle.
-- spare: how much shorter (m) than that distance the road may still be, as
-- the buses' nodes lie a little beside the place read, and an industry's
-- stop may lie well on the town's side of its middle. nil: neither read.
local function measuredFrom(industry, ownGroup, R, errors)
	local x, y = call(R, "stopPos", ownGroup)
	if number(x) and number(y) then return { x = x, y = y, spare = pick.STOP_SPARE } end
	x, y = call(R, "industryPos", industry)
	if number(x) and number(y) then
		addError(errors, "the industry's stop has no place: straight distances are from the industry's middle")
		return { x = x, y = y, spare = pick.MIDDLE_SPARE }
	end
	return nil
end

-- The straight distance from there (under 1 m counts as 1 m, so that
-- nothing is divided by 0), nil when a place is not read.
local function straightTo(from, x, y)
	local d = from and dist(from.x, from.y, x, y)
	return d and math.max(d, 1) or nil
end

-- The stops of every town that may be the home stop: each group once, buses
-- stop there, a street stop or a station that is no train station, not one
-- only cargo uses; the industry's own group left out. { group, town, name, x,
-- y, z, dist (from the industry's middle), straight (from its stop), floor
-- (its road is taken to be no shorter) }, in the order the towns gave them
-- (nil: a position was not read).
function pick.candidates(industry, ownGroup, R, errors)
	local ix, iy = call(R, "industryPos", industry)
	if not (number(ix) and number(iy)) then
		ix, iy = nil, nil
		addError(errors, "the industry's position not read: the stops have no dist")
	end
	local from = measuredFrom(industry, ownGroup, R, errors)
	local out, seen = {}, {}
	local towns, why = call(R, "towns")
	if type(towns) ~= "table" then
		addError(errors, "towns not read: " .. tostring(why))
		towns = {}
	end
	for _, town in ipairs(towns) do
		for _, st in ipairs(list(call(R, "townStations", town))) do
			local g = call(R, "stationGroup", st)
			if type(g) == "number" and g >= 0 and not seen[g] and g ~= ownGroup then
				seen[g] = true
				if call(R, "takesBuses", g) == true then
					local k = call(R, "stopKind", g, st)
					if type(k) == "table" and (k.street or not k.rail) and not k.cargoOnly then
						local x, y, z = call(R, "groupPos", g)
						local straight = straightTo(from, x, y)
						out[#out + 1] = { group = g, town = town, name = call(R, "name", g) or "?", x = x, y = y, z = z,
							dist = dist(ix, iy, x, y), straight = straight,
							floor = straight and math.max(straight - from.spare, 1) or nil }
					end
				end
			end
		end
	end
	return out
end

-- How good a stop of a town is: its residents over the square of its distance
-- (m). The nearest stop alone is often in the shopping streets, with few
-- homes. Under 1 m counts as 1 m. nil with no distance.
local function scoreOf(residents, d)
	if d == nil then return nil end
	d = math.max(d, 1)
	return residents / (d * d)
end

-- Nearest first in a straight line (the same: the more residents), then the
-- ones whose place was not read, most residents first. What is still the
-- same: by group, so that the pick does not depend on the towns' order.
local function straightOrder(a, b)
	if (a.straight == nil) ~= (b.straight == nil) then return a.straight ~= nil end
	if a.straight ~= b.straight then return a.straight < b.straight end
	if a.residents ~= b.residents then return a.residents > b.residents end
	return a.group < b.group
end

-- Whether a is better than b, both with their road read: for the town, the
-- shorter road; for the stop in the town, the better score.
local function shorterRoad(a, b)
	if a.road ~= b.road then return a.road < b.road end
	if a.residents ~= b.residents then return a.residents > b.residents end
	return a.group < b.group
end
local function betterScore(a, b)
	local sa, sb = scoreOf(a.residents, a.road), scoreOf(b.residents, b.road)
	if sa ~= sb then return sa > sb end
	if a.road ~= b.road then return a.road < b.road end
	return a.group < b.group
end

-- The base game's path search between a stop and the industry's stop,
-- from the stop to the industry's or back. way(group, back) ->
-- linked (true, false = no way, nil = no search or not read), what
-- R.findPath said of the way's end, the road's length (m; nil: not read).
-- Also reach(cands), one search from the industry's stop to all of cands:
-- linked as above, the one it ends at (nil: not known), and those that were
-- asked for (a stop with no nodes read is not).
local function roadSearch(ownGroup, R)
	local can = call(R, "canFindPath") == true
	local own = can and list(call(R, "stopNodes", ownGroup)) or {}
	local read = {}
	local function nodesOf(group)
		if not read[group] then read[group] = list(call(R, "stopNodes", group)) end
		return read[group]
	end
	local function reach(cands)
		local tos, asked = {}, {}
		for _, c in ipairs(#own > 0 and cands or {}) do
			local nodes = nodesOf(c.group)
			if #nodes > 0 then
				tos[#tos + 1] = nodes
				asked[#asked + 1] = c
			end
		end
		if #asked == 0 then return nil, nil, asked end
		local linked, i = call(R, "findPathToAny", own, tos)
		return linked, linked == true and number(i) and asked[i] or nil, asked
	end
	return function(group, back)
		if #own == 0 then return nil end
		local nodes = nodesOf(group)
		if #nodes == 0 then return nil end
		local from, to = nodes, own
		if back then from, to = own, nodes end
		local linked, arrives, road = call(R, "findPath", from, to)
		road = number(road)
		if linked == false or (road and road < 0) then road = nil end
		return linked, arrives, road
	end, reach
end

-- The road (m) between a stop and the industry's stop: the way there, else
-- the way back's (a line that is there, whose stop is not to be chosen).
local function roadOf(group, ownGroup, R)
	local way = roadSearch(ownGroup, R)
	local _, _, road = way(group, false)
	if road == nil then _, _, road = way(group, true) end
	return road
end

-- What pick.homeStop has looked at by road: S.looked, the candidates in the
-- order looked at. Each way is asked for once at most (the slow part).
local function newSearch(ownGroup, R)
	local way, reach = roadSearch(ownGroup, R)
	local S = { looked = {} }
	local there, back = {}, {} -- [candidate] = true once that way was asked

	-- the way back, once; false when there is none
	local function lookBack(c)
		if not back[c] then
			back[c] = true
			local linked, arrives, road = way(c.group, true)
			if arrives ~= nil then
				c.arrives = c.arrives or {}
				c.arrives.back = arrives
			end
			if linked == false then
				c.excluded, c.road, c.path = "noroad", nil, nil
			else
				c.road = c.road or road
				if linked == nil then c.path = "unknown" end
			end
		end
		return c.excluded ~= "noroad"
	end

	function S.has(c) return there[c] == true end

	-- whether nothing is known of its road yet
	function S.open(c) return not there[c] and c.excluded ~= "noroad" end

	-- the one of cands the buses reach from the industry; nil when not known,
	-- or when they reach none, which leaves out all that were asked for (the
	-- industry's own roads are searched, not each town's in vain)
	function S.reach(cands)
		local linked, c, asked = reach(cands)
		if linked == false then
			for _, a in ipairs(asked) do a.excluded = "noroad" end
		end
		return c
	end

	-- the way there; also the way back when its length was not read
	function S.look(c)
		there[c] = true
		S.looked[#S.looked + 1] = c
		c.excluded = nil
		local linked, arrives, road = way(c.group, false)
		if arrives ~= nil then c.arrives = { there = arrives } end
		if linked == false then
			c.excluded = "noroad"
			return
		end
		-- an answer not read counts as linked, as BHP does
		c.path = linked == nil and "unknown" or "ok"
		c.road = road
		if road == nil then lookBack(c) end
	end

	-- the better of c (looked at) and best: the way back is asked only of one
	-- that would win
	function S.better(c, best, isBetter)
		if c.road and (best == nil or isBetter(c, best)) and lookBack(c) then return c end
		return best
	end
	return S
end

-- Whether two candidates are of one town; not when it is not read.
local function sameTown(a, b)
	return a.town ~= nil and a.town == b.town
end

-- The stop whose town is to be taken: again and again the one the buses reach
-- from the industry among all those that can still win (hopeless as in
-- lookThrough), so stops with no road are never looked at one by one. The one
-- reached need not be near, but while there is a road to one that can win, one
-- is reached: which comes first does not change the pick. The stops of the
-- best one's town are passed over (sameTown): a nearer one there changes
-- nothing. When some have their place read (placed), only those: the others
-- are taken only when none of these is linked. Returns the best so far and how
-- many were looked at; lookThrough does what is left (nothing, or the common
-- search was not read, or the limit).
local function reachThrough(S, order, placed, isBetter, hopeless)
	local best, n = nil, 0
	while true do
		local left = {}
		for _, c in ipairs(order) do
			if S.open(c) and (c.straight ~= nil) == placed
				and not (best and (sameTown(c, best) or (placed and hopeless(c, best)))) then
				left[#left + 1] = c
			end
		end
		-- (asked at the limit too: when the rest has no road, nothing was cut)
		local c = #left > 0 and S.reach(left) or nil
		if c == nil or n >= pick.MAX_PATH_CHECKS then return best, n end
		n = n + 1
		S.look(c)
		best = S.better(c, best, isBetter)
	end
end

-- Looks at the candidates of order by road that are not known yet, from best
-- (nil: none yet) on: MAX_PATH_CHECKS at most with the n looked at before, and
-- none past the first that cannot win (hopeless(c, best): order must be such
-- that no later one can either). pass(c, best) (nil: none): those passed over
-- while that one is the best. Those not looked at get their excluded.
-- placed: some candidate of any town has its straight distance. Returns the
-- best, and whether the limit cut the search short.
local function lookThrough(S, order, placed, best, n, isBetter, hopeless, pass)
	while true do
		local c = nil
		for _, o in ipairs(order) do
			if S.open(o) and not (best and pass and pass(o, best)) then
				c = o
				break
			end
		end
		if c == nil then return best, false end
		local why = nil
		if best then
			-- (one whose place is not read cannot be told to lose; it is not
			-- worth a search once another is linked, unless no place is read)
			if placed and c.straight == nil then
				why = "notchecked"
			elseif c.straight ~= nil and hopeless(c, best) then
				why = "far"
			end
		end
		if why == nil and n >= pick.MAX_PATH_CHECKS then why = "limit" end
		if why then
			for _, o in ipairs(order) do
				if S.open(o) then
					o.excluded = why == "far" and o.straight ~= nil and "far" or "notchecked"
				end
			end
			return best, why == "limit"
		end
		n = n + 1
		S.look(c)
		best = S.better(c, best, isBetter)
	end
end

-- When no candidate's road was read: the town of the nearest one not known to
-- have no road (not looked at counts too: the limit does not tell that there
-- is none), and there the best by the straight distance.
local function withoutRoads(order)
	local home, score = nil, nil
	for _, c in ipairs(order) do
		if (c.excluded == nil or c.excluded == "notchecked") and (home == nil or c.town == home.town) then
			local s = scoreOf(c.residents, c.straight)
			-- (order is nearest first, so a tie stays with the one before)
			if home == nil or (s and s > score) then home, score = c, s end
		end
	end
	if home then home.excluded, home.path = nil, home.path or "unknown" end
	return home
end

-- The home stop: first the town, the one with the stop the shortest road from
-- the industry, however few live there (a stop just across the water is near
-- in a straight line only, and how many people a town has does not decide how
-- many come to work); then the stop of that town with the most residents for
-- its road (scoreOf). Only stops with 1 resident or more, linked by road both
-- ways. Only those the buses reach from the industry are looked at
-- (reachThrough). A road is no shorter than the straight line, so most are not
-- looked at at all. Returns home (or nil), the candidates (those looked at in
-- that order, then the rest, nearest first) with their residents, road (read
-- ones), score (the home stop's town's) and excluded ("noresidents", "noroad",
-- "far" = cannot win, "notchecked"; nil for the one taken and those that
-- lost), how many were looked at by road one by one, and whether
-- MAX_PATH_CHECKS cut the search short.
function pick.homeStop(industry, ownGroup, R, res, errors)
	local cands = pick.candidates(industry, ownGroup, R, errors)
	local order = {}
	for _, c in ipairs(cands) do
		c.residents = pick.residentsOf(c.group, R, res, errors)
		if c.residents >= 1 then order[#order + 1] = c else c.excluded = "noresidents" end
	end
	table.sort(order, straightOrder)
	local S = newSearch(ownGroup, R)
	-- the town
	local placed = order[1] ~= nil and order[1].straight ~= nil
	local function tooFar(c, best) return c.floor > math.max(best.road, 1) end
	local home, n = reachThrough(S, order, placed, shorterRoad, tooFar)
	local capped = false
	home, capped = lookThrough(S, order, placed, home, n, shorterRoad, tooFar, sameTown)
	if home then
		-- the stop in it
		local known, left = {}, {}
		for _, c in ipairs(order) do
			if c.town == home.town then
				if not S.has(c) then left[#left + 1] = c elseif c.road then known[#known + 1] = c end
			end
		end
		table.sort(known, betterScore)
		for _, c in ipairs(known) do home = S.better(c, home, betterScore) end
		table.sort(left, function(a, b)
			local la, lb = scoreOf(a.residents, a.floor), scoreOf(b.residents, b.floor)
			if la and lb and la ~= lb then return la > lb end
			return straightOrder(a, b)
		end)
		local town, cappedHere = home.town, false
		home, cappedHere = lookThrough(S, left, placed, home, 0, betterScore, function(c, best)
			return scoreOf(c.residents, c.floor) < scoreOf(best.residents, best.road)
		end)
		capped = capped or cappedHere
		for _, c in ipairs(order) do
			if c.town == town and c.road then c.score = scoreOf(c.residents, c.road) end
		end
	else
		home = withoutRoads(order)
		if home then addError(errors, "no road's length read: the stop is picked by the straight distance") end
	end
	local out, rest = {}, {}
	for _, c in ipairs(S.looked) do out[#out + 1] = c end
	for _, c in ipairs(cands) do
		if not S.has(c) then rest[#rest + 1] = c end
	end
	table.sort(rest, straightOrder)
	for _, c in ipairs(rest) do out[#out + 1] = c end
	return home, out, #S.looked, capped
end

------------------------------------------------------------------------
-- 4.4 the line already there
------------------------------------------------------------------------

local function set(xs)
	local out = {}
	for _, x in ipairs(list(xs)) do out[x] = true end
	return out
end

-- A line's buses: its vehicles one of whose models is a bus model
-- (transportModes has BUS; R.modelIsBus).
local function busesOf(line, R)
	local out = {}
	for _, v in ipairs(list(call(R, "lineVehicles", line))) do
		local isBus = false
		for _, m in ipairs(list(v.models)) do
			if call(R, "modelIsBus", m) == true then isBus = true end
		end
		if isBus then out[#out + 1] = v end
	end
	return out
end
pick.busesOf = busesOf

-- The workers' bus line of an industry: of the player's lines that stop at the
-- industry's stop, those (a) with one bus or more, or (b) the one kept in the
-- save (saved: store.lineOf's, also with no bus). Trucks' lines and lines
-- drawn by hand with no vehicles are left out. The saved one first, else the
-- smallest id. Returns { line, name, all, saved, buses (the vehicle records),
-- models, oldest, stop } or nil.
function pick.existingLine(ownGroup, R, saved, errors)
	local mine = set(call(R, "playerLines"))
	local all, buses = {}, {}
	for _, l in ipairs(list(call(R, "linesAt", ownGroup))) do
		if mine[l] and call(R, "isLine", l) == true then
			local bs = busesOf(l, R)
			if #bs > 0 or l == saved then
				all[#all + 1] = l
				buses[l] = bs
			end
		end
	end
	-- the saved line by its own stops: a line just made may not be listed
	-- for the station group yet [推測], and the dialog made again right
	-- after "路線を作る" must not offer a second line
	if saved ~= nil and not buses[saved] and call(R, "isLine", saved) == true then
		for _, g in ipairs(list(call(R, "lineStopGroups", saved))) do
			if g == ownGroup then
				all[#all + 1] = saved
				buses[saved] = busesOf(saved, R)
				break
			end
		end
	end
	if #all == 0 then return nil end
	table.sort(all)
	local line = all[1]
	if saved ~= nil and buses[saved] then line = saved end
	local out = { line = line, all = all, saved = line == saved, buses = buses[line] }
	out.name = call(R, "lineName", line)
	-- one row per model: the count, then the name
	local by, rows = {}, {}
	for _, v in ipairs(out.buses) do
		local m = list(v.models)[1]
		if m ~= nil then
			if not by[m] then
				by[m] = { model = m, name = nil, n = 0 }
				rows[#rows + 1] = by[m]
			end
			by[m].n = by[m].n + 1
		end
	end
	for _, r in ipairs(rows) do r.name = call(R, "modelName", r.model) or tostring(r.model) end
	table.sort(rows, function(a, b)
		if a.n ~= b.n then return a.n > b.n end
		if a.name ~= b.name then return tostring(a.name) < tostring(b.name) end
		return a.model < b.model
	end)
	out.models = rows
	-- the oldest bus: the least purchase time of its parts (first); its age
	-- as base's line window shows it (vehicle_util.getAge(v).age). None
	-- when no bus, or the age cannot be read
	local oldest = nil
	for _, v in ipairs(out.buses) do
		local t = consist.num(v.first) and v.first or nil
		if t and (oldest == nil or t < oldest.first or (t == oldest.first and v.entity < oldest.entity)) then
			oldest = { first = t, entity = v.entity }
		end
	end
	if oldest then
		local a, why = call(R, "age", oldest.entity)
		if type(a) == "table" and type(a.age) == "string" then
			out.oldest = { age = a.age, purchaseTime = a.purchaseTime, vehicle = oldest.entity }
		elseif errors then
			addError(errors, "age of vehicle " .. tostring(oldest.entity) .. " not read: " .. tostring(why))
		end
	end
	-- the town's stop: the line's first stop that is not the industry's
	for _, g in ipairs(list(call(R, "lineStopGroups", line))) do
		if g ~= ownGroup then
			out.stopGroup = g
			break
		end
	end
	return out
end

------------------------------------------------------------------------
-- 8.1 the depot
------------------------------------------------------------------------

-- The depot's name in the game, else its building's; nil with neither
-- (R.name gives "?" for a name it cannot read).
local function depotName(depot, con, R)
	local function named(e)
		if type(e) ~= "number" or e < 0 then return nil end
		local n = call(R, "name", e)
		return type(n) == "string" and n:find("%S") and n ~= "?" and n or nil
	end
	return named(depot) or named(con)
end

-- The depot a bus for the line would be bought at, and whether it is far
-- (BHP's build.depotCheck): { depot (R.depotFor's; nil: none), m (straight,
-- to the line's nearest stop), far, name (when far) }. The game's answer is
-- judged, not the nearest depot: the two are not always the same. A place
-- that cannot be read is not far, and unread says what it was: the purchase
-- goes on. That is also so when a stop was not read and the others are far,
-- as that stop may be the near one.
function pick.depotCheck(line, x, y, R)
	local depot = call(R, "depotFor", line, x, y)
	if depot == nil then return { far = false } end
	local dx, dy, con = call(R, "depotCenter", depot)
	if not (type(dx) == "number" and type(dy) == "number") then
		return { depot = depot, far = false, unread = "the depot has no place" }
	end
	local points, missing = call(R, "lineStopPoints", line)
	local best = nil
	for _, p in ipairs(list(points)) do
		local d = dist(dx, dy, p.x, p.y)
		if d and (best == nil or d < best) then best = d end
	end
	if best == nil then return { depot = depot, far = false, unread = "no stop of the line has a place" } end
	local out = { depot = depot, m = math.floor(best + 0.5), far = best >= pick.DEPOT_FAR }
	if out.far and (tonumber(missing) or 0) > 0 then
		out.far = false
		out.unread = "a stop of the line has no place"
	end
	if out.far then out.name = depotName(depot, con, R) end
	return out
end

-- What is kept of a far depot (existingLine.farDepot, lastResult.farDepot):
-- { depot, m, name }, nil when it is not far.
function pick.farDepot(check)
	if not check.far then return nil end
	return { depot = check.depot, m = check.m, name = check.name }
end

------------------------------------------------------------------------
-- 6 the bus chosen at open
------------------------------------------------------------------------

-- The newest bus (consist.newer) among vehicles of the lines whose one
-- model is in the list onSale; also whether any bus was seen that is not
-- on sale. Returns the vehicle record (with .model) or nil, and "none" or
-- "notonsale" when nil.
local function newestOnSale(lines, R, onSale)
	local best, sawBus = nil, false
	for _, l in ipairs(lines) do
		for _, v in ipairs(busesOf(l, R)) do
			sawBus = true
			local m = consist.singleModel(v)
			if m and onSale[m] and consist.newer(v, best) then
				best = { entity = v.entity, purchase = v.purchase, model = m }
			end
		end
	end
	if best then return best end
	return nil, sawBus and "notonsale" or "none"
end

-- The quietest bus on sale: the least noise score; then the most seats, the
-- newest yearFrom, the smallest id; a negative score (none set) after every
-- other.
function pick.quietest(buses)
	local best = nil
	local function better(a, b)
		local an, bn = tonumber(a.noise), tonumber(b.noise)
		local aNeg, bNeg = an == nil or an < 0, bn == nil or bn < 0
		if aNeg ~= bNeg then return bNeg end
		if not aNeg and an ~= bn then return an < bn end
		if (a.capacity or 0) ~= (b.capacity or 0) then return (a.capacity or 0) > (b.capacity or 0) end
		if (a.from or 0) ~= (b.from or 0) then return (a.from or 0) > (b.from or 0) end
		return a.id < b.id
	end
	for _, b in ipairs(list(buses)) do
		if best == nil or better(b, best) then best = b end
	end
	return best
end

-- The bus chosen when the dialog opens: 1. the newest bus on sale running at
-- the stop (lines of the player's that stop at stopGroup),
-- 2. the newest bus on sale on any line of the player's, 3. the quietest on
-- sale. { model, step (0 when nothing is on sale), from, skipped = {{step,
-- why}}, list = {{model, name, capacity, noise, from}} } (list: the
-- ComboBox's, most seats first, as R.buses gives them).
function pick.busChoice(stopGroup, R)
	local buses = list(call(R, "buses"))
	local out = { skipped = {}, list = {} }
	local onSale = {}
	for _, b in ipairs(buses) do
		onSale[b.id] = true
		out.list[#out.list + 1] = { model = b.id, name = b.name, capacity = b.capacity, noise = b.noise, from = b.from }
	end
	if #buses == 0 then
		out.step = 0
		return out
	end
	local mine = set(call(R, "playerLines"))
	-- 1
	local at = {}
	if stopGroup ~= nil then
		for _, l in ipairs(list(call(R, "linesAt", stopGroup))) do
			if mine[l] then at[#at + 1] = l end
		end
	end
	local v, why = newestOnSale(at, R, onSale)
	if v then
		out.model, out.step, out.from = v.model, 1, v.entity
		return out
	end
	out.skipped[#out.skipped + 1] = { step = 1, why = why }
	-- 2
	v, why = newestOnSale(list(call(R, "playerLines")), R, onSale)
	if v then
		out.model, out.step, out.from = v.model, 2, v.entity
		return out
	end
	out.skipped[#out.skipped + 1] = { step = 2, why = why }
	-- 3
	local q = pick.quietest(buses)
	out.model, out.step, out.from = q.id, 3, q.noise
	return out
end

------------------------------------------------------------------------
-- everything at open
------------------------------------------------------------------------

-- Everything the dialog decides when it opens, and the state command
-- reads: opts = { saved = the line kept for the industry (or nil), isEditor }.
-- Returns ev = { industry, button, industryStop, mode ("new" | "existing" |
-- "nostop"; nil when the button is not shown), homeStop, candidates, checked,
-- capped, existingLine, busChoice, errors, ms }.
function pick.evaluate(industry, R, opts)
	opts = opts or {}
	local t0 = call(R, "clockMs")
	local ev = { industry = industry, errors = {} }
	local button, stop = pick.button(industry, R, opts.isEditor)
	ev.button = button
	ev.industryStop = stop
	if stop and button.shown then
		local own = stop.group
		local res, why = nil, nil
		local resRead = false
		local function residents()
			if not resRead then
				resRead = true
				res, why = call(R, "residents")
				if type(res) ~= "table" then
					res = nil
					addError(ev.errors, "residents not read: " .. tostring(why))
				end
			end
			return res
		end
		local ex = pick.existingLine(own, R, opts.saved, ev.errors)
		local stopGroup = nil
		if ex then
			ev.mode = "existing"
			ev.existingLine = ex
			local home = nil
			if ex.stopGroup then
				local x, y, z = call(R, "groupPos", ex.stopGroup)
				local ix, iy = call(R, "industryPos", industry)
				home = { group = ex.stopGroup, name = call(R, "name", ex.stopGroup) or "?", x = x, y = y, z = z,
					dist = dist(ix, iy, x, y), straight = straightTo(measuredFrom(industry, own, R, ev.errors), x, y),
					road = roadOf(ex.stopGroup, own, R), residents = pick.residentsOf(ex.stopGroup, R, residents(), ev.errors),
					fromLine = true }
			end
			ev.homeStop = home
			stopGroup = ex.stopGroup
			local check = pick.depotCheck(ex.line, home and home.x or nil, home and home.y or nil, R)
			ex.depot = check.depot
			ex.farDepot = pick.farDepot(check)
			if check.unread then
				addError(ev.errors, "how far depot " .. tostring(check.depot) .. " is not read: " .. check.unread)
			end
		else
			local home, cands, checked, capped = pick.homeStop(industry, own, R, residents(), ev.errors)
			ev.homeStop, ev.candidates, ev.checked, ev.capped = home, cands, checked, capped
			ev.mode = home and "new" or "nostop"
			stopGroup = home and home.group or nil
		end
		ev.busChoice = pick.busChoice(stopGroup, R)
	end
	local t1 = call(R, "clockMs")
	if type(t0) == "number" and type(t1) == "number" then ev.ms = t1 - t0 end
	return ev
end

-- The notes under the dialog's rows: { {key, color, values, show = "depot"
-- (the button "車庫を見る" goes under it)} }.
function pick.notes(ev)
	local out = {}
	if type(ev) ~= "table" or not ev.mode then return out end
	if ev.mode == "nostop" then
		local noroad, residents = 0, false
		for _, c in ipairs(list(ev.candidates)) do
			if c.excluded == "noroad" then noroad = noroad + 1 end
			if (c.residents or 0) >= 1 then residents = true end
		end
		if residents and noroad > 0 then
			-- one stop: its own key, as en needs the singular (strings.json
			-- has no plural forms; text.countKey)
			out[#out + 1] = { key = noroad == 1 and "IWB_NO_ROAD_ONE" or "IWB_NO_ROAD", color = "yellow", values = { n = noroad } }
		else
			out[#out + 1] = { key = "IWB_NO_HOMESTOP", color = "yellow" }
		end
		return out
	end
	if ev.mode == "existing" and ev.existingLine and ev.existingLine.depot == nil then
		out[#out + 1] = { key = "IWB_NODEPOT", color = "yellow" }
	end
	local far = ev.mode == "existing" and ev.existingLine and ev.existingLine.farDepot or nil
	if far then
		out[#out + 1] = { key = far.name and "IWB_FARDEPOT" or "IWB_FARDEPOT_NONAME", color = "yellow",
			values = { depot = far.name, km = string.format("%.1f", far.m / 1000) }, show = "depot" }
	end
	if ev.busChoice and #list(ev.busChoice.list) == 0 then
		out[#out + 1] = { key = "IWB_NO_BUS_MODEL", color = "grey" }
	end
	return out
end

-- The three buttons: { create, add, replace } each { shown, enabled, why
-- ("busy", "nobus" = no bus on sale, "nothing" = no bus to replace, "nostop")
-- }. busy: a command was sent and its answer is not back.
function pick.buttons(ev, busy)
	local mode = type(ev) == "table" and ev.mode or nil
	local noModel = not (ev and ev.busChoice and #list(ev.busChoice.list) > 0)
	local function b(shown, extra)
		if not shown then return { shown = false, enabled = false, why = mode == "nostop" and "nostop" or "hidden" } end
		if busy then return { shown = true, enabled = false, why = "busy" } end
		if noModel then return { shown = true, enabled = false, why = "nobus" } end
		if extra then return { shown = true, enabled = false, why = extra } end
		return { shown = true, enabled = true }
	end
	local ex = mode == "existing"
	local nBuses = ex and #list(ev.existingLine and ev.existingLine.buses) or 0
	return {
		create = b(mode == "new"),
		add = b(ex),
		replace = b(ex, nBuses == 0 and "nothing" or nil),
	}
end

return pick
