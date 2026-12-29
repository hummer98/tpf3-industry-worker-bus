-- Industry Worker Bus: the remote probe's commands and the hand-over
-- between its Lua state (the GUI script's, remote_probe_ext.lua) and the
-- dialog's (react's, bridge.lua), through the GUI save data, as Bus & Tram
-- Hub Planner's e2e_proto.lua does (cut to what this mod needs). Pure Lua.
--
--   REQ_KEY  the probe side writes the changing commands (open, choose,
--            press, close), the newest KEPT
--   REP_KEY  the dialog side writes the reports of those commands (the
--            newest KEPT) and what the dialog shows (dialog, dialogs,
--            view, lastResult), when it changes
local proto = {}

proto.VERSION = 1
proto.REQ_KEY = "hummer_industry_worker_bus.e2e.req"
proto.REP_KEY = "hummer_industry_worker_bus.e2e.rep"
proto.KEPT = 10
proto.PICKUP = 5          -- seconds the probe side waits for the dialog side to take a request
proto.STALE = 600         -- seconds (os.time): a request older than this is from an earlier game

local function entity(v)
	local n = tonumber(v)
	if n and n >= 0 and n % 1 == 0 then return n end
	return nil, "an entity id (a whole number, 0 or more)"
end

local KINDS = {
	entity = entity,
	positive = function(v)
		local n = tonumber(v)
		if n and n > 0 and n % 1 == 0 then return n end
		return nil, "a whole number above 0"
	end,
	count = function(v)
		local n = tonumber(v)
		if n and n >= 1 and n <= 4 and n % 1 == 0 then return n end
		return nil, "1, 2, 3 or 4"
	end,
	button = function(v)
		if v == "create" or v == "add" or v == "replace" or v == "showdepot" then return v end
		return nil, "create, add, replace or showdepot"
	end,
}

proto.COMMANDS = {
	state = { tag = "reads", args = { industry = { kind = "entity" }, group = { kind = "entity" } },
		description = "what the dialog decides for an industry, read now (no dialog needed): button, industryStop, "
			.. "homeStop, candidates, busChoice, existingLine, buttons, notes, errors, ms; and from the dialog side: "
			.. "dialog (when open), dialogs, view, lastResult, layout (the open dialog's sizes). Give industry, or "
			.. "group (a station group: stopSection tells whether its stop tab shows the section and for which "
			.. "industry, as the tab decides)" },
	saved = { tag = "reads", args = {}, description = "the save's record: industry -> the line this mod made" },
	errors = { tag = "reads", args = {}, description = "the errors the dialog side caught (the newest 10)" },
	result = { tag = "reads", args = { seq = { kind = "positive", required = true } },
		description = "the report of an earlier changing command by its seq (when its answer came back queued)" },
	open = { tag = "changes", args = { industry = { kind = "entity", required = true } },
		description = "open the dialog for an industry, as the section's button (an industry window on its stop tab "
			.. "with the section, or the dialog, must be open)" },
	choose = { tag = "changes", args = { model = { kind = "entity" }, count = { kind = "count" } },
		description = "choose the bus (model id) and/or the count (1-4) in the open dialog" },
	press = { tag = "changes", args = { button = { kind = "button", required = true } },
		description = "press create, add or replace in the open dialog (replace also presses the confirmation's "
			.. "replace), or showdepot, the button under the far depot's note" },
	close = { tag = "changes", args = {}, description = "close the dialog, as its close button" },
}

-- The arguments of a command checked: a plain table, or nil and why.
function proto.check(name, args)
	local spec = proto.COMMANDS[name]
	if not spec then return nil, "no command " .. tostring(name) end
	if args == nil then args = {} end
	if type(args) ~= "table" then return nil, "the arguments must be a JSON object, not " .. type(args) end
	local out = {}
	for k, v in pairs(args) do
		local a = spec.args[k]
		if not a then
			local names = {}
			for n in pairs(spec.args) do names[#names + 1] = n end
			table.sort(names)
			return nil, string.format("%s takes no argument %s (it takes: %s)", name, tostring(k),
				#names > 0 and table.concat(names, ", ") or "none")
		end
		local value, why = KINDS[a.kind](v)
		if value == nil then return nil, string.format("%s: %s must be %s (got %s)", name, k, why, tostring(v)) end
		out[k] = value
	end
	for k, a in pairs(spec.args) do
		if a.required and out[k] == nil then return nil, name .. ": " .. k .. " is missing" end
	end
	return out
end

local function listOf(t, field)
	local out = {}
	if type(t) ~= "table" then return out end
	pcall(function()
		for _, x in ipairs(t[field] or {}) do
			if type(x) == "table" and type(x.seq) == "number" then out[#out + 1] = x end
		end
	end)
	return out
end

function proto.requests(data) return listOf(data, "requests") end
function proto.reports(data) return listOf(data, "reports") end

-- The requests with req added (the newest KEPT).
function proto.withRequest(data, req)
	local list = proto.requests(data)
	list[#list + 1] = req
	while #list > proto.KEPT do table.remove(list, 1) end
	return { v = proto.VERSION, requests = list }
end

function proto.withoutRequest(data, seq)
	local out = {}
	for _, r in ipairs(proto.requests(data)) do
		if r.seq ~= seq then out[#out + 1] = r end
	end
	return { v = proto.VERSION, requests = out }
end

-- The reports with rep added in place of one of the same seq.
function proto.addReport(list, rep)
	local out = {}
	for _, r in ipairs(list or {}) do
		if r.seq ~= rep.seq then out[#out + 1] = r end
	end
	out[#out + 1] = rep
	while #out > proto.KEPT do table.remove(out, 1) end
	return out
end

function proto.findReport(data, seq)
	for _, r in ipairs(proto.reports(data)) do
		if r.seq == seq then return r end
	end
	return nil
end

function proto.stale(req, wall)
	-- both ways, as BHP's: a request from a game whose clock ran ahead too
	return type(req.wall) == "number" and type(wall) == "number" and math.abs(wall - req.wall) > proto.STALE
end

return proto
