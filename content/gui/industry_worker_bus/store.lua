-- Industry Worker Bus: what the save keeps (spec 12): each industry's line
-- that this mod made, { [industry] = line }, in the GUI save data under
-- KEY (the game keeps it per mod and it stayed after a save and a load
-- [計測, tf3_kb gui.md 8-9]). The keys are written as strings (the GUI
-- save data keeps tables of strings, numbers and booleans; a string key
-- does not depend on how the engine hands back number keys [推測]).
-- Nothing else is kept: not the count, not the bus, not the candidates.
--
-- Pure Lua: the save data goes through store.env (the unit tests replace
-- it).
local store = {}

store.KEY = "hummer_industry_worker_bus.lines"
store.VERSION = 1

store.env = {
	getData = function(key)
		local ok, d = pcall(function() return api.gui.game.getGuiSaveData(key) end)
		if ok then return d end
		return nil
	end,
	setData = function(key, value)
		return pcall(function() api.gui.game.setGuiSaveData(key, value) end)
	end,
}

-- Every record as plain numbers: { [industry] = line }. A key or a value
-- that is no positive whole number is left out.
function store.all()
	local out = {}
	local d = store.env.getData(store.KEY)
	pcall(function()
		for k, v in pairs(type(d) == "table" and type(d.lines) == "table" and d.lines or {}) do
			local ind, line = tonumber(k), tonumber(v)
			if ind and line and ind >= 0 and line >= 0 and ind % 1 == 0 and line % 1 == 0 then out[ind] = line end
		end
	end)
	return out
end

-- The line kept for an industry, when it is a line now (isLine(e): the
-- entity has a LINE component; an id can be taken by another entity after
-- the line went, BHP-19 [計測]). nil otherwise.
function store.lineOf(industry, isLine)
	local line = store.all()[industry]
	if line == nil then return nil end
	if type(isLine) == "function" and not isLine(line) then return nil end
	return line
end

-- Keeps industry -> line (right after the line is made, spec 7.1 3).
-- Returns whether it was written.
function store.save(industry, line)
	if type(industry) ~= "number" or type(line) ~= "number" then return false end
	local all = store.all()
	all[industry] = line
	local lines = {}
	for k, v in pairs(all) do lines[string.format("%d", k)] = v end
	local ok = store.env.setData(store.KEY, { v = store.VERSION, lines = lines })
	return ok == true
end

return store
