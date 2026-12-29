-- Industry Worker Bus: makes the line and buys or replaces the buses (spec
-- 7), the builder session.lua calls (deps.B). GUI side, through
-- api.cmd.sendCommand like the base GUI, one command at a time (each step
-- in the callback of the one before).
--
-- Taken from Bus & Tram Hub Planner (bus_hub_planner/game_build.lua):
-- send, passengerConfig, vehicleModes, alternativesFor, makeLine, partFor,
-- configFor, gameTime, buyConsist (as buyBus), replaceVehicle
-- (as replaceBus), and the answer of makeLineCreateCmd as build.run reads
-- it. Changed here: a line whose stops did not all get a terminal is not
-- sent (spec 7.1 1: the engine asserted on a stop with none; BHP's
-- makeLine puts 0 / 0 then), and a bus is one model (no consists).
local read = require "hummer_industry_worker_bus::/gui/industry_worker_bus/game_read.lua"
local consist = require "hummer_industry_worker_bus::/gui/industry_worker_bus/consist.lua"

local build = {}

local function send(cmd, cb)
	local ok, err = pcall(api.cmd.sendCommand, cmd, function(res, success, entities)
		local okCb, errCb = pcall(cb, res, success, entities)
		if not okCb then read.log("cb:" .. tostring(errCb), "callback failed: " .. tostring(errCb)) end
	end)
	if not ok then
		read.log("send:" .. tostring(err), "sendCommand failed: " .. tostring(err))
		pcall(cb, nil, false, nil)
	end
end
build._send = send

local function passengerConfig()
	local pax = 0
	pcall(function() pax = api.res.cargoTypeRep.getPassengerCargoTypeId() end)
	local n = pax + 1
	pcall(function()
		for id in pairs(api.res.cargoTypeRep.getAll()) do
			if id + 1 > n then n = id + 1 end
		end
	end)
	local load, maxLoad = {}, {}
	for i = 1, n do load[i], maxLoad[i] = false, 1 end
	load[pax + 1] = true
	return load, maxLoad
end

local function busMode()
	local ok, m = pcall(function() return tonumber(tostring(api.type.enum.TransportMode.BUS)) end)
	return ok and m or nil
end

