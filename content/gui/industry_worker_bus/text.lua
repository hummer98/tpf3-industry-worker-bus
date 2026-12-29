-- Industry Worker Bus: the texts. T(key, values) is the game's translation
-- (strings.json through _) with {name} filled in; the key itself when the
-- game does not know it or _ is not there (the unit tests). Pure Lua.
-- Written as BHP's present.format / present.tr (bus_hub_planner/present.lua).
local text = {}

function text.format(s, values)
	if type(s) ~= "string" then return "" end
	return (s:gsub("{(%w+)}", function(k)
		local v = type(values) == "table" and values[k]
		if v == nil then return "{" .. k .. "}" end
		return tostring(v)
	end))
end

function text.tr(translate, key)
	if type(translate) == "function" then
		local ok, s = pcall(translate, key)
		if ok and type(s) == "string" and s ~= "" and s ~= key then return s end
	end
	return key
end

function text.T(key, values)
	local tr = nil
	pcall(function() tr = _ end)
	return text.format(text.tr(tr, key), values)
end

-- The key for a count n: key .. "_ONE" when n is 1 (en needs the
-- singular; strings.json has no plural forms, so each such text has a
-- second key, its ja the same as the plain one's).
function text.countKey(key, n)
	if n == 1 then return key .. "_ONE" end
	return key
end

-- The colours of the notes and results (spec 10): yellow = Warning #daa520,
-- a warning the player can act on; grey = NeutralLight #b3b3b3, a state the
-- player cannot change. The CSS classes (iwb.css.lua) by colour.
text.CLASS = { yellow = "iwb-warn", grey = "iwb-grey", plain = "iwb-plain" }

-- Each message key's colour (spec 10.1, 10.2). Kept in one table so the
-- dialog and the tests read the same.
text.COLOR = {
	IWB_NO_HOMESTOP = "yellow",
	IWB_NO_ROAD = "yellow",
	IWB_NO_ROAD_ONE = "yellow",
	IWB_NODEPOT = "yellow",
	IWB_FARDEPOT = "yellow",
	IWB_FARDEPOT_NONAME = "yellow",
	IWB_NO_BUS_MODEL = "grey",
	IWB_DID_CREATE = "plain",
	IWB_DID_CREATE_ONE = "plain",
	IWB_DID_ADD = "plain",
	IWB_DID_ADD_ONE = "plain",
	IWB_DID_REPLACE = "plain",
	IWB_DID_REPLACE_ONE = "plain",
	IWB_WHY_NODEPOT = "yellow",
	IWB_WHY_FARDEPOT = "yellow",
	IWB_WHY_FARDEPOT_ADD = "yellow",
	IWB_WHY_REFUSED = "yellow",
	IWB_WHY_REFUSED_ONE = "yellow",
	IWB_WHY_NOTIME = "grey",
	IWB_WHY_SETLINE = "yellow",
	IWB_WHY_NOTERMINAL = "grey",
	IWB_WHY_LINECREATE = "grey",
	IWB_WHY_REPLACE = "grey",
	IWB_WHY_REPLACE_ONE = "grey",
}

-- The CSS class of a message key ("iwb-plain" for one not in the table).
function text.classOf(key)
	return text.CLASS[text.COLOR[key] or "plain"]
end

return text
