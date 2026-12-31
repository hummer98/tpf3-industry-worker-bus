-- Industry Worker Bus: the reader pick.lua asks (its list is at the head of
-- pick.lua), on the game's api.engine. Nothing here changes the game. Every
-- call is guarded: a field that is missing or an API that is not there
-- gives nil or an empty list and one log line, never an error.
--
-- Most reads are Bus & Tram Hub Planner's (bus_hub_planner/game_read.lua,
-- copied, not shared: the two mods are apart): comp, exists, name, box,
-- center, player, year, carriersOf, takesBuses, stationGroup,
-- stationPosition, catchmentPoints / groupAreas / groupCentre, stopNodes,
-- canFindPath, findPath (without the lanes), recordStops' tests (stopKind),
-- cargoStation and stopLines (cargoOnly), residents, buses, modelCapacity,
-- lineName. What is new for this mod says so.
local read = {}

local reported = {}
function read.log(key, msg)
	if reported[key] then return end
	reported[key] = true
	pcall(print, "[IWB] " .. tostring(msg))
end

local function ctype(name)
	local ok, t = pcall(function() return api.type.ComponentType[name] end)
	return ok and t or nil
end

function read.comp(entity, name)
	if type(entity) ~= "number" or entity < 0 then return nil end
	local t = ctype(name)
	if not t then return nil end
	local ok, c = pcall(api.engine.getComponent, entity, t)
	if ok then return c end
	return nil
end

function read.exists(entity)
	if type(entity) ~= "number" or entity < 0 then return false end
	local ok, r = pcall(api.engine.entityExists, entity)
	return ok and r == true
end

function read.name(entity)
	local ok, n = pcall(api.engine.util.getEntityName, entity)
	if ok and type(n) == "string" then return n end
	return "?"
end

local function xy(v)
	if v == nil then return nil end
	local ok, x, y, z = pcall(function() return v.x, v.y, v.z end)
	if ok and type(x) == "number" and type(y) == "number" then return x, y, type(z) == "number" and z or 0 end
	return nil
end
read.xy = xy

