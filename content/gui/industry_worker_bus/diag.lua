-- Industry Worker Bus: the errors the dialog side caught (guard.lua), for
-- the remote probe's errors command (spec 11), as Bus & Tram Hub Planner's
-- diag.lua keeps them (cut to the errors; no marks). error() may run in a
-- recipe body (a worker thread, where api.gui crashed the game: remote
-- probe KNOWN_BEHAVIOR.md), so it only touches the list; flush() writes it
-- to the GUI save data and runs on the main thread (a join, a click).
-- Pure Lua; the save data through diag.env.
local diag = {}

diag.KEY = "hummer_industry_worker_bus.e2e.diag"
diag.KEPT = 10
diag.TEXT_MAX = 300

diag.env = {
	setData = function(key, value)
		return pcall(function() api.gui.game.setGuiSaveData(key, value) end)
	end,
	wallTime = function()
		local ok, t = pcall(function() return os.time() end)
		return ok and t or nil
	end,
}

local errors, dirty = {}, false

local function clip(s)
	s = tostring(s == nil and "" or s)
	if #s > diag.TEXT_MAX then s = s:sub(1, diag.TEXT_MAX - 3) .. "..." end
	return s
end

-- One entry per place and first line, with a count; the newest KEPT.
function diag.error(where, msg)
	local first = clip((tostring(msg):match("^[^\n]*") or ""))
	for _, e in ipairs(errors) do
		if e.where == where and e.error == first then
			e.n = e.n + 1
			dirty = true
			return
		end
	end
	errors[#errors + 1] = { where = clip(where), error = first, n = 1, at = diag.env.wallTime() }
	while #errors > diag.KEPT do table.remove(errors, 1) end
	dirty = true
end

function diag.list() return errors end

-- Main thread only.
function diag.flush()
	if not dirty then return end
	dirty = false
	diag.env.setData(diag.KEY, { v = 1, errors = errors })
end

function diag.reset()
	errors, dirty = {}, false
end

return diag
