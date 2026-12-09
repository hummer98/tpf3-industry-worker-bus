-- Industry Worker Bus: the section in an industry window's stop tab
-- (iwb_stop_card.res.lua, spec 3), made as Bus & Tram Hub Planner's town
-- window section (bhp_town_card.script.lua: react.RegisterPluginRecipe and
-- content_card.ContentCard). One button, "通勤バスの路線", with a border
-- (secondary: a pressable thing in a row of values, guideline §15.2); it
-- opens the dialog (dialog.lua) for the industry whose own stop the tab
-- shows.
--
-- When the section is shown (spec 3 出る条件): the condition decides what
-- the extension point's params tell without a game call (not another
-- company's stop). Which industry the station group is the stop of, and
-- pick.button's conditions, read the game (pick.stopButton), and the
-- condition runs where the extension point builds its plugins, a recipe
-- body, which may be a worker thread where a game call crashed TF3 (remote
-- probe KNOWN_BEHAVIOR.md). So the plugin decides them in a join (the main
-- thread) and draws nothing (an empty layout) until it knows, and when
-- they do not hold (a town stop's station window among them). A failure
-- leaves the window as it was and logs one line.
local module = nil

local function build()
	local builtin = ug_require "::/gui/main/builtin.lua"
	local react = ug_require "::/gui/main/react.lua"
	local content_card = ug_require "::/gui/main/content_card.tl"
	local station_group_eow = ug_require "::/gui/entity_window/station_group/station_group_eow.script.tl"
	local P = "hummer_industry_worker_bus::/gui/industry_worker_bus/"
	local dialog = require(P .. "dialog.lua")
	local pick = require(P .. "pick.lua")
	local read = require(P .. "game_read.lua")
	local text = require(P .. "text.lua")
	local guard = require(P .. "guard.lua")
	local bridge = require(P .. "bridge.lua")
	local T = text.T
	local V = builtin.type.Orientation.Vertical

	-- the dialog's recipes registered now, with this section's, and not on
	-- the first open (BHP's town section does the same with its planner)
	guard.call("load dialog", dialog.get)

	local function empty() return builtin.BoxLayout{ orientation = V, children = {} } end

	local Content = react.RegisterRecipe("IwbCardContent", function(params)
		-- the remote probe's open needs a mounted recipe with the gameCtx
		bridge.host(react, function() return params.gameCtx end)
		local ok, out = guard.call("render IwbCardContent", function()
			return builtin.BoxLayout{ orientation = V, children = {
				builtin.Button{
					meta = { class = "secondary" },
					content = builtin.TextView{ meta = { class = "font-scale-body" }, text = T("IWB_OPEN") },
					onClick = guard.wrap("click open", function() dialog.get().open(params.gameCtx, params.entityId) end),
				},
			} }
		end)
		if not ok then
			return builtin.BoxLayout{ orientation = V, children = {
				builtin.TextView{ meta = { class = "iwb-warn" }, text = T("IWB_UI_ERROR", { why = guard.shortError(out) }) },
			} }
		end
		return out
	end)

	local m = {}
	-- without game calls (see the header): pick.stopSectionCondition
	m.condition = function(params)
		return pick.stopSectionCondition(params)
	end
	m.Plugin = react.RegisterPluginRecipe(station_group_eow.StationGroupEowExtensionPoint, "IwbStopCard", function(params)
		-- { group, shown, industry }: decided on the main thread for this
		-- station group
		local decided = react.useState(nil)
		local asked = react.useRef(nil)
		local d = decided:old()
		local group = params.entityId
		if not (d and d.group == group) and asked:get() ~= group then
			asked:set(group)
			pcall(react.enqueueJoin, guard.wrap("decide IwbStopCard", function()
				-- the map editor asked here, on the main thread (read.isMapEditor)
				local b = pick.stopButton(group, read, read.isMapEditor())
				decided:set({ group = group, shown = b.shown == true, why = b.why, industry = b.industry })
			end), "IwbCard:decide")
		end
		if not (d and d.group == group and d.shown and d.industry) then return empty() end
		local entity = d.industry
		local ok, result = guard.call("render IwbStopCard", function()
			return builtin.BoxLayout{
				child = content_card.ContentCard{
					title = T("IWB_CARD_TITLE"),
					initialCalloutTextPermanent = "",
					recipeAndParamPermanent = content_card.makeRecipeAndParam(Content,
						{ entityId = entity, gameCtx = params.gameCtx }),
					gameCtx = params.gameCtx,
					showOnRightSide = params.showCalloutOnRightSide,
				},
			}
		end)
		if not ok then return empty() end
		return result
	end)
	return m
end

-- The engine loads *.script.lua resources by calling data().
function data()
	if not module then
		local ok, result = pcall(build)
		if not ok then
			pcall(print, "[IWB] could not start: " .. tostring(result))
			pcall(function()
				require("hummer_industry_worker_bus::/gui/industry_worker_bus/diag.lua").error("load stop section", result)
			end)
			result = {}
		end
		module = result
	end
	return module
end
