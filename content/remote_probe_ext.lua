-- Industry Worker Bus: commands for the remote probe (hummer_remote_probe),
-- the read port. Only the remote probe requires this file (as
-- hummer_industry_worker_bus::/remote_probe_ext.lua); without it nothing here
-- runs, and loading it makes no globals and does nothing.
--
--   tf3ctl.py --owner <name> mod hummer_industry_worker_bus state '{"industry": 15769}' --read-only
--   tf3ctl.py --owner <name> mod hummer_industry_worker_bus state '{"group": 15782}' --read-only
--   tf3ctl.py --owner <name> mod hummer_industry_worker_bus open '{"industry": 15769}'
--
-- The commands and their fields: docs/e2e.md.
--
-- The probe runs these in the GUI script's Lua state, where the dialog
-- does not live (react's recipes run in their own state). So, as Bus &
-- Tram Hub Planner's remote_probe_ext.lua:
--   state works the dialog's decisions out here, with the same pure code
--     the dialog runs (pick.lua) on the game read here (game_read.lua), for
--     an industry or a station group (the stop tab's decision): it
--     needs no dialog and no changing command first; what only the dialog
--     knows (dialog, dialogs, view, lastResult) comes from what the dialog
--     side last wrote (proto.REP_KEY);
--   saved and errors read the GUI save data;
--   open, choose, press, close leave a request in the GUI save data, which
--     the dialog side (bridge.lua, polled while an industry window's stop tab
--     with the section, or the dialog, is open) runs through the functions the
--     buttons call, and answers in its report. Between frames the answer
--     is waited for with an engine command that does nothing (a script
--     event no script takes): its callback is the only later call here.
local P = "hummer_industry_worker_bus::/gui/industry_worker_bus/"
local proto = require(P .. "proto.lua")

local MOD = "hummer_industry_worker_bus"
local TICK_EVENT = "e2e.tick"

local L = nil
local function mods()
	if not L then
		L = { pick = require(P .. "pick.lua"), store = require(P .. "store.lua"), diag = require(P .. "diag.lua") }
	end
	return L
end

-- the game, replaceable for the unit tests
local env = {
	getData = function(key)
		local ok, d = pcall(function() return api.gui.game.getGuiSaveData(key) end)
		if ok then return d end
		return nil
	end,
	setData = function(key, value)
		return pcall(function() api.gui.game.setGuiSaveData(key, value) end)
	end,
	wallTime = function()
		local ok, t = pcall(function() return os.time() end)
		return ok and t or nil
	end,
	tickCmd = function()
		return api.cmd.makeScriptingSendEventCmd("", MOD, TICK_EVENT, {})
	end,
	reader = function() return require(P .. "game_read.lua") end,
	-- the camera now (view.camera: read after the move): { x, y } or nil
	camera = function()
		local ok, v = pcall(function() return api.gui.camera.getCameraData() end)
		if not ok or v == nil then return nil end
		local okX, x, y = pcall(function() return v.x, v.y end)
		if okX and type(x) == "number" and type(y) == "number" then return { x = x, y = y } end
		return nil
	end,
}

-- Plain Lua tables out of what the GUI save data hands back.
local function plain(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "string" or t == "number" or t == "boolean" then return v end
	if t ~= "table" or depth > 12 then return nil end
	local out = {}
	local ok = pcall(function()
		for k, x in pairs(v) do
			if type(k) == "string" or type(k) == "number" then out[k] = plain(x, depth + 1) end
		end
	end)
	return ok and out or nil
end

local seqBase, seqN = nil, 0
local function nextSeq()
	if not seqBase then seqBase = (env.wallTime() or 0) * 1000 end
	seqN = seqN + 1
	return seqBase + seqN
end

local function arr(ctx, t)
	return ctx.array and ctx.array(t or {}) or (t or {})
end

-- The state answer from the decisions ev (pick.evaluate) and what the
-- dialog side wrote (rep).
local function stateOf(ctx, ev, rep, saved)
	local M = mods()
	local out = { industry = ev.industry, button = ev.button, mode = ev.mode, ms = ev.ms, errors = arr(ctx, ev.errors) }
	local s = ev.industryStop
	if s then
		local terms = {}
		for _, t in ipairs(s.terminals or {}) do
			terms[#terms + 1] = { station = t.station, terminal = t.terminal, passengers = t.passengers, modes = arr(ctx, t.modes) }
		end
		out.industryStop = { group = s.group, terminals = arr(ctx, terms), stations = arr(ctx, s.stations or {}) }
	end
	local h = ev.homeStop
	if h then
		out.homeStop = { group = h.group, name = h.name, residents = h.residents, dist = h.dist,
			road = h.road, straight = h.straight, town = h.town, score = h.score,
			path = h.path or (h.fromLine and "line" or nil), pos = h.x and { x = h.x, y = h.y, z = h.z } or nil,
			fromLine = h.fromLine == true,
			arrives = h.arrives and { there = h.arrives.there, back = h.arrives.back } or nil }
	end
	if ev.candidates then
		local cs = {}
		for _, c in ipairs(ev.candidates) do
			cs[#cs + 1] = { group = c.group, town = c.town, name = c.name, dist = c.dist, straight = c.straight, road = c.road,
				residents = c.residents, score = c.score, excluded = c.excluded }
		end
		out.candidates = arr(ctx, cs)
		out.checked = ev.checked
		out.capped = ev.capped == true
	end
	local bc = ev.busChoice
	if bc then
		out.busChoice = { model = bc.model, step = bc.step, from = bc.from, skipped = arr(ctx, bc.skipped),
			list = arr(ctx, bc.list) }
	end
	local ex = ev.existingLine
	if ex then
		local models = {}
		for _, r in ipairs(ex.models or {}) do models[#models + 1] = { model = r.model, name = r.name, n = r.n } end
		out.existingLine = { line = ex.line, name = ex.name, all = arr(ctx, ex.all), models = arr(ctx, models),
			oldest = ex.oldest, saved = ex.saved == true, depot = ex.depot, farDepot = ex.farDepot, buses = #(ex.buses or {}) }
	end
	local d = rep and type(rep.dialog) == "table" and rep.dialog or nil
	local open = d and d.open == true and d.industry == ev.industry
	out.buttons = M.pick.buttons(ev, open and d.busy == true)
	local notes = {}
	for _, n in ipairs(M.pick.notes(ev)) do notes[#notes + 1] = n.key end
	out.notes = arr(ctx, notes)
	out.saved = saved
	-- from the dialog side
	out.dialog = d or { open = false }
	if out.dialog.notes then out.dialog.notes = arr(ctx, out.dialog.notes) end
	out.dialogs = rep and tonumber(rep.dialogs) or 0
	if rep and type(rep.view) == "table" then
		out.view = rep.view
		out.view.cameraNow = env.camera()
	end
	if rep and type(rep.lastResult) == "table" then
		out.lastResult = rep.lastResult
		if type(out.lastResult.vehicles) == "table" then out.lastResult.vehicles = arr(ctx, out.lastResult.vehicles) end
	end
	-- the open dialog's sizes as last measured (docs/e2e.md layout)
	if rep and type(rep.layout) == "table" then
		out.layout = rep.layout
		if type(out.layout.missing) == "table" then out.layout.missing = arr(ctx, out.layout.missing) end
		if type(out.layout.zero) == "table" then out.layout.zero = arr(ctx, out.layout.zero) end
	end
	return out
end

-- The stop tab's decision for a station group (pick.stopButton, as the
-- section's join): { group, shown, why, industry }.
local function stopSectionOf(group, R, isEditor)
	local b = mods().pick.stopButton(group, R, isEditor)
	return { group = group, shown = b.shown == true, why = b.why, industry = b.industry }
end

local function runState(args, ctx)
	local M = mods()
	local a, err = proto.check("state", args)
	if not a then return nil, err end
	if (a.industry == nil) == (a.group == nil) then
		return nil, "state: give industry or group (one of them)"
	end
	local R = env.reader()
	local isEditor = nil
	if type(R.isMapEditor) == "function" then
		local okE, e = pcall(R.isMapEditor)
		isEditor = okE and e == true
	end
	local section = nil
	if a.group ~= nil then
		section = stopSectionOf(a.group, R, isEditor)
		-- no industry: what the tab decided, and what the dialog side wrote
		if not section.industry then
			local rep = plain(env.getData(proto.REP_KEY))
			local out = { stopSection = section, dialog = rep and type(rep.dialog) == "table" and rep.dialog or { open = false },
				dialogs = rep and tonumber(rep.dialogs) or 0 }
			if rep and type(rep.lastResult) == "table" then out.lastResult = rep.lastResult end
			return out
		end
		a.industry = section.industry
	end
	if type(R.constructionOf) ~= "function" or R.constructionOf(a.industry) == nil then
		return nil, "entity " .. string.format("%d", a.industry) .. " has no construction: not an industry "
			.. "(tf3ctl entities --kind industry)"
	end
	local saved = M.store.lineOf(a.industry, R.isLine)
	local ev = M.pick.evaluate(a.industry, R, { saved = saved, isEditor = isEditor })
	if type(ev.ms) == "number" and ev.ms > M.pick.SLOW_MS and R.log then
		pcall(R.log, "slow" .. tostring(a.industry), string.format("deciding for industry %d took %d ms", a.industry,
			math.floor(ev.ms + 0.5)))
	end
	local out = stateOf(ctx, ev, plain(env.getData(proto.REP_KEY)), saved)
	out.stopSection = section
	return out
end

local function runSaved(args, ctx)
	local a, err = proto.check("saved", args)
	if not a then return nil, err end
	local lines = {}
	for ind, line in pairs(mods().store.all()) do lines[string.format("%d", ind)] = line end
	return { lines = lines }
end

local function runErrors(args, ctx)
	local a, err = proto.check("errors", args)
	if not a then return nil, err end
	local d = plain(env.getData(mods().diag.KEY))
	local out = { errors = arr(ctx, d and d.errors or {}) }
	if d == nil then out.note = "nothing written yet: the dialog side writes once it caught an error" end
	return out
end

local function answerOf(rep)
	if rep.error ~= nil then return nil, tostring(rep.error) end
	return rep.result or { ok = true }
end

local function runResult(args)
	local a, err = proto.check("result", args)
	if not a then return nil, err end
	local rep = proto.findReport(plain(env.getData(proto.REP_KEY)), a.seq)
	if not rep then return { seq = a.seq, pending = true, note = "no report yet" } end
	return answerOf(rep)
end

-- Leaves the request, then waits for its report (BHP's sendAndWait).
local function sendAndWait(ctx, name, a)
	local seq = nextSeq()
	local okW, errW = env.setData(proto.REQ_KEY,
		proto.withRequest(plain(env.getData(proto.REQ_KEY)), { seq = seq, op = name, args = a, wall = env.wallTime() }))
	if not okW then return nil, "could not write the request: " .. tostring(errW) end
	local finish = ctx.defer()
	local started = ctx.appTime()
	local pickup = math.min(proto.PICKUP, math.max(1, (ctx.timeout or 20) - 2))
	local inSend = false
	local function queued(why)
		return finish({ seq = seq, command = name, queued = true,
			note = why .. "; read its report with: mod " .. MOD .. " result '{\"seq\": " .. string.format("%d", seq) .. "}'" })
	end
	local function check()
		local rep = proto.findReport(plain(env.getData(proto.REP_KEY)), seq)
		if rep then return finish(answerOf(rep)) end
		if ctx.appTime() - started > pickup then
			env.setData(proto.REQ_KEY, proto.withoutRequest(plain(env.getData(proto.REQ_KEY)), seq))
			return finish(nil, string.format("no answer in %g s: an industry window on its stop tab with the Worker bus "
				.. "section, or the dialog, must be open to take the command (tf3ctl window --entity <the industry's "
				.. "station> opens it on that tab)", pickup))
		end
		if inSend then return queued("sent") end
		inSend = true
		local okC, cmd = pcall(env.tickCmd)
		local sent = okC and ctx.sendCommand(cmd, function() check() end)
		inSend = false
		if not sent then return queued("sent, but nothing to wait with") end
	end
	check()
end

local function changing(name)
	return function(args, ctx)
		local a, err = proto.check(name, args)
		if not a then return nil, err end
		return sendAndWait(ctx, name, a)
	end
end

local RUNS = { state = runState, saved = runSaved, errors = runErrors, result = runResult }
local commands = {}
for name, spec in pairs(proto.COMMANDS) do
	commands[name] = { tag = spec.tag, description = spec.description, run = RUNS[name] or changing(name) }
end

return {
	api = 1,
	commands = commands,
	-- for the unit tests only
	_test = { env = env, plain = plain, reset = function() L = nil; seqBase = nil; seqN = 0 end },
}
