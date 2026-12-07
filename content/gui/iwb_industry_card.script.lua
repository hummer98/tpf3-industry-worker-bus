-- Industry Worker Bus: the industry window section (iwb_industry_card.res.lua,
-- spec 3), made as Bus & Tram Hub Planner's town window section
-- (bhp_town_card.script.lua: react.RegisterPluginRecipe and
-- content_card.ContentCard). One button, "通勤バスの路線", with a border
-- (secondary: a pressable thing in a row of values, guideline §15.2); it
-- opens the dialog (dialog.lua).
--
-- When the section is shown (spec 3 出る条件): the condition decides what
-- the window's params tell without a game call (below). The stop buses
-- can use (pick.button) reads the game, and the condition
-- runs where the extension point builds its plugins, a recipe body, which
-- may be a worker thread where a game call crashed TF3 (remote probe
-- KNOWN_BEHAVIOR.md). So the plugin decides them in a join (the main
-- thread) and draws nothing (an empty layout) until it knows, and when
-- they do not hold. A failure leaves the industry window as it was and
-- logs one line.
local module = nil

local function build()
	local builtin = ug_require "::/gui/main/builtin.lua"
	local react = ug_require "::/gui/main/react.lua"
	local content_card = ug_require "::/gui/main/content_card.tl"
	local industry_eow = ug_require "::/gui/entity_window/industry/industry_eow.script.tl"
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
	-- without game calls (see the header): not another company's industry
	-- (base shows its boosters only then, industry_eow.script.tl 767), and
	-- workplaces as base's window counts them (state.addWorkplaces:
	-- PERSON_CAPACITY capacity above 0, industry.tl 177-180) [ソース]. The
	-- industry window's state has no isMapEditor (industry_eow.d.tl 4-22;
	-- the town window's has, BHP's condition reads it there) [ソース]: it
	-- is read here for when it is there; how the map editor is told apart
	-- in the industry window is not on record.
	m.condition = function(params)
		if params.ownershipState == "Foreign" then return false end
		local st = params.state
		if st and st.isMapEditor then return false end
		if st and st.addWorkplaces == false then return false end
		return true
	end
	m.Plugin = react.RegisterPluginRecipe(industry_eow.IndustryEowExtensionPoint, "IwbIndustryCard", function(params)
		-- { entity, shown }: decided on the main thread for this industry
		local decided = react.useState(nil)
		local asked = react.useRef(nil)
		local d = decided:old()
		local entity = params.entityId
		if not (d and d.entity == entity) and asked:get() ~= entity then
			asked:set(entity)
			pcall(react.enqueueJoin, guard.wrap("decide IwbIndustryCard", function()
				local b = pick.button(entity, read, params.state and params.state.isMapEditor)
				decided:set({ entity = entity, shown = b.shown == true, why = b.why })
			end), "IwbCard:decide")
		end
		if not (d and d.entity == entity and d.shown) then return empty() end
		local ok, result = guard.call("render IwbIndustryCard", function()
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
				require("hummer_industry_worker_bus::/gui/industry_worker_bus/diag.lua").error("load industry section", result)
			end)
			result = {}
		end
		module = result
	end
	return module
end
