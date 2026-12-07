-- Industry Worker Bus: where the mark's points go (spec 9). Pure Lua.
--
-- api.util.debug.draw has only point(pos, color, layers) and clear(layers)
-- (api/tealdef/api/util.d.tl 337-349): no size, no line, no circle. One
-- point was seen at camera distance 300-400 but is a few pixels at the
-- distance the dialog keeps (1800 in E-20261208-iwb-second; the dialog
-- does not change the distance, spec 15.1 the filled point 24), so the
-- mark is many points: a dot on the stop and a ring of points around it,
-- the ring's radius following the camera's distance so it has about the
-- same size on the screen at any zoom. A ring, not a filled disc: the
-- stop itself stays visible inside it.
--
-- Kept as the second way: dialog.lua draws a zone circle first (MARK.how
-- "zone") and comes back to these points with MARK.how = "points" if the
-- e2e finds no circle on the map.
local mark = {}

-- The ring's radius is this share of the camera's distance, clamped (m).
-- 1800 -> 27 m, about a bus stop and its street on the screen.
mark.RADIUS_SHARE = 0.015
mark.RADIUS_MIN = 12
mark.RADIUS_MAX = 90
-- Points along the ring this far apart (m), so that they read as a line.
-- One point looked about 3 m wide at distance 400 (the e2e's crop 42,
-- by eye: a guess, not a measure), so 2.5 m lets them touch.
mark.SPACING = 2.5
-- How many rings, side by side (SPACING apart), to make the line thicker
mark.RINGS = 2
-- At most this many points in all (the ring is cut to fit, not dropped)
mark.MAX_POINTS = 400
-- Above the ground (m), as the single point was drawn before
mark.LIFT = 2

-- The points of the mark at (x, y, z), the camera `distance` away: a list
-- of { x, y, z }, the stop's own point first. A distance that is not a
-- number uses the smallest radius.
function mark.points(x, y, z, distance)
	local out = {}
	if type(x) ~= "number" or type(y) ~= "number" then return out end
	local h = (type(z) == "number" and z or 0) + mark.LIFT
	out[1] = { x = x, y = y, z = h }
	local d = (type(distance) == "number" and distance == distance) and distance or 0
	local r = math.max(mark.RADIUS_MIN, math.min(mark.RADIUS_MAX, d * mark.RADIUS_SHARE))
	local rings = {}
	local total = 0
	for i = 1, mark.RINGS do
		local ri = r + (i - 1) * mark.SPACING
		local n = math.max(8, math.ceil(2 * math.pi * ri / mark.SPACING))
		rings[i] = { r = ri, n = n }
		total = total + n
	end
	-- too many: fewer points on every ring, spread evenly still
	local room = mark.MAX_POINTS - 1
	local scale = total > room and room / total or 1
	for _, ring in ipairs(rings) do
		local n = math.max(8, math.floor(ring.n * scale))
		for k = 0, n - 1 do
			local a = 2 * math.pi * k / n
			out[#out + 1] = { x = x + ring.r * math.cos(a), y = y + ring.r * math.sin(a), z = h }
		end
	end
	return out, r
end

return mark
