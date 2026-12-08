-- Industry Worker Bus: the dialog's laid-out sizes for the e2e (the read
-- port's layout, spec 11). Pure Lua: dialog.lua reads the game (node refs'
-- getPosition, api.gui.byId.getSize, the viewport) on the main thread and
-- hands the raw numbers here; this makes them screen px and says whether
-- the ComboBox stays inside the dialog (the user's test play 2026-12-09:
-- a long bus name ran it past the dialog's right edge).
--
-- Units: a top-level window's byId.getSize came as fractions of the screen
-- [計測 2026-12-04, tf3_kb gui.md]; getPosition gave screen px in the
-- kb's spikes but fractions in a minimap mod's and one spike's reports
-- (tf3_kb clip_zoom_e2e_20261201.md g3_9) [計測, 食い違い]; so numbers all
-- within -0.5..1.5 count as fractions and are taken times the viewport,
-- as BHP's geometry.rectUnit and resize.windowPx do. The unit used is in
-- the report, so a wrong guess shows.
local layout = {}

-- how far (screen px) the ComboBox may pass the dialog's right edge and
-- still count as inside (the rounding of fractions)
layout.SLACK_PX = 1

local function finite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- A rectangle { x0, y0, x1, y1 } from raw corners, nil when one is missing.
function layout.rect(r)
	if type(r) ~= "table" then return nil end
	if not (finite(r.x0) and finite(r.y0) and finite(r.x1) and finite(r.y1)) then return nil end
	return { x0 = r.x0, y0 = r.y0, x1 = r.x1, y1 = r.y1 }
end

-- "fraction" when every number given is within -0.5..1.5, "px" when one is
-- not, "none" without a number.
function layout.unitOf(values)
	local any = false
	for _, v in ipairs(values) do
		if finite(v) then
			any = true
			if v < -0.5 or v > 1.5 then return "px" end
		end
	end
	return any and "fraction" or "none"
end

local function scaleRect(r, unit, vp)
	if not r then return nil end
	if unit == "fraction" then
		if not vp then return nil end
		r = { x0 = r.x0 * vp.w, y0 = r.y0 * vp.h, x1 = r.x1 * vp.w, y1 = r.y1 * vp.h }
	end
	r.w, r.h = r.x1 - r.x0, r.y1 - r.y0
	return r
end

local function scaleSize(s, vp)
	if type(s) ~= "table" or not finite(s.w) or not finite(s.h) then return nil end
	local unit = layout.unitOf({ s.w, s.h })
	if unit == "fraction" then
		if not vp then return nil end
		return { w = s.w * vp.w, h = s.h * vp.h, unit = unit }
	end
	return { w = s.w, h = s.h, unit = unit }
end

-- The report from the raw reads:
--   raw = { viewport = { w, h } (px), window = { x0, y0, x1, y1 } (the
--   window's node ref), windowSize = { w, h } (byId.getSize), bus = { x0,
--   y0, x1, y1 } (the ComboBox's node ref), title, industryLine }
-- Returns { unit, viewport, window, windowSize, bus, busInside, busOver,
-- title, industryLine, missing[] }: rects in screen px with w and h;
-- busInside is nil when either rect is missing; busOver is how far (px)
-- the ComboBox's right edge passes the window's (0 when inside).
function layout.report(raw)
	raw = type(raw) == "table" and raw or {}
	local vp = nil
	if type(raw.viewport) == "table" and finite(raw.viewport.w) and finite(raw.viewport.h)
		and raw.viewport.w > 0 and raw.viewport.h > 0 then
		vp = { w = raw.viewport.w, h = raw.viewport.h }
	end
	local win, bus = layout.rect(raw.window), layout.rect(raw.bus)
	local nums = {}
	for _, r in ipairs({ win or {}, bus or {} }) do
		for _, k in ipairs({ "x0", "y0", "x1", "y1" }) do nums[#nums + 1] = r[k] end
	end
	local unit = layout.unitOf(nums)
	local out = { unit = unit, viewport = vp, title = raw.title, industryLine = raw.industryLine, missing = {} }
	out.window = scaleRect(win, unit, vp)
	out.bus = scaleRect(bus, unit, vp)
	out.windowSize = scaleSize(raw.windowSize, vp)
	if not out.window then out.missing[#out.missing + 1] = "window" end
	if not out.bus then out.missing[#out.missing + 1] = "bus" end
	if not out.windowSize then out.missing[#out.missing + 1] = "windowSize" end
	if not vp then out.missing[#out.missing + 1] = "viewport" end
	if out.window and out.bus then
		local over = out.bus.x1 - out.window.x1
		out.busOver = over > 0 and over or 0
		out.busInside = over <= layout.SLACK_PX
	end
	return out
end

-- Whether two reports show the same sizes (within half a px), the same
-- verdict and texts: the dialog writes a new one only when it differs (no
-- write per poll). The places are not compared: the dialog is movable, and
-- a drag would write on every poll; what the e2e judges (sizes, inside)
-- does not change with a move.
function layout.same(a, b)
	if a == nil or b == nil then return a == b end
	if a.title ~= b.title or a.industryLine ~= b.industryLine or a.unit ~= b.unit then return false end
	if a.busInside ~= b.busInside then return false end
	local function near(x, y)
		if x == nil or y == nil then return x == y end
		return math.abs(x - y) <= 0.5
	end
	if not near(a.busOver, b.busOver) then return false end
	for _, k in ipairs({ "window", "bus" }) do
		local p, q = a[k], b[k]
		if (p == nil) ~= (q == nil) then return false end
		if p and not (near(p.w, q.w) and near(p.h, q.h)) then return false end
	end
	local p, q = a.windowSize, b.windowSize
	if (p == nil) ~= (q == nil) then return false end
	if p and not (near(p.w, q.w) and near(p.h, q.h)) then return false end
	return true
end

return layout