-- The other terminals of the chosen one's station that take passengers
-- and buses, 0-based (BHP's alternativesFor for a bus line).
function build.alternativesFor(stations, station, terminal, BUS)
	local list = stations and stations[station + 1]
	local preferred = list and list[terminal + 1]
	if not (BUS and preferred) then return {} end
	local out = {}
	for j, t in ipairs(list) do
		if j ~= terminal + 1 and t.passengers and t.modes ~= nil and t.modes[BUS] then out[#out + 1] = j - 1 end
	end
	return out
end

-- Whether every stop got a terminal from the game's assignment (assign[i]
-- with station and terminal 0 or more for each of n stops). Pure.
function build.terminalsSet(assign, n)
	if type(assign) ~= "table" then return false end
	for i = 1, n do
		local a = assign[i]
		if type(a) ~= "table" or type(a.station) ~= "number" or a.station < 0
			or type(a.terminal) ~= "number" or a.terminal < 0 then
			return false
		end
	end
	return true
end

-- The game's Line for the station groups in order (BHP's makeLine for a
-- bus line): the terminals from lineSystem.getBestLineAssignment, as the
-- line manager picks them, the station-mates as alternatives, passengers
-- only, LOAD_IF_AVAILABLE, 30 s wait. Returns the line and whether every
-- stop got a terminal (false: the caller sends nothing), and the
-- assignment as plain data.
function build.lineFor(groups)
	local BUS = busMode()
	local function stops(assign)
		local list = {}
		for i, g in ipairs(groups) do
			local s = api.type.Line.Stop.new()
			s.stationGroup = g
			local a = assign and assign[i]
			s.station = (a and a.station and a.station >= 0) and a.station or -1
			s.terminal = (a and a.terminal and a.terminal >= 0) and a.terminal or -1
			if a and type(a.station) == "number" and a.station >= 0 and type(a.terminal) == "number" and a.terminal >= 0 then
				local alts = build.alternativesFor(read.groupTerminals(g), a.station, a.terminal, BUS)
				if #alts > 0 then
					pcall(function()
						local terminals = {}
						for _, t in ipairs(alts) do terminals[#terminals + 1] = api.type.StationTerminal.new(a.station, t) end
						s.alternativeTerminals = terminals
					end)
				end
			end
			pcall(function() s.loadMode = api.type.Line.LoadMode.LOAD_IF_AVAILABLE end)
			pcall(function() s.maxAdditionalWaitingTime = 30 end)
			pcall(function()
				local cfg = s.stopConfig
				cfg.load, cfg.maxLoad = passengerConfig()
				cfg.forceUnload = false
				s.stopConfig = cfg
			end)
			list[#list + 1] = s
		end
		return list
	end
	local line = api.type.Line.new()
	line.stops = stops(nil)
	local ok, assign = pcall(api.engine.system.lineSystem.getBestLineAssignment, -1, line, true)
	local plain = {}
	if ok and assign ~= nil then
		pcall(function()
			for i = 1, #groups do
				local a = assign[i]
				plain[i] = { station = a and tonumber(a.station), terminal = a and tonumber(a.terminal) }
			end
		end)
	end
	line.stops = stops(plain)
	return line, build.terminalsSet(plain, #groups), plain
end

-- The colour of a new line: base's line_util.makeLineColor(player) (the
-- colour base gives a new line, line_vehicle_mgmt/line_util.tl 38)
-- [ソース]; when it cannot be read, one of tf3ctl's colours
-- (remote_probe_dev content/line_configs.lua 22-24) by the industry.
build.COLORS = { { 0.86, 0.2, 0.2 }, { 0.2, 0.5, 0.86 }, { 0.2, 0.7, 0.3 }, { 0.9, 0.6, 0.1 }, { 0.6, 0.3, 0.8 },
	{ 0.1, 0.7, 0.7 }, { 0.85, 0.4, 0.6 }, { 0.5, 0.5, 0.5 } }
function build.lineColor(industry)
	local ok, c = pcall(function()
		local lu = ug_require "::/gui/line_vehicle_mgmt/line_util.tl"
		return lu.makeLineColor(read.player())
	end)
	if ok and c ~= nil then return c end
	local k = build.COLORS[((tonumber(industry) or 0) % #build.COLORS) + 1]
	local okV, v = pcall(api.type.Vec3f.new, k[1], k[2], k[3])
	return okV and v or nil
end

-- Sends makeLineCreateCmd; done(line) or done(nil, why). The new line is
-- entities[1][1] or res.resultEntity (BHP's build.run).
function build.createLine(name, line, done, industry)
	local okC, cmd = pcall(api.cmd.makeLineCreateCmd, name, build.lineColor(industry), read.player(), line)
	if not okC then return done(nil, "makeLineCreateCmd: " .. tostring(cmd)) end
	send(cmd, function(res, ok, entities)
		local l = nil
		pcall(function() l = entities[1][1] end)
		if l == nil then pcall(function() l = res.resultEntity end) end
		if not ok or type(l) ~= "number" or l < 0 then return done(nil, "create answered " .. tostring(ok)) end
		done(l)
	end)
end

local function gameTime()
	local ok, t = pcall(function()
		return api.engine.getComponent(api.engine.util.getWorld(), api.type.ComponentType.GAME_TIME).gameTime
	end)
	return (ok and type(t) == "number") and t or nil
end

-- One part as base's vehicle_util.makePart makes it (BHP's partFor).
local function partFor(modelId, t)
	local okC, comps = pcall(function() return api.res.modelRep.get(modelId).metadata.transportVehicle.compartments end)
	if not okC or comps == nil then return nil, "nomodel" end
	local loads, auto = {}, {}
	local okL = pcall(function()
		for _ in ipairs(comps) do
			local lc = api.type.LoadConfig.new()
			lc.loadConfigIndex = 0
			loads[#loads + 1] = lc
			auto[#auto + 1] = true
		end
	end)
	if not okL then return nil, "nomodel" end
	local part = api.type.TransportVehiclePart.new()
	part.part.modelId = modelId
	part.part.reversed = false
	part.part.compartment2loadConfig = loads
	part.autoLoadConfig = auto
	part.purchaseTime = t
	pcall(function() part.maintenanceState = 1 end)
	return part
end

-- The TransportVehicleConfig of one bus of the model bought now (BHP's
-- configFor with one part). nil and why ("notime", "nomodel:<id>").
local function configFor(model, t)
	local b, why = consist.buyParts(model, t)
	if not b then return nil, why end
	local cfg = api.type.TransportVehicleConfig.new()
	local part, why2 = partFor(model, b.purchaseTime)
	if not part then return nil, why2 .. ":" .. tostring(model) end
	cfg.vehicles = { part }
	cfg.vehicleGroups = b.groups
	return cfg
end

-- Buys one bus of the model for the line and sends it there (BHP's
-- buyConsist for a bus): at the depot the caller decided on (session.lua:
-- one for all the buses of a press, so that none comes from another depot
-- the player was not told of), the purchase time the game time now (never
-- 0), then makeVehicleSetLineCmd(vehicle, line, 0). done(true, nil, info)
-- or done(false, "nodepot" (it is no depot any more) | "notime" |
-- "refused" | "setline", info); info: { depot, vehicle, error }.
function build.buyBus(line, model, depot, done)
	local info = { line = line, depot = depot }
	if not read.isDepot(depot) then return done(false, "nodepot", info) end
	local okC, cfg, why = pcall(configFor, model, gameTime())
	if not okC then
		info.error = tostring(cfg)
		return done(false, "refused", info)
	end
	if not cfg then
		info.error = tostring(why)
		return done(false, why == "notime" and "notime" or "refused", info)
	end
	local okB, cmd = pcall(api.cmd.makeVehicleBuyCmd, read.player(), depot, cfg)
	if not okB then
		info.error = tostring(cmd)
		return done(false, "refused", info)
	end
	send(cmd, function(res, success)
		local vehicle = nil
		if success and res then pcall(function() vehicle = res.resultVehicleEntity end) end
		info.vehicle = vehicle
		if type(vehicle) ~= "number" or vehicle < 0 then
			info.error = info.error or ("buy answered " .. tostring(success))
			return done(false, "refused", info)
		end
		local okS, setCmd = pcall(api.cmd.makeVehicleSetLineCmd, vehicle, line, 0)
		if not okS then
			info.error = "setline not made: " .. tostring(setCmd)
			return done(false, "setline", info)
		end
		send(setCmd, function(_, ok2)
			if ok2 == true then return done(true, nil, info) end
			info.error = "setline answered " .. tostring(ok2)
			done(false, "setline", info)
		end)
	end)
end

-- Replaces one bus with a new one of the model (BHP's replaceVehicle:
-- makeVehicleReplaceCmd, the command of base's line manager; the game
-- sells the old one) [ソース]. done(true, nil, info) or done(false,
-- "notime" | "refused", info).
function build.replaceBus(vehicle, model, done)
	local info = { vehicle = vehicle }
	local okC, cfg, why = pcall(configFor, model, gameTime())
	if not okC then
		info.error = tostring(cfg)
		return done(false, "refused", info)
	end
	if not cfg then
		info.error = tostring(why)
		return done(false, why == "notime" and "notime" or "refused", info)
	end
	local okR, cmd = pcall(api.cmd.makeVehicleReplaceCmd, vehicle, cfg)
	if not okR then
		info.error = tostring(cmd)
		return done(false, "refused", info)
	end
	send(cmd, function(_, success)
		if success == true then return done(true, nil, info) end
		info.error = "replace answered " .. tostring(success)
		done(false, "refused", info)
	end)
end

return build
