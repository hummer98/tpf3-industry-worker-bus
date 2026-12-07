-- Industry Worker Bus: the vehicle helpers taken from Bus & Tram Hub
-- Planner's consist.lua (bus_hub_planner/consist.lua: newer, buyParts),
-- cut to one model per vehicle (spec 6.1: one bus = one model, no
-- consists of several models). Pure Lua.
local consist = {}

local function num(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end
consist.num = num

-- Whether vehicle a was bought after vehicle b: by the purchase time when
-- both have one (a read one before none), else the larger entity (BHP's
-- consist.newer). a, b: { entity, purchase }.
function consist.newer(a, b)
	if b == nil then return a ~= nil end
	if a == nil then return false end
	local ta, tb = num(a.purchase) and a.purchase or nil, num(b.purchase) and b.purchase or nil
	if ta ~= nil and tb == nil then return true end
	if ta == nil and tb ~= nil then return false end
	if ta ~= nil and ta ~= tb then return ta > tb end
	return (tonumber(a.entity) or -1) > (tonumber(b.entity) or -1)
end

-- The one model of a vehicle record ({ models = {...} }): the model when
-- every part is that model, else nil (a vehicle of several models is not
-- one the dialog can offer again; spec 6.2).
function consist.singleModel(v)
	local models = type(v) == "table" and v.models or nil
	if type(models) ~= "table" or #models == 0 then return nil end
	local m = models[1]
	if not num(m) then return nil end
	for i = 2, #models do
		if models[i] ~= m then return nil end
	end
	return m
end

-- What a buy sends for one bus of one model at game time t: { parts = {
-- {modelId, reversed} }, groups, purchaseTime } (BHP's buyParts with a
-- single model and no sample). nil and why: "no model", "notime".
function consist.buyParts(model, t)
	if not num(model) then return nil, "no model" end
	if not num(t) or t <= 0 then return nil, "notime" end
	return { parts = { { modelId = model, reversed = false } }, groups = { 1 }, purchaseTime = t }
end

return consist
