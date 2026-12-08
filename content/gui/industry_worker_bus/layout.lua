-- Industry Worker Bus: the dialog's laid-out sizes for the e2e (the read
-- port's layout, spec 11). Pure Lua: dialog.lua reads the game (node refs'
-- getPosition, api.gui.byId.getSize, the viewport) on the main thread and
-- hands the raw numbers here; this makes them screen px and says whether
-- the ComboBox stays inside the dialog (the user's test play 2026-12-09:
-- a long bus name ran it past the dialog's right edge).
--
-- Units: getPosition gave screen px in the kb's spikes but fractions in a
-- minimap mod's and one spike's reports (tf3_kb clip_zoom_e2e_20261201.md
-- g3_9) [計測, 食い違い]; so rect corners all within -0.5..1.5 count as
-- fractions and are taken times the viewport, as BHP's geometry.rectUnit
-- does. The unit used is in the report, so a wrong guess shows.
--
-- A rectangle with no area (all four corners 0 came from the wrapper
-- recipe's useSelfRef, IWB-2 [計測 E-20261209-iwb-width]) is not a size:
-- it goes to missing (and zero), never into the verdict.
--
-- byId.getSize of the dialog's id is not made px: taken as a fraction of
-- the viewport it was the drawn width plus about 996 screen px in all four
-- cases of IWB-2 [計測], near the CSS's right margin of 495 UI px (990 at UI
-- scale 2, iwb.css.lua): it holds the margin [推測]. It is handed on raw
-- (windowSizeRaw) for the kb, judged on nothing.
--
-- The verdict is judged against the content (the body recipe's own node,
-- inside the window's padding), not the window: a node ref's rect held the
-- widget's margin (tf3_kb gui.md, R::Component [計測]), and the window's
-- right margin of 495 UI px would put its right edge far past the drawn
-- one, so a ComboBox past the dialog would read as inside [推測]. The
-- window's rect is reported for the e2e to set beside the frame.
local layout = {}

-- how far (screen px) the ComboBox may pass the dialog's right edge and
-- still count as inside (the rounding of fractions)
layout.SLACK_PX = 1

local function finite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- A rectangle { x0, y0, x1, y1 } from raw corners. Returns nil, "unread"
-- when it is not a table of four finite numbers; nil, "zero" when it has no
-- width or no height (x1 <= x0 or y1 <= y0).
function layout.rect(r)
	if type(r) ~= "table" then return nil, "unread" end
	if not (finite(r.x0) and finite(r.y0) and finite(r.x1) and finite(r.y1)) then return nil, "unread" end
	if r.x1 <= r.x0 or r.y1 <= r.y0 then return nil, "zero" end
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

-- The parts read as rectangles, in the report's order.
layout.RECTS = { "window", "content", "bus" }

-- The report from the raw reads:
--   raw = { viewport = { w, h } (px), window = { x0, y0, x1, y1 } (a node
--   ref on the builtin.Window itself), content = (the body recipe's
--   useSelfRef, the window's content), bus = (the ComboBox's node ref),
--   windowSizeRaw = { x, y } (byId.getSize as given), title, industryLine }
-- Returns { unit, viewport, window, content, bus, windowSizeRaw, busInside,
-- busOver, insideOf, title, industryLine, missing[], zero[] }: rects in
-- screen px with w and h; missing names each part not read (a rect with no
-- area too), zero the rects read with no area. busInside and busOver are
-- judged against the content only (insideOf "content"); all three nil when
-- the bus or the content is missing: no verdict from no size.
function layout.report(raw)
	raw = type(raw) == "table" and raw or {}
	local vp = nil
	if type(raw.viewport) == "table" and finite(raw.viewport.w) and finite(raw.viewport.h)
		and raw.viewport.w > 0 and raw.viewport.h > 0 then
		vp = { w = raw.viewport.w, h = raw.viewport.h }
	end
	local out = { title = raw.title, industryLine = raw.industryLine, viewport = vp, missing = {}, zero = {} }
	local rects, nums = {}, {}
	for _, k in ipairs(layout.RECTS) do
		local r, why = layout.rect(raw[k])
		rects[k] = r
		if why == "zero" then out.zero[#out.zero + 1] = k end
		if r then
			for _, c in ipairs({ "x0", "y0", "x1", "y1" }) do nums[#nums + 1] = r[c] end
		end
	end
	local unit = layout.unitOf(nums)
	out.unit = unit
	for _, k in ipairs(layout.RECTS) do
		out[k] = scaleRect(rects[k], unit, vp)
		if not out[k] then out.missing[#out.missing + 1] = k end
	end
	if not vp then out.missing[#out.missing + 1] = "viewport" end
	local ws = raw.windowSizeRaw
	if type(ws) == "table" and finite(ws.x) and finite(ws.y) then
		out.windowSizeRaw = { x = ws.x, y = ws.y }
	end
	if out.content and out.bus then
		local over = out.bus.x1 - out.content.x1
		out.insideOf = "content"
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
	if a.busInside ~= b.busInside or a.insideOf ~= b.insideOf then return false end
	local function near(x, y)
		if x == nil or y == nil then return x == y end
		return math.abs(x - y) <= 0.5
	end
	if not near(a.busOver, b.busOver) then return false end
	for _, k in ipairs(layout.RECTS) do
		local p, q = a[k], b[k]
		if (p == nil) ~= (q == nil) then return false end
		if p and not (near(p.w, q.w) and near(p.h, q.h)) then return false end
	end
	local p, q = a.windowSizeRaw, b.windowSizeRaw
	if (p == nil) ~= (q == nil) then return false end
	-- a float the game may give with a last digit of noise: no write for it
	if p and (math.abs(p.x - q.x) > 1e-6 or math.abs(p.y - q.y) > 1e-6) then return false end
	if table.concat(a.zero or {}, ",") ~= table.concat(b.zero or {}, ",") then return false end
	return true
end

return layout
