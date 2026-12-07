-- Industry Worker Bus (copied from Bus & Tram Hub Planner's guard.lua): runs the recipe bodies and the callbacks (clicks, mouse,
-- steps) so that an error in them stays in the window.
--
-- Why: base react does not catch an error in a recipe body or a callback
-- (gui/main/react.lua calls the recipe function and the joins without
-- pcall). The engine then only logs "ReactFramework::Step() failed", reloads
-- the whole UI ("try auto-reload") and the error text and the traceback are
-- not written anywhere (e2e E-20261127-04). Here the error is caught, written
-- to the log once with its traceback, and the caller draws an error line.
--
-- Nothing is written while nothing fails. The line is printed right away:
-- a join queued for it would be lost with the rest of the step when the
-- step fails after all, which is when the line is needed most (base react
-- also logs from recipe bodies: react.lua collectMeta).
--
-- Each caught error also goes to diag.lua (the e2e's errors command reads
-- it from the GUI save data), because no [BHP] line came out in two e2e
-- runs (BUG.md BHP-1) and print from the react state may not reach the log.
-- The line goes out through print and, as a second line marked [IWB:d],
-- through debugPrint (the remote probe's lines come out that way): which of
-- the two reaches stdout.txt is not known yet.
local diag = require "hummer_industry_worker_bus::/gui/industry_worker_bus/diag.lua"

local guard = {}

guard.MAX_LOGS = 30         -- log lines per Lua state at most (a broken render repeats every frame)

-- the log, replaceable for the unit tests
guard.env = {
	emit = function(line)
		pcall(print, line)
		if debugPrint then pcall(debugPrint, (line:gsub("^%[IWB%]", "[IWB:d]", 1))) end
	end,
}

local seen, count = {}, 0

function guard.reset()
	seen, count = {}, 0
end

-- t[i] .. t[j], nils included. Not table.unpack(t, i, j): in the game's
-- GUI Lua ("Lua 5.2") it gives the whole table, i and j ignored, and the
-- global unpack is nil (IWB-1, measured 2026-12-08; pick.lua keeps the same one).
local function unpackRange(t, i, j)
	if i > j then return end
	return t[i], unpackRange(t, i + 1, j)
end

local function pack(...)
	return { n = select("#", ...), ... }
end

local function firstLine(s)
	return (tostring(s):match("^[^\n]*") or "")
end

local function withTraceback(err)
	local ok, tb = pcall(function() return debug.traceback(tostring(err), 2) end)
	if ok and type(tb) == "string" then return tb end
	return tostring(err)
end

-- One log line per place and error (the first line of the error decides).
function guard.report(where, msg)
	pcall(diag.error, where, msg)
	local key = tostring(where) .. "\0" .. firstLine(msg)
	if seen[key] or count >= guard.MAX_LOGS then return end
	seen[key] = true
	count = count + 1
	pcall(guard.env.emit, "[IWB] " .. tostring(where) .. " failed: " .. tostring(msg))
end

-- Calls fn(...). Returns true and its results, or false and the error's
-- first line (logged with the traceback).
function guard.call(where, fn, ...)
	local args = pack(...)
	local res = pack(xpcall(function() return fn(unpackRange(args, 1, args.n)) end, withTraceback))
	if res[1] then return unpackRange(res, 1, res.n) end
	guard.report(where, res[2])
	return false, firstLine(res[2])
end

-- fn wrapped for a callback: on an error it returns fallback (a mouse
-- handler must still answer false).
function guard.wrap(where, fn, fallback)
	if type(fn) ~= "function" then return fn end
	return function(...)
		local res = pack(guard.call(where, fn, ...))
		if res[1] then return unpackRange(res, 2, res.n) end
		return fallback
	end
end

-- A short text for the window: the error without the file path.
function guard.shortError(msg)
	local s = firstLine(msg):gsub("^[^:]*:%d+: ", "")
	if #s > 160 then s = s:sub(1, 157) .. "..." end
	return s
end

return guard
