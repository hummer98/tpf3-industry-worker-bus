-- Industry Worker Bus: the dialog's state and what its buttons do (spec 4,
-- 7, 8, 9), apart from the drawing (dialog.lua), so the buttons, the
-- remote probe's commands (bridge.lua) and the unit tests run the same
-- functions.
--
-- One dialog at a time (spec 3, 15.1 the filled point 29): open() closes
-- the one before. Pure Lua: the game is reached through deps:
--   deps.R      the reader (pick.lua's list; game_read.lua in the game)
--   deps.B      the builder: lineFor(groups) -> line, ok; createLine(name,
--               line, done(entity | nil, err), industry); buyBus(line, model, depot,
--               done(ok, why, info)); replaceBus(vehicle, model,
--               done(ok, why, info)) (game_build.lua in the game)
--   deps.store  store.lua (the industry -> line record)
--   deps.view   the camera and the mark: show(x, y, z) -> view record,
--               look(x, y) -> { sent, read, error } (the camera alone),
--               clear() (dialog.lua in the game; optional)
--   deps.T      the texts (text.T)
--   deps.isEditor
local pick = require "hummer_industry_worker_bus::/gui/industry_worker_bus/pick.lua"
local text = require "hummer_industry_worker_bus::/gui/industry_worker_bus/text.lua"

local M = {}

M.COUNTS = { 1, 2, 3, 4 }

local current = nil
local serial = 0
-- the result of the last press that finished, kept apart from the dialog:
-- a "路線を作る" that went well closes the dialog (M.closesAfter), and the
-- read port still has to show it (spec 7.4, 11 lastResult; D-20261130-15)
local last = nil
-- the industries whose press waits for the game's answers: { [industry] =
-- the session that pressed }. A dialog closed and opened again for the
-- same industry stays busy until those answers came (spec 7.4: no second
-- line while the first is being made).
local inflight = {}

local function T(deps, key, values)
	return (deps.T or text.T)(key, values)
end

local function evaluate(s, deps)
	local saved = deps.store and deps.store.lineOf(s.industry, deps.R.isLine) or nil
	s.ev = pick.evaluate(s.industry, deps.R, { saved = saved, isEditor = deps.isEditor })
	s.notes = pick.notes(s.ev)
	return s.ev
end

local function onSale(s, model)
	for _, b in ipairs(s.ev and s.ev.busChoice and s.ev.busChoice.list or {}) do
		if b.model == model then return b end
	end
	return nil
end

-- The decisions made again for the dialog shown, the chosen bus kept when
-- still on sale (the count is not touched).
local function decideAgain(s, deps)
	local model = s.model
	pcall(evaluate, s, deps)
	if not onSale(s, model) then s.model = s.ev.busChoice and s.ev.busChoice.model or nil end
end

-- Opens the dialog for an industry: the decisions of spec 5 and 6 once,
-- the count 1 and the bus of the three steps (neither is kept from an
-- earlier open), the camera moved to the stop and its mark drawn (none
-- when there is no stop, spec 9). Closes the dialog open before.
function M.open(industry, deps)
	M.close(deps)
	serial = serial + 1
	local s = { industry = industry, serial = serial, count = 1, busy = inflight[industry] ~= nil }
	evaluate(s, deps)
	s.model = s.ev.busChoice and s.ev.busChoice.model or nil
	local h = s.ev.homeStop
	if h and deps.view and deps.view.show and h.x and h.y then
		local ok, v = pcall(deps.view.show, h.x, h.y, h.z)
		s.view = ok and v or { error = tostring(v) }
	else
		s.view = { camera = nil, mark = { drawn = false, why = h and "nopos" or "nostop" } }
	end
	current = s
	return s
end

-- Closes the open dialog: its mark goes with it (spec 9). false when none.
function M.close(deps)
	local s = current
	current = nil
	if not s then return false end
	s.closed = true
	if deps and deps.view and deps.view.clear then pcall(deps.view.clear) end
	return true
end

function M.current() return current end

-- How many dialogs are open (spec 3: one at most).
function M.count() return current and 1 or 0 end

-- The bus and the count chosen (the ComboBox, the Segmented Control).
-- model: one on sale (else unchanged), count: 1-4 (else unchanged).
-- Returns whether anything changed.
function M.choose(s, model, count)
	if not s or s.closed then return false end
	local changed = false
	if model ~= nil and onSale(s, model) and model ~= s.model then
		s.model = model
		changed = true
	end
	if count ~= nil then
		for _, c in ipairs(M.COUNTS) do
			if c == count and count ~= s.count then
				s.count = count
				changed = true
			end
		end
	end
	return changed
end

