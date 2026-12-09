-- Industry Worker Bus: the dialog side of the remote probe's commands (spec
-- 11), in react's Lua state. While a stop tab shows the section or
-- the dialog is open, hosts poll the requests (proto.REQ_KEY) every POLL
-- seconds on the main thread (react.enqueueJoin) and run each through the
-- controller dialog.lua hands over (the functions the buttons call); the
-- reports and what the dialog shows go to proto.REP_KEY (write()), as
-- Bus & Tram Hub Planner's e2e_bridge.lua does, cut to this mod.
--
-- What the dialog shows is written when it changes (open, choose, press,
-- an answer, close), not every frame, so a game played without the probe
-- gets a few small writes only.
local proto = require "hummer_industry_worker_bus::/gui/industry_worker_bus/proto.lua"
local guard = require "hummer_industry_worker_bus::/gui/industry_worker_bus/guard.lua"
local diag = require "hummer_industry_worker_bus::/gui/industry_worker_bus/diag.lua"

local bridge = {}

bridge.POLL = 0.25

bridge.env = {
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
}

-- controller: { open(gameCtx, industry) -> report, choose(args) -> report,
-- press(args) -> report, close() -> report, snapshot() -> { dialog,
-- dialogs, view, lastResult, layout }, measure() -> true when the dialog's
-- laid-out sizes changed } (dialog.lua)
local controller = nil
function bridge.setController(c) controller = c end

local handled = {}
local reports = {}

-- Writes the reports and what the dialog shows now. Main thread.
function bridge.write()
	local snap = {}
	if controller and controller.snapshot then
		local ok, s = pcall(controller.snapshot)
		if ok and type(s) == "table" then snap = s end
	end
	bridge.env.setData(proto.REP_KEY, { v = proto.VERSION, reports = reports, dialog = snap.dialog or { open = false },
		dialogs = snap.dialogs or 0, view = snap.view, lastResult = snap.lastResult, layout = snap.layout,
		wall = bridge.env.wallTime() })
	pcall(diag.flush)
end

-- At load: a report left in the save says what an earlier Lua state
-- showed; the dialog is not open now.
function bridge.clearStale()
	local d = bridge.env.getData(proto.REP_KEY)
	local open = false
	pcall(function() open = d.dialog.open == true end)
	if open then bridge.write() end
end

local function run(req, gameCtx)
	if not controller then return { seq = req.seq, op = req.op, error = "the dialog side is not loaded" } end
	local a = type(req.args) == "table" and req.args or {}
	local ok, res, err = pcall(function()
		if req.op == "open" then
			if not gameCtx then return nil, "no window container here (open an industry window on its stop tab first)" end
			return controller.open(gameCtx, tonumber(a.industry))
		elseif req.op == "choose" then
			return controller.choose(tonumber(a.model), tonumber(a.count))
		elseif req.op == "press" then
			return controller.press(a.button)
		elseif req.op == "close" then
			return controller.close()
		end
		return nil, "no command " .. tostring(req.op)
	end)
	if not ok then return { seq = req.seq, op = req.op, error = tostring(res) } end
	if res == nil then return { seq = req.seq, op = req.op, error = tostring(err or "failed") } end
	return { seq = req.seq, op = req.op, result = res }
end

local cleared = false

-- One poll: the requests not run yet, oldest first, one per poll. The
-- first poll of this Lua state also clears a report that says a dialog is
-- open (left in the save by an earlier state; none is open after a load).
function bridge.poll(gameCtx)
	if not cleared then
		cleared = true
		-- the requests an earlier Lua state already ran (a load, the UI
		-- made again): their reports are in the save; not run twice (a
		-- second "create" would make a second line; BHP's e2e_bridge does
		-- the same)
		pcall(function()
			for _, r in ipairs(proto.reports(bridge.env.getData(proto.REP_KEY))) do
				handled[r.seq] = true
				reports = proto.addReport(reports, r)
			end
		end)
		if not (controller and controller.snapshot and (controller.snapshot().dialogs or 0) > 0) then
			pcall(bridge.clearStale)
		end
	end
	-- the dialog's sizes (the read port's layout): written only when they
	-- changed since the last read (a few times as the dialog opens and
	-- settles, not on every poll)
	if controller and controller.measure then
		local okM, changedM = pcall(controller.measure)
		if okM and changedM then bridge.write() end
	end
	local data = bridge.env.getData(proto.REQ_KEY)
	if data == nil then return end
	local wall = bridge.env.wallTime()
	for _, req in ipairs(proto.requests(data)) do
		if not handled[req.seq] then
			handled[req.seq] = true
			local rep
			if proto.stale(req, wall) then
				rep = { seq = req.seq, op = req.op, error = "left from an earlier game: not run" }
			else
				rep = run(req, gameCtx)
			end
			reports = proto.addReport(reports, rep)
			bridge.write()
			return
		end
	end
end

-- Called in a recipe's body: polls while the recipe is mounted.
function bridge.host(react, getGameCtx)
	pcall(react.onStepTimer, guard.wrap("step iwb bridge", function()
		react.enqueueJoin(guard.wrap("poll iwb bridge", function()
			bridge.poll(getGameCtx and getGameCtx() or nil)
		end), "IwbE2E:poll")
	end), bridge.POLL)
end

function bridge._reset()
	handled, reports, controller, cleared = {}, {}, nil, false
end

return bridge