-- A list the engine hands back as a table or a vector (# and [i]). What is in
-- it is not copied: entities and other numbers may be kept, but a part of a
-- component (a terminal, a stop, a node id) shows other values, with no error,
-- once many more reads were made [計測], also with its component kept. So read
-- what is needed out of it before the next read.
local function toList(v)
	if type(v) == "table" then return v end
	local out = {}
	if v == nil then return out end
	pcall(function()
		for i = 1, #v do out[i] = v[i] end
	end)
	return out
end
read.toList = toList

local function enum(path)
	local ok, v = pcall(function()
		local t = api.type.enum
		for part in path:gmatch("[^.]+") do t = t[part] end
		return t
	end)
	return ok and v or nil
end
read.enum = enum

-- Whether the game is the map editor: api.gui.game.isMapEditor() (gui.d.tl
-- 805-807; base's pause menu asks it, main/pause.tl 101) [ソース]. false
-- when it cannot be asked.
function read.isMapEditor()
	local ok, r = pcall(function() return api.gui.game.isMapEditor() end)
	return ok and r == true
end

function read.player()
	local ok, p = pcall(api.engine.util.getPlayer)
	return ok and p or -1
end

function read.year()
	local ok, y = pcall(api.engine.util.getYear)
	return ok and y or 2000
end

-- The middle of an entity's BOUNDING_VOLUME box from above, or nil.
function read.center(entity)
	local bv = read.comp(entity, "BOUNDING_VOLUME")
	if not bv then return nil end
	local ok, x0, y0, x1, y1 = pcall(function()
		return bv.bbox.min.x, bv.bbox.min.y, bv.bbox.max.x, bv.bbox.max.y
	end)
	if not ok or type(x0) ~= "number" or type(y0) ~= "number" or type(x1) ~= "number" or type(y1) ~= "number" then
		return nil
	end
	return (x0 + x1) / 2, (y0 + y1) / 2
end

------------------------------------------------------------------------
-- the industry (new for this mod)
------------------------------------------------------------------------

-- The industry's construction, as base's industry window asks for it
-- (entity_window/industry/industry.tl 39) [ソース].
function read.constructionOf(industry)
	local ok, con = pcall(api.engine.system.streetConnectorSystem.getConstructionEntityForSubconstruction, industry)
	if ok and type(con) == "number" and con >= 0 then return con end
	return nil
end

-- The stations of a construction (CONSTRUCTION.stations, engine.d.tl 324)
-- [ソース]. Whether an industry's construction lists its own stop's
-- station there is not on record.
function read.constructionStations(con)
	local c = read.comp(con, "CONSTRUCTION")
	if not c then return {} end
	local out = {}
	pcall(function()
		for _, st in ipairs(toList(c.stations)) do out[#out + 1] = st end
	end)
	return out
end

-- The construction a station belongs to, as base's station window asks
-- (entity_window/station_group/station_group.tl 1321) [ソース]; nil for a
-- station of none (a town's street stop: -1 [推測]).
function read.constructionOfStation(station)
	local ok, con = pcall(api.engine.system.streetConnectorSystem.getConstructionEntityForStation, station)
	if ok and type(con) == "number" and con >= 0 then return con end
	return nil
end

-- The subconstructions of a construction (CONSTRUCTION.subconstructions,
-- which base's ConstructionWindow makes its tabs of, make_entity_window.tl
-- 137) [ソース].
function read.constructionSubs(con)
	local c = read.comp(con, "CONSTRUCTION")
	if not c then return {} end
	local out = {}
	pcall(function()
		for _, e in ipairs(toList(c.subconstructions)) do out[#out + 1] = e end
	end)
	return out
end

-- Whether an entity is an industry (has the INDUSTRY component, as base's
-- tab names tell it, make_entity_window.tl 54) [ソース].
function read.isIndustry(entity)
	return read.comp(entity, "INDUSTRY") ~= nil
end

-- Where a construction's transf puts it, or nil.
local function transfPos(con)
	local c = con and read.comp(con, "CONSTRUCTION")
	if not c then return nil end
	local ok, px, py = pcall(function()
		local t = c.transf:getTransl()
		return t.x, t.y
	end)
	if ok and type(px) == "number" and type(py) == "number" then return px, py end
	return nil
end

-- The industry's place: the middle of its BOUNDING_VOLUME, else its
-- construction's transf (whether an industry has a box is not on record).
function read.industryPos(industry)
	local x, y = read.center(industry)
	if x then return x, y end
	return transfPos(read.constructionOf(industry))
end

-- An entity's PERSON_CAPACITY as { type, capacity }, or nil when it has
-- none.
function read.personCapacity(entity)
	local pc = read.comp(entity, "PERSON_CAPACITY")
	if not pc then return nil end
	local out = {}
	pcall(function() out.type = pc.type end)
	pcall(function() out.capacity = pc.capacity end)
	return out
end

-- LandUseType.RESIDENTIAL from the enum, or nil (then nothing counts as a
-- home, no number fallback).
function read.residentialType()
	return enum("LandUseType.RESIDENTIAL")
end

------------------------------------------------------------------------
-- stations and stops
------------------------------------------------------------------------

local function carriersOf(group)
	local carriers, modes = {}, {}
	local ok, r = pcall(api.engine.system.stationGroupSystem.getCarriers, group, -1, -1)
	if ok and r ~= nil then
		pcall(function()
			for _, c in ipairs(toList(r[1])) do carriers[c] = true end
			for _, m in ipairs(toList(r[2])) do modes[m] = true end
		end)
	end
	return carriers, modes
end

-- Whether buses can stop at the group (BHP's read.takesBuses).
function read.takesBuses(group)
	local carriers, modes = carriersOf(group)
	local bus, road = enum("TransportMode.BUS"), enum("Carrier.ROAD")
	if bus and modes[bus] then return true end
	if next(modes) == nil and road and carriers[road] then return true end
	return false
end

function read.stationGroup(station)
	local ok, g = pcall(api.engine.system.stationGroupSystem.getStationGroup, station)
	if ok and type(g) == "number" and g >= 0 then return g end
	return nil
end

function read.groupStations(group)
	local g = read.comp(group, "STATION_GROUP")
	if not g then return {} end
	local out = {}
	pcall(function()
		for _, st in ipairs(toList(g.stations)) do out[#out + 1] = st end
	end)
	return out
end

-- The transport modes of a terminal as a set of numbers (BHP's
-- game_build terminalModes): the ones it has itself (t), then with the
-- game's for it added.
local function ownModes(t)
	local out = {}
	pcall(function()
		for k, on in pairs(t.transportModes) do
			local n = tonumber(tostring(k))
			if n and (on == true or on == 1) then out[n] = true end
		end
	end)
	return out
end
local function terminalModes(out, group, station, terminal)
	pcall(function()
		local r = api.engine.system.stationGroupSystem.getCarriers(group, station, terminal)
		for _, m in ipairs(toList(r[2])) do
			local n = tonumber(tostring(m))
			if n then out[n] = true end
		end
	end)
	return next(out) ~= nil and out or nil
end

-- The terminals of each station of a group (BHP's build.groupTerminals):
-- stations[i][j] = { passengers, modes }. nil when not read.
function read.groupTerminals(group)
	local g = read.comp(group, "STATION_GROUP")
	if not g then return nil end
	local out = {}
	local ok = pcall(function()
		for i, station in ipairs(toList(g.stations)) do
			local list = {}
			local sc = read.comp(station, "STATION")
			for j, t in ipairs(toList(sc and sc.terminals)) do
				local pax = false
				pcall(function() pax = t.passengersLoad == true or t.passengersUnload == true end)
				list[j] = { passengers = pax, modes = ownModes(t) }
			end
			for j, t in ipairs(list) do t.modes = terminalModes(t.modes, group, i - 1, j - 1) end
			out[i] = list
		end
	end)
	return ok and out or nil
end

local function lineLoad(line)
	local okV, vs = pcall(api.engine.system.transportVehicleSystem.getLineVehicles, line)
	if not okV or #toList(vs) == 0 then return nil end
	local okP, pax = pcall(api.engine.util.line.filterLineCapacity, false, true, line)
	if not okP or type(pax) ~= "boolean" then return nil end
	if pax then return "passengers" end
	local okC, cargo = pcall(api.engine.util.line.filterLineCapacity, true, false, line)
	if okC and cargo == true then return "cargo" end
	return nil
end

-- Whether every station of the group is a cargo station and none a
-- passenger one (BHP's read.cargoStation).
local function cargoStation(group)
	local n, ok = 0, true
	for _, st in ipairs(read.groupStations(group)) do
		n = n + 1
		local okC, c = pcall(api.engine.util.station.isStationOfType, st, true)
		local okP, p = pcall(api.engine.util.station.isStationOfType, st, false)
		if not okC or not okP or c ~= true or p == true then ok = false end
	end
	return ok and n > 0
end

-- What a town's stop is, for the candidates (BHP's read.recordStops'
-- tests): street = a street stop (EDGE_OBJECT), rail = the group takes trains,
-- cargoOnly = a cargo station or a stop of cargo lines only (BHP's
-- present.cargoOnly).
function read.stopKind(group, station)
	local rail = enum("Carrier.RAIL")
	local carriers = carriersOf(group)
	local out = { street = read.comp(station, "EDGE_OBJECT") ~= nil, rail = (rail and carriers[rail]) and true or false }
	if cargoStation(group) then
		out.cargoOnly = true
		return out
	end
	local pax, cargo, unknown = 0, 0, 0
	local ok, lines = pcall(api.engine.system.lineSystem.getLinesForStationGroup, group)
	for _, l in ipairs(ok and toList(lines) or {}) do
		local load = lineLoad(l)
		if load == "passengers" then pax = pax + 1 elseif load == "cargo" then cargo = cargo + 1 else unknown = unknown + 1 end
	end
	out.cargoOnly = cargo > 0 and pax == 0 and unknown == 0
	return out
end

-- Every town (the keys of getTown2BuildingMap, sorted; BHP's read.towns).
function read.towns()
	local ok, map = pcall(api.engine.system.townBuildingSystem.getTown2BuildingMap)
	if not ok or map == nil then return nil, "getTown2BuildingMap failed: " .. tostring(map) end
	local towns = {}
	pcall(function()
		for t in pairs(map) do
			if type(t) == "number" then towns[#towns + 1] = t end
		end
	end)
	table.sort(towns)
	return towns
end

-- The stations the game lists as the town's (stationSystem.getStations: the
-- town's only).
function read.townStations(town)
	local ok, list = pcall(api.engine.system.stationSystem.getStations, town)
	if not ok then return {} end
	return toList(list)
end

-- What a station reaches on the passengers' side (getStationCatchables
-- with cargo false, as tf3ctl stations --catchment asks).
function read.catchables(station)
	local ok, list = pcall(api.engine.system.catchmentAreaSystem.getStationCatchables, station, false)
	if not ok then return {} end
	local out = {}
	for _, e in ipairs(toList(list)) do
		local n = tonumber(e)
		if n then out[#out + 1] = n end
	end
	return out
end

-- The people living in each home (BHP's read.residents: getDestination2SpMap,
-- one read, 790 keys in 3 ms [計測]). nil and why when not read.
function read.residents()
	local ok, map = pcall(function() return api.engine.system.simPersonSystem.getDestination2SpMap() end)
	if not ok then return nil, "getDestination2SpMap failed: " .. tostring(map) end
	if map == nil then return nil, "getDestination2SpMap gave nil" end
	local out = {}
	local okAll, err = pcall(function()
		for d, list in pairs(map) do
			local okN, n = pcall(function() return #list end)
			if not okN or type(n) ~= "number" then error("a list of " .. type(list) .. " has no length") end
			out[d] = n
		end
	end)
	if not okAll then return nil, "getDestination2SpMap not read: " .. tostring(err) end
	return out
end

-- The middle of a group's catchment areas (BHP's read.groupCentre), and
-- the height of the first area (where the mark is drawn). nil when no
-- area is read; then the first station's position.
function read.groupPos(group)
	local sx, sy, sz, n, z = 0, 0, 0, 0, nil
	for _, st in ipairs(read.groupStations(group)) do
		local sc = read.comp(st, "STATION")
		pcall(function()
			local areas = sc.catchmentAreas
			for i = 1, 64 do
				local a = areas[i]
				if a == nil then break end
				local x, y, az = xy(a.position)
				if x then
					sx, sy, n = sx + x, sy + y, n + 1
					if z == nil then z = az end
				end
			end
		end)
	end
	if n > 0 then return sx / n, sy / n, z or 0 end
	-- a station with no area (an industry's): its box
	for _, st in ipairs(read.groupStations(group)) do
		local x, y = read.center(st)
		if x then return x, y, 0 end
	end
	return nil
end

------------------------------------------------------------------------
-- the path search (BHP's canFindPath, stopNodes, findPath)
------------------------------------------------------------------------

read.PATH_NODES = 32
read.PATH_SLOW_MS = 50

local function callable(v)
	local tv = type(v)
	if tv == "function" then return true end
	if tv ~= "table" and tv ~= "userdata" then return false end
	local ok, mt = pcall(getmetatable, v)
	if not ok then return true end
	if mt == nil then return false end
	if type(mt) ~= "table" then return true end
	local okC, call = pcall(function() return mt.__call end)
	return not okC or call ~= nil
end

function read.canFindPath()
	local ok, fn = pcall(function() return api.engine.util.pathfinding.findPathNodeToNode end)
	return ok and callable(fn) and enum("TransportMode.BUS") ~= nil
end

-- A node id of a component as one of our own (as base's
-- mission_pathfinding_util.tl 53 makes them), to be kept over the searches:
-- the component's own came to name other nodes after some hundred searches
-- [計測]. nil when it cannot be made.
local function copyNode(n)
	local ok, c = pcall(function()
		local e, i = tonumber(n.entity), tonumber(n.index)
		if e == nil or i == nil then error("no entity or index") end
		return api.type.NodeId.new(e, i)
	end)
	if ok and c ~= nil then return c end
	read.log("nodecopy", "a terminal's node is not read: " .. tostring(c))
	return nil
end

-- The vehicle nodes of every terminal of a group, up to PATH_NODES (copies).
function read.stopNodes(group)
	local out = {}
	for _, station in ipairs(read.groupStations(group)) do
		local st = read.comp(station, "STATION")
		pcall(function()
			for _, t in ipairs(toList(st.terminals)) do
				if t.vehicleNodeId ~= nil and #out < read.PATH_NODES then out[#out + 1] = copyNode(t.vehicleNodeId) end
			end
		end)
	end
	return out
end

-- ms on one clock: api.type.Clock's getTime is the time since that clock
-- was made (type.d.tl 1892) [ソース], so one clock is made once and the
-- differences of its readings are timed (a new clock per reading gave 0).
local clock = nil
local function clockMs()
	local ok, t = pcall(function()
		if clock == nil then clock = api.type.Clock.new() end
		return clock:getTime() / 1000
	end)
	return ok and type(t) == "number" and t or nil
end
read.clockMs = clockMs

-- The lane edge a step of a path runs on: the step's edge (edgeId, or [1])
-- in its entity's TRANSPORT_NETWORK (index + 1). An error when it is not
-- there (call it guarded).
local function stepEdge(step)
	local edge = step.edgeId
	if edge == nil then edge = step[1] end
	local tn = read.comp(tonumber(edge.entity), "TRANSPORT_NETWORK")
	return tn.edges[tonumber(edge.index) + 1]
end

-- How long a path of n steps is (m): the sum of its edges' lengths. nil when
-- one of them is not read (a part of the way would pass for a short road).
local function pathLength(path, n)
	local sum = 0
	local ok, err = pcall(function()
		for i = 1, n do
			local len = stepEdge(path[i]).geometry.length
			if type(len) ~= "number" or not (len >= 0 and len < math.huge) then
				error("step " .. i .. " has the length " .. tostring(len))
			end
			sum = sum + len
		end
	end)
	if ok then return sum end
	read.log("pathlength", "a path's length is not read: " .. tostring(err))
	return nil
end

-- A step of a path as plain numbers, to be kept while the edges are read.
local function plainStep(step)
	local edge = step.edgeId
	if edge == nil then edge = step[1] end
	return { edgeId = { entity = tonumber(edge.entity), index = tonumber(edge.index) } }
end

-- The base game's findPathNodeToNode with BUS, from one of the nodes from to
-- one of to: the path's steps (plainStep; an empty one: not read) and their
-- number, false (no way) or nil (not asked or not read).
local function searchPath(from, to)
	local mode = enum("TransportMode.BUS")
	if mode == nil or type(from) ~= "table" or type(to) ~= "table" or #from == 0 or #to == 0 then return nil end
	local t0 = clockMs()
	local ok, path = pcall(api.engine.util.pathfinding.findPathNodeToNode, from, to, { mode })
	local t1 = clockMs()
	if t0 and t1 and t1 - t0 >= read.PATH_SLOW_MS then
		pcall(print, string.format("[IWB] path search took %d ms (%d -> %d nodes)", math.floor(t1 - t0 + 0.5), #from, #to))
	end
	if not ok then
		read.log("findpath", "findPathNodeToNode: " .. tostring(path))
		return nil
	end
	if path == nil then return false end
	local n = nil
	pcall(function() n = #path end)
	if n == nil then return nil end
	if n == 0 then return false end
	local steps = {}
	for i = 1, n do
		local okS, step = pcall(function() return plainStep(path[i]) end)
		steps[i] = okS and step or {}
	end
	return steps, n
end

-- Whether a bus finds a way from one of the nodes from to one of to
-- (searchPath): true, false (no way), nil (not asked or not read). The second
-- value is what read.pathArrives said of the path's end (true, false, nil;
-- nil also when there was no path to look at), kept for the e2e: a path whose
-- end is not seen at one of to counts as not read (nil), not as no way, since
-- that the end node is one of the last edge's conns is not measured in the
-- game [推測]. The third value is the path's length (m), nil when there is no
-- path or a step's length is not read.
function read.findPath(from, to)
	local path, n = searchPath(from, to)
	if not path then return path end
	local arrives = read.pathArrives(path[n], to)
	local road = pathLength(path, n)
	if arrives == true then return true, true, road end
	return nil, arrives, road
end

-- A NodeId as text ("entity.index"), to compare two of them (BHP's
-- read.nodeKey: the engine hands them as userdata, which compare by
-- identity [推測]). nil when it has no entity and index to read.
function read.nodeKey(n)
	if n == nil then return nil end
	local ok, k = pcall(function()
		local e, i = n.entity, n.index
		if e == nil or i == nil then return nil end
		return tostring(e) .. "." .. tostring(i)
	end)
	if ok then return k end
	return nil
end

-- Whether a path's last step ends at one of the nodes to, as BHP's
-- findPath reads its arrive: the step's edge (stepEdge), one of whose
-- conns is one of to. true, false (an end of the edge was read and none is
-- one of to), nil (the edge, no end of it, or every node of to, not read).
function read.pathArrives(last, to)
	local want, any = {}, false
	for _, node in ipairs(to) do
		local k = read.nodeKey(node)
		if k then want[k] = true any = true end
	end
	if not any then return nil end
	local found, read2 = false, false
	pcall(function()
		local e = stepEdge(last)
		-- read2 only when an end gives a node key: an edge whose ends give
		-- none says nothing of where the path ends (false would mislead the e2e)
		for i = 1, 2 do
			local k = read.nodeKey(e.conns[i])
			if k then
				read2 = true
				if want[k] then found = true end
			end
		end
	end)
	if not read2 then return nil end
	return found
end

-- Whether a bus finds a way from one of the nodes from to any of the stops,
-- in one search: tos = { {node}, ... }, the nodes of each (all of them are
-- asked for: PATH_NODES is a stop's own limit). true and which of tos the
-- path ends at (nil: its end is not seen at one of them), false (no way to
-- any), nil (not asked or not read).
function read.findPathToAny(from, tos)
	local to, whose = {}, {}
	for i, nodes in ipairs(type(tos) == "table" and tos or {}) do
		for _, node in ipairs(nodes) do
			to[#to + 1] = node
			local k = read.nodeKey(node)
			if k then whose[k] = i end
		end
	end
	local path, n = searchPath(from, to)
	if not path then return path end
	local at = nil
	pcall(function()
		local e = stepEdge(path[n])
		for i = 1, 2 do
			local k = read.nodeKey(e.conns[i])
			if k and at == nil then at = whose[k] end
		end
	end)
	return true, at
end

------------------------------------------------------------------------
-- buses and lines
------------------------------------------------------------------------

local passengerId = nil
local function passengerCargo()
	if passengerId == nil then
		local ok, id = pcall(api.res.cargoTypeRep.getPassengerCargoTypeId)
		passengerId = ok and id or 0
	end
	return passengerId
end

local function carriesPassengers(entry, pax)
	local found = false
	pcall(function()
		local s = entry.cargoTypeSet
		if s == nil then return end
		api.res.cargoTypeRep.forEachCargoType(s, function(id)
			if tonumber(id) == pax then found = true end
		end)
	end)
	return found
end

-- Seats of a model (BHP's read.modelCapacity).
function read.modelCapacity(modelId)
	local pax = passengerCargo()
	local ok, cap = pcall(function()
		local tv = api.res.modelRep.get(modelId).metadata.transportVehicle
		local n = 0
		for _, c in ipairs(tv.compartments or {}) do
			local best = 0
			for _, lc in ipairs(c.loadConfigs or {}) do
				local e = lc.cargoEntry
				if e and type(e.capacity) == "number" and carriesPassengers(e, pax) then best = math.max(best, e.capacity) end
			end
			n = n + best
		end
		return n
	end)
	return ok and cap or 0
end

local function metadataOf(modelId)
	local ok, md = pcall(function() return api.res.modelRep.get(modelId).metadata end)
	return ok and md or nil
end

local busCache = {}
-- Whether a model's transportVehicle.transportModes has BUS (a truck's has
-- TRUCK).
function read.modelIsBus(modelId)
	if busCache[modelId] ~= nil then return busCache[modelId] end
	local bus = enum("TransportMode.BUS")
	local is = false
	pcall(function()
		for _, m in pairs(metadataOf(modelId).transportVehicle.transportModes or {}) do
			if m == bus or m == "BUS" then is = true end
		end
	end)
	busCache[modelId] = is
	return is
end

function read.modelName(modelId)
	local md = metadataOf(modelId)
	local name = nil
	pcall(function() name = md.description.name end)
	if type(name) == "string" and name ~= "" then return name end
	return nil
end

-- The noise score the vehicle store shows (metadata.emissions.noise.score,
-- 0-100) [ソース]; nil when not read.
local function noiseOf(md)
	local s = nil
	pcall(function() s = md.emissions.noise.score end)
	return type(s) == "number" and s or nil
end

-- Buses on sale this year (BHP's read.buses, with the noise): { {id, name,
-- capacity, from, noise} }, most seats first, then the newest, then id.
function read.buses()
	local year = read.year()
	local out = {}
	pcall(api.res.modelRep.forEachModelWithMetadata, "transportVehicle", function(name)
		local okM, id = pcall(api.res.modelRep.find, name)
		if not okM or type(id) ~= "number" or id < 0 then return end
		local md = metadataOf(id)
		if not md or not md.transportVehicle or not read.modelIsBus(id) then return end
		local from, to = 0, 0
		pcall(function() from, to = md.availability.yearFrom or 0, md.availability.yearTo or 0 end)
		if (from == 0 or from <= year) and (to == 0 or to > year) then
			local cap = read.modelCapacity(id)
			if cap > 0 then
				local title = name
				pcall(function() title = md.description.name or name end)
				out[#out + 1] = { id = id, name = title, capacity = cap, from = from, noise = noiseOf(md) }
			end
		end
	end)
	table.sort(out, function(a, b)
		if a.capacity ~= b.capacity then return a.capacity > b.capacity end
		if a.from ~= b.from then return a.from > b.from end
		return a.id < b.id
	end)
	return out
end

function read.playerLines()
	local ok, lines = pcall(api.engine.system.lineSystem.getLinesForPlayer, read.player())
	return ok and toList(lines) or {}
end

function read.linesAt(group)
	local ok, lines = pcall(api.engine.system.lineSystem.getLinesForStationGroup, group)
	return ok and toList(lines) or {}
end

function read.isLine(e)
	return read.comp(e, "LINE") ~= nil
end

function read.lineName(line)
	if not read.isLine(line) then return nil end
	local ok, n = pcall(api.engine.util.getEntityName, line)
	if ok and type(n) == "string" and n:match("%S") then return n end
	return nil
end

-- The station group of each stop of a line, in its order.
function read.lineStopGroups(line)
	local comp = read.comp(line, "LINE")
	if not comp then return {} end
	local out = {}
	pcall(function()
		for _, stop in ipairs(toList(comp.stops)) do out[#out + 1] = stop.stationGroup end
	end)
	return out
end

-- The vehicles of a line: { entity, models (every part's), purchase (the
-- largest purchaseTime of its parts, BHP's), first (the least: base's age
-- reads it, vehicle_util.getMinPurchaseTimeAndLifespan) }.
function read.lineVehicles(line)
	local ok, list = pcall(api.engine.system.transportVehicleSystem.getLineVehicles, line)
	if not ok then return {} end
	local out = {}
	for _, v in ipairs(toList(list)) do
		local tv = read.comp(v, "TRANSPORT_VEHICLE")
		local rec = { entity = v, models = {} }
		pcall(function()
			for i, part in ipairs(toList(tv.transportVehicleConfig.vehicles)) do
				rec.models[i] = part.part.modelId
				local t = part.purchaseTime
				if type(t) == "number" then
					if rec.purchase == nil or t > rec.purchase then rec.purchase = t end
					if rec.first == nil or t < rec.first then rec.first = t end
				end
			end
		end)
		out[#out + 1] = rec
	end
	return out
end

-- A vehicle's age as base's line window shows it: vehicle_util.getAge(v)
-- (gui/line_vehicle_mgmt/vehicle_util.tl 297-313) [ソース]: { age (the
-- text), purchaseTime }. nil when the module or the call fails (the row is
-- not shown then). Whether a mod's GUI Lua can ug_require it is not on record.
function read.age(vehicle)
	local okM, vu = pcall(ug_require, "::/gui/line_vehicle_mgmt/vehicle_util.tl")
	if not okM or type(vu) ~= "table" or type(vu.getAge) ~= "function" then
		read.log("ageutil", "vehicle_util not loaded: " .. tostring(vu))
		return nil, "vehicle_util not loaded: " .. tostring(vu)
	end
	local ok, a = pcall(vu.getAge, vehicle)
	if not ok then return nil, "getAge failed: " .. tostring(a) end
	if type(a) ~= "table" or type(a.age) ~= "string" then return nil, "getAge gave no age" end
	return { age = a.age, purchaseTime = a.purchaseTime }
end

-- The road depot the game would buy a bus for the line at (BHP's
-- build.depotFor: findBestDepotForLine(ROAD, {BUS}, line, pos), as base's
-- line manager asks). nil when none reaches the line.
function read.depotFor(line, x, y)
	local ok, depot = pcall(function()
		local E = api.type.enum
		return api.engine.util.vehicle.findBestDepotForLine(E.Carrier.ROAD, { E.TransportMode.BUS }, line,
			api.type.Vec3f.new(x or 0, y or 0, 0))
	end)
	if ok and type(depot) == "number" and depot >= 0 then return depot end
	return nil
end

-- Where a depot stands: the middle of its construction, else its own; and
-- the construction (BHP's read.depotCenter). nil when neither is read.
function read.depotCenter(depot)
	local ok, con = pcall(function()
		return api.engine.system.streetConnectorSystem.getConstructionEntityForDepot(depot)
	end)
	if not ok then con = nil end
	local x, y = read.center(con)
	if not x then x, y = read.center(depot) end
	return x, y, con
end

-- Whether the entity is a depot now (BHP's read.isDepot: one pulled down
-- since it was asked for is not; its id may be gone, or another thing's).
function read.isDepot(depot)
	return read.exists(depot) and read.comp(depot, "VEHICLE_DEPOT") ~= nil
end

-- Where a station stands: its first catchment area (BHP's
-- read.stationPosition). An industry's own station may have none [計測], so then
-- its box, then its construction's place: without it a depot beside the
-- industry would count as far from the line.
local function stationPos(station)
	-- (a stop with no station yet: the engine is not asked about nothing)
	if type(station) ~= "number" then return nil end
	local st = read.comp(station, "STATION")
	local ok, p = pcall(function() return st.catchmentAreas[1].position end)
	local x, y = xy(ok and p or nil)
	if x then return x, y end
	x, y = read.center(station)
	if x then return x, y end
	return transfPos(read.constructionOfStation(station))
end

-- Where a group stands, read as a line's stops are: its first station that
-- has a place. nil with none.
function read.stopPos(group)
	for _, st in ipairs(read.groupStations(group)) do
		local x, y = stationPos(st)
		if x then return x, y end
	end
	return nil
end

-- Where a line's stops are ({ {x, y} }), as the game has the line now, and
-- how many of them were not read (BHP's read.lineStopPoints).
function read.lineStopPoints(line)
	local out, missing = {}, 0
	local comp = read.comp(line, "LINE")
	if not comp then return out, missing end
	pcall(function()
		local stops = {}
		for i, stop in ipairs(toList(comp.stops)) do stops[i] = { group = stop.stationGroup, station = stop.station } end
		for _, stop in ipairs(stops) do
			local x, y = stationPos(read.groupStations(stop.group)[stop.station + 1])
			if x then out[#out + 1] = { x = x, y = y } else missing = missing + 1 end
		end
	end)
	return out, missing
end

return read