function M.buttons(s)
	return pick.buttons(s and s.ev, s and s.busy)
end

-- The dialog's button row, left to right (spec 4).
M.BUTTON_ROW = {
	{ which = "create", key = "IWB_CREATE", class = "primary" },
	{ which = "add", key = "IWB_ADD", class = "primary" },
	{ which = "replace", key = "IWB_REPLACE", class = "secondary" },
}

-- The buttons the dialog shows, in BUTTON_ROW's order: { which, key,
-- class, enabled, why }, the hidden ones left out. A list without holes:
-- the dialog once put nil (a hidden button) in a table literal and ipairs
-- stopped there, so a line's dialog showed no button at all (IWB-C).
function M.buttonRow(s)
	local b = M.buttons(s)
	local out = {}
	for _, d in ipairs(M.BUTTON_ROW) do
		local st = b[d.which]
		if st and st.shown then
			out[#out + 1] = { which = d.which, key = d.key, class = d.class, enabled = st.enabled, why = st.why }
		end
	end
	return out
end

-- The result line (spec 10.2) of a finished press.
local function resultOf(s, r, deps)
	local why = r.why
	if r.action == "replace" then
		if (r.refused or 0) > 0 then return { key = text.countKey("IWB_WHY_REPLACE", r.refused), values = { n = r.refused } } end
		local n = r.replaced or 0
		return { key = text.countKey("IWB_DID_REPLACE", n), values = { n = n, model = r.modelName or "?" } }
	end
	if why == nil then
		if r.action == "create" then
			return { key = text.countKey("IWB_DID_CREATE", r.bought or 0), values = { line = r.lineName or "?", n = r.bought or 0 } }
		end
		return { key = text.countKey("IWB_DID_ADD", r.bought or 0), values = { n = r.bought or 0 } }
	end
	local keys = { nodepot = "IWB_WHY_NODEPOT", refused = "IWB_WHY_REFUSED", notime = "IWB_WHY_NOTIME",
		setline = "IWB_WHY_SETLINE", noterminal = "IWB_WHY_NOTERMINAL", linecreate = "IWB_WHY_LINECREATE" }
	-- not a failure: the far depot is told first, and "バスを追加" goes on
	if why == "fardepot" then
		if r.action == "create" then return { key = "IWB_WHY_FARDEPOT", values = { line = r.lineName or "?" } } end
		return { key = "IWB_WHY_FARDEPOT_ADD" }
	end
	local values = nil
	if why == "refused" then values = { n = (r.wanted or 0) - (r.bought or 0) } end
	local key = keys[why] or "IWB_WHY_REFUSED"
	if key == "IWB_WHY_REFUSED" and values then key = text.countKey(key, values.n) end
	return { key = key, values = values }
end

-- Whether a finished press closes the dialog and opens the line's window
-- (spec 7.1 5, the user's 「1. A」 of 2026-12-08): "路線を作る" that made the
-- line and bought every bus asked for. A failure, or fewer buses than
-- asked, keeps the dialog with its result line (the player reads why).
function M.closesAfter(r)
	return type(r) == "table" and r.action == "create" and r.why == nil and type(r.line) == "number" and r.line >= 0
		and (r.bought or 0) >= (r.wanted or 0)
end

-- The last finished press's result (nil before the first): kept after the
-- dialog closed, for the read port.
function M.lastResult() return last end

-- The end of a press: not busy, the result kept (lastResult, the result
-- line), the decisions made again (the dialog shows the line now, spec 7.1
-- 5) without moving the camera; the chosen bus kept when still on sale.
-- When the dialog that pressed was closed and the same industry's dialog
-- opened again, that one takes the result (it is the one shown). A create
-- that closes the dialog (M.closesAfter) leaves the line in s.openLine for
-- onDone (dialog.lua closes the dialog and opens the line's window), only
-- for a dialog open when the answer came: the one that pressed, or the
-- same industry's opened again (it is the one shown); none when the
-- dialog was closed, or another industry's is open.
local function finish(pressed, r, deps, onDone)
	if inflight[pressed.industry] == pressed then inflight[pressed.industry] = nil end
	local s = pressed
	if pressed.closed and current and current.industry == pressed.industry then s = current end
	s.busy = false
	r.industry = pressed.industry
	s.lastResult = r
	last = r
	local result = resultOf(s, r, deps)
	result.color = text.COLOR[result.key] or "plain"
	s.result = result
	if not s.closed then
		decideAgain(s, deps)
		if M.closesAfter(r) then s.openLine = r.line end
	end
	-- (stopping at a far depot is as it should be: no line in the log)
	if r.why ~= "fardepot" and (r.why or (r.refused or 0) > 0) then
		pcall(function()
			if deps.log then deps.log(r.action .. ":" .. tostring(r.why), "[IWB] " .. r.action .. " for industry "
				.. tostring(s.industry) .. ": " .. tostring(r.why or "replace refused") .. " " .. tostring(r.error or "")) end
		end)
	end
	if type(onDone) == "function" then pcall(onDone, s) end
end

-- Buys n buses of the model for the line one after the other; stops at the
-- first that is not bought (spec 7.2, 15.1 the filled point 19). The depot
-- is decided once, before the first, and all are bought there. A far one
-- buys nothing (r.why "fardepot") unless it is agreed: the depot whose note
-- was on the dialog when its button was pressed (spec 15.5).
local function buyN(s, deps, line, n, x, y, agreed, r, done)
	local check = pick.depotCheck(line, x, y, deps.R)
	if not check.depot then
		r.why = "nodepot"
		return done()
	end
	if check.far and check.depot ~= agreed then
		r.why = "fardepot"
		r.farDepot = pick.farDepot(check)
		return done()
	end
	if check.unread and deps.log then
		pcall(deps.log, "depotfar:" .. tostring(line) .. ":" .. tostring(check.depot), "how far depot " .. tostring(check.depot)
			.. " is from line " .. tostring(line) .. " was not read, bought there without a note: " .. check.unread)
	end
	local i = 0
	local function nextBus()
		i = i + 1
		if i > n then return done() end
		deps.B.buyBus(line, s.model, check.depot, function(ok, why, info)
			if info and info.vehicle and info.vehicle >= 0 then r.vehicles[#r.vehicles + 1] = info.vehicle end
			if ok then
				r.bought = r.bought + 1
				return nextBus()
			end
			r.why = why or "refused"
			r.error = info and info.error or nil
			done()
		end)
	end
	nextBus()
end

local function pressCreate(s, deps, onDone)
	local ev = s.ev
	local home, own = ev.homeStop, ev.industryStop
	local r = { action = "create", bought = 0, wanted = s.count, vehicles = {}, model = s.model }
	local okL, lineObj, ok = pcall(deps.B.lineFor, { home.group, own.group })
	if not okL or not ok then
		-- a stop without a terminal: nothing is sent (the engine asserted on
		-- one, spec 7.1 1)
		r.why = "noterminal"
		r.error = not okL and tostring(lineObj) or nil
		return finish(s, r, deps, onDone)
	end
	local name = T(deps, "IWB_LINE_NAME", { industry = deps.R.name and deps.R.name(s.industry) or "?" })
	r.lineName = name
	deps.B.createLine(name, lineObj, function(line, err)
		if type(line) ~= "number" or line < 0 then
			r.why = "linecreate"
			r.error = err and tostring(err) or nil
			return finish(s, r, deps, onDone)
		end
		r.line = line
		if deps.store then deps.store.save(s.industry, line) end
		-- nothing agreed: no note could be shown before the line was there
		buyN(s, deps, line, s.count, home.x, home.y, nil, r, function() finish(s, r, deps, onDone) end)
	end, s.industry)
end

local function pressAdd(s, deps, onDone)
	local ex = s.ev.existingLine
	local home = s.ev.homeStop or {}
	local r = { action = "add", line = ex.line, bought = 0, wanted = s.count, vehicles = {}, model = s.model }
	local agreed = ex.farDepot and ex.farDepot.depot or nil
	buyN(s, deps, ex.line, s.count, home.x, home.y, agreed, r, function() finish(s, r, deps, onDone) end)
end

-- The confirmation of the replace (spec 7.3): { text, n, model,
-- modelName }; the dialog shows it and confirmReplace runs on "置き換える".
local function askReplace(s, deps)
	local ex = s.ev.existingLine
	local b = onSale(s, s.model)
	local n = #(ex.buses or {})
	s.confirm = { n = n, model = s.model, modelName = b and b.name or tostring(s.model) }
	s.confirm.text = T(deps, text.countKey("IWB_REPLACE_ASK", n), { n = n, model = s.confirm.modelName })
	return s.confirm
end

-- Presses a button: "create", "add" or "replace" (replace asks first:
-- s.confirm, then confirmReplace). Returns { sent = true } when the game
-- was asked, { asked = true } for the replace's question, or { sent =
-- false, why } when the button cannot be pressed now (busy: an answer is
-- still to come; nothing more is sent, spec 7.4).
function M.press(s, which, deps, onDone)
	if not s or s.closed then return { sent = false, why = "closed" } end
	local b = M.buttons(s)[which]
	if not b then return { sent = false, why = "nobutton" } end
	if not b.enabled then return { sent = false, why = b.why } end
	if which == "replace" then
		askReplace(s, deps)
		return { asked = true, confirm = s.confirm }
	end
	s.busy = true
	inflight[s.industry] = s
	s.result = nil
	if which == "create" then pressCreate(s, deps, onDone) else pressAdd(s, deps, onDone) end
	return { sent = true }
end

-- "置き換える" in the confirmation: every bus of the line to the chosen
-- model, one after the other, also those of the same model; a refusal
-- does not stop the rest (spec 7.3, 15.1 the filled points 16, 32). The
-- count is not used.
-- confirm: the question as it was asked (base's dialog closes it, and
-- cancelReplace clears s.confirm, before "置き換える" runs); s.confirm when
-- not given.
function M.confirmReplace(s, deps, onDone, confirm)
	confirm = confirm or (s and s.confirm)
	if not s or s.closed or not confirm then return { sent = false, why = "noconfirm" } end
	if s.busy then return { sent = false, why = "busy" } end
	local ex = s.ev.existingLine
	s.confirm = nil
	s.busy = true
	inflight[s.industry] = s
	s.result = nil
	local buses = {}
	for _, v in ipairs(ex and ex.buses or {}) do buses[#buses + 1] = v.entity end
	local r = { action = "replace", line = ex and ex.line, replaced = 0, refused = 0, vehicles = {}, model = confirm.model,
		modelName = confirm.modelName }
	local i = 0
	local function nextBus()
		i = i + 1
		if i > #buses then
			if r.refused > 0 then r.why = "replace" end
			return finish(s, r, deps, onDone)
		end
		deps.B.replaceBus(buses[i], confirm.model, function(ok, why, info)
			if ok then
				r.replaced = r.replaced + 1
				r.vehicles[#r.vehicles + 1] = buses[i]
			else
				r.refused = r.refused + 1
				r.error = r.error or (info and info.error) or why
			end
			nextBus()
		end)
	end
	nextBus()
	return { sent = true }
end

-- "車庫を見る" under the far depot's note (spec 15.5): the camera goes to
-- the depot, nothing else changes; also while an answer is awaited. A depot
-- that is gone: the camera stays and the decisions are made again. What was
-- sent is kept in s.view.depot for the read port. Returns { sent = true }
-- or { sent = false, why = "closed" | "nobutton" | "gone" | "noplace" |
-- "camera" }.
function M.showDepot(s, deps)
	if not s or s.closed then return { sent = false, why = "closed" } end
	local far = s.ev.existingLine and s.ev.existingLine.farDepot
	if not far then return { sent = false, why = "nobutton" } end
	if not deps.R.isDepot(far.depot) then
		decideAgain(s, deps)
		-- the result line that spoke of that depot goes with it: beside the
		-- note made again it would say otherwise (lastResult keeps it)
		local key = s.result and s.result.key
		if key == "IWB_WHY_FARDEPOT" or key == "IWB_WHY_FARDEPOT_ADD" then s.result = nil end
		return { sent = false, why = "gone" }
	end
	local function failed(why, err)
		if deps.log then
			pcall(deps.log, "showdepot:" .. why, "the camera did not go to depot " .. tostring(far.depot) .. ": " .. tostring(err))
		end
		return { sent = false, why = why }
	end
	local x, y = deps.R.depotCenter(far.depot)
	if not x then return failed("noplace", "its place is not read") end
	local ok, v = pcall(deps.view.look, x, y)
	if not ok then v = { error = tostring(v) } end
	v.depot = far.depot
	s.view.depot = v
	if v.error then return failed("camera", v.error) end
	return { sent = true }
end

-- "やめる", or the question closed another way.
function M.cancelReplace(s)
	if s then s.confirm = nil end
end

-- What the dialog shows, for the remote probe (spec 11 dialog): the
-- values decided at open and drawn.
function M.report(s)
	if not s or s.closed then return { open = false } end
	local ev = s.ev or {}
	local h = ev.homeStop
	local notes = {}
	for _, n in ipairs(s.notes or {}) do notes[#notes + 1] = n.key end
	return { open = true, industry = s.industry, mode = ev.mode, model = s.model, count = s.count, busy = s.busy == true,
		confirm = s.confirm and { text = s.confirm.text, n = s.confirm.n, model = s.confirm.model } or nil,
		stopGroup = h and h.group or nil, stopName = h and h.name or nil, residents = h and h.residents or nil,
		dist = h and h.dist or nil, busStep = ev.busChoice and ev.busChoice.step or nil,
		line = ev.existingLine and ev.existingLine.line or nil, notes = notes,
		result = s.result and s.result.key or nil }
end

function M._reset()
	current = nil
	last = nil
	inflight = {}
	serial = 0
end

return M
